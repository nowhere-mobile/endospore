package main

// NWP-20261229-18: the evidence recorder of TestLogoffCutoff_AVerdictAfterARetryClaimedIsNotActedOn. Backlog row
// "`TestLogoffCutoff_AVerdictAfterARetryClaimedIsNotActedOn` fails the agent suite beside other lanes again, after its
// 2026-10 fix": the failing output was not kept, so which wait gave out was not known; the timeline then showed two causes, both fixed by
// NWP-20261224-66. The test and its stand-in roamd
// (cutoffWorkerTimed) mark what happens, and the test prints the timeline only when it fails. It holds op names, call
// numbers, gate keys, counts and milliseconds; it never holds a request's contents (roam.req's line 3 is the passphrase).

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// cutoffEvent is one mark: ms since the timeline started, and what happened.
type cutoffEvent struct {
	ms   int64
	what string
}

// cutoffTimeline records marks in the order they are made. A nil *cutoffTimeline records nothing.
type cutoffTimeline struct {
	mu     sync.Mutex
	start  time.Time
	events []cutoffEvent
}

func newCutoffTimeline() *cutoffTimeline { return &cutoffTimeline{start: time.Now()} }

// mark records one event. Pass only op names, call numbers, gate keys, counts and durations: never request contents.
func (tl *cutoffTimeline) mark(format string, args ...any) {
	if tl == nil {
		return
	}
	tl.mu.Lock()
	defer tl.mu.Unlock()
	if tl.start.IsZero() {
		tl.start = time.Now()
	}
	tl.events = append(tl.events, cutoffEvent{time.Since(tl.start).Milliseconds(), fmt.Sprintf(format, args...)})
}

// String is one line per event, `+<ms>ms <what>`, in record order.
func (tl *cutoffTimeline) String() string {
	if tl == nil {
		return ""
	}
	tl.mu.Lock()
	defer tl.mu.Unlock()
	var b strings.Builder
	for _, e := range tl.events {
		fmt.Fprintf(&b, "+%dms %s\n", e.ms, e.what)
	}
	return b.String()
}

// dumpTimelineIfFailed logs the timeline once, and only when tb has failed. Register it as a test's FIRST cleanup, so
// it runs last and also holds what the other cleanups (the stand-in's join) recorded.
func dumpTimelineIfFailed(tb interface {
	Failed() bool
	Logf(string, ...any)
}, tl *cutoffTimeline) {
	if !tb.Failed() {
		return
	}
	tb.Logf("cutoff timeline:\n%s", tl.String())
}

// cutoffSubcaseWorker seats the gated stand-in roamd as each subcase of TestLogoffCutoff_AVerdictAfterARetryClaimedIsNotActedOn
// does: the default answers overlaid with the case's, a gate on the stalled op's first hand-over and on the first
// cutoffwake, on the retry's own `out` (and, for the stuck case, on the retry's sweep), and the heartbeat until the stalled op is handed over.
func cutoffSubcaseWorker(t *testing.T, dest string, caseAnswers map[string]string, stall string, stuck bool, tl *cutoffTimeline) (ops func() []string, gate map[string]chan struct{}) {
	t.Helper()
	answers := map[string]string{"cutoff": "OK 3", "sweepmedia": "OK", "out": "OK", "cutoffwake": "WAKE OK 3"}
	for k, v := range caseAnswers {
		answers[k] = v
	}
	gate = map[string]chan struct{}{stall + "#1": make(chan struct{}), "cutoffwake#1": make(chan struct{})}
	retryOut := "out#1"
	if stall == "out" {
		retryOut = "out#2"
	}
	gate[retryOut] = make(chan struct{}) // the retry's seal: answered only once the test has stopped watching its state
	if stuck {
		gate["sweepmedia#2"] = make(chan struct{}) // the retry's sweep: the count is read after A's verdict, before the retry's
	}
	return cutoffWorkerTimed(t, dest, answers, nil, gate, stall, tl), gate
}

type fakeFailTB struct {
	failed bool
	logs   []string
}

func (f *fakeFailTB) Failed() bool { return f.failed }
func (f *fakeFailTB) Logf(format string, args ...any) {
	f.logs = append(f.logs, fmt.Sprintf(format, args...))
}

func TestCutoffTimeline_PrintsInOrder(t *testing.T) {
	tl := newCutoffTimeline()
	tl.mark("first %s#%d", "cutoff", 1)
	tl.mark("second")
	tl.mark("third %d", 3)
	lines := strings.Split(strings.TrimSuffix(tl.String(), "\n"), "\n")
	want := []string{"first cutoff#1", "second", "third 3"}
	if len(lines) != len(want) {
		t.Fatalf("String() has %d line(s), want %d:\n%s", len(lines), len(want), tl.String())
	}
	for i, l := range lines {
		ms, what, ok := strings.Cut(l, "ms ")
		if !ok || !strings.HasPrefix(ms, "+") {
			t.Fatalf("line %d %q has no +<ms>ms prefix", i+1, l)
		}
		if _, err := strconv.Atoi(ms[1:]); err != nil {
			t.Errorf("line %d %q: %q is not a number of ms", i+1, l, ms[1:])
		}
		if what != want[i] {
			t.Errorf("line %d is %q, want %q (record order)", i+1, what, want[i])
		}
	}
	var none *cutoffTimeline
	none.mark("nothing") // a nil timeline records nothing and does not panic
	if s := none.String(); s != "" {
		t.Errorf("a nil timeline printed %q", s)
	}
}

func TestCutoffTimeline_DumpsOnlyOnFailure(t *testing.T) {
	tl := newCutoffTimeline()
	tl.mark("handed out#1")
	pass := &fakeFailTB{}
	dumpTimelineIfFailed(pass, tl)
	if len(pass.logs) != 0 {
		t.Errorf("a passing test logged %q", pass.logs)
	}
	fail := &fakeFailTB{failed: true}
	dumpTimelineIfFailed(fail, tl)
	if len(fail.logs) != 1 {
		t.Fatalf("a failed test logged %d time(s), want once: %q", len(fail.logs), fail.logs)
	}
	if !strings.HasPrefix(fail.logs[0], "cutoff timeline:") || !strings.Contains(fail.logs[0], "handed out#1") {
		t.Errorf("a failed test logged %q, want the cutoff timeline", fail.logs[0])
	}
}

// The stand-in roamd records the subcase "late seal OK": its requests handed over, the heartbeat stopping at the stalled
// `out`, and `out`'s answer after its gate opens. Synthetic requests on a private state dir: no sign-out runs.
func TestCutoffTimeline_RecordsTheSubcase(t *testing.T) {
	tl := newCutoffTimeline()
	t.Cleanup(func() { dumpTimelineIfFailed(t, tl) })
	dest := t.TempDir()
	_, gate := cutoffSubcaseWorker(t, dest, map[string]string{"out": "OK"}, "out", false, tl)
	has := func(what string) bool { return strings.Contains("\n"+tl.String(), "ms "+what+"\n") }
	waitMark := func(what string) {
		t.Helper()
		deadline := time.Now().Add(15 * time.Second)
		for !has(what) {
			if time.Now().After(deadline) {
				t.Fatalf("the timeline never recorded %q:\n%s", what, tl.String())
			}
			time.Sleep(10 * time.Millisecond)
		}
	}
	for _, op := range []string{"cutoff", "sweepmedia", "out"} {
		// Seven lines, as runWorkerHeld writes them; line 3 (the passphrase) stays empty.
		if err := os.WriteFile(filepath.Join(dest, laneRW.req), []byte(op+"\n\n\n\n\n\n\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		if op == "out" { // the gate holds out#1's answer until the beat stop is seen, so the order is fixed
			waitMark("handed out#1")
		} else {
			waitMark("answered " + op + "#1")
		}
	}
	waitMark("beat stops at out")
	close(gate["out#1"])
	waitMark("answered out#1")
	var at []int
	lines := strings.Split(tl.String(), "\n")
	for _, what := range []string{"handed out#1", "beat stops at out", "answered out#1"} {
		i := -1
		for j, l := range lines {
			if strings.HasSuffix(l, "ms "+what) {
				i = j
				break
			}
		}
		if i < 0 {
			t.Fatalf("the timeline has no %q:\n%s", what, tl.String())
		}
		at = append(at, i)
	}
	if !(at[0] < at[1] && at[1] < at[2]) {
		t.Errorf("hand-over, beat stop and answer of out#1 are out of order:\n%s", tl.String())
	}
}
