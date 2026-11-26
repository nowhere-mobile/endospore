package com.nowhere.chooser;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.File;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.TreeSet;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** NWP-20261130-11: the gate's Help combo screen, run by test-gate-help-combo-java.sh. The screen is built against the
 *  stubs beside this file, which record text, descriptions, clicks, visibility, rotation and colours. Every failure
 *  prints "FAIL T<n>: ...". NWP-20261208-26: each topic opens in place as step cards (T3, T18, T19). */
public final class GateHelpComboCases {
    private static int fails = 0;
    private static final Context C = new Context();

    private static void check(String id, boolean ok, String what) {
        if (!ok) {
            fails++;
            System.out.println("  FAIL " + id + ": " + what);
        }
    }

    private interface Case { void run() throws Exception; }

    private static void run(String id, Case c) {
        try {
            c.run();
        } catch (Exception | Error e) {
            check(id, false, "threw " + e);
        }
    }

    /** B4 (decision 2026-10-31, Part B). T11 compares this copy with HelpPagesCases.B4_WORDS. */
    private static final String[] B4 = {
        "protect", "secure", "safe", "encrypt", "private", "privacy", "anonymous", "untrace", "track",
        "can't see", "can’t see", "never see", "nobody", "no one",
    };

    private static final String LOG_OFF_STEP = "Profile › Log off: sign out. A saved profile saves to your store first.";

    private static final class RecNav implements GateHelpScreen.Nav {
        final List<String> events = new ArrayList<>();
        View shown;
        @Override public void show(View v) { shown = v; events.add("show"); }
        @Override public void close() { events.add("close"); }
    }

    private static List<View> walk(View root) {
        List<View> out = new ArrayList<>();
        walk(root, out);
        return out;
    }

    private static void walk(View v, List<View> out) {
        out.add(v);
        if (v instanceof ViewGroup) {
            ViewGroup g = (ViewGroup) v;
            for (int i = 0; i < g.getChildCount(); i++) walk(g.getChildAt(i), out);
        }
    }

    private static int indexOfText(List<View> t, String text) {
        for (int i = 0; i < t.size(); i++) {
            if (t.get(i) instanceof TextView && text.contentEquals(((TextView) t.get(i)).getText())) return i;
        }
        return -1;
    }

    private static boolean holdsText(View root, String text) {
        return root != null && indexOfText(walk(root), text) >= 0;
    }

    private static View byText(View root, String text) {
        List<View> t = walk(root);
        int i = indexOfText(t, text);
        return i < 0 ? null : t.get(i);
    }

    private static View byDescription(View root, String d) {
        for (View v : walk(root)) {
            CharSequence cd = v.getContentDescription();
            if (cd != null && d.contentEquals(cd)) return v;
        }
        return null;
    }

    private static GateHelpArtView art(List<View> t) {
        for (View v : t) if (v instanceof GateHelpArtView) return (GateHelpArtView) v;
        return null;
    }

    private static List<GateHelpTileGrid> grids(List<View> t) {
        List<GateHelpTileGrid> out = new ArrayList<>();
        for (View v : t) if (v instanceof GateHelpTileGrid) out.add((GateHelpTileGrid) v);
        return out;
    }

    // --- the in-place topics (NWP-20261208-26). Topic k is tile k for k < 6, the Forgot card for k == 6.

    private static final int TOPICS = GateHelpHome.TILES.length + 1;

    private static GateHelpTileGrid grid(View home) {
        return grids(walk(home)).get(0);
    }

    /** Row r of the grid: the rows are its children 0 and 2, each followed by its body. */
    private static ViewGroup row(GateHelpTileGrid g, int r) {
        return (ViewGroup) g.getChildAt(2 * r);
    }

    private static View tile(View home, int i) {
        return row(grid(home), i / 3).getChildAt(i % 3);
    }

    /** The view right after v among its parent's children, or null. */
    private static View after(View root, View v) {
        for (View p : walk(root)) {
            if (!(p instanceof ViewGroup)) continue;
            ViewGroup g = (ViewGroup) p;
            for (int k = 0; k + 1 < g.getChildCount(); k++) if (g.getChildAt(k) == v) return g.getChildAt(k + 1);
        }
        return null;
    }

    private static View control(View home, int k) {
        return k < GateHelpHome.TILES.length ? tile(home, k) : byDescription(home, GateHelpHome.forgotDescription());
    }

    /** The body topic k opens into: directly after its tile's row, or directly after the Forgot card. */
    private static ViewGroup body(View home, int k) {
        return (ViewGroup) (k < GateHelpHome.TILES.length ? grid(home).getChildAt(2 * (k / 3) + 1)
                : after(home, control(home, k)));
    }

    private static String[] steps(int k) {
        return k < GateHelpHome.TILES.length ? GateHelpHome.tileSteps(k) : GateHelpHome.forgotSteps();
    }

    /** The text of the shown card of the topic in b, or null when b holds no topic. */
    private static String cardText(ViewGroup b) {
        if (b == null || b.getChildCount() != 1 || !(b.getChildAt(0) instanceof ViewGroup)) return null;
        ViewGroup topic = (ViewGroup) b.getChildAt(0);
        View t = topic.getChildCount() == 0 ? null : topic.getChildAt(0);
        return t instanceof TextView ? ((TextView) t).getText().toString() : null;
    }

    private static boolean open(ViewGroup b) {
        return b != null && b.getVisibility() == View.VISIBLE && b.getChildCount() == 1;
    }

    private static boolean shut(ViewGroup b) {
        return b != null && b.getVisibility() == View.GONE && b.getChildCount() == 0;
    }

    /** The chevrons in tree order: tiles 0-5, then the Forgot card. */
    private static List<TextView> chevrons(View home) {
        List<TextView> out = new ArrayList<>();
        for (View v : walk(home)) {
            if (v instanceof TextView && GateHelpHome.CHEVRON.contentEquals(((TextView) v).getText())) out.add((TextView) v);
        }
        return out;
    }

    /** The TextView in root whose text is s and that is shown, or null. */
    private static View shownText(View root, String s) {
        for (View v : walk(root)) {
            if (v instanceof TextView && v.getVisibility() == View.VISIBLE && s.contentEquals(((TextView) v).getText())) {
                return v;
            }
        }
        return null;
    }

    private static Canvas drawn(GateHelpArtView a) {
        Canvas cv = new Canvas();
        a.layout(0, 0, 600, 300);
        a.draw(cv);
        return cv;
    }

    private static List<View> trees(GatePalette p) {
        List<View> roots = new ArrayList<>();
        roots.add(GateHelpScreen.home(C, p, new RecNav()));
        for (int i = 0; i < GateHelpHome.INTRO.length; i++) roots.add(GateHelpScreen.intro(C, p, i, new RecNav()));
        // Each topic open, and tile 0's related page open through its Also-see link.
        for (int k = 0; k < TOPICS; k++) {
            View home = GateHelpScreen.home(C, p, new RecNav());
            control(home, k).performClick();
            roots.add(home);
        }
        View also = GateHelpScreen.home(C, p, new RecNav());
        tile(also, 0).performClick();
        View link = byText(also, GateHelpHome.alsoLine(0));
        if (link != null) link.performClick();
        roots.add(also);
        return roots;
    }

    // --- T1, T2, T3: the home screen's structure and its controls

    private static void structure() {
        run("T1", () -> {
            View home = GateHelpScreen.home(C, GatePalette.DARK, new RecNav());
            List<View> t = walk(home);
            int a = art(t) == null ? -1 : t.indexOf(art(t));
            int title = indexOfText(t, GateHelpHome.HERO_TITLE), body = indexOfText(t, GateHelpHome.HERO_BODY);
            int watch = indexOfText(t, GateHelpHome.WATCH);
            int grid = grids(t).isEmpty() ? -1 : t.indexOf(grids(t).get(0));
            check("T1", a >= 0 && a < title && title < body && body < watch && watch < grid,
                    "hero art " + a + ", title " + title + ", body " + body + ", watch " + watch + ", grid " + grid
                            + ": want that order, all present");
            check("T1", art(t) != null && art(t).kind == GateHelpHome.ART_HERO, "the first art is not the hero");
            check("T1", "How nowhere works".equals(GateHelpHome.HERO_TITLE), "hero title " + GateHelpHome.HERO_TITLE);
            check("T1", "Watch the 3 steps".equals(GateHelpHome.WATCH), "watch label " + GateHelpHome.WATCH);
            check("T1", watch >= 0 && t.get(watch) instanceof Button, "Watch the 3 steps is not a button");
        });
        run("T2", () -> {
            List<GateHelpTileGrid> g = grids(walk(GateHelpScreen.home(C, GatePalette.DARK, new RecNav())));
            check("T2", g.size() == 1, g.size() + " grids, want 1");
            GateHelpTileGrid grid = g.get(0);
            check("T2", grid.getChildCount() == 4, grid.getChildCount() + " children, want 2 rows and their 2 bodies");
            List<String> labels = new ArrayList<>();
            for (int r = 0; r < 2; r++) {
                ViewGroup row = row(grid, r);
                check("T2", row.getChildCount() == 3, "row " + r + " has " + row.getChildCount() + " tiles, want 3");
                check("T2", shut((ViewGroup) grid.getChildAt(2 * r + 1)), "the body under row " + r + " is not empty and GONE");
                for (int c = 0; c < row.getChildCount(); c++) {
                    for (View v : walk(row.getChildAt(c))) {
                        if (v instanceof TextView && !GateHelpHome.CHEVRON.contentEquals(((TextView) v).getText())) {
                            labels.add(((TextView) v).getText().toString());
                        }
                    }
                }
            }
            check("T2", labels.equals(Arrays.asList("Signing in", "Your apps", "Saving", "Lock or log off",
                    "Calls and SIMs", "Owner")), "tile labels " + labels);
            check("T2", labels.equals(Arrays.asList(GateHelpHome.TILES)), "tile labels are not GateHelpHome.TILES");
        });
        run("T3", () -> {
            RecNav nav = new RecNav();
            View home = GateHelpScreen.home(C, GatePalette.DARK, nav);
            // Each topic, alone: a tap opens it in place, directly after its row or card, and a second tap closes it.
            for (int k = 0; k < TOPICS; k++) {
                String name = k < GateHelpHome.TILES.length ? "tile " + k : "the Forgot card";
                View ctl = control(home, k);
                check("T3", ctl != null && ctl.performClick(), name + " has no click");
                check("T3", nav.events.isEmpty(), name + " records Nav events " + nav.events + ", want none (in place)");
                ViewGroup b = body(home, k);
                check("T3", open(b), name + " shows no VISIBLE body holding one topic after its row");
                check("T3", steps(k)[0].equals(cardText(b)), name + "'s first card is \"" + cardText(b) + "\", want \""
                        + steps(k)[0] + "\"");
                String whole = k < GateHelpHome.TILES.length ? GateHelpHome.tileBody(k) : GateHelpHome.forgotBody();
                check("T3", whole.split("\n\n")[0].equals(cardText(b)), name + "'s first card is not its page's first step");
                for (int j = 0; j < TOPICS; j++) {
                    if (body(home, j) != b) check("T3", shut(body(home, j)), name + " leaves topic " + j + "'s body open");
                }
                ctl.performClick();
                check("T3", shut(b), name + "'s second tap leaves its body open or not empty");
                check("T3", nav.events.isEmpty(), name + " records Nav events " + nav.events);
            }
            // One open at a time: tile j after topic i leaves only j open, in the same row, another row and the card.
            int[][] pairs = { { 0, 1 }, { 1, 4 }, { 5, 3 }, { 2, 6 }, { 6, 0 }, { 6, 5 } };
            for (int[] pr : pairs) {
                View h = GateHelpScreen.home(C, GatePalette.DARK, new RecNav());
                control(h, pr[0]).performClick();
                control(h, pr[1]).performClick();
                ViewGroup bj = body(h, pr[1]);
                check("T3", open(bj) && steps(pr[1])[0].equals(cardText(bj)),
                        "topic " + pr[1] + " after topic " + pr[0] + " shows \"" + cardText(bj) + "\"");
                for (int j = 0; j < TOPICS; j++) {
                    if (body(h, j) != bj) {
                        check("T3", shut(body(h, j)), "topic " + pr[1] + " after topic " + pr[0] + " leaves body " + j + " open");
                    }
                }
            }
            nav.events.clear();
            View back = byText(home, GateHelpHome.BACK);
            check("T3", back != null && back.performClick() && nav.events.equals(Arrays.asList("close")),
                    "Back does not call close: " + nav.events);
            nav.events.clear();
            View watch = byText(home, GateHelpHome.WATCH);
            check("T3", watch != null && watch.performClick() && holdsText(nav.shown, GateHelpHome.INTRO[0][0]),
                    "Watch does not open the first intro step");
        });
    }

    // --- T4, T5, T6, T9, T10: the words each control opens

    private static void mapping() {
        run("T4", () -> {
            int[] page = { 0, -1, -1, 3, -1, 2 };
            String[] shortTitle = { null, "Your apps", "Saving", null, "Calls and SIMs", null };
            for (int i = 0; i < 6; i++) {
                String title = page[i] >= 0 ? GateHelpPages.TITLES[page[i]] : shortTitle[i];
                check("T4", title.equals(GateHelpHome.tileTitle(i)), "tile " + i + " title " + GateHelpHome.tileTitle(i));
                if (page[i] >= 0) {
                    check("T4", GateHelpPages.body(page[i]).equals(GateHelpHome.tileBody(i)),
                            "tile " + i + " is not GateHelpPages page " + page[i]);
                } else {
                    check("T4", GateHelpHome.tileBody(i) != null, "tile " + i + " has no body");
                }
            }
            // NWP-20261122-22: tile 4 points at the Owner topic instead of repeating its SIM lines step ("SIM lines" was
            // this check's word for it), tile 1 names the Apps tab, and tile 2 does not repeat the intro's Saving line.
            check("T4", GateHelpHome.tileBody(1) != null && GateHelpHome.tileBody(1).contains("Your apps")
                    && GateHelpHome.tileBody(2) != null && GateHelpHome.tileBody(2).contains("Back up now")
                    && GateHelpHome.tileBody(4) != null && GateHelpHome.tileBody(4).contains("Lines & calls"),
                    "a short page has another tile's body");
            check("T4", GateHelpHome.tileBody(1) != null && GateHelpHome.tileBody(1).contains("the Apps tab in Profile")
                    && !GateHelpHome.tileBody(1).contains("Profile › Settings"),
                    "tile 1 does not send Your apps to the Apps tab: " + GateHelpHome.tileBody(1));
            check("T4", GateHelpHome.tileBody(2) != null && GateHelpHome.tileBody(2).contains("Profile › Data")
                    && !GateHelpHome.tileBody(2).contains(GateHelpHome.INTRO[1][1]),
                    "tile 2 repeats the intro's Saving line or does not name Profile › Data: " + GateHelpHome.tileBody(2));
            check("T4", GateHelpHome.tileBody(4) != null && GateHelpHome.tileBody(4).contains("The Owner topic says how.")
                    && !GateHelpHome.tileBody(4).contains("SIM lines"),
                    "tile 4 repeats the Owner page's SIM lines step instead of pointing at it: " + GateHelpHome.tileBody(4));
            for (int bad : new int[] { -1, 6 }) {
                boolean threw = false;
                try {
                    GateHelpHome.tileBody(bad);
                } catch (RuntimeException e) {
                    threw = true;
                }
                check("T4", threw, "tileBody(" + bad + ") answers");
            }
        });
        run("T5", () -> {
            Set<String> seen = new HashSet<>();
            Set<Integer> reached = new HashSet<>();
            for (int i = 0; i < 6; i++) {
                String b = GateHelpHome.tileBody(i);
                check("T5", b != null && !b.trim().isEmpty(), "tile " + i + " has an empty body");
                check("T5", seen.add(String.valueOf(b)), "tile " + i + " has the body of another tile");
                for (int p = 0; p < GateHelpPages.TITLES.length; p++) {
                    if (GateHelpPages.body(p).equals(b) || GateHelpHome.tileAlso(i) == p) reached.add(p);
                }
            }
            for (int p = 0; p < GateHelpPages.TITLES.length; p++) {
                check("T5", reached.contains(p), "no tile reaches the gate page \"" + GateHelpPages.TITLES[p] + "\"");
            }
            check("T5", GateHelpPages.TITLES[1].equals(GateHelpHome.alsoLabel(0)), "alsoLabel(0) " + GateHelpHome.alsoLabel(0));
        });
        run("T6", () -> {
            for (int i : new int[] { 1, 2, 4 }) {
                check("T6", GateHelpHome.tileBody(i) != null && GateHelpHome.tileBody(i).contains("Profile › Help"),
                        "tile " + i + " does not name Profile › Help");
            }
        });
        run("T9", () -> check("T9", Arrays.asList(GateHelpPages.body(3).split("\n\n")).contains(LOG_OFF_STEP),
                "GateHelpPages.body(3) has no step \"" + LOG_OFF_STEP + "\""));
        run("T10", () -> {
            check("T10", GateHelpHome.forgotBody().contains("12-word recovery code"), "the Forgot page has no recovery code");
            check("T10", "Forgot your passphrase?".equals(GateHelpHome.FORGOT_TITLE), "Forgot title " + GateHelpHome.FORGOT_TITLE);
            List<View> t = walk(GateHelpScreen.home(C, GatePalette.DARK, new RecNav()));
            int grid = t.indexOf(grids(t).get(0));
            int forgot = t.indexOf(byDescription(t.get(0), GateHelpHome.forgotDescription()));
            int back = indexOfText(t, GateHelpHome.BACK);
            int lastTile = grid + walk(grids(t).get(0)).size() - 1;
            check("T10", lastTile < forgot && forgot < back, "tiles end " + lastTile + ", card " + forgot + ", Back " + back);
            check("T10", indexOfText(t, GateHelpHome.FORGOT_TITLE) >= 0 && indexOfText(t, GateHelpHome.FORGOT_SUB) >= 0,
                    "the Forgot card does not show its title and its line");
        });
    }

    // --- T7, T8: the intro

    private static void intro() {
        run("T7", () -> {
            check("T7", GateHelpHome.INTRO.length == 3, GateHelpHome.INTRO.length + " steps, want 3");
            check("T7", GateHelpHome.INTRO_ART.length == GateHelpHome.INTRO.length, "INTRO_ART is not one per step");
            for (int i = 0; i < GateHelpHome.INTRO.length; i++) {
                String[] s = GateHelpHome.INTRO[i];
                check("T7", s.length == 3, "step " + i + " is " + s.length + " strings, want a title and two lines");
                for (String x : s) check("T7", x != null && !x.trim().isEmpty(), "step " + i + " has an empty string");
                List<View> t = walk(GateHelpScreen.intro(C, GatePalette.DARK, i, new RecNav()));
                int a = art(t) == null ? -1 : t.indexOf(art(t));
                int title = indexOfText(t, s[0]), l1 = indexOfText(t, s[1]), l2 = indexOfText(t, s[2]);
                View dotsV = byDescription(t.get(0), GateHelpHome.dotsDescription(i));
                int dots = t.indexOf(dotsV), next = indexOfText(t, GateHelpHome.nextLabel(i));
                int skip = indexOfText(t, GateHelpHome.SKIP);
                // NWP-20261122-22: no Skip on the last step, whose Done already goes to Help home.
                boolean last = i == GateHelpHome.INTRO.length - 1;
                check("T7", a >= 0 && a < title && title < l1 && l1 < l2 && l2 < dots && dots < next
                                && (last ? skip == -1 : next < skip),
                        "step " + i + ": art " + a + ", title " + title + ", lines " + l1 + " " + l2 + ", dots " + dots
                                + ", next " + next + ", skip " + skip + ": want that order, all present"
                                + (last ? " but Skip, absent on the last step" : ""));
                check("T7", (skip >= 0) == GateHelpHome.skipShown(i), "step " + i + ": Skip shown " + (skip >= 0)
                        + ", skipShown " + GateHelpHome.skipShown(i));
                check("T7", art(t) != null && art(t).kind == GateHelpHome.INTRO_ART[i], "step " + i + " has the wrong art");
            }
            check("T7", GateHelpHome.INTRO[0][0].equals("Your profile on any phone")
                    && GateHelpHome.INTRO[1][0].equals("Saving") && GateHelpHome.INTRO[2][0].equals("Lock or log off"),
                    "the three steps are not the chosen three");
        });
        run("T8", () -> {
            RecNav nav = new RecNav();
            for (int i = 0; i < 3; i++) {
                View v = GateHelpScreen.intro(C, GatePalette.DARK, i, nav);
                nav.shown = null;
                byText(v, GateHelpHome.nextLabel(i)).performClick();
                String want = i < 2 ? GateHelpHome.INTRO[i + 1][0] : GateHelpHome.HERO_TITLE;
                check("T8", holdsText(nav.shown, want), "Next on step " + i + " does not reach \"" + want + "\"");
                nav.shown = null;
                View skip = byText(v, GateHelpHome.SKIP);
                if (i < 2) {
                    check("T8", skip != null && skip.performClick() && holdsText(nav.shown, GateHelpHome.HERO_TITLE),
                            "Skip on step " + i + " does not reach the home screen");
                } else { // NWP-20261122-22: Done is the last step's one way to Help home
                    check("T8", skip == null, "the last step still shows Skip beside Done");
                }
                for (GatePalette p : new GatePalette[] { GatePalette.DARK, GatePalette.LIGHT }) {
                    View root = GateHelpScreen.intro(C, p, i, new RecNav());
                    ViewGroup dots = (ViewGroup) byDescription(root, GateHelpHome.dotsDescription(i));
                    check("T8", dots != null && dots.getChildCount() == 3, "step " + i + " has no 3 dots");
                    for (int d = 0; d < dots.getChildCount(); d++) {
                        int fill = ((GradientDrawable) dots.getChildAt(d).getBackground()).fill;
                        check("T8", fill == (d == i ? p.accent : p.dotOff), "step " + i + " dot " + d + " colour");
                    }
                }
            }
            check("T8", "Next".equals(GateHelpHome.nextLabel(0)) && "Done".equals(GateHelpHome.nextLabel(2)), "the Next labels");
        });
    }

    // --- T11: B4

    private static void b4Strings(Set<String> out) throws Exception {
        for (Field f : GateHelpHome.class.getDeclaredFields()) {
            if (!Modifier.isStatic(f.getModifiers()) || f.isSynthetic()) continue;
            f.setAccessible(true);
            Object v = f.get(null);
            if (v instanceof String) out.add((String) v);
            if (v instanceof String[]) out.addAll(Arrays.asList((String[]) v));
            if (v instanceof String[][]) for (String[] r : (String[][]) v) if (r != null) out.addAll(Arrays.asList(r));
        }
        for (int i = 0; i < GateHelpHome.TILES.length; i++) {
            out.add(GateHelpHome.tileDescription(i));
            out.add(GateHelpHome.tileBody(i));
            out.addAll(Arrays.asList(GateHelpHome.tileSteps(i)));
            if (GateHelpHome.alsoLine(i) != null) out.add(GateHelpHome.alsoLine(i));
        }
        out.addAll(Arrays.asList(GateHelpHome.forgotSteps()));
        for (int i = 0; i < GateHelpHome.INTRO.length; i++) {
            out.add(GateHelpHome.nextLabel(i));
            out.add(GateHelpHome.nextDescription(i));
            out.add(GateHelpHome.dotsDescription(i));
        }
        out.add(GateHelpHome.forgotDescription());
        out.add(GateHelpHome.forgotBody());
        for (GatePalette p : new GatePalette[] { GatePalette.DARK, GatePalette.LIGHT }) {
            for (View root : trees(p)) {
                for (View v : walk(root)) {
                    if (v instanceof TextView) out.add(((TextView) v).getText().toString());
                    if (v.getContentDescription() != null) out.add(v.getContentDescription().toString());
                    if (v instanceof GateHelpArtView) out.addAll(drawn((GateHelpArtView) v).texts);
                }
            }
        }
    }

    private static void b4() {
        run("T11", () -> {
            Set<String> strings = new TreeSet<>();
            b4Strings(strings);
            check("T11", strings.size() > 30, "only " + strings.size() + " strings read");
            for (String s : strings) {
                String low = s.toLowerCase(Locale.ROOT);
                for (String w : B4) check("T11", !low.contains(w), "\"" + s + "\" holds the B4 word \"" + w + "\"");
            }
            for (String name : new String[] { "GateHelpScreen", "GateHelpTileGrid", "GateHelpArtView", "GateHelpTopic" }) {
                Matcher m = Pattern.compile("\"([^\"]*)\"").matcher(source(name));
                while (m.find()) {
                    String low = m.group(1).toLowerCase(Locale.ROOT);
                    for (String w : B4) check("T11", !low.contains(w), name + " holds the literal \"" + m.group(1) + "\"");
                }
            }
            String cases = read(new File(System.getProperty("gatehelp.helpcases")));
            int a = cases.indexOf("B4_WORDS = {");
            Set<String> theirs = new LinkedHashSet<>();
            Matcher m = Pattern.compile("\"([^\"]*)\"").matcher(cases.substring(a, cases.indexOf("};", a)));
            while (m.find()) theirs.add(m.group(1));
            check("T11", a >= 0 && theirs.equals(new LinkedHashSet<>(Arrays.asList(B4))),
                    "the local B4 list is not HelpPagesCases.B4_WORDS: " + theirs);
        });
    }

    // --- T12, T13: both palettes

    private static double luminance(int c) {
        double[] v = new double[3];
        for (int i = 0; i < 3; i++) {
            double s = ((c >> (16 - 8 * i)) & 0xFF) / 255.0;
            v[i] = s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
        }
        return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2];
    }

    private static double contrast(int a, int b) {
        double x = luminance(a), y = luminance(b);
        return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
    }

    private static void floor(String name, int fg, int bg, double min) {
        check("T12", contrast(fg, bg) >= min, name + " is " + contrast(fg, bg) + ":1, want " + min);
    }

    private static void palettes() {
        run("T12", () -> {
            for (GatePalette p : new GatePalette[] { GatePalette.DARK, GatePalette.LIGHT }) {
                GateHelpArt.Roles r = GateHelpArt.of(p);
                check("T12", r.cardFill == p.panel && r.cardEdge == p.panelLn && r.accent == p.accent && r.ink == p.ink
                        && r.body == p.hint && r.onAccent == p.onAccent && r.screen == p.bg && r.dotOff == p.dotOff,
                        "a role is not the palette field of its row");
                String n = p == GatePalette.DARK ? "dark " : "light ";
                floor(n + "accent on card", r.accent, r.cardFill, 3.0);
                floor(n + "accent text on screen", r.accent, r.screen, 4.5);
                floor(n + "ink on card", r.ink, r.cardFill, 4.5);
                floor(n + "body on card", r.body, r.cardFill, 4.5);
                floor(n + "button text", r.onAccent, r.accent, 4.5);
                floor(n + "ink on screen", r.ink, r.screen, 4.5);
                floor(n + "body on screen", r.body, r.screen, 4.5);
            }
            GateHelpArt.Roles d = GateHelpArt.of(GatePalette.DARK), l = GateHelpArt.of(GatePalette.LIGHT);
            check("T12", d.cardFill != l.cardFill && d.ink != l.ink && d.screen != l.screen && d.accent != l.accent,
                    "the two palettes give one look");
        });
        run("T13", () -> {
            for (GatePalette p : new GatePalette[] { GatePalette.DARK, GatePalette.LIGHT }) {
                Set<Integer> roles = new HashSet<>(Arrays.asList(p.panel, p.panelLn, p.accent, p.ink, p.hint, p.onAccent,
                        p.bg, p.dotOff));
                for (View root : trees(p)) {
                    int arts = 0;
                    for (View v : walk(root)) {
                        List<Integer> seen = new ArrayList<>();
                        if (v instanceof TextView) seen.add(((TextView) v).getCurrentTextColor());
                        Drawable bg = v.getBackground();
                        if (bg instanceof GradientDrawable) {
                            seen.add(((GradientDrawable) bg).fill);
                            if (((GradientDrawable) bg).hasStroke) seen.add(((GradientDrawable) bg).stroke);
                        }
                        if (v instanceof ImageView) {
                            check("T13", ((ImageView) v).getImageTintList() != null, "an icon has no tint");
                            if (((ImageView) v).getImageTintList() != null) {
                                seen.add(((ImageView) v).getImageTintList().getDefaultColor());
                            }
                        }
                        if (v instanceof GateHelpArtView) {
                            arts++;
                            Canvas cv = drawn((GateHelpArtView) v);
                            check("T13", cv.colors.size() >= 8, "an art view draws " + cv.colors.size() + " parts");
                            seen.addAll(cv.colors);
                        }
                        for (int c : seen) {
                            check("T13", roles.contains(c), "a colour outside the roles: " + Integer.toHexString(c));
                        }
                    }
                    check("T13", arts == 1, arts + " art views in a screen, want 1");
                }
            }
            Pattern literal = Pattern.compile("0[xX][0-9a-fA-F]{6,8}|Color\\.|\"#[0-9a-fA-F]{3,8}\"");
            for (String name : new String[] { "GateHelpScreen", "GateHelpTileGrid", "GateHelpArtView", "GateHelpTopic" }) {
                check("T13", !literal.matcher(source(name)).find(), name + " holds a colour literal");
            }
        });
    }

    // --- T14: labels

    private static void labels() {
        run("T14", () -> {
            for (GatePalette p : new GatePalette[] { GatePalette.DARK, GatePalette.LIGHT }) {
                List<View> roots = trees(p);
                for (int ri = 0; ri < roots.size(); ri++) {
                    View root = roots.get(ri);
                    // NWP-20261122-22: the last intro step (trees' entry INTRO.length) has Done and no Skip; every
                    // other screen has at least two controls.
                    int min = ri == GateHelpHome.INTRO.length ? 1 : 2;
                    Set<String> seen = new HashSet<>();
                    int clickable = 0;
                    for (View v : walk(root)) {
                        String d = v.getContentDescription() == null ? "" : v.getContentDescription().toString();
                        if (v.isClickable()) {
                            clickable++;
                            String shown = v instanceof TextView ? ((TextView) v).getText().toString() : "a tile or card";
                            check("T14", !d.trim().isEmpty(), "the control \"" + shown + "\" has no description");
                        }
                        if (v instanceof GateHelpArtView) check("T14", !d.trim().isEmpty(), "an art view has no description");
                        if (!d.isEmpty()) check("T14", seen.add(d), "the description \"" + d + "\" is on two views");
                    }
                    check("T14", clickable >= min, "screen " + ri + " has " + clickable + " controls, want " + min);
                }
            }
            View home = GateHelpScreen.home(C, GatePalette.DARK, new RecNav());
            GateHelpTileGrid grid = grids(walk(home)).get(0);
            ViewGroup card = (ViewGroup) byDescription(home, GateHelpHome.forgotDescription());
            for (int k = 0; card != null && k < card.getChildCount(); k++) {
                check("T14", card.getChildAt(k).getImportantForAccessibility() == View.IMPORTANT_FOR_ACCESSIBILITY_NO,
                        "TalkBack reads a part of the Forgot card twice");
            }
            for (int r = 0; r < 2; r++) {
                ViewGroup row = row(grid, r);
                for (int c = 0; c < row.getChildCount(); c++) {
                    ViewGroup tile = (ViewGroup) row.getChildAt(c);
                    String want = GateHelpHome.tileDescription(r * 3 + c);
                    check("T14", tile.getContentDescription() != null && want.contentEquals(tile.getContentDescription()),
                            "tile " + (r * 3 + c) + " is labelled " + tile.getContentDescription());
                    check("T14", want.startsWith(GateHelpHome.TILES[r * 3 + c]), "a tile's description omits its label");
                    for (int k = 0; k < tile.getChildCount(); k++) {
                        check("T14", tile.getChildAt(k).getImportantForAccessibility() == View.IMPORTANT_FOR_ACCESSIBILITY_NO,
                                "TalkBack reads a part of tile " + (r * 3 + c) + " twice");
                    }
                }
            }
        });
    }

    // --- T15, T16, T17: source checks

    private static String read(File f) throws Exception {
        return new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8);
    }

    private static String stripComments(String s) {
        StringBuilder out = new StringBuilder();
        for (String line : s.split("\n")) {
            String t = line.trim();
            if (t.startsWith("*") || t.startsWith("/*")) continue;
            int c = line.indexOf("//");
            out.append(c < 0 ? line : line.substring(0, c)).append('\n');
        }
        return out.toString();
    }

    private static String source(String cls) throws Exception {
        return stripComments(read(new File(System.getProperty("gatehelp.src"), cls + ".java")));
    }

    private static String method(String all, String signature) {
        int a = all.indexOf(signature);
        if (a < 0) return "";
        int b = all.indexOf("\n    }\n", a);
        return b < 0 ? "" : all.substring(a, b);
    }

    private static void sourceChecks() {
        run("T15", () -> {
            String[] refused = { "startActivity", "Intent", "WebView", "Uri.", "getSharedPreferences", "DaemonSocket",
                "sendDaemon", "profileName", "Bitmap", "R.raw", "AlertDialog", "Dialog" };
            for (String name : new String[] { "GateHelpScreen", "GateHelpTileGrid", "GateHelpArtView", "GateHelpHome",
                "GateHelpArt", "GateHelpTopic" }) {
                String s = source(name);
                for (String r : refused) check("T15", !s.contains(r), name + " holds " + r);
            }
        });
        run("T16", () -> {
            String grid = source("GateHelpTileGrid");
            int a = grid.indexOf("ICONS = {");
            List<String> icons = new ArrayList<>();
            Matcher m = Pattern.compile("R\\.drawable\\.(\\w+)").matcher(a < 0 ? "" : grid.substring(a, grid.indexOf("}", a)));
            while (m.find()) icons.add(m.group(1));
            check("T16", icons.equals(Arrays.asList(GateHelpHome.TILE_ICONS)), "ICONS " + icons + " is not TILE_ICONS "
                    + Arrays.toString(GateHelpHome.TILE_ICONS));
            check("T16", GateHelpHome.TILE_ICONS.length == 6, "not six tile icons");
            check("T16", source("GateHelpScreen").contains("R.drawable.ic_help_key"), "the Forgot card has no ic_help_key");
            File res = new File(System.getProperty("gatehelp.res"));
            List<String> names = new ArrayList<>(Arrays.asList(GateHelpHome.TILE_ICONS));
            names.add("ic_help_key");
            for (String n : names) {
                File f = new File(res, "drawable/" + n + ".xml");
                check("T16", f.isFile(), "no " + f);
                if (!f.isFile()) continue;
                String x = read(f);
                check("T16", x.contains("<vector") && !x.contains("<bitmap"), n + " is not a vector");
                Field id = R.drawable.class.getDeclaredField(n);
                check("T16", id.getInt(null) > 0, n + " has no id");
            }
            GateHelpTileGrid g = grids(walk(GateHelpScreen.home(C, GatePalette.DARK, new RecNav()))).get(0);
            for (int r = 0; r < 2; r++) {
                for (int c = 0; c < 3; c++) {
                    int want = R.drawable.class.getDeclaredField(GateHelpHome.TILE_ICONS[r * 3 + c]).getInt(null);
                    int got = 0;
                    for (View v : walk(row(g, r).getChildAt(c))) {
                        if (v instanceof ImageView) got = ((ImageView) v).imageResource();
                    }
                    check("T16", got == want, "tile " + (r * 3 + c) + " shows icon id " + got + ", want " + want);
                }
            }
            for (File f : walkFiles(res)) {
                String n = f.getName();
                check("T16", !(n.startsWith("ic_help_") && !n.endsWith(".xml")), f + " is not a vector");
            }
        });
        run("T17", () -> {
            String all = stripComments(read(new File(System.getProperty("gatehelp.chooser"))));
            String show = method(all, "private void showGateHelp()");
            String nav = method(all, "private GateHelpScreen.Nav gateHelpNav()");
            for (String k : new String[] { "GateHelpScreen.home(", "GatePalette.active()", "gateHelpNav()" }) {
                check("T17", show.contains(k), "showGateHelp has no " + k);
            }
            for (String k : new String[] { "setContentView(v)", "setContentView(gateView)" }) {
                check("T17", nav.contains(k), "gateHelpNav has no " + k);
            }
            // NWP-20261208-26: the topics open in place, so the gate's Help has no dialog and no page method left.
            check("T17", !all.contains("showGateHelpPage"), "showGateHelpPage is still in ChooserActivity");
            check("T17", !nav.contains("openTile") && !nav.contains("openForgot"), "gateHelpNav still opens a tile or the card");
            check("T17", !show.contains("AlertDialog") && !nav.contains("AlertDialog"), "the gate's Help methods open a dialog");
            check("T17", all.contains("helpIcon.setOnClickListener(v -> showGateHelp());"), "the ? does not open showGateHelp");
        });
    }

    // --- T18, T19: the step cards and the chevrons (NWP-20261208-26)

    private static void topics() {
        run("T18", () -> {
            for (int k = 0; k < TOPICS; k++) {
                String name = k < GateHelpHome.TILES.length ? "tile " + k : "the Forgot card";
                String[] want = (k < GateHelpHome.TILES.length ? GateHelpHome.tileBody(k) : GateHelpHome.forgotBody())
                        .split("\n\n");
                check("T18", Arrays.equals(want, steps(k)), name + "'s steps are not its page's words");
                View home = GateHelpScreen.home(C, GatePalette.DARK, new RecNav());
                control(home, k).performClick();
                ViewGroup b = body(home, k);
                if (!open(b)) {
                    check("T18", false, name + " does not open");
                    continue;
                }
                View next = byText(b, HelpCards.NEXT), back = byText(b, HelpCards.BACK);
                View more = byText(b, GateHelpPages.moreLine());
                check("T18", next != null && back != null && more != null, name + " has no Next, Back or support line");
                if (next == null || back == null || more == null) continue;
                for (int i = 0; i < want.length; i++) {
                    boolean last = i == want.length - 1;
                    check("T18", want[i].equals(cardText(b)), name + " card " + i + " is \"" + cardText(b) + "\", want \""
                            + want[i] + "\"");
                    check("T18", shownText(b, HelpCards.position(i, want.length)) != null, name + " card " + i + " has no position");
                    check("T18", shownText(b, HelpCards.dots(i, want.length)) != null, name + " card " + i + " has no dots");
                    check("T18", (next.getVisibility() == View.VISIBLE) == !last, name + " card " + i + ": Next shown is wrong");
                    check("T18", (more.getVisibility() == View.VISIBLE) == last, name + " card " + i + ": the support line");
                    if (!last) next.performClick();
                }
                String also = k < GateHelpHome.TILES.length ? GateHelpHome.alsoLine(k) : null;
                for (View v : walk(b)) {
                    if (v instanceof TextView && ((TextView) v).getText().toString().startsWith(GateHelpHome.ALSO_SEE)) {
                        check("T18", k == 0, name + " has an Also-see line \"" + ((TextView) v).getText() + "\"");
                    }
                }
                if (k == 0) {
                    check("T18", "Also see: Gate settings".equals(also) && also.equals(GateHelpHome.ALSO_SEE
                            + GateHelpPages.TITLES[1]), "tile 0's Also-see line is \"" + also + "\"");
                    View link = also == null ? null : shownText(b, also);
                    check("T18", link != null && link.isClickable(), "tile 0's last card shows no \"Also see: Gate settings\"");
                    if (link != null) {
                        link.performClick();
                        check("T18", open(b) && GateHelpPages.steps(1)[0].equals(cardText(b)),
                                "Also see: Gate settings shows \"" + cardText(b) + "\", want Gate settings' first step");
                        tile(home, 0).performClick();
                        control(home, 0).performClick();
                        next = byText(b, HelpCards.NEXT);
                        back = byText(b, HelpCards.BACK);
                        for (int i = 0; i < want.length - 1; i++) next.performClick();
                    }
                }
                for (int i = want.length - 1; i > 0; i--) back.performClick();
                check("T18", open(b) && want[0].equals(cardText(b)), name + ": Back does not return to the first card");
                back.performClick();
                check("T18", shut(b), name + ": Back on the first card does not close the topic");
                check("T18", chevrons(home).size() == TOPICS && chevrons(home).get(k).getRotation() == 0f,
                        name + ": Back on the first card leaves the chevron turned");
            }
            // Page 3's first step keeps its "Profile › " prefix: the gate's cards never run HelpCards.text.
            String lock = "Profile › Lock: lock the phone and keep your session on it.";
            View home = GateHelpScreen.home(C, GatePalette.DARK, new RecNav());
            control(home, 3).performClick();
            check("T18", lock.equals(cardText(body(home, 3))), "tile 3's first card is \"" + cardText(body(home, 3)) + "\"");
        });
        run("T19", () -> {
            View home = GateHelpScreen.home(C, GatePalette.DARK, new RecNav());
            List<TextView> ch = chevrons(home);
            check("T19", ch.size() == TOPICS, ch.size() + " chevrons, want " + TOPICS);
            if (ch.size() != TOPICS) return;
            for (TextView t : ch) check("T19", t.getCurrentTextColor() == GatePalette.DARK.accent, "a chevron is not the accent");
            for (int k = 0; k < TOPICS; k++) {
                check("T19", ch.get(k).getRotation() == 0f, "chevron " + k + " is turned with nothing open");
            }
            // Each topic once (each closes the one before), the last again (it closes), then a tile after the card.
            int[] taps = { 0, 1, 2, 3, 4, 5, 6, 6, 3, 0, 0 };
            int open = -1;
            for (int t : taps) {
                control(home, t).performClick();
                open = t == open ? -1 : t;
                for (int k = 0; k < TOPICS; k++) {
                    float want = k == open ? 90f : 0f;
                    check("T19", ch.get(k).getRotation() == want, "after a tap on topic " + t + ", chevron " + k + " is "
                            + ch.get(k).getRotation() + ", want " + want);
                }
            }
            check("T19", GateHelpHome.chevronRotation(true) == 90f && GateHelpHome.chevronRotation(false) == 0f,
                    "chevronRotation is not 90 open, 0 closed");
        });
    }

    private static List<File> walkFiles(File dir) {
        List<File> out = new ArrayList<>();
        File[] kids = dir.listFiles();
        if (kids == null) return out;
        for (File f : kids) {
            if (f.isDirectory()) out.addAll(walkFiles(f));
            else out.add(f);
        }
        return out;
    }

    public static void main(String[] args) {
        structure();
        mapping();
        intro();
        b4();
        palettes();
        labels();
        sourceChecks();
        topics();
        if (fails > 0) {
            System.out.println(fails + " case(s) failed");
            System.exit(1);
        }
        System.out.println("GateHelpComboCases: all cases pass");
    }
}
