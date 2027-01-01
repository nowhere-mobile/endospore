package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

/**
 * NWP-20270107-08 (docs/product-decisions.md 2026-12-24, "a time left has to be a range a person can plan by"; backlog
 * "The Auto sweep's time left is too wide to plan by ..."): the Auto sweep's time left, from what each app that is left
 * took the last time the Auto sweep installed it on this phone. It replaces NWP-20261230-26's rule (the apps left times
 * the 25th and 75th percentile of the phone's samples). Pure Java, so test-landing-line-java.sh compiles and runs it
 * off the build host.
 *
 * KEPT: the file {@code nowhere-app-times} in the session chooser's CE getFilesDir(), so it is sealed into the vault
 * with the profile and never goes to a server or into an issue report. One line per app and phone, the newest time
 * only: {@code <device> <app> <ms>}, the device word from {@link #device}, the app from {@link #app} (so the file names
 * no app), ms from 1 to {@link #MAX_MS}. Any other line is dropped. At most {@link #PER_DEVICE} lines are kept per
 * device and {@link #MAX_LINES} in all, the oldest dropped.
 *
 * THE RANGE ({@link #range}) adds up the stored times of the apps left. It moves only while an app installs: the
 * running app's time so far comes off its own time. {@link Plan} holds a pass's times, read once; UnarchiveService
 * publishes one {@link Est} when an app starts, when it ends and when the card starts or resumes. No {@link Est} is
 * published, so no line shows, until the stored times cover enough of the sweep ({@link #enough}); once one was, the
 * sweep keeps its line to the end. The card asks {@link #text} for its words and {@link #nextCheck} for its next look.
 */
final class SweepEstimate {
    private SweepEstimate() {}

    static final String OVERRUN = "Taking longer than usual";
    static final String UNDER_A_MINUTE = "Less than a minute left";
    static final String ONE_MINUTE = "About a minute left";
    /** Lines kept per phone, and in all. */
    static final int PER_DEVICE = 300;
    static final int MAX_LINES = 900;
    /** The stored app word: this many hex digits of the SHA-256 of the package name. */
    static final int APP_HEX = 8;
    static final long MAX_MS = 86_400_000L;
    static final long MINUTE_MS = 60_000L;
    static final long HOUR_MS = 3_600_000L;
    /** From this many minutes (the high end, rounded to the nearest) the words are whole hours. */
    static final long HOURS_FROM_MIN = 120L;

    // The range's constants, fitted on kept sweep logs (the backlog row above says how they did).
    /** The part of the spread the apps left share, as a share of the sum of their times. */
    static final double SHARED_SPREAD = 0.1;
    /** The part each app adds alone, as a share of its squared time (0.3 of its time, squared). */
    static final double OWN_SPREAD_SQUARED = 0.09;
    /** The high end is this many spreads above the sum; the low end is one below it. */
    static final double HIGH_SPREADS = 1.15;
    /** An app without a stored time adds this many middle times to the low end, and to the high end. */
    static final double NEW_APP_LOW = 0.5;
    static final double NEW_APP_HIGH = 2.0;
    /** A number shows once the apps left without a time are at most this share of the total time left. */
    static final double NEW_APPS_SHARE = 3.0 / 8.0;
    /** OVERRUN needs the running app to be at least this many ms past its own time. */
    static final long OVERRUN_LEAST_MS = 60_000L;
    /** While an app runs, the card looks again after at most this many ms. */
    static final long REPAINT_MS = 60_000L;
    /** The start time of a record while no app of the sweep runs. */
    static final long NONE_RUNS = 0L;

    private static final Pattern DEVICE = Pattern.compile("[a-z0-9_]{1,32}");
    private static final Pattern APP = Pattern.compile("[0-9a-f]{8}");
    private static final Pattern MS = Pattern.compile("[1-9][0-9]{0,7}");

    /** The device word: android.os.Build.DEVICE lower-cased, "unknown" when it does not match [a-z0-9_]{1,32}. */
    static String device(String raw) {
        if (raw == null) return "unknown";
        String d = raw.toLowerCase(Locale.ROOT);
        return DEVICE.matcher(d).matches() ? d : "unknown";
    }

    /** The app word of {@code pkg}: the first {@link #APP_HEX} hex digits of the SHA-256 of its name. */
    static String app(String pkg) {
        byte[] sum;
        try {
            sum = java.security.MessageDigest.getInstance("SHA-256")
                    .digest(pkg.getBytes(java.nio.charset.StandardCharsets.UTF_8));
        } catch (java.security.NoSuchAlgorithmException e) {
            return ""; // never on Android; no app has this word, so nothing is stored or read
        }
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < APP_HEX / 2; i++) b.append(String.format(Locale.ROOT, "%02x", sum[i] & 0xff));
        return b.toString();
    }

    /** One valid line: its device, its app word and its ms. */
    private static final class Sample {
        final String device, app;
        final long ms;
        Sample(String device, String app, long ms) { this.device = device; this.app = app; this.ms = ms; }
    }

    private static boolean valid(String device, String app, long ms) {
        return device != null && DEVICE.matcher(device).matches() && APP.matcher(app).matches() && ms >= 1 && ms <= MAX_MS;
    }

    /** The valid lines of {@code text}, oldest first. */
    private static List<Sample> parse(String text) {
        List<Sample> out = new ArrayList<>();
        if (text == null) return out;
        for (String line : text.split("\n", -1)) {
            String[] f = line.split(" ", -1);
            if (f.length != 3 || !MS.matcher(f[2]).matches()) continue;
            long ms = Long.parseLong(f[2]);
            if (valid(f[0], f[1], ms)) out.add(new Sample(f[0], f[1], ms));
        }
        return out;
    }

    /** The stored ms of each app word on {@code device}, the newest line's. */
    static Map<String, Long> times(String text, String device) {
        Map<String, Long> out = new HashMap<>();
        for (Sample s : parse(text)) {
            if (s.device.equals(device)) out.put(s.app, s.ms);
        }
        return out;
    }

    /** The new file text: {@code pkg}'s ms on {@code device} last, in place of its older line, after the valid lines of
     *  {@code text}; at most {@link #PER_DEVICE} per device and {@link #MAX_LINES} in all, the oldest dropped. An invalid
     *  device or ms adds nothing. */
    static String record(String text, String device, String pkg, long ms) {
        List<Sample> all = parse(text);
        String app = app(pkg);
        if (valid(device, app, ms)) all.add(new Sample(device, app, ms));
        List<Sample> kept = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        Map<String, Integer> per = new HashMap<>();
        for (int i = all.size() - 1; i >= 0 && kept.size() < MAX_LINES; i--) { // newest first
            Sample s = all.get(i);
            if (!seen.add(s.device + " " + s.app)) continue; // an older time of the same app on the same phone
            int n = per.getOrDefault(s.device, 0);
            if (n >= PER_DEVICE) continue;
            per.put(s.device, n + 1);
            kept.add(s);
        }
        Collections.reverse(kept);
        StringBuilder b = new StringBuilder();
        for (Sample s : kept) b.append(s.device).append(' ').append(s.app).append(' ').append(s.ms).append('\n');
        return b.toString();
    }

    /** One pass's times, read once: each app of its work list, in order, 0 for an app without a stored time; and the
     *  middle time M over all the sweep's apps, 0 when none has one. */
    static final class Plan {
        private final long[] own;
        final long middle;
        private Plan(long[] own, long middle) { this.own = own; this.middle = middle; }

        /** How many apps of the work list had a stored time. */
        int timed() {
            int n = 0;
            for (long t : own) if (t > 0) n++;
            return n;
        }
    }

    /** The plan of a pass over {@code work}. {@code cardRows}: a resumed card's rows, which hold the apps that landed
     *  before the pause; they count in the middle time. Null for a sweep that is not a Resume. */
    static Plan plan(String text, String device, List<String> work, String[] cardRows) {
        Map<String, Long> times = times(text, device);
        long[] own = new long[work.size()];
        for (int i = 0; i < own.length; i++) own[i] = times.getOrDefault(app(work.get(i)), 0L);
        Set<String> all = new LinkedHashSet<>(work);
        if (cardRows != null) all.addAll(Arrays.asList(cardRows));
        List<Long> sorted = new ArrayList<>();
        for (String p : all) {
            Long t = times.get(app(p));
            if (t != null) sorted.add(t);
        }
        Collections.sort(sorted);
        return new Plan(own, sorted.isEmpty() ? 0L : sorted.get((sorted.size() - 1) / 2)); // the lower of two middle ones
    }

    /** {low, high} ms for the apps left, {@code own} being their stored times (0 for none) and {@code middle} the
     *  sweep's middle time. The first one runs since {@code taken} ms; 0 when none runs. The running app counts whole in
     *  the spread. */
    static long[] range(long[] own, long middle, long taken) {
        double sum = 0, squares = 0, newLow = 0, newHigh = 0;
        for (int i = 0; i < own.length; i++) {
            long t = i == 0 ? taken : 0L;
            if (own[i] > 0) {
                sum += Math.max(0L, own[i] - t);
                squares += (double) own[i] * own[i];
            } else {
                newLow += Math.max(0.0, NEW_APP_LOW * middle - t);
                newHigh += Math.max(0.0, NEW_APP_HIGH * middle - t);
            }
        }
        double shared = SHARED_SPREAD * sum;
        double spread = Math.sqrt(shared * shared + OWN_SPREAD_SQUARED * squares);
        double low = sum - spread + newLow;
        double high = sum + HIGH_SPREADS * spread + newHigh;
        return new long[] {Math.round(Math.max(0.0, low)), Math.round(high)}; // the floor last, once
    }

    /** True when the apps left without a stored time make up at most {@link #NEW_APPS_SHARE} of the total. */
    static boolean enough(long[] own, long middle) {
        long unknown = 0, total = 0;
        for (long t : own) {
            if (t <= 0) unknown += middle;
            total += t > 0 ? t : middle;
        }
        return unknown <= NEW_APPS_SHARE * total;
    }

    /** The words for a range, both ends to the nearest minute (or hour). */
    static String line(long low, long high) {
        if (high < MINUTE_MS) return UNDER_A_MINUTE;
        long hiMin = (high + MINUTE_MS / 2) / MINUTE_MS;
        if (hiMin < HOURS_FROM_MIN) {
            long lo = Math.max(1L, (low + MINUTE_MS / 2) / MINUTE_MS);
            if (lo >= hiMin) return hiMin == 1 ? ONE_MINUTE : "About " + hiMin + " minutes left";
            return "About " + lo + "–" + hiMin + " minutes left";
        }
        long hi = (high + HOUR_MS / 2) / HOUR_MS;
        long lo = Math.max(1L, (low + HOUR_MS / 2) / HOUR_MS);
        if (lo >= hi) return "About " + hi + " hours left";
        return "About " + lo + "–" + hi + " hours left";
    }

    /** True once more than {@code high} ms passed since the estimate was made at {@code estAt}. */
    static boolean overrun(long estAt, long high, long now) {
        return now - estAt > high;
    }

    /** One published estimate: its sweep (LandingLine.Sweep's id), when its running app started (elapsedRealtime,
     *  {@link #NONE_RUNS} while none runs) and the times it is made of. It never changes and it names no app. */
    static final class Est {
        final long sweep, startAt;
        private final long[] own;
        private final long middle, limit;
        Est(long sweep, long[] own, long middle, long startAt) {
            this.sweep = sweep; this.own = own; this.middle = middle; this.startAt = startAt;
            // The running app overruns past the high end it had alone at its start, and past its own time (the middle
            // one without it) by at least OVERRUN_LEAST_MS.
            long usual = own[0] > 0 ? own[0] : middle;
            long alone = range(new long[] {own[0]}, middle, 0L)[1];
            this.limit = Math.max(alone, usual + OVERRUN_LEAST_MS - 1);
        }

        private boolean runs() { return startAt != NONE_RUNS; }
        private long taken(long now) { return runs() ? Math.max(0L, now - startAt) : 0L; }
    }

    /** {low, high} ms of {@code e} at {@code now} (elapsedRealtime). It stands still while no app runs. */
    static long[] range(Est e, long now) {
        return range(e.own, e.middle, e.taken(now));
    }

    /** The card's line for {@code e} at {@code now}. */
    static String text(Est e, long now) {
        if (e.runs() && overrun(e.startAt, e.limit, now)) return OVERRUN;
        long[] r = range(e, now);
        return line(r[0], r[1]);
    }

    /** The ms from {@code now} to the card's next look at {@code e}: {@link #REPAINT_MS}, or less when the running app
     *  passes its limit before that. 0 while no app runs: the line stands still. */
    static long nextCheck(Est e, long now) {
        if (!e.runs()) return 0L;
        long toLimit = e.limit + 1 - e.taken(now);
        return toLimit > 0 ? Math.min(REPAINT_MS, toLimit) : REPAINT_MS;
    }

    private static volatile Est current;
    /** The sweep a number was last published for: it keeps its line to the end, also over a Resume. */
    private static long shown;

    /** Publish the estimate for {@code sweep} over the plan's apps from index {@code from}, the first of them running
     *  since {@code startAt}, or {@link #NONE_RUNS}. No app left, no stored time, or too few of them publishes none. */
    static synchronized void publish(long sweep, Plan plan, int from, long startAt) {
        Est e = null;
        if (sweep != 0 && plan.middle > 0 && from < plan.own.length) {
            long[] left = Arrays.copyOfRange(plan.own, from, plan.own.length);
            if (sweep == shown || enough(left, plan.middle)) {
                shown = sweep;
                e = new Est(sweep, left, plan.middle, startAt);
            }
        }
        current = e;
    }

    /** The estimate published for {@code sweep}, or null when there is none or it is another sweep's. */
    static Est current(long sweep) {
        Est e = current;
        return e != null && sweep != 0 && e.sweep == sweep ? e : null;
    }
}
