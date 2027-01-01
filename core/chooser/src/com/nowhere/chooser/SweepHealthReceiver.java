package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/**
 * NWP-20261227-08: the session half of the health rule `sweep-stalled` (SweepHealth). Runs IN THE ROAMED USER's chooser
 * process, where the sweep's work list, SweepHold, SweepJoin and the step marks live. SweepHealthRelay (user 0, the
 * gate's session watcher) sends it an explicit broadcast every SweepHealth.CHECK_EVERY_MS of a live session.
 *
 * One check: the pending Auto apps (UnarchiveService.pendingAutoApps), the hold and the network rule
 * (UnarchiveService.sweepHealthGates), SweepJoin.running() and UnarchiveService.sweepStuck(), into SweepHealth.check.
 * Then the notice in this user's shade: every NONE cancels it, whatever this process last posted (a notice outlives a
 * chooser process that died, and a restarted process starts at NONE); any other offer posts only when it differs from
 * the last offer this process posted. Fix is a broadcast back to this receiver (ACTION_FIX, NWP-20270107-13), which
 * runs SweepSvc.fix and no check: it frees a sweep service the system holds restarting with no process, then sends the
 * "Install pending apps now" start (UnarchiveService, EXTRA_SWEEP and EXTRA_BY_HAND, ACTION_FIX). Sign out, only on
 * FIX_AND_SIGN_OUT and SIGN_OUT_ONLY, opens the Profile screen, whose
 * own button is the sign-out. SIGN_OUT_ONLY posts Sign out alone, with no Fix (NWP-20270104-03): the abandoned pass's
 * thread has not left its loop (UnarchiveService.sweepStuck) for SweepHealth.STUCK_MS, and a Fix would only join that
 * pass, which never ends.
 *
 * The restart (NWP-20270105-02; docs/product-decisions.md, "2026-12-21 -- DECIDED: a sweep pass that never unwinds is
 * freed by restarting the session's chooser process, not by an in-process release"): at the check whose offer would
 * post Sign out alone, SweepHealth.claimRestart is true once per stuck episode and the check asks the daemon through
 * UnarchiveService.sweepRestartClaim (AUTO-SWEEP-RESTART). When granted, it cancels the notice (the restarted process
 * starts at NONE), logs one fixed line and returns true. onReceive finishes the broadcast and only then, in this order:
 * waits for CredentialService's running work (below), arms the one start, stops CredentialService (sStopCredService)
 * and UnarchiveService (sStopSweepService, NWP-20261224-23), and runs sExit, which ends THIS process: the process ends
 * itself, so no new privilege is needed (the gate or the daemon would need a cross-user kill). With both services
 * stopped, ActivityManager holds no record of either when the process dies, so the armed start and every later start
 * of CredentialService make a new one. The new process comes back with the lane, the walk and the join free (static
 * state in RAM). A LIMIT, a refused or an unanswered claim posts Sign out alone, as before; the daemon's count (at
 * most 2 per session) survives this process.
 *
 * The wait (NWP-20270107-19): an exit while CredentialService runs a unit (a delivered text, the claims pass after a
 * save) cuts that work off. So the restart waits until CredentialService.inFlight() is 0, at most SweepHealth
 * .WORK_WAIT_MS; with no work running it does not wait at all. It comes after the finish, because it can outlast the
 * broadcast's 60 s, and before the start is armed, because a start that fires during the wait would reach THIS process,
 * join the stuck pass and be lost. A sign-out begun by the end of the wait (SignOutGate) calls the restart off: its
 * screen lives in this process and the exit would close it, perhaps before the session is saved. Nothing is then armed,
 * stopped or ended, and the pass's restart is spent: if that sign-out fails, the next check offers Sign out alone, as
 * after a LIMIT.
 *
 * The one start (NWP-20270106-01; docs/product-decisions.md, "2026-12-22 -- DECIDED: after a granted restart the fresh
 * chooser starts the next Auto sweep itself, once"): sStartAfterRestart arms one alarm, SweepHealth
 * .RESTART_START_DELAY_MS after the wait's end, whose foreground-service start brings up the new process and runs only
 * the sweep (restartStartIntent). The alarm belongs to the system, so it outlives this process. The start may leave the
 * background because an exact alarm's delivery is exempt from Android's background-start limit (USE_EXACT_ALARM is
 * declared); the inexact fallback has no such exemption and may be refused, so it is logged. One start per granted
 * restart and no retry; nothing else arms a start, and nothing else starts a sweep without the user's tap.
 *
 * A check never starts a sweep itself: this process does so only at the user's tap on Fix (SweepSvc.fix). The rule
 * never signs out: only the user's tap does. The restart, with the one start it arms, is the rule's one automatic act.
 * goAsync and one worker thread; the reads are bounded (2 s and 5 s read caps behind the connect cap) so a check ends
 * inside the 60 s background-broadcast budget; a granted restart's wait comes after the broadcast is finished. A check
 * that finds another one still running does nothing; the next period checks again. Not exported.
 */
public class SweepHealthReceiver extends BroadcastReceiver {
    // The health channel of NWP-20261201-10 (ChooserActivity.NOTIF_HEALTH_CHANNEL). Its name and description must stay
    // equal to postHealthNotice's: a second createNotificationChannel with other text renames the channel.
    static final String CHANNEL = "nowhere.health";

    private static final Object LOCK = new Object();
    private static boolean sBusy;
    /** The offer this process last posted, NONE after a cancel. Under LOCK. */
    private static int sPosted = SweepHealth.NONE;

    /** NWP-20270105-02: ends this process after a granted restart. A hook so the cases replace it. */
    static Runnable sExit = () -> android.os.Process.killProcess(android.os.Process.myPid());

    /** NWP-20261224-23: stops this user's UnarchiveService in ActivityManager before the process ends. Without the
     *  stop: the chooser is a persistent app, so ActivityManager schedules a restart of every service its dead process
     *  ran; this service's starts are not sticky, so that restart is never made, the dead service's record stays on
     *  the restart list, and ActivityManager holds every later start for it there, the armed one included (seen on
     *  lynx, 2026-12-24, build 2026122401). It is the state CredSvcWatch frees CredentialService from. A stopped
     *  service has no record when the process dies, so the armed start makes a new one in the new process. The intent
     *  names the service and nothing else. It never throws: the restart follows whether or not the stop was made. A
     *  hook so the cases can replace it. */
    static java.util.function.Consumer<Context> sStopSweepService = ctx -> {
        try {
            boolean found = ctx.stopService(new Intent(ctx, UnarchiveService.class));
            android.util.Log.i("NowhereChooser",
                    "sweep health: the sweep service was stopped before the restart (found=" + (found ? 1 : 0) + ")");
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser",
                    "sweep health: the sweep service could not be stopped before the restart");
        }
    };

    /** NWP-20270107-19: stops this user's CredentialService as sStopSweepService stops the sweep's, and for the same
     *  reason: its starts are not sticky either, so a record left on the restart list would hold every later start for
     *  it (a delivered text, the claims pass after a save, the alarm relay at a lock). Work that outlasted the wait is
     *  cut off by the exit, but nothing stays parked. The intent names the service and nothing else. It never throws:
     *  the restart follows whether or not the stop was made. A hook so the cases can replace it. */
    static java.util.function.Consumer<Context> sStopCredService = ctx -> {
        try {
            boolean found = ctx.stopService(new Intent(ctx, CredentialService.class));
            android.util.Log.i("NowhereChooser",
                    "sweep health: the credential service was stopped before the restart (found=" + (found ? 1 : 0) + ")");
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser",
                    "sweep health: the credential service could not be stopped before the restart");
        }
    };

    /** NWP-20270107-19: the sleep between two looks at the running work. An interrupt ends the wait (waitForWork
     *  catches the throw). A hook so the cases replace it. */
    static java.util.function.LongConsumer sSleep = ms -> {
        try {
            Thread.sleep(ms);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException(e);
        }
    };

    /** NWP-20270106-01: the one start after a granted restart: the gate's "only the sweep" form (EXTRA_NET_REKICK), so
     *  no sign-in work runs again. Not by hand: a Pause or Stop and the network rule still hold. */
    static Intent restartStartIntent(Context ctx) {
        return new Intent(ctx, UnarchiveService.class)
                .putExtra(UnarchiveService.EXTRA_SWEEP, true)
                .putExtra(UnarchiveService.EXTRA_NET_REKICK, true);
    }

    /** NWP-20270106-01: arms the one start after a granted restart. It never throws: the restart follows whether or
     *  not the start was armed. A hook so the cases can replace it. */
    static java.util.function.Consumer<Context> sStartAfterRestart = ctx -> {
        try {
            android.app.PendingIntent pi = android.app.PendingIntent.getForegroundService(ctx,
                    SweepHealth.RESTART_START_REQUEST, restartStartIntent(ctx),
                    android.app.PendingIntent.FLAG_ONE_SHOT | android.app.PendingIntent.FLAG_IMMUTABLE);
            android.app.AlarmManager am = java.util.Objects.requireNonNull(
                    ctx.getSystemService(android.app.AlarmManager.class));
            long when = android.os.SystemClock.elapsedRealtime() + SweepHealth.RESTART_START_DELAY_MS;
            try {
                am.setExactAndAllowWhileIdle(android.app.AlarmManager.ELAPSED_REALTIME_WAKEUP, when, pi);
            } catch (Throwable t) {
                android.util.Log.w("NowhereChooser", "sweep health: exact alarm refused, the start is armed inexact");
                am.setAndAllowWhileIdle(android.app.AlarmManager.ELAPSED_REALTIME_WAKEUP, when, pi);
            }
            android.util.Log.i("NowhereChooser", "sweep health: one Auto sweep start armed after the restart");
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "sweep health: the start after the restart could not be armed");
        }
    };

    @Override
    public void onReceive(final Context ctx, Intent intent) {
        // NWP-20270107-13: the notice's Fix. SweepHealthRelay's check broadcast has no action.
        if (intent != null && SweepHealth.ACTION_FIX.equals(intent.getAction())) { fixTapped(ctx); return; }
        final PendingResult pr = goAsync();
        Thread worker = new Thread(() -> {
            boolean restart = false;
            try {
                restart = check(ctx);
            } catch (Throwable t) {
                android.util.Log.w("NowhereChooser", "sweep health check", t);
            } finally {
                pr.finish();
            }
            // NWP-20270107-19: running work gets a bounded time to end; a sign-out begun by then calls the restart off.
            if (restart) {
                long from = android.os.SystemClock.elapsedRealtime();
                int left = SweepHealth.waitForWork(CredentialService::inFlight,
                        android.os.SystemClock::elapsedRealtime, sSleep);
                android.util.Log.i("NowhereChooser", "sweep health: the restart waited "
                        + (android.os.SystemClock.elapsedRealtime() - from) / 1000 + " s for running work, units left=" + left);
                if (SignOutGate.begun()) {
                    android.util.Log.i("NowhereChooser", "sweep health: a sign-out has begun, the restart is called off");
                    restart = false;
                }
            }
            // NWP-20270106-01: one start per granted restart, armed after the wait so it cannot reach this process.
            if (restart) sStartAfterRestart.accept(ctx);
            // Both services are stopped before the exit, so ActivityManager has no record of either to restart.
            if (restart) sStopCredService.accept(ctx);
            if (restart) sStopSweepService.accept(ctx);
            // NWP-20270105-02: the broadcast is finished before the process ends.
            if (restart) sExit.run();
        }, "nowhere-sweep-health");
        worker.setDaemon(true);
        worker.start();
    }

    /** NWP-20270107-13: the user tapped Fix: SweepSvc.fix on a worker thread, then the finish. No check, no claim, no
     *  post. The tap on the notice's action is what lets this process start a foreground service here. */
    private void fixTapped(final Context ctx) {
        final PendingResult pr = goAsync();
        Thread worker = new Thread(() -> {
            try {
                SweepSvc.fix(ctx);
            } finally {
                pr.finish();
            }
        }, "nowhere-sweep-fix");
        worker.setDaemon(true);
        worker.start();
    }

    /** One check, never two at once: a check that finds one running returns. True when the daemon granted the
     *  restart: the notice is cancelled, and the caller waits for running work, arms one sweep start, stops both
     *  services and ends this process, unless a sign-out has begun. */
    static boolean check(Context ctx) {
        synchronized (LOCK) {
            if (sBusy) return false;
            sBusy = true;
        }
        try {
            SweepHealth.noteRestarts(UnarchiveService.sweepRestarts()); // NWP-20270105-02: the report's restarts=
            boolean pending = !UnarchiveService.pendingAutoApps(ctx, false).isEmpty();
            boolean[] gates = UnarchiveService.sweepHealthGates(ctx); // {held, mayFetch}
            boolean running = SweepJoin.running();
            boolean stuck = UnarchiveService.sweepStuck(); // NWP-20270104-03: read before SweepHealth's monitor
            int offer = SweepHealth.check(pending, gates[1], gates[0], running, stuck,
                    android.os.SystemClock.elapsedRealtime());
            String line = SweepHealth.takeLog();
            if (line != null) android.util.Log.i("NowhereChooser", line);
            // NWP-20270105-02: once per stuck pass, and only when the daemon grants it (at most 2 per session).
            if (SweepHealth.claimRestart(offer) && UnarchiveService.sweepRestartClaim() > 0) {
                synchronized (LOCK) {
                    cancel(ctx);
                    sPosted = SweepHealth.NONE;
                }
                android.util.Log.i("NowhereChooser", "sweep health: stuck pass, restarting the chooser process");
                return true;
            }
            show(ctx, offer);
            return false;
        } finally {
            synchronized (LOCK) { sBusy = false; }
        }
    }

    /** The notice for {@code offer}: NONE always cancels; another offer posts when it differs from the last post. */
    static void show(Context ctx, int offer) {
        synchronized (LOCK) {
            if (offer == SweepHealth.NONE) {
                cancel(ctx);
                sPosted = SweepHealth.NONE;
                return;
            }
            if (offer == sPosted) return;
            if (post(ctx, offer)) sPosted = offer;
        }
    }

    /** Post the notice in this user's shade. Dismissible. True when it was posted. */
    static boolean post(Context ctx, int offer) {
        try {
            android.app.NotificationManager nm = ctx.getSystemService(android.app.NotificationManager.class);
            if (nm == null) return false;
            android.app.NotificationChannel ch = new android.app.NotificationChannel(
                    CHANNEL, "Phone health", android.app.NotificationManager.IMPORTANCE_DEFAULT);
            ch.setDescription("Tells you about a known fault on this phone and offers a fix");
            nm.createNotificationChannel(ch);
            boolean still = offer == SweepHealth.FIX_AND_SIGN_OUT || offer == SweepHealth.SIGN_OUT_ONLY;
            String body = still ? SweepHealth.BODY_STILL : SweepHealth.BODY;
            android.app.PendingIntent fix = android.app.PendingIntent.getBroadcast(ctx, SweepHealth.FIX_REQUEST,
                    new Intent(ctx, SweepHealthReceiver.class).setAction(SweepHealth.ACTION_FIX),
                    android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT);
            android.app.Notification.Builder b = new android.app.Notification.Builder(ctx, CHANNEL)
                    .setSmallIcon(R.drawable.ic_backup_warn)
                    .setContentTitle(SweepHealth.TITLE)
                    .setContentText(body)
                    .setStyle(new android.app.Notification.BigTextStyle().bigText(body))
                    .setOnlyAlertOnce(true)
                    .setShowWhen(false);
            // NWP-20270104-03: no Fix on SIGN_OUT_ONLY: it would only join the stuck pass.
            if (offer != SweepHealth.SIGN_OUT_ONLY) {
                b.addAction(new android.app.Notification.Action.Builder(
                        (android.graphics.drawable.Icon) null, SweepHealth.FIX, fix).build());
            }
            if (offer == SweepHealth.FIX_AND_SIGN_OUT || offer == SweepHealth.SIGN_OUT_ONLY) {
                android.app.PendingIntent open = android.app.PendingIntent.getActivity(ctx, SweepHealth.FIX_REQUEST,
                        new Intent().setClassName(ctx, HealthNotice.SIGN_OUT_CLASS)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT);
                b.addAction(new android.app.Notification.Action.Builder(
                        (android.graphics.drawable.Icon) null, HealthNotice.SIGN_OUT, open).build());
            }
            nm.notify(SweepHealth.NOTIF_ID, b.build());
            return true;
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "sweep health post", t);
            return false;
        }
    }

    /** Clear the notice from this user's shade. Idempotent. */
    static void cancel(Context ctx) {
        try {
            android.app.NotificationManager nm = ctx.getSystemService(android.app.NotificationManager.class);
            if (nm != null) nm.cancel(SweepHealth.NOTIF_ID);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "sweep health cancel", t);
        }
    }
}
