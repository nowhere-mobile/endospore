package main

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"time"
	"unicode/utf8"

	"golang.org/x/crypto/hkdf"
)

// NWP-20261217-12 -- call relay R4, the agent half without the verb (docs/call-relay.md 4.2, 4.3, 8, section 14 R4).
//
// Three pieces phone A needs to ring phone B, and nothing that calls them yet (the RELAY-RING verb and the call-control
// hand-off are the next slice):
//
//   - THE RING: one fixed 512-byte plaintext (relayRingEncode / relayRingDecode) for a ring and for its cancel, sealed
//     to the profile's PUBLIC relay key (relayRingSeal / relayRingOpen) into a fixed 572-byte body, so neither its
//     length nor its kind says anything to the gateway. It names no SIM: phone B finds its pairing by trying the device
//     keys of its vault's relay entries against hs1, phone A's first handshake message, which authenticates the pair.
//   - THE RULES (relayRingTargets): docs/call-relay.md 8 as one fixed class per refusal, in a fixed order. It reads
//     bindings.conf and relay-pairs and writes nothing.
//   - THE PUSH (relayRingPush): one POST of the sealed body to the pairing's endpoint with TTL 0, no redirect, and the
//     pairing dropped when the endpoint answers gone (docs/call-relay.md 6.2).
//
// Nothing here logs a number, label, ICCID, SIM tag, profile ref, endpoint or response body: the one log line is the
// push's class.

const (
	relayRingSize       = 512 // the plaintext of every ring and cancel
	relayRingSealedSize = x25519KeyLen + telNonceLen + relayRingSize + 16
	relayRingVersion    = 1
	relayRingKindRing   = 1
	relayRingKindCancel = 2
	relayRingIDLen      = 16 // the call id and the rendezvous id, 128 random bits each
	relayRingNumberMax  = 64 // the caller's number, refused above this
	relayRingLabelMax   = 64 // the SIM's label, cut to this at a rune boundary
	relayRingHS1Max     = 96 // phone A's first handshake message, opaque here, refused above this
	relayRingHeaderLen  = 2 + 2*relayRingIDLen + 8
)

// relayRingInfo is the HKDF info of the ring seal. It is NOT telSealInfo: a telephony item and a ring never open as
// each other.
const relayRingInfo = "nowhere-relay-ring-v1"

// relayRingMessage is one ring or cancel. A cancel carries the two ids and the time, and empty fields.
type relayRingMessage struct {
	Kind       byte   // relayRingKindRing or relayRingKindCancel
	CallID     []byte // 16 random bytes
	Rendezvous []byte // 16 random bytes
	TimeMs     uint64 // phone A's wall time in ms
	Number     string // the caller's number, at most relayRingNumberMax bytes, may be empty
	Label      string // the SIM's label, cut to relayRingLabelMax bytes by relayRingEncode
	HS1        []byte // phone A's first handshake message, at most relayRingHS1Max bytes
}

var (
	errRelayRingShape  = errors.New("relay-ring: not a ring of this version")
	errRelayRingField  = errors.New("relay-ring: a field is over its cap")
	errRelayRingSealed = errors.New("relay-ring: the sealed ring does not open")
)

// relayRingCutLabel is the label as valid UTF-8 cut at a rune boundary to at most relayRingLabelMax bytes. It never
// refuses: bindings.go puts no cap on an owner-set label, and a long label must not stop the ring.
func relayRingCutLabel(s string) string {
	s = string(bytes.ToValidUTF8([]byte(s), []byte("�")))
	if len(s) <= relayRingLabelMax {
		return s
	}
	n := relayRingLabelMax
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

// relayRingEncode is m as exactly relayRingSize bytes: version, kind, call id, rendezvous id, the time big-endian, then
// the number, the label and hs1, each after one length byte, then zero padding. A number or hs1 over its cap, an id
// that is not 16 bytes, an unknown kind or a cancel with a field is refused; nothing is truncated but the label.
func relayRingEncode(m relayRingMessage) ([]byte, error) {
	if m.Kind != relayRingKindRing && m.Kind != relayRingKindCancel {
		return nil, errRelayRingShape
	}
	if len(m.CallID) != relayRingIDLen || len(m.Rendezvous) != relayRingIDLen {
		return nil, errRelayRingShape
	}
	if len(m.Number) > relayRingNumberMax || len(m.HS1) > relayRingHS1Max {
		return nil, errRelayRingField
	}
	label := relayRingCutLabel(m.Label)
	if m.Kind == relayRingKindCancel && (m.Number != "" || label != "" || len(m.HS1) != 0) {
		return nil, errRelayRingShape
	}
	buf := make([]byte, relayRingSize)
	buf[0], buf[1] = relayRingVersion, m.Kind
	copy(buf[2:], m.CallID)
	copy(buf[2+relayRingIDLen:], m.Rendezvous)
	binary.BigEndian.PutUint64(buf[2+2*relayRingIDLen:], m.TimeMs)
	off := relayRingHeaderLen
	for _, f := range [][]byte{[]byte(m.Number), []byte(label), m.HS1} {
		buf[off] = byte(len(f))
		off++
		off += copy(buf[off:], f)
	}
	return buf, nil
}

// relayRingDecode reverses relayRingEncode. It refuses a wrong length, an unknown version or kind, a field over its cap
// or past the end, a label that is not UTF-8, a cancel with a field, and padding that is not all zero.
func relayRingDecode(b []byte) (relayRingMessage, error) {
	if len(b) != relayRingSize || b[0] != relayRingVersion {
		return relayRingMessage{}, errRelayRingShape
	}
	m := relayRingMessage{Kind: b[1]}
	if m.Kind != relayRingKindRing && m.Kind != relayRingKindCancel {
		return relayRingMessage{}, errRelayRingShape
	}
	m.CallID = append([]byte(nil), b[2:2+relayRingIDLen]...)
	m.Rendezvous = append([]byte(nil), b[2+relayRingIDLen:2+2*relayRingIDLen]...)
	m.TimeMs = binary.BigEndian.Uint64(b[2+2*relayRingIDLen:])
	off := relayRingHeaderLen
	var fields [3][]byte
	for i, limit := range [3]int{relayRingNumberMax, relayRingLabelMax, relayRingHS1Max} {
		n := int(b[off])
		off++
		if n > limit || off+n > len(b) {
			return relayRingMessage{}, errRelayRingShape
		}
		fields[i] = append([]byte(nil), b[off:off+n]...)
		off += n
	}
	for _, c := range b[off:] {
		if c != 0 {
			return relayRingMessage{}, errRelayRingShape
		}
	}
	if !utf8.Valid(fields[1]) {
		return relayRingMessage{}, errRelayRingShape
	}
	if m.Kind == relayRingKindCancel && (len(fields[0])+len(fields[1])+len(fields[2])) != 0 {
		return relayRingMessage{}, errRelayRingShape
	}
	m.Number, m.Label = string(fields[0]), string(fields[1])
	if len(fields[2]) > 0 {
		m.HS1 = fields[2]
	}
	return m, nil
}

// relayRingKey is telSealKey's derivation under relayRingInfo: HKDF-SHA256 over the shared secret, salted with both
// public keys (ephemeral, then recipient).
func relayRingKey(shared, ephPub, recipientPub []byte) ([]byte, error) {
	salt := make([]byte, 0, len(ephPub)+len(recipientPub))
	salt = append(salt, ephPub...)
	salt = append(salt, recipientPub...)
	key := make([]byte, 32)
	if _, err := io.ReadFull(hkdf.New(sha256.New, shared, salt, []byte(relayRingInfo)), key); err != nil {
		return nil, err
	}
	return key, nil
}

// relayRingGCM is the AES-256-GCM of a key.
func relayRingGCM(key []byte) (cipher.AEAD, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

// relayRingSeal seals one encoded ring or cancel to a profile's relay public key (base64 raw X25519) as sealToProfile
// does, under its own HKDF info: ephemeralPub(32) || nonce(12) || AES-256-GCM(plain)||tag(16), the ephemeral public key
// bound as the additional data. The output is raw bytes, always relayRingSealedSize long. Only a relayRingSize plain is
// sealed.
func relayRingSeal(pubB64 string, plain []byte) ([]byte, error) {
	if len(plain) != relayRingSize {
		return nil, errRelayRingShape
	}
	pubRaw, err := base64.StdEncoding.DecodeString(pubB64)
	if err != nil {
		return nil, err
	}
	pub, err := ecdh.X25519().NewPublicKey(pubRaw)
	if err != nil {
		return nil, err
	}
	eph, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return nil, err
	}
	ephPub := eph.PublicKey().Bytes()
	shared, err := eph.ECDH(pub)
	if err != nil {
		return nil, err
	}
	key, err := relayRingKey(shared, ephPub, pubRaw)
	if err != nil {
		return nil, err
	}
	gcm, err := relayRingGCM(key)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, telNonceLen)
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	out := make([]byte, 0, relayRingSealedSize)
	out = append(out, ephPub...)
	out = append(out, nonce...)
	return gcm.Seal(out, nonce, plain, ephPub), nil
}

// relayRingOpen reverses relayRingSeal with the profile's raw relay private key. It returns an error, never a panic, for
// a blob of the wrong size, a wrong key, a changed byte or a telephony-sealed blob.
func relayRingOpen(privRaw, sealed []byte) ([]byte, error) {
	if len(sealed) != relayRingSealedSize {
		return nil, errRelayRingSealed
	}
	ephPub := sealed[:x25519KeyLen]
	nonce := sealed[x25519KeyLen : x25519KeyLen+telNonceLen]
	priv, err := ecdh.X25519().NewPrivateKey(privRaw)
	if err != nil {
		return nil, errRelayRingSealed
	}
	ephKey, err := ecdh.X25519().NewPublicKey(ephPub)
	if err != nil {
		return nil, errRelayRingSealed
	}
	shared, err := priv.ECDH(ephKey)
	if err != nil {
		return nil, errRelayRingSealed
	}
	key, err := relayRingKey(shared, ephPub, priv.PublicKey().Bytes())
	if err != nil {
		return nil, errRelayRingSealed
	}
	gcm, err := relayRingGCM(key)
	if err != nil {
		return nil, errRelayRingSealed
	}
	plain, err := gcm.Open(nil, nonce, sealed[x25519KeyLen+telNonceLen:], ephPub)
	if err != nil {
		return nil, errRelayRingSealed
	}
	return plain, nil
}

// ---- the rules (docs/call-relay.md 8) ----

// relayRingState is what the later RELAY-RING verb knows about phone A that bindings.conf and relay-pairs do not.
type relayRingState struct {
	FrontUser       int    // the Android user in front; 0 = user 0 (the gate, owner mode, a cold-locked resume screen)
	FrontRef        string // the profile ref of the live session of FrontUser; "" when none is live there
	OwnSessionOK    bool   // relaying from inside an owner's own session is built (convergence slice 8, call-relay.md 11)
	OtherCallUp     bool   // a call is already up on phone A, local or relayed (8.4)
	EmergencyRecent bool   // the chooser's own emergency-callback static is inside its window (8.5)
}

// The classes of relayRingTargets, one per refusal, in the order they are tested, and the one that rings.
const (
	relayRingUnbound        = "unbound"
	relayRingGateOff        = "gate-off"
	relayRingEmergencyClass = "emergency"
	relayRingOtherCall      = "other-call"
	relayRingForeign        = "foreign-session"
	relayRingOwnSession     = "own-session"
	relayRingNoPair         = "no-pair"
	relayRingNoEndpoint     = "no-endpoint"
	relayRingRing           = "ring"
)

// relayRingEmergency reports whether a call now is inside the emergency-callback window: the chooser's static says so,
// or the login daemon's mark is younger than the window. A mark with an unreadable clock (0) or a clock that ran
// backwards counts as inside: the safe direction is that only phone A rings.
func relayRingEmergency(st relayRingState) bool {
	if st.EmergencyRecent {
		return true
	}
	at := emergencyMarkedAtMs.Load()
	if at == 0 {
		return false
	}
	now := emergencyNowMs()
	if now <= 0 {
		return true
	}
	return now-at < emergencyCallbackWindowMs
}

// relayRingTargets is the pairings a call to the SIM iccid rings, and the class of the decision: "ring" with every
// owner's backed record that has an endpoint (8.1: several owners, all of them), else one refusal class and no target.
// The visibility dial is not an input: a Private line still rings the owner's own phones (8.2). It reads bindings.conf
// and relay-pairs under telMu, so a caller must not hold telMu, and it writes nothing.
func relayRingTargets(iccid string, st relayRingState) (targets []relayPair, class string) {
	telMu.Lock()
	bs := readBindingsState()
	ps, _, perr := readRelayPairs()
	telMu.Unlock()

	want := normICCID(iccid)
	owners := map[string]bool{}
	gateOff := false
	if want != "" {
		for _, b := range bs.lines {
			if normICCID(b.ICCID) != want {
				continue
			}
			if b.RelayOff {
				gateOff = true
			}
			for _, o := range b.Owners {
				if o.ProfileRef != "" {
					owners[o.ProfileRef] = true
				}
			}
		}
	}
	if len(owners) == 0 {
		return nil, relayRingUnbound
	}
	if gateOff {
		return nil, relayRingGateOff
	}
	if relayRingEmergency(st) {
		return nil, relayRingEmergencyClass
	}
	if st.OtherCallUp {
		return nil, relayRingOtherCall
	}
	if st.FrontUser > 0 {
		if st.FrontRef == "" || !owners[st.FrontRef] {
			return nil, relayRingForeign
		}
		if !st.OwnSessionOK {
			return nil, relayRingOwnSession
		}
	}
	if perr != nil {
		return nil, relayRingNoPair
	}
	tag := simTag(iccid)
	backed := 0
	for _, p := range ps {
		if p.Tag != tag || !owners[p.Ref] || !relayBacked(p, bs.lines) {
			continue
		}
		backed++
		if p.Endpoint != "" {
			targets = append(targets, p)
		}
	}
	if backed == 0 {
		return nil, relayRingNoPair
	}
	if len(targets) == 0 {
		return nil, relayRingNoEndpoint
	}
	return targets, relayRingRing
}

// ---- the push (docs/call-relay.md 4.3) ----

const relayRingPushTimeout = 5 * time.Second

// relayRingClient sends the pushes. A var so tests replace it (an httptest TLS client); relayRingPush copies it and
// sets the timeout and the redirect refusal on the copy, so a replaced client keeps both.
var relayRingClient = &http.Client{Timeout: relayRingPushTimeout}

// relayRingNoRedirect stops at the first response: a ring never reaches a host the pairing did not name.
func relayRingNoRedirect(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }

// relayRingPost is one POST of sealed to p's endpoint: "sent" on 201, "gone" on 404, "failed" on anything else, a
// transport error, a redirect, an endpoint that is not storable or a body that is not one sealed ring included.
func relayRingPost(p relayPair, sealed []byte) string {
	if len(sealed) != relayRingSealedSize || p.Endpoint == "" || !relayEndpointOK(p.Endpoint) {
		return "failed"
	}
	if u, err := url.Parse(p.Endpoint); err != nil || u.Scheme != "https" || u.Host == "" {
		return "failed"
	}
	req, err := http.NewRequest(http.MethodPost, p.Endpoint, bytes.NewReader(sealed))
	if err != nil {
		return "failed"
	}
	req.Header.Set("TTL", "0") // a live stream now, never queued: a queued ring would ring after a later sign-in
	req.Header.Set("Content-Type", "application/octet-stream")
	c := *relayRingClient
	c.Timeout = relayRingPushTimeout
	c.CheckRedirect = relayRingNoRedirect
	resp, err := c.Do(req)
	if err != nil {
		return "failed"
	}
	resp.Body.Close() // never read: nothing the endpoint says is logged
	switch resp.StatusCode {
	case http.StatusCreated:
		return "sent"
	case http.StatusNotFound:
		return "gone"
	}
	return "failed"
}

// relayRingPush sends one sealed ring or cancel to one pairing, once, and returns its class: "sent", "gone" or "failed".
// On "gone" the endpoint no longer exists, so phone A drops that one record (tag and ref) under telMu, as RELAY-OFF does
// (docs/call-relay.md 6.2); a caller must not hold telMu. Every other answer keeps the record. It logs one line, the
// class only.
func relayRingPush(p relayPair, sealed []byte) string {
	class := relayRingPost(p, sealed)
	note := ""
	if class == "gone" {
		telMu.Lock()
		err := dropRelayPairs("ring-gone", func(q relayPair) bool { return q.Tag == p.Tag && q.Ref == p.Ref })
		telMu.Unlock()
		if err != nil {
			note = " (the record could not be dropped)"
		}
	}
	fmt.Fprintf(os.Stderr, "[logind] relay-ring push: %s%s\n", class, note)
	return class
}
