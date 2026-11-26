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
