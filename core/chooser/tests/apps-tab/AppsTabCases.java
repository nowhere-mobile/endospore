package com.nowhere.chooser;

import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

// NWP-20261213-03: the cases for AppsTab -- the Apps tab's keep-mode filter (passes, counts), its chip and section-header
// words, the drag pause under a filter, the drop clamp under a Kept header, the section counts, and Move up / Move down
// across a section header. Package names are made up; nothing here
// is a real profile.
public final class AppsTabCases {
    static int fails = 0, runs = 0;

    static void eq(String name, Object want, Object got) {
        runs++;
        if (!String.valueOf(want).equals(String.valueOf(got))) {
            fails++;
            System.out.println("FAIL " + name + "\n     want: " + want + "\n     got:  " + got);
        }
    }

    public static void main(String[] a) {
        AppsTab.Filter ALL = AppsTab.Filter.ALL, INS = AppsTab.Filter.INSTALLED, AUTO = AppsTab.Filter.AUTO,
                OD = AppsTab.Filter.ONDEMAND, OFF = AppsTab.Filter.OFF;

        // C1: passes() for every filter and every mode, null (Off) and a word no filter knows.
        String[] modes = { "installed", "auto", "ondemand", null, "someday" };
        // rows: ALL, INSTALLED, AUTO, ONDEMAND, OFF; columns: the modes above
        boolean[][] want = {
                { true, true, true, true, true },
                { true, false, false, false, false },
                { false, true, false, false, false },
                { false, false, true, false, false },
                { false, false, false, true, false },
        };
        for (AppsTab.Filter f : AppsTab.Filter.values())
            for (int m = 0; m < modes.length; m++)
                eq("C1 passes(" + f + ", " + modes[m] + ")", want[f.ordinal()][m], AppsTab.passes(f, modes[m]));
        eq("C1 the chips' order", "[ALL, INSTALLED, AUTO, ONDEMAND, OFF]", Arrays.toString(AppsTab.Filter.values()));
        eq("C1 the chips' words", "All Installed Auto On-demand Off",
                ALL.word + " " + INS.word + " " + AUTO.word + " " + OD.word + " " + OFF.word);
        eq("C1 the title", "Apps", AppsTab.TITLE);
        eq("C1 the Kept header word", "Kept", AppsTab.KEPT);
        eq("C1 the Off header word", "Off", AppsTab.OFF_HEADER);

        // C2: counts() on a mixed list: an unknown word counts under All only, a row missing from the map is Off.
        List<String> rows = Arrays.asList("p.a", "p.b", "p.c", "p.d", "p.e", "p.f", "p.g", "p.h");
        Map<String, String> m = new HashMap<>();
        m.put("p.a", "installed");
        m.put("p.b", "auto");
        m.put("p.c", "auto");
        m.put("p.d", "ondemand");
        m.put("p.e", "someday");
        m.put("p.not.listed", "auto"); // a keep line with no row is not a row
        int[] n = AppsTab.counts(rows, m);
        eq("C2 counts by ordinal", "[8, 1, 2, 1, 3]", Arrays.toString(n));
        eq("C2 an empty list", "[0, 0, 0, 0, 0]", Arrays.toString(AppsTab.counts(Arrays.<String>asList(), m)));

        // C3: the chip and header text, byte for byte.
        eq("C3 the All chip", "All 100", AppsTab.chip(ALL, 100));
        eq("C3 the On-demand chip", "On-demand 4", AppsTab.chip(OD, 4));
        eq("C3 the Kept header", "Kept · 93", AppsTab.header(AppsTab.KEPT, 93));
        eq("C3 the Off header", "Off · 7", AppsTab.header(AppsTab.OFF_HEADER, 7));

        // C4: the drag shows only on a kept row, with no search and the All filter.
        eq("C4 kept, All, no search", true, AppsTab.reorderable(true, false, ALL));
        eq("C4 kept under a search", false, AppsTab.reorderable(true, true, ALL));
        for (AppsTab.Filter f : AppsTab.Filter.values())
            if (f != ALL) eq("C4 kept under the " + f + " filter", false, AppsTab.reorderable(true, false, f));
        eq("C4 an Off row", false, AppsTab.reorderable(false, false, ALL));

        // C5: clampDrop keeps a drop at or below the first row and at most one past the last kept row.
        eq("C5 above the Kept header", 1, AppsTab.clampDrop(0, 1, 5));
        eq("C5 inside the kept block", 3, AppsTab.clampDrop(3, 1, 5));
        eq("C5 just past the last kept", 6, AppsTab.clampDrop(6, 1, 5));
        eq("C5 among the Off rows", 6, AppsTab.clampDrop(9, 1, 5));
        eq("C5 no header", 0, AppsTab.clampDrop(0, 0, 5));
        eq("C5 nothing else kept", 1, AppsTab.clampDrop(4, 1, -1));

        // C6: sectionCounts counts the rows that show under each header as the list stands, so a drag that moves a row
        // across a header moves its count (RF-002). Kept A, Off B and C; B is switched to Auto and dragged above A.
        int H = AppsTab.HEADER, S = AppsTab.SHOWN, O = AppsTab.OTHER;
        eq("C6 as the rows land", "[1, 2]", Arrays.toString(AppsTab.sectionCounts(new int[] { H, S, H, S, S })));
        eq("C6 a newly kept row dragged above the Off header", "[2, 1]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { H, S, S, H, S })));
        eq("C6 the last Off row dragged up leaves Off empty", "[2, 0]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { H, S, S, H })));
        eq("C6 no kept row: an empty Kept header", "[0, 2]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { H, H, S, S })));
        eq("C6 a hidden row counts under no header", "[1, 1]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { H, S, O, H, O, S })));
        eq("C6 a row above every header counts under none", "[1]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { S, H, S })));
        eq("C6 no header", "[]", Arrays.toString(AppsTab.sectionCounts(new int[] { S, S })));

        // C7: moveTarget steps over a section header, so Move up / Move down still work when an Off row is switched to
        // Auto and stays below the Off header (RF-003). Kept A, then the Off header, then B (now kept) and Off C.
        int K = AppsTab.KEPT_ROW;
        int[] crossed = { H, K, H, K, O };
        eq("C7 B moves up past the Off header to A", 1, AppsTab.moveTarget(crossed, 3, -1));
        eq("C7 A moves down past the Off header to B", 3, AppsTab.moveTarget(crossed, 1, 1));
        eq("C7 A cannot move above the Kept header", -1, AppsTab.moveTarget(crossed, 1, -1));
        eq("C7 B cannot move down onto the Off row C", -1, AppsTab.moveTarget(crossed, 3, 1));
        eq("C7 neighbours with no header between", 1, AppsTab.moveTarget(new int[] { H, K, K }, 2, -1));
        eq("C7 ... and down", 2, AppsTab.moveTarget(new int[] { H, K, K }, 1, 1));
        eq("C7 the last kept row before the Off header and an Off row", -1,
                AppsTab.moveTarget(new int[] { H, K, H, O }, 1, 1));
        eq("C7 the last kept row at the end of the list", -1, AppsTab.moveTarget(new int[] { H, K, H }, 1, 1));
        eq("C7 an Off row never moves", -1, AppsTab.moveTarget(new int[] { H, K, O }, 2, -1));
        eq("C7 a header never moves", -1, AppsTab.moveTarget(crossed, 2, 1));
        eq("C7 two headers in a row are both stepped over", 0, AppsTab.moveTarget(new int[] { K, H, H, K }, 3, -1));
        eq("C7 a step of 0 is no move", -1, AppsTab.moveTarget(crossed, 3, 0));
        eq("C7 a step of 2 is no move", -1, AppsTab.moveTarget(crossed, 1, 2));
        eq("C7 a row outside the list", -1, AppsTab.moveTarget(crossed, 5, -1));

        System.out.println(runs + " cases, " + fails + " failed");
        if (fails > 0) System.exit(1);
    }
}
