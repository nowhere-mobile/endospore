package main

// NWP-20261218-13 -- call relay R4, phone B's RELAY-OPEN (relay_open.go). O1..O14 below; test-relay-open.sh mutates the
// code these pin and requires each mutant to be convicted here. The fixtures come from relay_pair_test.go (rpSetup: a
// stored profile with a live session of Android user 10 and a caller of that user, the flag on); each test has its own
// profile name. The rings are built with R4's own encode and seal and R5a's relayNoiseInitiator.

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"encoding/base64"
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

const (
	roLabel1     = "ro-entry-one-label"
	roLabel2     = "ro-entry-two-label"
	roRingLabel  = "ro-stale-ring-label"
	roNumber     = "+447700900123"
	roRingTimeMs = uint64(1798000000123)
)

// roFix is rpFix plus the profile's relay keys and the two pairings' device private keys.
type roFix struct {
	*rpFix
	relayPub  string // base64
	relayPriv []byte
	devPriv   [2]string // base64, entry 0 and entry 1
}

// roSetup is rpSetup plus a vault relay field with two entries: (roLabel1, device key 0) and (labels[1], device key 1).
// It empties the RELAY-OPEN table and restores it and relayOpenTTL after the test.
func roSetup(t *testing.T, name string, label2 string) *roFix {
	t.Helper()
	f := &roFix{rpFix: rpSetup(t, name)}
	roReset(t)
	rs, err := newRelaySealed()
	if err != nil {
		t.Fatal(err)
	}
	labels := [2]string{roLabel1, label2}
	for i := range labels {
		pub, priv, err := newRelayDeviceKey()
		if err != nil {
			t.Fatal(err)
		}
		f.devPriv[i] = priv
		rs.Sims = append(rs.Sims, relaySimEntry{Tag: simTag([]string{rpICCID1, rpICCID2}[i]), Label: labels[i], Dev: pub})
	}
	f.relayPub, f.relayPriv = rs.Pub, key32(rs.Priv)
	if err := relayEditVaultStore(f.base, f.name, f.pass, nil, func(cur *vault, dk []byte) error {
		return sealRelay(cur, dk, rs)
	}); err != nil {
		t.Fatalf("seeding the relay field: %v", err)
	}
	return f
}

// roReset empties the RELAY-OPEN table now and after the test, and restores relayOpenTTL. R5b's start hook
// (relaySigStartB) is a no-op for the test, so the matched entry stays in the table.
func roReset(t *testing.T) {
	t.Helper()
	empty := func() {
		relayOpenMu.Lock()
		for k := range relayOpenTable {
			relayOpenRemoveLocked(k)
		}
		relayOpenMu.Unlock()
	}
	empty()
	oldTTL, oldSigB := relayOpenTTL, relaySigStartB
	relaySigStartB = func([relayRingIDLen]byte, [relayRingIDLen]byte) {} // R5b's session does not run here
	t.Cleanup(func() {
		empty()
		relayOpenTTL, relaySigStartB = oldTTL, oldSigB
	})
}

func roIDs(t *testing.T) (callID, rvID [16]byte) {
	t.Helper()
	if _, err := rand.Read(callID[:]); err != nil {
		t.Fatal(err)
	}
	if _, err := rand.Read(rvID[:]); err != nil {
		t.Fatal(err)
	}
	return
}

// roRing is a ring from the pairing whose device private key is devPrivB64, sealed to relayPubB64. hsRv is the
// rendezvous id hs1 is made under (normally rvID). It returns the base64 body and phone A's handshake state.
func roRing(t *testing.T, relayPubB64, devPrivB64 string, callID, rvID, hsRv [16]byte, number, label string) (string, *relayNoiseInitiatorState) {
	t.Helper()
	var dp, rp [32]byte
	copy(dp[:], key32(devPrivB64))
	copy(rp[:], key32(relayPubB64))
	hs1, st, err := relayNoiseInitiator(dp, rp, relayNoisePrologue(callID, hsRv))
	if err != nil {
		t.Fatal(err)
	}
	plain, err := relayRingEncode(relayRingMessage{Kind: relayRingKindRing, CallID: callID[:], Rendezvous: rvID[:],
		TimeMs: roRingTimeMs, Number: number, Label: label, HS1: hs1})
	if err != nil {
		t.Fatal(err)
	}
	return roSeal(t, relayPubB64, plain), st
}

func roCancel(t *testing.T, relayPubB64 string, callID, rvID [16]byte) string {
	t.Helper()
	plain, err := relayRingEncode(relayRingMessage{Kind: relayRingKindCancel, CallID: callID[:], Rendezvous: rvID[:], TimeMs: roRingTimeMs})
	if err != nil {
		t.Fatal(err)
	}
	return roSeal(t, relayPubB64, plain)
}

func roSeal(t *testing.T, relayPubB64 string, plain []byte) string {
	t.Helper()
	sealed, err := relayRingSeal(relayPubB64, plain)
	if err != nil {
		t.Fatal(err)
	}
	if len(sealed) != relayRingSealedSize {
		t.Fatalf("test bug: a sealed ring of %d bytes", len(sealed))
	}
	return base64.StdEncoding.EncodeToString(sealed)
}

// roCall drives handleRelayOpen with args (the bytes after "RELAY-OPEN\n") and returns its whole reply.
func roCall(t *testing.T, f *roFix, args string) string {
	t.Helper()
	cli, srv := net.Pipe()
	got := make(chan string, 1)
	go func() {
		b, _ := io.ReadAll(cli)
		got <- string(b)
	}()
	handleRelayOpen(srv, bufio.NewReader(strings.NewReader(args)), f.dest, f.base)
	srv.Close()
	select {
	case reply := <-got:
		cli.Close()
		return reply
	case <-time.After(10 * time.Second):
		t.Fatal("no reply")
	}
	return ""
}

func roOpen(t *testing.T, f *roFix, body string) string {
	t.Helper()
	return roCall(t, f, body+"\n")
}

// roEntry is the table's entry for callID (nil when there is none).
func roEntry(callID [16]byte) *relayOpenEntry {
	relayOpenMu.Lock()
	defer relayOpenMu.Unlock()
	return relayOpenTable[callID]
}

// roRingReply is the parsed "OK ring" reply.
type roRingReply struct {
	callID, rvID string
	timeMs       uint64
	label        string
	number       string
}

func roParse(t *testing.T, reply string) roRingReply {
	t.Helper()
	if !strings.HasPrefix(reply, "OK ring ") || !strings.HasSuffix(reply, "\n") {
		t.Fatalf("not an OK ring reply: %q", reply)
	}
	f := strings.Split(strings.TrimSuffix(strings.TrimPrefix(reply, "OK ring "), "\n"), " ")
	if len(f) != 5 {
		t.Fatalf("O8: the reply has %d fields, want 5: %q", len(f), reply)
	}
	ms, err := strconv.ParseUint(f[2], 10, 64)
	if err != nil {
		t.Fatalf("O8: the time field %q: %v", f[2], err)
	}
	label, err1 := base64.StdEncoding.DecodeString(f[3])
	number, err2 := base64.StdEncoding.DecodeString(f[4])
	if err1 != nil || err2 != nil {
		t.Fatalf("O8: the label or number is not base64: %q", reply)
	}
	return roRingReply{callID: f[0], rvID: f[1], timeMs: ms, label: string(label), number: string(number)}
}

// O1: a ring from pairing 2 opens and matches entry 2, not entry 1; a ring from pairing 1 matches entry 1. The
// matched responder continues the same handshake with phone A (O11's first half).
func TestRelayOpenMatchesSendingPairing(t *testing.T) {
	f := roSetup(t, "ro-match", roLabel2)
	callID, rvID := roIDs(t)
	body, st := roRing(t, f.relayPub, f.devPriv[1], callID, rvID, rvID, roNumber, roRingLabel)
	reply := roOpen(t, f, body)
	if !strings.HasPrefix(reply, "OK ring ") {
		t.Fatalf("O1: a ring from pairing 2 = %q, want OK ring", reply)
	}
	e := roEntry(callID)
	if e == nil {
		t.Fatal("O1: a matched ring left no responder in the table")
	}
	if e.entry != 1 {
		t.Fatalf("O1: a ring from pairing 2 matched entry %d, want entry 2 (index 1)", e.entry+1)
	}
	if got := roParse(t, reply).label; got != roLabel2 {
		t.Fatalf("O1: a ring from pairing 2 names %q, want entry 2's label %q", got, roLabel2)
	}
	if e.ref != f.ref {
		t.Error("O1: the entry does not record the session's profile")
	}
	// The kept responder is phone B after message 1: R5b's message 2 completes phone A's side.
	msg2, err := e.hs.writeMessage2(nil)
	if err != nil {
		t.Fatalf("O11: the kept responder cannot write message 2: %v", err)
	}
	tb, hb, err := e.hs.finish()
	if err != nil {
		t.Fatalf("O11: the kept responder does not finish: %v", err)
	}
	_, ta, ha, err := relayNoiseFinish(st, msg2)
	if err != nil {
		t.Fatalf("O11: phone A refuses the kept responder's message 2: %v", err)
	}
	if ha != hb {
		t.Fatal("O11: the two phones' handshake hashes differ")
	}
	frame, err := ta.Encrypt([]byte("ro-frame"))
	if err != nil {
		t.Fatal(err)
	}
	if pt, err := tb.Decrypt(frame); err != nil || string(pt) != "ro-frame" {
		t.Fatalf("O11: phone B cannot read phone A's frame: %q %v", pt, err)
	}

	callID1, rvID1 := roIDs(t)
	body1, _ := roRing(t, f.relayPub, f.devPriv[0], callID1, rvID1, rvID1, roNumber, roRingLabel)
	if got := roParse(t, roOpen(t, f, body1)).label; got != roLabel1 {
		t.Fatalf("O1: a ring from pairing 1 names %q, want entry 1's label", got)
	}
	if e := roEntry(callID1); e == nil || e.entry != 0 {
		t.Fatal("O1: a ring from pairing 1 did not match entry 1")
	}
}

// O2: a ring sealed to another profile's relay key is ERR-NOTRING, and keeps nothing.
func TestRelayOpenOtherProfileKey(t *testing.T) {
	f := roSetup(t, "ro-otherkey", roLabel2)
	other, err := newRelaySealed()
	if err != nil {
		t.Fatal(err)
	}
	callID, rvID := roIDs(t)
	body, _ := roRing(t, other.Pub, f.devPriv[1], callID, rvID, rvID, roNumber, roRingLabel)
	if got := roOpen(t, f, body); got != "ERR-NOTRING\n" {
		t.Fatalf("O2: a ring sealed to another profile = %q, want ERR-NOTRING", got)
	}
	if roEntry(callID) != nil {
		t.Fatal("O2: a ring that did not open left an entry")
	}
}

// O3: a ring whose hs1 was made with a device key the vault does not list is ERR-NOMATCH.
func TestRelayOpenUnknownDevice(t *testing.T) {
	f := roSetup(t, "ro-unknowndev", roLabel2)
	_, stranger, err := newRelayDeviceKey()
	if err != nil {
		t.Fatal(err)
	}
	callID, rvID := roIDs(t)
	body, _ := roRing(t, f.relayPub, stranger, callID, rvID, rvID, roNumber, roRingLabel)
	if got := roOpen(t, f, body); got != "ERR-NOMATCH\n" {
		t.Fatalf("O3: a ring from an unknown device = %q, want ERR-NOMATCH", got)
	}
	if roEntry(callID) != nil {
		t.Fatal("O3: an unmatched ring left an entry")
	}
}

// O4: a changed byte anywhere in the sealed ring is ERR-NOTRING.
func TestRelayOpenFlippedByte(t *testing.T) {
	f := roSetup(t, "ro-flipped", roLabel2)
	callID, rvID := roIDs(t)
	body, _ := roRing(t, f.relayPub, f.devPriv[1], callID, rvID, rvID, roNumber, roRingLabel)
	raw, _ := base64.StdEncoding.DecodeString(body)
	for _, i := range []int{0, x25519KeyLen, x25519KeyLen + telNonceLen, x25519KeyLen + telNonceLen + 100, len(raw) - 1} {
		b := append([]byte(nil), raw...)
		b[i] ^= 0x01
		if got := roOpen(t, f, base64.StdEncoding.EncodeToString(b)); got != "ERR-NOTRING\n" {
			t.Errorf("O4: byte %d flipped = %q, want ERR-NOTRING", i, got)
		}
	}
	// A body that opens but does not decode (a wrong version) is the same class.
	bad := make([]byte, relayRingSize)
	if got := roOpen(t, f, roSeal(t, f.relayPub, bad)); got != "ERR-NOTRING\n" {
		t.Errorf("O4: a sealed body that is not a ring = %q, want ERR-NOTRING", got)
	}
	if roEntry(callID) != nil {
		t.Fatal("O4: a changed ring left an entry")
	}
}

// O5: a cancel answers OK cancel with its call id and drops that call's entry; a cancel with no entry answers the same.
func TestRelayOpenCancel(t *testing.T) {
	f := roSetup(t, "ro-cancel", roLabel2)
	callID, rvID := roIDs(t)
	body, _ := roRing(t, f.relayPub, f.devPriv[1], callID, rvID, rvID, roNumber, roRingLabel)
	if got := roOpen(t, f, body); !strings.HasPrefix(got, "OK ring ") {
		t.Fatalf("O5: the ring = %q", got)
	}
	other, otherRv := roIDs(t)
	otherBody, _ := roRing(t, f.relayPub, f.devPriv[0], other, otherRv, otherRv, roNumber, roRingLabel)
	roOpen(t, f, otherBody)
	want := "OK cancel " + hex.EncodeToString(callID[:]) + "\n"
	if got := roOpen(t, f, roCancel(t, f.relayPub, callID, rvID)); got != want {
		t.Fatalf("O5: a cancel = %q, want %q", got, want)
	}
	if roEntry(callID) != nil {
		t.Fatal("O5: the cancel left the call's entry in the table")
	}
	if roEntry(other) == nil {
		t.Fatal("O5: the cancel dropped another call's entry")
	}
	if got := roOpen(t, f, roCancel(t, f.relayPub, callID, rvID)); got != want {
		t.Fatalf("O5: a second cancel = %q, want %q", got, want)
	}
}

// O6: with the flag off RELAY-OPEN answers ERR-OFF before the session or the vault is read: with no session, with a
// caller of another user, and with a body that is not a ring. It keeps nothing.
func TestRelayOpenFlagOff(t *testing.T) {
	f := roSetup(t, "ro-flagoff", roLabel2)
	callID, rvID := roIDs(t)
	body, _ := roRing(t, f.relayPub, f.devPriv[1], callID, rvID, rvID, roNumber, roRingLabel)
	reads := 0
	oldRead := relayReadVault
	t.Cleanup(func() { relayReadVault = oldRead })
	relayReadVault = func(base, name, pass string, se []byte) (*relaySealed, error) {
		reads++
		return oldRead(base, name, pass, se)
	}
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	if got := roOpen(t, f, body); got != "ERR-OFF\n" {
		t.Errorf("O6: a ring with the flag off = %q, want ERR-OFF", got)
	}
	if got := roOpen(t, f, "not-a-ring"); got != "ERR-OFF\n" {
		t.Errorf("O6: a bad body with the flag off = %q, want ERR-OFF", got)
	}
	sessionPeerUID = func(net.Conn) int { return 11*100000 + 10123 }
	if got := roOpen(t, f, body); got != "ERR-OFF\n" {
		t.Errorf("O6: another user's caller with the flag off = %q, want ERR-OFF before the session check", got)
	}
	os.Remove(filepath.Join(f.dest, roamSessionFile))
	if got := roOpen(t, f, body); got != "ERR-OFF\n" {
		t.Errorf("O6: no session with the flag off = %q, want ERR-OFF before the session check", got)
	}
	if reads != 0 {
		t.Errorf("O6: the vault was read %d time(s) with the flag off", reads)
	}
	if roEntry(callID) != nil {
		t.Error("O6: a ring with the flag off left an entry")
	}
}

// O7 and O12: the session checks keep their replies (no session, another user, a local session), and a profile with
// no relay field answers ERR-NOPAIR.
func TestRelayOpenSessionAndNoPair(t *testing.T) {
	f := roSetup(t, "ro-session", roLabel2)
	callID, rvID := roIDs(t)
	body, _ := roRing(t, f.relayPub, f.devPriv[1], callID, rvID, rvID, roNumber, roRingLabel)
	sessionPeerUID = func(net.Conn) int { return 11*100000 + 10123 }
	if got := roOpen(t, f, body); got != "DENIED\n" {
		t.Errorf("O7: another user's caller = %q, want DENIED", got)
	}
	sessionPeerUID = func(net.Conn) int { return 10*100000 + 10123 }
	markLocalSession(f.dest)
	if got := roOpen(t, f, body); got != "ERR-NOTSTORED\n" {
		t.Errorf("O7: a local session = %q, want ERR-NOTSTORED", got)
	}
	os.Remove(filepath.Join(f.dest, roamSessionFile))
	if got := roOpen(t, f, body); got != "ERR-NOSESSION\n" {
		t.Errorf("O7: no session = %q, want ERR-NOSESSION", got)
	}

	g := &roFix{rpFix: rpSetup(t, "ro-nopair")}
	if got := roOpen(t, g, body); got != "ERR-NOPAIR\n" {
		t.Errorf("O12: a profile with no relay field = %q, want ERR-NOPAIR", got)
	}
}

// O8: every field of the reply round-trips: the ids as hex, the time, a Unicode label with a space, an empty number;
// and an entry with no label falls back to the ring's.
func TestRelayOpenFieldsRoundTrip(t *testing.T) {
	f := roSetup(t, "ro-fields", "")
	callID, rvID := roIDs(t)
	ringLabel := "Älska mig – ring 2"
	body, _ := roRing(t, f.relayPub, f.devPriv[1], callID, rvID, rvID, "", ringLabel)
	reply := roOpen(t, f, body)
	got := roParse(t, reply)
	want := roRingReply{callID: hex.EncodeToString(callID[:]), rvID: hex.EncodeToString(rvID[:]), timeMs: roRingTimeMs, label: ringLabel}
	if got != want {
		t.Fatalf("O8: the reply %q parses as %+v, want %+v", reply, got, want)
	}
	callID2, rvID2 := roIDs(t)
	body2, _ := roRing(t, f.relayPub, f.devPriv[0], callID2, rvID2, rvID2, roNumber, ringLabel)
	got2 := roParse(t, roOpen(t, f, body2))
	if got2.label != roLabel1 || got2.number != roNumber {
		t.Fatalf("O8: entry 1's ring parses as %+v, want label %q (the entry's, not the ring's) and number %q", got2, roLabel1, roNumber)
	}
}

// O13: the entry's label wins over a stale label in the ring, and a ring whose hs1 was made for another rendezvous id
// does not match.
func TestRelayOpenEntryLabelAndRendezvous(t *testing.T) {
	f := roSetup(t, "ro-label", roLabel2)
	callID, rvID := roIDs(t)
	body, _ := roRing(t, f.relayPub, f.devPriv[1], callID, rvID, rvID, roNumber, roRingLabel)
	if got := roParse(t, roOpen(t, f, body)).label; got != roLabel2 {
		t.Fatalf("O13: the reply names %q, want the entry's label %q over the ring's stale %q", got, roLabel2, roRingLabel)
	}
	callID2, rvID2 := roIDs(t)
	_, otherRv := roIDs(t)
	body2, _ := roRing(t, f.relayPub, f.devPriv[1], callID2, rvID2, otherRv, roNumber, roRingLabel)
	if got := roOpen(t, f, body2); got != "ERR-NOMATCH\n" {
		t.Fatalf("O13: hs1 made for another rendezvous id = %q, want ERR-NOMATCH", got)
	}
}

// O9: the log holds one fixed class per reply and none of the number, label, ids or the profile.
func TestRelayOpenLogs(t *testing.T) {
	f := roSetup(t, "ro-logsentinel", roLabel2)
	callID, rvID := roIDs(t)
	body, _ := roRing(t, f.relayPub, f.devPriv[1], callID, rvID, rvID, roNumber, roRingLabel)
	_, stranger, _ := newRelayDeviceKey()
	c2, r2 := roIDs(t)
	unknown, _ := roRing(t, f.relayPub, stranger, c2, r2, r2, roNumber, roRingLabel)
	out := captureStderr(t, func() {
		roOpen(t, f, body)
		roOpen(t, f, unknown)
		roOpen(t, f, roCancel(t, f.relayPub, callID, rvID))
	})
	for _, want := range []string{"[logind] relay-open: ring\n", "[logind] relay-open: no match\n", "[logind] relay-open: cancel\n"} {
		if !strings.Contains(out, want) {
			t.Errorf("O9: the log lacks the class %q:\n%s", want, out)
		}
	}
	for _, s := range []string{roNumber, roLabel2, roLabel1, roRingLabel, hex.EncodeToString(callID[:]), hex.EncodeToString(rvID[:]),
		f.name, f.ref, simTag(rpICCID1), simTag(rpICCID2), f.relayPub, base64.StdEncoding.EncodeToString([]byte(roNumber))} {
		if strings.Contains(out, s) {
			t.Errorf("O9: a log line holds a sensitive value %q:\n%s", s, out)
		}
	}
}

// O10: a body that is not exactly relayRingSealedSize bytes after base64 is ERR, as is one that is not base64 or did
// not arrive with its LF; a whole ring with one more byte is ERR too.
func TestRelayOpenBodyLength(t *testing.T) {
	f := roSetup(t, "ro-length", roLabel2)
	callID, rvID := roIDs(t)
	body, _ := roRing(t, f.relayPub, f.devPriv[1], callID, rvID, rvID, roNumber, roRingLabel)
	raw, _ := base64.StdEncoding.DecodeString(body)
	cases := map[string]string{
		"571 bytes":        base64.StdEncoding.EncodeToString(raw[:len(raw)-1]),
		"a ring plus one":  base64.StdEncoding.EncodeToString(append(append([]byte(nil), raw...), 0)),
		"empty":            "",
		"twice the length": base64.StdEncoding.EncodeToString(bytes.Repeat(raw, 2)),
		"not base64":       strings.Repeat("!", 764),
	}
	for what, b := range cases {
		if got := roOpen(t, f, b); got != "ERR\n" {
			t.Errorf("O10: %s = %q, want ERR", what, got)
		}
	}
	if got := roCall(t, f, body); got != "ERR\n" {
		t.Errorf("O10: a body with no LF = %q, want ERR", got)
	}
	if roEntry(callID) != nil {
		t.Error("O10: a refused body left an entry")
	}
}

// O11: an entry is dropped after relayOpenTTL, which is 2 minutes; an older entry's timer never drops a newer entry
// for the same call id.
func TestRelayOpenExpiry(t *testing.T) {
	if relayOpenTTL != 2*time.Minute {
		t.Fatalf("O11: relayOpenTTL = %v, want 2m", relayOpenTTL)
	}
	f := roSetup(t, "ro-expiry", roLabel2)
	relayOpenTTL = 50 * time.Millisecond
	callID, rvID := roIDs(t)
	body, _ := roRing(t, f.relayPub, f.devPriv[1], callID, rvID, rvID, roNumber, roRingLabel)
	roOpen(t, f, body)
	deadline := time.Now().Add(5 * time.Second)
	for roEntry(callID) != nil && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if roEntry(callID) != nil {
		t.Fatal("O11: the entry outlived relayOpenTTL")
	}
	var id [16]byte
	copy(id[:], callID[:])
	relayOpenPut(id, &relayOpenEntry{entry: 0})
	relayOpenTTL = time.Hour
	newer := &relayOpenEntry{entry: 1}
	relayOpenPut(id, newer)
	time.Sleep(200 * time.Millisecond)
	if roEntry(id) != newer {
		t.Fatal("O11: an older entry's timer removed the newer entry for the same call id")
	}
}

// O14: RELAY-OPEN runs free of sessionMu (the ring's 3-second budget), the other relay verbs stay serialized, and
// handleLogin dispatches it (the flag off answers ERR-OFF there).
func TestRelayOpenDispatch(t *testing.T) {
	if !concurrentSafeCmd("RELAY-OPEN") {
		t.Error("O14: RELAY-OPEN is not concurrent-safe: a ring would wait behind a seal")
	}
	for _, v := range []string{"RELAY-PAIR", "RELAY-OFF", "RELAY-STATUS"} {
		if concurrentSafeCmd(v) {
			t.Errorf("O14: %s became concurrent-safe", v)
		}
	}
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	dest := dsSetup(t, "ro-dispatch", "10", 10*100000+10123)
	if got := dsVerb(t, dest, "RELAY-OPEN", "not-a-ring"); got != "ERR-OFF\n" {
		t.Fatalf("O14: RELAY-OPEN through handleLogin = %q, want ERR-OFF", got)
	}
}
