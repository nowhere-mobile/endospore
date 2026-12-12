package main

import (
	"fmt"
	"net"
	"os"

	"golang.org/x/sys/unix"
)

// NWP-20261225-01 (docs/backlog.md §B, "A RESUME the gate gave up on still runs later: the daemon unlocks the
// cold-locked user's CE after the gate has said "couldn't resume", leaving that user decrypted, unstarted and never
// reaped"): a request whose caller has given up must not act later. The caller's hang-up IS the cancel: the chooser's
// DaemonSocket.roundTrip* closes its socket in finally when its read bound passes, so a closed peer means the screen
// has already reported the change as not made. handleLogin asks callerGone at accept and again after the wait for
// sessionMu; triggerRoamWorkerGated asks it after the wait for a worker lane. Each check comes before the request
// acts, so a dropped request has done nothing. A check cannot stop an op that is already running.

// errCallerGone is triggerRoamWorkerGated's answer when the caller hung up while the op waited for its lane: the slot
// was released and the request was NOT written, so nothing ran.
const errCallerGone = "ERR-CALLER-GONE"

// callerGone reports whether conn's peer has closed its whole socket. It is true only for a *net.UnixConn whose
// descriptor polls POLLHUP; anything else (another conn type, a Control or Poll error, no flag set) is false, so a
// probe that cannot answer leaves today's behaviour. It never reads the socket and never moves its deadline: a unix
// stream socket reports POLLHUP once the peer has closed, while the request it wrote is still readable.
//
// POLLRDHUP alone is NOT a hang-up: a caller that shuts down only its write half (CloseWrite, shutdown(SHUT_WR)) to
// mark the end of its request sets it, and that caller still waits for the reply. AF_UNIX sets POLLHUP only when both
// halves are shut, which a close of the peer's socket does.
func callerGone(conn net.Conn) bool {
	uc, ok := conn.(*net.UnixConn)
	if !ok {
		return false
	}
	raw, err := uc.SyscallConn()
	if err != nil {
		return false
	}
	gone := false
	cerr := raw.Control(func(fd uintptr) {
		fds := []unix.PollFd{{Fd: int32(fd), Events: unix.POLLRDHUP}}
		n, perr := unix.Poll(fds, 0)
		if perr != nil || n <= 0 {
			return
		}
		gone = fds[0].Revents&unix.POLLHUP != 0
	})
	return cerr == nil && gone
}

// callerGoneVerb is the explicit list of verbs a closed caller cancels. Each is a write the user tapped, and each of
// its chooser senders reads a reply and renders an empty one as "not done": so once that sender has given up, the
// change must not land unseen later. The list is explicit on purpose -- no prefix rule, no reuse of another list.
//
// ⚠ NEVER ON IT: a request that moves the phone toward safety, or an arrival. COLD-LOCK, COLD-LOCK-IDLE,
// COLD-LOCK-ABORT, LOGOUT, LOGOFF, DROP-CACHES, EVICT-RECHECK*, CLEAN-STORAGE, every wipe and reap verb, BACKUP,
// END-UNSAVED, RESTART-UNSAVED, ROAM-IN, CREATE, every telephony, emergency, owner-key and owner-inbox verb, and every
// read still run when their caller has gone. SAVE-NET-METERED and SAVE-NET-UNMETERED (the gate's periodic network
// report), ARM-PIN (screen-off credential arming), EXPECT-SHRINK-ANDROID (an arrival its sender retries) and
// EXPECT-SHRINK-INFERRED (sent at sign-out) stay off for the same reason. So do EXPECT-SHRINK (one sender is the
// sign-out re-declare, which ignores its reply), SET-SEAL-HOLD (its sender reads an empty reply as "maybe applied"),
// SET-SWEEP-HOLD (a queued background send whose screen already shows the choice), KEEP-HEADROOM (a read) and
// PUT-WIFI-OWNER (no sender yet). Also off: ADD-DEVICE, RECOVER, CREATE-CODE, CLAIM and CLAIM2, whose screens say an
// empty reply means the change may or may not have landed; PROMOTE2, whose screen expects a late save and reads it
// back on the next tap; OTA-AFTER-LOGOFF and OTA-APPLY, which background senders also send and never read; and every
// write whose sender ignores its reply (CLEAR-CREDIT-LOST, CLAIM-NOTICE-SHOWN, SILENCE-GATE-ALARM, HEALTH-FIX,
// RELOGIN, PIN-MATERIALIZE, SET-GATE-ALARM and the sign-in, sweep and seal bookkeeping verbs). HOLD-OPEN-NOW stays off:
// its empty reply only skips a notice repost and tells the user nothing. The binding and relay verbs below are on it
// although they touch telephony: each is an owner's or a user's tap on a settings screen, not an arrival.
func callerGoneVerb(name string) bool {
	switch name {
	case "RESUME",
		"SET-TZ", "APPLY-LOCATION", "APPLY-MOBILE-DATA", "SET-PREFETCH-METERED", "SET-SAVE-MODE",
		"SET-SYNC-INTERVAL", "SET-NOTICE-NUMBER", "SET-OTA-AUTO", "SET-OTA-TIME", "SET-DEVICE-LABEL":
		return true
	// The writing verbs of handleLogin's #197 TryLock set: each already answers BUSY for the same reason.
	case "SET-PIN", "ROTATE", "ROLLBACK", "DELETE", "DELETE-SNAPSHOT", "REMOVE-FIDO2-KEY", "REMOVE-FIDO2-KEY-NFC",
		"REISSUE-RECOVERY", "ENROLL-FIDO2", "FIDO2-NFC-ENROLL-FINISH", "SE-TIE", "SE-UNTIE",
		"SET-BINDING", "DELETE-BINDING", "SET-SIM-MINE", "SET-SIM-RELAY", "REPAIR-BINDINGS",
		"RELAY-PAIR", "RELAY-OFF", "RELAY-ENDPOINT", "RELAY-PUSH", "RELAY-HERE-SET", "PORTABLE-KEYS-SET":
		return true
	// Other user-tapped writes whose sender renders an empty reply as "not done": the Store screen's Save and the
	// first-run managed-store choice (ChooserActivity), a folder row's Free on phone and Delete from store, and the
	// wallet repair's Confirm (ProfileActivity). DELETE-MEDIA-FOLDER and REPAIR-WALLET also carry a read (query,
	// CHECK); a dropped read is harmless, its caller has gone.
	case "SET-STORE", "SET-STORE-MANAGED", "FREE-MEDIA-FOLDER", "DELETE-MEDIA-FOLDER", "REPAIR-WALLET":
		return true
	// RF-001 and the rest of the write audit: the gate's "Restore last good version" after a failed sign-in (it shows
	// "Couldn't restore"), the failed-sign-out sheet's security-key adopt ("Couldn't use a security key here"), a
	// storage row's Free ("Couldn't free space"), the media notice's Fix (an empty reply reposts the notice without
	// it), Export (the screen names the half that did not land) and Report an issue ("Couldn't send"; its preview is
	// a read and the hourly report job retries).
	case "ROLLBACK-GATE", "ADOPT-FIDO2", "FREE-MEDIA-CACHE", "MEDIA-RESTART", "EXPORT", "EXPORT-MEDIA", "REPORT-ISSUE":
		return true
	}
	return false
}

// logCallerGoneDrop logs handleLogin's drop of a request: fixed words and the verb, never a profile or a request line.
// afterLock names the second check, after the wait for sessionMu.
func logCallerGoneDrop(verb string, afterLock bool) {
	if afterLock {
		fmt.Fprintf(os.Stderr, "[logind] %s dropped: its caller gave up while it waited for the session lock -- nothing done (NWP-20261225-01)\n", verb)
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] %s dropped: its caller gave up before it ran -- nothing done (NWP-20261225-01)\n", verb)
}

// callerGoneProbe is the gone callback triggerRoamWorkerGated takes, for conn.
func callerGoneProbe(conn net.Conn) func() bool {
	return func() bool { return callerGone(conn) }
}
