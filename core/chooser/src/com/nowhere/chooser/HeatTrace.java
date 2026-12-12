package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.List;

/**
 * NWP-20261227-21: how hot the phone runs during the session's Auto sweep and the after-gate #media restore (the
 * "lander"), as evidence for the backlog row "The Auto sweep and the after-gate restore run at full priority and make
 * the phone hot and slow". Measurement only: nothing here changes a priority or a pace.
 *
 * The gate's notification watcher feeds one reading of PowerManager.getCurrentThermalStatus() per tick (~5 s) with the
 * two live flags. A window opens on the tick its flag turns true and closes on the tick it turns false; the closing
 * tick's reading counts. A closed window gives one line
 *
 *     <window> <start> <peak> <end> <secs> <hot>
 *
 * window "sweep" or "lander"; start / peak / end the thermal status (THERMAL_STATUS_NONE 0 .. SHUTDOWN 6, or -1 for a
 * failed read); secs the whole seconds the window was open; hot the ticks at MODERATE (2) or above. The watcher sends
 * it to the agent's HEAT-TRACE verb, which writes it to login.log, so an issue report carries it.
 *
 * A reading outside 0..6 is a failed read and becomes -1. It is never turned into 0, so it can never raise the peak
 * above a real reading; a window whose every reading failed reports -1 -1 -1. One instance per session: the watcher
 * calls endAll and makes a new one when the session it tracks changes or ends.
 *
 * PURE (java.lang / java.util only), so core/vendor-common/bin/test-heat-trace-java.sh runs it under plain javac.
 */
public final class HeatTrace {
    /** A failed read (or a value outside 0..6). */
    public static final int FAILED = -1;
    /** THERMAL_STATUS_MODERATE: a tick at this status or above counts as hot. */
    public static final int HOT = 2;
    /** THERMAL_STATUS_SHUTDOWN, the highest status. */
    public static final int MAX_STATUS = 6;

    private final Window sweep = new Window("sweep");
    private final Window lander = new Window("lander");

    /** status as a reading: 0..6 as is, anything else FAILED. */
    static int reading(int status) {
        return (status < 0 || status > MAX_STATUS) ? FAILED : status;
    }

    /**
     * One watcher tick. Returns the line of each window that closed on this tick (sweep before lander), else an empty
     * list.
     */
    public List<String> tick(boolean sweepLive, boolean landerLive, int status, long nowMs) {
        int s = reading(status);
        List<String> out = new ArrayList<>(2);
        sweep.step(sweepLive, s, nowMs, out);
        lander.step(landerLive, s, nowMs, out);
        return out;
    }

    /** The session ended (or changed) with windows still open: closes each open one with this reading. */
    public List<String> endAll(int status, long nowMs) {
        return tick(false, false, status, nowMs);
    }

    private static final class Window {
        final String name;
        boolean open;
        long openMs;
        int start;
        int peak;
        int hot;

        Window(String name) {
            this.name = name;
        }

        void step(boolean live, int s, long nowMs, List<String> out) {
            if (live && !open) {
                open = true;
                openMs = nowMs;
                start = s;
                peak = s;
                hot = s >= HOT ? 1 : 0;
            } else if (live) {
                if (s > peak) peak = s;
                if (s >= HOT) hot++;
            } else if (open) {
                if (s > peak) peak = s; // the closing reading counts toward the peak
                if (s >= HOT) hot++;
                open = false;
                long secs = Math.max(0L, nowMs - openMs) / 1000L;
                out.add(name + " " + start + " " + peak + " " + s + " " + secs + " " + hot);
            }
        }
    }
}
