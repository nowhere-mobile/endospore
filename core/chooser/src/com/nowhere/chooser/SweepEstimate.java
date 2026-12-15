package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * NWP-20261230-26 (docs/product-decisions.md 2026-12-12, "show an estimated time left for the Auto sweep, sign-out and
 * sign-in, from the profile's own past timings"; the sweep slice): the Auto sweep's time left, from this phone's own
 * measured time per app. Pure Java, so test-landing-line-java.sh compiles and runs it off the build host.
 *
 * The history is the file {@code nowhere-timings} in the session chooser's CE getFilesDir(), so it is sealed into the
 * vault with the profile and never goes to a server. One line per sample: {@code sweep <device> <ms>}, the device word
 * from {@link #device}, ms from 1 to {@link #MAX_MS}. Any other line is skipped. At most {@link #PER_DEVICE} samples
 * are kept per device and {@link #MAX_LINES} lines in all, the oldest dropped.
 *
 * The estimate is a range, never a ticking count: apps left times the 25th and the 75th percentile of the samples
 * (nearest rank), the high end raised to at least 5/4 of the low end. The card shows {@link #line} and, once the time
 * passes the high end with no newer estimate, {@link #OVERRUN}. UnarchiveService publishes one {@link Est} per
 * estimate; the card reads only the one for its own sweep. The record holds no app and no profile name.
 */
final class SweepEstimate {
    private SweepEstimate() {}

    static final String OVERRUN = "Taking longer than usual";
    static final String UNDER_A_MINUTE = "Less than a minute left";
    static final String ONE_MINUTE = "About a minute left";
    static final int PER_DEVICE = 20;
    static final int MAX_LINES = 60;
    static final long MAX_MS = 86_400_000L;
    static final long MINUTE_MS = 60_000L;
    static final long HOUR_MS = 3_600_000L;
    /** From this many minutes (the high end, rounded up) the words are whole hours. */
    static final long HOURS_FROM_MIN = 120L;

    private static final Pattern DEVICE = Pattern.compile("[a-z0-9_]{1,32}");
    private static final Pattern MS = Pattern.compile("[1-9][0-9]{0,7}");

    /** The device word: android.os.Build.DEVICE lower-cased, "unknown" when it does not match [a-z0-9_]{1,32}. */
    static String device(String raw) {
        if (raw == null) return "unknown";
        String d = raw.toLowerCase(Locale.ROOT);
        return DEVICE.matcher(d).matches() ? d : "unknown";
    }

    /** One valid sample: its device and its ms. */
    private static final class Sample {
        final String device;
        final long ms;
        Sample(String device, long ms) { this.device = device; this.ms = ms; }
    }

    /** The valid lines of {@code text}, oldest first. */
    private static List<Sample> parse(String text) {
        List<Sample> out = new ArrayList<>();
        if (text == null) return out;
        for (String line : text.split("\n", -1)) {
            String[] f = line.split(" ", -1);
            if (f.length != 3 || !"sweep".equals(f[0]) || !DEVICE.matcher(f[1]).matches() || !MS.matcher(f[2]).matches()) {
                continue;
            }
            long ms = Long.parseLong(f[2]);
            if (ms < 1 || ms > MAX_MS) continue;
            out.add(new Sample(f[1], ms));
        }
        return out;
    }

    /** The per-app ms samples of {@code device} in {@code text}, newest last. */
    static List<Long> history(String text, String device) {
        List<Long> out = new ArrayList<>();
        for (Sample s : parse(text)) {
            if (s.device.equals(device)) out.add(s.ms);
        }
        return out;
    }

    /** The new file text: the valid lines of {@code text} and the sample, at most {@link #PER_DEVICE} per device and
     *  {@link #MAX_LINES} in all, the oldest dropped. An invalid device or ms adds no sample. */
    static String record(String text, String device, long ms) {
        List<Sample> all = parse(text);
        if (device != null && DEVICE.matcher(device).matches() && ms >= 1 && ms <= MAX_MS) all.add(new Sample(device, ms));
        List<Sample> kept = new ArrayList<>();
        Map<String, Integer> per = new HashMap<>();
        for (int i = all.size() - 1; i >= 0 && kept.size() < MAX_LINES; i--) {
            Sample s = all.get(i);
            int n = per.getOrDefault(s.device, 0);
            if (n >= PER_DEVICE) continue;
            per.put(s.device, n + 1);
            kept.add(s);
        }
        Collections.reverse(kept);
        StringBuilder b = new StringBuilder();
        for (Sample s : kept) b.append("sweep ").append(s.device).append(' ').append(s.ms).append('\n');
        return b.toString();
    }

    /** The nearest-rank percentile {@code pct} of a sorted, non-empty list. */
    private static long percentile(List<Long> sorted, int pct) {
        int n = sorted.size();
        int rank = (n * pct + 99) / 100; // ceil(pct / 100 * n)
        return sorted.get(Math.max(0, rank - 1));
    }

    /** {low, high} ms for {@code appsLeft} apps, or null when there are no samples or no apps left. */
    static long[] range(List<Long> samples, int appsLeft) {
        if (samples == null || samples.isEmpty() || appsLeft <= 0) return null;
        List<Long> sorted = new ArrayList<>(samples);
        Collections.sort(sorted);
        long low = appsLeft * percentile(sorted, 25);
        long high = appsLeft * percentile(sorted, 75);
        high = Math.max(high, low * 5 / 4);
        if (high <= low) high = low + 1; // always a range, also for a few ms
        return new long[] {low, high};
    }

    /** The card's words for a range. */
    static String line(long low, long high) {
        if (high < MINUTE_MS) return UNDER_A_MINUTE;
        long hiMin = (high + MINUTE_MS - 1) / MINUTE_MS;
        if (hiMin < HOURS_FROM_MIN) {
            long lo = Math.max(1L, (low + MINUTE_MS / 2) / MINUTE_MS);
            if (lo >= hiMin) return hiMin == 1 ? ONE_MINUTE : "About " + hiMin + " minutes left";
            return "About " + lo + "–" + hiMin + " minutes left";
        }
        long hi = (high + HOUR_MS - 1) / HOUR_MS;
        long lo = Math.max(1L, (low + HOUR_MS / 2) / HOUR_MS);
        if (lo >= hi) return "About " + hi + " hours left";
        return "About " + lo + "–" + hi + " hours left";
    }

    /** True once more than {@code high} ms passed since the estimate was made at {@code estAt}. */
    static boolean overrun(long estAt, long high, long now) {
        return now - estAt > high;
    }

    /** One published estimate: its sweep (LandingLine.Sweep's id), when it was made (elapsedRealtime) and its range. */
    static final class Est {
        final long sweep, estAt, low, high;
        Est(long sweep, long estAt, long low, long high) {
            this.sweep = sweep; this.estAt = estAt; this.low = low; this.high = high;
        }
    }

    private static volatile Est current;

    /** Publish the estimate for {@code sweep}, made at {@code now}; a null range or sweep 0 publishes none. One write. */
    static void publish(long sweep, long[] range, long now) {
        current = sweep == 0 || range == null ? null : new Est(sweep, now, range[0], range[1]);
    }

    /** The estimate published for {@code sweep}, or null when there is none or it is another sweep's. */
    static Est current(long sweep) {
        Est e = current;
        return e != null && sweep != 0 && e.sweep == sweep ? e : null;
    }
}
