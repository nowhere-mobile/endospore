package com.nowhere.chooser;

/** NWP-20261203-23 (backlog "Once the Auto sweep's landing card is closed, the sweep cannot be paused or stopped",
 *  Chester 2026-11-12: both placements): what Your apps' install row offers. RUNNING: a sweep runs and nothing holds
 *  it, so the row offers Pause and Stop. PAUSED: the row offers the Install chip as "Resume installing apps" (a by-hand
 *  start ends the pause) and, since NWP-20261223-14 (docs/product-decisions.md 2026-12-02, "a paused Auto sweep keeps
 *  Stop"), Stop. INSTALL: the plain row; a stop is INSTALL once the sweep has ended, as a by-hand start ends it too.
 *  NWP-20261223-14 (backlog "Pause on the Auto sweep's card, notification and Your apps row says nothing until the app
 *  in flight finishes ..."): PAUSING and STOPPING are a Pause or a Stop asked for while the app in flight finishes. The
 *  row says the pausing or stopping line, and both chips are inert. Pure, so test-sweep-hold-row-java.sh compiles it
 *  with its cases. */
final class HoldRow {
    static final int INSTALL = 0, RUNNING = 1, PAUSED = 2, PAUSING = 3, STOPPING = 4;

    private HoldRow() {}

    static int mode(boolean sweepRunning, SweepHold.State s) {
        if (s == SweepHold.State.PAUSED) return sweepRunning ? PAUSING : PAUSED;
        if (s == SweepHold.State.STOPPED) return sweepRunning ? STOPPING : INSTALL;
        return sweepRunning ? RUNNING : INSTALL;
    }

    /** The row's words for {@code mode}. {@code line} is the sweep's recorded pausing or stopping line
     *  (LandingLine.Sweep.pausingLine / stoppingLine), read only for PAUSING and STOPPING; null falls back to
     *  "Pausing…" or "Stopping…", as for a sweep with no card. */
    static String label(int mode, String line) {
        if (mode == PAUSING) return line != null ? line : LandingLine.PAUSING;
        if (mode == STOPPING) return line != null ? line : LandingLine.STOPPING;
        if (mode == RUNNING) return LandingLine.RUNNING_ROW;
        if (mode == PAUSED) return LandingLine.RESUME_ROW;
        return "Install pending apps now";
    }
}
