package main

// NWP-20261227-15 -- relay_verbs.go, call relay R5b's RELAY-ACCEPT, RELAY-OUTCOME and RELAY-HANGUP. V1..V10 below;
// test-relay-rv.sh runs them with the signalling tests (relay_signal_test.go, whose hub and helpers they use) and
// mutates the code they pin.

import (
	"bufio"
	"encoding/hex"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

const rvbChooserApp = 10123

type rvbFix struct {
	dest, name, pass, ref string
	callID, rvID          [16]byte
	h                     *relayRvHub
}

// rvbSetup starts the signalling hub (relaySigTestSetup), turns NOWHERE_CALL_RELAY on, writes a live stored session
// of Android user 10 for its own profile name, pins the chooser appId and presents that session's chooser as the
// caller to both peer seams.
func rvbSetup(t *testing.T, name string) *rvbFix {
	t.Helper()
	h, callID, rvID := relaySigTestSetup(t)
	t.Setenv("NOWHERE_CALL_RELAY", "1")
	f := &rvbFix{dest: t.TempDir(), name: name, pass: "pw " + name + " correct horse", callID: callID, rvID: rvID, h: h}
	f.ref = profileRefV2(f.name, f.pass)
	if err := markRoamSession(f.dest, f.name, f.pass, "10", ""); err != nil {
		t.Fatal(err)
	}
	oldPin, oldOwner, oldSess := pinnedChooserApp, ownerPeerUID, sessionPeerUID
	t.Cleanup(func() { pinnedChooserApp, ownerPeerUID, sessionPeerUID = oldPin, oldOwner, oldSess })
	pinnedChooserApp = rvbChooserApp
	rvbAs(10)
	return f
}

// rvbAs presents the chooser of Android user u as the caller, to both seams.
func rvbAs(u int) {
	ownerPeerUID = func(net.Conn) int { return u*100000 + rvbChooserApp }
	sessionPeerUID = func(net.Conn) int { return u*100000 + rvbChooserApp }
}

// rvbReserveB reserves phone B's session for the call with ref, as relaySigStartBGo does, with no worker.
func rvbReserveB(t *testing.T, f *rvbFix, ref string) *relaySigSession {
	t.Helper()
	s := relaySigReserve(relaySigKey{role: 'b', callID: f.callID}, ref)
	if s == nil {
		t.Fatal("phone B's session was already reserved")
	}
	return s
}

// rvbReserveA reserves phone A's session for the call, with no worker.
func rvbReserveA(t *testing.T, f *rvbFix) *relaySigSession {
	t.Helper()
	s := relaySigReserve(relaySigKey{role: 'a', callID: f.callID}, "")
	if s == nil {
		t.Fatal("phone A's session was already reserved")
	}
	return s
}

// rvbWorker plays a session's worker: it releases s when s is ended, as relaySigRunA / relaySigRunB do.
func rvbWorker(s *relaySigSession) {
	relaySigMu.Lock()
	s.started = true
	relaySigMu.Unlock()
	goSafe("relay-verb test worker", func() {
		<-s.end
		relaySigRelease(s)
	})
}

// rvbCall drives one verb handler over a pipe and returns its whole reply.
func rvbCall(t *testing.T, f *rvbFix, req string) string {
	t.Helper()
	cli, srv := net.Pipe()
	lines := strings.SplitN(req, "\n", 2)
	go cli.Write([]byte(lines[1]))
	reply := make(chan string, 1)
	go func() {
		b, _ := io.ReadAll(cli)
		reply <- string(b)
	}()
	srv.SetReadDeadline(time.Now().Add(500 * time.Millisecond)) // a cut request reads to this deadline
	r := bufio.NewReader(srv)
	switch lines[0] {
	case "RELAY-ACCEPT":
		handleRelayAccept(srv, r, f.dest)
	case "RELAY-OUTCOME":
		handleRelayOutcome(srv, r, f.dest)
	case "RELAY-HANGUP":
		handleRelayHangup(srv, r, f.dest)
	default:
		t.Fatalf("unknown verb %q", lines[0])
	}
	srv.Close()
	select {
	case got := <-reply:
		cli.Close()
		return got
	case <-time.After(10 * time.Second):
		t.Fatal("no reply")
	}
	return ""
}

func (f *rvbFix) id() string { return hex.EncodeToString(f.callID[:]) }

// V1: with the flag off every verb answers ERR-OFF before any session check: with the session's caller, a caller of
// another user, the gate, no session, and a malformed call id. It ends nothing.
func TestRelayVerbFlagOff(t *testing.T) {
	f := rvbSetup(t, "rvb-flagoff")
	s := rvbReserveB(t, f, f.ref)
	rvbWorker(s)
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	reqs := []string{"RELAY-ACCEPT\n" + f.id() + "\n", "RELAY-OUTCOME\nb\n" + f.id() + "\n", "RELAY-OUTCOME\na\n" + f.id() + "\n",
		"RELAY-HANGUP\n" + f.id() + "\n", "RELAY-ACCEPT\nnot-an-id\n", "RELAY-OUTCOME\nz\n" + f.id() + "\n", "RELAY-HANGUP\n\n"}
	for _, u := range []int{10, 11, 0} {
		rvbAs(u)
		for _, req := range reqs {
			if got := rvbCall(t, f, req); got != "ERR-OFF\n" {
				t.Errorf("V1: %q from user %d with the flag off = %q, want ERR-OFF", strings.SplitN(req, "\n", 2)[0], u, got)
			}
		}
	}
	rvbAs(10)
	os.Remove(filepath.Join(f.dest, roamSessionFile))
	for _, req := range reqs {
		if got := rvbCall(t, f, req); got != "ERR-OFF\n" {
			t.Errorf("V1: %q with no session and the flag off = %q, want ERR-OFF before the session check", strings.SplitN(req, "\n", 2)[0], got)
		}
	}
	if relaySigTestGone('b', f.callID) {
		t.Error("V1: RELAY-HANGUP with the flag off ended phone B's session")
	}
}

// V2: RELAY-ACCEPT from the caller of a session that did not open the ring answers ERR-NOSESSION, the answer of no
// session at all (the blind rule); so do a local and an offline session. A caller of another user is DENIED.
func TestRelayVerbAcceptSession(t *testing.T) {
	f := rvbSetup(t, "rvb-accept-session")
	req := "RELAY-ACCEPT\n" + f.id() + "\n"
	if got := rvbCall(t, f, req); got != "ERR-NOSESSION\n" {
		t.Errorf("V2: RELAY-ACCEPT with no phone B session = %q, want ERR-NOSESSION", got)
	}
	// Another profile's session opened the ring and finished phone B's handshake on the hub: its ACCEPT would be sent.
	p := relaySigTestPairingNew(t, f.callID, f.rvID)
	relaySigTestStartA(t, f.h, f.callID, f.rvID, p.snap)
	rvbReserveB(t, f, profileRefV2("rvb-accept-other", "pw rvb-accept-other correct horse"))
	relaySigTestStartB(t, f.callID, f.rvID, p)
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(f.callID) }) {
		t.Fatal("V2: phone B did not send its handshake frame")
	}
	other := rvbCall(t, f, req)
	if other != "ERR-NOSESSION\n" {
		t.Errorf("V2: RELAY-ACCEPT from another session's caller = %q, want ERR-NOSESSION", other)
	}
	time.Sleep(50 * time.Millisecond)
	if got := relaySigOutcome("a", f.callID); got == "accepted" {
		t.Error("V2: another session's caller accepted the call")
	}
	os.Remove(filepath.Join(f.dest, roamSessionFile))
	none := rvbCall(t, f, req)
	if none != "ERR-NOSESSION\n" || none != other {
		t.Errorf("V2: RELAY-ACCEPT with no session = %q, another session's = %q: they must be the same ERR-NOSESSION", none, other)
	}

	g := rvbSetup(t, "rvb-accept-local")
	rvbReserveB(t, g, g.ref)
	markLocalSession(g.dest)
	if got := rvbCall(t, g, "RELAY-ACCEPT\n"+g.id()+"\n"); got != "ERR-NOSESSION\n" {
		t.Errorf("V2: RELAY-ACCEPT from a local session = %q, want ERR-NOSESSION", got)
	}
	clearLocalSession(g.dest)
	markOfflineSession(g.dest)
	if got := rvbCall(t, g, "RELAY-ACCEPT\n"+g.id()+"\n"); got != "ERR-NOSESSION\n" {
		t.Errorf("V2: RELAY-ACCEPT from an offline session = %q, want ERR-NOSESSION", got)
	}
	clearOfflineSession(g.dest)
	rvbAs(11)
	if got := rvbCall(t, g, "RELAY-ACCEPT\n"+g.id()+"\n"); got != "DENIED\n" {
		t.Errorf("V2: RELAY-ACCEPT from another user's caller = %q, want DENIED", got)
	}
	rvbAs(10)
	// The session that opened the ring, before phone B's handshake: relaySigAccept's no-session.
	if got := rvbCall(t, g, "RELAY-ACCEPT\n"+g.id()+"\n"); got != "ERR-NOSESSION\n" {
		t.Errorf("V2: RELAY-ACCEPT before the handshake = %q, want ERR-NOSESSION", got)
	}
}

// V3: RELAY-OUTCOME role a from a session's chooser is DENIED, role b from the gate is DENIED; role a from the gate and
// role b from the session that opened the ring read the outcome, "OK -" when there is none. Role b from another
// session's caller is "OK -", whatever the outcome.
func TestRelayVerbOutcomeRoles(t *testing.T) {
	f := rvbSetup(t, "rvb-outcome")
	rvbReserveB(t, f, f.ref)
	rvbReserveA(t, f)
	relaySigSetOutcome(relaySigKey{role: 'a', callID: f.callID}, "accepted", time.Minute)
	relaySigSetOutcome(relaySigKey{role: 'b', callID: f.callID}, "won", time.Minute)
	if got := rvbCall(t, f, "RELAY-OUTCOME\na\n"+f.id()+"\n"); got != "DENIED\n" {
		t.Errorf("V3: role a from a session's chooser = %q, want DENIED", got)
	}
	if got := rvbCall(t, f, "RELAY-OUTCOME\nb\n"+f.id()+"\n"); got != "OK won\n" {
		t.Errorf("V3: role b from the session that opened the ring = %q, want OK won", got)
	}
	rvbAs(0)
	if got := rvbCall(t, f, "RELAY-OUTCOME\nb\n"+f.id()+"\n"); got != "DENIED\n" {
		t.Errorf("V3: role b from the gate = %q, want DENIED", got)
	}
	if got := rvbCall(t, f, "RELAY-OUTCOME\na\n"+f.id()+"\n"); got != "OK accepted\n" {
		t.Errorf("V3: role a from the gate = %q, want OK accepted", got)
	}
	ownerPeerUID = func(net.Conn) int { return 1000 } // system: not the pinned chooser
	sessionPeerUID = ownerPeerUID
	if got := rvbCall(t, f, "RELAY-OUTCOME\na\n"+f.id()+"\n"); got != "DENIED\n" {
		t.Errorf("V3: role a from a system uid = %q, want DENIED", got)
	}
	rvbAs(0)
	other := [16]byte{1}
	if got := rvbCall(t, f, "RELAY-OUTCOME\na\n"+hex.EncodeToString(other[:])+"\n"); got != "OK -\n" {
		t.Errorf("V3: role a with no outcome = %q, want OK -", got)
	}

	g := rvbSetup(t, "rvb-outcome-other")
	rvbReserveB(t, g, profileRefV2("rvb-outcome-x", "pw x"))
	relaySigSetOutcome(relaySigKey{role: 'b', callID: g.callID}, "won", time.Minute)
	if got := rvbCall(t, g, "RELAY-OUTCOME\nb\n"+g.id()+"\n"); got != "OK -\n" {
		t.Errorf("V3: role b from another session's caller = %q, want OK -", got)
	}
	rvbAs(11)
	if got := rvbCall(t, g, "RELAY-OUTCOME\nb\n"+g.id()+"\n"); got != "DENIED\n" {
		t.Errorf("V3: role b from another user's caller = %q, want DENIED", got)
	}
}

// V4: a call id that is not 32 lowercase hex characters, a role that is not a or b, and a line that did not arrive
// with its LF are ERR, from every caller.
func TestRelayVerbBadArgs(t *testing.T) {
	f := rvbSetup(t, "rvb-badargs")
	id := f.id()
	bad := []string{"", id[:31], id + "0", strings.ToUpper(id[:2]) + id[2:], "g" + id[1:], " " + id[1:], id[:30] + "\r0"}
	if strings.ToUpper(id[:2]) == id[:2] {
		bad[3] = "AB" + id[2:]
	}
	for _, u := range []int{10, 0} {
		rvbAs(u)
		for _, b := range bad {
			for _, req := range []string{"RELAY-ACCEPT\n" + b + "\n", "RELAY-OUTCOME\nb\n" + b + "\n", "RELAY-OUTCOME\na\n" + b + "\n", "RELAY-HANGUP\n" + b + "\n"} {
				if got := rvbCall(t, f, req); got != "ERR\n" {
					t.Errorf("V4: %q from user %d = %q, want ERR", req, u, got)
				}
			}
		}
		for _, req := range []string{"RELAY-OUTCOME\nc\n" + id + "\n", "RELAY-OUTCOME\n\n" + id + "\n", "RELAY-OUTCOME\nab\n" + id + "\n"} {
			if got := rvbCall(t, f, req); got != "ERR\n" {
				t.Errorf("V4: %q from user %d = %q, want ERR", req, u, got)
			}
		}
	}
	rvbAs(10)
	// A last line cut before its LF: each read waits out rvbCall's deadline, so once only.
	for _, req := range []string{"RELAY-ACCEPT\n" + id, "RELAY-HANGUP\n" + id, "RELAY-OUTCOME\nb\n" + id, "RELAY-OUTCOME\nb"} {
		if got := rvbCall(t, f, req); got != "ERR\n" {
			t.Errorf("V4: the cut request %q = %q, want ERR", req, got)
		}
	}
}

// V5: no log line holds the call id, the profile name or its ref; each request writes one line.
func TestRelayVerbLogs(t *testing.T) {
	f := rvbSetup(t, "rvb-logsentinel")
	s := rvbReserveB(t, f, f.ref)
	rvbWorker(s)
	relaySigSetOutcome(relaySigKey{role: 'b', callID: f.callID}, "won", time.Minute)
	reqs := []string{"RELAY-ACCEPT\n" + f.id() + "\n", "RELAY-OUTCOME\nb\n" + f.id() + "\n", "RELAY-OUTCOME\na\n" + f.id() + "\n",
		"RELAY-ACCEPT\n" + f.id()[:31] + "\n", "RELAY-HANGUP\n" + f.id() + "\n", "RELAY-HANGUP\n" + f.id() + "\n"}
	out := captureStderr(t, func() {
		for i, req := range reqs {
			rvbCall(t, f, req)
			if i == 4 && !relaySigTestPoll(func() bool { return relaySigTestGone('b', f.callID) }) {
				t.Error("V5: RELAY-HANGUP did not end phone B's session")
			}
		}
	})
	for _, s := range []string{f.id(), f.id()[:31], f.id()[:8], f.name, f.ref, f.pass} {
		if strings.Contains(out, s) {
			t.Errorf("V5: a log line holds a sensitive value %q:\n%s", s, out)
		}
	}
	n := 0
	for _, l := range strings.Split(strings.TrimSpace(out), "\n") {
		if strings.HasPrefix(l, "[logind] relay-accept: ") || strings.HasPrefix(l, "[logind] relay-outcome: ") ||
			strings.HasPrefix(l, "[logind] relay-hangup: ") {
			n++
		}
	}
	if n != len(reqs) {
		t.Errorf("V5: %d verb log line(s) for %d requests, want one each:\n%s", n, len(reqs), out)
	}
	for _, want := range []string{"[logind] relay-accept: no session\n", "[logind] relay-outcome: class won\n",
		"[logind] relay-outcome: denied\n", "[logind] relay-hangup: ended\n", "[logind] relay-hangup: unchanged\n"} {
		if !strings.Contains(out, want) {
			t.Errorf("V5: the log lacks the class %q:\n%s", want, out)
		}
	}
}

// V6: the three verbs are concurrent-safe (an answer never waits behind a seal or a sign-in) and reach their handlers
// through handleLogin.
func TestRelayVerbConcurrentSafe(t *testing.T) {
	for _, v := range []string{"RELAY-ACCEPT", "RELAY-OUTCOME", "RELAY-HANGUP"} {
		if !concurrentSafeCmd(v) {
			t.Errorf("V6: %s is not in concurrentSafeCmd", v)
		}
	}
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	dest := dsSetup(t, "rvb-dispatch", "10", 10*100000+10123)
	for _, v := range []string{"RELAY-ACCEPT", "RELAY-HANGUP"} {
		if got := dsVerb(t, dest, v, strings.Repeat("0", 32)); got != "ERR-OFF\n" {
			t.Errorf("V6: %s through handleLogin = %q, want ERR-OFF", v, got)
		}
	}
	if got := dsVerb(t, dest, "RELAY-OUTCOME", "b\n"+strings.Repeat("0", 32)); got != "ERR-OFF\n" {
		t.Errorf("V6: RELAY-OUTCOME through handleLogin = %q, want ERR-OFF", got)
	}
}

// V7: RELAY-HANGUP from the session that opened phone B's ring ends the call's sessions and answers OK; with no session
// of the caller's role (none, another session's, or after the end) it answers OK UNCHANGED and ends nothing. The gate
// hangs up role a the same way.
func TestRelayVerbHangup(t *testing.T) {
	f := rvbSetup(t, "rvb-hangup")
	req := "RELAY-HANGUP\n" + f.id() + "\n"
	if got := rvbCall(t, f, req); got != "OK UNCHANGED\n" {
		t.Errorf("V7: RELAY-HANGUP with no session = %q, want OK UNCHANGED", got)
	}
	s := rvbReserveB(t, f, f.ref)
	rvbWorker(s)
	if got := rvbCall(t, f, req); got != "OK\n" {
		t.Fatalf("V7: RELAY-HANGUP with phone B's live session = %q, want OK", got)
	}
	if !relaySigTestPoll(func() bool { return relaySigTestGone('b', f.callID) }) {
		t.Fatal("V7: RELAY-HANGUP did not end phone B's session (relaySigLookup is not nil)")
	}
	if got := rvbCall(t, f, req); got != "OK UNCHANGED\n" {
		t.Errorf("V7: RELAY-HANGUP after the end = %q, want OK UNCHANGED", got)
	}

	o := rvbReserveB(t, f, profileRefV2("rvb-hangup-other", "pw y"))
	rvbWorker(o)
	if got := rvbCall(t, f, req); got != "OK UNCHANGED\n" {
		t.Errorf("V7: RELAY-HANGUP from another session's caller = %q, want OK UNCHANGED", got)
	}
	rvbAs(11)
	if got := rvbCall(t, f, req); got != "DENIED\n" {
		t.Errorf("V7: RELAY-HANGUP from another user's caller = %q, want DENIED", got)
	}
	time.Sleep(20 * time.Millisecond)
	if relaySigTestGone('b', f.callID) {
		t.Fatal("V7: a refused RELAY-HANGUP ended the session")
	}
	o.signalEnd()
	if !relaySigTestPoll(func() bool { return relaySigTestGone('b', f.callID) }) {
		t.Fatal("V7: the other session did not end")
	}

	rvbAs(0)
	if got := rvbCall(t, f, req); got != "OK UNCHANGED\n" {
		t.Errorf("V7: the gate's RELAY-HANGUP with no phone A session = %q, want OK UNCHANGED", got)
	}
	a := rvbReserveA(t, f)
	rvbWorker(a)
	ownerPeerUID = func(net.Conn) int { return 1000 }
	sessionPeerUID = ownerPeerUID
	if got := rvbCall(t, f, req); got != "DENIED\n" {
		t.Errorf("V7: RELAY-HANGUP from a system uid = %q, want DENIED", got)
	}
	rvbAs(0)
	if got := rvbCall(t, f, req); got != "OK\n" {
		t.Fatalf("V7: the gate's RELAY-HANGUP with phone A's session = %q, want OK", got)
	}
	if !relaySigTestPoll(func() bool { return relaySigTestGone('a', f.callID) }) {
		t.Fatal("V7: the gate's RELAY-HANGUP did not end phone A's session")
	}
}

// V8: the whole path on the hub: phone A and phone B finish the handshake, the session that opened the ring answers
// with RELAY-ACCEPT (OK sent, and again OK sent), reads "won", the gate reads "accepted", and RELAY-HANGUP ends both
// sessions. After phone B's worker releases its session, RELAY-OUTCOME b still reads the "ended" the hang-up recorded
// (V10 on the real worker).
func TestRelayVerbAcceptOnHub(t *testing.T) {
	f := rvbSetup(t, "rvb-hub")
	p := relaySigTestPairingNew(t, f.callID, f.rvID)
	relaySigTestStartA(t, f.h, f.callID, f.rvID, p.snap)
	rvbReserveB(t, f, f.ref)
	relaySigTestStartB(t, f.callID, f.rvID, p)
	relaySigTestWaitReady(t, "V8", f.callID, 1)
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(f.callID) }) {
		t.Fatal("V8: phone B did not send its handshake frame")
	}
	for i := 0; i < 2; i++ {
		if got := rvbCall(t, f, "RELAY-ACCEPT\n"+f.id()+"\n"); got != "OK sent\n" {
			t.Fatalf("V8: RELAY-ACCEPT #%d = %q, want OK sent", i+1, got)
		}
	}
	relaySigTestWaitOutcome(t, "V8: phone B after the ACCEPT", "b", f.callID, "won")
	if got := rvbCall(t, f, "RELAY-OUTCOME\nb\n"+f.id()+"\n"); got != "OK won\n" {
		t.Errorf("V8: RELAY-OUTCOME b = %q, want OK won", got)
	}
	relaySigTestWaitOutcome(t, "V8: phone A after the ACCEPT", "a", f.callID, "accepted")
	rvbAs(0)
	if got := rvbCall(t, f, "RELAY-OUTCOME\na\n"+f.id()+"\n"); got != "OK accepted\n" {
		t.Errorf("V8: RELAY-OUTCOME a = %q, want OK accepted", got)
	}
	rvbAs(10)
	if got := rvbCall(t, f, "RELAY-HANGUP\n"+f.id()+"\n"); got != "OK\n" {
		t.Fatalf("V8: RELAY-HANGUP = %q, want OK", got)
	}
	if !relaySigTestPoll(func() bool { return relaySigTestGone('a', f.callID) && relaySigTestGone('b', f.callID) }) {
		t.Fatal("V8: RELAY-HANGUP did not end both sessions")
	}
	// relaySigRunB's deferred relaySigRelease has removed phone B's session, and the outcome RELAY-HANGUP's relaySigEnd
	// recorded, "ended" (each side records it at its own end, NWP-20261227-16), is kept: the opening session reads it.
	if got := rvbCall(t, f, "RELAY-OUTCOME\nb\n"+f.id()+"\n"); got != "OK ended\n" {
		t.Errorf("V10: RELAY-OUTCOME b after phone B's worker released its session = %q, want OK ended", got)
	}
}

// V9: role b's gate with a REAL Unix socket peer (SO_PEERCRED through peerUID, no seam replaced): the caller of the
// session's Android user, whose session opened the ring, is the session's own, and the gate writes nothing. As root
// (uid 0) sessionCaller refuses every peer, so the gate must answer denied there.
func TestRelayVerbRealPeer(t *testing.T) {
	f := rvbSetup(t, "rvb-realpeer")
	ownerPeerUID, sessionPeerUID = peerUID, peerUID
	uid := os.Getuid()
	if err := markRoamSession(f.dest, f.name, f.pass, strconv.Itoa(uid/100000), ""); err != nil {
		t.Fatal(err)
	}
	rvbReserveB(t, f, f.ref)
	sock := filepath.Join(t.TempDir(), "s")
	ln, err := net.ListenUnix("unix", &net.UnixAddr{Name: sock, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	cli, err := net.Dial("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	defer cli.Close()
	srv, err := ln.AcceptUnix()
	if err != nil {
		t.Fatal(err)
	}
	defer srv.Close()
	var got relayVerbCheck
	out := captureStderr(t, func() { got = relayVerbSessionB(srv, f.dest, f.callID) })
	want := relayVerbMine
	if uid == 0 {
		want = relayVerbDenied
	}
	if got != want {
		t.Errorf("V9: the gate for a real peer of uid %d = %d, want %d", uid, got, want)
	}
	if out != "" {
		t.Errorf("V9: the gate wrote a log line:\n%s", out)
	}
	if uid != 0 {
		other := f.callID
		other[0] ^= 1
		if got := relayVerbSessionB(srv, f.dest, other); got != relayVerbNoSession {
			t.Errorf("V9: the gate for a call with no phone B session = %d, want no session", got)
		}
	}
}

// V10: phone B's terminal outcome outlives its signalling session. relaySigRunB keeps the outcome and its deferred
// relaySigRelease then removes the session; the session that opened the ring still reads each class until the TTL.
// Another profile's session on the same Android user reads "OK -", another user's caller and the gate are DENIED.
func TestRelayVerbOutcomeAfterRelease(t *testing.T) {
	f := rvbSetup(t, "rvb-terminal")
	req := "RELAY-OUTCOME\nb\n" + f.id() + "\n"
	for _, class := range []string{"taken", "cancelled", "unanswered", "ended", "no-join", "bad-handshake", "bad-frame"} {
		s := rvbReserveB(t, f, f.ref)
		relaySigSetOutcome(relaySigKey{role: 'b', callID: f.callID}, class, time.Minute)
		relaySigRelease(s)
		if relaySigLookup(relaySigKey{role: 'b', callID: f.callID}) != nil {
			t.Fatalf("V10: phone B's session is still registered after relaySigRelease (%s)", class)
		}
		if got := rvbCall(t, f, req); got != "OK "+class+"\n" {
			t.Errorf("V10: the opening session reads %s after the release: got %q, want OK %s", class, got, class)
		}
	}
	if err := markRoamSession(f.dest, "rvb-terminal-other", "pw rvb-terminal-other correct horse", "10", ""); err != nil {
		t.Fatal(err)
	}
	if got := rvbCall(t, f, req); got != "OK -\n" {
		t.Errorf("V10: another profile's session reads phone B's outcome after the release: got %q, want OK -", got)
	}
	if err := markRoamSession(f.dest, f.name, f.pass, "10", ""); err != nil {
		t.Fatal(err)
	}
	rvbAs(11)
	if got := rvbCall(t, f, req); got != "DENIED\n" {
		t.Errorf("V10: another user's caller after the release = %q, want DENIED", got)
	}
	rvbAs(0)
	if got := rvbCall(t, f, req); got != "DENIED\n" {
		t.Errorf("V10: role b from the gate after the release = %q, want DENIED", got)
	}
	rvbAs(10)
	os.Remove(filepath.Join(f.dest, roamSessionFile))
	if got := rvbCall(t, f, req); got != "OK -\n" {
		t.Errorf("V10: no session reads phone B's outcome after the release: got %q, want OK -", got)
	}
}
