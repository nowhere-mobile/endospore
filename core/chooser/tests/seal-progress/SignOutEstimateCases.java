// SignOutEstimateCases -- NWP-20270101-04: runs SignOutEstimate (the sign-out screen's time left) against made-up
// SEALING frames, with SweepEstimate for the words. test-seal-progress-java.sh compiles the three together and runs
// this. Every time is in ms, every size in bytes; MB is 1,000,000 bytes, so 1 MB per 1000 ms is 1 MB/s. Prints
// `ok   <name>` or `FAIL <name>: got ... want ...`; exits 1 on any failure.
package com.nowhere.chooser;

public final class SignOutEstimateCases {
    private static final long MB = 1_000_000L;
    private static int cases = 0, fails = 0;

    private static void eq(String name, Object got, Object want) {
        cases++;
        if (got == null ? want == null : got.equals(want)) { System.out.println("ok   " + name); return; }
        fails++;
        System.out.println("FAIL " + name + ": got " + (got == null ? "null" : "\"" + got + "\"")
                + " want " + (want == null ? "null" : "\"" + want + "\""));
    }

    /** Save frames of {@code seg} at 1 MB/s from {@code t0}, done from 0, one a second for {@code secs} seconds. */
    private static void saveAt1MBs(SignOutEstimate e, int seg, long t0, int secs, long total) {
        for (int s = 0; s <= secs; s++) e.frame(true, seg, false, s * MB, total, t0 + s * 1000L);
    }

    public static void main(String[] args) {
        // T1: the rate counts only consecutive save frames of one segment.
        SignOutEstimate e = new SignOutEstimate();
        e.frame(true, 3, false, 0, 100 * MB, 0);
        e.frame(true, 3, false, 1 * MB, 100 * MB, 1000);
        eq("T1 same-seg pair bytes", e.measuredBytes(), 1 * MB);
        eq("T1 same-seg pair ms", e.measuredMs(), 1000L);
        e.frame(false, 3, false, 2 * MB, 100 * MB, 2000);      // prepare: breaks the pair
        e.frame(true, 3, false, 5 * MB, 100 * MB, 3000);       // no pair before it
        eq("T1 prepare frame adds no bytes", e.measuredBytes(), 1 * MB);
        eq("T1 prepare frame adds no ms", e.measuredMs(), 1000L);
        e.frame(true, 4, false, 9 * MB, 100 * MB, 4000);       // another seg: its counter is not seg 3's
        eq("T1 seg change adds no bytes", e.measuredBytes(), 1 * MB);
        eq("T1 seg change adds no ms", e.measuredMs(), 1000L);
        e.frame(true, 4, false, 10 * MB, 100 * MB, 5000);
        eq("T1 next same-seg pair bytes", e.measuredBytes(), 2 * MB);
        eq("T1 next same-seg pair ms", e.measuredMs(), 2000L);
        e.frame(true, 4, false, 10 * MB, 100 * MB, 6000);      // no bytes went: the time still counts
        eq("T1 a stalled pair adds ms only", e.measuredMs(), 3000L);
        eq("T1 a stalled pair adds no bytes", e.measuredBytes(), 2 * MB);

        // T2: no line before MIN_RATE_MS of measured save time.
        e = new SignOutEstimate();
        e.frame(true, 4, false, 0, 105 * MB, 0);
        e.frame(true, 4, false, 1 * MB, 105 * MB, 1000);
        eq("T2 no line at 1000 ms", e.line(1000), "");
        e.frame(true, 4, false, 4_999_000L, 105 * MB, 4999);
        eq("T2 no line at 4999 ms", e.line(4999), "");
        e.frame(true, 4, false, 5 * MB, 105 * MB, 5000);
        eq("T2 a line at 5000 ms (100 MB left at 1 MB/s)", e.line(5000), "About 1–3 minutes left");

        // T3: no line on segs 0-3; seg 4: 100 MB left at 1 MB/s -> mid 100 s, low 80 s, high 125 s.
        e = new SignOutEstimate();
        for (int seg = 0; seg <= 3; seg++) {
            long t0 = seg * 20_000L;
            e.frame(false, seg, false, 0, 50 * MB, t0);
            saveAt1MBs(e, seg, t0 + 1000, 10, 50 * MB);
            eq("T3 no line on seg " + seg, e.line(t0 + 11_000), "");
        }
        eq("T3 measured 40 MB", e.measuredBytes(), 40 * MB);
        eq("T3 measured 40 s", e.measuredMs(), 40_000L);
        e.frame(false, 4, false, 0, 100 * MB, 80_000);
        eq("T3 no line on seg 4's prepare", e.line(80_000), "");
        e.frame(true, 4, false, 0, 100 * MB, 81_000);
        eq("T3 seg 4 range", e.line(81_000), "About 1–3 minutes left");
        eq("T3 SweepEstimate words for 80 s-125 s", SweepEstimate.line(80_000, 125_000), "About 1–3 minutes left");

        // T4: later frames of the same leg do not change it, at a much slower rate (0.1 MB/s for 30 s).
        for (int s = 1; s <= 30; s++) e.frame(true, 4, false, s * MB / 10, 100 * MB, 81_000 + s * 1000L);
        eq("T4 the rate changed", e.measuredBytes(), 43 * MB);
        eq("T4 the range did not", e.line(111_000), "About 1–3 minutes left");

        // T5: the overrun is after estAt + high, not at it (estAt 81000, high 125000).
        eq("T5 at estAt + high: still the range", e.line(81_000 + 125_000), "About 1–3 minutes left");
        eq("T5 at estAt + high + 1: overrun", e.line(81_000 + 125_000 + 1), SweepEstimate.OVERRUN);

        // T6: a new round clears it and breaks the pair; the next round's seg 4 makes a new one.
        e = new SignOutEstimate();
        e.frame(true, 4, false, 0, 110 * MB, 0);
        e.frame(true, 4, false, 10 * MB, 110 * MB, 10_000);
        eq("T6 first round range", e.line(10_000), "About 1–3 minutes left");
        e.frame(true, 0, true, 0, 5 * MB, 20_000);              // #128: the scope index went backward
        eq("T6 new round: no line", e.line(20_000), "");
        eq("T6 the boundary frame completes no pair", e.measuredMs(), 10_000L);
        e.frame(true, 0, false, 5 * MB, 5 * MB, 25_000);
        eq("T6 the totals carry over the round", e.measuredBytes(), 15 * MB);
        e.frame(false, 4, false, 0, 400 * MB, 26_000);
        e.frame(true, 4, false, 0, 400 * MB, 27_000);
        // 400 MB left at 1 MB/s: mid 400 s, low 320 s, high 500 s.
        eq("T6 second round range", e.line(27_000), "About 5–9 minutes left");

        // T7: no bytes left, no line.
        e = new SignOutEstimate();
        saveAt1MBs(e, 3, 0, 10, 10 * MB);
        e.frame(false, 4, false, 0, 7 * MB, 11_000);
        e.frame(true, 4, false, 7 * MB, 7 * MB, 12_000);
        eq("T7 nothing left: no line", e.line(12_000), "");

        System.out.println(cases + " cases, " + fails + " failed");
        if (fails > 0) System.exit(1);
    }
}
