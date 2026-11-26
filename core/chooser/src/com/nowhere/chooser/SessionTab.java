package com.nowhere.chooser;

/**
 * NWP-20261213-02: what the Profile app's Session tab (ProfileActivity.showConfirm) draws, as pure decisions
 * (docs/product-decisions.md 2026-11-20, "the Profile app is redesigned with four tabs"; frames B-Home, B-Home-light
 * and B-Throwaway). The session card shows the profile's initial, its name, its save status and Back up, Lock and
 * Log off side by side; a throwaway shows "Save to your store" first, then "Log off…".
 *
 * parts() mirrors the conditions the screen had before this slice, part for part: nothing is offered in a state where
 * it was not offered before. Pure java.lang, so core/chooser/test-session-tab-java.sh compiles it as-is.
 */
final class SessionTab {
    private SessionTab() {}

    /** One element of the Session tab, in screen order. */
    enum Part {
        /** The offline session's note (#49). */
        OFFLINE_NOTE,
        /** The save status row with Back up: a stored session whose state is known. */
        SAVE_ROW,
        /** A throwaway: the accent "Save to your store", its note, then the outlined "Log off…". */
        SAVE_TO_STORE, SAVE_NOTE, LOG_OFF_MORE,
        /** Lock and Log off, side by side. */
        LOCK, LOG_OFF,
        /** An offline throwaway: "Log off" alone, full width. */
        LOG_OFF_ALONE,
        /** The Update card, while an update is offered. */
        UPDATE,
        /** The Privacy level card (PresetPicker.cardShown). */
        PRIVACY
    }

    static final String SIGNED_IN_PREFIX = "Signed in · ";

    /** The first code point of the trimmed name, as typed (no case change); null for a null or blank name. */
    static String initial(String name) {
        if (name == null) return null;
        String t = name.trim();
        if (t.isEmpty()) return null;
        return t.substring(0, t.offsetByCodePoints(0, 1));
    }

    /** The header draws the person glyph, not an initial: a throwaway, or no initial to draw. */
    static boolean glyph(String sessionType, boolean offline, String name) {
        return ("LOCAL".equals(sessionType) && !offline) || initial(name) == null;
    }

    /** A SaveStatusLine line for the save row: without its leading "Signed in · ", the first letter upper-cased. A line
     *  with no such prefix is returned unchanged; null is "". */
    static String saveText(String line) {
        if (line == null) return "";
        if (!line.startsWith(SIGNED_IN_PREFIX)) return line;
        String t = line.substring(SIGNED_IN_PREFIX.length());
        if (t.isEmpty()) return t;
        int first = t.codePointAt(0);
        return new StringBuilder().appendCodePoint(Character.toUpperCase(first))
                .append(t.substring(Character.charCount(first))).toString();
    }

    /** The Session tab's parts, in order, for the session's type ("STORED", "LOCAL", "CHECKING", "UNKNOWN"), whether
     *  it started offline, and whether an update is offered. */
    static Part[] parts(String sessionType, boolean offline, boolean updateAvail) {
        final boolean local = "LOCAL".equals(sessionType);
        final boolean unknown = "CHECKING".equals(sessionType) || "UNKNOWN".equals(sessionType);
        Part[] out = new Part[Part.values().length];
        int n = 0;
        if (offline) out[n++] = Part.OFFLINE_NOTE;
        if (!offline && !local && !unknown) out[n++] = Part.SAVE_ROW;
        if (local && !offline) {
            out[n++] = Part.SAVE_TO_STORE;
            out[n++] = Part.SAVE_NOTE;
            out[n++] = Part.LOG_OFF_MORE;
        }
        if (!local) {
            out[n++] = Part.LOCK;
            out[n++] = Part.LOG_OFF;
        }
        if (local && offline) out[n++] = Part.LOG_OFF_ALONE;
        if (updateAvail) out[n++] = Part.UPDATE;
        if (PresetPicker.cardShown(local, offline)) out[n++] = Part.PRIVACY;
        Part[] r = new Part[n];
        System.arraycopy(out, 0, r, 0, n);
        return r;
    }

    /** p is in parts. */
    static boolean has(Part[] parts, Part p) {
        for (Part x : parts) if (x == p) return true;
        return false;
    }
}
