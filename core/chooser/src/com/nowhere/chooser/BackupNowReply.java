package com.nowhere.chooser;

/**
 * What the back-online notification's "Back up now" does with the daemon's BACKUP reply (NWP-20261029-12). Pure Java,
 * no android.*, so core/chooser/test-backup-now-reply-java.sh compiles it directly. The reply is read as ReplyCopy
 * reads it: first line only, trimmed.
 *
 * <p>A save already running is not a refusal (NWP-20261201-09; docs/product-decisions.md, 2026-11-07): BUSY seal-in-flight
 * and BUSY seal-run:<kind> mean the tap joins that save, so the "Backing up" notice stays and BackNowCycle clears it when
 * a save from after the reconnect lands.
 *
 * <p>BUSY session-lock-queued (NWP-20261230-25): the daemon queued one Back up now behind the session lock, and it starts
 * by itself once the lock is free. The notice stays Backing up as for a joined tap, and BackNowCycle clears it when that
 * save lands. It is NOT a join: joins() stays false, so Profile › Data's doBackup shows ReplyCopy.backupBusy's words
 * first. SEAL-STATUS can still hold the last save's DONE before the queued save starts, and an older save can still be
 * running, so doBackup follows a queued reply through queuedStep (NWP-20270102-22). It takes only a SEALING frame,
 * never a DONE, as this save's, and only of a save the daemon waiter counts too. The reply's second line carries the
 * waiter's own second and its base (queuedAfter, queuedBase; RF-006, RF-009), and newSave is the waiter's own rule
 * (queuedSaveStep in core/agent/backup_join.go): a save dispatched since the waiter was armed, at or after its second.
 * A manual save that fails still ends on DONE, so the verdict of a followed save is checked against the landed stamp
 * (startedVerdict), and a save that ended unlanded before any frame of it was followed is found through SEAL-DELTA
 * (endedUnlanded).
 */
final class BackupNowReply {
    private BackupNowReply() {}

    /** The save started, the tap joined the one running, or a save is queued: leave the Backing up state; the user-0
     *  watcher clears it. */
    static final int SAVING = 0;
    /** Nothing to save (NONE) or the data is local only (LOCAL): the prompt has no job left, clear it. */
    static final int CLEAR = 1;
    /** Refused for a reason other than a running save, an error, or no reply: put the prompt back with what happened. */
    static final int PROMPT = 2;

    private static String first(String reply) {
        return reply == null ? "" : reply.split("\n", 2)[0].trim();
    }

    /** True when a save is already running, so this tap joins it instead of starting one. */
    static boolean joins(String reply) {
        String f = first(reply);
        return f.equals("BUSY seal-in-flight") || f.startsWith("BUSY seal-run:");
    }

    /** True when the daemon queued a save behind the session lock (NWP-20261230-25). */
    static boolean queued(String reply) {
        return first(reply).equals("BUSY session-lock-queued");
    }

    /**
     * NWP-20270102-22 (RF-006, RF-009): BUSY session-lock-queued's second line, exactly "after &lt;sec&gt; base
     * &lt;stamp&gt;" after a trim: the daemon waiter's own second and lastSealStartedAt as the waiter read it when it was
     * armed. A tap that finds a waiter armed gets that waiter's two values, not its own. null when the reply is not
     * queued or the line is not exactly that; after must be above 0, base may be 0 (no save this daemon lifetime).
     */
    private static long[] queuedLine(String reply) {
        if (!queued(reply)) return null;
        String[] l = reply.trim().split("\n", 3);
        if (l.length < 2) return null;
        String[] w = l[1].trim().split(" ", -1);
        if (w.length != 4 || !w[0].equals("after") || !w[2].equals("base")) return null;
        long a = digits(w[1]), b = digits(w[3]);
        return a > 0 && b >= 0 ? new long[] {a, b} : null;
    }

    /** 1 to 18 ASCII digits as a number, else -1. */
    private static long digits(String d) {
        if (d.isEmpty() || d.length() > 18 || !d.chars().allMatch(c -> c >= '0' && c <= '9')) return -1;
        return Long.parseLong(d);
    }

    /** RF-006: the daemon waiter's own second from the queued reply's second line, -1 when there is none. */
    static long queuedAfter(String reply) {
        long[] q = queuedLine(reply);
        return q == null ? -1 : q[0];
    }

    /** RF-009: the daemon waiter's base from the queued reply's second line, -1 when there is none. */
    static long queuedBase(String reply) {
        long[] q = queuedLine(reply);
        return q == null ? -1 : q[1];
    }

    /**
     * RF-008, RF-009: the daemon waiter's own rule for "a newer save" (queuedSaveStep: lastStart &gt; base &amp;&amp;
     * lastStart &gt;= after), so the chooser follows exactly the saves for which the waiter drops. lastStart is
     * SEAL-DELTA's lastStart (lastSealStartedAt), after and base the reply's (queuedAfter, queuedBase). A save
     * dispatched in the base's own second is not counted by either side: the waiter waits for it to end and then
     * starts the queued save, which this follows. An unknown after or base proves nothing: false.
     */
    static boolean newSave(long lastStart, long after, long base) {
        return after > 0 && base >= 0 && lastStart > base && lastStart >= after;
    }

    /** RF-006: the after queuedStep and endedUnlanded take: queuedAfter, else replySec (the second read after the
     *  reply), which is at or after the waiter's own second when this tap armed the waiter. Without the reply's line
     *  queuedBase is -1 too, so newSave is false and only a landing ends the wait. */
    static long queuedBound(String reply, long replySec) {
        long a = queuedAfter(reply);
        return a > 0 ? a : replySec;
    }

    /** RF-006: true when the stamp read at the reply already holds a save the waiter counts: after is queuedAfter's
     *  second (a later tap can find the waiter armed after such a save landed, before the waiter's next tick drops it).
     *  An unread stamp or an unknown second proves nothing: false. */
    static boolean landedBeforeReply(long landedAtReply, long after) {
        return after > 0 && landedAtReply != -1 && landedAtReply >= after;
    }

    /** queuedStep: no sign yet that a save the daemon waiter counts started or landed; keep waiting. */
    static final int Q_WAIT = 0;
    /** queuedStep: a manual save the daemon waiter counts (newSave) is running; follow it as a started save, verdict
     *  included. */
    static final int Q_STARTED = 1;
    /** queuedStep: a save announced at or after the waiter's second landed since the reply, and no SEALING frame of it
     *  was seen; the save is done. */
    static final int Q_LANDED = 2;
    /** queuedStep: a save of another kind (periodic, sign-out, promote) the daemon waiter counts (newSave) runs. The
     *  daemon drops the queued save for it (queuedSaveStep's queuedDropNewerSave), so the tap follows it as a joined
     *  tap: SEAL-STATUS's verdict comes only from manual and sign-out saves, and is not read. */
    static final int Q_JOINED = 3;

    /**
     * NWP-20270102-22: where a queued Back up now is. status is one SEAL-STATUS line; run and lastStart are SEAL-DELTA's
     * run kind and lastStart (-1 when unread); landed is GET-SEAL-LANDED's announce stamp of the last save that landed,
     * and landedAtReply that stamp as read right after the reply (each -1 when unreadable, BackNowCycle.landedStamp's
     * failure value); after and base are the reply's (queuedBound, queuedBase).
     *
     * <p>A SEALING frame counts only with a live run and a lastStart that newSave takes: the daemon waiter drops for
     * exactly that save (RF-008, RF-009), so the tap follows the save the waiter gave way to, and no other. A SEALING
     * frame of an earlier save, and a DONE or FAILED seen before any SEALING, are Q_WAIT. A landing counts as the
     * waiter's queuedDropLanded does (landed &gt;= after), only when both stamps are readable and the stamp rose strictly
     * since the reply: an older save that lands after the reply raises the stamp too (RF-002).
     */
    static int queuedStep(String status, String run, long lastStart, long landed, long landedAtReply, long after,
            long base) {
        if (after <= 0) return Q_WAIT;
        if (status != null && status.startsWith("SEALING ") && run != null && !run.isEmpty()
                && newSave(lastStart, after, base)) {
            return "manual".equals(run) ? Q_STARTED : Q_JOINED;
        }
        if (landed != -1 && landedAtReply != -1 && landed > landedAtReply && landed >= after) return Q_LANDED;
        return Q_WAIT;
    }

    /** waitQueued: a save the daemon waiter counts ended and did not land, and no frame of it was followed;
     *  doBackup shows failedVerdict's words. */
    static final int Q_FAILED = 4;

    /**
     * NWP-20270102-22 (RF-004, RF-009): true when a save the daemon waiter counts (newSave) ended and did not land. run
     * is SEAL-DELTA's live run kind ("" or null when none runs), lastStart its lastStart (-1 when unread), landed
     * GET-SEAL-LANDED's stamp (-1 when unread), after and base the reply's. A save that lands moves the landed stamp to
     * its own announce second (noteSealLanded), so a stamp below lastStart says the last save did not land. The daemon
     * clears a periodic run a moment before it moves the stamp, so waitQueued takes this as the end only when a second
     * read, a second later, says it again for the same lastStart. The base is the waiter's, never one the chooser reads:
     * the waiter drops for this save, so a base of the chooser's own would leave the tap waiting for a save that never
     * comes (RF-009).
     */
    static boolean endedUnlanded(String run, long lastStart, long landed, long after, long base) {
        if (run != null && !run.isEmpty()) return false;
        return newSave(lastStart, after, base) && landed != -1 && landed < lastStart;
    }

    /**
     * NWP-20270102-22: SEAL-DELTA's verdict (recordSeal's words: ok, fail, nocredit, refused) as the SEAL-STATUS line
     * whose words doBackup already shows for a failed save. Called only once the save is known not to have landed, so
     * every verdict, a stale "ok" included, is a failure; only nocredit and refused name a cause.
     */
    static String failedVerdict(String verdict) {
        if ("nocredit".equals(verdict)) return "FAILED NOCREDIT";
        if ("refused".equals(verdict)) return "FAILED REFUSED";
        return "FAILED";
    }

    /**
     * NWP-20270102-22 (RF-003): the verdict doBackup shows for a queued save it followed from its first frame. done is
     * the SEAL-STATUS line that ended the poll (null at the deadline). A manual save that fails never sets SEAL-STATUS's
     * FAILED, so it ends on DONE; only the landed stamp says whether this save landed. landed is GET-SEAL-LANDED's stamp
     * read after done (-1 when unread), runStart the followed save's SEAL-DELTA lastStart at its first frame (the stamp
     * noteSealLanded records when a manual save lands), verdict and lastStart SEAL-DELTA's read after done. The stamp at or above runStart: the save landed, done stands. Below it: the save failed, and
     * failedVerdict names the cause when the last save dispatched is this one or later. An unread stamp proves nothing:
     * null, the no-verdict line.
     */
    static String startedVerdict(String done, long landed, long runStart, String verdict, long lastStart) {
        if (done == null || landed == -1 || runStart == -1) return null;
        if (landed >= runStart) return done;
        return failedVerdict(lastStart != -1 && lastStart >= runStart ? verdict : "");
    }

    static int action(String reply) {
        String f = first(reply);
        if (f.equals("OK") || joins(reply) || queued(reply)) return SAVING;
        if (f.equals("NONE") || f.equals("LOCAL")) return CLEAR;
        return PROMPT;
    }

    /** The prompt's body for a PROMPT reply; null for SAVING (a joined or queued reply included) and CLEAR. */
    static String body(String reply) {
        int a = action(reply);
        if (a != PROMPT) return null;
        if (first(reply).startsWith("BUSY")) return ReplyCopy.backupBusy(reply);
        return "Couldn't reach the save service, so nothing was saved. Try again in a moment.";
    }
}
