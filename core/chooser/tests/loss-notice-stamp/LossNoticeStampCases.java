package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.GregorianCalendar;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import java.util.TimeZone;

/** NWP-20261211-18: the cases for LossNoticeStamp -- when the gate's loss notice was posted, and what its Dismiss removes.
 *  A failed case prints "  FAIL  T<n>: ..."; core/vendor-common/bin/test-loss-notice-stamp-java.sh reads that id. */
public final class LossNoticeStampCases {
    private static int failed = 0;
    static final TimeZone UTC = TimeZone.getTimeZone("UTC");
    static final TimeZone NY = TimeZone.getTimeZone("America/New_York");
    static final Locale US = Locale.US;

    static void eq(String id, String what, Object want, Object got) {
        if (Objects.equals(want, got)) System.out.println("  ok    " + id + ": " + what);
        else { failed++; System.out.println("  FAIL  " + id + ": " + what + "\n        want: " + want + "\n        got:  " + got); }
    }

    /** ms since the epoch of a wall-clock time in tz (month 1-12). */
    static long at(TimeZone tz, int y, int mo, int d, int h, int mi) {
        GregorianCalendar c = new GregorianCalendar(tz, US);
        c.clear();
        c.set(y, mo - 1, d, h, mi, 0);
        return c.getTimeInMillis();
    }

    /** One telNotices entry: {label, kind, count, loss, text, unbound, postTime, key}. */
    static String[] e(String label, boolean loss, String post, String key) {
        return new String[]{label, "message", "1", String.valueOf(loss), "rich " + label, "false", post, key};
    }
    static String[] six(String label, boolean loss) { return new String[]{label, "message", "1", String.valueOf(loss), "rich", "false"}; }
    static List<String[]> list(String[]... ns) { return new ArrayList<>(Arrays.asList(ns)); }

    public static void main(String[] args) {
        // T1 when(): calendar days in the given zone, the clock form, a post after now.
        long now = at(UTC, 2026, 11, 20, 22, 0);
        eq("T1", "same day", "today at 08:15", LossNoticeStamp.when(at(UTC, 2026, 11, 20, 8, 15), now, UTC, US, true));
        eq("T1", "yesterday across midnight (23:50, now 00:30 the next day)", "yesterday at 23:50",
                LossNoticeStamp.when(at(UTC, 2026, 11, 18, 23, 50), at(UTC, 2026, 11, 19, 0, 30), UTC, US, true));
        eq("T1", "yesterday is the previous calendar day, not now minus 24 h (46 h 50 min ago)", "yesterday at 00:10",
                LossNoticeStamp.when(at(UTC, 2026, 11, 19, 0, 10), at(UTC, 2026, 11, 20, 23, 0), UTC, US, true));
        eq("T1", "two calendar days ago, though under 48 h", "Nov 18 at 23:50",
                LossNoticeStamp.when(at(UTC, 2026, 11, 18, 23, 50), at(UTC, 2026, 11, 20, 0, 30), UTC, US, true));
        eq("T1", "older shows the date", "Nov 18 at 22:06",
                LossNoticeStamp.when(at(UTC, 2026, 11, 18, 22, 6), at(UTC, 2026, 11, 20, 9, 0), UTC, US, true));
        eq("T1", "older, 12-hour", "Nov 18 at 10:06 PM",
                LossNoticeStamp.when(at(UTC, 2026, 11, 18, 22, 6), at(UTC, 2026, 11, 20, 9, 0), UTC, US, false));
        eq("T1", "today, 12-hour", "today at 10:06 PM",
                LossNoticeStamp.when(at(UTC, 2026, 11, 20, 22, 6), at(UTC, 2026, 11, 20, 23, 0), UTC, US, false));
        eq("T1", "yesterday, 12-hour morning", "yesterday at 9:05 AM",
                LossNoticeStamp.when(at(UTC, 2026, 11, 19, 9, 5), now, UTC, US, false));
        eq("T1", "a post 5 min in the future reads today", "today at 12:05",
                LossNoticeStamp.when(at(UTC, 2026, 11, 20, 12, 5), at(UTC, 2026, 11, 20, 12, 0), UTC, US, true));
        eq("T1", "a future post past midnight still reads today", "today at 00:03",
                LossNoticeStamp.when(at(UTC, 2026, 11, 21, 0, 3), at(UTC, 2026, 11, 20, 23, 58), UTC, US, true));
        long inst = at(UTC, 2026, 11, 20, 3, 0), now2 = at(UTC, 2026, 11, 20, 12, 0);
        eq("T1", "one instant in UTC: the same day", "today at 03:00", LossNoticeStamp.when(inst, now2, UTC, US, true));
        eq("T1", "the same instant in America/New_York: the day before", "yesterday at 22:00", LossNoticeStamp.when(inst, now2, NY, US, true));
        eq("T1", "yesterday across the end of daylight saving (25 h 30 min ago)", "yesterday at 23:30",
                LossNoticeStamp.when(at(NY, 2026, 10, 31, 23, 30), at(NY, 2026, 11, 1, 23, 0), NY, US, true));
        eq("T1", "a null zone and locale do not throw", true,
                LossNoticeStamp.when(at(UTC, 2026, 11, 20, 8, 15), now, null, null, true) != null);
        eq("T1", "an extreme post time does not throw", true, LossNoticeStamp.when(Long.MIN_VALUE, now, UTC, US, true) != null);

        // T2 stampLine: the newest loss notice's time; other kinds and short entries give none.
        long t1 = at(UTC, 2026, 11, 18, 22, 6), t2 = at(UTC, 2026, 11, 19, 7, 30), t3 = at(UTC, 2026, 11, 20, 21, 0);
        eq("T2", "no loss notice gives null", null,
                LossNoticeStamp.stampLine(list(e("Sim1", false, "" + t3, "k3")), now, UTC, US, true));
        eq("T2", "null notices give null", null, LossNoticeStamp.stampLine(null, now, UTC, US, true));
        eq("T2", "one loss notice gives Posted", "Posted Nov 18 at 22:06",
                LossNoticeStamp.stampLine(list(e("Sim1", false, "" + t3, "k3"), e("", true, "" + t1, "k1")), now, UTC, US, true));
        eq("T2", "two loss notices and a newer other notice: Latest posted + the newer loss", "Latest posted " + LossNoticeStamp.when(t2, now, UTC, US, true),
                LossNoticeStamp.stampLine(list(e("", true, "" + t1, "k1"), e("", true, "" + t2, "k2"), e("Sim1", false, "" + t3, "k3")), now, UTC, US, true));
        eq("T2", "the newest wins whatever the order", "Latest posted yesterday at 07:30",
                LossNoticeStamp.stampLine(list(e("", true, "" + t2, "k2"), e("", true, "" + t1, "k1")), now, UTC, US, true));
        eq("T2", "6-field entries give null", null,
                LossNoticeStamp.stampLine(list(six("", true), six("Sim1", false)), now, UTC, US, true));
        eq("T2", "an unparsable post time is skipped", "Latest posted Nov 18 at 22:06",
                LossNoticeStamp.stampLine(list(e("", true, "x", "k2"), e("", true, "" + t1, "k1")), now, UTC, US, true));
        eq("T2", "no parsable post time gives null", null,
                LossNoticeStamp.stampLine(list(e("", true, "", "k1"), e("", true, "soon", "k2")), now, UTC, US, true));

        // T3 dismissKeys: the loss notices' keys only, in order, non-empty, no repeats.
        eq("T3", "loss keys only, in order", Arrays.asList("0|a|11|loss|10001", "0|a|12|loss|10001"),
                new ArrayList<>(LossNoticeStamp.dismissKeys(list(
                        e("Sim1", true, "" + t1, "0|a|11|loss|10001"), e("Sim1", false, "" + t3, "0|a|3|m|10001"),
                        e("", true, "" + t2, "0|a|12|loss|10001"), e("", true, "" + t2, ""),
                        e("Sim1", true, "" + t1, "0|a|11|loss|10001"), six("", true)))));
        eq("T3", "no loss notice gives no key", 0, LossNoticeStamp.dismissKeys(list(e("Sim1", false, "" + t3, "k3"))).size());
        eq("T3", "null gives an empty set", 0, LossNoticeStamp.dismissKeys(null).size());

        // T4 bannerText: the summary unchanged without a loss notice; with one, the time line under it.
        String sum = "✉   Sim1 — New message";
        eq("T4", "no loss notice: the summary unchanged", sum,
                LossNoticeStamp.bannerText(sum, list(e("Sim1", false, "" + t3, "k3")), now, UTC, US, true));
        eq("T4", "a loss notice: the summary, a new line, the time line", sum + "\nPosted Nov 18 at 22:06",
                LossNoticeStamp.bannerText(sum, list(e("Sim1", false, "" + t3, "k3"), e("", true, "" + t1, "k1")), now, UTC, US, true));
        eq("T4", "a null summary stays null", null, LossNoticeStamp.bannerText(null, list(e("", true, "" + t1, "k1")), now, UTC, US, true));

        if (failed > 0) { System.out.println(failed + " case(s) failed"); System.exit(1); }
        System.out.println("loss-notice-stamp cases: ok");
    }
}
