package com.nowhere.chooser;

/**
 * NWP-20261213-06: SettingsRows, compiled unchanged and run by core/vendor-common/bin/test-settings-tab-java.sh. Exit 1
 * on any failure.
 *
 * The expected values are a table written out by hand from the code before this slice (showSecurity, showPreferences
 * and showConfirm), never computed from SettingsRows: a session per column, a rule per row. An OFFLINE sign-in reports
 * LOCAL, so "offline" is LOCAL + offline and "throwaway" is LOCAL and not offline. The columns past "unknown" are the
 * inputs the probe does not send together today; they pin that each rule keeps its exact formula there too.
 *
 * Each check is named "CASE <rule>-<session>" and holds both hasName values; the net checks are named by what is offered.
 */
public class SettingsTabCases {
    static int fails = 0;

    // label, sessionType, offline
    static final String[] LABEL = {"stored", "offline", "throwaway", "unknown", "checking", "stored-offline",
            "unknown-offline", "null"};
    static final String[] TYPE = {"STORED", "LOCAL", "LOCAL", "UNKNOWN", "CHECKING", "STORED", "UNKNOWN", null};
    static final boolean[] OFFLINE = {false, true, false, false, false, true, true, false};

    // One character per session above, T = shown. NAMED rows are with a name; without one the named rules are all F.
    static final String NOT_LOCAL      = "TFFTTTTT"; // passKeyPin, securityKey, pin, tie, helpSheet
    // NWP-20261122-22: no carriedAccess, yourApps or held row: SettingsRows no longer has those rules, because the
    // Settings tab no longer draws the rows (their doors are the Apps tab's, test-apps-menu-java.sh and
    // test-carried-access-java.sh pin them). They were NOT_THROWAWAY, NOT_THROWAWAY and "TFFTTFFT".
    static final String NOT_THROWAWAY  = "TTFTTTTT"; // standby, configuration, simLine
    static final String ALWAYS         = "TTTTTTTT"; // vpn, timeZone
    static final String THROWAWAY_ONLY = "FFTFFFFF"; // throwawayNote
    static final String STORED_ONLINE  = "TFFFFFFF"; // calls (NWP-20261217-11): the RELAY-* verbs need a stored, online session
    static final String NEVER          = "FFFFFFFF";

    interface Rule {
        boolean at(String type, boolean offline, boolean hasName);
    }

    static void check(String name, boolean ok, String got) {
        if (ok) System.out.println("--- PASS: CASE " + name);
        else { System.out.println("--- FAIL: CASE " + name + ": " + got); fails++; }
    }

    /** One check per session: the rule with a name against named, without one against unnamed. */
    static void rule(String name, Rule r, String named, String unnamed) {
        for (int i = 0; i < LABEL.length; i++) {
            boolean wn = named.charAt(i) == 'T', wu = unnamed.charAt(i) == 'T';
            boolean gn = r.at(TYPE[i], OFFLINE[i], true), gu = r.at(TYPE[i], OFFLINE[i], false);
            check(name + "-" + LABEL[i], gn == wn && gu == wu,
                    "with a name " + gn + " (want " + wn + "), without " + gu + " (want " + wu + ")");
        }
    }

    /** net with one offered set, over every session and both hasName values: shown only where !local and something is. */
    static void net(String name, boolean mobile, boolean hotspot, boolean loc, String want) {
        StringBuilder bad = new StringBuilder();
        for (int i = 0; i < LABEL.length; i++) {
            for (boolean hasName : new boolean[]{true, false}) {
                boolean got = SettingsRows.net(TYPE[i], OFFLINE[i], hasName, mobile, hotspot, loc);
                if (got != (want.charAt(i) == 'T')) bad.append(LABEL[i]).append(hasName ? "/name" : "/no-name").append('=').append(got).append(' ');
            }
        }
        check(name, bad.length() == 0, bad.toString());
    }

    public static void main(String[] a) {
        rule("passKeyPin", SettingsRows::passKeyPin, NOT_LOCAL, NOT_LOCAL);
        rule("changePass", SettingsRows::changePass, NOT_LOCAL, NEVER);
        rule("securityKey", SettingsRows::securityKey, NOT_LOCAL, NOT_LOCAL);
        rule("pin", SettingsRows::pin, NOT_LOCAL, NOT_LOCAL);
        rule("tie", SettingsRows::tie, NOT_LOCAL, NOT_LOCAL);
        rule("standby", SettingsRows::standby, NOT_THROWAWAY, NOT_THROWAWAY);
        rule("vpn", SettingsRows::vpn, ALWAYS, ALWAYS);
        rule("throwawayNote", SettingsRows::throwawayNote, THROWAWAY_ONLY, THROWAWAY_ONLY);
        rule("configuration", SettingsRows::configuration, NOT_THROWAWAY, NOT_THROWAWAY);
        rule("timeZone", SettingsRows::timeZone, ALWAYS, ALWAYS);
        rule("helpSheet", SettingsRows::helpSheet, NOT_LOCAL, NOT_LOCAL);
        rule("delete", SettingsRows::delete, NOT_LOCAL, NEVER);
        rule("simLine", SettingsRows::simLine, NOT_THROWAWAY, NOT_THROWAWAY);
        rule("calls", SettingsRows::calls, STORED_ONLINE, NEVER);

        net("net-none", false, false, false, NEVER);
        net("net-mobile", true, false, false, NOT_LOCAL);
        net("net-hotspot", false, true, false, NOT_LOCAL);
        net("net-loc", false, false, true, NOT_LOCAL);
        net("net-all", true, true, true, NOT_LOCAL);

        System.out.println(fails == 0 ? "all cases passed" : fails + " case(s) failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
