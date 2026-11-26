package com.nowhere.chooser;

/**
 * NWP-20261213-01: the tabs of Profile's bottom bar and which of them a session shows (java.lang only, so it runs under
 * javac). docs/product-decisions.md 2026-11-20, "DECIDED: the Profile app is redesigned with four tabs (Session, Apps,
 * Data, Settings) ...": a throwaway session shows Session and Settings only; an offline session hides Data. An offline
 * sign-in reports LOCAL too but is a stored profile, so offline is read first.
 */
final class ProfileTabs {
    private ProfileTabs() {}

    enum Tab { SESSION, APPS, DATA, SETTINGS }

    private static final Tab[] STORED = { Tab.SESSION, Tab.APPS, Tab.DATA, Tab.SETTINGS };
    private static final Tab[] THROWAWAY = { Tab.SESSION, Tab.SETTINGS };
    private static final Tab[] OFFLINE = { Tab.SESSION, Tab.APPS, Tab.SETTINGS };

    /** The tab's label on the bar: the decision's four words. */
    static String label(Tab t) {
        switch (t) {
            case SESSION: return "Session";
            case APPS: return "Apps";
            case DATA: return "Data";
            case SETTINGS: return "Settings";
        }
        throw new IllegalArgumentException(String.valueOf(t));
    }

    /** The tabs the bar shows, in bar order. local = the session type is LOCAL; offline = an offline sign-in. */
    static Tab[] visible(boolean local, boolean offline) {
        if (offline) return OFFLINE.clone();
        if (local) return THROWAWAY.clone();
        return STORED.clone();
    }

    /** Whether the bar shows t for this session. */
    static boolean allowed(Tab t, boolean local, boolean offline) {
        for (Tab v : visible(local, offline)) if (v == t) return true;
        return false;
    }

    /** Whether a tab root's bar, drawn with the tabs drawn, must be drawn again for this session: a tab root is shown
     *  (shown != null) and its bar's tabs are not visible(local, offline). The probe's answer can change the set while a
     *  tab that stays allowed is shown (Settings in a throwaway or offline session; Apps in an offline one). */
    static boolean barStale(Tab shown, Tab[] drawn, boolean local, boolean offline) {
        if (shown == null) return false;
        Tab[] want = visible(local, offline);
        if (drawn == null || drawn.length != want.length) return true;
        for (int i = 0; i < want.length; i++) if (drawn[i] != want[i]) return true;
        return false;
    }
}
