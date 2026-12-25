package main

// NWP-20261217-18: the Wi-Fi recovery observer (wifi_recovery.go). Fake clock and injected runner: no test waits 60
// real seconds. Each test's cleanup ends the observation, releases every blocked runner and restores every hook.

import (
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/minio/minio-go/v7"
)

type wrWaiter struct {
	at time.Time
	ch chan time.Time
}

type wrClock struct {
	mu  sync.Mutex
	now time.Time
	w   []wrWaiter
}

func (c *wrClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *wrClock) After(d time.Duration) <-chan time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	ch := make(chan time.Time, 1)
	at := c.now.Add(d)
	if !at.After(c.now) {
		ch <- c.now
		return ch
	}
	c.w = append(c.w, wrWaiter{at, ch})
	return ch
}

// set moves the clock to t and fires every timer due by then.
func (c *wrClock) set(t time.Time) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = t
	keep := c.w[:0]
	for _, w := range c.w {
		if !w.at.After(t) {
			w.ch <- t
		} else {
			keep = append(keep, w)
		}
	}
	c.w = keep
}

type wrEvent struct {
	state string
	d     time.Duration
}

type wrSub struct{ since, until int64 }

type wrH struct {
	t      *testing.T
	clk    *wrClock
	events chan wrEvent
	o      *wifiRecObs
	wakeAt time.Time
	gate   string // the gate.log test file

	mu      sync.Mutex
	subs    []wrSub
	logs    []string
	reply   func(since, until int64) string
	block   chan struct{} // non-nil: the runner waits on it
	blocked bool          // the harness believes the current snapshot's runner blocks

	// NWP-20261228-23: every observation this test started and every guarded start's return. Touched only on the
	// test's own goroutine (the test body and its cleanup), so no lock. The cleanup ends and awaits each one.
	obs  []*wifiRecObs
	rets []chan struct{}
}

// wifiRecQuiesce ends the observation a sign-in in an earlier test may have left running and waits for its
// summary. An observation outlives its sign-in by up to wifiRecWindow (a real minute under the real clock) and
// writes login.log and gate.log lines when it ends, so a test that takes over a shared sink (gateLogTestFile) or
// the observer's state (wrSetup) calls this first: nothing an earlier test started writes into this test.
func wifiRecQuiesce(t testing.TB) {
	t.Helper()
	wifiRecMu.Lock()
	o := wifiRecCur
	if o != nil && !o.ended && !o.superseded {
		o.superseded = true
		close(o.stop)
	}
	wifiRecMu.Unlock()
	if o == nil {
		return
	}
	select {
	case <-o.done:
	case <-time.After(10 * time.Second):
		t.Fatal("a Wi-Fi recovery observation left by an earlier test did not end")
	}
}

// wrStuckClock never fires: an observation under it waits until it is stopped, like a real one inside its minute.
type wrStuckClock struct{}

func (wrStuckClock) Now() time.Time                       { return time.Unix(1_800_000_000, 0) }
func (wrStuckClock) After(time.Duration) <-chan time.Time { return nil }

// TestWifiRecoveryLeftoverStaysOutOfTheNextGateLog: a sign-in leaves its observation running; the next test that
// takes over gate.log must not receive that observation's summary lines when it ends. Seen in 2111's full go
// test: TestGateAlarmSilenceLog_RoamdRefusal read foreign wifi-recovery-* lines (passes 10/10 alone).
func TestWifiRecoveryLeftoverStaysOutOfTheNextGateLog(t *testing.T) {
	wifiRecQuiesce(t)
	prevClock, prevRun, prevLog, prevIdle := wifiRecClock, wifiRecRun, wifiRecLogf, wifiRecIdle
	restored := false
	restore := func() {
		if !restored {
			restored = true
			wifiRecClock, wifiRecRun, wifiRecLogf, wifiRecIdle = prevClock, prevRun, prevLog, prevIdle
		}
	}
	wifiRecClock = wrStuckClock{}
	wifiRecRun = func(string, int64, int64) string { return "ERR-LANE" }
	wifiRecLogf = func(string, ...any) {}
	wifiRecIdle = func(string, time.Duration) {}
	// The earlier test's sign-in. Started on its own goroutine and awaited by its registration, not by its return,
	// so this test cannot hang where a mutant runs the observation synchronously (test-wifi-recovery.sh M13). The
	// cleanup ends the observation, then waits for both its end and the start's return (NWP-20261228-23): nothing
	// this test started outlives it.
	dest := t.TempDir()
	var o *wifiRecObs
	ret := make(chan struct{})
	t.Cleanup(func() {
		restore()
		wifiRecMu.Lock()
		if o == nil {
			o = wifiRecCur
		}
		if o != nil && !o.ended && !o.superseded {
			o.superseded = true
			close(o.stop)
		}
		wifiRecMu.Unlock()
		deadline := time.Now().Add(5 * time.Second) // one bound for every wait below
		if o != nil {
			select {
			case <-o.done:
			case <-time.After(time.Until(deadline)):
				t.Error("cleanup: the leftover observation did not end")
			}
		}
		select {
		case <-ret:
		case <-time.After(time.Until(deadline)):
			t.Error("cleanup: wifiRecoveryStart did not return")
		}
	})
	go func() { wifiRecoveryStart(dest, "signin"); close(ret) }()
	for i := 0; ; i++ {
		wifiRecMu.Lock()
		o = wifiRecCur
		wifiRecMu.Unlock()
		if o != nil {
			break
		}
		if i == 500 {
			t.Fatal("the observation never registered")
		}
		time.Sleep(10 * time.Millisecond)
	}
	// The observation bound its hooks before it registered, so restoring the globals now cannot reach it.
	restore()
	p := gateLogTestFile(t) // the next test takes over gate.log
	wifiRecQuiesce(t)       // a later sign-in ends whatever is still running
	b, _ := os.ReadFile(p)
	if strings.Contains(string(b), "wifi-recovery-") {
		t.Fatalf("the next test's gate.log holds a leftover observation's lines:\n%s", b)
	}
}

func wrSetup(t *testing.T) *wrH {
	t.Helper()
	wifiRecQuiesce(t)
	h := &wrH{t: t, clk: &wrClock{now: time.Unix(1_800_000_000, 0)}, events: make(chan wrEvent, 4096)}
	h.gate = gateLogTestFile(t)
	prevClock, prevRun, prevLog, prevIdle := wifiRecClock, wifiRecRun, wifiRecLogf, wifiRecIdle
	wifiRecMu.Lock()
	prevCur, prevOps, prevHeld, prevOff := wifiRecCur, wifiRecOps, wifiRecHeld, wifiRecSwitchOfferedGen
	wifiRecCur, wifiRecOps, wifiRecHeld = nil, 0, 0
	inflight := wifiRecInFlight
	wifiRecMu.Unlock()
	if inflight {
		t.Fatal("a snapshot runner from an earlier test is still in flight")
	}
	wifiRecClock = h.clk
	wifiRecRun = func(dest string, since, until int64) string {
		h.mu.Lock()
		h.subs = append(h.subs, wrSub{since, until})
		rep, blk := h.reply, h.block
		h.mu.Unlock()
		if blk != nil {
			<-blk
		}
		if rep != nil {
			return rep(since, until)
		}
		return "ERR-LANE"
	}
	wifiRecLogf = func(format string, a ...any) {
		h.mu.Lock()
		h.logs = append(h.logs, fmt.Sprintf(format, a...))
		h.mu.Unlock()
	}
	wifiRecIdle = func(state string, d time.Duration) { h.events <- wrEvent{state, d} }
	// The cleanup runs before gateLogTestFile's (LIFO): gateLogPath still names this test's gate.log while it waits,
	// and the TempDir holding it is removed only after every observation this test started has ended.
	t.Cleanup(func() {
		h.cur() // whatever is current, a start that timed out included
		wifiRecMu.Lock()
		for _, o := range h.obs {
			if !o.ended && !o.superseded {
				o.superseded = true
				close(o.stop)
			}
		}
		wifiRecMu.Unlock()
		h.mu.Lock()
		if h.block != nil {
			close(h.block)
			h.block = nil
		}
		h.mu.Unlock()
		deadline := time.Now().Add(5 * time.Second) // one bound for every wait below
		ended := true
		for i, o := range h.obs {
			select {
			case <-o.done:
			case <-time.After(time.Until(deadline)):
				t.Errorf("cleanup: observation %d (%s) did not end", i+1, o.label)
				ended = false
			}
		}
		for i, ret := range h.rets {
			select {
			case <-ret:
			case <-time.After(time.Until(deadline)):
				t.Errorf("cleanup: start %d did not return", i+1)
			}
		}
		busy := true
		for i := 0; i < 500; i++ {
			wifiRecMu.Lock()
			busy = wifiRecInFlight
			wifiRecMu.Unlock()
			if !busy {
				break
			}
			time.Sleep(10 * time.Millisecond)
		}
		if busy {
			t.Error("cleanup: a snapshot runner was still in flight after 5s")
		}
		// One gate.log status line per observation: every summary landed in this test's file before it goes.
		if ended {
			b, err := os.ReadFile(h.gate)
			if err != nil && !os.IsNotExist(err) {
				t.Errorf("cleanup: read gate.log: %v", err)
			}
			if n := strings.Count(string(b), " wifi-recovery-status "); n != len(h.obs) {
				t.Errorf("cleanup: gate.log holds %d wifi-recovery-status line(s) for %d observation(s):\n%s", n, len(h.obs), b)
			}
		}
		wifiRecClock, wifiRecRun, wifiRecLogf, wifiRecIdle = prevClock, prevRun, prevLog, prevIdle
		wifiRecMu.Lock()
		wifiRecCur, wifiRecOps, wifiRecHeld, wifiRecSwitchOfferedGen = prevCur, prevOps, prevHeld, prevOff
		wifiRecMu.Unlock()
	})
	return h
}

// cur reads wifiRecCur and tracks it: the cleanup ends and awaits every observation a test has seen.
func (h *wrH) cur() *wifiRecObs {
	wifiRecMu.Lock()
	o := wifiRecCur
	wifiRecMu.Unlock()
	if o == nil {
		return nil
	}
	for _, x := range h.obs {
		if x == o {
			return o
		}
	}
	h.obs = append(h.obs, o)
	return o
}

// guard runs a call that may start an observation on its own goroutine and fails the test when it does not return
// within 2 s: a mutant that runs the observer on the caller's path fails here instead of hanging the binary to go
// test's timeout, which runs no cleanup. Either way the observation it started is tracked; the cleanup awaits both.
func (h *wrH) guard(what string, call func()) {
	h.t.Helper()
	ret := make(chan struct{})
	h.rets = append(h.rets, ret)
	go func() { call(); close(ret) }()
	select {
	case <-ret:
		h.cur()
	case <-time.After(2 * time.Second):
		h.cur()
		h.t.Fatalf("%s did not return: the observer runs on the caller's path", what)
	}
}

// start begins an observation and waits until it blocks.
func (h *wrH) start(label string) {
	h.t.Helper()
	h.guard("wifiRecoveryStart", func() { wifiRecoveryStart("/nonexistent-dest", label) })
	h.o = h.cur()
	h.await()
}

// poll is wrPoll behind the guard; it tracks the observation a first SWITCH starts.
func (h *wrH) poll() string {
	h.t.Helper()
	act := make(chan string, 1) // the guard may give up before the call returns: no shared variable
	h.guard("POLL-REAP's bookkeeping", func() { act <- wrPoll() })
	return <-act
}

func (h *wrH) origin() time.Time { return h.o.origin }

func (h *wrH) done() bool {
	select {
	case <-h.o.done:
		return true
	default:
		return false
	}
}

// await waits for the observer's next block (or its end) and records when its timer fires.
func (h *wrH) await() {
	h.t.Helper()
	for {
		select {
		case ev := <-h.events:
			if ev.state == "run" {
				h.mu.Lock()
				blk := h.block != nil
				h.mu.Unlock()
				if !blk {
					continue // the runner answers at once: the next block follows
				}
			}
			h.wakeAt = h.clk.Now().Add(ev.d)
			return
		case <-h.o.done:
			return
		case <-time.After(5 * time.Second):
			h.t.Fatal("the observer neither blocked nor ended within 5s")
		}
	}
}

// to runs fake time up to origin+at, stopping at every timer the observer armed.
func (h *wrH) to(at time.Duration) {
	h.t.Helper()
	end := h.origin().Add(at)
	for !h.done() && !h.wakeAt.After(end) {
		h.clk.set(h.wakeAt)
		h.await()
	}
	if !h.done() {
		h.clk.set(end)
	}
}

func (h *wrH) offsets() []int64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	var out []int64
	for _, s := range h.subs {
		out = append(out, s.until-s.since)
	}
	return out
}

func (h *wrH) summary() string {
	h.t.Helper()
	select {
	case <-h.o.done:
	case <-time.After(5 * time.Second):
		h.t.Fatal("no summary within 5s")
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for _, l := range h.logs {
		if strings.HasPrefix(l, "[logind] wifi-recovery op=") {
			return l
		}
	}
	h.t.Fatalf("no wifi-recovery line in %q", h.logs)
	return ""
}

func (h *wrH) endedAt() int64 {
	h.t.Helper()
	h.summary()
	return h.clk.Now().Sub(h.origin()).Milliseconds()
}

func wrField(t *testing.T, line, key string) string {
	t.Helper()
	m := regexp.MustCompile(` ` + key + `=(\S+)`).FindStringSubmatch(line)
	if m == nil {
		t.Fatalf("no %s= in %q", key, line)
	}
	return m[1]
}

func wrEq(a, b []int64) bool { return fmt.Sprint(a) == fmt.Sprint(b) }

// An idle worker over the whole window: three snapshots, at 20, 40 and 52 s, and no more. No early end.
func TestWifiRecoverySnapshotBudget(t *testing.T) {
	h := wrSetup(t)
	h.start("signin")
	for s := 1; s <= 59; s++ {
		h.to(time.Duration(s) * time.Second)
		if h.done() {
			t.Fatalf("the observation ended at %ds with no validation seen", s)
		}
	}
	h.to(60 * time.Second)
	if got := h.offsets(); !wrEq(got, []int64{20000, 40000, 52000}) {
		t.Fatalf("snapshots at %v ms after the switch, want exactly [20000 40000 52000]", got)
	}
	l := h.summary()
	if wrField(t, l, "snaps") != "3" || wrField(t, l, "deferred") != "0" || wrField(t, l, "op") != "signin" {
		t.Fatalf("summary %q", l)
	}
	if e := h.endedAt(); e != 60000 {
		t.Fatalf("ended at %d ms, want the 60 s deadline", e)
	}
}

// A worker op registered at entry defers every snapshot while it waits for its slot and while it runs; its return
// admits exactly one. The same for an op a direct slot holder runs through runWorkerHeld alone.
func TestWifiRecoveryWorkerDeferral(t *testing.T) {
	resetAbandoned(t, nil)
	relIn, relHeld := make(chan struct{}), make(chan struct{})
	f := abFakeInit(t, []abPlan{{lane: laneRW, text: "OK 10", release: relIn}, {lane: laneRW, text: "OK 10", release: relHeld}})
	h := wrSetup(t)
	// NWP-20261228-23: the cleanup waits for both worker ops this test starts, after the cleanups below release
	// their slot and their replies (cleanups run last-registered first) and before the fake worker stops. An op
	// still writing into f.dest while its TempDir is removed leaves the directory behind (M2 under the suite).
	var jobs sync.WaitGroup
	t.Cleanup(func() {
		ended := make(chan struct{})
		go func() { jobs.Wait(); close(ended) }()
		select {
		case <-ended:
		case <-time.After(10 * time.Second):
			t.Error("cleanup: a worker op this test started did not return")
		}
	})
	var once1, once2 sync.Once
	t.Cleanup(func() { once1.Do(func() { close(relIn) }); once2.Do(func() { close(relHeld) }) })

	// (1) a sign-in through triggerRoamWorkerKind, first queued behind a held slot, then running.
	laneRW.slot <- struct{}{}
	slotHeld := true
	t.Cleanup(func() {
		if slotHeld {
			<-laneRW.slot
		}
	})
	inDone := make(chan string, 1)
	jobs.Add(1)
	go func() {
		defer jobs.Done()
		inDone <- triggerRoamWorkerKind(f.dest, "in", "p", "", "10", "", "", "", "", nil)
	}()
	wrUntil(t, "the sign-in registered", func() bool { wifiRecMu.Lock(); defer wifiRecMu.Unlock(); return wifiRecOps == 1 })
	h.start("signin")
	h.to(25 * time.Second)
	if n := len(h.offsets()); n != 0 {
		t.Fatalf("(1) %d snapshot(s) while the sign-in waited for its slot, want 0", n)
	}
	<-laneRW.slot // the earlier holder leaves: the sign-in takes the slot and runs
	slotHeld = false
	wrUntil(t, "the sign-in's worker started", func() bool { f.mu.Lock(); defer f.mu.Unlock(); return len(f.starts) >= 1 })
	h.to(41 * time.Second)
	if n := len(h.offsets()); n != 0 {
		t.Fatalf("(1) %d snapshot(s) while the sign-in ran, want 0", n)
	}
	once1.Do(func() { close(relIn) })
	if r := wrRecv(t, inDone); r != "OK 10" {
		t.Fatalf("(1) the sign-in answered %q", r)
	}
	h.await() // the return reached zero and woke the observer
	h.to(60 * time.Second)
	if got := h.offsets(); !wrEq(got, []int64{41000, 52000}) {
		t.Fatalf("(1) snapshots at %v ms: want ONE when the sign-in returned (41 s), then the 52 s target", got)
	}
	if d := wrField(t, h.summary(), "deferred"); d != "2" {
		t.Fatalf("(1) deferred=%s, want 2 (the 20 and 40 s targets)", d)
	}

	// (2) a direct slot holder's run: runWorkerHeld alone, no triggerRoamWorkerKind around it.
	h.mu.Lock()
	h.subs = nil
	h.logs = nil
	h.mu.Unlock()
	heldDone := make(chan string, 1)
	jobs.Add(1)
	go func() {
		defer jobs.Done()
		heldDone <- runWorkerHeld(laneRW, f.dest, "in", "p", "", "10", "", "", "", "", nil)
	}()
	wrUntil(t, "the held run's worker started", func() bool { f.mu.Lock(); defer f.mu.Unlock(); return len(f.starts) >= 2 })
	h.start("togate")
	h.to(45 * time.Second)
	if n := len(h.offsets()); n != 0 {
		t.Fatalf("(2) %d snapshot(s) while a runWorkerHeld op ran, want 0", n)
	}
	once2.Do(func() { close(relHeld) })
	if r := wrRecv(t, heldDone); r != "OK 10" {
		t.Fatalf("(2) the held run answered %q", r)
	}
	h.await()
	h.to(60 * time.Second)
	if got := h.offsets(); !wrEq(got, []int64{45000, 52000}) {
		t.Fatalf("(2) snapshots at %v ms: want ONE when the held run returned (45 s), then the 52 s target", got)
	}
}

func wrUntil(t *testing.T, what string, cond func() bool) {
	t.Helper()
	for i := 0; i < 1000; i++ {
		if cond() {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatalf("timed out waiting until %s", what)
}

func wrRecv(t *testing.T, ch <-chan string) string {
	t.Helper()
	select {
	case s := <-ch:
		return s
	case <-time.After(10 * time.Second):
		t.Fatal("no answer within 10s")
		return ""
	}
}

// Targets that elapse while the worker is busy coalesce into ONE snapshot: no catch-up burst.
func TestWifiRecoveryCoalesce(t *testing.T) {
	h := wrSetup(t)
	release := wifiRecoveryEnter("out", false)
	h.start("resume")
	h.to(44 * time.Second)
	if n := len(h.offsets()); n != 0 {
		t.Fatalf("%d snapshot(s) while busy", n)
	}
	release()
	h.await()
	h.to(60 * time.Second)
	if got := h.offsets(); !wrEq(got, []int64{44000, 52000}) {
		t.Fatalf("snapshots at %v ms, want [44000 52000]: the 20 and 40 s targets coalesce into one", got)
	}
	if d := wrField(t, h.summary(), "deferred"); d != "2" {
		t.Fatalf("deferred=%s, want 2", d)
	}
}

// The deadline never extends: a target re-based past it is skipped, a busy worker past it costs the snapshot, and a
// late wake past it ends the observation at once.
func TestWifiRecoveryDeadline(t *testing.T) {
	t.Run("rebased", func(t *testing.T) {
		h := wrSetup(t)
		h.reply = func(int64, int64) string {
			return "wifirecovery status=2 sw=5000 valid=-1 vr=0 ping=1 arp=1 auto=0 dns=0 http=0 https=0"
		}
		h.start("signin")
		h.to(60 * time.Second)
		if got := h.offsets(); !wrEq(got, []int64{20000, 45000}) {
			t.Fatalf("snapshots at %v ms, want [20000 45000]: 57 s + 8 s passes the deadline", got)
		}
		if e := h.endedAt(); e != 60000 {
			t.Fatalf("ended at %d ms, want 60000", e)
		}
		if s := wrField(t, h.summary(), "status"); s != "2" {
			t.Fatalf("status=%s, want 2 (no validation by the deadline)", s)
		}
	})
	t.Run("busy", func(t *testing.T) {
		h := wrSetup(t)
		release := wifiRecoveryEnter("in", false)
		h.start("signin")
		h.to(53 * time.Second)
		release()
		h.await()
		h.to(60 * time.Second)
		if n := len(h.offsets()); n != 0 {
			t.Fatalf("%d snapshot(s) with under 8 s left, want 0", n)
		}
		l := h.summary()
		if wrField(t, l, "snaps") != "0" || wrField(t, l, "deferred") != "3" || wrField(t, l, "status") != "-1" {
			t.Fatalf("summary %q", l)
		}
	})
	t.Run("late-wake", func(t *testing.T) {
		h := wrSetup(t)
		h.start("resume")
		h.clk.set(h.origin().Add(75 * time.Second)) // the phone slept through every target
		h.await()
		if !h.done() {
			t.Fatal("a wake past the deadline did not end the observation")
		}
		if n := len(h.offsets()); n != 0 {
			t.Fatalf("%d snapshot(s) after the deadline", n)
		}
	})
}

// Validation plus a completed store read after it ends the observation early, whether the read is already known
// at the snapshot or arrives between snapshots.
func TestWifiRecoveryStopEarly(t *testing.T) {
	t.Run("at-snapshot", func(t *testing.T) {
		h := wrSetup(t)
		h.reply = func(int64, int64) string {
			return "wifirecovery status=1 sw=1000 valid=3000 vr=1 ping=1 arp=1 auto=0 dns=0 http=0 https=0"
		}
		h.start("signin")
		h.to(10 * time.Second)
		wifiRecoveryStoreRead()
		h.to(60 * time.Second)
		if e := h.endedAt(); e != 20000 {
			t.Fatalf("ended at %d ms, want 20000 (validated, then a read)", e)
		}
		l := h.summary()
		if wrField(t, l, "status") != "1" || wrField(t, l, "valid") != "3000" || wrField(t, l, "store") != "9000" ||
			wrField(t, l, "prior") != "9000" || wrField(t, l, "snaps") != "1" || wrField(t, l, "switch") != "1" {
			t.Fatalf("summary %q", l)
		}
	})
	t.Run("between", func(t *testing.T) {
		h := wrSetup(t)
		h.reply = func(int64, int64) string {
			return "wifirecovery status=1 sw=1000 valid=15000 vr=1 ping=1 arp=1 auto=0 dns=0 http=0 https=0"
		}
		h.start("signin")
		h.to(12 * time.Second)
		wifiRecoveryStoreRead() // before VALIDATED: prior, not store
		h.to(25 * time.Second)
		if h.done() {
			t.Fatal("ended with no read after VALIDATED")
		}
		wifiRecoveryStoreRead()
		h.await()
		if e := h.endedAt(); e != 25000 {
			t.Fatalf("ended at %d ms, want 25000 (the read between snapshots)", e)
		}
		l := h.summary()
		if wrField(t, l, "store") != "24000" || wrField(t, l, "prior") != "11000" {
			t.Fatalf("summary %q", l)
		}
	})
}

// wrStore points the direct-S3 path at a local fixture holding one object.
func wrStore(t *testing.T) *s3irStore {
	t.Helper()
	s := newS3irStore(t, "wr", "nwtest-wr")
	s.hold("wr-present", []byte("present body"))
	oldConf, oldBase, oldRetry := storeConfPath, s3RetryBase, minio.MaxRetry
	oldClient, oldBucket := s3client, s3bucket
	storeConfPath = filepath.Join(t.TempDir(), "nowhere.conf")
	s3RetryBase, minio.MaxRetry = time.Millisecond, 1
	t.Cleanup(func() {
		storeConfPath, s3RetryBase, minio.MaxRetry = oldConf, oldBase, oldRetry
		s3client, s3bucket = oldClient, oldBucket
	})
	t.Setenv("S3_ENDPOINT", s.srv.URL)
	t.Setenv("S3_REGION", "us-east-1")
	t.Setenv("S3_BUCKET", s.bucket)
	t.Setenv("S3_ACCESS_KEY", "nwtest-ak-wr")
	t.Setenv("S3_SECRET_KEY", "nwtest-sk-wr")
	t.Setenv("GATEWAY_URL", "")
	s3client = nil
	return s
}

func wrReads(o *wifiRecObs) int {
	wifiRecMu.Lock()
	defer wifiRecMu.Unlock()
	n := 0
	for _, w := range o.reads {
		for ; w != 0; w &= w - 1 {
			n++
		}
	}
	return n
}

// Only a completed network read is noted: never a miss, a HEAD, a blob-cache hit or a size probe.
func TestWifiRecoveryStoreNetworkOnly(t *testing.T) {
	wrStore(t)
	h := wrSetup(t)
	h.start("signin")
	h.to(time.Second)
	if _, ok := s3GetMax("wr-absent", 0); ok || wrReads(h.o) != 0 {
		t.Fatalf("a miss was noted as a completed read (reads=%d)", wrReads(h.o))
	}
	s3Exists("wr-present")
	if wrReads(h.o) != 0 {
		t.Fatal("a HEAD was noted as a completed read")
	}
	prevCache := blobCache
	blobCacheMu.Lock()
	blobCache = map[string]bool{"wr-cached": true}
	blobCacheMu.Unlock()
	t.Cleanup(func() { blobCacheMu.Lock(); blobCache = prevCache; blobCacheMu.Unlock() })
	t.Setenv("NOWHERE_BLOBCACHE", "")
	if !blobCacheKnown("wr-cached") || wrReads(h.o) != 0 {
		t.Fatal("a blob-cache hit was noted as a completed read")
	}
	h.to(2 * time.Second)
	if b, ok := s3GetMax("wr-present", 0); !ok || string(b) != "present body" || wrReads(h.o) != 1 {
		t.Fatalf("a whole network body was not noted (ok=%v reads=%d)", ok, wrReads(h.o))
	}
	// A process with no observation (roamd's agent subprocess) notes nothing and does not fail.
	h.to(60 * time.Second)
	h.summary()
	if _, ok := s3GetMax("wr-present", 0); !ok {
		t.Fatal("a read with no observation failed")
	}
}

// A read is noted only when its whole body arrived: a body cut short by the connection fails and is never noted, a
// body cut at its bound is not complete, and a whole cap-mode body is.
func TestWifiRecoveryStoreBodyComplete(t *testing.T) {
	var mu sync.Mutex
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		switch r.URL.Path {
		case "/whole":
			io.WriteString(w, "0123456789")
		case "/cut":
			w.Header().Set("Content-Length", "100")
			w.WriteHeader(http.StatusOK)
			io.WriteString(w, "0123456789")
			w.(http.Flusher).Flush()
			if hj, ok := w.(http.Hijacker); ok {
				c, _, _ := hj.Hijack()
				c.Close()
			}
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	t.Cleanup(srv.Close)
	prevBase := s3RetryBase
	s3RetryBase = time.Millisecond
	t.Cleanup(func() { s3RetryBase = prevBase })
	capReadMu.Lock()
	for _, k := range []string{"wr-whole", "wr-cut", "wr-gone"} {
		capReadCache[k] = capEntry{url: srv.URL + "/" + strings.TrimPrefix(k, "wr-"), exp: time.Now().Add(time.Hour)}
	}
	capReadMu.Unlock()
	t.Cleanup(func() {
		capReadMu.Lock()
		for _, k := range []string{"wr-whole", "wr-cut", "wr-gone"} {
			delete(capReadCache, k)
		}
		capReadMu.Unlock()
	})
	h := wrSetup(t)
	h.start("signin")
	h.to(time.Second)
	func() {
		defer func() {
			if recover() == nil {
				t.Error("a body cut short did not fail")
			}
		}()
		capGetMaxOpt(processCaps{}, "wr-cut", 0, true)
	}()
	if n := wrReads(h.o); n != 0 {
		t.Fatalf("a failed body was noted as a completed read (reads=%d)", n)
	}
	if b, ok := capGetMaxOpt(processCaps{}, "wr-whole", 4, true); !ok || len(b) != 4 || wrReads(h.o) != 0 {
		t.Fatalf("a body cut at its bound was noted as complete (ok=%v len=%d reads=%d)", ok, len(b), wrReads(h.o))
	}
	if _, ok := capGetMaxOpt(processCaps{}, "wr-gone", 0, true); ok || wrReads(h.o) != 0 {
		t.Fatal("an absent object was noted as a completed read")
	}
	if b, ok := capGetMaxOpt(processCaps{}, "wr-whole", 0, true); !ok || string(b) != "0123456789" || wrReads(h.o) != 1 {
		t.Fatalf("a whole cap-mode body was not noted (ok=%v reads=%d)", ok, wrReads(h.o))
	}
}

// A blocked snapshot runner delays neither the sign-in nor the resume reply: the start is bookkeeping and a goSafe
// start. In every handler the start comes just before the reply, POLL-REAP's included (TestWifiRecoveryReapOrigin).
func TestWifiRecoveryReplyIndependent(t *testing.T) {
	h := wrSetup(t)
	h.block = make(chan struct{})
	h.start("signin")
	h.to(21 * time.Second) // a blocked snapshot: the runner never answers
	h.guard("a start behind a blocked runner", func() { wifiRecoveryStart("/nonexistent-dest", "resume") })
	src := wrSrc(t)
	for _, c := range []struct{ fn, before, reply string }{
		{"func handleRoamIn(", `wifiRecoveryStart(dest, "signin")`, "\t\tif recovery != \"\" {\n\t\t\tfmt.Fprintf(conn, \"%s RECOVERY %s\\n\", out, recovery)"},
		{"func handleResume(", `wifiRecoveryStart(dest, "resume")`, "\tfmt.Fprintf(conn, \"OK %s\\n\", uid)"},
	} {
		body := wrFunc(t, src, c.fn)
		i, j := strings.Index(body, c.before), strings.Index(body, c.reply)
		if i < 0 || j < 0 || i > j {
			t.Errorf("%s: the observer start must come just before the success reply (start at %d, reply at %d)", c.fn, i, j)
		}
	}
	poll := src[strings.Index(src, `if name == "POLL-REAP" {`):]
	poll = poll[:strings.Index(poll, "\n\t}\n")]
	if i, j := strings.Index(poll, "wifiRecoveryReapOffered(dest, act, gen)"), strings.Index(poll, `fmt.Fprintf(conn, "%s\n", act)`); i < 0 || j < i {
		t.Errorf("POLL-REAP must start the observer before its reply:\n%s", poll)
	}
}

// wrSlowConn hands each reply to the chooser, records the instant the chooser has it (it switches at once), and then
// stalls the daemon: the clock runs on before Write returns, as when the daemon loses its CPU after the write.
type wrSlowConn struct {
	net.Conn
	clk      *wrClock
	stall    time.Duration
	mu       sync.Mutex
	switched time.Time
}

func (c *wrSlowConn) Write(b []byte) (int, error) {
	n, err := c.Conn.Write(b)
	c.mu.Lock()
	if c.switched.IsZero() {
		c.switched = c.clk.Now()
	}
	c.mu.Unlock()
	c.clk.set(c.clk.Now().Add(c.stall))
	return n, err
}

// POLL-REAP's SWITCH: the chooser switches the moment it reads the line, and the daemon may run late after the
// write. The observation's origin (the request's since_ms) must not fall after that switch, or roamd's window
// excludes the very switch it is asked about.
func TestWifiRecoveryReapOrigin(t *testing.T) {
	h := wrSetup(t)
	pendingReapMu.Lock()
	prevSw, prevReap, prevLock, prevRearm := pendingSwitchUID, pendingReapUID, pendingLockUID, pendingRearmUID
	pendingSwitchGen++
	pendingSwitchUID, pendingReapUID, pendingLockUID, pendingRearmUID = "13", "13", "", ""
	pendingReapMu.Unlock()
	t.Cleanup(func() {
		pendingReapMu.Lock()
		pendingSwitchUID, pendingReapUID, pendingLockUID, pendingRearmUID = prevSw, prevReap, prevLock, prevRearm
		pendingReapMu.Unlock()
	})
	cli, srv := net.Pipe()
	conn := &wrSlowConn{Conn: srv, clk: h.clk, stall: 500 * time.Millisecond}
	got := make(chan string, 1)
	go func() {
		cli.Write([]byte("POLL-REAP\n"))
		b, _ := io.ReadAll(cli)
		got <- string(b)
	}()
	t.Cleanup(func() { cli.Close(); srv.Close() })
	dest := t.TempDir()
	ret := make(chan struct{})
	h.rets = append(h.rets, ret)
	go func() { handleLogin(conn, dest); cli.Close(); close(ret) }()
	select {
	case <-ret:
	case <-time.After(5 * time.Second):
		h.cur()
		t.Fatal("POLL-REAP did not return")
	}
	if r := strings.TrimSpace(wrRecv(t, got)); r != "SWITCH 13" {
		t.Fatalf("POLL-REAP answered %q, want SWITCH 13", r)
	}
	h.o = h.cur()
	if h.o == nil || h.o.label != "togate" {
		t.Fatal("the first SWITCH started no togate observation")
	}
	conn.mu.Lock()
	switched := conn.switched
	conn.mu.Unlock()
	if h.o.origin.After(switched) {
		t.Fatalf("the observation's origin is %v after the switch the chooser made on reading SWITCH: since_ms excludes it",
			h.o.origin.Sub(switched))
	}
}

func wrSrc(t *testing.T) string {
	t.Helper()
	b, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func wrFunc(t *testing.T, src, sig string) string {
	t.Helper()
	i := strings.Index(src, "\n"+sig)
	if i < 0 {
		t.Fatalf("%s not found", sig)
	}
	body := src[i+1:]
	if j := strings.Index(body, "\n}\n"); j > 0 {
		body = body[:j]
	}
	return body
}

// A newer switch ends the running observation with status 3; a late reply to the old one changes nothing. POLL-REAP
// starts one observation per SWITCH, not one per redelivery.
func TestWifiRecoverySupersede(t *testing.T) {
	h := wrSetup(t)
	h.block = make(chan struct{})
	h.reply = func(int64, int64) string {
		return "wifirecovery status=1 sw=0 valid=100 vr=1 ping=1 arp=1 auto=0 dns=0 http=0 https=0"
	}
	h.start("signin")
	h.to(21 * time.Second) // the 20 s runner blocks
	first := h.o
	h.mu.Lock()
	h.logs = nil
	h.mu.Unlock()
	wrQueueSwitch(t, "10")
	h.poll()
	select {
	case <-first.done:
	case <-time.After(5 * time.Second):
		t.Fatal("the first observation did not end when the switch superseded it")
	}
	h.mu.Lock()
	logs := strings.Join(h.logs, "")
	h.mu.Unlock()
	if !strings.Contains(logs, "op=signin status=3 ") {
		t.Fatalf("the superseded observation's line: %q", logs)
	}
	h.o = h.cur()
	if h.o == nil || h.o == first || h.o.label != "togate" {
		t.Fatal("the first SWITCH did not start a togate observation")
	}
	h.poll() // a redelivery: the same queued SWITCH, the same generation
	if h.cur() != h.o {
		t.Fatal("a SWITCH redelivery started a new observation")
	}
	h.await()
	h.mu.Lock()
	close(h.block) // the old runner's late reply
	h.block = nil
	h.mu.Unlock()
	h.await() // its release wakes the current observation
	wifiRecMu.Lock()
	crossed := h.o.haveBest
	wifiRecMu.Unlock()
	if crossed {
		t.Fatal("the superseded observation's late reply was credited to the new one")
	}
	h.mu.Lock()
	h.logs = nil
	h.mu.Unlock()
	h.to(60 * time.Second)
	if wrField(t, h.summary(), "op") != "togate" {
		t.Fatal("the togate summary is missing")
	}
	// The ACK retires it and a poll hands out the REAP; the next queued SWITCH starts one.
	ackReapAction("SWITCH", "10")
	h.poll()
	wrQueueSwitch(t, "11")
	h.poll()
	if again := h.cur(); again == nil || again == h.o {
		t.Fatal("the next SWITCH after a retired one started nothing")
	}
}

// Unread evidence stays -1, never 0: ERR-LANE, busy, malformed, overflow and inconsistent replies.
func TestWifiRecoveryUnavailable(t *testing.T) {
	for _, bad := range []string{
		"ERR-LANE", workerBusy, "ERR-TIMEOUT", "",
		"wifirecovery status=1 sw=0 valid=0 vr=1 ping=1 arp=1 auto=0 dns=0 http=0 https=0 extra=1",
		"wifirecovery status=1 sw=0 valid=0 vr=1 ping=1 arp=4 auto=0 dns=0 http=0 https=0",
		"wifirecovery status=1 sw=99999999999 valid=0 vr=1 ping=1 arp=1 auto=0 dns=0 http=0 https=0",
		"wifirecovery status=1 sw=-1 valid=5 vr=1 ping=1 arp=1 auto=0 dns=0 http=0 https=0",
		"wifirecovery status=1 sw=19000 valid=5000 vr=1 ping=1 arp=1 auto=0 dns=0 http=0 https=0",
		"wifirecovery status=-1 sw=0 valid=0 vr=1 ping=1 arp=1 auto=0 dns=0 http=0 https=0",
	} {
		if s := wifiRecParse(bad, 20000); s != wifiRecUnread() {
			t.Errorf("reply %q parsed as %+v, want every field -1", bad, s)
		}
	}
	ok := wifiRecParse("wifirecovery status=2 sw=-1 valid=-1 vr=-1 ping=0 arp=0 auto=1 dns=-1 http=3 https=0\n", 20000)
	if ok != (wifiRecSnap{2, -1, -1, -1, 0, 0, 1, -1, 3, 0}) {
		t.Errorf("a partial reply parsed as %+v", ok)
	}
	h := wrSetup(t)
	h.start("signin")
	h.to(60 * time.Second)
	l := h.summary()
	for k, want := range map[string]string{"status": "-1", "switch": "0", "valid": "-", "store": "-", "prior": "-",
		"ping": "-1", "arp": "-1", "autojoin": "-1", "dns": "-1", "http": "-1", "https": "-1", "snaps": "3"} {
		if got := wrField(t, l, k); got != want {
			t.Errorf("%s=%s, want %s, in %q", k, got, want, l)
		}
	}
}

// The end of an observation: one login.log line in the closed field order, and exactly three gate.log lines in
// TestGateLogGrammar's shape, with no label in gate.log.
func TestWifiRecoverySummary(t *testing.T) {
	h := wrSetup(t)
	h.reply = func(int64, int64) string {
		return "wifirecovery status=1 sw=2000 valid=7000 vr=1 ping=1 arp=2 auto=1 dns=4 http=5 https=6"
	}
	h.start("togate")
	h.to(5 * time.Second)
	wifiRecoveryStoreRead() // prior: 3000 after the switch
	h.to(60 * time.Second)
	l := h.summary()
	want := regexp.MustCompile(`^\[logind\] wifi-recovery op=togate status=1 switch=1 valid=7000 store=- prior=3000 snaps=2 deferred=0 ` +
		`ping=1 arp=2 autojoin=1 dns=4 http=5 https=6 empty=-?\d+ kept=-?\d+ dot=-?\d+\n$`)
	if !want.MatchString(l) {
		t.Fatalf("login.log line %q", l)
	}
	b, err := os.ReadFile(h.gate)
	if err != nil {
		t.Fatal(err)
	}
	const gap = `(none|lt10s|lt1m|lt10m|lt1h|ge1h)`
	line := regexp.MustCompile(`^d=` + gap + ` m=` + gap + ` s=` + gap + ` [a-z-]+( (in=(past|under1h|1to12h|over12h)|(ms|fields|n)=-?\d+))?$`)
	var got []string
	for _, g := range strings.Split(strings.TrimRight(string(b), "\n"), "\n") {
		if g == "" {
			continue
		}
		if !line.MatchString(g) {
			t.Errorf("gate.log line %q does not match the closed grammar", g)
		}
		got = append(got, regexp.MustCompile(`^d=\S+ m=\S+ s=\S+ `).ReplaceAllString(g, ""))
	}
	if strings.Join(got, "|") != "wifi-recovery-status n=1|wifi-recovery-valid ms=7000|wifi-recovery-store ms=-1" {
		t.Fatalf("gate.log carries %q, want exactly the three wifi-recovery lines", got)
	}
	if strings.Contains(string(b), "togate") || strings.Contains(string(b), "2000") {
		t.Fatalf("gate.log carries the label or the switch offset:\n%s", b)
	}
}

// The resolver counters count every event: empty discoveries, kept-list selections and every DoT failure, including
// those the rate-limited log line does not print.
func TestWifiRecoveryResolverCounters(t *testing.T) {
	ksSetup(t)
	ksGood(t)
	e0, k0, d0 := wifiRecResEmpty.Load(), wifiRecResKept.Load(), wifiRecResDot.Load()
	klRefresh(t, keepStreakEmptyDump, false)
	klRefresh(t, keepStreakEmptyDump, false)
	if e, k := wifiRecResEmpty.Load()-e0, wifiRecResKept.Load()-k0; e != 2 || k != 2 {
		t.Fatalf("two empty discoveries that kept the list counted empty=%d kept=%d, want 2 and 2", e, k)
	}
	klRefresh(t, sampleDumpsysDefaultWifi, false)
	if e := wifiRecResEmpty.Load() - e0; e != 2 {
		t.Fatalf("a good discovery counted as empty (empty=%d)", e)
	}
	captureStderr(t, func() {
		for i := 0; i < 3; i++ {
			dotUnreachable("wr-dot.invalid", fmt.Errorf("refused"))
		}
	})
	if d := wifiRecResDot.Load() - d0; d != 3 {
		t.Fatalf("three DoT failures counted %d, want 3 (the log line is rate-limited, the count is not)", d)
	}
}

// wifirecovery rides the read-only lane with a 2 s slot wait.
func TestWifiRecoveryLane(t *testing.T) {
	if laneFor("wifirecovery").svc != laneRO.svc {
		t.Errorf("laneFor(wifirecovery) = %q, want the RO lane", laneFor("wifirecovery").svc)
	}
	if workerWaitCap("wifirecovery") != 2*time.Second {
		t.Errorf("workerWaitCap(wifirecovery) = %v, want 2s", workerWaitCap("wifirecovery"))
	}
}

// wrQueueSwitch queues a SWITCH the way every teardown does: under pendingReapMu, with a new generation. It restores
// the reap queue when the test ends.
func wrQueueSwitch(t *testing.T, uid string) {
	t.Helper()
	pendingReapMu.Lock()
	prevSw, prevReap, prevLock, prevRearm := pendingSwitchUID, pendingReapUID, pendingLockUID, pendingRearmUID
	pendingSwitchGen++
	pendingSwitchUID = uid
	pendingReapUID = uid
	pendingReapMu.Unlock()
	t.Cleanup(func() {
		pendingReapMu.Lock()
		pendingSwitchGen++
		pendingSwitchUID, pendingReapUID, pendingLockUID, pendingRearmUID = prevSw, prevReap, prevLock, prevRearm
		pendingReapMu.Unlock()
	})
}

// wrPoll is POLL-REAP's bookkeeping, without the connection. Tests call it through h.poll, behind the guard.
func wrPoll() string {
	act, gen := nextReapActionGen()
	wifiRecoveryReapOffered("/nonexistent-dest", act, gen)
	return act
}

// RF-003: the chooser ACKs a SWITCH, and the next switch is queued before it polls again. The next poll hands out the
// new SWITCH with no NONE, LOCK or REAP reply between the two. It is a first delivery: it supersedes the running
// observation and starts its own. A redelivery of it still starts nothing.
func TestWifiRecoveryNextQueuedSwitch(t *testing.T) {
	h := wrSetup(t)
	wrQueueSwitch(t, "10")
	if act := h.poll(); act != "SWITCH 10" {
		t.Fatalf("the first poll handed out %q", act)
	}
	first := h.cur()
	if first == nil || first.label != "togate" {
		t.Fatal("the first SWITCH started no togate observation")
	}
	ackReapAction("SWITCH", "10")
	pendingReapMu.Lock()
	pendingSwitchGen++ // a cold lock after a resume: the same queue, a new switch, no poll between
	pendingSwitchUID = "10"
	pendingReapUID = ""
	pendingReapMu.Unlock()
	if act := h.poll(); act != "SWITCH 10" {
		t.Fatalf("the second poll handed out %q", act)
	}
	second := h.cur()
	if second == nil || second == first {
		t.Fatal("new queued SWITCH after ACK started no observation without an intervening non-SWITCH poll")
	}
	select {
	case <-first.done:
	case <-time.After(5 * time.Second):
		t.Fatal("the new SWITCH did not supersede the running observation")
	}
	h.poll() // a redelivery
	if h.cur() != second {
		t.Fatal("a redelivery of the new SWITCH started another observation")
	}
	// The cleanup ends second, awaits both and requires both gate.log status lines.
}

// Every write of the SWITCH queue in the daemon bumps its generation on the line before, so no new queue, retire or
// replace can look like a redelivery to POLL-REAP.
func TestWifiRecoverySwitchGenAtEveryWrite(t *testing.T) {
	src, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(string(src), "\n")
	n := 0
	for i, l := range lines {
		if !strings.HasPrefix(strings.TrimSpace(l), "pendingSwitchUID = ") {
			continue
		}
		n++
		if i == 0 || !strings.HasPrefix(strings.TrimSpace(lines[i-1]), "pendingSwitchGen++") {
			t.Errorf("main.go:%d writes pendingSwitchUID without bumping pendingSwitchGen on the line before", i+1)
		}
	}
	if n < 8 {
		t.Fatalf("found %d writes of pendingSwitchUID in main.go, want at least 8", n)
	}
}
