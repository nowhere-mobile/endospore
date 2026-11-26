package com.nowhere.chooser;

import java.util.Arrays;
import java.util.Base64;
import java.util.List;

/**
 * NWP-20261217-11: RelayCalls and SettingsRows.calls, compiled unchanged and run by
 * core/vendor-common/bin/test-relay-calls-java.sh. Exit 1 on any failure. Each check is named "CASE <name>".
 *
 * The replies are the ones core/agent/relay_pair.go writes (RELAY-STATUS: "OK", then "<iccid> on|off <label_b64>";
 * RELAY-PAIR / RELAY-OFF: one line), as DaemonSocket.roundTripLines and sendDaemon hand them over (trimmed).
 */
public class RelayCallsCases {
    static int fails = 0;

    static final String ICCID1 = "89440000000000000731";
    static final String ICCID2 = "89440000000000000742";

    static String b64(String s) {
        return Base64.getEncoder().encodeToString(s.getBytes(java.nio.charset.StandardCharsets.UTF_8));
    }

    static void check(String name, boolean ok, String got) {
        if (ok) System.out.println("--- PASS: CASE " + name);
        else { System.out.println("--- FAIL: CASE " + name + ": " + got); fails++; }
    }

    static String show(List<RelayCalls.Row> rows) {
        StringBuilder b = new StringBuilder("[");
        for (RelayCalls.Row r : rows) b.append(r.iccid).append('/').append(r.on).append('/').append(r.label).append(' ');
        return b.append(']').toString();
    }

    public static void main(String[] a) {
        // R1: an OK reply with two SIMs -> two rows, their states and labels.
        List<RelayCalls.Row> rows = RelayCalls.parse(Arrays.asList("OK",
                ICCID1 + " on " + b64("Work SIM été"), ICCID2 + " off " + b64("Home")));
        check("R1-two-sims", rows.size() == 2
                && rows.get(0).iccid.equals(ICCID1) && rows.get(0).on && "Work SIM été".equals(rows.get(0).label)
                && rows.get(1).iccid.equals(ICCID2) && !rows.get(1).on && "Home".equals(rows.get(1).label)
                && RelayCalls.shows(rows), show(rows));
        // An OK with no SIM: no row.
        rows = RelayCalls.parse(Arrays.asList("OK"));
        check("R1-ok-no-sim", rows.isEmpty() && !RelayCalls.shows(rows), show(rows));

        // R2: every non-OK first line -> no rows, shows false, even with SIM-shaped lines after it.
        for (String first : new String[]{"OFF", "BUSY", "DENIED", "ERR-NOTSTORED", "ERR-NOSESSION", "ERR", "", "OK UNCHANGED", "ok"}) {
            rows = RelayCalls.parse(Arrays.asList(first, ICCID1 + " on " + b64("Work")));
            check("R2-not-ok-" + (first.isEmpty() ? "empty" : first.replace(' ', '_')), rows.isEmpty() && !RelayCalls.shows(rows), show(rows));
        }
        rows = RelayCalls.parse(null);
        check("R2-not-ok-null", rows.isEmpty() && !RelayCalls.shows(rows), show(rows));
        rows = RelayCalls.parse(Arrays.<String>asList());
        check("R2-not-ok-no-line", rows.isEmpty() && !RelayCalls.shows(rows), show(rows));
        check("R2-shows-null", !RelayCalls.shows(null), "shows(null) true");

        // R3: a two-field (old agent) line, a state "maybe", a line with no state and a four-field line are skipped.
        rows = RelayCalls.parse(Arrays.asList("OK", ICCID1 + " on", ICCID2 + " maybe " + b64("Home"),
                ICCID1 + "  " + b64("Home"), ICCID2 + " on " + b64("Home") + " extra"));
        check("R3-bad-lines-skipped", rows.isEmpty() && !RelayCalls.shows(rows), show(rows));
        rows = RelayCalls.parse(Arrays.asList("OK", ICCID1 + " maybe " + b64("Work"), ICCID2 + " off " + b64("Home")));
        check("R3-good-line-kept", rows.size() == 1 && rows.get(0).iccid.equals(ICCID2) && !rows.get(0).on, show(rows));

        // R4: "-" and an undecodable label -> the row stays, its label null.
        rows = RelayCalls.parse(Arrays.asList("OK", ICCID1 + " on -", ICCID2 + " off %%not-base64%%"));
        check("R4-null-labels", rows.size() == 2 && rows.get(0).label == null && rows.get(0).on
                && rows.get(1).label == null && !rows.get(1).on, show(rows));

        // R5 / R6: toggled.
        for (String r : new String[]{"OK", "OK UNCHANGED"})
            check("R5-done-" + r.replace(' ', '_'), RelayCalls.toggled(r) == RelayCalls.Toggle.DONE, String.valueOf(RelayCalls.toggled(r)));
        for (String r : new String[]{"ERR-NOTOWNER", "ERR-OFF", "BUSY", "ERR", "DENIED", "ERR-NOTSTORED", "OFF", "", null})
            check("R6-revert-" + (r == null ? "null" : r.isEmpty() ? "empty" : r),
                    RelayCalls.toggled(r) == RelayCalls.Toggle.REVERT, String.valueOf(RelayCalls.toggled(r)));

        // R7 / R8: SettingsRows.calls -- a stored, online session with a name only.
        check("R7-calls-local", !SettingsRows.calls("LOCAL", false, true), "true for a throwaway (LOCAL)");
        check("R7-calls-offline", !SettingsRows.calls("LOCAL", true, true), "true for an offline sign-in (LOCAL + offline)");
        check("R7-calls-stored-offline", !SettingsRows.calls("STORED", true, true), "true for STORED + offline");
        check("R7-calls-unknown", !SettingsRows.calls("UNKNOWN", false, true) && !SettingsRows.calls("CHECKING", false, true)
                && !SettingsRows.calls(null, false, true) && !SettingsRows.calls("", false, true), "true for an unproven type");
        check("R7-calls-no-name", !SettingsRows.calls("STORED", false, false), "true without a name");
        check("R8-calls-stored-online", SettingsRows.calls("STORED", false, true), "false for a stored, online session");

        System.out.println(fails == 0 ? "all cases passed" : fails + " case(s) failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
