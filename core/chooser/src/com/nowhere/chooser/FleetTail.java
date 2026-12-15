package com.nowhere.chooser;

import java.util.Arrays;

/**
 * The writer of the ER payload's mutable tail and the pure rules of the {@code blocked} latch (NWP-20261229-17).
 *
 * <p>Decisions: docs/product-decisions.md 2026-10-20 ("nineteen recommendations accepted (second set) -- the fleet
 * ER's runtime ceiling is `ceiling_runtime_h` ...", dn-1026 #2: a latched BLOCKED is cleared by a higher operator TC
 * with mode open, or by handback re-enrolment), 2026-10-22 ("seventy-two recommendations accepted, and three more
 * answers ...", #21: the spoken unblock code still lifts it while the TC's recoverable is set) and 2026-12-10 ("the
 * fleet's signed objects take the byte formats docs/fleet-signed-objects.md proposes, with its nineteen
 * recommendations", F18, F19, F21: the tail layout). Design: docs/fleet-lock-design.md section 3.3 steps 6a to 11
 * (and the paragraph "Struck lines in the block above"), 3.2 T8, T9, T13 and T14, 5.2 (the unblock clear) and 2.4
 * (a signed body is never re-serialised). Format: docs/fleet-signed-objects.md section 3.2 (PREAMBLE, BODY, SIG and
 * the 116-byte TAIL; FLAGS bit 0 is the latch).
 *
 * <p>Nothing calls this yet. FleetEval (NWP-20261230-14) maps a read TC to its outcome and returns the one write that
 * steps 9 and 10 make, through {@link #accept}; the caller that reads the PDB and the TC, and FleetStore's
 * PersistentDataBlockManager write, are later slices. Every writer takes the raw section 0x0001 payload and the
 * {@link FleetEnrolment.Er} that {@link FleetEnrolment#readSection} returned for that payload. It copies every byte,
 * changes only the named tail fields, and adds 1 to WRITES. A writer returns null when nothing changes, so the caller
 * makes no PDB write; accept() refuses instead, because only an advancing TC reaches it. Nothing here logs or prints a
 * byte.
 */
final class FleetTail {

    /** The tail's length (docs/fleet-signed-objects.md section 3.2). */
    static final int TAIL_LEN = 116;
    /** Tail offset of FLAGS, a u8; bit 0 is the latch. */
    static final int FLAGS = 0;
    /** Tail offset of SEQ_FLOOR, a u32. */
    static final int SEQ_FLOOR = 4;
    /** Tail offset of RUNTIME_SECS, a u32: witness B, the accrued runtime, which only grows; its last stored value
     *  (docs/fleet-lock-design.md 5.3), checkpointed by FleetRuntime. */
    static final int RUNTIME_SECS = 12;
    /** Tail offset of WALL_HWM, a u64: the wall clock's high-water mark. */
    static final int WALL_HWM = 16;
    /** Tail offset of HWM_RUNTIME, a u32: RUNTIME_SECS when WALL_HWM was written. */
    static final int HWM_RUNTIME = 24;
    /** Tail offset of UNLOCK_COUNTER, a u32: the last redeemed NWU code's counter. */
    static final int UNLOCK_COUNTER = 28;
    /** Tail offset of WRITES, a u32. */
    static final int WRITES = 32;
    /** Tail offset of EXT_UNTIL, a u64: the calendar end that redeemed extends give (Unix seconds; 0 = no extension). */
    static final int EXT_UNTIL = 36;
    /** Tail offset of EXT_RUNTIME_UNTIL, a u32: the runtime end that redeemed extends give (0 = no extension). */
    static final int EXT_RUNTIME_UNTIL = 44;
    /** Tail offset of TC_RUNTIME_BASE, a u32. */
    static final int TC_RUNTIME_BASE = 48;
    /** The largest u32. */
    static final long U32_MAX = 0xFFFFFFFFL;

    private static final int P_BODYLEN = 2;
    private static final int P_BODY = 4;
    private static final int SIG_LEN = 64;
    private static final int BLOCKED_BIT = 0x01;

    private FleetTail() {
    }

    /** What the evaluator found for the TC at steps 7 to 9 of section 3.3. */
    enum TcOutcome {
        /** Step 7: cleanly absent. After a factory reset there is no TC. */
        ABSENT,
        /** Step 7: unreadable (EACCES, short read, exception). A read error never locks. */
        UNREADABLE,
        /** Step 8: a check failed, so the TC is ignored. */
        IGNORED,
        /** Step 9: seq is not above SEQ_FLOOR, so the TC is ignored as a rollback. */
        ROLLBACK,
        /** Steps 8 and 9 passed; mode open. */
        VERIFIED_OPEN,
        /** Steps 8 and 9 passed; mode blocked. */
        VERIFIED_BLOCKED,
        /** Steps 8 and 9 passed; mode released. */
        VERIFIED_RELEASED
    }

    /** latchedVerdict()'s answer. */
    enum Verdict {
        /** Step 6a: the latch makes the verdict BLOCKED. */
        BLOCKED,
        /** The latch does not decide the verdict; the other steps do. */
        NOT_BY_LATCH
    }

    /** step10()'s answer: the latch write that step 10 makes. */
    enum Action {
        /** Set FLAGS bit 0 (one PDB write). */
        SET,
        /** Clear FLAGS bit 0 (one PDB write). */
        CLEAR,
        /** No latch write. */
        NONE
    }

    /**
     * The payload with FLAGS bit 0 set and WRITES + 1, or null when the bit is already set (step 10: "if not set").
     *
     * @throws IllegalArgumentException when er is not ENROLLED or the payload is not the one er was read from
     */
    static byte[] setLatch(byte[] payload, FleetEnrolment.Er er) {
        int t = tailStart(payload, er);
        if ((payload[t + FLAGS] & BLOCKED_BIT) != 0) {
            return null;
        }
        byte[] out = payload.clone();
        out[t + FLAGS] = (byte) (out[t + FLAGS] | 0x01);
        bumpWrites(out, t);
        return out;
    }

    /**
     * The payload with FLAGS bit 0 clear and WRITES + 1, or null when the bit is already clear. The other FLAGS bits
     * are kept as read.
     *
     * @throws IllegalArgumentException when er is not ENROLLED or the payload is not the one er was read from
     */
    static byte[] clearLatch(byte[] payload, FleetEnrolment.Er er) {
        int t = tailStart(payload, er);
        if ((payload[t + FLAGS] & BLOCKED_BIT) == 0) {
            return null;
        }
        byte[] out = payload.clone();
        out[t + FLAGS] = (byte) (out[t + FLAGS] & ~BLOCKED_BIT);
        bumpWrites(out, t);
        return out;
    }

    /**
     * Step 9's "advance seq_floor (one PDB write)": the payload with SEQ_FLOOR = seq, TC_RUNTIME_BASE = runtimeBase
     * (the RUNTIME_SECS value when the TC was accepted; the TC's budget runs from it, docs/fleet-signed-objects.md
     * section 3.2, answer 12) and WRITES + 1, in one write. Null unless seq is above the payload's SEQ_FLOOR: a
     * re-read of the installed TC does not move the floor and does not change TC_RUNTIME_BASE.
     *
     * @throws IllegalArgumentException when er is not ENROLLED, the payload is not the one er was read from, or seq
     *     or runtimeBase does not fit a u32
     */
    static byte[] advanceFloor(byte[] payload, FleetEnrolment.Er er, long seq, long runtimeBase) {
        int t = tailStart(payload, er);
        if (seq < 0 || seq > U32_MAX || runtimeBase < 0 || runtimeBase > U32_MAX) {
            throw new IllegalArgumentException("seq and runtimeBase must each fit a u32");
        }
        if (seq <= u32(payload, t + SEQ_FLOOR)) {
            return null;
        }
        byte[] out = payload.clone();
        putU32(out, t + SEQ_FLOOR, seq);
        putU32(out, t + TC_RUNTIME_BASE, runtimeBase);
        bumpWrites(out, t);
        return out;
    }

    /**
     * Steps 9 and 10 in ONE write (NWP-20261230-14): the payload with SEQ_FLOOR = seq, TC_RUNTIME_BASE = r and
     * RUNTIME_SECS = r (docs/fleet-signed-objects.md section 3.2, answer 12: each tail write stores R, and the TC's
     * budget runs from the R at which the floor moved), FLAGS bit 0 set (SET), cleared (CLEAR) or kept (NONE) with
     * every other FLAGS bit kept, and WRITES + 1 once. When modeOpen, EXT_UNTIL and EXT_RUNTIME_UNTIL become 0
     * (section 3.5 step 5: a mode-open TC ends an extension); a blocked TC keeps them.
     *
     * <p>Why one write: a power loss between a floor write and a latch write keeps the advanced floor without the
     * latch. The same blocked TC re-read is then a ROLLBACK, which {@link #step10} can never latch, and a factory reset
     * (no TC) then reads LAPSED, not BLOCKED (docs/fleet-lock-design.md section 3.3, T8, T14).
     *
     * @throws IllegalArgumentException when er is not ENROLLED, the payload is not the one er was read from, latch is
     *     null, seq or r does not fit a u32, seq is not above SEQ_FLOOR, or r is below the stored RUNTIME_SECS
     *     (witness B only accrues, docs/fleet-lock-design.md section 5.3)
     */
    static byte[] accept(byte[] payload, FleetEnrolment.Er er, long seq, long r, Action latch, boolean modeOpen) {
        int t = tailStart(payload, er);
        if (latch == null) {
            throw new IllegalArgumentException("no latch action");
        }
        if (seq < 0 || seq > U32_MAX || r < 0 || r > U32_MAX) {
            throw new IllegalArgumentException("seq and r must each fit a u32");
        }
        long floor = u32(payload, t + SEQ_FLOOR);
        if (!(seq > floor)) {
            throw new IllegalArgumentException("only a seq above SEQ_FLOOR is accepted");
        }
        if (r < u32(payload, t + RUNTIME_SECS)) {
            throw new IllegalArgumentException("r is below the stored RUNTIME_SECS");
        }
        byte[] out = payload.clone();
        int flags = out[t + FLAGS] & 0xFF;
        if (latch == Action.SET) {
            flags |= BLOCKED_BIT;
        } else if (latch == Action.CLEAR) {
            flags &= ~BLOCKED_BIT;
        }
        out[t + FLAGS] = (byte) flags;
        putU32(out, t + SEQ_FLOOR, seq);
        putU32(out, t + RUNTIME_SECS, r);
        putU32(out, t + TC_RUNTIME_BASE, r);
        if (modeOpen) {
            putU64(out, t + EXT_UNTIL, 0L);
            putU32(out, t + EXT_RUNTIME_UNTIL, 0L);
        }
        bumpWrites(out, t); // once: steps 9 and 10 are one write
        return out;
    }

    /**
     * A redeemed extend of {@code hours} hours (an NWU code or an NWG grant of class extend):
     * docs/fleet-signed-objects.md section 3.5, "How a term renewal relates to NWU extend" steps 3 and 4, and "The
     * budget arithmetic" (answer 12, docs/product-decisions.md 2026-12-10). The payload with, in one PDB write
     * (step 3): EXT_RUNTIME_UNTIL = max(old, r + hours x 3600), computed in 64 bits and stored as 0xFFFFFFFF above it;
     * EXT_UNTIL = max(old, t + hours x 3600); UNLOCK_COUNTER = counter; RUNTIME_SECS = r; and WRITES + 1. The term then
     * ends at {@link #termEnd} of the TC's NOT_AFTER and EXT_UNTIL (step 4). Never null: the counter always moves
     * past the redeemed code (docs/fleet-lock-design.md section 5.2).
     *
     * <p>{@code r} is the live value of witness B (section 5.3). {@code t} is the caller's choice: the wall clock when
     * it is inside the clock band of section 5.3, otherwise {@link #lowestTrueTime}. This method does not decide which.
     * A verified TC with a higher SEQ and mode open zeroes the extension (step 5); that is the evaluator's write, not
     * this one.
     *
     * @throws IllegalArgumentException when er is not ENROLLED, the payload is not the one er was read from, hours is
     *     not 24, 72, 168 or 720, counter is not above the payload's UNLOCK_COUNTER or does not fit a u32, r is below
     *     the payload's RUNTIME_SECS or does not fit a u32, or t is negative
     */
    static byte[] extend(byte[] payload, FleetEnrolment.Er er, int hours, long r, long t, long counter) {
        int ts = tailStart(payload, er);
        if (hours != 24 && hours != 72 && hours != 168 && hours != 720) {
            throw new IllegalArgumentException("an extend is 24, 72, 168 or 720 hours");
        }
        if (counter < 0 || counter > U32_MAX || counter <= u32(payload, ts + UNLOCK_COUNTER)) {
            throw new IllegalArgumentException("the counter must fit a u32 and be above UNLOCK_COUNTER");
        }
        if (r < 0 || r > U32_MAX || r < u32(payload, ts + RUNTIME_SECS)) {
            throw new IllegalArgumentException("r must fit a u32 and be at least RUNTIME_SECS");
        }
        if (t < 0) {
            throw new IllegalArgumentException("t must not be negative");
        }
        long span = hours * 3600L;
        long extRt = Math.max(u32(payload, ts + EXT_RUNTIME_UNTIL), r + span);
        long extCal = Math.max(u64(payload, ts + EXT_UNTIL), t + span);
        byte[] out = payload.clone();
        putU32(out, ts + EXT_RUNTIME_UNTIL, Math.min(extRt, U32_MAX));
        putU64(out, ts + EXT_UNTIL, extCal);
        putU32(out, ts + UNLOCK_COUNTER, counter);
        putU32(out, ts + RUNTIME_SECS, r);
        bumpWrites(out, ts);
        return out;
    }

    /**
     * The clock band's lowest true time at runtime r: WALL_HWM + (r - HWM_RUNTIME) (docs/fleet-signed-objects.md
     * section 3.5, "The calendar part of the same extend"). The caller passes it to {@link #extend} as t when the wall
     * clock is outside the band. Whether it is inside is the evaluator's (section 5.3's slack needs a reboot count
     * that the tail does not hold).
     *
     * @throws IllegalArgumentException when er is not ENROLLED or r is below its HWM_RUNTIME
     */
    static long lowestTrueTime(FleetEnrolment.Er er, long r) {
        if (er == null || er.status() != FleetEnrolment.Status.ENROLLED) {
            throw new IllegalArgumentException("only an ENROLLED record has a clock band");
        }
        long hwmRt = er.hwmRuntime();
        if (r < hwmRt) {
            throw new IllegalArgumentException("r is below HWM_RUNTIME");
        }
        return er.wallHwm() + (r - hwmRt);
    }

    /** Step 4 of section 3.5: the term ends at the later of the TC's NOT_AFTER and EXT_UNTIL. */
    static long termEnd(long notAfter, long extUntil) {
        return Math.max(notAfter, extUntil);
    }

    /**
     * The remaining budget in seconds of runtime at r (section 3.5, "The budget arithmetic", answer 12), or -1 when
     * the TC's budget is unlimited (BUDGET_SECS 0: ext_left is not read, so an extend never limits it). Otherwise
     * max(tc_left, ext_left), with tc_left = max(0, TC_RUNTIME_BASE + BUDGET_SECS - r) and ext_left =
     * max(0, EXT_RUNTIME_UNTIL - r) (EXT_RUNTIME_UNTIL 0 gives 0), all in 64 bits.
     */
    static long remainingBudget(long budgetSecs, long tcRuntimeBase, long extRuntimeUntil, long r) {
        if (budgetSecs == 0) {
            return -1;
        }
        long tcLeft = Math.max(0, tcRuntimeBase + budgetSecs - r);
        long extLeft = extRuntimeUntil == 0 ? 0 : Math.max(0, extRuntimeUntil - r);
        return Math.max(tcLeft, extLeft);
    }

    /** True only when {@link #remainingBudget} is 0; an unlimited budget is never exhausted. */
    static boolean budgetExhausted(long budgetSecs, long tcRuntimeBase, long extRuntimeUntil, long r) {
        return remainingBudget(budgetSecs, tcRuntimeBase, extRuntimeUntil, r) == 0;
    }

    /**
     * Witness B's checkpoint (docs/fleet-lock-design.md section 5.3, NWP-20261230-18): the payload with RUNTIME_SECS =
     * r (FleetRuntime.r()) and WRITES + 1, in one write. Null unless r is above the payload's RUNTIME_SECS: a
     * checkpoint never lowers R, so a stale accumulator cannot return budget.
     *
     * @throws IllegalArgumentException when er is not ENROLLED, the payload is not the one er was read from, or r does
     *     not fit a u32
     */
    static byte[] checkpoint(byte[] payload, FleetEnrolment.Er er, long r) {
        int t = tailStart(payload, er);
        if (r < 0 || r > U32_MAX) {
            throw new IllegalArgumentException("r must fit a u32");
        }
        if (r <= u32(payload, t + RUNTIME_SECS)) {
            return null;
        }
        byte[] out = payload.clone();
        putU32(out, t + RUNTIME_SECS, r);
        bumpWrites(out, t);
        return out;
    }

    /**
     * The container with payload as its section 0x0001. PdbContainer.replace keeps every other section byte for byte
     * (the owner slot 0x0004 and unknown types included). The PersistentDataBlockManager write is FleetStore's.
     *
     * @throws IllegalArgumentException when payload is null or does not fit
     * @throws IllegalStateException when pdb holds a duplicate section type
     */
    static byte[] pdbWith(byte[] pdb, byte[] payload) {
        PdbContainer.Section s = new PdbContainer.Section(PdbContainer.STYPE_FLEET_ER, payload);
        return PdbContainer.replace(pdb, s);
    }

    /**
     * Step 6a. BLOCKED when the latch is set and the TC is cleanly absent (step 7) or ignored (steps 8 and 9). An
     * unreadable TC never locks here (step 7's unreadable arm does not change). A verified TC goes on to step 10.
     * Steps 5 and 6 (a release and the ceiling) run before this, so a release overrides the latch (T9 (2)).
     */
    static Verdict latchedVerdict(boolean latched, TcOutcome o) {
        requireOutcome(o);
        if (!latched) {
            return Verdict.NOT_BY_LATCH;
        }
        switch (o) {
            case ABSENT:
            case IGNORED:
            case ROLLBACK:
                return Verdict.BLOCKED;
            default:
                return Verdict.NOT_BY_LATCH;
        }
    }

    /**
     * Step 10's latch write: SET on mode blocked when the latch is clear, CLEAR on mode open when it is set, else
     * NONE. Only a verified TC whose seq advanced SEQ_FLOOR at step 9 reaches step 10. So a re-read of the installed
     * blocked TC is a ROLLBACK and cannot set a latch that the unblock code cleared (section 5.2). Mode released
     * writes the released record instead, which carries no latch.
     */
    static Action step10(boolean latched, TcOutcome o) {
        requireOutcome(o);
        if (o == TcOutcome.VERIFIED_BLOCKED && !latched) {
            return Action.SET;
        }
        if (o == TcOutcome.VERIFIED_OPEN && latched) {
            return Action.CLEAR;
        }
        return Action.NONE;
    }

    /**
     * Section 5.2 and T9 (3): a redeemed unblock code clears the latch (one PDB write) only when the latch is set and
     * the installed TC's recoverable is set. After a factory reset there is no TC, so it is false.
     */
    static boolean unblockClears(boolean latched, boolean tcInstalledAndRecoverable) {
        return latched && tcInstalledAndRecoverable;
    }

    /**
     * The tail's start in payload, 4 + BODYLEN + 64, after the checks that make a write safe: er is ENROLLED, the
     * payload frames as an enrolled payload, and its BODY equals er.body(). Never writes over bytes not verified.
     */
    private static int tailStart(byte[] payload, FleetEnrolment.Er er) {
        if (er == null || er.status() != FleetEnrolment.Status.ENROLLED) {
            throw new IllegalArgumentException("only an ENROLLED record has a tail to write");
        }
        if (payload == null || payload.length < P_BODY || (payload[0] & 0xFF) != FleetEnrolment.STATE_ENROLLED
                || (payload[1] & 0xFF) != 1) {
            throw new IllegalArgumentException("not an enrolled payload");
        }
        int bodyLen = ((payload[P_BODYLEN] & 0xFF) << 8) | (payload[P_BODYLEN + 1] & 0xFF);
        if (payload.length != P_BODY + bodyLen + SIG_LEN + TAIL_LEN) {
            throw new IllegalArgumentException("the payload does not frame");
        }
        if (!Arrays.equals(Arrays.copyOfRange(payload, P_BODY, P_BODY + bodyLen), er.body())) {
            throw new IllegalArgumentException("the payload's body is not the verified body");
        }
        return P_BODY + bodyLen + SIG_LEN;
    }

    /** WRITES + 1, saturating at 0xFFFFFFFF, never wrapping. */
    private static void bumpWrites(byte[] p, int t) {
        long w = u32(p, t + WRITES);
        if (w < U32_MAX) {
            w++;
        }
        putU32(p, t + WRITES, w);
    }

    private static void requireOutcome(TcOutcome o) {
        if (o == null) {
            throw new IllegalArgumentException("no TC outcome");
        }
    }

    private static long u32(byte[] b, int off) {
        return ((long) (b[off] & 0xFF) << 24) | ((b[off + 1] & 0xFF) << 16) | ((b[off + 2] & 0xFF) << 8)
                | (b[off + 3] & 0xFF);
    }

    private static void putU32(byte[] b, int off, long v) {
        b[off] = (byte) (v >>> 24);
        b[off + 1] = (byte) (v >>> 16);
        b[off + 2] = (byte) (v >>> 8);
        b[off + 3] = (byte) v;
    }

    private static void putU64(byte[] b, int off, long v) {
        putU32(b, off, v >>> 32);
        putU32(b, off + 4, v & U32_MAX);
    }

    private static long u64(byte[] b, int off) {
        return (u32(b, off) << 32) | u32(b, off + 4);
    }
}
