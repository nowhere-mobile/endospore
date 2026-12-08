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
 * item 4) sets the digits to 120 sp and spaces the block evenly: see THE EVEN GAPS below. Three TextClocks. The clock
 * shows the time and the date only, so blind login is unchanged: nothing here reads a profile, a field or the daemon.
 * The hour follows the system's 12/24-hour setting (TextClock picks the format) and is two digits under both ("09",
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

    /** The digits' size: 120 sp (NWP-20261224-08; docs/product-decisions.md 2026-12-03, "the gate's controls move into
     *  one swipe-down shade ...", item 4: Chester, "lets go with 120 sp with even spacing"). It was 140 sp from
     *  NWP-20261202-55 to here. */
    static final float DIGIT_SP = 120f;
    /** The digits' line height, 0.9 of their size (B3's ratio: 108 sp at 120 sp). */
    static final float LINE_HEIGHT_SP = DIGIT_SP * 0.9f;

    /* THE FONT MODEL (sp at font scale 1, where sp = dp). The digits are Space Grotesk Light with no font padding, so a
     * digit line is as tall as the font's hhea ascent plus descent: 984 + 292 of 1000 units, 1.276 em. The digits' ink
     * is 0.728 em tall and sits on the baseline, so it starts 0.984 - 0.728 = 0.256 em under its line top and ends
     * 0.292 em above its line bottom. test-gate-b3-java.sh's C-CLOCK-FONT reads the ascent and the descent, and the
     * two numbers under them, from the font files that ship. */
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
     *  lines) - 0.37 x 140 (the pull) + 6 (its margin) = 311.48 sp. The date does not move (item 4). */
    static final float DATE_VIEW_TOP_SP = 311.48f;

    /* THE EVEN GAPS. With P the block's top padding and m the date's top margin, all in sp:
     *   gap1, the wordmark's baseline to the hour's ink top  = WORDMARK_BASELINE_ABOVE_SP + P + 0.256 em;
     *   gap2, the minutes' ink bottom to the date's ink top   = 0.292 em + m + DATE_INK_TOP_SP;
     *   the date unmoved: P + 2 x 1.276 em - pull + m          = DATE_VIEW_TOP_SP, so P + m = S below (28.28 sp).
     * gap1 = gap2 gives P - m = 0.292 em + DATE_INK_TOP_SP - WORDMARK_BASELINE_ABOVE_SP - 0.256 em (-5.42 sp), so
     * P = 11.43 sp, m = 16.85 sp and both gaps are 57.60 sp. The decision's lynx figures (about 53 and 48 dp) were read
     * on a mockup; the rule binds (item 4: "the rule, not the numbers, is the decision"). */
    private static final float LINE_SP = (DIGIT_ASCENT_EM + DIGIT_DESCENT_EM) * DIGIT_SP;
    private static final float SUM_SP = DATE_VIEW_TOP_SP - 2f * LINE_SP + MINUTES_PULL_SP;
    private static final float DIFF_SP = DIGIT_DESCENT_EM * DIGIT_SP + DATE_INK_TOP_SP - WORDMARK_BASELINE_ABOVE_SP
            - (DIGIT_ASCENT_EM - DIGIT_INK_EM) * DIGIT_SP;
    /** The clock block's top padding, P above: the wordmark-to-hour gap equals the minutes-to-date gap. */
    static final float CLOCK_TOP_SP = (SUM_SP + DIFF_SP) / 2f;
    /** The date's top margin under the minutes, m above. */
    static final float DATE_TOP_SP = (SUM_SP - DIFF_SP) / 2f;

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
