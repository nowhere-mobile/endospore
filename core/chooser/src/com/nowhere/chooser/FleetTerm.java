package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.PublicKey;
import java.security.Signature;
import java.security.spec.X509EncodedKeySpec;
import java.util.Arrays;

/**
 * NWP-20261229-16: the pure decoder and verifier of a fleet unit's term certificate (TC).
 *
 * THE DECISIONS. docs/product-decisions.md 2026-12-07 ("fleet work starts in full; a fleet's settings are a separate
 * signed settings object, version 1 carries six settings, a fleet device is named in its enrolment record, and the
 * signing tools are split by who runs them"): a TC carries no settings. docs/product-decisions.md 2026-12-10 ("the
 * fleet's signed objects take the byte formats docs/fleet-signed-objects.md proposes, with its nineteen
 * recommendations"), answer 18: the TC layout of section 3.4.
 *
 * THE FORMAT is docs/fleet-signed-objects.md section 2 (unsigned big-endian integers, Ed25519 over a domain-separated
 * label, printable ASCII 0x20..0x7E, a critical CFLAGS byte) and section 3.4 (the 56-byte header, then ORG, CONTACT
 * and MESSAGE; at most 432 bytes; the length is exactly 56 + the three lengths; term.sig is 64 bytes,
 * Ed25519(FO_PUB, "nowhere-fleet-tc-v1|" || term); GRACE_SECS below 86 400 reads 86 400; BUDGET_SECS 0 is
 * unlimited).
 *
 * THE STEPS are docs/fleet-lock-design.md section 3.3 step 8 (verify the TC under the verified ER's FO_PUB and UNIT;
 * any failure: ignore the TC) and step 9 (SEQ at or below SEQ_FLOOR: a rollback, ignore it). verify() is step 8:
 * every status but OK means "ignore the TC". advances() is step 9's compare only: nothing here writes the floor.
 *
 * NEVER THROWS, NEVER LOGS. verify() returns a Result for every input, null included. No toString prints more than the
 * status.
 *
 * Nothing calls this yet: nothing reads /data/nowhere/pub/term, nothing writes the floor, nothing evaluates a state.
 * Pure: java.* only, so tests/fleet-term/FleetTermCases.java compiles it with FleetEnrolment and PdbContainer alone
 * under javac.
 */
final class FleetTerm {

    private FleetTerm() {}

    /** 'N','W','F','T'. */
    private static final byte[] MAGIC = {0x4E, 0x57, 0x46, 0x54};
    static final int VER = 1;
    static final int HEADER = 56;
    static final int MAX_LEN = 432;
    static final int SIG_LEN = 64;
    static final int UNIT_LEN = 16;
    static final int ORG_MAX = 48;
    static final int CONTACT_MAX = 48;
    static final int MESSAGE_MAX = 280;

    static final int MODE_OPEN = 1;
    static final int MODE_BLOCKED = 2;
    static final int MODE_RELEASED = 3;
    /** TFLAGS bit 0. Bits 1 to 7 are critical and unknown. */
    static final int TFLAG_RECOVERABLE = 1;

    /** Witness C (docs/fleet-lock-design.md section 5.3): a smaller GRACE_SECS reads this. */
    static final long MIN_GRACE_SECS = 86400L;
    /** 2024-01-01T00:00:00Z. */
    static final long NOT_AFTER_MIN = 1704067200L;
    /** 2100-01-01T00:00:00Z. */
    static final long NOT_AFTER_MAX = 4102444800L;

    static final String SIG_LABEL = "nowhere-fleet-tc-v1|";
    private static final byte[] LABEL = SIG_LABEL.getBytes(StandardCharsets.US_ASCII);

    // Header offsets (section 3.4).
    private static final int O_VER = 4;
    private static final int O_CFLAGS = 5;
    private static final int O_MODE = 6;
    private static final int O_TFLAGS = 7;
    private static final int O_UNIT = 8;
    private static final int O_SEQ = 24;
    private static final int O_ISSUED = 28;
    private static final int O_NOT_AFTER = 36;
    private static final int O_GRACE = 44;
    private static final int O_BUDGET = 48;
    private static final int O_ORG_LEN = 52;
    private static final int O_CONTACT_LEN = 53;
    private static final int O_MESSAGE_LEN = 54;

    /** X.509 SubjectPublicKeyInfo prefix for a raw 32-byte Ed25519 key, as FleetSettings wraps it. */
    private static final byte[] ED25519_X509 = {
        0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00
    };

    /** verify()'s statuses, in the order they are checked. Every status but OK is "ignore the TC" (step 8). */
    enum Status {
        /** The enrolment record is null or not ENROLLED: there is no key to verify under. */
        NO_ER,
        /** The TC is under 56 or over 432 bytes, or not 56 + the three lengths; or the signature is not 64 bytes. */
        BAD_LENGTH,
        BAD_MAGIC,
        BAD_VERSION,
        /** A CFLAGS bit is set: every bit is critical and v1 knows none. */
        BAD_FLAGS,
        /** The signature does not verify under the ER's FO_PUB. Checked before any field. */
        BAD_SIG,
        /** UNIT is not the ER's UNIT. */
        OTHER_UNIT,
        /** MODE is not 1, 2 or 3. */
        BAD_MODE,
        /** A TFLAGS bit 1 to 7 is set. */
        BAD_TFLAGS,
        /** SEQ is 0. */
        BAD_SEQ,
        /** NOT_AFTER is before 2024-01-01 or after 2100-01-01. */
        BAD_TIME,
        /** A text length over its maximum, or a text byte outside 0x20..0x7E. */
        BAD_TEXT,
        OK
    }

    /** One answer. Every getter but status() and ok() throws IllegalStateException unless OK. */
    static final class Result {
        private final Status status;
        private final int mode;
        private final boolean recoverable;
        private final byte[] unit;
        private final long seq;
        private final long issued;
        private final long notAfter;
        private final long graceSecs;
        private final long budgetSecs;
        private final String org;
        private final String contact;
        private final String message;

        private Result(Status status, int mode, boolean recoverable, byte[] unit, long seq, long issued,
                long notAfter, long graceSecs, long budgetSecs, String org, String contact, String message) {
            this.status = status;
            this.mode = mode;
            this.recoverable = recoverable;
            this.unit = unit;
            this.seq = seq;
            this.issued = issued;
            this.notAfter = notAfter;
            this.graceSecs = graceSecs;
            this.budgetSecs = budgetSecs;
            this.org = org;
            this.contact = contact;
            this.message = message;
        }

        Status status() {
            return status;
        }

        boolean ok() {
            return status == Status.OK;
        }

        /** MODE_OPEN, MODE_BLOCKED or MODE_RELEASED. */
        int mode() {
            requireOk();
            return mode;
        }

        /** TFLAGS bit 0. */
        boolean recoverable() {
            requireOk();
            return recoverable;
        }

        /** A copy of UNIT, 16 bytes; equal to the ER's UNIT. */
        byte[] unit() {
            requireOk();
            return unit.clone();
        }

        /** SEQ, 1..0xFFFFFFFF. */
        long seq() {
            requireOk();
            return seq;
        }

        /** ISSUED, Unix seconds, the u64's bits. Not clamped here (section 5.3 clamps it before it moves a floor). */
        long issued() {
            requireOk();
            return issued;
        }

        /** NOT_AFTER, Unix seconds, NOT_AFTER_MIN..NOT_AFTER_MAX. */
        long notAfter() {
            requireOk();
            return notAfter;
        }

        /** GRACE_SECS, raised to MIN_GRACE_SECS. */
        long graceSecs() {
            requireOk();
            return graceSecs;
        }

        /** BUDGET_SECS as signed; 0 means unlimited. */
        long budgetSecs() {
            requireOk();
            return budgetSecs;
        }

        /** True when BUDGET_SECS is 0: never exhausted. */
        boolean budgetUnlimited() {
            requireOk();
            return budgetSecs == 0;
        }

        /** ORG, the fleet owner's name for the lock screen; may be empty. */
        String org() {
            requireOk();
            return org;
        }

        /** CONTACT; may be empty. */
        String contact() {
            requireOk();
            return contact;
        }

        /** MESSAGE; may be empty. */
        String message() {
            requireOk();
            return message;
        }

        private void requireOk() {
            if (status != Status.OK) {
                throw new IllegalStateException("term certificate not verified");
            }
        }

        /** The status only. */
        @Override
        public String toString() {
            return status.toString();
        }
    }

    private static Result fail(Status s) {
        return new Result(s, 0, false, null, 0L, 0L, 0L, 0L, 0L, null, null, null);
    }

    /**
     * Verifies a TC and its signature under a verified enrolment record (step 8). Never throws.
     *
     * @param term the bytes of /data/nowhere/pub/term; not changed
     * @param sig the 64 bytes of /data/nowhere/pub/term.sig; not changed
     * @param er the verified enrolment record; anything but ENROLLED is NO_ER
     */
    static Result verify(byte[] term, byte[] sig, FleetEnrolment.Er er) {
        // Every index below is inside term once the length equation holds, so nothing here can throw.
        if (er == null || er.status() != FleetEnrolment.Status.ENROLLED) return fail(Status.NO_ER);
        if (term == null || term.length < HEADER || term.length > MAX_LEN) return fail(Status.BAD_LENGTH);
        int orgLen = term[O_ORG_LEN] & 0xFF;
        int contactLen = term[O_CONTACT_LEN] & 0xFF;
        int messageLen = u16(term, O_MESSAGE_LEN);
        if (term.length != HEADER + orgLen + contactLen + messageLen) return fail(Status.BAD_LENGTH);
        if (sig == null || sig.length != SIG_LEN) return fail(Status.BAD_LENGTH);
        for (int i = 0; i < MAGIC.length; i++) {
            if (term[i] != MAGIC[i]) return fail(Status.BAD_MAGIC);
        }
        if ((term[O_VER] & 0xFF) != VER) return fail(Status.BAD_VERSION);
        if (term[O_CFLAGS] != 0) return fail(Status.BAD_FLAGS);
        // The signature first: a forged TC reports BAD_SIG, whatever its UNIT, MODE, SEQ or text say.
        if (!signatureOk(er.foPub(), term, sig)) return fail(Status.BAD_SIG);
        if (!sameUnit(term, er.unit())) return fail(Status.OTHER_UNIT);
        int mode = term[O_MODE] & 0xFF;
        if (mode < MODE_OPEN || mode > MODE_RELEASED) return fail(Status.BAD_MODE);
        int tflags = term[O_TFLAGS] & 0xFF;
        if ((tflags & ~TFLAG_RECOVERABLE) != 0) return fail(Status.BAD_TFLAGS);
        long seq = u32(term, O_SEQ);
        if (seq == 0) return fail(Status.BAD_SEQ);
        long notAfter = u64(term, O_NOT_AFTER);
        if (notAfter < NOT_AFTER_MIN || notAfter > NOT_AFTER_MAX) return fail(Status.BAD_TIME);
        if (orgLen > ORG_MAX || contactLen > CONTACT_MAX || messageLen > MESSAGE_MAX) return fail(Status.BAD_TEXT);
        if (!printable(term, HEADER, orgLen + contactLen + messageLen)) return fail(Status.BAD_TEXT);

        long grace = u32(term, O_GRACE);
        String org = text(term, HEADER, orgLen);
        String contact = text(term, HEADER + orgLen, contactLen);
        String message = text(term, HEADER + orgLen + contactLen, messageLen);
        return new Result(Status.OK, mode, (tflags & TFLAG_RECOVERABLE) != 0,
                Arrays.copyOfRange(term, O_UNIT, O_UNIT + UNIT_LEN), seq, u64(term, O_ISSUED), notAfter,
                Math.max(grace, MIN_GRACE_SECS), u32(term, O_BUDGET), org, contact, message);
    }

    /**
     * Step 9's compare: true only when tc is OK and its SEQ is above the ER's SEQ_FLOOR. An equal SEQ is a rollback.
     * Pure: nothing is written.
     */
    static boolean advances(Result tc, FleetEnrolment.Er er) {
        if (tc == null || !tc.ok()) return false;
        if (er == null || er.status() != FleetEnrolment.Status.ENROLLED) return false;
        return tc.seq() > er.seqFloor();
    }

    /** Ed25519 over LABEL || term, against sig. Any exception is a "no". */
    private static boolean signatureOk(byte[] pub, byte[] term, byte[] sig) {
        try {
            byte[] der = Arrays.copyOf(ED25519_X509, ED25519_X509.length + pub.length);
            System.arraycopy(pub, 0, der, ED25519_X509.length, pub.length);
            PublicKey key = KeyFactory.getInstance("Ed25519").generatePublic(new X509EncodedKeySpec(der));
            Signature s = Signature.getInstance("Ed25519");
            s.initVerify(key);
            s.update(LABEL);
            s.update(term, 0, term.length);
            return s.verify(sig, 0, SIG_LEN);
        } catch (GeneralSecurityException | RuntimeException e) {
            return false;
        }
    }

    private static boolean sameUnit(byte[] term, byte[] erUnit) {
        if (erUnit == null || erUnit.length != UNIT_LEN) return false;
        int diff = 0;
        for (int i = 0; i < UNIT_LEN; i++) {
            diff |= term[O_UNIT + i] ^ erUnit[i];
        }
        return diff == 0;
    }

    private static boolean printable(byte[] b, int off, int len) {
        for (int i = off; i < off + len; i++) {
            int c = b[i] & 0xFF;
            if (c < 0x20 || c > 0x7E) return false;
        }
        return true;
    }

    private static String text(byte[] b, int off, int len) {
        return new String(b, off, len, StandardCharsets.US_ASCII);
    }

    private static int u16(byte[] b, int off) {
        return ((b[off] & 0xFF) << 8) | (b[off + 1] & 0xFF);
    }

    private static long u32(byte[] b, int off) {
        return ((long) (b[off] & 0xFF) << 24) | ((b[off + 1] & 0xFF) << 16) | ((b[off + 2] & 0xFF) << 8)
                | (b[off + 3] & 0xFF);
    }

    private static long u64(byte[] b, int off) {
        return (u32(b, off) << 32) | u32(b, off + 4);
    }
}
