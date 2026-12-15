package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Arrays;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/**
 * NWP-20261229-08: the pure codec of the consumer owner slot, persistent-data-block section 0x0004, and its reset-code
 * tag TAG_U. Backlog section B, "P0: no Factory Reset Protection — a reset unit lets anyone enrol as owner and reach
 * OEM unlocking": this is groundwork for its persistent-data-block anchor (docs/owner-identity-spec.md section 11,
 * Stage 2, "0x0004, arm and release ...").
 *
 * THE LAYOUT is docs/owner-identity-spec.md section 5.2, SLEN 82, every integer unsigned big-endian: SVER 1 at 0,
 * CFLAGS at 1, AFLAGS at 2, STATE at 3 (1 ARMED, 2 RELEASED), DPUB (16) at 4, SALT_U (16) at 20, KDF_ID at 36 (1 =
 * PBKDF2-HMAC-SHA256), RSVD at 37, KDF_ITERS (u32) at 38, TAG_U (32) at 42, CEIL_ORIGIN (u16, months since 2020-01) at
 * 74, CEIL_DAYS (u16) at 76, CEIL_RTH (u32, powered-on hours) at 78. The section number is section 5.1's.
 *
 * THE TAG is section 2.2's: TAG_U = HMAC-SHA256(PBKDF2-HMAC-SHA256(code_ascii, SALT_U, KDF_ITERS, 32),
 * "nwid/v1/U|" || hex(DPUB)), hex in lower case. PBKDF2 runs here over the raw code bytes with javax.crypto.Mac: the
 * JDK's PBEKeySpec takes chars and would encode them again. The caller canonicalises the code (section 2.2: no trim,
 * no case-fold); this class changes no byte of it.
 *
 * DECODE REPORTS IN SECTION 8's ORDER, AND EVERY STATUS BUT ARMED IS OPEN. Section 8 row 5: an unknown SVER, a set
 * critical bit, a STATE not 1 or 2, an unknown KDF_ID, KDF_ITERS above 20,000,000, an all-zero DPUB while ARMED (also
 * section 4.5 step 7) or a zero ceiling field all fall to NONE, that is OPEN. Section 5.4's Claim (NONE, UNAVAILABLE,
 * CLAIMED, RELEASED) is the caller's verdict, not this class's. decode() and read() never throw.
 *
 * THE RELEASED FORM is one fixed 82-byte value: SVER 1, STATE 2, every other byte 0. Section 5.3 rule 3 zeroes DPUB,
 * SALT_U and TAG_U so that "a released board is byte-identical on every released unit on earth"; this class reads that
 * as every field zero, the ceilings and KDF fields included, because a kept ceiling would make released boards differ.
 *
 * NEVER LOGGED, NEVER COUNTED: nothing here logs, no toString prints more than the status, and TAG_U has no getter.
 * matches() compares in constant time and keeps no count; the throttle is section 5.4 item 7's, not this class's.
 *
 * The consumer ceilings are decided: CEIL_DAYS 1095 by docs/product-decisions.md 2026-10-20, Q019 ("nineteen
 * recommendations accepted — the wallet lag closes on ..."), and CEIL_RTH 17,520 h by 2026-10-21, Q019 dn-1101 #1
 * ("twenty-two recommendations accepted — ..."). They are what an arming caller passes, not decode limits.
 *
 * Nothing calls this yet: arming at enrol, the section 5.4 gate and FrpRelease are later slices, and nothing here reads
 * or writes the block. Pure: java.* and javax.crypto only, so tests/owner-slot/OwnerSlotCases.java compiles it with
 * PdbContainer alone.
 */
final class OwnerSlot {

    private OwnerSlot() {}

    /** The payload is always exactly this many bytes (section 5.2). */
    static final int SLEN = 82;
    /** The slot version this build reads and writes. */
    static final int SVER = 1;
    static final int STATE_ARMED = 1;
    static final int STATE_RELEASED = 2;
    /** KDF_ID 1: PBKDF2-HMAC-SHA256. */
    static final int KDF_PBKDF2_SHA256 = 1;
    /** Section 5.2's sanity ceiling on KDF_ITERS: above it the slot is ignored. */
    static final int MAX_KDF_ITERS = 20_000_000;
    /** The consumer wall ceiling in days (2026-10-20, Q019). */
    static final int CEIL_DAYS_CONSUMER = 1095;
    /** The consumer powered-on ceiling in hours (2026-10-21, Q019 dn-1101 #1). */
    static final long CEIL_RTH_CONSUMER = 17520L;

    static final int DPUB_LEN = 16;
    static final int SALT_LEN = 16;
    static final int TAG_LEN = 32;

    static final int OFF_SVER = 0;
    static final int OFF_CFLAGS = 1;
    static final int OFF_AFLAGS = 2;
    static final int OFF_STATE = 3;
    static final int OFF_DPUB = 4;
    static final int OFF_SALT_U = 20;
    static final int OFF_KDF_ID = 36;
    static final int OFF_RSVD = 37;
    static final int OFF_KDF_ITERS = 38;
    static final int OFF_TAG_U = 42;
    static final int OFF_CEIL_ORIGIN = 74;
    static final int OFF_CEIL_DAYS = 76;
    static final int OFF_CEIL_RTH = 78;

    /** The domain label of TAG_U's message, US-ASCII. */
    static final String U_LABEL = "nwid/v1/U|";
    private static final byte[] U_LABEL_BYTES = U_LABEL.getBytes(StandardCharsets.US_ASCII);
    private static final char[] HEX = "0123456789abcdef".toCharArray();
    private static final String HMAC = "HmacSHA256";

    /** What decode() or read() found. Only ARMED is a claim; every other status is OPEN. */
    enum Status {
        /** null or no bytes; from read(), an empty block or a container with no section 0x0004. */
        NONE,
        /** From read(): the container is there but does not parse (section 8 rows 2 and 3). */
        NOT_READABLE,
        /** The payload is not 82 bytes. */
        BAD_LENGTH,
        /** SVER is not 1. */
        BAD_VERSION,
        /** A CFLAGS bit is set: the section is ignored. */
        BAD_FLAGS,
        /** STATE is not 1 or 2. */
        BAD_STATE,
        /** ARMED with an all-zero DPUB. */
        BAD_DPUB,
        /** ARMED with KDF_ID not 1, or KDF_ITERS 0 or above 20,000,000. */
        BAD_KDF,
        /** ARMED with CEIL_ORIGIN, CEIL_DAYS or CEIL_RTH zero. */
        BAD_CEILING,
        /** A valid armed slot: the one status that is not OPEN. */
        ARMED,
        /** A released slot: OPEN. */
        RELEASED
    }

    /** One decoded slot. The fields are set only for ARMED; TAG_U is kept for matches() and never handed out. */
    static final class Slot {
        private final Status status;
        private final byte[] dpub;
        private final byte[] saltU;
        private final int kdfIters;
        private final byte[] tagU;
        private final int ceilOriginMonths;
        private final int ceilDays;
        private final long ceilRth;

        private Slot(Status status) {
            this(status, new byte[0], new byte[0], 0, new byte[0], 0, 0, 0L);
        }

        private Slot(Status status, byte[] dpub, byte[] saltU, int kdfIters, byte[] tagU, int ceilOriginMonths,
                int ceilDays, long ceilRth) {
            this.status = status;
            this.dpub = dpub;
            this.saltU = saltU;
            this.kdfIters = kdfIters;
            this.tagU = tagU;
            this.ceilOriginMonths = ceilOriginMonths;
            this.ceilDays = ceilDays;
            this.ceilRth = ceilRth;
        }

        Status status() {
            return status;
        }

        /** True for every status but ARMED: section 8's fall-open. */
        boolean isOpen() {
            return status != Status.ARMED;
        }

        /** A copy of DPUB; empty unless ARMED. */
        byte[] dpub() {
            return dpub.clone();
        }

        /** A copy of SALT_U; empty unless ARMED. */
        byte[] saltU() {
            return saltU.clone();
        }

        /** KDF_ITERS; 0 unless ARMED. */
        int kdfIters() {
            return kdfIters;
        }

        /** CEIL_ORIGIN, months since 2020-01; 0 unless ARMED. */
        int ceilOriginMonths() {
            return ceilOriginMonths;
        }

        /** CEIL_DAYS; 0 unless ARMED. */
        int ceilDays() {
            return ceilDays;
        }

        /** CEIL_RTH in hours; 0 unless ARMED. */
        long ceilRth() {
            return ceilRth;
        }

        /** The status only, never a field. */
        @Override
        public String toString() {
            return status.toString();
        }
    }

    /** Reads a section 0x0004 payload. Never throws, for any input, null included. */
    static Slot decode(byte[] payload) {
        if (payload == null || payload.length == 0) {
            return new Slot(Status.NONE);
        }
        if (payload.length != SLEN) {
            return new Slot(Status.BAD_LENGTH);
        }
        if (u8(payload, OFF_SVER) != SVER) {
            return new Slot(Status.BAD_VERSION);
        }
        if (u8(payload, OFF_CFLAGS) != 0) {
            return new Slot(Status.BAD_FLAGS);
        }
        // AFLAGS (offset 2) and RSVD (offset 37) are advisory or reserved: read by nobody.
        int state = u8(payload, OFF_STATE);
        if (state == STATE_RELEASED) {
            return new Slot(Status.RELEASED);
        }
        if (state != STATE_ARMED) {
            return new Slot(Status.BAD_STATE);
        }
        if (allZero(payload, OFF_DPUB, DPUB_LEN)) {
            return new Slot(Status.BAD_DPUB);
        }
        int kdf = u8(payload, OFF_KDF_ID);
        long iters = u32(payload, OFF_KDF_ITERS);
        if (kdf != KDF_PBKDF2_SHA256 || iters == 0 || iters > MAX_KDF_ITERS) {
            return new Slot(Status.BAD_KDF);
        }
        int origin = u16(payload, OFF_CEIL_ORIGIN);
        int days = u16(payload, OFF_CEIL_DAYS);
        long rth = u32(payload, OFF_CEIL_RTH);
        if (origin == 0 || days == 0 || rth == 0) {
            return new Slot(Status.BAD_CEILING);
        }
        return new Slot(Status.ARMED,
                Arrays.copyOfRange(payload, OFF_DPUB, OFF_DPUB + DPUB_LEN),
                Arrays.copyOfRange(payload, OFF_SALT_U, OFF_SALT_U + SALT_LEN),
                (int) iters,
                Arrays.copyOfRange(payload, OFF_TAG_U, OFF_TAG_U + TAG_LEN),
                origin, days, rth);
    }

    /**
     * Reads the owner slot out of a raw 1024-byte block. An empty block or a container with no section 0x0004 is NONE;
     * a container that does not parse is NOT_READABLE; otherwise the section's decode(). Never throws.
     */
    static Slot read(byte[] pdb) {
        PdbContainer.Result r = PdbContainer.decode(pdb);
        if (r.status() == PdbContainer.Status.EMPTY) {
            return new Slot(Status.NONE);
        }
        if (!r.ok()) {
            return new Slot(Status.NOT_READABLE);
        }
        PdbContainer.Section s = r.section(PdbContainer.STYPE_OWNER_SLOT);
        if (s == null) {
            return new Slot(Status.NONE);
        }
        return decode(s.payload());
    }

    /**
     * TAG_U for this code (section 2.2): HMAC-SHA256(PBKDF2-HMAC-SHA256(codeAscii, saltU, iters, 32), "nwid/v1/U|" ||
     * lowercase-hex(dpub)). The code bytes are used as given.
     *
     * @throws IllegalArgumentException for a null or empty code, a salt or DPUB not 16 bytes, or iters outside
     *     1..20,000,000
     * @throws IllegalStateException when the platform has no HmacSHA256
     */
    static byte[] tagU(byte[] codeAscii, byte[] saltU, int iters, byte[] dpub) {
        if (codeAscii == null || codeAscii.length == 0) {
            throw new IllegalArgumentException("no reset code");
        }
        if (saltU == null || saltU.length != SALT_LEN) {
            throw new IllegalArgumentException("SALT_U is not " + SALT_LEN + " bytes");
        }
        if (dpub == null || dpub.length != DPUB_LEN) {
            throw new IllegalArgumentException("DPUB is not " + DPUB_LEN + " bytes");
        }
        if (iters < 1 || iters > MAX_KDF_ITERS) {
            throw new IllegalArgumentException("KDF_ITERS is outside 1.." + MAX_KDF_ITERS);
        }
        try {
            byte[] key = pbkdf2(codeAscii, saltU, iters);
            Mac mac = Mac.getInstance(HMAC);
            mac.init(new SecretKeySpec(key, HMAC));
            Arrays.fill(key, (byte) 0);
            mac.update(U_LABEL_BYTES);
            mac.update(lowerHex(dpub));
            return mac.doFinal();
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException("no " + HMAC);
        }
    }

    /**
     * True only when slot is ARMED and the code's TAG_U equals the stored one, compared in constant time. Never throws,
     * never logs, never counts.
     */
    static boolean matches(Slot slot, byte[] codeAscii) {
        if (slot == null || codeAscii == null || codeAscii.length == 0) {
            return false;
        }
        if (slot.status != Status.ARMED) {
            return false;
        }
        byte[] want;
        try {
            want = tagU(codeAscii, slot.saltU, slot.kdfIters, slot.dpub);
        } catch (RuntimeException e) {
            return false;
        }
        return MessageDigest.isEqual(want, slot.tagU);
    }

    /**
     * The 82-byte ARMED payload: SVER 1, CFLAGS, AFLAGS and RSVD 0, KDF_ID 1, TAG_U over codeAscii. The code is not
     * kept.
     *
     * @throws IllegalArgumentException for a DPUB or SALT_U not 16 bytes, an all-zero DPUB, iters outside
     *     1..20,000,000, a null or empty code, or a ceiling that is zero or does not fit its field
     */
    static byte[] encodeArmed(byte[] dpub, byte[] saltU, int iters, byte[] codeAscii, int ceilOriginMonths,
            int ceilDays, long ceilRth) {
        if (dpub == null || dpub.length != DPUB_LEN) {
            throw new IllegalArgumentException("DPUB is not " + DPUB_LEN + " bytes");
        }
        if (allZero(dpub, 0, DPUB_LEN)) {
            throw new IllegalArgumentException("an all-zero DPUB is never armed");
        }
        if (saltU == null || saltU.length != SALT_LEN) {
            throw new IllegalArgumentException("SALT_U is not " + SALT_LEN + " bytes");
        }
        if (iters < 1 || iters > MAX_KDF_ITERS) {
            throw new IllegalArgumentException("KDF_ITERS is outside 1.." + MAX_KDF_ITERS);
        }
        if (ceilOriginMonths < 1 || ceilOriginMonths > 0xFFFF || ceilDays < 1 || ceilDays > 0xFFFF
                || ceilRth < 1 || ceilRth > 0xFFFFFFFFL) {
            throw new IllegalArgumentException("a ceiling is zero or does not fit its field");
        }
        byte[] tag = tagU(codeAscii, saltU, iters, dpub);
        return layout(STATE_ARMED, dpub, saltU, KDF_PBKDF2_SHA256, iters, tag, ceilOriginMonths, ceilDays, ceilRth);
    }

    /** The one released payload: SVER 1, STATE 2, every other byte 0 (section 5.3 rule 3, read as above). */
    static byte[] releasedForm() {
        return layout(STATE_RELEASED, new byte[DPUB_LEN], new byte[SALT_LEN], 0, 0L, new byte[TAG_LEN], 0, 0, 0L);
    }

    private static byte[] layout(int state, byte[] dpub, byte[] saltU, int kdfId, long iters, byte[] tag,
            int origin, int days, long rth) {
        byte[] p = new byte[SLEN];
        p[OFF_SVER] = (byte) SVER;
        // CFLAGS, AFLAGS and RSVD stay 0.
        p[OFF_STATE] = (byte) state;
        System.arraycopy(dpub, 0, p, OFF_DPUB, DPUB_LEN);
        System.arraycopy(saltU, 0, p, OFF_SALT_U, SALT_LEN);
        p[OFF_KDF_ID] = (byte) kdfId;
        putU32(p, OFF_KDF_ITERS, iters);
        System.arraycopy(tag, 0, p, OFF_TAG_U, TAG_LEN);
        putU16(p, OFF_CEIL_ORIGIN, origin);
        putU16(p, OFF_CEIL_DAYS, days);
        putU32(p, OFF_CEIL_RTH, rth);
        return p;
    }

    /** PBKDF2-HMAC-SHA256 with one 32-byte block (RFC 8018 section 5.2), over the raw password bytes. */
    private static byte[] pbkdf2(byte[] password, byte[] salt, int iters) throws GeneralSecurityException {
        Mac prf = Mac.getInstance(HMAC);
        prf.init(new SecretKeySpec(password, HMAC));
        prf.update(salt);
        prf.update(new byte[] {0, 0, 0, 1});
        byte[] u = prf.doFinal();
        byte[] t = u.clone();
        for (int i = 1; i < iters; i++) {
            u = prf.doFinal(u);
            for (int j = 0; j < t.length; j++) {
                t[j] ^= u[j];
            }
        }
        return t;
    }

    private static byte[] lowerHex(byte[] b) {
        byte[] out = new byte[b.length * 2];
        for (int i = 0; i < b.length; i++) {
            out[2 * i] = (byte) HEX[(b[i] >>> 4) & 0xF];
            out[2 * i + 1] = (byte) HEX[b[i] & 0xF];
        }
        return out;
    }

    private static boolean allZero(byte[] b, int off, int len) {
        for (int i = off; i < off + len; i++) {
            if (b[i] != 0) {
                return false;
            }
        }
        return true;
    }

    private static int u8(byte[] b, int off) {
        return b[off] & 0xFF;
    }

    private static int u16(byte[] b, int off) {
        return ((b[off] & 0xFF) << 8) | (b[off + 1] & 0xFF);
    }

    private static long u32(byte[] b, int off) {
        return ((long) (b[off] & 0xFF) << 24) | ((b[off + 1] & 0xFF) << 16) | ((b[off + 2] & 0xFF) << 8)
                | (b[off + 3] & 0xFF);
    }

    private static void putU16(byte[] b, int off, int v) {
        b[off] = (byte) (v >>> 8);
        b[off + 1] = (byte) v;
    }

    private static void putU32(byte[] b, int off, long v) {
        b[off] = (byte) (v >>> 24);
        b[off + 1] = (byte) (v >>> 16);
        b[off + 2] = (byte) (v >>> 8);
        b[off + 3] = (byte) v;
    }
}
