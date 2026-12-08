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
 *
 * NWP-20261220-13: SettingsValues, each row's icon and second line, compiled with GatePalette, StandbySheets (and its
 * PopupSheet), WipeChoice (and its WipeOnSave) and ZoneSearch, the destinations' own selectors. Each value function is
 * run over every input its source can give, by hand-written expectations; a null, failed or unknown input must give no
 * line (null), never "Off", "None" or a busy word. The "values-*" checks are those; "tint-*" is I2's palette half.
 *
 * NWP-20261223-12: "Portable app keys" (docs/portable-keys.md §7.7 slice 3), compiled with PortableKeys when it exists.
 * The "K*" checks read it and SettingsRows.portableKeys by reflection, so a tree without them reports each missing
 * member as a failed check instead of a compile error. K1 the row's rule is securityKey's over every session above;
 * K2 the switch is held off and off at draw; K3 the five lines at the switch, word for word and in order, and TITLE
 * plus those lines are the six candidates of §6 question 9 as a set (the doc is args[0]); K4 the security key is
 * recommended, not required; K5 More holds five lines, none of them a line at the switch.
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

    static void eq(String name, String got, String want) {
        boolean ok = want == null ? got == null : want.equals(got);
        check(name, ok, "<" + got + ">, want <" + want + ">");
        if (got != null && (got.contains("Checking") || got.contains("…") || got.isEmpty()))
            check(name + "-no-busy-word", false, "<" + got + "> is a busy or empty line");
    }

    /** a over b, both 0xAARRGGBB, b opaque: the colour the eye sees. */
    static int over(int a, int b) {
        int al = (a >>> 24) & 0xFF;
        int r = (((a >> 16) & 0xFF) * al + ((b >> 16) & 0xFF) * (255 - al)) / 255;
        int g = (((a >> 8) & 0xFF) * al + ((b >> 8) & 0xFF) * (255 - al)) / 255;
        int bl = ((a & 0xFF) * al + (b & 0xFF) * (255 - al)) / 255;
        return 0xFF000000 | (r << 16) | (g << 8) | bl;
    }

    static void values() {
        // Icon kinds: eight, distinct, positive (settingsIcon maps each; PIN I1 pins the map and the drawables).
        java.util.HashSet<Integer> kinds = new java.util.HashSet<>();
        for (int k : SettingsValues.ICONS) kinds.add(k);
        check("values-icons", SettingsValues.ICONS.length == 8 && kinds.size() == 8 && !kinds.contains(0),
                "ICONS has " + SettingsValues.ICONS.length + " entries, " + kinds.size() + " distinct");

        // Standby: every idle card x every wipe choice, then the no-card and out-of-range indexes.
        String[] idle = {"5 min", "15 min", "30 min", "1 h", "Never"};
        String[] wipe = {"once saved", "1 h", "6 h", "12 h", "1 day", "off"};
        check("values-standby-short-sizes", idle.length == StandbySheets.LABELS.length && wipe.length == WipeChoice.LABELS.length,
                "the short forms are not one per StandbySheets.LABELS / WipeChoice.LABELS entry");
        StringBuilder bad = new StringBuilder();
        for (int i = 0; i < idle.length; i++) for (int w = 0; w < wipe.length; w++) {
            String got = SettingsValues.standby(i, w), want = idle[i] + " · wipe " + wipe[w];
            if (!want.equals(got)) bad.append(i).append('/').append(w).append("=<").append(got).append("> ");
        }
        check("values-standby-every-pair", bad.length() == 0, bad.toString());
        eq("values-standby-no-card", SettingsValues.standby(-1, 3), null);
        eq("values-standby-idle-past-end", SettingsValues.standby(5, 3), null);
        eq("values-standby-wipe-negative", SettingsValues.standby(1, -1), null);
        eq("values-standby-wipe-past-end", SettingsValues.standby(1, 6), null);
        // The selectors the activity passes in are the pickers' own: defaults, an old idle=2, wipesaved precedence.
        eq("values-standby-defaults", SettingsValues.standby(StandbySheets.current(""), WipeChoice.selected("", "")), "15 min · wipe 12 h");
        eq("values-standby-five-off", SettingsValues.standby(StandbySheets.current("5"), WipeChoice.selected("0", "")), "5 min · wipe off");
        eq("values-standby-never-saved", SettingsValues.standby(StandbySheets.current("0"), WipeChoice.selected("1", "1")), "Never · wipe once saved");
        eq("values-standby-hour-day", SettingsValues.standby(StandbySheets.current("60"), WipeChoice.selected("24", "")), "1 h · wipe 1 day");
        eq("values-standby-old-idle", SettingsValues.standby(StandbySheets.current("2"), WipeChoice.selected("6", "")), null);
        eq("values-standby-junk", SettingsValues.standby(StandbySheets.current("x"), WipeChoice.selected("x", "")), "15 min · wipe 12 h");

        // Tie: SE-STATUS's answers, as showPhoneTie compares them.
        eq("values-tie-tied", SettingsValues.tie("OK TIED"), "On");
        eq("values-tie-untied", SettingsValues.tie("OK UNTIED"), "Off");
        eq("values-tie-partial", SettingsValues.tie("OK TIED PARTIAL"), "Partly tied");
        eq("values-tie-nochip", SettingsValues.tie("OK NOCHIP"), null);
        eq("values-tie-other", SettingsValues.tie("OK OTHER"), null);
        eq("values-tie-notstored", SettingsValues.tie("ERR-NOTSTORED"), null);
        eq("values-tie-err", SettingsValues.tie("ERR"), null);
        eq("values-tie-empty", SettingsValues.tie(""), null);
        eq("values-tie-null", SettingsValues.tie(null), null);
        eq("values-tie-junk", SettingsValues.tie("OK TIEDX"), null);

        // Passphrase, key and PIN: each factor from its reply, then every combination.
        check("values-key-factor", SettingsValues.keyFactor(true, 0) == SettingsValues.FACTOR_OFF
                && SettingsValues.keyFactor(true, 1) == SettingsValues.FACTOR_ON
                && SettingsValues.keyFactor(true, 3) == SettingsValues.FACTOR_ON
                && SettingsValues.keyFactor(false, 0) == SettingsValues.FACTOR_UNREAD
                && SettingsValues.keyFactor(false, 2) == SettingsValues.FACTOR_UNREAD
                && SettingsValues.keyFactor(true, -1) == SettingsValues.FACTOR_UNREAD, "keyFactor");
        check("values-pin-factor", SettingsValues.pinFactor("SET") == SettingsValues.FACTOR_ON
                && SettingsValues.pinFactor("NONE") == SettingsValues.FACTOR_OFF
                && SettingsValues.pinFactor("") == SettingsValues.FACTOR_UNREAD
                && SettingsValues.pinFactor("ERR") == SettingsValues.FACTOR_UNREAD
                && SettingsValues.pinFactor(null) == SettingsValues.FACTOR_UNREAD, "pinFactor");
        int ON = SettingsValues.FACTOR_ON, OFF = SettingsValues.FACTOR_OFF, UN = SettingsValues.FACTOR_UNREAD,
                EX = SettingsValues.FACTOR_EXCLUDED;
        eq("values-cred-none", SettingsValues.credentials(OFF, OFF), "Passphrase");
        eq("values-cred-key", SettingsValues.credentials(ON, OFF), "Passphrase · security key");
        eq("values-cred-pin", SettingsValues.credentials(OFF, ON), "Passphrase · PIN");
        eq("values-cred-both", SettingsValues.credentials(ON, ON), "Passphrase · security key · PIN");
        eq("values-cred-key-excluded", SettingsValues.credentials(EX, ON), "Passphrase · PIN");
        eq("values-cred-pin-excluded", SettingsValues.credentials(ON, EX), "Passphrase · security key");
        eq("values-cred-both-excluded", SettingsValues.credentials(EX, EX), "Passphrase");
        eq("values-cred-key-failed", SettingsValues.credentials(UN, ON), null);
        eq("values-cred-pin-failed", SettingsValues.credentials(OFF, UN), null);
        eq("values-cred-both-failed", SettingsValues.credentials(UN, UN), null);
        eq("values-cred-failed-with-excluded", SettingsValues.credentials(UN, EX), null);
        eq("values-cred-junk", SettingsValues.credentials(7, OFF), null);

        // Always-on VPN: vpnCurrent()[0] and its label.
        eq("values-vpn-off", SettingsValues.vpn("", null), "Off");
        eq("values-vpn-app", SettingsValues.vpn("net.mullvad.mullvadvpn", "Mullvad VPN"), "Mullvad VPN");
        eq("values-vpn-no-label", SettingsValues.vpn("net.mullvad.mullvadvpn", ""), null);
        eq("values-vpn-null-label", SettingsValues.vpn("net.mullvad.mullvadvpn", null), null);
        eq("values-vpn-null", SettingsValues.vpn(null, null), null);

        // Configuration: cfg(CFG_MEDIA_DEFAULT), the segment's words.
        eq("values-cfg-essential", SettingsValues.configuration("essential"), "Essential");
        eq("values-cfg-prefetch", SettingsValues.configuration("prefetch"), "Auto");
        eq("values-cfg-ondemand", SettingsValues.configuration("ondemand"), "On-demand");
        eq("values-cfg-other", SettingsValues.configuration("junk"), "On-demand");
        eq("values-cfg-null", SettingsValues.configuration(null), null);

        // Time zone: the picker's line.
        eq("values-tz-chosen", SettingsValues.timeZone("Europe/Berlin", "Automatic: London (GMT)"), "Currently: Europe/Berlin");
        eq("values-tz-auto", SettingsValues.timeZone("", ZoneSearch.automaticSummary("America/New_York", "EST")),
                ZoneSearch.automaticSummary("America/New_York", "EST"));
        eq("values-tz-auto-null-pref", SettingsValues.timeZone(null, "Automatic: London (GMT)"), "Automatic: London (GMT)");
        eq("values-tz-auto-unresolved", SettingsValues.timeZone("", ZoneSearch.automaticSummary("UTC", "UTC")),
                "Currently: Automatic (your location)");
        eq("values-tz-nothing", SettingsValues.timeZone("", null), null);

        // Mobile data, hotspot, location: the SIM line or nothing.
        eq("values-net-sim", SettingsValues.network("No SIM on this phone is assigned to this profile."),
                "No SIM on this phone is assigned to this profile.");
        eq("values-net-none", SettingsValues.network(null), null);
        eq("values-net-empty", SettingsValues.network(""), null);

        // Calls: how many SIMs are on.
        eq("values-calls-off", SettingsValues.calls(0), "Off");
        eq("values-calls-one", SettingsValues.calls(1), "On for 1 SIM");
        eq("values-calls-two", SettingsValues.calls(2), "On for 2 SIMs");
        eq("values-calls-many", SettingsValues.calls(5), "On for 5 SIMs");
        eq("values-calls-unread", SettingsValues.calls(-1), null);
    }

    /** I2's palette half: Security glyphs are accent, Preferences glyphs help, each tile its glyph at TILE_ALPHA, and the
     *  two tiles, seen over the card (fieldBg), differ from each other and from the card, in both palettes. */
    static void tints() {
        for (GatePalette p : new GatePalette[]{GatePalette.DARK, GatePalette.LIGHT}) {
            String n = p == GatePalette.DARK ? "dark" : "light";
            int sg = SettingsValues.glyph(p, true), pg = SettingsValues.glyph(p, false);
            int st = SettingsValues.tile(p, true), pt = SettingsValues.tile(p, false);
            check("tint-roles-" + n, sg == p.accent && pg == p.help, "glyphs " + Integer.toHexString(sg) + "/" + Integer.toHexString(pg));
            check("tint-tiles-" + n, st == GatePalette.withAlpha(p.accent, 48) && pt == GatePalette.withAlpha(p.help, 48),
                    "tiles " + Integer.toHexString(st) + "/" + Integer.toHexString(pt));
            int so = over(st, p.fieldBg), po = over(pt, p.fieldBg);
            check("tint-distinct-" + n, st != pt && st != p.fieldBg && pt != p.fieldBg && so != po && so != p.fieldBg
                    && po != p.fieldBg, "seen " + Integer.toHexString(so) + "/" + Integer.toHexString(po) + " on "
                    + Integer.toHexString(p.fieldBg));
        }
    }

    // ---- NWP-20261223-12: Portable app keys ----
    static final String[] AT_SWITCH = {
            "App sign-ins follow this profile to other phones.",
            "Anyone with your passphrase can also open these sign-ins.",
            "These keys are in software while you use this profile.",
            "Some apps need hardware keys. They still ask you to sign in on another phone.",
            "We recommend a security key. You can turn this on without one."};
    static final String[] MORE = {
            "Apps that use StrongBox, or ask you to unlock before using their keys, keep their keys on this phone.",
            "Apps that made their keys before you turned this on keep those keys on this phone.",
            "If you turn this off, apps using portable keys ask you to sign in again until you turn it back on.",
            "If you sign in without your security key, that session has no portable keys.",
            "Once this is on, phones with an older nowhere version can't open this profile."};

    static Class<?> pk() {
        try { return Class.forName("com.nowhere.chooser.PortableKeys"); } catch (ClassNotFoundException e) { return null; }
    }

    /** A static member of PortableKeys: a no-argument method, else a field. null when there is none. */
    static Object pkGet(Class<?> c, String name) {
        if (c == null) return null;
        try {
            java.lang.reflect.Method m = c.getDeclaredMethod(name);
            m.setAccessible(true);
            return m.invoke(null);
        } catch (NoSuchMethodException e) {
            try {
                java.lang.reflect.Field f = c.getDeclaredField(name);
                f.setAccessible(true);
                return f.get(null);
            } catch (ReflectiveOperationException f) { return null; }
        } catch (ReflectiveOperationException e) { return null; }
    }

    /** The candidate words of docs/portable-keys.md §6 question 9: each *"..."* after "Candidate words", before
     *  question 10, with the doc's line wrapping joined. */
    static java.util.List<String> docCandidates(String path) throws java.io.IOException {
        String d = new String(java.nio.file.Files.readAllBytes(java.nio.file.Paths.get(path)), "UTF-8");
        int q = d.indexOf("\n9. **The words at the switch.**");
        int e = q < 0 ? -1 : d.indexOf("\n10. **", q);
        java.util.List<String> out = new java.util.ArrayList<>();
        if (q < 0 || e < 0) return out;
        String sec = d.substring(q, e);
        int c = sec.indexOf("Candidate words");
        if (c < 0) return out;
        java.util.regex.Matcher m = java.util.regex.Pattern.compile("\\*\"(.*?)\"\\*", java.util.regex.Pattern.DOTALL)
                .matcher(sec.substring(c));
        while (m.find()) out.add(m.group(1).replaceAll("\\s+", " ").trim());
        return out;
    }

    static void portable(String doc) {
        // K1: the row's rule is securityKey's over every session above, with and without a name.
        java.lang.reflect.Method r = null;
        try {
            r = SettingsRows.class.getDeclaredMethod("portableKeys", String.class, boolean.class, boolean.class);
            r.setAccessible(true);
        } catch (NoSuchMethodException e) { /* reported below */ }
        for (int i = 0; i < LABEL.length; i++) {
            if (r == null) { check("K1-" + LABEL[i], false, "SettingsRows.portableKeys does not exist"); continue; }
            StringBuilder bad = new StringBuilder();
            for (boolean hasName : new boolean[]{true, false}) {
                boolean want = SettingsRows.securityKey(TYPE[i], OFFLINE[i], hasName);
                Object got;
                try { got = r.invoke(null, TYPE[i], OFFLINE[i], hasName); } catch (ReflectiveOperationException e) { got = e; }
                if (!Boolean.valueOf(want).equals(got)) bad.append(hasName ? "name=" : "no-name=").append(got).append(" (want ").append(want).append(") ");
            }
            check("K1-" + LABEL[i], bad.length() == 0, bad.toString());
        }
        Class<?> c = pk();
        if (c == null) check("K0-portable-keys-class", false, "PortableKeys does not exist");
        // K2: held off, and off at draw.
        Object ship = pkGet(c, "BOTH_EDITIONS_SHIP"), can = pkGet(c, "canTurnOn");
        check("K2-held-off", Boolean.FALSE.equals(ship) && Boolean.FALSE.equals(can),
                "BOTH_EDITIONS_SHIP " + ship + ", canTurnOn() " + can + " (want false, false)");
        Object drawn = pkGet(c, "checkedAtDraw");
        check("K2-off-at-draw", Boolean.FALSE.equals(drawn), "checkedAtDraw() " + drawn + " (want false)");
        // K3: the lines at the switch, word for word and in order; TITLE and them are question 9's candidates.
        Object at = pkGet(c, "atSwitch"), title = pkGet(c, "TITLE");
        String[] got = at instanceof String[] ? (String[]) at : null;
        check("K3-at-switch", got != null && java.util.Arrays.equals(got, AT_SWITCH),
                "atSwitch() " + (got == null ? at : java.util.Arrays.toString(got)) + ", want " + java.util.Arrays.toString(AT_SWITCH));
        String[] named = {"WHAT", "RISK_PASSPHRASE", "RISK_SOFTWARE", "HARDWARE_APPS", "RECOMMEND"};
        StringBuilder bad = new StringBuilder();
        for (int i = 0; i < named.length; i++) {
            Object v = pkGet(c, named[i]);
            if (!AT_SWITCH[i].equals(v)) bad.append(named[i]).append("=<").append(v).append("> ");
        }
        if (!"Portable app keys".equals(title)) bad.append("TITLE=<").append(title).append("> ");
        check("K3-constants", bad.length() == 0, bad.toString());
        java.util.List<String> cand;
        try { cand = docCandidates(doc); } catch (Exception e) { cand = java.util.Collections.emptyList(); }
        java.util.Set<String> screen = new java.util.HashSet<>();
        screen.add(String.valueOf(title));
        if (got != null) screen.addAll(java.util.Arrays.asList(got));
        check("K3-doc-candidates", cand.size() == 6 && new java.util.HashSet<>(cand).equals(screen)
                        && got != null && got.length == 5,
                "question 9's candidates " + cand + " vs TITLE + atSwitch() " + screen);
        // K4: recommended, not required.
        Object rec = pkGet(c, "RECOMMEND");
        check("K4-recommend-not-required", rec instanceof String && ((String) rec).contains("You can turn this on without one")
                && got != null && java.util.Arrays.asList(got).contains(rec), "RECOMMEND <" + rec + ">, at the switch: " + (got != null));
        // K5: More holds five lines, none a line at the switch; NOT_YET and MORE_LINK are the drafts.
        Object mo = pkGet(c, "more");
        String[] more = mo instanceof String[] ? (String[]) mo : null;
        bad = new StringBuilder();
        if (more == null) bad.append("more() is <").append(mo).append("> ");
        else {
            if (more.length != 5) bad.append("more() holds ").append(more.length).append(" lines, want 5 ");
            for (String m : more) if (java.util.Arrays.asList(AT_SWITCH).contains(m) || (got != null && java.util.Arrays.asList(got).contains(m)))
                bad.append("<").append(m).append("> is also at the switch ");
            if (!java.util.Arrays.equals(more, MORE)) bad.append("more() is not the five drafts in order ");
        }
        check("K5-more", bad.length() == 0, bad.toString());
        Object ny = pkGet(c, "NOT_YET"), ml = pkGet(c, "MORE_LINK");
        check("K5-drafts", "Not available yet. You can turn this on after a nowhere update.".equals(ny) && "More".equals(ml),
                "NOT_YET <" + ny + ">, MORE_LINK <" + ml + ">");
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

        values();
        tints();
        portable(a.length > 0 ? a[0] : "");

        System.out.println(fails == 0 ? "all cases passed" : fails + " case(s) failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
