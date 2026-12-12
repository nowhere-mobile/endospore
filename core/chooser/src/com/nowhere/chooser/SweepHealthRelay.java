package com.nowhere.chooser;

import android.content.Context;
import android.content.Intent;

/**
 * NWP-20261227-08: the user-0 half of the health rule `sweep-stalled` (SweepHealth). The rule's inputs live in the
 * session user's chooser process, so the gate only keeps time: the session watcher
 * (ChooserActivity.startSyncStatusWatcher) calls {@link #tick} on every tick of a live session, beside
 * FreeFullNotice.tick, and {@link #end} when the session is gone.
 *
 * The first tick of a session records the time and sends nothing. The first explicit broadcast to
 * {@link SweepHealthReceiver} in the session user goes SweepHealth.CHECK_EVERY_MS after it, then one every
 * CHECK_EVERY_MS. The broadcast carries no data. A failed send waits for the next period. A new session user or
 * {@link #end} starts the schedule again.
 */
final class SweepHealthRelay {
    private SweepHealthRelay() {}

    private static final Object LOCK = new Object();
    private static int sUid = -1;
    private static long sNextAt = -1;

    /** Whether a send is due: {@code next} is set and reached. */
    static boolean due(long nowMs, long nextMs) {
        return nextMs >= 0 && nowMs >= nextMs;
    }

    /** One tick of live session uid. Called on the watcher thread. */
    static void tick(Context app, int uid) {
        long now = android.os.SystemClock.elapsedRealtime();
        synchronized (LOCK) {
            if (uid != sUid) {
                sUid = uid;
                sNextAt = now + SweepHealth.CHECK_EVERY_MS;
                return;
            }
            if (!due(now, sNextAt)) return;
            sNextAt = now + SweepHealth.CHECK_EVERY_MS;
        }
        send(app, uid);
    }

    /** No live session: forget the schedule. Called on the watcher thread. */
    static void end(Context app) {
        synchronized (LOCK) {
            sUid = -1;
            sNextAt = -1;
        }
    }

    /** The explicit broadcast into session user uid. False when it was not sent. */
    static boolean send(Context app, int uid) {
        try {
            app.sendBroadcastAsUser(new Intent(app, SweepHealthReceiver.class), android.os.UserHandle.of(uid));
            return true;
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "sweep health: not sent to user " + uid);
            return false;
        }
    }
}
