package com.nowhere.chooser;

/** NWP-20261216-07 (docs/call-relay.md 6.2a, slice R2): the call-relay gate switch of one SIM, on owner mode's SIM
 *  binding form. GET-BINDINGS lists, after its binding lines, one "RELAY-OFF <iccid>" per SIM whose switch is off
 *  (relayOffReply, core/agent/bindings.go); a SIM with no such line is on, the default. SET-SIM-RELAY
 *  ("SET-SIM-RELAY\n<iccid>\n<0|1>\n") answers OK | OK UNCHANGED | NOTFOUND | ERR damaged | ERR io | ERR | BUSY.
 *  Pure java.* so test-relay-switch-java.sh runs it under javac. It keeps no state and logs nothing. */
final class RelaySwitch {
    private RelaySwitch() {}

    /** The ICCIDs a GET-BINDINGS reply lists as RELAY-OFF. Read as BindingMarks.parse reads its marks: only an OK
     *  reply has marks (null, empty, NONE, BUSY, ERR damaged give none), a line holding '|' is a binding line and
     *  never a mark, and an empty ICCID is skipped. */
    static java.util.Set<String> offIccids(java.util.List<String> lines) {
        java.util.Set<String> off = new java.util.LinkedHashSet<>();
        if (lines == null || lines.isEmpty() || lines.get(0) == null || !lines.get(0).startsWith("OK")) return off;
        for (int i = 1; i < lines.size(); i++) {
            String t = lines.get(i) == null ? "" : lines.get(i).trim();
            if (t.startsWith("RELAY-OFF ") && t.indexOf('|') < 0) {
                String m = t.substring(10).trim();
                if (!m.isEmpty()) off.add(m);
            }
        }
        return off;
    }

    /** True unless a RELAY-OFF mark names this SIM (BindFormFields.iccEq, so a trailing 'F' filler is one SIM). */
    static boolean isOn(String iccid, java.util.Set<String> off) {
        if (off != null) for (String m : off) if (BindFormFields.iccEq(iccid, m)) return false;
        return true;
    }

    /** The switch's state after a SET-SIM-RELAY reply: wanted for exactly OK or OK UNCHANGED, else previous. */
    static boolean afterSet(String reply, boolean wanted, boolean previous) {
        String t = reply == null ? "" : reply.trim();
        return t.equals("OK") || t.equals("OK UNCHANGED") ? wanted : previous;
    }
}
