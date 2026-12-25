package com.nowhere.chooser;

/**
 * NWP-20270104-09: evidence for the backlog row "An app that is updated or killed in the middle of a session is not
 * woken again: the boot wake runs only at sign-in, ..." (§B). The sign-in wake (core/agent/boot_wake.go, decision of
 * record docs/product-decisions.md 2026-10-24) sends the boot broadcasts once, after the restore. An app that is
 * updated later in the session is restarted by nobody. This class counts the session's package updates, so the next
 * issue report shows whether an update can be the cause. The wake itself is sent by AppInstallReceiver.wakeReplaced
 * (NWP-20270106-03): {@link #wakeWanted} decides whether to send it, {@link #wakeClass} names the reply in the log.
 *
 * AppInstallReceiver.noteReplaced calls {@link #note} once for each ACTION_PACKAGE_REPLACED in a session user.
 * The counts: {@code store} (installed by another package: an app store or a sideload), {@code store_boot} (of those,
 * the ones that declare a BOOT_COMPLETED or LOCKED_BOOT_COMPLETED receiver), {@code ours} (installed by this chooser:
 * a materialise or an Auto or On-demand install) and {@code unread} (the installer read or the receiver query threw).
 * Each count stops at {@link #CAP}. {@code last_store_boot_s} is the age of the last store_boot update.
 *
 * Pure: java.lang only, time is a parameter (elapsedRealtime), and every state access holds the class monitor, so
 * core/chooser/test-app-code-line-java.sh compiles it with its cases alone. The state is in RAM only: a restarted
 * chooser starts at zero, and the report's chooser_up_s shows the restart. Numbers and fixed words only, never a
 * package name.
 */
final class ReplacedPkgs {
    private ReplacedPkgs() {}

    static final int CAP = 9999;

    /** NWP-20270106-03: how long wakeReplaced waits for the BOOTWAKE-UPDATED reply. The daemon answers at once. */
    static final int WAKE_READ_MS = 5000;

    /** No time recorded. Not 0: elapsedRealtime can be 0 in the cases. */
    private static final long UNSET = Long.MIN_VALUE;

    private static int store;
    private static int storeBoot;
    private static int ours;
    private static int unread;
    private static long lastStoreBoot = UNSET;

    private static int inc(int n) {
        return n < CAP ? n + 1 : CAP;
    }

    /** One replaced session package. An unread one counts as unread only: its other two facts are not known. */
    static synchronized void note(boolean byUs, boolean bootReceiver, boolean failedRead, long now) {
        if (failedRead) {
            unread = inc(unread);
        } else if (byUs) {
            ours = inc(ours);
        } else {
            store = inc(store);
            if (bootReceiver) {
                storeBoot = inc(storeBoot);
                lastStoreBoot = now;
            }
        }
    }

    /** NWP-20270106-03: true only for a package another installer replaced that declares a boot receiver, when both
     *  facts were read. */
    static boolean wakeWanted(boolean byUs, boolean bootReceiver, boolean failedRead) {
        return !failedRead && !byUs && bootReceiver;
    }

    /** NWP-20270106-03: the log's word for a BOOTWAKE-UPDATED reply (core/agent/boot_wake.go). One of six fixed words,
     *  by whole-reply equality, never any part of the reply. */
    static String wakeClass(String reply) {
        if (reply == null || reply.isEmpty()) return "none";
        if (reply.equals("OK")) return "OK";
        if (reply.equals("OK UNARMED")) return "UNARMED";
        if (reply.equals("OK BUSY")) return "BUSY";
        if (reply.equals("DENIED")) return "DENIED";
        return "ERR";
    }

    /** The issue report's pkg_replaced value. */
    static synchronized String reportValue(long now) {
        return "store=" + store + " store_boot=" + storeBoot + " ours=" + ours + " unread=" + unread
                + " last_store_boot_s=" + (lastStoreBoot == UNSET ? "none" : String.valueOf((now - lastStoreBoot) / 1000));
    }

    /** For the cases only. */
    static synchronized void reset() {
        store = 0;
        storeBoot = 0;
        ours = 0;
        unread = 0;
        lastStoreBoot = UNSET;
    }
}
