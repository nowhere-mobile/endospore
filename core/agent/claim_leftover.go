package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"strings"
	"time"
)

// CLAIM-LEFTOVER (NWP-20270107-25): the gate asks before it removes a user outside the sign-out's queue.
//
// When Android restarts without a power-off, this daemon runs on and the gate's process is new. The gate then removes
// the session's user in its parked sweep or its boot wipe, while this daemon may still be saving that user. To a save, a
// file deleted under it is one the app removed, so a short copy replaces the good one. Backlog row: "A framework restart
// re-runs nowhere.rc's `sys.boot_completed=1` action ...", part (a). The save is stopped by the sign-out's own request
// (seal_stop.go; docs/product-decisions.md, 2026-10-28): a stopped save leaves the stored copy as it was.
//
// "CLAIM-LEFTOVER\n<uid>\n" gets one line back:
//
//	OK      no save of this user runs, and none starts for leftoverClaimFor: remove it.
//	QUEUED  its sign-out or cold lock runs, and removes or parks the user itself: ask again later.
//	PARKED  it is cold-locked and waits for its owner.
//	BUSY    a save did not end within leftoverClaimWait, or a session with this id has just begun: do not remove it.
//	ERR     not the id of a secondary user.
//
// WHY THE ANSWER IS BUILT IN THIS ORDER:
//   - It is answered outside sessionMu: a CLEAN-STORAGE can hold that for half a minute, and the gate waits 15 s.
//   - QUEUED comes first: that teardown's last save must not be stopped. When it fails, the daemon queues nothing for the
//     user (rearmRoamSession); the gate asks on and is told OK then.
//   - PARKED: a cold lock can land after the gate's sweep has read GET-COLDLOCK. runWorkerHeld refuses that user's saves
//     already, so there is nothing to claim.
//   - The claim stands before the stop request: a save that waits behind the running one is then refused when it reaches
//     the slot.
//   - A save this daemon gave up on is looked for before the lane's holder is read: while it still runs, every other op
//     takes the lane for a moment only to be told that it is busy, and the name of such an op would give an OK beside a
//     running save. It is looked for once more before every OK, behind the lane and behind the name of another op: the
//     save that held the lane may have been given up on meanwhile.
//   - The announce is read and the stop request raised in one hold of pendingReapMu. A sign-out takes the announce under
//     that lock and drops the request before its own save runs, so a request raised here never reaches a sign-out's save.
//   - An op other than a save does not hold the answer up: only a save publishes what it reads in the user's folders. Nor
//     does a sign-out's save: behind the QUEUED check it is another user's (setLogoffInFlight comes before the announce),
//     it reads nothing of this user, and it can take many minutes. It is never stopped.
//   - The queue and the cold lock are looked at once more before the OK: either can begin during the wait, and the gate
//     must not remove a user that has just been parked.
//   - BUSY ends only its own wait: the sweep and the boot wipe can ask at the same time, and the other one may still wait
//     or may have been told OK. So a claim counts the requests that wait, and only an OK starts its three minutes.
//   - A session with that id that began during the wait has ended the claim (markRoamSession). The answer is BUSY then:
//     the gate must not remove a user whom somebody has just resumed. The new marker and the end of the claim are one
//     step under roamSessionMu, and the OK is given under it too: no OK comes once the new marker can be read.
//   - The session marker is not touched here: Android can still refuse the removal. CLEAN-STORAGE, which the gate sends
//     once Android has accepted it, clears it.
//
// A save that is just past runWorkerHeld's guards when the stop request is raised drops it (dropSealStop) and runs on.
// The answer is then BUSY, and the next question raises it again.

var (
	// leftoverClaimWait is how long one request waits for a running save to end; each look at the abandoned instance's
	// state is bounded by leftoverStateWait. Together they stay under the 15 s the gate waits.
	leftoverClaimWait = 10 * time.Second
	leftoverStateWait = 2 * time.Second
	// leftoverClaimFor is how long a claim stands after an OK: longer than a removal takes, and a user that is still
	// there after it is saved again.
	leftoverClaimFor = 3 * time.Minute
	// leftoverStopHook is for tests only: called between the read of the announce and the stop request.
	leftoverStopHook func()
)

// leftoverClaim is one user's claim: the requests that wait for a save to end, and the end of the time an OK started.
// until keeps time.Now's monotonic reading, so the clock the network sets after a restart cannot shorten it.
type leftoverClaim struct {
	waiting int
	until   time.Time
}

// leftoverClaims holds the claims by uid. Guarded by pendingReapMu, as the teardown queue is.
var leftoverClaims = map[string]*leftoverClaim{}

// leftoverClaimedLocked reports whether uid is claimed. The caller holds pendingReapMu.
func leftoverClaimedLocked(uid string) bool {
	c := leftoverClaims[uid]
	return c != nil && (c.waiting > 0 || time.Now().Before(c.until))
}

func leftoverClaimed(uid string) bool {
	pendingReapMu.Lock()
	defer pendingReapMu.Unlock()
	return leftoverClaimedLocked(uid)
}

// beginLeftoverClaim makes uid claimed while the caller waits. The entry it returns is how the caller sees, at the end,
// that no session with this id began meanwhile.
func beginLeftoverClaim(uid string) *leftoverClaim {
	pendingReapMu.Lock()
	defer pendingReapMu.Unlock()
	c := leftoverClaims[uid]
	if c == nil {
		c = &leftoverClaim{}
		leftoverClaims[uid] = c
	}
	c.waiting++
	return c
}

// endLeftoverWait ends one request's wait without an OK. Another request's wait, and the time an OK gave, stand.
func endLeftoverWait(uid string, c *leftoverClaim) {
	pendingReapMu.Lock()
	defer pendingReapMu.Unlock()
	c.waiting--
	if leftoverClaims[uid] == c && !leftoverClaimedLocked(uid) {
		delete(leftoverClaims, uid)
	}
}

// grantLeftoverClaim ends one request's wait with an OK and starts the claim's time. False: a session with this id began
// meanwhile, and the claim is gone. It takes roamSessionMu first, so it waits for a marker that is being written.
func grantLeftoverClaim(uid string, c *leftoverClaim) bool {
	roamSessionMu.Lock()
	defer roamSessionMu.Unlock()
	pendingReapMu.Lock()
	defer pendingReapMu.Unlock()
	c.waiting--
	if leftoverClaims[uid] != c {
		return false
	}
	c.until = time.Now().Add(leftoverClaimFor)
	return true
}

// dropLeftoverClaim ends uid's claim: Android gives out ids from 10 again after a restart, and a new session has this one.
func dropLeftoverClaim(uid string) {
	pendingReapMu.Lock()
	delete(leftoverClaims, uid)
	pendingReapMu.Unlock()
}

// leftoverTeardown answers QUEUED while a sign-out or a cold lock of uid runs or is queued for the gate, PARKED while uid
// is cold-locked, and "" otherwise.
func leftoverTeardown(dest, uid string) string {
	pendingReapMu.Lock()
	queued := uid == pendingSwitchUID || uid == pendingReapUID || uid == pendingLockUID
	pendingReapMu.Unlock()
	if queued || logoffInFlight(uid) || coldLockTeardownRunningFor(uid) {
		return "QUEUED"
	}
	if coldLockedUID(dest) == uid {
		return "PARKED"
	}
	return ""
}

// abandonedSaveRuns reports whether a save this daemon gave up on still runs. "(daemon start)" counts as one: a daemon
// that has just started cannot tell what its previous life left running (abandonedAtDaemonStart).
func abandonedSaveRuns() bool {
	if op := laneAbandonedOp(laneRW); op != "out" && op != "(daemon start)" {
		return false
	}
	switch workerStateBy(workerNow().Add(leftoverStateWait), laneRW.svc) {
	case "running", "stopping", "restarting":
		return true
	}
	return false
}

// leftoverSavesEnded stops a running save and waits for it, at most wait. False: a save may still run. The caller has
// claimed the user, so no save of it starts any more.
func leftoverSavesEnded(dest string, wait time.Duration) bool {
	if abandonedSaveRuns() {
		return false
	}
	pendingReapMu.Lock()
	kind := sealRunKind
	op, _ := rwHolderOp.Load().(string)
	otherOp := (op != "" && op != "out") || kind == "logoff"
	var err error
	if !otherOp && (kind == "periodic" || kind == "manual" || kind == "promote") {
		if leftoverStopHook != nil {
			leftoverStopHook()
		}
		err = requestSealStop(dest)
	}
	pendingReapMu.Unlock()
	if err != nil {
		fmt.Fprintf(os.Stderr, "[logind] claim-leftover: could not raise the stop request over the %s save: %v\n", kind, err)
	}
	if otherOp {
		return !abandonedSaveRuns() // the save this op followed may have been given up on since the first look
	}
	t := time.NewTimer(wait)
	defer t.Stop()
	select {
	case laneRW.slot <- struct{}{}:
		<-laneRW.slot
	case <-t.C:
		return false
	}
	return !abandonedSaveRuns()
}

// claimLeftover decides one request and returns its reply line. line is the uid line without its LF; haveLF says whether
// the LF was there.
func claimLeftover(dest, line string, haveLF bool) string {
	uid := strings.TrimRight(line, "\r")
	if !haveLF || !rerunReapUIDOK(uid) {
		return "ERR"
	}
	if r := leftoverTeardown(dest, uid); r != "" {
		return r
	}
	wait := leftoverClaimWait // read before the claim shows that this request waits: a test changes it for the next one
	c := beginLeftoverClaim(uid)
	if !leftoverSavesEnded(dest, wait) {
		endLeftoverWait(uid, c)
		return "BUSY"
	}
	if r := leftoverTeardown(dest, uid); r != "" {
		endLeftoverWait(uid, c)
		return r
	}
	if !grantLeftoverClaim(uid, c) {
		return "BUSY"
	}
	return "OK"
}

// handleClaimLeftover reads "<uid>\n", answers one line and logs it. refusedGateOnlyCaller has already refused a caller
// outside user 0. A caller that has gone does not cancel it: the boot wipe removes without an answer, so a late claim must
// still count.
func handleClaimLeftover(conn net.Conn, r *bufio.Reader, dest string) {
	conn.SetDeadline(time.Now().Add(leftoverClaimWait + 10*time.Second))
	line, err := r.ReadString('\n')
	line = strings.TrimSuffix(line, "\n")
	reply := claimLeftover(dest, line, err == nil)
	u := strings.TrimRight(line, "\r")
	if reply == "ERR" {
		u = "?"
	}
	fmt.Fprintf(os.Stderr, "[logind] claim-leftover user %s: %s\n", u, reply)
	if reply == "BUSY" {
		answerBusy(conn, "CLAIM-LEFTOVER", busySealInFlight)
		return
	}
	fmt.Fprintf(conn, "%s\n", reply)
}
