package main

// NWP-20261218-09 -- call relay R4, the verb (docs/call-relay.md 4.1-4.4, 6.3, 8; section 14 R4).
//
// Phone A's two socket verbs. They wire R4's library (relay_ring.go: the rules, the ring, the seal, the push) to R5a's
// Noise initiator (relay_noise.go):
//
//	RELAY-RING\n<iccid>\n<number>\n<front-user>\n<other-call 0|1>\n<emergency 0|1>\n
//	  -> ERR-OFF | DENIED | ERR | OK <class> | OK ring <callid hex> <rvid hex> <sent>/<targets>
//	RELAY-RING-CANCEL\n<callid hex>\n
//	  -> ERR-OFF | DENIED | ERR | ERR-NOCALL | OK cancel <sent>/<targets>
//
// The caller is the gate chooser in user 0 only (ownerCallerOK): the accept-time pin admits root without a check and a
// roamed session's chooser has the same appId. The flag (relay_flag.go) is checked first, after the argument lines
// are read, so with NOWHERE_CALL_RELAY off nothing rings and the refusal says nothing about a SIM or a profile.
//
// A ring mints one call id and one rendezvous id, and for EACH target pairing runs its own Noise initiator (that
// pairing's device key against that profile's relay key) over the prologue of both ids, so every target gets its own
// hs1. The initiator states wait in relayCallTable for two minutes or until the cancel. Just before the push, R5b's
// signalling session (relay_signal.go) starts with a snapshot of each pairing's hs1 digest and state, and the cancel
// reaches it too. Nothing calls the verbs yet: the chooser's call-control hand-off is a later slice.
//
// One log line per verb call: the verb, its class and its counts. Never the number, the label, the ICCID, a tag, a
// ref, an endpoint, an id or hs1.

import (
	"bufio"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net"
	"strconv"
	"sync"
	"time"
)

// relayCallTTL is how long the initiator states of a call are kept (docs/call-relay.md 4.4): the time phone B has to
// answer. A var so a test makes it short.
var relayCallTTL = 2 * time.Minute

// relayRingVerbOwnSessionOK is relayRingState.OwnSessionOK. Relaying from inside an owner's own session waits for
// convergence slice 8 (docs/call-relay.md 11): until then a call that arrives while an owner's session is in front
// rings only phone A.
const relayRingVerbOwnSessionOK = false

// relayCallKey names one initiator state: one call, one pairing.
type relayCallKey struct {
	callID   [relayRingIDLen]byte
	tag, ref string
}

// relayCallEntry is one pairing's half of a call. target keeps what a cancel needs (the profile's relay key and the
// endpoint); the device private key is not kept.
type relayCallEntry struct {
	target  relayPair
	rvID    [relayRingIDLen]byte
	state   *relayNoiseInitiatorState // R5b's rendezvous finishes it (relay_signal.go)
	hs1Sum  [relaySigSumLen]byte      // SHA-256(hs1): phone B's handshake frame names the pairing by it
	expires time.Time
	stop    chan struct{} // shared by the entries of one call; closed when the call is cancelled or expires
}

var (
	relayCallMu    sync.Mutex
	relayCallTable = map[relayCallKey]*relayCallEntry{}
)

// relayCallExists reports whether any entry of the table has callID. The caller holds relayCallMu.
func relayCallExists(callID [relayRingIDLen]byte) bool {
	for k := range relayCallTable {
		if k.callID == callID {
			return true
		}
	}
	return false
}

// relayCallTake removes every entry of callID whose stop channel is stop (nil: any) and returns them. live=true keeps
// only entries not yet expired in the returned list; the expired ones are removed all the same.
func relayCallTake(callID [relayRingIDLen]byte, stop chan struct{}, live bool) []*relayCallEntry {
	relayCallMu.Lock()
	defer relayCallMu.Unlock()
	now := time.Now()
	var out []*relayCallEntry
	var closed chan struct{}
	for k, e := range relayCallTable {
		if k.callID != callID || (stop != nil && e.stop != stop) {
			continue
		}
		delete(relayCallTable, k)
		closed = e.stop
		if !live || now.Before(e.expires) {
			out = append(out, e)
		}
	}
	if closed != nil && stop == nil {
		close(closed) // the cancel stops the expiry worker; the worker itself never closes it
	}
	return out
}

// relayCallKeep puts one call's entries in the table and starts its expiry worker.
func relayCallKeep(callID [relayRingIDLen]byte, entries map[relayCallKey]*relayCallEntry, stop chan struct{}) {
	relayCallMu.Lock()
	for k, e := range entries {
		relayCallTable[k] = e
	}
	relayCallMu.Unlock()
	ttl := relayCallTTL
	goSafe("relay-call expiry", func() {
		t := time.NewTimer(ttl)
		defer t.Stop()
		select {
		case <-t.C:
			relayCallTake(callID, stop, false)
		case <-stop:
		}
	})
}

// relayRingVerbBit parses an exact "0" or "1".
func relayRingVerbBit(s string) (bool, bool) {
	switch s {
	case "0":
		return false, true
	case "1":
		return true, true
	}
	return false, false
}

// relayRingVerbUser parses the front user: decimal digits only, no sign, no space.
func relayRingVerbUser(s string) (int, bool) {
	if s == "" || len(s) > 9 {
		return 0, false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
	}
	n, err := strconv.Atoi(s)
	return n, err == nil
}

// relayRingVerbLabel is the binding's label for the SIM: the first good bindings.conf line for iccid.
func relayRingVerbLabel(iccid string) string {
	want := normICCID(iccid)
	telMu.Lock()
	bs := readBindingsState()
	telMu.Unlock()
	for _, b := range bs.lines {
		if normICCID(b.ICCID) == want {
			return b.Label
		}
	}
	return ""
}

// relayRingVerbFrontRef is the profile ref of the live session when it is the session of Android user front, else "".
func relayRingVerbFrontRef(dest string, front int) string {
	if front <= 0 {
		return ""
	}
	nm, ps, uid := liveSession(dest)
	if nm == "" || uid != strconv.Itoa(front) {
		return ""
	}
	return profileRefV2(nm, ps)
}

// relayRingVerbID is 16 random bytes.
func relayRingVerbID() ([relayRingIDLen]byte, error) {
	var id [relayRingIDLen]byte
	_, err := rand.Read(id[:])
	return id, err
}

// relayRingVerbPushAll pushes bodies[i] to targets[i], all at once (a ring has a 3-second budget, docs/call-relay.md
// 4.3), and returns how many answered "sent".
func relayRingVerbPushAll(targets []relayPair, bodies [][]byte) int {
	var wg sync.WaitGroup
	var mu sync.Mutex
	sent := 0
	for i := range targets {
		p, body := targets[i], bodies[i]
		wg.Add(1)
		goSafe("relay-ring push", func() {
			defer wg.Done()
			if relayRingPush(p, body) == "sent" {
				mu.Lock()
				sent++
				mu.Unlock()
			}
		})
	}
	wg.Wait()
	return sent
}

// relayRingVerbCaller is the shared refusal of both verbs after the flag: only the gate chooser in user 0.
func relayRingVerbCaller(conn net.Conn, verb string) bool {
	if ownerCallerOK(sessionPeerUID(conn)) {
		return true
	}
	relayReply(conn, verb, "denied", "DENIED\n")
	return false
}

// handleRelayRing answers RELAY-RING (see the file header).
func handleRelayRing(conn net.Conn, r *bufio.Reader, dest string) {
	const verb = "relay-ring"
	var args [5]string
	okAll := true
	for i := range args {
		var ok bool
		if args[i], ok = relayArg(r); !ok {
			okAll = false
			break
		}
	}
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	if !relayRingVerbCaller(conn, verb) {
		return
	}
	iccid, number := args[0], args[1]
	front, okU := relayRingVerbUser(args[2])
	other, okO := relayRingVerbBit(args[3])
	emerg, okE := relayRingVerbBit(args[4])
	if !okAll || !okU || !okO || !okE || normICCID(iccid) == "" || len(number) > relayRingNumberMax {
		relayReply(conn, verb, "refused: a malformed argument", "ERR\n")
		return
	}
	st := relayRingState{
		FrontUser:       front,
		FrontRef:        relayRingVerbFrontRef(dest, front),
		OwnSessionOK:    relayRingVerbOwnSessionOK,
		OtherCallUp:     other,
		EmergencyRecent: emerg,
	}
	targets, class := relayRingTargets(iccid, st)
	if class != relayRingRing {
		relayReply(conn, verb, class, "OK "+class+"\n")
		return
	}
	label := relayRingVerbLabel(iccid)
	var callID, rvID [relayRingIDLen]byte
	for {
		var err1, err2 error
		callID, err1 = relayRingVerbID()
		rvID, err2 = relayRingVerbID()
		if err1 != nil || err2 != nil {
			relayReply(conn, verb, "refused: no random ids", "ERR\n")
			return
		}
		relayCallMu.Lock()
		taken := relayCallExists(callID)
		relayCallMu.Unlock()
		if !taken {
			break
		}
	}
	prologue := relayNoisePrologue(callID, rvID)
	now := uint64(time.Now().UnixMilli())
	stop := make(chan struct{})
	expires := time.Now().Add(relayCallTTL)
	entries := map[relayCallKey]*relayCallEntry{}
	bodies := make([][]byte, len(targets))
	snaps := make([]relaySigSnap, 0, len(targets))
	for i, p := range targets {
		var dev, pub [32]byte
		dk, pk := key32(p.DevPriv), key32(p.RelayPub)
		if dk == nil || pk == nil {
			relayReply(conn, verb, "refused: a pairing key does not decode", "ERR\n")
			return
		}
		copy(dev[:], dk)
		copy(pub[:], pk)
		hs1, state, err := relayNoiseInitiator(dev, pub, prologue) // one handshake per pairing, never one shared
		if err != nil {
			relayReply(conn, verb, "refused: the handshake did not start", "ERR\n")
			return
		}
		plain, err := relayRingEncode(relayRingMessage{Kind: relayRingKindRing, CallID: callID[:], Rendezvous: rvID[:],
			TimeMs: now, Number: number, Label: label, HS1: hs1})
		if err != nil {
			relayReply(conn, verb, "refused: the ring does not encode", "ERR\n")
			return
		}
		if bodies[i], err = relayRingSeal(p.RelayPub, plain); err != nil {
			relayReply(conn, verb, "refused: the ring does not seal", "ERR\n")
			return
		}
		kept := p
		kept.DevPriv = "" // a cancel needs the relay key and the endpoint, never the device key
		sum := sha256.Sum256(hs1)
		entries[relayCallKey{callID: callID, tag: p.Tag, ref: p.Ref}] = &relayCallEntry{target: kept, rvID: rvID,
			state: state, hs1Sum: sum, expires: expires, stop: stop}
		snaps = append(snaps, relaySigSnap{hs1Sum: sum, state: state, keys: relaySigRekeyKeys{priv: dev, pub: pub,
			prologue: append([]byte(nil), prologue...)}}) // R5b: a second phone B of this pairing gets a fresh msg1
		clear(dev[:])
	}
	relaySigStartA(callID, rvID, snaps) // R5b: phone A joins the rendezvous before the push, so it is usually first
	sent := relayRingVerbPushAll(targets, bodies)
	relayCallKeep(callID, entries, stop)
	counts := fmt.Sprintf("%d/%d", sent, len(targets))
	relayReply(conn, verb, "ring "+counts,
		"OK ring "+hex.EncodeToString(callID[:])+" "+hex.EncodeToString(rvID[:])+" "+counts+"\n")
}

// handleRelayRingCancel answers RELAY-RING-CANCEL (see the file header). The cancel carries the call's two ids and
// empty fields, sealed to the same 572 bytes as the ring, to every pairing the ring went to.
func handleRelayRingCancel(conn net.Conn, r *bufio.Reader) {
	const verb = "relay-ring-cancel"
	arg, ok := relayArg(r)
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	if !relayRingVerbCaller(conn, verb) {
		return
	}
	raw, err := hex.DecodeString(arg)
	if !ok || err != nil || len(raw) != relayRingIDLen || arg != hex.EncodeToString(raw) {
		relayReply(conn, verb, "refused: a malformed argument", "ERR\n")
		return
	}
	var callID [relayRingIDLen]byte
	copy(callID[:], raw)
	entries := relayCallTake(callID, nil, true)
	relaySigCancelA(callID) // R5b: CANCEL on every open channel but a winner's
	if len(entries) == 0 {
		relayReply(conn, verb, "no call", "ERR-NOCALL\n")
		return
	}
	now := uint64(time.Now().UnixMilli())
	var targets []relayPair
	var bodies [][]byte
	for _, e := range entries {
		e.state = nil // the handshake of a cancelled call is never finished
		plain, err := relayRingEncode(relayRingMessage{Kind: relayRingKindCancel, CallID: callID[:],
			Rendezvous: e.rvID[:], TimeMs: now})
		if err != nil {
			continue
		}
		body, err := relayRingSeal(e.target.RelayPub, plain)
		if err != nil {
			continue
		}
		targets, bodies = append(targets, e.target), append(bodies, body)
	}
	sent := relayRingVerbPushAll(targets, bodies)
	counts := fmt.Sprintf("%d/%d", sent, len(entries))
	relayReply(conn, verb, "cancel "+counts, "OK cancel "+counts+"\n")
}

// relayCallForget drops every call from the table and stops every expiry worker. Tests call it in cleanup.
func relayCallForget() {
	relayCallMu.Lock()
	defer relayCallMu.Unlock()
	stops := map[chan struct{}]bool{}
	for k, e := range relayCallTable {
		stops[e.stop] = true
		delete(relayCallTable, k)
	}
	for s := range stops {
		close(s)
	}
}
