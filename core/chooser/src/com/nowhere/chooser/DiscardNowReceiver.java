package com.nowhere.chooser;

import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

import java.io.File;
import java.util.List;

/**
 * NWP-20261220-04: the session half of the losing device's immediate discard notification (2026-11-17 answer 2,
 * docs/multi-device-convergence.md §9.5). {@link DiscardNowRelay}, in user 0, sends this receiver an explicit
 * broadcast when a seal has landed; the broadcast carries no data.
 *
 * In the session user, on its own thread (goAsync), it asks GET-DISCARD-NOW with the cursor it stored, keeps only the
 * entries it has not told yet ({@link DiscardNoticeCopy.Progress}), posts ONE notification for them on its own channel
 * and then stores the new cursor and the told keys in getNoBackupFilesDir(). A repeat broadcast or a process restart
 * never tells an entry twice, and two discards in one minute are both told. A tap opens the Profile app, nothing new.
 *
 * A failed post stores nothing, so the next read tells the same entries. The post and the file write are not one
 * transaction: a process death between them can show the notification once more, under the same id, without a new
 * alert (setOnlyAlertOnce). Each read's notification has its own tag ({@link #tag}). The sealed sign-in notice
 * ({@link DiscardNoticeActivity}) does not read this progress.
 *
 * Not exported: only the chooser sends it, from its own process in user 0 (the SimCaseReceiver pattern). Behind the
 * agent's NOWHERE_CONVERGE: with the flag off the daemon answers NONE and nothing shows. Log lines hold counts and
 * fixed words only, never an app, a package, a label or the profile.
 */
public final class DiscardNowReceiver extends BroadcastReceiver {

    /** The notice's id and its PendingIntent's request code: above FreeFullNotice.NOTIF_ID (0x0D3A). */
    static final int NOTIF_ID = 0x0D3B;
    static final String CHANNEL = "nowhere_discard_now";
    static final String STATE_FILE = "discard-now-progress";
    /** The read cap: under the 60 s a background broadcast's goAsync may hold. */
    static final int READ_CAP_MS = 45000;

    /** One read at a time: two broadcasts in a row must not both tell the same entries. */
    private static final Object LOCK = new Object();

    @Override public void onReceive(Context ctx, Intent intent) {
        final PendingResult pr = goAsync();
        final Context c = ctx.getApplicationContext() != null ? ctx.getApplicationContext() : ctx;
        Thread t = new Thread(() -> {
            try {
                synchronized (LOCK) {
                    readAndPost(c);
                }
            } catch (Throwable th) {
                android.util.Log.w("NowhereChooser", "discard now: read failed");
            } finally {
                pr.finish();
            }
        }, "nowhere-discard-now-read");
        t.setDaemon(true);
        t.start();
    }

    /** One GET-DISCARD-NOW read: at most one notification, then the progress stored. */
    static void readAndPost(Context c) {
        File f = new File(c.getNoBackupFilesDir(), STATE_FILE);
        String token = userToken(c);
        DiscardNoticeCopy.Progress p = DiscardNoticeCopy.Progress.load(readText(f), token);
        List<String> reply = DaemonSocket.roundTripLinesRaw("GET-DISCARD-NOW\n" + p.cursor + "\n", READ_CAP_MS);
        List<DiscardNoticeCopy.Entry> es = DiscardNoticeCopy.parse(reply);
        if (es.isEmpty()) {
            android.util.Log.i("NowhereChooser", "discard now: no entries");
            return;
        }
        List<DiscardNoticeCopy.Entry> fresh = p.fresh(es);
        if (!fresh.isEmpty()) {
            if (!post(c, fresh)) return; // not told: keep the progress, so the next read tells them
            android.util.Log.i("NowhereChooser", "discard now: told n=" + fresh.size());
        }
        p.told(es);
        if (!writeText(f, p.serialize())) android.util.Log.w("NowhereChooser", "discard now: progress not stored");
    }

    /** The notification for entries es, in this session user's shade: the card's sentence per entry
     *  ({@link DiscardNoticeCopy#notificationText}), the first line collapsed and all of them expanded. False when it
     *  was not posted. */
    static boolean post(Context c, List<DiscardNoticeCopy.Entry> es) {
        try {
            android.app.NotificationManager nm = c.getSystemService(android.app.NotificationManager.class);
            if (nm == null) return false;
            android.app.NotificationChannel ch = new android.app.NotificationChannel(
                    CHANNEL, DiscardNoticeCopy.CHANNEL_NAME, android.app.NotificationManager.IMPORTANCE_DEFAULT);
            nm.createNotificationChannel(ch);
            // One label per distinct package unit; a record unit (#contact:<n>, #event:<n>) or #sys is no package and
            // gets none.
            java.util.Map<String, String> labels = new java.util.HashMap<>();
            for (String u : DiscardNoticeCopy.units(es)) {
                if (DiscardNoticeCopy.packageUnit(u)) labels.put(u, appLabel(c, u));
            }
            // The card's time format, in the session's zone (this receiver runs in the session user).
            final java.util.TimeZone zone = java.util.TimeZone.getDefault();
            String text = DiscardNoticeCopy.notificationText(es, labels, m -> DiscardNoticeCopy.when(m, zone));
            int nl = text.indexOf('\n');
            String first = nl < 0 ? text : text.substring(0, nl);
            Intent open = new Intent().setClassName(c, "com.nowhere.chooser.ProfileActivity")
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
            android.app.Notification n = new android.app.Notification.Builder(c, CHANNEL)
                    .setSmallIcon(R.drawable.ic_backup_warn)
                    .setContentTitle(DiscardNoticeCopy.TITLE)
                    .setContentText(first)
                    .setStyle(new android.app.Notification.BigTextStyle().bigText(text))
                    .setContentIntent(PendingIntent.getActivity(c, NOTIF_ID, open,
                            PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE))
                    .setOnlyAlertOnce(true)
                    .setAutoCancel(true)
                    .build();
            nm.notify(tag(es), NOTIF_ID, n);
            return true;
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "discard now: not posted");
            return false;
        }
    }

    /** The notification's tag for entries es: one notification per read, so a later read never replaces an earlier
     *  one the user has not seen, and a re-post of the same entries replaces itself. No unit in it: a hash only. */
    static String tag(List<DiscardNoticeCopy.Entry> es) {
        StringBuilder k = new StringBuilder();
        for (DiscardNoticeCopy.Entry e : es) k.append(e.key()).append('\n');
        return CHANNEL + ":" + DiscardNoticeCopy.newest(es) + ":" + Integer.toHexString(k.toString().hashCode());
    }

    /** The installed app's label in this user, or null (the words then say "An app"). */
    static String appLabel(Context c, String unit) {
        try {
            android.content.pm.PackageManager pm = c.getPackageManager();
            CharSequence l = pm.getApplicationLabel(pm.getApplicationInfo(unit, 0));
            return l == null ? null : l.toString();
        } catch (Throwable t) {
            return null;
        }
    }

    /** This Android user's serial and creation time: the progress file is this session's only. "" when unread. */
    static String userToken(Context c) {
        try {
            android.os.UserManager um = c.getSystemService(android.os.UserManager.class);
            android.os.UserHandle me = android.os.Process.myUserHandle();
            long serial = um.getSerialNumberForUser(me);
            if (serial < 0) return "";
            long created = 0;
            try { created = um.getUserCreationTime(me); } catch (Throwable ignore) {}
            return serial + "-" + created;
        } catch (Throwable t) {
            return "";
        }
    }

    static String readText(File f) {
        if (!f.isFile()) return null;
        try {
            return new String(java.nio.file.Files.readAllBytes(f.toPath()), java.nio.charset.StandardCharsets.UTF_8);
        } catch (Throwable t) {
            return null;
        }
    }

    /** Write text to f through a temp file and a rename, so a reader never sees half of it. */
    static boolean writeText(File f, String text) {
        File tmp = new File(f.getPath() + ".tmp");
        try {
            java.nio.file.Files.write(tmp.toPath(), text.getBytes(java.nio.charset.StandardCharsets.UTF_8));
            java.nio.file.Files.move(tmp.toPath(), f.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                    java.nio.file.StandardCopyOption.ATOMIC_MOVE);
            return true;
        } catch (Throwable t) {
            tmp.delete();
            return false;
        }
    }
}
