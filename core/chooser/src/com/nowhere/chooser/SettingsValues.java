package com.nowhere.chooser;

/**
 * NWP-20261220-13: the icon and the second line of each row on the Profile app's Settings tab (docs/backlog.md §C,
 * "Profile's Session tab gains a "This session" card of shortcuts, and every Settings row gains an icon and a second
 * line naming its current value", Task 2). ProfileActivity.showSettings draws the rows through settingsRow.
 *
 * Each second line is the value the row's own screen already shows, in short words. This class reads nothing: the
 * activity passes in what that screen reads (a pref, a cfg value, a daemon reply). null in means "no reliable value",
 * and null out means "the row has no second line". A failed or pending read never becomes "Off", "None" or a busy
 * word: the row simply has no second line until a good answer lands.
 *
 * Which rows a session gets stays SettingsRows; this class decides no row.
 *
 * Pure java.lang (and GatePalette, itself pure java.lang) so a javac suite compiles it off the build host
 * (core/vendor-common/bin/test-settings-tab-java.sh).
 */
final class SettingsValues {
    private SettingsValues() {}

    // The icon kinds. ProfileActivity.settingsIcon maps each to its vector drawable in core/chooser/res/drawable.
    static final int ICON_CREDENTIALS = 1;   // ic_settings_credentials: "Passphrase, key and PIN"
    static final int ICON_STANDBY = 2;       // ic_settings_standby: "Standby and auto-wipe"
    static final int ICON_TIE = 3;           // ic_settings_tie: "Tie to this phone"
    static final int ICON_VPN = 4;           // ic_settings_vpn: "Always-on VPN"
    static final int ICON_CONFIGURATION = 5; // ic_settings_configuration: "Configuration"
    static final int ICON_TIME_ZONE = 6;     // ic_settings_time_zone: "Time zone"
    static final int ICON_NETWORK = 7;       // ic_settings_network: "Mobile data, hotspot, location"
    static final int ICON_CALLS = 8;         // ic_settings_calls: "Calls"
    static final int[] ICONS = { ICON_CREDENTIALS, ICON_STANDBY, ICON_TIE, ICON_VPN, ICON_CONFIGURATION, ICON_TIME_ZONE,
            ICON_NETWORK, ICON_CALLS };

    /** The alpha of an icon tile over its glyph colour: the tile is the glyph's role, faint. */
    static final int TILE_ALPHA = 48;

    /** The glyph colour of a row's icon: Security rows take the accent role, Preferences rows the help role. */
    static int glyph(GatePalette p, boolean security) {
        return security ? p.accent : p.help;
    }

    /** The fill of a row's icon tile: its glyph colour at TILE_ALPHA. */
    static int tile(GatePalette p, boolean security) {
        return GatePalette.withAlpha(glyph(p, security), TILE_ALPHA);
    }

    // ---- Standby and auto-wipe: "<idle> · wipe <wipe>" ----

    /** Short forms of StandbySheets.LABELS, in its order. */
    static final String[] IDLE_SHORT = { "5 min", "15 min", "30 min", "1 h", "Never" };
    /** Short forms of WipeChoice.LABELS, in its order. */
    static final String[] WIPE_SHORT = { "once saved", "1 h", "6 h", "12 h", "1 day", "off" };

    /** idle is StandbySheets.current(idle=), wipe is WipeChoice.selected(wipe=, wipesaved=). An idle that marks no card
     *  (-1, an old idle=2) gives no line: the picker itself shows no current choice then. */
    static String standby(int idle, int wipe) {
        if (idle < 0 || idle >= IDLE_SHORT.length || wipe < 0 || wipe >= WIPE_SHORT.length) return null;
        return IDLE_SHORT[idle] + " · wipe " + WIPE_SHORT[wipe];
    }

    // ---- Passphrase, key and PIN ----

    /** A factor's state: set, not set, read but failed (or not read yet), or not offered to this session. */
    static final int FACTOR_UNREAD = -1;
    static final int FACTOR_OFF = 0;
    static final int FACTOR_ON = 1;
    static final int FACTOR_EXCLUDED = 2;

    /** The security key factor from LIST-FIDO2, as showAddSecurityKey reads it: answered is Fido2KeyList.parse(reply)
     *  != null, count its size. */
    static int keyFactor(boolean answered, int count) {
        if (!answered || count < 0) return FACTOR_UNREAD;
        return count > 0 ? FACTOR_ON : FACTOR_OFF;
    }

    /** The PIN factor from PIN-STATUS, as showSessionPin reads it (trimmed): "SET" or "NONE"; anything else is no answer. */
    static int pinFactor(String reply) {
        if ("SET".equals(reply)) return FACTOR_ON;
        if ("NONE".equals(reply)) return FACTOR_OFF;
        return FACTOR_UNREAD;
    }

    /** "Passphrase", then " · security key" and " · PIN" for each factor that is set. A stored profile always has its
     *  passphrase. A factor not offered to the session is left out; a factor whose read failed gives no line at all,
     *  so the line never says a key or a PIN is absent when it was not read. */
    static String credentials(int key, int pin) {
        if (!known(key) || !known(pin)) return null;
        StringBuilder b = new StringBuilder("Passphrase");
        if (key == FACTOR_ON) b.append(" · security key");
        if (pin == FACTOR_ON) b.append(" · PIN");
        return b.toString();
    }

    private static boolean known(int f) {
        return f == FACTOR_ON || f == FACTOR_OFF || f == FACTOR_EXCLUDED;
    }

    // ---- Tie to this phone ----

    /** The SE-STATUS reply, compared as showPhoneTie compares it. NOCHIP, OTHER, an error and no reply give no line. */
    static String tie(String reply) {
        if ("OK TIED".equals(reply)) return "On";
        if ("OK UNTIED".equals(reply)) return "Off";
        if ("OK TIED PARTIAL".equals(reply)) return "Partly tied";
        return null;
    }

    // ---- Always-on VPN ----

    /** pkg is vpnCurrent()[0] ("" = none), label the app's label (ProfileActivity.appLabel(pkg)). null pkg = no value. */
    static String vpn(String pkg, String label) {
        if (pkg == null) return null;
        if (pkg.isEmpty()) return "Off";
        return label == null || label.isEmpty() ? null : label;
    }

    // ---- Configuration ----

    /** cfg(CFG_MEDIA_DEFAULT), mapped as showConfiguration maps it to its segment: the segment's own words. */
    static String configuration(String mediaDefault) {
        if (mediaDefault == null) return null;
        if ("essential".equals(mediaDefault)) return "Essential";
        if ("prefetch".equals(mediaDefault)) return "Auto";
        return "On-demand";
    }

    // ---- Time zone ----

    /** The line showTimezonePicker shows: "Currently: <tz>" for a chosen zone, else automatic, which is
     *  ZoneSearch.automaticSummary of the zone Android resolved. */
    static String timeZone(String tzPref, String automatic) {
        if (tzPref == null || tzPref.isEmpty()) return automatic == null || automatic.isEmpty() ? null : automatic;
        return "Currently: " + tzPref;
    }

    // ---- Mobile data, hotspot, location ----

    /** The ForeignSimLine text, when SettingsRows.simLine holds and there is one. showNetPrefs shows no state of its
     *  own, so with no SIM line the row has no second line. */
    static String network(String simLine) {
        return simLine == null || simLine.isEmpty() ? null : simLine;
    }

    // ---- Calls ----

    /** on is how many of RELAY-STATUS's SIM rows are switched on; a negative count is no answer. */
    static String calls(int on) {
        if (on < 0) return null;
        if (on == 0) return "Off";
        return on == 1 ? "On for 1 SIM" : "On for " + on + " SIMs";
    }
}
