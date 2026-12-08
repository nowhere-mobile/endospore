package com.nowhere.napps;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

import com.nowhere.chooser.ChooserSide;

/**
 * NWP-20261209-06: the cases for direction M's pure helpers (docs/product-decisions.md, 2026-11-17, "nApps gets the
 * mixed look (M) ..."), compiled as-is by core/vendor-common/bin/test-napps-look-java.sh with NappsBadges, NappsMeter
 * and NappsProgress, and with ChooserSide: a class the suite writes in com.nowhere.chooser around the chooser's own
 * InstallProgress and a verbatim lift of ProfileActivity.formatHeadroom, so the figures and the storage line here are
 * the chooser's, not a copy. Every failure prints one "--- FAIL <case>: <detail>" line; the exit code is 1 when any
 * case failed.
 */
final class NappsHelperCases {
    private static int failed;

    private static void check(String name, boolean ok, String detail) {
        if (!ok) {
            System.out.println("--- FAIL " + name + ": " + detail);
            failed++;
        }
    }

    private static void same(String name, Object got, Object want) {
        boolean ok = want == null ? got == null : want.equals(got);
        check(name, ok, "got " + q(got) + ", want " + q(want));
    }

    private static String q(Object o) {
        return o == null ? "null" : "\"" + o + "\"";
    }

    /** The notice string renderCatalog built before M, restated: the badges must carry exactly its parts. */
    private static String oldNotice(boolean notCurated, String[] af, String incompat) {
        StringBuilder notice = new StringBuilder();
        if (notCurated) notice.append("Not curated by nowhere");
        if (af != null && af.length > 0) {
            if (notice.length() > 0) notice.append(" · ");
            notice.append("⚠ ");
            for (int k = 0; k < af.length && k < 4; k++) {
                if (k > 0) notice.append(", ");
                notice.append(af[k]);
            }
        }
        if (incompat != null) {
            if (notice.length() > 0) notice.append(" · ");
            notice.append(incompat);
        }
        return notice.toString();
    }

    private static String texts(List<NappsBadges.Badge> bs) {
        List<String> t = new ArrayList<>();
        for (NappsBadges.Badge b : bs) t.add(b.text);
        return String.join(" | ", t);
    }

    private static void badges() {
        // B1 every notice the old string could hold is its own badge, with the same words, in the same order, warn.
        String[][] afs = {null, {}, {"Ads"}, {"Ads", "Tracking"}, {"Ads", "Tracking", "NonFreeNet", "NonFreeDep", "UpstreamNonFree"}};
        String[] incs = {null, "Needs a newer Android", "Not built for this phone"};
        for (boolean nc : new boolean[] {false, true}) {
            for (String[] af : afs) {
                for (String inc : incs) {
                    String id = "B1 notices(" + nc + ", " + (af == null ? "null" : String.join(",", af)) + ", " + inc + ")";
                    List<NappsBadges.Badge> bs = NappsBadges.notices(nc, af, inc);
                    String old = oldNotice(nc, af, inc);
                    int parts = old.isEmpty() ? 0 : old.split(" · ", -1).length;
                    check(id + " count", bs.size() == parts, bs.size() + " badges [" + texts(bs) + "], want " + parts
                            + " (one per notice of \"" + old + "\")");
                    List<String> t = new ArrayList<>();
                    for (NappsBadges.Badge b : bs) {
                        t.add(b.text);
                        check(id + " kind", b.kind == NappsBadges.Kind.WARN, b + " is not WARN");
                        check(id + " one notice", !b.text.contains(" · "), "badge \"" + b.text + "\" holds two notices");
                    }
                    same(id + " words", String.join(" · ", t), old);
                }
            }
        }
        // B2 the row's fixed order: the size, the source, the grey line (one badge, its middle dot kept), the notices.
        List<NappsBadges.Badge> row = NappsBadges.row(47990842L, "fdroid", NappsAction.GREY,
                NappsBadges.notices(true, new String[] {"Ads"}, "Not built for this phone"));
        same("B2 row order", texts(row),
                "~46 MB | F-Droid | In your apps · not on this phone yet | Not curated by nowhere | ⚠ Ads | Not built for this phone");
        check("B2 grey is accent", row.size() > 2 && row.get(2).kind == NappsBadges.Kind.ACCENT, "the grey line is not ACCENT");
        check("B2 size is meta", row.get(0).kind == NappsBadges.Kind.META, "the size is not META");
        same("B3 no size, no source, no grey", texts(NappsBadges.row(0, "", null, null)), "");
        same("B4 size", NappsBadges.size(47990842L), "~46 MB");
        same("B4 no size", NappsBadges.size(0), null);
        same("B5 source fdroid", NappsBadges.sourceLabel("fdroid"), "F-Droid");
        same("B5 source play", NappsBadges.sourceLabel("play"), "Google Play");
        same("B5 source nowhere", NappsBadges.sourceLabel("nowhere"), "nowhere");
        same("B5 source bitwarden", NappsBadges.sourceLabel("bitwarden"), "Bitwarden repo");
        same("B5 row bitwarden", texts(NappsBadges.row(47990842L, "bitwarden", null, null)), "~46 MB | Bitwarden repo");
        List<NappsBadges.Badge> bw = NappsBadges.row(0, "bitwarden", null, null);
        check("B5 row bitwarden is meta", bw.size() == 1 && bw.get(0).kind == NappsBadges.Kind.META,
                "the Bitwarden repo badge is not one META badge");
        same("B5 subline bitwarden", NappsBadges.pageSubline("Security", "bitwarden"), "Security · Bitwarden repo");
        same("B5 source other", NappsBadges.sourceLabel("izzy"), "izzy");
        same("B5 source none", NappsBadges.sourceLabel(" "), null);
        same("B6 subline", NappsBadges.pageSubline("Cast", "fdroid"), "Cast · F-Droid");
        same("B6 subline no category", NappsBadges.pageSubline("", "fdroid"), "F-Droid");
        same("B6 subline no source", NappsBadges.pageSubline("Cast", ""), "Cast");
        same("B7 curated words", NappsBadges.CURATED, "Curated by nowhere");
        check("B8 notCurated by the pkg marker", NappsBadges.notCurated("a.b", "a.b"), "iconRef == pkg is curated");
        check("B8 curated by its icon", !NappsBadges.notCurated("a.b", "https://x/icon.png"), "an https icon is not curated");
        check("B8 no icon", !NappsBadges.notCurated("a.b", ""), "an empty iconRef is not curated");
    }

    private static String facts(List<String[]> fs) {
        List<String> t = new ArrayList<>();
        for (String[] f : fs) t.add(f[0] + "/" + f[1]);
        return String.join(" | ", t);
    }

    private static void facts() {
        String cert = "80535be61eedb9a03b0476a6f493d496c3498770404339ea7a8000f5e61d0000";
        // F1 the three facts, value over caption; "Pinned" over "signature" only when the entry pins a cert.
        same("F1 all three", facts(NappsBadges.facts(47990842L, "3.7.1", cert)),
                "~46 MB/download | 3.7.1/version | Pinned/signature");
        same("F2 no cert, no Pinned", facts(NappsBadges.facts(47990842L, "3.7.1", "")), "~46 MB/download | 3.7.1/version");
        same("F2 null cert, no Pinned", facts(NappsBadges.facts(47990842L, "3.7.1", null)), "~46 MB/download | 3.7.1/version");
        same("F2 blank cert, no Pinned", facts(NappsBadges.facts(47990842L, "3.7.1", "  ")), "~46 MB/download | 3.7.1/version");
        same("F3 a missing fact is left out", facts(NappsBadges.facts(0, "", cert)), "Pinned/signature");
    }

    private static final long GIB = 1L << 30;

    private static void meter() {
        long cov = 10 * GIB;
        // M1 the amber edge is the chooser's: strictly more than 80% of the covered bytes. The line is
        // ProfileActivity.formatHeadroom's own (ChooserSide.headroom), as StoreService hands it to nApps.
        long[][] cases = {
            {cov * 79 / 100, 0}, {cov * 4 / 5, 0}, {cov * 4 / 5 + 1, 1}, {cov * 9 / 10, 1}, {cov, 1}, {cov + 1, 1},
            {0, 0},
        };
        for (long[] c : cases) {
            String line = ChooserSide.headroom("OK used=" + c[0] + " free=0 entitled=1 covered=" + cov + " credit=0");
            NappsMeter m = NappsMeter.of(line);
            check("M1 amber at used=" + c[0] + " (" + (c[0] * 1000 / cov) + "‰) [" + line + "]", m.amber == (c[1] == 1),
                    "amber " + m.amber + ", want " + (c[1] == 1));
            check("M2 bar at used=" + c[0] + " [" + line + "]", m.permille >= 0, "no bar for a line with sizes");
        }
        same("M3 79% fill", NappsMeter.of(ChooserSide.headroom("OK used=" + cov * 79 / 100 + " covered=" + cov)).permille, 790);
        same("M3 80% fill", NappsMeter.of(ChooserSide.headroom("OK used=" + cov * 4 / 5 + " covered=" + cov)).permille, 800);
        same("M3 over full fills to the end", NappsMeter.of(ChooserSide.headroom("OK used=" + (cov * 2) + " covered=" + cov)).permille, 1000);
        same("M4 MB of GB", NappsMeter.of("Storage: 512 MB of 1.0 GB used").permille, 500);
        NappsMeter none = NappsMeter.of("");
        check("M5 empty line", none.permille == -1 && !none.amber, "permille " + none.permille + ", amber " + none.amber);
        NappsMeter zero = NappsMeter.of("Storage: 1 B of 0 B used");
        check("M5 invalid capacity", zero.permille == -1, "permille " + zero.permille + " for a zero capacity");
        NappsMeter odd = NappsMeter.of("Something else · nearly full");
        check("M5 no sizes keeps the warning", odd.permille == -1 && odd.amber, "permille " + odd.permille + ", amber " + odd.amber);
        same("M6 the chooser's suffix", NappsMeter.NEARLY_FULL, " · nearly full");
    }

    private static void progress() {
        // P1 the figures equal the notification's (InstallProgress.text) for the same inputs, in any default locale.
        long mib = 1L << 20;
        long[] vals = {0, 1, 1023, 1024, mib - 1, mib, (long) (9.94 * mib), (long) (9.96 * mib), 10 * mib, 12 * mib,
            46 * mib, 47990842L, (long) (1023.4 * mib), (long) (1023.6 * mib), GIB, 5 * GIB + 7, Long.MAX_VALUE, -5};
        for (Locale loc : new Locale[] {Locale.US, Locale.GERMANY}) {
            Locale.setDefault(loc);
            for (long got : vals) {
                for (long total : vals) {
                    same("P1 text(" + got + ", " + total + ") " + loc, NappsProgress.text(got, total),
                            ChooserSide.text(got, total));
                }
            }
        }
        Locale.setDefault(Locale.US);
        same("P2 M3's example", NappsProgress.text(12 * mib, 46 * mib), "12 MB of 46 MB");
        same("P3 total unknown: no figures", NappsProgress.text(5 * mib, 0), null);
        same("P3 total unknown: indeterminate", NappsProgress.permille(5 * mib, 0), -1);
        same("P4 half", NappsProgress.permille(50, 100), 500);
        same("P4 clamped above", NappsProgress.permille(200, 100), 1000);
        same("P4 clamped below", NappsProgress.permille(-5, 100), 0);
        same("P4 no overflow", NappsProgress.permille(Long.MAX_VALUE / 2, Long.MAX_VALUE), 500);
        same("P4 full at max", NappsProgress.permille(Long.MAX_VALUE, Long.MAX_VALUE), 1000);
        long[] p = NappsProgress.parse("12 46");
        check("P5 parse", p != null && p[0] == 12 && p[1] == 46, "parse(\"12 46\") is wrong");
        for (String bad : new String[] {"", " ", "12", "12 46 7", "-1 5", "a 5", "1  5", null}) {
            check("P5 parse(" + q(bad) + ")", NappsProgress.parse(bad) == null, "not null");
        }
        same("P6 inFlight", String.join(",", NappsProgress.inFlight("a.b c.d  a.b")), "a.b,c.d");
        same("P6 inFlight none", NappsProgress.inFlight("").size(), 0);
        same("P6 inFlight null", NappsProgress.inFlight(null).size(), 0);
        same("P7 the card's title", NappsProgress.adding("VLC"), "Adding VLC — downloading…");
        same("P7 the grey line", NappsProgress.LEAVE, "You can leave nApps; the notification keeps the progress.");
    }

    public static void main(String[] args) {
        badges();
        facts();
        meter();
        progress();
        if (failed > 0) {
            System.out.println("  " + failed + " helper case(s) failed");
            System.exit(1);
        }
        System.out.println("  helper cases ok");
    }
}
