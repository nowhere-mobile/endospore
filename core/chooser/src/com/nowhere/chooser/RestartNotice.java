package com.nowhere.chooser;

/**
 * NWP-20270108-20 (docs/product-decisions.md, 2026-12-25, "six choices for two phones signed in to one profile", 6): the
 * gate's notice that Android restarted by itself and took the session with it. The gate (or the boot wipe) removes the
 * leftover user, and sys.system_server.start_count above 1 says that the system server started again while the kernel
 * did not; after a power-on it is 1. The sheet says the same words whoever was signed in and names no profile.
 *
 * What stays silent, or is told the same words without being a lost session:
 *  - The gate's process dies before the notice shows: it is lost. It is in memory only, by design; nothing is written
 *    to disk.
 *  - A sign-out whose user was not yet removed when Android restarted: the notice shows, though its save was made.
 *  - A sign-out after an earlier restart, when the gate's process died before the user was removed: the notice shows,
 *    because ChooserActivity.sCreatedThisBoot died with that process.
 *  - The chooser's SELinux domain may not read the property: silence. Whether it may is a check on a phone.
 *
 * Pure (java.util and PopupSheet only), so core/chooser/test-orphan-sweep-clean.sh compiles it off the build host.
 */
final class RestartNotice {
    private RestartNotice() {}

    // Proposed words; Chester sees them on a phone.
    static final String TITLE = "This phone restarted by itself";
    static final String TEXT = "The session has ended. Changes since the last save weren't kept.";

    /** The routine tone, the title and text, no lines, and one green Got it (slot 0). */
    static PopupSheet.Confirm sheet() {
        return new PopupSheet.Confirm(PopupSheet.Tone.ROUTINE, TITLE, TEXT, java.util.Collections.emptyList(),
                java.util.Collections.singletonList(new PopupSheet.Button(PopupSheet.GOT_IT, PopupSheet.Style.GREEN_FILLED)));
    }

    /** Whether the start count proves a restart: a plain decimal of at most 9 digits, above 1. Anything else (empty,
     *  unreadable) is not proved. */
    static boolean restarted(String startCount) {
        if (startCount == null || startCount.isEmpty() || startCount.length() > 9) return false;
        for (int i = 0; i < startCount.length(); i++) {
            char c = startCount.charAt(i);
            if (c < '0' || c > '9') return false;
        }
        return Integer.parseInt(startCount) > 1;
    }

    /** Whether to raise the notice now: a leftover user was removed, Android restarted, Got it was not tapped for this
     *  start count (shownFor, null for never), the sheet is not on screen, and nothing else owns the gate. */
    static boolean due(boolean removed, String startCount, String shownFor, boolean showing, boolean busy) {
        return removed && restarted(startCount) && !startCount.equals(shownFor) && !showing && !busy;
    }
}
