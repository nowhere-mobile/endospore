package com.nowhere.napps;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * NWP-20261209-06 (docs/product-decisions.md, 2026-11-17, "nApps gets the mixed look (M) ...", which reopens h51 #3):
 * an add's progress inside nApps, on the app page and in the list row, with the figures the add's notification shows.
 *
 * The chooser passes it through INowhereStore (NWP-20261209-05): getAddsInFlight() is the packages with an add in
 * flight, space-separated, or ""; getAddProgress(pkg) is "<got> <total>" in bytes, total 0 while unknown, or "" when
 * no add of pkg is in flight. nApps depends on the chooser for data only, so the notification's text rule
 * (com.nowhere.chooser.InstallProgress.text and its fmtB) is restated here; test-napps-look-java.sh runs both on the
 * same inputs and requires the same string.
 *
 * Pure (java.* only), so the cases compile it under plain javac.
 */
final class NappsProgress {
    private NappsProgress() {}

    /** The grey line under the page's progress card (M3). */
    static final String LEAVE = "You can leave nApps; the notification keeps the progress.";

    /** The progress card's title, and the bottom bar's line while an add runs (NWP-20260825-20's words). */
    static String adding(String app) {
        return "Adding " + app + " — downloading…";
    }

    /** The packages getAddsInFlight() names, in its order; empty for "" or null. */
    static List<String> inFlight(String reply) {
        if (reply == null) return Collections.emptyList();
        List<String> out = new ArrayList<>();
        for (String p : reply.trim().split(" ")) if (!p.isEmpty() && !out.contains(p)) out.add(p);
        return out;
    }

    /** {got, total} for exactly "<got> <total>", two non-negative decimal counts; null for "" (no add in flight) or a
     *  malformed reply. */
    static long[] parse(String reply) {
        if (reply == null) return null;
        String[] f = reply.trim().split(" ", -1);
        if (f.length != 2) return null;
        long got = count(f[0]), total = count(f[1]);
        if (got < 0 || total < 0) return null;
        return new long[] {got, total};
    }

    private static long count(String s) {
        if (s.isEmpty() || s.length() > 19) return -1;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c < '0' || c > '9') return -1;
        }
        try {
            return Long.parseLong(s);
        } catch (NumberFormatException e) {
            return -1;
        }
    }

    /** "<got> of <total>" as the notification shows it, or null when the total is unknown (0): the bar is then
     *  indeterminate and shows no figures. got never shows above total. Restates InstallProgress.text. */
    static String text(long got, long total) {
        if (total <= 0) return null;
        return fmtB(Math.min(got, total)) + " of " + fmtB(total);
    }

    /** The bar's fill, 0..1000, or -1 for an indeterminate bar (total unknown). Safe for any long: the ratio is taken
     *  in double. */
    static int permille(long got, long total) {
        if (total <= 0) return -1;
        long g = Math.min(Math.max(got, 0), total);
        return (int) Math.min(1000, Math.round(g * 1000.0 / total));
    }

    /** InstallProgress.fmtB, which is UnarchiveService.fmtB, restated. */
    static String fmtB(long b) {
        if (b < 0) b = 0;
        if (b < 1024 * 1024) return Math.max(1, b / 1024) + " KB";
        double mb = b / (1024.0 * 1024.0);
        if (Math.round(mb * 10) < 100) return String.format(java.util.Locale.US, "%.1f MB", mb);
        if (Math.round(mb) < 1024) return Math.round(mb) + " MB";
        return String.format(java.util.Locale.US, "%.1f GB", mb / 1024.0);
    }
}
