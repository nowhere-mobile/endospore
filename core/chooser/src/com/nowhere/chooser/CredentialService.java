package com.nowhere.chooser;

import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.os.IBinder;

/**
 * L1 (lock-model.md): set the SESSION keyguard credential on the roamed (ephemeral) user.
 *
 * resetPasswordWithToken IGNORES a cross-user context -- invoked from user 0 it locks user 0 (the gate),
 * not the session (verified on the FP3 2026-06-23: createContextAsUser(uid) still set user 0's credential).
 * So the user-0 gate starts THIS service via startServiceAsUser(uid); it runs in the roamed user's OWN
 * process, where the chooser is the profile owner of that user. Here it enrolls a reset-password token
 * (which activates immediately with NO on-screen confirm -- the fresh ephemeral user has no prior
 * credential) and sets the credential, then stops. The passphrase rides in the Intent extra
 * (binder / in-memory) -- never on disk, never in any argv.
 */
public class CredentialService extends Service {
    /**
     * #151, NWP-20260913-05: keep the gate’s next-alarm stash fresh from inside the roamed session.
     *
     * ⚠ THE RELAY HAD TWO CALLERS AND BOTH WERE THINGS THE USER TAPS: ProfileActivity’s Log off and its
     * "Lock" button. The lock that actually happens to people -- the idle one -- is driven headlessly from
     * IdleLogoffReceiver in USER 0, which sends COLD-LOCK-IDLE straight to the daemon and relays nothing. So
     * the gate was never told there was an alarm, scheduled none, and #151’s whole ring-with-Snooze/Dismiss
     * path sat idle. Device-observed on lynx 2026-09-13 (agent 2026091209) across a real cold lock: session
     * stopped, GATE_ALARM scheduled = 0, GateAlarmActivity running = 0 -- and when the alarm came due the
     * ROAMED user’s own deskclock rang instead (audio uid 1510160 = user 15), with its UI stuck in that user
     * behind the gate’s LockTask foreground. It rings and there is nothing to tap.
     *
     * ⚠ IT CANNOT BE FIXED AT THE LOCK. captureNextAlarm reads the ROAMED user’s AlarmManager, and
     * IdleLogoffReceiver must stay headless in user 0 -- its own header records why: launching cross-user into
     * a locked, screen-off user is DEFERRED by Android until unlock, so an attacker who never unlocks would
     * never trigger it. The value has to be PUSHED OUT of the session before it stops.
     * *(⚠ SUPERSEDED IN PART by NWP-20261004-01: it CAN be done at the lock, just not from user 0. The daemon's
     * teardown has roamd START THIS SERVICE in the session -- a service start into a running user, not a
     * cross-user activity launch -- and waits for the relay before the stop. See the "alarm" branch below.)*
     *
     * So push it on the tick that already runs as this user: the post-seal claims kick, roughly every
     * syncIntervalDefault. At most one interval stale, which costs nothing -- the gate only schedules a time
     * still in the future. *(⚠ Not "at most one interval stale" for an OFFLINE session: the claims kick fires
     * only after a vault push, so offline it never fires at all. That is why the lock-time relay exists.)*
     *
     * ⚠ A READ FAILURE RETURNS WITHOUT SENDING. "0" is the daemon’s CLEAR, so relaying it because
     * getSystemService hiccuped would silently delete a good alarm -- the same shape as the null-manager bugs
     * that have bitten this app four times.
     */
    /** This user’s id. Reflection because {@code UserHandle.myUserId()} is @hide -- the same resolver
     *  {@link GosState} uses, rather than leaning on {@code UserHandle.hashCode()} happening to equal it. */
    static int myUserId() {   // package-private since NWP-20261011-04: ProfileActivity's logoff relay names the user too
        try {
            return (Integer) android.os.UserHandle.class.getMethod("myUserId").invoke(null);
        } catch (Throwable t) {
            return -1;   // -1 never matches a real user, so the daemon stores no pair rather than a wrong one
        }
    }

    /** SET-GATE-ALARM's body line: "<when>	<uid>	<pkg>", or the time alone when there is no alarm or no complete
     *  owner. Extra FIELDS, not extra lines, so the daemon still does one read and an older daemon simply sees a longer
     *  first field rather than blocking for input that never comes. Shared by both relays since NWP-20261011-04: the
     *  logoff's cutoff keeps the package named here, so the clock app that owns the alarm is never force-stopped. */
    static String alarmRelayLine(long when, int userId, String pkg) {
        String line = String.valueOf(when);
        if (when != 0L && pkg != null && !pkg.isEmpty() && userId >= 0) {
            line = line + "\t" + userId + "\t" + pkg;
        }
        return line;
    }

    /** True when one of at most {@code tries} sends is answered "OK". The daemon answers ERR when it cannot store the
     *  alarm and DaemonSocket.roundTrip returns "" on any connect or read failure; for an offline session the cold
     *  lock's relay is the only one, so a refused or unanswered send is retried and, failing that, reported. */
    static boolean relayLanded(java.util.function.Supplier<String> send, int tries) {
        for (int i = 0; i < tries; i++) {
            String r = send.get();
            if (r != null && r.startsWith("OK")) return true;
        }
        return false;
    }

    private static void relayNextAlarm(Context ctx, String trigger) {
        long when;
        String pkg = null;
        try {
            android.app.AlarmManager am =
                    (android.app.AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
            if (am == null) {
                android.util.Log.w("NowhereChooser", "#151 relay: NO AlarmManager -- gate stash left alone");
                return;
            }
            android.app.AlarmManager.AlarmClockInfo ac = am.getNextAlarmClock();
            when = ac == null ? 0L : ac.getTriggerTime();
            // NWP-20260913-05b: also say WHO set it. Both clocks can ring at the same instant -- the gate’s
            // alarm is a copy of this time, and a roamed session whose stop did not fully complete still
            // rings its own -- and a button in user 0 cannot silence an app in this user. The show-intent’s
            // creator IS the clock app that set the alarm, so the gate stops exactly that and nothing else.
            if (ac != null && ac.getShowIntent() != null) {
                pkg = ac.getShowIntent().getCreatorPackage();
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "#151 relay: could not read the next alarm", t);
            return;
        }
        String line = alarmRelayLine(when, myUserId(), pkg);
        boolean landed = relayLanded(() -> DaemonSocket.roundTrip("SET-GATE-ALARM\n" + line + "\n", 8000), 2);
        if (landed) {
            android.util.Log.i("NowhereChooser", "#151 relayed next alarm " + when + " src=" + pkg + " to the gate (" + trigger + ")");
        } else {
            android.util.Log.w("NowhereChooser", "#151 relay: the gate did not take the next alarm (" + trigger + ") -- it keeps its last copy");
        }
        // NWP-20261129-39: the first relay after a sign-in says whether the alarm the last sign-out carried is registered
        // again (AlarmCarry, login.log). AFTER the send above, which a cold lock's teardown waits for. NOT while a sign-out
        // runs: roamd kicks this relay on every out op, so the sign-out's own seal would judge the alarm against itself, and
        // a seal in flight at the tap would delete the file before the sign-out's CE push seals it. The gate is a process
        // static, so the next session starts with it lowered. One send: the file is already consumed, so a lost reply loses
        // the line, and the reply only goes to logcat.
        String carry = SignOutGate.begun() ? null : AlarmCarry.verdict(ctx.getFilesDir(), System.currentTimeMillis(), when);
        if (carry != null) {
            android.util.Log.i("NowhereChooser", "alarm carry " + carry + " reply=" + DaemonSocket.roundTrip("ALARM-CARRY\n" + carry + "\n", 8000));
        }
    }

    @Override public IBinder onBind(Intent i) { return null; }

    // In-flight work units. stopSelf(startId) is NOT enough to protect a long-running older start: it only
    // ignores a STALE id -- a LATER start's stopSelf(latestId) stops the service even while an earlier
    // start's worker thread is still running (the review catch: the first-screen-off credential start would
    // have stopped the service ~mid-ingest, dropping the roamed chooser to LMK-killable cached priority for
    // the rest of the ingest's ~80s window). So: refcount the work; only stop when the LAST unit finishes.
    // Both units are idempotent, so the rare recreate-after-stop race is harmless.
    private static final java.util.concurrent.atomic.AtomicInteger ACTIVE =
            new java.util.concurrent.atomic.AtomicInteger();

    private void finishUnit() {
        if (ACTIVE.decrementAndGet() <= 0) stopSelf();
    }

    /** NWP-20270107-19: the work units running now, 0 when none: a granted sweep restart waits for them to end
     *  (SweepHealthReceiver, SweepHealth.waitForWork). */
    static int inFlight() { return ACTIVE.get(); }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        ACTIVE.incrementAndGet();
        ChooserActivity.idleTrace("credsvc " + SignInTrace.startKind(x -> intent != null && intent.getBooleanExtra(x, false))
                + " u=" + android.os.UserHandle.myUserId() + " id=" + startId + " up=" + android.os.SystemClock.uptimeMillis()); // NWP-20261203-04
        // #135 delivery v2: a "telingest" start (fired by the gate right after the login switch) pulls this
        // user's decrypted telephony rows from the daemon and inserts them into OUR OWN providers with a
        // verify-first retry (see TelIngest -- the su:s0 worker could never verify, per DIA-56). It rides in
        // THIS service, not a new one, because a NEW manifest component does not register over a
        // pinned-fingerprint reflash without a data wipe (the B4 lesson, 2026-07-11); CredentialService is
        // already registered and already started AS the roamed user.
        // NWP-20260821-17: replay the sealed GrapheneOS per-app hardening flags into THIS user. Rides here
        // for exactly the reason telingest does -- a NEW manifest component does not register over a
        // pinned-fingerprint reflash without a data wipe (the B4 lesson, 2026-07-11) -- and because this
        // service is already started AS the roamed user, which is what makes the whole architecture
        // same-user and therefore free of any cross-user permission.
        // NWP-20260911-01: a "claims" start applies the per-app concurrency record the seal just wrote
        // -- hold the apps another handset is using, release the ones it has finished with. Rides HERE
        // for the same B4 reason as every branch below: a NEW manifest component does not register over
        // a pinned-fingerprint reflash without a data wipe, and this service already runs AS the roamed
        // user, which is the side whose receipt records what we hold.
        // NWP-20261029-11: a "claimsLogin" start applies the claim map the sign-in seeded, once, right after
        // provisionRoamedApps. Only the apply: the held-list refresh and the alarm relay are seal-cycle work.
        // NWP-20261113-45: a "rescanmedia" start is roamd, right after the sign-in's #media restore, asking this
        // session's MediaProvider to index what the restore wrote. Since NWP-20261202-02 the index is no longer
        // roamed, and the provider's own scan at user start ran BEFORE the restore, so nothing indexed the restored
        // files: the Gallery and every photo picker showed none of them (0.5.56). The scan call works out WHICH
        // user's volume to scan from the caller's uid, so it has to come from inside the session -- roamd, a root
        // process in user 0, gets "Couldn't find volume" -- and it is the provider's own interface, never a write
        // to its database. It is synchronous inside MediaProvider and can take a while on a large volume, so it
        // runs on its own thread; a timeout or an exception leaves the index as it was, which is today's state.
        // Same B4 reason as every branch here for riding THIS service rather than a new one.
        // NWP-20261208-19: the gate's landing ask carries ScanNetHold.EXTRA_LANDED; the profile's switch (ScanNetHold.FILE,
        // read here at each ask) holds it on a metered network, and the gate re-asks with EXTRA_RETRY once unmetered.
        // roamd's start carries no extra and always runs: it indexes local restored files only.
        if (intent != null && intent.getBooleanExtra("rescanmedia", false)) {
            String text = SettingsText.read(new java.io.File(getFilesDir(), ScanNetHold.FILE));
            int d = ScanNetHold.decide(intent.getBooleanExtra(ScanNetHold.EXTRA_LANDED, false),
                    intent.getBooleanExtra(ScanNetHold.EXTRA_RETRY, false), ScanNetHold.on(text),
                    ChooserActivity.unmeteredCtx(this));
            if (d == ScanNetHold.HOLD) {
                android.util.Log.i("NowhereChooser", "media rescan held for an unmetered network (NWP-20261208-19)");
                finishUnit();
                return START_NOT_STICKY;
            }
            if (d == ScanNetHold.SKIP) {
                android.util.Log.i("NowhereChooser", "media rescan re-ask skipped: the setting is off (NWP-20261208-19)");
                finishUnit();
                return START_NOT_STICKY;
            }
            new Thread(() -> {
                long t0 = android.os.SystemClock.elapsedRealtime();
                try {
                    getContentResolver().call(android.provider.MediaStore.AUTHORITY_URI, "scan_volume",
                            android.provider.MediaStore.VOLUME_EXTERNAL_PRIMARY, null);
                    android.util.Log.i("NowhereChooser", "media rescan: " + android.provider.MediaStore.VOLUME_EXTERNAL_PRIMARY
                            + " scanned in " + (android.os.SystemClock.elapsedRealtime() - t0) + " ms (NWP-20261113-45)");
                } catch (Throwable t) {
                    android.util.Log.w("NowhereChooser", "media rescan failed after "
                            + (android.os.SystemClock.elapsedRealtime() - t0) + " ms (NWP-20261113-45)", t);
                } finally { finishUnit(); }
            }, "nowhere-media-rescan").start();
            return START_NOT_STICKY;
        }
        if (intent != null && intent.getBooleanExtra("claimsLogin", false)) {
            new Thread(() -> {
                try {
                    AppClaim.Result r = AppClaim.applyFromFile(this, android.os.UserHandle.myUserId());
                    android.util.Log.i("NowhereChooser", "claims-login apply -> " + r.state);
                } catch (Throwable t) {
                    android.util.Log.w("NowhereChooser", "claims-login apply", t);
                } finally { finishUnit(); }
            }, "nowhere-claims-login").start();
            return START_NOT_STICKY;
        }
        if (intent != null && intent.getBooleanExtra("claims", false)) {
            new Thread(() -> {
                try {
                    // NWP-20270102-18: apply, announce and refresh run as ONE serialized cycle (claimsCycle).
                    claimsCycle(this, android.os.UserHandle.myUserId());
                    // NWP-20260913-05 (#151): and relay this session’s next alarm to the gate while we still
                    // can. See relayNextAlarm below for why it has to happen HERE and not at the lock.
                    relayNextAlarm(this, "post-seal");
                    // NWP-20261120-12: a cold lock stops this user and drops its alarms, so the idle-reclaim
                    // sweep re-arms here after a resume. While a sweep is pending this changes nothing.
                    ReArchiveReceiver.keepArmed(this);
                    // NWP-20270107-03: the save that just landed may have put a dropped home-screen shortcut back; the
                    // card says so. Its own daemon thread, because it can wait for an open landing card. A wait of 0 for
                    // the sweep's decision: a save has no sweep to wait for, this service stops meanwhile, and the
                    // system could freeze the process before the card.
                    try {
                        final android.content.Context hrCtx = getApplicationContext();
                        Thread hr = new Thread(() -> HomeRowsNoticeActivity.check(hrCtx, 0), "nowhere-home-rows");
                        hr.setDaemon(true);
                        hr.start();
                    } catch (Throwable t) { android.util.Log.w("NowhereChooser", "home rows notice: not started"); }
                } finally { finishUnit(); }
            }, "nowhere-claims").start();
            return START_NOT_STICKY;
        }
        // NWP-20261004-01 (#151): an "alarm" start is the cold lock asking for this session's next alarm just
        // before it stops the user. The post-seal relay above fires only when the vault push happened, so an
        // OFFLINE session never relayed the alarm it set -- and since the Endospore overlay stopped the framework
        // restarting a stopped user around its alarms, the gate's copy is the only ring there is. The daemon's
        // teardown waits for the SET-GATE-ALARM this sends. Same B4 reason as every branch here for riding THIS
        // service rather than a new one.
        if (intent != null && intent.getBooleanExtra("alarm", false)) {
            new Thread(() -> {
                try { relayNextAlarm(this, "cold lock"); } finally { finishUnit(); }
            }, "nowhere-alarm-relay").start();
            return START_NOT_STICKY;
        }
        // NWP-20261126-10: a "relayprefs" start is the user-0 gate, restarted during this session, asking for this
        // session's lock prefs again: its idle watcher and lock values died with its process (RestartRearm). Same B4
        // reason as every branch here for riding THIS service rather than a new one.
        if (intent != null && intent.getBooleanExtra("relayprefs", false)) {
            new Thread(() -> {
                try { RestartRearm.sendFromSession(this); } finally { finishUnit(); }
            }, "nowhere-relayprefs").start();
            return START_NOT_STICKY;
        }
        if (intent != null && intent.getBooleanExtra("gosstate", false)) {
            new Thread(() -> {
                try { GosState.apply(this); } finally { finishUnit(); }
            }, "nowhere-gosstate").start();
            return START_NOT_STICKY;
        }
        // NWP-20260827-18 (web-import slice II): an "ingest" start turns a web-created profile's staged
        // Documents/Imported/*.vcf|*.ics into live contacts/calendar rows, insert-with-verify in OUR OWN
        // providers (the TelIngest posture -- the su:s0 worker cannot verify, DIA-56). Rides in THIS
        // service for the same B4 reason as the branches above: a NEW manifest component does not register
        // over a pinned-fingerprint reflash without a data wipe, and this service is already started AS
        // the roamed user.
        // NWP-20261203-05: one Ingest.run per process at a time. CredSvcWatch can re-send this start while a first run
        // still works (the service came up between its second read and its stop); a second worker would pass the same
        // receipt and exists checks and insert every contact and event twice.
        if (intent != null && intent.getBooleanExtra("ingest", false)) {
            new Thread(() -> {
                try { CredSvcWatch.runOnce(CredSvcWatch.INGEST, () -> Ingest.run(this)); } finally { finishUnit(); }
            }, "nowhere-ingest").start();
            return START_NOT_STICKY;
        }
        // NWP-20261010-13: an "smsrole" start (fired by the gate's cede at sign-in) gives this user's SMS role to the
        // profile's own SMS app, which only this user's chooser can read from its CE dir (SmsRoleRoam.applyAtSignIn).
        // NWP-20261202-05: then the profile's other default apps (DefaultRoleRoam), after the SMS apply has granted the
        // notification listener their capture rides on.
        // NWP-20261224-11: then the call relay's re-pair from the vault's endpoint (RelayHandoffReceiver.repairAtSignIn),
        // in its own try, so its failure is logged by class and never skips finishUnit().
        if (intent != null && intent.getBooleanExtra("smsrole", false)) {
            new Thread(() -> {
                try {
                    SmsRoleRoam.applyAtSignIn(this); DefaultRoleRoam.applyAtSignIn(this);
                    try {
                        RelayHandoffReceiver.repairAtSignIn(this);
                    } catch (Throwable t) {
                        android.util.Log.w("NowhereChooser", "relay sign-in: failed " + t.getClass().getName());
                    }
                } finally {
                    finishUnit();
                }
            }, "nowhere-smsrole").start();
            return START_NOT_STICKY;
        }
        // NWP-20261010-13: an "smsretry" start (the gate's delayed repair) retries a sign-in apply the profile's SMS app
        // refused (SmsRoleRoam.retryRefused).
        if (intent != null && intent.getBooleanExtra("smsretry", false)) {
            new Thread(() -> {
                try { SmsRoleRoam.retryRefused(this); } finally { finishUnit(); }
            }, "nowhere-smsretry").start();
            return START_NOT_STICKY;
        }
        if (intent != null && intent.getBooleanExtra("telingest", false)) {
            final boolean live = intent.getBooleanExtra("live", false); // #149: live delivery skips the roam-in settle
            new Thread(() -> {
                try {
                    TelIngest.run(this, live);
                    // NWP-20261225-05: at sign-in only, apply the agent's merged call plan (RecCallApply); a live delivery does not.
                    if (!live) RecCallApply.run(this);
                    // NWP-20261228-07: then the merged SMS plan (RecSmsApply), at sign-in only too.
                    if (!live) RecSmsApply.run(this);
                    if (!live) RecMmsApply.run(this); // NWP-20261229-07: then the merged MMS plan (text-only MMS in v1)
                    // NWP-20261228-09: at sign-in only, mint the missing contact ids and event UIDs (RecMintApply).
                    if (!live) RecMintApply.run(this);
                    // NWP-20261229-05: then the merged contact plan (RecContactApply), at sign-in only too.
                    if (!live) RecContactApply.run(this);
                    // NWP-20261229-06: then the merged event plan on LOCAL calendars (RecEventApply), at sign-in only.
                    if (!live) RecEventApply.run(this);
                } finally { finishUnit(); }
            }, "nowhere-telingest").start();
            return START_NOT_STICKY;
        }
        try {
            if (intent != null) {
                String pw = intent.getStringExtra("pw");
                if (pw != null && !pw.isEmpty()) setCredential(pw);
            }
        } finally {
            finishUnit();
        }
        return START_NOT_STICKY;
    }

    /**
     * Serializes {@link #claimsCycle}. Every "claims" kick starts its own thread, and two can overlap.
     */
    private static final Object CLAIMS_CYCLE_LOCK = new Object();

    /**
     * One "claims" cycle: apply the seal's claim record, announce the holds it landed on apps used here, tell the user
     * about each release ask it answered (NWP-20270103-10, {@link #completeReleaseAsks}), then refresh the held list.
     * NWP-20270102-18 runs them under ONE lock. applyFromFile and AppHeld each lock only their own call, and that is
     * not enough: thread A applies a new hold of an app and has not announced it yet; thread B
     * applies the same record, finds the hold already in the receipt, and refreshes the held list, which drops the app
     * because another device holds it; A then reads a list without the app, and neither thread tells the user.
     */
    static void claimsCycle(Context ctx, int userId) {
        synchronized (CLAIMS_CYCLE_LOCK) {
            AppClaim.Result applied = AppClaim.applyFromFile(ctx, userId);
            // NWP-20270102-18: tell the user about a hold that landed on an app they opened here. BEFORE
            // AppHeld.refresh: the held list as it stood before this cycle is "the apps used here".
            announceHolds(ctx, userId, applied);
            // NWP-20270103-11: then let go of a held app another phone asked for, by ReleaseHonour's rule. BEFORE
            // AppHeld.refresh: AppHeld.release records the package's release floor, so this refresh does not add
            // the app back and the next seal does not republish its claim.
            honourReleaseAsks(ctx);
            // NWP-20270103-10: then tell the user an app they asked another device to let go of can open here.
            completeReleaseAsks(ctx, userId);
            // NWP-20260912-06: then say what WE hold, for the NEXT seal to publish. AFTER the apply,
            // never before, so this cycle’s claim record is what AppHeld reads to avoid asking for a
            // package another handset already holds.
            //
            // ⚠ THE PUBLISHED LIST IS ALWAYS ONE CYCLE OLD, BY CONSTRUCTION, and an earlier version of
            // this comment denied it ("the producer’s tick IS the seal’s tick"). roamd reads the held
            // list BEFORE the pushes and kicks this service AFTER them, so what a seal publishes is
            // what the producer computed at the end of the previous cycle. That is the feature’s
            // latency and the product decision already accepts it; what it is not is an invariant.
            //
            // ⚠ And the kick itself is gated on $CLAIMSOUT existing, which only the BARE-VAULT push
            // creates -- so a cycle whose vault push is skipped or refused does not refresh at all.
            // The login seed in UnarchiveService is what keeps a session from starting blind.
            AppHeld.refresh(ctx);
        }
    }

    /**
     * NWP-20270102-18: one notification per app this cycle's apply HELD that the user opened in this session, once per
     * hold (backlog §C, "A HOLD LANDS SILENTLY ON AN APP THE USER IS USING"). {@link AppHoldNotice} decides which and the
     * words; this method does the Android half. Only {@link #claimsCycle} calls it, under its lock.
     *
     * usedHere is {@code AppHeld.heldNow}: the apps opened here since sign-in or their last release, read BEFORE this
     * cycle's {@code AppHeld.refresh}. The noticed set is files/{@value AppHoldNotice#FILE}, pruned against what is still
     * claimed elsewhere, so a later hold of a released app is announced again. A package this cycle released
     * ({@code applied.released}, set even when a hold of another package failed) has its notice cancelled and leaves
     * the noticed set.
     *
     * ORDER. The released packages' notices are cancelled FIRST, each on its own, before any file is read or written:
     * applyFromFile has already cleared them from its receipt, so no later cycle reports that release again, and a
     * failed write must not leave their notices standing. Then every package the pruning drops from the noticed file,
     * and every PENDING package of the file, has its notice cancelled too.
     *
     * A CANCEL THAT FAILS (RF-006, RF-007). Every cancel is attempted. A package whose cancel failed is written to the
     * file as PENDING ({@link AppHoldNotice#PENDING}), not as noticed, and this call then posts nothing and logs the
     * fixed failure line. The next cycle cancels a pending package again. Pending is not noticed: when a pending
     * package is held again by the time a later cycle runs, that cycle announces it, and its post REPLACES the stale
     * notice (same tag, same id) instead of cancelling it, so the new notice names the new holder. That later hold is
     * found by the claim record AND this session's receipt ({@link AppClaim#holdsOnRecord}), not by
     * {@code applied.held}: applyFromFile reports a hold once, and it may have landed in a cycle that posted nothing.
     * The claim alone is not enough, because the framework can refuse the hold (RF-008). A notice that the rollback below cannot cancel stays noticed, because it is up.
     *
     * Then every notification is built, the noticed file is written
     * (tmp + rename), and only then does the user see anything: a file that cannot be written posts nothing. A post that
     * fails cancels what this call posted and takes back only this call's additions from the file; the pruning stands,
     * so a released package's next hold is announced. All of it is in one try, and a failure logs one fixed line. No log
     * line names a package, a label or a device: the counts only.
     *
     * No content intent: Profile reaches its held-apps screen only through its Apps menu, and no EXTRA_OPEN value
     * opens it, so a tap on the notice only dismisses it (auto-cancel).
     */
    static void announceHolds(Context ctx, int userId, AppClaim.Result applied) {
        if (applied == null) return;
        java.util.List<String> posted = new java.util.ArrayList<>();
        android.app.NotificationManager nm = null;
        java.io.File f = null;
        byte[] previous = null; // the file's bytes before this call; null when it did not exist
        java.util.Set<String> before = null; // the noticed set as this call read it
        java.util.Set<String> pendingBefore = null; // the pending cancels as this call read them
        java.util.Set<String> noticed = null; // the noticed set as this call wrote it
        java.util.LinkedHashMap<String, android.app.Notification> built = new java.util.LinkedHashMap<>();
        boolean wrote = false;
        try {
            f = new java.io.File(ctx.getFilesDir(), AppHoldNotice.FILE);
            java.util.List<String> released = applied.released;
            if (applied.held.isEmpty() && released.isEmpty() && !f.exists()) return;
            nm = ctx.getSystemService(android.app.NotificationManager.class);
            if (nm == null) throw new IllegalStateException();
            // The releases FIRST, apart from the file: a failed write below must not leave a released app's notice up.
            // Each cancel is attempted; the ones that fail are kept for the file, below.
            java.util.Set<String> uncancelled = new java.util.LinkedHashSet<>();
            for (String pkg : released) {
                try { nm.cancel(pkg, AppHoldNotice.NOTIF_ID); } catch (Throwable bad) { uncancelled.add(pkg); }
            }
            java.util.Set<String> usedHere = new java.util.HashSet<>(AppHeld.heldNow(ctx));
            if (f.exists()) previous = java.nio.file.Files.readAllBytes(f.toPath());
            String text = previous == null ? null : new String(previous, java.nio.charset.StandardCharsets.UTF_8);
            before = AppHoldNotice.parse(text);
            pendingBefore = AppHoldNotice.parsePending(text);
            // An unreadable claim record says nothing about what is still held: keep the noticed set as it is.
            java.util.Map<String, String> claims = AppClaim.claimsForScreen(ctx);
            noticed = claims == null ? new java.util.LinkedHashSet<>(before)
                    : AppHoldNotice.prune(before, claims.keySet());
            noticed.removeAll(released); // released: held elsewhere no more, whatever the record says
            // This cycle's holds, then a pending package that is claimed elsewhere again AND on this session's receipt:
            // held again since its release, and not announced, because its stale notice is pending, not noticed
            // (RF-007). The claim alone is not a hold: the framework may have refused it, and only an accepted hold
            // writes a receipt line (RF-008). An unreadable receipt proves no hold, so it announces nothing here.
            java.util.List<String> heldAgain = new java.util.ArrayList<>(applied.held);
            java.util.List<String> onRecord = pendingBefore.isEmpty() || claims == null
                    ? null : AppClaim.holdsOnRecord(ctx, userId);
            if (onRecord != null) {
                for (String pkg : pendingBefore) {
                    if (claims.containsKey(pkg) && onRecord.contains(pkg) && !released.contains(pkg)) heldAgain.add(pkg);
                }
            }
            java.util.List<String> announce = AppHoldNotice.toAnnounce(heldAgain, usedHere, noticed);
            java.util.Map<String, String> names = announce.isEmpty()
                    ? java.util.Collections.<String, String>emptyMap() : AppClaim.namesForScreen(ctx);
            android.content.pm.PackageManager pm = ctx.getPackageManager();
            for (String pkg : announce) {
                CharSequence label;
                try {
                    label = pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0));
                } catch (android.content.pm.PackageManager.NameNotFoundException gone) {
                    continue; // not installed for this user: nothing to announce
                }
                String title = AppHoldNotice.title(label.toString(), names.get(pkg));
                built.put(pkg, new android.app.Notification.Builder(ctx, AppHoldNotice.CHANNEL)
                        .setSmallIcon(R.drawable.ic_backup_warn)
                        .setContentTitle(title)
                        .setContentText(AppHoldNotice.body())
                        .setStyle(new android.app.Notification.BigTextStyle().bigText(AppHoldNotice.body()))
                        .setAutoCancel(true)
                        .build());
            }
            // A package pruned from the file is held elsewhere no more, and a pending one has a stale notice up:
            // cancel both. A package about to be posted is skipped, because its post replaces the stale notice.
            java.util.Set<String> stale = new java.util.LinkedHashSet<>();
            for (String pkg : before) if (!noticed.contains(pkg)) stale.add(pkg);
            stale.addAll(pendingBefore);
            stale.removeAll(released);
            stale.removeAll(built.keySet());
            for (String pkg : stale) {
                try { nm.cancel(pkg, AppHoldNotice.NOTIF_ID); } catch (Throwable bad) { uncancelled.add(pkg); }
            }
            if (!uncancelled.isEmpty()) {
                // A stale notice may still be up: keep its package PENDING for the next cycle, and post nothing. A
                // package that was skipped above for its post keeps its stale notice too, so it stays pending.
                java.util.Set<String> pending = new java.util.LinkedHashSet<>(uncancelled);
                for (String pkg : built.keySet()) if (pendingBefore.contains(pkg)) pending.add(pkg);
                noticed.removeAll(pending);
                if (!noticed.equals(before) || !pending.equals(pendingBefore)) {
                    writeNoticed(f, AppHoldNotice.render(noticed, pending));
                }
                throw new IllegalStateException();
            }
            noticed.addAll(built.keySet());
            // The file FIRST, with no pending line left. Nothing below this line runs when the write fails.
            if (!noticed.equals(before) || !pendingBefore.isEmpty()) {
                writeNoticed(f, AppHoldNotice.render(noticed)); wrote = true;
            }
            if (!built.isEmpty()) {
                nm.createNotificationChannel(new android.app.NotificationChannel(AppHoldNotice.CHANNEL,
                        AppHoldNotice.CHANNEL_NAME, android.app.NotificationManager.IMPORTANCE_DEFAULT));
            }
            for (java.util.Map.Entry<String, android.app.Notification> e : built.entrySet()) {
                nm.notify(e.getKey(), AppHoldNotice.NOTIF_ID, e.getValue());
                posted.add(e.getKey());
            }
            int nAnnounced = posted.size();
            int nNoticed = noticed.size();
            android.util.Log.i("NowhereChooser", "hold notice: announced=" + nAnnounced + " noticed=" + nNoticed
                    + " (NWP-20270102-18)");
        } catch (Throwable t) {
            java.util.Set<String> stillUp = new java.util.HashSet<>(); // posted, and the cancel failed
            if (nm != null) {
                for (String pkg : posted) {
                    try { nm.cancel(pkg, AppHoldNotice.NOTIF_ID); } catch (Throwable bad) { stillUp.add(pkg); }
                }
            }
            if (wrote) {
                // Take back only this call's additions, so the packages whose notice was cancelled are announced
                // again. The pruning stands: a package dropped as released stays dropped, or its next hold is
                // filtered out as already noticed. A notice whose cancel failed is still up, so it stays noticed.
                // A pending package that was never posted keeps its stale notice, so it stays pending.
                // When nothing else changed, the previous bytes go back as they were.
                try {
                    java.util.Set<String> keep = new java.util.LinkedHashSet<>(noticed);
                    for (String pkg : built.keySet()) if (!stillUp.contains(pkg)) keep.remove(pkg);
                    java.util.Set<String> pending = new java.util.LinkedHashSet<>();
                    for (String pkg : built.keySet()) {
                        if (pendingBefore.contains(pkg) && !posted.contains(pkg)) pending.add(pkg);
                    }
                    if (keep.equals(before) && pending.equals(pendingBefore)) {
                        if (previous == null) f.delete();
                        else writeNoticed(f, new String(previous, java.nio.charset.StandardCharsets.UTF_8));
                    } else {
                        writeNoticed(f, AppHoldNotice.render(keep, pending));
                    }
                } catch (Throwable ignore) { }
            }
            android.util.Log.w("NowhereChooser", "hold notice failed: nothing announced (NWP-20270102-18)");
        }
    }

    /**
     * NWP-20270103-11: the holder's half of remote release, the Android half of {@link ReleaseHonour} (its class
     * comment states the rule and why). Only {@link #claimsCycle} calls it, under its lock.
     *
     * It reads files/{@value ReleaseHonour#ASKS_IN} (absent or unreadable = no asks) and keeps the asks for apps this
     * phone holds ({@code AppHeld.heldNow}). When one is left, it asks the daemon once for GET-SEAL-LANDED and once for
     * GET-SYNC-STATUS (both lock-free, bounded; no answer = no landed save and not clean, so nothing is let go), and
     * reads the usage events once. Usage events it cannot read let nothing go: unknown use is not "not used". Each
     * HONOUR goes through {@code AppHeld.release}, the same call as Profile's Release, never releaseAll. Nothing is
     * shown on this phone. The log lines carry counts only, never a package or a unit.
     */
    static void honourReleaseAsks(Context ctx) {
        try {
            String text = null;
            try {
                java.io.File f = new java.io.File(ctx.getFilesDir(), ReleaseHonour.ASKS_IN);
                if (f.isFile()) {
                    text = new String(java.nio.file.Files.readAllBytes(f.toPath()), java.nio.charset.StandardCharsets.UTF_8);
                }
            } catch (Throwable unreadable) {
                text = null; // an unreadable file is no asks: nothing is let go
            }
            java.util.List<String> asks = ReleaseHonour.parseAsks(text);
            if (asks.isEmpty()) return;
            java.util.List<String> mine = new java.util.ArrayList<>(asks);
            mine.retainAll(AppHeld.heldNow(ctx));
            int let = 0, inUse = 0, unsaved = 0;
            if (!mine.isEmpty()) {
                long landedS = ReleaseHonour.landedSeconds(DaemonSocket.roundTrip("GET-SEAL-LANDED\n", 8000));
                boolean clean = ReleaseHonour.clean(DaemonSocket.roundTrip("GET-SYNC-STATUS\n", 8000));
                java.util.Map<String, java.util.List<ReleaseHonour.Event>> events = foregroundEvents(ctx, mine);
                if (events == null) {
                    android.util.Log.w("NowhereChooser", "release asks: " + asks.size()
                            + " for this device, none let go: the usage events cannot be read");
                    return;
                }
                for (String pkg : mine) {
                    ReleaseHonour.Verdict v = ReleaseHonour.verdict(pkg, events.get(pkg), landedS, clean);
                    if (v == ReleaseHonour.Verdict.HONOUR) {
                        AppHeld.release(ctx, pkg);
                        let++;
                    } else if (v == ReleaseHonour.Verdict.IN_USE) {
                        inUse++;
                    } else {
                        unsaved++;
                    }
                }
            }
            android.util.Log.i("NowhereChooser", "release asks: " + asks.size() + " for this device, " + let
                    + " let go, " + inUse + " in use, " + unsaved + " not saved yet");
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "release asks: failed, nothing more let go this cycle");
        }
    }

    /**
     * NWP-20270103-11: the foreground events (resume, pause, stop) of {@code pkgs} over ReleaseHonour's window, per
     * package in time order, from ONE UsageStatsManager.queryEvents; null when they cannot be read (no manager, a
     * null result, an error). A package with no such event has no entry.
     */
    static java.util.Map<String, java.util.List<ReleaseHonour.Event>> foregroundEvents(Context ctx,
            java.util.Collection<String> pkgs) {
        try {
            android.app.usage.UsageStatsManager usm = ctx.getSystemService(android.app.usage.UsageStatsManager.class);
            if (usm == null) return null; // not "no usage": see AppHeld's NULL-manager note
            long now = System.currentTimeMillis();
            android.app.usage.UsageEvents ue = usm.queryEvents(now - ReleaseHonour.WINDOW_MS, now);
            if (ue == null) return null;
            java.util.Map<String, java.util.List<ReleaseHonour.Event>> out = new java.util.HashMap<>();
            android.app.usage.UsageEvents.Event e = new android.app.usage.UsageEvents.Event();
            while (ue.hasNextEvent()) {
                ue.getNextEvent(e);
                String p = e.getPackageName();
                if (p == null || !pkgs.contains(p)) continue;
                ReleaseHonour.Event ev = ReleaseHonour.foreground(e.getEventType(), e.getTimeStamp());
                if (ev == null) continue;
                java.util.List<ReleaseHonour.Event> l = out.get(p);
                if (l == null) out.put(p, l = new java.util.ArrayList<>());
                l.add(ev);
            }
            return out;
        } catch (Throwable t) {
            return null;
        }
    }

    /**
     * NWP-20270103-10: the completion of a remote release ask (backlog §C, "REMOTE RELEASE — ask the handset that holds
     * an app to let go of it"). For each LIVE ask of files/{@value ReleaseAsk#FILE} whose package the claim record no
     * longer lists ({@link ReleaseAsk#completed}): post one notice saying the app can open here, cancel that package's
     * hold notice, and write the list without the ask. Only {@link #claimsCycle} calls it, under its lock, right after
     * {@link #announceHolds}.
     *
     * The record is read with {@code AppClaim.claimsForScreen}, which returns null for an UNREADABLE record, and never
     * with {@code claimedElsewhere}, which reads that as empty: an unreadable record must complete nothing, or every
     * ask would read as answered. The list is read and written under the {@code ReleaseAsk.class} monitor, the lock
     * ProfileActivity's Ask takes for its own read-modify-rename, so neither writer loses the other's change.
     *
     * The record alone does not say the app can open HERE. This device lets go of its own hold of the app only when it
     * applies the record, and it can keep it: a refused release, the data barrier (AppClaim.release skips an app the
     * barrier holds), or a receipt it cannot read. So a package also needs a READABLE receipt that no longer lists it
     * ({@code AppClaim.holdsOnRecord}, null when unreadable) and must not be suspended now ({@code AppClaim.heldNow}).
     * A package that fails either check keeps its ask and gets no notice; a later cycle that finds it released posts
     * once.
     *
     * Per package, in this order: the post, the cancel, the write. A failure stops the call and keeps the ask, so the
     * next cycle tries again; a repeated post replaces the same notice (the package is the TAG, {@link ReleaseAsk#NOTIF_ID}
     * the id). A package no longer installed for this user leaves the list with no notice. No log line names a package,
     * a label or a device: the counts only.
     */
    static void completeReleaseAsks(Context ctx, int userId) {
        try {
            java.io.File f = new java.io.File(ctx.getFilesDir(), ReleaseAsk.FILE);
            int live;
            int done = 0;
            synchronized (ReleaseAsk.class) {
                if (!f.exists()) return;
                String text = readReleaseAsks(f);
                if (text == null) throw new java.io.IOException();
                long now = System.currentTimeMillis() / 1000L;
                live = ReleaseAsk.liveCount(text, now);
                java.util.Map<String, String> claims = AppClaim.claimsForScreen(ctx);
                java.util.Set<String> claimed = claims == null ? null : claims.keySet();
                java.util.List<String> completed = ReleaseAsk.completed(text, claimed, now);
                java.util.List<String> onRecord = completed.isEmpty() ? null : AppClaim.holdsOnRecord(ctx, userId);
                if (onRecord == null) completed.clear(); // the receipt cannot be read: no local release is proven
                for (java.util.Iterator<String> it = completed.iterator(); it.hasNext(); ) {
                    String pkg = it.next();
                    if (onRecord.contains(pkg) || AppClaim.heldNow(ctx, userId, pkg)) it.remove(); // still held here
                }
                if (!completed.isEmpty()) {
                    android.app.NotificationManager nm = ctx.getSystemService(android.app.NotificationManager.class);
                    if (nm == null) throw new IllegalStateException();
                    android.content.pm.PackageManager pm = ctx.getPackageManager();
                    nm.createNotificationChannel(new android.app.NotificationChannel(AppHoldNotice.CHANNEL,
                            AppHoldNotice.CHANNEL_NAME, android.app.NotificationManager.IMPORTANCE_DEFAULT));
                    for (String pkg : completed) {
                        CharSequence label = null;
                        try {
                            label = pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0));
                        } catch (android.content.pm.PackageManager.NameNotFoundException gone) {
                            // not installed for this user: nothing to open, so no notice; the ask still leaves the list
                        }
                        if (label != null) {
                            nm.notify(pkg, ReleaseAsk.NOTIF_ID, new android.app.Notification.Builder(ctx,
                                    AppHoldNotice.CHANNEL)
                                    .setSmallIcon(R.drawable.ic_backup_warn)
                                    .setContentTitle(ReleaseAsk.noticeTitle(label.toString()))
                                    .setContentText(ReleaseAsk.NOTICE_BODY)
                                    .setStyle(new android.app.Notification.BigTextStyle().bigText(ReleaseAsk.NOTICE_BODY))
                                    .setAutoCancel(true)
                                    .build());
                        }
                        nm.cancel(pkg, AppHoldNotice.NOTIF_ID);
                        text = ReleaseAsk.without(text, pkg);
                        writeNoticed(f, text);
                        done++;
                    }
                }
            }
            android.util.Log.i("NowhereChooser", "release asks: " + live + " live, " + done + " completed"
                    + " (NWP-20270103-10)");
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "release asks failed: the asks are kept (NWP-20270103-10)");
        }
    }

    /**
     * NWP-20270103-10: the release asks' file as its raw UTF-8 text: "" when absent, null when present but unreadable.
     * Raw, never line by line: BufferedReader.readLine also ends a line at a lone carriage return, where the agent's
     * fileReleaseAsks splits on newline only. A line the agent skips must reach ReleaseAsk.parse whole, so it is
     * skipped here too and a rewrite drops it. ProfileActivity's Ask reads the file through this too.
     */
    static String readReleaseAsks(java.io.File f) {
        if (!f.exists()) return "";
        try {
            return new String(java.nio.file.Files.readAllBytes(f.toPath()), java.nio.charset.StandardCharsets.UTF_8);
        } catch (Throwable t) {
            return null;
        }
    }

    /** Replace {@code f} with {@code text}: a sibling .tmp file, then an atomic rename. Leaves no .tmp file behind. */
    private static void writeNoticed(java.io.File f, String text) throws java.io.IOException {
        java.io.File tmp = new java.io.File(f.getParentFile(), f.getName() + ".tmp");
        try {
            java.nio.file.Files.write(tmp.toPath(), text.getBytes(java.nio.charset.StandardCharsets.UTF_8));
            java.nio.file.Files.move(tmp.toPath(), f.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                    java.nio.file.StandardCopyOption.ATOMIC_MOVE);
        } finally {
            if (tmp.isFile()) tmp.delete();
        }
    }

    private void setCredential(String pw) {
        try {
            android.app.admin.DevicePolicyManager dpm =
                    (android.app.admin.DevicePolicyManager) getSystemService(Context.DEVICE_POLICY_SERVICE);
            android.content.ComponentName admin = new android.content.ComponentName(this, AdminReceiver.class);
            byte[] token = new byte[32];
            new java.security.SecureRandom().nextBytes(token);
            boolean tokenSet = dpm.setResetPasswordToken(admin, token);
            boolean active = tokenSet && dpm.isResetPasswordTokenActive(admin);
            boolean pwSet = false;
            if (active) {
                // flags=0: set the credential but DON'T force an immediate lock. RESET_PASSWORD_REQUIRE_ENTRY
                // slam-locks the session the instant we set it, so the user (who just typed the passphrase at
                // the gate to log in) is dumped onto a lockscreen and must type it AGAIN before reaching home.
                // With no flag the session stays unlocked after login; the secure keyguard still challenges on
                // the next screen-off. (DIA-20260623-10)
                pwSet = dpm.resetPasswordWithToken(admin, pw, token, 0);
            }
            android.util.Log.i("NowhereChooser", "L1 CredentialService user="
                    + android.os.Process.myUserHandle() + " tokenSet=" + tokenSet
                    + " active=" + active + " pwSet=" + pwSet);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "CredentialService.setCredential", t);
        }
    }
}
