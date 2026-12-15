package com.nowhere.chooser;

import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.Set;

/** Cases for RelaySwitch (NWP-20261216-07) and RelayOwnerSwitch (NWP-20261230-12, K8-K11). An exception in a case is
 *  a FAIL, not a crash. The ICCIDs are test values, not a real SIM's. Each failed check prints "--- FAIL <case> ...",
 *  so a mutant is convicted by a named case. */
public final class RelaySwitchCases {
    private static int failed = 0, ran = 0;

    private static void check(String name, boolean cond) {
        ran++;
        if (!cond) { failed++; System.out.println("--- FAIL " + name); }
    }

    public static void main(String[] args) {
        try {
            run();
        } catch (Throwable t) {
            failed++;
            System.out.println("--- FAIL threw " + t);
        }
        System.out.println(ran + " checks, " + failed + " failed");
        System.exit(failed == 0 ? 0 : 1);
    }

    private static final String A = "89010000000000000011";
    private static final String B = "89010000000000000012";
    private static final String LINE_A = "3|" + A + "|bGFiZWw=|open|1";
    private static final String LINE_B = "4|" + B + "||notify|2";

    private static void st(String reply, RelayOwnerSwitch.State want) {
        String n = reply == null ? "null" : "\"" + reply.replace("\n", "\\n") + "\"";
        check("K8 " + n + " is " + want, RelayOwnerSwitch.state(reply) == want);
    }

    private static void word(String name, String got, String want) {
        check("K11 " + name + " byte for byte", want.equals(got));
    }

    private static Set<String> off(String... lines) { return RelaySwitch.offIccids(Arrays.asList(lines)); }

    private static void run() {
        // K1: no RELAY-OFF line -> on (the default), for a bound SIM, an empty reply, a failed one and no reply.
        check("K1 no RELAY-OFF line, bound SIM is on", RelaySwitch.isOn(A, off("OK", LINE_A, LINE_B)));
        check("K1 marks only, SIM is on", RelaySwitch.isOn(A, off("OK", LINE_A, "MINE " + B, "REBUILT")));
        check("K1 empty reply gives no mark", RelaySwitch.offIccids(Collections.<String>emptyList()).isEmpty());
        check("K1 null reply gives no mark", RelaySwitch.offIccids(null).isEmpty());
        check("K1 null set is on", RelaySwitch.isOn(A, null));
        check("K1 BUSY reply gives no mark", off("BUSY", "RELAY-OFF " + A).isEmpty());
        check("K1 NONE reply gives no mark", off("NONE", "RELAY-OFF " + A).isEmpty());

        // K2: the SIM's own RELAY-OFF line -> off; the line's whitespace does not matter.
        check("K2 RELAY-OFF for the SIM is off", !RelaySwitch.isOn(A, off("OK", LINE_A, "RELAY-OFF " + A)));
        check("K2 RELAY-OFF with spaces is off", !RelaySwitch.isOn(A, off("OK", LINE_A, "  RELAY-OFF   " + A + "  ")));
        check("K2 RELAY-OFF before DAMAGED is off", !RelaySwitch.isOn(A, off("OK", LINE_A, "RELAY-OFF " + A, "DAMAGED")));
        check("K2 the set holds the ICCID", off("OK", LINE_A, "RELAY-OFF " + A).equals(Collections.singleton(A)));

        // K3: a trailing 'f' filler on either side is the same SIM (BindFormFields.iccEq).
        check("K3 filler on the mark is off", !RelaySwitch.isOn(A, off("OK", LINE_A, "RELAY-OFF " + A + "f")));
        check("K3 filler on the form is off", !RelaySwitch.isOn(A + "F", off("OK", LINE_A, "RELAY-OFF " + A)));
        check("K3 upper case mark is off", !RelaySwitch.isOn(A, off("OK", LINE_A, "RELAY-OFF " + A.toUpperCase() + "F")));

        // K4: another SIM's line, a binding line holding '|', an empty mark and an empty ICCID leave this SIM on.
        check("K4 another SIM's RELAY-OFF leaves it on", RelaySwitch.isOn(A, off("OK", LINE_A, LINE_B, "RELAY-OFF " + B)));
        check("K4 the other SIM is off", !RelaySwitch.isOn(B, off("OK", LINE_A, LINE_B, "RELAY-OFF " + B)));
        check("K4 a line with '|' is no mark", off("OK", "RELAY-OFF " + A + "|x").isEmpty());
        check("K4 an empty mark is skipped", off("OK", "RELAY-OFF ", "RELAY-OFF").isEmpty());
        check("K4 an empty form ICCID is on", RelaySwitch.isOn("", off("OK", "RELAY-OFF " + A)));
        check("K4 a header line is no mark", off("RELAY-OFF " + A).isEmpty());

        // K5: OK and OK UNCHANGED -> the wanted state, both ways.
        List<String> good = Arrays.asList("OK", "OK\n", "OK UNCHANGED", "OK UNCHANGED\n");
        for (String r : good) {
            check("K5 " + r.trim() + " turns it on", RelaySwitch.afterSet(r, true, false));
            check("K5 " + r.trim() + " turns it off", !RelaySwitch.afterSet(r, false, true));
        }

        // K6: every other reply, and no reply, keeps the previous state, both ways.
        List<String> bad = Arrays.asList("NOTFOUND", "NOTFOUND\n", "ERR damaged", "ERR io", "ERR", "BUSY", "DENIED", "",
                "OK NOTREBUILT", "OKAY", null);
        for (String r : bad) {
            String n = r == null ? "null" : "\"" + r.trim() + "\"";
            check("K6 " + n + " keeps it off", !RelaySwitch.afterSet(r, true, false));
            check("K6 " + n + " keeps it on", RelaySwitch.afterSet(r, false, true));
        }

        // K7 (NWP-20261220-21): flagOff is true only for an OK reply holding the exact line "RELAY-FLAG OFF".
        check("K7 OK with RELAY-FLAG OFF is off", RelaySwitch.flagOff(Arrays.asList("OK", LINE_A, "RELAY-OFF " + A, "RELAY-FLAG OFF", "DAMAGED")));
        check("K7 OK with only RELAY-FLAG OFF is off", RelaySwitch.flagOff(Arrays.asList("OK", LINE_A, "RELAY-FLAG OFF")));
        check("K7 OK without the line is not off", !RelaySwitch.flagOff(Arrays.asList("OK", LINE_A, "RELAY-OFF " + A, "DAMAGED")));
        check("K7 a lookalike line is not off", !RelaySwitch.flagOff(Arrays.asList("OK", LINE_A, "RELAY-FLAG OFF x")));
        check("K7 other lookalikes are not off", !RelaySwitch.flagOff(Arrays.asList("OK", "RELAY-FLAG ON", "RELAY-FLAG", "RELAY-OFF FLAG", "relay-flag off")));
        check("K7 the line as header is not off", !RelaySwitch.flagOff(Arrays.asList("RELAY-FLAG OFF")));
        check("K7 NONE is not off", !RelaySwitch.flagOff(Arrays.asList("NONE")));
        check("K7 NONE with the line is not off", !RelaySwitch.flagOff(Arrays.asList("NONE", "RELAY-FLAG OFF")));
        check("K7 BUSY is not off", !RelaySwitch.flagOff(Arrays.asList("BUSY")));
        check("K7 BUSY with the line is not off", !RelaySwitch.flagOff(Arrays.asList("BUSY", "RELAY-FLAG OFF")));
        check("K7 ERR damaged is not off", !RelaySwitch.flagOff(Arrays.asList("ERR damaged")));
        check("K7 ERR damaged with the line is not off", !RelaySwitch.flagOff(Arrays.asList("ERR damaged", "RELAY-FLAG OFF")));
        check("K7 an OK-prefixed header is not off", !RelaySwitch.flagOff(Arrays.asList("OKAY", "RELAY-FLAG OFF")));
        check("K7 null is not off", !RelaySwitch.flagOff(null));
        check("K7 empty is not off", !RelaySwitch.flagOff(Collections.<String>emptyList()));
        check("K7 a null header is not off", !RelaySwitch.flagOff(Arrays.asList((String) null, "RELAY-FLAG OFF")));

        // K8 (NWP-20261230-12): RelayOwnerSwitch.state reads a GET-RELAY-OWNER reply: trimmed "1" ON, "0" OFF, "NA"
        // NOT_HERE, and everything else -- no reply, ERR, DENIED, an older daemon's answer -- UNKNOWN.
        st("1", RelayOwnerSwitch.State.ON);
        st("0", RelayOwnerSwitch.State.OFF);
        st(" 1\n", RelayOwnerSwitch.State.ON);
        st("0\n", RelayOwnerSwitch.State.OFF);
        st("NA", RelayOwnerSwitch.State.NOT_HERE);
        st(" NA\n", RelayOwnerSwitch.State.NOT_HERE);
        st("", RelayOwnerSwitch.State.UNKNOWN);
        st(null, RelayOwnerSwitch.State.UNKNOWN);
        st("ERR", RelayOwnerSwitch.State.UNKNOWN);
        st("DENIED", RelayOwnerSwitch.State.UNKNOWN);
        st("OK", RelayOwnerSwitch.State.UNKNOWN);
        st("na", RelayOwnerSwitch.State.UNKNOWN);
        st("10", RelayOwnerSwitch.State.UNKNOWN);

        // K9: the row is shown only for ON and OFF.
        check("K9 ON is shown", RelayOwnerSwitch.shown(RelayOwnerSwitch.State.ON));
        check("K9 OFF is shown", RelayOwnerSwitch.shown(RelayOwnerSwitch.State.OFF));
        check("K9 NOT_HERE is not shown", !RelayOwnerSwitch.shown(RelayOwnerSwitch.State.NOT_HERE));
        check("K9 UNKNOWN is not shown", !RelayOwnerSwitch.shown(RelayOwnerSwitch.State.UNKNOWN));
        check("K9 null is not shown", !RelayOwnerSwitch.shown(null));
        check("K9 the four states", RelayOwnerSwitch.State.values().length == 4);

        // K10: the SET request byte for byte (daemonCmd adds the final newline).
        check("K10 request(true)", "SET-RELAY-OWNER\n1".equals(RelayOwnerSwitch.request(true)));
        check("K10 request(false)", "SET-RELAY-OWNER\n0".equals(RelayOwnerSwitch.request(false)));

        // K11: the eight words byte for byte, as the decision's New words list them.
        word("ROW", RelayOwnerSwitch.ROW, "Call relay (beta)");
        word("ROW_SUB", RelayOwnerSwitch.ROW_SUB, "Let your other phones answer calls to this phone's SIMs");
        word("TITLE", RelayOwnerSwitch.TITLE, "Call relay");
        word("INTRO", RelayOwnerSwitch.INTRO, "A beta setting. While it is on, each SIM in Lines & calls \u203a SIM lines gets its own \"Answer on my other phones\" switch.");
        word("SWITCH", RelayOwnerSwitch.SWITCH, "Turn on the call relay");
        word("NOTE", RelayOwnerSwitch.NOTE, "Off by default. Turning it off stops the relay on this phone.");
        word("NOT_HERE_LINE", RelayOwnerSwitch.NOT_HERE_LINE, "This build does not offer the call relay.");
        word("READ_FAILED", RelayOwnerSwitch.READ_FAILED, "The call relay setting couldn't be read right now \u2014 open this screen again to retry.");
    }
}
