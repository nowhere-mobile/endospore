package com.nowhere.chooser;

import java.util.Arrays;

/**
 * The fleet's baked public keys: root A, root B and the transparency log's key (NWP-20261229-15).
 *
 * <p>Decisions: docs/product-decisions.md 2026-08-18 "Operator certificates: an intermediate CA, not a per-unit root
 * signature" and "Fleet root key custody: Shamir 2-of-3, air-gapped signing ceremony"; 2026-12-10 "the fleet's signed
 * objects take the byte formats docs/fleet-signed-objects.md proposes, with its nineteen recommendations".
 * Spec: docs/fleet-signed-objects.md ("Fleet signed objects") section 1 (F4, F5), section 3.1 (ROOT_ID 0 is root A,
 * ROOT_ID 1 is root B; an empty baked key rejects everything from that root) and section 7 answer 7 (the image bakes
 * the log's public key); docs/fleet-lock-design.md ("Fleet lock design") sections 5.4 and 9.6 (two keys make rotation
 * possible). The log key is one 32-byte Ed25519 public key: the log is a C2SP signed-note checkpoint with an RFC 6962
 * inclusion proof.
 *
 * <p>The ceremony fills ROOT_A_HEX, ROOT_B_HEX and LOG_KEY_HEX in reviewed commits; until then all are 64 zeros, and
 * FleetEnrolment.verifyCert answers NO_ROOT for every certificate (fleet-lock-design 5.4), so this image accepts no
 * fleet enrolment. Nothing calls this yet; the inclusion-proof check is a later slice.
 *
 * <p>{@link #invariant()} is the build refusal: test-fleet-enrolment-java.sh (R1) fails any commit whose three
 * constants break it, so no commit can half-bake them.
 */
final class FleetRoots {

    private static final String ROOT_A_HEX = "0000000000000000000000000000000000000000000000000000000000000000";
    private static final String ROOT_B_HEX = "0000000000000000000000000000000000000000000000000000000000000000";
    private static final String LOG_KEY_HEX = "0000000000000000000000000000000000000000000000000000000000000000";

    /** The length of an Ed25519 public key. */
    static final int KEY_LEN = 32;

    // RFC 8032 section 7.1, the public keys of TEST 1, TEST 2 and TEST 3: published vectors, never a fleet key.
    private static final byte[] RFC8032_TEST1_PUB =
            parse("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
    private static final byte[] RFC8032_TEST2_PUB =
            parse("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c");
    private static final byte[] RFC8032_TEST3_PUB =
            parse("fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025");

    private FleetRoots() {
    }

    /** A fresh {A, B} in ROOT_ID order. A string that is not 64 lowercase hex characters gives a 32-byte zero slot. */
    static byte[][] pair(String aHex, String bHex) {
        return new byte[][] {slot(aHex), slot(bHex)};
    }

    /** The baked roots, fresh: [0] root A (ROOT_ID 0), [1] root B (ROOT_ID 1). */
    static byte[][] roots() {
        return pair(ROOT_A_HEX, ROOT_B_HEX);
    }

    /** The baked transparency-log public key, fresh. */
    static byte[] logKey() {
        return slot(LOG_KEY_HEX);
    }

    /** True only when both roots are baked (non-zero). */
    static boolean baked() {
        byte[][] r = roots();
        return !allZero(r[0]) && !allZero(r[1]);
    }

    /** The invariant of the committed constants: null when it holds, else the reason. */
    static String invariant() {
        byte[] a = parse(ROOT_A_HEX);
        byte[] b = parse(ROOT_B_HEX);
        byte[] log = parse(LOG_KEY_HEX);
        return invariant(a, b, log);
    }

    /**
     * Null when the three slots hold, else one fixed reason, checked in this order: BAD_LENGTH, ONE_ROOT, SAME_ROOT,
     * NO_LOG, LOG_IS_ROOT, TEST_KEY.
     */
    static String invariant(byte[] a, byte[] b, byte[] log) {
        if (a == null || b == null || log == null || a.length != KEY_LEN || b.length != KEY_LEN
                || log.length != KEY_LEN) {
            return "BAD_LENGTH";
        }
        boolean za = allZero(a);
        boolean zb = allZero(b);
        boolean zl = allZero(log);
        if (za != zb) {
            return "ONE_ROOT";
        }
        if (!za && Arrays.equals(a, b)) {
            return "SAME_ROOT";
        }
        if (!za && zl) {
            return "NO_LOG";
        }
        if (!zl && (Arrays.equals(log, a) || Arrays.equals(log, b))) {
            return "LOG_IS_ROOT";
        }
        if (isTestKey(a) || isTestKey(b) || isTestKey(log)) {
            return "TEST_KEY";
        }
        return null;
    }

    private static boolean isTestKey(byte[] k) {
        return Arrays.equals(k, RFC8032_TEST1_PUB) || Arrays.equals(k, RFC8032_TEST2_PUB)
                || Arrays.equals(k, RFC8032_TEST3_PUB);
    }

    private static boolean allZero(byte[] k) {
        int acc = 0;
        for (byte x : k) {
            acc |= x;
        }
        return acc == 0;
    }

    /** The parsed slot, or a fresh 32-byte zero slot when the string is not 64 lowercase hex characters. */
    private static byte[] slot(String hex) {
        byte[] k = parse(hex);
        return k != null ? k : new byte[KEY_LEN];
    }

    /** One lowercase ASCII hex digit, else -1. */
    private static int nibble(char c) {
        if (c >= '0' && c <= '9') {
            return c - '0';
        }
        if (c >= 'a' && c <= 'f') {
            return c - 'a' + 10;
        }
        return -1;
    }

    /** Exactly 64 lowercase ASCII hex characters to 32 bytes, else null. */
    private static byte[] parse(String hex) {
        if (hex == null || hex.length() != 2 * KEY_LEN) {
            return null;
        }
        byte[] k = new byte[KEY_LEN];
        for (int i = 0; i < KEY_LEN; i++) {
            int hi = nibble(hex.charAt(2 * i));
            int lo = nibble(hex.charAt(2 * i + 1));
            if (hi < 0 || lo < 0) {
                return null;
            }
            k[i] = (byte) ((hi << 4) | lo);
        }
        return k;
    }
}
