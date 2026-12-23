package main

import (
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// NWP-20261109-04 (Q183 option (c)): a cold lock that holds the RW slot while an RW op this daemon abandoned still
// runs waits for that instance, bounded and revocable, and says so in COLD-LOCK-STATUS. Before it, every RW step of
// the lock (btpark first) answered busy and the lock committed with the session's Bluetooth bonds and location live.
//
// Driven through clwSetup's seams. workerState is swapped for a script of answers about the RW lane's instance;
// abandonedOp through resetAbandoned, as worker_abandoned_test.go does.

// claState is the fake init's view of the RW lane's instance.
type claState struct {
	calls atomic.Int64
	done  atomic.Bool // set by cleanup: from then on the instance reads stopped, so no wait outlives the test
	mu    sync.Mutex
	// script answers the nth (1-based) sample of the RW lane.
	script func(n int64) string
	// waitForSeen records any non-empty coldLockWaitFor the fake saw while it was being asked.
	waitForSeen atomic.Bool
}

func (c *claState) setScript(f func(n int64) string) {
	c.mu.Lock()
	c.script = f
	c.mu.Unlock()
}

func claRunning(int64) string { return "running" }
func claStopped(int64) string { return "stopped" }

// claSetup plants the abandoned op (op == "" records none), a scripted workerState and short bound/poll, on top of
// clwSetup. Restores are registered BEFORE clwSetup so they run after its cleanup has waited out the teardown; the
// "now stopped" switch is registered after it, so it runs first and ends any wait still in progress.
func claSetup(t *testing.T, op string, script func(n int64) string, bound time.Duration) (string, *clwRecorder, *claState) {
	t.Helper()
	prevState, prevBound, prevPoll := workerState, coldLockAbandonedBound, coldLockAbandonedPoll
	t.Cleanup(func() {
		workerState, coldLockAbandonedBound, coldLockAbandonedPoll = prevState, prevBound, prevPoll
		coldLockWaitFor.Store("")
		coldLockWaitSince.Store(0)
		coldLockWaitUntil.Store(0)
		setRWHolder("")
	})
	if op == "" {
		resetAbandoned(t, nil)
	} else {
		resetAbandoned(t, map[string]string{laneRW.svc: op})
	}
	st := &claState{script: script}
	workerState = func(svc string) string {
		if svc != laneRW.svc {
			return "stopped"
		}
		n := st.calls.Add(1)
		if s, _ := coldLockWaitFor.Load().(string); s != "" {
			st.waitForSeen.Store(true)
		}
		if st.done.Load() {
			return "stopped"
		}
		st.mu.Lock()
		f := st.script
		st.mu.Unlock()
		return f(n)
	}
	coldLockAbandonedBound = bound
	coldLockAbandonedPoll = 50 * time.Millisecond
	dest, rec, _ := clwSetup(t)
	t.Cleanup(func() { st.done.Store(true) })
	return dest, rec, st
}

// claBtparkAt makes the recorder note, when btpark is dispatched, how many samples workerState had answered.
func claBtparkAt(rec *clwRecorder, st *claState) *atomic.Int64 {
	at := &atomic.Int64{}
	at.Store(-1)
	rec.ret = func(op string, nth int) string {
		if op == "btpark" {
			at.Store(st.calls.Load())
		}
		return ""
	}
	return at
}

func claCount(rec *clwRecorder, op string) int {
	n := 0
	for _, o := range rec.ops() {
		if o == op {
			n++
		}
	}
	return n
}

// A1. The abandoned seal stops after three polls: the lock waits for it, says so, and only then runs btpark.
func TestColdLockAbandonedWaitsForTheOldOpThenParks(t *testing.T) {
	dest, rec, st := claSetup(t, "out", func(n int64) string {
		if n <= 4 { // the first sample and three polls
			return "running"
		}
		return "stopped"
	}, 3*time.Second)
	at := claBtparkAt(rec, st)
	t0 := time.Now()
	clwLock(t, dest, 0)
	if !clwWaitFor(2*time.Second, func() bool { return st.calls.Load() >= 2 }) {
		t.Fatal("the teardown never re-sampled the abandoned instance -- it did not wait for it")
	}
	got := coldLockStatusLine(time.Now())
	if f := strings.Fields(got); len(f) != 4 || f[0] != "WAITING" || f[1] != "out" {
		t.Errorf("during the wait COLD-LOCK-STATUS = %q, want WAITING out <secs> <left>", got)
	} else if left, err := strconv.ParseInt(f[3], 10, 64); err != nil || left <= 0 || left > 3 {
		t.Errorf("during the wait COLD-LOCK-STATUS = %q: <left> must be 1..3 s of the 3 s bound", got)
	}
	if !clwWaitFor(2*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the lock never finished")
	}
	if u := coldLockWaitUntil.Load(); u != 0 {
		t.Errorf("after the lock coldLockWaitUntil = %d, want 0: a later queue wait would show this wait's bound", u)
	}
	if el := time.Since(t0); el > 1500*time.Millisecond {
		t.Errorf("the lock took %v, though the old op stopped after ~200ms: a stopped instance did not end the wait", el)
	}
	if n := at.Load(); n < 5 {
		t.Errorf("btpark was dispatched after %d sample(s); the first that read stopped was the 5th -- it ran while the old op still held the lane", n)
	}
	if n := claCount(rec, "btpark"); n != 1 {
		t.Errorf("btpark dispatched %d time(s), want 1", n)
	}
	if !clwExists(dest, ".coldlock") {
		t.Error(".coldlock was not written: the lock did not commit")
	}
	if n := len(laneRW.slot); n != 0 {
		t.Errorf("len(RW slot) = %d after the lock, want 0", n)
	}
	if got := coldLockStatusLine(time.Now()); got != "NONE" {
		t.Errorf("after the lock COLD-LOCK-STATUS = %q, want NONE", got)
	}
}

// A2. The old op never stops: the lock waits out the bound, then locks as before the wait.
func TestColdLockAbandonedLocksAtTheBound(t *testing.T) {
	dest, rec, _ := claSetup(t, "out", claRunning, 300*time.Millisecond)
	t0 := time.Now()
	clwLock(t, dest, 0)
	if !clwWaitFor(3*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the lock never finished: the bound did not end the wait")
	}
	if el := time.Since(t0); el < 300*time.Millisecond {
		t.Errorf("the lock finished after %v, before the 300ms bound: it did not wait for the abandoned op", el)
	}
	if n := claCount(rec, "btpark"); n != 1 {
		t.Errorf("btpark dispatched %d time(s), want 1", n)
	}
	if !clwExists(dest, ".coldlock") {
		t.Error(".coldlock was not written: a lock at the bound must commit")
	}
	if n := len(laneRW.slot); n != 0 {
		t.Errorf("len(RW slot) = %d after the lock, want 0", n)
	}
}

// A3. An unlock during the wait revokes an idle lock at once, touching nothing.
func TestColdLockAbandonedWaitIsRevokedByAnUnlock(t *testing.T) {
	dest, rec, st := claSetup(t, "out", claRunning, 3*time.Second)
	clwLock(t, dest, 1000) // an idle lock, decided at 1000
	if !clwWaitFor(2*time.Second, func() bool { return st.calls.Load() >= 2 }) {
		t.Fatal("the teardown never re-sampled the abandoned instance -- it did not wait for it")
	}
	lastPresentAt.Store(2000)
	ringColdLockBell(2000)
	if !clwWaitFor(time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the lock did not leave within 1s of the unlock -- the wait ignored the revoke")
	}
	if clwExists(dest, ".coldlock") {
		t.Error(".coldlock was written by a revoked lock")
	}
	if !clwExists(dest, ".roamsession") {
		t.Error(".roamsession was removed by a revoked lock -- the live session is no longer recorded")
	}
	if n := claCount(rec, "btpark"); n != 0 {
		t.Errorf("btpark dispatched %d time(s) by a revoked lock", n)
	}
	if n := rec.stopCount(); n != 0 {
		t.Errorf("mediad stopped %d time(s) by a revoked lock", n)
	}
	if n := len(laneRW.slot); n != 0 {
		t.Errorf("len(RW slot) = %d after the revoke, want 0", n)
	}
}

// A4. No abandoned op: the lock never asks init about the lane.
func TestColdLockAbandonedNoneTakesNoSample(t *testing.T) {
	dest, rec, st := claSetup(t, "", claRunning, 3*time.Second)
	clwLock(t, dest, 0)
	if !clwWaitFor(2*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the lock never finished")
	}
	if n := st.calls.Load(); n != 0 {
		t.Errorf("workerState sampled %d time(s) with no abandoned op recorded, want 0", n)
	}
	if n := claCount(rec, "btpark"); n != 1 || !clwExists(dest, ".coldlock") {
		t.Errorf("btpark=%d coldlock=%v; the lock must commit", n, clwExists(dest, ".coldlock"))
	}
}

// A5. The daemon-start marking has no plain token: the status line shows "-" as the op, with the bound's seconds left.
func TestColdLockAbandonedDaemonStartShowsADash(t *testing.T) {
	dest, _, st := claSetup(t, "(daemon start)", claRunning, 3*time.Second)
	clwLock(t, dest, 0)
	if !clwWaitFor(2*time.Second, func() bool { return st.calls.Load() >= 2 }) {
		t.Fatal("the teardown never re-sampled the abandoned instance -- it did not wait for it")
	}
	got := coldLockStatusLine(time.Now())
	if f := strings.Fields(got); len(f) != 4 || f[0] != "WAITING" || f[1] != "-" {
		t.Errorf("during the wait COLD-LOCK-STATUS = %q, want WAITING - <secs> <left>", got)
	}
	st.setScript(claStopped)
	if !clwWaitFor(2*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the lock never finished after the old op stopped")
	}
}

// A6. The abandoned op has already stopped: one sample, no wait, no WAITING line.
func TestColdLockAbandonedStoppedDoesNotWait(t *testing.T) {
	dest, rec, st := claSetup(t, "out", claStopped, 3*time.Second)
	var status atomic.Value
	status.Store("")
	rec.ret = func(op string, nth int) string {
		if op == "btpark" {
			status.Store(coldLockStatusLine(time.Now()))
		}
		return ""
	}
	clwLock(t, dest, 0)
	if !clwWaitFor(2*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the lock never finished")
	}
	if n := st.calls.Load(); n != 1 {
		t.Errorf("workerState sampled %d time(s), want 1", n)
	}
	if st.waitForSeen.Load() {
		t.Error("coldLockWaitFor was published although the abandoned op had stopped")
	}
	if s := status.Load().(string); strings.HasPrefix(s, "WAITING") {
		t.Errorf("at btpark COLD-LOCK-STATUS = %q, want no WAITING", s)
	}
	if n := claCount(rec, "btpark"); n != 1 || !clwExists(dest, ".coldlock") {
		t.Errorf("btpark=%d coldlock=%v; the lock must commit", n, clwExists(dest, ".coldlock"))
	}
}

// NWP-20261225-10 (Q183, "the cache drop re-runs once the lane frees"): a committed lock whose btpark, or the gate's
// DROP-CACHES, answered busy behind an abandoned RW op re-runs them, btpark then dropcaches, once that op ends and
// while .coldlock still names the uid. The re-runs go through the coldLockLateWorker seam, recorded by cllRec.

type cllCall struct{ op, name, pass, uid, seSecret string }

type cllRec struct {
	mu    sync.Mutex
	calls []cllCall
	count map[string]int
	// ret overrides the reply for the nth (1-based) call of an op; "" means the default ("OK", "OK EVICTED").
	ret func(op string, nth int) string
	log *liveStderr
}

func (r *cllRec) worker(dest, op, name, pass, uid, seSecret string, onProg func(string)) string {
	r.mu.Lock()
	r.calls = append(r.calls, cllCall{op, name, pass, uid, seSecret})
	r.count[op]++
	n, ret := r.count[op], r.ret
	r.mu.Unlock()
	if ret != nil {
		if v := ret(op, n); v != "" {
			return v
		}
	}
	if op == "dropcaches" {
		return "OK EVICTED"
	}
	return "OK"
}

func (r *cllRec) snapshot() []cllCall {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]cllCall(nil), r.calls...)
}

// cllPoisoned is set when a waiter outlived its test's cleanup. Its seams then stay installed and every later case
// in the process stops at its setup, so no case restores a seam under a waiter still reading it.
var cllPoisoned atomic.Bool

// cllSeams installs the late-step seams for dest, with bound as coldLockLateBound, and captures stderr. Its cleanup
// runs first: it ends the lock (removes .coldlock), lets the fake instance read stopped, waits at most 2 s for every
// waiter to end, and only then restores the seams.
func cllSeams(t *testing.T, dest string, st *claState, bound time.Duration) *cllRec {
	t.Helper()
	if cllPoisoned.Load() {
		t.Fatal("an earlier case left a late-step waiter running; nothing below would mean anything")
	}
	if n := coldLockLateActive.Load(); n != 0 {
		t.Fatalf("%d late-step waiter(s) already running", n)
	}
	rec := &cllRec{count: map[string]int{}}
	rec.log = captureStderrLive(t)
	prevWorker, prevBound := coldLockLateWorker, coldLockLateBound
	coldLockLateWorker, coldLockLateBound = rec.worker, bound
	coldLockLateStarts.Store(0)
	t.Cleanup(func() {
		os.Remove(filepath.Join(dest, ".coldlock"))
		st.done.Store(true)
		if !clwWaitFor(2*time.Second, func() bool { return coldLockLateActive.Load() == 0 }) {
			cllPoisoned.Store(true)
			t.Error("a late-step waiter outlived the test by 2s after the lock ended; its seams stay installed")
			return
		}
		coldLockLateWorker, coldLockLateBound = prevWorker, prevBound
		coldLockLateMu.Lock()
		coldLockLateByUID = map[string]*coldLockLateEntry{}
		coldLockLateMu.Unlock()
	})
	return rec
}

// cllDirect plants .coldlock for user 10, an abandoned "out" on the RW lane and a scripted workerState, without a
// teardown: for the cases that start at coldLockLateStep or at DROP-CACHES.
func cllDirect(t *testing.T, script func(n int64) string) (string, *claState) {
	t.Helper()
	prevState, prevPoll := workerState, coldLockAbandonedPoll
	t.Cleanup(func() { workerState, coldLockAbandonedPoll = prevState, prevPoll })
	resetAbandoned(t, map[string]string{laneRW.svc: "out"})
	st := &claState{script: script}
	workerState = func(svc string) string {
		if svc != laneRW.svc {
			return "stopped"
		}
		n := st.calls.Add(1)
		if st.done.Load() {
			return "stopped"
		}
		st.mu.Lock()
		f := st.script
		st.mu.Unlock()
		return f(n)
	}
	coldLockAbandonedPoll = 50 * time.Millisecond
	dest := t.TempDir()
	if err := os.WriteFile(filepath.Join(dest, ".coldlock"), []byte("cll-direct\n10\n\n\n\n\n\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	return dest, st
}

// cllBusyLock commits a lock at the abandoned bound (the instance runs throughout) with btpark answering busy.
func cllBusyLock(t *testing.T, lateBound time.Duration) (string, *claState, *cllRec) {
	t.Helper()
	dest, rec, st := claSetup(t, "out", claRunning, 200*time.Millisecond)
	rec.ret = func(op string, nth int) string {
		if op == "btpark" {
			return workerBusy
		}
		return ""
	}
	late := cllSeams(t, dest, st, lateBound)
	clwLock(t, dest, 0)
	if !clwWaitFor(3*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the lock never finished")
	}
	if coldLockedUID(dest) != "10" {
		t.Fatal("control: the lock did not commit .coldlock for user 10")
	}
	return dest, st, late
}

// cllDropCaches sends DROP-CACHES for uid through the real dispatcher and returns the reply.
func cllDropCaches(t *testing.T, dest, uid string) string {
	t.Helper()
	return abortCommittedConn(t, dest, "DROP-CACHES\n"+uid+"\n")
}

func cllLine(op, tok string) string {
	return "[logind] cold-lock user 10: " + op + " re-run after the abandoned op ended: " + tok + " (Q183, NWP-20261225-10)"
}

// L-a. btpark busy at the lock, DROP-CACHES busy after it; the instance stops: btpark then dropcaches run once each,
// for user 10, and neither request carries a passphrase.
func TestColdLockAbandonedLateStepsRunOnceTheOpEnds(t *testing.T) {
	dest, st, late := cllBusyLock(t, 5*time.Second)
	if got := cllDropCaches(t, dest, "10"); got != "OK" {
		t.Fatalf("DROP-CACHES replied %q, want OK", got)
	}
	busy := "[logind] cold-lock dropcaches user 10: " + workerBusy
	if !clwWaitFor(time.Second, func() bool { return strings.Contains(late.log.String(), busy) }) {
		t.Fatalf("control: DROP-CACHES did not answer busy behind the abandoned op; log:\n%s", late.log.String())
	}
	if n := coldLockLateStarts.Load(); n != 1 {
		t.Errorf("%d late-step waiter(s) started for the busy btpark and DROP-CACHES, want 1", n)
	}
	time.Sleep(150 * time.Millisecond)
	if c := late.snapshot(); len(c) != 0 {
		t.Fatalf("a step re-ran while the abandoned op still ran: %+v", c)
	}
	st.setScript(claStopped)
	if !clwWaitFor(2*time.Second, func() bool { return coldLockLateActive.Load() == 0 }) {
		t.Fatal("the waiter did not end within 2s of the abandoned op stopping")
	}
	c := late.snapshot()
	if len(c) != 2 || c[0].op != "btpark" || c[1].op != "dropcaches" {
		t.Fatalf("re-run steps = %+v, want btpark then dropcaches, once each", c)
	}
	for _, x := range c {
		if x.uid != "10" || x.name != "x" || x.pass != "" || x.seSecret != "" {
			t.Errorf("%s re-ran with uid=%q name=%q pass=%q seSecret=%q, want uid 10, name x, no passphrase, no secret",
				x.op, x.uid, x.name, x.pass, x.seSecret)
		}
	}
	clwWaitFor(time.Second, func() bool { return strings.Contains(late.log.String(), "OK EVICTED") })
	log := late.log.String()
	for _, want := range []string{cllLine("btpark", "OK"), cllLine("dropcaches", "OK"), "[logind] cold-lock dropcaches user 10: OK EVICTED"} {
		if !strings.Contains(log, want) {
			t.Errorf("missing log line %q; log:\n%s", want, log)
		}
	}
}

// L-b. A resume removes .coldlock while the abandoned op still runs: the waiter says so and nothing re-runs.
func TestColdLockAbandonedLateStepsStopWhenTheLockEnds(t *testing.T) {
	dest, st, late := cllBusyLock(t, 700*time.Millisecond)
	os.Remove(filepath.Join(dest, ".coldlock"))
	ended := "[logind] cold-lock user 10: the lock ended before the abandoned op did -- nothing re-run (Q183, NWP-20261225-10)"
	if !clwWaitFor(300*time.Millisecond, func() bool { return strings.Contains(late.log.String(), ended) }) {
		t.Errorf("no ended-lock line within 300ms of .coldlock going; log:\n%s", late.log.String())
	}
	st.setScript(claStopped)
	clwWaitFor(time.Second, func() bool { return coldLockLateActive.Load() == 0 })
	if c := late.snapshot(); len(c) != 0 {
		t.Errorf("steps re-ran after the lock ended: %+v", c)
	}
}

// L-c. btpark answers OK at the lock: no waiter.
func TestColdLockAbandonedLateStepsNoWaiterWhenBtparkRan(t *testing.T) {
	dest, rec, st := claSetup(t, "out", claRunning, 200*time.Millisecond)
	late := cllSeams(t, dest, st, 5*time.Second)
	sessionMu.Lock() // a waiter started by mistake cannot run anything, so the count below is what it is judged on
	defer sessionMu.Unlock()
	clwLock(t, dest, 0)
	if !clwWaitFor(3*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the lock never finished")
	}
	if n := claCount(rec, "btpark"); n != 1 || coldLockedUID(dest) != "10" {
		t.Fatalf("control: btpark=%d coldlock=%q; the lock must commit", n, coldLockedUID(dest))
	}
	if n := coldLockLateStarts.Load(); n != 0 {
		t.Errorf("%d late-step waiter(s) started although btpark answered OK", n)
	}
	if c := late.snapshot(); len(c) != 0 {
		t.Errorf("steps re-ran: %+v", c)
	}
}

// L-d. DROP-CACHES answered busy behind an abandoned op: dropcaches re-runs once the op stops, and its eviction line
// is logged.
func TestColdLockAbandonedLateDropCachesReRuns(t *testing.T) {
	dest, st := cllDirect(t, claRunning)
	late := cllSeams(t, dest, st, 5*time.Second)
	if got := cllDropCaches(t, dest, "10"); got != "OK" {
		t.Fatalf("DROP-CACHES replied %q, want OK", got)
	}
	busy := "[logind] cold-lock dropcaches user 10: " + workerBusy
	if !clwWaitFor(time.Second, func() bool { return strings.Contains(late.log.String(), busy) }) {
		t.Fatalf("control: DROP-CACHES did not answer busy; log:\n%s", late.log.String())
	}
	st.setScript(claStopped)
	if !clwWaitFor(2*time.Second, func() bool { return coldLockLateActive.Load() == 0 }) {
		t.Fatal("the waiter did not end within 2s of the abandoned op stopping")
	}
	if c := late.snapshot(); len(c) != 1 || c[0].op != "dropcaches" || c[0].uid != "10" {
		t.Fatalf("re-run steps = %+v, want one dropcaches for user 10", c)
	}
	clwWaitFor(time.Second, func() bool { return strings.Contains(late.log.String(), "OK EVICTED") })
	log := late.log.String()
	for _, want := range []string{cllLine("dropcaches", "OK"), "[logind] cold-lock dropcaches user 10: OK EVICTED"} {
		if !strings.Contains(log, want) {
			t.Errorf("missing log line %q; log:\n%s", want, log)
		}
	}
}

// L-e. The bound passes with the abandoned op still running: nothing re-runs, and the bound line is logged.
func TestColdLockAbandonedLateStepsStopAtTheBound(t *testing.T) {
	_, _, late := cllBusyLock(t, 300*time.Millisecond)
	bound := "[logind] cold-lock user 10: the abandoned op still ran after 300ms -- nothing re-run (Q183, NWP-20261225-10)"
	if !clwWaitFor(2*time.Second, func() bool { return strings.Contains(late.log.String(), bound) }) {
		t.Errorf("no bound line within 2s of a 300ms bound; log:\n%s", late.log.String())
	}
	if c := late.snapshot(); len(c) != 0 {
		t.Errorf("steps re-ran while the abandoned op still ran: %+v", c)
	}
}

// L-f. A second busy step for the same uid starts no second waiter.
func TestColdLockAbandonedLateStepsOneWaiterPerUID(t *testing.T) {
	dest, st := cllDirect(t, claRunning)
	late := cllSeams(t, dest, st, 5*time.Second)
	coldLockLateStep(dest, "10", "btpark")
	coldLockLateStep(dest, "10", "dropcaches")
	coldLockLateStep(dest, "10", "btpark")
	if n := coldLockLateStarts.Load(); n != 1 {
		t.Errorf("%d waiters started for three busy steps of user 10, want 1", n)
	}
	st.setScript(claStopped)
	clwWaitFor(2*time.Second, func() bool { return coldLockLateActive.Load() == 0 })
	if c := late.snapshot(); len(c) != 2 || c[0].op != "btpark" || c[1].op != "dropcaches" {
		t.Errorf("re-run steps = %+v, want btpark then dropcaches, once each", c)
	}
}

// L-g. The instance stops while sessionMu is held: nothing runs. The lock then ends and sessionMu is released:
// nothing runs either.
func TestColdLockAbandonedLateStepsWaitForSessionMu(t *testing.T) {
	dest, st := cllDirect(t, claRunning)
	late := cllSeams(t, dest, st, 5*time.Second)
	sessionMu.Lock()
	locked := true
	defer func() {
		if locked {
			sessionMu.Unlock()
		}
	}()
	coldLockLateStep(dest, "10", "btpark")
	st.setScript(claStopped)
	after := st.calls.Load()
	if !clwWaitFor(2*time.Second, func() bool { return st.calls.Load() >= after+3 }) {
		t.Fatal("the waiter did not poll the stopped instance")
	}
	if c := late.snapshot(); len(c) != 0 {
		t.Errorf("steps ran while sessionMu was held: %+v", c)
	}
	os.Remove(filepath.Join(dest, ".coldlock"))
	locked = false
	sessionMu.Unlock()
	if !clwWaitFor(2*time.Second, func() bool { return coldLockLateActive.Load() == 0 }) {
		t.Error("the waiter did not end within 2s of the lock ending")
	}
	if c := late.snapshot(); len(c) != 0 {
		t.Errorf("steps ran after the lock ended: %+v", c)
	}
}

// L-h. A re-run that answers busy again is retried by the same waiter, and dropcaches waits for btpark.
func TestColdLockAbandonedLateStepsRetryABusyReRun(t *testing.T) {
	dest, st := cllDirect(t, claStopped)
	late := cllSeams(t, dest, st, 5*time.Second)
	late.ret = func(op string, nth int) string {
		if op == "btpark" && nth == 1 {
			return workerBusy
		}
		return ""
	}
	coldLockLateStep(dest, "10", "btpark")
	coldLockLateStep(dest, "10", "dropcaches")
	if !clwWaitFor(2*time.Second, func() bool { return coldLockLateActive.Load() == 0 }) {
		t.Fatal("the waiter did not end")
	}
	c := late.snapshot()
	if len(c) != 3 || c[0].op != "btpark" || c[1].op != "btpark" || c[2].op != "dropcaches" {
		t.Errorf("re-run steps = %+v, want btpark (busy), btpark, dropcaches", c)
	}
}

// L-i. No abandoned op on the RW lane: a busy step is not this case, and no waiter starts.
func TestColdLockAbandonedLateStepsNeedAnAbandonedOp(t *testing.T) {
	dest, st := cllDirect(t, claRunning)
	resetAbandoned(t, nil)
	cllSeams(t, dest, st, 5*time.Second)
	coldLockLateStep(dest, "10", "btpark")
	if n := coldLockLateStarts.Load(); n != 0 {
		t.Errorf("%d waiter(s) started with no abandoned op recorded, want 0", n)
	}
}

// NWP-20270101-02 (Q183, "every step runs"): the waiter also re-runs locrelease, mdrelease, dtrelease and coldsweep
// when they answered busy behind the abandoned op, in the teardown's order: btpark, locrelease, mdrelease, dtrelease,
// coldsweep, dropcaches. Cases L-l..L-o are the task's L-h..L-k (L-h and L-i above were already taken).

var cllAllSix = []string{"btpark", "locrelease", "mdrelease", "dtrelease", "coldsweep", "dropcaches"}

// cllWantName is the name slot each late step sends: the teardown's "coldlock" token for the three releases, "x" for
// the rest.
func cllWantName(op string) string {
	switch op {
	case "locrelease", "mdrelease", "dtrelease":
		return "coldlock"
	}
	return "x"
}

func cllOps(c []cllCall) []string {
	ops := make([]string, len(c))
	for i, x := range c {
		ops[i] = x.op
	}
	return ops
}

// L-l (the task's L-h). All six steps registered in a scrambled order; the instance stops: each runs once, in the
// teardown's order, for user 10, with its own name and no passphrase.
func TestColdLockAbandonedLateAllSixInTeardownOrder(t *testing.T) {
	dest, st := cllDirect(t, claRunning)
	late := cllSeams(t, dest, st, 5*time.Second)
	for _, op := range []string{"dropcaches", "coldsweep", "dtrelease", "mdrelease", "locrelease", "btpark"} {
		coldLockLateStep(dest, "10", op)
	}
	if n := coldLockLateStarts.Load(); n != 1 {
		t.Errorf("%d waiter(s) started for six busy steps of user 10, want 1", n)
	}
	st.setScript(claStopped)
	if !clwWaitFor(2*time.Second, func() bool { return coldLockLateActive.Load() == 0 }) {
		t.Fatal("the waiter did not end within 2s of the abandoned op stopping")
	}
	c := late.snapshot()
	if got := strings.Join(cllOps(c), ","); got != strings.Join(cllAllSix, ",") {
		t.Fatalf("re-run steps = %s, want %s, once each", got, strings.Join(cllAllSix, ","))
	}
	for _, x := range c {
		if x.uid != "10" || x.pass != "" || x.seSecret != "" || x.name != cllWantName(x.op) {
			t.Errorf("%s re-ran with uid=%q name=%q pass=%q seSecret=%q, want uid 10, name %q, no passphrase, no secret",
				x.op, x.uid, x.name, x.pass, x.seSecret, cllWantName(x.op))
		}
	}
	clwWaitFor(time.Second, func() bool { return strings.Contains(late.log.String(), "OK EVICTED") })
	log := late.log.String()
	for _, op := range cllAllSix {
		if !strings.Contains(log, cllLine(op, "OK")) {
			t.Errorf("missing log line %q; log:\n%s", cllLine(op, "OK"), log)
		}
	}
}

// L-m (the task's L-i). locrelease answers busy on its first re-run: the pass stops there, and the next poll runs
// locrelease again and then the rest. No step runs again after its OK.
func TestColdLockAbandonedLateBusyStepStopsThePass(t *testing.T) {
	dest, st := cllDirect(t, claRunning)
	late := cllSeams(t, dest, st, 5*time.Second)
	coldLockAbandonedPoll = time.Second // the first pass is judged well before the next poll can run
	late.ret = func(op string, nth int) string {
		if op == "locrelease" && nth == 1 {
			return workerBusy
		}
		return ""
	}
	for _, op := range cllAllSix {
		coldLockLateStep(dest, "10", op)
	}
	st.setScript(claStopped)
	if !clwWaitFor(2500*time.Millisecond, func() bool { return len(late.snapshot()) >= 2 }) {
		t.Fatalf("the first pass did not reach locrelease; calls: %+v", late.snapshot())
	}
	time.Sleep(100 * time.Millisecond)
	if got := strings.Join(cllOps(late.snapshot()), ","); got != "btpark,locrelease" {
		t.Errorf("first pass = %s, want btpark,locrelease (busy) and nothing after it", got)
	}
	if !clwWaitFor(3*time.Second, func() bool { return coldLockLateActive.Load() == 0 }) {
		t.Fatal("the waiter did not end")
	}
	want := "btpark,locrelease,locrelease,mdrelease,dtrelease,coldsweep,dropcaches"
	if got := strings.Join(cllOps(late.snapshot()), ","); got != want {
		t.Errorf("re-run steps = %s, want %s", got, want)
	}
}

// L-n (the task's L-j). Each of the four teardown call sites registers its op when it answered busy behind an
// abandoned RW op, and starts no waiter when it answered OK.
func TestColdLockAbandonedLateCallSitesRegister(t *testing.T) {
	prevW := coldLockWorker
	prevL, prevM, prevD := locGlobalsSupported, mobileDataSupported, devTogglesSupported
	t.Cleanup(func() {
		coldLockWorker = prevW
		locGlobalsSupported, mobileDataSupported, devTogglesSupported = prevL, prevM, prevD
	})
	locGlobalsSupported = func() bool { return true }
	mobileDataSupported = func() bool { return true }
	devTogglesSupported = func() bool { return true }
	sites := []struct {
		op   string
		call func(dest string)
	}{
		{"locrelease", func(dest string) { releaseLocAtLock(dest, "10") }},
		{"mdrelease", func(dest string) { releaseMobileDataAtLock(dest, "10") }},
		{"dtrelease", func(dest string) { releaseDevTogglesAtLock(dest, "10") }},
		{"coldsweep", func(dest string) { sweepMediaAtLock(dest, "x", "", "10") }},
	}
	for _, s := range sites {
		for _, reply := range []string{workerBusy, "OK"} {
			t.Run(s.op+"/"+reply, func(t *testing.T) {
				dest, st := cllDirect(t, claRunning)
				late := cllSeams(t, dest, st, 5*time.Second)
				asked := 0
				coldLockWorker = func(dest, op, name, pass, uid, se string, rwHeld bool) string {
					asked++
					return reply
				}
				s.call(dest)
				if asked != 1 {
					t.Fatalf("control: %s dispatched %d op(s), want 1", s.op, asked)
				}
				if reply == "OK" {
					if n := coldLockLateStarts.Load(); n != 0 {
						t.Errorf("%d waiter(s) started although %s answered OK", n, s.op)
					}
					return
				}
				if n := coldLockLateStarts.Load(); n != 1 {
					t.Errorf("%d waiter(s) started for a busy %s, want 1", n, s.op)
				}
				st.setScript(claStopped)
				if !clwWaitFor(2*time.Second, func() bool { return coldLockLateActive.Load() == 0 }) {
					t.Fatal("the waiter did not end within 2s of the abandoned op stopping")
				}
				c := late.snapshot()
				if len(c) != 1 || c[0].op != s.op || c[0].uid != "10" || c[0].pass != "" {
					t.Errorf("re-run steps = %+v, want one %s for user 10 with no passphrase", c, s.op)
				}
			})
		}
	}
}

// L-o (the task's L-k). An op outside the late list registers nothing and starts no waiter.
func TestColdLockAbandonedLateOtherOpIgnored(t *testing.T) {
	dest, st := cllDirect(t, claRunning)
	cllSeams(t, dest, st, 5*time.Second)
	coldLockLateStep(dest, "10", "kspark")
	if n := coldLockLateStarts.Load(); n != 0 {
		t.Errorf("%d waiter(s) started for kspark, want 0", n)
	}
	coldLockLateMu.Lock()
	_, pending := coldLockLateByUID["10"]
	coldLockLateMu.Unlock()
	if pending {
		t.Error("kspark left a pending entry for user 10")
	}
}
