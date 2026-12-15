package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeSet;

// NWP-20261213-03: the cases for AppsTab -- the Apps tab's keep-mode filter (passes, counts), its chip and section-header
// words, the drag pause under a filter and the section counts. NWP-20261229-01: the four groups by keep mode (groupOf,
// ordered), the drop clamp inside the dragged row's group (groupSpan, clampDrop), and Move up / Move down that never
// cross a header. Package names are made up; nothing here is a real profile.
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
        eq("C1 the groups' order", "[INSTALLED, AUTO, ONDEMAND, OFF]", Arrays.toString(AppsTab.Group.values()));
        for (AppsTab.Group g : AppsTab.Group.values())
            eq("C1 the " + g + " header word is its chip's", AppsTab.Filter.valueOf(g.name()).word, g.word);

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
        eq("C3 the Installed header", "Installed · 3", AppsTab.header(AppsTab.Group.INSTALLED.word, 3));
        eq("C3 the Auto header", "Auto · 12", AppsTab.header(AppsTab.Group.AUTO.word, 12));
        eq("C3 the On-demand header", "On-demand · 4", AppsTab.header(AppsTab.Group.ONDEMAND.word, 4));
        eq("C3 the Off header", "Off · 7", AppsTab.header(AppsTab.Group.OFF.word, 7));

        // C4: the drag shows only on a kept row, with no search and the All filter.
        eq("C4 kept, All, no search", true, AppsTab.reorderable(true, false, ALL));
        eq("C4 kept under a search", false, AppsTab.reorderable(true, true, ALL));
        for (AppsTab.Filter f : AppsTab.Filter.values())
            if (f != ALL) eq("C4 kept under the " + f + " filter", false, AppsTab.reorderable(true, false, f));
        eq("C4 an Off row", false, AppsTab.reorderable(false, false, ALL));

        // C5: clampDrop(to, lo, hi) keeps an insertion index in [lo, hi], both inclusive. The drag passes its group's
        // span among the other children (rows at 2..4 here) as lo = 2, hi = 4 + 1.
        eq("C5 inside the group", 3, AppsTab.clampDrop(3, 2, 5));
        eq("C5 just after the group's last row", 5, AppsTab.clampDrop(5, 2, 5));
        eq("C5 into the next group", 5, AppsTab.clampDrop(9, 2, 5));
        eq("C5 above the group's header", 2, AppsTab.clampDrop(0, 2, 5));
        eq("C5 onto the group's first row", 2, AppsTab.clampDrop(2, 2, 5));

        // C6: sectionCounts counts the rows that show under each header as the list stands (RF-002).
        int H = AppsTab.HEADER, S = AppsTab.SHOWN, O = AppsTab.OTHER;
        eq("C6 as the rows land", "[1, 2]", Arrays.toString(AppsTab.sectionCounts(new int[] { H, S, H, S, S })));
        eq("C6 a newly kept row dragged above the Off header", "[2, 1]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { H, S, S, H, S })));
        eq("C6 the last Off row dragged up leaves Off empty", "[2, 0]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { H, S, S, H })));
        eq("C6 a header with no row counts 0", "[0, 2]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { H, H, S, S })));
        eq("C6 a hidden row counts under no header", "[1, 1]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { H, S, O, H, O, S })));
        eq("C6 a row above every header counts under none", "[1]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { S, H, S })));
        eq("C6 no header", "[]", Arrays.toString(AppsTab.sectionCounts(new int[] { S, S })));

        // C7: moveTarget never steps over a header: a header is a group boundary (NWP-20261229-01, rewritten from the
        // RF-003 rule that stepped over it). The neighbour must be a kept row of the same group. g holds each child's
        // Group ordinal, -1 for a header.
        int K = AppsTab.KEPT_ROW;
        int GI = AppsTab.Group.INSTALLED.ordinal(), GA = AppsTab.Group.AUTO.ordinal(), GO = AppsTab.Group.OFF.ordinal();
        // Installed header, I1, Auto header, A1, A2, Off header, F1
        int[] kinds = { H, K, H, K, K, H, O };
        int[] g = { -1, GI, -1, GA, GA, -1, GO };
        eq("C7 A1 does not move up across the Auto header", -1, AppsTab.moveTarget(kinds, g, 3, -1));
        eq("C7 I1 does not move down across the Auto header", -1, AppsTab.moveTarget(kinds, g, 1, 1));
        eq("C7 A2 does not move down across the Off header", -1, AppsTab.moveTarget(kinds, g, 4, 1));
        eq("C7 A2 moves up to A1", 3, AppsTab.moveTarget(kinds, g, 4, -1));
        eq("C7 A1 moves down to A2", 4, AppsTab.moveTarget(kinds, g, 3, 1));
        eq("C7 I1 cannot move above its header", -1, AppsTab.moveTarget(kinds, g, 1, -1));
        eq("C7 two kept neighbours of different groups do not trade", -1,
                AppsTab.moveTarget(new int[] { K, K }, new int[] { GI, GA }, 0, 1));
        eq("C7 an Off row never moves", -1, AppsTab.moveTarget(kinds, g, 6, -1));
        eq("C7 inside Off: Off rows never trade", -1,
                AppsTab.moveTarget(new int[] { H, O, O }, new int[] { -1, GO, GO }, 1, 1));
        eq("C7 a header never moves", -1, AppsTab.moveTarget(kinds, g, 2, 1));
        eq("C7 a header is a boundary even between two rows of one group", -1,
                AppsTab.moveTarget(new int[] { H, K, H, K }, new int[] { -1, GA, -1, GA }, 3, -1));
        eq("C7 a step of 0 is no move", -1, AppsTab.moveTarget(kinds, g, 4, 0));
        eq("C7 a step of 2 is no move", -1, AppsTab.moveTarget(kinds, g, 1, 2));
        eq("C7 a row outside the list", -1, AppsTab.moveTarget(kinds, g, 7, -1));
        eq("C7 the last row at the end of the list", -1,
                AppsTab.moveTarget(new int[] { H, K }, new int[] { -1, GA }, 1, 1));

        // C8: groupOf, each word, null and a word AppsTab does not know (kept, never swept, never lost: Installed).
        eq("C8 groupOf(installed)", AppsTab.Group.INSTALLED, AppsTab.groupOf("installed"));
        eq("C8 groupOf(auto)", AppsTab.Group.AUTO, AppsTab.groupOf("auto"));
        eq("C8 groupOf(ondemand)", AppsTab.Group.ONDEMAND, AppsTab.groupOf("ondemand"));
        eq("C8 groupOf(null) is Off", AppsTab.Group.OFF, AppsTab.groupOf(null));
        eq("C8 groupOf an unknown word is Installed", AppsTab.Group.INSTALLED, AppsTab.groupOf("someday"));
        // RF-001: each group's stored mode word, which an order write checks each line against when it lands
        eq("C8 Installed's mode word", "installed", AppsTab.Group.INSTALLED.mode);
        eq("C8 Auto's mode word", "auto", AppsTab.Group.AUTO.mode);
        eq("C8 On-demand's mode word", "ondemand", AppsTab.Group.ONDEMAND.mode);
        eq("C8 Off has no mode word", null, AppsTab.Group.OFF.mode);
        for (AppsTab.Group gm : AppsTab.Group.values())
            eq("C8 groupOf(" + gm + ".mode) is " + gm, gm, AppsTab.groupOf(gm.mode));

        // C9: ordered() on a mixed keep list: Installed, On-demand and Auto lines interleaved, two Off rows out of label
        // order, a kept row the keep order does not name, an unknown word, and a row listed twice.
        List<String> keep = Arrays.asList("k.i2", "k.a2", "k.o2", "k.a1", "k.i1", "k.a3", "k.o1", "k.x", "k.gone");
        Map<String, String> km = new LinkedHashMap<>();
        km.put("k.i1", "installed");
        km.put("k.a1", "auto");
        km.put("k.o1", "ondemand");
        km.put("k.a2", "auto");
        km.put("k.i2", "installed");
        km.put("k.a3", "auto");
        km.put("k.o2", "ondemand");
        km.put("k.x", "someday");
        km.put("k.gone", "auto"); // a keep line with no row is not a row
        km.put("k.late", "auto"); // a kept row the keep order does not name
        List<String> rws = Arrays.asList("f.zed", "k.a3", "k.late", "k.o2", "k.i2", "k.a1", "f.alpha", "k.x", "k.o1",
                "k.a2", "k.i1", "k.a1");
        Map<String, String> lab = new HashMap<>();
        lab.put("f.zed", "Zed");
        lab.put("f.alpha", "alpha");
        List<String> got = AppsTab.ordered(rws, keep, km, lab);
        eq("C9 the four groups in order", "[k.i2, k.i1, k.x, k.a2, k.a1, k.a3, k.late, k.o2, k.o1, f.alpha, f.zed]", got);
        List<String> autoKeep = new ArrayList<>(), autoGot = new ArrayList<>();
        for (String p : keep) if ("auto".equals(km.get(p)) && rws.contains(p)) autoKeep.add(p);
        for (String p : got) if (AppsTab.groupOf(km.get(p)) == AppsTab.Group.AUTO && keep.contains(p)) autoGot.add(p);
        eq("C9 Auto is the keep order filtered to auto (the sweep's order)", autoKeep, autoGot);
        eq("C9 Off A to Z by label, not by package", "[f.alpha, f.zed]", got.subList(got.size() - 2, got.size()));
        eq("C9 no row added or lost", new TreeSet<>(rws), new TreeSet<>(got));
        eq("C9 each row once", new HashSet<>(rws).size(), got.size());
        eq("C9 an unknown word stays, with Installed", true, got.indexOf("k.x") >= 0 && got.indexOf("k.x") < got.indexOf("k.a2"));
        eq("C9 no keep order: kept rows in row order", "[k.i2, k.a3, k.a1]",
                AppsTab.ordered(Arrays.asList("k.a3", "k.i2", "k.a1"), null, km, lab));
        eq("C9 no rows", "[]", AppsTab.ordered(new ArrayList<String>(), keep, km, lab));

        // C10: an empty group gives no header -- addYourAppsSections puts a header only before a group's first row, and
        // a header with no row shown under it counts 0 (and is hidden). ordered() of a list with no On-demand row has
        // no On-demand row to put one before.
        List<String> noOd = AppsTab.ordered(Arrays.asList("k.i1", "k.a1", "f.zed"), keep, km, lab);
        List<AppsTab.Group> present = new ArrayList<>();
        for (String p : noOd) {
            AppsTab.Group gg = AppsTab.groupOf(km.get(p));
            if (present.isEmpty() || present.get(present.size() - 1) != gg) present.add(gg);
        }
        eq("C10 the groups present, each once, in order", "[INSTALLED, AUTO, OFF]", present);
        eq("C10 a header with nothing shown counts 0", "[1, 0, 1]",
                Arrays.toString(AppsTab.sectionCounts(new int[] { H, S, H, O, H, S })));

        // C11: groupSpan and the clamp keep a drop inside the dragged row's group. Other children (the dragged A2 left
        // out): Installed header, I1, Auto header, A1, A3, Off header, F1.
        int[] others = { -1, GI, -1, GA, GA, -1, GO };
        int[] span = AppsTab.groupSpan(others, GA);
        eq("C11 the Auto span", "[3, 4]", Arrays.toString(span));
        eq("C11 a drop on the Installed rows lands on Auto's first", 3, AppsTab.clampDrop(1, span[0], span[1] + 1));
        eq("C11 a drop among the Off rows lands after Auto's last", 5, AppsTab.clampDrop(7, span[0], span[1] + 1));
        eq("C11 a drop inside Auto stays", 4, AppsTab.clampDrop(4, span[0], span[1] + 1));
        eq("C11 the Installed span", "[1, 1]", Arrays.toString(AppsTab.groupSpan(others, GI)));
        eq("C11 no group (a header's mark) spans nothing", "[-1, -1]", Arrays.toString(AppsTab.groupSpan(others, -1)));
        eq("C11 a group with no other row", "[-1, -1]",
                Arrays.toString(AppsTab.groupSpan(others, AppsTab.Group.ONDEMAND.ordinal())));

        System.out.println(runs + " cases, " + fails + " failed");
        if (fails > 0) System.exit(1);
    }
}
