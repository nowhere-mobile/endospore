package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/** NWP-20270107-08: the Auto sweep's estimate, SweepEstimate's pure rules (test-landing-line-java.sh, E1-E8). */
public class SweepEstimateCases {
    static int fails = 0;

    static void eq(String what, Object got, Object want) {
        boolean same = want == null ? got == null : want.equals(got);
        if (same) { System.out.println("ok " + what); return; }
        fails++;
        System.out.println("FAIL " + what + ": got " + show(got) + ", want " + show(want));
    }

    static String show(Object o) { return o == null ? "null" : "\"" + o + "\""; }

    static final String LYNX = "lynx";
    static final long T0 = 5_000_000L; // when a running app started
    static long nextSweep = 100;

    /** A history on lynx: app "a<i>" took s[i] seconds; 0 stores none. */
    static String history(int... s) {
        String t = "";
        for (int i = 0; i < s.length; i++) if (s[i] > 0) t = SweepEstimate.record(t, LYNX, "a" + i, s[i] * 1000L);
        return t;
    }

    static List<String> apps(int from, int to) {
        List<String> out = new ArrayList<>();
        for (int i = from; i < to; i++) out.add("a" + i);
        return out;
    }

    /** The plan of a sweep over the apps a0.. with these seconds. */
    static SweepEstimate.Plan plan(int... s) { return SweepEstimate.plan(history(s), LYNX, apps(0, s.length), null); }

    /** Publish for a new sweep and read it back. */
    static SweepEstimate.Est est(SweepEstimate.Plan p, int from, long startAt) {
        long sweep = ++nextSweep;
        SweepEstimate.publish(sweep, p, from, startAt);
        return SweepEstimate.current(sweep);
    }

    static String range(SweepEstimate.Est e, long now) {
        if (e == null) return null;
        long[] r = SweepEstimate.range(e, now);
        return r[0] + "-" + r[1];
    }

    static String text(SweepEstimate.Est e, long now) { return e == null ? null : SweepEstimate.text(e, now); }

    static int lines(String t) { return t.isEmpty() ? 0 : t.split("\n").length; }

    public static void main(String[] a) {
        final long idle = SweepEstimate.NONE_RUNS;

        // E1 the store: `<device> <app> <ms>`, the newest time per app and phone, last; no app is named.
        eq("E1 the whole line of com.example.app", SweepEstimate.record("", LYNX, "com.example.app", 5), "lynx 8a464e05 5\n");
        String two = "lynx 0000000a 1000\nhusky 0000000a 2000\nlynx 0000000b 3000\n";
        eq("E1 times: this phone's", new java.util.TreeMap<>(SweepEstimate.times(two, LYNX)).toString(), "{0000000a=1000, 0000000b=3000}");
        eq("E1 times: another phone's time is not read", SweepEstimate.times(two, "husky").toString(), "{0000000a=2000}");
        eq("E1 times: a phone with no line has none", SweepEstimate.times(two, "tangor").size(), 0);
        eq("E1 times: null text has none", SweepEstimate.times(null, LYNX).size(), 0);
        String t = SweepEstimate.record("", LYNX, "p.one", 10);
        t = SweepEstimate.record(t, LYNX, "p.two", 20);
        t = SweepEstimate.record(t, "husky", "p.one", 30);
        String one = SweepEstimate.app("p.one"), sec = SweepEstimate.app("p.two");
        eq("E1 record: a new time replaces this phone's old one and goes last", SweepEstimate.record(t, LYNX, "p.one", 40),
                "lynx " + sec + " 20\nhusky " + one + " 30\nlynx " + one + " 40\n");
        String bad = "sweep lynx 1000\nlynx 0000000a\nlynx 0000000a 5 x\nLynx 0000000a 5\nlynx 0000000A 5\nlynx 000000a 5\n"
                + "lynx 0000000ab 5\nlynx com.example.app 5\nlynx 0000000a 0\nlynx 0000000a 86400001\nlynx 0000000a -5\n"
                + "lynx 0000000a 01\nlynx 0000000a 5\r\n lynx 0000000a 5\nlynx  0000000a 5\nly-nx 0000000a 5\n"
                + "abcdefghijklmnopqrstuvwxyz0123456 0000000a 5\n\n";
        eq("E1 times: malformed lines are not read", SweepEstimate.times(bad, LYNX).size(), 0);
        eq("E1 record: malformed lines are dropped, ms 1 and 86400000 kept",
                SweepEstimate.record(bad + "lynx 0000000c 1\n", LYNX, "p.one", 86_400_000L), "lynx 0000000c 1\nlynx " + one + " 86400000\n");
        eq("E1 record: ms 0 adds nothing", SweepEstimate.record(two, LYNX, "p.one", 0), two);
        eq("E1 record: ms above 86400000 adds nothing", SweepEstimate.record(two, LYNX, "p.one", 86_400_001L), two);
        eq("E1 record: an invalid device adds nothing", SweepEstimate.record(two, "Ly-nx", "p.one", 5), two);
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < 300; i++) b.append(String.format("lynx %08x %d\n", i, i + 1));
        String full = SweepEstimate.record(b.toString(), LYNX, "p.one", 7);
        eq("E1 record: 301 apps keep 300", lines(full), 300);
        eq("E1 record: the oldest app is dropped, the newest kept", full.startsWith("lynx 00000001 2\n") && full.endsWith("lynx " + one + " 7\n"), true);
        b = new StringBuilder();
        for (String d : new String[] {"aa", "bb", "cc", "dd"}) {
            for (int i = 0; i < 300; i++) b.append(d).append(String.format(" %08x 5\n", i));
        }
        String four = SweepEstimate.record(b.toString(), "dd", "p.one", 7);
        eq("E1 record: four phones of 300 keep 900", lines(four), 900);
        eq("E1 record: the oldest phone's lines go first", SweepEstimate.times(four, "aa").size() + " " + SweepEstimate.times(four, "dd").size(), "0 300");
        eq("E1 device: lower-cased", SweepEstimate.device("Lynx"), "lynx");
        eq("E1 device: a word that does not match is unknown", SweepEstimate.device("ly-nx"), "unknown");
        eq("E1 device: empty is unknown", SweepEstimate.device(""), "unknown");
        eq("E1 device: null is unknown", SweepEstimate.device(null), "unknown");

        // E2 the range over known apps, 240, 60 and 120 s.
        SweepEstimate.Plan known = plan(240, 60, 120);
        SweepEstimate.Est e = est(known, 0, idle);
        eq("E2 none running", range(e, T0), "327437-526448");
        eq("E2 none running, the words", text(e, T0), "About 5–9 minutes left");
        eq("E2 none running, ten minutes later: it stands still", range(e, T0 + 600_000), "327437-526448");
        eq("E2 none running, the words ten minutes later", text(e, T0 + 600_000), "About 5–9 minutes left");
        e = est(known, 0, T0);
        eq("E2 the first at its start", range(e, T0), "327437-526448");
        eq("E2 the first 100 s in", range(e, T0 + 100_000), "231524-421747");
        eq("E2 the first 300 s in: it adds nothing, not less", range(e, T0 + 300_000), "95573-277092");
        eq("E2 after the first", range(est(known, 1, idle), T0), "135909-230704");
        eq("E2 no app left: no line", est(known, 3, idle), null);
        eq("E2 the plan counts the apps with a time", plan(240, 0, 120).timed(), 2);

        // E3 apps without a time add M/2 and 2 x M; the floor comes last.
        eq("E3 300/100/200 s and one without (M 200 s)", range(est(plan(300, 100, 200, 0), 0, idle), T0), "572721-1146371");
        eq("E3 100/300 s and one without: the lower middle, M 100 s", range(est(plan(100, 300, 0), 0, idle), T0), "347044-718400");
        long s1 = ++nextSweep; // one without a time and 100 s: over the gate, so the number shows from an app before them
        SweepEstimate.Plan mixed = plan(100, 0, 100);
        SweepEstimate.publish(s1, mixed, 0, idle);
        SweepEstimate.publish(s1, mixed, 1, T0);
        eq("E3 one without, 60 s in, and 100 s", range(SweepEstimate.current(s1), T0 + 60_000), "68377-276366");
        SweepEstimate.Est floor = est(plan(240, 0), 0, T0);
        eq("E3 240 s and one without: over the gate, no line", floor, null);
        long s2 = ++nextSweep;
        SweepEstimate.Plan late = plan(240, 240, 0);
        SweepEstimate.publish(s2, late, 0, idle);
        SweepEstimate.publish(s2, late, 1, T0);
        String lateRange = range(SweepEstimate.current(s2), T0 + 230_000);
        eq("E3 240 s, 230 s in, one without: floored after its M/2", lateRange == null ? null : lateRange.split("-")[0], "57993");

        // E4 the gate: at most 3/8 of the total without a time; a number once shown stays, also over a Resume.
        SweepEstimate.Plan three = plan(300, 100, 100, 0, 0, 0);
        long s3 = ++nextSweep;
        SweepEstimate.publish(s3, three, 0, idle);
        eq("E4 three without of 800 s: shown", SweepEstimate.current(s3) != null, true);
        SweepEstimate.publish(s3, three, 1, idle);
        eq("E4 it stays once the 300 s app is gone", SweepEstimate.current(s3) != null, true);
        eq("E4 the same apps left hold no number back for a new sweep", est(three, 1, idle), null);
        eq("E4 four without of 900 s: not shown", est(plan(300, 100, 100, 0, 0, 0, 0), 0, idle), null);
        long s4 = ++nextSweep;
        SweepEstimate.Plan before = plan(100, 0);
        SweepEstimate.publish(s4, before, 0, idle);
        eq("E4 one of two without: not shown", SweepEstimate.current(s4), null);
        long s5 = ++nextSweep;
        SweepEstimate.publish(s5, plan(100, 100, 0), 0, idle);
        eq("E4 one of three without: shown", SweepEstimate.current(s5) != null, true);
        SweepEstimate.Plan resumed = SweepEstimate.plan(history(100, 100, 0), LYNX, apps(2, 3), new String[] {"a0", "a1", "a2"});
        SweepEstimate.publish(s5, resumed, 0, idle);
        eq("E4 a Resume keeps it, M from the card's landed apps", range(SweepEstimate.current(s5), T0), "50000-200000");
        eq("E4 the card's rows count each app once in M", SweepEstimate.plan(history(100, 200, 300), LYNX, apps(2, 3), new String[] {"a0", "a1", "a2"}).middle, 200_000L);
        eq("E4 no app with a time: no line", est(plan(0, 0), 0, idle), null);
        eq("E4 another phone's times: no line", est(SweepEstimate.plan(history(240, 60), "husky", apps(0, 2), null), 0, idle), null);

        // E5 "Taking longer than usual": past the app's own high end, and at least 60 s past its own time.
        eq("E5 overrun: at high is not overrun", SweepEstimate.overrun(1000, 500, 1500), false);
        eq("E5 overrun: high + 1 is overrun", SweepEstimate.overrun(1000, 500, 1501), true);
        SweepEstimate.Plan p200 = plan(200, 200), p60 = plan(60, 60);
        SweepEstimate.Est r200 = est(p200, 0, T0), r60 = est(p60, 0, T0);
        eq("E5 200 s app: not at 272,732", SweepEstimate.OVERRUN.equals(text(r200, T0 + 272_732)), false);
        eq("E5 200 s app: at 272,733", text(r200, T0 + 272_733), "Taking longer than usual");
        eq("E5 60 s app: not at 119,999", SweepEstimate.OVERRUN.equals(text(r60, T0 + 119_999)), false);
        eq("E5 60 s app: at 120,000", text(r60, T0 + 120_000), "Taking longer than usual");
        long s6 = ++nextSweep;
        SweepEstimate.Plan newOne = plan(100, 0, 100);
        SweepEstimate.publish(s6, newOne, 0, idle);
        SweepEstimate.publish(s6, newOne, 1, T0);
        eq("E5 without a time (M 100 s): not at 200,000", SweepEstimate.OVERRUN.equals(text(SweepEstimate.current(s6), T0 + 200_000)), false);
        eq("E5 without a time (M 100 s): at 200,001", text(SweepEstimate.current(s6), T0 + 200_001), "Taking longer than usual");
        SweepEstimate.publish(s6, newOne, 2, idle);
        eq("E5 gone at that app's end", text(SweepEstimate.current(s6), T0 + 900_000), "About 1–2 minutes left");
        eq("E5 never where no number shows", est(plan(100, 0), 0, T0), null);

        // E6 the next look.
        eq("E6 60 s at the start", SweepEstimate.nextCheck(r200, T0), 60_000L);
        eq("E6 at the limit when that is sooner", SweepEstimate.nextCheck(r200, T0 + 250_000), 22_733L);
        eq("E6 the last ms before it", SweepEstimate.nextCheck(r200, T0 + 272_732), 1L);
        eq("E6 60 s again once past it", SweepEstimate.nextCheck(r200, T0 + 272_733), 60_000L);
        eq("E6 none while no app runs", SweepEstimate.nextCheck(est(p200, 0, idle), T0), 0L);

        // E7 the published record: one sweep's, and nothing for another.
        SweepEstimate.publish(7, p200, 0, T0);
        eq("E7 the published estimate is read for its sweep", SweepEstimate.current(7) != null && SweepEstimate.current(7).sweep == 7, true);
        eq("E7 another sweep reads none", SweepEstimate.current(8), null);
        eq("E7 sweep 0 reads none", SweepEstimate.current(0), null);
        SweepEstimate.publish(7, p200, 2, idle);
        eq("E7 no app left clears it", SweepEstimate.current(7), null);
        SweepEstimate.publish(0, p200, 0, idle);
        eq("E7 sweep 0 publishes none", SweepEstimate.current(0), null);
        SweepEstimate.publish(9, SweepEstimate.plan("", LYNX, apps(0, 0), new String[] {"a0"}), 0, idle);
        eq("E7 an empty work list publishes none", SweepEstimate.current(9), null);

        // E8 the words: both ends to the nearest minute, or hour.
        final long min = 60_000L;
        eq("E8 59,999 ms", SweepEstimate.line(30_000, 59_999), "Less than a minute left");
        eq("E8 60,000 ms", SweepEstimate.line(60_000, 60_000), "About a minute left");
        eq("E8 89,999 ms", SweepEstimate.line(60_000, 89_999), "About a minute left");
        eq("E8 1 minute, low under half a minute", SweepEstimate.line(10_000, 60_000), "About a minute left");
        eq("E8 90,000 ms", SweepEstimate.line(60_000, 90_000), "About 1–2 minutes left");
        eq("E8 bounds equal once rounded", SweepEstimate.line(290_000, 300_000), "About 5 minutes left");
        eq("E8 the high end rounds to the nearest", SweepEstimate.line(120_000, 240_001), "About 2–4 minutes left");
        eq("E8 119 min 29.9 s is minutes", SweepEstimate.line(60 * min, 119 * min + 29_900), "About 60–119 minutes left");
        eq("E8 119 min 30 s is hours", SweepEstimate.line(60 * min, 119 * min + 30_000), "About 1–2 hours left");
        eq("E8 149 min is 2 hours", SweepEstimate.line(60 * min, 149 * min), "About 1–2 hours left");
        eq("E8 150 min is 3 hours", SweepEstimate.line(60 * min, 150 * min), "About 1–3 hours left");
        eq("E8 equal hours", SweepEstimate.line(180 * min, 180 * min), "About 3 hours left");
        eq("E8 OVERRUN words", SweepEstimate.OVERRUN, "Taking longer than usual");

        System.out.println(fails == 0 ? "ok E1-E8 the Auto sweep's estimate" : "FAIL " + fails + " estimate case(s)");
        System.exit(fails == 0 ? 0 : 1);
    }
}
