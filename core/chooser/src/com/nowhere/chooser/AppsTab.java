package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;

/**
 * NWP-20261213-03: the Apps tab's list and its fixed header, as pure rules (docs/product-decisions.md, 2026-11-20,
 * "DECIDED: the Profile app is redesigned with four tabs (Session, Apps, Data, Settings) and its launcher icon becomes
 * P3, the Doorway", its Apps bullet).
 *
 * THE HEADER stays put: the title with the app count, the search, and one filter chip per keep mode with its count
 * (All, Installed, Auto, On-demand, Off). Chester, 2026-11-20, on about 100 apps: "still draggable right (to order in
 * which way auto sweep picks)". A search or a filter pauses the drag: a move among the rows one filter shows has no
 * single meaning in the whole install order, as for a search (AppFilter).
 *
 * THE GROUPS (NWP-20261229-01; docs/product-decisions.md, 2026-12-10, "DECIDED: Your apps lists its apps in four groups
 * by keep mode -- Installed, Auto (in the Auto sweep's order), On-demand, Off"). The list shows four groups in that
 * order, each under its chip's word and only when it has apps (ordered). Auto keeps the KEEP ORDER, which is the order
 * the Auto sweep installs in; Installed and On-demand keep their relative KEEP ORDER; Off is A to Z. A drag or a Move
 * stays inside its group (Chester, 2026-12-10: "Yes, within group"): a header is a group boundary (moveTarget,
 * groupSpan, clampDrop), and the write changes only that group's slots of the KEEP ORDER (KeepOrder.reorderWithin).
 *
 * THE FILTER is per visit, All first. It is never stored and never logged: like the search, it says which apps the
 * profile has. A mode word is readAppModes' (ProfileActivity.MODE_INSTALLED, MODE_ONDEMAND, MODE_AUTO); null is Off.
 * A word this class does not know shows under All only, so a row is never lost from the whole list.
 *
 * Pure Java, no Android types, so core/chooser/tests/apps-tab runs every rule under a plain JDK
 * (core/vendor-common/bin/test-apps-tab-java.sh). The views stay in ProfileActivity.
 */
final class AppsTab {
    private AppsTab() {}

    /** The tab's title. */
    static final String TITLE = "Apps";

    /** One chip per keep mode, in the order the chips show; word is the chip's text. */
    enum Filter {
        ALL("All"),
        INSTALLED("Installed"),
        AUTO("Auto"),
        ONDEMAND("On-demand"),
        OFF("Off");

        final String word;

        Filter(String word) {
            this.word = word;
        }
    }

    /** NWP-20261229-01: the list's groups, in the order they show; word is the header's word, its chip's word. mode is
     *  the stored mode word of the group's rows (null for Off), what an order write checks each line against when it
     *  lands (KeepOrder.reorderWithin), so a row whose mode changed since the drag is never moved as this group's. */
    enum Group {
        INSTALLED(Filter.INSTALLED, "installed"),
        AUTO(Filter.AUTO, "auto"),
        ONDEMAND(Filter.ONDEMAND, "ondemand"),
        OFF(Filter.OFF, null);

        final String word;
        final String mode;

        Group(Filter f, String mode) {
            this.word = f.word;
            this.mode = mode;
        }
    }

    /** The group of a row with this stored mode: null is Off; a word this class does not know is Installed, so the row
     *  stays kept, is never swept and is never lost from the list. */
    static Group groupOf(String mode) {
        if (mode == null) return Group.OFF;
        switch (mode) {
            case "auto": return Group.AUTO;
            case "ondemand": return Group.ONDEMAND;
            default: return Group.INSTALLED;
        }
    }

    /** Your apps' rows in the order the list shows them, each row once: Installed, Auto and On-demand in the KEEP ORDER
     *  (keepOrder, nowhere-appkeep's line order; a kept row it does not name follows the ones it names, in row order),
     *  then Off A to Z by AppFilter.otherRowsAtoZ's rule. So the Auto rows are keepOrder's Auto apps in keepOrder's
     *  order, the order the Auto sweep installs them in. A row missing from modes is Off. No row is added. */
    static List<String> ordered(List<String> rows, List<String> keepOrder, Map<String, String> modes,
            Map<String, String> labels) {
        LinkedHashSet<String> inRows = new LinkedHashSet<>(rows);
        Group[] all = Group.values();
        List<List<String>> by = new ArrayList<>(all.length);
        for (int g = 0; g < all.length; g++) by.add(new ArrayList<>());
        LinkedHashSet<String> placed = new LinkedHashSet<>();
        if (keepOrder != null) {
            for (String p : keepOrder) {
                if (!inRows.contains(p)) continue;
                Group g = groupOf(modes == null ? null : modes.get(p));
                if (g != Group.OFF && placed.add(p)) by.get(g.ordinal()).add(p);
            }
        }
        for (String p : inRows) {
            Group g = groupOf(modes == null ? null : modes.get(p));
            if (placed.add(p)) by.get(g.ordinal()).add(p);
        }
        List<String> out = new ArrayList<>(inRows.size());
        for (Group g : all) {
            if (g == Group.OFF) out.addAll(AppFilter.otherRowsAtoZ(by.get(g.ordinal()), Collections.<String>emptySet(), labels));
            else out.addAll(by.get(g.ordinal()));
        }
        return out;
    }

    /** Whether a row with this stored mode shows under the filter. ALL shows every row, an unknown word included; OFF
     *  shows only a row with no mode; every other filter shows only its own word. */
    static boolean passes(Filter f, String mode) {
        switch (f) {
            case INSTALLED: return "installed".equals(mode);
            case AUTO: return "auto".equals(mode);
            case ONDEMAND: return "ondemand".equals(mode);
            case OFF: return mode == null;
            default: return true;
        }
    }

    /** Each chip's count, by Filter ordinal: ALL is every row, each other filter the rows it shows. A row missing from
     *  modes is Off; a mode word no filter knows counts under ALL only. */
    static int[] counts(List<String> rows, Map<String, String> modes) {
        Filter[] all = Filter.values();
        int[] n = new int[all.length];
        n[Filter.ALL.ordinal()] = rows.size();
        for (String p : rows) {
            String m = modes == null ? null : modes.get(p);
            for (Filter f : all) {
                if (f == Filter.ALL) continue;
                if (passes(f, m)) n[f.ordinal()]++;
            }
        }
        return n;
    }

    /** A chip's text: its word and its count, "All 100". */
    static String chip(Filter f, int n) {
        return f.word + " " + n;
    }

    /** A section header's text: its word and the rows shown under it, "Auto · 12". */
    static String header(String word, int n) {
        return word + " \u00b7 " + n;
    }

    /** Whether a row's drag handle shows: AppFilter's rule (kept, no search), and no filter but All. */
    static boolean reorderable(boolean kept, boolean searching, Filter f) {
        return AppFilter.reorderable(kept, searching) && f == Filter.ALL;
    }

    /** What each child of the list is, for sectionCounts: a section header, a row that shows, or anything else (a row
     *  the search or the filter hides, a view that is not a row). */
    static final int HEADER = 0, SHOWN = 1, OTHER = 2;

    /** Each section header's count, in list order: the rows that show after it, up to the next header. Rows before the
     *  first header count under none. Counted from the list as it stands, so a search or a filter that hides every row
     *  of a group leaves its header at 0. */
    static int[] sectionCounts(int[] kinds) {
        int headers = 0;
        for (int k : kinds) if (k == HEADER) headers++;
        int[] n = new int[headers];
        int h = -1;
        for (int k : kinds) {
            if (k == HEADER) h++;
            else if (k == SHOWN && h >= 0) n[h]++;
        }
        return n;
    }

    /** What a child of the list is, for moveTarget: a kept row (HEADER and OTHER are sectionCounts' kinds). */
    static final int KEPT_ROW = 3;

    /** The index of the kept row that a Move up (d = -1) or Move down (d = 1) of the kept row at from trades places
     *  with, or -1 for none. groups holds each child's group (a Group ordinal; a negative number for a child that is
     *  not a row). NWP-20261229-01: a header is a group boundary and is never stepped over: the neighbour must be a kept row
     *  of the same group, so an Off row, a header or the list's end refuses the move. */
    static int moveTarget(int[] kinds, int[] groups, int from, int d) {
        if (from < 0 || from >= kinds.length || kinds[from] != KEPT_ROW || (d != -1 && d != 1)) return -1;
        int i = from + d;
        return i >= 0 && i < kinds.length && kinds[i] == KEPT_ROW && groups[i] == groups[from] ? i : -1;
    }

    /** NWP-20261229-01: the first and the last index of group among the list's other children (groupOfOthers: each
     *  child's Group ordinal, a header or a view that is not a row a negative number), or {-1, -1} when it has none.
     *  A negative group is no group: {-1, -1}, so a row with no group never spans the headers. */
    static int[] groupSpan(int[] groupOfOthers, int group) {
        int first = -1, last = -1;
        if (group < 0) return new int[] { first, last };
        for (int i = 0; i < groupOfOthers.length; i++) {
            if (groupOfOthers[i] != group) continue;
            if (first < 0) first = i;
            last = i;
        }
        return new int[] { first, last };
    }

    /** Where a dragged row may land, as an insertion index among the list's other children: never above lo and never
     *  below hi, both inclusive. NWP-20261229-01: the drag passes its group's span (groupSpan) as lo = first and
     *  hi = last + 1, so the row lands before the group's first row at the earliest and after its last at the latest. */
    static int clampDrop(int to, int lo, int hi) {
        return Math.max(lo, Math.min(to, hi));
    }
}
