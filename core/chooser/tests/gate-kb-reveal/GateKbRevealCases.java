package com.nowhere.chooser;

/**
 * NWP-20261122-22: GateKbReveal.scrollFor (where the gate scrolls with the keyboard up) and GateHelpHome.skipShown
 * (which intro steps show Skip), compiled as they stand and run by core/vendor-common/bin/test-gate-kb-reveal-java.sh.
 * Every expected value is written out by hand from the rule in GateKbReveal's header, never computed by the rule:
 * never scroll back up; scroll down just far enough that revealBottom + margin is in view; never so far that the focused
 * field's top leaves the top of the viewport. Exit 1 when a case fails.
 */
public final class GateKbRevealCases {
    private static int fails;

    private static void check(String id, boolean ok, String why) {
        if (ok) System.out.println("--- PASS: " + id);
        else { System.out.println("--- FAIL: " + id + " -- " + why); fails++; }
    }

    private static void scroll(String id, int curY, int viewport, int focusTop, int revealBottom, int margin, int want) {
        int got = GateKbReveal.scrollFor(curY, viewport, focusTop, revealBottom, margin);
        check(id, got == want, "scrollFor(" + curY + ", " + viewport + ", " + focusTop + ", " + revealBottom + ", "
                + margin + ") is " + got + ", want " + want);
    }

    public static void main(String[] a) {
        // K1 everything fits: nothing moves, from the top or from a scroll already made.
        scroll("K1 fits from the top", 0, 1000, 100, 300, 24, 0);
        scroll("K1 fits, scrolled", 40, 1000, 100, 300, 24, 40);

        // K2 the reveal's bottom plus the margin lands exactly at the viewport's bottom: 500 + 24 - 400.
        scroll("K2 scrolls to show revealBottom + margin", 0, 400, 300, 500, 24, 124);
        scroll("K2 the margin counts", 0, 400, 300, 500, 0, 100);
        scroll("K2 from part of the way", 60, 400, 300, 500, 24, 124);

        // K3 never back up: a scroll the user or Android made stays.
        scroll("K3 never scrolls up", 200, 400, 300, 500, 24, 200);
        scroll("K3 never up from far below", 900, 1000, 100, 300, 24, 900);

        // K4 a viewport too short for both: the focused field's top at the viewport's top, at most.
        scroll("K4 capped at the focused field's top", 0, 150, 300, 500, 24, 300);
        scroll("K4 capped, never up", 350, 150, 300, 500, 24, 350);
        scroll("K4 the cap and the reveal meet", 0, 224, 300, 500, 24, 300);   // 500 + 24 - 224 = 300
        scroll("K4 one pixel more viewport, under the cap", 0, 225, 300, 500, 24, 299);

        // K5 nothing to measure: no viewport yet (0 or negative), or a reveal that ends above the focused field.
        scroll("K5 viewport 0 leaves curY", 0, 0, 100, 200, 24, 0);
        scroll("K5 viewport 0 leaves a scroll", 37, 0, 100, 200, 24, 37);
        scroll("K5 a negative viewport leaves curY", 0, -1, 100, 200, 24, 0);
        scroll("K5 revealBottom < focusTop leaves curY", 0, 50, 300, 200, 24, 0);
        scroll("K5 revealBottom < focusTop leaves a scroll", 11, 50, 300, 299, 24, 11);
        // revealBottom == focusTop is a reveal (a zero-height field), so it scrolls: 200 + 24 - 50.
        scroll("K5 revealBottom == focusTop still scrolls", 0, 50, 200, 200, 24, 174);

        // S1 Skip on every intro step but the last (whose Done goes to Help home), and nowhere outside the steps.
        int n = GateHelpHome.INTRO.length;
        check("S1 the intro has steps to skip", n >= 2, n + " steps");
        for (int i = 0; i < n - 1; i++) check("S1 step " + i + " shows Skip", GateHelpHome.skipShown(i), "false");
        check("S1 the last step shows no Skip", !GateHelpHome.skipShown(n - 1), "true on step " + (n - 1));
        check("S1 Done is the last step's label", "Done".equals(GateHelpHome.nextLabel(n - 1)),
                GateHelpHome.nextLabel(n - 1));
        for (int i : new int[] { -1, n, n + 1, Integer.MIN_VALUE, Integer.MAX_VALUE }) {
            check("S1 no Skip at " + i, !GateHelpHome.skipShown(i), "true out of range");
        }

        if (fails > 0) {
            System.out.println(fails + " case(s) failed");
            System.exit(1);
        }
        System.out.println("cases ok");
    }
}
