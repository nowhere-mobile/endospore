package com.nowhere.chooser;

/**
 * NWP-20270104-02: how long the Auto sweep waits between two apps while the phone is hot, for the backlog row "The
 * Auto sweep and the after-gate restore run at full priority and make the phone hot and slow".
 *
 * UnarchiveService.heatPace reads PowerManager.getCurrentThermalStatus() before each app after the first and asks
 * {@link #next(int, long)} how long to sleep before it reads again. At MODERATE (2) or above the sweep waits in polls
 * of {@link #POLL_MS}, at most {@link #MAX_WAIT_MS} per app; below MODERATE it goes at once. A failed read (a value
 * outside 0..6, -1 included) never holds the sweep. The bound stays below SweepStall.STALL_MS (5 minutes), and
 * heatPace marks progress on every poll, so a bounded wait never reads as a stall.
 *
 * PURE (java.lang only), so core/vendor-common/bin/test-heat-trace-java.sh runs it under plain javac.
 */
public final class ThermalPace {
    /** THERMAL_STATUS_MODERATE: at this status or above the sweep waits. */
    public static final int MODERATE = 2;
    /** THERMAL_STATUS_SHUTDOWN, the highest status; above it a read has failed. */
    public static final int MAX_STATUS = 6;
    /** One wait between two reads of the status. */
    public static final long POLL_MS = 15_000L;
    /** The most one app waits for the phone to cool, below SweepStall.STALL_MS. */
    public static final long MAX_WAIT_MS = 3 * 60_000L;

    private ThermalPace() {}

    /** The ms to sleep before the next read, after waitedMs of waiting for this app; 0 means go now. */
    public static long next(int status, long waitedMs) {
        if (status < MODERATE || status > MAX_STATUS) return 0L;
        if (waitedMs >= MAX_WAIT_MS) return 0L;
        return Math.min(POLL_MS, MAX_WAIT_MS - waitedMs);
    }
}
