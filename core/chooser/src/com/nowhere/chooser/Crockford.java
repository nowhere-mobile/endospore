package com.nowhere.chooser;

import java.util.Locale;

/**
 * NWP-20261230-04: Crockford base32, as docs/owner-identity-spec.md uses it for the reset code and its references
 * (section 2.2's REF16 and REF6, section 6.3's card and confirm field; section 11 Stage 1 names this class).
 *
 * <p>THE ALPHABET is "0123456789ABCDEFGHJKMNPQRSTVWXYZ": no I, L, O or U. encode() reads the bytes most significant bit
 * first, five bits per character, and emits no padding and no check character.
 *
 * <p>THE TYPED FORM is section 6.3's confirm field: case-insensitive, O reads as 0, I and L read as 1, U is refused,
 * dashes and spaces are dropped, and a leading "NWR" is dropped when 19 characters remain. The result is
 * docs/owner-claim-spec.md section 2.2's code text: 16 characters, upper case, no separators. wrongGroup() names the
 * first group of four that is wrong, so the UI can say "group 3 looks wrong" before any KDF runs and a mistyped group
 * never costs an attempt.
 *
 * <p>Pure: java.* only. Nothing here logs.
 */
final class Crockford {

    private Crockford() {}

    /** Crockford's 32 symbols, in value order. */
    static final String ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    /** A reset code is 16 characters: 80 bits. */
    static final int CODE_CHARS = 16;
    /** The characters in one group of the displayed and typed code. */
    static final int GROUP = 4;
    /** The card's prefix, which the typed form may repeat. */
    static final String PREFIX = "NWR";

    /**
     * The first {@code chars} characters of data, five bits each, most significant bit first.
     *
     * @throws IllegalArgumentException for null data, a negative count, or data with fewer than 5 * chars bits
     */
    static String encode(byte[] data, int chars) {
        if (data == null || chars < 0) {
            throw new IllegalArgumentException("no data or a negative length");
        }
        if ((long) chars * 5 > (long) data.length * 8) {
            throw new IllegalArgumentException("the data has fewer than " + chars + " characters of bits");
        }
        StringBuilder sb = new StringBuilder(chars);
        for (int c = 0; c < chars; c++) {
            int v = 0;
            for (int k = 0; k < 5; k++) {
                long bit = (long) c * 5 + k;
                v = (v << 1) | ((data[(int) (bit >>> 3)] >>> (7 - (int) (bit & 7))) & 1);
            }
            sb.append(ALPHABET.charAt(v));
        }
        return sb.toString();
    }

    /**
     * The 16-character code a person typed, or null: dashes and spaces dropped, upper case, O to 0, I and L to 1, and
     * a leading "NWR" dropped only when 19 characters remain. Any U, any other character, or any length but 16 is null.
     */
    static String normalise(String typed) {
        String s = prepare(typed);
        if (s == null || s.length() != CODE_CHARS) {
            return null;
        }
        for (int i = 0; i < s.length(); i++) {
            if (ALPHABET.indexOf(s.charAt(i)) < 0) {
                return null;
            }
        }
        return s;
    }

    /**
     * 0 when typed reads as expected16; else the first group of four (1..4), left to right, that is short, holds a
     * character outside the alphabet, or differs. Extra characters past the sixteenth are a group 4 error. A null or
     * empty typed is group 1. No KDF runs and nothing is counted.
     *
     * @throws IllegalArgumentException when expected16 is not 16 alphabet characters
     */
    static int wrongGroup(String expected16, String typed) {
        if (expected16 == null || expected16.length() != CODE_CHARS) {
            throw new IllegalArgumentException("the expected code is not " + CODE_CHARS + " characters");
        }
        for (int i = 0; i < CODE_CHARS; i++) {
            if (ALPHABET.indexOf(expected16.charAt(i)) < 0) {
                throw new IllegalArgumentException("the expected code is not Crockford");
            }
        }
        String s = prepare(typed);
        if (s == null) {
            return 1;
        }
        for (int g = 0; g < CODE_CHARS / GROUP; g++) {
            int from = g * GROUP;
            int to = from + GROUP;
            if (s.length() < to) {
                return g + 1;
            }
            for (int i = from; i < to; i++) {
                char ch = s.charAt(i);
                if (ALPHABET.indexOf(ch) < 0 || ch != expected16.charAt(i)) {
                    return g + 1;
                }
            }
        }
        return s.length() == CODE_CHARS ? 0 : CODE_CHARS / GROUP;
    }

    /** Dashes and spaces dropped, upper case, the aliases mapped, a 19-character "NWR..." stripped; null for null. */
    private static String prepare(String typed) {
        if (typed == null) {
            return null;
        }
        StringBuilder sb = new StringBuilder(typed.length());
        for (int i = 0; i < typed.length(); i++) {
            char ch = typed.charAt(i);
            if (ch == '-' || ch == ' ') {
                continue;
            }
            // Locale.ROOT upper case, one ASCII character at a time: a non-ASCII character is never folded into the
            // alphabet (the dotless i would become I, then 1), so it stays and is refused.
            if (ch < 0x80) {
                ch = String.valueOf(ch).toUpperCase(Locale.ROOT).charAt(0);
            }
            if (ch == 'O') {
                ch = '0';
            } else if (ch == 'I' || ch == 'L') {
                ch = '1';
            }
            sb.append(ch);
        }
        String s = sb.toString();
        if (s.length() == PREFIX.length() + CODE_CHARS && s.startsWith(PREFIX)) {
            s = s.substring(PREFIX.length());
        }
        return s;
    }
}
