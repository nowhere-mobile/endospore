// NWP-20261029-12: what the back-online notification does with each BACKUP reply. Run by run.sh, in com.nowhere.chooser.
public class BackupNowReplyCases {
    static int fails = 0;

    static void eq(String what, Object want, Object got) {
        if (want == null ? got != null : !want.equals(got)) {
            System.out.println("--- FAIL " + what + ": want [" + want + "] got [" + got + "]");
            fails++;
        } else {
            System.out.println("ok " + what);
        }
    }

    static void act(String reply, int want) {
        eq("action " + (reply == null ? "null" : "[" + reply.replace("\n", "\\n") + "]"), want, BackupNowReply.action(reply));
    }

    public static void main(String[] a) {
        act("OK", BackupNowReply.SAVING);
        act("OK\n", BackupNowReply.SAVING);
        act(" OK ", BackupNowReply.SAVING);
        act("NONE", BackupNowReply.CLEAR);
        act("LOCAL", BackupNowReply.CLEAR);

        // NWP-20261201-09: a save already running is joined, never refused.
        String[] joined = {"BUSY seal-in-flight", "BUSY seal-run:periodic", "BUSY seal-run:manual", "BUSY seal-run:logoff"};
        for (String j : joined) {
            act(j, BackupNowReply.SAVING);
            eq("joined body " + j, null, BackupNowReply.body(j));
            eq("joins " + j, true, BackupNowReply.joins(j));
        }
        // NWP-20261230-25: a save queued behind the session lock keeps the notice Backing up, and is not a join.
        act("BUSY session-lock-queued", BackupNowReply.SAVING);
        act("BUSY session-lock-queued\n", BackupNowReply.SAVING);
        eq("queued body", null, BackupNowReply.body("BUSY session-lock-queued"));
        eq("queued joins", false, BackupNowReply.joins("BUSY session-lock-queued"));
        act("BUSY session-lock-queuedx", BackupNowReply.PROMPT);
        act("BUSY session-lock", BackupNowReply.PROMPT);

        String[] refused = {"BUSY login", "BUSY user-op-waiting", "BUSY", "BUSY seal-runx", "BUSY seal-in-flightx", "ERR x", "", null};
        for (String r : refused) {
            act(r, BackupNowReply.PROMPT);
            eq("joins " + (r == null ? "null" : "[" + r + "]"), false, BackupNowReply.joins(r));
        }
        for (String r : new String[] {"OK", "NONE", "LOCAL"}) eq("joins " + r, false, BackupNowReply.joins(r));
        eq("joins reads the first line only", false, BackupNowReply.joins("BUSY login\nBUSY seal-in-flight"));

        String[] busy = {"BUSY login", "BUSY user-op-waiting", "BUSY something-new", "BUSY"};
        for (String b : busy) eq("body " + b, ReplyCopy.backupBusy(b), BackupNowReply.body(b));
        String none = "Couldn't reach the save service, so nothing was saved. Try again in a moment.";
        eq("body null", none, BackupNowReply.body(null));
        eq("body empty", none, BackupNowReply.body(""));
        eq("body ERR", none, BackupNowReply.body("ERR x"));
        eq("body OK", null, BackupNowReply.body("OK"));
        eq("body NONE", null, BackupNowReply.body("NONE"));
        eq("body LOCAL", null, BackupNowReply.body("LOCAL"));

        // NWP-20270102-22: queuedStep, where a queued Back up now is. The waiter's second is 1000 (R) and the landed
        // stamp read right after the reply was 900 (B). Only a SEALING frame of a save the waiter counts (lastStart above
        // BS, at or after R) says it started; a DONE or FAILED, and a save dispatched before R, are an older save's; a
        // landed stamp counts only when both stamps are readable, it rose strictly over B, and it is at or after R.
        // BS (RF-008, RF-009) is the waiter's base, lastStart when it was armed: a SEALING frame counts only for a
        // lastStart above it and at or after R (newSave, the waiter's own rule).
        final long R = 1000, B = 900, BS = 990;
        eq("N1 SEALING of a manual save from the reply on is STARTED", BackupNowReply.Q_STARTED,
                BackupNowReply.queuedStep("SEALING data 10 100", "manual", 1003, 900, B, R, BS));
        eq("N1 SEALING of a manual save announced in the reply's second is STARTED", BackupNowReply.Q_STARTED,
                BackupNowReply.queuedStep("SEALING sizes 1 3", "manual", 1000, -1, B, R, BS));
        eq("N1 SEALING of a periodic save from the reply on is JOINED", BackupNowReply.Q_JOINED,
                BackupNowReply.queuedStep("SEALING data 10 100", "periodic", 1002, 900, B, R, BS));
        eq("N1 SEALING of a sign-out save from the reply on is JOINED", BackupNowReply.Q_JOINED,
                BackupNowReply.queuedStep("SEALING data 10 100", "logoff", 1002, 900, B, R, BS));
        eq("N1 SEALING after a stale DONE is STARTED", BackupNowReply.Q_STARTED, followQueued(new String[][] {
            {"DONE", "", "-1", "900"}, {"SEALING data 0 10", "manual", "1002", "900"}}, B, R)[1]);
        eq("N2 DONE before any SEALING is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE", "", -1, 900, B, R, BS));
        eq("N2 DONE beside a run from the reply on is WAIT (a DONE never starts the follow)", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE", "manual", 1003, 900, B, R, BS));
        eq("N2 DONE PARTIAL before any SEALING is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE PARTIAL: sys=refused", "", -1, 900, B, R, BS));
        eq("N2 FAILED before any SEALING is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("FAILED REFUSED", "", -1, 900, B, R, BS));
        eq("N2 an unreadable status is WAIT", BackupNowReply.Q_WAIT, BackupNowReply.queuedStep(null, "", -1, 900, B, R, BS));
        eq("N2 SEALING without its space is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("SEALINGX", "manual", 1003, 900, B, R, BS));
        eq("N2 SEALING of a save that started before the reply is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("SEALING data 10 100", "periodic", 940, 900, B, R, BS));
        eq("N2 SEALING of a manual save that started before the reply is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("SEALING data 10 100", "manual", 999, 900, B, R, BS));
        eq("N2 SEALING with no lastStart (SEAL-DELTA unread) is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("SEALING data 10 100", "manual", -1, 900, B, R, BS));
        eq("N2 SEALING with no run kind (the run ended between the reads) is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("SEALING data 10 100", "", 1003, 900, B, R, BS));
        eq("N2 SEALING with a null run is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("SEALING data 10 100", null, 1003, 900, B, R, BS));
        eq("N3 a newer landed stamp from the reply on is LANDED", BackupNowReply.Q_LANDED,
                BackupNowReply.queuedStep("DONE", "", -1, 1004, B, R, BS));
        eq("N3 a newer landed stamp in the reply's second is LANDED", BackupNowReply.Q_LANDED,
                BackupNowReply.queuedStep(null, "", -1, 1000, B, R, BS));
        eq("N4 a stamp equal to the one at the reply is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE", "", -1, 1000, 1000, R, BS));
        eq("N4 a stamp equal to the one at the reply, after the reply, is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep(null, "", -1, 1004, 1004, R, BS));
        eq("N4 a stamp that rose but names a save from before the reply is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE", "", -1, 999, B, R, BS));
        eq("N4 no landed save since sign-in (0) is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE", "", -1, 0, 0, R, BS));
        eq("N4 an unreadable stamp is WAIT", BackupNowReply.Q_WAIT, BackupNowReply.queuedStep("DONE", "", -1, -1, B, R, BS));
        eq("N4 an unreadable stamp at the reply is WAIT, even with a readable newer one", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE", "", -1, 1004, -1, R, BS));
        eq("N4 an unknown reply second is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("SEALING data 10 100", "manual", 1003, 1004, B, 0, BS));
        eq("N4 the four steps differ", true, BackupNowReply.Q_WAIT == 0 && BackupNowReply.Q_STARTED == 1
                && BackupNowReply.Q_LANDED == 2 && BackupNowReply.Q_JOINED == 3);
        // N4: the stamp at the reply was unreadable; the first readable read, below the waiter's second, becomes the
        // base (waitQueued), and only a later rise over it lands.
        String[][] unreadBase = {
            {"DONE", "", "-1", "950"},    // the first readable stamp: the base, never a rise
            {"DONE", "", "-1", "950"},
            {"DONE", "", "-1", "1009"},
        };
        int[] at = followQueued(unreadBase, -1, R);
        eq("N4 an unreadable base then a readable stamp is WAIT, a later rise LANDED", 2, at[0]);
        eq("N4 ... as LANDED", BackupNowReply.Q_LANDED, at[1]);

        // N6: a periodic save started a minute before the tap and still runs; the queued save waits behind the session
        // lock. waitQueued must pass the periodic's frames and its DONE, and stop only at the queued save's own first
        // SEALING frame; the OK arm then reads that save's FAILED as the verdict, never the periodic's DONE.
        String[][] overlap = {
            {"SEALING data 1 10", "periodic", "940", "900"},
            {"SEALING data 9 10", "periodic", "940", "900"},
            {"DONE", "", "-1", "900"},
            {"DONE", "", "-1", "940"},   // the periodic landed after the reply: the stamp rose, its save is before it
            {"DONE", "", "-1", "940"},
            {"SEALING data 0 10", "manual", "1007", "940"},
            {"FAILED REFUSED", "", "-1", "940"},
        };
        at = followQueued(overlap, B, R);
        eq("N6 an older periodic save, its DONE, then the queued save: stops at the queued save's first frame", 5, at[0]);
        eq("N6 ... as STARTED", BackupNowReply.Q_STARTED, at[1]);
        eq("N6 ... and the verdict the OK arm reads next is the queued save's", "FAILED REFUSED", overlap[at[0] + 1][0]);
        String[][] failedOld = {
            {"SEALING data 1 10", "periodic", "940", "900"},
            {"FAILED NOCREDIT", "", "-1", "900"},
            {"SEALING data 0 10", "manual", "1001", "900"},
        };
        at = followQueued(failedOld, B, R);
        eq("N6 an older periodic save that failed is passed too", 2, at[0]);
        String[][] never = {
            {"SEALING data 1 10", "periodic", "940", "900"},
            {"DONE", "", "-1", "940"},
        };
        eq("N6 an older save alone never ends the wait", -1, followQueued(never, B, R)[0]);
        String[][] newer = {
            {"SEALING data 1 10", "periodic", "940", "900"},
            {"DONE", "", "-1", "940"},
            {"SEALING data 0 10", "periodic", "1030", "940"},
        };
        at = followQueued(newer, B, R);
        eq("N7 a periodic save announced after the reply ends the wait as JOINED", BackupNowReply.Q_JOINED, at[1]);
        eq("N7 ... at its own first frame", 2, at[0]);

        // N8 (RF-001): the chooser and the daemon read different seconds. An older manual save started at 1000.1; the
        // user tapped at 1000.99 (tap second 1000); the daemon queued at 1001.01 (its second 1001) and the reply came
        // back in second 1001. The older save's frames (runStart 1000) and its landing (stamp 1000) are not the tap's;
        // only the queued save, which the daemon starts in a later second, is.
        final long R8 = 1001;
        String[][] boundary = {
            {"SEALING data 3 10", "manual", "1000", "900"},
            {"SEALING data 9 10", "manual", "1000", "900"},
            {"DONE", "", "-1", "1000"},   // the older save landed: the stamp rose, but to a second before the reply
            {"DONE", "", "-1", "1000"},
            {"SEALING data 0 10", "manual", "1004", "1000"},
        };
        at = followQueued(boundary, B, R8);
        eq("N8 an older manual save announced in the tap's second is passed: stops at the queued save", 4, at[0]);
        eq("N8 ... as STARTED", BackupNowReply.Q_STARTED, at[1]);
        eq("N8 the older save's frame alone is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("SEALING data 3 10", "manual", 1000, 900, B, R8, BS));
        eq("N8 the older save's landing alone is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE", "", -1, 1000, B, R8, BS));
        // N9 (RF-003): a manual save that fails never sets SEAL-STATUS's FAILED. The daemon answers a bare DONE after a
        // manual ERR-NOCREDIT, records "nocredit" in SEAL-DELTA's verdict and leaves the landed stamp at 900
        // (TestQueuedManualSaveFailureReadsDone, core/agent). The followed save was announced at 1003.
        eq("N9 DONE after ERR-NOCREDIT, the stamp still 900, is FAILED NOCREDIT", "FAILED NOCREDIT",
                BackupNowReply.startedVerdict("DONE", 900, 1003, "nocredit", 1003));
        eq("N9 ... and doBackup shows the out-of-credit line for it", "The save failed: your storage plan is out of credit.",
                failedLine(BackupNowReply.startedVerdict("DONE", 900, 1003, "nocredit", 1003)));
        eq("N9 DONE after ERR-REFUSED is FAILED REFUSED", "FAILED REFUSED",
                BackupNowReply.startedVerdict("DONE", 900, 1003, "refused", 1003));
        eq("N9 DONE after a network failure is FAILED", "FAILED",
                BackupNowReply.startedVerdict("DONE", 900, 1003, "fail", 1003));
        eq("N9 DONE with a stale ok verdict and no landing is FAILED", "FAILED",
                BackupNowReply.startedVerdict("DONE", 900, 1003, "ok", 1003));
        eq("N9 a verdict from a save before this one names no cause", "FAILED",
                BackupNowReply.startedVerdict("DONE", 900, 1003, "nocredit", 940));
        eq("N9 a verdict from a later save that failed names its cause", "FAILED NOCREDIT",
                BackupNowReply.startedVerdict("DONE", 900, 1003, "nocredit", 1004));
        eq("N9 the daemon's announce a second after runStart still lands", "DONE",
                BackupNowReply.startedVerdict("DONE", 1004, 1003, "ok", 1004));
        eq("N9 DONE with the stamp at runStart is DONE", "DONE", BackupNowReply.startedVerdict("DONE", 1003, 1003, "ok", 1003));
        eq("N9 DONE PARTIAL that landed stands", "DONE PARTIAL: sys=refused",
                BackupNowReply.startedVerdict("DONE PARTIAL: sys=refused", 1003, 1003, "ok", 1003));
        eq("N9 an unread stamp proves nothing", null, BackupNowReply.startedVerdict("DONE", -1, 1003, "ok", 1003));
        eq("N9 the deadline stays the no-verdict line", null, BackupNowReply.startedVerdict(null, 1003, 1003, "ok", 1003));

        // N10 (RF-004): the queued save started and failed between two reads. The reply came back in second 1000 and the
        // stamp was 900. Tick 3 read SEALING, then the save failed before the SEAL-DELTA read: no run, lastStart 1003,
        // verdict nocredit. Every later read is DONE with the same SEAL-DELTA. waitQueued confirms it on the next read.
        eq("N10 a save from the reply on that ended unlanded", true, BackupNowReply.endedUnlanded("", 1003, 900, R, BS));
        eq("N10 ... not while a run is live", false, BackupNowReply.endedUnlanded("manual", 1003, 900, R, BS));
        eq("N10 ... not for a save before the waiter's second", false, BackupNowReply.endedUnlanded("", 999, 900, R, BS));
        eq("N10 ... not for the save the waiter's base names", false, BackupNowReply.endedUnlanded("", 1003, 900, R, 1003));
        eq("N10 ... not when it landed", false, BackupNowReply.endedUnlanded("", 1003, 1003, R, BS));
        eq("N10 ... not with an unread stamp", false, BackupNowReply.endedUnlanded("", 1003, -1, R, BS));
        eq("N10 ... not with an unread lastStart", false, BackupNowReply.endedUnlanded(null, -1, 900, R, BS));
        eq("N10 ... not with an unknown reply second", false, BackupNowReply.endedUnlanded("", 1003, 900, 0, BS));
        eq("N10 ... not with an unknown base", false, BackupNowReply.endedUnlanded("", 1003, 900, R, -1));
        String[][] failedBetween = {
            {"DONE", "", "-1", "900", "940", "ok"},
            {"DONE", "", "-1", "900", "940", "ok"},
            {"SEALING data 1 10", "", "-1", "900", "1003", "nocredit"},
            {"DONE", "", "-1", "900", "1003", "nocredit"},
        };
        String[][] longer = new String[900][];
        for (int k = 0; k < longer.length; k++) longer[k] = k < failedBetween.length ? failedBetween[k] : failedBetween[3];
        at = followQueued(longer, B, R);
        eq("N10 the failed save ends the wait on the read after the one that found it", 3, at[0]);
        eq("N10 ... as FAILED", BackupNowReply.Q_FAILED, at[1]);
        eq("N10 ... with the NOCREDIT line", "FAILED NOCREDIT", lastFailed);
        eq("N10 ... which doBackup shows as the out-of-credit line", "The save failed: your storage plan is out of credit.",
                failedLine(lastFailed));
        String[][] landedLate = {
            {"DONE", "", "-1", "900", "1003", "ok"},   // the run cleared a moment before the stamp moved (periodic)
            {"DONE", "", "-1", "1003", "1003", "ok"},
        };
        at = followQueued(landedLate, B, R);
        eq("N10 a save whose stamp moved a second later is LANDED, never FAILED", BackupNowReply.Q_LANDED, at[1]);
        String[][] restarted = {
            {"DONE", "", "-1", "900", "1003", "fail"},
            {"DONE", "", "-1", "900", "1005", "fail"},
        };
        eq("N10 two reads of different saves do not confirm each other", -1, followQueued(restarted, B, R)[0]);
        eq("N10 the five steps differ", true, BackupNowReply.Q_FAILED == 4);
        eq("N10 failedVerdict nocredit", "FAILED NOCREDIT", BackupNowReply.failedVerdict("nocredit"));
        eq("N10 failedVerdict refused", "FAILED REFUSED", BackupNowReply.failedVerdict("refused"));
        eq("N10 failedVerdict fail", "FAILED", BackupNowReply.failedVerdict("fail"));
        eq("N10 failedVerdict null", "FAILED", BackupNowReply.failedVerdict(null));

        // N11 (RF-005): an earlier save started and failed in second 1000, the waiter's own second, before the waiter was
        // armed: no run, lastStart 1000, verdict nocredit, the stamp still 900. The waiter read lastStart 1000 as its base
        // at the arm, so the reply carries base 1000. The session lock holds the queued save until second 1010, so ticks
        // 1-9 read that earlier failure, and tick 10 reads the queued save's SEALING. The earlier failure is not this tap's.
        eq("N11 a failure the waiter's base names is not a new attempt", false,
                BackupNowReply.endedUnlanded("", 1000, 900, R, 1000));
        eq("N11 ... a lastStart that rose over the base is", true,
                BackupNowReply.endedUnlanded("", 1010, 900, R, 1000));
        String[][] earlierFailed = new String[10][];
        for (int k = 0; k < 9; k++) earlierFailed[k] = new String[] {"DONE", "", "-1", "900", "1000", "nocredit"};
        earlierFailed[9] = new String[] {"SEALING data 1 10", "manual", "1010", "900", "1010", "nocredit"};
        at = followQueued(earlierFailed, B, R, 1000);
        eq("N11 the wait goes through ticks 1-9 and follows SEALING at tick 10", 9, at[0]);
        eq("N11 ... as STARTED, never FAILED", BackupNowReply.Q_STARTED, at[1]);
        eq("N11 ... with no failure line", null, lastFailed);
        String[][] laterFailed = {
            {"DONE", "", "-1", "900", "1000", "nocredit"},
            {"DONE", "", "-1", "900", "1010", "nocredit"},
            {"DONE", "", "-1", "900", "1010", "nocredit"},
        };
        at = followQueued(laterFailed, B, R, 1000);
        eq("N11 the queued save's own later failure still ends the wait (RF-004)", BackupNowReply.Q_FAILED, at[1]);
        eq("N11 ... on the read after the one that found it", 2, at[0]);
        eq("N11 ... with the NOCREDIT line", "FAILED NOCREDIT", lastFailed);

        // N12 (RF-006): the daemon queued in second 1000 with base 990, and a periodic save was dispatched later in that
        // second; the reply came back in second 1001 and the stamp at the reply is 900. The waiter counts that save
        // (lastStart 1000 above 990, at or after 1000) and drops, so it is the tap's save: the bound is the reply's after.
        final String QR = "BUSY session-lock-queued\nafter 1000 base 990";
        eq("N12 queuedAfter reads the waiter's second", 1000L, BackupNowReply.queuedAfter(QR));
        eq("N12 queuedBound takes it over the reply's second", 1000L, BackupNowReply.queuedBound(QR, 1001));
        eq("N12 ... and the reply's second without it", 1001L,
                BackupNowReply.queuedBound("BUSY session-lock-queued", 1001));
        long qb = BackupNowReply.queuedBound(QR, 1001), qbase = BackupNowReply.queuedBase(QR);
        eq("N12 queuedBase reads the waiter's base", 990L, qbase);
        eq("N12 the periodic save announced in the queue second is followed as joined", BackupNowReply.Q_JOINED,
                BackupNowReply.queuedStep("SEALING data 1 10", "periodic", 1000, 900, 900, qb, qbase));
        eq("N12 ... a manual one as started", BackupNowReply.Q_STARTED,
                BackupNowReply.queuedStep("SEALING data 1 10", "manual", 1000, 900, 900, qb, qbase));
        eq("N12 ... its landing with stamp 1000 is LANDED", BackupNowReply.Q_LANDED,
                BackupNowReply.queuedStep("DONE", "", -1, 1000, 900, qb, qbase));
        eq("N12 ... its DONE alone is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE", "", -1, 900, 900, qb, qbase));
        eq("N12 a save announced before the waiter's second is still WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("SEALING data 1 10", "periodic", 999, 900, 900, qb, qbase));
        eq("N12 ... and its landing too", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE", "", -1, 999, 900, qb, qbase));
        eq("N12 a failure from the waiter's second on ends the wait", true,
                BackupNowReply.endedUnlanded("", 1000, 900, qb, qbase));
        // A later tap found the waiter armed in second 1000 after a save it counts landed (stamp 1000), before the
        // waiter's next tick dropped it: the stamp at the reply already holds the save.
        eq("N12 a stamp at the reply at the waiter's second is LANDED", true, BackupNowReply.landedBeforeReply(1000, 1000));
        eq("N12 ... above it too", true, BackupNowReply.landedBeforeReply(1003, 1000));
        eq("N12 ... below it is not", false, BackupNowReply.landedBeforeReply(999, 1000));
        eq("N12 ... an unread stamp is not", false, BackupNowReply.landedBeforeReply(-1, 1000));
        eq("N12 ... an unknown second is not", false, BackupNowReply.landedBeforeReply(1000, -1));

        // N13 (RF-006, RF-009): queuedAfter and queuedBase take only "after <digits> base <digits>" on the second line.
        eq("N13 queuedAfter trims", 1000L, BackupNowReply.queuedAfter(" BUSY session-lock-queued \n after 1000 base 990 \n"));
        eq("N13 queuedBase trims", 990L, BackupNowReply.queuedBase(" BUSY session-lock-queued \n after 1000 base 990 \n"));
        eq("N13 a base of 0 (no save this daemon lifetime) is read", 0L,
                BackupNowReply.queuedBase("BUSY session-lock-queued\nafter 1000 base 0"));
        for (String n : new String[] {"BUSY session-lock-queued", "BUSY session-lock-queued\n1000 990",
                "BUSY session-lock-queued\nafter 1000", "BUSY session-lock-queued\nAFTER 1000 BASE 990",
                "BUSY session-lock-queued\nafter base 990", "BUSY session-lock-queued\nafter 1000 base",
                "BUSY session-lock-queued\nafter 1000 base ", "BUSY session-lock-queued\nafter 1000  base 990",
                "BUSY session-lock-queued\nafter 1000 base 990 x", "BUSY session-lock-queued\nafter 1000 bose 990",
                "BUSY session-lock-queued\nbefore 1000 base 990",
                "BUSY session-lock-queued\nafter 0 base 990", "BUSY session-lock-queued\nafter -5 base 990",
                "BUSY session-lock-queued\nafter 1000 base -5", "BUSY session-lock-queued\nafter 12x base 990",
                "BUSY session-lock-queued\nafter 1000 base 9x", "BUSY session-lock-queued\nafter 99999999999999999999 base 1",
                "BUSY seal-in-flight\nafter 1000 base 990", "OK\nafter 1000 base 990", "", null}) {
            String label = n == null ? "null" : "[" + n.replace("\n", "\\n") + "]";
            eq("N13 queuedAfter " + label, -1L, BackupNowReply.queuedAfter(n));
            eq("N13 queuedBase " + label, -1L, BackupNowReply.queuedBase(n));
        }

        // N14 (RF-008), the chooser half of core/agent's TestQueuedSaveStartsAfterARunningSameSecondSaveFails. A periodic
        // save was dispatched in second 1000 before the waiter was armed in that second: the reply is "after 1000 base
        // 1000". The chooser sees it run, then fail (no landing). It is not the tap's save, for the waiter or for the
        // chooser: the waiter starts the queued save, and the chooser follows that save from its first frame.
        final String Q14 = "BUSY session-lock-queued\nafter 1000 base 1000";
        final long a14 = BackupNowReply.queuedAfter(Q14), b14 = BackupNowReply.queuedBase(Q14);
        String[][] sameSecond = {
            {"SEALING data 1 10", "periodic", "-1", "900", "1000", "ok"},
            {"SEALING data 9 10", "periodic", "-1", "900", "1000", "ok"},
            {"DONE", "", "-1", "900", "1000", "fail"},
            {"DONE", "", "-1", "900", "1000", "fail"},
            {"DONE", "", "-1", "900", "1000", "fail"},
            {"SEALING data 0 10", "manual", "-1", "900", "1002", "fail"},
        };
        at = followQueued(sameSecond, B, a14, b14);
        eq("N14 the same-second periodic save is passed while it runs and after it failed", 5, at[0]);
        eq("N14 ... and the queued save is followed as STARTED", BackupNowReply.Q_STARTED, at[1]);
        eq("N14 the periodic frame alone is WAIT", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("SEALING data 1 10", "periodic", 1000, 900, B, a14, b14));
        eq("N14 its failure alone is not an end", false, BackupNowReply.endedUnlanded("", 1000, 900, a14, b14));

        // N15 (RF-009), the chooser half of core/agent's TestBackupQueueAtSessionLockCarriesTheWaitersSecond and
        // TestQueuedSaveDropsForASaveThatEndedBetweenTicks. The waiter was armed in second 1000 with base 990. A periodic
        // save was dispatched at 1001 and failed before the waiter's next tick; a second tap then found the waiter armed.
        // Its reply carries the waiter's base 990, not lastStart 1001, so the chooser counts that failure as the waiter
        // does (it drops for it) and ends the wait as FAILED instead of waiting 15 minutes for a save that never comes.
        final String Q15 = "BUSY session-lock-queued\nafter 1000 base 990";
        String[][] failedBeforeTap = {
            {"DONE", "", "-1", "900", "1001", "fail"},
            {"DONE", "", "-1", "900", "1001", "fail"},
        };
        at = followQueued(failedBeforeTap, B, BackupNowReply.queuedAfter(Q15), BackupNowReply.queuedBase(Q15));
        eq("N15 a save the waiter dropped for, failed before the tap, ends the wait as FAILED", BackupNowReply.Q_FAILED, at[1]);
        eq("N15 ... on the read after the one that found it", 1, at[0]);
        eq("N15 ... a base of the chooser's own (1001) would never end it", -1,
                followQueued(failedBeforeTap, B, 1000, 1001)[0]);

        // N16 (RF-010): the daemon queued in second 1000 with base 990, and the stamp read at the reply was unreadable.
        // A manual save started at 1003 and landed between two reads, so the chooser saw only its DONE, and every stamp
        // read from then on is 1003. The daemon waiter drops for it (landed >= after), so the first readable stamp gets
        // the reply's own check and ends the wait as LANDED, with no second save. Taken as the base, it would need a
        // rise no save makes, and the queued line would stand for 15 minutes.
        final String Q16 = "BUSY session-lock-queued\nafter 1000 base 990";
        String[][] landedUnread = {
            {"DONE", "", "-1", "1003", "1003", "ok"},
            {"DONE", "", "-1", "1003", "1003", "ok"},
        };
        at = followQueued(landedUnread, -1, BackupNowReply.queuedAfter(Q16), BackupNowReply.queuedBase(Q16));
        eq("N16 a landing read first after an unreadable stamp at the reply is LANDED", BackupNowReply.Q_LANDED, at[1]);
        eq("N16 ... on that first readable read", 0, at[0]);
        eq("N16 ... the same stamp as the base would never land", BackupNowReply.Q_WAIT,
                BackupNowReply.queuedStep("DONE", "", 1003, 1003, 1003, 1000, 990));
        eq("N16 ... a first readable stamp below the waiter's second is the base, not a landing", -1,
                followQueued(new String[][] {{"DONE", "", "-1", "999", "999", "ok"}}, -1, 1000, 990)[0]);
        eq("N16 ... without the reply's line nothing lands at the first read", -1,
                followQueued(landedUnread, -1, 1000, -1)[0]);

        eq("N5 queued [BUSY session-lock-queued]", true, BackupNowReply.queued("BUSY session-lock-queued"));
        eq("N5 queued reads the first line, trimmed", true, BackupNowReply.queued(" BUSY session-lock-queued \nOK"));
        for (String n : new String[] {"BUSY session-lock-queuedx", "BUSY session-lock", "BUSY seal-in-flight",
                "BUSY seal-run:manual", "OK", "BUSY", "", null, "OK\nBUSY session-lock-queued"}) {
            eq("N5 queued " + (n == null ? "null" : "[" + n.replace("\n", "\\n") + "]"), false, BackupNowReply.queued(n));
        }

        if (fails > 0) { System.out.println(fails + " case(s) failed"); System.exit(1); }
        System.out.println("all cases passed");
    }

    /** The failure line of the last followQueued run that ended Q_FAILED. */
    static String lastFailed;

    /** The waitQueued loop over scripted reads: each frame is {SEAL-STATUS, run, lastStart, landed[, lastStart,
     *  verdict]}, every frame a full read; the fifth field, when there, is SEAL-DELTA's lastStart and overrides the
     *  third. landedBase is the stamp read at the reply; while it is -1, the first readable landed is LANDED when
     *  landedBeforeReply takes it, else it becomes the base, as waitQueued does (RF-010). A base of -1 stands for a
     *  reply with no second line, so its after is then no daemon second (queuedAfter's -1). after and base are the reply's (BackupNowReply.queuedAfter, queuedBase). A frame that
     *  endedUnlanded finds ends the wait as Q_FAILED only when the next frame finds it again for the same lastStart, as
     *  waitQueued does. Returns {the index of the first frame that is not Q_WAIT, its step}, or {-1, Q_WAIT}. */
    static int[] followQueued(String[][] frames, long landedBase, long after) {
        return followQueued(frames, landedBase, after, 990);
    }

    static int[] followQueued(String[][] frames, long landedBase, long after, long base) {
        lastFailed = null;
        long ended = -1;
        for (int k = 0; k < frames.length; k++) {
            String[] f = frames[k];
            long landed = Long.parseLong(f[3]);
            long lastStart = f.length > 4 ? Long.parseLong(f[4]) : Long.parseLong(f[2]);
            String verdict = f.length > 5 ? f[5] : "";
            if (landedBase == -1) {
                if (BackupNowReply.landedBeforeReply(landed, base >= 0 ? after : -1)) {
                    return new int[] {k, BackupNowReply.Q_LANDED};
                }
                landedBase = landed;
            }
            int step = BackupNowReply.queuedStep(f[0], f[1], lastStart, landed, landedBase, after, base);
            if (step != BackupNowReply.Q_WAIT) return new int[] {k, step};
            if (BackupNowReply.endedUnlanded(f[1], lastStart, landed, after, base)) {
                if (ended == lastStart) {
                    lastFailed = BackupNowReply.failedVerdict(verdict);
                    return new int[] {k, BackupNowReply.Q_FAILED};
                }
                ended = lastStart;
            } else {
                ended = -1;
            }
        }
        return new int[] {-1, BackupNowReply.Q_WAIT};
    }

    /** doBackup's line for a FAILED verdict, copied from its verdict arm; pin A16 holds the arm to these words. */
    static String failedLine(String verdict) {
        if (verdict == null || !verdict.startsWith("FAILED")) return null;
        return verdict.contains("REFUSED") ? "REFUSED-LINE"
                : verdict.contains("NOCREDIT") ? "The save failed: your storage plan is out of credit."
                : verdict.contains("TIMEOUT") ? "TIMEOUT-LINE"
                : "The save failed — check your connection and try again.";
    }

}
