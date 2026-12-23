import android.os.SystemClock;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.List;

/** NWP-20261022-11: TelArrival's side of the v2 SEAL-TEL wire, run against core/agent/testdata/tel-wire-v2.txt. The
 *  class under test is the real TelArrival lifted by name (run.sh); the daemon's Go test reads the same fixture.
 *  Exit 0 every case passed, 1 a case failed, 2 the fixture does not read. */
public final class TelWireCases {
    private static int failures, checks;

    private static void check(String what, boolean ok, String detail) {
        checks++;
        if (ok) { System.out.println("ok " + what); return; }
        failures++;
        System.out.println("FAIL " + what + ": " + detail);
    }

    private static void eq(String what, Object want, Object got) {
        check(what, want.equals(got), "want <" + show(want) + "> got <" + show(got) + ">");
    }

    private static String show(Object o) {
        return String.valueOf(o).replace("\\", "\\\\").replace("\n", "\\n").replace("\t", "\\t");
    }

    private static String unescape(String s, int lineNo) {
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c != '\\') { b.append(c); continue; }
            if (++i >= s.length()) bad(lineNo, "a trailing backslash");
            switch (s.charAt(i)) {
                case '\\': b.append('\\'); break;
                case 'n': b.append('\n'); break;
                case 't': b.append('\t'); break;
                default: bad(lineNo, "the escape \\" + s.charAt(i));
            }
        }
        return b.toString();
    }

    private static void bad(int lineNo, String why) {
        System.out.println("tel-wire fixture line " + lineNo + ": " + why);
        System.exit(2);
    }

    public static void main(String[] args) throws IOException {
        List<String[]> reqs = new ArrayList<>(), reps = new ArrayList<>();
        List<String> lines = Files.readAllLines(Paths.get(args[0]), StandardCharsets.UTF_8);
        for (int n = 0; n < lines.size(); n++) {
            String line = lines.get(n);
            if (line.isEmpty() || line.startsWith("#")) continue;
            String[] raw = line.split("\t", -1);
            String[] f = new String[raw.length];
            for (int i = 0; i < raw.length; i++) f[i] = unescape(raw[i], n + 1);
            if (f[0].equals("REQ-TEL") && f.length == 13) reqs.add(f);
            else if (f[0].equals("REPLY") && f.length == 10) reps.add(f);
            else bad(n + 1, f.length + " fields of a " + f[0] + " record do not parse");
        }
        if (reqs.isEmpty() || reps.isEmpty()) bad(0, "needs both REQ-TEL and REPLY cases, got " + reqs.size() + " and " + reps.size());

        for (String[] c : reqs) request(c);
        for (String[] c : reps) reply(c);
        ids();
        mmsPreference();
        retryResendsTheSameRequest(reqs.get(0));
        deadlineBound();
        confirms();
        textDeadline();
        textRetriesToItsCap(reqs.get(0));
        lateAttemptIsOne(reqs.get(0));
        textNoticeWaitsForTheCap(reqs.get(0));
        textLastIntervalIsTried(reqs.get(0));
        waitsInElapsedTime();
        suspensionDoesNotStretchTheCap(reqs.get(0));

        System.out.println(checks + " checks, " + failures + " failed");
        System.exit(failures == 0 ? 0 : 1);
    }

    // REQ-TEL: type, case, aid, kind, sub, iccid, from, when, mono, body, callType, durSec, request
    private static String built(String[] c) {
        return TelArrival.telRequest(c[2], Long.parseLong(c[8]), c[3], Integer.parseInt(c[4]), c[5], c[6],
                Long.parseLong(c[7]), c[9], Integer.parseInt(c[10]), Integer.parseInt(c[11]));
    }

    private static void request(String[] c) {
        String name = c[1];
        eq(name + ": telRequest is the fixture's bytes", c[12], built(c));
        int sub = Integer.parseInt(c[4]);
        long when = Long.parseLong(c[7]);
        String id = c[3].equals("sms") ? TelArrival.smsId(sub, when, c[6], c[9]) : TelArrival.callId(sub, when);
        eq(name + ": the arrival id is the fixture's", c[2], id);
        check(name + ": the arrival id is 64 lower-case hex", id.matches("[0-9a-f]{64}"), id);
    }

    // REPLY: type, case, line, kind, vis, label, sealed, liveUid, stripped, partial
    private static void reply(String[] c) {
        TelArrival.Reply r = TelArrival.parse(c[2]);
        String name = c[1];
        eq(name + ": kind", c[3], r.kind);
        eq(name + ": vis", c[4], r.vis);
        eq(name + ": label", c[5], r.label);
        eq(name + ": liveUid", Integer.parseInt(c[7]), r.liveUid);
        eq(name + ": stripped", c[8].equals("1"), r.stripped);
        eq(name + ": partial", c[9].equals("1"), r.partial);
    }

    private static void ids() {
        String s = TelArrival.smsId(1, 5L, "+1", "hi");
        eq("smsId is stable", s, TelArrival.smsId(1, 5L, "+1", "hi"));
        check("smsId differs by sub", !s.equals(TelArrival.smsId(2, 5L, "+1", "hi")), "same id");
        check("smsId differs by when", !s.equals(TelArrival.smsId(1, 6L, "+1", "hi")), "same id");
        check("smsId differs by from", !s.equals(TelArrival.smsId(1, 5L, "+2", "hi")), "same id");
        check("smsId differs by body", !s.equals(TelArrival.smsId(1, 5L, "+1", "ho")), "same id");
        String c = TelArrival.callId(1, 5L);
        check("callId is 64 lower-case hex", c.matches("[0-9a-f]{64}"), c);
        eq("callId is stable", c, TelArrival.callId(1, 5L));
        check("callId differs by sub", !c.equals(TelArrival.callId(2, 5L)), "same id");
        check("callId differs by time", !c.equals(TelArrival.callId(1, 6L)), "same id");
        String m = TelArrival.mmsId(1, "T", "L", 5L);
        check("mmsId is 64 lower-case hex", m.matches("[0-9a-f]{64}"), m);
        eq("mmsId is stable", m, TelArrival.mmsId(1, "T", "L", 5L));
        check("mmsId differs by sub", !m.equals(TelArrival.mmsId(2, "T", "L", 5L)), "same id");
        check("smsId, callId and mmsId do not collide", !s.equals(c) && !s.equals(m) && !c.equals(m), "a collision");
    }

    private static void mmsPreference() {
        eq("mmsId: a transaction id outranks the location and the time",
                TelArrival.mmsId(1, "T", "L1", 1L), TelArrival.mmsId(1, "T", "L2", 2L));
        check("mmsId: the transaction id matters",
                !TelArrival.mmsId(1, "T", "L1", 1L).equals(TelArrival.mmsId(1, "U", "L1", 1L)), "same id");
        check("mmsId: a transaction id is not the same as none",
                !TelArrival.mmsId(1, "T", "L1", 1L).equals(TelArrival.mmsId(1, "", "L1", 1L)), "same id");
        eq("mmsId: no transaction id uses the location, not the time",
                TelArrival.mmsId(1, "", "L1", 1L), TelArrival.mmsId(1, null, "L1", 2L));
        check("mmsId: the location matters without a transaction id",
                !TelArrival.mmsId(1, "", "L1", 1L).equals(TelArrival.mmsId(1, "", "L2", 1L)), "same id");
        eq("mmsId: with neither it uses the time", TelArrival.mmsId(1, null, null, 7L), TelArrival.mmsId(1, "", "", 7L));
        check("mmsId: the time matters with neither",
                !TelArrival.mmsId(1, "", "", 7L).equals(TelArrival.mmsId(1, "", "", 8L)), "same id");
    }

    // The chooser half of "a repeated arrival id": every attempt at one arrival sends the same bytes.
    private static void retryResendsTheSameRequest(String[] c) {
        String req = built(c);
        DaemonSocket.reset(0L, null, "ERR busy", "OK open TA== 1");
        TelArrival.Reply r = TelArrival.untilAnswered(req, 5000, TelArrival.stamp() + 60_000L, c[5]);
        check("retry: the OK is returned", r != null && "OK".equals(r.kind), String.valueOf(r == null ? null : r.kind));
        eq("retry: three attempts", 3, DaemonSocket.sent.size());
        boolean same = true;
        for (String s : DaemonSocket.sent) same &= s.equals(req);
        check("retry: every attempt sends the identical request", same, String.valueOf(DaemonSocket.sent.size()));
    }

    // 10 s per round trip against a deadline 15 s ahead: attempt 0 ends at +10 s and waits 1 s, attempt 1 ends at +20 s
    // and its wait runs past the deadline, so the second ERR is returned.
    private static void deadlineBound() {
        DaemonSocket.reset(10_000L, "ERR nobody open", "ERR nobody number", "ERR nobody private", "ERR nobody open");
        TelArrival.Reply r = TelArrival.untilAnswered("SEAL-TEL\nv2\nx\n", 5000, TelArrival.stamp() + 15_000L, "89440000000000000044");
        int n = DaemonSocket.sent.size();
        check("deadline: stops within three attempts", n >= 1 && n <= 3, "sent " + n);
        check("deadline: returns the last ERR", r != null && "ERR".equals(r.kind) && n >= 1
                && r.vis.equals(new String[] {"open", "number", "private", "open"}[n - 1]), r == null ? "null" : r.kind + " " + r.vis);
    }

    // NWP-20270102-09 L1: which final reply withdraws a text's loss notice.
    private static void confirms() {
        for (String yes : new String[] {"OK open TA== 1", "OWNER open", "NONE", "REMOVED"})
            check("confirmsArrival: " + yes, TelArrival.confirmsArrival(TelArrival.parse(yes)), "false");
        check("confirmsArrival: no answer", !TelArrival.confirmsArrival(null), "true");
        for (String no : new String[] {"ERR nobody open", "UNRESOLVED", "FULL", "OK open TA== 1 PARTIAL"})
            check("confirmsArrival: not " + no, !TelArrival.confirmsArrival(TelArrival.parse(no)), "true");
        check("confirmsArrival: the PARTIAL case parses as partial", TelArrival.parse("OK open TA== 1 PARTIAL").partial, "not partial");
    }

    // L2: a text's cap and late wait (the 2026-12-17 ruling); a call and an MMS keep 60 s.
    private static void textDeadline() {
        eq("SMS_NOTICE_CAP_MS is 10 minutes", 600_000L, TelArrival.SMS_NOTICE_CAP_MS);
        eq("SMS_LATE_RETRY_MS is 1 minute", 60_000L, TelArrival.SMS_LATE_RETRY_MS);
        eq("SEAL_DEADLINE_MS is 60 s", 60_000L, TelArrival.SEAL_DEADLINE_MS);
        eq("sealDeadlineMs(sms) is the cap", TelArrival.SMS_NOTICE_CAP_MS, TelArrival.sealDeadlineMs("sms"));
        eq("sealDeadlineMs(call) is 60 s", 60_000L, TelArrival.sealDeadlineMs("call"));
        eq("sealDeadlineMs(mms) is 60 s", 60_000L, TelArrival.sealDeadlineMs("mms"));
    }

    // L3: 30 s per unanswered round trip. A text's deadline outlasts two of them and gets the OK on the 3rd call; a
    // call's deadline ends after the 2nd (it is at +60 s, and the next 2 s wait runs past it).
    private static void textRetriesToItsCap(String[] c) {
        String req = built(c);
        DaemonSocket.reset(30_000L, null, null, "OK open TA== 1");
        TelArrival.Reply r = TelArrival.untilAnswered(req, 5000, TelArrival.stamp() + TelArrival.sealDeadlineMs("sms"), c[5]);
        check("text: the OK is returned after 60 s of silence", r != null && "OK".equals(r.kind), String.valueOf(r == null ? null : r.kind));
        eq("text: three attempts", 3, DaemonSocket.sent.size());
        DaemonSocket.reset(30_000L, null, null, "OK open TA== 1");
        r = TelArrival.untilAnswered(req, 5000, TelArrival.stamp() + TelArrival.sealDeadlineMs("call"), c[5]);
        check("call: no answer by its 60 s deadline", r == null, String.valueOf(r == null ? null : r.kind));
        eq("call: two attempts", 2, DaemonSocket.sent.size());
    }

    // L4: sealLate's attempt, a deadline of now: exactly one call, and its ERR is returned for the next minute's try.
    private static void lateAttemptIsOne(String[] c) {
        String req = built(c);
        DaemonSocket.reset(0L, "ERR busy", "OK open TA== 1");
        TelArrival.Reply r = TelArrival.untilAnswered(req, 5000, TelArrival.stamp(), c[5]);
        check("late attempt: the ERR is returned", r != null && "ERR".equals(r.kind), String.valueOf(r == null ? null : r.kind));
        eq("late attempt: one call", 1, DaemonSocket.sent.size());
    }

    // L5 (the review finding RF-001): a text's final failure is held to its cap. FULL and UNRESOLVED come back at once and
    // are not sent again; an OK, OWNER or an OK PARTIAL comes back at once (a partial is held later, by settle).
    private static void textNoticeWaitsForTheCap(String[] c) {
        String req = built(c);
        for (String fin : new String[] {"FULL", "UNRESOLVED"}) {
            DaemonSocket.reset(0L, fin, "OK open TA== 1");
            long t0 = TelArrival.stamp(), cap = t0 + TelArrival.sealDeadlineMs("sms");
            TelArrival.Reply r = TelArrival.untilCap(req, 5000, cap, c[5]);
            check("untilCap: " + fin + " is returned", r != null && fin.equals(r.kind), String.valueOf(r == null ? null : r.kind));
            eq("untilCap: " + fin + " returns at the cap, not at once", cap, TelArrival.stamp());
            eq("untilCap: " + fin + " is final, one call", 1, DaemonSocket.sent.size());
        }
        for (String now : new String[] {"OK open TA== 1", "OWNER open", "OK open TA== 1 PARTIAL"}) {
            DaemonSocket.reset(0L, now);
            long t0 = TelArrival.stamp();
            TelArrival.Reply r = TelArrival.untilCap(req, 5000, t0 + TelArrival.sealDeadlineMs("sms"), c[5]);
            check("untilCap: " + now + " is returned", r != null && r.kind.equals(TelArrival.parse(now).kind), String.valueOf(r == null ? null : r.kind));
            eq("untilCap: " + now + " returns at once", t0, TelArrival.stamp());
        }
        // a daemon that never answers: the last attempt is AT the cap, and only then is no answer returned
        DaemonSocket.reset(0L);
        long t0 = TelArrival.stamp(), cap = t0 + TelArrival.sealDeadlineMs("sms");
        TelArrival.Reply r = TelArrival.untilCap(req, 5000, cap, c[5]);
        check("untilCap: no answer at all is null", r == null, String.valueOf(r == null ? null : r.kind));
        eq("untilCap: no answer returns at the cap", cap, TelArrival.stamp());
        check("untilCap: no answer is tried for the whole cap", DaemonSocket.sent.size() > 70, "sent " + DaemonSocket.sent.size());
    }

    // L6: untilAnswered's last back-off ends before the cap (its next 8 s wait would pass it). A daemon that comes back in
    // that last interval is heard by untilCap's attempt at the cap, where untilAnswered alone returned no answer.
    private static void textLastIntervalIsTried(String[] c) {
        String req = built(c);
        DaemonSocket.reset(0L);
        long t0 = TelArrival.stamp(), cap = t0 + TelArrival.sealDeadlineMs("sms");
        check("untilAnswered alone: no answer", TelArrival.untilAnswered(req, 5000, cap, c[5]) == null, "an answer");
        long stop = TelArrival.stamp();
        int n = DaemonSocket.sent.size();
        check("untilAnswered alone: stops before the cap, within one 8 s wait", stop < cap && stop + 8_000L > cap, "stopped at +" + (stop - t0));
        String[] script = new String[n + 1];
        script[n] = "OK open TA== 1"; // the daemon answers only after untilAnswered's last attempt: it resumed in the last interval
        DaemonSocket.reset(0L, script);
        t0 = TelArrival.stamp();
        cap = t0 + TelArrival.sealDeadlineMs("sms");
        TelArrival.Reply r = TelArrival.untilCap(req, 5000, cap, c[5]);
        check("untilCap: the answer in the last interval is kept", r != null && "OK".equals(r.kind), String.valueOf(r == null ? null : r.kind));
        eq("untilCap: one more attempt than untilAnswered", n + 1, DaemonSocket.sent.size());
        eq("untilCap: that attempt is at the cap", cap, TelArrival.stamp());
        // an ERR before the cap and an ERR at it: the ERR is returned, at the cap
        String[] errs = new String[n + 1];
        java.util.Arrays.fill(errs, "ERR nobody open");
        DaemonSocket.reset(0L, errs);
        t0 = TelArrival.stamp();
        cap = t0 + TelArrival.sealDeadlineMs("sms");
        r = TelArrival.untilCap(req, 5000, cap, c[5]);
        check("untilCap: ERR to the end returns the ERR", r != null && "ERR".equals(r.kind), String.valueOf(r == null ? null : r.kind));
        eq("untilCap: ERR to the end returns at the cap", cap, TelArrival.stamp());
    }

    // L7 (the review finding RF-002): sleepUntil waits to an elapsed-time deadline in short steps. Thread.sleep counts
    // only awake time, so one long sleep across a suspension ends late; short steps notice the deadline within one step
    // of the wake. A deadline of 0 (unknown, a Reply's default) or one already passed makes no sleep. This is the
    // hold of a partial reply (settle: sleepUntil(r.deadline)), of a text's final failure (untilCap) and sealLate's minute.
    private static void waitsInElapsedTime() {
        eq("WAIT_STEP_MS is 5 s", 5_000L, TelArrival.WAIT_STEP_MS);
        long t0 = TelArrival.stamp();
        SystemClock.resetSleeps();
        check("sleepUntil(0): returns true", TelArrival.sleepUntil(0), "false");
        check("sleepUntil(a Reply's default deadline): returns true", TelArrival.sleepUntil(new TelArrival.Reply().deadline), "false");
        check("sleepUntil(a passed deadline): returns true", TelArrival.sleepUntil(t0 - 1), "false");
        check("sleepUntil(now): returns true", TelArrival.sleepUntil(t0), "false");
        eq("sleepUntil: a deadline of 0, passed or now makes no sleep", 0, SystemClock.sleeps);
        eq("sleepUntil: ... and does not move the clock", t0, TelArrival.stamp());
        SystemClock.resetSleeps();
        check("sleepUntil(+59 s): returns true", TelArrival.sleepUntil(t0 + 59_000L), "false");
        eq("sleepUntil(+59 s): ends at the deadline", t0 + 59_000L, TelArrival.stamp());
        check("sleepUntil: no single sleep is longer than WAIT_STEP_MS", SystemClock.longestSleep <= TelArrival.WAIT_STEP_MS, "slept " + SystemClock.longestSleep);
        // 8 minutes suspended in the first step of a 10-minute wait: it ends at 10 minutes of elapsed time, not 18
        t0 = TelArrival.stamp();
        SystemClock.resetSleeps();
        SystemClock.suspendDuringNextSleep(480_000L);
        check("sleepUntil(+10 min), 8 min suspended: returns true", TelArrival.sleepUntil(t0 + TelArrival.SMS_NOTICE_CAP_MS), "false");
        eq("sleepUntil(+10 min), 8 min suspended: ends at 10 min", t0 + TelArrival.SMS_NOTICE_CAP_MS, TelArrival.stamp());
        // a minute of elapsed time (sealLate), 50 s of it suspended: it ends at the minute
        t0 = TelArrival.stamp();
        SystemClock.resetSleeps();
        SystemClock.suspendDuringNextSleep(50_000L);
        TelArrival.sleepUntil(t0 + TelArrival.SMS_LATE_RETRY_MS);
        eq("sleepUntil(+1 min), 50 s suspended: ends at the minute", t0 + TelArrival.SMS_LATE_RETRY_MS, TelArrival.stamp());
        SystemClock.resetSleeps();
    }

    // L8 (RF-002): with the phone suspended for 8 minutes of a text's 10-minute cap, every failure reaches settle at the
    // cap: FULL and UNRESOLVED (held by untilCap), ERR to the end and no answer (untilAnswered's back-off). Before the fix
    // the held ones came back at 18 minutes, so a partial or FULL failure was told from a total one by its timing (Q029).
    private static void suspensionDoesNotStretchTheCap(String[] c) {
        String req = built(c);
        for (String fin : new String[] {"FULL", "UNRESOLVED", "ERR nobody open", null}) {
            DaemonSocket.reset(0L, fin == null ? new String[0] : repeat(fin, 200));
            long t0 = TelArrival.stamp(), cap = t0 + TelArrival.sealDeadlineMs("sms");
            SystemClock.resetSleeps();
            SystemClock.suspendDuringNextSleep(480_000L);
            TelArrival.Reply r = TelArrival.untilCap(req, 5000, cap, c[5]);
            String want = fin == null ? null : fin.split(" ")[0];
            check("suspended 8 min, " + want + ": returned", want == null ? r == null : r != null && want.equals(r.kind), String.valueOf(r == null ? null : r.kind));
            long late = TelArrival.stamp() - cap;
            check("suspended 8 min, " + want + ": returns at the cap, within one wait step", late >= 0 && late <= TelArrival.WAIT_STEP_MS, "returned at cap + " + late + " ms");
        }
        SystemClock.resetSleeps();
    }

    private static String[] repeat(String s, int n) {
        String[] a = new String[n];
        java.util.Arrays.fill(a, s);
        return a;
    }
}
