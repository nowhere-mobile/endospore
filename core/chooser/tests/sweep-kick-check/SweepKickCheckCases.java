package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/** NWP-20261216-05: SweepKickCheck, compiled with that file ALONE and executed by
 *  core/vendor-common/bin/test-sweep-kick-check-java.sh. decide() is called directly (J1-J7); run() is driven through
 *  a fake Io with a controlled clock, scripted daemon replies and a start recorder (J8-J11). Nothing really sleeps. */
public final class SweepKickCheckCases {
    static int bad = 0;
    static final Set<String> failed = new LinkedHashSet<>();
    static void check(String id, boolean cond, String what) {
        if (cond) return;
        System.out.println("FAIL " + id + " " + what);
        failed.add(id);
        bad++;
    }
    static void ok(String id, String what) { if (!failed.contains(id)) System.out.println("ok " + id + " " + what); }

    static final long B = SweepKickCheck.BOUND_MS;
    static SweepKickCheck.Verdict d(String pass, String sweep, long since, int attempt) {
        return SweepKickCheck.decide(pass, sweep, since, attempt);
    }
    static final SweepKickCheck.Verdict WAIT = SweepKickCheck.Verdict.WAIT, OK = SweepKickCheck.Verdict.OK,
            REKICK = SweepKickCheck.Verdict.REKICK, GIVE_UP = SweepKickCheck.Verdict.GIVE_UP;

    /** A model device: the clock moves only by sleep() and by the reads' own cost; each start is recorded; the daemon
     *  answers by a script of (since the last start) -> replies. */
    /** A broken run() that loops is stopped by the fake, and the case fails instead of hanging the suite. */
    static final int CAP = 8;
    static final class Runaway extends RuntimeException { Runaway(String m) { super(m); } }

    /** run(f), or null with a failed check when it ran away. */
    static SweepKickCheck.Verdict run(String id, Fake f) {
        try { return SweepKickCheck.run(f); }
        catch (Runaway r) { check(id, false, "run() did not stop: " + r.getMessage()); return null; }
    }

    static class Fake implements SweepKickCheck.Io {
        long clock = 1_000_000L;
        long readCost = 0;
        final List<Long> starts = new ArrayList<>(); // the kick itself, then each re-kick
        final List<Long> reads = new ArrayList<>();  // the clock at each passReply()
        final List<String> lines = new ArrayList<>();
        boolean front = true;
        boolean interruptSleep = false;
        /** A pass begins this long after each start, or never (-1); passAfter[i] is for start i. */
        long[] passAfter = {-1, -1};
        /** GET-SWEEP's reply. */
        String sweep = "NONE";
        long lastPass = -1;

        Fake() { starts.add(clock); }
        @Override public long now() { return clock; }
        @Override public void sleep(long ms) throws InterruptedException {
            if (interruptSleep) throw new InterruptedException();
            if (ms < 0) throw new IllegalArgumentException("negative sleep " + ms);
            clock += ms;
        }
        @Override public boolean current() { return front; }
        @Override public String passReply() {
            reads.add(clock);
            if (reads.size() > CAP) throw new Runaway("more than " + CAP + " reads");
            for (int i = 0; i < starts.size() && i < passAfter.length; i++) {
                if (passAfter[i] >= 0 && starts.get(i) + passAfter[i] <= clock) lastPass = starts.get(i) + passAfter[i];
            }
            clock += readCost;
            return lastPass < 0 ? "NONE" : "PASS " + (clock - lastPass) / 1000;
        }
        @Override public String sweepReply() { clock += readCost; return sweep; }
        @Override public void rekick() {
            starts.add(clock);
            if (starts.size() > CAP) throw new Runaway("more than " + CAP + " starts");
        }
        @Override public void log(String line) { lines.add(line); }
    }

    public static void main(String[] a) {
        // J1 a start that never runs: re-kicked once, then the check gives up
        check("J1", d("NONE", "NONE", B, 1) == REKICK, "NONE/NONE at the bound on attempt 1 is " + d("NONE", "NONE", B, 1) + ", want REKICK");
        check("J1", d("NONE", "NONE", B, 2) == GIVE_UP, "NONE/NONE at the bound on attempt 2 is " + d("NONE", "NONE", B, 2) + ", want GIVE_UP");
        check("J1", d("NONE", "NONE", 10 * B, 2) == GIVE_UP, "NONE/NONE long after the bound on attempt 2 is not GIVE_UP");
        ok("J1", "a start that never runs is re-kicked once, then gives up");

        // J2 a pass with nothing to do: PASS, never LIVE
        check("J2", d("PASS 50", "NONE", B, 1) == OK, "PASS 50 / NONE at 60 s is " + d("PASS 50", "NONE", B, 1) + ", want OK");
        check("J2", d("PASS 0", "NONE", B, 2) == OK, "PASS 0 / NONE on attempt 2 is not OK");
        check("J2", d(" PASS 7\n", "NONE\n", B, 1) == OK, "a PASS framed with whitespace is not OK");
        ok("J2", "an empty pass (PASS, never LIVE) is OK");

        // J3 a live sweep is never re-kicked
        check("J3", d("NONE", "LIVE 30", B, 1) == OK, "NONE / LIVE 30 is " + d("NONE", "LIVE 30", B, 1) + ", want OK");
        check("J3", d("NONE", "LIVE 0", B, 2) == OK, "NONE / LIVE 0 on attempt 2 is not OK");
        check("J3", d("PASS 900", "LIVE 900", B, 1) == OK, "an old PASS with a LIVE sweep is not OK");
        ok("J3", "a live sweep is OK, never re-kicked");

        // J4 a pass older than the kick is not this kick's pass
        check("J4", d("PASS 63", "NONE", B, 1) == REKICK, "PASS 63 at 60 s is " + d("PASS 63", "NONE", B, 1) + ", want REKICK");
        check("J4", d("PASS 3600", "NONE", B, 1) == REKICK, "PASS 3600 at 60 s is not REKICK");
        check("J4", d("PASS 3600", "NONE", B, 2) == GIVE_UP, "PASS 3600 at 60 s on attempt 2 is not GIVE_UP");
        ok("J4", "a PASS older than the kick is not OK");

        // J5 before the bound: WAIT, whatever the replies say
        for (String[] r : new String[][]{{"NONE", "NONE"}, {"PASS 0", "NONE"}, {"NONE", "LIVE 3"}, {null, null}}) {
            check("J5", d(r[0], r[1], B - 1, 1) == WAIT, r[0] + " / " + r[1] + " 1 ms before the bound is " + d(r[0], r[1], B - 1, 1) + ", want WAIT");
            check("J5", d(r[0], r[1], 0, 2) == WAIT, r[0] + " / " + r[1] + " at 0 ms on attempt 2 is not WAIT");
        }
        check("J5", B == 60_000L, "BOUND_MS is " + B + ", want 60000");
        ok("J5", "before the bound the check waits");

        // J6 no information: never re-kick
        String[] badPass = {null, "", "ERR", "PASS", "PASS ", "PASS -1", "PASS x", "PASS 1 2", "PASS 1234567890", "pass 1", "NONE 1", "LIVE 3"};
        for (String p : badPass) {
            check("J6", d(p, "NONE", B, 1) == OK, "GET-SWEEP-PASS " + q(p) + " is " + d(p, "NONE", B, 1) + ", want OK");
        }
        String[] badSweep = {null, "", "ERR-WORKER-BUSY", "LIVE", "LIVE -4", "LIVE 2 3", "PASS 3"};
        for (String s : badSweep) {
            check("J6", d("NONE", s, B, 1) == OK, "GET-SWEEP " + q(s) + " is " + d("NONE", s, B, 1) + ", want OK");
        }
        ok("J6", "a null or malformed reply is OK (never re-kick on no information)");

        // J7 the tolerance, exactly: age <= sinceKick/1000 + 2
        check("J7", d("PASS 62", "NONE", B, 1) == OK, "PASS 62 at 60.000 s is not OK");
        check("J7", d("PASS 63", "NONE", B, 1) == REKICK, "PASS 63 at 60.000 s is not REKICK");
        check("J7", d("PASS 62", "NONE", B + 999, 1) == OK, "PASS 62 at 60.999 s is not OK");
        check("J7", d("PASS 63", "NONE", B + 1000, 1) == OK, "PASS 63 at 61.000 s is not OK");
        ok("J7", "the age tolerance is the kick's age in whole seconds plus 2");

        // J8 run(): a swallowed start, and the re-kick swallowed too -- exactly two starts, then gave-up
        Fake f8 = new Fake();
        SweepKickCheck.Verdict v8 = run("J8", f8);
        check("J8", v8 == GIVE_UP, "run returned " + v8 + ", want GIVE_UP");
        check("J8", f8.starts.size() == 2, "starts: " + f8.starts.size() + ", want 2 (the kick and one re-kick)");
        check("J8", f8.lines.equals(List.of(SweepKickCheck.LINE_REKICK, SweepKickCheck.LINE_GAVE_UP)),
                "lines " + f8.lines + ", want [rekick, gave-up]");
        boolean afterBound = f8.reads.size() == 2;
        for (int i = 0; i < f8.reads.size() && i < f8.starts.size(); i++) afterBound &= f8.reads.get(i) - f8.starts.get(i) >= B;
        check("J8", afterBound, "reads at " + f8.reads + " for starts " + f8.starts + ": want one read per start, each a bound after it");
        ok("J8", "a start that never runs: one re-kick, then gave-up, never a third start");

        // J9 run(): the re-kick un-sticks the service -- a pass begins 5 s after it
        Fake f9 = new Fake();
        f9.passAfter = new long[]{-1, 5_000};
        f9.readCost = 1_500;
        SweepKickCheck.Verdict v9 = run("J9", f9);
        check("J9", v9 == OK && f9.starts.size() == 2, "run returned " + v9 + " after " + f9.starts.size() + " starts, want OK after 2");
        check("J9", f9.lines.equals(List.of(SweepKickCheck.LINE_REKICK, SweepKickCheck.LINE_OK)), "lines " + f9.lines + ", want [rekick, ok]");
        ok("J9", "a re-kick that runs ends the check ok");

        // J10 run(): an empty pass and a live sweep each mean one start and ok
        Fake f10 = new Fake();
        f10.passAfter = new long[]{3_000, -1};
        SweepKickCheck.Verdict v10 = run("J10", f10);
        check("J10", v10 == OK && f10.starts.size() == 1 && f10.lines.equals(List.of(SweepKickCheck.LINE_OK)),
                "an empty pass: " + v10 + ", " + f10.starts.size() + " start(s), lines " + f10.lines + "; want OK, 1, [ok]");
        Fake f10b = new Fake();
        f10b.sweep = "LIVE 55";
        SweepKickCheck.Verdict v10b = run("J10", f10b);
        check("J10", v10b == OK && f10b.starts.size() == 1 && f10b.lines.equals(List.of(SweepKickCheck.LINE_OK)),
                "a live sweep: " + v10b + ", " + f10b.starts.size() + " start(s), lines " + f10b.lines + "; want OK, 1, [ok]");
        Fake f10c = new Fake();
        f10c.sweep = "";
        SweepKickCheck.Verdict v10c = run("J10", f10c);
        check("J10", v10c == OK && f10c.starts.size() == 1, "a failed GET-SWEEP read: " + v10c + " after " + f10c.starts.size() + " start(s), want OK after 1");
        ok("J10", "an empty pass, a live sweep and a failed read each end ok with no re-kick");

        // J11 run(): a sign-out or a switch, or an interrupt, stops it with no verdict and no start
        Fake f11 = new Fake();
        f11.front = false;
        SweepKickCheck.Verdict v11 = run("J11", f11);
        check("J11", v11 == null && f11.starts.size() == 1 && f11.lines.isEmpty() && f11.reads.isEmpty(),
                "another user in front: " + v11 + ", " + f11.starts.size() + " start(s), lines " + f11.lines + ", reads " + f11.reads);
        Fake f11b = new Fake();
        f11b.interruptSleep = true;
        SweepKickCheck.Verdict v11b = run("J11", f11b);
        check("J11", v11b == null && f11b.starts.size() == 1 && f11b.lines.isEmpty() && f11b.reads.isEmpty(),
                "an interrupted sleep: " + v11b + ", " + f11b.starts.size() + " start(s), lines " + f11b.lines);
        ok("J11", "a user change or an interrupt stops the check silently");

        // J12 the fixed lines, byte for byte: no package, no uid
        check("J12", SweepKickCheck.LINE_OK.equals("#130 sweep kick check: ok")
                && SweepKickCheck.LINE_REKICK.equals("#130 sweep kick check: rekick")
                && SweepKickCheck.LINE_GAVE_UP.equals("#130 sweep kick check: gave-up"), "the verdict lines changed");
        ok("J12", "the three verdict lines are fixed");

        if (bad > 0) {
            System.out.println("SweepKickCheckCases: " + bad + " check(s) FAILED");
            System.exit(1);
        }
        System.out.println("SweepKickCheckCases: all cases pass");
    }

    static String q(String s) { return s == null ? "null" : "\"" + s.replace("\n", "\\n") + "\""; }
}
