package com.nowhere.chooser;

import java.util.Arrays;

/**
 * test-fleet-term-java.sh's FleetEval cases (NWP-20261230-14): FleetEval and FleetTail.accept, compiled with FleetTerm,
 * FleetTail, FleetEnrolment, PdbContainer and FleetTermCases (for its fixtures) ALONE.
 *
 * <p>The ER payload and every TC are FleetTermCases' fixtures, signed with the JDK's Ed25519 from the seeds of RFC 8032
 * section 7.1. Every written payload is read back through FleetEnrolment.readSection, never through FleetTail.
 *
 * <p>Prints "ok ..." or "FAIL ..." per check; exits 1 on any FAIL. A case that throws where it should not is a FAIL.
 */
public final class FleetEvalCases {

    /** The tail's start in FleetTermCases.erPayload: 4 + BODYLEN 328 + SIG 64. */
    static final int T = 4 + 328 + 64;
    // Tail offsets, docs/fleet-signed-objects.md section 3.2, written here from the spec, never read from FleetTail.
    static final int O_FLAGS = 0;
    static final int O_SEQ_FLOOR = 4;
    static final int O_RUNTIME_SECS = 12;
    static final int O_WALL_HWM = 16;
    static final int O_WRITES = 32;
    static final int O_EXT_UNTIL = 36;
    static final int O_EXT_RUNTIME_UNTIL = 44;
    static final int O_TC_RUNTIME_BASE = 48;
    static final int O_NONCE_RING = 52;

    static final long EXT_UNTIL = 1800000000L;
    static final long EXT_RUNTIME_UNTIL = 50000L;

    static int fails;

    static void check(String what, boolean cond) {
        if (cond) {
            System.out.println("ok " + what);
        } else {
            System.out.println("FAIL " + what);
            fails++;
        }
    }

    /**
     * An enrolled payload with SEQ_FLOOR = floor, RUNTIME_SECS = runtime, WRITES 41, an extension set (EXT_UNTIL,
     * EXT_RUNTIME_UNTIL), FLAGS = flags, and a WALL_HWM and NONCE_RING that every write must keep.
     */
    static byte[] payload(long floor, long runtime, int flags) {
        byte[] p = FleetTermCases.erPayload(floor);
        p[T + O_FLAGS] = (byte) flags;
        FleetTermCases.putU32(p, T + O_RUNTIME_SECS, runtime);
        FleetTermCases.putU64(p, T + O_WALL_HWM, 1790000000L);
        FleetTermCases.putU32(p, T + O_WRITES, 41);
        FleetTermCases.putU64(p, T + O_EXT_UNTIL, EXT_UNTIL);
        FleetTermCases.putU32(p, T + O_EXT_RUNTIME_UNTIL, EXT_RUNTIME_UNTIL);
        FleetTermCases.putU32(p, T + O_TC_RUNTIME_BASE, 1000);
        for (int i = 0; i < 64; i++) {
            p[T + O_NONCE_RING + i] = (byte) (0xA0 + i);
        }
        return p;
    }

    static FleetEnrolment.Er read(byte[] p) {
        return FleetEnrolment.readSection(p, FleetTermCases.ROOTS);
    }

    /** A TC for FleetTermCases' ER unit, signed by the fleet owner, with this seq and mode. */
    static FleetTerm.Result tc(long seq, int mode, FleetEnrolment.Er er) {
        FleetTermCases.Tc t = new FleetTermCases.Tc();
        t.seq = seq;
        t.mode = mode;
        return t.verify(er);
    }

    /** True when a and b differ only inside the tail ranges [off, off + len) given in pairs. */
    static boolean equalOutside(byte[] a, byte[] b, int... ranges) {
        if (a == null || b == null || a.length != b.length) {
            return false;
        }
        for (int i = 0; i < a.length; i++) {
            boolean named = false;
            for (int k = 0; k < ranges.length; k += 2) {
                if (i >= T + ranges[k] && i < T + ranges[k] + ranges[k + 1]) {
                    named = true;
                }
            }
            if (!named && a[i] != b[i]) {
                return false;
            }
        }
        return true;
    }

    static boolean refused(Runnable r) {
        try {
            r.run();
            return false;
        } catch (IllegalArgumentException e) {
            return true;
        }
    }

    interface Case {
        void run();
    }

    static void guarded(String name, Case c) {
        try {
            c.run();
        } catch (RuntimeException e) {
            check(name + " threw " + e.getClass().getSimpleName(), false);
        }
    }

    public static void main(String[] args) {
        guarded("V1", FleetEvalCases::v1);
        guarded("V2", FleetEvalCases::v2);
        guarded("V3", FleetEvalCases::v3);
        guarded("V4", FleetEvalCases::v4);
        guarded("V5", FleetEvalCases::v5);
        guarded("V6", FleetEvalCases::v6);
        guarded("V7", FleetEvalCases::v7);
        guarded("V8", FleetEvalCases::v8);
        guarded("V9", FleetEvalCases::v9);
        if (fails != 0) {
            System.out.println("FleetEvalCases: " + fails + " FAIL");
            System.exit(1);
        }
        System.out.println("FleetEvalCases: all pass");
    }

    static void v1() {
        FleetEnrolment.Er er = read(payload(5, 3600, 0));
        check("V1 fixture: the ER reads ENROLLED, floor 5", er.status() == FleetEnrolment.Status.ENROLLED
                && er.seqFloor() == 5);
        FleetTerm.Result open = tc(6, FleetTerm.MODE_OPEN, er);
        FleetTerm.Result blocked = tc(6, FleetTerm.MODE_BLOCKED, er);
        FleetTerm.Result released = tc(6, FleetTerm.MODE_RELEASED, er);
        FleetTerm.Result equal = tc(5, FleetTerm.MODE_BLOCKED, er);
        FleetTermCases.Tc forged = new FleetTermCases.Tc();
        forged.seq = 6;
        forged.signer = FleetTermCases.RFC8032_TEST3_SEED;
        FleetTerm.Result badSig = forged.verify(er);
        check("V1 fixtures: three OK TCs at seq 6, one at seq 5, one BAD_SIG", open.ok() && blocked.ok()
                && released.ok() && equal.ok() && badSig.status() == FleetTerm.Status.BAD_SIG);

        for (FleetTerm.Result r : new FleetTerm.Result[] {null, open, badSig}) {
            check("V1 ABSENT is ABSENT whatever tc is",
                    FleetEval.outcome(FleetEval.TcRead.ABSENT, r, er) == FleetTail.TcOutcome.ABSENT);
            check("V1 UNREADABLE is UNREADABLE whatever tc is",
                    FleetEval.outcome(FleetEval.TcRead.UNREADABLE, r, er) == FleetTail.TcOutcome.UNREADABLE);
        }
        check("V1 PRESENT with a null tc is IGNORED",
                FleetEval.outcome(FleetEval.TcRead.PRESENT, null, er) == FleetTail.TcOutcome.IGNORED);
        check("V1 PRESENT with a BAD_SIG tc is IGNORED",
                FleetEval.outcome(FleetEval.TcRead.PRESENT, badSig, er) == FleetTail.TcOutcome.IGNORED);
        check("V1 an OK tc with seq == floor is ROLLBACK",
                FleetEval.outcome(FleetEval.TcRead.PRESENT, equal, er) == FleetTail.TcOutcome.ROLLBACK);
        check("V1 seq above, mode open is VERIFIED_OPEN",
                FleetEval.outcome(FleetEval.TcRead.PRESENT, open, er) == FleetTail.TcOutcome.VERIFIED_OPEN);
        check("V1 seq above, mode blocked is VERIFIED_BLOCKED",
                FleetEval.outcome(FleetEval.TcRead.PRESENT, blocked, er) == FleetTail.TcOutcome.VERIFIED_BLOCKED);
        check("V1 seq above, mode released is VERIFIED_RELEASED",
                FleetEval.outcome(FleetEval.TcRead.PRESENT, released, er) == FleetTail.TcOutcome.VERIFIED_RELEASED);
    }

    static void v2() {
        byte[] p = payload(5, 3600, 0x01);
        FleetEnrolment.Er er = read(p);
        check("V2 fixture: the latch reads set", er.blocked());
        FleetTermCases.Tc forged = new FleetTermCases.Tc();
        forged.seq = 9;
        forged.signer = FleetTermCases.RFC8032_TEST3_SEED;
        FleetTerm.Result equal = tc(5, FleetTerm.MODE_OPEN, er);

        FleetEval.Step s = FleetEval.steps7to10(p, er, FleetEval.TcRead.ABSENT, null, 7200);
        check("V2 latched + ABSENT -> BLOCKED, no write", s.next() == FleetEval.Next.BLOCKED && s.write() == null
                && s.outcome() == FleetTail.TcOutcome.ABSENT);
        s = FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT, forged.verify(er), 7200);
        check("V2 latched + IGNORED (a forged TC) -> BLOCKED, no write", s.next() == FleetEval.Next.BLOCKED
                && s.write() == null && s.outcome() == FleetTail.TcOutcome.IGNORED);
        s = FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT, null, 7200);
        check("V2 latched + IGNORED (no result) -> BLOCKED, no write", s.next() == FleetEval.Next.BLOCKED
                && s.write() == null);
        s = FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT, equal, 7200);
        check("V2 latched + ROLLBACK (a mode-open TC at the floor) -> BLOCKED, no write",
                s.next() == FleetEval.Next.BLOCKED && s.write() == null
                && s.outcome() == FleetTail.TcOutcome.ROLLBACK);
        s = FleetEval.steps7to10(p, er, FleetEval.TcRead.UNREADABLE, null, 7200);
        check("V2 latched + UNREADABLE -> UNREADABLE, never BLOCKED, no write",
                s.next() == FleetEval.Next.UNREADABLE && s.write() == null
                && s.outcome() == FleetTail.TcOutcome.UNREADABLE);
    }

    static void v3() {
        byte[] p = payload(5, 3600, 0);
        FleetEnrolment.Er er = read(p);
        FleetTermCases.Tc forged = new FleetTermCases.Tc();
        forged.seq = 9;
        forged.signer = FleetTermCases.RFC8032_TEST3_SEED;

        FleetEval.Step s = FleetEval.steps7to10(p, er, FleetEval.TcRead.ABSENT, null, 7200);
        check("V3 unlatched + ABSENT -> NO_TC, no write", s.next() == FleetEval.Next.NO_TC && s.write() == null);
        s = FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT, forged.verify(er), 7200);
        check("V3 unlatched + IGNORED -> UNCHANGED, no write", s.next() == FleetEval.Next.UNCHANGED
                && s.write() == null);
        s = FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT, tc(5, FleetTerm.MODE_BLOCKED, er), 7200);
        check("V3 unlatched + ROLLBACK -> UNCHANGED, no write", s.next() == FleetEval.Next.UNCHANGED
                && s.write() == null && s.outcome() == FleetTail.TcOutcome.ROLLBACK);
        s = FleetEval.steps7to10(p, er, FleetEval.TcRead.UNREADABLE, null, 7200);
        check("V3 unlatched + UNREADABLE -> UNREADABLE, no write", s.next() == FleetEval.Next.UNREADABLE
                && s.write() == null);
    }

    /** V4's step: an unlatched VERIFIED_BLOCKED seq 9 over floor 5 at r 7200. V8 re-reads its write. */
    static byte[] v4Write() {
        byte[] p = payload(5, 3600, 0x80);
        FleetEnrolment.Er er = read(p);
        FleetEval.Step s = FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT, tc(9, FleetTerm.MODE_BLOCKED, er),
                7200);
        return s.next() == FleetEval.Next.BLOCKED ? s.write() : null;
    }

    static void v4() {
        byte[] p = payload(5, 3600, 0x80);
        byte[] before = p.clone();
        FleetEnrolment.Er er = read(p);
        check("V4 fixture: unlatched, floor 5, WRITES 41, the extension set", !er.blocked() && er.seqFloor() == 5
                && er.writes() == 41 && er.extUntil() == EXT_UNTIL && er.extRuntimeUntil() == EXT_RUNTIME_UNTIL);
        FleetEval.Step s = FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT, tc(9, FleetTerm.MODE_BLOCKED, er),
                7200);
        check("V4 VERIFIED_BLOCKED -> BLOCKED", s.next() == FleetEval.Next.BLOCKED
                && s.outcome() == FleetTail.TcOutcome.VERIFIED_BLOCKED);
        check("V4 the input payload is not changed", Arrays.equals(p, before));
        byte[] w = s.write();
        check("V4 one write", w != null);
        if (w == null) {
            return;
        }
        w[0] ^= 0x7F;
        check("V4 write() is a copy", s.write()[0] == before[0]);
        w = s.write();
        FleetEnrolment.Er n = read(w);
        check("V4 the write reads ENROLLED", n.status() == FleetEnrolment.Status.ENROLLED);
        check("V4 the latch is set", n.blocked());
        check("V4 FLAGS keeps bit 7", (w[T + O_FLAGS] & 0xFF) == 0x81);
        check("V4 seqFloor 9", n.seqFloor() == 9);
        check("V4 tcRuntimeBase 7200", n.tcRuntimeBase() == 7200);
        check("V4 runtimeSecs 7200", n.runtimeSecs() == 7200);
        check("V4 the extension is kept", n.extUntil() == EXT_UNTIL && n.extRuntimeUntil() == EXT_RUNTIME_UNTIL);
        check("V4 WRITES + 1 exactly (41 -> 42)", n.writes() == 42);
        check("V4 every other byte is equal", equalOutside(before, w, O_FLAGS, 1, O_SEQ_FLOOR, 4,
                O_RUNTIME_SECS, 4, O_WRITES, 4, O_TC_RUNTIME_BASE, 4));
    }

    static void v5() {
        byte[] p = payload(9, 7200, 0x01);
        FleetEnrolment.Er er = read(p);
        FleetEval.Step s = FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT,
                tc(12, FleetTerm.MODE_BLOCKED, er), 8000);
        check("V5 latched + a higher VERIFIED_BLOCKED -> BLOCKED with a write", s.next() == FleetEval.Next.BLOCKED
                && s.outcome() == FleetTail.TcOutcome.VERIFIED_BLOCKED && s.write() != null);
        if (s.write() == null) {
            return;
        }
        FleetEnrolment.Er n = read(s.write());
        check("V5 the floor advances to 12, the latch stays set, WRITES + 1", n.seqFloor() == 12 && n.blocked()
                && n.writes() == 42 && n.runtimeSecs() == 8000 && n.tcRuntimeBase() == 8000);
    }

    static void v6() {
        for (int flags : new int[] {0x81, 0x80}) {
            String l = (flags & 1) != 0 ? "latched" : "unlatched";
            byte[] p = payload(5, 3600, flags);
            byte[] before = p.clone();
            FleetEnrolment.Er er = read(p);
            FleetEval.Step s = FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT,
                    tc(9, FleetTerm.MODE_OPEN, er), 7200);
            check("V6 " + l + " VERIFIED_OPEN -> TERM with one write", s.next() == FleetEval.Next.TERM
                    && s.outcome() == FleetTail.TcOutcome.VERIFIED_OPEN && s.write() != null);
            if (s.write() == null) {
                continue;
            }
            byte[] w = s.write();
            FleetEnrolment.Er n = read(w);
            check("V6 " + l + ": the latch is clear after, FLAGS keeps bit 7", !n.blocked()
                    && (w[T + O_FLAGS] & 0xFF) == 0x80);
            check("V6 " + l + ": floor 9, R 7200 stored twice, WRITES + 1", n.seqFloor() == 9
                    && n.runtimeSecs() == 7200 && n.tcRuntimeBase() == 7200 && n.writes() == 42);
            check("V6 " + l + ": extUntil 0 and extRuntimeUntil 0", n.extUntil() == 0 && n.extRuntimeUntil() == 0);
            check("V6 " + l + ": every other byte is equal", equalOutside(before, w, O_FLAGS, 1, O_SEQ_FLOOR, 4,
                    O_RUNTIME_SECS, 4, O_WRITES, 4, O_EXT_UNTIL, 8, O_EXT_RUNTIME_UNTIL, 4, O_TC_RUNTIME_BASE, 4));
        }
    }

    static void v7() {
        for (int flags : new int[] {0x00, 0x01}) {
            byte[] p = payload(5, 3600, flags);
            FleetEnrolment.Er er = read(p);
            FleetEval.Step s = FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT,
                    tc(9, FleetTerm.MODE_RELEASED, er), 7200);
            check("V7 VERIFIED_RELEASED (FLAGS " + flags + ") -> RELEASED, the write is releasedPayload() alone",
                    s.next() == FleetEval.Next.RELEASED && s.outcome() == FleetTail.TcOutcome.VERIFIED_RELEASED
                    && Arrays.equals(s.write(), FleetEnrolment.releasedPayload()));
        }
    }

    static void v8() {
        byte[] w = v4Write();
        check("V8 V4 wrote a payload", w != null);
        if (w == null) {
            return;
        }
        FleetEnrolment.Er er = read(w);
        FleetEval.Step s = FleetEval.steps7to10(w, er, FleetEval.TcRead.PRESENT,
                tc(9, FleetTerm.MODE_BLOCKED, er), 9000);
        check("V8 the same TC re-read is a ROLLBACK -> BLOCKED, no write", s.next() == FleetEval.Next.BLOCKED
                && s.outcome() == FleetTail.TcOutcome.ROLLBACK && s.write() == null);
        s = FleetEval.steps7to10(w, er, FleetEval.TcRead.ABSENT, null, 9000);
        check("V8 after a factory reset (no TC) -> BLOCKED, not NO_TC, no write",
                s.next() == FleetEval.Next.BLOCKED && s.outcome() == FleetTail.TcOutcome.ABSENT
                && s.write() == null);
    }

    static void v9() {
        byte[] p = payload(5, 9000, 0);
        FleetEnrolment.Er er = read(p);
        check("V9 r 7200 below the stored RUNTIME_SECS 9000 is refused",
                refused(() -> FleetTail.accept(p, er, 9, 7200, FleetTail.Action.SET, false)));
        check("V9 the evaluator passes that refusal on",
                refused(() -> FleetEval.steps7to10(p, er, FleetEval.TcRead.PRESENT,
                        tc(9, FleetTerm.MODE_BLOCKED, er), 7200)));
        check("V9 seq equal to the floor is refused",
                refused(() -> FleetTail.accept(p, er, 5, 9000, FleetTail.Action.SET, false)));
        check("V9 seq below the floor is refused",
                refused(() -> FleetTail.accept(p, er, 4, 9000, FleetTail.Action.SET, false)));
        check("V9 r above a u32 is refused",
                refused(() -> FleetTail.accept(p, er, 9, 0x100000000L, FleetTail.Action.SET, false)));
        check("V9 seq above a u32 is refused",
                refused(() -> FleetTail.accept(p, er, 0x100000000L, 9000, FleetTail.Action.SET, false)));
        check("V9 a null latch action is refused",
                refused(() -> FleetTail.accept(p, er, 9, 9000, null, false)));
        FleetEnrolment.Er rel = read(FleetEnrolment.releasedPayload());
        check("V9 fixture: the released record reads RELEASED", rel.status() == FleetEnrolment.Status.RELEASED);
        check("V9 accept refuses a non-ENROLLED er",
                refused(() -> FleetTail.accept(p, rel, 9, 9000, FleetTail.Action.SET, false)));
        check("V9 steps7to10 refuses a non-ENROLLED er",
                refused(() -> FleetEval.steps7to10(p, rel, FleetEval.TcRead.ABSENT, null, 9000)));
        check("V9 steps7to10 refuses a null er",
                refused(() -> FleetEval.steps7to10(p, null, FleetEval.TcRead.ABSENT, null, 9000)));
        byte[] w = FleetTail.accept(p, er, 9, 9000, FleetTail.Action.NONE, false);
        FleetEnrolment.Er n = read(w);
        check("V9 r equal to the stored RUNTIME_SECS is accepted", n.seqFloor() == 9 && n.runtimeSecs() == 9000
                && n.tcRuntimeBase() == 9000 && !n.blocked());
        byte[] sat = payload(5, 9000, 0);
        FleetTermCases.putU32(sat, T + O_WRITES, 0xFFFFFFFFL);
        n = read(FleetTail.accept(sat, read(sat), 6, 9000, FleetTail.Action.NONE, false));
        check("V9 WRITES saturates at 0xFFFFFFFF", n.writes() == 0xFFFFFFFFL);
    }
}
