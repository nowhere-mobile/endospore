package main

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"strings"
	"testing"
	"time"
)

// NWP-20261227-21: HEAT-TRACE, the thermal status over an Auto sweep or an after-gate restore -- one strictly-typed
// login.log line.

const heatTraceMark = "[logind] heat "

// heatTraceSend sends one HEAT-TRACE through the real dispatcher. body must end in "\n": evictConn never closes the
// client's write side, so a short body waits out the connection deadline.
func heatTraceSend(t *testing.T, body string) (reply, logged string) {
	t.Helper()
	d := t.TempDir()
	logged = captureStderr(t, func() {
		reply = evictConn(t, d, "HEAT-TRACE\n"+body)
	})
	return strings.TrimRight(reply, "\r\n"), logged
}

// heatTraceLines returns the marked lines of logged.
func heatTraceLines(logged string) []string {
	var lines []string
	for _, l := range strings.Split(logged, "\n") {
		if strings.Contains(l, heatTraceMark) {
			lines = append(lines, l)
		}
	}
	return lines
}

// heatTraceOne sends body and wants OK and exactly the one marked line want.
func heatTraceOne(t *testing.T, body, want string) {
	t.Helper()
	reply, logged := heatTraceSend(t, body)
	if reply != "OK" {
		t.Errorf("%q: reply %q, want OK", body, reply)
	}
	if lines := heatTraceLines(logged); len(lines) != 1 || lines[0] != want {
		t.Errorf("%q: logged %q, want exactly %q", body, lines, want)
	}
}

// Every window with every start / peak / end the peak rule allows, each logged once with its words.
func TestHeatTraceLogsEveryStatus(t *testing.T) {
	words := map[int]string{-1: "unknown", 0: "none", 1: "light", 2: "moderate", 3: "severe", 4: "critical",
		5: "emergency", 6: "shutdown"}
	n := 0
	for _, w := range []string{"sweep", "lander"} {
		for peak := -1; peak <= 6; peak++ {
			for start := -1; start <= peak; start++ {
				for end := -1; end <= peak; end++ {
					body := fmt.Sprintf("%s %d %d %d 42 7\n", w, start, peak, end)
					want := fmt.Sprintf("[logind] heat %s: thermal start=%s peak=%s end=%s over 42s, 7 tick(s) at moderate or above (NWP-20261227-21)",
						w, words[start], words[peak], words[end])
					heatTraceOne(t, body, want)
					n++
				}
			}
		}
	}
	if n != 2*204 {
		t.Fatalf("control: %d combinations, want %d", n, 2*204)
	}
}

func TestHeatTraceLogsBounds(t *testing.T) {
	for _, c := range []struct{ body, want string }{
		{"sweep 0 0 0 0 0\n", "[logind] heat sweep: thermal start=none peak=none end=none over 0s, 0 tick(s) at moderate or above (NWP-20261227-21)"},
		{"lander -1 -1 -1 86400 99999\n", "[logind] heat lander: thermal start=unknown peak=unknown end=unknown over 86400s, 99999 tick(s) at moderate or above (NWP-20261227-21)"},
		{"sweep 1 3 2 12 2\n", "[logind] heat sweep: thermal start=light peak=severe end=moderate over 12s, 2 tick(s) at moderate or above (NWP-20261227-21)"},
		{"lander -1 0 -1 10 0\n", "[logind] heat lander: thermal start=unknown peak=none end=unknown over 10s, 0 tick(s) at moderate or above (NWP-20261227-21)"},
	} {
		heatTraceOne(t, c.body, c.want)
	}
}

func TestHeatTraceRefusesBadLines(t *testing.T) {
	for _, body := range []string{
		"relay 1 2 1 5 1\n",      // a third window
		"Sweep 1 2 1 5 1\n",      // a window's case
		"sweep 1 7 1 5 1\n",      // status 7
		"sweep -2 2 1 5 1\n",     // status -2
		"sweep 1 2 -0 5 1\n",     // a sign other than the exact -1
		"sweep +1 2 1 5 1\n",     // a plus sign
		"sweep 01 2 1 5 1\n",     // two digits
		"sweep 3 2 1 5 1\n",      // the peak below the start
		"sweep 1 2 3 5 1\n",      // the peak below the end
		"sweep 0 -1 -1 5 1\n",    // a failed peak above a real start
		"sweep -1 -1 0 5 1\n",    // a failed peak above a real end
		"sweep 1 2 1 5\n",        // five fields
		"sweep 1 2 1 5 1 0\n",    // seven fields
		"sweep 1  2 1 5 1\n",     // a double space
		" sweep 1 2 1 5 1\n",     // a leading space
		"sweep 1 2 1 5 1 \n",     // a trailing space
		"sweep\t1 2 1 5 1\n",     // a tab
		"sweep 1 2 1 86401 1\n",  // secs over a day
		"sweep 1 2 1 -1 1\n",     // negative secs
		"sweep 1 2 1 5 100000\n", // hot of six digits
		"sweep 1 2 1 5 x\n",      // a letter
		"\n",                     // the empty line
	} {
		reply, logged := heatTraceSend(t, body)
		if reply != "ERR-ARG" {
			t.Errorf("%q: reply %q, want ERR-ARG", body, reply)
		}
		if lines := heatTraceLines(logged); len(lines) != 0 {
			t.Errorf("%q: a refused request logged %q", body, lines)
		}
	}
}

// A request cut short answers at once (the reader's EOF), never with a line, even when its text would parse.
// Direct call: through evictConn a short body waits out the connection deadline.
func TestHeatTraceRefusesATruncatedRequest(t *testing.T) {
	for _, body := range []string{"", "sweep 1 2 1 5 1", "lander -1 -1 -1 0 0"} {
		cli, srv := net.Pipe()
		got := make(chan string, 1)
		logged := captureStderr(t, func() {
			go func() { b, _ := io.ReadAll(cli); got <- string(b) }()
			handleHeatTrace(srv, bufio.NewReader(strings.NewReader(body)))
			srv.Close()
		})
		select {
		case reply := <-got:
			if strings.TrimRight(reply, "\r\n") != "ERR-ARG" {
				t.Errorf("%q: reply %q, want ERR-ARG", body, reply)
			}
		case <-time.After(3 * time.Second):
			t.Fatalf("%q: no reply within 3s", body)
		}
		cli.Close()
		if lines := heatTraceLines(logged); len(lines) != 0 {
			t.Errorf("%q: a truncated request logged %q", body, lines)
		}
	}
}

func TestHeatTraceIsConcurrentSafe(t *testing.T) {
	if !concurrentSafeCmd("HEAT-TRACE") {
		t.Fatal("HEAT-TRACE is serialised on sessionMu, which the materialises beside an Auto sweep hold for minutes")
	}
}
