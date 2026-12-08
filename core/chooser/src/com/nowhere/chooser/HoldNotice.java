package com.nowhere.chooser;

/** NWP-20261203-18 (backlog "Once the Auto sweep's landing card is closed, the sweep cannot be paused or stopped: Pause
 *  and Stop live only on the card"): placement A, the progress notification's Pause and Stop. Chester chose both
 *  placements (2026-11-12); the sibling task builds placement B, Your apps' row. UnarchiveService adds the two actions
 *  while offer() is true, and its EXTRA_HOLD arm checks offer() again before it holds the sweep, so a stale action does
 *  nothing. java.lang only, so test-sweep-hold-notice-java.sh compiles it with its cases alone. */
final class HoldNotice {
    /** The EXTRA_HOLD words, which the arm also logs. */
    static final String HOLD_PAUSE = "pause", HOLD_STOP = "stop";

    private HoldNotice() {}

    /** The notification offers Pause and Stop only while a sweep runs and nothing holds it. */
    static boolean offer(boolean sweepRunning, SweepHold.State s) {
        return sweepRunning && s == SweepHold.State.NONE;
    }

    /** NWP-20261223-14 (backlog "Pause on the Auto sweep's card, notification and Your apps row says nothing until the
     *  app in flight finishes ..."): the notification's line while a Pause waits for the app in flight. While the sweep
     *  runs and the hold is PAUSED: {@code recorded} (the sweep's pausing line, LandingLine.Sweep.pausingLine), or
     *  "Pausing…" without one (a sweep with no card). Else null, and the notification keeps its own text. */
    static String line(boolean sweepRunning, SweepHold.State s, String recorded) {
        if (!sweepRunning || s != SweepHold.State.PAUSED) return null;
        return recorded != null ? recorded : LandingLine.PAUSING;
    }
}
