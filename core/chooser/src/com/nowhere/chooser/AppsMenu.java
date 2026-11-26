package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * NWP-20261213-04: the Apps tab's "⋯" menu (docs/product-decisions.md, 2026-11-20, "DECIDED: the Profile app is
 * redesigned with four tabs (Session, Apps, Data, Settings) and its launcher icon becomes P3, the Doorway", its Apps
 * bullet): a "⋯" button holds Apps this device is holding, Offline media, App access and Re-archive idle apps. Each
 * entry opens today's screen; nothing behind it behaves differently. Pure java.lang, so the cases compile it as-is
 * (core/chooser/tests/apps-menu).
 */
final class AppsMenu {
    private AppsMenu() {}

    /** The sheet's title. */
    static final String TITLE = "Apps";
    /** The titles of the screens they open (showHeldApps, showOfflineMedia; NWP-20261122-22: they were Preferences
     *  row labels too, until Settings stopped repeating the Apps tab's doors) and the reclaim sheet's title
     *  (StorageSheets.RECLAIM_TITLE). */
    static final String HELD = "Apps this device is holding";
    static final String MEDIA = "Offline media";
    static final String ACCESS = "App access";
    static final String RECLAIM = "Re-archive idle apps";

    /** The entries, in this order. HELD and MEDIA only online: an offline session never reached the store, so
     *  it has neither. ACCESS only when access() offers at least one screen. */
    static List<String> entries(boolean offline, boolean access) {
        List<String> out = new ArrayList<>();
        if (!offline) {
            out.add(HELD);
            out.add(MEDIA);
        }
        if (access) out.add(ACCESS);
        out.add(RECLAIM);
        return Collections.unmodifiableList(out);
    }

    /** The App access screens offered, carried first: the carried-access screen when carried, the Google accounts
     *  screen when google. */
    static List<String> access(String carriedLabel, boolean carried, String googleLabel, boolean google) {
        List<String> out = new ArrayList<>();
        if (carried) out.add(carriedLabel);
        if (google) out.add(googleLabel);
        return Collections.unmodifiableList(out);
    }

    /** The button's content description: the entries it opens, and no other word. */
    static String describe(List<String> entries) {
        return String.join(", ", entries);
    }
}
