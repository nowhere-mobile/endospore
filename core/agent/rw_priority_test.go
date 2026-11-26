package main

import (
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// NWP-20261211-12 (docs/backlog.md §C, "Interactive work waits behind the Auto sweep on the one roam worker: Profile
// actions, the VPN step and app data restores queue behind fetches that hold it for up to 137 s"): on the RW lane a
// queued priority op takes the slot before a queued materializeapp. The cases drive the real triggerRoamWorkerKind
// against the lost-start fake init (lsrFakeInit), which answers each worker start in turn. None may run in parallel:
// the lane, the counters and the seams are package state.

// rwpEvents records, in order, each worker start (by the op its request named) and each op's return.
type rwpEvents struct {
	mu sync.Mutex
	ev []string
}

func (e *rwpEvents) add(s string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.ev = append(e.ev, s)
}

func (e *rwpEvents) list() []string {
	e.mu.Lock()
	defer e.mu.Unlock()
	return append([]string(nil), e.ev...)
}

func (e *rwpEvents) index(s string) int {
	for i, v := range e.list() {
		if v == s {
			return i
		}
	}
	return -1
}

// rwpSetup frees the RW lane, zeroes the counters and the aggregate, shrinks rwYieldMax to 3 s (so a mutant that
// keeps the counter up costs seconds, not two minutes) and installs a fake init answering plan. It returns the fake
// and an event log that sees every worker start. The counters are restored on cleanup; rwPrioWaiting is CHECKED by
// rwpZero, never reset by a cleanup, so a cleanup cannot hide a leak.
func rwpSetup(t *testing.T, plan []lsrPlan) (*lsrInit, *rwpEvents) {
	t.Helper()
	rwLaneFree(t)
	resetRwSlotWaits(t)
	prevMax, prevWaiting, prevUser := rwYieldMax, rwPrioWaiting.Load(), userOpWaiting.Load()
	rwYieldMax = 3 * time.Second
	rwPrioWaiting.Store(0)
	userOpWaiting.Store(0)
	t.Cleanup(func() {
		rwYieldMax = prevMax
		rwPrioWaiting.Store(prevWaiting)
		userOpWaiting.Store(prevUser)
	})
	f := lsrFakeInit(t, laneRW, lsrStates("stopped"), plan)
	ev := &rwpEvents{}
	inner := workerStart // lsrFakeInit's cleanup puts the original back
	workerStart = func(svc string) {
		if b, err := os.ReadFile(filepath.Join(f.dest, laneRW.req)); err == nil {
			ev.add("start:" + strings.SplitN(string(b), "\n", 2)[0])
		}
		inner(svc)
	}
	return f, ev
}

// rwpGo runs one RW op through triggerRoamWorkerKind in the background and records its return.
func rwpGo(f *lsrInit, ev *rwpEvents, op, uid, kind string) <-chan string {
	ch := make(chan string, 1)
	go func() {
		out := triggerRoamWorkerKind(f.dest, op, "rwprio", "", uid, "", kind, "", "", nil)
		ev.add("ret:" + op)
		ch <- out
	}()
	return ch
}

// rwpJoin waits for each op's return, for at most limit in all.
func rwpJoin(t *testing.T, limit time.Duration, chs ...<-chan string) {
	t.Helper()
	deadline := time.After(limit)
	for i, ch := range chs {
		select {
		case <-ch:
		case <-deadline:
			t.Fatalf("op %d of %d did not return within %s", i+1, len(chs), limit)
		}
	}
}

// rwpUntil polls cond for at most d.
func rwpUntil(d time.Duration, cond func() bool) bool {
	end := time.Now().Add(d)
	for !cond() {
		if time.Now().After(end) {
			return false
		}
		time.Sleep(time.Millisecond)
	}
	return true
}

// rwpZero is the P5 check every case ends with: no priority op is left counted as queued.
func rwpZero(t *testing.T) {
	t.Helper()
	if n := rwPrioWaiting.Load(); n != 0 {
		t.Errorf("rwPrioWaiting = %d after every op returned, want 0 (P5)", n)
	}
}

// rwpQueueBulkThen holds the RW slot, queues a materializeapp, then queues second (kind) behind it, and releases the
// slot. A materializeapp raises userOpWaiting before it sends, so the poll proves it reached the send; the pause lets
// it park there before the second op queues.
func rwpQueueBulkThen(t *testing.T, f *lsrInit, ev *rwpEvents, second, uid, kind string, wantCounted bool) []<-chan string {
	t.Helper()
	laneRW.slot <- struct{}{}
	setRWHolder("cleanstorage")
	release := func() { setRWHolder(""); <-laneRW.slot }
	bulk := rwpGo(f, ev, "materializeapp", "10", "")
	if !rwpUntil(5*time.Second, func() bool { return userOpWaiting.Load() >= 1 }) {
		release()
		t.Fatal("control: the materializeapp never queued (userOpWaiting stayed 0 for 5s)")
	}
	time.Sleep(30 * time.Millisecond)
	other := rwpGo(f, ev, second, uid, kind)
	if wantCounted {
		if !rwpUntil(2*time.Second, func() bool { return rwPrioWaiting.Load() >= 1 }) {
			t.Errorf("the queued %s (kind %q) was never counted in rwPrioWaiting", second, kind)
		}
	} else {
		time.Sleep(30 * time.Millisecond)
		if n := rwPrioWaiting.Load(); n != 0 {
			t.Errorf("the queued %s (kind %q) raised rwPrioWaiting to %d, want it uncounted", second, kind, n)
		}
	}
	time.Sleep(30 * time.Millisecond) // let it park on the send
	release()
	return []<-chan string{bulk, other}
}

// P1: a holder holds the RW slot; a materializeapp queues, then a priority op queues; on release the priority op runs
// first and the materializeapp after it. A locapply with no live session is refused under the slot (SKIP-ENDED) and so
// never starts the worker: its return marks when it ran. An odrestore starts the worker.
func TestRWPriorityP1Order(t *testing.T) {
	t.Run("locapply", func(t *testing.T) {
		f, ev := rwpSetup(t, []lsrPlan{{kind: lsrAnswer, text: "OK", after: 40 * time.Millisecond}})
		chs := rwpQueueBulkThen(t, f, ev, "locapply", "", "", true)
		rwpJoin(t, 10*time.Second, chs...)
		got := ev.list()
		ret, start := ev.index("ret:locapply"), ev.index("start:materializeapp")
		if ret < 0 || start < 0 || ret > start {
			t.Errorf("events = %v, want ret:locapply before start:materializeapp: the queued locapply must run first", got)
		}
		rwpZero(t)
	})
	t.Run("odrestore", func(t *testing.T) {
		f, ev := rwpSetup(t, []lsrPlan{
			{kind: lsrAnswer, text: "OK", after: 40 * time.Millisecond},
			{kind: lsrAnswer, text: "OK", after: 40 * time.Millisecond},
		})
		chs := rwpQueueBulkThen(t, f, ev, "odrestore", "10", "", true)
		rwpJoin(t, 10*time.Second, chs...)
		got := ev.list()
		od, mat := ev.index("start:odrestore"), ev.index("start:materializeapp")
		if od < 0 || mat < 0 || od > mat {
			t.Errorf("events = %v, want start:odrestore before start:materializeapp: the queued odrestore must run first", got)
		}
		rwpZero(t)
	})
}

// P2: with nothing else queued, a bulk op acquires and runs at once: no yield and no yield line.
func TestRWPriorityP2Uncontested(t *testing.T) {
	f, ev := rwpSetup(t, []lsrPlan{{kind: lsrAnswer, text: "OK", after: 10 * time.Millisecond}})
	var out string
	var took time.Duration
	log := captureStderr(t, func() {
		t0 := time.Now()
		out = triggerRoamWorkerKind(f.dest, "materializeapp", "rwprio", "", "10", "", "", "", "", nil)
		took = time.Since(t0)
	})
	if out != "OK" {
		t.Fatalf("control: materializeapp answered %q, want the stand-in's OK", out)
	}
	if strings.Contains(log, "yielded the RW slot") {
		t.Errorf("an uncontested materializeapp logged a yield:\n%s", log)
	}
	if took > 2*time.Second {
		t.Errorf("an uncontested materializeapp took %s, want it to run at once", took)
	}
	if got := ev.list(); len(got) != 1 || got[0] != "start:materializeapp" {
		t.Errorf("events = %v, want one start:materializeapp", got)
	}
	rwpZero(t)
}

// P3: with rwYieldMax at 200 ms and a priority count that never drops, the bulk op runs after about 200 ms: bounded,
// never starved. The case times itself out at 5 s, so an unbounded yield fails it rather than hanging the package.
func TestRWPriorityP3Bounded(t *testing.T) {
	f, ev := rwpSetup(t, []lsrPlan{{kind: lsrAnswer, text: "OK", after: 10 * time.Millisecond}})
	rwYieldMax = 200 * time.Millisecond
	rwPrioWaiting.Store(1) // a priority op that never arrives: the count never drops
	ch := make(chan string, 1)
	var log string
	var took time.Duration
	log = captureStderr(t, func() {
		t0 := time.Now()
		go func() {
			ch <- triggerRoamWorkerKind(f.dest, "materializeapp", "rwprio", "", "10", "", "", "", "", nil)
		}()
		select {
		case <-ch:
			took = time.Since(t0)
		case <-time.After(5 * time.Second):
			rwPrioWaiting.Store(0) // let it go, then join it, so nothing outlives the case
			<-ch
			t.Errorf("the materializeapp still yielded after 5s with rwYieldMax at 200ms: the yield is unbounded")
			took = -1
		}
	})
	if took >= 0 && (took < 150*time.Millisecond || took > 3*time.Second) {
		t.Errorf("the materializeapp ran after %s, want about 200ms (the yield bound)", took)
	}
	if got := ev.list(); len(got) != 1 || got[0] != "start:materializeapp" {
		t.Errorf("events = %v, want the materializeapp to start once after its bounded yield", got)
	}
	if !strings.Contains(log, "[logind] worker op=materializeapp uid=10 yielded the RW slot ") ||
		!strings.Contains(log, "to queued interactive ops (NWP-20261211-12)") ||
		strings.Count(log, "yielded the RW slot") != 1 {
		t.Errorf("want exactly one yield line naming op and uid; stderr:\n%s", log)
	}
	if strings.Contains(log, "rwprio") {
		t.Errorf("the yield line printed the profile name; stderr:\n%s", log)
	}
	rwPrioWaiting.Store(0) // the synthetic count, set by this case
}

// P4: the two classifiers.
func TestRWPriorityP4Classes(t *testing.T) {
	if !rwBulkOp("materializeapp") {
		t.Error("rwBulkOp(materializeapp) = false, want true")
	}
	for _, op := range []string{"odrestore", "locapply", "mdapply", "settz", "fido2adopt", "fido2-enroll", "freemedia",
		"out", "vpnup", "bootwake", "in", "cleanstorage"} {
		if rwBulkOp(op) {
			t.Errorf("rwBulkOp(%s) = true, want false", op)
		}
	}
	for _, c := range []struct {
		op, kind string
		want     bool
	}{
		{"out", "", false},
		{"materializeapp", "", false},
		{"out", "manual", true},
		{"out", "logoff", true},
		{"odrestore", "", true},
		{"vpnup", "", true},
	} {
		if got := rwPriorityOp(c.op, c.kind); got != c.want {
			t.Errorf("rwPriorityOp(%q, %q) = %v, want %v", c.op, c.kind, got, c.want)
		}
	}
}

// P5: a priority op that queued and ran leaves rwPrioWaiting at 0, and a bulk op's yield counts in its wait, never in
// its hold. The yield (a count held up by a queued priority op, ~300 ms) is over the 100 ms floor; the bulk op's own
// worker run (10 ms) is under it.
func TestRWPriorityP5Counter(t *testing.T) {
	f, _ := rwpSetup(t, []lsrPlan{
		{kind: lsrAnswer, text: "OK", after: 10 * time.Millisecond},
		{kind: lsrAnswer, text: "OK", after: 10 * time.Millisecond},
	})
	prevFloor := rwSlotWaitFloor
	rwSlotWaitFloor = 100 * time.Millisecond
	t.Cleanup(func() { rwSlotWaitFloor = prevFloor })

	// A priority op through the real path, on a free lane: counted while it waits, uncounted once it holds.
	if out := triggerRoamWorkerKind(f.dest, "odrestore", "rwprio", "", "10", "", "", "", "", nil); out != "OK" {
		t.Fatalf("control: odrestore answered %q, want the stand-in's OK", out)
	}
	rwpZero(t)

	// A yield of about 300 ms: a synthetic count, cleared by a timer.
	rwPrioWaiting.Store(1)
	stop := time.AfterFunc(300*time.Millisecond, func() { rwPrioWaiting.Store(0) })
	defer stop.Stop()
	rwSlotWaits.reset()
	if out := triggerRoamWorkerKind(f.dest, "materializeapp", "rwprio", "", "10", "", "", "", "", nil); out != "OK" {
		t.Fatalf("control: materializeapp answered %q, want the stand-in's OK", out)
	}
	got := rwSlotWaits.value()
	if !strings.Contains(got, " waits=materializeapp/") {
		t.Errorf("rwSlotWaits = %q, want the yield counted in the materializeapp's wait (over the 100ms floor)", got)
	}
	if strings.Contains(got, "held=materializeapp") {
		t.Errorf("rwSlotWaits = %q, want no materializeapp hold: a yield is never a hold", got)
	}
	rwpZero(t)
}

// P6: a periodic seal (out, kind "") queued behind the holder does not make a queued materializeapp yield: FIFO as
// before this slice.
func TestRWPriorityP6PeriodicSeal(t *testing.T) {
	f, ev := rwpSetup(t, []lsrPlan{
		{kind: lsrAnswer, text: "OK", after: 40 * time.Millisecond},
		{kind: lsrAnswer, text: "OK", after: 40 * time.Millisecond},
	})
	var chs []<-chan string
	log := captureStderr(t, func() {
		chs = rwpQueueBulkThen(t, f, ev, "out", "", "", false)
		rwpJoin(t, 10*time.Second, chs...)
	})
	got := ev.list()
	mat, seal := ev.index("start:materializeapp"), ev.index("start:out")
	if mat < 0 || seal < 0 || mat > seal {
		t.Errorf("events = %v, want start:materializeapp before start:out: a periodic seal keeps its FIFO place", got)
	}
	if strings.Contains(log, "yielded the RW slot") {
		t.Errorf("the materializeapp yielded to a periodic seal; stderr:\n%s", log)
	}
	rwpZero(t)
}
