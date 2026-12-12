package main

// NWP-20261227-15 -- call relay R5b, the answer and hang-up verbs (docs/call-relay.md 5.1, 5.4, 6.3; section 14 R5b;
// docs/product-decisions.md, 2026-12-07). They drive relay_signal.go's sessions; they add no session, no frame and no
// state of their own.
//
//	RELAY-ACCEPT\n<call id hex>\n          -> OK sent | ERR-NOSESSION | ERR-OFF | DENIED | ERR
//	RELAY-OUTCOME\n<a|b>\n<call id hex>\n  -> OK <class> | OK - | ERR-OFF | DENIED | ERR
//	RELAY-HANGUP\n<call id hex>\n          -> OK | OK UNCHANGED | ERR-OFF | DENIED | ERR
//
// A call id is 32 lowercase hex characters, as RELAY-OPEN and RELAY-RING write it; anything else is ERR. ERR-OFF is the
// flag off (relay_flag.go): it comes after the argument lines are read and before anything else.
//
// THE CALLERS. Role a is phone A's gate chooser in user 0 (ownerCallerOK). Role b is the session chooser of the
// session that opened the ring on phone B: a live, stored session, a caller of that session's Android user, AND that
// session's profileRefV2 equal to the ref phone B's signalling session keeps (relaySigStartBGo moves it there from
// RELAY-OPEN's entry). A caller of the right user whose session is not the one that opened the ring gets the answer a
// caller with no session gets (the blind rule): a session never learns that another profile has a call on this phone.
// RELAY-HANGUP takes the caller's own role: user 0 is a, every other user b.
//
// relayVerbSessionB mirrors relaySession (relay_pair.go) and does not call it: relaySession answers ERR-NOTSTORED and
// writes its own log line, and neither belongs to these verbs' replies. It is given the connection as it came from
// the accept loop, never a wrapper, since peerUID reads SO_PEERCRED from a *net.UnixConn.
//
// THE OUTCOME OF ROLE b outlives phone B's signalling session: relaySigSetOutcome keeps the session's ref with the
// outcome, and RELAY-OUTCOME checks the caller against that kept ref (relayVerbOutcomeB), not the live session. So
// the session that opened the ring reads taken, cancelled, unanswered, ended or a failure after relaySigRelease, until
// the outcome's TTL; another session's caller still gets OK -.
//
// Each request writes one log line, a fixed class (relayReply): never a call id, a ref or a reply payload.

import (
	"bufio"
	"crypto/subtle"
	"encoding/hex"
	"net"
)

// relayVerbCheck is what relayVerbSessionB found.
type relayVerbCheck int

const (
	relayVerbMine      relayVerbCheck = iota // the live session that opened phone B's ring for this call
	relayVerbNoSession                       // no session, not a stored one, no phone B session, or another session's
	relayVerbDenied                          // a caller that is not of the live session's Android user
)

// relayVerbCallID parses a call id line: 32 lowercase hex characters, else ok=false.
func relayVerbCallID(arg string) (id [relayRingIDLen]byte, ok bool) {
	raw, err := hex.DecodeString(arg)
	if err != nil || len(raw) != relayRingIDLen || arg != hex.EncodeToString(raw) {
		return id, false
	}
	copy(id[:], raw)
	return id, true
}

// relayVerbCaller checks the caller against the stored session: relayVerbMine with that session's profileRefV2, else
// relayVerbNoSession (no session, a local or an offline one) or relayVerbDenied (another user's caller).
func relayVerbCaller(conn net.Conn, dest string) (relayVerbCheck, string) {
	nm, ps, uid := readRoamSession(dest)
	if nm == "" || uid == "" {
		return relayVerbNoSession, ""
	}
	if !sessionCaller(conn, uid) {
		return relayVerbDenied, ""
	}
	if isLocalSession(dest) || isOfflineSession(dest) {
		return relayVerbNoSession, ""
	}
	return relayVerbMine, profileRefV2(nm, ps)
}

// relayVerbRefMatch reports whether ref (kept by phone B's session or its outcome) is the caller's ref mine.
func relayVerbRefMatch(ref, mine string) bool {
	return ref != "" && subtle.ConstantTimeCompare([]byte(ref), []byte(mine)) == 1
}

// relayVerbSessionB is role b's gate for a live phone B session. It writes no reply and no log line.
func relayVerbSessionB(conn net.Conn, dest string, callID [relayRingIDLen]byte) relayVerbCheck {
	c, mine := relayVerbCaller(conn, dest)
	if c != relayVerbMine {
		return c
	}
	s := relaySigLookup(relaySigKey{role: 'b', callID: callID})
	if s == nil {
		return relayVerbNoSession
	}
	s.mu.Lock()
	ref := s.ref
	s.mu.Unlock()
	if !relayVerbRefMatch(ref, mine) {
		return relayVerbNoSession
	}
	return relayVerbMine
}

// relayVerbOutcomeB is role b's outcome: the kept class when the caller's session is the one whose ref the outcome
// kept, else "". It reads no live session, so it answers after relaySigRelease. It writes no reply and no log line.
func relayVerbOutcomeB(conn net.Conn, dest string, callID [relayRingIDLen]byte) (relayVerbCheck, string) {
	c, mine := relayVerbCaller(conn, dest)
	if c != relayVerbMine {
		return c, ""
	}
	class, ref := relaySigOutcomeRef("b", callID)
	if class == "" || !relayVerbRefMatch(ref, mine) {
		return relayVerbNoSession, ""
	}
	return relayVerbMine, class
}

// relayVerbUserZero reports whether the caller is in user 0 (the gate, or system). A failed peer read (-1) is not.
func relayVerbUserZero(conn net.Conn) bool {
	puid := sessionPeerUID(conn)
	return puid >= 0 && puid < 100000
}

// handleRelayAccept answers RELAY-ACCEPT (phone B): relaySigAccept for the call, from the session that opened it.
func handleRelayAccept(conn net.Conn, r *bufio.Reader, dest string) {
	const verb = "relay-accept"
	arg, ok := relayArg(r)
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	callID, idOK := relayVerbCallID(arg)
	if !ok || !idOK {
		relayReply(conn, verb, "refused: a malformed argument", "ERR\n")
		return
	}
	switch relayVerbSessionB(conn, dest, callID) {
	case relayVerbDenied:
		relayReply(conn, verb, "denied", "DENIED\n")
		return
	case relayVerbNoSession:
		relayReply(conn, verb, "no session", "ERR-NOSESSION\n")
		return
	}
	if relaySigAccept(callID) != "sent" {
		relayReply(conn, verb, "no session", "ERR-NOSESSION\n")
		return
	}
	relayReply(conn, verb, "sent", "OK sent\n")
}

// handleRelayOutcome answers RELAY-OUTCOME: relaySigOutcome of the named role for the call. Role a only for the gate
// chooser in user 0; role b only for the session that opened the ring (never from user 0).
func handleRelayOutcome(conn net.Conn, r *bufio.Reader, dest string) {
	const verb = "relay-outcome"
	role, ok := relayArg(r)
	arg := ""
	if ok {
		arg, ok = relayArg(r)
	}
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	callID, idOK := relayVerbCallID(arg)
	if !ok || !idOK || (role != "a" && role != "b") {
		relayReply(conn, verb, "refused: a malformed argument", "ERR\n")
		return
	}
	class := ""
	if role == "a" {
		if !relayRingVerbCaller(conn, verb) {
			return
		}
		class = relaySigOutcome(role, callID)
	} else {
		if relayVerbUserZero(conn) {
			relayReply(conn, verb, "denied", "DENIED\n")
			return
		}
		var c relayVerbCheck
		c, class = relayVerbOutcomeB(conn, dest, callID)
		if c == relayVerbDenied {
			relayReply(conn, verb, "denied", "DENIED\n")
			return
		}
	}
	if class == "" {
		relayReply(conn, verb, "none", "OK -\n")
		return
	}
	relayReply(conn, verb, "class "+class, "OK "+class+"\n")
}

// handleRelayHangup answers RELAY-HANGUP: the caller's role (user 0 is a, every other user b) ends the call's
// signalling through relaySigEnd, which ends both roles' sessions on this phone. OK UNCHANGED when that role has no
// session for the call (role b: none that the caller's session opened).
func handleRelayHangup(conn net.Conn, r *bufio.Reader, dest string) {
	const verb = "relay-hangup"
	arg, ok := relayArg(r)
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	callID, idOK := relayVerbCallID(arg)
	if !ok || !idOK {
		relayReply(conn, verb, "refused: a malformed argument", "ERR\n")
		return
	}
	if relayVerbUserZero(conn) {
		if !relayRingVerbCaller(conn, verb) {
			return
		}
		if relaySigLookup(relaySigKey{role: 'a', callID: callID}) == nil {
			relayReply(conn, verb, "unchanged", "OK UNCHANGED\n")
			return
		}
	} else {
		switch relayVerbSessionB(conn, dest, callID) {
		case relayVerbDenied:
			relayReply(conn, verb, "denied", "DENIED\n")
			return
		case relayVerbNoSession:
			relayReply(conn, verb, "unchanged", "OK UNCHANGED\n")
			return
		}
	}
	relaySigEnd(callID)
	relayReply(conn, verb, "ended", "OK\n")
}
