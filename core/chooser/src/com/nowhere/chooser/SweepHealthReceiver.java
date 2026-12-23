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
 * the last offer this process posted. Fix is the "Install pending apps now" start (UnarchiveService, EXTRA_SWEEP and
 * EXTRA_BY_HAND, ACTION_FIX); Sign out, only on FIX_AND_SIGN_OUT and SIGN_OUT_ONLY, opens the Profile screen, whose
 * own button is the sign-out. SIGN_OUT_ONLY posts Sign out alone, with no Fix (NWP-20270104-03): the abandoned pass's
 * thread has not left its loop (UnarchiveService.sweepStuck) for SweepHealth.STUCK_MS, and a Fix would only join that
 * pass, which never ends.
 *
 * It never starts a sweep and never signs out: only the user's tap acts. goAsync and one worker thread; the reads are
 * bounded (a 2 s and a 5 s read cap behind the connect cap) so a check ends inside the 60 s background-broadcast
 * budget. A check that finds another one still running does nothing; the next period checks again. Not exported.
 */
public class SweepHealthReceiver extends BroadcastReceiver {
    // The health channel of NWP-20261201-10 (ChooserActivity.NOTIF_HEALTH_CHANNEL). Its name and description must stay
    // equal to postHealthNotice's: a second createNotificationChannel with other text renames the channel.
    static final String CHANNEL = "nowhere.health";

    private static final Object LOCK = new Object();
    private static boolean sBusy;
    /** The offer this process last posted, NONE after a cancel. Under LOCK. */
    private static int sPosted = SweepHealth.NONE;

    @Override
    public void onReceive(final Context ctx, Intent intent) {
        final PendingResult pr = goAsync();
        Thread worker = new Thread(() -> {
            try {
                check(ctx);
            } catch (Throwable t) {
                android.util.Log.w("NowhereChooser", "sweep health check", t);
            } finally {
                pr.finish();
            }
        }, "nowhere-sweep-health");
        worker.setDaemon(true);
        worker.start();
    }

    /** One check, never two at once: a check that finds one running returns. */
    static void check(Context ctx) {
        synchronized (LOCK) {
            if (sBusy) return;
            sBusy = true;
        }
        try {
            boolean pending = !UnarchiveService.pendingAutoApps(ctx, false).isEmpty();
            boolean[] gates = UnarchiveService.sweepHealthGates(ctx); // {held, mayFetch}
            boolean running = SweepJoin.running();
            boolean stuck = UnarchiveService.sweepStuck(); // NWP-20270104-03: read before SweepHealth's monitor
            int offer = SweepHealth.check(pending, gates[1], gates[0], running, stuck,
                    android.os.SystemClock.elapsedRealtime());
            String line = SweepHealth.takeLog();
            if (line != null) android.util.Log.i("NowhereChooser", line);
            show(ctx, offer);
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
            android.app.PendingIntent fix = android.app.PendingIntent.getForegroundService(ctx, SweepHealth.FIX_REQUEST,
                    new Intent(ctx, UnarchiveService.class).setAction(SweepHealth.ACTION_FIX)
                            .putExtra(UnarchiveService.EXTRA_SWEEP, true)
                            .putExtra(UnarchiveService.EXTRA_BY_HAND, true),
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
