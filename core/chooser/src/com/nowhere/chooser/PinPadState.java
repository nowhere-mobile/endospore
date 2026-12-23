package com.nowhere.chooser;

/**
 * NWP-20261218-17: the digits typed on the cold-lock PIN pad (backlog section C, "At the cold-lock unlock, a profile
 * with a Session PIN should get a number pad, not the full keyboard"). Chester, 2026-11-15: a PIN pad with no text
 * field, the way Android's own keyguard PIN screen works.
 *
 * The digits live in one fixed char buffer and nowhere else: this class never builds a String from them, and every
 * slot it gives up is zeroed (delete, clear, toCharsAndWipe). The resume submit path takes a String, as the passphrase
 * path does, so ChooserActivity.resumeEntry makes that String from the array toCharsAndWipe returns and then zeroes
 * the array; the pad's own buffer is already empty by then.
 *
 * Pure java.lang, so test-pin-pad-java.sh compiles it as-is. UI thread only: no locking.
 */
final class PinPadState {
    /** The longest Session PIN the profile screen accepts (4 to 16 digits). A 17th digit is ignored. */
    static final int MAX_LENGTH = 16;

    private final char[] buf = new char[MAX_LENGTH];
    private int len = 0;

    /** Adds one digit at the end. Ignored when the pad already holds MAX_LENGTH digits. */
    boolean append(char digit) {
        if (digit < '0' || digit > '9') throw new IllegalArgumentException("not a digit");
        if (len >= MAX_LENGTH) return false;
        buf[len++] = digit;
        return true;
    }

    /** Removes the last digit and zeroes its slot. Does nothing on an empty pad. */
    void delete() {
        if (len == 0) return;
        len--;
        buf[len] = '\0';
    }

    /** Zeroes every slot and empties the pad. */
    void clear() {
        java.util.Arrays.fill(buf, '\0');
        len = 0;
    }

    int length() {
        return len;
    }

    /** The digit at {@code i}, for drawing it while the eye is on. */
    char charAt(int i) {
        if (i < 0 || i >= len) throw new IndexOutOfBoundsException();
        return buf[i];
    }

    /** Hands the digits over in a new array of exactly length() chars and empties the pad. The caller zeroes the
     *  array when it is done with it. */
    char[] toCharsAndWipe() {
        char[] out = java.util.Arrays.copyOf(buf, len);
        clear();
        return out;
    }

    /** NWP-20270101-15: the gate's evidence line for where the pad sits on one appearance (backlog section C, the
     *  2026-12-16 note: the pad's position moves between appearances). Pixels, counts and fixed view names only:
     *  {@code why} is "enter" or "resume" (anything else prints "other"), any negative number prints -1, and
     *  {@code belowShown} is a comma list of fixed view names ("-" when null or empty). Never a digit of the PIN. */
    static String placeLine(String why, int padTop, int scrollY, int viewH, int contentH, int resultLines,
            String belowShown) {
        String w = "enter".equals(why) || "resume".equals(why) ? why : "other";
        String shown = belowShown == null || belowShown.isEmpty() ? "-" : belowShown;
        return "pin pad place (" + w + "): top=" + place(padTop) + " scroll=" + place(scrollY) + " view=" + place(viewH)
                + " content=" + place(contentH) + " result_lines=" + place(resultLines) + " shown=" + shown;
    }

    private static int place(int n) {
        return n < 0 ? -1 : n;
    }
}
