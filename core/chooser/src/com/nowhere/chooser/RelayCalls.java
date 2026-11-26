package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.List;

/**
 * NWP-20261217-11: the reply rules of the Profile app's Settings > Calls screen, the call relay's profile switch
 * (docs/call-relay.md 6.2a: per SIM the profile owns, in the vault, roams, default off). The agent verbs are
 * core/agent/relay_pair.go's (NWP-20261214-02):
 *
 *   RELAY-STATUS -> "OK", then "<iccid> on|off <label_b64>" per SIM a good bindings line binds to the
 *                   profile ("-" for an empty label); anything else (OFF, BUSY, DENIED, ERR-NOTSTORED, ERR, ...) is no
 *                   answer, so the Settings row is hidden.
 *   RELAY-PAIR / RELAY-OFF -> one line; "OK" and "OK UNCHANGED" mean the vault holds the asked state, every other
 *                   reply means nothing changed and the switch goes back.
 *
 * Pure java.lang / java.util so a javac suite compiles it off the build host
 * (core/vendor-common/bin/test-relay-calls-java.sh).
 */
final class RelayCalls {
    private RelayCalls() {}

    /** One SIM the profile owns on this phone. label is the binding's label, or null when it has none or it does not
     *  decode; the screen never shows the ICCID in its place. */
    static final class Row {
        final String iccid;
        final boolean on;
        final String label;

        Row(String iccid, boolean on, String label) {
            this.iccid = iccid;
            this.on = on;
            this.label = label;
        }
    }

    /** What a RELAY-PAIR or RELAY-OFF reply means for the switch that sent it. */
    enum Toggle { DONE, REVERT }

    /** The rows of a RELAY-STATUS reply. Rows only when the first line is exactly "OK"; a line that is not three fields
     *  or whose state is not on/off is skipped. */
    static List<Row> parse(List<String> reply) {
        if (reply == null || reply.isEmpty() || !"OK".equals(reply.get(0))) return Collections.emptyList();
        ArrayList<Row> rows = new ArrayList<>();
        for (int i = 1; i < reply.size(); i++) {
            String line = reply.get(i);
            if (line == null) continue;
            String[] f = line.trim().split(" ");
            if (f.length != 3 || f[0].isEmpty()) continue;
            boolean on;
            if ("on".equals(f[1])) on = true;
            else if ("off".equals(f[1])) on = false;
            else continue;
            rows.add(new Row(f[0], on, label(f[2])));
        }
        return rows;
    }

    /** The label field: "-" or one that is not base64 of UTF-8 text is null. */
    static String label(String b64) {
        if (b64 == null || b64.isEmpty() || "-".equals(b64)) return null;
        try {
            String s = new String(Base64.getDecoder().decode(b64), "UTF-8");
            s = s.trim();
            return s.isEmpty() || s.indexOf('\uFFFD') >= 0 ? null : s;
        } catch (Exception e) { // not base64 (IllegalArgumentException); UTF-8 is always there
            return null;
        }
    }

    /** Settings shows the "Calls" row when the profile owns at least one SIM on this phone. */
    static boolean shows(List<Row> rows) {
        return rows != null && !rows.isEmpty();
    }

    /** DONE for "OK" and "OK UNCHANGED"; REVERT for every other reply (ERR-NOTOWNER, ERR-OFF, BUSY, ERR, "", null). */
    static Toggle toggled(String reply) {
        return "OK".equals(reply) || "OK UNCHANGED".equals(reply) ? Toggle.DONE : Toggle.REVERT;
    }
}
