package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// NWP-20261005-01: hold the periodic seal back while the #130 AUTO sweep materialises apps.
//
// Field-measured on frankel 0.5.41 (ticket NW-47c7b5845145, Chester: "Auto install too slow" -- 16 of 24 apps in
// seven hours): each app's own work held the worker slot for 17 s to 5 min (materializeapp) and seconds
// (odrestore), but the periodic seal held it for 4 to 47 MINUTES at a time (out: 780 s, 1374 s, 1705 s, 2827 s),
// and the sweep's ops queued behind it -- odrestore "waited 761045ms" and "waited 1285600ms" for the slot. About
// two minutes of real work per app plus up to one whole seal of waiting, i.e. the ~26 minutes per app observed.
//
// The per-app window (odMaterializeUntil, #204) cannot cover this: it is opened by MATERIALIZE-APP and CLOSED by
// RESTORE-ODDATA -- correct for one tap, but in a sweep the NEXT app's MATERIALIZE-APP arrives only after the
// chooser has installed the APK set, and a periodic seal starts in exactly that gap. userInitiatedOp's priority
// decides only who goes NEXT; it cannot interrupt a seal that already holds the slot.
//
// So the sweep holds a lease of its own: AUTO-SWEEP 1 at the start, renewed by every MATERIALIZE-APP while it is
// live, AUTO-SWEEP 0 at the end. The lease self-expires (autoSweepLease) so a chooser that dies mid-sweep cannot
// suppress seals for long, and it never holds a seal back more than autoSweepMaxSealGap: once that long has passed
// since the last seal started (or since the sweep began, if none has this session), one periodic seal runs anyway.
// Cost, accepted with Chester 2026-10-05: during a sweep a crash or power-off can lose up to that gap of changes
// instead of one sync interval. NWP-20261011-01: that gap is now the profile's choice (seal_hold.go), with this
// 30 minutes as its default, counted from the anchor the sweep shares with the materialise window (od_window.go).

var (
	// autoSweepUntil is when the sweep's lease lapses; zero when no sweep is live. Guarded by pendingReapMu.
	autoSweepUntil time.Time
	// autoSweepBegan is when the live sweep started. Guarded by pendingReapMu.
	autoSweepBegan time.Time
	// autoSweepBeganWall is autoSweepBegan on the WALL clock, for the "ended after" line only. NWP-20261127-05:
	// the monotonic reading stops while the phone sleeps (frankel 0.5.52, NW-84c1d80f5001: a 4 h 20 min sweep
	// logged 4389 s). Guarded by pendingReapMu.
	autoSweepBeganWall time.Time
	// autoSweepRuns counts the sweeps holding the lease. NWP-20261005-02: a resume kick can start a second sweep
	// while a hand-started one runs (device-seen on lynx 2026-10-05, six seconds apart); the two share one queue,
	// so whichever ends first must not release the hold the other still needs. Guarded by pendingReapMu.
	autoSweepRuns int
	// autoSweepLandedAtStart is mediad's landed counter (mediaLandedCount) when the live hold began, for the
	// "auto sweep media:" lines (NWP-20261211-13). Guarded by pendingReapMu.
	autoSweepLandedAtStart int
)

// autoSweepWallNow is the clock the "ended after" line reads: wall time (Round(0) drops the monotonic reading), so a
// suspended stretch counts (the 2026-11-04 entry in docs/product-decisions.md, NW-84c1d80f5001; the same reason as
// NWP-20260913-18's sign-out clocks). A var so a test can replace it. The lease, the hold cap and GET-SWEEP keep the
// monotonic clock on purpose: that is unchanged behaviour, not decided here.
var autoSweepWallNow = func() time.Time { return time.Now().Round(0) }

// NWP-20261113-16: the per-app outcome of a sweep, in login.log. Field-seen on frankel 0.5.48 (ticket
// NW-a805853cb888): a 3072 s sweep through 43 materialises left a report from which whether one app failed to
// fetch, failed to install or waited behind the rest could not be read -- the chooser logged each app's result only
// to logcat, which a report on a user build cannot collect. So the chooser sends AUTO-SWEEP-APP after each app and
// the daemon writes ONE line, built only from validated numbers and a token of this closed set: no package, no
// label, no path. The sweep's end then logs a count per outcome.

// autoSweepOutcomeTokens is the closed vocabulary of AUTO-SWEEP-APP, in the order the sweep's summary prints it.
var autoSweepOutcomeTokens = [...]string{"installed", "already", "restore-only", "fetch-failed", "install-failed", "stopped", "error", "busy", "needs-play", "older-copy"}

// autoSweepOutcomeCounts counts each token reported while a sweep held the lease. Guarded by pendingReapMu.
var autoSweepOutcomeCounts [len(autoSweepOutcomeTokens)]int

// autoSweepLease is how long one renewal keeps the lease live. Longer than one app's materialise plus its install
// gap (the daemon's own ceiling for one materialise is 20 minutes, but that is a stall bound, not a typical app);
// short enough that a dead chooser releases seals within minutes.
var autoSweepLease = 10 * time.Minute

// autoSweepMaxSealGap bounds how long a sweep may hold the periodic seal back when the profile chose nothing: the
// default of the seal-hold choice (seal_hold.go), which governs the sweep and the materialise window alike.
var autoSweepMaxSealGap = 30 * time.Minute

// sweepDeferReason is "auto-sweep" when a live sweep should hold this periodic seal back, "" otherwise. PURE, like
// syncDeferReason, so the whole table is tested. lastSealStart is lastSealStartedAt (unix seconds, 0 = none this
// session). maxGap is the profile's maximum (seal_hold.go); 0 is none, and the sweep then holds while its lease is
// live.
func sweepDeferReason(now, until, began time.Time, lastSealStart int64, maxGap time.Duration) string {
	if until.IsZero() || !now.Before(until) {
		return ""
	}
	ref := began
	if lastSealStart > 0 {
		if t := time.Unix(lastSealStart, 0); t.After(ref) {
			ref = t
		}
	}
	if maxGap > 0 && now.Sub(ref) >= maxGap {
		return "" // held long enough: let one seal through
	}
	return "auto-sweep"
}

// periodicSealDeferReason is syncLoop's whole decision for one PERIODIC cycle: the shared guards first, then the
// profile's save mode (save_mode.go), then the auto-sweep hold. Periodic only -- a manual "Back up now" calls
// syncDeferReason alone and the logoff seal consults neither, so neither a save mode nor a sweep holds them back. The
// caller holds pendingReapMu.
func periodicSealDeferReason(now time.Time, sealBusy bool) string {
	if r := syncDeferReason(now, sealBusy, odWindowNow(now), loginSettleUntil, userOpWaiting.Load()); r != "" {
		return r
	}
	if r := saveModeDeferReason(saveModeValue, saveNetUnmetered, saveNetAt, now); r != "" {
		return r // NWP-20261201-03: the profile's save mode; periodic only
	}
	// NWP-20261011-01: counted from the anchor shared with the materialise window, so a sweep and taps that
	// overlap hold seals back for at most one autoSweepMaxSealGap between them, not one each.
	return sweepDeferReason(now, autoSweepUntil, holdAnchorLocked(autoSweepBegan), lastSealStartedAt.Load(), holdCapLocked())
}

// renewAutoSweep extends a LIVE sweep's lease; it never starts one. Called by MATERIALIZE-APP.
func renewAutoSweep(now time.Time) {
	pendingReapMu.Lock()
	if !autoSweepUntil.IsZero() && now.Before(autoSweepUntil) {
		autoSweepUntil = now.Add(autoSweepLease)
	}
	pendingReapMu.Unlock()
}

// sweepLiveFor reports whether a sweep's lease is live at now, and how long ago it began.
func sweepLiveFor(now, until, began time.Time) (bool, time.Duration) {
	if until.IsZero() || !now.Before(until) {
		return false, 0
	}
	if began.IsZero() {
		return true, 0
	}
	return true, now.Sub(began)
}

// handleGetSweep is "GET-SWEEP": "LIVE <seconds since it began>" while an auto sweep's lease is live, else "NONE".
// NWP-20261005-02: the user-0 gate's idle cold lock asks it before committing, to wait for installs (per profile,
// capped). A pure read under pendingReapMu -- on the lock-free allowlist, because the asker is a broadcast receiver
// with a 2 s budget and sessionMu can be held for minutes by the very materialise it is asking about.
func handleGetSweep(conn net.Conn) {
	pendingReapMu.Lock()
	live, age := sweepLiveFor(time.Now(), autoSweepUntil, autoSweepBegan)
	pendingReapMu.Unlock()
	if live {
		fmt.Fprintf(conn, "LIVE %d\n", int(age.Seconds()))
		return
	}
	fmt.Fprint(conn, "NONE\n")
}

// NWP-20270105-01 (the backlog row "P1: An Auto sweep stalls after its first fetch and no app installs for the rest
// of the session ..."; docs/product-decisions.md, "2026-12-21 — DECIDED: a sweep pass that never unwinds is freed by
// restarting the session's chooser process, not by an in-process release", Chester: "Restart chooser (B)"): when a
// sweep pass is stuck, the session's chooser asks AUTO-SWEEP-RESTART before it restarts its own process, and the
// report reads the count with GET-SWEEP-RESTARTS. The daemon only grants and counts; it restarts nothing. Sign out
// stays the recovery once the bound is reached. RAM only, under pendingReapMu: no store, no session file, no lease,
// no worker lane. Its log lines hold fixed text and numbers only.

// sweepRestartMax is how many restarts one session may make: one for a stuck pass, and one more if a later pass
// sticks again. After that the user's Sign out is the recovery, as the decision keeps it.
const sweepRestartMax = 2

var (
	// sweepRestarts is how many restarts this session's chooser was granted. Guarded by pendingReapMu.
	sweepRestarts int
	// sweepRestartsEpoch is odWindowEpoch when sweepRestarts was set, so a count from before the last resetOdWindow
	// reads as 0 (the sweepPassAt / sweepPassEpoch rule). Guarded by pendingReapMu.
	sweepRestartsEpoch uint64
)

// sweepRestartCount is the restart count of the session at epoch: n when it was set under that epoch, else 0. PURE.
func sweepRestartCount(n int, atEpoch, epoch uint64) int {
	if atEpoch != epoch {
		return 0
	}
	return n
}

// handleAutoSweepRestart is "AUTO-SWEEP-RESTART" -> "OK <n>" (the restart is granted and is the session's n-th) or
// "LIMIT <n>" (the session made sweepRestartMax restarts; the count does not move). ONE log line either way. On the
// lock-free allowlist; it reads no second line.
func handleAutoSweepRestart(conn net.Conn) {
	pendingReapMu.Lock()
	n := sweepRestartCount(sweepRestarts, sweepRestartsEpoch, odWindowEpoch)
	granted := n < sweepRestartMax
	if granted {
		n++
		sweepRestarts, sweepRestartsEpoch = n, odWindowEpoch
	}
	pendingReapMu.Unlock()
	if granted {
		fmt.Fprintf(os.Stderr, "[logind] auto sweep restart %d/%d\n", n, sweepRestartMax)
		fmt.Fprintf(conn, "OK %d\n", n)
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] auto sweep restart refused %d/%d\n", n, sweepRestartMax)
	fmt.Fprintf(conn, "LIMIT %d\n", n)
}

// handleGetSweepRestarts is "GET-SWEEP-RESTARTS" -> "RESTARTS <n>": this session's restart count. A pure read under
// pendingReapMu, no log line, on the lock-free allowlist.
func handleGetSweepRestarts(conn net.Conn) {
	pendingReapMu.Lock()
	n := sweepRestartCount(sweepRestarts, sweepRestartsEpoch, odWindowEpoch)
	pendingReapMu.Unlock()
	fmt.Fprintf(conn, "RESTARTS %d\n", n)
}

// mediaLandedCount is mediad's landed counter (media.landed under dest, raised once per background run that made
// files local; mediad's start removes the file, so a restarted mediad counts from 1 again). Absent, unreadable, not
// a number or negative is 0. NWP-20261211-13.
func mediaLandedCount(dest string) int {
	b, err := os.ReadFile(filepath.Join(dest, mediaLandedFile))
	if err != nil {
		return 0
	}
	n, err := strconv.Atoi(strings.TrimSpace(string(b)))
	if err != nil || n < 0 {
		return 0
	}
	return n
}

// handleAutoSweep is "AUTO-SWEEP\n1\n" (the sweep starts) or "AUTO-SWEEP\n0\n" (it ended). The end of the last
// running sweep also logs its per-outcome count (NWP-20261113-16) and resets it.
//
// NWP-20261211-13 (the backlog row "On 0.5.58 the sign-in Gallery scan reads thousands of not-yet-local files during
// the Auto sweep, and each read fetches from the store"): the gate rescans the Gallery when mediad's landed counter
// changes, and NOWHERE-1936 holds that rescan only while GET-SWEEP reports LIVE. A landing that comes BEFORE this
// lease starts is scanned at once, and the gate logs that to logcat only, which a user-build report does not carry.
// So a fresh hold logs `auto sweep media: before=<n>` (the counter at the lease start) and the last end logs
// `before=<n> during=<m>`: before>0 means the gate's rescan was asked before the sweep began; during>0 means it was
// held and ran at the sweep's end or at the 60-minute cap. ` restarted` marks an end count below the start (mediad
// began counting again). It is detected only then: a restarted counter that climbs past the start reads as a smaller
// during, an undercount. Counts only, never a path, a package or a profile. dest is $NOWHERE_STATE.
func handleAutoSweep(conn net.Conn, r *bufio.Reader, dest string) {
	l, _ := r.ReadString('\n')
	now := time.Now()
	switch strings.TrimSpace(l) {
	case "1":
		landed := mediaLandedCount(dest) // read outside the lock
		fresh := false
		pendingReapMu.Lock()
		if autoSweepUntil.IsZero() || !now.Before(autoSweepUntil) {
			// A fresh hold. A lapsed lease also drops any count it carried: those sweeps' processes are gone.
			autoSweepBegan, autoSweepRuns = now, 0
			autoSweepLandedAtStart, fresh = landed, true // NWP-20261211-13: a joining sweep keeps the first count
			// NWP-20261127-05: the wall start, set only at a fresh hold; a joining sweep does not move it.
			autoSweepBeganWall = autoSweepWallNow()
			autoSweepOutcomeCounts = [len(autoSweepOutcomeTokens)]int{} // NWP-20261113-16: a fresh tally too
			// NWP-20261011-01: the maximum shares one anchor with the materialise window (od_window.go). A sweep
			// that starts while a materialise lease is live continues that hold's count.
			odPruneLocked(now)
			if len(odLeases) == 0 || sealsHeldSince.IsZero() {
				noteHoldStartLocked(now)
			}
		}
		autoSweepRuns++
		runs := autoSweepRuns
		autoSweepUntil = now.Add(autoSweepLease)
		capText := holdCapText(holdCapLocked())
		pendingReapMu.Unlock()
		fmt.Fprintf(os.Stderr, "[logind] auto sweep started (%d running): periodic seals held for up to %s (NWP-20261005-01)\n",
			runs, capText)
		if fresh {
			fmt.Fprintf(os.Stderr, "[logind] auto sweep media: before=%d (NWP-20261211-13)\n", landed)
		}
		fmt.Fprint(conn, "OK\n")
	case "0":
		pendingReapMu.Lock()
		if autoSweepRuns > 0 {
			autoSweepRuns--
		}
		runs := autoSweepRuns
		var held time.Duration
		var outcomes string
		// NWP-20261211-13: only the last end of a live hold logs media, under the same guard as the held time, so a
		// late END after resetOdWindow logs no media line.
		mediaEnd, mediaStart := runs == 0 && !autoSweepBegan.IsZero(), autoSweepLandedAtStart
		if runs == 0 {
			outcomes = autoSweepOutcomesLocked() // NWP-20261113-16
			// NWP-20261127-05: wall time from the first start of the hold, so a suspended stretch counts. Read only
			// while autoSweepBegan is set: resetOdWindow clears that one at a session boundary, and a late END must
			// then log 0s, not the age of a stale wall start.
			if !autoSweepBegan.IsZero() && !autoSweepBeganWall.IsZero() {
				held = autoSweepWallNow().Sub(autoSweepBeganWall)
				if held < 0 {
					held = 0 // the wall clock was set back during the sweep
				}
			}
			noteHoldEndLocked(now) // NWP-20261011-01: the hold episode's end, for the shared anchor (od_window.go)
			autoSweepUntil, autoSweepBegan, autoSweepBeganWall = time.Time{}, time.Time{}, time.Time{}
			autoSweepLandedAtStart = 0
		}
		pendingReapMu.Unlock()
		if runs > 0 {
			fmt.Fprintf(os.Stderr, "[logind] auto sweep ended, %d still running: seals stay held\n", runs)
		} else {
			fmt.Fprintf(os.Stderr, "[logind] auto sweep ended after %ds: periodic seals resume\n", int(held.Seconds()))
			fmt.Fprintf(os.Stderr, "[logind] auto sweep outcomes: %s\n", outcomes)
		}
		if mediaEnd {
			end, restarted := mediaLandedCount(dest), "" // read outside the lock
			during := end - mediaStart
			if end < mediaStart {
				during, restarted = end, " restarted" // mediad began counting again
			}
			fmt.Fprintf(os.Stderr, "[logind] auto sweep media: before=%d during=%d%s (NWP-20261211-13)\n",
				mediaStart, during, restarted)
		}
		fmt.Fprint(conn, "OK\n")
	default:
		fmt.Fprint(conn, "ERR-ARG\n")
	}
}

// autoSweepOutcomeIndex is tok's index in autoSweepOutcomeTokens, -1 for anything else.
func autoSweepOutcomeIndex(tok string) int {
	for k, t := range autoSweepOutcomeTokens {
		if t == tok {
			return k
		}
	}
	return -1
}

// sweepAppNum parses 1..maxDigits ASCII digits (no sign, no space) and requires the value in [lo, hi].
func sweepAppNum(s string, maxDigits, lo, hi int) (int, bool) {
	if len(s) == 0 || len(s) > maxDigits {
		return 0, false
	}
	v := 0
	for _, c := range s {
		if c < '0' || c > '9' {
			return 0, false
		}
		v = v*10 + int(c-'0')
	}
	if v < lo || v > hi {
		return 0, false
	}
	return v, true
}

// parseSweepApp validates AUTO-SWEEP-APP's four lines: 1 <= i <= n <= 9999, an outcome of the closed set (its
// index k), 0 <= ms <= 86400000. PURE.
func parseSweepApp(iRaw, nRaw, outRaw, msRaw string) (i, n, k, ms int, ok bool) {
	var okI, okN, okMs bool
	i, okI = sweepAppNum(iRaw, 4, 1, 9999)
	n, okN = sweepAppNum(nRaw, 4, 1, 9999)
	ms, okMs = sweepAppNum(msRaw, 8, 0, 86400000)
	k = autoSweepOutcomeIndex(outRaw)
	if !okI || !okN || !okMs || k < 0 || i > n {
		return 0, 0, 0, 0, false
	}
	return i, n, k, ms, true
}

// autoSweepOutcomesLocked is the sweep's summary -- "<tok>=<count>" for each nonzero count in the fixed order, or
// "none reported" -- and resets the counts. The caller holds pendingReapMu.
func autoSweepOutcomesLocked() string {
	var parts []string
	for k, c := range autoSweepOutcomeCounts {
		if c > 0 {
			parts = append(parts, fmt.Sprintf("%s=%d", autoSweepOutcomeTokens[k], c))
		}
	}
	autoSweepOutcomeCounts = [len(autoSweepOutcomeTokens)]int{}
	if len(parts) == 0 {
		return "none reported"
	}
	return strings.Join(parts, " ")
}

// handleAutoSweepApp is "AUTO-SWEEP-APP\n<i>\n<n>\n<outcome>\n<ms>\n" -> "OK" | "ERR-ARG": app i of the sweep's n
// ended with outcome after ms milliseconds. NWP-20261113-16. On OK it logs ONE line to login.log, built from the
// three validated numbers and the token taken from autoSweepOutcomeTokens (never the wire string), and counts the
// outcome while a sweep holds the lease; a line with no live sweep is logged but not counted. Anything else --
// a bad number, a token outside the set, a line cut short -- answers ERR-ARG and logs nothing. It never renews the
// lease (MATERIALIZE-APP does) and touches no store and no session file: it is on the lock-free allowlist.
func handleAutoSweepApp(conn net.Conn, r *bufio.Reader) {
	var f [4]string
	for x := range f {
		l, err := r.ReadString('\n')
		if err != nil {
			fmt.Fprint(conn, "ERR-ARG\n")
			return
		}
		f[x] = strings.TrimRight(l, "\r\n") // not TrimSpace: a token with a space is refused
	}
	i, n, k, ms, ok := parseSweepApp(f[0], f[1], f[2], f[3])
	if !ok {
		fmt.Fprint(conn, "ERR-ARG\n")
		return
	}
	now := time.Now()
	pendingReapMu.Lock()
	if !autoSweepUntil.IsZero() && now.Before(autoSweepUntil) {
		autoSweepOutcomeCounts[k]++
	}
	pendingReapMu.Unlock()
	fmt.Fprintf(os.Stderr, "[logind] auto sweep app %d/%d: %s in %dms\n", i, n, autoSweepOutcomeTokens[k], ms)
	fmt.Fprint(conn, "OK\n")
}

// NWP-20261203-03 (the backlog row "P1: An Auto sweep stalls after its first fetch and no app installs for the rest
// of the session ..."; frankel 0.5.55, NW-349dcb68882a / NW-8d4e018a16d7): after one RESTORE-ODDATA answered OK,
// login.log held 40 minutes with no `auto sweep app` and no `auto sweep ended` line, and nothing named the step the
// sweep waited in. The chooser's SweepStall watches each step of the sweep and sends AUTO-SWEEP-STEP when a step has
// made no progress for 5 minutes (stall, repeated every 10), when a stalled step ends (ended), when the pass is
// abandoned after 25 minutes (abandoned), and when a start joins a running sweep (joined). The daemon writes ONE line
// from validated numbers and two tokens of these closed sets: no package, no label, no path. Lock-free, like
// AUTO-SWEEP-APP: a stalled sweep may be waiting on a lock this verb must never wait on.

// autoSweepStepKinds is the closed set of AUTO-SWEEP-STEP kinds, in SweepStall.KINDS order.
var autoSweepStepKinds = [...]string{"stall", "ended", "abandoned", "joined"}

// autoSweepStepTokens is the closed set of sweep steps, in SweepStall.STEPS order (test-sweep-stall-java.sh T1).
var autoSweepStepTokens = [...]string{"list", "card", "seal-hold", "tap", "restore-only", "lock", "dep-fetch", "dep-install", "dep-restore", "fetch", "version", "install", "restore", "report", "busy-wait"}

// autoSweepStepIndex is tok's index in set, -1 for anything else.
func autoSweepStepIndex(set []string, tok string) int {
	for k, t := range set {
		if t == tok {
			return k
		}
	}
	return -1
}

// parseSweepStep validates AUTO-SWEEP-STEP's five lines: a kind and a step of the closed sets (their indexes k and
// s), 0 <= i <= n <= 9999, 0 <= secs <= 86400. PURE.
func parseSweepStep(kindRaw, stepRaw, iRaw, nRaw, secsRaw string) (k, s, i, n, secs int, ok bool) {
	var okI, okN, okSecs bool
	k = autoSweepStepIndex(autoSweepStepKinds[:], kindRaw)
	s = autoSweepStepIndex(autoSweepStepTokens[:], stepRaw)
	i, okI = sweepAppNum(iRaw, 4, 0, 9999)
	n, okN = sweepAppNum(nRaw, 4, 0, 9999)
	secs, okSecs = sweepAppNum(secsRaw, 5, 0, 86400)
	if k < 0 || s < 0 || !okI || !okN || !okSecs || i > n {
		return 0, 0, 0, 0, 0, false
	}
	return k, s, i, n, secs, true
}

// handleAutoSweepStep is "AUTO-SWEEP-STEP\n<kind>\n<step>\n<i>\n<n>\n<secs>\n" -> "OK" | "ERR-ARG". NWP-20261203-03.
// On OK it logs ONE line to login.log, built from the validated numbers and the tokens taken from
// autoSweepStepKinds / autoSweepStepTokens (never the wire string). Anything else -- a token outside the sets, a bad
// number, a line cut short -- answers ERR-ARG and logs nothing. No lock, no store, no session file, no lease renewal:
// it is on the lock-free allowlist.
func handleAutoSweepStep(conn net.Conn, r *bufio.Reader) {
	var f [5]string
	for x := range f {
		l, err := r.ReadString('\n')
		if err != nil {
			fmt.Fprint(conn, "ERR-ARG\n")
			return
		}
		f[x] = strings.TrimRight(l, "\r\n") // not TrimSpace: a token with a space is refused
	}
	k, s, i, n, secs, ok := parseSweepStep(f[0], f[1], f[2], f[3], f[4])
	if !ok {
		fmt.Fprint(conn, "ERR-ARG\n")
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] auto sweep step %s: %s app %d/%d after %ds\n",
		autoSweepStepKinds[k], autoSweepStepTokens[s], i, n, secs)
	fmt.Fprint(conn, "OK\n")
}

// NWP-20261216-05 (the backlog row "The gate never checks that the Auto sweep it kicked actually ran, so a sweep
// service that Android leaves half-restarted swallows every start until a lock"): the gate kicks the sweep with one
// service start and, until now, never checked that a pass ran. GET-SWEEP cannot tell: it answers LIVE only while an
// AUTO-SWEEP lease is live, the lease ends with the pass, and a pass with nothing to do returns before it takes the
// lease at all. So the chooser's sweepAuto sends SWEEP-PASS as its first statement, and the gate's kick check asks
// GET-SWEEP-PASS how long ago the last pass began (SweepKickCheck.java). RAM only: no store, no session file, no
// log line, no worker lane.

var (
	// sweepPassAt is when the last sweep pass of this session began (monotonic); zero when none. Guarded by
	// pendingReapMu.
	sweepPassAt time.Time
	// sweepPassEpoch is odWindowEpoch when sweepPassAt was set. resetOdWindow bumps the epoch at the session
	// boundary that clears autoSweepBegan, so a pass recorded under an older epoch reads as none. Guarded by
	// pendingReapMu.
	sweepPassEpoch uint64
)

// sweepPassNow is the clock SWEEP-PASS and GET-SWEEP-PASS read: time.Now keeps the monotonic reading. A var so a
// test can move it.
var sweepPassNow = time.Now

// handleSweepPass is "SWEEP-PASS" -> "OK": a sweep pass began now. Lock-free (pendingReapMu only).
func handleSweepPass(conn net.Conn) {
	now := sweepPassNow()
	pendingReapMu.Lock()
	sweepPassAt, sweepPassEpoch = now, odWindowEpoch
	pendingReapMu.Unlock()
	fmt.Fprint(conn, "OK\n")
}

// sweepPassAge is the whole seconds since the last pass of this session began, and false when there is none (no
// pass, or one recorded before the last session boundary). A clock read that goes back reads as 0. PURE.
func sweepPassAge(now, at time.Time, atEpoch, epoch uint64) (int64, bool) {
	if at.IsZero() || atEpoch != epoch {
		return 0, false
	}
	age := now.Sub(at)
	if age < 0 {
		age = 0
	}
	return int64(age / time.Second), true
}

// handleGetSweepPass is "GET-SWEEP-PASS" -> "PASS <whole seconds since the last pass began>" or "NONE" (no pass this
// session). A pure read under pendingReapMu, on the lock-free allowlist.
func handleGetSweepPass(conn net.Conn) {
	now := sweepPassNow()
	pendingReapMu.Lock()
	age, ok := sweepPassAge(now, sweepPassAt, sweepPassEpoch, odWindowEpoch)
	pendingReapMu.Unlock()
	if ok {
		fmt.Fprintf(conn, "PASS %d\n", age)
		return
	}
	fmt.Fprint(conn, "NONE\n")
}
