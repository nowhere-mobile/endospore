package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/**
 * NWP-20261230-17: the pure verifier of the spoken fleet unlock code, NWU, of class extend.
 *
 * THE DECISIONS. docs/product-decisions.md 2026-08-18 ("The spoken code lifts `BLOCKED` — but `blocked` must be latched
 * in the PDB first"): the spoken code with its classes extend, unblock and release. This class reads extend only; it
 * does not read unblock or release. docs/product-decisions.md 2026-12-10 ("the fleet's signed objects take the byte
 * formats docs/fleet-signed-objects.md proposes, with its nineteen recommendations"): section 3.5, NWU as
 * docs/fleet-lock-design.md section 5.2 specifies, keyed by the ER's UNLOCK_SEED (section 3.2, 32 bytes) for the ER's
 * UNIT (section 3.2, 16 bytes), single use through the tail's UNLOCK_COUNTER.
 *
 * THE FORMULA is docs/fleet-lock-design.md section 5.2:
 *   mac  = HMAC-SHA256(unlock_seed, "nwu-v1|" || hex(unit) || "|" || class || "|" || counter || "|" || arg)
 *   code = crockford_base32(mac)[0:12], spoken as XXXX-XXXX-XXXX
 * read here as follows (docs/fleet-signed-objects.md section 3.5 records the same reading): the message is ASCII; hex
 * is the 32 lower-case hex characters of UNIT; the counter is unsigned decimal with no leading zeros; arg is the hours
 * in decimal, 24, 72, 168 or 720 for extend. Crockford base32 takes the mac's bits most significant first, five at a
 * time, from the alphabet 0123456789ABCDEFGHJKMNPQRSTVWXYZ; the code is the first 12 characters (60 bits). A typed code
 * loses its '-' and ' ', is upper-cased, and reads I and L as 1 and O as 0 (Crockford's decode rule); U is refused.
 *
 * THE WINDOW. The counters storedCounter + 1 to storedCounter + 1000, never above 0xFFFFFFFF, and at each counter the
 * four durations in ascending order. The first match is OK with its hours and counter. A failure moves nothing.
 *
 * NOTHING IS WRITTEN HERE. The caller writes the matched counter to the tail with FleetTail, and only on OK. The gate's
 * code box and its per-boot throttle are a later slice.
 *
 * NEVER THROWS, NEVER LOGS. Result.toString prints the status only, never a code, a seed or a counter.
 *
 * Nothing calls this yet. Pure: java.* and javax.crypto only, so tests/fleet-unlock-code/FleetUnlockCodeCases.java
 * compiles it alone under javac. No Ed25519: the primary hatch does not depend on it (section 5.2).
 */
final class FleetUnlockCode {

    private FleetUnlockCode() {}

    static final String LABEL = "nwu-v1|";
    static final String CLASS_EXTEND = "extend";
    static final int[] EXTEND_HOURS = {24, 72, 168, 720};
    static final int WINDOW = 1000;
    static final long U32_MAX = 0xFFFFFFFFL;
    static final int CODE_LEN = 12;
    static final int SEED_LEN = 32;
    static final int UNIT_LEN = 16;
    static final String ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    private static final char[] HEX = "0123456789abcdef".toCharArray();

    enum Status { OK, MALFORMED, NO_MATCH, BAD_INPUT }

    /** The verdict. hours and counter are 0 unless the status is OK. */
    static final class Result {
        private final Status status;
        private final int hours;
        private final long counter;

        private Result(Status status, int hours, long counter) {
            this.status = status;
            this.hours = hours;
            this.counter = counter;
        }

        Status status() { return status; }
        int hours() { return hours; }
        long counter() { return counter; }

        @Override
        public String toString() { return status.name(); }
    }

    private static Result fail(Status s) { return new Result(s, 0, 0L); }

    /** The typed code as 12 characters of the alphabet, or null. Never throws. */
    static String normalise(String typed) {
        if (typed == null) return null;
        try {
            StringBuilder sb = new StringBuilder(CODE_LEN);
            for (int i = 0; i < typed.length(); i++) {
                char c = typed.charAt(i);
                if (c == '-' || c == ' ') continue;
                if (c >= 'a' && c <= 'z') c = (char) (c - ('a' - 'A'));
                c = decodeAlias(c);
                if (ALPHABET.indexOf(c) < 0 || sb.length() == CODE_LEN) return null;
                sb.append(c);
            }
            return sb.length() == CODE_LEN ? sb.toString() : null;
        } catch (RuntimeException e) {
            return null;
        }
    }

    // Crockford's decode rule: I and L read as 1, O as 0.
    private static char decodeAlias(char c) {
        if (c == 'I' || c == 'L') return '1';
        if (c == 'O') return '0';
        return c;
    }

    /** Verifies an extend code typed at the gate. Writes nothing; the caller writes the counter, on OK only. */
    static Result verifyExtend(String typed, byte[] seed, byte[] unit, long storedCounter) {
        try {
            if (seed == null || seed.length != SEED_LEN || unit == null || unit.length != UNIT_LEN
                    || storedCounter < 0 || storedCounter > U32_MAX) {
                return fail(Status.BAD_INPUT);
            }
            String norm = normalise(typed);
            if (norm == null) return fail(Status.MALFORMED);
            byte[] want = norm.getBytes(StandardCharsets.US_ASCII);
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(seed.clone(), "HmacSHA256"));
            String prefix = LABEL + hex(unit) + "|" + CLASS_EXTEND + "|";
            long last = Math.min(storedCounter + WINDOW, U32_MAX);
            for (long c = storedCounter + 1; c <= last; c++) {
                for (int hours : EXTEND_HOURS) {
                    byte[] have = code(mac, prefix + Long.toString(c) + "|" + Integer.toString(hours));
                    if (MessageDigest.isEqual(have, want)) return new Result(Status.OK, hours, c);
                }
            }
            return fail(Status.NO_MATCH);
        } catch (Exception e) {
            return fail(Status.BAD_INPUT);
        }
    }

    // The first CODE_LEN Crockford characters of the mac over message, as ASCII bytes.
    private static byte[] code(Mac mac, String message) {
        byte[] m = mac.doFinal(message.getBytes(StandardCharsets.US_ASCII));
        byte[] out = new byte[CODE_LEN];
        int buf = 0;
        int bits = 0;
        int in = 0;
        for (int i = 0; i < CODE_LEN; i++) {
            if (bits < 5) {
                buf = (buf << 8) | (m[in++] & 0xFF);
                bits += 8;
            }
            out[i] = (byte) ALPHABET.charAt((buf >>> (bits - 5)) & 0x1F);
            bits -= 5;
        }
        return out;
    }

    private static String hex(byte[] b) {
        StringBuilder sb = new StringBuilder(2 * b.length);
        for (byte x : b) sb.append(HEX[(x >>> 4) & 0xF]).append(HEX[x & 0xF]);
        return sb.toString();
    }
}
