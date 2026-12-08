package main

import (
	"strings"
	"testing"
	"time"
)

// NWP-20261005-09: COLD-LOCK-STATUS tells the lock screen what a pending lock is waiting for. On frankel 0.5.41 an
// explicit lock queued behind a periodic seal and the screen said only "Locking…" for over five minutes.

func TestColdLockStatusLineStates(t *testing.T) {
	t.Cleanup(func() {
		coldLockWaitSince.Store(0)
		coldLockWaitUntil.Store(0)
		setRWHolder("")
		coldLockMu.Lock()
		coldLockRunning = false
		coldLockMu.Unlock()
	})
	now := time.UnixMilli(1_000_000_000)
	if got := coldLockStatusLine(now); got != "NONE" {
		t.Fatalf("no lock in flight: got %q, want NONE", got)
	}
	coldLockMu.Lock()
	coldLockRunning = true
	coldLockMu.Unlock()
	if got := coldLockStatusLine(now); got != "LOCKING" {
		t.Fatalf("a running, unqueued teardown: got %q, want LOCKING", got)
	}
	coldLockWaitSince.Store(now.UnixMilli() - 125_000)
	setRWHolder("out")
	if got := coldLockStatusLine(now); got != "WAITING out 125" {
		t.Fatalf("queued behind a seal: got %q, want %q", got, "WAITING out 125")
	}
	setRWHolder("")
	if got := coldLockStatusLine(now); got != "WAITING - 125" {
		t.Fatalf("queued between holders: got %q, want %q", got, "WAITING - 125")
	}
	coldLockWaitSince.Store(now.UnixMilli() + 5_000) // a wall clock that stepped back must not print a negative wait
	if got := coldLockStatusLine(now); got != "WAITING - 0" {
		t.Fatalf("clock stepped back: got %q, want %q", got, "WAITING - 0")
	}

	// NWP-20261226-05: the bounded wait for an abandoned op adds the seconds left, rounded up, never negative.
	coldLockWaitSince.Store(now.UnixMilli() - 125_000)
	setRWHolder("out")
	for _, c := range []struct {
		until int64
		want  string
	}{
		{now.UnixMilli() + 150_000, "WAITING out 125 150"},
		{now.UnixMilli() + 500, "WAITING out 125 1"},   // rounded up: half a second left is not "0"
		{now.UnixMilli() - 5_000, "WAITING out 125 0"}, // a passed bound answers 0, never a negative count
		{0, "WAITING out 125"},                         // no bound: the three fields of the queue wait
	} {
		coldLockWaitUntil.Store(c.until)
		if got := coldLockStatusLine(now); got != c.want {
			t.Errorf("wait until %d (now %d): got %q, want %q", c.until, now.UnixMilli(), got, c.want)
		}
	}
}

// The real teardown, queued behind a seal that holds the RW slot, must report WAITING with that seal as the holder,
// and stop reporting it once it takes the slot. Driven through the same seams as coldlock_wait_order_test.go.
func TestColdLockStatusReportsTheRealWait(t *testing.T) {
	dest, _, hold := clwSetup(t)
	t.Cleanup(func() { setRWHolder(""); coldLockWaitSince.Store(0); coldLockWaitUntil.Store(0) })
	hold.take()
	setRWHolder("out") // what triggerRoamWorkerKind publishes for the periodic seal it is running
	parks := coldLockParks.Load()
	clwLock(t, dest, 0) // an explicit lock: the one whose screen is pinned
	clwParked(t, parks)
	got := coldLockStatusLine(time.Now())
	if f := strings.Fields(got); len(f) != 3 || f[0] != "WAITING" || f[1] != "out" {
		t.Fatalf("queued behind the seal: got %q, want WAITING out <secs> (three fields: the queue wait has no bound)", got)
	}
	setRWHolder("") // the seal releases, exactly as triggerRoamWorkerKind's defer does
	hold.give()
	if !clwWaitFor(2*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the teardown never finished after the slot was freed")
	}
	if got := coldLockStatusLine(time.Now()); got != "NONE" {
		t.Fatalf("after the lock: got %q, want NONE", got)
	}
	if op, _ := rwHolderOp.Load().(string); op != "" {
		t.Fatalf("the teardown released the slot but left itself as holder %q", op)
	}
}
