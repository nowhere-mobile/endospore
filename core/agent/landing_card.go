package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"strings"
)

// NWP-20261227-30: every landing-card decision of a sign-in's Auto sweep, as one login.log line.
//
// The backlog row "A sign-in's Auto sweep ran but its landing card never appeared": login.log showed the sweep start
// and its fetches, but the card's own decision lived only in the chooser's log, which a report does not carry. The
// chooser now sends, once per decision,
//
//	"LANDING-CARD\n<code> <rows> <proc_s>\n"
//
// where code is one of landingCardCodes, rows is the card's row count (0..9999) and proc_s is how long the chooser
// process has been up (0..86400 s; a fresh process after a kill reads small). -> "OK" | "ERR-ARG". Each number goes
// through sweepAppNum's rules; the line holds exactly three single-space fields, or it is refused and nothing is
// logged. The logged code is taken from landingCardCodes, never from the wire, so no package name or other text can
// reach login.log. Lock-free (concurrentSafeCmd): the chooser sends it during a sweep whose materialise holds
// sessionMu for minutes.

// landingCardCodes is the closed set, in order. LandingLine.CARD_CODES in the chooser mirrors it, and
// core/chooser/test-landing-line-java.sh compares the two.
var landingCardCodes = [...]string{
	"started", "adopted", "failed", "not-landing", "resumed", "held", "no-apps", "wifi-wait",
	"no-serial", "stamp-equal", "drawn", "not-drawn", "waiting-started", "waiting-refused", "waiting-gone",
}

// parseLandingCard validates the one line: a code of the closed set (its index k), rows 0..9999, proc_s 0..86400.
// PURE.
func parseLandingCard(line string) (k, rows, procS int, ok bool) {
	f := strings.Split(line, " ")
	if len(f) != 3 {
		return 0, 0, 0, false
	}
	k = -1
	for i, c := range landingCardCodes {
		if f[0] == c {
			k = i
			break
		}
	}
	var okR, okP bool
	rows, okR = sweepAppNum(f[1], 5, 0, 9999)
	procS, okP = sweepAppNum(f[2], 6, 0, 86400)
	if k < 0 || !okR || !okP {
		return 0, 0, 0, false
	}
	return k, rows, procS, true
}

// handleLandingCard reads the one line, writes it to stderr (login.log) and answers OK; ERR-ARG otherwise.
func handleLandingCard(conn net.Conn, r *bufio.Reader) {
	l, err := r.ReadString('\n')
	if err != nil { // a request cut short is refused even when its text would parse
		fmt.Fprint(conn, "ERR-ARG\n")
		return
	}
	k, rows, procS, ok := parseLandingCard(strings.TrimRight(l, "\r\n")) // not TrimSpace: a stray space is refused
	if !ok {
		fmt.Fprint(conn, "ERR-ARG\n")
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] landing card: %s, %d row(s), chooser up %ds (NWP-20261227-30)\n",
		landingCardCodes[k], rows, procS)
	fmt.Fprint(conn, "OK\n")
}
