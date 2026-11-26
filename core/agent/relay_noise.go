package main

// relay_noise.go -- the call relay's handshake (NWP-20261217-14, docs/call-relay.md §6.3, slice R5a "Handshake test
// vectors"): Noise_KK_25519_AESGCM_SHA256 exactly as the Noise Protocol Framework, revision 34, states it, and the
// in-order transport the rendezvous frames ride on.
//
// KK:  -> s
//      <- s
//      ...
//      -> e, es, ss
//      <- e, ee, se
//
// The initiator is phone A (its static is its relay device key, relayPair.DevPriv); the responder is phone B (its
// static is the profile's relay key, relaySealed.Priv). Message 1 rides in the ring (§4.2); message 2 and every
// transport frame ride the rendezvous (§4.4). The ephemerals give forward secrecy; the handshake hash is exported for
// channel binding (R5b binds the DTLS fingerprints of §5.2 to it).
//
// A pure library: nothing calls it until the RELAY-RING wiring. It reads no file, starts no goroutine and logs nothing;
// its errors are fixed strings that never carry key material.

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"math"
	"sync"
)

const (
	relayNoiseProtocolName = "Noise_KK_25519_AESGCM_SHA256"
	relayNoisePrologueTag  = "nowhere-call-relay-v1"
	relayNoiseDHLen        = 32    // X25519 public key and shared secret
	relayNoiseHashLen      = 32    // SHA-256
	relayNoiseTagLen       = 16    // AES-GCM tag
	relayNoiseMaxMsgLen    = 65535 // the framework's limit on any one message
	relayNoiseCounterLen   = 8     // a transport frame's big-endian counter prefix
	relayNoiseMsg1Len      = relayNoiseDHLen + relayNoiseTagLen
	relayNoiseNonceLimit   = math.MaxUint64 // reserved by the framework: never used as a nonce
)

var (
	errRelayNoiseKey       = errors.New("relay noise: bad key")
	errRelayNoiseDH        = errors.New("relay noise: key agreement refused")
	errRelayNoiseLength    = errors.New("relay noise: bad message length")
	errRelayNoiseAuth      = errors.New("relay noise: authentication failed")
	errRelayNoiseNonce     = errors.New("relay noise: nonce exhausted")
	errRelayNoiseUsed      = errors.New("relay noise: handshake state already used")
	errRelayNoiseOrder     = errors.New("relay noise: frame out of order")
	errRelayNoiseDead      = errors.New("relay noise: transport closed after an error")
	errRelayNoiseEphemeral = errors.New("relay noise: no ephemeral key")
)

// relayNoisePrologue is "nowhere-call-relay-v1" || callID || rvID (53 bytes): both phones mix it into h, so a
// handshake message from one call cannot complete another.
func relayNoisePrologue(callID, rvID [16]byte) []byte {
	p := make([]byte, 0, len(relayNoisePrologueTag)+32)
	p = append(p, relayNoisePrologueTag...)
	p = append(p, callID[:]...)
	return append(p, rvID[:]...)
}

// ---- CipherState -------------------------------------------------------------------------------------------------

type relayNoiseCipher struct {
	aead   cipher.AEAD // nil until a key is set
	n      uint64
	hasKey bool
}

func relayNoiseNonce(n uint64) []byte {
	var nonce [12]byte // 4 zero bytes, then the 64-bit counter, big-endian
	binary.BigEndian.PutUint64(nonce[4:], n)
	return nonce[:]
}

func (c *relayNoiseCipher) initializeKey(k []byte) error {
	block, err := aes.NewCipher(k)
	if err != nil {
		return errRelayNoiseKey
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return errRelayNoiseKey
	}
	c.aead, c.n, c.hasKey = aead, 0, true
	return nil
}

// encryptWithAd seals with the next nonce and advances it; plaintext passes through while no key is set.
func (c *relayNoiseCipher) encryptWithAd(ad, pt []byte) ([]byte, error) {
	if !c.hasKey {
		return append([]byte(nil), pt...), nil
	}
	if c.n == relayNoiseNonceLimit {
		return nil, errRelayNoiseNonce
	}
	ct := c.aead.Seal(nil, relayNoiseNonce(c.n), pt, ad)
	c.n++ // the next frame takes the next nonce
	return ct, nil
}

// decryptAt opens ct under nonce n and, on success only, makes n+1 the next nonce.
func (c *relayNoiseCipher) decryptAt(n uint64, ad, ct []byte) ([]byte, error) {
	if !c.hasKey {
		return append([]byte(nil), ct...), nil
	}
	if n == relayNoiseNonceLimit {
		return nil, errRelayNoiseNonce
	}
	pt, err := c.aead.Open(nil, relayNoiseNonce(n), ct, ad)
	if err != nil {
		return nil, errRelayNoiseAuth
	}
	c.n = n + 1
	return pt, nil
}

func (c *relayNoiseCipher) decryptWithAd(ad, ct []byte) ([]byte, error) {
	return c.decryptAt(c.n, ad, ct)
}

// ---- SymmetricState ----------------------------------------------------------------------------------------------

type relayNoiseSymmetric struct {
	c  relayNoiseCipher
	ck [relayNoiseHashLen]byte
	h  [relayNoiseHashLen]byte
}

func relayNoiseHMAC(key []byte, data ...[]byte) []byte {
	m := hmac.New(sha256.New, key)
	for _, d := range data {
		m.Write(d)
	}
	return m.Sum(nil)
}

// relayNoiseHKDF is the framework's HKDF with two outputs.
func relayNoiseHKDF(ck, ikm []byte) (out1, out2 []byte) {
	temp := relayNoiseHMAC(ck, ikm)
	out1 = relayNoiseHMAC(temp, []byte{0x01})
	out2 = relayNoiseHMAC(temp, out1, []byte{0x02})
	return out1, out2
}

func (s *relayNoiseSymmetric) init(protocolName string) {
	if len(protocolName) <= relayNoiseHashLen {
		copy(s.h[:], protocolName) // zero-padded to HASHLEN
	} else {
		s.h = sha256.Sum256([]byte(protocolName))
	}
	s.ck = s.h
}

func (s *relayNoiseSymmetric) mixHash(data []byte) {
	m := sha256.New()
	m.Write(s.h[:])
	m.Write(data)
	copy(s.h[:], m.Sum(nil))
}

func (s *relayNoiseSymmetric) mixKey(ikm []byte) error {
	ck, k := relayNoiseHKDF(s.ck[:], ikm)
	copy(s.ck[:], ck)
	return s.c.initializeKey(k) // HASHLEN is 32: no truncation
}

func (s *relayNoiseSymmetric) encryptAndHash(pt []byte) ([]byte, error) {
	ct, err := s.c.encryptWithAd(s.h[:], pt)
	if err != nil {
		return nil, err
	}
	s.mixHash(ct) // h covers the ciphertext sent
	return ct, nil
}

func (s *relayNoiseSymmetric) decryptAndHash(ct []byte) ([]byte, error) {
	pt, err := s.c.decryptWithAd(s.h[:], ct)
	if err != nil {
		return nil, err
	}
	s.mixHash(ct) // h covers the ciphertext received
	return pt, nil
}

// split returns the initiator-to-responder cipher first, then the responder-to-initiator one.
func (s *relayNoiseSymmetric) split() (*relayNoiseCipher, *relayNoiseCipher, error) {
	k1, k2 := relayNoiseHKDF(s.ck[:], nil)
	c1, c2 := &relayNoiseCipher{}, &relayNoiseCipher{}
	if err := c1.initializeKey(k1); err != nil {
		return nil, nil, err
	}
	if err := c2.initializeKey(k2); err != nil {
		return nil, nil, err
	}
	return c1, c2, nil
}

// ---- HandshakeState (KK only) ------------------------------------------------------------------------------------

// relayNoiseEphemeralSource mints an ephemeral key: crypto/rand in every production path, a fixed key in the
// published-vector test only.
type relayNoiseEphemeralSource func() (*ecdh.PrivateKey, error)

func relayNoiseFreshEphemeral() (*ecdh.PrivateKey, error) {
	return ecdh.X25519().GenerateKey(rand.Reader)
}

type relayNoiseHandshake struct {
	sym       relayNoiseSymmetric
	initiator bool
	s         *ecdh.PrivateKey
	e         *ecdh.PrivateKey
	rs        *ecdh.PublicKey
	re        *ecdh.PublicKey
	ephem     relayNoiseEphemeralSource
}

func relayNoiseDH(priv *ecdh.PrivateKey, pub *ecdh.PublicKey) ([]byte, error) {
	out, err := priv.ECDH(pub) // refuses a low-order public key (an all-zero result)
	if err != nil {
		return nil, errRelayNoiseDH
	}
	return out, nil
}

func relayNoisePriv(b []byte) (*ecdh.PrivateKey, error) {
	k, err := ecdh.X25519().NewPrivateKey(b)
	if err != nil {
		return nil, errRelayNoiseKey
	}
	return k, nil
}

func relayNoisePub(b []byte) (*ecdh.PublicKey, error) {
	k, err := ecdh.X25519().NewPublicKey(b)
	if err != nil {
		return nil, errRelayNoiseKey
	}
	return k, nil
}

// newRelayNoiseHandshake is Initialize(): the protocol name, the prologue, then the pre-messages in the pattern's
// order -- the initiator's static (-> s), then the responder's (<- s).
func newRelayNoiseHandshake(initiator bool, s []byte, rs []byte, prologue []byte, ephem relayNoiseEphemeralSource) (*relayNoiseHandshake, error) {
	sk, err := relayNoisePriv(s)
	if err != nil {
		return nil, err
	}
	rk, err := relayNoisePub(rs)
	if err != nil {
		return nil, err
	}
	if ephem == nil {
		return nil, errRelayNoiseEphemeral
	}
	hs := &relayNoiseHandshake{initiator: initiator, s: sk, rs: rk, ephem: ephem}
	hs.sym.init(relayNoiseProtocolName)
	hs.sym.mixHash(prologue)
	if initiator {
		hs.sym.mixHash(sk.PublicKey().Bytes())
		hs.sym.mixHash(rk.Bytes())
	} else {
		hs.sym.mixHash(rk.Bytes())
		hs.sym.mixHash(sk.PublicKey().Bytes())
	}
	return hs, nil
}

// writeE is the e token on the sending side.
func (hs *relayNoiseHandshake) writeE() ([]byte, error) {
	e, err := hs.ephem()
	if err != nil || e == nil {
		return nil, errRelayNoiseEphemeral
	}
	hs.e = e
	pub := e.PublicKey().Bytes()
	hs.sym.mixHash(pub)
	return pub, nil
}

// readE is the e token on the receiving side.
func (hs *relayNoiseHandshake) readE(msg []byte) error {
	re, err := relayNoisePub(msg[:relayNoiseDHLen])
	if err != nil {
		return err
	}
	hs.re = re
	hs.sym.mixHash(re.Bytes())
	return nil
}

func (hs *relayNoiseHandshake) mixDH(priv *ecdh.PrivateKey, pub *ecdh.PublicKey) error {
	dh, err := relayNoiseDH(priv, pub)
	if err != nil {
		return err
	}
	return hs.sym.mixKey(dh)
}

// writeMessage1 is the initiator's "-> e, es, ss" with its payload.
func (hs *relayNoiseHandshake) writeMessage1(payload []byte) ([]byte, error) {
	epub, err := hs.writeE()
	if err != nil {
		return nil, err
	}
	if err := hs.mixDH(hs.e, hs.rs); err != nil { // es
		return nil, err
	}
	if err := hs.mixDH(hs.s, hs.rs); err != nil { // ss
		return nil, err
	}
	return hs.sealPayload(epub, payload)
}

// readMessage1 is the responder's side of "-> e, es, ss".
func (hs *relayNoiseHandshake) readMessage1(msg []byte) ([]byte, error) {
	if len(msg) < relayNoiseMsg1Len || len(msg) > relayNoiseMaxMsgLen {
		return nil, errRelayNoiseLength
	}
	if err := hs.readE(msg); err != nil {
		return nil, err
	}
	if err := hs.mixDH(hs.s, hs.re); err != nil { // es
		return nil, err
	}
	if err := hs.mixDH(hs.s, hs.rs); err != nil { // ss
		return nil, err
	}
	return hs.sym.decryptAndHash(msg[relayNoiseDHLen:])
}

// writeMessage2 is the responder's "<- e, ee, se" with its payload.
func (hs *relayNoiseHandshake) writeMessage2(payload []byte) ([]byte, error) {
	epub, err := hs.writeE()
	if err != nil {
		return nil, err
	}
	if err := hs.mixDH(hs.e, hs.re); err != nil { // ee
		return nil, err
	}
	if err := hs.mixDH(hs.e, hs.rs); err != nil { // se
		return nil, err
	}
	return hs.sealPayload(epub, payload)
}

// readMessage2 is the initiator's side of "<- e, ee, se".
func (hs *relayNoiseHandshake) readMessage2(msg []byte) ([]byte, error) {
	if len(msg) < relayNoiseDHLen+relayNoiseTagLen || len(msg) > relayNoiseMaxMsgLen {
		return nil, errRelayNoiseLength
	}
	if err := hs.readE(msg); err != nil {
		return nil, err
	}
	if err := hs.mixDH(hs.e, hs.re); err != nil { // ee
		return nil, err
	}
	if err := hs.mixDH(hs.s, hs.re); err != nil { // se
		return nil, err
	}
	return hs.sym.decryptAndHash(msg[relayNoiseDHLen:])
}

func (hs *relayNoiseHandshake) sealPayload(epub, payload []byte) ([]byte, error) {
	if relayNoiseDHLen+len(payload)+relayNoiseTagLen > relayNoiseMaxMsgLen {
		return nil, errRelayNoiseLength
	}
	ct, err := hs.sym.encryptAndHash(payload)
	if err != nil {
		return nil, err
	}
	return append(append(make([]byte, 0, len(epub)+len(ct)), epub...), ct...), nil
}

// finish runs Split and drops the handshake's keys; the transport sends with the initiator's cipher on phone A.
func (hs *relayNoiseHandshake) finish() (*relayNoiseTransport, [relayNoiseHashLen]byte, error) {
	c1, c2, err := hs.sym.split()
	if err != nil {
		return nil, [relayNoiseHashLen]byte{}, err
	}
	t := &relayNoiseTransport{send: c1, recv: c2}
	if !hs.initiator {
		t.send, t.recv = c2, c1
	}
	h := hs.sym.h
	hs.s, hs.e, hs.rs, hs.re, hs.ephem = nil, nil, nil, nil, nil
	hs.sym = relayNoiseSymmetric{}
	return t, h, nil
}

// ---- the relay's API ---------------------------------------------------------------------------------------------

// relayNoiseInitiatorState is phone A's half-done handshake between the ring and phone B's answer. One use: a second
// relayNoiseFinish on it is refused. Do not copy it.
type relayNoiseInitiatorState struct {
	mu   sync.Mutex
	hs   *relayNoiseHandshake
	used bool
}

// relayNoiseInitiator is phone A at ring time: devPriv is its relay device key, relayPub the profile's relay public
// key. msg1 (48 bytes: e and the tag of an empty payload) goes into the ring.
func relayNoiseInitiator(devPriv, relayPub [32]byte, prologue []byte) ([]byte, *relayNoiseInitiatorState, error) {
	return relayNoiseInitiatorWith(devPriv[:], relayPub[:], prologue, nil, relayNoiseFreshEphemeral)
}

func relayNoiseInitiatorWith(s, rs, prologue, payload []byte, ephem relayNoiseEphemeralSource) ([]byte, *relayNoiseInitiatorState, error) {
	hs, err := newRelayNoiseHandshake(true, s, rs, prologue, ephem)
	if err != nil {
		return nil, nil, err
	}
	msg1, err := hs.writeMessage1(payload)
	if err != nil {
		return nil, nil, err
	}
	return msg1, &relayNoiseInitiatorState{hs: hs}, nil
}

// relayNoiseResponder is phone B accepting: relayPriv is the profile's relay key, devPub phone A's relay device key,
// msg1 the ring's handshake field. payload2 rides inside msg2 (empty for now; R5b puts phone B's DTLS fingerprint
// there). It returns msg2 for the rendezvous, phone B's transport, and the handshake hash.
func relayNoiseResponder(relayPriv, devPub [32]byte, prologue, msg1, payload2 []byte) ([]byte, *relayNoiseTransport, [32]byte, error) {
	if len(msg1) != relayNoiseMsg1Len {
		return nil, nil, [32]byte{}, errRelayNoiseLength
	}
	_, msg2, t, h, err := relayNoiseResponderWith(relayPriv[:], devPub[:], prologue, msg1, payload2, relayNoiseFreshEphemeral)
	return msg2, t, h, err
}

func relayNoiseResponderWith(s, rs, prologue, msg1, payload2 []byte, ephem relayNoiseEphemeralSource) (payload1, msg2 []byte, t *relayNoiseTransport, h [32]byte, err error) {
	hs, err := newRelayNoiseHandshake(false, s, rs, prologue, ephem)
	if err != nil {
		return nil, nil, nil, h, err
	}
	if payload1, err = hs.readMessage1(msg1); err != nil {
		return nil, nil, nil, h, err
	}
	if msg2, err = hs.writeMessage2(payload2); err != nil {
		return nil, nil, nil, h, err
	}
	t, h, err = hs.finish()
	if err != nil {
		return nil, nil, nil, [32]byte{}, err
	}
	return payload1, msg2, t, h, nil
}

// relayNoiseFinish is phone A on phone B's answer: it checks msg2 and returns phone B's payload, phone A's transport
// and the handshake hash. The state is spent whatever the outcome.
func relayNoiseFinish(state *relayNoiseInitiatorState, msg2 []byte) ([]byte, *relayNoiseTransport, [32]byte, error) {
	if state == nil {
		return nil, nil, [32]byte{}, errRelayNoiseUsed
	}
	state.mu.Lock()
	defer state.mu.Unlock()
	if state.used || state.hs == nil {
		return nil, nil, [32]byte{}, errRelayNoiseUsed
	}
	state.used = true
	hs := state.hs
	state.hs = nil
	payload2, err := hs.readMessage2(msg2)
	if err != nil {
		return nil, nil, [32]byte{}, err
	}
	t, h, err := hs.finish()
	if err != nil {
		return nil, nil, [32]byte{}, err
	}
	return payload2, t, h, nil
}

// ---- the transport -----------------------------------------------------------------------------------------------

// relayNoiseTransport carries the rendezvous frames, one cipher per direction. A frame on the wire is its 8-byte
// big-endian counter, then the AES-GCM ciphertext under that counter's nonce. The rendezvous is an ordered WebSocket,
// so Decrypt takes only the next counter: a replay, a reordered or a skipped frame, or a tag failure is an error, and
// after any error the transport refuses everything (the caller ends the call). Do not copy it.
type relayNoiseTransport struct {
	mu   sync.Mutex
	send *relayNoiseCipher
	recv *relayNoiseCipher
	dead bool
}

// Encrypt seals one frame for the other phone.
func (t *relayNoiseTransport) Encrypt(frame []byte) ([]byte, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.dead {
		return nil, errRelayNoiseDead
	}
	if len(frame)+relayNoiseTagLen > relayNoiseMaxMsgLen {
		return nil, errRelayNoiseLength
	}
	n := t.send.n
	ct, err := t.send.encryptWithAd(nil, frame)
	if err != nil {
		t.dead = true
		return nil, err
	}
	out := make([]byte, relayNoiseCounterLen, relayNoiseCounterLen+len(ct))
	binary.BigEndian.PutUint64(out, n)
	return append(out, ct...), nil
}

// Decrypt opens the next frame from the other phone.
func (t *relayNoiseTransport) Decrypt(frame []byte) ([]byte, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.dead {
		return nil, errRelayNoiseDead
	}
	if len(frame) < relayNoiseCounterLen+relayNoiseTagLen || len(frame)-relayNoiseCounterLen > relayNoiseMaxMsgLen {
		t.dead = true
		return nil, errRelayNoiseLength
	}
	n := binary.BigEndian.Uint64(frame[:relayNoiseCounterLen])
	if n != t.recv.n { // only the next frame: no replay, no reorder, no skip
		t.dead = true
		return nil, errRelayNoiseOrder
	}
	pt, err := t.recv.decryptAt(n, nil, frame[relayNoiseCounterLen:])
	if err != nil {
		t.dead = true
		return nil, err
	}
	return pt, nil
}
