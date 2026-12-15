package com.nowhere.chooser;

/**
 * The pure middle of the fleet evaluator, steps 7 to 10 of docs/fleet-lock-design.md section 3.3 (NWP-20261230-14).
 *
 * <p>Decisions: docs/product-decisions.md 2026-10-20 ("nineteen recommendations accepted (second set) -- the fleet
 * ER's runtime ceiling is `ceiling_runtime_h` ...", dn-1026 #1 and #2: a verified mode-blocked TC latches BLOCKED in
 * the PDB, and only a higher mode-open TC or handback re-enrolment clears it), 2026-10-22 ("seventy-two
 * recommendations accepted, and three more answers ...", #21) and 2026-12-10 ("the fleet's signed objects take the
 * byte formats docs/fleet-signed-objects.md proposes, with its nineteen recommendations", F18 and answer 12: each tail
 * write stores R as RUNTIME_SECS, and TC_RUNTIME_BASE = R when the floor moves). Design: docs/fleet-lock-design.md
 * section 3.3 steps 6a to 10, the paragraph "Struck lines in the block above" and the paragraph after it (steps 9 and
 * 10 land in one PDB write), and section 3.2 T8, T9 and T14. Format: docs/fleet-signed-objects.md sections 3.2 and 3.5.
 *
 * <p>Nothing calls this yet. Steps 1 to 6 (the PDB read, a release, the ceiling), reading the TC file, step 11 (the
 * clock and the budget), the /data marker and FleetStore's PDB write are the caller's. This class classifies a TC that
 * the caller read with {@link FleetTerm#verify}, applies {@link FleetTail}'s latch rules, and returns the single PDB
 * write that steps 9 and 10 make, or none. It reads no file, holds no state and logs nothing.
 */
final class FleetEval {

    private FleetEval() {
    }

    /** Step 7's three outcomes of reading the TC file. Reading the file is the caller's. */
    enum TcRead {
        /** Cleanly absent (ENOENT). After a factory reset there is no TC. */
        ABSENT,
        /** Unreadable (EACCES, a short read, an exception). A read error never locks. */
        UNREADABLE,
        /** Read; its result comes from FleetTerm.verify. */
        PRESENT
    }

    /** What the caller does next. */
    enum Next {
        /** The verdict is BLOCKED: by the latch (step 6a) or by a verified mode-blocked TC (step 10). */
        BLOCKED,
        /** A verified mode-released TC: the write is the released record. */
        RELEASED,
        /** A verified mode-open TC: the caller goes on to step 11 (the clock and the budget). */
        TERM,
        /** No TC and no latch: POST_RESET_GRACE or LAPSED, which needs the caller's /data marker. */
        NO_TC,
        /** The TC was unreadable: the caller keeps its last verdict, else OPEN. Never BLOCKED by the latch. */
        UNREADABLE,
        /** The TC was ignored (a failed check or a rollback) and no latch is set: the caller's verdict stands. */
        UNCHANGED
    }

    /** steps7to10's answer. */
    static final class Step {
        private final Next next;
        private final FleetTail.TcOutcome outcome;
        private final byte[] write;

        Step(Next next, FleetTail.TcOutcome outcome, byte[] write) {
            this.next = next;
            this.outcome = outcome;
            this.write = write == null ? null : write.clone();
        }

        Next next() {
            return next;
        }

        FleetTail.TcOutcome outcome() {
            return outcome;
        }

        /** A copy of the new section 0x0001 payload for the one PDB write, or null: no PDB write. */
        byte[] write() {
            return write == null ? null : write.clone();
        }
    }

    /**
     * Steps 7 to 9 as a {@link FleetTail.TcOutcome}. ABSENT and UNREADABLE are step 7's, whatever tc is. A PRESENT TC
     * that is null or failed a check is IGNORED (step 8). An OK TC whose seq is not above the ER's SEQ_FLOOR is a
     * ROLLBACK (step 9). Otherwise its mode decides.
     *
     * @throws IllegalArgumentException when read is null
     */
    static FleetTail.TcOutcome outcome(TcRead read, FleetTerm.Result tc, FleetEnrolment.Er er) {
        if (read == null) {
            throw new IllegalArgumentException("no TC read outcome");
        }
        if (read == TcRead.ABSENT) return FleetTail.TcOutcome.ABSENT;
        if (read == TcRead.UNREADABLE) return FleetTail.TcOutcome.UNREADABLE;
        if (tc == null || !tc.ok()) return FleetTail.TcOutcome.IGNORED;
        if (!FleetTerm.advances(tc, er)) return FleetTail.TcOutcome.ROLLBACK;
        switch (tc.mode()) {
            case FleetTerm.MODE_OPEN:
                return FleetTail.TcOutcome.VERIFIED_OPEN;
            case FleetTerm.MODE_BLOCKED:
                return FleetTail.TcOutcome.VERIFIED_BLOCKED;
            case FleetTerm.MODE_RELEASED:
                return FleetTail.TcOutcome.VERIFIED_RELEASED;
            default:
                throw new IllegalStateException("an OK TC has mode 1, 2 or 3");
        }
    }

    /**
     * Steps 7 to 10 for an ENROLLED record whose steps 1 to 6 the caller has run. The latch decides first (step 6a):
     * set, with the TC absent, ignored or a rollback, the verdict is BLOCKED and nothing is written. An unreadable TC
     * is never BLOCKED by the latch. A verified TC makes ONE PDB write: mode blocked and mode open through
     * {@link FleetTail#accept} (the floor, TC_RUNTIME_BASE, RUNTIME_SECS and the latch together; mode open also ends
     * an extension), mode released the released record alone. A separate floor write before either would leave a
     * window in which a power loss keeps the floor without the latch, or without the release.
     *
     * @param payload the raw section 0x0001 payload that er was read from
     * @param er the ENROLLED record read from payload
     * @param read step 7's outcome of reading the TC file
     * @param tc FleetTerm.verify's result for a PRESENT TC; ignored otherwise
     * @param r the accrued runtime R in seconds, at least the stored RUNTIME_SECS
     * @throws IllegalArgumentException when er is not ENROLLED or read is null; on a verified TC, as
     *     {@link FleetTail#accept} throws
     */
    static Step steps7to10(byte[] payload, FleetEnrolment.Er er, TcRead read, FleetTerm.Result tc, long r) {
        if (er == null || er.status() != FleetEnrolment.Status.ENROLLED) {
            throw new IllegalArgumentException("steps 7 to 10 run only on an ENROLLED record");
        }
        boolean latched = er.blocked();
        FleetTail.TcOutcome o = outcome(read, tc, er);
        if (FleetTail.latchedVerdict(latched, o) == FleetTail.Verdict.BLOCKED) {
            return new Step(Next.BLOCKED, o, null);
        }
        switch (o) {
            case UNREADABLE:
                return new Step(Next.UNREADABLE, o, null);
            case ABSENT:
                return new Step(Next.NO_TC, o, null);
            case IGNORED:
            case ROLLBACK:
                return new Step(Next.UNCHANGED, o, null);
            case VERIFIED_RELEASED:
                return new Step(Next.RELEASED, o, FleetEnrolment.releasedPayload());
            case VERIFIED_BLOCKED:
                return new Step(Next.BLOCKED, o,
                        FleetTail.accept(payload, er, tc.seq(), r, FleetTail.step10(latched, o), false));
            case VERIFIED_OPEN:
                return new Step(Next.TERM, o,
                        FleetTail.accept(payload, er, tc.seq(), r, FleetTail.step10(latched, o), true));
            default:
                throw new IllegalStateException("every TC outcome is handled above");
        }
    }
}
