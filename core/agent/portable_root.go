package main

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"io"

	"golang.org/x/crypto/hkdf"
)

// Portable Keystore keys, slice 1 (NWP-20261223-09): the key-root envelope in the vault.
//
// Design of record: docs/portable-keys.md §7.1 and §7.7 row 1. Decisions: docs/product-decisions.md 2026-11-24
// (a per-profile choice, off by default, a security key recommended but not required) and 2026-12-02 (the build
// design's twelve answers; 10, 11, 13, 14 and 16 bind this file).
//
// The key-root is 32 random bytes per profile. The vault holds it only sealed:
//   - without a security key, ONE DK-only envelope (portRoot.DK), under HKDF(DK, "nowhere-portroot-dk-v1");
//   - with security keys, ONE RECORD PER KEY (portRoot.Keys) and NO DK-only envelope, each under
//     HKDF(DK || that key's hmac-secret output, "nowhere-portroot-fido2-v1"). A DK-only envelope beside a record
//     would let the passphrase alone open the keys, which the 2026-11-24 decision forbids.
//
// Neither key mixes the passphrase, so a passphrase change or a recovery (both keep the DK) leaves every
// envelope openable (answer 11). A record keeps its own CredID, Salt, UV, Added, Label and Transport, so it does
// not depend on a fido2 login slot: a recovery and a passphrase change made without the key both drop that slot,
// and the key still opens its record (answers 10 and 16). Those six values are public and stay in the clear; the
// head's Sig covers them, the AEAD does not. So portRootOpen assumes a caller that verified the head, as every
// vault reader does.
//
// Nothing here signs the head, writes the store or logs: the caller signs and publishes, as for Relay. The verbs in
// portable_verbs.go (NWP-20261227-23) are the callers; nothing calls those yet, and the chooser's switch cannot turn on
// before both editions ship the keystore2 revision (answer 7).

const (
	portRootVersion   = 1
	portRootLen       = 32
	portRootInfoDK    = "nowhere-portroot-dk-v1"
	portRootInfoFido2 = "nowhere-portroot-fido2-v1" // NOT kekFido2's "nowhere-fido2-kek-v1": one label opens one thing
	portRootADLabel   = "nowhere-portroot"
)

// portRoot is the vault's port_root field. V is the envelope version (1). Gen is the key-root generation, 1 for
// a new root; it is part of every envelope's associated data. On is the per-profile switch; off keeps every
// envelope (answer 6 (a)). DK is the DK-only envelope, present only while Keys is empty.
type portRoot struct {
	V    int           `json:"v"`
	Gen  uint64        `json:"gen"`
	On   bool          `json:"on,omitempty"`
	DK   string        `json:"dk,omitempty"`
	Keys []portRootKey `json:"keys,omitempty"`
}

// portRootKey is one security key's envelope record. Every field but Wrapped is copied from the enrolment, in the
// clear: the head's Sig covers them.
type portRootKey struct {
	CredID    string `json:"cred_id"`
	Salt      string `json:"salt"`
	UV        bool   `json:"uv,omitempty"`
	Added     int64  `json:"added,omitempty"`
	Label     string `json:"label,omitempty"`
	Transport string `json:"transport,omitempty"`
	Wrapped   string `json:"wrapped"`
}

// portRootKeyIn is a security key to seal for: the enrolment metadata and its hmac-secret output.
type portRootKeyIn struct {
	Info fido2SlotInfo
	HMAC []byte
}

// portRootLogin is the assertion this sign-in already made, so a matching record opens with no second touch.
type portRootLogin struct {
	CredID, Salt string
	HMAC         []byte
}

var (
	errPortRootNone  = errors.New("the vault holds no portable key root")
	errPortRootNoKey = errors.New("no security key opened the portable key root")
	errPortRootOpen  = errors.New("a portable key root envelope did not authenticate")
)

func portRootKDF(ikm []byte, info string) []byte {
	r := hkdf.New(sha256.New, ikm, nil, []byte(info))
	out := make([]byte, 32)
	if _, err := io.ReadFull(r, out); err != nil {
		panic(err) // hkdf over a fixed reader never short-reads 32 bytes
	}
	return out
}

// portRootKeyDK is the DK-only envelope key. It takes the DK and nothing else (no passphrase KEK).
func portRootKeyDK(dk []byte) []byte {
	return portRootKDF(dk, portRootInfoDK)
}

// portRootKeyFido2 is a record's key: DK || hmac-secret output, under its own label.
func portRootKeyFido2(dk, h []byte) []byte {
	ikm := make([]byte, 0, len(dk)+len(h))
	ikm = append(ikm, dk...)
	ikm = append(ikm, h...)
	return portRootKDF(ikm, portRootInfoFido2)
}

// portRootAD is "nowhere-portroot" || V byte || RecoveryRef || Gen (8 bytes big-endian): the envelope is bound to
// this profile (RecoveryRef is f(name, entropy), unchanged by a credential change) and to its generation.
func portRootAD(ver int, rref string, gen uint64) []byte {
	ad := make([]byte, 0, len(portRootADLabel)+1+len(rref)+8)
	ad = append(ad, portRootADLabel...)
	ad = append(ad, byte(ver))
	ad = append(ad, rref...)
	ad = binary.BigEndian.AppendUint64(ad, gen)
	return ad
}

// portRootWrap seals root under key with AES-256-GCM and a random nonce: base64(nonce || ciphertext || tag).
func portRootWrap(key, root, ad []byte) (string, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return "", err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return "", err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return "", err
	}
	return base64.StdEncoding.EncodeToString(gcm.Seal(nonce, nonce, root, ad)), nil
}

func portRootUnwrap(key []byte, wrapped string, ad []byte) ([]byte, error) {
	ct, err := base64.StdEncoding.DecodeString(wrapped)
	if err != nil {
		return nil, errPortRootOpen
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, errPortRootOpen
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, errPortRootOpen
	}
	ns := gcm.NonceSize()
	if len(ct) < ns+gcm.Overhead() {
		return nil, errPortRootOpen
	}
	root, err := gcm.Open(nil, ct[:ns], ct[ns:], ad)
	if err != nil || len(root) != portRootLen {
		return nil, errPortRootOpen
	}
	return root, nil
}

// portRootMake makes a new key-root: 32 random bytes, generation 1.
func portRootMake() ([]byte, uint64, error) {
	root := make([]byte, portRootLen)
	if _, err := rand.Read(root); err != nil {
		return nil, 0, err
	}
	return root, 1, nil
}

func portRootCheckArgs(v *vault, dk, root []byte) error {
	if v == nil {
		return errors.New("portable key root: no vault")
	}
	if v.RecoveryRef == "" {
		return errors.New("portable key root: the vault has no recovery ref to bind the envelope to")
	}
	if len(dk) != 32 {
		return errors.New("portable key root: the DK is not 32 bytes")
	}
	if len(root) != portRootLen {
		return errors.New("portable key root: the key-root is not 32 bytes")
	}
	return nil
}

func portRootRecord(dk, root []byte, ad []byte, in portRootKeyIn) (portRootKey, error) {
	if in.Info.CredID == "" || in.Info.Salt == "" {
		return portRootKey{}, errors.New("portable key root: a security key without a credential id or salt")
	}
	if len(in.HMAC) != fido2HMACLen {
		return portRootKey{}, errors.New("portable key root: the hmac-secret output is not 32 bytes")
	}
	w, err := portRootWrap(portRootKeyFido2(dk, in.HMAC), root, ad)
	if err != nil {
		return portRootKey{}, err
	}
	return portRootKey{CredID: in.Info.CredID, Salt: in.Info.Salt, UV: in.Info.UV, Added: in.Info.Added,
		Label: in.Info.Label, Transport: in.Info.Transport, Wrapped: w}, nil
}

// portRootSeal writes a whole new envelope for root at generation gen: with no keys, the DK-only envelope and no
// records; with keys, one record each and NO DK-only envelope. It keeps an existing On (a new field starts off).
// Nothing is changed on an error. It does not sign the head.
func portRootSeal(v *vault, dk, root []byte, gen uint64, keys []portRootKeyIn) error {
	if err := portRootCheckArgs(v, dk, root); err != nil {
		return err
	}
	if gen == 0 {
		return errors.New("portable key root: generation 0")
	}
	np := portRoot{V: portRootVersion, Gen: gen}
	if v.PortRoot != nil {
		np.On = v.PortRoot.On
	}
	ad := portRootAD(np.V, v.RecoveryRef, gen)
	seen := map[string]bool{}
	for _, in := range keys {
		if seen[in.Info.CredID] {
			return errors.New("portable key root: the same security key twice")
		}
		seen[in.Info.CredID] = true
		rec, err := portRootRecord(dk, root, ad, in)
		if err != nil {
			return err
		}
		np.Keys = append(np.Keys, rec)
	}
	if len(np.Keys) == 0 {
		w, err := portRootWrap(portRootKeyDK(dk), root, ad)
		if err != nil {
			return err
		}
		np.DK = w
	}
	v.PortRoot = &np
	return nil
}

// portRootCopy returns a copy the caller may change: carryForward shares the pointer between two vaults.
func portRootCopy(p *portRoot) portRoot {
	np := *p
	np.Keys = append([]portRootKey(nil), p.Keys...)
	return np
}

// portRootAddKey adds one security key's record for root, at the field's generation. The first record removes the
// DK-only envelope. Answer 16 (i): a new login enrolment calls it in a session that holds the key-root (a later
// slice). Nothing is changed on an error. It does not sign the head.
func portRootAddKey(v *vault, dk, root []byte, in portRootKeyIn) error {
	if err := portRootCheckArgs(v, dk, root); err != nil {
		return err
	}
	if v.PortRoot == nil {
		return errPortRootNone
	}
	np := portRootCopy(v.PortRoot)
	for _, k := range np.Keys {
		if k.CredID == in.Info.CredID {
			return errors.New("portable key root: that security key already has a record")
		}
	}
	rec, err := portRootRecord(dk, root, portRootAD(np.V, v.RecoveryRef, np.Gen), in)
	if err != nil {
		return err
	}
	np.Keys = append(np.Keys, rec)
	np.DK = "" // while a security key is enrolled, the vault holds no DK-only envelope
	v.PortRoot = &np
	return nil
}

// portRootRemoveKey removes the record of credID. Removing the last one writes the DK-only envelope again (§7.1: a
// profile without a security key may keep the switch on). Nothing is changed on an error. It does not sign the head.
func portRootRemoveKey(v *vault, dk, root []byte, credID string) error {
	if err := portRootCheckArgs(v, dk, root); err != nil {
		return err
	}
	if v.PortRoot == nil {
		return errPortRootNone
	}
	np := portRootCopy(v.PortRoot)
	kept := np.Keys[:0]
	found := false
	for _, k := range np.Keys {
		if k.CredID == credID {
			found = true
			continue
		}
		kept = append(kept, k)
	}
	if !found {
		return errors.New("portable key root: no record for that security key")
	}
	np.Keys = kept
	if len(np.Keys) == 0 {
		np.Keys = nil
		w, err := portRootWrap(portRootKeyDK(dk), root, portRootAD(np.V, v.RecoveryRef, np.Gen))
		if err != nil {
			return err
		}
		np.DK = w
	}
	v.PortRoot = &np
	return nil
}

// portRootSetOn sets the per-profile switch. Off keeps every envelope (answer 6 (a)). It does not sign the head.
func portRootSetOn(v *vault, on bool) error {
	if v == nil || v.PortRoot == nil {
		return errPortRootNone
	}
	np := portRootCopy(v.PortRoot)
	np.On = on
	v.PortRoot = &np
	return nil
}

// portRootDiscard removes the field: the apps sign out and make new keys (answer 10 (b), offered at a recovery).
// It does not sign the head.
func portRootDiscard(v *vault) {
	if v != nil {
		v.PortRoot = nil
	}
}

// portRootOpen returns the key-root and its generation. A DK-only envelope opens with the DK. Otherwise a record
// whose CredID AND Salt equal login's opens with login.HMAC, with no second touch; failing that, each record is
// asserted through fido2KeyAssertFn with ITS OWN CredID, Salt and UV, under assertAnySlot's rules: a dead USB link
// or no key on the port ends the attempt, any other assertion error tries the next record.
//
// No field: errPortRootNone. No key answered: an error that is errPortRootNoKey (and wraps the transport cause), and
// no root -- no portable keys this session, and nothing here makes a replacement (answers 10 and 14). An envelope
// that does not authenticate: errPortRootOpen, never errPortRootNoKey.
//
// ⚠ It assumes the caller verified the head (verifyVault). The AEAD binds V, the profile and Gen; the clear record
// metadata (UV among it) is bound by the head's Sig alone.
func portRootOpen(v *vault, dk []byte, login *portRootLogin) ([]byte, uint64, error) {
	if v == nil || v.PortRoot == nil {
		return nil, 0, errPortRootNone
	}
	p := v.PortRoot
	if p.V != portRootVersion {
		return nil, 0, fmt.Errorf("portable key root: envelope version %d is not supported", p.V)
	}
	if v.RecoveryRef == "" || len(dk) != 32 {
		return nil, 0, errPortRootOpen
	}
	ad := portRootAD(p.V, v.RecoveryRef, p.Gen)
	if len(p.Keys) == 0 {
		if p.DK == "" {
			return nil, 0, errPortRootNone
		}
		root, err := portRootUnwrap(portRootKeyDK(dk), p.DK, ad)
		if err != nil {
			return nil, 0, err
		}
		return root, p.Gen, nil
	}
	if p.DK != "" {
		// A DK-only envelope beside a record is a state no writer here makes; refuse rather than let it answer.
		return nil, 0, errPortRootOpen
	}
	if login != nil && len(login.HMAC) == fido2HMACLen {
		for _, k := range p.Keys {
			if k.CredID == login.CredID && k.Salt == login.Salt {
				root, err := portRootUnwrap(portRootKeyFido2(dk, login.HMAC), k.Wrapped, ad)
				if err != nil {
					return nil, 0, err
				}
				return root, p.Gen, nil
			}
		}
	}
	var lastErr error
	for _, k := range p.Keys {
		credID, e1 := base64.StdEncoding.DecodeString(k.CredID)
		salt, e2 := base64.StdEncoding.DecodeString(k.Salt)
		if e1 != nil || e2 != nil {
			continue
		}
		h, err := fido2KeyAssertFn(credID, salt, k.UV) // the record's own uv
		if err != nil {
			var le *hidLinkError
			if errors.As(err, &le) || errors.Is(err, errNoFidoHidraw) {
				return nil, 0, fmt.Errorf("%w: %w", errPortRootNoKey, err)
			}
			lastErr = err
			continue
		}
		root, uerr := portRootUnwrap(portRootKeyFido2(dk, h), k.Wrapped, ad)
		if uerr != nil {
			return nil, 0, uerr
		}
		return root, p.Gen, nil
	}
	if lastErr != nil {
		return nil, 0, fmt.Errorf("%w: %w", errPortRootNoKey, lastErr)
	}
	return nil, 0, errPortRootNoKey
}
