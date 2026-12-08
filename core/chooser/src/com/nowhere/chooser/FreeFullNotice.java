package com.nowhere.chooser;

import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;

/** NWP-20261218-10: "the free 1 GB is full" (Chester 2026-11-25: a notice at the refusal, and a line on Profile's Data
 *  tab, with "Start a plan" and "What's using space"). The agent's FREE-FULL verb (core/agent/free_full.go) answers
 *  FULL, OK or UNKNOWN for the live session, and nothing else: the gateway's counts stay internal (Q008,
 *  docs/product-decisions.md 2026-10-22 #22). The words below are drafts Chester checks on the release candidate
 *  (decision 2026-11-20).
 *
 *  The gate's session watcher (ChooserActivity.startSyncStatusWatcher) calls tick() on every tick of a live session
 *  and end() when the session is gone. tick() asks FREE-FULL at most once every POLL_MS, off the watcher thread, never
 *  two at once, and only while the screen is on. The notice is posted once, on a change to FULL; repeated FULL replies
 *  post nothing; UNKNOWN changes nothing; OK cancels it and re-arms the latch. A tap opens Profile's Data tab. */
final class FreeFullNotice {
    private FreeFullNotice() {}

    // ---- New words (drafts: Chester checks them on the release candidate).
    static final String TITLE = "Free storage is full";
    static final String TEXT = "Your free 1 GB is full. Start a plan or check what's using space.";
    /** The Data tab's line, above "Start a plan" and "What's using space". */
    static final String DATA_LINE = "Your free 1 GB is full.";
    /** The plan button's label while the line shows (the same action as "Start or extend a plan"). */
    static final String START_PLAN = "Start a plan";

    static final String FULL = "FULL", OK = "OK", UNKNOWN = "UNKNOWN";
    /** The notice's id and its PendingIntent's request code: above the ids ChooserActivity, PrivateDnsWatch and
     *  MediaFixReceiver hold. */
    static final int NOTIF_ID = 0x0D3A;
    static final String CHANNEL = "nowhere_free_full";
    /** The LandingLine.EXTRA_OPEN value that asks Profile for its Data tab. */
    static final String OPEN_DATA = "free-full-data";
    /** The least time between two background reads: 10 minutes. */
    static final long POLL_MS = 10L * 60 * 1000;
    static final int READ_CAP_MS = 5000;

    /** The reply's state: only an exact FULL or OK line; anything else (no reply, ERR, NONE, a number) is UNKNOWN. */
    static String parse(String reply) {
        if (reply == null) return UNKNOWN;
        String r = reply.endsWith("\n") ? reply.substring(0, reply.length() - 1) : reply;
        if (FULL.equals(r)) return FULL;
        if (OK.equals(r)) return OK;
        return UNKNOWN;
    }

    /** The Data tab's line for a FREE-FULL reply: DATA_LINE on FULL, null (no line) on OK and UNKNOWN. */
    static String dataLine(String reply) {
        return FULL.equals(parse(reply)) ? DATA_LINE : null;
    }

    /** Whether a background read is due: the first one at once, then not before POLL_MS after the last. */
    static boolean due(long nowMs, long lastMs) {
        return lastMs < 0 || nowMs - lastMs >= POLL_MS;
    }

    enum Act { NONE, POST, CANCEL }

    /** The post-once latch of one session. Not thread-safe: the host holds its lock. */
    static final class Latch {
        boolean posted;

        Act on(String state) {
            if (FULL.equals(state)) {
                if (posted) return Act.NONE;
                posted = true;
                return Act.POST;
            }
            if (OK.equals(state)) {
                if (!posted) return Act.NONE;
                posted = false;
                return Act.CANCEL;
            }
            return Act.NONE; // UNKNOWN: a failed read is not news
        }
    }

    // ---- The host's state, under LOCK.
    private static final Object LOCK = new Object();
    private static int sUid = -1;
    private static long sLastPollMs = -1;
    private static boolean sInFlight;
    private static Latch sLatch = new Latch();

    /** One tick of live session uid: start a read when one is due. Called on the watcher thread. */
    static void tick(Context app, int uid) {
        synchronized (LOCK) {
            if (uid != sUid) {
                endLocked(app);
                sUid = uid;
            }
            long now = android.os.SystemClock.elapsedRealtime();
            if (sInFlight || !due(now, sLastPollMs) || !screenOn(app)) return;
            sInFlight = true;
            sLastPollMs = now;
        }
        new Thread(() -> {
            String reply = null;
            try {
                reply = DaemonSocket.roundTrip("FREE-FULL\n", READ_CAP_MS);
            } catch (Throwable ignore) {
            }
            apply(app, uid, parse(reply));
        }, "nowhere-free-full").start();
    }

    /** A read's answer for session uid; dropped when the session changed while it ran. */
    static void apply(Context app, int uid, String state) {
        Act act;
        synchronized (LOCK) {
            sInFlight = false;
            if (uid != sUid) return;
            act = sLatch.on(state);
        }
        if (act == Act.POST) post(app, uid);
        else if (act == Act.CANCEL) cancel(app, uid);
    }

    /** No live session: cancel the notice and forget the session. Called on the watcher thread. */
    static void end(Context app) {
        synchronized (LOCK) {
            endLocked(app);
        }
    }

    private static void endLocked(Context app) {
        if (sUid >= 0 && sLatch.posted) cancel(app, sUid);
        sUid = -1;
        sLastPollMs = -1;
        sLatch = new Latch();
    }

    /** Screen state from PowerManager; unknown counts as off, so no read wakes anything. */
    private static boolean screenOn(Context app) {
        try {
            android.os.PowerManager pm = app.getSystemService(android.os.PowerManager.class);
            return pm != null && pm.isInteractive();
        } catch (Throwable t) {
            return false;
        }
    }

    /** What Profile does with an EXTRA_OPEN: NONE (not ours), WAIT (the probe has not answered: keep the extra),
     *  DROP (the session has no Data tab: remove the extra), OPEN (remove it and show the Data tab). */
    enum Tap { NONE, WAIT, DROP, OPEN }

    static Tap tap(String open, boolean probed, boolean dataAllowed) {
        if (!OPEN_DATA.equals(open)) return Tap.NONE;
        if (!probed) return Tap.WAIT;
        return dataAllowed ? Tap.OPEN : Tap.DROP;
    }

    /** Profile in uc's package, asked for its Data tab. */
    static Intent intent(Context uc) {
        return new Intent().setClassName(uc, "com.nowhere.chooser.ProfileActivity")
                .putExtra(LandingLine.EXTRA_OPEN, OPEN_DATA)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
    }

    /** The notice in roamed user uid's shade; its PendingIntent is made on that user's context (UpdateNoticeTap). */
    static void post(Context app, int uid) {
        try {
            Context uc = app.createContextAsUser(android.os.UserHandle.of(uid), 0);
            android.app.NotificationManager nm = uc.getSystemService(android.app.NotificationManager.class);
            if (nm == null) return;
            android.app.NotificationChannel ch = new android.app.NotificationChannel(
                    CHANNEL, "Storage", android.app.NotificationManager.IMPORTANCE_DEFAULT);
            ch.setDescription("Tells you when your free storage is full");
            nm.createNotificationChannel(ch);
            android.app.Notification n = new android.app.Notification.Builder(uc, CHANNEL)
                    .setSmallIcon(R.drawable.ic_backup_warn)
                    .setContentTitle(TITLE)
                    .setContentText(TEXT)
                    .setStyle(new android.app.Notification.BigTextStyle().bigText(TEXT))
                    .setContentIntent(PendingIntent.getActivity(uc, NOTIF_ID, intent(uc),
                            PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE))
                    .setAutoCancel(true)
                    .build();
            nm.notify(NOTIF_ID, n);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "FreeFullNotice.post", t);
        }
    }

    static void cancel(Context app, int uid) {
        try {
            Context uc = app.createContextAsUser(android.os.UserHandle.of(uid), 0);
            android.app.NotificationManager nm = uc.getSystemService(android.app.NotificationManager.class);
            if (nm != null) nm.cancel(NOTIF_ID);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "FreeFullNotice.cancel", t);
        }
    }
}
