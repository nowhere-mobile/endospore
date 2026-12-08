package com.nowhere.relay.ring;

/**
 * The words of phone B's in-call screen (docs/call-relay.md 5.4, 6.5; NWP-20261221-03). Pure java.lang. "Mute",
 * "Unmute", "Hang up" and the mm:ss timer are the gate's own (core/chooser IncomingCallActivity); "Keypad" and "Hide
 * keypad" are new (the 2026-11-20 farm-mockup decision covers them). The number, label and VIA lines are
 * {@link RingText}'s. There are no ended-call words here: R6 owns them (call-relay.md 14).
 */
public final class InCallText {

    public static final String MUTE = "Mute";
    public static final String UNMUTE = "Unmute";
    public static final String HANG_UP = "Hang up";
    public static final String KEYPAD = "Keypad";
    public static final String HIDE_KEYPAD = "Hide keypad";

    /** The 12-key pad, row by row: three columns, four rows. */
    public static final String KEYS = "123456789*0#";

    private InCallText() {}

    /** The gate's timer: minutes and seconds, each zero-padded to two digits; minutes run past 59. */
    public static String timer(long seconds) {
        long s = Math.max(0L, seconds);
        return pad(s / 60) + ":" + pad(s % 60);
    }

    /** Mute and Keypad act only when the call has its media (a PhoneBCall); Hang up always acts. */
    public static boolean controlsLive(boolean hasCall) {
        return hasCall;
    }

    /** The mute button's word: "Unmute" while muted, else "Mute". */
    public static String muteLabel(boolean muted) {
        return muted ? UNMUTE : MUTE;
    }

    /** The keypad button's word: "Hide keypad" while the pad shows, else "Keypad". */
    public static String keypadLabel(boolean shown) {
        return shown ? HIDE_KEYPAD : KEYPAD;
    }

    private static String pad(long v) {
        return v < 10 ? "0" + v : Long.toString(v);
    }
}
