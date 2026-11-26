package com.nowhere.relay.ring;

/**
 * The ring screen's and the notification's words (docs/call-relay.md 6.5; NWP-20261217-13). Pure java.lang. The
 * inputs are the caller's number and the SIM's label as phone A sent them; there is no call-id input, so no word on
 * the screen can carry the call id. "Incoming call", "Unknown", "Answer" and "Decline" are the gate's own words
 * (core/chooser IncomingCallActivity); "via your other phone" is the design's (6.5).
 */
public final class RingText {

    public static final String TITLE = "Incoming call";
    public static final String UNKNOWN = "Unknown";
    public static final String VIA = "via your other phone";
    public static final String ANSWER = "Answer";
    public static final String DECLINE = "Decline";

    private RingText() {}

    /** The number line: the number, or "Unknown" when phone A sent none. */
    public static String number(String number) {
        String n = number == null ? "" : number.trim();
        return n.isEmpty() ? UNKNOWN : n;
    }

    /** The SIM label line: the label, or "" when phone A sent none (the screen then hides the line). */
    public static String label(String label) {
        return label == null ? "" : label.trim();
    }

    /** The screen's lines, top to bottom: title, number, label (may be ""), "via your other phone". */
    public static String[] lines(String number, String label) {
        return new String[] { TITLE, number(number), label(label), VIA };
    }

    /** The notification's body: the number, then the label when there is one, then "via your other phone". */
    public static String notificationBody(String number, String label) {
        String l = label(label);
        return number(number) + (l.isEmpty() ? "" : " · " + l) + " · " + VIA;
    }
}
