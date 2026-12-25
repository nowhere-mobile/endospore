package com.nowhere.chooser;

import android.content.Context;
import android.text.format.DateFormat;
import android.widget.TextClock;

import java.util.Locale;

/**
 * NWP-20261211-10: the B3 gate's side clock (docs/product-decisions.md 2026-11-20, "the gate is redesigned as B3"),
 * tightened by NWP-20261220-23 (Chester's option 3), and laid out as option B by NWP-20261202-46
 * (docs/product-decisions.md 2026-12-01, "the gate's clock block is option B"): the hour, zero-padded, stacked over the
 * minutes, the same size, and the date on ONE line under them. NWP-20261224-08 (docs/product-decisions.md 2026-12-03,
 * item 4) sets the digits to 120 sp and spaces the block evenly: see THE EVEN GAPS below. NWP-20270106-07
 * (docs/product-decisions.md 2026-12-22) scales the block with the screen's width: see THE SCALE. Three TextClocks. The
 * clock shows the time and the date only, so blind login is unchanged: nothing here reads a profile, a field or the
 * daemon. The hour follows the system's 12/24-hour setting (TextClock picks the format) and is two digits under both ("09",
 * "21"); the date line follows the locale (getBestDateTimePattern on its skeleton, "Tuesday, December 1" in en_US);
 * that rule is the 2026-11-20 decision's recorded inference.
 *
 * Compiled off the build host against stubs by core/vendor-common/bin/test-gate-b3-java.sh.
 */
final class GateClock {
    private GateClock() {}

    static final String HOUR_12 = "hh";
    static final String HOUR_24 = "HH";
    static final String MINUTE = "mm";
    /** The date: the weekday, the month and the day, ordered and punctuated by the locale. */
    static final String DATE_SKELETON = "EEEEMMMMd";

    /** The digits' size at lynx's width, the reference: 120 sp (NWP-20261224-08; docs/product-decisions.md 2026-12-03,
     *  "the gate's controls move into one swipe-down shade ...", item 4: Chester, "lets go with 120 sp with even
     *  spacing"). It was 140 sp from NWP-20261202-55 to here. */
    static final float DIGIT_SP = 120f;
    /** The digits' line height at the reference size, 0.9 of their size (B3's ratio: 108 sp at 120 sp). */
    static final float LINE_HEIGHT_SP = DIGIT_SP * 0.9f;

    /* THE FONT MODEL (sp at font scale 1, where sp = dp, and at the reference size). The digits are Space Grotesk Light
     * with no font padding, so a digit line is as tall as the font's hhea ascent plus descent: 984 + 292 of 1000 units,
     * 1.276 em. The digits' ink is 0.728 em tall and sits on the baseline, so it starts 0.984 - 0.728 = 0.256 em under
     * its line top and ends 0.292 em above its line bottom. test-gate-b3-java.sh's C-CLOCK-FONT reads the ascent and
     * the descent, and the two numbers under them, from the font files that ship. */
    /** Space Grotesk's hhea ascent, in em. */
    static final float DIGIT_ASCENT_EM = 0.984f;
    /** Space Grotesk's hhea descent, in em (its magnitude). */
    static final float DIGIT_DESCENT_EM = 0.292f;
    /** The digits' ink height, in em: it sits on the baseline. */
    static final float DIGIT_INK_EM = 0.728f;

    /** How far the minutes are pulled up under the hour, 0.192 of the digits' size. Stacked plain, the two rows of ink
     *  sit 0.256 + 0.292 = 0.548 em apart. The 140 sp build pulled them up 0.37 em, so its ink sat 0.548 - 0.37 =
     *  0.178 em apart. Chester doubled that gap (2026-12-03): 2 x 0.178 = 0.356 em, so the pull is 0.548 - 0.356 =
     *  0.192 em (23.04 sp at 120 sp; the ink 42.72 sp apart). */
    static final float MINUTES_PULL_SP = DIGIT_SP * 0.192f;

    /** Where the wordmark's baseline sits above the top bar's bottom. The wordmark is Space Grotesk Regular 16 sp WITH
     *  font padding, so its view spans head yMax 1096 to yMin -277 of 1000 units: (1096 + 277) / 1000 x 16 = 21.968 sp.
     *  The top bar's row is 44 dp and centres it, so the view top is (44 - 21.968) / 2 = 11.016 sp under the row top,
     *  and the baseline 1096 / 1000 x 16 = 17.536 sp under the view top, 28.552 sp under the row top: 44 - 28.552 =
     *  15.448 sp above the row's bottom, which is the top bar's bottom and the clock block's top. */
    static final float WORDMARK_BASELINE_ABOVE_SP = 15.448f;
    /** Where the date's ink starts under its view top. The date is Inter Regular 15 sp WITH font padding, so its view
     *  top is head yMax 2269 of 2048 units above the baseline, and its tallest letters reach the OS/2 cap height 1490:
     *  (2269 - 1490) / 2048 x 15 = 5.706 sp. */
    static final float DATE_INK_TOP_SP = 5.706f;
    /** Where the date's view top sits under the top bar: where the 140 sp build put it, 2 x 1.276 x 140 (two digit
     *  lines) - 0.37 x 140 (the pull) + 6 (its margin) = 311.48 sp. The date does not move at the reference size
     *  (item 4); on another screen its place scales with the digits. */
    static final float DATE_VIEW_TOP_SP = 311.48f;

    /* THE EVEN GAPS, at k times the reference sizes (k is 1 at lynx's width; see sizes()). The digits and the date scale
     * with k; the wordmark is the top bar's and does not. With P the block's top padding and m the date's top margin,
     * all in sp, and 1 em = DIGIT_SP x k:
     *   gap1, the wordmark's baseline to the hour's ink top  = WORDMARK_BASELINE_ABOVE_SP + P + 0.256 em;
     *   gap2, the minutes' ink bottom to the date's ink top   = 0.292 em + m + DATE_INK_TOP_SP x k;
     *   the date's place: P + 2 x 1.276 em - pull + m         = DATE_VIEW_TOP_SP x k, so P + m = SUM_SP x k (28.28 k).
     * gap1 = gap2 gives P - m = 0.292 em + DATE_INK_TOP_SP x k - 0.256 em - WORDMARK_BASELINE_ABOVE_SP, which is
     * SCALED_DIFF_SP x k - WORDMARK_BASELINE_ABOVE_SP (10.026 k - 15.448). P is never negative: under k = 0.403 it is 0
     * and m takes the whole sum, so the date keeps its place and only the even gaps give way.
     * At k = 1: P = 11.43 sp, m = 16.85 sp and both gaps are 57.60 sp. The decision's lynx figures (about 53 and 48 dp)
     * were read on a mockup; the rule binds (item 4: "the rule, not the numbers, is the decision"). */
    private static final float LINE_SP = (DIGIT_ASCENT_EM + DIGIT_DESCENT_EM) * DIGIT_SP;
    private static final float SUM_SP = DATE_VIEW_TOP_SP - 2f * LINE_SP + MINUTES_PULL_SP;
    /** The part of P - m that scales with the digits; the wordmark's part does not. */
    private static final float SCALED_DIFF_SP = DIGIT_DESCENT_EM * DIGIT_SP + DATE_INK_TOP_SP
            - (DIGIT_ASCENT_EM - DIGIT_INK_EM) * DIGIT_SP;
    private static final float DIFF_SP = SCALED_DIFF_SP - WORDMARK_BASELINE_ABOVE_SP;
    /** The clock block's top padding at k = 1, P above: the wordmark-to-hour gap equals the minutes-to-date gap. */
    static final float CLOCK_TOP_SP = (SUM_SP + DIFF_SP) / 2f;
    /** The date's top margin under the minutes at k = 1, m above. */
    static final float DATE_TOP_SP = (SUM_SP - DIFF_SP) / 2f;
    /** The date's text size at k = 1. */
    static final float DATE_SP = 15f;

    /* THE SCALE (NWP-20270106-07; docs/product-decisions.md 2026-12-22, "the gate's clock scales with the screen's
     * width; 120 sp is its size at lynx's width"). The constants above are the reference sizes, k = 1. */
    /** The screen width the reference sizes belong to: lynx's, 411 dp (the decision). */
    static final float REF_WIDTH_DP = 411f;
    /** PROPOSAL for Chester, to check on screenshots: the digits stop growing at this screen width (120 x 600 / 411 =
     *  175.2 sp), so a tablet or an unfolded fold does not get giant digits. */
    static final float CAP_WIDTH_DP = 600f;
    /** PROPOSAL for Chester, to check on screenshots: the block, from the top bar's bottom to the date's view top, is at
     *  most this share of the screen's height, so a short screen keeps room for the sign-in fields and Emergency call. */
    static final float BLOCK_HEIGHT_SHARE = 0.45f;

    /** The clock block's sizes on one screen, all in sp: k times the reference sizes, with THE EVEN GAPS solved at k. */
    static final class Sizes {
        final float digitSp, lineHeightSp, minutesPullSp, clockTopSp, dateTopSp, dateSp;

        private Sizes(float k) {
            digitSp = DIGIT_SP * k;
            lineHeightSp = LINE_HEIGHT_SP * k;
            minutesPullSp = MINUTES_PULL_SP * k;
            dateSp = DATE_SP * k;
            float sum = SUM_SP * k;
            float diff = SCALED_DIFF_SP * k - WORDMARK_BASELINE_ABOVE_SP;
            clockTopSp = Math.max(0f, (sum + diff) / 2f);
            dateTopSp = sum - clockTopSp;
        }
    }

    /** The block's sizes on a screen of widthDp x heightDp, where one sp of the digits measures dpPerSp dp. The caller
     *  measures dpPerSp and does not pass the font scale: from Android 14 the font-size setting is not a multiplication
     *  and leaves the largest sizes unscaled, so the plain number would shrink digits the platform does not enlarge. An
     *  input that is not a positive finite number (a screen size the platform left undefined is 0) gives k = 1. */
    static Sizes sizes(float widthDp, float heightDp, float dpPerSp) {
        if (!positive(widthDp) || !positive(heightDp) || !positive(dpPerSp)) return new Sizes(1f);
        float k = Math.min(widthDp, CAP_WIDTH_DP) / REF_WIDTH_DP;
        k = Math.min(k, BLOCK_HEIGHT_SHARE * heightDp / (DATE_VIEW_TOP_SP * dpPerSp));
        return new Sizes(k);
    }

    /** True for a positive finite number; false for NaN too. */
    private static boolean positive(float v) { return v > 0f && v < Float.POSITIVE_INFINITY; }

    /** The hour, two digits under both settings: "hh" under the 12-hour setting ("09"), "HH" under the 24-hour one. */
    static TextClock hours(Context c) {
        TextClock t = new TextClock(c);
        t.setFormat12Hour(HOUR_12);
        t.setFormat24Hour(HOUR_24);
        return t;
    }

    /** The minutes, the same under both settings. */
    static TextClock minutes(Context c) {
        TextClock t = new TextClock(c);
        t.setFormat12Hour(MINUTE);
        t.setFormat24Hour(MINUTE);
        return t;
    }

    /** The date, one line in the locale's own form, for example "Tuesday, December 1". */
    static TextClock date(Context c) {
        String pattern = DateFormat.getBestDateTimePattern(Locale.getDefault(), DATE_SKELETON);
        TextClock t = new TextClock(c);
        t.setFormat12Hour(pattern);
        t.setFormat24Hour(pattern);
        return t;
    }
}
