package main

// NWP-20261221-06 -- relay_signal.go, call relay R5b's signalling leg. S1..S10 below; test-relay-rv.sh runs them with
// the rendezvous tests and mutates the code they pin. The hub is relay_rv_test.go's relayRvNewHub, which plays the
// gateway's wire. Phone A's initiators come from relayNoiseInitiator and phone B's responders from
// newRelayNoiseHandshake + readMessage1, as RELAY-RING and RELAY-OPEN make them. The registry holds one session per
// role and call, so a test runs one real phone B; every other phone B is a raw peer (relaySigTestRaw) that speaks the
// frame format by hand.

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"strings"
	"sync"
	"testing"
	"time"
)

// relaySigTestPairing is one pairing of a call: phone A's initiator snapshot and hs1, and the keys phone B needs.
type relaySigTestPairing struct {
	snap      relaySigSnap
	hs1       []byte
	relayPriv []byte
	devPub    []byte
	devPriv   []byte
	relayPub  []byte
	prologue  []byte
}

func relaySigTestPairingNew(t *testing.T, callID, rvID [16]byte) *relaySigTestPairing {
	t.Helper()
	relayPub, relayPriv, err := newTelephonyKeypair()
	if err != nil {
		t.Fatal(err)
	}
	devPub, devPriv, err := newRelayDeviceKey()
	if err != nil {
		t.Fatal(err)
	}
	var dk, rk [32]byte
	copy(dk[:], key32(devPriv))
	copy(rk[:], key32(relayPub))
	prologue := relayNoisePrologue(callID, rvID)
	hs1, st, err := relayNoiseInitiator(dk, rk, prologue)
	if err != nil {
		t.Fatal(err)
	}
	return &relaySigTestPairing{snap: relaySigSnap{hs1Sum: sha256.Sum256(hs1), state: st,
		keys: relaySigRekeyKeys{priv: dk, pub: rk, prologue: append([]byte(nil), prologue...)}}, hs1: hs1,
		relayPriv: relayPriv, devPub: key32(devPub), devPriv: key32(devPriv), relayPub: key32(relayPub), prologue: prologue}
}

// responder is a fresh phone B responder for the pairing, after message 1.
func (p *relaySigTestPairing) responder(t *testing.T) *relayNoiseHandshake {
	t.Helper()
	hs, err := newRelayNoiseHandshake(false, p.relayPriv, p.devPub, p.prologue, relayNoiseFreshEphemeral)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := hs.readMessage1(p.hs1); err != nil {
		t.Fatal(err)
	}
	return hs
}

// relaySigTestSetup starts a hub, points the gateway at it, restores every var the tests change and ends every
// session when the test ends.
func relaySigTestSetup(t *testing.T) (h *relayRvHub, callID, rvID [16]byte) {
	t.Helper()
	h = relayRvNewHub(t)
	t.Setenv("GATEWAY_URL", h.srv.URL)
	tries, gap, callTTL, openTTL := relaySigJoinTries, relaySigJoinGap, relayCallTTL, relayOpenTTL
	startA, startB, beforeK := relaySigStartA, relaySigStartB, relaySigBeforeRekeySend
	relaySigTestReset(t)
	t.Cleanup(func() {
		relaySigTestReset(t)
		relaySigJoinTries, relaySigJoinGap, relayCallTTL, relayOpenTTL = tries, gap, callTTL, openTTL
		relaySigStartA, relaySigStartB, relaySigBeforeRekeySend = startA, startB, beforeK
	})
	rand.Read(callID[:])
	rand.Read(rvID[:])
	return h, callID, rvID
}

// relaySigTestReset ends every session, waits for its worker, and forgets every outcome and logged class.
func relaySigTestReset(t *testing.T) {
	relaySigMu.Lock()
	var live []*relaySigSession
	for k, s := range relaySigSessions {
		if s.started {
			live = append(live, s)
		} else {
			delete(relaySigSessions, k)
		}
	}
	relaySigMu.Unlock()
	for _, s := range live {
		s.signalEnd()
		s.signalCancel()
		select {
		case <-s.done:
		case <-time.After(10 * time.Second):
			t.Errorf("a relay-sig worker did not end within 10 s")
		}
	}
	relaySigMu.Lock()
	relaySigOutcomes = map[relaySigKey]relaySigOutcomeEntry{}
	relaySigSeen = map[string]int{}
	relaySigMu.Unlock()
}

// relaySigTestStartA starts phone A's session through the real hook and waits until the hub holds its socket: the
// hub drops a B frame that arrives with no A, where the gateway refuses that B before the upgrade.
func relaySigTestStartA(t *testing.T, h *relayRvHub, callID, rvID [16]byte, snaps ...relaySigSnap) {
	t.Helper()
	relaySigStartAGo(callID, rvID, snaps)
	if !relaySigTestPoll(func() bool {
		h.mu.Lock()
		defer h.mu.Unlock()
		return h.a != nil
	}) {
		t.Fatal("phone A did not join the hub")
	}
}

// relaySigTestStartB runs phone B's worker for the pairing, as RELAY-OPEN's hook does.
func relaySigTestStartB(t *testing.T, callID, rvID [16]byte, p *relaySigTestPairing) {
	t.Helper()
	hs, sum, keys := p.responder(t), p.snap.hs1Sum, p.bKeys()
	goSafe("relay-sig test b", func() { relaySigRunB(callID, rvID, hs, sum, keys) })
}

// bKeys is what phone B's session needs for a fresh responder of the pairing, as RELAY-OPEN's entry holds it.
func (p *relaySigTestPairing) bKeys() *relaySigRekeyKeys {
	k := &relaySigRekeyKeys{prologue: append([]byte(nil), p.prologue...)}
	copy(k.priv[:], p.relayPriv)
	copy(k.pub[:], p.devPub)
	return k
}

// relaySigTestPoll waits up to 5 s for cond.
func relaySigTestPoll(cond func() bool) bool {
	deadline := time.Now().Add(5 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			return false
		}
		time.Sleep(5 * time.Millisecond)
	}
	return true
}

func relaySigTestOutcomeIs(role string, callID [16]byte, want ...string) func() bool {
	return func() bool {
		got := relaySigOutcome(role, callID)
		for _, w := range want {
			if got == w {
				return true
			}
		}
		return false
	}
}

// relaySigTestWaitOutcome fails with what unless role's outcome becomes one of want within 5 s.
func relaySigTestWaitOutcome(t *testing.T, what, role string, callID [16]byte, want ...string) {
	t.Helper()
	if !relaySigTestPoll(relaySigTestOutcomeIs(role, callID, want...)) {
		t.Fatalf("%s: role %s's outcome is %q, want one of %q", what, role, relaySigOutcome(role, callID), want)
	}
}

func relaySigTestSeen(class string) int {
	relaySigMu.Lock()
	defer relaySigMu.Unlock()
	return relaySigSeen[class]
}

// relaySigTestWaitSeen fails with what unless class has been logged n times within 5 s.
func relaySigTestWaitSeen(t *testing.T, what, class string, n int) {
	t.Helper()
	if !relaySigTestPoll(func() bool { return relaySigTestSeen(class) >= n }) {
		t.Fatalf("%s: the class %q was logged %d time(s), want %d", what, class, relaySigTestSeen(class), n)
	}
}

// relaySigTestReady is how many channels phone A has a transport for, -1 with no A session.
func relaySigTestReady(callID [16]byte) int {
	s := relaySigLookup(relaySigKey{role: 'a', callID: callID})
	if s == nil {
		return -1
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.ready
}

func relaySigTestWaitReady(t *testing.T, what string, callID [16]byte, n int) {
	t.Helper()
	if !relaySigTestPoll(func() bool { return relaySigTestReady(callID) == n }) {
		t.Fatalf("%s: phone A finished %d handshake(s), want %d", what, relaySigTestReady(callID), n)
	}
}

// relaySigTestBJoined reports whether phone B's session for callID has sent its handshake frame.
func relaySigTestBJoined(callID [16]byte) bool {
	s := relaySigLookup(relaySigKey{role: 'b', callID: callID})
	if s == nil {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.c != nil
}

func relaySigTestGone(role byte, callID [16]byte) bool {
	return relaySigLookup(relaySigKey{role: role, callID: callID}) == nil
}

// relaySigTestRaw is a raw phone B: it joins as role b and sends the handshake frame for p (under sum when it is not
// nil, and with msg2's last byte flipped when tamper). It returns the client, its transport and msg2.
func relaySigTestRaw(t *testing.T, h *relayRvHub, rvID [16]byte, p *relaySigTestPairing, sum *[32]byte, tamper bool) (*relayRvClient, *relayNoiseTransport, []byte) {
	t.Helper()
	c, err := relayRvDial(h.srv.URL, hex.EncodeToString(rvID[:]), "b")
	if err != nil {
		t.Fatalf("a raw phone B did not join: %v", err)
	}
	t.Cleanup(c.Close)
	hs := p.responder(t)
	msg2, err := hs.writeMessage2(nil)
	if err != nil {
		t.Fatal(err)
	}
	tr, _, err := hs.finish()
	if err != nil {
		t.Fatal(err)
	}
	d := p.snap.hs1Sum
	if sum != nil {
		d = *sum
	}
	wire := append([]byte(nil), msg2...)
	if tamper {
		wire[len(wire)-1] ^= 0x01
	}
	frame := append(append([]byte{relaySigFrameH}, d[:]...), wire...)
	if err := c.Send(0, frame); err != nil {
		t.Fatalf("a raw phone B's handshake frame: %v", err)
	}
	return c, tr, msg2
}

// relaySigTestRawSend sends one verb from a raw phone B.
func relaySigTestRawSend(t *testing.T, c *relayRvClient, tr *relayNoiseTransport, verb byte) {
	t.Helper()
	ct, err := tr.Encrypt([]byte{verb})
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Send(0, ct); err != nil {
		t.Fatalf("a raw phone B's verb: %v", err)
	}
}

// relaySigTestRawRecv is the next verb a raw phone B gets within d, or 0 with none (a closed socket is 0xff).
func relaySigTestRawRecv(t *testing.T, c *relayRvClient, tr *relayNoiseTransport, d time.Duration) byte {
	t.Helper()
	for {
		ev, ok := c.Recv(d)
		if !ok {
			return 0
		}
		switch ev.Kind {
		case relayRvFrame:
			pt, err := tr.Decrypt(ev.Payload)
			if err != nil || len(pt) != 1 {
				t.Fatalf("a raw phone B got a frame that does not open to one byte (%v)", err)
			}
			return pt[0]
		case relayRvEnded, relayRvClosed:
			return 0xff
		}
	}
}

// S1: one phone B finishes the handshake on the rendezvous and accepts: phone A "accepted", phone B "won". Before the
// handshake, relaySigAccept has no session.
func TestRelaySigOneB(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p := relaySigTestPairingNew(t, callID, rvID)
	if got := relaySigAccept(callID); got != "no-session" {
		t.Fatalf("S1: relaySigAccept with no session = %q, want no-session", got)
	}
	relaySigTestStartA(t, h, callID, rvID, p.snap)
	relaySigTestStartB(t, callID, rvID, p)
	relaySigTestWaitReady(t, "S1", callID, 1)
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(callID) }) {
		t.Fatal("S1: phone B did not send its handshake frame")
	}
	if got := relaySigAccept(callID); got != "sent" {
		t.Fatalf("S1: relaySigAccept = %q, want sent", got)
	}
	relaySigTestWaitOutcome(t, "S1: phone A after the ACCEPT", "a", callID, "accepted")
	relaySigTestWaitOutcome(t, "S1: phone B after the ACCEPT", "b", callID, "won")
	if relaySigTestGone('a', callID) || relaySigTestGone('b', callID) {
		t.Fatal("S1: a won call's sessions ended without relaySigEnd")
	}
	relaySigEnd(callID)
	if !relaySigTestPoll(func() bool { return relaySigTestGone('a', callID) && relaySigTestGone('b', callID) }) {
		t.Fatal("S1: relaySigEnd did not end both sessions")
	}
	_ = h
}

// S2: three pairings (three profiles own the SIM). The first ACCEPT wins: it gets WON, every other channel TAKEN (the
// real phone B records "taken"), and a later ACCEPT gets TAKEN and does not change the winner.
func TestRelaySigFirstAcceptWins(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p1 := relaySigTestPairingNew(t, callID, rvID)
	p2 := relaySigTestPairingNew(t, callID, rvID)
	p3 := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartA(t, h, callID, rvID, p1.snap, p2.snap, p3.snap)
	r1, t1, _ := relaySigTestRaw(t, h, rvID, p1, nil, false)
	relaySigTestStartB(t, callID, rvID, p2)
	r3, t3, _ := relaySigTestRaw(t, h, rvID, p3, nil, false)
	relaySigTestWaitReady(t, "S2: phone A finished every pairing", callID, 3)

	relaySigTestRawSend(t, r1, t1, relaySigVerbAccept)
	if got := relaySigTestRawRecv(t, r1, t1, 3*time.Second); got != relaySigVerbWon {
		t.Fatalf("S2: the first ACCEPT got %d, want WON (%d)", got, relaySigVerbWon)
	}
	relaySigTestWaitOutcome(t, "S2: phone A", "a", callID, "accepted")
	relaySigTestWaitOutcome(t, "S2: B2, the real phone B that did not accept", "b", callID, "taken")
	if got := relaySigTestRawRecv(t, r3, t3, 3*time.Second); got != relaySigVerbTaken {
		t.Fatalf("S2: the loser B3 got %d at the win, want TAKEN (%d)", got, relaySigVerbTaken)
	}
	relaySigTestRawSend(t, r3, t3, relaySigVerbAccept)
	if got := relaySigTestRawRecv(t, r3, t3, 3*time.Second); got != relaySigVerbTaken {
		t.Fatalf("S2: the late ACCEPT got %d, want TAKEN (%d)", got, relaySigVerbTaken)
	}
	if got := relaySigTestRawRecv(t, r1, t1, 300*time.Millisecond); got != 0 {
		t.Fatalf("S2: the winner got %d after a late ACCEPT, want nothing", got)
	}
}

// S3: two phone Bs answer ONE pairing (a second phone B of one profile): the second gets a 'K' (class "rekey", never
// "spent"); while it does not answer it, its ACCEPT under the spent pairing's transport is ignored, and the first
// still wins.
func TestRelaySigSpentPairing(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartA(t, h, callID, rvID, p.snap)
	relaySigTestStartB(t, callID, rvID, p)
	relaySigTestWaitReady(t, "S3: the first phone B", callID, 1)
	r2, t2, _ := relaySigTestRaw(t, h, rvID, p, nil, false)
	relaySigTestWaitSeen(t, "S3: the second phone B of one pairing", "rekey", 1)
	if relaySigTestRawK(t, r2, 3*time.Second) == nil {
		t.Fatal("S3: the second phone B of one pairing got no 'K' frame")
	}
	if relaySigTestSeen("spent") != 0 {
		t.Fatal("S3: the second phone B of one pairing got the class spent, want rekey")
	}
	relaySigTestRawSend(t, r2, t2, relaySigVerbAccept) // ignored: the channel waits for the fresh handshake
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(callID) }) {
		t.Fatal("S3: the first phone B did not join")
	}
	if got := relaySigAccept(callID); got != "sent" {
		t.Fatalf("S3: relaySigAccept = %q, want sent", got)
	}
	relaySigTestWaitOutcome(t, "S3: the first phone B", "b", callID, "won")
	relaySigTestWaitOutcome(t, "S3: phone A", "a", callID, "accepted")
	if got := relaySigTestRawRecv(t, r2, t2, 300*time.Millisecond); got != 0 {
		t.Fatalf("S3: the channel that never answered its 'K' got %d, want nothing", got)
	}
}

// S4: relaySigCancelA with no winner sends CANCEL to every channel and ends: both phone Bs "cancelled". After a win
// it sends CANCEL to the losers only: the winner gets nothing and its socket stays open.
func TestRelaySigCancelA(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p1 := relaySigTestPairingNew(t, callID, rvID)
	p2 := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartA(t, h, callID, rvID, p1.snap, p2.snap)
	relaySigTestStartB(t, callID, rvID, p1)
	r2, t2, _ := relaySigTestRaw(t, h, rvID, p2, nil, false)
	relaySigTestWaitReady(t, "S4: no winner", callID, 2)
	relaySigCancelA(callID)
	relaySigTestWaitOutcome(t, "S4: the real phone B, no winner", "b", callID, "cancelled")
	if got := relaySigTestRawRecv(t, r2, t2, 3*time.Second); got != relaySigVerbCancel {
		t.Fatalf("S4: the raw phone B got %d at the cancel, want CANCEL (%d)", got, relaySigVerbCancel)
	}
	relaySigTestWaitOutcome(t, "S4: phone A, no winner", "a", callID, "cancelled")
	if !relaySigTestPoll(func() bool { return relaySigTestGone('a', callID) }) {
		t.Fatal("S4: phone A's session outlived a cancel with no winner")
	}

	// After a win: a raw winner, the real phone B loses.
	var call2, rv2 [16]byte
	rand.Read(call2[:])
	rand.Read(rv2[:])
	q1 := relaySigTestPairingNew(t, call2, rv2)
	q2 := relaySigTestPairingNew(t, call2, rv2)
	if !relaySigTestPoll(func() bool { h.mu.Lock(); defer h.mu.Unlock(); return h.a == nil }) {
		t.Fatal("S4: the hub still holds the first call's phone A")
	}
	relaySigTestStartA(t, h, call2, rv2, q1.snap, q2.snap)
	w, tw, _ := relaySigTestRaw(t, h, rv2, q1, nil, false)
	relaySigTestStartB(t, call2, rv2, q2)
	relaySigTestWaitReady(t, "S4: after a win", call2, 2)
	relaySigTestRawSend(t, w, tw, relaySigVerbAccept)
	if got := relaySigTestRawRecv(t, w, tw, 3*time.Second); got != relaySigVerbWon {
		t.Fatalf("S4: the winner got %d, want WON", got)
	}
	relaySigTestWaitOutcome(t, "S4: the loser", "b", call2, "taken", "cancelled")
	n := relaySigTestSeen("cancelled")
	relaySigCancelA(call2)
	relaySigTestWaitSeen(t, "S4: the cancel after a win", "cancelled", n+1)
	if got := relaySigTestRawRecv(t, w, tw, 300*time.Millisecond); got != 0 {
		t.Fatalf("S4: the winner got %d at a cancel after the win, want nothing and its socket open", got)
	}
	if relaySigTestGone('a', call2) || relaySigOutcome("a", call2) != "accepted" {
		t.Fatalf("S4: the cancel after a win ended phone A's session (outcome %q)", relaySigOutcome("a", call2))
	}
}

// S5: a handshake frame under a digest no snapshot has is "no-match" and spends nothing; a tampered msg2 under the
// right digest is "bad-handshake" and spends that pairing only (relayNoiseFinish spends its state whatever the
// outcome), so a later correct answer to it gets a fresh 'K' (class "rekey", never "spent"), while the other pairing
// still finishes and wins.
func TestRelaySigDigestMatch(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p1 := relaySigTestPairingNew(t, callID, rvID)
	p2 := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartA(t, h, callID, rvID, p1.snap, p2.snap)
	var wrong [32]byte
	rand.Read(wrong[:])
	relaySigTestRaw(t, h, rvID, p1, &wrong, false) // pairing 1's good msg2, under a digest nobody has
	relaySigTestWaitSeen(t, "S5: a wrong digest", "no-match", 1)
	if relaySigTestSeen("handshake") != 0 || relaySigTestReady(callID) != 0 {
		t.Fatal("S5: a wrong digest finished a pairing: want no-match")
	}
	relaySigTestRaw(t, h, rvID, p2, nil, true)
	relaySigTestWaitSeen(t, "S5: a tampered msg2", "bad-handshake", 1)
	relaySigTestRaw(t, h, rvID, p2, nil, false)
	relaySigTestWaitSeen(t, "S5: pairing 2 answered again after the tampered msg2", "rekey", 1)
	if relaySigTestSeen("spent") != 0 {
		t.Fatal("S5: pairing 2 answered again got the class spent, want rekey")
	}
	relaySigTestStartB(t, callID, rvID, p1)
	relaySigTestWaitReady(t, "S5: pairing 1 after the wrong digest", callID, 1)
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(callID) }) {
		t.Fatal("S5: phone B did not join")
	}
	if got := relaySigAccept(callID); got != "sent" {
		t.Fatalf("S5: relaySigAccept = %q", got)
	}
	relaySigTestWaitOutcome(t, "S5: pairing 1's phone B", "b", callID, "won")
}

// S6: with NOWHERE_CALL_RELAY off neither role dials: outcome "off", the signalling off line, and no request at the
// hub. The rendezvous client's own flag check stays, so a missing signalling check shows as its "relay-rv: off".
func TestRelaySigFlagOff(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p := relaySigTestPairingNew(t, callID, rvID)
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	for _, role := range []string{"a", "b"} {
		logs := captureStderr(t, func() {
			if role == "a" {
				relaySigRunA(callID, rvID, []relaySigSnap{p.snap})
			} else {
				relaySigRunB(callID, rvID, p.responder(t), p.snap.hs1Sum, p.bKeys())
			}
		})
		if strings.Contains(logs, "[logind] relay-rv: off") {
			t.Errorf("S6: signalling off must not call relayRvDial (role %s):\n%s", role, logs)
		}
		if !strings.Contains(logs, "[logind] relay-sig: off\n") {
			t.Errorf("S6: role %s with the flag off did not log the class off:\n%s", role, logs)
		}
		if got := relaySigOutcome(role, callID); got != "off" {
			t.Errorf("S6: role %s with the flag off has the outcome %q, want off", role, got)
		}
	}
	if n := h.requests.Load(); n != 0 {
		t.Errorf("S6: the flag off, the hub saw %d request(s)", n)
	}
}

// S7: phone B reaches the rendezvous id before phone A: the hub answers 404 until A joins, and B joins on a retry.
func TestRelaySigBFirst(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	h.relaySigBNeedsA = true
	relaySigJoinGap = 300 * time.Millisecond
	p := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartB(t, callID, rvID, p)
	if !relaySigTestPoll(func() bool { return h.requests.Load() >= 1 }) {
		t.Fatal("S7: phone B never asked")
	}
	relaySigTestStartA(t, h, callID, rvID, p.snap)
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(callID) }) {
		t.Fatalf("S7: B did not join after its first refusal (outcome %q)", relaySigOutcome("b", callID))
	}
	relaySigTestWaitReady(t, "S7", callID, 1)
	if got := relaySigAccept(callID); got != "sent" {
		t.Fatalf("S7: relaySigAccept = %q", got)
	}
	relaySigTestWaitOutcome(t, "S7: phone B", "b", callID, "won")
}

// S8: nobody accepts: phone A closes at relayCallTTL and phone B at relayOpenTTL (both shortened here).
func TestRelaySigUnanswered(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	relayCallTTL, relayOpenTTL = 500*time.Millisecond, 500*time.Millisecond
	p := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartA(t, h, callID, rvID, p.snap)
	relaySigTestStartB(t, callID, rvID, p)
	relaySigTestWaitReady(t, "S8", callID, 1)
	if !relaySigTestPoll(func() bool { return relaySigTestGone('a', callID) && relaySigTestGone('b', callID) }) {
		t.Fatal("S8: an unanswered call's sessions outlived the TTL")
	}
	if got := relaySigTestSeen("unanswered"); got < 1 {
		t.Fatalf("S8: no session logged unanswered")
	}
}

// relaySigTestHeld is the class the outcome map holds for key, read under the lock without relaySigOutcome or
// relaySigSetOutcome, so their lazy cleanup cannot hide an outcome that outlived its TTL.
func relaySigTestHeld(key relaySigKey) (string, bool) {
	relaySigMu.Lock()
	defer relaySigMu.Unlock()
	e, ok := relaySigOutcomes[key]
	return e.class, ok
}

// S11: an outcome leaves RAM at its TTL with no later outcome read or write, and an older expiry leaves a newer
// outcome for the same key in place.
func TestRelaySigOutcomeExpiry(t *testing.T) {
	_, callID, _ := relaySigTestSetup(t)
	idle := relaySigKey{role: 'b', callID: callID}
	relaySigSetOutcome(idle, "taken", 20*time.Millisecond)
	if c, ok := relaySigTestHeld(idle); !ok || c != "taken" {
		t.Fatalf("S11: the outcome was not kept (held %q, %v)", c, ok)
	}
	if !relaySigTestPoll(func() bool { _, ok := relaySigTestHeld(idle); return !ok }) {
		t.Fatal("S11: an idle outcome stayed in RAM past its TTL")
	}
	newer := relaySigKey{role: 'a', callID: callID}
	relaySigSetOutcome(newer, "cancelled", 20*time.Millisecond)
	relaySigSetOutcome(newer, "accepted", time.Hour)
	time.Sleep(200 * time.Millisecond)
	if c, ok := relaySigTestHeld(newer); !ok || c != "accepted" {
		t.Fatalf("S11: the older expiry removed the newer outcome (held %q, %v)", c, ok)
	}
}

// S9: the log holds fixed classes only: no call id, rendezvous id, digest or msg2.
func TestRelaySigLogs(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p1 := relaySigTestPairingNew(t, callID, rvID)
	p2 := relaySigTestPairingNew(t, callID, rvID)
	var msg2 []byte
	out := captureStderr(t, func() {
		relaySigTestStartA(t, h, callID, rvID, p1.snap, p2.snap)
		relaySigTestStartB(t, callID, rvID, p1)
		_, _, msg2 = relaySigTestRaw(t, h, rvID, p2, nil, false)
		relaySigTestWaitReady(t, "S9", callID, 2)
		if !relaySigTestPoll(func() bool { return relaySigTestBJoined(callID) }) {
			t.Fatal("S9: phone B did not join")
		}
		relaySigAccept(callID)
		relaySigTestWaitOutcome(t, "S9", "a", callID, "accepted")
		relaySigTestWaitOutcome(t, "S9", "b", callID, "won")
	})
	if !strings.Contains(out, "[logind] relay-sig: accepted\n") {
		t.Fatalf("S9: the control class is not in the log:\n%s", out)
	}
	for _, s := range []string{hex.EncodeToString(callID[:]), hex.EncodeToString(rvID[:]),
		hex.EncodeToString(p1.snap.hs1Sum[:]), hex.EncodeToString(p2.snap.hs1Sum[:]), hex.EncodeToString(msg2),
		base64.StdEncoding.EncodeToString(msg2), h.srv.URL} {
		if strings.Contains(out, s) {
			t.Errorf("S9: a log line holds a sensitive value %q:\n%s", s, out)
		}
	}
	for _, line := range strings.Split(strings.TrimSpace(out), "\n") {
		if strings.HasPrefix(line, "[logind] relay-sig: ") && strings.Contains(strings.TrimPrefix(line, "[logind] relay-sig: "), " ") {
			t.Errorf("S9: a log line holds more than one class: %q", line)
		}
	}
}

// S10: the hooks. RELAY-RING starts phone A just before the push, with one snapshot per target; RELAY-RING-CANCEL
// reaches phone A's session.
func TestRelaySigRingHook(t *testing.T) {
	f := rrvSetup(t)
	a, b := rrvTwoOwners(t, f)
	type call struct {
		callID, rvID [16]byte
		snaps        []relaySigSnap
		pushed       int
	}
	var got []call
	relaySigStartA = func(callID, rvID [16]byte, snaps []relaySigSnap) {
		got = append(got, call{callID, rvID, snaps, f.srv.total()})
	}
	callID, rvID, _ := rrvIDs(t, rrvRing(t, f))
	if len(got) != 1 {
		t.Fatalf("S10: RELAY-RING did not start A (%d calls of the hook)", len(got))
	}
	c := got[0]
	if c.callID != callID || c.rvID != rvID {
		t.Fatal("S10: the hook got other ids than the reply's")
	}
	if c.pushed != 0 {
		t.Fatalf("S10: the hook ran after %d push(es), want before the push", c.pushed)
	}
	if len(c.snaps) != 2 {
		t.Fatalf("S10: the hook got %d snapshot(s), want one per target (2)", len(c.snaps))
	}
	want := map[[32]byte]bool{}
	for _, o := range []struct {
		o    rrvOwner
		path string
	}{{a, "/push/rrvA"}, {b, "/push/rrvB"}} {
		bodies := f.srv.got(o.path)
		if len(bodies) != 1 {
			t.Fatalf("S10: %d bodies pushed to %s", len(bodies), o.path)
		}
		want[sha256.Sum256(rrvOpen(t, o.o, bodies[0]).HS1)] = true
	}
	relayCallMu.Lock()
	states := map[*relayNoiseInitiatorState][32]byte{}
	for k, e := range relayCallTable {
		if k.callID == callID {
			states[e.state] = e.hs1Sum
		}
	}
	relayCallMu.Unlock()
	var zero [32]byte
	for _, s := range c.snaps {
		if s.keys.priv == zero || s.keys.pub == zero || string(s.keys.prologue) != string(relayNoisePrologue(callID, rvID)) {
			t.Error("S10: a snapshot does not carry the device key, relay key and prologue a fresh initiator needs")
		}
		if !want[s.hs1Sum] {
			t.Error("S10: a snapshot's hs1Sum is not the digest of a pushed hs1")
		}
		if sum, ok := states[s.state]; !ok || sum != s.hs1Sum {
			t.Error("S10: a snapshot's state is not its pairing's entry in relayCallTable")
		}
	}
	// RELAY-RING-CANCEL reaches phone A's session.
	s := relaySigReserve(relaySigKey{role: 'a', callID: callID}, "")
	if s == nil {
		t.Fatal("S10: a session for the call already exists")
	}
	t.Cleanup(func() { relaySigRelease(s) })
	if reply := rrvDrive(t, f, "RELAY-RING-CANCEL\n"+hex.EncodeToString(callID[:])+"\n"); !strings.HasPrefix(reply, "OK cancel ") {
		t.Fatalf("S10: the cancel = %q", reply)
	}
	if !s.cancelled() {
		t.Fatal("S10: RELAY-RING-CANCEL did not cancel phone A's session")
	}
}

// S10: RELAY-OPEN starts phone B with its hs1Sum, takes the entry out of the table, keeps the first session on a
// repeat, and its cancel path ends a session that has not won and spares one that has.
func TestRelaySigOpenHook(t *testing.T) {
	f := roSetup(t, "relaysig-open-hook", roLabel2)
	h, callID, rvID := relaySigTestSetup(t)
	ring := func(callID, rvID [16]byte) (string, relaySigSnap) {
		var dp, rp [32]byte
		copy(dp[:], key32(f.devPriv[1]))
		copy(rp[:], key32(f.relayPub))
		hs1, st, err := relayNoiseInitiator(dp, rp, relayNoisePrologue(callID, rvID))
		if err != nil {
			t.Fatal(err)
		}
		plain, err := relayRingEncode(relayRingMessage{Kind: relayRingKindRing, CallID: callID[:], Rendezvous: rvID[:],
			TimeMs: roRingTimeMs, Number: roNumber, Label: roRingLabel, HS1: hs1})
		if err != nil {
			t.Fatal(err)
		}
		return roSeal(t, f.relayPub, plain), relaySigSnap{hs1Sum: sha256.Sum256(hs1), state: st}
	}

	// The hook gets the entry with its hs1Sum.
	var hooked [][32]byte
	var hookedKeys []relaySigRekeyKeys
	relaySigStartB = func(c, r [16]byte) {
		if e := roEntry(c); e != nil {
			hooked = append(hooked, e.hs1Sum)
			hookedKeys = append(hookedKeys, relaySigRekeyKeys{priv: e.relayPriv, pub: e.devPub, prologue: e.prologue})
		}
	}
	body, snap := ring(callID, rvID)
	if got := roOpen(t, f, body); !strings.HasPrefix(got, "OK ring ") {
		t.Fatalf("S10: RELAY-OPEN = %q", got)
	}
	if len(hooked) != 1 || hooked[0] != snap.hs1Sum {
		t.Fatalf("S10: RELAY-OPEN did not start B with its hs1Sum (%d calls)", len(hooked))
	}
	if k := hookedKeys[0]; string(k.priv[:]) != string(f.relayPriv) || k.pub == ([32]byte{}) ||
		string(k.prologue) != string(relayNoisePrologue(callID, rvID)) {
		t.Fatal("S10: RELAY-OPEN's entry does not carry the relay key, phone A's device key and the prologue")
	}

	// The real hook: the entry leaves the table, phone B joins and wins.
	relaySigStartB = relaySigStartBGo
	relaySigTestStartA(t, h, callID, rvID, snap)
	if got := roOpen(t, f, body); !strings.HasPrefix(got, "OK ring ") {
		t.Fatalf("S10: RELAY-OPEN = %q", got)
	}
	if roEntry(callID) != nil {
		t.Fatal("S10: the hook left the entry in relayOpenTable")
	}
	relaySigTestWaitReady(t, "S10: RELAY-OPEN's phone B", callID, 1)
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(callID) }) {
		t.Fatal("S10: phone B did not join")
	}
	first := relaySigLookup(relaySigKey{role: 'b', callID: callID})
	if first.ref != f.ref {
		t.Fatal("S10: phone B's session does not hold the opening session's ref")
	}
	roOpen(t, f, body) // the same ring again: the first session stays
	relaySigTestWaitSeen(t, "S10: a repeated RELAY-OPEN", "dup", 1)
	if relaySigLookup(relaySigKey{role: 'b', callID: callID}) != first || roEntry(callID) != nil {
		t.Fatal("S10: a repeated RELAY-OPEN replaced the live session or left its entry")
	}
	if got := relaySigAccept(callID); got != "sent" {
		t.Fatalf("S10: relaySigAccept = %q", got)
	}
	relaySigTestWaitOutcome(t, "S10: phone B", "b", callID, "won")
	relaySigTestWaitOutcome(t, "S10: phone A", "a", callID, "accepted")
	if got := roOpen(t, f, roCancel(t, f.relayPub, callID, rvID)); !strings.HasPrefix(got, "OK cancel ") {
		t.Fatalf("S10: the cancel = %q", got)
	}
	time.Sleep(200 * time.Millisecond)
	if relaySigOutcome("b", callID) != "won" || !relaySigTestBJoined(callID) {
		t.Fatalf("S10: RELAY-OPEN's cancel ended a won phone B (outcome %q)", relaySigOutcome("b", callID))
	}

	// A phone B that has not won ends at the cancel.
	var call2, rv2 [16]byte
	rand.Read(call2[:])
	rand.Read(rv2[:])
	body2, snap2 := ring(call2, rv2)
	relaySigTestStartA(t, h, call2, rv2, snap2)
	roOpen(t, f, body2)
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(call2) }) {
		t.Fatal("S10: the second phone B did not join")
	}
	roOpen(t, f, roCancel(t, f.relayPub, call2, rv2))
	relaySigTestWaitOutcome(t, "S10: RELAY-OPEN's cancel before a win", "b", call2, "cancelled")
	_ = h
}

// ---- NWP-20261223-07: a second phone B of one profile (the 'K' frame, docs/call-relay.md 6.3) -----------------------

// relaySigTestRawK is the msg1 of the next 'K' frame a raw phone B gets within d, or nil when none comes (or the next
// frame is not a 'K' frame).
func relaySigTestRawK(t *testing.T, c *relayRvClient, d time.Duration) []byte {
	t.Helper()
	for {
		ev, ok := c.Recv(d)
		if !ok {
			return nil
		}
		switch ev.Kind {
		case relayRvFrame:
			if len(ev.Payload) != 1+relayNoiseMsg1Len || ev.Payload[0] != relaySigFrameK {
				return nil
			}
			return append([]byte(nil), ev.Payload[1:]...)
		case relayRvEnded, relayRvClosed:
			return nil
		}
	}
}

// relaySigTestRawH sends a handshake frame for p's own hs1 (a fresh responder) under sum, on a raw phone B's client.
func relaySigTestRawH(t *testing.T, c *relayRvClient, p *relaySigTestPairing, sum [32]byte) {
	t.Helper()
	msg2, err := p.responder(t).writeMessage2(nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Send(0, relaySigHFrame(sum, msg2)); err != nil {
		t.Fatal(err)
	}
}

// relaySigTestRawRekey answers a 'K' frame's msg1 for p as a raw phone B, under sum when it is not nil (else
// SHA-256(msg1)), and returns its fresh transport.
func relaySigTestRawRekey(t *testing.T, c *relayRvClient, p *relaySigTestPairing, msg1 []byte, sum *[32]byte) *relayNoiseTransport {
	t.Helper()
	tr, frame, err := relaySigRekeyB(p.bKeys(), msg1)
	if err != nil {
		t.Fatalf("a raw phone B could not answer the 'K' frame: %v", err)
	}
	if sum != nil {
		copy(frame[1:1+relaySigSumLen], sum[:])
	}
	if err := c.Send(0, frame); err != nil {
		t.Fatal(err)
	}
	return tr
}

// relaySigTestRawA joins as a raw phone A, then starts the real phone B for p (the hub drops a B frame that arrives
// with no A), and finishes its handshake frame with p's initiator. It returns the client, that B's channel and phone
// A's transport.
func relaySigTestRawA(t *testing.T, h *relayRvHub, callID, rvID [16]byte, p *relaySigTestPairing) (*relayRvClient, byte, *relayNoiseTransport) {
	t.Helper()
	a, err := relayRvDial(h.srv.URL, hex.EncodeToString(rvID[:]), "a")
	if err != nil {
		t.Fatalf("a raw phone A did not join: %v", err)
	}
	t.Cleanup(a.Close)
	relaySigTestStartB(t, callID, rvID, p)
	ch, msg2 := relaySigTestRawAH(t, a, p.snap.hs1Sum)
	_, tr, _, err := relayNoiseFinish(p.snap.state, msg2)
	if err != nil {
		t.Fatalf("a raw phone A could not finish the handshake: %v", err)
	}
	return a, ch, tr
}

// relaySigTestRawAH is the channel and msg2 of the next handshake frame a raw phone A gets; it fails unless the frame
// names want.
func relaySigTestRawAH(t *testing.T, a *relayRvClient, want [32]byte) (byte, []byte) {
	t.Helper()
	for {
		ev, ok := a.Recv(5 * time.Second)
		if !ok {
			t.Fatal("a raw phone A got no handshake frame")
		}
		if ev.Kind != relayRvFrame {
			continue
		}
		p := ev.Payload
		if len(p) <= 1+relaySigSumLen || p[0] != relaySigFrameH {
			t.Fatalf("a raw phone A got a frame that is not a handshake frame (%d bytes)", len(p))
		}
		var sum [32]byte
		copy(sum[:], p[1:1+relaySigSumLen])
		if sum != want {
			t.Fatal("a raw phone A got a handshake frame under another digest")
		}
		return ev.Channel, append([]byte(nil), p[1+relaySigSumLen:]...)
	}
}

func relaySigTestRawASend(t *testing.T, a *relayRvClient, ch byte, tr *relayNoiseTransport, verb byte) {
	t.Helper()
	ct, err := tr.Encrypt([]byte{verb})
	if err != nil {
		t.Fatal(err)
	}
	if err := a.Send(ch, ct); err != nil {
		t.Fatal(err)
	}
}

// relaySigTestSecondB runs the first phone B of pairing p as a raw peer and the second as the real worker, which
// answers the same pairing: phone A sends it 'K' and it finishes its own handshake. It returns the raw phone B.
func relaySigTestSecondB(t *testing.T, what string, h *relayRvHub, callID, rvID [16]byte, p *relaySigTestPairing) (*relayRvClient, *relayNoiseTransport) {
	t.Helper()
	relaySigTestStartA(t, h, callID, rvID, p.snap)
	r1, t1, _ := relaySigTestRaw(t, h, rvID, p, nil, false)
	relaySigTestWaitReady(t, what+": the first phone B", callID, 1)
	relaySigTestStartB(t, callID, rvID, p)
	relaySigTestWaitSeen(t, what+": phone A sent the second phone B a 'K'", "rekey", 2) // phone A's and phone B's
	relaySigTestWaitReady(t, what+": the second phone B after its 'K'", callID, 2)
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(callID) }) {
		t.Fatalf("%s: the second phone B did not join", what)
	}
	if n := relaySigTestSeen("spent"); n != 0 {
		t.Fatalf("%s: the class spent was logged %d time(s), want rekey only", what, n)
	}
	return r1, t1
}

// K1: two phone Bs of one profile answer one pairing on one call. The second gets 'K', finishes its own handshake,
// and both channels are ready; the first ACCEPT (here the first phone B's) wins and the second gets TAKEN.
func TestRelaySig_SecondPhoneBRekeys(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p := relaySigTestPairingNew(t, callID, rvID)
	r1, t1 := relaySigTestSecondB(t, "K1", h, callID, rvID, p)
	relaySigTestRawSend(t, r1, t1, relaySigVerbAccept)
	if got := relaySigTestRawRecv(t, r1, t1, 3*time.Second); got != relaySigVerbWon {
		t.Fatalf("K1: the first phone B's ACCEPT got %d, want WON (%d)", got, relaySigVerbWon)
	}
	relaySigTestWaitOutcome(t, "K1: phone A", "a", callID, "accepted")
	relaySigTestWaitOutcome(t, "K1: the rekeyed phone B, which did not accept", "b", callID, "taken")
}

// K2: the rekeyed second phone B accepts first and wins; the first phone B gets TAKEN.
func TestRelaySig_SecondPhoneBWinsAfterRekey(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p := relaySigTestPairingNew(t, callID, rvID)
	r1, t1 := relaySigTestSecondB(t, "K2", h, callID, rvID, p)
	if got := relaySigAccept(callID); got != "sent" {
		t.Fatalf("K2: relaySigAccept = %q, want sent", got)
	}
	relaySigTestWaitOutcome(t, "K2: the rekeyed phone B", "b", callID, "won")
	relaySigTestWaitOutcome(t, "K2: phone A", "a", callID, "accepted")
	if got := relaySigTestRawRecv(t, r1, t1, 3*time.Second); got != relaySigVerbTaken {
		t.Fatalf("K2: the first phone B got %d at the win, want TAKEN (%d)", got, relaySigVerbTaken)
	}
}

// K3: the second phone B sends ACCEPT under its first transport before 'K' reaches it (the hook holds 'K' back until
// that ACCEPT is on the wire). Phone A ignores that ACCEPT while it waits for the fresh handshake frame; phone B sends
// its ACCEPT again under the fresh transport after the new 'H', and wins.
func TestRelaySig_AcceptBeforeRekeyStillWins(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	entered, release := make(chan struct{}), make(chan struct{})
	var enterOnce, releaseOnce sync.Once
	relaySigBeforeRekeySend = func() {
		enterOnce.Do(func() { close(entered) })
		select {
		case <-release:
		case <-time.After(10 * time.Second):
		}
	}
	t.Cleanup(func() { releaseOnce.Do(func() { close(release) }) }) // before the setup's cleanup ends the workers
	p := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartA(t, h, callID, rvID, p.snap)
	r1, t1, _ := relaySigTestRaw(t, h, rvID, p, nil, false)
	relaySigTestWaitReady(t, "K3: the first phone B", callID, 1)
	relaySigTestStartB(t, callID, rvID, p)
	select {
	case <-entered:
	case <-time.After(5 * time.Second):
		t.Fatal("K3: phone A never reached the 'K' send")
	}
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(callID) }) {
		t.Fatal("K3: the second phone B did not join")
	}
	if got := relaySigAccept(callID); got != "sent" {
		t.Fatalf("K3: relaySigAccept before 'K' = %q, want sent", got)
	}
	releaseOnce.Do(func() { close(release) })
	relaySigTestWaitOutcome(t, "K3: the phone B that accepted before its 'K'", "b", callID, "won")
	relaySigTestWaitOutcome(t, "K3: phone A", "a", callID, "accepted")
	if got := relaySigTestRawRecv(t, r1, t1, 3*time.Second); got != relaySigVerbTaken {
		t.Fatalf("K3: the first phone B got %d at the win, want TAKEN (%d)", got, relaySigVerbTaken)
	}
	if got := relaySigAccept(callID); got != "sent" {
		t.Fatalf("K3: relaySigAccept again = %q, want sent", got)
	}
}

// K4: a channel gets one 'K'. A rekeyed channel that names the spent pairing again ends ("bad-handshake"), and
// phone A never sends it a second 'K'.
func TestRelaySig_RekeyOnce(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartA(t, h, callID, rvID, p.snap)
	relaySigTestRaw(t, h, rvID, p, nil, false)
	relaySigTestWaitReady(t, "K4: the first phone B", callID, 1)
	r2, _, _ := relaySigTestRaw(t, h, rvID, p, nil, false)
	if relaySigTestRawK(t, r2, 3*time.Second) == nil {
		t.Fatal("K4: the second phone B got no 'K'")
	}
	relaySigTestRawH(t, r2, p, p.snap.hs1Sum) // the spent pairing again, not the 'K'
	if relaySigTestRawK(t, r2, 500*time.Millisecond) != nil {
		t.Fatal("K4: phone A sent one channel a second 'K'")
	}
	relaySigTestWaitSeen(t, "K4: the spent pairing named again after 'K'", "bad-handshake", 1)
	if n := relaySigTestSeen("rekey"); n != 1 {
		t.Fatalf("K4: the class rekey was logged %d time(s), want 1", n)
	}
	if n := relaySigTestReady(callID); n != 1 {
		t.Fatalf("K4: phone A has %d ready channel(s), want 1", n)
	}
}

// K5: after 'K', the channel's 'H' must name the 'K' frame's msg1. The old hs1's digest over a msg2 that answers the
// fresh msg1, or another pairing's digest over its own good msg2, ends that channel ("bad-handshake"); the other
// pairing is not spent by it and its own phone B still finishes.
func TestRelaySig_RekeyWrongDigest(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p1 := relaySigTestPairingNew(t, callID, rvID)
	p2 := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartA(t, h, callID, rvID, p1.snap, p2.snap)
	relaySigTestRaw(t, h, rvID, p1, nil, false)
	relaySigTestWaitReady(t, "K5: the first phone B", callID, 1)

	r2, _, _ := relaySigTestRaw(t, h, rvID, p1, nil, false)
	msg1 := relaySigTestRawK(t, r2, 3*time.Second)
	if msg1 == nil {
		t.Fatal("K5: the second phone B got no 'K'")
	}
	old := p1.snap.hs1Sum
	relaySigTestRawRekey(t, r2, p1, msg1, &old)
	relaySigTestWaitSeen(t, "K5: the old hs1 named after 'K'", "bad-handshake", 1)
	if n := relaySigTestSeen("handshake"); n != 1 {
		t.Fatalf("K5: the old hs1 named after 'K' finished a handshake (%d logged, want 1)", n)
	}

	r3, _, _ := relaySigTestRaw(t, h, rvID, p1, nil, false)
	if relaySigTestRawK(t, r3, 3*time.Second) == nil {
		t.Fatal("K5: the third phone B got no 'K'")
	}
	relaySigTestRawH(t, r3, p2, p2.snap.hs1Sum)
	relaySigTestWaitSeen(t, "K5: another pairing named after 'K'", "bad-handshake", 2)
	if n := relaySigTestReady(callID); n != 1 {
		t.Fatalf("K5: phone A has %d ready channel(s) after the wrong digests, want 1", n)
	}
	relaySigTestStartB(t, callID, rvID, p2)
	relaySigTestWaitReady(t, "K5: pairing 2's own phone B", callID, 2)
}

// K6: phone B takes one 'K', before any transport frame, of exactly message 1's length. A 'K' after WON and a second
// 'K' end the session ("bad-frame"); a 'K' one byte longer (an authenticated msg1 with a one-byte payload) is
// "bad-frame" too; a 'K' that does not authenticate is "bad-handshake".
func TestRelaySig_PhoneBRefusesLateK(t *testing.T) {
	kFrame := func(t *testing.T, p *relaySigTestPairing, payload []byte) []byte {
		t.Helper()
		msg1, _, err := relayNoiseInitiatorWith(p.devPriv, p.relayPub, p.prologue, payload, relayNoiseFreshEphemeral)
		if err != nil {
			t.Fatal(err)
		}
		return append([]byte{relaySigFrameK}, msg1...)
	}
	t.Run("after WON", func(t *testing.T) {
		h, callID, rvID := relaySigTestSetup(t)
		p := relaySigTestPairingNew(t, callID, rvID)
		a, ch, tr := relaySigTestRawA(t, h, callID, rvID, p)
		relaySigTestRawASend(t, a, ch, tr, relaySigVerbWon)
		relaySigTestWaitOutcome(t, "K6: phone B", "b", callID, "won")
		if err := a.Send(ch, kFrame(t, p, nil)); err != nil {
			t.Fatal(err)
		}
		relaySigTestWaitOutcome(t, "K6: a 'K' after WON", "b", callID, "bad-frame")
		if n := relaySigTestSeen("rekey"); n != 0 {
			t.Fatalf("K6: phone B took a 'K' after WON (rekey logged %d time(s))", n)
		}
	})
	t.Run("second K", func(t *testing.T) {
		h, callID, rvID := relaySigTestSetup(t)
		p := relaySigTestPairingNew(t, callID, rvID)
		a, ch, _ := relaySigTestRawA(t, h, callID, rvID, p)
		k, st, err := relaySigRekeyA(&p.snap.keys)
		if err != nil {
			t.Fatal(err)
		}
		if err := a.Send(ch, k); err != nil {
			t.Fatal(err)
		}
		_, msg2 := relaySigTestRawAH(t, a, sha256.Sum256(k[1:]))
		if _, _, _, err := relayNoiseFinish(st, msg2); err != nil {
			t.Fatalf("K6: phone B's answer to the 'K' does not finish: %v", err)
		}
		relaySigTestWaitSeen(t, "K6: phone B took the first 'K'", "rekey", 1)
		if err := a.Send(ch, kFrame(t, p, nil)); err != nil {
			t.Fatal(err)
		}
		relaySigTestWaitOutcome(t, "K6: a second 'K'", "b", callID, "bad-frame")
	})
	t.Run("one byte long", func(t *testing.T) {
		h, callID, rvID := relaySigTestSetup(t)
		p := relaySigTestPairingNew(t, callID, rvID)
		a, ch, _ := relaySigTestRawA(t, h, callID, rvID, p)
		if err := a.Send(ch, kFrame(t, p, []byte{1})); err != nil {
			t.Fatal(err)
		}
		relaySigTestWaitOutcome(t, "K6: a 'K' one byte longer than message 1", "b", callID, "bad-frame")
		if n := relaySigTestSeen("rekey"); n != 0 {
			t.Fatalf("K6: phone B took a 'K' one byte longer than message 1 (rekey logged %d time(s))", n)
		}
	})
	t.Run("unauthenticated", func(t *testing.T) {
		h, callID, rvID := relaySigTestSetup(t)
		p := relaySigTestPairingNew(t, callID, rvID)
		other := relaySigTestPairingNew(t, callID, rvID) // another phone A's device key: msg1 does not authenticate
		a, ch, _ := relaySigTestRawA(t, h, callID, rvID, p)
		if err := a.Send(ch, kFrame(t, &relaySigTestPairing{devPriv: other.devPriv, relayPub: p.relayPub,
			prologue: p.prologue}, nil)); err != nil {
			t.Fatal(err)
		}
		relaySigTestWaitOutcome(t, "K6: a 'K' that does not authenticate", "b", callID, "bad-handshake")
	})
}

// K7: each 'K' carries its own ephemeral: not the pairing's hs1 ephemeral, and not another channel's.
func TestRelaySig_FreshNotShared(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartA(t, h, callID, rvID, p.snap)
	relaySigTestRaw(t, h, rvID, p, nil, false)
	relaySigTestWaitReady(t, "K7: the first phone B", callID, 1)
	r2, _, _ := relaySigTestRaw(t, h, rvID, p, nil, false)
	k2 := relaySigTestRawK(t, r2, 3*time.Second)
	r3, _, _ := relaySigTestRaw(t, h, rvID, p, nil, false)
	k3 := relaySigTestRawK(t, r3, 3*time.Second)
	if k2 == nil || k3 == nil {
		t.Fatal("K7: a second or third phone B got no 'K'")
	}
	e1, e2, e3 := string(p.hs1[:relayNoiseDHLen]), string(k2[:relayNoiseDHLen]), string(k3[:relayNoiseDHLen])
	if e2 == e1 || e3 == e1 {
		t.Fatal("K7: a 'K' reuses the pairing's hs1 ephemeral")
	}
	if e2 == e3 {
		t.Fatal("K7: two channels' 'K' frames share one ephemeral")
	}
	relaySigTestRawRekey(t, r2, p, k2, nil)
	relaySigTestRawRekey(t, r3, p, k3, nil)
	relaySigTestWaitReady(t, "K7: both rekeyed channels finish their own handshake", callID, 3)
}

// K8: with NOWHERE_CALL_RELAY off neither role dials or sends 'K', and both roles zero the keys a fresh handshake
// needs when they return.
func TestRelaySig_FlagOffNoRekey(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p := relaySigTestPairingNew(t, callID, rvID)
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	snaps := []relaySigSnap{p.snap}
	relaySigRunA(callID, rvID, snaps)
	keys := p.bKeys()
	relaySigRunB(callID, rvID, p.responder(t), p.snap.hs1Sum, keys)
	if n := relaySigTestSeen("rekey"); n != 0 {
		t.Fatalf("K8: the flag off, rekey was logged %d time(s)", n)
	}
	if n := h.requests.Load(); n != 0 {
		t.Fatalf("K8: the flag off, the hub saw %d request(s)", n)
	}
	var zero [32]byte
	if snaps[0].keys.priv != zero || snaps[0].keys.pub != zero || strings.Trim(string(snaps[0].keys.prologue), "\x00") != "" {
		t.Fatal("K8: phone A did not zero the pairing's fresh-handshake keys when it returned")
	}
	if keys.priv != zero || keys.pub != zero || strings.Trim(string(keys.prologue), "\x00") != "" {
		t.Fatal("K8: phone B did not zero its fresh-handshake keys when it returned")
	}
}

// NWP-20261227-16 -- the hang-up leg between the phones (docs/call-relay.md 5.4): relaySigEnd sends HANGUP (5) to the
// other phone, phone B only after WON and phone A to its winner only; the phone that gets it records "ended" (class
// "hangup"). A real phone B runs under its own session key (callB): its Noise keys still come from the pairing of
// callID, so it talks to the real phone A, but relaySigEnd on one call id ends only one of the two phones, as on two
// real phones. H1..H5 below; test-relay-rv.sh runs them and mutants U1..U5 pin them.

// relaySigTestRawARecv is the next verb a raw phone A gets on channel ch within d: 0 with none, 0xff when that channel
// leaves or the socket closes.
func relaySigTestRawARecv(t *testing.T, a *relayRvClient, ch byte, tr *relayNoiseTransport, d time.Duration) byte {
	t.Helper()
	for {
		ev, ok := a.Recv(d)
		if !ok {
			return 0
		}
		switch ev.Kind {
		case relayRvFrame:
			if ev.Channel != ch {
				continue
			}
			pt, err := tr.Decrypt(ev.Payload)
			if err != nil || len(pt) != 1 {
				t.Fatalf("a raw phone A got a frame that does not open to one byte (%v)", err)
			}
			return pt[0]
		case relayRvLeft:
			if ev.Channel == ch {
				return 0xff
			}
		case relayRvClosed:
			return 0xff
		}
	}
}

// relaySigTestWinB starts the real phone B for p under the session key callB, waits for its handshake, accepts and
// waits for WON on both phones (phone A is the real one, for callID).
func relaySigTestWinB(t *testing.T, what string, callID, callB, rvID [16]byte, p *relaySigTestPairing) {
	t.Helper()
	relaySigTestStartB(t, callB, rvID, p)
	relaySigTestWaitReady(t, what, callID, 1)
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(callB) }) {
		t.Fatalf("%s: phone B did not send its handshake frame", what)
	}
	if got := relaySigAccept(callB); got != "sent" {
		t.Fatalf("%s: relaySigAccept = %q, want sent", what, got)
	}
	relaySigTestWaitOutcome(t, what+": phone A", "a", callID, "accepted")
	relaySigTestWaitOutcome(t, what+": phone B", "b", callB, "won")
}

// relaySigTestRawWinner starts the real phone A for callID with p1 and p2, joins a raw winner for p1 and a raw loser
// for p2, and lets the winner win: the loser has had its TAKEN.
func relaySigTestRawWinner(t *testing.T, what string, h *relayRvHub, callID, rvID [16]byte) (w *relayRvClient, tw *relayNoiseTransport, l *relayRvClient, tl *relayNoiseTransport) {
	t.Helper()
	p1 := relaySigTestPairingNew(t, callID, rvID)
	p2 := relaySigTestPairingNew(t, callID, rvID)
	relaySigTestStartA(t, h, callID, rvID, p1.snap, p2.snap)
	w, tw, _ = relaySigTestRaw(t, h, rvID, p1, nil, false)
	l, tl, _ = relaySigTestRaw(t, h, rvID, p2, nil, false)
	relaySigTestWaitReady(t, what, callID, 2)
	relaySigTestRawSend(t, w, tw, relaySigVerbAccept)
	if got := relaySigTestRawRecv(t, w, tw, 3*time.Second); got != relaySigVerbWon {
		t.Fatalf("%s: the winner got %d, want WON", what, got)
	}
	if got := relaySigTestRawRecv(t, l, tl, 3*time.Second); got != relaySigVerbTaken {
		t.Fatalf("%s: the loser got %d, want TAKEN", what, got)
	}
	relaySigTestWaitOutcome(t, what+": phone A", "a", callID, "accepted")
	return w, tw, l, tl
}

// H1: phone B hangs up after WON. relaySigEnd on phone B sends phone A HANGUP: a raw phone A reads it before the
// channel leaves, the real phone A records "ended" (class "hangup", not "left") and ends, and phone B records "ended".
func TestRelaySigHangupFromB(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	p := relaySigTestPairingNew(t, callID, rvID)
	a, ch, ta := relaySigTestRawA(t, h, callID, rvID, p)
	relaySigTestRawASend(t, a, ch, ta, relaySigVerbWon)
	relaySigTestWaitOutcome(t, "H1: phone B after a raw WON", "b", callID, "won")
	relaySigEnd(callID)
	if got := relaySigTestRawARecv(t, a, ch, ta, 3*time.Second); got != 5 {
		t.Fatalf("H1: the raw phone A got %d at phone B's relaySigEnd, want HANGUP (5) before the channel leaves", got)
	}
	relaySigTestWaitOutcome(t, "H1: phone B after its relaySigEnd", "b", callID, "ended")

	var call2, callB, rv2 [16]byte
	rand.Read(call2[:])
	rand.Read(callB[:])
	rand.Read(rv2[:])
	if !relaySigTestPoll(func() bool { h.mu.Lock(); defer h.mu.Unlock(); return len(h.bs) == 0 }) {
		t.Fatal("H1: the hub still holds the first call's phone B")
	}
	a.Close()
	if !relaySigTestPoll(func() bool { h.mu.Lock(); defer h.mu.Unlock(); return h.a == nil }) {
		t.Fatal("H1: the hub still holds the raw phone A")
	}
	q := relaySigTestPairingNew(t, call2, rv2)
	relaySigTestStartA(t, h, call2, rv2, q.snap)
	relaySigTestWinB(t, "H1: real phones", call2, callB, rv2, q)
	relaySigEnd(callB) // phone B only: phone A's session has another id
	relaySigTestWaitOutcome(t, "H1: phone B after its relaySigEnd", "b", callB, "ended")
	relaySigTestWaitSeen(t, "H1: phone A got phone B's HANGUP", "hangup", 1)
	relaySigTestWaitOutcome(t, "H1: phone A after phone B's HANGUP", "a", call2, "ended")
	if !relaySigTestPoll(func() bool { return relaySigTestGone('a', call2) }) {
		t.Fatal("H1: phone A's session outlived the winner's HANGUP")
	}
}

// H2: phone A hangs up. relaySigEnd on phone A sends HANGUP to its winner only: the raw winner reads it, the raw loser
// reads nothing but the end of the rendezvous; phone A records "ended". A real winner records "ended" (class
// "hangup").
func TestRelaySigHangupFromA(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	w, tw, l, tl := relaySigTestRawWinner(t, "H2", h, callID, rvID)
	relaySigEnd(callID)
	if got := relaySigTestRawRecv(t, w, tw, 3*time.Second); got != 5 {
		t.Fatalf("H2: the winner got %d at phone A's relaySigEnd, want HANGUP (5) before the rendezvous ends", got)
	}
	if got := relaySigTestRawRecv(t, l, tl, 3*time.Second); got != 0xff {
		t.Fatalf("H2: the loser got %d at phone A's relaySigEnd, want only the end of the rendezvous (no HANGUP)", got)
	}
	relaySigTestWaitOutcome(t, "H2: phone A after its relaySigEnd", "a", callID, "ended")
	if !relaySigTestPoll(func() bool { return relaySigTestGone('a', callID) }) {
		t.Fatal("H2: phone A's session outlived its relaySigEnd")
	}

	var call2, callB, rv2 [16]byte
	rand.Read(call2[:])
	rand.Read(callB[:])
	rand.Read(rv2[:])
	if !relaySigTestPoll(func() bool { h.mu.Lock(); defer h.mu.Unlock(); return h.a == nil }) {
		t.Fatal("H2: the hub still holds the first call's phone A")
	}
	q := relaySigTestPairingNew(t, call2, rv2)
	relaySigTestStartA(t, h, call2, rv2, q.snap)
	relaySigTestWinB(t, "H2: real phones", call2, callB, rv2, q)
	relaySigEnd(call2) // phone A only
	relaySigTestWaitOutcome(t, "H2: phone A after its relaySigEnd", "a", call2, "ended")
	relaySigTestWaitSeen(t, "H2: the winner got phone A's HANGUP", "hangup", 1)
	relaySigTestWaitOutcome(t, "H2: the winner after phone A's HANGUP", "b", callB, "ended")
}

// H3: a HANGUP from a channel that did not win is that channel's "bad-frame": phone A keeps the call, and the winner's
// HANGUP still ends it. A HANGUP that reaches phone B before WON is "bad-frame".
func TestRelaySigHangupRefused(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	w, tw, l, tl := relaySigTestRawWinner(t, "H3", h, callID, rvID)
	relaySigTestRawSend(t, l, tl, 5)
	relaySigTestWaitSeen(t, "H3: a HANGUP from a non-winner", "bad-frame", 1)
	time.Sleep(100 * time.Millisecond)
	if relaySigTestGone('a', callID) || relaySigOutcome("a", callID) != "accepted" {
		t.Fatalf("H3: a HANGUP from a non-winner ended phone A's call (outcome %q), want it dropped as bad-frame", relaySigOutcome("a", callID))
	}
	relaySigTestRawSend(t, w, tw, 5)
	relaySigTestWaitOutcome(t, "H3: phone A after the winner's HANGUP", "a", callID, "ended")
	if n := relaySigTestSeen("hangup"); n != 1 {
		t.Fatalf("H3: the class hangup was logged %d time(s), want 1 (the winner's)", n)
	}

	var call2, rv2 [16]byte
	rand.Read(call2[:])
	rand.Read(rv2[:])
	if !relaySigTestPoll(func() bool { h.mu.Lock(); defer h.mu.Unlock(); return h.a == nil }) {
		t.Fatal("H3: the hub still holds the first call's phone A")
	}
	w.Close()
	l.Close()
	if !relaySigTestPoll(func() bool { h.mu.Lock(); defer h.mu.Unlock(); return len(h.bs) == 0 }) {
		t.Fatal("H3: the hub still holds the first call's phone Bs")
	}
	q := relaySigTestPairingNew(t, call2, rv2)
	a, ch, ta := relaySigTestRawA(t, h, call2, rv2, q)
	if !relaySigTestPoll(func() bool { return relaySigTestBJoined(call2) }) {
		t.Fatal("H3: phone B did not send its handshake frame")
	}
	relaySigTestRawASend(t, a, ch, ta, 5)
	relaySigTestWaitOutcome(t, "H3: phone B after a HANGUP before WON", "b", call2, "bad-frame", "ended")
	if got := relaySigOutcome("b", call2); got != "bad-frame" {
		t.Fatalf("H3: a HANGUP before WON gave phone B %q, want bad-frame", got)
	}
}

// H4: the winner's channel leaves: phone A records "ended" (class "left") and ends.
func TestRelaySigWinnerLeft(t *testing.T) {
	h, callID, rvID := relaySigTestSetup(t)
	w, _, _, _ := relaySigTestRawWinner(t, "H4", h, callID, rvID)
	w.Close()
	relaySigTestWaitSeen(t, "H4: the winner left", "left", 1)
	relaySigTestWaitOutcome(t, "H4: the winner left", "a", callID, "ended")
	if !relaySigTestPoll(func() bool { return relaySigTestGone('a', callID) }) {
		t.Fatal("H4: phone A's session outlived its winner")
	}
}

// H5: relaySigEnd with no session for the call id is a no-op: no outcome, no log line.
func TestRelaySigEndNoSession(t *testing.T) {
	_, callID, _ := relaySigTestSetup(t)
	relaySigEnd(callID)
	if a, b := relaySigOutcome("a", callID), relaySigOutcome("b", callID); a != "" || b != "" {
		t.Fatalf("H5: relaySigEnd with no session left outcomes %q and %q, want none", a, b)
	}
	relaySigMu.Lock()
	n := len(relaySigSeen)
	relaySigMu.Unlock()
	if n != 0 {
		t.Fatalf("H5: relaySigEnd with no session logged %d class(es), want none", n)
	}
}
