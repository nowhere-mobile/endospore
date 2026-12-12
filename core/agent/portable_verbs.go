package main

import (
	"bufio"
	"crypto/subtle"
	"errors"
	"fmt"
	"net"
	"os"
	"strings"
	"time"
)

// Portable Keystore keys, the agent verbs (NWP-20261227-23) over slice 1's envelope (portable_root.go).
//
// Design of record: docs/portable-keys.md §7.1. Decisions: docs/product-decisions.md 2026-11-24 and 2026-12-02
// (answers 6 (a), 11 and 16 bind this file).
//
//	PORTABLE-KEYS-STATUS\n         -> ON | OFF | NONE | ERR-NOSESSION | ERR-NOTSTORED | ERR
//	PORTABLE-KEYS-SET\n<on|off>\n  -> OK | ERR-NEEDKEY | ERR-ARG | ERR-NOSESSION | ERR-NOTSTORED | ERR
//
// SET edits the head it re-reads inside ONE capWrite bracket, as setStoredPIN does (NWP-20261009-07):
//   - off with no field: OK, nothing published. Off with a field: the switch off, every envelope kept (answer 6 (a)).
//   - on with a field: the switch on. No key-root is opened or remade (answer 11).
//   - on with no field: a new key-root, sealed with one record per enrolled security key, each from THIS session's
//     cached assertion, and no DK-only envelope (§7.1); with no key enrolled, the DK-only envelope. An enrolled key
//     whose assertion this session does not hold answers ERR-NEEDKEY and publishes nothing (multi-key turn-on is a
//     later slice).
//
// A request that would leave the switch where it is publishes nothing. Neither verb is gate-only: the roamed session's
// Settings calls them. The chooser's Portable app keys page calls them (NWP-20261228-18); turning ON stays held by
// PortableKeys.BOTH_EDITIONS_SHIP.
// The log lines carry the verb, the reply and on/off only: no profile name, no key material.

// errPortKeysNeedKey is an enrolled security key whose assertion this session does not hold.
var errPortKeysNeedKey = errors.New("portable keys: an enrolled security key has no assertion in this session")

// portKeysSession is the session gate of both verbs, SET-PIN's: a live session and a stored profile. It answers the
// refusal itself and returns ok=false.
func portKeysSession(conn net.Conn, dest, verb string) (nm, ps string, ok bool) {
	nm, ps, _ = readRoamSession(dest)
	if nm == "" {
		portKeysReply(conn, verb, "ERR-NOSESSION")
		return "", "", false
	}
	if isLocalSession(dest) || isOfflineSession(dest) {
		portKeysReply(conn, verb, "ERR-NOTSTORED") // the switch lives in the store head: a stored profile only
		return "", "", false
	}
	return nm, ps, true
}

// portKeysReply logs one line, the verb and the reply, and answers it.
func portKeysReply(conn net.Conn, verb, reply string) {
	fmt.Fprintf(os.Stderr, "[logind] %s: %s\n", verb, reply)
	fmt.Fprint(conn, reply+"\n")
}

// handlePortableKeysStatus answers "PORTABLE-KEYS-STATUS\n": the profile's switch, read from its verified head.
func handlePortableKeysStatus(conn net.Conn, dest, base string) {
	const verb = "portable-keys-status"
	nm, ps, ok := portKeysSession(conn, dest, verb)
	if !ok {
		return
	}
	loadFido2HmacEnv(dest) // a key-enrolled vault opens via the cached key hmac (self-heal a restarted daemon)
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	var p *portRoot
	if err := daemonVaultErr(func() error {
		var err error
		p, err = portKeysRead(base, nm, ps, seFromSession(dest))
		return err
	}); err != nil {
		portKeysReply(conn, verb, "ERR")
		return
	}
	switch {
	case p == nil:
		portKeysReply(conn, verb, "NONE")
	case p.On:
		portKeysReply(conn, verb, "ON")
	default:
		portKeysReply(conn, verb, "OFF")
	}
}

// portKeysRead returns the profile's port_root field (nil: none) from a head whose DK opens and whose signature,
// when it has one, verifies. It writes nothing.
func portKeysRead(base, name, pass string, se []byte) (*portRoot, error) {
	hd, v, isV := readVaultHead(base, name, pass)
	if hd.val == "" || !isV || v == nil {
		return nil, errors.New("portable keys: no vault")
	}
	dk := openVaultDKSE(v, name, pass, se)
	if dk == nil {
		return nil, errors.New("portable keys: no slot opens")
	}
	if v.Sig != "" && !verifyVault(v, dk) {
		return nil, errors.New("portable keys: the head does not verify")
	}
	return v.PortRoot, nil
}

// handlePortableKeysSet answers "PORTABLE-KEYS-SET\n<on|off>\n". The line counts only with its LF (SET-PIN's rule,
// NWP-20261129-47), and both refusals of the line come before any read.
func handlePortableKeysSet(conn net.Conn, r *bufio.Reader, dest, base string) {
	const verb = "portable-keys-set"
	l, err := r.ReadString('\n')
	if err != nil {
		portKeysReply(conn, verb, "ERR") // the line did not arrive; nothing of it is logged
		return
	}
	var on bool
	switch strings.TrimRight(l, "\r\n") {
	case "on":
		on = true
	case "off":
	default:
		portKeysReply(conn, verb, "ERR-ARG") // nothing of the line is logged
		return
	}
	state := map[bool]string{true: "on", false: "off"}[on]
	nm, ps, ok := portKeysSession(conn, dest, verb+" "+state)
	if !ok {
		return
	}
	loadFido2HmacEnv(dest) // this session's cached assertion: the vault's fido2 rung, and the records' hmac
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	err = daemonVaultErr(func() error { return portKeysSet(base, nm, ps, seFromSession(dest), on, fido2HMAC()) })
	switch {
	case err == nil:
		portKeysReply(conn, verb+" "+state, "OK")
	case errors.Is(err, errPortKeysNeedKey):
		portKeysReply(conn, verb+" "+state, "ERR-NEEDKEY")
	default:
		portKeysReply(conn, verb+" "+state, "ERR")
	}
}

// portKeysSet sets the profile's switch in ONE capWrite bracket, on the head re-read inside it (setStoredPIN's
// shape). h is this session's cached assertion (nil: none). An edit error, or an edit that changes nothing, aborts
// the bracket and publishes nothing.
func portKeysSet(base, name, pass string, se []byte, on bool, h []byte) error {
	hd, v, isV := readVaultHead(base, name, pass) // to open the DK: the edit itself re-reads inside the bracket
	if hd.val == "" || !isV || v == nil {
		return errors.New("portable keys: no vault")
	}
	dk := openVaultDKSE(v, name, pass, se)
	if dk == nil {
		return errors.New("portable keys: no slot opens")
	}
	passKEK := deriveKey(name, pass)
	var perr error
	if capWrite(name, pass, dk, func() {
		cur, err := capReadVaultForEdit(base, "portable keys", name, pass, dk, v.Sig != "")
		changed := false
		if err == nil {
			changed, err = portKeysApply(cur, dk, passKEK, h, on)
		}
		if err != nil || !changed {
			perr = err
			capAbort()
			return
		}
		cur.Version++
		signVault(cur, dk)
		vh := postBlob(base, serializeVault(cur))
		putHead(base, name, pass, vh)
		if cur.RecoveryRef != "" {
			putRef(base, cur.RecoveryRef, vh)
		}
	}).Refused() {
		return errors.New("portable keys: refused at publish")
	}
	return perr
}

// portKeysApply edits cur's switch. It reports whether cur changed; it does not sign the head.
func portKeysApply(cur *vault, dk, passKEK, h []byte, on bool) (bool, error) {
	if cur.PortRoot == nil {
		if !on {
			return false, nil // off with no field: nothing to keep, nothing to publish
		}
		keys, err := portKeysSessionRecords(cur, dk, passKEK, h)
		if err != nil {
			return false, err
		}
		root, gen, err := portRootMake()
		if err != nil {
			return false, err
		}
		defer clear(root) // the plaintext key-root leaves this function only sealed
		if err := portRootSeal(cur, dk, root, gen, keys); err != nil {
			return false, err
		}
	} else if cur.PortRoot.On == on {
		return false, nil
	}
	if err := portRootSetOn(cur, on); err != nil {
		return false, err
	}
	return true, nil
}

// portKeysSessionRecords returns one record input per fido2 slot of v, each with this session's assertion h. An
// enrolled slot h does not open is errPortKeysNeedKey: a key-root sealed without that key's record would not open
// with it, and a DK-only envelope beside a record is what §7.1 forbids. No slot: none, so the seal writes the
// DK-only envelope.
func portKeysSessionRecords(v *vault, dk, passKEK, h []byte) ([]portRootKeyIn, error) {
	var keys []portRootKeyIn
	for _, s := range v.Slots {
		if s.Kind != "fido2" {
			continue
		}
		if !fido2SlotOpensWith(s, passKEK, h, dk) {
			return nil, errPortKeysNeedKey
		}
		keys = append(keys, portRootKeyIn{Info: fido2SlotInfo{CredID: s.CredID, Salt: s.Salt, UV: s.UV,
			Added: s.Added, Label: s.Label, Transport: s.Transport}, HMAC: h})
	}
	return keys, nil
}

// fido2SlotOpensWith reports whether h is THIS slot's assertion: kekFido2(passKEK, h) unwraps the slot's Wrapped to
// dk, as fido2DKWith tries each slot, but for the one slot given -- so another slot's success never vouches for it.
func fido2SlotOpensWith(s keyslot, passKEK, h, dk []byte) bool {
	if s.Kind != "fido2" || len(h) != fido2HMACLen {
		return false
	}
	got, ok := unwrap(kekFido2(passKEK, h), s.Wrapped)
	return ok && subtle.ConstantTimeCompare(got, dk) == 1
}
