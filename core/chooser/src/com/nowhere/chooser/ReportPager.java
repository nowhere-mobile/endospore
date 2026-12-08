package com.nowhere.chooser;

/** The paging of PAST REPORTS on the Report-an-issue screen (NWP-20261218-19; Chester, 2026-11-25, chose paging):
 *  the newest five show when the screen opens, and each tap on "Show older" adds five more. ProfileActivity.ticketTable
 *  counts the taps for the life of the screen only; opening the screen again starts at five.
 *  Pure java.lang, so test-report-pager-java.sh compiles it alone. */
final class ReportPager {
    /** The reports on the first page, and the reports each "Show older" tap adds. */
    static final int PAGE = 5;

    private ReportPager() {}

    /** How many of the newest reports show after {@code taps} taps on "Show older": min(total, 5 + 5 * taps).
     *  A negative total or tap count counts as zero. The arithmetic is in long, so no tap count overflows. */
    static int shown(int total, int taps) {
        if (total <= 0) return 0;
        long want = (long) PAGE + (long) PAGE * (long) Math.max(0, taps);
        return (int) Math.min((long) total, want);
    }

    /** True while reports older than the ones shown remain: the "Show older" row shows only then. */
    static boolean hasMore(int total, int taps) {
        return shown(total, taps) < total;
    }
}
