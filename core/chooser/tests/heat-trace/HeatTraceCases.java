package com.nowhere.chooser;

import java.util.Arrays;
import java.util.List;

/** NWP-20261227-21: HeatTrace's two windows. Each failed case prints "FAIL H<n> ..."; exits 1 on any. */
public final class HeatTraceCases {
    private static int fails = 0;

    private static void eq(String id, String what, List<String> got, String... want) {
        List<String> w = Arrays.asList(want);
        if (w.equals(got)) {
            System.out.println("ok " + id + " " + what);
        } else {
            System.out.println("FAIL " + id + " " + what + ": got " + got + " want " + w);
            fails++;
        }
    }

    public static void main(String[] args) {
        HeatTrace h;

        // H1: a sweep window read 1, 3, 2 (the closing tick's 2 counts): start 1, peak 3, end 2, two ticks at >= 2.
        h = new HeatTrace();
        eq("H1", "the opening tick sends nothing", h.tick(true, false, 1, 10_000L));
        eq("H1", "a live tick sends nothing", h.tick(true, false, 3, 15_000L));
        eq("H1", "the closing tick sends the window", h.tick(false, false, 2, 22_900L), "sweep 1 3 2 12 2");
        eq("H1", "the closed window sends nothing more", h.tick(false, false, 2, 27_900L));
        // H1: the closing reading is the hottest: it is the peak, never a peak below the end.
        h = new HeatTrace();
        h.tick(true, false, 1, 0L);
        h.tick(true, false, 1, 5_000L);
        eq("H1", "a closing reading above the rest is the peak", h.tick(false, false, 4, 10_000L), "sweep 1 4 4 10 1");
        // H1: status 2 (MODERATE) is hot, 1 (LIGHT) is not.
        h = new HeatTrace();
        h.tick(true, false, 2, 0L);
        h.tick(true, false, 1, 5_000L);
        eq("H1", "MODERATE counts as hot, LIGHT does not", h.tick(false, false, 1, 5_999L), "sweep 2 2 1 5 1");

        // H2: overlapping windows close independently; both closing on one tick come sweep first.
        h = new HeatTrace();
        eq("H2", "the sweep opens", h.tick(true, false, 0, 0L));
        eq("H2", "the lander opens beside it", h.tick(true, true, 2, 5_000L));
        eq("H2", "the sweep closes alone", h.tick(false, true, 3, 10_000L), "sweep 0 3 3 10 2");
        eq("H2", "the lander runs on", h.tick(false, true, 1, 15_000L));
        eq("H2", "the lander closes alone", h.tick(false, false, 0, 20_000L), "lander 2 3 0 15 2");
        h = new HeatTrace();
        h.tick(true, true, 1, 0L);
        eq("H2", "both close on one tick, sweep first", h.tick(false, false, 2, 3_000L),
                "sweep 1 2 2 3 1", "lander 1 2 2 3 1");

        // H3: a failed read inside a window neither lowers nor raises the peak.
        h = new HeatTrace();
        h.tick(false, true, 1, 0L);
        h.tick(false, true, 3, 5_000L);
        h.tick(false, true, -1, 10_000L);
        h.tick(false, true, 7, 15_000L);
        eq("H3", "-1 and 7 inside a window keep the peak at 3", h.tick(false, false, 1, 20_000L), "lander 1 3 1 20 1");
        h = new HeatTrace();
        h.tick(false, true, -1, 0L);
        h.tick(false, true, 0, 5_000L);
        eq("H3", "a failed start and end stay -1 around a real reading", h.tick(false, false, -1, 10_000L),
                "lander -1 0 -1 10 0");

        // H4: every reading failed: -1 -1 -1, never 0 0 0.
        h = new HeatTrace();
        h.tick(true, false, -1, 0L);
        h.tick(true, false, -5, 5_000L);
        eq("H4", "an all-failed window reports -1 -1 -1", h.tick(false, false, -1, 10_000L), "sweep -1 -1 -1 10 0");
        h = new HeatTrace();
        h.tick(true, false, 7, 0L);
        eq("H4", "a reading above 6 is a failed read", h.tick(false, false, Integer.MAX_VALUE, 1_000L), "sweep -1 -1 -1 1 0");

        // H5: endAll closes an open window with its reading; a closed one sends nothing.
        h = new HeatTrace();
        h.tick(true, false, 1, 0L);
        h.tick(false, true, 2, 4_000L); // the sweep closes here, the lander opens
        h.tick(false, true, 2, 5_000L);
        eq("H5", "endAll closes only the open lander", h.endAll(4, 9_000L), "lander 2 4 4 5 3");
        eq("H5", "a second endAll sends nothing", h.endAll(4, 9_500L));
        eq("H5", "endAll on a fresh trace sends nothing", new HeatTrace().endAll(3, 0L));

        // H6: flags that stay false send nothing, whatever the reading.
        h = new HeatTrace();
        for (int s = -1; s <= 7; s++) {
            eq("H6", "both flags false at status " + s, h.tick(false, false, s, s * 5_000L));
        }

        if (fails > 0) {
            System.out.println(fails + " case(s) FAILED");
            System.exit(1);
        }
        System.out.println("all cases passed");
    }
}
