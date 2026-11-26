package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
)

// NWP-20261217-20 (docs/product-decisions.md 2026-11-09, harvest 62 #5; backlog "An Auto sweep cannot be paused or
// stopped"): the Auto sweep's Pause and Stop survive a cold lock. "The login daemon holds it in RAM for the session (a
// small verb, never on disk, cleared at sign-out and at the reap), and the chooser reads it before a landing sweep."
//
// The chooser's SweepHold keeps the hold in its own process, and a cold lock and its resume restart that process. So
// the landing card sends its Pause or Stop here too, and a new chooser asks for it before it starts a landing sweep.
//
// LIFETIME. The hold lives in two package variables under pendingReapMu and nowhere else: no state file, no store, no
// seal. resetOdWindow clears it, so every session boundary that function marks clears it too: a sign-in (roam-in, the
// offline sign-in), a sign-out (handleLogout, logoutEndNoKeep), a delete, a rollback, the cold-lock WIPE
// (claim-coldlock) and resetSessionSignals. A cold lock that keeps the session (handleColdLock) and its resume
// (handleResume) do not reach resetOdWindow, so the hold survives them; TestSweepHoldSurvivesColdLock pins that. A
// failed cold-lock arm hands off to coldLockSignOut, a real sign-out, which clears it. A daemon restart and a
// power-off lose it, as they lose the session.

// sweepHoldState is the live session's hold: "" (none), "paused" or "stopped". Guarded by pendingReapMu.
var sweepHoldState string

// sweepHoldCard is the landing card a paused sweep continues (0 for none). Guarded by pendingReapMu.
var sweepHoldCard int64

// sweepHoldUID and sweepHoldEpoch bind a kept hold to the session that set it: the Android user the SET's caller
// was checked against and the odWindowEpoch it was checked in. GET answers a hold only for the same user in the same
// epoch. Guarded by pendingReapMu; resetOdWindow clears sweepHoldUID and bumps the epoch.
//
// SESSION BOUNDARY. A request reads the epoch, then the marker, then checks its caller, all before it takes
// pendingReapMu. A session end and a new sign-in can run in that gap. A SET whose epoch moved is refused, so it
// cannot put a departed session's hold back after resetOdWindow cleared it. A sign-in resets before it writes its
// marker, so a SET can read the new epoch and still the old marker. That SET re-reads the marker under pendingReapMu,
// in the same critical section as its write, and is refused when the user changed. So a delayed old SET can never
// replace a hold the new session already set: the new session's SET read the new marker before its own write, and
// the marker does not go back to the old user within one epoch. An old SET that lands before the new marker keeps
// the hold for the old user only, and the new session's GET does not see it. A GET whose epoch moved answers NONE.
// The marker re-read is one small tmpfs read; readRoamSession takes only roamSessionDamageMu, never pendingReapMu.
var (
	sweepHoldUID   string
	sweepHoldEpoch uint64
)

// parseSweepHold validates one SET-SWEEP-HOLD request: word is paused, stopped or none, and card is a non-negative
// decimal int64 (ASCII digits only: no sign, no space, no overflow). It returns the state to keep ("" for none, whose
// card is then 0) and ok. PURE.
func parseSweepHold(word, card string) (state string, id int64, ok bool) {
	switch word {
	case "paused", "stopped", "none":
	default:
		return "", 0, false
	}
	if card == "" || strings.Trim(card, "0123456789") != "" {
		return "", 0, false
	}
	n, err := strconv.ParseInt(card, 10, 64)
	if err != nil {
		return "", 0, false
	}
	if word == "none" {
		return "", 0, true
	}
	return word, n, true
}

// sweepHoldLine reads one request line. It counts only with its LF (the NWP-20261119-29 strict-line rule).
func sweepHoldLine(r *bufio.Reader) (string, bool) {
	line, err := r.ReadString('\n')
	if err != nil {
		return "", false
	}
	return strings.TrimSuffix(line, "\n"), true
}

// handleSetSweepHold answers "SET-SWEEP-HOLD\n<paused|stopped|none>\n<card>\n": OK once the hold is kept (none clears
// it), else ERR for a bad word, a bad card, no live session, a caller that is not an app of the session's own
// Android user, or a session boundary during the request. ERR keeps the old hold. One stderr line, the word only: never the card, the user or the profile.
func handleSetSweepHold(conn net.Conn, r *bufio.Reader, dest string) {
	word, okW := sweepHoldLine(r)
	card, okC := sweepHoldLine(r)
	state, id, ok := parseSweepHold(word, card)
	ok = ok && okW && okC
	var uid string
	var epoch uint64
	if ok {
		epoch = odWindowEpochNow() // before the marker: a session boundary after this read moves it
		_, _, uid = readRoamSession(dest)
		ok = uid != "" && sessionCaller(conn, uid)
	}
	if ok {
		pendingReapMu.Lock()
		if ok = odWindowEpoch == epoch; ok {
			_, _, now := readRoamSession(dest) // re-checked under the lock: the marker may have moved on (RF-001)
			ok = now == uid
		}
		if ok {
			sweepHoldState, sweepHoldCard, sweepHoldUID, sweepHoldEpoch = state, id, uid, epoch
		}
		pendingReapMu.Unlock()
	}
	if !ok {
		fmt.Fprint(os.Stderr, "[logind] sweep hold: refused\n")
		fmt.Fprint(conn, "ERR\n")
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] sweep hold: %s\n", word)
	fmt.Fprint(conn, "OK\n")
}

// sweepHoldWire renders a kept hold: "HOLD <state> <card>", or "NONE" when there is none. PURE.
func sweepHoldWire(state string, card int64) string {
	if state == "" {
		return "NONE"
	}
	return fmt.Sprintf("HOLD %s %d", state, card)
}

// handleGetSweepHold answers "GET-SWEEP-HOLD" with sweepHoldWire for the live session's own user. No session, a
// throwaway or offline session, any other caller, a hold another session set and a session boundary during the
// request all get NONE, the same as no hold (blind rule). No log line.
func handleGetSweepHold(conn net.Conn, dest string) {
	reply := "NONE"
	epoch := odWindowEpochNow() // before the marker, as in SET
	_, _, uid := readRoamSession(dest)
	switch {
	case uid == "":
	case localOnlySession(dest):
	case !sessionCaller(conn, uid):
	default:
		pendingReapMu.Lock()
		if odWindowEpoch == epoch && sweepHoldEpoch == epoch && sweepHoldUID == uid {
			reply = sweepHoldWire(sweepHoldState, sweepHoldCard)
		}
		pendingReapMu.Unlock()
	}
	fmt.Fprint(conn, reply+"\n")
}
