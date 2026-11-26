package com.nowhere.chooser;

import java.util.List;
import java.util.Map;

/**
 * NWP-20261213-03: the Apps tab's list and its fixed header, as pure rules (docs/product-decisions.md, 2026-11-20,
 * "DECIDED: the Profile app is redesigned with four tabs (Session, Apps, Data, Settings) and its launcher icon becomes
 * P3, the Doorway", its Apps bullet).
 *
 * THE HEADER stays put: the title with the app count, the search, and one filter chip per keep mode with its count
 * (All, Installed, Auto, On-demand, Off). Chester, 2026-11-20, on about 100 apps: "still draggable right (to order in
 * which way auto sweep picks)". So the list keeps the KEEP ORDER and is never alphabetical: the kept apps under "Kept"
 * with their drag handles, the Off apps after them under "Off". A search or a filter pauses the drag: a move among the
 * rows one filter shows has no single meaning in the whole install order, as for a search (AppFilter).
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

    /** The tab's title, and the two section headers' words. */
    static final String TITLE = "Apps";
    static final String KEPT = "Kept";
    static final String OFF_HEADER = "Off";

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

    /** A section header's text: its word and the rows shown under it, "Kept · 93". */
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
     *  first header count under none. Counted from the list as it stands, so a row dragged across a header counts
     *  under the header it now sits below. */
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
     *  with, or -1 for none. A section header between the two is stepped over: a row switched to Auto this visit stays
     *  below the Off header, and it can still Move up to the kept row above, which can still Move down (RF-003). The
     *  step stops at the first child that is not a header, so an Off row or the end of the list refuses the move. */
    static int moveTarget(int[] kinds, int from, int d) {
        if (from < 0 || from >= kinds.length || kinds[from] != KEPT_ROW || (d != -1 && d != 1)) return -1;
        int i = from + d;
        while (i >= 0 && i < kinds.length && kinds[i] == HEADER) i += d;
        return i >= 0 && i < kinds.length && kinds[i] == KEPT_ROW ? i : -1;
    }

    /** Where a dragged row may land, as an index among the list's other children: never above firstRow (a Kept header
     *  leads the list) and never below the kept block (lastKept + 1). */
    static int clampDrop(int to, int firstRow, int lastKept) {
        return Math.max(firstRow, Math.min(to, lastKept + 1));
    }
}
