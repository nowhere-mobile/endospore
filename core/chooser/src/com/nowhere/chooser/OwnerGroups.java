package com.nowhere.chooser;

/**
 * NWP-20261211-14: Owner settings regrouped (docs/product-decisions.md 2026-11-20, option 2). A home of four tiles, Lines
 * & calls, The gate, Your data and This phone, with Leave nowhere below them, alone. Each tile opens its group's page.
 * This class holds the groups, their words, their rows in order and their icon names; ChooserActivity draws them
 * (buildOwnerHome, buildOwnerGroup) and keeps every row's label, subtitle and action. Pure java.lang, so
 * core/chooser/tests/owner-groups compiles it as-is.
 */
final class OwnerGroups {
    private OwnerGroups() {}

    static final String LINES = "lines";
    static final String GATE = "gate";
    static final String DATA = "data";
    static final String PHONE = "phone";

    /** The groups, in the home's order: the 2x2 grid reads left to right, then top to bottom. */
    static final String[] GROUPS = {LINES, GATE, DATA, PHONE};

    /** The one destination on the home itself, below the tiles: Leave nowhere. */
    static final String HOME_ROW = "leave";

    /** Every destination Owner settings had before the regroup: the eleven-row menu and the Messages & calls submenu. */
    static final String[] TODAY = {
        "sim", "inbox", "compose", "notices", "mobiledata", "appearance", "clock",
        "store", "backup", "passphrase", "system", "report", "leave",
    };

    /** The destinations added since the regroup. NWP-20261230-12: relay, This phone's owner call-relay switch, a row
     *  ChooserActivity shows only when the daemon answers GET-RELAY-OWNER with "0" or "1" (a beta ring; prod answers
     *  "NA"), so the This phone tile's line does not name it. */
    static final String[] ADDED = {"relay"};

    static final String HOME_TITLE = "Owner settings";
    static final String HOME_SUB = "Only you, with the device passphrase";

    static String title(String id) {
        switch (id) {
            case LINES: return "Lines & calls";
            case GATE: return "The gate";
            case DATA: return "Your data";
            case PHONE: return "This phone";
            default: return "";
        }
    }

    /** The line under a tile's title on the home. */
    static String tileSub(String id) {
        switch (id) {
            case LINES: return "SIM lines, messages & calls, mobile data";
            case GATE: return "Appearance, lock screen clock";
            case DATA: return "Store settings, backup";
            case PHONE: return "Device passphrase, system settings, report an issue";
            default: return "";
        }
    }

    /** The line under a group page's title: Lines & calls has one, the other pages a title only (""). */
    static String pageSub(String id) {
        return LINES.equals(id) ? "Which profile each SIM belongs to, and the line nobody owns" : "";
    }

    /** A group's rows, in order. An unknown group has none. */
    static String[] rows(String id) {
        switch (id) {
            case LINES: return new String[] {"sim", "inbox", "compose", "notices", "mobiledata"};
            case GATE: return new String[] {"appearance", "clock"};
            case DATA: return new String[] {"store", "backup"};
            case PHONE: return new String[] {"passphrase", "system", "report", "relay"};
            default: return new String[0];
        }
    }

    /** The drawable name of a group's tile icon (26dp, tinted accent). */
    static String tileIcon(String id) {
        switch (id) {
            case LINES: return "ic_owner_lines";
            case GATE: return "ic_owner_gate";
            case DATA: return "ic_owner_data";
            case PHONE: return "ic_owner_phone";
            default: return "";
        }
    }

    /** The drawable name of a row's icon (22dp, tinted accent): Lines & calls' rows only; "" draws no icon. */
    static String rowIcon(String key) {
        switch (key) {
            case "sim": return "ic_owner_lines";
            case "inbox": return "ic_gate_message";
            case "compose": return "ic_owner_compose";
            case "notices": return "ic_owner_bell";
            case "mobiledata": return "ic_owner_bars";
            default: return "";
        }
    }
}
