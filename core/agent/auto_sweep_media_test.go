package main

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

// NWP-20261211-13: the Auto sweep's lease start and end log mediad's landed counter (media.landed), so a report
// answers whether a landing came before the lease (the gate then scans at once) or during it (NOWHERE-1936 holds it).
// Counts only: no path, no package, no profile.

// mediaSweepState is sweepState plus the media count and the wall start this slice's lines read.
func mediaSweepState(t *testing.T) {
	t.Helper()
	sweepState(t)
	pendingReapMu.Lock()
	pm, pw := autoSweepLandedAtStart, autoSweepBeganWall
	autoSweepLandedAtStart, autoSweepBeganWall = 0, time.Time{}
	pendingReapMu.Unlock()
	t.Cleanup(func() {
		pendingReapMu.Lock()
		autoSweepLandedAtStart, autoSweepBeganWall = pm, pw
		pendingReapMu.Unlock()
	})
}

// setLanded writes v as mediad's counter file under d; v == "" removes it.
func setLanded(t *testing.T, d, v string) {
	t.Helper()
	p := filepath.Join(d, mediaLandedFile)
	if v == "" {
		if err := os.Remove(p); err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
		return
	}
	if err := os.WriteFile(p, []byte(v), 0600); err != nil {
		t.Fatal(err)
	}
}

// sweepMediaRaw sends one AUTO-SWEEP verb and returns all it logged.
func sweepMediaRaw(t *testing.T, d, arg string) string {
	t.Helper()
	var reply string
	logged := captureStderr(t, func() { reply = evictConn(t, d, "AUTO-SWEEP\n"+arg+"\n") })
	if reply != "OK" {
		t.Fatalf("AUTO-SWEEP %s replied %q", arg, reply)
	}
	return logged
}

// mediaLines is the "auto sweep media:" lines of s. A7: each one has the fixed grammar and no path.
func mediaLines(t *testing.T, s string) []string {
	t.Helper()
	var out []string
	for _, l := range strings.Split(s, "\n") {
		if strings.Contains(l, "auto sweep media:") {
			if !mediaLineGrammar.MatchString(l) || strings.Contains(l, "/") {
				t.Fatalf("media line %q is not counts-only text of the fixed grammar", l)
			}
			out = append(out, l)
		}
	}
	return out
}

var mediaLineGrammar = regexp.MustCompile(`^\[logind\] auto sweep media: before=\d+( during=\d+( restarted)?)? \(NWP-\d{8}-\d{2}\)$`)

var sweepStartLine = regexp.MustCompile(`^\[logind\] auto sweep started \(1 running\): periodic seals held for up to .+ \(NWP-20261005-01\)$`)

func wantMedia(t *testing.T, step string, got []string, want ...string) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("%s: media lines %q, want %q", step, got, want)
	}
	for k := range want {
		if got[k] != want[k] {
			t.Fatalf("%s: media lines %q, want %q", step, got, want)
		}
	}
}

func mediaStart(n string) string {
	return "[logind] auto sweep media: before=" + n + " (NWP-20261211-13)"
}

func mediaEnd(tail string) string { return "[logind] auto sweep media: " + tail + " (NWP-20261211-13)" }

// A1: the lease start logs the counter once, after the unchanged started line.
func TestAutoSweepMediaStartLogsTheCount(t *testing.T) {
	mediaSweepState(t)
	d := t.TempDir()
	setLanded(t, d, "3\n")
	logged := sweepMediaRaw(t, d, "1")
	wantMedia(t, "start", mediaLines(t, logged), mediaStart("3"))
	sl := sweepLines(logged)
	if len(sl) != 1 || !sweepStartLine.MatchString(sl[0]) {
		t.Fatalf("the started line changed: %q", sl)
	}
	if strings.Index(logged, "auto sweep started") > strings.Index(logged, "auto sweep media:") {
		t.Fatalf("the media line came before the started line: %q", logged)
	}
	sweepMediaRaw(t, d, "0")
}

// A2: an absent, unreadable or negative counter is 0.
func TestAutoSweepMediaABadCounterIsZero(t *testing.T) {
	for _, v := range []string{"", "x\n", "-2\n"} {
		mediaSweepState(t)
		d := t.TempDir()
		setLanded(t, d, v)
		wantMedia(t, "start "+strings.TrimSpace(v), mediaLines(t, sweepMediaRaw(t, d, "1")), mediaStart("0"))
		sweepMediaRaw(t, d, "0")
	}
}

// A3: the end logs the landings since the start; the "ended after" line is unchanged.
func TestAutoSweepMediaEndLogsTheLandingsDuringIt(t *testing.T) {
	mediaSweepState(t)
	d := t.TempDir()
	setLanded(t, d, "3\n")
	sweepMediaRaw(t, d, "1")
	setLanded(t, d, "7\n")
	logged := sweepMediaRaw(t, d, "0")
	wantMedia(t, "end", mediaLines(t, logged), mediaEnd("before=3 during=4"))
	sl := sweepLines(logged)
	if len(sl) != 2 || !sweepEndLine.MatchString(sl[0]) {
		t.Fatalf("the end lines changed: %q", sl)
	}
}

// A4: a counter below the start means mediad began again: during is the end count, marked restarted.
func TestAutoSweepMediaARestartedCounterIsMarked(t *testing.T) {
	mediaSweepState(t)
	d := t.TempDir()
	setLanded(t, d, "5\n")
	sweepMediaRaw(t, d, "1")
	setLanded(t, d, "2\n")
	wantMedia(t, "end", mediaLines(t, sweepMediaRaw(t, d, "0")), mediaEnd("before=5 during=2 restarted"))
}

// A5: a joining start keeps the first count and logs none; only the last end logs.
func TestAutoSweepMediaOverlappingSweepsLogOnce(t *testing.T) {
	mediaSweepState(t)
	d := t.TempDir()
	setLanded(t, d, "3\n")
	wantMedia(t, "first start", mediaLines(t, sweepMediaRaw(t, d, "1")), mediaStart("3"))
	setLanded(t, d, "6\n")
	wantMedia(t, "joining start", mediaLines(t, sweepMediaRaw(t, d, "1")))
	setLanded(t, d, "8\n")
	wantMedia(t, "first end", mediaLines(t, sweepMediaRaw(t, d, "0")))
	setLanded(t, d, "9\n")
	wantMedia(t, "last end", mediaLines(t, sweepMediaRaw(t, d, "0")), mediaEnd("before=3 during=6"))
}

// A6: an END that arrives after a session boundary reset the sweep logs no media line.
func TestAutoSweepMediaLateEndAfterASessionResetLogsNone(t *testing.T) {
	mediaSweepState(t)
	d := t.TempDir()
	setLanded(t, d, "3\n")
	sweepMediaRaw(t, d, "1")
	resetOdWindow()
	setLanded(t, d, "4\n")
	logged := sweepMediaRaw(t, d, "0")
	wantMedia(t, "late end", mediaLines(t, logged))
	if !strings.Contains(logged, "auto sweep ended after 0s") {
		t.Fatalf("the late end did not log its ended line: %q", logged)
	}
}

// A7: every line the cases above can log is counts-only text of the fixed grammar.
func TestAutoSweepMediaLinesAreCountsOnly(t *testing.T) {
	mediaSweepState(t)
	d := t.TempDir()
	setLanded(t, d, "12\n")
	var all []string
	all = append(all, mediaLines(t, sweepMediaRaw(t, d, "1"))...)
	setLanded(t, d, "1\n")
	all = append(all, mediaLines(t, sweepMediaRaw(t, d, "0"))...)
	wantMedia(t, "both", all, mediaStart("12"), mediaEnd("before=12 during=1 restarted"))
}
