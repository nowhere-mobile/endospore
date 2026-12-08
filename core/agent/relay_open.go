package main

// NWP-20261218-13 -- call relay R4, phone B's side of a ring (docs/call-relay.md 4.2, 6.2, 6.3, section 14 R4).
//
// RELAY-OPEN opens one sealed ring or cancel (relay_ring.go) with the session profile's relay private key and finds
// which pairing sent it. The ring names no SIM (call-relay.md 4.2): phone B tries the device key of each relay entry in
// its vault as the remote static of a Noise KK responder reading hs1, phone A's first handshake message, under
// relayNoisePrologue(call id, rendezvous id). The first entry that authenticates is the pairing (call-relay.md 6.3).
//
// THE CALLER IS THE SESSION'S CHOOSER. The daemon socket admits only the pinned chooser appId at accept time, so the
// relay app's push receiver (R6, not built) cannot call this verb itself: it hands the ring to the chooser of the live
// session, which calls it. relaySession then checks that the caller is the live session's own Android user.
//
// The matched responder waits in RAM, keyed by the call id, for relayOpenTTL (2 minutes). R5b's signalling session
// (relay_signal.go, through relaySigStartB) takes it out of the table at once (one use) and continues that handshake
// on the rendezvous (writeMessage2). A cancel drops it and ends that session unless it has won. Nothing here is
// written to disk.
//
// Nothing here logs a number, label, id, SIM tag or key: each log line is one fixed class.

import (
	"bufio"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"net"
	"strconv"
	"sync"
	"time"
)

// relayOpenTTL is how long a matched responder waits for the rendezvous. A var so a test can shorten it.
var relayOpenTTL = 2 * time.Minute

// relayOpenEntry is one matched ring: the KK responder after message 1, its hs1 digest, the vault entry that matched,
// and the session that opened it. relaySigStartB moves ref into phone B's signalling session, in RAM, so the later
// chooser verb that accepts can check that the same session continues the call.
type relayOpenEntry struct {
	hs     *relayNoiseHandshake
	hs1Sum [relaySigSumLen]byte // SHA-256(hs1): phone B's handshake frame names the pairing to phone A by it
	entry  int                  // the index of the matched entry in the vault's relay entries
	ref    string               // profileRefV2 of the session that opened the ring
	stop   chan struct{}        // closed when the entry is replaced or dropped: it ends the entry's expiry goroutine
	// What a fresh responder needs when phone A sends this phone B a 'K' frame (a second phone B of one profile,
	// relay_signal.go): the profile's relay private key, the matched entry's device public key (phone A's) and the
	// prologue. relaySigStartBGo moves them into phone B's session, which zeroes them when it ends.
	relayPriv [32]byte
	devPub    [32]byte
	prologue  []byte
}

var (
	relayOpenMu    sync.Mutex
	relayOpenTable = map[[relayRingIDLen]byte]*relayOpenEntry{}
)

// relayOpenPut keeps e for callID, replacing any entry already there. Its expiry runs through goSafe (a raw
// time.AfterFunc has no recover) and removes only this entry: an older entry's expiry never removes a later entry for
// the same call id. A replaced or dropped entry's expiry goroutine ends at once.
func relayOpenPut(callID [relayRingIDLen]byte, e *relayOpenEntry) {
	e.stop = make(chan struct{})
	t := time.NewTimer(relayOpenTTL)
	relayOpenMu.Lock()
	relayOpenRemoveLocked(callID)
	relayOpenTable[callID] = e
	relayOpenMu.Unlock()
	goSafe("relay-open expiry", func() {
		defer t.Stop()
		select {
		case <-t.C:
			relayOpenMu.Lock()
			defer relayOpenMu.Unlock()
			if relayOpenTable[callID] == e {
				delete(relayOpenTable, callID)
			}
		case <-e.stop:
		}
	})
}

// relayOpenDrop removes the entry for callID, if there is one.
func relayOpenDrop(callID [relayRingIDLen]byte) {
	relayOpenMu.Lock()
	defer relayOpenMu.Unlock()
	relayOpenRemoveLocked(callID)
}

// relayOpenRemoveLocked removes the entry for callID and ends its expiry goroutine. The caller holds relayOpenMu. An
// entry leaves the table once, so its stop channel is closed at most once.
func relayOpenRemoveLocked(callID [relayRingIDLen]byte) {
	if old := relayOpenTable[callID]; old != nil {
		delete(relayOpenTable, callID)
		close(old.stop)
	}
}

// relayOpenMatch is the index of the first relay entry whose device key authenticates hs1 under prologue, and that
// entry's responder after message 1. -1 when none does. An entry with a bad key is skipped.
func relayOpenMatch(rs *relaySealed, priv, prologue, hs1 []byte) (int, *relayNoiseHandshake) {
	for i, s := range rs.Sims {
		dev := key32(s.Dev)
		if dev == nil {
			continue
		}
		hs, err := newRelayNoiseHandshake(false, priv, dev, prologue, relayNoiseFreshEphemeral)
		if err != nil {
			continue
		}
		if _, err := hs.readMessage1(hs1); err != nil {
			continue
		}
		return i, hs
	}
	return -1, nil
}

// handleRelayOpen answers "RELAY-OPEN\n<base64 of one sealed ring>\n" (phone B). Replies:
//
//	OK ring <call id hex> <rendezvous id hex> <time ms> <label b64> <number b64>
//	OK cancel <call id hex>
//	ERR-OFF | ERR | ERR-NOSESSION | DENIED | ERR-NOTSTORED | ERR-NOPAIR | ERR-NOTRING | ERR-NOMATCH
//
// ERR-OFF is the flag off (relay_flag.go): it comes after the argument line is read and before anything else. ERR is
// an argument that did not arrive, is not base64 or is not exactly relayRingSealedSize bytes, or a vault that does not
// read. ERR-NOTRING is one class for every way the ring does not open or decode: it never says which step failed. The
// label is the matched vault entry's (phone A's label in the ring is display text and may be stale), the ring's only
// when the entry's is empty.
func handleRelayOpen(conn net.Conn, r *bufio.Reader, dest, base string) {
	const verb = "relay-open"
	arg, ok := relayArg(r)
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	if !ok {
		relayReply(conn, verb, "refused: an argument did not arrive", "ERR\n")
		return
	}
	sealed, err := base64.StdEncoding.DecodeString(arg)
	if err != nil || len(sealed) != relayRingSealedSize {
		relayReply(conn, verb, "refused: not a sealed ring", "ERR\n")
		return
	}
	nm, ps, ok := relaySession(conn, dest, verb)
	if !ok {
		return
	}
	loadFido2HmacEnv(dest) // 2FA vault opens via the cached key hmac, as RELAY-STATUS
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	var rs *relaySealed
	err = daemonVaultErr(func() error {
		var err error
		rs, err = relayReadVault(base, nm, ps, seFromSession(dest))
		return err
	})
	if err != nil {
		relayReply(conn, verb, "failed", "ERR\n")
		return
	}
	if rs == nil || len(rs.Sims) == 0 {
		relayReply(conn, verb, "no pairing", "ERR-NOPAIR\n")
		return
	}
	priv := key32(rs.Priv)
	plain, err := relayRingOpen(priv, sealed)
	if err != nil {
		relayReply(conn, verb, "not a ring", "ERR-NOTRING\n")
		return
	}
	m, err := relayRingDecode(plain)
	if err != nil {
		relayReply(conn, verb, "not a ring", "ERR-NOTRING\n")
		return
	}
	var callID, rvID [relayRingIDLen]byte
	copy(callID[:], m.CallID)
	copy(rvID[:], m.Rendezvous)
	if m.Kind == relayRingKindCancel {
		relayOpenDrop(callID)
		relaySigCancelB(callID) // R5b: a won session stays
		relayReply(conn, verb, "cancel", "OK cancel "+hex.EncodeToString(callID[:])+"\n")
		return
	}
	i, hs := relayOpenMatch(rs, priv, relayNoisePrologue(callID, rvID), m.HS1)
	if i < 0 {
		relayReply(conn, verb, "no match", "ERR-NOMATCH\n")
		return
	}
	label := rs.Sims[i].Label
	if label == "" {
		label = m.Label
	}
	e := &relayOpenEntry{hs: hs, hs1Sum: sha256.Sum256(m.HS1), entry: i, ref: profileRefV2(nm, ps),
		prologue: relayNoisePrologue(callID, rvID)}
	copy(e.relayPriv[:], priv)
	copy(e.devPub[:], key32(rs.Sims[i].Dev))
	relayOpenPut(callID, e)
	relaySigStartB(callID, rvID) // R5b: takes the entry out and joins the rendezvous as phone B
	relayReply(conn, verb, "ring", "OK ring "+hex.EncodeToString(callID[:])+" "+hex.EncodeToString(rvID[:])+" "+
		strconv.FormatUint(m.TimeMs, 10)+" "+base64.StdEncoding.EncodeToString([]byte(label))+" "+
		base64.StdEncoding.EncodeToString([]byte(m.Number))+"\n")
}
