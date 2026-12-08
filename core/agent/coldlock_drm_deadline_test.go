package main

import (
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

// NWP-20261219-01 (moderator rulings R1, R2): the cold lock's drmparkpush has ONE total deadline of 10 s, from its
// request to the stop of its instance, through the real dispatch (coldLockDispatch, rwHeld=true -> runWorkerHeld).
// The worker is wfpSetup's virtual-clock fake init (worker_fast_poll_test.go), at the production 500 ms tick, and
// workerNow reads the same virtual clock, so these cases sleep for no real time. The deadline is wall time: the
// SlowInit case moves the clock inside the init calls, outside the poll's sleeps, and the RealClock case runs the whole
// dispatch on the real clock with init calls that block. The key cache is emptied first, as the teardown's deriveKeyForget leaves it. The give-up also
// removes the request and the RW lane's staged pass files, so no plaintext credential outlives the call.

// drmDeadlineFake extends the fake init: after a ctl.stop the service reads stopped (stopAfter samples later, or never
// when stopAfter < 0), and before it the service reads `before`.
type drmDeadlineFake struct {
	*wfpFake
	stops      []string
	postStop   int
	stopAt     time.Duration
	stopSample int
}

func drmDeadlineSetup(t *testing.T, answerAt time.Duration, before string, stopAfter int) *drmDeadlineFake {
	t.Helper()
	deriveKeyForget()
	f := &drmDeadlineFake{wfpFake: wfpSetup(t, 500*time.Millisecond, 0, 0, answerAt, "OK")}
	prevStop, prevState, prevNow := workerStop, workerState, workerNow
	t.Cleanup(func() { workerStop, workerState, workerNow = prevStop, prevState, prevNow })
	base := time.Now()
	workerNow = func() time.Time { return base.Add(f.now) }
	workerStop = func(svc string) {
		f.stops = append(f.stops, svc)
		f.stopAt = f.now
	}
	workerState = func(svc string) string {
		f.samples++
		if len(f.stops) == 0 {
			return before
		}
		f.postStop++
		if stopAfter >= 0 && f.postStop > stopAfter {
			return "stopped"
		}
		return "running"
	}
	// a staged pass file of this lane, one of the Cred lane, and the park: only the first may go
	for _, p := range []string{".pw.roamd.AbC123", ".pw.roamdcred.XyZ789", "drm-park/10/L1/a.lic"} {
		full := filepath.Join(f.dest, p)
		if err := os.MkdirAll(filepath.Dir(full), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("x\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return f
}

func drmDeadlineRun(t *testing.T, f *drmDeadlineFake) string {
	t.Helper()
	if laneFor("drmparkpush").svc != laneRW.svc {
		t.Fatal("control: drmparkpush does not run on the RW lane")
	}
	ch := make(chan string, 1)
	go func() { ch <- coldLockDispatch(f.dest, "drmparkpush", "drmdeadline-p", "pw", "10", "", true) }()
	select {
	case out := <-ch:
		return out
	case <-time.After(10 * time.Second):
		t.Fatal("coldLockDispatch(drmparkpush) did not return within 10 s of real time")
		return ""
	}
}

// drmDeadlineAfterGiveUp checks what every give-up must leave: the stop sent once, the whole op inside 10 s of the
// virtual clock, the request and this lane's staged pass file gone, the Cred lane's file and the park kept.
func drmDeadlineAfterGiveUp(t *testing.T, f *drmDeadlineFake, out string) {
	t.Helper()
	if out != "ERR-TIMEOUT" {
		t.Fatalf("drmparkpush returned %q after %v; the total deadline is 10 s", out, f.now)
	}
	if f.now > 10*time.Second {
		t.Errorf("drmparkpush ended %v after its request, stop included; the total deadline is 10 s", f.now)
	}
	if len(f.stops) != 1 || f.stops[0] != laneRW.svc {
		t.Errorf("the give-up sent stops %v, want one ctl.stop for %s", f.stops, laneRW.svc)
	}
	if f.stopAt > drmParkPushGiveUp {
		t.Errorf("the stop was sent %v after the request, after the %v give-up", f.stopAt, drmParkPushGiveUp)
	}
	if _, err := os.Stat(filepath.Join(f.dest, laneRW.req)); !os.IsNotExist(err) {
		t.Errorf("the given-up request (it holds the passphrase) is still in the state dir")
	}
	if _, err := os.Stat(filepath.Join(f.dest, ".pw.roamd.AbC123")); !os.IsNotExist(err) {
		t.Errorf("a staged pass file of the RW lane outlived the given-up drmparkpush")
	}
	if _, err := os.Stat(filepath.Join(f.dest, ".pw.roamdcred.XyZ789")); err != nil {
		t.Errorf("the give-up removed the Cred lane's staged file: %v", err)
	}
	if _, err := os.Stat(filepath.Join(f.dest, "drm-park/10/L1/a.lic")); err != nil {
		t.Errorf("the give-up touched the park, which serves the resume: %v", err)
	}
}

// A worker that would answer at 11 s: the dispatch gives up at 9 s and stops it.
func TestDRMParkPushDeadline_LateAnswer(t *testing.T) {
	f := drmDeadlineSetup(t, 11*time.Second, "running", 0)
	drmDeadlineAfterGiveUp(t, f, drmDeadlineRun(t, f))
}

// A delayed start: init reads stopped and never runs the request (each lost-start check re-fires the start).
func TestDRMParkPushDeadline_DelayedStart(t *testing.T) {
	f := drmDeadlineSetup(t, time.Hour, "stopped", 0)
	drmDeadlineAfterGiveUp(t, f, drmDeadlineRun(t, f))
}

// A blocked instance that ignores the stop: the stop wait is bounded too, so the lock still completes inside 10 s.
func TestDRMParkPushDeadline_StopIgnored(t *testing.T) {
	f := drmDeadlineSetup(t, time.Hour, "running", -1)
	drmDeadlineAfterGiveUp(t, f, drmDeadlineRun(t, f))
	// the stop window is 1 s: a sample after each 500 ms tick, but the second tick ends at the deadline with no time
	// left for its sample
	if want := int((drmParkPushDeadline-drmParkPushGiveUp)/workerTick) - 1; f.postStop != want {
		t.Errorf("the stop wait took %d samples, want %d (the stop window by time)", f.postStop, want)
	}
}

// Control: an answer inside the deadline is returned as before, with no stop and nothing removed.
func TestDRMParkPushDeadline_AnswerInTime(t *testing.T) {
	f := drmDeadlineSetup(t, 5*time.Second, "running", 0)
	if out := drmDeadlineRun(t, f); out != "OK" {
		t.Fatalf("drmparkpush returned %q, want the worker's OK", out)
	}
	if len(f.stops) != 0 {
		t.Errorf("an answered drmparkpush sent stops %v", f.stops)
	}
	if _, err := os.Stat(filepath.Join(f.dest, ".pw.roamd.AbC123")); err != nil {
		t.Errorf("an answered op ran the give-up scrub: %v", err)
	}
}

// Control: another op keeps the old budgets (no total deadline, no stop, no scrub).
func TestDRMParkPushDeadline_OtherOpsUnchanged(t *testing.T) {
	now := time.Now()
	for _, op := range []string{"out", "in", "odrestore", "coldsweep"} {
		if workerDeadlineFor(op, now).set() {
			t.Errorf("a total deadline reached op %q", op)
		}
	}
	if !workerDeadlineFor("drmparkpush", now).set() {
		t.Error("control: drmparkpush has no total deadline")
	}
	if stopOnGiveUp("out") || stopOnGiveUp("in") || !stopOnGiveUp("odrestore") || !stopOnGiveUp("drmparkpush") {
		t.Error("stopOnGiveUp changed for an op other than drmparkpush")
	}
	dest := t.TempDir()
	p := filepath.Join(dest, ".pw.roamd.Keep01")
	if err := os.WriteFile(p, []byte("x\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	scrubGivenUpRequest(dest, laneRW, "odrestore")
	if _, err := os.Stat(p); err != nil {
		t.Errorf("the scrub ran for odrestore: %v", err)
	}
}

// RF-001: time spent OUTSIDE the poll's sleeps counts. The ctl.start takes 3 s of the clock (a slow setprop), as in
// the review's reproduction. A deadline that counted only the poll's sleeps gave up 3 s late and ended past 10 s.
func TestDRMParkPushDeadline_SlowStartCounts(t *testing.T) {
	f := drmDeadlineSetup(t, 11*time.Second, "running", 0)
	start := workerStart
	workerStart = func(svc string) { f.now += 3 * time.Second; start(svc) }
	drmDeadlineAfterGiveUp(t, f, drmDeadlineRun(t, f))
}

// RF-001 on the real clock, at a small scale: init calls that block (a ctl.start that takes 2 s, a ctl.stop and a
// getprop that never return) cannot hold the dispatch past its deadline. The poll sleeps for real.
func TestDRMParkPushDeadline_RealClockBlockedInit(t *testing.T) {
	f := drmDeadlineSetup(t, time.Hour, "running", -1)
	prevGiveUp, prevEnd, prevTick := drmParkPushGiveUp, drmParkPushDeadline, workerTick
	t.Cleanup(func() { drmParkPushGiveUp, drmParkPushDeadline, workerTick = prevGiveUp, prevEnd, prevTick })
	drmParkPushGiveUp, drmParkPushDeadline, workerTick = 300*time.Millisecond, 500*time.Millisecond, 50*time.Millisecond
	block := make(chan struct{})
	t.Cleanup(func() { close(block); waitLaneCtlDrained(t) })
	workerNow, workerSleep = time.Now, time.Sleep
	workerStart = func(string) {
		select {
		case <-block:
		case <-time.After(2 * time.Second):
		}
	}
	workerStop = func(string) { <-block }
	workerState = func(string) string { <-block; return "stopped" }
	began := time.Now()
	ch := make(chan string, 1)
	go func() { ch <- coldLockDispatch(f.dest, "drmparkpush", "drmdeadline-rc", "pw", "10", "", true) }()
	var out string
	select {
	case out = <-ch:
	case <-time.After(3 * time.Second):
		t.Fatal("coldLockDispatch(drmparkpush) did not return within 3 s of real time; its scaled deadline is 500 ms")
	}
	took := time.Since(began)
	if out != "ERR-TIMEOUT" {
		t.Fatalf("drmparkpush returned %q after %v, want ERR-TIMEOUT", out, took)
	}
	// the scaled deadline is 500 ms; 150 ms is room for the scheduler, well short of the 2 s start
	if took > drmParkPushDeadline+150*time.Millisecond {
		t.Errorf("drmparkpush took %v on the real clock; its total deadline is %v", took, drmParkPushDeadline)
	}
	if _, err := os.Stat(filepath.Join(f.dest, laneRW.req)); !os.IsNotExist(err) {
		t.Errorf("the given-up request (it holds the passphrase) is still in the state dir")
	}
	if _, err := os.Stat(filepath.Join(f.dest, ".pw.roamd.AbC123")); !os.IsNotExist(err) {
		t.Errorf("a staged pass file of the RW lane outlived the given-up drmparkpush")
	}
}

// waitLaneCtlDrained waits until no ctl call that a deadline left running is counted on the RW lane, so a later test
// does not meet a busy lane. The caller has already released whatever blocked the calls.
func waitLaneCtlDrained(t *testing.T) {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); laneCtlPending(laneRW.svc) != 0; {
		if time.Now().After(end) {
			t.Errorf("%d ctl call(s) on %s still counted 5 s after their release", laneCtlPending(laneRW.svc), laneRW.svc)
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// RF-003: a ctl.stop that a drmparkpush give-up left running must not land on the NEXT op's instance. The old stop
// blocks until it is released. Meanwhile the old service reads stopped (it ended by itself), so the abandoned guard
// alone would let the next op write its request and start roamd, and the late stop would then stop that instance.
// The next op must answer busy with no request written and no start sent; once the old stop has returned, the lane
// serves the next op again.
func TestDRMParkPushDeadline_LateStopNotNextRequest(t *testing.T) {
	f := drmDeadlineSetup(t, time.Hour, "running", -1)
	prevGiveUp, prevEnd, prevTick := drmParkPushGiveUp, drmParkPushDeadline, workerTick
	t.Cleanup(func() { drmParkPushGiveUp, drmParkPushDeadline, workerTick = prevGiveUp, prevEnd, prevTick })
	drmParkPushGiveUp, drmParkPushDeadline, workerTick = 100*time.Millisecond, 200*time.Millisecond, 20*time.Millisecond
	release := make(chan struct{})
	released := false
	t.Cleanup(func() {
		if !released {
			close(release)
		}
		waitLaneCtlDrained(t)
	})
	var mu sync.Mutex
	starts, oldStopLanded, startsAtOldStop := 0, false, 0
	state := "running"
	workerNow, workerSleep = time.Now, time.Sleep
	workerStart = func(string) {
		mu.Lock()
		starts++
		mu.Unlock()
	}
	workerStop = func(string) {
		<-release
		mu.Lock()
		oldStopLanded, startsAtOldStop = true, starts
		mu.Unlock()
	}
	workerState = func(string) string {
		mu.Lock()
		defer mu.Unlock()
		return state
	}
	if out := drmDeadlineRun(t, f); out != "ERR-TIMEOUT" {
		t.Fatalf("the first drmparkpush returned %q, want ERR-TIMEOUT", out)
	}
	if laneCtlPending(laneRW.svc) == 0 {
		t.Fatal("control: the blocked ctl.stop is not counted after the give-up")
	}
	mu.Lock()
	state, startsBefore := "stopped", starts // the old instance ended by itself; its ctl.stop has not returned
	mu.Unlock()
	req := filepath.Join(f.dest, laneRW.req)
	if out := runWorkerHeld(laneRW, f.dest, "coldsweep", "", "", "10", "", "", "", "", nil); out != workerBusy {
		t.Errorf("the next op returned %q while the old ctl.stop was still running, want %s", out, workerBusy)
	}
	mu.Lock()
	startsAfter := starts
	mu.Unlock()
	if startsAfter != startsBefore {
		t.Errorf("the next op sent %d ctl.start(s) while the old ctl.stop was still running; that stop would stop its instance", startsAfter-startsBefore)
	}
	if _, err := os.Stat(req); !os.IsNotExist(err) {
		t.Errorf("the next op wrote its request while the old ctl.stop was still running")
	}
	close(release)
	released = true
	waitLaneCtlDrained(t)
	mu.Lock()
	landed, at := oldStopLanded, startsAtOldStop
	mu.Unlock()
	if !landed || at != startsBefore {
		t.Errorf("the old ctl.stop landed=%v after %d start(s), want it to land before any start of the next op (%d)", landed, at, startsBefore)
	}
	// control: with the old stop returned the lane is no longer refused for it; the next op starts its worker
	ch := make(chan string, 1)
	go func() { ch <- runWorkerHeld(laneRW, f.dest, "coldsweep", "", "", "10", "", "", "", "", nil) }()
	deadline := time.After(5 * time.Second)
	for {
		mu.Lock()
		n := starts
		mu.Unlock()
		if n > startsBefore {
			break
		}
		select {
		case <-deadline:
			t.Fatal("control: the op after the old stop returned never started its worker")
		case <-time.After(5 * time.Millisecond):
		}
	}
	if err := writeAtomic(filepath.Join(f.dest, laneRW.res)+".tmp", filepath.Join(f.dest, laneRW.res), []byte("OK\n")); err != nil {
		t.Fatal(err)
	}
	select {
	case out := <-ch:
		if out != "OK" {
			t.Errorf("control: the op after the old stop returned %q, want OK", out)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("control: the op after the old stop returned did not return")
	}
}

// RF-004: a ctl call that its deadline stops before it begins is not counted. initCallBy runs nothing for a deadline
// that has passed, so a count taken for it had no call to remove it, and every later RW op answered busy until the
// daemon restarted.
func TestDRMParkPushDeadline_ExpiredCtlCallNotCounted(t *testing.T) {
	before := laneCtlPending(laneRW.svc)
	var mu sync.Mutex
	ran := false
	if laneCtlBy(time.Now().Add(-time.Second), laneRW.svc, "worker-stop", func() { mu.Lock(); ran = true; mu.Unlock() }) {
		t.Error("laneCtlBy reported an expired call as returned")
	}
	time.Sleep(20 * time.Millisecond) // a call that was started late would run in this time
	mu.Lock()
	defer mu.Unlock()
	if ran {
		t.Error("laneCtlBy ran a call after its deadline had passed")
	}
	if n := laneCtlPending(laneRW.svc); n != before {
		t.Errorf("an expired ctl call left %d count(s) on %s with no call running", n-before, laneRW.svc)
	}
}

// RF-004 through the dispatch: the scheduler loses 2 s at 8 s of the clock, so the give-up comes after the stop's end
// and the ctl.stop is never sent. Nothing may stay counted: once the worker reads stopped, the next RW op runs.
func TestDRMParkPushDeadline_ExpiryDuringDispatch(t *testing.T) {
	f := drmDeadlineSetup(t, 11*time.Second, "running", 0)
	before := laneCtlPending(laneRW.svc)
	jumped := false
	workerState = func(string) string {
		f.samples++
		if !jumped && f.now >= 8*time.Second {
			jumped = true
			f.now += 2 * time.Second
		}
		return "running"
	}
	if out := drmDeadlineRun(t, f); out != "ERR-TIMEOUT" {
		t.Fatalf("drmparkpush returned %q after %v, want ERR-TIMEOUT", out, f.now)
	}
	if !jumped {
		t.Fatal("control: the clock never reached 8 s, so the stop window was not lost")
	}
	if len(f.stops) != 0 {
		t.Fatalf("control: a ctl.stop was sent (%v); this case needs the stop window lost", f.stops)
	}
	if n := laneCtlPending(laneRW.svc); n != before {
		t.Errorf("the give-up left %d ctl call(s) counted on %s with no call running", n-before, laneRW.svc)
	}
	// the old instance ends by itself; the next op must run, not answer busy
	workerState = func(string) string { f.samples++; return "stopped" }
	f.started, f.answered, f.answerAt = false, false, f.now+time.Second
	ch := make(chan string, 1)
	go func() { ch <- runWorkerHeld(laneRW, f.dest, "coldsweep", "", "", "10", "", "", "", "", nil) }()
	select {
	case out := <-ch:
		if out != "OK" {
			t.Errorf("the next op after the expired stop returned %q with the worker stopped, want OK", out)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("the next op after the expired stop did not return within 10 s of real time")
	}
}
