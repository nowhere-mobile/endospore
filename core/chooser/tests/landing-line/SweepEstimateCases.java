package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/** NWP-20261230-26: the Auto sweep's estimate, SweepEstimate's pure rules (test-landing-line-java.sh, E1-E7). */
public class SweepEstimateCases {
    static int fails = 0;

    static void eq(String what, Object got, Object want) {
        boolean same = want == null ? got == null : want.equals(got);
        if (same) { System.out.println("ok " + what); return; }
        fails++;
        System.out.println("FAIL " + what + ": got " + show(got) + ", want " + show(want));
    }

    static String show(Object o) {
        if (o == null) return "null";
        if (o instanceof long[]) return Arrays.toString((long[]) o);
        return "\"" + o + "\"";
    }

    static void range(String what, List<Long> samples, int left, long[] want) {
        long[] got = SweepEstimate.range(samples, left);
        boolean same = want == null ? got == null : Arrays.equals(got, want);
        if (same) { System.out.println("ok " + what); return; }
        fails++;
        System.out.println("FAIL " + what + ": got " + show(got) + ", want " + show(want));
    }

    static List<Long> ms(long... v) {
        List<Long> out = new ArrayList<>();
        for (long x : v) out.add(x);
        return out;
    }

    public static void main(String[] a) {
        // E1 history: this device's samples only, newest last; any malformed line is skipped.
        String two = "sweep lynx 1000\nsweep husky 2000\nsweep lynx 3000\n";
        eq("E1 history: this device's samples in order", SweepEstimate.history(two, "lynx"), ms(1000, 3000));
        eq("E1 history: another device's samples are not this device's", SweepEstimate.history(two, "husky"), ms(2000));
        eq("E1 history: a device with no line has none", SweepEstimate.history(two, "tangor"), ms());
        eq("E1 history: null text has none", SweepEstimate.history(null, "lynx"), ms());
        String bad = "sweep lynx\nsweep lynx 10 x\nsweep Lynx 5\nsweepx lynx 5\nsweep lynx 0\nsweep lynx 86400001\n"
                + "sweep lynx -5\nsweep lynx 01\nsweep lynx 5\r\n sweep lynx 5\nsweep  lynx 5\nsweep lynx 5x\n"
                + "sweep abcdefghijklmnopqrstuvwxyz0123456 5\nsweep ly-nx 5\n\nsweep lynx 86400000\nsweep lynx 1\n";
        eq("E1 history: malformed lines skipped, 1 and 86400000 kept", SweepEstimate.history(bad, "lynx"), ms(86400000, 1));
        eq("E1 history: a 32-character device word is one",
                SweepEstimate.history("sweep abcdefghijklmnopqrstuvwxyz012345 7\n", "abcdefghijklmnopqrstuvwxyz012345"), ms(7));
        eq("E1 device: lower-cased", SweepEstimate.device("Lynx"), "lynx");
        eq("E1 device: a word that does not match is unknown", SweepEstimate.device("ly-nx"), "unknown");
        eq("E1 device: empty is unknown", SweepEstimate.device(""), "unknown");
        eq("E1 device: null is unknown", SweepEstimate.device(null), "unknown");

        // E2 record: the sample appended, at most 20 per device and 60 lines in all, the oldest dropped.
        eq("E2 record: the first sample", SweepEstimate.record("", "lynx", 5), "sweep lynx 5\n");
        eq("E2 record: appended last", SweepEstimate.record(two, "lynx", 9), two + "sweep lynx 9\n");
        String t = "";
        for (int i = 1; i <= 25; i++) t = SweepEstimate.record(t, "lynx", i);
        List<Long> want20 = new ArrayList<>();
        for (long i = 6; i <= 25; i++) want20.add(i);
        eq("E2 record: 20 kept per device, the oldest dropped", SweepEstimate.history(t, "lynx"), want20);
        String mix = "";
        for (int i = 1; i <= 25; i++) {
            mix = SweepEstimate.record(mix, "lynx", i);
            mix = SweepEstimate.record(mix, "husky", 100 + i);
        }
        eq("E2 record: interleaved, 20 for lynx", SweepEstimate.history(mix, "lynx").size(), 20);
        eq("E2 record: interleaved, 20 for husky", SweepEstimate.history(mix, "husky").size(), 20);
        eq("E2 record: interleaved, lynx keeps its newest", SweepEstimate.history(mix, "lynx").get(0), 6L);
        String four = "";
        for (String d : new String[] {"aa", "bb", "cc", "dd"}) {
            for (int i = 1; i <= 20; i++) four = SweepEstimate.record(four, d, i);
        }
        eq("E2 record: 60 lines in all", four.split("\n").length, 60);
        eq("E2 record: the oldest device's lines dropped first", SweepEstimate.history(four, "aa"), ms());
        eq("E2 record: the newest device keeps 20", SweepEstimate.history(four, "dd").size(), 20);
        eq("E2 record: an invalid device adds nothing", SweepEstimate.record(two, "Ly-nx", 5), two);
        eq("E2 record: ms 0 adds nothing", SweepEstimate.record(two, "lynx", 0), two);
        eq("E2 record: ms above 86400000 adds nothing", SweepEstimate.record(two, "lynx", 86400001L), two);
        eq("E2 record: malformed lines dropped in the rewrite", SweepEstimate.record("junk\nsweep lynx 4\nsweep lynx 0\n", "lynx", 6),
                "sweep lynx 4\nsweep lynx 6\n");

        // E3 range: apps left x the 25th and the 75th percentile (nearest rank); high at least low x 5 / 4.
        range("E3 range: no samples", ms(), 3, null);
        range("E3 range: null samples", null, 3, null);
        range("E3 range: no app left", ms(60000), 0, null);
        range("E3 range: apps left below 0", ms(60000), -1, null);
        range("E3 range: 8 samples, p25 and p75 times 3",
                ms(80000, 10000, 70000, 20000, 60000, 30000, 50000, 40000), 3, new long[] {60000, 180000});
        range("E3 range: 5 samples, nearest rank", ms(50000, 40000, 30000, 20000, 10000), 1, new long[] {20000, 40000});
        range("E3 range: one sample, high raised to low x 5 / 4", ms(60000), 2, new long[] {120000, 150000});
        range("E3 range: close samples, high raised to low x 5 / 4", ms(100000, 101000, 102000, 103000), 4,
                new long[] {400000, 500000});
        range("E3 range: a few ms is still a range", ms(1), 1, new long[] {1, 2});

        // E4 the words.
        eq("E4 line: 59 s", SweepEstimate.line(30000, 59000), "Less than a minute left");
        eq("E4 line: 60 s", SweepEstimate.line(60000, 60000), "About a minute left");
        eq("E4 line: 1 minute, low under half a minute", SweepEstimate.line(10000, 60000), "About a minute left");
        eq("E4 line: equal bounds", SweepEstimate.line(300000, 300000), "About 5 minutes left");
        eq("E4 line: bounds equal once rounded", SweepEstimate.line(290000, 300000), "About 5 minutes left");
        eq("E4 line: a minutes range", SweepEstimate.line(120000, 300000), "About 2–5 minutes left");
        eq("E4 line: high rounds up", SweepEstimate.line(120000, 240001), "About 2–5 minutes left");
        eq("E4 line: 119 minutes", SweepEstimate.line(60 * 60000L, 119 * 60000L), "About 60–119 minutes left");
        eq("E4 line: 120 minutes is hours", SweepEstimate.line(60 * 60000L, 120 * 60000L), "About 1–2 hours left");
        eq("E4 line: just over 119 minutes is hours", SweepEstimate.line(60 * 60000L, 119 * 60000L + 1), "About 1–2 hours left");
        eq("E4 line: equal hours", SweepEstimate.line(3 * 3600000L, 3 * 3600000L), "About 3 hours left");
        eq("E4 OVERRUN words", SweepEstimate.OVERRUN, "Taking longer than usual");

        // E5 overrun: strictly past high.
        eq("E5 overrun: at high is not overrun", SweepEstimate.overrun(1000, 500, 1500), false);
        eq("E5 overrun: high + 1 is overrun", SweepEstimate.overrun(1000, 500, 1501), true);
        eq("E5 overrun: before high is not overrun", SweepEstimate.overrun(1000, 500, 1200), false);

        // E6 the published record: one sweep's, whole, and nothing for another.
        SweepEstimate.publish(7, new long[] {60000, 120000}, 100);
        SweepEstimate.Est e = SweepEstimate.current(7);
        eq("E6 the published estimate is read for its sweep", e == null ? null : e.sweep + " " + e.estAt + " " + e.low + " " + e.high,
                "7 100 60000 120000");
        eq("E6 another sweep reads none", SweepEstimate.current(8), null);
        eq("E6 sweep 0 reads none", SweepEstimate.current(0), null);
        SweepEstimate.publish(7, null, 200);
        eq("E6 a null range clears it", SweepEstimate.current(7), null);
        SweepEstimate.publish(0, new long[] {1, 2}, 300);
        eq("E6 sweep 0 publishes none", SweepEstimate.current(0), null);

        System.out.println(fails == 0 ? "ok E1-E6 the Auto sweep's estimate" : "FAIL " + fails + " estimate case(s)");
        System.exit(fails == 0 ? 0 : 1);
    }
}
