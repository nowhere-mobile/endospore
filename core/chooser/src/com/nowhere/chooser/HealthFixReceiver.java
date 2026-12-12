package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/**
 * NWP-20261201-10: a health notice's button. Runs IN THE ROAMED USER (the notice is in that user's shade, so its
 * PendingIntent fires there) and sends one daemon request. For SaveHealthNotice.ACTION_BACKUP (NWP-20261227-10, the
 * save-failing notice's "Back up now") it sends BACKUP, the same bytes Profile's Back up now sends. For any other
 * intent (the play-push-frozen notice's Fix) it sends HEALTH-FIX, which restarts Play services. It never signs a
 * profile out. Only the reply's first word is logged. The socket's connect cap (8 s) plus the read cap stay under the
 * 60 s background-broadcast limit (#77). Not exported; only our own PendingIntents reach it.
 */
public class HealthFixReceiver extends BroadcastReceiver {
    private static final int READ_CAP_MS = 20000;
    /** BACKUP is in the daemon's TryLock set: a bare BUSY means nothing was started, so it is asked again,
     *  BUSY_ATTEMPTS asks BUSY_GAP_MS apart (a BUSY answers at once, so this stays far inside the 60 s
     *  background-broadcast limit). A "BUSY save-in-flight" is an answer: a save is running.
     *  NWP-20261227-10, rule vi of test-daemon-verb-readers.sh. */
    private static final int BUSY_ATTEMPTS = 3;
    private static final long BUSY_GAP_MS = 2000;

    @Override
    public void onReceive(Context ctx, Intent intent) {
        final PendingResult pr = goAsync();
        final boolean backup = intent != null && SaveHealthNotice.ACTION_BACKUP.equals(intent.getAction());
        Thread worker = new Thread(() -> {
            try {
                if (backup) {
                    String reply = backupUntilNotBusy();
                    android.util.Log.i("NowhereChooser", "health backup -> " + reply.split("\\s+", 2)[0]);
                } else {
                    String reply = DaemonSocket.roundTrip("HEALTH-FIX\nplay-push-frozen\n", READ_CAP_MS);
                    android.util.Log.i("NowhereChooser", "health fix -> " + reply.split("\\s+", 2)[0]);
                }
            } catch (Throwable t) {
                android.util.Log.w("NowhereChooser", "health fix", t);
            } finally {
                pr.finish();
            }
        }, "nowhere-health-fix");
        worker.setDaemon(true);
        worker.start();
    }

    /** BACKUP, asked again while the reply is exactly "BUSY", with no wait after the last ask. Returns the last
     *  reply. */
    private static String backupUntilNotBusy() {
        String reply = null;
        for (int i = 0; i < BUSY_ATTEMPTS; i++) {
            if (i > 0) {
                try {
                    Thread.sleep(BUSY_GAP_MS);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                    return reply;
                }
            }
            reply = DaemonSocket.roundTrip("BACKUP\n", READ_CAP_MS);
            if (!"BUSY".equals(reply)) return reply;
        }
        return reply;
    }
}
