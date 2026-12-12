package main

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"time"
)

// NWP-20261120-01 (docs/backlog.md §B, "An odrestore the daemon gave up on keeps the roamd worker, ..."; decided
// 2026-11-01 in docs/product-decisions.md, "a worker op the login daemon has given up on is stopped ..."): when
// runWorkerHeld gave up on an odrestore, its roamd instance ran on, and every later op on the lane answered
// workerBusy until it ended (NWP-20261022-02's guard). On frankel one app's restore ran about 3.5 min: from the
// 150 s give-up on, every periodic seal and the sign-out's cutoff, sweepmedia and cutoffwake answered
// ERR-WORKER-BUSY, and the sign-out refused. Now the give-up sends ctl.stop for the lane and waits a bounded time
// for init to stop it. The abandoned record stays, so the next op still discards whatever the stopped instance
// left in $RES. A stop is safe for odrestore since NWP-20261119-09: roamd drops a volume's hold only after the
// copy, the reown and the relabel, so a kill at any point leaves the hold for the next tap or Auto sweep.

// workerStopSamples bounds stopAbandonedWorker's wait for init: this many workerState samples, one per workerTick
// (20 at 500 ms = 10 s). A package var so worker_stop_test.go can set it.
var workerStopSamples = 20

// stopOnGiveUp reports whether runWorkerHeld stops the instance of an op it gave up on: "odrestore", because the
// 2026-11-01 decision names it, and a restore nobody waits for keeps its hold and is retried at the next tap or
// Auto sweep. A seal (`out`) or a sign-in (`in`) is never stopped here: whether any other op is stopped is h50 #2,
// still open with Chester, so those lanes answer busy until the instance ends, as before.
//
// NWP-20261219-01 (moderator ruling R2): and "drmparkpush", the cold lock's push of the DRM park. The teardown sends
// it inside the RW slot it holds, before it publishes pendingLockUID, so the op has one total deadline from its request
// to its stop (workerDeadlineFor): the poll gives up at drmParkPushGiveUp whatever the progress, and the stop ends by
// drmParkPushDeadline. A stop is safe there: the push publishes its head last, so a killed push keeps
// the previous head, and the park is never removed by this op, so it still serves the resume.
//
// NWP-20261227-07 (docs/keystore-dump-at-lock.md §3-§4): and "kspark", the cold lock's push of the app keys, sent at
// the same place under the same rules, with its own pair (ksParkGiveUp, ksParkDeadline). A stop is safe there too: the
// push publishes its head last, so a killed push keeps the previous #keys head, and roamd's cleanup is the only owner
// of the keystore dump. A stopped instance can leave the uid's dump on /data (/data/misc/keystore) until roamd's boot
// sweep or the next reap removes it.
func stopOnGiveUp(op string) bool {
	return op == "odrestore" || op == "drmparkpush" || op == "kspark"
}

// drmparkpush's total deadline (R2: 10 s in all, from the request to the stop of its instance). It is WALL time, read
// from workerNow at runWorkerHeld's entry, so it counts everything the op spends: the synchronous ctl.start, the poll's
// sleeps, the lost-start checks and the stop with its samples. Each of those init calls (a setprop or a getprop with no
// deadline of its own) is bounded by initCallBy, so a slow or wedged init cannot hold the RW slot past the deadline.
//   - drmParkPushGiveUp: the poll gives up this long after the entry, whatever the progress. roamd's own bound sits
//     inside it (DRM_PUSH_LIMIT 7 s plus a 1 s kill), so a running push normally answers first; the give-up catches a
//     late start, a slow key derivation before the agent's timer, or a hung instance or init.
//   - drmParkPushDeadline: the stop and its samples end by this time after the entry. It is 0.5 s short of 10 s, so
//     the dispatch around runWorkerHeld and the scrub of the request fit inside the 10 s as well.
//
// Both are variables only so coldlock_drm_deadline_test.go can run the deadline on the real clock at a small scale.
var drmParkPushGiveUp = 8500 * time.Millisecond
var drmParkPushDeadline = 9500 * time.Millisecond

// kspark's total deadline (NWP-20261227-07, docs/keystore-dump-at-lock.md §3 "Bound"), read and enforced exactly as
// drmparkpush's above. roamd's kspark waits up to 3 s for keystore2's dump, then runs one push under `timeout -k 1 7`,
// so a running op normally answers inside 11 s.
//   - ksParkGiveUp: the poll gives up this long after the entry, whatever the progress.
//   - ksParkDeadline: the stop and its samples end by this time after the entry.
//
// The gate is already in front when the teardown sends kspark, so this pair lengthens only the time before the lock's
// last steps, not anything the user waits on. Variables only so coldlock_keys_test.go can run it at a small scale.
var ksParkGiveUp = 12500 * time.Millisecond
var ksParkDeadline = 13500 * time.Millisecond

// workerNow is the wall clock of a total deadline. A variable so a test can run the deadline on a virtual clock.
var workerNow = time.Now

// workerDeadline is an op's total deadline: giveUpAt ends the poll, endAt ends the stop. The zero value is no deadline:
// the stall budget, the hard cap and workerStopSamples apply, and every init call runs inline, as before.
type workerDeadline struct{ giveUpAt, endAt time.Time }

func (d workerDeadline) set() bool { return !d.endAt.IsZero() }

// passed reports whether the poll's give-up time has come.
func (d workerDeadline) passed() bool { return d.set() && !workerNow().Before(d.giveUpAt) }

// workerDeadlineFor is op's deadline for a run that starts at start; only the cold lock's two pushes have one:
// drmparkpush (drmParkPushGiveUp, drmParkPushDeadline) and kspark (ksParkGiveUp, ksParkDeadline, NWP-20261227-07).
func workerDeadlineFor(op string, start time.Time) workerDeadline {
	switch op {
	case "drmparkpush":
		return workerDeadline{giveUpAt: start.Add(drmParkPushGiveUp), endAt: start.Add(drmParkPushDeadline)}
	case "kspark":
		return workerDeadline{giveUpAt: start.Add(ksParkGiveUp), endAt: start.Add(ksParkDeadline)}
	}
	return workerDeadline{}
}

// initCallBy runs fn, one call to init, and reports whether it returned by at. A zero at runs fn inline, as before.
// Otherwise fn runs through goSafe and this waits for it until at at most. A call still running then finishes on its
// own goroutine, which holds no lane, no slot and no lock; the caller goes on without it.
func initCallBy(at time.Time, job string, fn func()) bool {
	if at.IsZero() {
		fn()
		return true
	}
	left := at.Sub(workerNow())
	if left <= 0 {
		return false
	}
	done := make(chan struct{})
	goSafe(job, func() {
		fn()
		close(done)
	})
	t := time.NewTimer(left)
	defer t.Stop()
	select {
	case <-done:
		return true
	case <-t.C:
		return false
	}
}

// laneCtlMu guards laneCtlLate. laneCtlLate counts, per lane (keyed by svc), the ctl.start and ctl.stop calls that
// laneCtlBy started and that have not returned yet, the ones a deadline left running included.
var laneCtlMu sync.Mutex
var laneCtlLate = map[string]int{}

// laneCtlBy is initCallBy for a ctl.start or a ctl.stop of svc (RF-003, NWP-20261219-01). initCallBy cannot cancel a
// setprop that has not returned by at: it finishes later, on its own goroutine. A late ctl.stop would then stop
// the NEXT op's instance on this lane, and a late ctl.start would start roamd over the next op's request. So every
// such call is counted from before it starts until it returns, and runWorkerHeld answers busy, its request NOT
// written and no start sent, while laneCtlPending(svc) is not 0. A zero at runs fn inline and counts nothing.
//
// RF-004: a count with no call behind it would hold the lane busy until the daemon restarts. initCallBy runs nothing
// when at has already passed, and its goroutine may not have begun when its wait ends. So the call and this function
// race for one claim: the call runs fn only if it claims first, and then removes the count when fn returns; if this
// function claims first, after initCallBy gave up, fn never runs and this function removes the count itself.
func laneCtlBy(at time.Time, svc, job string, fn func()) bool {
	if at.IsZero() {
		fn()
		return true
	}
	laneCtlMu.Lock()
	laneCtlLate[svc]++
	laneCtlMu.Unlock()
	var claimed atomic.Bool
	ok := initCallBy(at, job, func() {
		if !claimed.CompareAndSwap(false, true) {
			return // the caller gave up before this call began and removed its count; fn never runs
		}
		defer laneCtlDone(svc)
		fn()
	})
	if !ok && claimed.CompareAndSwap(false, true) {
		laneCtlDone(svc) // the deadline passed before the call began: no call runs, so nothing is counted
	}
	return ok
}

// laneCtlDone removes one counted ctl call of svc.
func laneCtlDone(svc string) {
	laneCtlMu.Lock()
	laneCtlLate[svc]--
	laneCtlMu.Unlock()
}

// laneCtlPending is the number of svc's ctl.start and ctl.stop calls that have not returned yet.
func laneCtlPending(svc string) int {
	laneCtlMu.Lock()
	defer laneCtlMu.Unlock()
	return laneCtlLate[svc]
}

// workerStateBy is workerState(svc) bounded by at. A read that does not return by at answers "running": an unknown
// state is never taken as stopped, so the lane answers busy and no request is written over a live instance.
func workerStateBy(at time.Time, svc string) string {
	if at.IsZero() {
		return workerState(svc)
	}
	ch := make(chan string, 1)
	if !initCallBy(at, "worker-state", func() { ch <- workerState(svc) }) {
		return "running"
	}
	return <-ch
}

// lostStartBy is runWorkerHeld's #83 lost-start check for an op with a total deadline: the same rule, with each init
// call bounded by the give-up. It returns 1 when it re-fired the start.
func lostStartBy(dl workerDeadline, lane workerLane, op, req, res string) int {
	if _, err := os.Stat(res); !os.IsNotExist(err) {
		return 0
	}
	if _, err := os.Stat(req); err != nil {
		return 0
	}
	if workerStateBy(dl.giveUpAt, lane.svc) != "stopped" {
		return 0
	}
	laneCtlBy(dl.giveUpAt, lane.svc, "worker-start", func() { workerStart(lane.svc) })
	noteLostStart(op)
	return 1
}

// scrubGivenUpRequest removes what a given-up drmparkpush or kspark (NWP-20261227-07) may have left in dest with a
// credential in it (R1: no plaintext credential outlives the call): its request, when no instance read it, and the RW
// lane's staged pass files (roamd's pw, prefix ".pw.roamd."; roamd's push removes them itself on every return, but a
// stopped instance never returns). The caller holds the RW slot, so no other RW request or staged file can be in
// flight; the RO and Cred lanes stage under their own prefixes (".pw.roamdro.", ".pw.roamdcred."), which this pattern
// does not match. Every other op: nothing.
func scrubGivenUpRequest(dest string, lane workerLane, op string) {
	if (op != "drmparkpush" && op != "kspark") || lane.svc != laneRW.svc {
		return
	}
	os.Remove(filepath.Join(dest, lane.req))
	os.Remove(filepath.Join(dest, lane.req+".tmp"))
	staged, _ := filepath.Glob(filepath.Join(dest, ".pw.roamd.*"))
	for _, f := range staged {
		os.Remove(f)
	}
	fmt.Fprintf(os.Stderr, "[logind] worker lane %s: removed the given-up %s request and %d staged pass file(s) (R1)\n", lane.svc, op, len(staged))
}

// stopAbandonedWorker sends ctl.stop for lane's service and waits, at most workerStopSamples samples, for init to
// report it stopped. With a non-zero end (an op's total deadline, NWP-20261219-01) the ctl.stop and every sample are
// bounded by end, and the wait ends at end, whatever the count. It reads the state as runWorkerHeld's busy guard does: anything but running, stopping or
// restarting (an empty value or a failed getprop included) is stopped. The caller holds lane.slot, so no request
// can be published while the instance stops. On an image without the ctl.stop$nowhere_roamd label init refuses the
// setprop, this logs that the op did not stop, and the lane answers busy until it ends, as before this slice.
// It reports whether init stopped the instance (NWP-20261218-02: only then may the caller clear what it left).
func stopAbandonedWorker(lane workerLane, op string, end time.Time) bool {
	if !laneCtlBy(end, lane.svc, "worker-stop", func() { workerStop(lane.svc) }) {
		fmt.Fprintf(os.Stderr, "[logind] worker lane %s: the ctl.stop for the %s op did not return by its deadline -- the lane answers busy until it returns and the op ends\n",
			lane.svc, op)
		return false
	}
	samples := workerStopSamples
	for i := 0; i < samples; i++ {
		if end.IsZero() {
			workerSleep(workerTick)
		} else if wait := end.Sub(workerNow()); wait > 0 {
			workerSleep(min(workerTick, wait)) // NWP-20261219-01: a deadline ends the wait by time, not by count
		} else {
			break
		}
		switch workerStateBy(end, lane.svc) {
		case "running", "stopping", "restarting":
			continue
		}
		fmt.Fprintf(os.Stderr, "[logind] worker lane %s: stopped the %s op this daemon gave up on (2026-11-01)\n", lane.svc, op)
		return true
	}
	if end.IsZero() {
		fmt.Fprintf(os.Stderr, "[logind] worker lane %s: the %s op did not stop within %d samples -- the lane answers busy until it ends\n",
			lane.svc, op, samples)
		return false
	}
	fmt.Fprintf(os.Stderr, "[logind] worker lane %s: the %s op did not stop by its deadline -- the lane answers busy until it ends\n",
		lane.svc, op)
	return false
}
