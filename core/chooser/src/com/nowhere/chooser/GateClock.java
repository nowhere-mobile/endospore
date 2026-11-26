package com.nowhere.chooser;

import android.content.Context;
import android.text.format.DateFormat;
import android.widget.TextClock;

import java.util.Locale;

/**
 * NWP-20261211-10: the B3 gate's side clock (docs/product-decisions.md 2026-11-20, "the gate is redesigned as B3"):
 * the hours, the minutes and the date, as three TextClocks. The clock shows the time and the date only, so blind login
 * is unchanged: nothing here reads a profile, a field or the daemon. The hours follow the system's 12/24-hour setting
 * (TextClock picks the format), and the date follows the locale (getBestDateTimePattern on DATE_SKELETON); that rule
 * is the decision's recorded inference.
 *
 * Compiled off the build host against stubs by core/vendor-common/bin/test-gate-b3-java.sh.
 */
final class GateClock {
    private GateClock() {}

    static final String HOUR_12 = "h";
    static final String HOUR_24 = "HH";
    static final String MINUTE = "mm";
    static final String DATE_SKELETON = "EEEEMMMMd";

    /** The hours: "h" under the 12-hour setting, "HH" under the 24-hour one. */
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

    /** The date in the locale's own order, for example "Friday, November 20". */
    static TextClock date(Context c) {
        String pattern = DateFormat.getBestDateTimePattern(Locale.getDefault(), DATE_SKELETON);
        TextClock t = new TextClock(c);
        t.setFormat12Hour(pattern);
        t.setFormat24Hour(pattern);
        return t;
    }
}
