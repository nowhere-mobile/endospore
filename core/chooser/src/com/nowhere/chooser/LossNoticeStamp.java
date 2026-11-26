package com.nowhere.chooser;

import java.text.SimpleDateFormat;
import java.util.Calendar;
import java.util.Date;
import java.util.GregorianCalendar;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.TimeZone;

/** NWP-20261211-18: when the gate's "may not have been saved" notices were posted, and which of them a Dismiss removes
 *  (pure, java.util / java.text only). Each entry is one of ChooserActivity.telNotices: field 3 is "true" for a loss
 *  notice, field 6 its post time (ms since the epoch), field 7 its StatusBarNotification key. An entry shorter than 8
 *  fields gives no time and no key. The loss notice is the arrival's only trace and no label-based clear touches it
 *  (docs/product-decisions.md, 2026-09-30); the Dismiss is the owner's explicit act on exactly the keys listed here.
 *  Every word on screen is a DRAFT for Chester's mockup. */
final class LossNoticeStamp {
    private LossNoticeStamp() {}

    // DRAFT (NWP-20261211-18): mockup for Chester
    static final String TODAY = "today";
    // DRAFT (NWP-20261211-18): mockup for Chester
    static final String YESTERDAY = "yesterday";
    // DRAFT (NWP-20261211-18): mockup for Chester
    static final String AT = " at ";
    // DRAFT (NWP-20261211-18): mockup for Chester
    static final String POSTED = "Posted ";
    // DRAFT (NWP-20261211-18): mockup for Chester
    static final String LATEST = "Latest posted ";
    // DRAFT (NWP-20261211-18): mockup for Chester
    static final String DISMISS = "Dismiss";
    // DRAFT (NWP-20261211-18): mockup for Chester
    static final String VERIFY_SUB = "Enter your device passphrase to dismiss these notices.";

    /** "today at 22:06", "yesterday at 22:06" (the previous calendar day in tz, not now minus 24 h) or "Nov 18 at 22:06"
     *  ("MMM d" in loc); "10:06 PM" when !is24h. A post time after now reads as today. Never throws: a null tz is UTC,
     *  a null loc is Locale.ROOT, and a failure gives "". */
    static String when(long postedMs, long nowMs, TimeZone tz, Locale loc, boolean is24h) {
        try {
            TimeZone z = tz != null ? tz : TimeZone.getTimeZone("UTC");
            Locale l = loc != null ? loc : Locale.ROOT;
            Calendar p = new GregorianCalendar(z, l);
            p.setTimeInMillis(postedMs);
            Calendar n = new GregorianCalendar(z, l);
            n.setTimeInMillis(nowMs);
            Calendar y = (Calendar) n.clone();
            y.add(Calendar.DAY_OF_MONTH, -1);
            String day;
            if (postedMs > nowMs || sameDay(p, n)) day = TODAY;
            else if (sameDay(p, y)) day = YESTERDAY;
            else day = format("MMM d", z, l, postedMs);
            return day + AT + format(is24h ? "HH:mm" : "h:mm a", z, l, postedMs);
        } catch (Throwable t) {
            return "";
        }
    }

    private static boolean sameDay(Calendar a, Calendar b) {
        return a.get(Calendar.YEAR) == b.get(Calendar.YEAR) && a.get(Calendar.DAY_OF_YEAR) == b.get(Calendar.DAY_OF_YEAR);
    }

    /** A new formatter per call: SimpleDateFormat is not thread-safe. */
    private static String format(String pattern, TimeZone z, Locale l, long ms) {
        SimpleDateFormat f = new SimpleDateFormat(pattern, l);
        f.setTimeZone(z);
        return f.format(new Date(ms));
    }

    /** The banner's time line: null when no entry is a loss notice, or none has a post time that parses. Else POSTED (one
     *  loss notice) or LATEST (several) + when(the newest loss notice's post time). Newer notices of other kinds do not
     *  count, and an unparsable post time is skipped. */
    static String stampLine(List<String[]> notices, long nowMs, TimeZone tz, Locale loc, boolean is24h) {
        if (notices == null) return null;
        int losses = 0;
        boolean any = false;
        long newest = 0L;
        for (String[] n : notices) {
            if (n == null || n.length < 4 || !"true".equals(n[3])) continue;
            losses++;
            if (n.length < 8 || n[6] == null) continue;
            long t;
            try { t = Long.parseLong(n[6].trim()); } catch (NumberFormatException e) { continue; }
            if (!any || t > newest) newest = t;
            any = true;
        }
        if (!any) return null;
        String w = when(newest, nowMs, tz, loc, is24h);
        if (w.isEmpty()) return null;
        return (losses == 1 ? POSTED : LATEST) + w;
    }

    /** The banner text: summary unchanged, or summary + "\n" + stampLine when there is a time line. Null for a null summary. */
    static String bannerText(String summary, List<String[]> notices, long nowMs, TimeZone tz, Locale loc, boolean is24h) {
        if (summary == null) return null;
        String s = stampLine(notices, nowMs, tz, loc, is24h);
        return s == null ? summary : summary + "\n" + s;
    }

    /** The keys a Dismiss removes: field 7 of each loss notice, in order, non-empty only. Never null. */
    static Set<String> dismissKeys(List<String[]> notices) {
        LinkedHashSet<String> out = new LinkedHashSet<>();
        if (notices == null) return out;
        for (String[] n : notices) {
            if (n == null || n.length < 8 || !"true".equals(n[3])) continue;
            if (n[7] != null && !n[7].isEmpty()) out.add(n[7]);
        }
        return out;
    }
}
