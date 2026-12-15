package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.time.DateTimeException;
import java.time.Instant;
import java.time.ZoneOffset;
import java.time.ZonedDateTime;
import java.util.Arrays;

/**
 * NWP-20261230-04: the pure half of arming the consumer owner slot (persistent-data-block section 0x0004) at owner
 * enrol. Backlog section B, "P0: no Factory Reset Protection — a reset unit lets anyone enrol as owner and reach OEM
 * unlocking"; docs/owner-identity-spec.md section 11, Stage 2.
 *
 * <p>THE DRAWS are section 2.1's: DPUB (16 bytes), UNIT (80 bits, 10 bytes) and SALT_U (16 bytes), "three independent
 * SecureRandom draws per arm", in that order, with no derivation between them. An all-zero DPUB is refused, never
 * re-drawn: section 5.2 reads an armed all-zero DPUB as no slot at all.
 *
 * <p>THE CODE is UNIT in Crockford base32, 16 characters, shown as "NWR-XXXX-XXXX-XXXX-XXXX" (section 6.3).
 * Its bytes for TAG_U are docs/owner-claim-spec.md section 2.2's: the 16 characters, upper case, no prefix and no
 * dashes. THE REFERENCES are section 2.2's: REF16 = crockford32(SHA-256("nwid/v1/ref|" || DPUB))[0..15] and REF6 =
 * REF16[0..5], shown "XXX-XXX".
 *
 * <p>THE SLOT is OwnerSlot.encodeArmed over those values, with CEIL_ORIGIN the months since 2020-01 in UTC (section
 * 5.2, never 0) and the consumer ceilings decided in docs/product-decisions.md: CEIL_DAYS 1095 by 2026-10-20, Q019
 * ("nineteen recommendations accepted — the wallet lag closes on ...": an owner claim is armed once at setup), and
 * CEIL_RTH 17,520 h by 2026-10-21, Q019 dn-1101 #1 ("twenty-two recommendations accepted — the login daemon forgets a
 * session's keys when it ends ..."). KDF_ITERS stays a parameter: its frozen value waits on the L4 measurement.
 *
 * <p>Nothing arms yet; never logs. Nothing calls this class: the enrol wiring, the shown-once card and the PDB write
 * with its read-back are later slices. No toString prints the code, a reference or a random byte. Pure: java.* only,
 * so tests/owner-slot/OwnerArmCases.java compiles it with Crockford, OwnerSlot and PdbContainer alone.
 */
final class OwnerArm {

    private OwnerArm() {}

    static final int DPUB_LEN = OwnerSlot.DPUB_LEN;
    /** UNIT: 80 bits. */
    static final int UNIT_LEN = 10;
    static final int SALT_LEN = OwnerSlot.SALT_LEN;
    /** The domain label of REF16's hash, US-ASCII. */
    static final String REF_LABEL = "nwid/v1/ref|";
    /** The card's prefix. */
    static final String CODE_PREFIX = "NWR-";

    /** One arm's values, held in memory only. */
    static final class Minted {
        private final byte[] dpub;
        private final String code16;
        private final byte[] saltU;
        private final String ref16;

        private Minted(byte[] dpub, String code16, byte[] saltU, String ref16) {
            this.dpub = dpub;
            this.code16 = code16;
            this.saltU = saltU;
            this.ref16 = ref16;
        }

        /** A copy of DPUB. */
        byte[] dpub() {
            return dpub.clone();
        }

        /** A copy of SALT_U. */
        byte[] saltU() {
            return saltU.clone();
        }

        /** The card's form: "NWR-" and the four groups of four, joined by '-'. */
        String resetCode() {
            StringBuilder sb = new StringBuilder(CODE_PREFIX);
            for (int g = 0; g < Crockford.CODE_CHARS; g += Crockford.GROUP) {
                if (g > 0) {
                    sb.append('-');
                }
                sb.append(code16, g, g + Crockford.GROUP);
            }
            return sb.toString();
        }

        /** The code's bytes for TAG_U: the 16 characters, US-ASCII, no prefix and no dashes. A fresh array. */
        byte[] codeAscii() {
            return code16.getBytes(StandardCharsets.US_ASCII);
        }

        /** REF16, the support long form. */
        String ref16() {
            return ref16;
        }

        /** REF6, the claim screen's reference, shown "XXX-XXX". */
        String ref6() {
            return ref16.substring(0, 3) + "-" + ref16.substring(3, 6);
        }

        /** Never a field. */
        @Override
        public String toString() {
            return "Minted";
        }
    }

    /**
     * Draws DPUB, UNIT and SALT_U, in that order, one nextBytes call each.
     *
     * @throws IllegalArgumentException for a null rnd
     * @throws IllegalStateException when DPUB is all zero, or the platform has no SHA-256
     */
    static Minted mint(SecureRandom rnd) {
        if (rnd == null) {
            throw new IllegalArgumentException("no SecureRandom");
        }
        byte[] dpub = new byte[DPUB_LEN];
        rnd.nextBytes(dpub);
        byte[] unit = new byte[UNIT_LEN];
        rnd.nextBytes(unit);
        byte[] saltU = new byte[SALT_LEN];
        rnd.nextBytes(saltU);
        boolean zero = true;
        for (byte b : dpub) {
            zero &= b == 0;
        }
        if (zero) {
            throw new IllegalStateException("an all-zero DPUB is never armed");
        }
        String code16 = Crockford.encode(unit, Crockford.CODE_CHARS);
        Arrays.fill(unit, (byte) 0);
        return new Minted(dpub, code16, saltU, ref16(dpub));
    }

    /** REF16 = crockford32(SHA-256("nwid/v1/ref|" || DPUB))[0..15]. */
    static String ref16(byte[] dpub) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            md.update(REF_LABEL.getBytes(StandardCharsets.US_ASCII));
            md.update(dpub);
            return Crockford.encode(md.digest(), 16);
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException("no SHA-256");
        }
    }

    /**
     * CEIL_ORIGIN: whole months since 2020-01 in UTC, 2020-01 being 0.
     *
     * @throws IllegalArgumentException when the result is below 1 or above 0xFFFF, or the time is out of range
     */
    static int monthsSince2020(long unixSecs) {
        ZonedDateTime t;
        try {
            t = Instant.ofEpochSecond(unixSecs).atZone(ZoneOffset.UTC);
        } catch (DateTimeException | ArithmeticException e) {
            throw new IllegalArgumentException("the time is out of range");
        }
        long months = ((long) t.getYear() - 2020L) * 12L + t.getMonthValue() - 1;
        if (months < 1 || months > 0xFFFF) {
            throw new IllegalArgumentException("CEIL_ORIGIN is outside 1..65535");
        }
        return (int) months;
    }

    /**
     * The 82-byte ARMED section 0x0004 payload for m, with the consumer ceilings and CEIL_ORIGIN from now.
     *
     * @throws IllegalArgumentException for a null m, kdfIters outside OwnerSlot's range, or a now before 2020-02
     */
    static byte[] slot(Minted m, int kdfIters, long nowUnixSecs) {
        if (m == null) {
            throw new IllegalArgumentException("nothing minted");
        }
        return OwnerSlot.encodeArmed(m.dpub, m.saltU, kdfIters, m.codeAscii(), monthsSince2020(nowUnixSecs),
                OwnerSlot.CEIL_DAYS_CONSUMER, OwnerSlot.CEIL_RTH_CONSUMER);
    }
}
