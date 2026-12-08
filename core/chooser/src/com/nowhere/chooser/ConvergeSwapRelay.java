package com.nowhere.chooser;

import android.content.Context;
import android.content.Intent;

/** NWP-20261220-08: the user-0 triggers of the convergence swap (ConvergeSwapReceiver, in the session user).
 *
 *  The gate's session watcher (ChooserActivity.startSyncStatusWatcher) calls tick() on every tick of a live session
 *  and end() when the session is gone; the user-0 ACTION_SCREEN_OFF handling calls screenOff(). tick() reads
 *  GET-SEAL-LANDED at most once every POLL_MS, off the watcher thread, never two at once, and sends the receiver a
 *  broadcast when the stamp moves (the first readable stamp of a session counts as a move). screenOff() sends one at
 *  once while a session is live: with the screen off no app is on screen. An unreadable reply changes nothing. */
final class ConvergeSwapRelay {
    private ConvergeSwapRelay() {}

    /** The least time between two GET-SEAL-LANDED reads: 60 s. */
    static final long POLL_MS = 60_000L;
    static final int READ_CAP_MS = 5000;

    private static final Object LOCK = new Object();
    private static int sUid = -1;
    private static long sGen;
    private static long sLastPollMs = -1;
    private static long sStamp = -1;
    private static boolean sInFlight;

    /** One tick of live session uid. Called on the watcher thread. */
    static void tick(Context app, int uid) {
        final long gen;
        synchronized (LOCK) {
            if (uid != sUid) {
                resetLocked();
                sUid = uid;
            }
            long now = android.os.SystemClock.elapsedRealtime();
            if (sInFlight || (sLastPollMs >= 0 && now - sLastPollMs < POLL_MS)) return;
            sInFlight = true;
            sLastPollMs = now;
            gen = sGen;
        }
        new Thread(() -> {
            String reply = null;
            try {
                reply = DaemonSocket.roundTrip("GET-SEAL-LANDED\n", READ_CAP_MS);
            } catch (Throwable ignore) {
            }
            long v = BackNowCycle.landedStamp(reply);
            boolean send;
            synchronized (LOCK) {
                sInFlight = false;
                send = gen == sGen && v >= 0 && v != sStamp;
                if (send) sStamp = v;
            }
            if (send) send(app, uid);
        }, "nowhere-converge-relay").start();
    }

    /** The screen went off: trigger the live session's receiver at once. */
    static void screenOff(Context app) {
        int uid;
        synchronized (LOCK) {
            uid = sUid;
        }
        if (uid >= 0) send(app, uid);
    }

    /** No live session: forget it, so a late read of it sends nothing. Called on the watcher thread. */
    static void end(Context app) {
        synchronized (LOCK) {
            resetLocked();
        }
    }

    private static void resetLocked() {
        sUid = -1;
        sGen++;
        sLastPollMs = -1;
        sStamp = -1;
    }

    private static void send(Context app, int uid) {
        try {
            app.sendBroadcastAsUser(new Intent(app, ConvergeSwapReceiver.class)
                    .addFlags(Intent.FLAG_INCLUDE_STOPPED_PACKAGES),
                    android.os.UserHandle.of(uid));
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "converge-swap: relay send failed");
        }
    }
}
