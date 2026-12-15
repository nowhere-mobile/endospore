package com.nowhere.chooser;

/**
 * Witness B's accrual rules: the fleet's clock-independent runtime R (NWP-20261230-18).
 *
 * <p>Decisions: docs/product-decisions.md 2026-12-10 ("the fleet's signed objects take the byte formats
 * docs/fleet-signed-objects.md proposes, with its nineteen recommendations", answer 12: a TC's budget is R minus
 * TC_RUNTIME_BASE, and R is the live value of witness B) and 2026-10-20 ("nineteen recommendations accepted (second
 * set) -- the fleet ER's runtime ceiling is `ceiling_runtime_h` ...", dn-1026 #1 and #2: the runtime ceiling runs on
 * accrued runtime). Design: docs/fleet-lock-design.md section 5.3, witness B ("accumulated from elapsedRealtime()
 * deltas ... as min(delta, 2 x tick), checkpointed to the PDB every 6 h of accrual"), and section 5.4. Format: the
 * tail's RUNTIME_SECS, a u32 at tail offset 12 (docs/fleet-signed-objects.md section 3.2), which
 * {@link FleetTail#checkpoint} writes.
 *
 * <p>Nothing calls this yet; the caller supplies SystemClock.elapsedRealtime() readings. The tick that feeds it and the
 * 6-hourly PDB write are later slices. A phone that is switched off supplies no readings, so its budget does not
 * accrue (section 5.3, "device off in a drawer 3 months"). A late tick adds at most two tick periods. A factory reset
 * starts again from the last RUNTIME_SECS written, so it returns at most CHECKPOINT_SECS of budget. This is not an
 * amnesia repair: the 12 h hard-wipe backstop does not use it. Nothing here logs or prints a value.
 */
final class FleetRuntime {

    /** 6 h of accrual between two PDB checkpoints (section 5.3). */
    static final long CHECKPOINT_SECS = 21600;
    /** The largest u32: RUNTIME_SECS saturates here. */
    static final long U32_MAX = 0xFFFFFFFFL;

    private final long baseSecs;
    private final long tickMs;
    private long lastMs;
    private long accruedMs;
    private long lastCheckpoint;

    /**
     * An accumulator that starts at baseSecs, the tail's RUNTIME_SECS read at boot, with startElapsedMs as the first
     * elapsedRealtime() reading.
     *
     * @throws IllegalArgumentException when baseSecs does not fit a u32 or tickMs is not positive
     */
    FleetRuntime(long baseSecs, long startElapsedMs, long tickMs) {
        if (baseSecs < 0 || baseSecs > U32_MAX) {
            throw new IllegalArgumentException("baseSecs must fit a u32");
        }
        if (tickMs <= 0) {
            throw new IllegalArgumentException("tickMs must be positive");
        }
        this.baseSecs = baseSecs;
        this.tickMs = tickMs;
        this.lastMs = startElapsedMs;
        this.lastCheckpoint = baseSecs;
    }

    /**
     * The milliseconds that one tick accrues: max(0, min(nowMs - prevMs, 2 x tickMs)). A reading that did not move
     * forward accrues nothing. A gap longer than two ticks (a suspended daemon, a stalled loop) accrues two ticks.
     *
     * @throws IllegalArgumentException when tickMs is not positive
     */
    static long deltaMs(long prevMs, long nowMs, long tickMs) {
        if (tickMs <= 0) {
            throw new IllegalArgumentException("tickMs must be positive");
        }
        long cap = tickMs > Long.MAX_VALUE / 2 ? Long.MAX_VALUE : 2 * tickMs;
        if (nowMs <= prevMs) {
            return 0;
        }
        long d = nowMs - prevMs;
        if (d < 0) {
            d = Long.MAX_VALUE; // the readings are farther apart than a long holds
        }
        return Math.min(d, cap);
    }

    /** Adds deltaMs(last reading, nowElapsedMs, tick) and makes nowElapsedMs the last reading. */
    synchronized void tick(long nowElapsedMs) {
        long d = deltaMs(lastMs, nowElapsedMs, tickMs);
        accruedMs = d > Long.MAX_VALUE - accruedMs ? Long.MAX_VALUE : accruedMs + d;
        lastMs = nowElapsedMs;
    }

    /** R, in seconds: baseSecs plus the whole seconds accrued, saturating at 0xFFFFFFFF, never wrapping. */
    synchronized long r() {
        long r = baseSecs + accruedMs / 1000;
        return r > U32_MAX ? U32_MAX : r;
    }

    /** True when R is CHECKPOINT_SECS or more above the last checkpoint (at first, baseSecs). */
    synchronized boolean checkpointDue() {
        return r() - lastCheckpoint >= CHECKPOINT_SECS;
    }

    /**
     * Records r as the last checkpoint. The caller calls this only after the PDB write of r succeeded, so a failed
     * write leaves the checkpoint due.
     *
     * @throws IllegalArgumentException when r does not fit a u32
     */
    synchronized void checkpointed(long r) {
        if (r < 0 || r > U32_MAX) {
            throw new IllegalArgumentException("r must fit a u32");
        }
        lastCheckpoint = r;
    }

    @Override
    public String toString() {
        return "FleetRuntime";
    }
}
