package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;

import java.io.File;

/**
 * NWP-20261220-04: the RECEIVER cases of core/vendor-common/bin/test-discard-notice-java.sh. The REAL
 * DiscardNowReceiver and DiscardNoticeCopy compile against the stubs beside this file and run. The stub daemon serves
 * GET-DISCARD-NOW from a session list as the agent does (the entries later than the cursor, then END, or NONE).
 * args[0] is a fresh directory, the session user's no-backup dir.
 */
public final class DiscardReceiverCases {
    private static int fails;

    private static void check(boolean ok, String what) {
        if (ok) System.out.println("ok RECEIVER " + what);
        else { fails++; System.out.println("FAIL RECEIVER " + what); }
    }

    private static String last() {
        return DaemonSocket.requests.get(DaemonSocket.requests.size() - 1);
    }

    /** The card's time for a minute, in this session's zone (the receiver's own format). */
    private static String when(long minute) {
        return DiscardNoticeCopy.when(minute, java.util.TimeZone.getDefault());
    }

    public static void main(String[] a) throws Exception {
        Context c = new Context();
        c.noBackup = new File(a[0]);
        c.pm.labels.put("org.example.chat", "Chat");

        DiscardNowReceiver.readAndPost(c);
        check("GET-DISCARD-NOW\n0\n".equals(last()) && c.nm.posted.isEmpty(), "no progress yet: cursor 0; NONE posts nothing");

        DaemonSocket.session.add("org.example.chat\tlynx\t\t29000000");
        DiscardNowReceiver.readAndPost(c);
        check(c.nm.posted.size() == 1, "one discard: one notification");
        android.app.Notification n = c.nm.posted.get(0);
        check(DiscardNoticeCopy.TITLE.equals(n.title) && DiscardNowReceiver.CHANNEL.equals(n.channel)
                && n.text.equals("Chat was changed on two devices at once. The copy from lynx was kept and the changes made on this"
                        + " device were discarded (" + when(29000000) + ")."),
                "its title, channel and words name the installed app's label, the winner and the minute (" + n.text + ")");
        check(n.onlyAlertOnce && n.intent != null && "com.nowhere.chooser.ProfileActivity".equals(n.intent.intent.className)
                && (n.intent.flags & android.app.PendingIntent.FLAG_IMMUTABLE) != 0, "a tap opens the Profile app; immutable; alerts once");
        check(DiscardNoticeCopy.CHANNEL_NAME.equals(c.nm.channels.get(0).name), "its own channel, named by the copy");

        DiscardNowReceiver.readAndPost(c);
        check("GET-DISCARD-NOW\n28999999\n".equals(last()), "the stored cursor goes with the next request");
        check(c.nm.posted.size() == 1, "a repeat read tells nothing again");

        // Two more units: one in the same minute, one later; one read, one notification.
        DaemonSocket.session.add("org.example.other\tlynx\t\t29000000");
        DaemonSocket.session.add("org.example.third\thusky\t\t29000002");
        DiscardNowReceiver.readAndPost(c);
        check(c.nm.posted.size() == 2, "two new discards in one read: ONE notification");
        check(c.nm.posted.get(1).text.equals("An app was changed on two devices at once. The copy from lynx was kept and the"
                        + " changes made on this device were discarded (" + when(29000000) + ")."),
                "its collapsed text is exactly the first new entry's line, with its own winner (" + c.nm.posted.get(1).text + ")");
        check(!c.nm.tags.get(0).equals(c.nm.tags.get(1)), "a later read's notification does not replace the earlier one");
        check(!c.nm.tags.get(1).contains("org.example"), "the tag names no app");

        // A restart: a new receiver process reads the file.
        DiscardNowReceiver.readAndPost(c);
        check("GET-DISCARD-NOW\n29000001\n".equals(last()) && c.nm.posted.size() == 2, "after a restart nothing is told again");
        String file = new String(java.nio.file.Files.readAllBytes(new File(a[0], DiscardNowReceiver.STATE_FILE).toPath()), "UTF-8");
        check(!file.contains("lynx") && !file.contains("husky") && !file.contains("Chat"), "the progress file holds no label");

        // A failed post keeps the progress: the next read tells the entry.
        DaemonSocket.session.add("org.example.fourth\t\t\t29000005");
        c.nm.fail = true;
        DiscardNowReceiver.readAndPost(c);
        c.nm.fail = false;
        check(c.nm.posted.size() == 2, "a refused post posts nothing");
        DiscardNowReceiver.readAndPost(c);
        check("GET-DISCARD-NOW\n29000001\n".equals(last()) && c.nm.posted.size() == 3
                && c.nm.posted.get(2).text.equals("An app was changed on two devices at once. The copy from your other device was"
                        + " kept and the changes made on this device were discarded (" + when(29000005) + ")."),
                "a refused post stored nothing: the next read tells it (no label: \"An app\")");

        // ERR and a cut reply change nothing.
        DaemonSocket.fixed = java.util.Arrays.asList("ERR");
        DiscardNowReceiver.readAndPost(c);
        DaemonSocket.fixed = java.util.Arrays.asList("org.example.fifth\tlynx\t\t29000009");
        DiscardNowReceiver.readAndPost(c);
        DaemonSocket.fixed = null;
        check(c.nm.posted.size() == 3, "ERR and a reply cut before END post nothing");

        // Another Android user (a new session) does not read this session's progress.
        c.um.serial = 13;
        DiscardNowReceiver.readAndPost(c);
        check("GET-DISCARD-NOW\n0\n".equals(last()), "a new user's first request starts from cursor 0");
        c.um.serial = 12;

        // onReceive: goAsync, its own thread, finish() always.
        int before = BroadcastReceiver.FINISHED.get();
        c.failDir = true; // readAndPost throws
        new DiscardNowReceiver().onReceive(c, new android.content.Intent());
        for (int i = 0; i < 200 && BroadcastReceiver.FINISHED.get() == before; i++) Thread.sleep(10);
        check(BroadcastReceiver.FINISHED.get() == before + 1, "a failed read still finishes the broadcast");

        System.out.println(fails == 0 ? "PASS DiscardReceiverCases" : "FAIL DiscardReceiverCases: " + fails);
        System.exit(Math.min(fails, 100));
    }
}
