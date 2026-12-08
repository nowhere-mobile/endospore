package com.nowhere.chooser;

import android.content.Context;
import android.content.Intent;

/**
 * NWP-20261220-04: the user-0 half of the losing device's immediate discard notification (2026-11-17 answer 2,
 * docs/multi-device-convergence.md §9.5). A discard happens in a seal round whose head landed, so the gate watches the
 * landed stamp: the gate's session watcher (ChooserActivity.startSyncStatusWatcher) calls {@link #tick} on every tick
 * of a live session, beside FreeFullNotice.tick, and {@link #end} when the session is gone.
 *
 * tick() reads GET-SEAL-LANDED at most every {@link #POLL_MS}, off the watcher thread, never two at once. When the
 * stamp moves to a new positive value (the first one read in the session included), it sends an explicit broadcast to
 * {@link DiscardNowReceiver} in the session user, which asks GET-DISCARD-NOW itself (the daemon answers only the
 * session's own chooser) and posts the notification. The broadcast carries no data. A failed read keeps the last
 * stamp; a failed send leaves the stamp unseen, so the next read sends again. A read that finishes after its session
 * ended (a new generation) changes nothing.
 *
 * Behind the agent's NOWHERE_CONVERGE: with the flag off GET-DISCARD-NOW answers NONE and the receiver posts nothing.
 * No log line names an app, a label or the profile.
 */
final class DiscardNowRelay {
    private DiscardNowRelay() {}

    /** The least time between two GET-SEAL-LANDED reads: 60 s. */
    static final long POLL_MS = 60_000L;

    // ---- The host's state, under LOCK.
    private static final Object LOCK = new Object();
    private static int sUid = -1;
    private static long sGen;
    private static long sLastPollMs = -1;
    private static long sLastStamp = -1;
    private static boolean sInFlight;

    /** Whether a read is due: the first one at once, then not before POLL_MS after the last. */
    static boolean due(long nowMs, long lastMs) {
        return lastMs < 0 || nowMs - lastMs >= POLL_MS;
    }

    /** Whether a read stamp is news: a positive stamp that differs from the last one sent. */
    static boolean moved(long stamp, long last) {
        return stamp > 0 && stamp != last;
    }

    /** One tick of live session uid: start a read when one is due. Called on the watcher thread. */
    static void tick(Context app, int uid) {
        final long gen;
        synchronized (LOCK) {
            if (uid != sUid) {
                endLocked();
                sUid = uid;
            }
            long now = android.os.SystemClock.elapsedRealtime();
            if (sInFlight || !due(now, sLastPollMs)) return;
            sInFlight = true;
            sLastPollMs = now;
            gen = sGen;
        }
        Thread t = new Thread(() -> {
            long stamp = -1;
            try {
                stamp = BackNowCycle.landedStamp(DaemonSocket.roundTrip("GET-SEAL-LANDED\n", DaemonReadCap.SHORT_MS));
            } catch (Throwable ignore) {
            }
            landed(app, uid, gen, stamp);
        }, "nowhere-discard-now");
        t.setDaemon(true);
        t.start();
    }

    /** A read's stamp for session uid of generation gen: send the broadcast when it moved. */
    static void landed(Context app, int uid, long gen, long stamp) {
        synchronized (LOCK) {
            if (gen != sGen) return; // the session ended while the read ran; its state is not ours
            sInFlight = false;
            if (!moved(stamp, sLastStamp)) return;
        }
        if (!send(app, uid)) return;
        synchronized (LOCK) {
            if (gen == sGen) sLastStamp = stamp;
        }
    }

    /** No live session: forget the session's stamp and latch. Called on the watcher thread. */
    static void end(Context app) {
        synchronized (LOCK) {
            endLocked();
        }
    }

    private static void endLocked() {
        sGen++;
        sUid = -1;
        sLastPollMs = -1;
        sLastStamp = -1;
        sInFlight = false;
    }

    /** The explicit broadcast into session user uid (SimCaseReceiver's sending form). False when it was not sent. */
    static boolean send(Context app, int uid) {
        try {
            app.sendBroadcastAsUser(new Intent(app, DiscardNowReceiver.class)
                    .addFlags(Intent.FLAG_INCLUDE_STOPPED_PACKAGES),
                    android.os.UserHandle.of(uid));
            return true;
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "discard now: not sent to user " + uid);
            return false;
        }
    }
}
