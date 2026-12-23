package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.time.LocalDate;

/**
 * NWP-20270102-01: the verdict of the consumer owner gate, docs/owner-identity-spec.md section 5.4. Backlog section B,
 * "P0: no Factory Reset Protection — a reset unit lets anyone enrol as owner and reach OEM unlocking": groundwork for
 * its persistent-data-block anchor.
 *
 * <p>ONE READ, ONE CLAIM. fromRead() turns the outcome of one read of the persistent data block into section 5.4's
 * Claim: a throw, or a null read, is UNAVAILABLE; otherwise OwnerSlot.read() decides. Every slot status but ARMED is
 * NONE, that is OPEN (section 8 rows 1 to 5); RELEASED is RELEASED; ARMED is CLAIMED unless a ceiling fired. A Why
 * says which branch it was. Only NOT_READ and CLAIMED block the enrol surface.
 *
 * <p>THE CEILING is docs/owner-claim-spec.md section 3.3: the claim lapses at the EARLIER of the wall branch (now at or
 * past the first second of UTC month 2020-01 + CEIL_ORIGIN, plus CEIL_DAYS days) and the runtime branch (accrued
 * powered-on hours at or past CEIL_RTH). The wall branch is checked first. A fired ceiling writes nothing.
 *
 * <p>THE RETRY is section 5.4's NOT_READ rule: an unavailable read is tried again, READ_TRIES reads in all,
 * READ_RETRY_MS apart, then UNAVAILABLE stands and the gate is open. readAgain() decides; the loop and the sleep are the
 * caller's. No attempt writes anything (section 5.4 item 7).
 *
 * <p>THE THROTTLE is section 4.6's last bullet: MAX_TRIES reset-code checks per boot, counted in RAM by a Tries the
 * caller holds in a static. A malformed code costs no try and runs no KDF (docs/owner-claim-spec.md section 5.3).
 *
 * <p>No clock: the only time is the nowUnixSecs argument (section 8 row 23). Never logs; no toString prints more than
 * enum names. Pure: java.* only, so tests/owner-slot/OwnerGateCases.java compiles it with OwnerSlot, PdbContainer and
 * Crockford alone.
 *
 * <p>Nothing calls this yet. The runtime accumulator, the binder read loop, the gate at the three enrol choke points,
 * the claim screen, arming at enrol and release are later slices.
 */
final class OwnerGate {

    private OwnerGate() {}

    /** Section 5.4's Claim. */
    enum Claim { NOT_READ, NONE, UNAVAILABLE, CLAIMED, RELEASED }

    /** Which branch gave the Claim. NONE for CLAIMED, RELEASED and NOT_READ. */
    enum Why {
        NONE, EMPTY, NO_SLOT, NOT_READABLE, SLOT_INVALID, NO_SERVICE, DENIED, READ_ERROR, NULL_READ, CEILING_WALL,
        CEILING_RUNTIME
    }

    /** Reads in all before an unavailable block stands as UNAVAILABLE (section 5.4). */
    static final int READ_TRIES = 3;
    /** The wait between two reads. */
    static final long READ_RETRY_MS = 2000L;
    /** Reset-code checks per boot (section 4.6). */
    static final int MAX_TRIES = 10;

    private static final long SECS_PER_DAY = 86400L;

    /** One verdict. The slot is kept only for CLAIMED, for tryCode(); it has no getter. */
    static final class Verdict {
        private final Claim claim;
        private final Why why;
        /** Non-null only when CLAIMED. */
        final OwnerSlot.Slot slot;

        private Verdict(Claim claim, Why why, OwnerSlot.Slot slot) {
            this.claim = claim;
            this.why = why;
            this.slot = slot;
        }

        Claim claim() {
            return claim;
        }

        Why why() {
            return why;
        }

        /** True for NOT_READ and CLAIMED only: every other claim leaves the enrol surface open. */
        boolean blocksEnrol() {
            return claim == Claim.NOT_READ || claim == Claim.CLAIMED;
        }

        /** The enum names only. */
        @Override
        public String toString() {
            return claim + "/" + why;
        }
    }

    /** The verdict before the first read. */
    static Verdict notRead() {
        return new Verdict(Claim.NOT_READ, Why.NONE, null);
    }

    /** The verdict when there is no persistent-data-block manager. */
    static Verdict noService() {
        return of(Claim.UNAVAILABLE, Why.NO_SERVICE);
    }

    private static Verdict of(Claim claim, Why why) {
        return new Verdict(claim, why, null);
    }

    /**
     * The verdict of one read: raw the block as read, err what the read threw (null when it returned). Never throws.
     */
    static Verdict fromRead(byte[] raw, Throwable err, long nowUnixSecs, long accruedHours) {
        if (err instanceof SecurityException) {
            return of(Claim.UNAVAILABLE, Why.DENIED);
        }
        if (err != null) {
            return of(Claim.UNAVAILABLE, Why.READ_ERROR);
        }
        if (raw == null) {
            return of(Claim.UNAVAILABLE, Why.NULL_READ);
        }
        try {
            OwnerSlot.Slot s = OwnerSlot.read(raw);
            switch (s.status()) {
                case NONE:
                    // A zero-length or all-zero block is the factory-fresh one; any other NONE has no 0x0004.
                    return PdbContainer.decode(raw).status() == PdbContainer.Status.EMPTY
                            ? of(Claim.NONE, Why.EMPTY) : of(Claim.NONE, Why.NO_SLOT);
                case NOT_READABLE:
                    return of(Claim.NONE, Why.NOT_READABLE);
                case RELEASED:
                    return of(Claim.RELEASED, Why.NONE);
                case ARMED:
                    return armed(s, nowUnixSecs, accruedHours);
                default:
                    return of(Claim.NONE, Why.SLOT_INVALID);
            }
        } catch (RuntimeException e) {
            // OwnerSlot.read() never throws; should it, the slot is not valid, and section 8 reads that as open.
            return of(Claim.NONE, Why.SLOT_INVALID);
        }
    }

    /**
     * An ARMED slot is CLAIMED until a ceiling fires. A fired ceiling only reads as NONE: nothing is written
     * (owner-identity-spec section 5.3, "Ceiling fire is not a write"), so a corrected clock restores the claim.
     */
    private static Verdict armed(OwnerSlot.Slot s, long nowUnixSecs, long accruedHours) {
        if (nowUnixSecs >= wallCeilingUnix(s.ceilOriginMonths(), s.ceilDays())) {
            return of(Claim.NONE, Why.CEILING_WALL);
        }
        long hours = accruedHours < 0 ? 0 : accruedHours;
        if (hours >= s.ceilRth()) {
            return of(Claim.NONE, Why.CEILING_RUNTIME);
        }
        return new Verdict(Claim.CLAIMED, Why.NONE, s);
    }

    /** The wall ceiling: the first second of UTC month 2020-01 + originMonths (2020-01 is 0), plus days whole days. */
    static long wallCeilingUnix(int originMonths, int days) {
        long origin = LocalDate.of(2020, 1, 1).plusMonths(originMonths).toEpochDay() * SECS_PER_DAY;
        return origin + (long) days * SECS_PER_DAY;
    }

    /** True only when last is UNAVAILABLE and fewer than READ_TRIES reads were done. */
    static boolean readAgain(int triesDone, Verdict last) {
        return last != null && last.claim == Claim.UNAVAILABLE && triesDone < READ_TRIES;
    }

    /** The per-boot count of reset-code checks. The caller holds one in a static; it lives in RAM only. */
    static final class Tries {
        private int used;

        synchronized int used() {
            return used;
        }
    }

    /** What one typed reset code did. */
    enum Attempt { OK, WRONG, MALFORMED, TOO_MANY, NOT_CLAIMED }

    /**
     * Checks one typed reset code against a CLAIMED verdict's slot. Only a well-formed code within the per-boot budget
     * counts a try and runs the KDF; NOT_CLAIMED, MALFORMED and TOO_MANY count nothing. OK releases nothing.
     *
     * @throws IllegalArgumentException for a null t
     */
    static Attempt tryCode(Verdict v, String typed, Tries t) {
        if (t == null) {
            throw new IllegalArgumentException("no try counter");
        }
        synchronized (t) {
            if (v == null || v.claim != Claim.CLAIMED || v.slot == null) {
                return Attempt.NOT_CLAIMED;
            }
            String code = Crockford.normalise(typed);
            if (code == null) {
                return Attempt.MALFORMED;
            }
            if (t.used >= MAX_TRIES) {
                return Attempt.TOO_MANY;
            }
            t.used++;
            return OwnerSlot.matches(v.slot, code.getBytes(StandardCharsets.US_ASCII)) ? Attempt.OK : Attempt.WRONG;
        }
    }
}
