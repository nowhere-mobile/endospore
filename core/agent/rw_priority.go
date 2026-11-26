package main

import (
	"fmt"
	"os"
	"sync/atomic"
	"time"
)

// NWP-20261211-12: backlog row "Interactive work waits behind the Auto sweep on the one roam worker: Profile actions,
// the VPN step and app data restores queue behind fetches that hold it for up to 137 s". The RW lane's slot is one
// FIFO channel (workerSlot), so a Profile action, the VPN step or an app data restore that queued behind the sweep's
// NEXT app fetch waited that whole fetch as well as the one already running. This file gives the queue one class: a
// queued priority op takes the slot before a queued app fetch.
//
// The channel stays the slot. end_unsaved.go and logoff_cutoff.go take laneRW.slot directly; those sign-out paths
// never yield and need not, and a second lock beside the channel would let them and triggerRoamWorkerKind disagree on
// who holds roam.req. A yield is therefore a release and a re-acquire of the same channel, never a separate queue.

// rwBulkOp reports whether op is an RW op that yields the slot to queued priority ops: "materializeapp" only.
//
// The rule: a sweep's or a tap's app fetch yields to every queued priority op (rwPriorityOp). It still runs after at
// most rwYieldMax of yielding, so it is never starved, even when priority ops keep queueing. The hold of the op ALREADY
// running is NOT shortened: an op that queues behind a running fetch still waits that fetch out (up to 137 s measured).
// Taking the fetch out of the slot is a separate slice, not this one.
//
// odrestore is NOT bulk although it also fetches: it is an app data restore, which the row lists among the waiters, and
// it is the tap a user is watching (NWP-20260825-11, userOpWaiting).
func rwBulkOp(op string) bool {
	return op == "materializeapp"
}

// rwPriorityOp reports whether op, with seal kind kind, counts as a queued priority op in rwPrioWaiting. False for a
// bulk op and for a periodic seal (op "out" with kind "", the background seal; a promote seal also passes kind ""): the
// row asks priority for user-initiated and short ops, and a background seal is neither. True for every other RW op, a
// manual ("manual") or sign-out ("logoff", "logoff-pinned") seal included. The caller checks the lane.
func rwPriorityOp(op, kind string) bool {
	if rwBulkOp(op) {
		return false
	}
	if op == "out" && kind == "" {
		return false
	}
	return true
}

// rwPrioWaiting counts the RW priority ops queued for the slot: raised before the unbounded send, lowered right after
// the acquire (never below 0, as userOpWaiting).
var rwPrioWaiting atomic.Int32

// rwYieldMax bounds how long one bulk op keeps yielding. A var so tests can shrink it.
var rwYieldMax = 120 * time.Second

// rwYieldPause is how long a yielding bulk op stays off the slot before it queues again.
const rwYieldPause = 50 * time.Millisecond

// rwYield is called by a bulk op right after it acquired the RW slot. While a priority op is queued and less than
// rwYieldMax has passed, it releases the slot, sleeps rwYieldPause and queues for it again. It returns holding the
// slot. When it yielded, it logs one line with the op and the uid only.
func rwYield(lane workerLane, op, uid string) {
	if rwPrioWaiting.Load() <= 0 {
		return
	}
	t0 := time.Now()
	n := 0
	for rwPrioWaiting.Load() > 0 && time.Since(t0) < rwYieldMax {
		<-lane.slot
		time.Sleep(rwYieldPause)
		lane.slot <- struct{}{}
		n++
	}
	if n > 0 {
		fmt.Fprintf(os.Stderr, "[logind] worker op=%s uid=%s yielded the RW slot %d time(s), %dms, to queued interactive ops (NWP-20261211-12)\n",
			op, uid, n, time.Since(t0).Milliseconds())
	}
}
