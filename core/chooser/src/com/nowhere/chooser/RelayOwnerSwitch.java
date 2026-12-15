package com.nowhere.chooser;

/** NWP-20261230-12 (docs/product-decisions.md 2026-12-13, "an owner switch turns the call relay on, on beta images
 *  only, without a new build"): the owner's call-relay switch, Owner settings › This phone › Call relay (beta). The
 *  daemon half is phone-RSa's: "GET-RELAY-OWNER\n" answers "NA" (the ring does not allow the switch), "0" or "1", and
 *  "DENIED" outside the user-0 gate; "SET-RELAY-OWNER\n<0|1>\n" answers OK, ERR, ERR-NA or DENIED. An older daemon's
 *  answer to an unknown verb is none of "0", "1" or "NA", so the row stays hidden.
 *  Pure java.lang, so test-relay-switch-java.sh compiles it as-is (K8-K11). It keeps no state and logs nothing. */
final class RelayOwnerSwitch {
    private RelayOwnerSwitch() {}

    /** What a GET-RELAY-OWNER reply says: on, off, not offered on this build, or not known. */
    enum State { ON, OFF, NOT_HERE, UNKNOWN }

    /** The row on the This phone page. */
    static final String ROW = "Call relay (beta)";
    static final String ROW_SUB = "Let your other phones answer calls to this phone's SIMs";
    /** The screen. */
    static final String TITLE = "Call relay";
    static final String INTRO = "A beta setting. While it is on, each SIM in Lines & calls › SIM lines gets its own \"Answer on my other phones\" switch.";
    static final String SWITCH = "Turn on the call relay";
    static final String NOTE = "Off by default. Turning it off stops the relay on this phone.";
    static final String NOT_HERE_LINE = "This build does not offer the call relay.";
    static final String READ_FAILED = "The call relay setting couldn't be read right now — open this screen again to retry.";

    /** A GET-RELAY-OWNER reply, trimmed: "1" ON, "0" OFF, "NA" NOT_HERE; anything else (null, "", ERR, DENIED, an older
     *  daemon's unknown-verb answer) UNKNOWN. */
    static State state(String reply) {
        String t = reply == null ? "" : reply.trim();
        if (t.equals("1")) return State.ON;
        if (t.equals("0")) return State.OFF;
        if (t.equals("NA")) return State.NOT_HERE;
        return State.UNKNOWN;
    }

    /** The row is shown only when the daemon answered a state: ON or OFF. */
    static boolean shown(State s) {
        return s == State.ON || s == State.OFF;
    }

    /** The SET request; daemonCmd adds the final newline. */
    static String request(boolean on) {
        return "SET-RELAY-OWNER\n" + (on ? "1" : "0");
    }
}
