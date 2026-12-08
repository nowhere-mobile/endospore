package com.nowhere.chooser;

/**
 * NWP-20261213-06: which rows the Profile app's Settings screen shows, per session. docs/product-decisions.md
 * 2026-11-20, "the Profile app is redesigned with four tabs (Session, Apps, Data, Settings) and its launcher icon
 * becomes P3, the Doorway": Settings holds two groups, Security and Preferences, a "?" button and "Delete this profile".
 *
 * Every rule is main's, moved: each is the test showSecurity, showPreferences or showConfirm made before this slice,
 * unchanged. The words stay in ProfileActivity.showSettings; this class holds none.
 *
 * The inputs are the ones those screens read. sessionType is ProfileActivity.sessionType (an OFFLINE sign-in reports
 * LOCAL too), offline is offlineSession, hasName is profileName() != null. A throwaway is LOCAL and not offline.
 *
 * Pure java.lang so a javac suite can compile it off the build host (core/vendor-common/bin/test-settings-tab-java.sh).
 */
final class SettingsRows {
    private SettingsRows() {}

    private static boolean local(String sessionType) {
        return "LOCAL".equals(sessionType);
    }

    private static boolean throwaway(String sessionType, boolean offline) {
        return local(sessionType) && !offline;
    }

    /** Security: "Passphrase, key and PIN". Its rows are each !local, so the page is shown when they are. */
    static boolean passKeyPin(String sessionType, boolean offline, boolean hasName) {
        return !local(sessionType);
    }

    /** "Change passphrase": ROTATE carries the profile name on the wire, so it needs one (NWP-20260922-05). */
    static boolean changePass(String sessionType, boolean offline, boolean hasName) {
        return !local(sessionType) && hasName;
    }

    /** "Use a security key" (#81). */
    static boolean securityKey(String sessionType, boolean offline, boolean hasName) {
        return !local(sessionType);
    }

    /** "Portable app keys" (NWP-20261223-12, docs/portable-keys.md §7.7 slice 3): securityKey's rule. A throwaway holds
     *  no stored profile, so it has no keys to carry. */
    static boolean portableKeys(String sessionType, boolean offline, boolean hasName) {
        return !local(sessionType);
    }

    /** "Session PIN" (#81 item 3). */
    static boolean pin(String sessionType, boolean offline, boolean hasName) {
        return !local(sessionType);
    }

    /** "Tie to this phone" (NWP-20261006-09). */
    static boolean tie(String sessionType, boolean offline, boolean hasName) {
        return !local(sessionType);
    }

    /** "Standby and auto-wipe": the gate reads idle/wipe only at sign-in, and a throwaway is never signed into again
     *  (NWP-20261112-22). An offline sign-in is a stored profile and keeps both. */
    static boolean standby(String sessionType, boolean offline, boolean hasName) {
        return !throwaway(sessionType, offline);
    }

    /** "Always-on VPN" (#159): every session. */
    static boolean vpn(String sessionType, boolean offline, boolean hasName) {
        return true;
    }

    /** The note under Security that a throwaway uses the standard standby and wipe times (NWP-20261112-22). */
    static boolean throwawayNote(String sessionType, boolean offline, boolean hasName) {
        return throwaway(sessionType, offline);
    }

    /** "Configuration": a throwaway is never sealed (NWP-20260924-02). */
    static boolean configuration(String sessionType, boolean offline, boolean hasName) {
        return !throwaway(sessionType, offline);
    }

    /** "Time zone": every session. */
    static boolean timeZone(String sessionType, boolean offline, boolean hasName) {
        return true;
    }

    /** "Calls", the call relay's profile switch (NWP-20261217-11, docs/call-relay.md 6.2a): a stored session that is
     *  online. RELAY-PAIR, RELAY-OFF and RELAY-STATUS answer a LOCAL or offline session ERR-NOTSTORED. The row is drawn
     *  only when RELAY-STATUS also lists a SIM (RelayCalls.shows). */
    static boolean calls(String sessionType, boolean offline, boolean hasName) {
        return "STORED".equals(sessionType) && !offline && hasName;
    }

    /** "Mobile data, hotspot, location": shown when one of its rows is. mobile, hotspot and loc are the answers of
     *  MobileData.offered, Hotspot.offered and ProfileActivity.locOffered. */
    static boolean net(String sessionType, boolean offline, boolean hasName, boolean mobile, boolean hotspot, boolean loc) {
        return !local(sessionType) && (mobile || hotspot || loc);
    }

    /** The "?" button opens the "Help and Report an issue" sheet. A LOCAL session's home had Help and no Report an
     *  issue, so there the button opens Help directly. */
    static boolean helpSheet(String sessionType, boolean offline, boolean hasName) {
        return !local(sessionType);
    }

    /** "Delete this profile": DELETE carries the profile name on the wire (NWP-20260922-05), and a LOCAL session has
     *  no stored profile to delete. */
    static boolean delete(String sessionType, boolean offline, boolean hasName) {
        return hasName && !local(sessionType);
    }

    // NWP-20261122-22: no carriedAccess, yourApps or held rule: the Settings tab no longer draws those rows. Their doors
    // are the Apps tab's: the tab itself, and its "⋯" menu on AppsMenu's and appAccessCarried's rules, which are the same.

    /** The ForeignSimLine note under Preferences: every session but a throwaway (NWP-20261122-13). */
    static boolean simLine(String sessionType, boolean offline, boolean hasName) {
        return !throwaway(sessionType, offline);
    }
}
