package com.nowhere.chooser;

/**
 * NWP-20261213-05: Profile's Data screen (docs/product-decisions.md, 2026-11-20, "the Profile app is redesigned with
 * four tabs"): Storage and Your data on one screen. This class holds the screen's words and the arithmetic of the
 * storage bar under the usage figure. Pure java.lang, so core/vendor-common/bin/test-data-tab-java.sh compiles it with
 * its cases off the build host. ProfileActivity builds the views.
 */
final class DataTab {
    private DataTab() {}

    /** The screen's title, the decision's tab name. */
    static final String TITLE = "Data";
    /** The two cards' headers: the names of the two screens this one replaces. */
    static final String STORAGE = "Storage";
    static final String YOUR_DATA = "Your data";

    /** The bar's maximum: a fill in thousandths, so a small profile on a large plan still moves the bar. */
    static final int FULL = 1000;

    /**
     * How full the plan is, in thousandths of covered: used * 1000 / covered, rounded down and clamped to 0..1000.
     * -1 when either figure is unknown (used below 0, covered 0 or below): the bar is then not shown, because an
     * empty bar would claim that nothing is stored. No overflow for any long: a used figure too large to multiply by
     * 1000 is halved together with covered until it fits, which keeps their ratio.
     */
    static int barPermille(long used, long covered) {
        if (used < 0 || covered <= 0) return -1;
        if (used >= covered) return FULL;
        while (used > Long.MAX_VALUE / FULL) {
            used >>= 1;
            covered >>= 1;
        }
        return (int) (used * FULL / covered);
    }

    /**
     * The covered= figure of a GET-ENTITLEMENT reply ("OK used=.. free=.. entitled=.. covered=.."), read the way
     * ProfileActivity.entitledFrom reads entitled=: -1 when the reply is not OK, has no covered= token, or the token
     * is not a number.
     */
    /** NWP-20261214-08: the What's using space rows for what no app owns. Without the history split it is one row with
     *  the old title; with it, the earlier versions get a row of their own and the rest keeps the other title. */
    static final String REMAINDER_TITLE = "Recent backups and shared data";
    static final String VERSIONS_TITLE = "Earlier versions";
    static final String OTHER_TITLE = "Shared and other data";
    /** The tail of the other row's line, after its size: the row's old words. */
    static final String OTHER_TAIL = " of your plan · not any one app's, so turning apps off won't free it";

    /**
     * NWP-20261214-08: the remainder of the plan split by the breakdown's snap_auto and snap_manual. Returns {versions,
     * manual, other}: versions is what only earlier versions keep (automatic and pinned together, never below 0),
     * manual the part of it only Back up now saves keep, other what is left of storeOther, never below 0. Not measured:
     * {-1, -1, storeOther}, and the screen draws the one old row.
     */
    static long[] remainder(long storeOther, long snapAuto, long snapManual, boolean snapMeasured) {
        if (!snapMeasured) return new long[] { -1, -1, storeOther };
        long manual = Math.max(0, snapManual);
        long versions = Math.max(0, snapAuto) + manual;
        return new long[] { versions, manual, Math.max(0, storeOther - versions) };
    }

    /**
     * NWP-20261214-08: the earlier versions row's line. versions and manual are already formatted sizes; manual null
     * (none held by Back up now saves) leaves its clause out.
     */
    static String versionsLine(String versions, String manual) {
        String s = versions + " of your plan · kept so you can go back to them with Restore a snapshot";
        if (manual != null) s += "; " + manual + " of it is held by your Back up now saves until newer ones replace them";
        return s;
    }

    /**
     * NWP-20270102-22: true when Back up now's status line must be brought into view again: its y in the scrolled
     * content or its height changed since the last reveal. lastY -1 means it was never revealed. A scroll moves neither
     * value, so a user's scroll never pulls the line back.
     */
    static boolean revealAgain(int lastY, int y, int lastH, int h) {
        return lastY == -1 || lastY != y || lastH != h;
    }

    static long coveredFrom(String reply) {
        if (reply == null || !reply.startsWith("OK")) return -1;
        for (String tok : reply.split("\\s+")) {
            if (!tok.startsWith("covered=")) continue;
            try {
                return Long.parseLong(tok.substring("covered=".length()));
            } catch (NumberFormatException ignore) {
                return -1;
            }
        }
        return -1;
    }
}
