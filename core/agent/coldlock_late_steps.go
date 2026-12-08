package main

import (
	"fmt"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// NWP-20261225-10 (Q183, docs/product-decisions.md 2026-10-20: "the cache drop re-runs once the lane frees"). A cold
// lock that commits while an RW op this daemon abandoned still runs gets workerBusy from btpark, and the gate's
// DROP-CACHES after the stop gets it too (runWorkerHeld's NWP-20261022-02 guard). Before this file nothing re-ran
// them: the lynx run of 2026-12-04 kept the Bluetooth bonds, the location claim and a readable CE for the whole lock.
//
// coldLockLateStep records such a step as pending for the locked uid and starts at most one waiter per uid. The
// waiter re-runs the pending steps, btpark first and then dropcaches, once the RW lane's instance has stopped, and
// only while .coldlock still names that uid. It takes sessionMu with TryLock and holds it while it checks and runs:
// a RESUME holds sessionMu for its whole run, btresume included, so a late btpark can never clear a resumed session's
// bonds. It holds no passphrase: roamd's btpark arm reads only the uid (and drops the keystore-push stash first).
//
// Out of scope here: locrelease, mdrelease, dtrelease and coldsweep (busy in the same run), and a DRM park push after
// a late btpark (that park stays for the resume or the reap).

// coldLockLateBound is how long a waiter waits for the abandoned instance to stop. A variable so tests can shrink it.
var coldLockLateBound = 30 * time.Minute

// coldLockLateWorker is how the waiter dispatches a step: triggerRoamWorker, which takes the RW slot. A variable so a
// test can record the request without a real worker.
var coldLockLateWorker = triggerRoamWorker

// coldLockLateEntry is one uid's pending steps. Its fields are read and written under coldLockLateMu only.
type coldLockLateEntry struct {
	dest       string
	btpark     bool
	dropcaches bool
}

var (
	coldLockLateMu    sync.Mutex
	coldLockLateByUID = map[string]*coldLockLateEntry{}
	// coldLockLateStarts counts the waiters started and coldLockLateActive those still running. Production never
	// reads them; a test does, so "no second waiter" and "the waiter has ended" are facts rather than timing guesses.
	coldLockLateStarts atomic.Int64
	coldLockLateActive atomic.Int64
)

// coldLockLateStep is called by a cold-lock step that answered workerBusy. It records op for uid when the RW lane has
// an abandoned op; busy for any other reason (a slot wait cap, a ctl call still running) is not this case.
func coldLockLateStep(dest, uid, op string) {
	if (op != "btpark" && op != "dropcaches") || uid == "" {
		return
	}
	if laneAbandonedOp(laneRW) == "" {
		return
	}
	coldLockLateMu.Lock()
	e, waiting := coldLockLateByUID[uid]
	if !waiting {
		e = &coldLockLateEntry{dest: dest}
		coldLockLateByUID[uid] = e
	}
	if op == "btpark" {
		e.btpark = true
	} else {
		e.dropcaches = true
	}
	coldLockLateMu.Unlock()
	fmt.Fprintf(os.Stderr, "[logind] cold-lock user %s: %s answered busy behind the abandoned op -- it re-runs once that op ends (Q183, NWP-20261225-10)\n", uid, op)
	if waiting {
		return
	}
	coldLockLateStarts.Add(1)
	coldLockLateActive.Add(1)
	goSafe("coldlock-late-steps", func() {
		defer coldLockLateActive.Add(-1)
		coldLockLateWait(uid, e)
	})
}

// coldLockLateStands is the one ended-lock check of the waiter: true while .coldlock still names uid.
func coldLockLateStands(dest, uid string) bool {
	return coldLockedUID(dest) == uid
}

// coldLockLateLaneRunning reads the RW lane's instance as coldLockWaitAbandoned does.
func coldLockLateLaneRunning() bool {
	switch workerState(laneRW.svc) {
	case "running", "stopping", "restarting":
		return true
	}
	return false
}

// coldLockLateDrop removes uid's entry when it is still e.
func coldLockLateDrop(uid string, e *coldLockLateEntry) {
	coldLockLateMu.Lock()
	if coldLockLateByUID[uid] == e {
		delete(coldLockLateByUID, uid)
	}
	coldLockLateMu.Unlock()
}

// coldLockLateWait is the waiter. It ends when every pending step has run, when the lock has ended, or at the bound.
func coldLockLateWait(uid string, e *coldLockLateEntry) {
	start := time.Now().Round(0) // WALL, not monotonic: the wait spans screen-off suspend (NWP-20260913-18)
	dest := e.dest
	for {
		if !coldLockLateStands(dest, uid) {
			coldLockLateDrop(uid, e)
			fmt.Fprintf(os.Stderr, "[logind] cold-lock user %s: the lock ended before the abandoned op did -- nothing re-run (Q183, NWP-20261225-10)\n", uid)
			return
		}
		if time.Since(start) >= coldLockLateBound {
			coldLockLateDrop(uid, e)
			fmt.Fprintf(os.Stderr, "[logind] cold-lock user %s: the abandoned op still ran after %s -- nothing re-run (Q183, NWP-20261225-10)\n", uid, coldLockLateBound)
			return
		}
		if !coldLockLateLaneRunning() && sessionMu.TryLock() {
			done := coldLockLateRunPending(dest, uid, e, start)
			sessionMu.Unlock()
			if done {
				return
			}
		}
		time.Sleep(coldLockAbandonedPoll)
	}
}

// coldLockLateRunPending runs uid's pending steps in order. The caller holds sessionMu. It answers true when the
// waiter is done (every step ran, or the lock ended, or the bound passed, the entry then removed) and false when a
// step answered busy again and the waiter polls on.
func coldLockLateRunPending(dest, uid string, e *coldLockLateEntry, start time.Time) bool {
	for _, op := range []string{"btpark", "dropcaches"} {
		if !coldLockLateStands(dest, uid) || time.Since(start) >= coldLockLateBound {
			return false // the loop's own checks log the reason and remove the entry
		}
		coldLockLateMu.Lock()
		pending := (op == "btpark" && e.btpark) || (op == "dropcaches" && e.dropcaches)
		coldLockLateMu.Unlock()
		if !pending {
			continue
		}
		out := coldLockLateWorker(dest, op, "x", "", uid, "", nil) // name="x" non-empty for the worker arg check
		if out == workerBusy {
			return false // still busy: btpark stays first, both stay pending
		}
		coldLockLateMu.Lock()
		if op == "btpark" {
			e.btpark = false
		} else {
			e.dropcaches = false
		}
		coldLockLateMu.Unlock()
		fmt.Fprintf(os.Stderr, "[logind] cold-lock user %s: %s re-run after the abandoned op ended: %s (Q183, NWP-20261225-10)\n", uid, op, abandonedReplyToken(out))
		if op == "dropcaches" {
			fmt.Fprintf(os.Stderr, "[logind] cold-lock dropcaches user %s: %s\n", uid, strings.TrimSpace(out))
		}
	}
	coldLockLateMu.Lock()
	defer coldLockLateMu.Unlock()
	if e.btpark || e.dropcaches {
		return false // a step registered while this pass ran: the next poll runs it
	}
	if coldLockLateByUID[uid] == e {
		delete(coldLockLateByUID, uid)
	}
	return true
}
