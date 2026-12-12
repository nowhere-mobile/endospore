package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"strings"
)

// NWP-20261227-21: how hot the phone runs during the Auto sweep and the after-gate #media restore, as one login.log
// line per window, for the backlog row "The Auto sweep and the after-gate restore run at full priority and make the
// phone hot and slow". Measurement only: no priority and no pacing changes here.
//
// The gate's notification watcher reads PowerManager.getCurrentThermalStatus() once per tick (~5 s) and keeps two
// windows (HeatTrace.java): "sweep" while GET-SWEEP answers LIVE, "lander" while the after-gate #media restore runs.
// When a window closes it sends
//
//	"HEAT-TRACE\n<window> <start> <peak> <end> <secs> <hot>\n"
//
// start / peak / end are the thermal status at the window's first, hottest and last tick (THERMAL_STATUS_NONE 0 ..
// SHUTDOWN 6, or -1 for a failed read), secs the whole seconds it was open, hot the ticks at MODERATE (2) or above.
//
// -> "OK" | "ERR-ARG". Only those six fields are accepted: a status is "-1" exactly or one digit 0..6, the peak is at
// least the start and the end unless all three are -1, secs is 0..86400 and hot is 0..99999 (sweepAppNum's rules);
// anything else is refused and nothing is logged. Lock-free (concurrentSafeCmd): the windows it reports run beside
// materialises that hold sessionMu for minutes.

// heatTraceWords maps a thermal status s (-1..6) to its word at index s+1. A closed array: the log line prints only
// these words, never request text.
var heatTraceWords = [8]string{"unknown", "none", "light", "moderate", "severe", "critical", "emergency", "shutdown"}

// heatTraceLine is one validated HEAT-TRACE request.
type heatTraceLine struct {
	window           string
	start, peak, end int
	secs, hot        int
}

// heatTraceStatus accepts exactly "-1" or one digit 0..6.
func heatTraceStatus(s string) (int, bool) {
	if s == "-1" {
		return -1, true
	}
	return sweepAppNum(s, 1, 0, 6)
}

// parseHeatTrace validates the one line: exactly six single-space-separated fields.
func parseHeatTrace(line string) (h heatTraceLine, ok bool) {
	f := strings.Split(line, " ")
	if len(f) != 6 {
		return h, false
	}
	switch f[0] {
	case "sweep", "lander":
		h.window = f[0]
	default:
		return h, false
	}
	var g [5]bool
	h.start, g[0] = heatTraceStatus(f[1])
	h.peak, g[1] = heatTraceStatus(f[2])
	h.end, g[2] = heatTraceStatus(f[3])
	h.secs, g[3] = sweepAppNum(f[4], 5, 0, 86400)
	h.hot, g[4] = sweepAppNum(f[5], 5, 0, 99999)
	for _, good := range g {
		if !good {
			return h, false
		}
	}
	// The peak is the hottest reading, so it is never below the start or the end. A failed read is -1, below every
	// real one, so an all-failed window (-1 -1 -1) passes too.
	if h.peak < h.start || h.peak < h.end {
		return h, false
	}
	return h, true
}

// handleHeatTrace reads the one line, writes it to stderr (login.log) and answers OK; ERR-ARG otherwise.
func handleHeatTrace(conn net.Conn, r *bufio.Reader) {
	l, err := r.ReadString('\n')
	if err != nil { // a request cut short is refused even when its text would parse
		fmt.Fprint(conn, "ERR-ARG\n")
		return
	}
	h, ok := parseHeatTrace(strings.TrimRight(l, "\r\n")) // not TrimSpace: a stray space is refused
	if !ok {
		fmt.Fprint(conn, "ERR-ARG\n")
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] heat %s: thermal start=%s peak=%s end=%s over %ds, %d tick(s) at moderate or above (NWP-20261227-21)\n",
		h.window, heatTraceWords[h.start+1], heatTraceWords[h.peak+1], heatTraceWords[h.end+1], h.secs, h.hot)
	fmt.Fprint(conn, "OK\n")
}
