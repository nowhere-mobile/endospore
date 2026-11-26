package main

// NWP-20261217-18: the Wi-Fi recovery observer. EVIDENCE only.
//
// Backlog rows (docs/backlog.md section B): "The phone drops its own Wi-Fi at sign-out and at sign-in, ..." and "After a
// user switch on husky 0.5.61, Wi-Fi rejoined its network with no internet for minutes ...". The platform's own
// user-switch handling drops Wi-Fi (NWP-20261122-30); that is settled and this file attributes no caller. What is not
// known is how long the network takes to come back after a switch, and why it sometimes does not come back for minutes.
//
// One observation per switch (sign-in, resume, and the first SWITCH handed to the gate at log-off or cold lock). It
// lives in RAM only, holds no session identity and no network identifier, and ends 60 s after it starts:
//
//   - at most THREE snapshots, at 20, 40 and 52 s after the switch, through roamd's read-only `wifirecovery` op
//     (WRa, NOWHERE-2095). Clock timers only; never periodic polling. A snapshot is never taken beside another
//     worker op: admission counts every triggerRoamWorkerKind and runWorkerHeld call from entry to return, and a
//     busy target waits for the count to reach zero. Targets that elapse while busy coalesce into ONE snapshot.
//   - a passive note of every completed store read of this daemon (s3GetMax, capGetMaxOpt): time only.
//   - three resolver counters (empty discovery, kept list, DoT unreachable), as deltas over the window.
//
// At the end: one login.log line, and three closed gate.log lines (wifi-recovery-status, -valid, -store).
//
// ⚠ Before WRa lands roamd answers ERR-LANE; every such reply is a snapshot with every field -1. Safe alone.

import (
	"fmt"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	wifiRecWindow = 60 * time.Second // origin to the absolute deadline; it never extends
	wifiRecBudget = 8 * time.Second  // how long the observer waits for one snapshot's reply
	wifiRecSlots  = 60001            // one bit per millisecond offset from origin, 0..60000
)

// wifiRecTargets are the snapshot times after the switch. Three, never more.
var wifiRecTargets = []time.Duration{20 * time.Second, 40 * time.Second, 52 * time.Second}

// wifiRecClockT is the observer's clock. Tests replace it with a fake one: no test waits 60 real seconds.
type wifiRecClockT interface {
	Now() time.Time
	After(d time.Duration) <-chan time.Time
}

type wifiRecRealClock struct{}

// Now is a WALL instant (Round(0) drops the monotonic reading), so a deadline passed in suspend is seen at wake.
func (wifiRecRealClock) Now() time.Time                         { return time.Now().Round(0) }
func (wifiRecRealClock) After(d time.Duration) <-chan time.Time { return time.After(d) }

var (
	wifiRecClock wifiRecClockT = wifiRecRealClock{}
	// wifiRecRun is one snapshot: line 2 since_ms, line 4 (uid) until_ms, no credential. Tests replace it.
	wifiRecRun = func(dest string, since, until int64) string {
		return triggerRoamWorker(dest, "wifirecovery", strconv.FormatInt(since, 10), "", strconv.FormatInt(until, 10), "", nil)
	}
	// wifiRecLogf writes login.log (the daemon's stderr). Tests replace it. nil (the default) means "the daemon's
	// stderr as it was when the observation began": wifiRecoveryStart binds it once, on the starting goroutine.
	wifiRecLogf func(format string, a ...any)
	// wifiRecIdle is a test seam: called with "wait" when the observer blocks between targets and "run" when it waits
	// for a snapshot's reply, after its timer of d is armed.
	wifiRecIdle = func(state string, d time.Duration) {}
)

// The resolver's passive counters (resolver.go). Every event, never only the rate-limited log line.
var (
	wifiRecResEmpty atomic.Int64 // refreshNet: discovery found no resolver
	wifiRecResKept  atomic.Int64 // refreshNet: discovery was empty and the kept list was selected
	wifiRecResDot   atomic.Int64 // dotUnreachable: every call
)

// wifiRecSnap is one parsed `wifirecovery` reply. -1 = unavailable in every field.
type wifiRecSnap struct {
	status, sw, valid, vr, ping, arp, auto, dns, http, https int64
}

func wifiRecUnread() wifiRecSnap {
	return wifiRecSnap{-1, -1, -1, -1, -1, -1, -1, -1, -1, -1}
}

// The reply contract, shared with WRa byte for byte. Anything else (ERR-LANE, ERR-*, busy, extra text) is unread.
var wifiRecReplyRe = regexp.MustCompile(`^wifirecovery status=(-1|1|2) sw=(-1|0|[1-9][0-9]{0,8}) valid=(-1|0|[1-9][0-9]{0,8}) ` +
	`vr=(-1|0|1) ping=(-1|0|1) arp=(-1|[0-3]) auto=(-1|0|1) ` +
	`dns=(-1|0|[1-9][0-9]{0,5}) http=(-1|0|[1-9][0-9]{0,5}) https=(-1|0|[1-9][0-9]{0,5})$`)

// wifiRecParse reads one reply for a request window of window ms. An inconsistent reply is unread: a switch after
// until, or a validation with no switch to measure it from, or one after until.
func wifiRecParse(line string, window int64) wifiRecSnap {
	m := wifiRecReplyRe.FindStringSubmatch(strings.TrimRight(line, "\r\n"))
	if m == nil {
		return wifiRecUnread()
	}
	var v [10]int64
	for i := range v {
		n, err := strconv.ParseInt(m[i+1], 10, 64)
		if err != nil {
			return wifiRecUnread()
		}
		v[i] = n
	}
	s := wifiRecSnap{v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9]}
	if s.status == -1 || s.sw > window || (s.valid >= 0 && (s.sw < 0 || s.sw+s.valid > window)) {
		return wifiRecUnread()
	}
	return s
}

// wifiRecObs is one observation. The fields below the line are guarded by wifiRecMu.
type wifiRecObs struct {
	label    string // signin, togate or resume: a fixed word, never an identity
	dest     string // worker routing only, never written to a log
	origin   time.Time
	deadline time.Time
	wake     chan struct{} // cap 1: admission reached zero, or a read after a known validation
	stop     chan struct{} // closed once, when a newer observation supersedes this one
	done     chan struct{} // closed after the summary is written
	res0     [3]int64
	// logf is the summary's writer, bound by wifiRecoveryStart (wifiRecLogTo). The observation outlives the sign-in
	// by up to wifiRecWindow, so its goroutine must not read os.Stderr itself: a test that swaps os.Stderr around
	// a sign-in (captureStderr) would race with it, and the summary would land in whichever test held stderr then.
	logf func(format string, a ...any)
	// clock, runFn and idle are wifiRecClock, wifiRecRun and wifiRecIdle as they were at the start, for the same
	// reason: the goroutine reads only its own observation, never a hook another test may be replacing.
	clock wifiRecClockT
	runFn func(dest string, since, until int64) string
	idle  func(state string, d time.Duration)

	superseded bool
	ended      bool
	snaps      int
	deferred   int
	best       wifiRecSnap
	haveBest   bool
	complete   bool // best is a status=1 reply: a partial never replaces it
	reads      [wifiRecSlots/64 + 1]uint64
}

var (
	wifiRecMu               sync.Mutex
	wifiRecCur              *wifiRecObs
	wifiRecOps              int    // triggerRoamWorkerKind calls between entry and return, wifirecovery excluded
	wifiRecHeld             int    // runWorkerHeld calls between entry and return, wifirecovery excluded
	wifiRecInFlight         bool   // a snapshot's runner has not returned yet (it may outlive its observation)
	wifiRecSwitchOfferedGen uint64 // pendingSwitchGen of the SWITCH POLL-REAP handed out last: a redelivery starts nothing
)

func wifiRecSignal(o *wifiRecObs) {
	select {
	case o.wake <- struct{}{}:
	default:
	}
}

// wifiRecoveryEnter registers a worker call for admission and returns its release. Call it as
// `defer wifiRecoveryEnter(op, held)()` at the very top: it never blocks but on its own mutex.
func wifiRecoveryEnter(op string, held bool) func() {
	if op == "wifirecovery" {
		return func() {}
	}
	wifiRecMu.Lock()
	if held {
		wifiRecHeld++
	} else {
		wifiRecOps++
	}
	wifiRecMu.Unlock()
	return func() {
		wifiRecMu.Lock()
		if held {
			wifiRecHeld--
		} else {
			wifiRecOps--
		}
		o := wifiRecCur
		idle := wifiRecOps == 0 && wifiRecHeld == 0 && !wifiRecInFlight
		wifiRecMu.Unlock()
		if idle && o != nil {
			wifiRecSignal(o)
		}
	}
}

// wifiRecAdmit checks admission and reserves the snapshot under ONE lock: no worker call may start between the check
// and the reservation being visible.
func (o *wifiRecObs) admit() bool {
	wifiRecMu.Lock()
	defer wifiRecMu.Unlock()
	if o.ended || o.superseded || wifiRecCur != o || wifiRecOps != 0 || wifiRecHeld != 0 || wifiRecInFlight {
		return false
	}
	wifiRecInFlight = true
	o.snaps++
	return true
}

// wifiRecRelease ends a runner's reservation, when the runner itself returns, and wakes whichever observation is
// current.
func wifiRecRelease() {
	wifiRecMu.Lock()
	wifiRecInFlight = false
	o := wifiRecCur
	idle := wifiRecOps == 0 && wifiRecHeld == 0
	wifiRecMu.Unlock()
	if idle && o != nil {
		wifiRecSignal(o)
	}
}

// wifiRecLogTo is the writer an observation keeps for its summary: the test hook when one is set, otherwise the
// daemon's stderr read NOW, on the caller's goroutine. The daemon never reassigns os.Stderr, so on a phone this is
// the same login.log as before; only the moment of the read moves out of the observer's goroutine.
func wifiRecLogTo() func(format string, a ...any) {
	if f := wifiRecLogf; f != nil {
		return f
	}
	w := os.Stderr
	return func(format string, a ...any) { fmt.Fprintf(w, format, a...) }
}

// wifiRecoveryStart begins an observation at this instant. Bookkeeping only: it never calls a worker or waits, so
// it may run just before a reply. A running observation ends as superseded (status 3).
func wifiRecoveryStart(dest, label string) {
	now := wifiRecClock.Now()
	o := &wifiRecObs{label: label, dest: dest, origin: now, deadline: now.Add(wifiRecWindow),
		wake: make(chan struct{}, 1), stop: make(chan struct{}), done: make(chan struct{})}
	o.res0 = [3]int64{wifiRecResEmpty.Load(), wifiRecResKept.Load(), wifiRecResDot.Load()}
	o.logf, o.clock, o.runFn, o.idle = wifiRecLogTo(), wifiRecClock, wifiRecRun, wifiRecIdle
	wifiRecMu.Lock()
	if old := wifiRecCur; old != nil && !old.ended && !old.superseded {
		old.superseded = true
		close(old.stop)
	}
	wifiRecCur = o
	wifiRecMu.Unlock()
	goSafe("wifi-recovery", o.run)
}

// wifiRecoveryReapOffered is called just before POLL-REAP writes its reply: the chooser may switch the moment it reads
// that line, so the origin (since_ms) must already be taken. gen is the SWITCH queue's generation (pendingSwitchGen),
// read with act: the first delivery of each generation starts a togate observation and a redelivery starts nothing.
// Every queue, retire or replace of the SWITCH bumps the generation, so a SWITCH queued after an ACK starts its own
// observation even when no other reply came between the two.
func wifiRecoveryReapOffered(dest, act string, gen uint64) {
	first := false
	wifiRecMu.Lock()
	if strings.HasPrefix(act, "SWITCH ") {
		first = gen != wifiRecSwitchOfferedGen
		wifiRecSwitchOfferedGen = gen
	}
	wifiRecMu.Unlock()
	if first {
		wifiRecoveryStart(dest, "togate")
	}
}

// wifiRecoveryStoreRead notes that this daemon completed a store read: the time only.
func wifiRecoveryStoreRead() {
	now := wifiRecClock.Now()
	wifiRecMu.Lock()
	o := wifiRecCur
	if o == nil || o.ended {
		wifiRecMu.Unlock()
		return
	}
	off := now.Sub(o.origin).Milliseconds()
	if off >= 0 && off < wifiRecSlots {
		o.reads[off/64] |= 1 << uint(off%64)
	}
	known := o.haveBest && o.best.valid >= 0
	wifiRecMu.Unlock()
	if known {
		wifiRecSignal(o)
	}
}

// firstReadLocked is the first read offset >= from, or -1.
func (o *wifiRecObs) firstReadLocked(from int64) int64 {
	if from < 0 {
		return -1
	}
	for off := from; off < wifiRecSlots; off++ {
		w := o.reads[off/64]
		if w == 0 {
			off |= 63
			continue
		}
		if w&(1<<uint(off%64)) != 0 {
			return off
		}
	}
	return -1
}

// recovered: VALIDATED is known and a store read completed after it.
func (o *wifiRecObs) recovered() bool {
	wifiRecMu.Lock()
	defer wifiRecMu.Unlock()
	return o.haveBest && o.best.valid >= 0 && o.firstReadLocked(o.best.sw+o.best.valid) >= 0
}

// base is the instant targets count from: the switch once a reply has placed it, else origin.
func (o *wifiRecObs) base() time.Time {
	wifiRecMu.Lock()
	defer wifiRecMu.Unlock()
	if o.haveBest && o.best.sw >= 0 {
		return o.origin.Add(time.Duration(o.best.sw) * time.Millisecond)
	}
	return o.origin
}

func (o *wifiRecObs) record(s wifiRecSnap) {
	wifiRecMu.Lock()
	defer wifiRecMu.Unlock()
	switch {
	case s.status == 1:
		o.best, o.haveBest, o.complete = s, true, true
	case s.status == 2 && !o.complete:
		o.best, o.haveBest = s, true
	}
}

func (o *wifiRecObs) run() {
	defer close(o.done)
	next := 0         // the first target not yet consumed
	deferredUpTo := 0 // targets before this index were counted as deferred
	for {
		now := o.clock.Now()
		select {
		case <-o.stop:
			o.finish()
			return
		default:
		}
		if !now.Before(o.deadline) || o.recovered() {
			break
		}
		base := o.base()
		due := 0
		for next+due < len(wifiRecTargets) && !now.Before(base.Add(wifiRecTargets[next+due])) {
			due++
		}
		if due > 0 {
			if now.Add(wifiRecBudget).After(o.deadline) {
				next = len(wifiRecTargets) // no snapshot fits before the deadline any more
				continue
			}
			if o.admit() {
				next += due // every elapsed target in ONE snapshot: no catch-up burst
				o.snapshot(now)
				continue
			}
			if next+due > deferredUpTo {
				wifiRecMu.Lock()
				o.deferred += next + due - max(deferredUpTo, next)
				wifiRecMu.Unlock()
				deferredUpTo = next + due
			}
		}
		until := o.deadline
		if next+due < len(wifiRecTargets) {
			if t := base.Add(wifiRecTargets[next+due]); t.Before(until) {
				until = t
			}
		}
		if due > 0 {
			if t := o.deadline.Add(-wifiRecBudget + time.Millisecond); t.Before(until) {
				until = t
			}
		}
		d := until.Sub(now)
		if d < time.Millisecond {
			d = time.Millisecond
		}
		tm := o.clock.After(d)
		o.idle("wait", d)
		select {
		case <-tm:
		case <-o.wake:
		case <-o.stop:
		}
	}
	o.finish()
}

// snapshot runs one reserved snapshot and waits at most wifiRecBudget for it. The reservation is released by the
// runner when it returns, never by this wait: a runner that outlives its observation still blocks the next one.
func (o *wifiRecObs) snapshot(now time.Time) {
	since, until := o.origin.UnixMilli(), now.UnixMilli()
	ch := make(chan string, 1)
	dest := o.dest
	goSafe("wifi-recovery-snapshot", func() {
		released := false
		defer func() {
			if !released {
				wifiRecRelease() // a runner that panicked still ends its reservation
			}
		}()
		line := o.runFn(dest, since, until)
		released = true
		wifiRecRelease() // before the reply is handed over, so its wake is spent below and not on a spurious loop
		ch <- line
	})
	tm := o.clock.After(wifiRecBudget)
	o.idle("run", wifiRecBudget)
	select {
	case line := <-ch:
		o.record(wifiRecParse(line, until-since))
		select { // the runner's own release signal: this observer just took the reply it announced
		case <-o.wake:
		default:
		}
	case <-tm:
	case <-o.stop:
	}
}

// wifiRecDur prints a duration for login.log: "-" when unavailable.
func wifiRecDur(v int64) string {
	if v < 0 {
		return "-"
	}
	return strconv.FormatInt(v, 10)
}

func (o *wifiRecObs) finish() {
	wifiRecMu.Lock()
	o.ended = true
	if wifiRecCur == o {
		wifiRecCur = nil
	}
	b := wifiRecUnread()
	if o.haveBest {
		b = o.best
	}
	status := int64(-1)
	switch {
	case o.superseded:
		status = 3
	case b.valid >= 0:
		status = 1
	case o.haveBest:
		status = 2
	}
	sw := int64(0)
	valid, store, prior := int64(-1), int64(-1), int64(-1)
	if b.sw >= 0 {
		sw = 1
		if r := o.firstReadLocked(b.sw); r >= 0 {
			prior = r - b.sw
		}
		if b.valid >= 0 {
			valid = b.valid
			if r := o.firstReadLocked(b.sw + b.valid); r >= 0 {
				store = r - b.sw
			}
		}
	}
	snaps, deferred := o.snaps, o.deferred
	wifiRecMu.Unlock()
	empty := wifiRecResEmpty.Load() - o.res0[0]
	kept := wifiRecResKept.Load() - o.res0[1]
	dot := wifiRecResDot.Load() - o.res0[2]
	o.logf("[logind] wifi-recovery op=%s status=%d switch=%d valid=%s store=%s prior=%s snaps=%d deferred=%d "+
		"ping=%d arp=%d autojoin=%d dns=%d http=%d https=%d empty=%d kept=%d dot=%d\n",
		o.label, status, sw, wifiRecDur(valid), wifiRecDur(store), wifiRecDur(prior), snaps, deferred,
		b.ping, b.arp, b.auto, b.dns, b.http, b.https, empty, kept, dot)
	// gate.log: three closed lines, integers only. No label, switch offset or count beyond these.
	gateLog("wifi-recovery-status", "n", int(status))
	gateLog("wifi-recovery-valid", "ms", int(valid))
	gateLog("wifi-recovery-store", "ms", int(store))
}

// wifiRecoveryFullBody notes a store read that returned its whole body (n bytes, read under bound max, 0 = none). A
// body as long as its bound may have been cut by limitBody, so it is not a completed read.
func wifiRecoveryFullBody(n, max int64) {
	if max > 0 && n >= max {
		return
	}
	wifiRecoveryStoreRead()
}
