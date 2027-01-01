package com.nowhere.chooser;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import android.os.IBinder;
import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/**
 * On-demand apps (#204): materialise-on-tap worker.
 *
 * {@link UnarchiveReceiver} (which handles ACTION_UNARCHIVE_PACKAGE in the roamed user) hands off to THIS
 * foreground service so the potentially-long fetch+install runs OUTSIDE the broadcast (a BroadcastReceiver that
 * blocked for a real download would ANR). The framework grants a temporary foreground-service-start allowlist on
 * the unarchive broadcast, so this hand-off is the sanctioned pattern.
 *
 * Runs in the ROAMED user (started from the roamed-user receiver): this Service's Context installs for THAT user,
 * the "nowhere_login" socket + reportUnarchivalStatus are user-scoped to it, and getFilesDir() is that user's
 * chooser files. It fetches the tapped package's DEFERRED APK bytes from name#apps (MATERIALIZE-APP -> su:s0
 * worker restore-app into .appcode/<pkg>), installs them over the placeholder (which COMPLETES the unarchival --
 * the OS observes ACTION_PACKAGE_ADDED), ALWAYS deletes the cleartext APK bytes afterward (amnesia), and reports
 * a failure via reportUnarchivalStatus so the OS dismisses its progress UI instead of hanging.
 *
 * Using the Service Context (not the receiver's ReceiverRestrictedContext) is deliberate: the install-status
 * BroadcastReceiver below MUST register on a non-restricted context or registerReceiver throws.
 */
public class UnarchiveService extends Service {
    static final String EXTRA_ID = "nowhere.unarchive.id";
    static final String EXTRA_PKG = "nowhere.unarchive.pkg";
    static final String EXTRA_SWEEP = "nowhere.unarchive.sweep"; // #130: auto-mode background-materialise sweep
    // NWP-20261117-40: sent at the end of sweepAuto, to this app only, with no extras. An open Your apps redraws on it.
    static final String ACTION_SWEEP_DONE = "com.nowhere.chooser.action.AUTO_SWEEP_DONE";
    // NWP-20261203-23: a sweep pass starts, or the last one ended. To this app only, with no extras. Your apps redraws
    // its install row on it, so the row offers Pause and Stop only while a sweep runs.
    static final String ACTION_SWEEP_STATE = "com.nowhere.chooser.action.AUTO_SWEEP_STATE";
    // NWP-20261012-06: with EXTRA_SWEEP, the Keep-installed apps whose login restore the gate saw answer OK
    static final String EXTRA_WAKE = "nowhere.unarchive.wake";
    // NWP-20261112-11 (Q042): with EXTRA_SWEEP. BY_HAND: "Install pending apps now" -- the sweep runs on any network.
    static final String EXTRA_BY_HAND = "nowhere.unarchive.byhand";
    // NWP-20261201-13: with EXTRA_SWEEP. RESUME: the landing card's Resume -- only the sweep, and the Wi-Fi rule applies.
    static final String EXTRA_RESUME = "nowhere.unarchive.resume";
    // NWP-20261208-23: with EXTRA_SWEEP. WAITING: the gate's start at the switch-landing, 15 s before the sweep start --
    // only the landing card in its waiting state (showWaitingCard). It reads and shows, and writes nothing.
    static final String EXTRA_WAITING = "nowhere.unarchive.waiting";
    // NET_REKICK: the gate's re-kick when the network rule turns to yes mid-session -- only the sweep, nothing else.
    static final String EXTRA_NET_REKICK = "nowhere.unarchive.netrekick";
    // NWP-20261203-18: the progress notification's Pause or Stop (HoldNotice.HOLD_PAUSE / HOLD_STOP), with the card closed.
    static final String EXTRA_HOLD = "nowhere.unarchive.hold";

    /** #130: one materialise at a time, process-wide. The sweep and a user tap are separate start commands with
     *  separate worker threads, and racing two materialises of the same package (or two members of the same
     *  group) double-fetches and re-installs over a live app. The lock serializes at ITEM granularity -- a tap
     *  lands between sweep items -- and the already-materialised fast-path inside materializeAndInstall makes
     *  the loser of the race a cheap no-op instead of a re-download. */
    // NWP-20261005-13: FAIR, so "a tap lands between sweep items" is true. A plain monitor makes no ordering promise:
    // the sweep released it and re-took it straight away for its next app, so a tap could wait behind several sweep
    // items rather than one. A fair lock hands it to the longest waiter, and a releasing thread that asks again
    // queues behind it. Reentrant like the monitor it replaces.
    // NWP-20261203-07: an OwnedLock so a report can name the thread that holds it (getOwner() is protected).
    private static final OwnedLock MAT_LOCK = new OwnedLock();
    static final class OwnedLock extends java.util.concurrent.locks.ReentrantLock {
        OwnedLock() { super(true); }
        Thread owner() { return getOwner(); }
    }
    /** NWP-20261113-17: the SweepOutcome token of the exit that ended the last materializeAndInstall, so the Auto
     *  sweep can report where each app's call ended. Written and read under MAT_LOCK only: sweepAuto holds the lock
     *  across the call and the read, so a tap cannot overwrite it in between. */
    private static String matEnd = SweepOutcome.ERROR;
    /** NWP-20261118-05: the last materializeMember's MATERIALIZE-APP answered ERR-WORKER-BUSY, so the group's dep abort
     *  records BUSY, not FETCH_FAILED. Written and read under MAT_LOCK, like matEnd. */
    private static boolean depBusy;
    /** NWP-20261210-20: false when the last materializeAndInstall ran nothing (the Play-stack ask was declined before
     *  qEnqueue(group)), so the entry point is released, not counted done. Written and read under MAT_LOCK. */
    private static boolean matRan;
    /** NWP-20270101-10: true only while sweepAuto's Auto loop runs its materializeAndInstall, so a Pause or Stop holds
     *  that item's group between members (materializeLocked). A tap and a remembered tap never set it: their group is
     *  never held. Written and read under MAT_LOCK, like matEnd. */
    private static boolean matHoldable;
    /** NWP-20270107-08: the Auto loop's estimate state, or null outside it. Used by the sweep thread only: sweepAuto
     *  sets it before the loop and clears it after, and sweepHeld reads it while matHoldable. */
    private static SweepPass sweepPass;
    private static final class SweepPass {
        final SweepEstimate.Plan plan;
        final long card;
        /** The app the loop is at, and when the sweep first held MAT_LOCK for it (elapsedRealtime); 0 before that. */
        int index;
        long start;
        SweepPass(SweepEstimate.Plan plan, long card) { this.plan = plan; this.card = card; }
    }
    /** NWP-20261203-03: the thread running the current Auto sweep pass, or null when no sweep runs. Set at the top of
     *  each pass of sweepAutoJoined's loop (sweepPassBegin) and cleared in its outer finally (sweepPassEnd), both under
     *  the SweepStall class monitor, with the pass's SweepStall.reset. A step mark (step) counts only on it, so a tap on
     *  its own worker thread marks nothing; the watch exits once it is null; the abandon interrupts it; snapshot()
     *  reads it with SWEEP_SINCE under SWEEP_SLOT (NWP-20261203-07). */
    static volatile Thread SWEEP_THREAD;
    /** NWP-20261203-03: the daemon socket the sweep thread reads now (daemon, daemonMaterialize), so the abandon can
     *  close it: a close ends a blocked read on a LocalSocket, as DaemonSocket.connect's watchdog relies on. Set and
     *  cleared under the SweepStall class monitor (sweepSockOwn, sweepSockRelease). */
    static volatile LocalSocket SWEEP_SOCK;
    /** NWP-20261203-03: the `nowhere-sweep-watch` thread, or null. Guarded by SWEEP_WATCH_LOCK. */
    private static Thread SWEEP_WATCH;
    private static final Object SWEEP_WATCH_LOCK = new Object();

    /** NWP-20260822-12: THE OUTSTANDING SET -- one queue, shared by every producer, that owns the notification.
     *
     *  Before this, each producer composed its own "(n of m)" from its OWN local loop and wrote them all to the
     *  one FG_ID notification and the one curTitle: the #130 auto sweep counted over the auto-keep set, a tap
     *  counted over its group's deps + entry point. MAT_LOCK serialized the WORK but nothing serialized the
     *  REPORTING, and neither side knew the other existed -- so the surface showed whichever sequence wrote
     *  last, with a denominator belonging to that sequence alone. Chester tapped AliExpress and was shown
     *  Notally, then "2 of 3" from a set Notally was never in (device-observed, 2026082105).
     *
     *  The three failures that fixes, only the first of which was reported:
     *    (a) a TAPPED app is invisible while it waits behind the other producer, so the tap reads as ignored --
     *        the one that makes a user tap twice, and the reason this is a queue rather than just a wider count;
     *    (b) the notification names an app the user never asked for;
     *    (c) "(n of m)" is not the number of apps coming, so "2 of 3" can be followed by a fourth.
     *
     *  Every producer ENQUEUES its whole set BEFORE doing any work, so the count is the union from the first
     *  frame and a queued app is named immediately. Finished + pending is the honest total; ~~the batch
     *  resets when the queue drains, so the next batch counts from 1 again rather than accumulating forever.~~
     *  (Superseded by NWP-20261210-20: a drain still ends the batch, but a batch keyed by the landing card's sweep
     *  is remembered, and the Resume of that card counts on from it. The set and its counting rules are FetchQueue.) */
    static final FetchQueue FQ = new FetchQueue();
    /** NWP-20261122-11 (h51 #1): the taps this process is serving now -- a tap worker's, or a remembered tap the sweep
     *  claimed. A tap in TapMemory's file but not here was queued by a chooser that has since restarted. */
    private static final java.util.Set<String> LIVE_TAPS =
            java.util.Collections.synchronizedSet(new java.util.HashSet<String>());
    /** NWP-20261126-07 (h50 #3): the apps whose fetched copy was older than their placeholder this session, so the
     *  sweep does not fetch them again. RAM only, in this session's chooser process; never written to disk. A process
     *  restart forgets it: the cost is one more download, refused again before the install. */
    static final java.util.Set<String> OLDER_COPY = java.util.concurrent.ConcurrentHashMap.newKeySet();
    /** NWP-20270107-36 (h55 #4): the apps MATERIALIZE-APP refused this session because the sign-in could not park their
     *  data (ERR-UNPARKED), and the apps that need one. The sweep leaves them out, with no notice and no retry. An
     *  install does not clear it: roamd's list stands until the next sign-in. RAM only, in this session's chooser
     *  process; a process restart forgets it, and the daemon refuses again before it downloads anything. */
    static final java.util.Set<String> OD_UNPARKED = java.util.concurrent.ConcurrentHashMap.newKeySet();
    /** NWP-20261120-44: the last installApks call's PackageInstaller status message, null when it had none. Read by
     *  materializeLocked right after its own installApks call, both under MAT_LOCK. */
    private volatile String lastInstallMsg;
    /** NWP-20261130-07 (h50 #3): the app whose Play page opens once an archived Play Store is back (openPlayPage set it,
     *  launchApp takes it). A market:// intent cannot reach an archived Play Store. RAM only. */
    static final java.util.concurrent.atomic.AtomicReference<String> PLAY_PAGE_AFTER =
            new java.util.concurrent.atomic.AtomicReference<>();

    /** #130 regression fix (DIA-20260813-12, device-proven on lynx 2026081212 within minutes of the flash): this
     *  is a MULTI-START service now -- a tap and the sweep are separate onStartCommand calls sharing ONE service
     *  instance and ONE foreground notification. Each worker used to call stopSelfSafely() when IT finished,
     *  which tore down the foreground state for EVERYONE: the sweep checked in 6s after Chester's Play Store
     *  tap, found nothing in auto mode, and its teardown removed the tap's download notification and dropped
     *  the service out of foreground while a 700MB group fetch was mid-flight ("i tapped play store but dont
     *  see any notifications" -- the download ran on, headless and killable). Refcount instead: every accepted
     *  start increments, every worker's finally decrements, and only the LAST worker out turns off the lights. */
    private static final java.util.concurrent.atomic.AtomicInteger ACTIVE = new java.util.concurrent.atomic.AtomicInteger(0);
    /** NWP-20261203-07 (backlog: "P1: An Auto sweep stalls after its first fetch ..."): the elapsedRealtime the
     *  running sweep's current pass started, set with SWEEP_THREAD (NWP-20261203-03's field, declared above) first in
     *  each sweepAutoJoined pass (sweepPassBegin), the thread cleared when it ends (sweepPassEnd). Read only by
     *  snapshot(), for the report keys sweep_state, sweep_stack and lane_stack. Every write of the pair and the
     *  snapshot read hold SWEEP_SLOT: SweepJoin.exit() ends the walk before the outer finally clears, so a new sweep
     *  can publish between the old one's check and its clear, and without the lock the old sweep would erase it
     *  (every later report then reads idle through the new sweep's stall). */
    private static final Object SWEEP_SLOT = new Object();
    static volatile long SWEEP_SINCE;

    /** NWP-20261204-14: the restore-only REPLIES this chooser process saw answer ERR-NOTREADY (Q056's data folder the app
     *  does not own), for the od_half key of the session report (OdHalfStates). Per chooser process: it resets to 0 when
     *  the process restarts. With OdRestoreOnce (NWP-20261202-38) a later sender can take an earlier sender's reply, so
     *  this counts the replies seen, not the apps. */
    static final java.util.concurrent.atomic.AtomicInteger RESTORE_NOTREADY =
            new java.util.concurrent.atomic.AtomicInteger(0);

    /** NWP-20261122-15 (h50 #5): true on the sweep thread of a switch-landing start, so sweepAuto may show the landing
     *  line. Set by that start only (never by a network re-kick); read and removed by sweepAuto. */
    private static final ThreadLocal<Boolean> LANDING = new ThreadLocal<>();
    /** NWP-20261203-18, NWP-20261203-23: the card of the sweep pass that runs now, 0 for none. A Pause from the
     *  progress notification or from Your apps' install row gives it to SweepHold.pause, so a Resume continues that
     *  card. Set by sweepAuto, reset at the start of each pass. */
    private static volatile long PASS_CARD;
    static long passCard() { return PASS_CARD; }
    /** NWP-20261208-23: the waiting card the switch-landing showed (showWaitingCard), 0 for none. sweepAuto's card block
     *  takes it (sets 0) and adopts or drops it; the landing arm's finally drops one that no card block took. */
    private static final java.util.concurrent.atomic.AtomicLong WAITING_CARD = new java.util.concurrent.atomic.AtomicLong(0);

    /** NWP-20260901-32: hold the CPU up for the whole materialise.
     *
     *  ⚠ A FOREGROUND SERVICE DOES NOT KEEP THE CPU AWAKE. It stops the PROCESS being killed; it says nothing
     *  about device suspend. With the screen off and nothing else holding a wakelock, the phone deep-suspends
     *  and the fetch simply STOPS -- daemon, su:s0 worker and radio together. Nothing errors, nothing aborts,
     *  and the stall watchdog cannot fire because it is frozen too. On wake it resumes mid-stream.
     *
     *  That is exactly the reported symptom (Chester, frankel, 2026-09-01: "when the screen-off if something
     *  was materializing - it doesnt progresses forward", and decisively: "as soon as i wake up the phone it
     *  starts to move forward"). Resuming rather than failing is what rules out the two leads originally
     *  filed -- the stall watchdog and an FGS kill are both TERMINAL.
     *
     *  It also explains the two things that made it look mysterious: the INTERMITTENCE (whether the device
     *  actually suspends depends on what else holds a wakelock at the time) and WHY LYNX NEVER SHOWED IT
     *  (the dev device is usually adb-attached, and adb holds a wakelock).
     *
     *  Reference-counted to match ACTIVE exactly -- acquire per accepted start, release per finished worker,
     *  so a concurrent tap + sweep hold it once each and the last one out drops it. The timeout is a
     *  battery backstop above the daemon's own 20-minute fetch ceiling: a leaked lock costs one charge, and
     *  this runs on a phone whose owner may not notice for hours. */
    private static android.os.PowerManager.WakeLock sFetchWake;

    private void fetchWakeAcquire() {
        try {
            synchronized (UnarchiveService.class) {
                if (sFetchWake == null) {
                    android.os.PowerManager pm = getSystemService(android.os.PowerManager.class);
                    if (pm == null) return;
                    sFetchWake = pm.newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "nowhere:appfetch");
                    sFetchWake.setReferenceCounted(true);
                }
                sFetchWake.acquire(25 * 60 * 1000L);
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "fetch wakelock acquire", t);
        }
    }

    private void fetchWakeRelease() {
        try {
            synchronized (UnarchiveService.class) {
                // isHeld guards the timeout race: an auto-released lock throws "under-locked" on release.
                if (sFetchWake != null && sFetchWake.isHeld()) sFetchWake.release();
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "fetch wakelock release", t);
        }
    }

    /** NWP-20261013-33: the status a failed materialise reports -- NO_CONNECTIVITY offline, else GENERIC_ERROR. */
    static int unarchivalErrorCode(boolean validatedNetwork) {
        return validatedNetwork ? PackageInstaller.UNARCHIVAL_GENERIC_ERROR
                                : PackageInstaller.UNARCHIVAL_ERROR_NO_CONNECTIVITY;
    }

    /** True when the active network is validated. A throw reads as online: the old GENERIC_ERROR behaviour. */
    static boolean hasValidatedNetwork(Context ctx) {
        try {
            android.net.ConnectivityManager cm = ctx.getSystemService(android.net.ConnectivityManager.class);
            android.net.Network n = cm.getActiveNetwork();
            android.net.NetworkCapabilities caps = n == null ? null : cm.getNetworkCapabilities(n);
            return caps != null && caps.hasCapability(android.net.NetworkCapabilities.NET_CAPABILITY_VALIDATED);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "hasValidatedNetwork", t);
            return true;
        }
    }

    private void workerDone() {
        fetchWakeRelease(); // NWP-20260901-32: paired with the acquire on the accepted start
        if (ACTIVE.decrementAndGet() <= 0) stopSelfSafely();
    }
    private static final String SOCKET = "nowhere_login";
    private static final String CHANNEL = "nowhere.appfetch";
    private static final int FG_ID = 0x0A2D; // stable FGS notification id
    // The daemon replies only AFTER the su:s0 worker fetches the APK set over the network + chowns it, so the
    // read cap must cover a real download, not a quick ACK.
    // DIA-20260803-03: this must NOT be the binding limit. The daemon already decides honestly when a fetch is
    // hung rather than merely slow -- it gives up only after 150s with NO progress, under a 20-minute ceiling --
    // and it always answers (ERR-TIMEOUT at worst), so whatever it concludes should reach us. A cap below its
    // ceiling just re-imposes the fixed deadline that broke big fetches: gms measured 200s on odtest4, right at
    // the old value. Sitting ABOVE the daemon's ceiling costs nothing in the failure cases -- a dead daemon
    // closes the socket (readLine returns immediately, not a timeout) -- and this runs on a worker thread behind
    // a progress notification, never on the UI thread.
    private static final int READ_CAP_MS = 1260000; // 21 min > the daemon's 20-min ceiling

    @Override public IBinder onBind(Intent intent) { return null; }

    /** NWP-20261217-24 (h62 #5): SweepHold's changes go to the login daemon, which keeps them in RAM for the session so
     *  Pause and Stop survive a cold lock. Installed here because every Pause and Stop is made while a sweep of this
     *  service runs in this process. A static assignment: a second onCreate installs the same sender. */
    @Override
    public void onCreate() {
        super.onCreate();
        SweepHold.sink = UnarchiveService::sendSweepHold;
    }

    /** One thread for every SET-SWEEP-HOLD, so two quick choices reach the daemon in the order they were made. */
    private static final java.util.concurrent.ExecutorService SWEEP_HOLD_IO =
            java.util.concurrent.Executors.newSingleThreadExecutor();

    /** Queues {@code line}, which SweepHold.wire built ("SET-SWEEP-HOLD\n<paused|stopped|none>\n<card>\n"). Never waits:
     *  SweepHold calls it under its lock, on the main thread too. A failed send changes nothing and is not retried. */
    private static void sendSweepHold(String line) {
        SWEEP_HOLD_IO.execute(() -> {
            String reply = "";
            try { reply = DaemonSocket.roundTrip(line, 2000); } catch (Throwable ignored) { }
            if (reply.isEmpty() || reply.startsWith("ERR") || reply.equals("BLANK"))
                android.util.Log.w("NowhereChooser", "#130 sweep: the hold did not reach the daemon (NWP-20261217-24)");
        });
    }

    /** NWP-20261218-04 (decision 2026-11-23 option (a); Chester 2026-11-25, option 2): the hand-back of an app waits,
     *  with no time bound, until its pending Android/data and obb are in its hold. While the install notice names an app,
     *  holdTick asks the daemon HOLD-WAIT for it every HoldWait.POLL_MS; on WAITING the notice says the app's files are
     *  arriving, and after HoldWait.OPEN_AFTER_S it offers "Open now anyway", which sends HOLD-OPEN-NOW. On NONE nothing
     *  changes from the notice without this slice. The wait state and its rules live in HoldWait. */
    static final String EXTRA_HOLD_OPEN = "com.nowhere.chooser.extra.HOLD_OPEN";
    static final String EXTRA_HOLD_GEN = "com.nowhere.chooser.extra.HOLD_GEN";
    static final HoldWait HW = new HoldWait();

    /** One thread for the HOLD-WAIT polls and the HOLD-OPEN-NOW sends: never the main thread, never the worker that
     *  waits in RESTORE-ODDATA. A fixed-delay schedule, so two polls never overlap. */
    private static final java.util.concurrent.ScheduledExecutorService HOLD_IO =
            java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r -> {
                Thread t = new Thread(r, "nowhere-holdwait");
                t.setDaemon(true);
                return t;
            });

    /** Starts the poll for the install members, once. holdTick stops it when no member is left. HW keeps the poll and
     *  decides both under the lock of its member, so a stop and a new member's start never interleave. */
    private void holdWatch() {
        HW.watch(() -> {
            try {
                return HOLD_IO.scheduleWithFixedDelay(this::holdTick, HoldWait.POLL_MS, HoldWait.POLL_MS,
                        java.util.concurrent.TimeUnit.MILLISECONDS);
            } catch (Throwable t) {
                android.util.Log.w("NowhereChooser", "hold wait: the poll did not start (NWP-20261218-04)");
                return null;
            }
        });
    }

    /** One poll, on HOLD_IO: asks HOLD-WAIT for the member HW keeps, and posts the notice again when the reply changes
     *  what it shows. With no member or no install running, it stops the poll; the next member's qStart starts it again.
     *  A reply for a member that has moved on is dropped (HoldWait.onReply). */
    private void holdTick() {
        try {
            if (HW.idleStop(() -> ACTIVE.get() > 0)) return;
            Object[] c = HW.current();
            if (c == null) return;
            String p = (String) c[0];
            long g = (Long) c[1];
            String reply = "";
            try { reply = DaemonSocket.roundTrip("HOLD-WAIT\n" + p + "\n", 1500); } catch (Throwable ignored) { }
            if (HW.onReply(p, g, reply)) holdRepost();
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "hold wait: poll failed (NWP-20261218-04)"); }
    }

    /** The "Open now anyway" tap for (p, g): sends HOLD-OPEN-NOW on HOLD_IO when the action still stands for that member.
     *  OK puts the notice back to its phase; roamd hands the app back and the install path completes as it does today.
     *  This never launches the app. */
    private void holdOpenTap(String p, long g) {
        if (!HW.canOpen(p, g)) {
            android.util.Log.i("NowhereChooser", "hold wait: open now ignored (the wait ended) (NWP-20261218-04)");
            return;
        }
        HOLD_IO.execute(() -> {
            String reply = "";
            try { reply = DaemonSocket.roundTrip("HOLD-OPEN-NOW\n" + p + "\n", 2000); } catch (Throwable ignored) { }
            android.util.Log.i("NowhereChooser", "hold wait: open now -> " + ("OK".equals(reply) ? "OK" : "NONE")
                    + " (NWP-20261218-04)");
            if (HW.opened(p, g, reply)) holdRepost();
        });
    }

    /** Posts the notice again with whatever HW keeps now: updateNotice is the queue renderer's writer. */
    private void holdRepost() {
        String named = qNamed();
        if (named != null) updateNotice(curTitle, named);
    }

    /** The wait on the notice: the phase title, "<bytes> remaining", and from HoldWait.OPEN_AFTER_S the action and its
     *  one-line warning. notify() replaces the notification wholesale, so all four FG_ID writers call this after
     *  applyRoster. With no kept wait for the named member it changes nothing. A throw is logged and never blocks the post. */
    private void applyHoldWait(Notification.Builder b) {
        try {
            FetchQueue.Snapshot q = FQ.snapshot();
            HoldWait.View v = HW.view(q.named);
            if (v == null) return;
            String t = HoldWait.title(friendlyName(v.pkg), q.position, q.total);
            String left = fmtB(v.bytes) + HoldWait.REMAINING;
            StringBuilder big = new StringBuilder(left);
            if (v.action) big.append('\n').append(HoldWait.WARNING);
            CharSequence roster = rosterText();
            if (roster != null) big.append('\n').append(roster);
            b.setContentTitle(t).setContentText(left).setProgress(0, 0, true);
            b.setStyle(new Notification.BigTextStyle().setBigContentTitle(t).bigText(big));
            if (v.action) {
                b.addAction(new Notification.Action.Builder(android.R.drawable.ic_media_play, HoldWait.ACTION,
                        android.app.PendingIntent.getService(this, FG_ID + 3,
                                new Intent(this, UnarchiveService.class).putExtra(EXTRA_HOLD_OPEN, v.pkg)
                                        .putExtra(EXTRA_HOLD_GEN, v.gen),
                                android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT)).build());
            }
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "hold wait: the notice was not changed (NWP-20261218-04)"); }
    }

    @Override
    public void onDestroy() {
        HW.unwatch(); // NWP-20261218-04: the poll ends with the service
        super.onDestroy();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        final int unarchiveId = intent != null ? intent.getIntExtra(EXTRA_ID, -1) : -1;
        final String pkg = intent != null ? intent.getStringExtra(EXTRA_PKG) : null;
        final boolean sweep = intent != null && intent.getBooleanExtra(EXTRA_SWEEP, false);
        final boolean byHand = intent != null && intent.getBooleanExtra(EXTRA_BY_HAND, false);
        final boolean netRekick = intent != null && intent.getBooleanExtra(EXTRA_NET_REKICK, false);
        final boolean resumeSweep = intent != null && intent.getBooleanExtra(EXTRA_RESUME, false);
        final boolean waitingStart = intent != null && intent.getBooleanExtra(EXTRA_WAITING, false);
        final String[] restoredOk = intent != null ? intent.getStringArrayExtra(EXTRA_WAKE) : null;
        final String hold = intent != null ? intent.getStringExtra(EXTRA_HOLD) : null;
        if (hold != null) {
            // NWP-20261203-18: Pause or Stop from the progress notification. The sweep ends after the app in flight, as
            // from the card. A stale action (the sweep ended, or it is held already) does nothing. A pause resumes from
            // Your apps' "Resume installing apps" row. The re-post has no actions; with no work running, the service stops.
            String word = HoldNotice.HOLD_PAUSE.equals(hold) ? HoldNotice.HOLD_PAUSE
                    : HoldNotice.HOLD_STOP.equals(hold) ? HoldNotice.HOLD_STOP : "unknown";
            // NWP-20261223-14: a Pause is recorded on the sweep with the kept name of the app in flight, so the card,
            // this notification and Your apps' row say "Pausing after <app>…" until the sweep pauses.
            if (HoldNotice.offer(SweepJoin.running(), SweepHold.state())) {
                if (HoldNotice.HOLD_PAUSE.equals(hold)) {
                    SweepHold.pause(passCard());
                    long current = LandingLine.Sweep.current();
                    LandingLine.Sweep.requestPause(current, LandingLine.Sweep.inFlightLabel(current));
                    tellCard();
                } else if (HoldNotice.HOLD_STOP.equals(hold)) SweepHold.stop();
            }
            android.util.Log.i("NowhereChooser", "#130 sweep: " + word + " from the notification");
            if (ACTIVE.get() > 0) startForegroundNotice(); else stopSelfSafely();
            return START_NOT_STICKY;
        }
        final String holdOpen = intent != null ? intent.getStringExtra(EXTRA_HOLD_OPEN) : null;
        if (holdOpen != null) {
            // NWP-20261218-04: "Open now anyway" from the install notice. It starts no install: the member it names is
            // already running, and roamd hands that app back once it reads the request.
            holdOpenTap(holdOpen, intent.getLongExtra(EXTRA_HOLD_GEN, -1L));
            if (ACTIVE.get() > 0) startForegroundNotice(); else stopSelfSafely();
            return START_NOT_STICKY;
        }
        startForegroundNotice(); // MUST be immediate (within the FGS start window), before any network work
        // NWP-20261207-04: the failed-apps notice's "Try again"; the start is the by-hand sweep below, nothing else.
        if (intent != null && SweepFailNotice.ACTION_RETRY.equals(intent.getAction()))
            android.util.Log.i("NowhereChooser", "#130 sweep started by hand from the failed-apps notice (NWP-20261207-04)");
        // NWP-20261227-08: the sweep-health notice's Fix; the start is the by-hand sweep below, nothing else.
        if (intent != null && SweepHealth.ACTION_FIX.equals(intent.getAction())) {
            SweepHealth.noteFix(android.os.SystemClock.elapsedRealtime());
            android.util.Log.i("NowhereChooser", "#130 sweep started by hand from the sweep-health notice (NWP-20261227-08)");
        }
        if (sweep) {
            // #130: the auto background-materialise sweep -- no tap, no unarchiveId, no card, no launch.
            ACTIVE.incrementAndGet();
            fetchWakeAcquire(); // NWP-20260901-32: paired with workerDone()
            // NWP-20261201-13: "Install pending apps now" is the user asking for every app now: it ends a pause or a stop.
            if (byHand) SweepHold.clear();
            // NWP-20261208-23: a waiting start takes its ticket here, on the main thread, so before the landing start the
            // gate sends 15 s later; a landing start that came after it refuses its card (Sweep.beginWaiting).
            final long waitTicket = waitingStart ? LandingLine.Sweep.landingTicket() : 0L;
            Thread sw = new Thread(() -> {
                if (waitingStart) {
                    // NWP-20261208-23: the landing card in its waiting state, inside the switch-landing's 15 s. Only the
                    // card: the sweep, the presence snapshot and the rest wait for the start that follows.
                    try { showWaitingCard(waitTicket); }
                    catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 landing card (waiting)", t); }
                    finally { workerDone(); }
                    return;
                }
                if (netRekick) {
                    // NWP-20261112-11 (Q042): the gate's re-kick once the network allows the sweep. Only the sweep:
                    // the presence snapshot, the held-list seed, the phantom reconcile and the restored wake belong to
                    // the switch-landing, and that start already ran them.
                    try { sweepAutoJoined(false); }
                    catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 auto sweep (re-kick)", t); }
                    finally { workerDone(); }
                    return;
                }
                if (resumeSweep) {
                    // NWP-20261201-13: the card's Resume. Only the sweep, as the re-kick above, and not by hand. SweepHold
                    // keeps the card for the next pass, this thread's or the one a join hands to the running sweep.
                    SweepHold.resume();
                    try { sweepAutoJoined(false); }
                    catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 auto sweep (resume)", t); }
                    finally { workerDone(); }
                    return;
                }
                LANDING.set(!byHand);
                // NWP-20261208-23: from here no waiting card is shown (Sweep.beginWaiting); landingEnds() is in the finally below.
                LandingLine.Sweep.landingStarts();
                // NWP-20260821-15: take the SESSION-PRESENCE SNAPSHOT first -- before the sweep materialises
                // anything, and regardless of whether there is anything to sweep. This kick is the one thing that
                // fires on EVERY login/resume switch-landing (kickAutoMaterialise, ~15s after the switch, after
                // login I/O and the PIN arm), and sweepAuto's own "nothing to materialise" early-return happens
                // INSIDE it -- so this is the only spot that reliably observes a settled session for every
                // profile, not just profiles that happen to keep auto-mode apps.
                //
                // Recording it BEFORE the sweep is deliberate: the snapshot must mean "the session had these",
                // not "the sweep raised these". By now provisioning has raised this login's archived
                // placeholders, so an on-demand app counts as present and can never be mistaken at logoff for one
                // the user removed. If a raise is still in flight the app is simply missing from the receipt,
                // which makes it ineligible for the prune -- costing a fix, never an app.
                try { StoreInstaller.snapshotAppSeen(this, ProfileActivity.keepSetPresentNow(this)); }
                catch (Throwable t) { android.util.Log.w("NowhereChooser", "appseen snapshot", t); }
                // NWP-20260912-06: seed the held list here, because this is the one thing that fires on EVERY
                // login/resume switch-landing. Without it a session starts with NO list at all, and the first
                // refresh waits on roamd’s post-seal kick -- which is itself gated on a bare-vault push having
                // written $CLAIMSOUT, so a session whose first vault push is refused would never seed.
                //
                // ⚠ It does NOT make the first seal publish this session’s apps, and an earlier version of
                // this comment claimed it did. roamd reads the held list before the pushes, so the earliest a
                // seal can publish what the seed recorded is the cycle AFTER it.
                try { AppHeld.refresh(this); }
                catch (Throwable t) { android.util.Log.w("NowhereChooser", "appheld seed", t); }
                // NWP-20260904-07: and, with the placeholders raised, reconcile keep lines whose app is gone
                // from PM AND has no code in the store. Own daemon thread: it may wait up to ~30 s for the
                // #apps head to be measured, and that must delay neither the sweep nor the service lifetime --
                // which is also why it gets the APPLICATION context: this service may well have stopped by then.
                try {
                    final android.content.Context app = getApplicationContext();
                    Thread rc = new Thread(() -> ProfileActivity.reconcilePhantomKeepLines(app), "nowhere-phantom-reconcile");
                    rc.setDaemon(true);
                    rc.start();
                } catch (Throwable t) { android.util.Log.w("NowhereChooser", "phantom reconcile start", t); }
                // NWP-20261128-08 (#119, h50 #6): the sign-in reads its skip notice and shows the h48 #5 words. Only on the
                // switch-landing: a by-hand start ("Install pending apps now") must not show it again. Own daemon thread
                // with the APPLICATION context, as the phantom reconcile above: the read may take up to 70 s and must
                // delay neither the sweep nor the service lifetime.
                if (!byHand) {
                    // NWP-20261202-22: the one-time "Finish setting up Google Play" card, once per profile;
                    // PlayFinishActivity.check decides. Its own daemon thread, as the skip notice below.
                    try {
                        final android.content.Context playCtx = getApplicationContext();
                        Thread pf = new Thread(() -> PlayFinishActivity.check(playCtx), "nowhere-play-finish");
                        pf.setDaemon(true);
                        pf.start();
                    } catch (Throwable t) { android.util.Log.w("NowhereChooser", "play finish start", t); }
                    // NWP-20261205-02 (h58 #1): the one line a sign-in shows when its last save left a scope unsaved,
                    // once per sign-in (the user serial). Its own daemon thread, as the skip notice below.
                    try {
                        final android.content.Context lsCtx = getApplicationContext();
                        final String lsSerial = landingSerial();
                        final File lsStamp = new File(getNoBackupFilesDir(), "last-save-line-shown");
                        Thread ls = new Thread(() -> LastSaveNoticeActivity.check(lsCtx, lsSerial, lsStamp), "nowhere-last-save");
                        ls.setDaemon(true);
                        ls.start();
                    } catch (Throwable t) { android.util.Log.w("NowhereChooser", "last save line start", t); }
                    // NWP-20261207-12 (Q106 S6b, O3): the media half of the landing line, once per sign-in (the user
                    // serial), only for a background set over 200 files or 50 MiB. Its own daemon thread: the read may
                    // poll for up to 30 s.
                    try {
                        final android.content.Context mlCtx = getApplicationContext();
                        final String mlSerial = landingSerial();
                        final File mlStamp = new File(getNoBackupFilesDir(), "media-landing-shown");
                        Thread ml = new Thread(() -> MediaLandingNoticeActivity.check(mlCtx, mlSerial, mlStamp), "nowhere-media-landing");
                        ml.setDaemon(true);
                        ml.start();
                    } catch (Throwable t) { android.util.Log.w("NowhereChooser", "media landing line start", t); }
                    // NWP-20261220-04 (2026-11-17 answer 2): the sign-in notice of a discarded app copy, shown once.
                    // Its own daemon thread, as the skip notice below: the read may take up to 70 s.
                    try {
                        final android.content.Context dnCtx = getApplicationContext();
                        Thread dn = new Thread(() -> DiscardNoticeActivity.check(dnCtx), "nowhere-discard-notice");
                        dn.setDaemon(true);
                        dn.start();
                    } catch (Throwable t) { android.util.Log.w("NowhereChooser", "discard notice start", t); }
                    // NWP-20270107-03: the card for a dropped home-screen shortcut that the last save put back, or could not.
                    // Its own daemon thread, as the skip notice below: it waits for the sweep's card decision.
                    try {
                        final android.content.Context hrCtx = getApplicationContext();
                        Thread hr = new Thread(() -> HomeRowsNoticeActivity.check(hrCtx, LandingQueue.DECIDE_MS), "nowhere-home-rows");
                        hr.setDaemon(true);
                        hr.start();
                    } catch (Throwable t) { android.util.Log.w("NowhereChooser", "home rows notice: not started"); }
                    try {
                        final android.content.Context appCtx = getApplicationContext();
                        Thread sn = new Thread(() -> SkipNoticeActivity.check(appCtx), "nowhere-skip-notice");
                        sn.setDaemon(true);
                        sn.start();
                    } catch (Throwable t) { android.util.Log.w("NowhereChooser", "skip notice start", t); }
                }
                // NWP-20261201-06 (h62 #2 (2)): the Play-stack reconcile runs once at every sign-in. Synchronous and before
                // the sweep, so a Play Store raised to Auto is materialised by this same sweep. Only on the switch-landing:
                // a by-hand start is not a sign-in, and the re-kick above returned before this point.
                if (!byHand) {
                    try { ProfileActivity.reconcilePlayStackAtSignIn(this); }
                    catch (Throwable t) { android.util.Log.w("NowhereChooser", "play stack sign-in", t); }
                }
                try { wakeRestored(restoredOk); }
                catch (Throwable t) { android.util.Log.w("NowhereChooser", "wake restored", t); }
                try { sweepAutoJoined(byHand); }
                catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 auto sweep", t); }
                finally {
                    // NWP-20261208-23: a waiting card that no card block took (an early return, a throw, a join) is dropped.
                    // The take comes before landingEnds(): a waiting card shown after it is kept for the next landing start.
                    long left = WAITING_CARD.getAndSet(0);
                    if (left != 0L) { LandingLine.Sweep.drop(left); tellCard(); }
                    LandingLine.Sweep.landingEnds();
                    LandingQueue.decided(0); // NWP-20261208-24: no card decided: free the notices
                    workerDone();
                }
            });
            sw.setDaemon(true);
            sw.start();
            return START_NOT_STICKY;
        }
        // A degenerate start (no pkg, not a sweep) must only turn off the lights when NOBODY is working --
        // stopping unconditionally here has the same clobber shape the -12 refcount exists to prevent.
        if (pkg == null || pkg.isEmpty()) { if (ACTIVE.get() == 0) stopSelfSafely(); return START_NOT_STICKY; }
        ACTIVE.incrementAndGet();
        fetchWakeAcquire(); // NWP-20260901-32: paired with workerDone()
        Thread worker = new Thread(() -> {
            boolean ok = false;
            // NWP-20261122-11 (h51 #1): the tap is remembered in the session until its install ends, so a chooser
            // restart while it waits behind the sweep does not drop it. The tap itself always goes on.
            long s = -1;
            try { s = getSystemService(android.os.UserManager.class).getSerialNumberForUser(android.os.Process.myUserHandle()); }
            catch (Throwable t) { android.util.Log.w("NowhereChooser", "tap memory: no user serial", t); }
            final long tapSerial = s;
            final java.io.File tapFile = TapMemory.file(getFilesDir());
            final boolean mine = LIVE_TAPS.add(pkg);
            try {
                if (!TapMemory.add(tapFile, tapSerial, pkg)) android.util.Log.w("NowhereChooser", "tap memory add failed (NWP-20261122-11)");
                // NWP-20260822-12: enqueue BEFORE materializeAndInstall, i.e. before MAT_LOCK. This is the whole
                // point of the queue and it is easy to get wrong: enqueueing inside the lock would leave a tapped
                // app invisible for exactly as long as it waits behind the #130 sweep -- the interval where the
                // user sees another app's name, concludes the tap missed, and taps again. Its group's remaining
                // members join once materializeLocked resolves them, so the total GROWS from 1 as deps are
                // discovered; that is honest (work genuinely found later) and strictly better than a total that
                // omits the app the user actually asked for. Resolving deps here instead would double-filter
                // against state the sweep can change underneath us, and any dep the second filter dropped would
                // sit in the queue forever with nothing to retire it.
                qEnqueue(java.util.Collections.singletonList(pkg));
                ok = materializeAndInstall(pkg, false);
            } catch (Throwable t) {
                android.util.Log.w("NowhereChooser", "unarchive " + pkg, t);
            } finally {
                // NWP-20261122-11: the install ended, whether it worked or failed: forget the tap.
                if (!TapMemory.remove(tapFile, tapSerial, pkg)) android.util.Log.w("NowhereChooser", "tap memory remove failed (NWP-20261122-11)");
                if (mine) LIVE_TAPS.remove(pkg);
                if (OlderCopy.PLAY.equals(pkg)) PLAY_PAGE_AFTER.set(null); // NWP-20261130-07: a failed install opened no page
                if (!ok && unarchiveId >= 0) {
                    try {
                        // NWP-20261013-33: with no validated network say so, and the platform renders its own
                        // "connect to the internet" dialog instead of a silent failure. Any non-OK status other than
                        // USER_ACTION_NEEDED also returns the icon to its archived state, so the next tap retries
                        // (as GENERIC_ERROR does; to be confirmed on the device).
                        getPackageManager().getPackageInstaller().reportUnarchivalStatus(
                                unarchiveId, unarchivalErrorCode(hasValidatedNetwork(this)), 0, null);
                    } catch (Throwable t) {
                        android.util.Log.w("NowhereChooser", "reportUnarchivalStatus", t);
                    }
                }
                // #204: drop the "Getting <app> ready…" screen. On success the real app has already launched OVER it
                // (materializeAndInstall -> launchApp); on failure nothing opens, so just clear it.
                MaterializingActivity.dismiss();
                workerDone(); // -12: only the LAST worker (tap or sweep) tears down the shared foreground state
            }
        });
        worker.setDaemon(true);
        worker.start();
        return START_NOT_STICKY;
    }

    private void startForegroundNotice() {
        try {
            NotificationManager nm = getSystemService(NotificationManager.class);
            if (nm != null) {
                NotificationChannel ch = new NotificationChannel(
                        CHANNEL, "App downloads", NotificationManager.IMPORTANCE_LOW);
                ch.setDescription("Downloading an on-demand app you opened");
                nm.createNotificationChannel(ch);
            }
            // NWP-20260901-04: this is the THIRD writer of FG_ID, and it fires on EVERY onStartCommand -- so a
            // second tap during a live download re-posted the generic "Getting your app" / "Downloading…" over
            // a notification that was naming a real app with real byte figures, throwing both away. It must
            // still be immediate and unconditional (the FGS start window), so it re-states what is already on
            // screen rather than skipping: title, byte line and determinate bar when a batch is already running.
            String bPkg;
            bPkg = FQ.current();
            long[] bt = ACTIVE.get() > 0 ? bytesFor(bPkg) : null;
            CharSequence t = ACTIVE.get() > 0 ? curTitle : "Getting your app";
            Notification.Builder nb = new Notification.Builder(this, CHANNEL)
                    .setSmallIcon(android.R.drawable.stat_sys_download)
                    .setContentTitle(t)
                    .setOngoing(true)
                    .setShowWhen(false);
            if (bt != null) {
                String bytes = fmtB(bt[0]) + " of " + fmtB(bt[1]);
                nb.setContentText(bytes).setProgress(1000, (int) (bt[0] * 1000 / bt[1]), false);
                applyRoster(nb, t, bytes);
                applyHoldWait(nb);
            } else {
                nb.setContentText(ACTIVE.get() > 0 ? null : "Downloading…")
                  .setProgress(0, 0, true); // indeterminate until materializeAndInstall knows the item count
                applyRoster(nb, t, null);
                applyHoldWait(nb);
            }
            applyHoldActions(nb);
            applyPausingLine(nb, t, bt != null ? fmtB(bt[0]) + " of " + fmtB(bt[1]) : null);
            applyReopen(nb);
            startForeground(FG_ID, nb.build(), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "startForeground unarchive", t);
        }
    }

    /** The current notification title -- "Downloading <app> (n of m)…" -- set at each member's start, reused by
     *  the byte-progress frames so the position framing survives while the bar moves. (#84, Chester's spec:
     *  "it should still say installing 0 out of 3 ... but the progress bar should show exactly where the
     *  install is for the 1st app".) */
    private volatile CharSequence curTitle = "Downloading…";

    /** NWP-20260901-04 (found reviewing the first cut of this slice): the LAST byte frame, KEYED TO THE PACKAGE
     *  IT DESCRIBES.
     *
     *  `nm.notify(FG_ID, …)` replaces the notification WHOLESALE -- there is no per-field merge -- so every
     *  writer must re-supply everything it wants kept. Fixing only `updateNoticeBytes` fixed one of THREE
     *  writers: `updateNotice` (the queue renderer) and `startForegroundNotice` both re-posted with no byte text
     *  and an indeterminate bar, blanking the very figures this slice exists to protect.
     *
     *  ⚠ THAT IS A NORMAL PATH, NOT A CORNER. Two `qEnqueue` call sites run deliberately OUTSIDE `MAT_LOCK`
     *  while another member is downloading (the tap worker and `sweepAuto`), so a second tap during a big fetch
     *  hits it every time. While bytes are flowing the blank lasts only until the next frame, but once the
     *  member reaches `updateNoticePhase("Installing")` NOTHING re-posts -- `installApks` has no progress stream
     *  -- so it lasts the whole dexopt window, "tens of seconds for a big app" by this file's own reckoning.
     *
     *  ⚠ KEYED, NOT MERELY CLEARED AT qStart. Between `qFinish(A)` and `qStart(B)` the renderer ALREADY names B
     *  (renderQueue's no-current fallback picks the first pending), so a cache cleared only at qStart
     *  would print A's byte figures under B's name. That is worse than the bug being fixed: a blank line is
     *  visibly missing, whereas wrong numbers under the right name look entirely correct. */
    private volatile String bytesPkg = null;
    private volatile long bytesDone = 0, bytesTotal = 0;

    /** {done, total} iff the cached frame belongs to <pkg> and is renderable; null otherwise.
     *
     *  The re-read of bytesPkg at the end is the point of the method: reading pkg, then done/total, lets a frame
     *  for a DIFFERENT package land in between and hand back its numbers under this package's name. Re-checking
     *  turns that race into a skipped tick -- the next frame or queue mutation repaints a few hundred ms later,
     *  which nobody can see, and no reader is ever shown another app's bytes. */
    private long[] bytesFor(String pkg) {
        if (pkg == null) return null;
        String bp = bytesPkg;
        long d = bytesDone, t = bytesTotal;
        if (bp == null || !bp.equals(pkg) || bytesPkg != bp) return null;
        if (t <= 0 || d < 0 || d > t) return null;
        return new long[] { d, t };
    }

    /** NWP-20260901-04 (review): the phase verb, so a queue mutation cannot silently revert it.
     *
     *  `renderQueue` recomposes the title from scratch with a hardcoded "Downloading "/"Waiting for ", so an
     *  enqueue arriving during dexopt turned "Installing Ring (2 of 3)…" back into "Downloading Ring (2 of 4)…"
     *  -- mislabelling the exact beat that DIA-20260813-16's verb swap exists to name, with no self-heal until
     *  the next member boundary. Set by updateNoticePhase, cleared when a new member starts. */
    private volatile String curVerb = null;

    /** NWP-20260822-12: add a producer's whole set to the outstanding queue and render it at once. Called
     *  BEFORE any work, which is the whole point -- it is what makes a tapped app visible while it waits behind
     *  the sweep. ~~Already-queued and already-done members are ignored (LinkedHashSet), so a tap for something
     *  the sweep is already carrying does not double-count it.~~ (Superseded by NWP-20261210-20: the set never
     *  held the done members, so a finished app queued again was counted twice. In FetchQueue a finished member
     *  is ignored, and an already-queued one gains a holder, so each producer takes back only its own claim.) */
    private void qEnqueue(java.util.List<String> pkgs) {
        if (pkgs == null || pkgs.isEmpty()) return;
        FQ.enqueue(pkgs);
        renderQueue();
    }

    /** NWP-20261210-20: the batch's key, the landing card's sweep id (0: none). The Resume of a paused card gives the
     *  same id, so the batch keeps the apps that card already finished and its total. */
    private void qBatch(long card) {
        FQ.batch(card);
        renderQueue();
    }

    /** This member is now actually running -- it becomes the named one. */
    private void qStart(String pkg) {
        // NWP-20260901-04: a new member owns the surface -- drop the previous one's byte frame and phase verb.
        // Clearing the KEY first is what makes the cache safe to read concurrently (see bytesFor).
        bytesPkg = null; bytesDone = 0; bytesTotal = 0; curVerb = null;
        HW.start(pkg); // NWP-20261218-04: a new member, a new generation; the previous member's wait is gone
        FQ.start(pkg);
        renderQueue();
        holdWatch();
    }

    /** This member is finished (installed, already-whole, or failed -- all three leave the queue, or the
     *  denominator would stall at a number that never comes down). */
    private void qFinish(String pkg) {
        HW.finish(pkg); // NWP-20261218-04: the member's wait ends with it
        FQ.finish(pkg);
        renderQueue();
    }

    /** Abandon members that will never run -- the fail-fast abort drops the rest of a group. Without this the
     *  total keeps counting apps that are not coming, which is failure (c) in a different disguise.
     *  NWP-20261210-20: a release takes back ONE holder per member, the caller's own claim, so a member another
     *  producer still holds stays counted. An empty list still ends a batch that has nothing pending. */
    private void qDrop(java.util.Collection<String> pkgs) {
        FQ.release(pkgs);
        renderQueue();
    }

    /** NWP-20261210-25: the app the notification names: the running member, else the first pending app, else null.
     *  It reads the same {@link FetchQueue.Snapshot#named} renderQueue names as {@code cur}, so the card and the
     *  notification cannot name two apps (FetchQueue replaced the Q_* fields in NWP-20261210-20). */
    private String qNamed() {
        return FQ.snapshot().named;
    }

    /** Compose the title (and the expanded roster) from the QUEUE rather than from any one caller's loop.
     *  The collapsed line keeps the "(n of m)" position the byte frames reuse; the expanded view lists what is
     *  still coming BY NAME, which is the literal thing that was missing -- a user with two producers running
     *  could not see both. */
    private void renderQueue() {
        final FetchQueue.Snapshot q = FQ.snapshot(); // NWP-20261210-20: one read for the count, the name and the verb
        final String cur = q.named;
        final int pos = q.position, total = q.total;
        final java.util.List<String> rest = new ArrayList<>(q.rest);
        if (cur == null) return; // nothing outstanding; the finishing worker tears the notice down
        // NWP-20260901-04: honour a phase verb already in effect ("Installing", "Setting up") instead of
        // recomposing the title back to "Downloading". Only the CURRENT member's verb applies -- qStart clears
        // it -- so a queue mutation can never carry a previous member's beat onto a new name.
        String cv = curVerb;
        String verb = cv != null ? cv + " " : (q.current == null ? "Waiting for " : "Downloading ");
        curTitle = verb + friendlyName(cur) + (total > 1 ? " (" + pos + " of " + total + ")" : "") + "…";
        queueRoster = rest;
        updateNotice(curTitle, cur);
    }

    /** The names still outstanding behind the current one, for the expanded notification. */
    private volatile java.util.List<String> queueRoster = new ArrayList<>();

    /** "Also coming: Notally, AliExpress" -- empty when the current member is the only one left. */
    private CharSequence rosterText() {
        java.util.List<String> r = queueRoster;
        if (r == null || r.isEmpty()) return null;
        StringBuilder sb = new StringBuilder("Also coming: ");
        for (int i = 0; i < r.size(); i++) {
            if (i > 0) sb.append(", ");
            sb.append(friendlyName(r.get(i)));
        }
        return sb;
    }

    /** Update the FGS notification at a MEMBER BOUNDARY: the title carries the "(n of m)" position, the bar
     *  spins (indeterminate) -- honest for the stretch where the op is QUEUED behind the daemon's worker (can be
     *  minutes behind a seal round) and no bytes are moving yet. The moment the daemon's PROG stream delivers
     *  the first byte frame, updateNoticeBytes flips the bar determinate. Re-notifying FG_ID updates the same
     *  notification startForeground posted. Best-effort. */
    private void updateNotice(CharSequence title, String pkg) {
        curTitle = title;
        try {
            NotificationManager nm = getSystemService(NotificationManager.class);
            if (nm == null) return;
            // NWP-20260901-04: CARRY the current member's byte frame if one exists. This method runs on every
            // queue mutation, NOT only at a member boundary -- two qEnqueue sites fire while a member is
            // downloading -- and a notify() replaces the notification wholesale, so without this a second tap
            // blanked the size and reset the bar. Null during the genuine boundaries (first frame not yet in,
            // or a phase beat that cleared it), which is where the indeterminate bar is the honest answer.
            long[] bt = bytesFor(pkg);
            String bytes = bt != null ? fmtB(bt[0]) + " of " + fmtB(bt[1]) : null;
            Notification.Builder b = new Notification.Builder(this, CHANNEL)
                    .setSmallIcon(android.R.drawable.stat_sys_download)
                    .setContentTitle(title).setOngoing(true).setShowWhen(false);
            if (bt != null) {
                b.setContentText(bytes).setProgress(1000, (int) (bt[0] * 1000 / bt[1]), false);
            } else {
                b.setProgress(0, 0, true);
            }
            applyRoster(b, title, bytes);
            applyHoldWait(b);
            applyHoldActions(b);
            applyPausingLine(b, title, bytes);
            applyReopen(b);
            nm.notify(FG_ID, b.build());
        } catch (Throwable ignore) {}
    }

    /** NWP-20260822-12: hang the outstanding roster off the EXPANDED view. The collapsed line is left alone --
     *  its contentText is where the byte figures live (#84) and they must not be displaced -- so this adds the
     *  "what else is coming" answer without taking away the "how far is this one" answer.
     *
     *  NWP-20260901-04: that reasoning was right about the COLLAPSED line and wrong about the EXPANDED one, and
     *  the expanded one is where a user watching a download actually looks. BigTextStyle's bigText REPLACES the
     *  text area of the expanded view -- it does not append to contentText -- so a roster-only bigText displaced
     *  the very byte figures the comment above set out to protect.
     *
     *  THE EVIDENCE FOR THAT PLATFORM CLAIM, since asserting it bare is exactly what the -12 comment did: this
     *  tree already depends on it in shipped, device-proven code. ChooserActivity.postMediaNotice builds
     *  `bigText(body + "\n\n" + advisory)` -- it DUPLICATES its body line into bigText rather than relying on
     *  contentText showing alongside, and its byte figures do survive expansion in the field.
     *
     *  Chester reported (2026-09-01) that with several apps materialising, only the LAST one showed a download
     *  size. This is the LEADING EXPLANATION for that, not a confirmed observation of it: the last member is the
     *  only one whose rosterText() returns null, so it is the only one that gets no style and falls back to
     *  contentText -- which fits exactly. It is not instrumented, and a second reading survives (that he was
     *  watching the COLLAPSED line, where the blanking fixed below is the cause instead). Both are addressed;
     *  the device step in the PR is what promotes either from explanation to fact.
     *
     *  Fix: bigText carries BOTH, current line first. `bodyLine` is the body text the CALLER is posting -- the
     *  byte figures during a download -- or null for the beats that deliberately post none.
     */
    private void applyRoster(Notification.Builder b, CharSequence title, CharSequence bodyLine) {
        CharSequence roster = rosterText();
        boolean hasBody = bodyLine != null && bodyLine.length() > 0;
        // Nothing to add: no roster, and the caller posted no body text. Leave the default style rather than
        // style an empty string -- there is nothing here for an expanded view to show either way.
        if (roster == null && !hasBody) return;
        CharSequence big = roster == null ? bodyLine
                : hasBody ? new StringBuilder(bodyLine).append('\n').append(roster)
                : roster;
        try {
            b.setStyle(new Notification.BigTextStyle().setBigContentTitle(title).bigText(big));
        } catch (Throwable ignore) {}
    }

    /** NWP-20261203-18: Pause and Stop on the progress notification while a sweep runs and nothing holds it, so the
     *  sweep can be held with the landing card closed. notify() replaces the notification wholesale, so all four FG_ID
     *  writers call this. The request codes keep the two PendingIntents apart: filterEquals ignores extras. A throw is
     *  logged and never blocks the post. */
    private void applyHoldActions(Notification.Builder b) {
        try {
            if (!HoldNotice.offer(SweepJoin.running(), SweepHold.state())) return;
            b.addAction(new Notification.Action.Builder(android.R.drawable.ic_media_pause, LandingLine.PAUSE,
                    android.app.PendingIntent.getService(this, FG_ID + 1,
                            new Intent(this, UnarchiveService.class).putExtra(EXTRA_HOLD, HoldNotice.HOLD_PAUSE),
                            android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT)).build());
            b.addAction(new Notification.Action.Builder(android.R.drawable.ic_menu_close_clear_cancel, LandingLine.STOP,
                    android.app.PendingIntent.getService(this, FG_ID + 2,
                            new Intent(this, UnarchiveService.class).putExtra(EXTRA_HOLD, HoldNotice.HOLD_STOP),
                            android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT)).build());
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: hold actions", t); }
    }

    /** NWP-20261223-14 (backlog "Pause on the Auto sweep's card, notification and Your apps row says nothing until the
     *  app in flight finishes ..."): while a Pause waits for the app in flight, the notification says so. HoldNotice.line
     *  gives the sweep's recorded pausing line, or "Pausing…" for a sweep with no card. It becomes the collapsed text and
     *  the first line of the expanded text, over {@code body} (the caller's byte line, or null) and the roster. It runs
     *  after applyRoster and applyHoldWait, so neither overwrites it. notify() replaces the notification wholesale, so
     *  all four FG_ID writers call this, beside applyHoldActions. A throw never blocks the post. */
    private void applyPausingLine(Notification.Builder b, CharSequence title, CharSequence body) {
        try {
            String line = HoldNotice.line(SweepJoin.running(), SweepHold.state(),
                    LandingLine.Sweep.pausingLine(LandingLine.Sweep.current()));
            if (line == null) return;
            StringBuilder big = new StringBuilder(line);
            if (body != null && body.length() > 0) big.append('\n').append(body);
            CharSequence roster = rosterText();
            if (roster != null) big.append('\n').append(roster);
            b.setContentText(line);
            b.setStyle(new Notification.BigTextStyle().setBigContentTitle(title).bigText(big));
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: the pausing line was not set"); }
    }

    /** NWP-20261211-20 (Chester, 2026-11-20): a tap on the progress notification brings the Auto sweep's card back
     *  after Got it closed it. Only while a card sweep is current (LandingLine.Sweep.current(): begun, waiting or
     *  paused, not ended). The intent carries no sweep id and no rows: the card reads the record at the tap, so a
     *  notification posted earlier never reopens a stale card. notify() replaces the notification wholesale, so all four
     *  FG_ID writers call this, beside applyHoldActions. LandingNoticeActivity is not exported; this PendingIntent is the
     *  chooser's own. A throw is logged and never blocks the post. */
    private void applyReopen(Notification.Builder b) {
        try {
            if (LandingLine.Sweep.current() == 0) return;
            b.setContentIntent(android.app.PendingIntent.getActivity(this, LandingLine.REOPEN_REQUEST,
                    new Intent(this, LandingNoticeActivity.class).putExtra(LandingNoticeActivity.EXTRA_REOPEN, true)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT));
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: the card reopen intent was not set"); }
    }

    /** #84 (DIA-20260813-15): DURING a member -- a determinate bar + byte text from the daemon's streamed
     *  "PROG" frames (restoreAppCode's per-chunk writeProg, real bytes). The title keeps the member's
     *  "(n of m)" position; the bar and "12 MB of 402 MB" line are exactly where THIS app's download is. */
    private void updateNoticeBytes(String pkg, long doneB, long totalB) {
        stepProgress(); // NWP-20261203-03: each PROG frame is progress of the step in flight
        if (totalB <= 0) return;
        // NWP-20260901-04: publish the frame for the OTHER writers to carry. The KEY is written LAST so a
        // concurrent reader that sees the new package also sees its numbers, never the previous package's.
        bytesDone = doneB; bytesTotal = totalB; bytesPkg = pkg;
        try {
            NotificationManager nm = getSystemService(NotificationManager.class);
            if (nm == null) return;
            int max = (int) Math.min(Integer.MAX_VALUE, totalB / 1024); // KB units keep a 2GB APK inside int
            int cur = (int) Math.min((long) max, doneB / 1024);
            // NWP-20260901-04: the byte line goes to BOTH views -- contentText for the collapsed one, and
            // through applyRoster into bigText for the expanded one, where the roster used to displace it.
            String bytes = fmtB(doneB) + " of " + fmtB(totalB);
            CharSequence t = curTitle; // read the volatile ONCE: the two views must not name different positions
            Notification.Builder b = new Notification.Builder(this, CHANNEL)
                    .setSmallIcon(android.R.drawable.stat_sys_download)
                    .setContentTitle(t).setOngoing(true).setShowWhen(false)
                    .setContentText(bytes)
                    .setProgress(max, cur, false);
            applyRoster(b, t, bytes);
            applyHoldWait(b);
            applyHoldActions(b);
            applyPausingLine(b, t, bytes);
            applyReopen(b);
            nm.notify(FG_ID, b.build());
        } catch (Throwable ignore) {}
    }

    /** #84 follow-up (DIA-20260813-16): the post-download beats -- PackageInstaller session write, the PM
     *  commit (dexopt: tens of seconds for a big app), and the data restore -- have NO byte feed, but they are
     *  long, and the bar used to sit FULL under a "Downloading" title for all of them, which reads as stuck
     *  (Chester: "during installation, feels like its stuck"). There is no honest progress to show for a PM
     *  commit, so don't fake one: swap the title's leading verb ("Installing <app> (n of m)…", then
     *  "Setting up <app> (n of m)…") and spin. Naming the phase is the #113 principle with no numbers. */
    private void updateNoticePhase(String verb) {
        String t = String.valueOf(curTitle).replaceFirst("^\\S+", verb);
        curTitle = t;
        // NWP-20260901-04: RETIRE the byte frame as we leave the download, and remember the verb.
        //   * clearing the frame is what keeps a concurrent queue mutation from re-showing a FULL determinate
        //     bar under "Installing" -- the exact "feels like its stuck" reading DIA-20260813-16 removed;
        //   * remembering the verb is what keeps that mutation from recomposing the title back to "Downloading".
        // Both are the same failure in different clothes: renderQueue rebuilds the notification from scratch.
        bytesPkg = null; bytesDone = 0; bytesTotal = 0;
        curVerb = verb;
        try {
            NotificationManager nm = getSystemService(NotificationManager.class);
            if (nm == null) return;
            Notification.Builder b = new Notification.Builder(this, CHANNEL)
                    .setSmallIcon(android.R.drawable.stat_sys_download)
                    .setContentTitle(t).setOngoing(true).setShowWhen(false)
                    .setProgress(0, 0, true);
            // No honest number exists for a PM commit, so no body line -- the beat is named in the title.
            applyRoster(b, t, null);
            applyHoldWait(b);
            applyHoldActions(b);
            applyPausingLine(b, t, null);
            applyReopen(b);
            nm.notify(FG_ID, b.build());
        } catch (Throwable ignore) {}
    }

    /** Bytes -> one-unit human figure (mirrors ProfileActivity.fmtBytes; duplicated to keep this service
     *  free-standing): 862 KB, 4.2 MB, 145 MB, 1.3 GB. */
    private static String fmtB(long b) {
        if (b < 0) b = 0;
        if (b < 1024 * 1024) return Math.max(1, b / 1024) + " KB";
        double mb = b / (1024.0 * 1024.0);
        if (Math.round(mb * 10) < 100) return String.format(java.util.Locale.US, "%.1f MB", mb);
        if (Math.round(mb) < 1024) return Math.round(mb) + " MB";
        return String.format(java.util.Locale.US, "%.1f GB", mb / 1024.0);
    }

    /** A human name for a materialising package for the progress UI: the installed / archived label if resolvable,
     *  else a friendly name for the known launcher-less Play providers, else the package name. */
    private CharSequence friendlyName(String pkg) {
        try {
            android.content.pm.ApplicationInfo ai = getPackageManager().getApplicationInfo(pkg, 0);
            CharSequence l = getPackageManager().getApplicationLabel(ai);
            if (l != null && l.length() > 0) return l;
        } catch (Throwable ignore) {}
        CharSequence al = archivedLabel(pkg);
        if (al != null && al.length() > 0) return al;
        if ("com.google.android.gms".equals(pkg)) return "Play Services";
        if ("com.google.android.gsf".equals(pkg)) return "Google Services Framework";
        return pkg;
    }

    private void stopSelfSafely() {
        // NWP-20260822-12: the queue is STATIC (it must outlive individual start commands so a tap and the sweep
        // share one count), so it has to be reset when the last worker leaves -- otherwise anything still pending
        // when the service dies mid-work, e.g. a group abandoned by a crash rather than the fail-fast abort,
        // inflates the NEXT batch's denominator for the rest of the session. Only reached via workerDone() with
        // the refcount at zero, so there is no live worker whose member this could drop.
        // NWP-20261210-20: the remembered batch survives the clear, because the service stops between a Pause and its Resume.
        FQ.clear();
        try { stopForeground(Service.STOP_FOREGROUND_REMOVE); } catch (Throwable ignore) {}
        try { stopSelf(); } catch (Throwable ignore) {}
    }

    /** True iff pkg is present IN THIS USER with real code, i.e. already usable as a dependency.
     *
     *  flags=0 is deliberate and load-bearing: it matches NEITHER an archived placeholder NOR another user's
     *  copy, so both throw NameNotFoundException and count as not-installed. That is device-proven in this
     *  tree -- ProfileActivity's keptFlags exists precisely because "resolving with flags=0 threw
     *  NameNotFoundException for an archived pkg", and ReArchiveReceiver depends on the same throw.
     *  DO NOT widen these flags to match the kept-apps screens: an archived record that resolved would read
     *  as installed, every dep would be skipped, and the entry point would open on a dead stack with no
     *  failed dep for fail-fast to catch. The sourceDir test is belt-and-braces for any future build where
     *  the lookup starts resolving. Any lookup failure counts as not-installed, so the caller fetches --
     *  the safe direction, since a redundant fetch costs time while a wrongly skipped dep costs the stack. */
    private boolean hasInstalledCode(String pkg) { return hasInstalledCode(this, pkg); }
    /** NWP-20261005-02: static so pendingAutoApps (and through it the "Install pending apps" row) applies the SAME
     *  test as the sweep -- the warning above about widening the flags binds both. */
    static boolean hasInstalledCode(android.content.Context ctx, String pkg) {
        try {
            android.content.pm.ApplicationInfo ai = ctx.getPackageManager().getApplicationInfo(pkg, 0);
            return ai != null && ai.sourceDir != null && !ai.sourceDir.isEmpty();
        } catch (Throwable t) {
            return false;
        }
    }

    /** NWP-20261202-38: the install a restore belongs to (OdRestoreOnce): PackageInfo.lastUpdateTime, the moment of the
     *  materialise or of an installer's update (ReArchiveReceiver reads the same field). -1 when it cannot be read,
     *  and OdRestoreOnce then always sends. */
    static long installStamp(android.content.Context ctx, String pkg) {
        try {
            return ctx.getPackageManager().getPackageInfo(pkg, 0).lastUpdateTime;
        } catch (Throwable t) {
            return -1L;
        }
    }

    /** NWP-20261005-14: the apps woken after a sweep restore. Messaging, by what the package declares rather than a
     *  name list alone: a launcher activity in CATEGORY_APP_MESSAGING (the category Android's "messaging app" picker
     *  uses), or a handler for SENDTO smsto:/sms: (how an app offers itself to message a number). The list covers the
     *  common chat apps that declare neither. Any lookup failure means "not messaging": the cost of a miss is the
     *  pre-slice behaviour (silent until opened), and the cost of a false hit is running an app's code unasked. */
    private static final java.util.Set<String> KNOWN_MESSAGING = new java.util.HashSet<>(java.util.Arrays.asList(
            "com.whatsapp", "com.whatsapp.w4b", "org.thoughtcrime.securesms", "org.telegram.messenger",
            "org.telegram.messenger.web", "org.thunderdog.challegram", "com.facebook.orca", "com.discord",
            "com.Slack", "im.vector.app", "ch.threema.app", "ch.threema.app.libre", "com.wire",
            "network.loki.messenger", "com.viber.voip", "jp.naver.line.android", "com.kakao.talk",
            "com.tencent.mm", "com.google.android.apps.messaging",
            "com.microsoft.teams", "chat.simplex.app", "im.molly.app", "eu.siacs.conversations", "com.skype.raider"));

    static boolean isMessagingApp(android.content.Context ctx, String pkg) {
        if (KNOWN_MESSAGING.contains(pkg)) return true;
        try {
            android.content.pm.PackageManager pm = ctx.getPackageManager();
            Intent cat = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_APP_MESSAGING).setPackage(pkg);
            if (!pm.queryIntentActivities(cat, 0).isEmpty()) return true;
            for (String scheme : new String[] {"smsto", "sms"}) {
                Intent to = new Intent(Intent.ACTION_SENDTO, android.net.Uri.parse(scheme + ":0")).setPackage(pkg);
                if (!pm.queryIntentActivities(to, 0).isEmpty()) return true;
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "isMessagingApp " + pkg, t);
        }
        return false;
    }

    /** NWP-20261005-14: take pkg out of the stopped state in THIS user, so push messages reach it before it is
     *  opened. IPackageManager.setPackageStoppedState is hidden; the chooser holds the permission it checks
     *  (CHANGE_COMPONENT_ENABLED_STATE, granted -- frankel 0.5.42) and reaches hidden APIs by reflection elsewhere
     *  (GosState). It starts nothing: the app runs only when something is delivered to it. Read back from the public
     *  ApplicationInfo.FLAG_STOPPED and logged either way, so a build where this silently fails says so. */
    static void unstop(android.content.Context ctx, String pkg) {
        try {
            Object ipm = Class.forName("android.app.ActivityThread").getMethod("getPackageManager").invoke(null);
            int userId = (Integer) android.os.UserHandle.class.getMethod("myUserId").invoke(null);
            ipm.getClass().getMethod("setPackageStoppedState", String.class, boolean.class, int.class)
                    .invoke(ipm, pkg, false, userId);
            boolean stopped = (ctx.getPackageManager().getApplicationInfo(pkg, 0).flags
                    & android.content.pm.ApplicationInfo.FLAG_STOPPED) != 0;
            android.util.Log.i("NowhereChooser", "#130 sweep " + pkg + ": woken for notifications -> stopped=" + stopped
                    + " (NWP-20261005-14, NWP-20261012-06)");
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "#130 sweep " + pkg + ": wake failed (NWP-20261005-14)", t);
        }
    }

    /** NWP-20261012-06: whether a restored pkg is taken out of the stopped state -- the user's "Wake for
     *  notifications" choice in Your apps when there is one (nowhere-appwake), else the messaging rule above.
     *  ⚠ KNOWN RESIDUAL (not a decision): for an ARCHIVED placeholder the messaging rule can only use
     *  KNOWN_MESSAGING -- a placeholder has no activities or intent filters for PackageManager to query. So a
     *  not-yet-downloaded messaging app outside that list shows its Your apps check UNCHECKED, yet the sweep still
     *  wakes it after the install, because by then the full rule applies; once it is installed the row's default
     *  shows checked. Until then the check and the outcome disagree for that app. A tap on the check is kept and
     *  ends the disagreement. */
    static boolean wakeOnRestore(android.content.Context ctx, String pkg) {
        return KeepOrder.wakeFor(StoreInstaller.wakeOverrides(ctx), pkg, () -> isMessagingApp(ctx, pkg));
    }

    /** NWP-20261012-06: the Keep-installed half of the wake. The gate installs those apps at login, in user 0's
     *  process, and cannot read this profile's nowhere-appwake (it is in THIS user's files dir) -- so it hands over
     *  the packages whose RESTORE-ODDATA it saw answer OK, and they are woken here, in the roamed user, on the same
     *  rule and only after the same confirmed restore as the sweep's. An app already running (not stopped) is left
     *  alone; one with no code here (uninstalled since) is skipped. Every package handed over is first recorded in
     *  nowhere-installed-restored, so a later tap on its Your apps check knows its data is back too. */
    private void wakeRestored(String[] pkgs) {
        if (pkgs == null) return;
        for (String pkg : pkgs) {
            if (pkg == null || pkg.isEmpty()) continue;
            markInstalledRestored(this, pkg);
            if (!hasInstalledCode(this, pkg)) continue;
            try {
                boolean stopped = (getPackageManager().getApplicationInfo(pkg, 0).flags
                        & android.content.pm.ApplicationInfo.FLAG_STOPPED) != 0;
                if (stopped && wakeOnRestore(this, pkg)) unstop(this, pkg);
            } catch (Throwable t) {
                android.util.Log.w("NowhereChooser", "wake restored " + pkg, t);
            }
        }
    }

    /** NWP-20261012-06: the Keep-installed twin of nowhere-od-restored -- the gate's login RESTORE-ODDATA for pkg
     *  answered OK THIS session. A separate file, deliberately: markOdRestored also tells SmsRoleRoam the app has
     *  materialised, which a Keep-installed restore must not. Like nowhere-od-restored it lives in the CE dir, so it
     *  would ride the seal into the next session; roamd removes it at roam-in beside that marker. */
    static final String INSTALLED_RESTORED = "nowhere-installed-restored";

    static void markInstalledRestored(android.content.Context ctx, String pkg) {
        if (installedRestored(ctx, pkg)) return;
        try (java.io.FileWriter w = new java.io.FileWriter(new File(ctx.getFilesDir(), INSTALLED_RESTORED), true)) {
            w.write(pkg + "\n");
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "markInstalledRestored " + pkg, t);
        }
    }

    static boolean installedRestored(android.content.Context ctx, String pkg) {
        try (java.io.BufferedReader br = new java.io.BufferedReader(
                new java.io.FileReader(new File(ctx.getFilesDir(), INSTALLED_RESTORED)))) {
            String l;
            while ((l = br.readLine()) != null) if (pkg.equals(l.trim())) return true;
        } catch (Throwable ignore) {}
        return false;
    }

    /** Record that pkg's RESTORE-ODDATA came back OK -- its held CE/DE data really moved back, and roamd ran
     *  grant_perms_for + keystore_register and, for the account member, wait_acct_authenticator + acct_reload
     *  + the checkin kick. Deliberately NOT the same state as nowhere-od-materialised, which is written
     *  BEFORE the restore round-trip and therefore records only the INSTALL. roamd clears this at roam-in
     *  alongside that marker, so it can never ride the seal into a new session and skip a fresh restore. */
    private void markOdRestored(String pkg) { markOdRestored(this, pkg); }
    /** NWP-20260903-11: static so AppInstallReceiver (the install-heal) records the same fact in the same
     *  file -- two writers of one marker must share one implementation or they will drift. */
    static void markOdRestored(android.content.Context ctx, String pkg) {
        try (java.io.FileWriter w = new java.io.FileWriter(new File(ctx.getFilesDir(), "nowhere-od-restored"), true)) {
            w.write(pkg + "\n");
        } catch (Throwable ignore) {}
        // NWP-20261130-03: an app suspended until its data landed opens now, before any launch below this call.
        OdDataBarrierHost.afterReply(ctx, pkg, "OK");
        // NWP-20261010-13: the profile's SMS app may have been waiting for exactly this app to materialise.
        SmsRoleRoam.onMaterialised(ctx, pkg);
        DefaultRoleRoam.onMaterialised(ctx, pkg); // NWP-20261202-05: and any default app the profile chose
    }

    private boolean odRestored(String pkg) { return odRestored(this, pkg); }
    static boolean odRestored(android.content.Context ctx, String pkg) {
        try (java.io.BufferedReader br = new java.io.BufferedReader(
                new java.io.FileReader(new File(ctx.getFilesDir(), "nowhere-od-restored")))) {
            String l;
            while ((l = br.readLine()) != null) if (pkg.equals(l.trim())) return true;
        } catch (Throwable ignore) {}
        return false;
    }

    /** #204: the app's label read from the STILL-ARCHIVED package (the read-side inverse of installArchivedPlaceholder,
     *  same as "Your apps"). Must be called BEFORE installApks -- once installed, getArchivedPackage no longer resolves.
     *  Returns null on a miss (showMaterializing then uses generic wording). */
    private CharSequence archivedLabel(String pkg) {
        try {
            android.content.pm.ArchivedPackageInfo ai = getPackageManager().getArchivedPackage(pkg);
            if (ai != null && ai.getLauncherActivities() != null && !ai.getLauncherActivities().isEmpty())
                return ai.getLauncherActivities().get(0).getLabel();
        } catch (Throwable ignore) {}
        return null;
    }

    /** #204 (DIA-20260726-08): float a "Getting <app> ready…" screen over the launcher for the POST-INSTALL beat
     *  (data/perms restore + launch), so the stretch before the app opens doesn't read as "the app didn't open".
     *  Called AFTER installApks -- i.e. after the framework's unarchive is complete and its progress ring on the icon
     *  has gone away -- so the card NEVER overlaps the ring (the ring covers download + install; the card covers only
     *  what follows). The label is captured pre-install (getArchivedPackage stops resolving once installed). The
     *  unarchive broadcast grants this FGS a temporary activity-start allowlist, so the startActivity is permitted. */
    private void showMaterializing(CharSequence label) {
        try {
            Intent li = new Intent(this, MaterializingActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION);
            if (label != null && label.length() > 0) li.putExtra(MaterializingActivity.EXTRA_LABEL, label);
            startActivity(li);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "showMaterializing", t);
        }
    }

    /** #130: the auto background-materialise sweep. Works through the AUTO keep-set serially with the same
     *  materialise flow the tap uses (deps ride along inside materializeAndInstall), quiet: no card, no launch,
     *  no unarchival report. Per-item non-fatal -- one failed download must not stop the rest (unlike the
     *  fail-fast INSIDE a single materialise, which protects an entry point from installing over a broken dep
     *  stack). A pkg with neither a placeholder nor code is a launcher-less group dep (gms/gsf) -- it
     *  materialises with its entry point, never alone -- ONLY when an entry point of the deferred keep-set that has
     *  a placeholder and no code lists it in its deps (riders). NWP-20261207-07: any other such pkg is an orphan,
     *  and the sweep installs it alone. Anything the sweep fails to land stays a plain placeholder: the tap flow
     *  remains as the user-facing fallback. */
    /** The AUTO apps a sweep still has to materialise: in the auto keep-set, with an archived placeholder and no
     *  code, or with neither and no placeholder entry point to ride (NWP-20261207-07). NWP-20261012-04: an app that already HAS code is never in it, whoever installed it -- if its restore
     *  is unconfirmed it gets a restore-only retry instead (autoAction). NWP-20261005-02: ONE implementation, shared
     *  by the sweep and by "Your apps"' "Install pending apps now" row, so the row's count can never disagree with
     *  what a tap on it would actually do. `log` is the sweep's: the row asks quietly. Does PackageManager work --
     *  off the UI thread. */
    static java.util.List<String> pendingAutoApps(android.content.Context ctx, boolean log) {
        return pendingAutoApps(ctx, log, null);
    }

    /** NWP-20261227-08: the sweep-health rule's two gates, {held, mayFetch}, read as sweepAuto reads them. A process
     *  that has not armed SweepHold seeds it from the login daemon's copy first (GET-SWEEP-HOLD, as sweepAuto does);
     *  held is SweepHold.held(). mayFetch is the Auto sweep's network rule (not by hand): the profile's "Download over
     *  mobile data" switch (GET-PREFETCH-METERED) and the current network. Bounded reads (2 s and 5 s behind the
     *  connect cap), so SweepHealthReceiver stays inside its broadcast budget. Off the UI thread. */
    static boolean[] sweepHealthGates(android.content.Context ctx) {
        if (!SweepHold.armed()) {
            String holdReply = "";
            try { holdReply = DaemonSocket.roundTrip("GET-SWEEP-HOLD\n", 2000); } catch (Throwable ignored) { }
            if (SweepHold.seed(holdReply))
                android.util.Log.i("NowhereChooser", "#130 sweep health: hold seeded (" + SweepHold.word() + ")");
        }
        String metered = "";
        try { metered = DaemonSocket.roundTrip("GET-PREFETCH-METERED\n", 5000); } catch (Throwable ignored) { }
        boolean mayFetch = AutoSweepNet.mayFetch(false, AutoSweepNet.meteredAllowed(metered),
                ChooserActivity.onWifiCtx(ctx), ChooserActivity.hasInternetCtx(ctx));
        return new boolean[] { SweepHold.held(), mayFetch };
    }

    /** NWP-20261012-04: as above, and when `restoreOnly` is non-null it collects the AUTO_RESTORE_ONLY apps -- the
     *  ones the sweep retries RESTORE-ODDATA for without fetching or installing anything. They are never in the
     *  returned list, so they never count toward the "Install pending apps now" row. */
    static java.util.List<String> pendingAutoApps(android.content.Context ctx, boolean log,
                                                  java.util.List<String> restoreOnly) {
        java.util.List<String> retry = new ArrayList<>(), groupDeps = new ArrayList<>(), alone = new ArrayList<>();
        java.util.function.Predicate<String> code = pkg -> hasInstalledCode(ctx, pkg);
        java.util.function.Predicate<String> placeholder = pkg -> {
            try { return ctx.getPackageManager().getArchivedPackage(pkg) != null; } catch (Throwable t) { return false; }
        };
        // NWP-20261207-07: a no-code, no-placeholder app rides only when a placeholder entry point without code lists
        // it -- pendingDeps materialises exactly that list with it. On-demand entry points count: a tap carries them.
        java.util.Set<String> ride = riders(ProfileActivity.deferredKeepSet(ctx), code, placeholder,
                p -> ProfileActivity.appDeps(ctx, p));
        java.util.List<String> work = splitAuto(ProfileActivity.autoKeepSet(ctx),
                code,
                pkg -> odRestored(ctx, pkg),
                placeholder, ride::contains,
                retry, groupDeps, alone);
        // NWP-20270107-36: every reader of this list leaves these apps out; the restore-only retries are not touched.
        int all = work.size();
        boolean left = work.removeAll(OD_UNPARKED);
        alone.removeAll(OD_UNPARKED);
        if (log && left) android.util.Log.i("NowhereChooser", "#130 sweep: " + (all - work.size())
                + " app(s) left out this session: the sign-in could not park their data, or that of an app they need (NWP-20270107-36)");
        if (log) {
            for (String pkg : retry) android.util.Log.i("NowhereChooser", "#130 sweep: " + pkg + " is installed and its"
                    + " restore is unconfirmed -- restore-only retry, never a reinstall (NWP-20261012-04)");
            if (!alone.isEmpty()) android.util.Log.i("NowhereChooser", "#130 sweep: " + alone.size() + " Auto app(s)"
                    + " with no placeholder and no entry point to ride -- installed alone (NWP-20261207-07)");
            for (String pkg : groupDeps) android.util.Log.i("NowhereChooser", "#130 sweep: " + pkg
                    + " has no placeholder -- group dep, rides its entry point");
        }
        if (restoreOnly != null) restoreOnly.addAll(retry);
        // NWP-20261012-06: keep-set order IS the install order -- the user drags it in Your apps ("Download first",
        // NWP-20261005-13, is retired and folded into it: StoreInstaller.foldAppFirst).
        return work;
    }

    /** NWP-20261012-04: pendingAutoApps' split, pure so it runs off a device (core/chooser/tests/install-pending).
     *  Returns the apps to fetch and install, in input order; AUTO_RESTORE_ONLY apps go to `restoreOnly`; whole apps
     *  go nowhere. NWP-20261207-07: an AUTO_GROUP_DEP app (no code, no placeholder) goes to `groupDeps` only when
     *  `rides` names it (riders: a placeholder entry point will carry it); any other is an orphan, goes to the
     *  returned list in input order, and also to `alone`. The restored marker is read only for an app with code, the
     *  placeholder only for one without -- autoAction ignores the other -- and `rides` only for an AUTO_GROUP_DEP. */
    static java.util.List<String> splitAuto(Iterable<String> pkgs,
            java.util.function.Predicate<String> code, java.util.function.Predicate<String> restored,
            java.util.function.Predicate<String> placeholder, java.util.function.Predicate<String> rides,
            java.util.List<String> restoreOnly, java.util.List<String> groupDeps, java.util.List<String> alone) {
        java.util.List<String> work = new java.util.ArrayList<>();
        for (String pkg : pkgs) {
            final boolean c = code.test(pkg);
            final int a = autoAction(c, c && restored.test(pkg), !c && placeholder.test(pkg));
            if (a == AUTO_INSTALL) work.add(pkg);
            else if (a == AUTO_RESTORE_ONLY) restoreOnly.add(pkg);
            else if (a == AUTO_GROUP_DEP && rides.test(pkg)) groupDeps.add(pkg);
            else if (a == AUTO_GROUP_DEP) { work.add(pkg); alone.add(pkg); }
        }
        return work;
    }

    /** NWP-20261207-07: the no-code apps an entry point of the deferred keep-set will carry -- the union of depsOf(e),
     *  the list pendingDeps materialises with e, over every e that has an archived placeholder and no code, e itself
     *  excluded. An entry with code is never materialised again (AUTO_WHOLE / AUTO_RESTORE_ONLY), so it carries
     *  nothing; its placeholder is read only when it has no code. Pure (core/chooser/tests/install-pending). */
    static java.util.Set<String> riders(Iterable<String> entries, java.util.function.Predicate<String> code,
            java.util.function.Predicate<String> placeholder,
            java.util.function.Function<String, java.util.List<String>> depsOf) {
        java.util.Set<String> out = new java.util.LinkedHashSet<>();
        for (String e : entries) {
            if (code.test(e) || !placeholder.test(e)) continue;
            for (String d : depsOf.apply(e)) if (!d.equals(e)) out.add(d);
        }
        return out;
    }

    /** NWP-20261012-04 (Chester, 2026-10-12: "installed an app from Appstore, when to your apps and clicked on install
     *  - its reinstalling it"): what an AUTO app, a tapped app or a group dep needs. ONE pure decision, shared by
     *  pendingAutoApps, materializeAndInstall and pendingDeps, so the row's count, the sweep and a tap cannot disagree.
     *
     *  The case it exists for is "has code, but no nowhere-od-restored marker". The marker goes missing whenever a
     *  RESTORE-ODDATA did not answer OK: a seal held the worker past the agent's 120 s connection, the chooser was not
     *  running when the app was installed, roamd answered ERR-NOTREADY by design (NWP-20260922-09), or an install of
     *  ours outlived installApks' wait. Until this slice every such app read as pending, and every sweep or tap
     *  downloaded our SEALED copy -- possibly older -- and installed it over the live one, without bound.
     *
     *  NO APP THAT HAS CODE IS EVER FETCHED OR INSTALLED AGAIN, whoever installed it -- the App store, Play, Aurora, a
     *  sideload, or our own materialise. It gets a RESTORE-ODDATA retry and nothing more. A reinstall could not help a
     *  restore anyway: our own materialise writes nowhere-od-materialised only after installApks reports success, so
     *  "ours, restore unconfirmed" always means the code is already there, and re-downloading it only repeats the
     *  install. There is also no INCOMPLETE install to repair: installApks commits base + every split in ONE
     *  PackageInstaller session, which applies all of them or none, and hasInstalledCode's flags=0 lookup throws for an
     *  archived placeholder, so "has code" is never a stub. This is what NWP-20260923-01 requires before odrestore's
     *  reply may go per-volume: a restore retry that does not re-download or re-install the APK.
     *
     *  ⚠ A restore that keeps failing is retried once per sweep (each login, resume, or "Install pending apps now"
     *  tap) and once per queued tap, and the user is not told -- the same visibility as before this slice. */
    static final int AUTO_WHOLE = 0;        // installed and restored: nothing to do
    static final int AUTO_INSTALL = 1;      // an archived placeholder: fetch + install the sealed copy, then restore
    static final int AUTO_RESTORE_ONLY = 2; // installed, restore unconfirmed: RESTORE-ODDATA only, never fetch or install
    static final int AUTO_GROUP_DEP = 3;    // no placeholder and no code: materialises with its entry point, never alone

    static int autoAction(boolean hasCode, boolean restored, boolean placeholder) {
        if (hasCode) return restored ? AUTO_WHOLE : AUTO_RESTORE_ONLY;
        return placeholder ? AUTO_INSTALL : AUTO_GROUP_DEP;
    }

    /** NWP-20261012-04: the restore-only retry for an app that already has code. RESTORE-ODDATA is the same verb
     *  the install-heal sends (AppInstallReceiver.heal): it hands back any parked hold and always re-runs the
     *  package's grants, and its no-hold answer is a clean "OK NOSRC". The marker is written only on OK, exactly as
     *  every other writer does, so an unconfirmed retry is retried again by the next sweep -- and never by a
     *  reinstall. Nothing is fetched and nothing is installed here. Caller holds MAT_LOCK. */
    private boolean restoreOnlyLocked(String pkg) {
        step(SweepStall.RESTORE_ONLY); // NWP-20261203-03: a restore with no fetch (the sweep's retry, a dep, a fast path)
        // NWP-20261202-38: one restore per install (OdRestoreOnce) -- a later sender takes this one's reply
        String rr = OdRestoreOnce.send(pkg, installStamp(this, pkg), () -> daemon("RESTORE-ODDATA\n" + pkg + "\n"), m -> android.util.Log.i("NowhereChooser", m));
        return restoreOnlyReplied(pkg, rr);
    }

    /** NWP-20261128-16: what one app's restore-only reply does -- the marker on OK, the messaging wake, the log line.
     *  The one-name request (restoreOnlyLocked) and the list (restoreOnlyListLocked) both end here, so a list and a
     *  single request do exactly the same thing per app. rr null is no reply: no marker, the next sweep retries. */
    private boolean restoreOnlyReplied(String pkg, String rr) {
        boolean ok = rr != null && rr.startsWith("OK");
        if (ok) markOdRestored(pkg);
        if (rr != null && rr.startsWith("ERR-NOTREADY")) RESTORE_NOTREADY.incrementAndGet(); // NWP-20261204-14: od_half
        // NWP-20261005-14, exactly as the materialise path does: odrestore force-stops an app whose hold it hands
        // back, and a stopped app gets no broadcast -- FCM included -- until something starts it, so wake a
        // MESSAGING app once its restore is CONFIRMED. A tap launches the app as well, which unstops it anyway.
        if (ok && wakeOnRestore(this, pkg)) unstop(this, pkg);
        android.util.Log.i("NowhereChooser", "RESTORE-ODDATA(restore-only) " + pkg + " -> " + rr
                + (ok ? "" : rr != null && rr.startsWith("ERR-NOTREADY")
                        ? " -- a hold was kept because the app's data dir is not owned by its uid; retrying the restore"
                          + " cannot change that, only a reinstall's installd recovery could (residual, never reinstalled)"
                        : " -- unconfirmed, the next sweep retries the restore (never a reinstall)")
                + " (NWP-20261012-04)");
        return ok;
    }

    /** NWP-20261128-16 (h53 #1): the restore-only retry for 2..OdRestoreList.CHUNK apps in ONE RESTORE-ODDATA request,
     *  so the daemon does its shared reads once and restores each app fully, with its own reply line, before the next.
     *  Each app is marked only on its own OK line; a cut reply or STOPPED is null: no marker, the next sweep retries.
     *  130 s is the per-read cap (SO_TIMEOUT applies to each line), above the daemon's 120 s window per package.
     *  A tail that throws is logged and the next app's tail still runs. Caller holds MAT_LOCK. */
    private void restoreOnlyListLocked(java.util.List<String> keep) {
        step(SweepStall.RESTORE_ONLY); // NWP-20261203-03
        java.util.Map<String, String> replies =
                OdRestoreList.parse(DaemonSocket.roundTripLines(OdRestoreList.request(keep), 130000), keep);
        for (String pkg : keep) {
            try {
                OdRestoreOnce.record(pkg, installStamp(this, pkg), replies.get(pkg)); // NWP-20261202-38: a later sender of this install sends nothing
                restoreOnlyReplied(pkg, replies.get(pkg));
            } catch (Throwable t) {
                android.util.Log.w("NowhereChooser", "#130 sweep restore-only " + pkg, t);
            }
        }
    }

    /** NWP-20261126-04 (NW-91ed3c80d0c7): the one way into sweepAuto. A start that finds a sweep running in this
     *  process joins it (SweepJoin) and returns at once; the running sweep then makes one more pass, which reads a fresh
     *  pendingAutoApps list, so each app is processed once and the daemon sees one AUTO-SWEEP lease at a time. The
     *  landing flag is read here first and carried by the join; each pass sets it again for sweepAuto's own read. The
     *  catch is inside the loop and exit() is in the finally: a pass that throws must still end the join or run its
     *  rerun, or every later start in this process joins a sweep that never runs. NWP-20261128-07: the owner holds
     *  `nowhere:autosweep` (SweepWake) from its first pass to the end of its last, at most 2 hours; a joined start
     *  returns before it and takes nothing. */
    private void sweepAutoJoined(boolean byHand) {
        boolean landing = Boolean.TRUE.equals(LANDING.get());
        LANDING.remove();
        int flags = (byHand ? SweepJoin.BY_HAND : 0) | (landing ? SweepJoin.LANDING : 0);
        if (!SweepJoin.enter(flags)) {
            sweepJoinedNote(); // NWP-20261203-03: login.log says which step the running sweep is in, and for how long
            android.util.Log.i("NowhereChooser", "#130 sweep: joined the running sweep -- it runs once more when it ends (NWP-20261126-04)");
            return;
        }
        SweepWake.Lock wake = sweepWakeLock();
        SweepWake.begin(wake);
        try {
            while (true) {
                sweepPassBegin(); // NWP-20261203-03: this pass is watched
                startSweepWatch();
                PASS_CARD = 0; // NWP-20261203-18, -23: no pass inherits the card of the pass before it
                SweepHealth.passBegan(android.os.SystemClock.elapsedRealtime()); // NWP-20261227-08: not finished
                tellSweepState(); // NWP-20261203-23: a pass starts: Your apps offers Pause and Stop
                LANDING.set((flags & SweepJoin.LANDING) != 0);
                int next;
                try { sweepAuto((flags & SweepJoin.BY_HAND) != 0); }
                catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 auto sweep", t); }
                finally { next = SweepJoin.exit(); }
                // NWP-20261227-08: the last pass ended; it finished its list unless SweepStall abandoned it.
                if (next < 0) { SweepHealth.passEnded(SweepStall.abandoned(), android.os.SystemClock.elapsedRealtime()); tellSweepState(); return; } // NWP-20261203-23: ACTION_SWEEP_DONE went out before exit()
                android.util.Log.i("NowhereChooser", "#130 sweep: a start joined this sweep -- one more pass over a fresh list (NWP-20261126-04)");
                flags = next;
            }
        } finally { sweepPassEnd(); SweepWake.end(wake); }
    }

    /** NWP-20261203-03: a pass starts on this thread. One step under the SweepStall class monitor, which the watch's
     *  abandon also holds: SWEEP_THREAD (with SWEEP_SINCE, under SWEEP_SLOT for snapshot(), NWP-20261203-07), the
     *  cleared interrupt (an abandoned pass's, so the rerun starts clean) and SweepStall.reset (a new pass number, not
     *  abandoned). An earlier pass's abandon runs wholly before it, and its
     *  interrupt is cleared here, or wholly after it, and finds a newer pass and does nothing. */
    private static void sweepPassBegin() {
        synchronized (SweepStall.class) {
            synchronized (SWEEP_SLOT) {
                SWEEP_SINCE = android.os.SystemClock.elapsedRealtime();
                SWEEP_THREAD = Thread.currentThread();
            }
            Thread.interrupted();
            SweepStall.reset();
        }
    }

    /** NWP-20261203-03: the sweep that ran on this thread is over. Clears SWEEP_THREAD only while it is still this
     *  thread: SweepJoin.exit has already let a new start own the sweep, and that start's sweepPassBegin may have set
     *  its own thread. Under the monitor sweepPassBegin holds, so the compare and the clear are one step, and under
     *  SWEEP_SLOT, so snapshot() never reads a cleared thread with its pass start (NWP-20261203-07). */
    private static void sweepPassEnd() {
        synchronized (SweepStall.class) {
            synchronized (SWEEP_SLOT) { if (SWEEP_THREAD == Thread.currentThread()) SWEEP_THREAD = null; }
        }
    }

    /** NWP-20270104-03: the Auto sweep pass is stuck: SweepStall abandoned it and its thread has not left its loop.
     *  A thread that unwinds clears SWEEP_THREAD in sweepPassEnd, and a rerun's sweepPassBegin resets SweepStall, both
     *  under the SweepStall class monitor this read holds, so the two reads are one observation. A start now only
     *  joins that pass (SweepJoin), so SweepHealth offers Sign out alone (backlog section B row "P1: An Auto sweep
     *  stalls after its first fetch and no app installs for the rest of the session ..."; freeing the lane is
     *  NOWHERE-2430's plan, deferred). Never throws: false on any error. */
    static boolean sweepStuck() {
        try {
            synchronized (SweepStall.class) {
                return SweepStall.abandoned() && SWEEP_THREAD != null;
            }
        } catch (Throwable t) {
            return false;
        }
    }

    /** NWP-20270105-02: ask the daemon for the stuck pass's restart (AUTO-SWEEP-RESTART, at most 2 per session, the
     *  count in the daemon's RAM). n (1..9) when granted, else -1: LIMIT, BLANK (a daemon without the arm), no reply
     *  or an error. SweepHealthReceiver reaches the daemon only through this class. Never throws. */
    static int sweepRestartClaim() {
        try {
            return SweepHealth.restartGranted(DaemonSocket.roundTrip("AUTO-SWEEP-RESTART\n", 2000));
        } catch (Throwable t) {
            return -1;
        }
    }

    /** NWP-20270105-02: the daemon's restart count for this session (GET-SWEEP-RESTARTS), for the report's
     *  sweep_health; -1 when there is no valid reply. Never throws. */
    static int sweepRestarts() {
        try {
            return SweepHealth.restartsRead(DaemonSocket.roundTrip("GET-SWEEP-RESTARTS\n", 2000));
        } catch (Throwable t) {
            return -1;
        }
    }

    /** NWP-20261203-03: on the sweep thread, `s` becomes SWEEP_SOCK, so the abandon can close it. False (and `s` is
     *  closed) when the pass was already abandoned: the abandon ran before this socket existed, and the call must not
     *  then read for READ_CAP_MS. Another thread's socket is not the sweep's: true, nothing recorded. */
    private static boolean sweepSockOwn(LocalSocket s) {
        synchronized (SweepStall.class) {
            if (Thread.currentThread() != SWEEP_THREAD) return true;
            if (SweepStall.abandoned()) {
                try { s.close(); } catch (Throwable ignore) {}
                return false;
            }
            SWEEP_SOCK = s;
            return true;
        }
    }

    /** NWP-20261203-03: `s` is closed; it stops being SWEEP_SOCK, unless another socket already took its place. */
    private static void sweepSockRelease(LocalSocket s) {
        synchronized (SweepStall.class) {
            if (s != null && SWEEP_SOCK == s) SWEEP_SOCK = null;
        }
    }

    /** NWP-20261203-03: mark the step the sweep enters (SweepStall), for app i of n. Only on the sweep thread: a tap
     *  runs the same materialise on its own thread and marks nothing. */
    private static void step(String token, int i, int n) {
        if (Thread.currentThread() != SWEEP_THREAD) return;
        SweepStall.enter(token, i, n, android.os.SystemClock.elapsedRealtime());
        SweepHealth.advance(android.os.SystemClock.elapsedRealtime()); // NWP-20261227-08: the sweep advanced
    }

    /** NWP-20261203-03: {@link #step(String, int, int)} keeping the app index (the materialise sites do not know it). */
    private static void step(String token) {
        if (Thread.currentThread() != SWEEP_THREAD) return;
        SweepStall.enter(token, android.os.SystemClock.elapsedRealtime());
        SweepHealth.advance(android.os.SystemClock.elapsedRealtime()); // NWP-20261227-08: the sweep advanced
    }

    /** NWP-20261203-03: the step moved (a PROG frame, an InstallWait tick). On the sweep thread, or on any thread while
     *  the sweep waits for MAT_LOCK: only a MAT_LOCK holder calls this, so a long, healthy tap keeps the sweep behind it
     *  from being abandoned. */
    private static void stepProgress() {
        if (Thread.currentThread() != SWEEP_THREAD && !SweepStall.LOCK.equals(SweepStall.step())) return;
        SweepStall.progress(android.os.SystemClock.elapsedRealtime());
        SweepHealth.advance(android.os.SystemClock.elapsedRealtime()); // NWP-20261227-08: the sweep advanced
    }

    /** NWP-20261203-03: start the `nowhere-sweep-watch` daemon thread, unless one is alive. Every 30 s it sends what
     *  SweepStall has due, never under MAT_LOCK; once no sweep runs it ends the last step and exits. The exit test and
     *  the start share SWEEP_WATCH_LOCK, so a sweep that starts while the watch exits gets a new one. */
    private static void startSweepWatch() {
        synchronized (SWEEP_WATCH_LOCK) {
            if (SWEEP_WATCH != null && SWEEP_WATCH.isAlive()) return;
            Thread w = new Thread(() -> {
                SweepStall.Sink sink = new SweepStall.Sink() {
                    @Override public void send(String req) { sweepStallSend(req); }
                    @Override public void abandon() { // under the SweepStall monitor, for the pass that went past HARD_MS
                        Thread t = SWEEP_THREAD;
                        if (t != null) t.interrupt();
                        LocalSocket s = SWEEP_SOCK;
                        if (s != null) try { s.close(); } catch (Throwable ignore) {}
                        android.util.Log.w("NowhereChooser", "#130 sweep: no progress for "
                                + (SweepStall.HARD_MS / 60000) + " min -- the pass is abandoned (NWP-20261203-03)");
                    }
                };
                while (true) {
                    long pass = SweepStall.pass();
                    try { Thread.sleep(30_000L); } catch (InterruptedException ie) { /* re-check below */ }
                    long now = android.os.SystemClock.elapsedRealtime();
                    synchronized (SWEEP_WATCH_LOCK) {
                        if (SWEEP_THREAD == null) {
                            SWEEP_WATCH = null;
                            SweepStall.close(pass, now);
                            SweepStall.tick(now, sink); // the last step's `ended`, if it was reported stalled
                            return;
                        }
                    }
                    try { SweepStall.tick(now, sink); }
                    catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep watch", t); }
                }
            }, "nowhere-sweep-watch");
            w.setDaemon(true);
            SWEEP_WATCH = w;
            w.start();
        }
    }

    /** NWP-20261203-03: send one SweepStall.request (null sends nothing). Bounded (5 s); its reply is not read: an agent
     *  without the verb answers an error, and nothing depends on the line landing. */
    private static void sweepStallSend(String stepReq) {
        if (stepReq != null) DaemonSocket.roundTrip(stepReq, 5000);
    }

    /** NWP-20261203-03: a start that joins the running sweep logs its step and age (`joined`). On the joining start's
     *  thread, outside MAT_LOCK. Never throws. */
    private static void sweepJoinedNote() {
        try {
            if (SWEEP_THREAD == null) return;
            String st = SweepStall.step();
            if (st == null) return;
            long age = Math.min(SweepStall.age(android.os.SystemClock.elapsedRealtime()), SweepStall.MAX_SECS);
            sweepStallSend(SweepStall.request(SweepStall.JOINED, st, SweepStall.i(), SweepStall.n(), age));
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: the joined note", t); }
    }

    /** NWP-20261203-07: one read of the sweep's state for the report (ProfileActivity.reportStatus). Threads and counts
     *  only: no package name leaves this method. The thread and its pass start are read together under SWEEP_SLOT. */
    static SweepSnapshot.Input snapshot() {
        Thread sweep;
        long since;
        synchronized (SWEEP_SLOT) { sweep = SWEEP_THREAD; since = SWEEP_SINCE; }
        int queue;
        queue = FQ.pendingSize();
        return new SweepSnapshot.Input(sweep, since, MAT_LOCK.owner(), MAT_LOCK.getQueueLength(), LIVE_TAPS.size(),
                queue, ACTIVE.get());
    }

    /** NWP-20261128-07: the sweep's own PARTIAL lock (`nowhere:autosweep`), not reference-counted, so one acquire and
     *  one release whatever happens between them. A new one per sweep: a fresh lock carries no count from an earlier
     *  one. It never throws and never returns null: it runs after SweepJoin.enter, so a throw here would leave the join
     *  running and every later start would join a sweep that never runs. With no lock, the sweep runs unheld. */
    private SweepWake.Lock sweepWakeLock() {
        android.os.PowerManager.WakeLock w = null;
        try {
            android.os.PowerManager pm = getSystemService(android.os.PowerManager.class);
            if (pm != null) {
                w = pm.newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "nowhere:autosweep");
                w.setReferenceCounted(false);
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "#130 sweep wake lock: no lock, the sweep runs unheld (NWP-20261128-07)", t);
            w = null;
        }
        final android.os.PowerManager.WakeLock wl = w;
        return new SweepWake.Lock() {
            @Override public void acquire(long ms) { if (wl != null) wl.acquire(ms); }
            @Override public void release() { if (wl != null) wl.release(); }
            @Override public boolean isHeld() { return wl != null && wl.isHeld(); }
            @Override public long now() { return android.os.SystemClock.elapsedRealtime(); }
            @Override public void log(String line, Throwable t) {
                if (t == null) android.util.Log.i("NowhereChooser", line);
                else android.util.Log.w("NowhereChooser", line, t);
            }
        };
    }

    /** NWP-20270104-02: before app i of n (i >= 2), wait while the thermal status is MODERATE or above, in ThermalPace's
     *  polls and at most ThermalPace.MAX_WAIT_MS. A failed read (no manager, a throw) is -1 and never holds the sweep. A
     *  sign-out, a Pause or Stop, or the abandon ends the wait at once; an interrupt (the abandon's) is re-asserted and
     *  ends it too. Each poll marks progress: the bounded wait is the sweep's own choice, not a stall. One log line,
     *  numbers only, when it waited. */
    private void heatPace(int i, int n) {
        int first = 0, last = 0;
        long waited = 0;
        for (boolean read = false; ; read = true) {
            int status;
            try {
                android.os.PowerManager pm = getSystemService(android.os.PowerManager.class);
                status = pm == null ? -1 : pm.getCurrentThermalStatus();
            } catch (Throwable t) {
                status = -1;
            }
            if (!read) first = status;
            last = status;
            long d = ThermalPace.next(status, waited);
            if (d == 0 || SignOutGate.begun() || SweepHold.held() || SweepStall.abandoned()) break;
            stepProgress();
            try { Thread.sleep(d); }
            catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
            waited += d;
        }
        if (waited > 0) android.util.Log.i("NowhereChooser", "#130 sweep: thermal pacing waited " + (waited / 1000)
                + "s before app " + i + "/" + n + " (status " + first + ".." + last + ")");
    }

    private void sweepAuto(boolean byHand) {
        try { DaemonSocket.roundTrip("SWEEP-PASS\n", 2000); } catch (Throwable ignored) { } // NWP-20261216-05: for the gate's kick check
        // NWP-20261126-02: re-arm the beta diagnostic reports at each landing (the agent's marker died with the last session).
        try { DiagReportJob.arm(this); }
        catch (Throwable t) { android.util.Log.w("NowhereChooser", "diag reports arm (NWP-20261126-02)", t); }
        step(SweepStall.LIST, 0, 0); // NWP-20261203-03: the remembered taps and the work list are read
        final long sweepT0 = android.os.SystemClock.elapsedRealtime(); // NWP-20261126-12: the day summary's ms
        // NWP-20261122-11 (h51 #1): the taps a restarted chooser lost go first, before any Auto app and before the
        // Wi-Fi rule (a tap is the user's own request); installed, not opened. The fair MAT_LOCK still keeps a live tap
        // from cutting into the app the sweep is on.
        long tapSerial = -1;
        try { tapSerial = getSystemService(android.os.UserManager.class).getSerialNumberForUser(android.os.Process.myUserHandle()); }
        catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: no user serial for the remembered taps", t); }
        java.io.File tapFile = TapMemory.file(getFilesDir());
        java.util.Set<String> live;
        synchronized (LIVE_TAPS) { live = new java.util.HashSet<>(LIVE_TAPS); }
        java.util.List<String> remembered = TapMemory.afterRestart(TapMemory.read(tapFile, tapSerial), live);
        if (!remembered.isEmpty()) {
            android.util.Log.i("NowhereChooser", "#130 sweep: " + remembered.size() + " remembered tap(s) first (h51 #1)");
        }
        boolean tapLaneBusy = false; // the lane stayed busy past SweepBusy.BOUND_MS: the rest wait for the next sweep
        for (int k = 0; k < remembered.size() && !tapLaneBusy && !SignOutGate.begun(); k++) {
            if (SweepStall.abandoned()) break; // NWP-20261203-03: no progress for SweepStall.HARD_MS; the rest wait
            String pkg = remembered.get(k);
            if (!LIVE_TAPS.add(pkg)) continue; // a live tap or another sweep serves it
            step(SweepStall.TAP, k + 1, remembered.size());
            // ERR-WORKER-BUSY ran nothing (SweepBusy, NWP-20261118-05), so a busy end keeps the line for a later sweep.
            // Busy until the first call ends: a sign-out before it also keeps the line (the sign-out's clear removes it).
            String tapEnd = SweepOutcome.BUSY;
            int tapTries = 0;
            long tapWaited = 0;
            // NWP-20261210-20 (RF-002): true while this loop holds its own claim on pkg in the queue. Each call of
            // materializeAndInstall takes the claim back or finishes it, so a retry claims it again, and the cleanup
            // releases only a claim still held: a live tap's holder on the same app is never taken.
            boolean tapHeld = false;
            try {
                qEnqueue(java.util.Collections.singletonList(pkg));
                tapHeld = true;
                while (!SignOutGate.begun()) {
                    // NWP-20261113-17's rule: MAT_LOCK is held across the call and the read of matEnd.
                    step(SweepStall.LOCK);
                    MAT_LOCK.lock();
                    try {
                        tapHeld = false; // materializeAndInstall's end takes the claim back or finishes it
                        materializeAndInstall(pkg, true);
                        tapEnd = matEnd;
                    } catch (Throwable t) {
                        tapEnd = SweepOutcome.ERROR;
                        qDrop(java.util.Collections.singletonList(pkg)); // the throw skipped that end: take the claim back here
                        android.util.Log.w("NowhereChooser", "#130 sweep: a remembered tap threw", t);
                    } finally {
                        MAT_LOCK.unlock();
                    }
                    SweepBusy.Step tapStep = SweepBusy.step(tapEnd, tapTries, tapWaited);
                    if (tapStep == SweepBusy.Step.STOP) tapLaneBusy = true;
                    if (tapStep != SweepBusy.Step.RETRY) break;
                    long w = SweepBusy.waitMs(tapTries);
                    tapTries++;
                    tapWaited += w;
                    android.util.Log.i("NowhereChooser", "#130 sweep: a remembered tap waits for a busy worker lane, retry "
                            + tapTries + " in " + (w / 1000) + " s");
                    step(SweepStall.BUSY_WAIT);
                    long left = w;
                    while (left > 0 && !SignOutGate.begun()) {
                        try { Thread.sleep(Math.min(left, 1000L)); }
                        catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
                        left -= 1000L;
                    }
                    // NWP-20261210-20 (RF-002): the busy exit took the claim back; the retry claims the app again.
                    qEnqueue(java.util.Collections.singletonList(pkg));
                    tapHeld = true;
                }
            } finally {
                // NWP-20261210-20 (RF-002): release only the claim this loop still holds (a sign-out before a call, or
                // after a retry's claim), so a second release never takes another producer's holder.
                if (tapHeld) qDrop(java.util.Collections.singletonList(pkg));
                if (SweepOutcome.BUSY.equals(tapEnd)) {
                    // nothing ran: the line stays for a later sweep
                } else if (!TapMemory.remove(tapFile, tapSerial, pkg)) {
                    android.util.Log.w("NowhereChooser", "tap memory remove failed (NWP-20261122-11)");
                }
                LIVE_TAPS.remove(pkg);
            }
        }
        if (tapLaneBusy) {
            // The remembered taps go before EVERY Auto app (h51 #1), so a lane that stayed busy on one stops the whole
            // sweep: the busy tap and the rest keep their lines, and the next sweep runs them first again.
            android.util.Log.i("NowhereChooser", "#130 sweep: worker lane busy on a remembered tap -- the sweep stops,"
                    + " the remembered taps and the Auto apps wait for the next sweep (h51 #1)");
            repauseResumed(); // NWP-20261201-13: a Resume this pass was to continue goes back to paused
            return;
        }
        if (SweepStall.abandoned()) {
            // NWP-20261203-03: a remembered tap made no progress for SweepStall.HARD_MS. As a busy lane, it stops the
            // whole sweep: the remembered taps and the Auto apps wait for the next sweep.
            android.util.Log.i("NowhereChooser", "#130 sweep: abandoned on a remembered tap -- the remembered taps and"
                    + " the Auto apps wait for the next sweep (NWP-20261203-03)");
            repauseResumed();
            return;
        }
        // NWP-20261217-24 (h62 #5): a new process takes the hold the login daemon kept across a cold lock, once. This
        // runs on the sweep's worker thread. A reply that is not NONE or HOLD (an older daemon answers BLANK) arms nothing.
        if (!SweepHold.armed()) {
            String holdReply = "";
            try { holdReply = DaemonSocket.roundTrip("GET-SWEEP-HOLD\n", 2000); } catch (Throwable ignored) { }
            if (SweepHold.seed(holdReply)) {
                android.util.Log.i("NowhereChooser", "#130 sweep: hold seeded (" + SweepHold.word() + ")");
                if (byHand) SweepHold.clear(); // the by-hand start ends it, as its clear before sw.start() does
            }
        }
        // NWP-20261201-13: a paused or stopped sweep starts no Auto app, whoever kicks it in this process (a network
        // re-kick, a joined rerun, a landing kick). After the remembered taps: a remembered tap is the user's request.
        if (!byHand && SweepHold.held()) {
            android.util.Log.i("NowhereChooser", "#130 sweep: held (" + SweepHold.word() + ") -- no Auto app started");
            // NWP-20261227-30: the landing pass reports its held return. LANDING is read here, not removed.
            Boolean heldLanding = LANDING.get();
            if (heldLanding != null && heldLanding) landingCardNote("held", 0);
            return;
        }
        StoreInstaller.foldAppFirst(this); // NWP-20261012-06: before the order is read; a no-op once folded
        java.util.List<String> retry = new ArrayList<>();
        java.util.List<String> work = pendingAutoApps(this, true, retry);
        int pending = work.size(); // NWP-20261126-07 (h50 #3): an app whose stored copy was older is not fetched again
        if (work.removeAll(OLDER_COPY)) android.util.Log.i("NowhereChooser", "#130 sweep: " + (pending - work.size())
                + " app(s) with an older stored copy not fetched again this session (h50 #3)");
        // NWP-20261112-11 (Q042): the Auto sweep follows the profile's "Download over mobile data" switch, the media
        // prefetch's rule: off, it downloads on Wi-Fi only; "Install pending apps now" (byHand) runs on any network.
        // Only the downloads wait; the restore-only retries download nothing and still run. The gate re-kicks this
        // sweep when the network turns (ChooserActivity's backup watcher, AutoSweepNet.rekick).
        boolean wifiWait = false; // NWP-20261227-30: the card's "wifi-wait" note
        if (!work.isEmpty() && !AutoSweepNet.mayFetch(byHand,
                AutoSweepNet.meteredAllowed(daemon("GET-PREFETCH-METERED\n")),
                ChooserActivity.onWifiCtx(this), ChooserActivity.hasInternetCtx(this))) {
            android.util.Log.i("NowhereChooser", "#130 sweep: " + work.size() + " app(s) wait for Wi-Fi (Q042)");
            work.clear();
            wifiWait = true;
        }
        // NWP-20261122-15 (h50 #5): the switch-landing sweep with apps to fetch shows ONE dismissible line, once per
        // sign-in, keyed on the user serial. After the network gate, so a sign-in with no network or one waiting for
        // Wi-Fi shows nothing; before the early return, so the flag is removed on every path. The stamp is written
        // FIRST: a missed line is safe, a repeated one is not. A failure is logged and never stops the sweep.
        // NWP-20261126-05: the line is the checklist card, given the work list in sweep order (EXTRA_PKGS) and its
        // sweep's id in LandingLine.Sweep (EXTRA_SWEEP), where each outcome and the end are recorded before they are
        // broadcast, so a card that starts late or is recreated still reads them. 0: no card for this sweep.
        // NWP-20261130-09: the rows lead with the deps that ride with the work list (Play services, GSF), which this
        // sweep fetches for minutes before its first tick. The card still starts before the first MATERIALIZE-APP.
        boolean landing = Boolean.TRUE.equals(LANDING.get());
        LANDING.remove();
        // NWP-20261227-30: the landing value before the Resume arm. Only the landing pass sends a card note, except
        // "resumed", which any pass sends when its Resume arm runs.
        final boolean landingPass = landing;
        // NWP-20270107-08 (docs/product-decisions.md 2026-12-24): what each app took the last time this sweep installed it
        // on this phone, read once per pass from the sealed CE file (never nowhere-prefs, never a server). Each app that
        // installs stores its new time; the card's estimate adds up the times read here (SweepEstimate).
        final String timingDevice = SweepEstimate.device(android.os.Build.DEVICE);
        final File timingFile = new File(getFilesDir(), "nowhere-app-times");
        String timings = readSweepTimings(timingFile);
        SweepEstimate.Plan plan = SweepEstimate.plan(timings, timingDevice, work, null);
        // NWP-20261201-13: a Resume continues its card, so it shows no new one.
        long resumed = SweepHold.takeResumed();
        long card = 0;
        if (resumed != 0L) {
            card = resumed;
            cardResumed(card);
            landing = false;
        }
        if (resumed != 0L) { // NWP-20261227-30: any pass whose Resume arm ran
            String[] resumedRows = LandingLine.Sweep.pkgs(card);
            // NWP-20270107-08: a Resume's middle time counts the card's rows too, with the apps that landed before it.
            // The card is told again: a pause inside a busy retry left the estimate of a running app, and cardResumed's
            // broadcast can draw that one. Before the note, which can wait on the daemon.
            plan = SweepEstimate.plan(timings, timingDevice, work, resumedRows);
            publishEstimate(card, plan, 0, SweepEstimate.NONE_RUNS);
            tellCard();
            landingCardNote("resumed", resumedRows == null ? 0 : resumedRows.length);
        }
        // NWP-20261208-23: the waiting card the switch-landing showed, taken by the landing pass only. Adopted below when
        // its rows are the same, else dropped.
        long waitCard = landing ? WAITING_CARD.getAndSet(0) : 0L;
        int noteRows = 0; // NWP-20261227-30: the card's rows once they are built, for a "failed" note
        try {
            File stamp = new File(getNoBackupFilesDir(), "landing-line-shown");
            String serial = landingSerial();
            String shownFor = readLandingStamp(stamp);
            if (LandingLine.show(landing, work.size(), shownFor, serial)) {
                step(SweepStall.CARD, 0, work.size()); // NWP-20261203-03: the card writes its stamp, reads each app's deps
                StoreInstaller.writeAtomic(stamp, serial);
                String[] cardRows = LandingLine.cardPkgs(work, p -> ProfileActivity.appDeps(this, p), p -> hasInstalledCode(p));
                noteRows = cardRows.length;
                if (waitCard != 0L && LandingLine.Sweep.waiting(waitCard)
                        && LandingLine.sameRows(LandingLine.Sweep.pkgs(waitCard), cardRows)) {
                    card = waitCard; // the waiting card becomes the running card: no second card
                    publishEstimate(card, plan, 0, SweepEstimate.NONE_RUNS); // NWP-20270107-08
                    LandingLine.Sweep.go(waitCard);
                    tellCard();
                    landingCardNote("adopted", cardRows.length);
                } else {
                    if (waitCard != 0L) { LandingLine.Sweep.drop(waitCard); tellCard(); }
                    card = LandingLine.Sweep.begin(cardRows);
                    publishEstimate(card, plan, 0, SweepEstimate.NONE_RUNS); // NWP-20270107-08
                    startActivity(new Intent(this, LandingNoticeActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            .putExtra(LandingNoticeActivity.EXTRA_COUNT, cardRows.length)
                            .putExtra(LandingNoticeActivity.EXTRA_PKGS, cardRows)
                            .putExtra(LandingNoticeActivity.EXTRA_SWEEP, card));
                    landingCardNote("started", cardRows.length);
                    landingCardDrawnCheck(card, cardRows.length);
                }
            } else if (waitCard != 0L) {
                LandingLine.Sweep.drop(waitCard);
                tellCard();
            }
            // NWP-20261227-30: a landing pass that shows no card says why. "wifi-wait": the Q042 gate above emptied the list.
            String why = LandingLine.why(landing, work.size(), shownFor, serial);
            if (landingPass && why != null) landingCardNote(wifiWait ? "wifi-wait" : why, work.size());
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "landing line", t);
            if (waitCard != 0L && waitCard != card) { LandingLine.Sweep.drop(waitCard); tellCard(); }
            if (landingPass) landingCardNote("failed", noteRows);
        }
        LandingQueue.decided(card); // NWP-20261208-24: the notices fold into this card, or wait for it to close; 0: none
        PASS_CARD = card; // NWP-20261203-18, -23: the card a Pause, from the notification or Your apps, keeps
        // NWP-20261012-04: BOTH lists. A profile whose only outstanding app is an installed one with an unconfirmed
        // restore (Chester's App store case) has an empty work list, and returning on that alone never retries it.
        // NWP-20261201-13: a Resume that waits for Wi-Fi closes its card, which would otherwise stay open.
        if (card != 0 && work.isEmpty() && retry.isEmpty()) cardEnded(card);
        if (work.isEmpty() && retry.isEmpty()) { android.util.Log.i("NowhereChooser", "#130 sweep: nothing to materialise"); return; }
        // NWP-20260822-12: the sweep's whole set joins the SHARED queue up front. It no longer composes a count
        // over work.size() -- that denominator was invisible to a concurrent tap and vice versa.
        // NWP-20261210-20: the set is the card's rows (the Play-stack deps that ride with the work list, then the work
        // list), from the card's own inputs, so the notification counts what the card counts from the first frame. The
        // batch is keyed by the card: a Resume of a paused card counts on from the apps that card already finished.
        // `queued` is the sweep's own claim: one holder per member. An app leaves it when its claim is taken back or
        // finished (materializeAndInstall's end, the catch, an exit's rest()), so the end release takes back only what
        // the sweep still holds, never a tap's holder (RF-001).
        java.util.List<String> queued = new ArrayList<>(java.util.Arrays.asList(LandingLine.cardPkgs(work, p -> ProfileActivity.appDeps(this, p), p -> hasInstalledCode(p))));
        qBatch(card);
        qEnqueue(queued);
        int done = 0, failed = 0;
        java.util.List<String> hardFailedPkgs = new ArrayList<>(); // NWP-20261203-17, NWP-20261208-17: apps that ran and did not land (SweepFailNotice.hard)
        boolean cut = false; // NWP-20261201-13: Pause or Stop left apps not started
        // NWP-20261005-01: hold the periodic seal back for the WHOLE sweep, not just one app. RESTORE-ODDATA closes
        // the per-app window, and a seal that starts in the install gap before the next app holds the worker for up
        // to 47 minutes (frankel, NW-47c7b5845145: 16 of 24 apps in seven hours). The daemon caps the hold and lets
        // the lease lapse on its own if this process dies; the END is in a finally so a throw cannot leave it
        // waiting out the lease. Bounded calls (30 s): this is bookkeeping, never worth stalling the sweep for.
        step(SweepStall.SEAL_HOLD, 0, work.size()); // NWP-20261203-03
        String began = DaemonSocket.roundTrip("AUTO-SWEEP\n1\n", 30000);
        android.util.Log.i("NowhereChooser", "#130 sweep: " + work.size() + " app(s), " + retry.size()
                + " restore-only; seal hold -> " + (began.isEmpty() ? "<no answer>" : began));
        try {
            // NWP-20261012-04: installed apps whose restore is unconfirmed get it retried and nothing more. They are
            // not queued: the queue counts downloads, and these download nothing. First, because they are only daemon
            // round trips, and the seal hold above keeps a periodic seal from taking the worker out from under them.
            // NWP-20261128-16 (h53 #1): one RESTORE-ODDATA request carries up to OdRestoreList.CHUNK apps, so the
            // daemon's shared reads are done once per chunk; a chunk left with one app keeps the one-name request.
            // Same lock as a materialise, released between chunks so a tap waits behind at most one chunk, and the
            // decision is re-read under it, so a tap that landed meanwhile wins.
            for (int c = 0; c < retry.size(); c += OdRestoreList.CHUNK) {
                if (SignOutGate.begun()) break; // NWP-20261109-06 (Q116): a sign-out stops the sweep; never queued
                if (SweepHold.held()) break; // NWP-20261201-13: Pause or Stop; the chunk in flight has finished
                if (SweepStall.abandoned()) break; // NWP-20261203-03: no progress for SweepStall.HARD_MS
                step(SweepStall.LOCK, c, retry.size()); // restoreOnly*Locked mark restore-only once the lock is held
                java.util.List<String> chunk = retry.subList(c, Math.min(c + OdRestoreList.CHUNK, retry.size()));
                MAT_LOCK.lock();
                try {
                    java.util.List<String> keep = new ArrayList<>();
                    for (String pkg : chunk) {
                        if (autoAction(hasInstalledCode(pkg), odRestored(pkg), false)
                                == AUTO_RESTORE_ONLY) keep.add(pkg);
                    }
                    if (keep.size() == 1) restoreOnlyLocked(keep.get(0));
                    else if (keep.size() > 1) restoreOnlyListLocked(keep);
                } catch (Throwable t) {
                    android.util.Log.w("NowhereChooser", "#130 sweep restore-only " + chunk, t);
                } finally {
                    MAT_LOCK.unlock();
                }
            }
            // NWP-20261118-05: this app's retries of a busy worker lane and their total wait; appT0 is when it started.
            int busyTries = 0;
            long busyWaited = 0, appT0 = 0;
            final SweepPass pass = new SweepPass(plan, card); // NWP-20270107-08
            sweepPass = pass;
            try { // clears sweepPass on every way out; the loop keeps its indent
            for (int i = 0; i < work.size(); i++) {
                // NWP-20270104-02: between two apps (never before the first, never inside a busy retry), wait while the
                // phone is hot; the sign-out, abandon and Pause/Stop checks below run after the wait.
                if (i > 0 && busyTries == 0) heatPace(i + 1, work.size());
                if (SignOutGate.begun()) {
                    // NWP-20261109-06 (Q116): a sign-out stops the sweep before its next MATERIALIZE-APP, which would
                    // hold the daemon's session lock for the whole download with LOGOUT waiting behind it. The apps
                    // not started leave the shared queue; one already downloading is the daemon-side cancel's.
                    qDrop(SignOutGate.rest(work, i));
                    // NWP-20261113-17: ONE `stopped` line, for the app the stop did not start -- not one per app left.
                    String stop = SweepOutcome.request(i + 1, work.size(), SweepOutcome.STOPPED, 0);
                    if (stop != null) DaemonSocket.roundTrip(stop, 5000);
                    android.util.Log.i("NowhereChooser", "#130 sweep: stopped for a sign-out -- " + (work.size() - i)
                            + " app(s) not started (Q116)");
                    break;
                }
                if (SweepStall.abandoned()) {
                    // NWP-20261203-03: a step made no progress for SweepStall.HARD_MS, so the watch abandoned the pass,
                    // the sign-out stop's shape: the apps not started leave the queue and wait for the next sweep. Not
                    // a Pause or Stop, so `cut` stays false.
                    qDrop(SignOutGate.rest(work, i));
                    String gone = SweepOutcome.request(i + 1, work.size(), SweepOutcome.STOPPED, 0);
                    if (gone != null) DaemonSocket.roundTrip(gone, 5000);
                    android.util.Log.i("NowhereChooser", "#130 sweep: abandoned after " + (SweepStall.HARD_MS / 60000)
                            + " min without progress -- " + (work.size() - i) + " app(s) left for the next sweep (NWP-20261203-03)");
                    break;
                }
                if (SweepHold.held()) {
                    // NWP-20261201-13: Pause or Stop, the sign-out stop's shape, and the app in flight has finished. The
                    // apps not started leave the queue and keep their placeholders and Auto mode.
                    qDrop(SignOutGate.rest(work, i));
                    String held = SweepOutcome.request(i + 1, work.size(), SweepOutcome.STOPPED, 0);
                    if (held != null) DaemonSocket.roundTrip(held, 5000);
                    android.util.Log.i("NowhereChooser", "#130 sweep: " + SweepHold.word() + " -- " + (work.size() - i)
                            + " app(s) not started");
                    cut = true;
                    break;
                }
                String pkg = work.get(i);
                cardStarted(card, pkg); // NWP-20261201-34: before the lock: the sweep chose this app and waits only for a tap
                boolean ok = false;
                String end; // assigned in the try and in the catch: a catch that sets nothing does not compile
                if (busyTries == 0) appT0 = android.os.SystemClock.elapsedRealtime(); // the ms cover its retries too
                if (busyTries == 0) { pass.index = i; pass.start = 0L; } // NWP-20270107-08: sweepHeld sets the start
                // NWP-20261113-17: MAT_LOCK is reentrant. Held across the call and the read of matEnd, so a tap cannot
                // overwrite matEnd in between.
                step(SweepStall.LOCK, i + 1, work.size());
                MAT_LOCK.lock();
                cardStarted(card, pkg); // NWP-20261210-25: the lock is the sweep's now: its own app
                try { matHoldable = true; ok = materializeAndInstall(pkg, true); end = matEnd; }
                catch (Throwable t) { end = SweepOutcome.ERROR; qDrop(java.util.Collections.singletonList(pkg)); android.util.Log.w("NowhereChooser", "#130 sweep " + pkg, t); }
                finally { matHoldable = false; MAT_LOCK.unlock(); }
                // NWP-20261118-05: a busy worker lane ran nothing, so the app has not failed. RETRY waits with MAT_LOCK
                // released (a tap can run), ends the wait at once for a sign-out, and takes the SAME app again; the top
                // of the loop re-checks the sign-out first. STOP (the wait bound passed) reports it busy, below.
                SweepBusy.Step step = SweepBusy.step(end, busyTries, busyWaited);
                if (step == SweepBusy.Step.RETRY) {
                    long w = SweepBusy.waitMs(busyTries);
                    busyTries++;
                    busyWaited += w;
                    android.util.Log.i("NowhereChooser", "#130 sweep " + pkg + ": worker lane busy, retry " + busyTries
                            + " in " + (w / 1000) + " s");
                    step(SweepStall.BUSY_WAIT, i + 1, work.size());
                    for (long left = w; left > 0 && !SignOutGate.begun() && !SweepHold.held(); left -= 1000L) {
                        try { Thread.sleep(Math.min(left, 1000L)); }
                        catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
                    }
                    // NWP-20261210-20: the busy exit took back the sweep's claim on this app; the retry claims it again,
                    // under the card's key, so a batch that drained on that release counts on from the card's finished.
                    qBatch(card);
                    qEnqueue(java.util.Collections.singletonList(pkg));
                    i--;
                    continue;
                }
                queued.remove(pkg); // NWP-20261210-20: materializeAndInstall or the catch took back or finished this claim
                // NWP-20270101-10: a Pause or Stop held this app's group between members (STOPPED): not failed.
                if (ok) done++; else if (step == SweepBusy.Step.NEXT && !SweepOutcome.STOPPED.equals(end)) failed++;
                if (!ok && step == SweepBusy.Step.NEXT && SweepFailNotice.hard(end)) hardFailedPkgs.add(pkg);
                android.util.Log.i("NowhereChooser", "#130 sweep " + pkg + " -> " + ok);
                // NWP-20261113-17: the outcome to login.log (AUTO-SWEEP-APP), by index and token only -- never the
                // package. Sent after the unlock, so a slow reply never holds a tap back.
                step(SweepStall.REPORT, i + 1, work.size());
                long appMs = android.os.SystemClock.elapsedRealtime() - appT0;
                // NWP-20270107-08: the app's own time, from the sweep's first hold of MAT_LOCK for it; 0 when it never held it.
                long heldMs = pass.start == 0L ? 0L : android.os.SystemClock.elapsedRealtime() - pass.start;
                String req = SweepOutcome.request(i + 1, work.size(), end, appMs);
                if (req != null) DaemonSocket.roundTrip(req, 5000);
                SweepHealth.advance(android.os.SystemClock.elapsedRealtime()); // NWP-20261227-08: an app's outcome
                // NWP-20270107-08: an app this sweep installed stores its time for this phone (`already`, `restore-only` and
                // every failure store nothing), then the card's estimate for the apps after it, none running, is
                // published BEFORE the outcome is recorded, so the card's ACTION_APP sync reads it.
                if (SweepOutcome.INSTALLED.equals(end)) timings = recordSweepTiming(timingFile, timings, timingDevice, pkg, heldMs);
                publishEstimate(card, plan, i + 1, SweepEstimate.NONE_RUNS);
                // NWP-20261126-05: the landing card ticks this app off (a failed app stays "coming back"). The package
                // rides this package-local broadcast only, never the daemon's request above. Recorded first (RF-002).
                LandingLine.Sweep.outcome(card, pkg, ok);
                try {
                    sendBroadcast(new Intent(LandingNoticeActivity.ACTION_APP).setPackage(getPackageName())
                            .putExtra(LandingNoticeActivity.EXTRA_PKG, pkg).putExtra(LandingNoticeActivity.EXTRA_OK, ok));
                } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: tell the landing card", t); }
                long busyFor = busyWaited;
                busyTries = 0;
                busyWaited = 0;
                if (SweepOutcome.STOPPED.equals(end)) {
                    // NWP-20270101-10: a Pause or Stop held this app's group between members. The pass ends here, as
                    // the held branch above ends it, even on the last app: the card then pauses or stops, and a Resume
                    // takes this app again (its entry point keeps its placeholder and Auto mode).
                    qDrop(SignOutGate.rest(work, i + 1));
                    android.util.Log.i("NowhereChooser", "#130 sweep: " + SweepHold.word() + " inside an app -- "
                            + (work.size() - i - 1) + " app(s) not started");
                    cut = true;
                    break;
                }
                if (step == SweepBusy.Step.STOP) {
                    // NWP-20261118-05: the lane stayed busy past SweepBusy.BOUND_MS. This app and the rest keep their
                    // placeholders for the next sweep (sign-in, resume, the network re-kick, "Install pending apps now").
                    qDrop(SignOutGate.rest(work, i + 1));
                    android.util.Log.i("NowhereChooser", "#130 sweep: worker lane busy for " + (busyFor / 1000) + " s -- "
                            + (work.size() - i) + " app(s) left for the next sweep");
                    break;
                }
            }
            } finally { sweepPass = null; } // NWP-20270107-08
            queued.removeAll(work); // NWP-20261210-20: every exit above took the rest(work, ...) claims back already
        } finally {
            qDrop(queued); // NWP-20261210-20: the sweep's claim on what it did not run; a finished member is untouched
            DaemonSocket.roundTrip("AUTO-SWEEP\n0\n", 30000);
        }
        android.util.Log.i("NowhereChooser", "#130 sweep done: " + done + "/" + work.size() + " materialised"
                + (failed > 0 ? " (" + failed + " failed -- tap still works)" : ""));
        // NWP-20270107-08: how many of the pass's apps had a stored time when it started; never an app or a time.
        android.util.Log.i("NowhereChooser", "#130 sweep: " + plan.timed() + " app(s) had a stored time for this phone");
        // NWP-20261201-13: only a pass that left apps not started is paused or stopped: one that finished every app ends.
        // CONTINUE: a by-hand start ended the pause before this point, and the next pass takes the card, so it stays open.
        SweepHold.Close close = SweepHold.close(card, cut);
        if (close == SweepHold.Close.PAUSE) LandingLine.Sweep.pause(card);
        else if (close == SweepHold.Close.STOP) LandingLine.Sweep.stop(card);
        else if (close == SweepHold.Close.END) LandingLine.Sweep.end(card); // NWP-20261126-05: recorded before the broadcast, as each outcome is
        try { sendBroadcast(new Intent(ACTION_SWEEP_DONE).setPackage(getPackageName())); } // NWP-20261117-40
        catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep done: tell Your apps", t); }
        // NWP-20261126-12: the sweep's counts to the session's day summary (DIAG-EVENT, NWP-20261124-12). Numbers only;
        // the daemon keeps the line only while the session has opted in. An empty work list (a restore-only sweep, or
        // one that waits for Wi-Fi) sends nothing. Bounded (5 s), after the seal hold ends, never under MAT_LOCK.
        if (!work.isEmpty()) {
            String ev = DiagSweepEvent.arg(work.size(), done, failed, android.os.SystemClock.elapsedRealtime() - sweepT0);
            if (ev != null) {
                try {
                    String r = DaemonSocket.roundTrip("DIAG-EVENT\n" + ev + "\n", 5000);
                    if (!"OK".equals(r)) android.util.Log.w("NowhereChooser", "#130 sweep: day summary event -> "
                            + (r.isEmpty() ? "<no answer>" : r.split(" ", 2)[0]));
                } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: day summary event", t); }
            }
        }
        // NWP-20261128-20 (h50 #3): this sweep's older copies are the members of work in OLDER_COPY (the head took out
        // every earlier one). Those Play installed, with Play Store on the profile, get one line. Its own notice: the
        // FG_ID notice is removed with the service (an inference). The count only, never a name.
        java.util.List<String> olderMetas = new ArrayList<>();
        for (String p : work) {
            if (!OLDER_COPY.contains(p)) continue;
            String t = null;
            try {
                t = new String(java.nio.file.Files.readAllBytes(new File(new File(new File(getFilesDir(),
                        "nowhere-appmeta"), p), "meta").toPath()), java.nio.charset.StandardCharsets.UTF_8);
            } catch (Throwable ignore) {}
            olderMetas.add(t);
        }
        if (!olderMetas.isEmpty()) {
            boolean play = false;
            try {
                play = getPackageManager().getPackageInfo(OlderCopy.PLAY,
                        PackageManager.PackageInfoFlags.of(PackageManager.MATCH_ARCHIVED_PACKAGES)) != null;
            } catch (Throwable ignore) {}
            int needPlay = OlderCopy.playCount(olderMetas.toArray(new String[0]), play);
            String line = OlderCopy.endLine(needPlay);
            if (line != null) {
                try {
                    NotificationManager nm = getSystemService(NotificationManager.class);
                    if (nm != null) {
                        Intent open = new Intent(this, ProfileActivity.class)
                                .putExtra(LandingLine.EXTRA_OPEN, LandingLine.OPEN_YOUR_APPS)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                        android.app.PendingIntent pi = android.app.PendingIntent.getActivity(this, OlderCopy.NOTICE_ID,
                                open, android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT);
                        nm.notify(OlderCopy.NOTICE_ID, new Notification.Builder(this, CHANNEL)
                                .setSmallIcon(android.R.drawable.stat_sys_download_done)
                                .setContentTitle(line).setContentIntent(pi).setAutoCancel(true).build());
                    }
                    android.util.Log.i("NowhereChooser", "#130 sweep: " + needPlay
                            + " app(s) with an older stored copy need Play Store -- told once (h50 #3)");
                } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: the Play Store line", t); }
            }
        }
        // NWP-20261208-17: an app that failed and was installed by hand before the pass ended is not a failure
        // (backlog section C, "The Auto sweep's failed-apps notice counts an app the user installed by hand ...").
        // NWP-20270107-36: nor is an app whose data the sign-in could not park, or one that needs it: no notice.
        hardFailedPkgs.removeAll(OD_UNPARKED);
        java.util.List<String> stillFailed = SweepFailNotice.stillMissing(hardFailedPkgs, p -> hasInstalledCode(p));
        int hardFailed = stillFailed.size();
        if (hardFailed < hardFailedPkgs.size()) android.util.Log.i("NowhereChooser", "#130 sweep: "
                + (hardFailedPkgs.size() - hardFailed) + " failed app(s) installed meanwhile -- not counted (NWP-20261208-17)");
        // NWP-20261203-17 (Chester 2026-11-12, "Notice with a count"): a pass with an app that fetch-failed,
        // install-failed or ended in error says how many, and a tap opens Your apps. A later pass that lands apps with
        // none failing clears it. Its own id: the FG_ID notice goes with the service. Counts only. Draft words.
        SweepFailNotice.Act act = SweepFailNotice.afterRecheck(work.size(), done, hardFailedPkgs.size(), hardFailed);
        if (act != SweepFailNotice.Act.KEEP) {
            try {
                NotificationManager nm = getSystemService(NotificationManager.class);
                if (nm != null && act == SweepFailNotice.Act.POST) {
                    Intent open = new Intent(this, ProfileActivity.class)
                            .putExtra(LandingLine.EXTRA_OPEN, LandingLine.OPEN_YOUR_APPS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                    android.app.PendingIntent pi = android.app.PendingIntent.getActivity(this, SweepFailNotice.NOTICE_ID,
                            open, android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT);
                    Notification.Builder b = new Notification.Builder(this, CHANNEL)
                            .setSmallIcon(android.R.drawable.stat_sys_warning)
                            .setContentTitle(SweepFailNotice.title(hardFailed, work.size()))
                            .setContentText(SweepFailNotice.TEXT)
                            .setStyle(new Notification.BigTextStyle().bigText(SweepFailNotice.TEXT))
                            .setContentIntent(pi).setAutoCancel(true);
                    // NWP-20261207-04: "Try again" starts the sweep by hand, the intent "Install pending apps now"
                    // sends. Its own try: a throw here leaves the notice without the action. The tap does not
                    // cancel the notice; the pass it starts replaces it (POST) or clears it (CANCEL).
                    if (SweepFailNotice.offersRetry(act)) {
                        try {
                            // Not `retry`: sweepAuto already holds a List<String> retry (NWP-20261012-04).
                            Intent retryTap = new Intent(this, UnarchiveService.class)
                                    .setAction(SweepFailNotice.ACTION_RETRY)
                                    .putExtra(EXTRA_SWEEP, true).putExtra(EXTRA_BY_HAND, true);
                            android.app.PendingIntent rpi = android.app.PendingIntent.getForegroundService(this,
                                    SweepFailNotice.RETRY_REQUEST, retryTap,
                                    android.app.PendingIntent.FLAG_IMMUTABLE
                                            | android.app.PendingIntent.FLAG_UPDATE_CURRENT);
                            b.addAction(new Notification.Action.Builder((android.graphics.drawable.Icon) null,
                                    SweepFailNotice.RETRY, rpi).build());
                        } catch (Throwable t) {
                            android.util.Log.w("NowhereChooser", "#130 sweep: the Try again action", t);
                        }
                    }
                    nm.notify(SweepFailNotice.NOTICE_ID, b.build());
                    android.util.Log.i("NowhereChooser", "#130 sweep: " + hardFailed + " of " + work.size()
                            + " app(s) failed -- told");
                } else if (nm != null && act == SweepFailNotice.Act.CANCEL) {
                    nm.cancel(SweepFailNotice.NOTICE_ID);
                }
            } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: the failed-apps notice", t); }
        }
    }

    /** NWP-20261208-23 (backlog: "After sign-in lands on the home screen, about 15 s pass with no sign that the Auto apps
     *  are coming"): the landing card in its waiting state. READ-ONLY: it runs inside the switch-landing's 15 s (see
     *  ChooserActivity.kickAutoMaterialise), so it writes no stamp and folds nothing; sweepAuto still does both, and adopts
     *  this card only when its rows are the same (LandingLine.sameRows). The list and the network rule are the ones
     *  sweepAuto reads. GET-PREFETCH-METERED is lock-free in the daemon, so this never waits on sessionMu. Nothing when a
     *  sweep runs (it shows its own card) or is held (a held sweep shows no card, and a paused card keeps its record).
     *  The reads take time, so the card is shown only by Sweep.beginWaiting(ticket, rows, publish): it refuses, under the
     *  lock Sweep.begin takes, when a landing start came after {@code ticket}, runs, or has an open card, and it sets
     *  WAITING_CARD under that lock (RF-002), so a landing start's take sees every recorded card. After the card is
     *  recorded, a card block may take it before the start below: an adopted card still starts (it is the running card),
     *  a dropped or replaced one does not (Sweep.gone). */
    private void showWaitingCard(long ticket) {
        if (SweepJoin.running() || SweepHold.held()) return;
        java.util.List<String> work = pendingAutoApps(this, false);
        work.removeAll(OLDER_COPY);
        if (!work.isEmpty() && !AutoSweepNet.mayFetch(false,
                AutoSweepNet.meteredAllowed(daemon("GET-PREFETCH-METERED\n")),
                ChooserActivity.onWifiCtx(this), ChooserActivity.hasInternetCtx(this))) work.clear();
        File stamp = new File(getNoBackupFilesDir(), "landing-line-shown");
        if (!LandingLine.show(true, work.size(), readLandingStamp(stamp), landingSerial())) return;
        String[] rows = LandingLine.cardPkgs(work, p -> ProfileActivity.appDeps(this, p), p -> hasInstalledCode(p));
        // RF-002: the record and WAITING_CARD are set under one lock, so a landing start's take cannot miss the card.
        long w = LandingLine.Sweep.beginWaiting(ticket, rows, WAITING_CARD::set);
        if (w == 0L) {
            android.util.Log.i("NowhereChooser", "#130 landing card (waiting): a landing start or an open card came first");
            landingCardNote("waiting-refused", rows.length); // NWP-20261227-30
            return;
        }
        if (LandingLine.Sweep.gone(w)) { // a card block dropped it, or its begin replaced it: no card from here
            WAITING_CARD.compareAndSet(w, 0);
            landingCardNote("waiting-gone", rows.length); // NWP-20261227-30
            return;
        }
        startActivity(new Intent(this, LandingNoticeActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(LandingNoticeActivity.EXTRA_COUNT, rows.length)
                .putExtra(LandingNoticeActivity.EXTRA_PKGS, rows)
                .putExtra(LandingNoticeActivity.EXTRA_SWEEP, w));
        landingCardNote("waiting-started", rows.length); // NWP-20261227-30
        android.util.Log.i("NowhereChooser", "#130 landing card (waiting): " + rows.length + " row(s)");
    }

    /** NWP-20261227-30 (backlog "A sign-in's Auto sweep ran but its landing card never appeared"): one landing-card
     *  decision to login.log, as "LANDING-CARD\n<code> <rows> <proc_s>\n" (core/agent/landing_card.go). code is one of
     *  LandingLine.CARD_CODES; rows a count; no package name. A failed send is lost and changes nothing: it never
     *  throws, and it holds the caller at most LandingLine.NOTE_CAP_MS (2 s) in all. The bound comes from
     *  LandingLine.within, not from the socket: DaemonSocket.connect alone may wait CONNECT_CAP_MS (8 s) on a wedged
     *  daemon (RF-001). Package-local: LandingNoticeActivity sends its "drawn" through it. */
    static void landingCardNote(String code, int rows) {
        try {
            final long secs = procSecs();
            LandingLine.within(LandingLine.NOTE_CAP_MS, () -> DaemonSocket.roundTrip(
                    "LANDING-CARD\n" + code + " " + rows + " " + secs + "\n", (int) LandingLine.NOTE_CAP_MS));
        } catch (Throwable ignored) { }
    }

    /** NWP-20261227-30: how long this chooser process has been up, in seconds, 0..86400. A fresh process after a kill
     *  reads small. */
    private static long procSecs() {
        long s = (android.os.SystemClock.elapsedRealtime() - android.os.Process.getStartElapsedRealtime()) / 1000;
        return Math.max(0L, Math.min(86400L, s));
    }

    /** NWP-20261227-30: a started card whose activity was not created DRAWN_CHECK_MS later is reported "not-drawn"
     *  (Android refused or dropped the start). It runs on its own short-lived thread and changes nothing else. */
    private static void landingCardDrawnCheck(long card, int rows) {
        try {
            Thread th = new Thread(() -> {
                try { Thread.sleep(LandingLine.DRAWN_CHECK_MS); } catch (InterruptedException e) { return; }
                if (LandingNoticeActivity.createdFor != card) landingCardNote("not-drawn", rows);
            }, "nowhere-landing-drawn");
            th.setDaemon(true);
            th.start();
        } catch (Throwable ignored) { }
    }

    /** NWP-20261122-15: this sign-in's key for the landing line, the Android user's serial (new at every sign-in,
     *  unchanged across a cold-lock resume). A negative serial or a failed read is null, and null shows nothing. */
    private String landingSerial() {
        try {
            long s = ((android.os.UserManager) getSystemService(Context.USER_SERVICE))
                    .getSerialNumberForUser(android.os.Process.myUserHandle());
            return s < 0 ? null : Long.toString(s);
        } catch (Throwable t) { return null; }
    }

    /** NWP-20261122-15: the serial the landing line was last shown for, or null when there is no readable stamp. */
    private static String readLandingStamp(File f) {
        if (!f.isFile()) return null;
        try {
            return new String(java.nio.file.Files.readAllBytes(f.toPath()), java.nio.charset.StandardCharsets.UTF_8).trim();
        } catch (Throwable t) { return null; }
    }

    /** MATERIALIZE-APP over the login socket, then install the fetched APK set. Returns true on install success
     *  (the OS completes the unarchival by observing the package install). The materialised bytes are ALWAYS
     *  deleted afterward, even on a timed-out/failed reply (amnesia + reclaim). `quiet` (#130, the auto sweep)
     *  suppresses the user-facing beats -- the "Getting ready" card, the launch, the reclaim arm -- and the
     *  whole call is serialized item-wise against every other materialise (MAT_LOCK), with a fast-path so the
     *  loser of a tap-vs-sweep race no-ops instead of re-downloading. */
    private boolean materializeAndInstall(String pkg, boolean quiet) {
        MAT_LOCK.lock();
        try {
            matEnd = SweepOutcome.ERROR; // NWP-20261113-17: an exit that records nothing reads `error`
            matRan = true; // NWP-20261210-20: only the declined ask clears it
            if (matHoldable) sweepHeld(); // NWP-20270107-08: the sweep holds MAT_LOCK for this app: its time starts
            // placeholder=true: every caller holds one (a tap's unarchive) or a sweep work item, which pendingAutoApps
            // admitted with a placeholder, or with neither it nor code and no entry point to ride (NWP-20261207-07):
            // true makes that orphan AUTO_INSTALL, a fresh install as a dep's is. It is only read when there is no code.
            final boolean code = hasInstalledCode(pkg);
            final int action = autoAction(code, code && odRestored(pkg), true);
            if (action == AUTO_WHOLE) {
                if (!quiet) launchApp(pkg); // the tap's app is already whole (the sweep landed it) -> just open it
                noteSeen(pkg);
                qFinish(pkg); // NWP-20260822-12: already-whole still leaves the queue, or the total never drains
                matEnd = SweepOutcome.ALREADY;
                return true;
            }
            if (action == AUTO_RESTORE_ONLY) {
                // NWP-20261012-04: it has code -- installed after this item was queued (the App store, Play, a
                // sideload, an earlier install of ours that outlived its wait). Never fetch or install over it: retry
                // its restore, and open it if this was a tap.
                restoreOnlyLocked(pkg);
                if (!quiet) launchApp(pkg);
                noteSeen(pkg);
                qFinish(pkg);
                matEnd = SweepOutcome.RESTORE_ONLY;
                return true;
            }
            boolean ok = materializeLocked(pkg, quiet);
            if (ok) noteSeen(pkg);
            // Success, failure and the fail-fast abort all retire the entry point. ~~qDrop has already removed it
            // on the abort path; qFinish on an absent member is a no-op, so the double call is safe.~~ (Superseded by
            // NWP-20261210-20: the abort's qDrop(group) takes back only the group's claim, so a member the sweep or a
            // tap also queued is still pending here, and qFinish counts it done, as a failed app always was.)
            // NWP-20261210-20: an exit that ran nothing (the declined ask, a busy worker lane) takes back only the
            // caller's claim, so the app stays counted while another producer still carries it, and is never done.
            // NWP-20270101-10: a group held by a Pause or Stop (STOPPED) did not finish either: it is taken back too.
            if (!matRan || SweepOutcome.BUSY.equals(matEnd) || SweepOutcome.STOPPED.equals(matEnd))
                qDrop(java.util.Collections.singletonList(pkg));
            else qFinish(pkg);
            return ok;
        } finally {
            MAT_LOCK.unlock();
        }
    }

    /** NWP-20260821-15: add pkg to the session-presence receipt after we have positively seen it whole.
     *
     *  Mostly redundant with the snapshot the sweep worker takes -- an archived placeholder already counts as
     *  present there -- but it closes the gap where a placeholder is raised, or a group dep pulled in, AFTER that
     *  snapshot: without this such an app is missing from the receipt, so uninstalling it would leave its keep
     *  line in place and the roam would bring it back. Only ever ADDS a package we watched become installed, so
     *  it can enable a prune only under exactly the condition the prune is for. */
    private void noteSeen(String pkg) {
        try { StoreInstaller.noteAppSeen(this, pkg); }
        catch (Throwable t) { android.util.Log.w("NowhereChooser", "noteAppSeen " + pkg, t); }
    }

    private boolean materializeLocked(String pkg, boolean quiet) {
        // group-materialize (DIA-20260802): if the tapped package has on-demand DEPS -- the launcher-less members of
        // its sandboxed-play group (Play Store -> Play Services / GSF) OR the gms provider for a Play-Services client
        // (YouTube -> Play Services, DIA-20260802-13) -- bring them back FIRST, fully installed + data-restored +
        // account-reloaded (each dep's RESTORE-ODDATA -> odrestore fires the #sys reload + checkin for gms) so the
        // entry point finds Services on first launch. appDeps resolves them from the roamed nowhere-appkeep /
        // nowhere-playdeps and is empty for a plain app, so this is a no-op there. The entry point's own materialise
        // below is unchanged. A per-item progress notification (updateNotice) shows "Downloading <app> (n of m)"
        // across the whole set, since the framework's own unarchive ring on the icon times out during the long fetch.
        java.util.List<String> deps = new ArrayList<>();
        // DIA-20260804: drop deps that are ALREADY materialised. appDeps resolves from the roamed nowhere-appkeep /
        // nowhere-playdeps FILES, which record what the user opted into -- not what is currently installed -- so a
        // second tap in the same session re-listed the whole stack. Observed on lynx: tap Ring (pulls gms + vending,
        // opens fine), then tap YouTube -> "downloading 3" and gms re-fetched from the store even though it was
        // installed and RUNNING. That is not just the wasted minutes on a several-hundred-MB app: installApks
        // re-installs over the live, signed-in gms, which restarts it and re-runs the whole gap-process/keystore
        // dance the carry works hard to get right. Skipping is safe precisely BECAUSE the file is the opt-in record
        // -- a dep that is present with code needs nothing done to it, and one that is missing or is still an
        // APK-less archived placeholder (sourceDir empty) is not usable and must still be fetched.
        // Skipping requires BOTH halves of a materialise, not just the install. materializeMember returns the
        // installApks result and only LOGS the RESTORE-ODDATA reply, and installApks' 120s commit latch can time
        // out while PMS finishes the install anyway -- so "has an APK" genuinely does not imply "its data came
        // back". Before this filter existed, a later tap re-ran the member and got another shot at the restore;
        // keying the skip on the install alone would remove that self-heal permanently. For gms that is
        // unrecoverable within the session: roamd's odrestore is the ONLY site that clears acct-deferred-<uid>
        // and runs wait_acct_authenticator + acct_reload + the checkin kick, so a gms installed-but-not-restored
        // would leave the Google account gone with no tap left to retry.
        // NWP-20261012-04: that self-heal is kept WITHOUT the re-download and reinstall, for every dep with code
        // (ours or anyone's): it gets RESTORE-ODDATA again here -- the same verb, so gms still gets its account
        // reload -- and is not fetched.
        // An unconfirmed restore does not fail the group -- the dep's code is live, so the stack is not broken.
        java.util.List<String> depRestoreOnly = new ArrayList<>();
        deps.addAll(pendingDeps(pkg, depRestoreOnly));
        for (String dep : depRestoreOnly) restoreOnlyLocked(dep);
        // dn-1023 #5 (DECIDED 2026-10-24, docs/product-decisions.md; NWP-20261114-14): a TAP that is about to fetch a
        // Play-stack member shows the size and asks first. `quiet` (the #130 Auto sweep) is never asked: an app set to
        // Auto is not. The size is an ESTIMATE: a tap may install the catalog's newer entry point instead of the sealed
        // copy (Q050, the tap update below), while the Play-stack deps are always the sealed copy, so the question
        // says "About". A failed or slow size read shows the size-unknown line instead. NO and TIMEOUT return before
        // qEnqueue(group) and fetch nothing -- the same path as an abandoned dep: the worker reports the unarchival
        // error, the placeholder stays, the icon returns, and the next tap asks again.
        // NWP-20261205-12: a Your apps tap already asked and the user chose Download; take its one-shot mark so the
        // question is not asked twice. `quiet` never takes the mark.
        boolean asked = !quiet && PlayFetchAsk.CONFIRMED.take(pkg, System.currentTimeMillis());
        if (!asked && PlayFetchAsk.needsAsk(quiet, deps,
                d -> ProfileActivity.isStackMember(this, d) || ProfileActivity.GMS_PKG.equals(d))) {
            java.util.List<String> sized = new ArrayList<>(deps);
            sized.add(pkg);
            long bytes = PlayFetchAsk.parseSize(DaemonSocket.roundTrip(
                    "APP-FETCH-SIZE\n" + String.join(" ", sized) + "\n", PlayFetchAsk.SIZE_READ_MS));
            PlayFetchAsk.Reply a = PlayFetchAskActivity.ask(this, pkg, bytes, PlayFetchAsk.WAIT_MS);
            if (a != PlayFetchAsk.Reply.YES) {
                android.util.Log.i("NowhereChooser", "materialise of " + pkg + " not started: the Play-stack "
                        + "download was not confirmed (" + a + ") -- leaving the placeholder for a retry");
                // NWP-20261113-17: never reached from the Auto sweep (`quiet` is never asked); recorded as ERROR, the
                // token for an exit the sweep cannot name, so every exit of this method still records one.
                matRan = false; // NWP-20261210-20: nothing ran, so materializeAndInstall releases the caller's claim
                matEnd = SweepOutcome.ERROR;
                return false;
            }
        }
        // NWP-20260822-12: enqueue the WHOLE group -- deps and entry point -- BEFORE fetching any of it. That is
        // what makes a tapped app visible while it waits behind the #130 sweep, and what makes the denominator
        // the union of everything outstanding instead of this one loop's length. The per-member position and the
        // byte bar are unchanged (#84); only who owns the count moved.
        java.util.List<String> group = new ArrayList<>(deps);
        group.add(pkg);
        qEnqueue(group);
        int landed = 0; // NWP-20270101-10: the members installed so far, for the held line's count
        for (String dep : deps) {
            // NWP-20270101-10: an Auto sweep item reads the hold between members, not only between items, so a Pause
            // or Stop during a dep installs nothing more of the group. The first check also holds a Pause made while
            // the item waited for MAT_LOCK. The members landed stay (pendingDeps skips them next time); the entry
            // point keeps its placeholder and Auto mode for a Resume. Counts only: never a package.
            if (matHoldable && SweepHold.held()) {
                qDrop(group);
                android.util.Log.i("NowhereChooser", "#130 sweep: held inside a group -- " + (group.size() - landed)
                        + " of " + group.size() + " member(s) left for a Resume");
                matEnd = SweepOutcome.STOPPED;
                return false;
            }
            qStart(dep);
            cardDepStarted(dep);
            boolean dok = materializeMember(dep);
            android.util.Log.i("NowhereChooser", "app dep " + dep + " -> " + dok);
            // DIA-20260803-03: FAIL FAST. Installing the entry point when a dependency did not land leaves the user
            // with a real, launchable app on a BROKEN stack -- for a Play-Services client that is the "Get Google
            // Play Services" / "device not compatible" dead end, and it is WORSE than not installing, because
            // completing the unarchive consumes the archived placeholder: the tap that would retry the deps is gone
            // and only another roam can recover it. Observed on odtest4: a false timeout on gms (fixed separately)
            // left Ring installed and unusable. Aborting instead keeps the placeholder, and the worker's
            // reportUnarchivalStatus(UNARCHIVAL_GENERIC_ERROR) resets the icon so the next tap retries the whole
            // group. ~~That retry re-fetches the group from the store rather than resuming -- this path has NO local
            // chunk cache (roamd's materializeapp never exports NOWHERE_CHUNK_CACHE, rm -rf's .appcode/<pkg> first,
            // materializeDeferred writes O_TRUNC, and both materialise paths rmTree in their finally) -- so a retry
            // costs the full download again.~~ SUPERSEDED by NWP-20261210-10: the restore-app verb keeps the sealed
            // chunks a failed try landed in .appcode/.odchunks, which none of those removals touches, so a retry
            // fetches only the chunks an earlier try did not land. Still the right trade: expensive-but-recoverable
            // beats a cheap dead end.
            // KNOWN NARROW COST: usesPlayServices only tests for the gms.version marker, which any app linking a
            // Play/Firebase library carries, so a SOFT client that would have run degraded (analytics dead, app fine)
            // now also declines to install when a dep fetch fails. Accepted because that outcome is retryable while
            // the one it replaces is not, and because the false-timeout fix removes the dominant cause of dep
            // failure; if it bites in practice the fix is a bounded escape hatch (proceed + warn after N straight
            // failures for a non-stack-member client), NOT keying off isStackMember -- Ring, the app this exists
            // for, is itself a non-stack-member.
            if (!dok) {
                android.util.Log.w("NowhereChooser",
                        "abort materialise of " + pkg + ": dep " + dep + " failed -- leaving the placeholder for a retry");
                // NWP-20260822-12: this group is abandoned -- drop its whole remaining membership, or the total
                // keeps counting apps that are never coming, which is the same lie in a different disguise.
                if (OD_UNPARKED.contains(dep)) OD_UNPARKED.add(pkg); // NWP-20270107-36: an app that needs it stays out too
                qDrop(group);
                if (depBusy) { matEnd = SweepOutcome.BUSY; return false; } // NWP-20261118-05: the lane was busy, nothing ran
                matEnd = SweepOutcome.FETCH_FAILED; // NWP-20261113-17: a dependency did not land
                return false;
            }
            cardDepLanded(dep);
            qFinish(dep);
            landed++;
        }
        if (matHoldable && SweepHold.held()) { // NWP-20270101-10: the same hold, before the entry point
            qDrop(group);
            android.util.Log.i("NowhereChooser", "#130 sweep: held inside a group -- " + (group.size() - landed)
                    + " of " + group.size() + " member(s) left for a Resume");
            matEnd = SweepOutcome.STOPPED;
            return false;
        }
        qStart(pkg); // #84: the entry point is the last member -- its position now comes from the queue
        File dir = new File(new File(getFilesDir(), ".appcode"), pkg);
        try {
            final CharSequence label = archivedLabel(pkg); // capture now (still archived); any install clears it
            // Q050 (decided 2026-10-20, NWP-20261112-06): a TAP installs the catalog's newer version from the same
            // signer instead of the sealed copy; the Auto sweep (quiet) and the group deps keep the sealed copy.
            // TRUE = installed, FALSE = stop (the PM owns a PENDING commit; ERR-CANCELLED is a forward guard),
            // null = the sealed copy, as before.
            Boolean tu = quiet ? null : tapUpdateLocked(pkg);
            if (Boolean.FALSE.equals(tu)) { matEnd = SweepOutcome.INSTALL_FAILED; return false; }
            boolean ok;
            if (Boolean.TRUE.equals(tu)) {
                ok = true;
            } else {
                step(SweepStall.FETCH); // NWP-20261203-03
                rmTree(dir); // a failed FETCH-APP's leftovers must never mix into the sealed set
                String reply = daemonMaterialize(pkg);
                android.util.Log.i("NowhereChooser", "MATERIALIZE-APP " + pkg + " -> " + reply);
                if (reply == null || !reply.startsWith("OK")) { // NONE | LOCAL | ERR-* | timeout
                    if (SweepBusy.isBusy(reply)) {
                        // NWP-20261118-05: the worker lane was busy, so nothing ran. Leave the queue uncounted:
                        // materializeAndInstall's qFinish would count the app done, and the sweep's retry re-queues it.
                        qDrop(group);
                        matEnd = SweepOutcome.BUSY;
                        return false;
                    }
                    matEnd = SweepOutcome.FETCH_FAILED;
                    return false;
                }
                List<File> apks = new ArrayList<>();
                File[] kids = dir.listFiles();
                if (kids != null) for (File k : kids) if (k.isFile() && k.getName().endsWith(".apk")) apks.add(k);
                if (apks.isEmpty()) {
                    android.util.Log.w("NowhereChooser", "no materialised apk for " + pkg);
                    matEnd = SweepOutcome.FETCH_FAILED;
                    return false;
                }
                // NWP-20261119-15 (Q055 and h49 #1, docs/product-decisions.md): on Endospore, a Play client with no Play
                // Store on this profile and none in its group keeps its placeholder. A tap asks first ("Install anyway"
                // installs); the Auto sweep never asks. The exit is the dep abort's: the worker resets the icon.
                // Diaspore has no gmscompat, so nothing here reads the APK or PM. A stack member never asks for itself.
                step(SweepStall.VERSION); // NWP-20261203-03: the PackageManager reads up to the install
                boolean endospore = false;
                if (!ProfileActivity.isStackMember(this, pkg) && !ProfileActivity.GMS_PKG.equals(pkg)
                        && !ProfileActivity.GSF_PKG.equals(pkg) && !ProfileActivity.VENDING_PKG.equals(pkg)) {
                    try { getPackageManager().getApplicationInfo("app.grapheneos.gmscompat", 0); endospore = true; }
                    catch (PackageManager.NameNotFoundException ignore) {}
                }
                boolean apkNeedsPlay = false, stackPresent = false;
                if (endospore) {
                    File base = new File(dir, "base.apk");
                    try {
                        android.content.pm.PackageInfo pi = getPackageManager().getPackageArchiveInfo(
                                base.getPath(), PackageManager.GET_META_DATA);
                        apkNeedsPlay = pi != null && pi.applicationInfo != null && pi.applicationInfo.metaData != null
                                && pi.applicationInfo.metaData.containsKey(PlayNeed.MARKER);
                    } catch (Throwable t) {
                        android.util.Log.w("NowhereChooser", "play marker of " + pkg + " not read, installing", t);
                    }
                    try { // installed or archived in this user; MATCH_ARCHIVED_PACKAGES is a long, so PackageInfoFlags
                        stackPresent = getPackageManager().getPackageInfo(ProfileActivity.VENDING_PKG,
                                PackageManager.PackageInfoFlags.of(PackageManager.MATCH_ARCHIVED_PACKAGES)) != null;
                    } catch (Throwable ignore) {}
                }
                PlayNeed.Verdict need = PlayNeed.decide(endospore, apkNeedsPlay, stackPresent,
                        deps.contains(ProfileActivity.VENDING_PKG), quiet);
                if (need != PlayNeed.Verdict.INSTALL) {
                    PlayFetchAsk.Reply a = need == PlayNeed.Verdict.ASK
                            ? PlayNeedAskActivity.ask(this, label, PlayNeed.WAIT_MS) : null;
                    if (a != PlayFetchAsk.Reply.YES) {
                        android.util.Log.i("NowhereChooser", "materialise of " + pkg + " held: no Play Store on this "
                                + "profile (" + (a == null ? "auto" : a) + ") -- leaving the placeholder");
                        rmTree(dir);
                        matEnd = SweepOutcome.NEEDS_PLAY;
                        return false;
                    }
                }
                // NWP-20261126-07 (h50 #3): the quiet path (the sweep, a remembered tap) reads the fetched copy's version
                // against the placeholder's before the install. An older copy cannot unarchive (PackageInstaller refuses
                // it), so it is not installed and the sweep does not fetch it again this session. An unreadable version
                // installs as before. A tap still tries the install.
                if (quiet) {
                    long fetchedVc = -1, placeholderVc = -1;
                    try {
                        android.content.pm.PackageInfo fi = getPackageManager().getPackageArchiveInfo(
                                new File(dir, "base.apk").getPath(), 0);
                        if (fi != null) fetchedVc = fi.getLongVersionCode();
                    } catch (Throwable ignore) {}
                    try { // the archived placeholder; MATCH_ARCHIVED_PACKAGES is a long, so PackageInfoFlags
                        android.content.pm.PackageInfo ai = getPackageManager().getPackageInfo(pkg,
                                PackageManager.PackageInfoFlags.of(PackageManager.MATCH_ARCHIVED_PACKAGES));
                        if (ai != null) placeholderVc = ai.getLongVersionCode();
                    } catch (Throwable ignore) {}
                    if (OlderCopy.older(fetchedVc, placeholderVc)) {
                        android.util.Log.i("NowhereChooser", "materialise of " + pkg + " skipped: stored copy "
                                + fetchedVc + " < placeholder " + placeholderVc
                                + " -- older stored copy -- not installed, not fetched again this session (h50 #3)");
                        OLDER_COPY.add(pkg);
                        rmTree(dir);
                        matEnd = SweepOutcome.OLDER_COPY;
                        return false;
                    }
                }
                step(SweepStall.INSTALL); // NWP-20261203-03
                updateNoticePhase("Installing"); // -16: the bytes are done; name the commit beat instead of sitting full
                ok = installApks(pkg, apks);
                // NWP-20261120-44: a stored set whose APKs come from two versions is refused by PackageInstaller
                // ("version code <a> inconsistent with <b>"), and the base.apk check above cannot see it when the base
                // is current. It is an older copy in every way that matters: the same set is refused at every fetch,
                // and Play installs a whole current one. So it ends as one, on a tap too.
                if (!ok && OlderCopy.mixedSet(lastInstallMsg)) {
                    android.util.Log.i("NowhereChooser", "materialise of " + pkg + " refused: the stored APKs mix two "
                            + "versions -- older stored copy -- not fetched again this session (NWP-20261120-44)");
                    OLDER_COPY.add(pkg);
                    rmTree(dir);
                    matEnd = SweepOutcome.OLDER_COPY;
                    return false;
                }
            }
            // NWP-20261113-17: the sealed copy (or a tap's catalog update) that installed is `installed`. A throw in the
            // restore beat below still ends the call as `error`, in the catch.
            matEnd = ok ? SweepOutcome.INSTALLED : SweepOutcome.INSTALL_FAILED;
            if (ok) {
                // #204: installApks completed the unarchive, so the framework's download/install progress ring on the
                // icon is now gone -- show "Getting <app> ready…" HERE to cover only the remaining data/perms-restore +
                // launch beat, so it never overlaps the ring. Dismissed in the worker finally once launchApp has opened
                // the real app over it. (#130: the quiet sweep shows nothing -- there was no tap to answer.)
                if (!quiet) showMaterializing(label);
                updateNoticePhase("Setting up"); // -16: the data-restore beat
                // #204: record that this on-demand app was MATERIALISED this session, so capturePerms trusts its LIVE
                // grants (honouring any in-session revoke) rather than carrying forward its pre-session grants if
                // #206 re-archives it before logoff. The marker lives in the roamed-user CE dir, which is SEALED +
                // RESTORED -- so it does NOT self-clear (the CE *content* rides the seal into the next ephemeral user).
                // roamd rm's it at roam-in (nowhere_roamd.sh `in`, after hold_ondemand) so it reflects ONLY this
                // session by logoff; without that reset a once-materialised app would be mis-classified forever and
                // lose its carry-forward grants on every dormant roam (DIA-20260726-08).
                try (java.io.FileWriter mw = new java.io.FileWriter(new File(getFilesDir(), "nowhere-od-materialised"), true)) {
                    mw.write(pkg + "\n");
                } catch (Throwable ignore) {}
                // #204: the REAL APK is now installed (pkg has a packages.list appId + an app-owned data dir), so
                // tell the daemon to move this app's held CE+DE data back into place and re-grant its runtime perms
                // BEFORE we open it -- at login it was an APK-less archived placeholder, so hold_ondemand parked its
                // restored data (else installd would have wiped it) and pm grant no-op'd on it. Best-effort: a non-OK
                // reply still opens the app; both sides log so a data/perm miss is diagnosable, and the daemon never
                // destroys the hold on a failed move (recoverable on the next login+tap).
                step(SweepStall.RESTORE); // NWP-20261203-03
                // NWP-20261202-38: one restore per install (OdRestoreOnce) -- a later sender takes this one's reply
                String rr = OdRestoreOnce.send(pkg, installStamp(this, pkg), () -> daemon("RESTORE-ODDATA\n" + pkg + "\n"), m -> android.util.Log.i("NowhereChooser", m));
                android.util.Log.i("NowhereChooser", "RESTORE-ODDATA " + pkg + " -> " + rr);
                // Mark ONLY on a confirmed OK ("OK <pkg>" | "OK NOSRC"), so a later sweep or tap retries the
                // restore of anything whose restore did not land -- restore-only, never a reinstall
                // (NWP-20261012-04). Marked here too, not just in materializeMember: Play Store is a DEP of a YouTube
                // tap but the ENTRY POINT of its own tap, and it must be skippable either way.
                if (rr != null && rr.startsWith("OK")) markOdRestored(pkg);
                else android.util.Log.w("NowhereChooser", "RESTORE-ODDATA " + pkg + " unconfirmed -- the next sweep or tap retries the restore only");
                // NWP-20261005-14: wake a MESSAGING app the sweep restored. A fresh install is in Android's stopped
                // state, which blocks every broadcast to it -- FCM included -- until a component of it is started, so
                // a restored chat app stayed silent until the user happened to open it (frankel 0.5.42: Authenticator
                // and Amazon still stopped=true after the sweep). Chester, 2026-10-05: "wake messaging apps only".
                // Only after a CONFIRMED restore: woken before its data is back, an app could start fresh and register
                // itself anew. A tap needs none of this -- it launches the app, which unstops it.
                // NWP-20261012-06: which apps is the user's "Wake for notifications" check, defaulting to messaging.
                if (quiet && rr != null && rr.startsWith("OK") && wakeOnRestore(this, pkg)) unstop(this, pkg);
                if (!quiet) {
                    launchApp(pkg); // #205 UX: tap-once opens. The framework's own unarchive-complete auto-launch
                                    // does NOT fire for our custom materialise path, so open it ourselves.
                    // #206: now that an on-demand app is materialised, start the idle-reclaim sweep (runs in THIS
                    // roamed user). No-op re-arm if already scheduled; the chain self-cancels at the logoff
                    // user-stop. The #130 auto sweep never arms it: auto apps are not reclaim candidates
                    // (ondemandKeepSet is strictly on-demand), and a tap will arm it when it matters.
                    ReArchiveReceiver.arm(this, System.currentTimeMillis() + ReArchiveReceiver.CHECK_MS);
                }
            }
            return ok;
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "materialize " + pkg, t);
            matEnd = SweepOutcome.ERROR;
            return false;
        } finally {
            rmTree(dir); // ALWAYS: even a late worker's output must not linger as cleartext in the roamed CE dir
        }
    }

    /** Q050 (decided 2026-10-20, docs/product-decisions.md; NWP-20261112-06): the tap's update. Called under MAT_LOCK
     *  from a tap only (materializeLocked's `quiet ? null :`), never from the Auto sweep or a group dep. When the
     *  catalog pins a version NEWER than the archived package's from one of ITS signers, fetches it (FETCH-APP, the
     *  daemon pins the signer from the signed catalog) and installs it (StoreInstaller.installStaged, which re-pins
     *  the staged APK's signer). Returns
     *  - TRUE: the catalog's version is installed; the caller skips the sealed fetch and restores the parked data
     *    through its own RESTORE-ODDATA, as for the sealed copy;
     *  - null: take the sealed copy (no newer pin, another signer, an unreadable package, no daemon, nApps is
     *    installing the same package, or a failed fetch or install);
     *  - FALSE: stop. PENDING: the package manager owns the commit, and AppInstallReceiver.heal restores the data if
     *    it lands. ERR-CANCELLED is a FORWARD GUARD for a cancel-aware FETCH-APP; today's FETCH-APP never answers it.
     *  On an OK install it records the app's Play dependency, as installApks does on STATUS_SUCCESS (NWP-20260827-10:
     *  install is the only moment an on-demand app's manifest is readable); installStaged does not record it. */
    private Boolean tapUpdateLocked(String pkg) {
        long sealedVc;
        java.util.List<String> certs = new ArrayList<>();
        try {
            android.content.pm.PackageInfo pi = getPackageManager().getPackageInfo(pkg,
                    PackageManager.PackageInfoFlags.of(
                            PackageManager.MATCH_ARCHIVED_PACKAGES | PackageManager.GET_SIGNING_CERTIFICATES));
            if (pi == null || pi.signingInfo == null) return null;
            android.content.pm.Signature[] sigs = pi.signingInfo.getApkContentsSigners();
            if (sigs == null) return null;
            for (android.content.pm.Signature s : sigs) if (s != null) certs.add(TapUpdate.certHex(s.toByteArray()));
            sealedVc = pi.getLongVersionCode();
        } catch (Throwable t) {
            return null;
        }
        if (sealedVc <= 0) return null; // an unreadable version must never make every pin look newer
        TapUpdate.Pin pin = TapUpdate.parse(DaemonSocket.roundTrip("CATALOG-PIN\n" + pkg + "\n", 10000));
        if (!TapUpdate.takeCatalog(sealedVc, certs, pin)) return null;
        if (!StoreInstaller.IN_FLIGHT.add(pkg)) {
            android.util.Log.i("NowhereChooser", "tap-update " + pkg + " sealed=" + sealedVc + " catalog=" + pin.vc
                    + " -> SEALED (the store is installing it)");
            return null;
        }
        int out;
        try {
            String reply = daemon("FETCH-APP\n" + pkg + " " + pin.vc + "\n");
            String verdict = null;
            if (reply != null && reply.startsWith("OK ")) {
                updateNoticePhase("Installing");
                verdict = StoreInstaller.installStaged(this, pkg, StoreSignerPin.fromFetchReply(reply, pkg));
                StoreInstaller.dropManifestLine(this, pkg);
                if (StoreInstaller.OK.equals(verdict)) {
                    // NWP-20260827-10, as installApks on STATUS_SUCCESS: the only moment this on-demand app's (possibly
                    // newly Play-dependent) manifest is readable. installStaged does not record it, and neither does heal.
                    try { ProfileActivity.recordPlayDepAtInstall(this, pkg); } catch (Throwable ignore) {}
                }
            }
            out = TapUpdate.afterFetch(reply, verdict);
            android.util.Log.i("NowhereChooser", "tap-update " + pkg + " sealed=" + sealedVc + " catalog=" + pin.vc
                    + " fetch=" + reply + " install=" + verdict + " -> "
                    + (out == TapUpdate.INSTALLED ? "INSTALLED" : out == TapUpdate.STOP ? "STOP" : "SEALED"));
        } finally {
            StoreInstaller.IN_FLIGHT.remove(pkg);
        }
        if (out == TapUpdate.INSTALLED) return Boolean.TRUE;
        if (out == TapUpdate.STOP) return Boolean.FALSE;
        return null;
    }

    /** Materialise ONE launcher-less group DEP (Play Services / GSF) fully: fetch its deferred APK bytes, install them
     *  (a FRESH install -- a dep has no archived placeholder; the gmscompat framework exemption permits installing
     *  gms), record the materialised marker, then RESTORE-ODDATA (moves its held data back + reowns + keystore-register
     *  + grant, and on roamd's side fires the #sys account reload for the account-bearing member). NO card / launch /
     *  arm -- those belong to the group's entry point. Bytes are ALWAYS deleted. Returns true on install success. */
    /** NWP-20260822-12: the group's UNMET members -- appDeps minus anything already installed AND restored.
     *  Extracted so the queue and the executor cannot disagree about what is coming: enqueueing a set the loop
     *  would then filter differently is exactly how a denominator starts describing a set nobody can see. */
    private java.util.List<String> pendingDeps(String pkg, java.util.List<String> restoreOnly) {
        java.util.List<String> out = new ArrayList<>();
        for (String dep : ProfileActivity.appDeps(this, pkg)) {
            final boolean code = hasInstalledCode(dep);
            // A dep has no placeholder (it is launcher-less), so without code it is fetched: AUTO_GROUP_DEP here
            // means "fetch it with this entry point", which is what the group is for.
            final int action = autoAction(code, code && odRestored(dep), false);
            if (action == AUTO_WHOLE) {
                cardDepLanded(dep); // another path restored it (the install heal): its row must not read "coming back"
                qFinish(dep); // NWP-20261210-20: counted done, as the card ticks it
                android.util.Log.i("NowhereChooser", "app dep " + dep + " -> already installed + restored, skipping");
                continue;
            }
            if (action == AUTO_RESTORE_ONLY) {
                cardDepLanded(dep); // installApks' latch can time out while PackageManager finishes: the code is there
                qFinish(dep); // NWP-20261210-20: counted done, as the card ticks it
                // NWP-20261012-04: installed (by us or by anything else, e.g. Play Services from an app store) and
                // its restore unconfirmed. Its code is live and usable, so it is never re-fetched or re-installed
                // over -- only its restore is retried.
                android.util.Log.i("NowhereChooser", "app dep " + dep + " -> installed, restore unconfirmed: restore-only");
                restoreOnly.add(dep);
                continue;
            }
            out.add(dep);
        }
        return out;
    }

    /** NWP-20261201-13: a card's end or resume outside the loop. Recorded first and broadcast after, as each outcome is,
     *  with no extras: the card reads the record. */
    private void cardEnded(long card) { LandingLine.Sweep.end(card); tellCard(); }
    private void cardResumed(long card) { LandingLine.Sweep.resume(card); tellCard(); }

    /** NWP-20270107-08: the app times file's text, "" when it is missing or unreadable. */
    private static String readSweepTimings(File f) {
        try {
            return new String(java.nio.file.Files.readAllBytes(f.toPath()), java.nio.charset.StandardCharsets.UTF_8);
        } catch (Throwable t) {
            return "";
        }
    }

    /** NWP-20270107-08: store one installed app's ms and rewrite the file (a temp file, then a rename). Returns
     *  the new text, which the sweep keeps even when the write fails; a failure never changes the app's outcome. */
    private static String recordSweepTiming(File f, String text, String device, String pkg, long ms) {
        String next = SweepEstimate.record(text, device, pkg, ms);
        File tmp = new File(f.getPath() + ".tmp");
        try {
            java.nio.file.Files.write(tmp.toPath(), next.getBytes(java.nio.charset.StandardCharsets.UTF_8));
            java.nio.file.Files.move(tmp.toPath(), f.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                    java.nio.file.StandardCopyOption.ATOMIC_MOVE);
        } catch (Throwable t) {
            tmp.delete();
            android.util.Log.w("NowhereChooser", "#130 sweep: timings not saved");
        }
        return next;
    }

    /** NWP-20270107-08: publish the card's estimate for the plan's apps from index {@code from}, the first of them
     *  running since {@code startAt} (SweepEstimate.NONE_RUNS: none runs); nothing without a card. */
    private static void publishEstimate(long card, SweepEstimate.Plan plan, int from, long startAt) {
        if (card == 0L) return;
        SweepEstimate.publish(card, plan, from, startAt);
    }

    /** NWP-20270107-08: the Auto loop holds MAT_LOCK for its app (materializeAndInstall, under matHoldable). The first
     *  hold starts the app's time and the card's estimate runs; a busy retry finds the start set and keeps it. */
    private void sweepHeld() {
        SweepPass p = sweepPass;
        if (p == null || p.start != 0L) return;
        p.start = android.os.SystemClock.elapsedRealtime();
        publishEstimate(p.card, p.plan, p.index, p.start);
        tellCard();
    }

    /** NWP-20261201-13: a sweep that stops on a busy remembered tap puts a waiting Resume back to paused, so its card
     *  offers Resume again. */
    private void repauseResumed() {
        long waiting = SweepHold.takeResumed();
        if (waiting != 0L) { SweepHold.pause(waiting); LandingLine.Sweep.pause(waiting); tellCard(); }
    }
    private void tellCard() {
        try { sendBroadcast(new Intent(LandingNoticeActivity.ACTION_APP).setPackage(getPackageName())); }
        catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: tell the landing card", t); }
    }

    /** NWP-20261203-23: tell an open Your apps that a sweep pass started or the last one ended. No extras: the row reads
     *  SweepJoin.running() and SweepHold.state(). */
    private void tellSweepState() {
        try { sendBroadcast(new Intent(ACTION_SWEEP_STATE).setPackage(getPackageName())); }
        catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: tell Your apps the sweep state", t); }
    }

    /** NWP-20261130-09: the landing card ticks a dep off. Recorded first and broadcast after, as each outcome is. The
     *  package rides this package-local broadcast only. */
    private void cardDepLanded(String dep) {
        if (!LandingLine.Sweep.depLanded(dep)) return; // no row for it, or already ticked: nothing to tell the card
        try {
            sendBroadcast(new Intent(LandingNoticeActivity.ACTION_APP).setPackage(getPackageName())
                    .putExtra(LandingNoticeActivity.EXTRA_PKG, dep).putExtra(LandingNoticeActivity.EXTRA_OK, true));
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: tell the landing card", t); }
    }

    /** NWP-20261201-34: the landing card shows this app as installing. Recorded first and broadcast after, with no
     *  extras. A retry that finds the same installing row changes nothing and sends nothing. NWP-20261210-25: while
     *  another thread (a tap) holds MAT_LOCK, the installing row is the app the notification names (qNamed), or none
     *  when that app has no row, so the card and the notification name one app. When this thread holds the lock, or
     *  nobody does, the row is {@code pkg}. */
    private void cardStarted(long card, String pkg) {
        Thread o = MAT_LOCK.owner();
        String named = (o != null && o != Thread.currentThread()) ? qNamed() : null;
        if (!LandingLine.Sweep.startedBehind(card, pkg, named)) return;
        try {
            sendBroadcast(new Intent(LandingNoticeActivity.ACTION_STARTED).setPackage(getPackageName()));
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: tell the landing card", t); }
    }

    /** NWP-20261201-34: the same for a dep the group fetches first. It takes no sweep id, as cardDepLanded. */
    private void cardDepStarted(String dep) {
        if (!LandingLine.Sweep.depStarted(dep)) return;
        try {
            sendBroadcast(new Intent(LandingNoticeActivity.ACTION_STARTED).setPackage(getPackageName()));
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 sweep: tell the landing card", t); }
    }

    private boolean materializeMember(String pkg) {
        File dir = new File(new File(getFilesDir(), ".appcode"), pkg);
        try {
            step(SweepStall.DEP_FETCH); // NWP-20261203-03
            depBusy = false;
            String reply = daemonMaterialize(pkg); // #84: streams this dep's byte progress into the notification
            android.util.Log.i("NowhereChooser", "MATERIALIZE-APP(dep) " + pkg + " -> " + reply);
            depBusy = SweepBusy.isBusy(reply); // NWP-20261118-05: nothing ran; the group's abort records busy
            if (reply == null || !reply.startsWith("OK")) return false;
            List<File> apks = new ArrayList<>();
            File[] kids = dir.listFiles();
            if (kids != null) for (File k : kids) if (k.isFile() && k.getName().endsWith(".apk")) apks.add(k);
            if (apks.isEmpty()) { android.util.Log.w("NowhereChooser", "no materialised apk for dep " + pkg); return false; }
            step(SweepStall.DEP_INSTALL); // NWP-20261203-03
            updateNoticePhase("Installing"); // -16: name the commit beat
            boolean ok = installApks(pkg, apks);
            if (ok) {
                try (java.io.FileWriter mw = new java.io.FileWriter(new File(getFilesDir(), "nowhere-od-materialised"), true)) {
                    mw.write(pkg + "\n");
                } catch (Throwable ignore) {}
                updateNoticePhase("Setting up"); // -16: the data-restore beat
                step(SweepStall.DEP_RESTORE); // NWP-20261203-03
                // NWP-20261202-38: one restore per install (OdRestoreOnce) -- a later sender takes this one's reply
                String rr = OdRestoreOnce.send(pkg, installStamp(this, pkg), () -> daemon("RESTORE-ODDATA\n" + pkg + "\n"), m -> android.util.Log.i("NowhereChooser", m));
                android.util.Log.i("NowhereChooser", "RESTORE-ODDATA(dep) " + pkg + " -> " + rr);
                if (rr != null && rr.startsWith("OK")) markOdRestored(pkg);
                else android.util.Log.w("NowhereChooser", "RESTORE-ODDATA(dep) " + pkg + " unconfirmed -- the next tap retries the restore only");
            }
            return ok;
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "materialize dep " + pkg, t);
            return false;
        } finally {
            rmTree(dir);
        }
    }

    /** #84 (DIA-20260813-15): materialise ONE package with STREAMED byte progress. The daemon's
     *  MATERIALIZE-APP-PROG verb writes "PROG <phase> <done> <total>[ <scope>]" lines -- real bytes from
     *  restoreAppCode's per-chunk writeProg -- before the single final reply; each frame drives the
     *  notification's determinate bar for the app in flight while the title keeps its "(n of m)" position.
     *  Per-line read cap stays READ_CAP_MS: the FIRST line can lag the whole workerMu queue wait, exactly like
     *  the old single reply. Falls back to the plain verb ONLY when the stream yielded no lines at all (an
     *  agent without the verb closed on us) -- agent and chooser pair-ship, so that path is belt-and-braces;
     *  a mid-stream failure returns null like any daemon() error, and the placeholder's own retry covers it. */
    private String daemonMaterialize(String pkg) {
        LocalSocket s = DaemonSocket.connect(); // NWP-20261005-25: bounded connect
        boolean sawAny = false;
        try {
            if (s == null) throw new java.io.IOException("daemon connect timed out");
            if (!sweepSockOwn(s)) throw new java.io.IOException("the sweep pass was abandoned"); // NWP-20261203-03
            s.setSoTimeout(READ_CAP_MS);
            OutputStream os = s.getOutputStream();
            os.write(("MATERIALIZE-APP-PROG\n" + pkg + "\n").getBytes("UTF-8"));
            os.flush();
            BufferedReader br = new BufferedReader(new InputStreamReader(s.getInputStream(), "UTF-8"));
            String line;
            while ((line = br.readLine()) != null) {
                sawAny = true;
                if (line.startsWith("PROG ")) {
                    String[] t = line.trim().split("\\s+");
                    if (t.length >= 4) {
                        try {
                            // NWP-20260901-04: the frame is tagged with ITS package, so the other two writers
                            // of FG_ID can carry it forward without ever attributing it to a different app.
                            updateNoticeBytes(pkg, Long.parseLong(t[2]), Long.parseLong(t[3]));
                        } catch (NumberFormatException ignore) {}
                    }
                    continue;
                }
                if (OdUnparked.refused(line)) OD_UNPARKED.add(pkg); // NWP-20270107-36: a tap, a sweep item or a group's dep
                return line; // the single final reply ("OK <pkg>" | NONE | LOCAL | ERR-*)
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "daemonMaterialize " + pkg, t);
            return null;
        } finally {
            sweepSockRelease(s); // NWP-20261203-03
            if (s != null) try { s.close(); } catch (Throwable ignore) {}
        }
        return sawAny ? null : daemon("MATERIALIZE-APP\n" + pkg + "\n");
    }

    /** One request/first-line-reply round-trip to the login daemon over the reserved LocalSocket. */
    private String daemon(String msg) {
        LocalSocket s = DaemonSocket.connect(); // NWP-20261005-25: bounded connect
        try {
            if (s == null) throw new java.io.IOException("daemon connect timed out");
            if (!sweepSockOwn(s)) throw new java.io.IOException("the sweep pass was abandoned"); // NWP-20261203-03
            s.setSoTimeout(READ_CAP_MS);
            OutputStream os = s.getOutputStream();
            os.write(msg.getBytes("UTF-8"));
            os.flush();
            BufferedReader br = new BufferedReader(new InputStreamReader(s.getInputStream(), "UTF-8"));
            return br.readLine();
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "daemon " + msg.split("\n", 2)[0], t);
            return null;
        } finally {
            sweepSockRelease(s); // NWP-20261203-03
            if (s != null) try { s.close(); } catch (Throwable ignore) {}
        }
    }

    /** NWP-20261005-11: settle this installer's own leftover sessions for pkg before a new one is created.
     *  An UNCOMMITTED one (the process died mid-write) is abandoned: it can never finish and only holds its staged
     *  bytes. A COMMITTED one is still installing in the system, so it is waited on -- polled, with the same
     *  10-minute bound as our own commit (NWP-20260831-03) -- and when it is gone, whether pkg now has real code
     *  decides the answer. Returns TRUE if an earlier install finished and pkg is installed, FALSE if one ended
     *  without installing it, null if there was nothing to wait for. Never throws: on any doubt the caller's own
     *  install runs, and the worst case is the duplicate refusal it would have hit anyway. */
    private Boolean awaitInterruptedInstall(PackageInstaller pi, String pkg) {
        // NWP-20261127-13: the rule is InterruptedInstall.settle (run under javac); this body is its Android adapter.
        Boolean landed = InterruptedInstall.settle(new InterruptedInstall.Sessions() {
            @Override public List<InterruptedInstall.Mine> mine() {
                List<InterruptedInstall.Mine> out = new ArrayList<>();
                for (PackageInstaller.SessionInfo si : pi.getMySessions()) {
                    if (si == null) continue;
                    out.add(new InterruptedInstall.Mine(si.getSessionId(), si.isCommitted(), si.getAppPackageName()));
                }
                return out;
            }
            @Override public void abandon(int id) { pi.abandonSession(id); }
            @Override public boolean present(int id) { return pi.getSessionInfo(id) != null; }
            @Override public boolean installed() { return hasInstalledCode(pkg); }
            @Override public long nowMs() { return android.os.SystemClock.elapsedRealtime(); }
            @Override public void sleep(long ms) throws InterruptedException { Thread.sleep(ms); }
            @Override public void info(String m) { android.util.Log.i("NowhereChooser", m); }
            @Override public void warn(String m, Throwable t) {
                if (t == null) android.util.Log.w("NowhereChooser", m);
                else android.util.Log.w("NowhereChooser", m, t);
            }
        }, pkg, 600_000, 2_000);
        if (landed != null && landed) {
            // The earlier run died before it could record this; installApks' own success path would have.
            try { ProfileActivity.recordPlayDepAtInstall(this, pkg); } catch (Throwable ignore) {}
        }
        return landed;
    }

    /** Install pkg (base + every split) via a PackageInstaller session for THIS (roamed) user, replacing the
     *  archived placeholder. Blocks on the commit result (we run on a worker thread). Returns STATUS_SUCCESS.
     *  Registers the status receiver on the Service Context (a full Context) -- a BroadcastReceiver's own
     *  ReceiverRestrictedContext would throw ReceiverCallNotAllowedException here. */
    private boolean installApks(String pkg, List<File> apks) throws Exception {
        lastInstallMsg = null; // NWP-20261120-44
        PackageInstaller pi = getPackageManager().getPackageInstaller();
        // NWP-20261005-11: an install a LOCK interrupted is still ours to finish. A cold lock stops this user and
        // kills this process, but a session it had already COMMITTED keeps running in the system (lynx 2026100501:
        // DoorDash still in dex2oat two minutes after the stop). Committing a second one is refused --
        // "Duplicate package <pkg> in pending install requests" -- and the resumed sweep counted the app failed and
        // never restored its held data. So wait for the earlier session first; if the app is installed when it
        // ends, that install is the one we wanted.
        Boolean earlier = awaitInterruptedInstall(pi, pkg);
        if (earlier != null && earlier) return true;
        PackageInstaller.SessionParams p =
                new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
        try { p.setAppPackageName(pkg); } catch (Throwable ignore) {}
        try { p.setInstallReason(PackageManager.INSTALL_REASON_USER); } catch (Throwable ignore) {}
        StoreInstaller.pinInternalStorage(p); // deliberate -- see StoreInstaller.pinInternalStorage
        int sid = pi.createSession(p);
        PackageInstaller.Session s = pi.openSession(sid);
        try {
            for (File a : apks) {
                try (InputStream in = new FileInputStream(a);
                     OutputStream out = s.openWrite(a.getName(), 0, a.length())) {
                    byte[] buf = new byte[1 << 16];
                    int rd;
                    while ((rd = in.read(buf)) > 0) out.write(buf, 0, rd);
                    s.fsync(out);
                }
            }
            final CountDownLatch latch = new CountDownLatch(1);
            final int[] st = { PackageInstaller.STATUS_FAILURE };
            final String[] stMsg = { null };
            String action = getPackageName() + ".UNARCHIVE_INSTALL." + sid;
            BroadcastReceiver rcv = new BroadcastReceiver() {
                @Override public void onReceive(Context c, Intent i) {
                    st[0] = i.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
                    // NWP-20260831-03: the REASON was always in the broadcast and was never read -- a real
                    // failure logged only "status=1", indistinguishable from the false timeout below.
                    stMsg[0] = i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE);
                    latch.countDown();
                }
            };
            // NWP-20260831-03: the codePath BEFORE commit. Every applied session mints a new random-suffix
            // codePath, so a change is proof the install landed even if our broadcast never arrives.
            String pathBefore = null;
            try {
                pathBefore = getPackageManager().getApplicationInfo(pkg, 0).sourceDir;
            } catch (Throwable notInstalled) { }
            registerReceiver(rcv, new IntentFilter(action), Context.RECEIVER_NOT_EXPORTED);
            try {
                android.app.PendingIntent pend = android.app.PendingIntent.getBroadcast(this, sid,
                        new Intent(action).setPackage(getPackageName()),
                        android.app.PendingIntent.FLAG_UPDATE_CURRENT | android.app.PendingIntent.FLAG_MUTABLE);
                s.commit(pend.getIntentSender());
                // NWP-20260831-03 / NWP-20261022-10: a timeout is not a verdict -- the wait-and-decide rule and its
                // evidence live once, in InstallWait; this site only maps its outcome onto st/stMsg.
                InstallWait.Outcome outcome = InstallWait.await(
                        ms -> latch.await(ms, TimeUnit.MILLISECONDS),
                        () -> { try { return pi.getSessionInfo(sid) != null; } catch (Throwable gone) { return false; } },
                        () -> { try { return getPackageManager().getApplicationInfo(pkg, 0).sourceDir; }
                                catch (Throwable notInstalled) { return null; } },
                        pathBefore,
                        android.os.SystemClock::elapsedRealtime,
                        () -> {
                            stepProgress(); // NWP-20261203-03: an install the session keeps alive is progress
                            android.util.Log.i("NowhereChooser", "unarchive install " + pkg
                                    + " still running (session alive) -- waiting on (NWP-20260831-03)");
                        });
                if (outcome == InstallWait.Outcome.LANDED) st[0] = PackageInstaller.STATUS_SUCCESS;
                if (outcome != InstallWait.Outcome.BROADCAST) stMsg[0] = InstallWait.message(outcome);
            } finally {
                try { unregisterReceiver(rcv); } catch (Throwable ignore) {}
            }
            android.util.Log.i("NowhereChooser", "unarchive install " + pkg + " status=" + st[0]
                    + (stMsg[0] != null ? " (" + stMsg[0] + ")" : ""));
            lastInstallMsg = stMsg[0]; // NWP-20261120-44: materializeLocked reads it for a mixed-version set
            if (st[0] == PackageInstaller.STATUS_SUCCESS) {
                // ⚠ NWP-20260827-10: RECORD THE PLAY DEPENDENCY HERE. For an ON-DEMAND app this is the ONLY
                // moment its manifest is ever readable -- its steady state is an archived placeholder with no
                // APK, so every other reader gets "cannot tell". NWP-20260827-09 gave setAppMode a durable
                // record to fall back on, but for most installs nothing creates that record: the store-install
                // recorder sits behind AppInstallReceiver.decide, which exits at a default-config Off bucket
                // before ever reaching it. This call is therefore the MAIN mechanical recorder, not a backfill.
                //
                // ⚠ WHAT THIS DOES AND DOES NOT DO -- the first cut of this comment overclaimed and the review
                // of this slice caught it, so the honest scope is spelled out:
                //   - It PREVENTS the next loss: once recorded, an Off/On while archived keeps the dependency
                //     (playDependent falls back to nowhere-playseen) and the stack is not dropped.
                //   - It does NOT rescue the CURRENT tap: materializeLocked snapshots this app's deps from
                //     nowhere-playdeps BEFORE this line runs, so a client whose record was already missing
                //     still materialises without its stack this time. Effective from the next reconcile on.
                //   - It CANNOT restore a stack that is already gone from the keep-set: nothing here re-runs
                //     reconcilePlayStack, and a dropped member has no bytes for applyStackMember to accept.
                //     That whole class is the open backlog row filed with this slice, not this line's job.
                //
                // Runs on this FGS thread, never main. Cheap and idempotent: notePlaySeen no-ops when the
                // answer is unchanged at this version, and the stack members themselves are filtered inside
                // recordPlayDepAtInstall -- load-bearing here, because this path fires for EVERY group dep,
                // vending included, and an unfiltered vending record would self-latch the stack on.
                try { ProfileActivity.recordPlayDepAtInstall(this, pkg); } catch (Throwable ignore) {}
            }
            return st[0] == PackageInstaller.STATUS_SUCCESS;
        } finally {
            try { s.close(); } catch (Throwable ignore) {}
        }
    }

    /** Open the just-installed app, so an on-demand tap is "tap once -> downloads -> opens" (like Play's archived
     *  apps). Safe because the unarchive broadcast granted this FGS a temporary background-activity-launch
     *  allowlist (120s) that comfortably covers the fetch+install. A null launch intent (no launcher activity) or
     *  a BAL denial just no-ops -- the app is still installed, so a manual tap opens it. */
    private void launchApp(String pkg) {
        try {
            Intent li = null;
            if (OlderCopy.PLAY.equals(pkg)) { // NWP-20261130-07: Play Store came back for an app's page
                String page = PLAY_PAGE_AFTER.getAndSet(null);
                if (page != null) li = playPageIntent(page);
            }
            if (li == null) li = getPackageManager().getLaunchIntentForPackage(pkg);
            if (li == null) {
                android.util.Log.w("NowhereChooser", "no launch intent for " + pkg);
                return;
            }
            li.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            startActivity(li);
            android.util.Log.i("NowhereChooser", "unarchive auto-launch " + pkg);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "auto-launch " + pkg, t);
        }
    }

    /** NWP-20261130-07 (h50 #3): pkg's page in Play Store, and in no other app that takes market:// links. */
    static Intent playPageIntent(String pkg) {
        return new Intent(Intent.ACTION_VIEW, android.net.Uri.parse(OlderCopy.playPageUri(pkg)))
                .setPackage(OlderCopy.PLAY)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
    }

    private void rmTree(File f) {
        try {
            if (f == null) return;
            File[] kids = f.listFiles();
            if (kids != null) for (File k : kids) rmTree(k);
            f.delete();
        } catch (Throwable ignore) {}
    }
}
