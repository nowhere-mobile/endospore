package main

// NWP-20261211-16: THE WHOLE SIGN-IN, TAP TO HOME, AS THREE SIGN-IN SUMMARY LINES.
//
// The backlog row "An issue report times the sign-in's restore and grant but not the whole sign-in: no Unlock-to-home,
// no user switch, so a phone's sign-in time cannot be compared end to end": the gate's TIMING lines (tap-to-createuser,
// createroamuser-total) reach login.log only, and nothing recorded when the switch to the signed-in user completed.
//
// The gate (SigninHomeClock.java) times an Unlock or a Create from the tap to ACTION_USER_SWITCHED for the new user,
// and sends it once:
//
//	SIGNIN-HOME\n<uid>\n<home ms>\n<create ms>\n<switch ms>\n<kind>\n -> OK | ERR-ARGS | ERR-STATE
//
// home is the tap to the switch completing, create is createroamuser-total (user creation and the SSAID seed), switch
// is switchToUser to the switch completing. kind (NWP-20270102-17) is 0 for an Unlock, 1 for a Create: both create a
// user, so create ms cannot tell them apart. Any other kind, or none, is ERR-ARGS: the chooser and the agent ship in
// one image. The handler appends three lines to $STATE/signin-summary.<uid>, which
// signinSummaryStatus reads into signin_home_ms, signin_create_ms and signin_switch_ms:
//
//	v=1 phase=home ms=<h>
//	v=1 phase=create ms=<c>
//	v=1 phase=switch ms=<s>
//
// The uid must be the live session's uid (readRoamSession), so a stray request cannot write another user's file. The
// `in` arm removed this uid's file when this sign-in began, and this write comes after that sign-in's switch. home spans
// create and switch, so home < create or home < switch is a wrong request: ERR-ARGS, nothing written.
//
// Gate-only (gateOnlyCmd: a roamed session shares the gate's appId) and concurrent-safe (no sessionMu: the GATE-TIMING
// reason; it is a number the gate has already measured, one tmpfs append). Content-free: durations and the uid only.
//
// NWP-20261218-11: after the three lines, signinMemHome appends the home memory sample and the daemon's VmHWM
// (signin_mem.go). Their failure writes nothing and never changes the reply.
//
// NWP-20270102-17: then, for an Unlock only, signinHomeRecord writes $STATE/signin-home.last, the sample the next
// bare-vault seal adds to the profile's sign-in history (signin_estimate.go). A Create is not a sign-in, and its home
// time would skew the range. Its failure is logged and never changes the reply.
//
// NWP-20270106-06: that sample also holds the release it ran on (runningOtaVersion, a file read) and its phase times,
// read back from this uid's signin-summary file after the append above and from the grant-timing file. A failed read
// leaves the two fields out and never changes the reply.
//
// NWP-20270108-21: this verb skips sessionMu, so the session can end, and its reap run, at any point after the first
// marker check. Each of the three writes checks the marker again under the lock the reap takes for that file. The
// timing lines answer ERR-ARGS when it no longer names the uid; the other two then write nothing.

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// signinHomeUIDRe and signinHomeMsRe are the request's only accepted line shapes.
var signinHomeUIDRe = regexp.MustCompile(`^[0-9]{1,9}$`)
var signinHomeMsRe = regexp.MustCompile(`^[0-9]{1,12}$`)
var signinHomeKindRe = regexp.MustCompile(`^[01]$`) // NWP-20270102-17: 0 Unlock, 1 Create

// handleSigninHome: "SIGNIN-HOME\n<uid>\n<home>\n<create>\n<switch>\n<kind>\n" -> OK | ERR-ARGS | ERR-STATE (the
// append failed).
func handleSigninHome(conn net.Conn, r *bufio.Reader, dest string) {
	var f [5]string
	for i := range f {
		line, err := r.ReadString('\n')
		if err != nil {
			fmt.Fprint(conn, "ERR-ARGS\n")
			return
		}
		f[i] = strings.TrimRight(line, "\r\n")
	}
	uid := f[0]
	if !signinHomeUIDRe.MatchString(uid) {
		fmt.Fprint(conn, "ERR-ARGS\n")
		return
	}
	if !signinHomeKindRe.MatchString(f[4]) {
		fmt.Fprint(conn, "ERR-ARGS\n")
		return
	}
	unlock := f[4] == "0"
	var ms [3]int64
	for i, s := range f[1:4] {
		if !signinHomeMsRe.MatchString(s) {
			fmt.Fprint(conn, "ERR-ARGS\n")
			return
		}
		ms[i], _ = strconv.ParseInt(s, 10, 64) // at most 12 digits, so it cannot fail
	}
	home, create, sw := ms[0], ms[1], ms[2]
	if _, _, live := readRoamSession(dest); live == "" || live != uid {
		fmt.Fprint(conn, "ERR-ARGS\n")
		return
	}
	if home < sw || home < create {
		fmt.Fprint(conn, "ERR-ARGS\n")
		return
	}
	body := fmt.Sprintf("v=1 phase=home ms=%d\nv=1 phase=create ms=%d\nv=1 phase=switch ms=%d\n", home, create, sw)
	live, err := signinAppendLive(dest, uid, body)
	if !live { // NWP-20270108-21: the session ended after the check above
		fmt.Fprint(conn, "ERR-ARGS\n")
		return
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "[logind] signin-home user %s: not recorded (%v)\n", uid, err)
		fmt.Fprint(conn, "ERR-STATE\n")
		return
	}
	signinMemHome(dest, uid) // NWP-20261218-11: home memory and the daemon's VmHWM
	// NWP-20270102-17: an Unlock's home time, for the next bare-vault seal's sign-in history.
	if unlock {
		ph := signinHistPhasesOf(signinSummaryStatus(signinMemPath(uid)),
			grantTimingStatus(filepath.Join(loginStateDir(), grantTimingFile))) // NWP-20270106-06
		if err := signinHomeRecord(dest, uid, time.Now(), home, runningOtaVersion(), ph); err != nil {
			fmt.Fprintf(os.Stderr, "[logind] signin-home user %s: no estimate sample (%v)\n", uid, err)
		}
	}
	fmt.Fprintf(os.Stderr, "[logind] signin-home user %s: home=%dms create=%dms switch=%dms\n", uid, home, create, sw)
	fmt.Fprint(conn, "OK\n")
}

// signinHomeAppend appends body to path in one write.
func signinHomeAppend(path, body string) error {
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
	if err != nil {
		return err
	}
	n, werr := f.Write([]byte(body))
	cerr := f.Close()
	if werr == nil && n != len(body) {
		werr = fmt.Errorf("short write %d of %d", n, len(body))
	}
	if werr != nil {
		return werr
	}
	return cerr
}
