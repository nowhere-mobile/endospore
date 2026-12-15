package main

import (
	"bufio"
	"bytes"
	"encoding/base64"
	"encoding/hex"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// NWP-20261218-09: call relay R4, the RELAY-RING and RELAY-RING-CANCEL verbs (relay_ring_verb.go). Run by
// test-relay-ring-verb.sh, plain and --mutate. Every test drives the verbs through handleLogin over a net.Pipe with a
// stubbed peer uid, with its own bindings.conf, relay-pairs and state dir, and an httptest TLS server that records the
// bodies pushed to it. Fixtures shared with relay_ring_test.go: relayRingFixture, relayRingBind, relayRingWritePairs,
// relayRingCaptureStderr and the test ICCID, label and refs.

const (
	rrvChooserApp = 10123          // the pinned chooser appId
	rrvNumber     = "+15550100777" // the caller's number in every ring
)

// rrvOwner is one owner's pairing and the profile's relay private key, which only phone B holds.
type rrvOwner struct {
	pair      relayPair
	relayPriv []byte
}

// rrvServer records every body pushed to it, by URL path, and answers each path's status (201 unless set).
type rrvServer struct {
	srv    *httptest.Server
	mu     sync.Mutex
	bodies map[string][][]byte
	status map[string]int
}

func (s *rrvServer) got(path string) [][]byte {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([][]byte(nil), s.bodies[path]...)
}

func (s *rrvServer) total() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	n := 0
	for _, b := range s.bodies {
		n += len(b)
	}
	return n
}

type rrvFix struct {
	dest string
	srv  *rrvServer
	peer int
}

// rrvSetup turns the flag on, pins the chooser appId, makes the peer the user-0 chooser, points bindings.conf,
// relay-pairs and the push client at temp files and a TLS recorder, and empties the call table when the test ends.
func rrvSetup(t *testing.T) *rrvFix {
	t.Helper()
	relayRingFixture(t)
	t.Setenv("NOWHERE_CALL_RELAY", "1")
	f := &rrvFix{dest: t.TempDir(), peer: rrvChooserApp}
	f.srv = &rrvServer{bodies: map[string][][]byte{}, status: map[string]int{}}
	f.srv.srv = httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		f.srv.mu.Lock()
		f.srv.bodies[r.URL.Path] = append(f.srv.bodies[r.URL.Path], b)
		code := f.srv.status[r.URL.Path]
		f.srv.mu.Unlock()
		if code == 0 {
			code = http.StatusCreated
		}
		w.WriteHeader(code)
	}))
	relayRingClient = f.srv.srv.Client()
	oldPin, oldPeer, oldDeadline, oldUsers, oldTTL := pinnedChooserApp, sessionPeerUID, loginConnDeadline, androidUsersDir, relayCallTTL
	pinnedChooserApp = rrvChooserApp
	sessionPeerUID = func(net.Conn) int { return f.peer }
	loginConnDeadline = 3 * time.Second // a daemon without the verb falls through to the legacy login: fail in seconds
	androidUsersDir = filepath.Join(t.TempDir(), "no-users-dir")
	oldSigA := relaySigStartA
	relaySigStartA = func([relayRingIDLen]byte, [relayRingIDLen]byte, []relaySigSnap) {} // R5b's session does not run here
	t.Cleanup(func() {
		relayCallForget()
		f.srv.srv.Close()
		pinnedChooserApp, sessionPeerUID, loginConnDeadline, androidUsersDir, relayCallTTL = oldPin, oldPeer, oldDeadline, oldUsers, oldTTL
		relaySigStartA = oldSigA
	})
	return f
}

// rrvOwnerFor makes a pairing for ref with an endpoint on the recorder at path, keeping the relay private key.
func rrvOwnerFor(t *testing.T, f *rrvFix, ref, path string) rrvOwner {
	t.Helper()
	pub, priv, err := newTelephonyKeypair()
	if err != nil {
		t.Fatal(err)
	}
	dpub, dpriv, err := newRelayDeviceKey()
	if err != nil {
		t.Fatal(err)
	}
	ep := ""
	if path != "" {
		ep = f.srv.srv.URL + path
	}
	return rrvOwner{pair: relayPair{Tag: simTag(relayRingTestICCID), Ref: ref, RelayPub: pub, Endpoint: ep, DevPub: dpub,
		DevPriv: dpriv}, relayPriv: priv}
}

// rrvTwoOwners binds the test SIM to A and B and pairs both, with endpoints /push/rrvA and /push/rrvB.
func rrvTwoOwners(t *testing.T, f *rrvFix) (a, b rrvOwner) {
	t.Helper()
	relayRingBind(t, "open", false, relayRingTestRefA, relayRingTestRefB)
	a = rrvOwnerFor(t, f, relayRingTestRefA, "/push/rrvA")
	b = rrvOwnerFor(t, f, relayRingTestRefB, "/push/rrvB")
	relayRingWritePairs(t, a.pair, b.pair)
	return a, b
}

// rrvDriveRaw sends req through handleLogin and returns the reply; ok=false after 10 s with no reply. It never calls
// t, so a test may run it on its own goroutine.
func rrvDriveRaw(f *rrvFix, req string) (string, bool) {
	cli, srv := net.Pipe()
	go cli.Write([]byte(req))
	reply := make(chan string, 1)
	go func() {
		b, _ := io.ReadAll(cli)
		reply <- string(b)
	}()
	done := make(chan struct{})
	go func() { handleLogin(srv, f.dest); close(done) }()
	select {
	case got := <-reply:
		cli.Close()
		<-done
		return got, true
	case <-time.After(10 * time.Second):
		cli.Close()
		return "", false
	}
}

// rrvDrive is rrvDriveRaw, failing the test when no reply comes.
func rrvDrive(t *testing.T, f *rrvFix, req string) string {
	t.Helper()
	got, ok := rrvDriveRaw(f, req)
	if !ok {
		t.Fatalf("no reply to %q in 10 s", strings.SplitN(req, "\n", 2)[0])
	}
	return got
}

func rrvRingReq(iccid, number, front, other, emerg string) string {
	return "RELAY-RING\n" + iccid + "\n" + number + "\n" + front + "\n" + other + "\n" + emerg + "\n"
}

// rrvRing is a good ring from the gate with no other call and no emergency.
func rrvRing(t *testing.T, f *rrvFix) string {
	t.Helper()
	return rrvDrive(t, f, rrvRingReq(relayRingTestICCID, rrvNumber, "0", "0", "0"))
}

// rrvIDs parses "OK ring <callid> <rvid> <sent>/<targets>\n".
func rrvIDs(t *testing.T, reply string) (callID, rvID [16]byte, counts string) {
	t.Helper()
	fs := strings.Fields(reply)
	if len(fs) != 5 || fs[0] != "OK" || fs[1] != "ring" || !strings.HasSuffix(reply, "\n") {
		t.Fatalf("ring reply %q is not \"OK ring <callid> <rvid> <sent>/<targets>\\n\"", reply)
	}
	for i, dst := range []*[16]byte{&callID, &rvID} {
		b, err := hex.DecodeString(fs[2+i])
		if err != nil || len(b) != 16 {
			t.Fatalf("ring reply %q: id %d is not 32 hex characters", reply, i)
		}
		copy(dst[:], b)
	}
	return callID, rvID, fs[4]
}

// rrvOpen opens and decodes one pushed body with an owner's relay private key.
func rrvOpen(t *testing.T, o rrvOwner, body []byte) relayRingMessage {
	t.Helper()
	plain, err := relayRingOpen(o.relayPriv, body)
	if err != nil {
		t.Fatalf("the body pushed to %s does not open with its own profile key: %v", o.pair.Ref[:4], err)
	}
	m, err := relayRingDecode(plain)
	if err != nil {
		t.Fatalf("the body pushed to %s does not decode: %v", o.pair.Ref[:4], err)
	}
	return m
}

func rrvKey(t *testing.T, s string) [32]byte {
	t.Helper()
	var k [32]byte
	b := key32(s)
	if b == nil {
		t.Fatal("a fixture key does not decode")
	}
	copy(k[:], b)
	return k
}

func rrvPriv(o rrvOwner) [32]byte {
	var k [32]byte
	copy(k[:], o.relayPriv)
	return k
}

// FlagOff: with NOWHERE_CALL_RELAY off both verbs answer ERR-OFF first -- before the caller check and before the
// argument check -- and push nothing.
func TestRelayRingVerbFlagOff(t *testing.T) {
	f := rrvSetup(t)
	rrvTwoOwners(t, f)
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	for _, peer := range []int{rrvChooserApp, 0, 10*100000 + rrvChooserApp} {
		f.peer = peer
		for name, req := range map[string]string{
			"ring":             rrvRingReq(relayRingTestICCID, rrvNumber, "0", "0", "0"),
			"malformed ring":   rrvRingReq(relayRingTestICCID, rrvNumber, "x", "2", "0"),
			"cancel":           "RELAY-RING-CANCEL\n" + strings.Repeat("ab", 16) + "\n",
			"malformed cancel": "RELAY-RING-CANCEL\nnot-hex\n",
		} {
			if got := rrvDrive(t, f, req); got != "ERR-OFF\n" {
				t.Errorf("FlagOff: %s from peer %d with the flag off = %q, want ERR-OFF", name, peer, got)
			}
		}
	}
	if n := f.srv.total(); n != 0 {
		t.Errorf("FlagOff: %d bodies pushed with the flag off, want 0", n)
	}
}

// Caller: root, the user-10 chooser (same appId) and an unidentified peer are DENIED with nothing pushed; the pinned
// user-0 chooser is admitted.
func TestRelayRingVerbCaller(t *testing.T) {
	f := rrvSetup(t)
	rrvTwoOwners(t, f)
	for _, peer := range []int{0, 1000, 2000, 10*100000 + rrvChooserApp, -1, 10999} {
		f.peer = peer
		if got := rrvRing(t, f); got != "DENIED\n" {
			t.Errorf("Caller: RELAY-RING from peer uid %d = %q, want DENIED", peer, got)
		}
		if got := rrvDrive(t, f, "RELAY-RING-CANCEL\n"+strings.Repeat("ab", 16)+"\n"); got != "DENIED\n" {
			t.Errorf("Caller: RELAY-RING-CANCEL from peer uid %d = %q, want DENIED", peer, got)
		}
	}
	if n := f.srv.total(); n != 0 {
		t.Errorf("Caller: %d bodies pushed for refused callers, want 0", n)
	}
	f.peer = rrvChooserApp
	if got := rrvRing(t, f); !strings.HasPrefix(got, "OK ring ") {
		t.Errorf("Caller: the pinned user-0 chooser was not admitted: %q", got)
	}
}

// Malformed: every bad argument line answers ERR and pushes nothing.
func TestRelayRingVerbMalformed(t *testing.T) {
	f := rrvSetup(t)
	rrvTwoOwners(t, f)
	for name, req := range map[string]string{
		"front user with a sign":  rrvRingReq(relayRingTestICCID, rrvNumber, "+0", "0", "0"),
		"front user negative":     rrvRingReq(relayRingTestICCID, rrvNumber, "-1", "0", "0"),
		"front user empty":        rrvRingReq(relayRingTestICCID, rrvNumber, "", "0", "0"),
		"front user with a space": rrvRingReq(relayRingTestICCID, rrvNumber, " 0", "0", "0"),
		"other-call 2":            rrvRingReq(relayRingTestICCID, rrvNumber, "0", "2", "0"),
		"emergency yes":           rrvRingReq(relayRingTestICCID, rrvNumber, "0", "0", "yes"),
		"empty iccid":             rrvRingReq("", rrvNumber, "0", "0", "0"),
		"65-byte number":          rrvRingReq(relayRingTestICCID, strings.Repeat("5", 65), "0", "0", "0"),
		"cancel not hex":          "RELAY-RING-CANCEL\nnot-hex\n",
		"cancel 15 bytes":         "RELAY-RING-CANCEL\n" + strings.Repeat("ab", 15) + "\n",
		"cancel upper-case":       "RELAY-RING-CANCEL\n" + strings.Repeat("AB", 16) + "\n",
	} {
		if got := rrvDrive(t, f, req); got != "ERR\n" {
			t.Errorf("Malformed: %s = %q, want ERR", name, got)
		}
	}
	// An argument cut before its LF.
	cli, srv := net.Pipe()
	reply := make(chan string, 1)
	go func() {
		b, _ := io.ReadAll(cli)
		reply <- string(b)
	}()
	handleRelayRing(srv, bufio.NewReader(strings.NewReader(relayRingTestICCID+"\n"+rrvNumber+"\n0\n0\n0")), f.dest)
	srv.Close()
	if got := <-reply; got != "ERR\n" {
		t.Errorf("Malformed: a last argument with no LF = %q, want ERR", got)
	}
	cli.Close()
	if n := f.srv.total(); n != 0 {
		t.Errorf("Malformed: %d bodies pushed, want 0", n)
	}
	if got := rrvDrive(t, f, rrvRingReq(relayRingTestICCID, "", "0", "0", "0")); !strings.HasPrefix(got, "OK ring ") {
		t.Errorf("Malformed: an empty number (a withheld caller) was refused: %q", got)
	}
}

// Refusals: each class of relayRingTargets reaches the reply as "OK <class>", with nothing pushed.
func TestRelayRingVerbRefusals(t *testing.T) {
	const ownName, ownPass = "rrv-own-profile", "rrv own pass not real"
	ownRef := profileRefV2(ownName, ownPass)
	for _, c := range []struct {
		class string
		set   func(t *testing.T, f *rrvFix) string // returns the request
	}{
		{"unbound", func(t *testing.T, f *rrvFix) string {
			return rrvRingReq("89440000000000000999", rrvNumber, "0", "0", "0")
		}},
		{"gate-off", func(t *testing.T, f *rrvFix) string {
			relayRingBind(t, "open", true, relayRingTestRefA)
			relayRingWritePairs(t, rrvOwnerFor(t, f, relayRingTestRefA, "/push/rrvA").pair)
			return rrvRingReq(relayRingTestICCID, rrvNumber, "0", "0", "0")
		}},
		{"emergency", func(t *testing.T, f *rrvFix) string {
			rrvTwoOwners(t, f)
			return rrvRingReq(relayRingTestICCID, rrvNumber, "0", "0", "1")
		}},
		{"other-call", func(t *testing.T, f *rrvFix) string {
			rrvTwoOwners(t, f)
			return rrvRingReq(relayRingTestICCID, rrvNumber, "0", "1", "0")
		}},
		{"foreign-session", func(t *testing.T, f *rrvFix) string {
			rrvTwoOwners(t, f)
			if err := markRoamSession(f.dest, ownName, ownPass, "10", ""); err != nil { // not an owner of the SIM
				t.Fatal(err)
			}
			return rrvRingReq(relayRingTestICCID, rrvNumber, "10", "0", "0")
		}},
		{"foreign-session", func(t *testing.T, f *rrvFix) string { // an owner's session, but not the user in front
			relayRingBind(t, "open", false, ownRef)
			relayRingWritePairs(t, rrvOwnerFor(t, f, ownRef, "/push/rrvOwn").pair)
			if err := markRoamSession(f.dest, ownName, ownPass, "11", ""); err != nil {
				t.Fatal(err)
			}
			return rrvRingReq(relayRingTestICCID, rrvNumber, "10", "0", "0")
		}},
		{"own-session", func(t *testing.T, f *rrvFix) string {
			relayRingBind(t, "open", false, ownRef)
			relayRingWritePairs(t, rrvOwnerFor(t, f, ownRef, "/push/rrvOwn").pair)
			if err := markRoamSession(f.dest, ownName, ownPass, "10", ""); err != nil {
				t.Fatal(err)
			}
			return rrvRingReq(relayRingTestICCID, rrvNumber, "10", "0", "0")
		}},
		{"no-pair", func(t *testing.T, f *rrvFix) string {
			relayRingBind(t, "open", false, relayRingTestRefA)
			return rrvRingReq(relayRingTestICCID, rrvNumber, "0", "0", "0")
		}},
		{"no-endpoint", func(t *testing.T, f *rrvFix) string {
			relayRingBind(t, "open", false, relayRingTestRefA)
			relayRingWritePairs(t, rrvOwnerFor(t, f, relayRingTestRefA, "").pair)
			return rrvRingReq(relayRingTestICCID, rrvNumber, "0", "0", "0")
		}},
	} {
		f := rrvSetup(t)
		req := c.set(t, f)
		if got := rrvDrive(t, f, req); got != "OK "+c.class+"\n" {
			t.Errorf("Refusals: %s: reply %q, want %q", c.class, got, "OK "+c.class+"\n")
		}
		if n := f.srv.total(); n != 0 {
			t.Errorf("Refusals: %s: %d bodies pushed, want 0", c.class, n)
		}
	}
}

// TwoOwners and PairingHandshake: one ring to two owners pushes one 572-byte body to each; each opens only with its own
// profile key, carries the number, the label and the reply's ids, and a DIFFERENT hs1 that the responder accepts with
// that pairing's device key and the prologue of the reply's ids, and refuses with the other pairing's device key.
func TestRelayRingVerbTwoOwners(t *testing.T) {
	f := rrvSetup(t)
	a, b := rrvTwoOwners(t, f)
	reply := rrvRing(t, f)
	callID, rvID, counts := rrvIDs(t, reply)
	if counts != "2/2" {
		t.Errorf("TwoOwners: counts %q, want 2/2", counts)
	}
	owners := map[string]rrvOwner{"/push/rrvA": a, "/push/rrvB": b}
	hs1 := map[string][]byte{}
	for path, o := range owners {
		bodies := f.srv.got(path)
		if len(bodies) != 1 {
			t.Fatalf("TwoOwners: %d bodies pushed to %s, want 1", len(bodies), path)
		}
		if relayRingSealedSize != 572 {
			t.Errorf("TwoOwners: relayRingSealedSize is %d, want 572", relayRingSealedSize)
		}
		if len(bodies[0]) != 572 {
			t.Errorf("TwoOwners: the body to %s is %d bytes, want 572", path, len(bodies[0]))
		}
		for p2, o2 := range owners {
			if p2 != path {
				if _, err := relayRingOpen(o2.relayPriv, bodies[0]); err == nil {
					t.Errorf("TwoOwners: the body pushed to %s opens with the other profile's key", path)
				}
			}
		}
		m := rrvOpen(t, o, bodies[0])
		if m.Kind != relayRingKindRing || m.Number != rrvNumber || m.Label != relayRingTestLabel {
			t.Errorf("TwoOwners: the ring to %s is kind %d number-ok %v label-ok %v", path, m.Kind, m.Number == rrvNumber,
				m.Label == relayRingTestLabel)
		}
		if !bytes.Equal(m.CallID, callID[:]) || !bytes.Equal(m.Rendezvous, rvID[:]) {
			t.Errorf("TwoOwners: the ids in the ring to %s are not the reply's ids", path)
		}
		hs1[path] = m.HS1
		prologue := relayNoisePrologue(callID, rvID)
		if _, _, _, err := relayNoiseResponder(rrvPriv(o), rrvKey(t, o.pair.DevPub), prologue, m.HS1, nil); err != nil {
			t.Errorf("PairingHandshake: the hs1 to %s is refused with its own pairing's device key: %v", path, err)
		}
		for p2, o2 := range owners {
			if p2 != path {
				if _, _, _, err := relayNoiseResponder(rrvPriv(o), rrvKey(t, o2.pair.DevPub), prologue, m.HS1, nil); err == nil {
					t.Errorf("PairingHandshake: the hs1 to %s is accepted with the other pairing's device key", path)
				}
			}
		}
	}
	if bytes.Equal(hs1["/push/rrvA"], hs1["/push/rrvB"]) {
		t.Error("TwoOwners: both targets got the same hs1: one handshake was shared across pairings")
	}
}

// RendezvousBinding: the hs1 of a ring completes only under the prologue of the reply's call id AND rendezvous id.
func TestRelayRingVerbRendezvousBinding(t *testing.T) {
	f := rrvSetup(t)
	relayRingBind(t, "open", false, relayRingTestRefA)
	a := rrvOwnerFor(t, f, relayRingTestRefA, "/push/rrvA")
	relayRingWritePairs(t, a.pair)
	callID, rvID, _ := rrvIDs(t, rrvRing(t, f))
	bodies := f.srv.got("/push/rrvA")
	if len(bodies) != 1 {
		t.Fatalf("RendezvousBinding: %d bodies, want 1", len(bodies))
	}
	m := rrvOpen(t, a, bodies[0])
	if _, _, _, err := relayNoiseResponder(rrvPriv(a), rrvKey(t, a.pair.DevPub), relayNoisePrologue(callID, rvID), m.HS1, nil); err != nil {
		t.Errorf("RendezvousBinding: the hs1 does not complete under the prologue of the reply's ids: %v", err)
	}
	other := rvID
	other[0] ^= 1
	if _, _, _, err := relayNoiseResponder(rrvPriv(a), rrvKey(t, a.pair.DevPub), relayNoisePrologue(callID, other), m.HS1, nil); err == nil {
		t.Error("RendezvousBinding: the hs1 completes under another rendezvous id")
	}
}

// Cancel: after a ring, RELAY-RING-CANCEL pushes to the same targets a cancel of the same size with the same ids and
// empty fields; the second cancel of the same call answers ERR-NOCALL and pushes nothing.
func TestRelayRingVerbCancel(t *testing.T) {
	f := rrvSetup(t)
	a, b := rrvTwoOwners(t, f)
	callID, rvID, _ := rrvIDs(t, rrvRing(t, f))
	got := rrvDrive(t, f, "RELAY-RING-CANCEL\n"+hex.EncodeToString(callID[:])+"\n")
	if got != "OK cancel 2/2\n" {
		t.Fatalf("Cancel: reply %q, want OK cancel 2/2", got)
	}
	for path, o := range map[string]rrvOwner{"/push/rrvA": a, "/push/rrvB": b} {
		bodies := f.srv.got(path)
		if len(bodies) != 2 {
			t.Fatalf("Cancel: %d bodies to %s, want the ring and the cancel", len(bodies), path)
		}
		if len(bodies[1]) != len(bodies[0]) {
			t.Errorf("Cancel: the cancel to %s is %d bytes, the ring %d", path, len(bodies[1]), len(bodies[0]))
		}
		m := rrvOpen(t, o, bodies[1])
		if m.Kind != relayRingKindCancel {
			t.Errorf("Cancel: the cancel to %s is kind %d, want %d (cancel)", path, m.Kind, relayRingKindCancel)
		}
		if !bytes.Equal(m.CallID, callID[:]) || !bytes.Equal(m.Rendezvous, rvID[:]) {
			t.Errorf("Cancel: the cancel to %s does not carry the ring's ids", path)
		}
		if m.Number != "" || m.Label != "" || len(m.HS1) != 0 {
			t.Errorf("Cancel: the cancel to %s carries a field", path)
		}
	}
	relayCallMu.Lock()
	left := len(relayCallTable)
	relayCallMu.Unlock()
	if left != 0 {
		t.Errorf("Cancel: %d initiator states left after the cancel, want 0", left)
	}
}

func TestRelayRingVerbCancelTwice(t *testing.T) {
	f := rrvSetup(t)
	rrvTwoOwners(t, f)
	callID, _, _ := rrvIDs(t, rrvRing(t, f))
	req := "RELAY-RING-CANCEL\n" + hex.EncodeToString(callID[:]) + "\n"
	if got := rrvDrive(t, f, req); got != "OK cancel 2/2\n" {
		t.Fatalf("CancelTwice: first cancel %q, want OK cancel 2/2", got)
	}
	before := f.srv.total()
	if got := rrvDrive(t, f, req); got != "ERR-NOCALL\n" {
		t.Errorf("CancelTwice: second cancel %q, want ERR-NOCALL", got)
	}
	if got := rrvDrive(t, f, "RELAY-RING-CANCEL\n"+strings.Repeat("cd", 16)+"\n"); got != "ERR-NOCALL\n" {
		t.Errorf("CancelTwice: an unknown call id %q, want ERR-NOCALL", got)
	}
	if after := f.srv.total(); after != before {
		t.Errorf("CancelTwice: %d bodies pushed by refused cancels, want 0", after-before)
	}
}

// Expiry: the initiator states leave the table after relayCallTTL with no further request, and a cancel then answers
// ERR-NOCALL.
func TestRelayRingVerbExpiry(t *testing.T) {
	f := rrvSetup(t)
	rrvTwoOwners(t, f)
	relayCallTTL = 300 * time.Millisecond
	callID, _, _ := rrvIDs(t, rrvRing(t, f))
	relayCallMu.Lock()
	n := len(relayCallTable)
	relayCallMu.Unlock()
	if n != 2 {
		t.Fatalf("Expiry: %d initiator states after a ring to two owners, want 2", n)
	}
	deadline := time.Now().Add(5 * time.Second)
	for n != 0 && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
		relayCallMu.Lock()
		n = len(relayCallTable)
		relayCallMu.Unlock()
	}
	if n != 0 {
		t.Fatalf("Expiry: %d initiator states still held after the TTL", n)
	}
	before := f.srv.total()
	if got := rrvDrive(t, f, "RELAY-RING-CANCEL\n"+hex.EncodeToString(callID[:])+"\n"); got != "ERR-NOCALL\n" {
		t.Errorf("Expiry: cancel after the TTL %q, want ERR-NOCALL", got)
	}
	if f.srv.total() != before {
		t.Error("Expiry: a cancel after the TTL pushed a body")
	}
}

// Gone: a target whose endpoint answers 404 is not counted sent and its record is dropped (R4's behaviour, through the
// verb); the other target's record stays.
func TestRelayRingVerbGone(t *testing.T) {
	f := rrvSetup(t)
	f.srv.status["/push/rrvB"] = http.StatusNotFound
	rrvTwoOwners(t, f)
	if _, _, counts := rrvIDs(t, rrvRing(t, f)); counts != "1/2" {
		t.Errorf("Gone: counts %q, want 1/2", counts)
	}
	if relayRingHas(t, relayRingTestRefB) {
		t.Error("Gone: the record of the 404 target was kept")
	}
	if !relayRingHas(t, relayRingTestRefA) {
		t.Error("Gone: the record of the target that answered 201 was dropped")
	}
}

// Privacy: the log of a ring and its cancel holds none of the number, the label, the ICCID, an endpoint, a tag, a ref,
// an id or hs1. Control: it holds the class.
func TestRelayRingVerbPrivacy(t *testing.T) {
	f := rrvSetup(t)
	a, b := rrvTwoOwners(t, f)
	var reply string
	log := relayRingCaptureStderr(t, func() {
		reply = rrvRing(t, f)
		callID, _, _ := rrvIDs(t, reply)
		rrvDrive(t, f, "RELAY-RING-CANCEL\n"+hex.EncodeToString(callID[:])+"\n")
	})
	callID, rvID, _ := rrvIDs(t, reply)
	secrets := map[string]string{
		"the number": rrvNumber, "the number's digits": strings.TrimPrefix(rrvNumber, "+"), "the label": relayRingTestLabel,
		"the ICCID": relayRingTestICCID, "the endpoint host": strings.TrimPrefix(f.srv.srv.URL, "https://"),
		"an endpoint path": "/push/rrv", "the tag": a.pair.Tag, "ref A": a.pair.Ref, "ref B": b.pair.Ref,
		"the call id": hex.EncodeToString(callID[:]), "the rendezvous id": hex.EncodeToString(rvID[:]),
	}
	m := rrvOpen(t, a, f.srv.got("/push/rrvA")[0])
	secrets["hs1 (hex)"] = hex.EncodeToString(m.HS1)
	secrets["hs1 (base64)"] = base64.StdEncoding.EncodeToString(m.HS1)
	for what, s := range secrets {
		if strings.Contains(log, s) {
			t.Errorf("Privacy: the log holds %s", what)
		}
	}
	if !strings.Contains(log, "relay-ring: ring 2/2") || !strings.Contains(log, "relay-ring-cancel: cancel 2/2") {
		t.Errorf("Privacy control: the log does not hold the verbs' classes:\n%s", log)
	}
}

// ConcurrentSafe: both verbs are in concurrentSafeCmd and answer while sessionMu is held.
func TestRelayRingVerbConcurrentSafe(t *testing.T) {
	for _, v := range []string{"RELAY-RING", "RELAY-RING-CANCEL"} {
		if !concurrentSafeCmd(v) {
			t.Errorf("ConcurrentSafe: %s is not in concurrentSafeCmd: a ring would wait behind a seal or a sign-in", v)
		}
	}
	f := rrvSetup(t)
	rrvTwoOwners(t, f)
	sessionMu.Lock()
	ring, cancel := make(chan string, 1), make(chan string, 1)
	go func() { r, _ := rrvDriveRaw(f, rrvRingReq(relayRingTestICCID, rrvNumber, "0", "0", "0")); ring <- r }()
	var got string
	select {
	case got = <-ring:
	case <-time.After(3 * time.Second):
	}
	if got == "" {
		sessionMu.Unlock()
		<-ring
		t.Fatal("ConcurrentSafe: RELAY-RING did not answer in 3 s while sessionMu was held")
	}
	callID, _, _ := rrvIDs(t, got)
	go func() { r, _ := rrvDriveRaw(f, "RELAY-RING-CANCEL\n"+hex.EncodeToString(callID[:])+"\n"); cancel <- r }()
	got = ""
	select {
	case got = <-cancel:
	case <-time.After(3 * time.Second):
	}
	sessionMu.Unlock()
	if got == "" {
		<-cancel
		t.Fatal("ConcurrentSafe: RELAY-RING-CANCEL did not answer in 3 s while sessionMu was held")
	}
	if got != "OK cancel 2/2\n" {
		t.Errorf("ConcurrentSafe: cancel %q, want OK cancel 2/2", got)
	}
}
