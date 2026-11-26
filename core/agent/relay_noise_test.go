package main

// relay_noise_test.go -- pins relay_noise.go (NWP-20261217-14): the published Noise_KK_25519_AESGCM_SHA256 vector
// (testdata/noise_kk_vectors.txt, copied verbatim from cacophony), a round trip with fresh keys, the refusals of
// docs/call-relay.md §6.3 and the in-order transport. test-relay-noise.sh runs these plain and with --mutate.

import (
	"bytes"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"math"
	"os"
	"strings"
	"testing"
)

type relayNoiseVector struct {
	ProtocolName     string `json:"protocol_name"`
	InitPrologue     string `json:"init_prologue"`
	InitStatic       string `json:"init_static"`
	InitEphemeral    string `json:"init_ephemeral"`
	InitRemoteStatic string `json:"init_remote_static"`
	RespPrologue     string `json:"resp_prologue"`
	RespStatic       string `json:"resp_static"`
	RespEphemeral    string `json:"resp_ephemeral"`
	RespRemoteStatic string `json:"resp_remote_static"`
	HandshakeHash    string `json:"handshake_hash"`
	Messages         []struct {
		Payload    string `json:"payload"`
		Ciphertext string `json:"ciphertext"`
	} `json:"messages"`
}

func relayNoiseHex(t *testing.T, s string) []byte {
	t.Helper()
	b, err := hex.DecodeString(s)
	if err != nil {
		t.Fatalf("bad hex in the vector: %v", err)
	}
	return b
}

func relayNoiseLoadVector(t *testing.T) relayNoiseVector {
	t.Helper()
	raw, err := os.ReadFile("testdata/noise_kk_vectors.txt")
	if err != nil {
		t.Fatalf("read vector: %v", err)
	}
	var body []string
	for _, l := range strings.Split(string(raw), "\n") {
		if !strings.HasPrefix(l, "#") {
			body = append(body, l)
		}
	}
	var v relayNoiseVector
	if err := json.Unmarshal([]byte(strings.Join(body, "\n")), &v); err != nil {
		t.Fatalf("decode vector: %v", err)
	}
	if v.ProtocolName != "Noise_KK_25519_AESGCM_SHA256" || len(v.Messages) != 6 {
		t.Fatalf("vector is not the KK/AESGCM/SHA256 entry with six messages: %q, %d", v.ProtocolName, len(v.Messages))
	}
	return v
}

// relayNoiseFixedEphemeral is the test-only ephemeral source: the vector's key, once.
func relayNoiseFixedEphemeral(t *testing.T, b []byte) relayNoiseEphemeralSource {
	t.Helper()
	used := false
	return func() (*ecdh.PrivateKey, error) {
		if used {
			t.Fatal("ephemeral source asked twice")
		}
		used = true
		return ecdh.X25519().NewPrivateKey(b)
	}
}

type relayNoiseKey struct {
	priv, pub [32]byte
}

func relayNoiseNewKey(t *testing.T) relayNoiseKey {
	t.Helper()
	k, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	var out relayNoiseKey
	copy(out.priv[:], k.Bytes())
	copy(out.pub[:], k.PublicKey().Bytes())
	return out
}

func relayNoiseIDs(t *testing.T) (callID, rvID [16]byte) {
	t.Helper()
	if _, err := rand.Read(callID[:]); err != nil {
		t.Fatal(err)
	}
	if _, err := rand.Read(rvID[:]); err != nil {
		t.Fatal(err)
	}
	return callID, rvID
}

// relayNoisePair runs a whole handshake between fresh phone A and phone B keys and returns both transports.
func relayNoisePair(t *testing.T) (a, b *relayNoiseTransport) {
	t.Helper()
	dev, rel := relayNoiseNewKey(t), relayNoiseNewKey(t)
	callID, rvID := relayNoiseIDs(t)
	p := relayNoisePrologue(callID, rvID)
	msg1, st, err := relayNoiseInitiator(dev.priv, rel.pub, p)
	if err != nil {
		t.Fatalf("initiator: %v", err)
	}
	msg2, b, hb, err := relayNoiseResponder(rel.priv, dev.pub, p, msg1, nil)
	if err != nil {
		t.Fatalf("responder: %v", err)
	}
	_, a, ha, err := relayNoiseFinish(st, msg2)
	if err != nil {
		t.Fatalf("finish: %v", err)
	}
	if ha != hb {
		t.Fatal("handshake hashes differ")
	}
	return a, b
}

// TestRelayNoisePublishedVector drives both sides with the published vector's statics and ephemerals and must
// reproduce both handshake messages, the handshake hash and all four transport messages byte for byte.
func TestRelayNoisePublishedVector(t *testing.T) {
	v := relayNoiseLoadVector(t)
	iS, iE := relayNoiseHex(t, v.InitStatic), relayNoiseHex(t, v.InitEphemeral)
	rS, rE := relayNoiseHex(t, v.RespStatic), relayNoiseHex(t, v.RespEphemeral)
	iSk, _ := ecdh.X25519().NewPrivateKey(iS)
	rSk, _ := ecdh.X25519().NewPrivateKey(rS)
	if !bytes.Equal(iSk.PublicKey().Bytes(), relayNoiseHex(t, v.RespRemoteStatic)) ||
		!bytes.Equal(rSk.PublicKey().Bytes(), relayNoiseHex(t, v.InitRemoteStatic)) {
		t.Fatal("the vector's remote statics are not the peers' public keys")
	}
	msg := func(i int) (pt, ct []byte) {
		return relayNoiseHex(t, v.Messages[i].Payload), relayNoiseHex(t, v.Messages[i].Ciphertext)
	}

	pt0, ct0 := msg(0)
	msg1, st, err := relayNoiseInitiatorWith(iS, rSk.PublicKey().Bytes(), relayNoiseHex(t, v.InitPrologue), pt0,
		relayNoiseFixedEphemeral(t, iE))
	if err != nil {
		t.Fatalf("initiator: %v", err)
	}
	if !bytes.Equal(msg1, ct0) {
		t.Fatalf("message 1 differs from the vector:\n got %x\nwant %x", msg1, ct0)
	}
	pt1, ct1 := msg(1)
	got0, msg2, tb, hb, err := relayNoiseResponderWith(rS, iSk.PublicKey().Bytes(), relayNoiseHex(t, v.RespPrologue),
		msg1, pt1, relayNoiseFixedEphemeral(t, rE))
	if err != nil {
		t.Fatalf("responder: %v", err)
	}
	if !bytes.Equal(got0, pt0) {
		t.Fatalf("responder read payload 1 %x, want %x", got0, pt0)
	}
	if !bytes.Equal(msg2, ct1) {
		t.Fatalf("message 2 differs from the vector:\n got %x\nwant %x", msg2, ct1)
	}
	got1, ta, ha, err := relayNoiseFinish(st, msg2)
	if err != nil {
		t.Fatalf("finish: %v", err)
	}
	if !bytes.Equal(got1, pt1) {
		t.Fatalf("initiator read payload 2 %x, want %x", got1, pt1)
	}
	wantH := relayNoiseHex(t, v.HandshakeHash)
	if !bytes.Equal(ha[:], wantH) || !bytes.Equal(hb[:], wantH) {
		t.Fatalf("handshake hash differs from the vector:\n init %x\n resp %x\n want %x", ha, hb, wantH)
	}

	// Transport messages alternate initiator, responder. A frame is the counter, then the vector's ciphertext.
	for i := 2; i < len(v.Messages); i++ {
		pt, ct := msg(i)
		snd, rcv := ta, tb
		if i%2 == 1 {
			snd, rcv = tb, ta
		}
		frame, err := snd.Encrypt(pt)
		if err != nil {
			t.Fatalf("transport message %d: encrypt: %v", i, err)
		}
		wantN := uint64((i - 2) / 2)
		if binary.BigEndian.Uint64(frame[:8]) != wantN {
			t.Fatalf("transport message %d: counter %d, want %d", i, binary.BigEndian.Uint64(frame[:8]), wantN)
		}
		if !bytes.Equal(frame[8:], ct) {
			t.Fatalf("transport message %d differs from the vector:\n got %x\nwant %x", i, frame[8:], ct)
		}
		got, err := rcv.Decrypt(frame)
		if err != nil || !bytes.Equal(got, pt) {
			t.Fatalf("transport message %d: decrypt %x, %v; want %x", i, got, err, pt)
		}
	}
}

// TestRelayNoiseRoundTrip: fresh keys agree, msg1 is 48 bytes, both hashes match, payload 2 arrives, and each
// direction's frames open only on the other phone.
func TestRelayNoiseRoundTrip(t *testing.T) {
	dev, rel := relayNoiseNewKey(t), relayNoiseNewKey(t)
	callID, rvID := relayNoiseIDs(t)
	p := relayNoisePrologue(callID, rvID)
	msg1, st, err := relayNoiseInitiator(dev.priv, rel.pub, p)
	if err != nil {
		t.Fatal(err)
	}
	if len(msg1) != 48 {
		t.Fatalf("msg1 is %d bytes, want 48", len(msg1))
	}
	fp := []byte("sha-256 phone B's DTLS fingerprint")
	msg2, tb, hb, err := relayNoiseResponder(rel.priv, dev.pub, p, msg1, fp)
	if err != nil {
		t.Fatal(err)
	}
	if len(msg2) != 32+len(fp)+16 {
		t.Fatalf("msg2 is %d bytes", len(msg2))
	}
	got, ta, ha, err := relayNoiseFinish(st, msg2)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, fp) {
		t.Fatalf("payload 2 %q", got)
	}
	if ha != hb || ha == ([32]byte{}) {
		t.Fatal("handshake hashes differ or are zero")
	}
	for i := 0; i < 3; i++ {
		fa, err := ta.Encrypt([]byte("from A"))
		if err != nil {
			t.Fatal(err)
		}
		if got, err := tb.Decrypt(fa); err != nil || string(got) != "from A" {
			t.Fatalf("B reads A's frame %d: %q, %v", i, got, err)
		}
		fb, err := tb.Encrypt([]byte("from B"))
		if err != nil {
			t.Fatal(err)
		}
		if got, err := ta.Decrypt(fb); err != nil || string(got) != "from B" {
			t.Fatalf("A reads B's frame %d: %q, %v", i, got, err)
		}
	}
	// A frame does not open on its own sender's receive side.
	a2, _ := relayNoisePair(t)
	own, _ := a2.Encrypt([]byte("loop"))
	if _, err := a2.Decrypt(own); err == nil {
		t.Fatal("a phone opened its own frame")
	}
}

// TestRelayNoiseWrongResponderKey: a phone holding another profile's relay key cannot answer phone A's msg1 (ss).
func TestRelayNoiseWrongResponderKey(t *testing.T) {
	dev, rel, other := relayNoiseNewKey(t), relayNoiseNewKey(t), relayNoiseNewKey(t)
	callID, rvID := relayNoiseIDs(t)
	p := relayNoisePrologue(callID, rvID)
	msg1, _, err := relayNoiseInitiator(dev.priv, rel.pub, p)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, _, err := relayNoiseResponder(other.priv, dev.pub, p, msg1, nil); err == nil {
		t.Fatal("a responder with another profile's relay key accepted msg1")
	}
	// The same responder with the right key and a wrong idea of phone A's key fails too.
	if _, _, _, err := relayNoiseResponder(rel.priv, other.pub, p, msg1, nil); err == nil {
		t.Fatal("a responder expecting another phone A accepted msg1")
	}
}

// relayNoiseForgeMsg2 is a responder that reads msg1 without checking its tag (an impostor forwarding it) and writes
// msg2 from static s. h covers only public values, so it stays in step; ck does not unless s is phone B's key.
func relayNoiseForgeMsg2(t *testing.T, s [32]byte, aPub [32]byte, p, msg1 []byte) []byte {
	t.Helper()
	hs, err := newRelayNoiseHandshake(false, s[:], aPub[:], p, relayNoiseFreshEphemeral)
	if err != nil {
		t.Fatal(err)
	}
	if err := hs.readE(msg1); err != nil {
		t.Fatal(err)
	}
	if err := hs.mixDH(hs.s, hs.re); err != nil {
		t.Fatal(err)
	}
	if err := hs.mixDH(hs.s, hs.rs); err != nil {
		t.Fatal(err)
	}
	hs.sym.mixHash(msg1[32:])
	msg2, err := hs.writeMessage2(nil)
	if err != nil {
		t.Fatal(err)
	}
	return msg2
}

// TestRelayNoiseWrongExpectedStatic: phone A refuses a msg2 from a responder whose static is not the profile's relay
// key, even one that skipped msg1's check. The same forger holding the right key is accepted, so the refusal is the
// static's.
func TestRelayNoiseWrongExpectedStatic(t *testing.T) {
	dev, rel, other := relayNoiseNewKey(t), relayNoiseNewKey(t), relayNoiseNewKey(t)
	callID, rvID := relayNoiseIDs(t)
	p := relayNoisePrologue(callID, rvID)

	msg1, st, err := relayNoiseInitiator(dev.priv, rel.pub, p)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, _, err := relayNoiseFinish(st, relayNoiseForgeMsg2(t, other.priv, dev.pub, p, msg1)); err == nil {
		t.Fatal("phone A accepted msg2 from a responder with the wrong static")
	}

	msg1, st, err = relayNoiseInitiator(dev.priv, rel.pub, p)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, _, err := relayNoiseFinish(st, relayNoiseForgeMsg2(t, rel.priv, dev.pub, p, msg1)); err != nil {
		t.Fatalf("control: the forger with the right static was refused: %v", err)
	}
}

// TestRelayNoiseTamperedHandshake: a flipped byte anywhere in msg1 or msg2 fails.
func TestRelayNoiseTamperedHandshake(t *testing.T) {
	dev, rel := relayNoiseNewKey(t), relayNoiseNewKey(t)
	callID, rvID := relayNoiseIDs(t)
	p := relayNoisePrologue(callID, rvID)
	for _, i := range []int{0, 31, 32, 47} {
		msg1, _, err := relayNoiseInitiator(dev.priv, rel.pub, p)
		if err != nil {
			t.Fatal(err)
		}
		msg1[i] ^= 0x01
		if _, _, _, err := relayNoiseResponder(rel.priv, dev.pub, p, msg1, nil); err == nil {
			t.Fatalf("msg1 with byte %d flipped was accepted", i)
		}
	}
	for _, i := range []int{0, 31, 32, 47} {
		msg1, st, err := relayNoiseInitiator(dev.priv, rel.pub, p)
		if err != nil {
			t.Fatal(err)
		}
		msg2, _, _, err := relayNoiseResponder(rel.priv, dev.pub, p, msg1, nil)
		if err != nil {
			t.Fatal(err)
		}
		msg2[i] ^= 0x01
		if _, _, _, err := relayNoiseFinish(st, msg2); err == nil {
			t.Fatalf("msg2 with byte %d flipped was accepted", i)
		}
	}
}

// TestRelayNoiseCallBinding: the prologue is "nowhere-call-relay-v1" || call id || rendezvous id, and a msg1 made for
// one call (or one rendezvous) fails on another.
func TestRelayNoiseCallBinding(t *testing.T) {
	var c, r [16]byte
	for i := range c {
		c[i], r[i] = byte(i), byte(0xf0+i)
	}
	want := append(append([]byte("nowhere-call-relay-v1"), c[:]...), r[:]...)
	if got := relayNoisePrologue(c, r); !bytes.Equal(got, want) || len(got) != 53 {
		t.Fatalf("prologue %x, want %x", got, want)
	}

	dev, rel := relayNoiseNewKey(t), relayNoiseNewKey(t)
	callID, rvID := relayNoiseIDs(t)
	otherCall, otherRv := relayNoiseIDs(t)
	msg1, _, err := relayNoiseInitiator(dev.priv, rel.pub, relayNoisePrologue(callID, rvID))
	if err != nil {
		t.Fatal(err)
	}
	if _, _, _, err := relayNoiseResponder(rel.priv, dev.pub, relayNoisePrologue(otherCall, rvID), msg1, nil); err == nil {
		t.Fatal("msg1 of one call completed a handshake for another call id")
	}
	if _, _, _, err := relayNoiseResponder(rel.priv, dev.pub, relayNoisePrologue(callID, otherRv), msg1, nil); err == nil {
		t.Fatal("msg1 of one call completed a handshake for another rendezvous id")
	}
	if _, _, _, err := relayNoiseResponder(rel.priv, dev.pub, relayNoisePrologue(callID, rvID), msg1, nil); err != nil {
		t.Fatalf("control: the right call was refused: %v", err)
	}
}

// relayNoiseFrames has phone A send n frames.
func relayNoiseFrames(t *testing.T, a *relayNoiseTransport, n int) [][]byte {
	t.Helper()
	var out [][]byte
	for i := 0; i < n; i++ {
		f, err := a.Encrypt([]byte{byte('a' + i)})
		if err != nil {
			t.Fatal(err)
		}
		out = append(out, f)
	}
	return out
}

// TestRelayNoiseTransportOrder: frames carry consecutive counters and open in order; a replayed, a reordered, a
// skipped or a re-countered frame fails and the transport then refuses everything.
func TestRelayNoiseTransportOrder(t *testing.T) {
	t.Run("in order", func(t *testing.T) {
		a, b := relayNoisePair(t)
		for i, f := range relayNoiseFrames(t, a, 3) {
			if n := binary.BigEndian.Uint64(f[:8]); n != uint64(i) {
				t.Fatalf("frame %d carries counter %d", i, n)
			}
			if got, err := b.Decrypt(f); err != nil || !bytes.Equal(got, []byte{byte('a' + i)}) {
				t.Fatalf("frame %d: %q, %v", i, got, err)
			}
		}
	})
	t.Run("replay", func(t *testing.T) {
		a, b := relayNoisePair(t)
		fs := relayNoiseFrames(t, a, 2)
		for _, f := range fs {
			if _, err := b.Decrypt(f); err != nil {
				t.Fatal(err)
			}
		}
		if _, err := b.Decrypt(fs[0]); err == nil {
			t.Fatal("a replayed frame was accepted")
		}
	})
	t.Run("reorder", func(t *testing.T) {
		a, b := relayNoisePair(t)
		fs := relayNoiseFrames(t, a, 2)
		if _, err := b.Decrypt(fs[1]); err == nil {
			t.Fatal("frame 1 was accepted before frame 0")
		}
		if _, err := b.Decrypt(fs[0]); err == nil {
			t.Fatal("the transport kept going after an out-of-order frame")
		}
	})
	t.Run("skip", func(t *testing.T) {
		a, b := relayNoisePair(t)
		fs := relayNoiseFrames(t, a, 3)
		if _, err := b.Decrypt(fs[0]); err != nil {
			t.Fatal(err)
		}
		if _, err := b.Decrypt(fs[2]); err == nil {
			t.Fatal("frame 2 was accepted after frame 0")
		}
	})
	t.Run("counter rewritten", func(t *testing.T) {
		a, b := relayNoisePair(t)
		f := relayNoiseFrames(t, a, 2)[1]
		binary.BigEndian.PutUint64(f[:8], 0) // frame 1's ciphertext under frame 0's counter
		if _, err := b.Decrypt(f); err == nil {
			t.Fatal("a frame with a rewritten counter was accepted")
		}
	})
}

// TestRelayNoiseTransportTamper: a changed tag or body fails, and the transport then refuses even good frames.
func TestRelayNoiseTransportTamper(t *testing.T) {
	a, b := relayNoisePair(t)
	fs := relayNoiseFrames(t, a, 2)
	bad := append([]byte(nil), fs[0]...)
	bad[len(bad)-1] ^= 0x80
	if _, err := b.Decrypt(bad); err == nil {
		t.Fatal("a frame with a changed tag was accepted")
	}
	if _, err := b.Decrypt(fs[0]); err == nil {
		t.Fatal("the transport opened a good frame after a tag failure")
	}
	if _, err := b.Encrypt([]byte("x")); err == nil {
		t.Fatal("the transport sent after a tag failure")
	}

	a, b = relayNoisePair(t)
	f := relayNoiseFrames(t, a, 1)[0]
	f[8] ^= 0x01
	if _, err := b.Decrypt(f); err == nil {
		t.Fatal("a frame with a changed body was accepted")
	}
}

// TestRelayNoiseBoundaries: bad lengths, low-order keys, a reused initiator state and the reserved last nonce.
func TestRelayNoiseBoundaries(t *testing.T) {
	dev, rel := relayNoiseNewKey(t), relayNoiseNewKey(t)
	callID, rvID := relayNoiseIDs(t)
	p := relayNoisePrologue(callID, rvID)
	msg1, st, err := relayNoiseInitiator(dev.priv, rel.pub, p)
	if err != nil {
		t.Fatal(err)
	}
	for _, m := range [][]byte{nil, msg1[:47], append(append([]byte(nil), msg1...), 0)} {
		if _, _, _, err := relayNoiseResponder(rel.priv, dev.pub, p, m, nil); err == nil {
			t.Fatalf("a %d-byte msg1 was accepted", len(m))
		}
	}
	var zero [32]byte // a low-order X25519 point: every DH with it is all zero
	if _, _, err := relayNoiseInitiator(dev.priv, zero, p); err == nil {
		t.Fatal("an initiator accepted a low-order relay key")
	}
	if _, _, _, err := relayNoiseResponder(rel.priv, zero, p, msg1, nil); err == nil {
		t.Fatal("a responder accepted a low-order device key")
	}
	lowE := append(append([]byte(nil), zero[:]...), msg1[32:]...)
	if _, _, _, err := relayNoiseResponder(rel.priv, dev.pub, p, lowE, nil); err == nil {
		t.Fatal("a responder accepted a low-order ephemeral")
	}
	msg2, _, _, err := relayNoiseResponder(rel.priv, dev.pub, p, msg1, nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, _, err := relayNoiseFinish(st, msg2[:47]); err == nil {
		t.Fatal("a short msg2 was accepted")
	}
	if _, _, _, err := relayNoiseFinish(st, msg2); err == nil {
		t.Fatal("a spent initiator state finished a second time")
	}
	if _, _, _, err := relayNoiseFinish(nil, msg2); err == nil {
		t.Fatal("a nil initiator state finished")
	}

	a, b := relayNoisePair(t)
	a.send.n = math.MaxUint64
	if _, err := a.Encrypt([]byte("x")); err == nil {
		t.Fatal("the transport sent under the reserved nonce 2^64-1")
	}
	f := make([]byte, 8+16)
	binary.BigEndian.PutUint64(f, math.MaxUint64)
	b.recv.n = math.MaxUint64
	if _, err := b.Decrypt(f); err == nil {
		t.Fatal("the transport opened a frame under the reserved nonce 2^64-1")
	}
	if _, err := b.Decrypt(make([]byte, 23)); err == nil {
		t.Fatal("a frame shorter than counter and tag was accepted")
	}
	if _, err := relayNoisePairEncryptLarge(t); err == nil {
		t.Fatal("a frame over the 65535-byte message limit was sent")
	}
}

func relayNoisePairEncryptLarge(t *testing.T) ([]byte, error) {
	a, _ := relayNoisePair(t)
	return a.Encrypt(make([]byte, 65535-16+1))
}

// TestRelayNoiseErrorsCarryNoKey: every error is one of the fixed strings, so none can echo key material.
func TestRelayNoiseErrorsCarryNoKey(t *testing.T) {
	dev, rel, other := relayNoiseNewKey(t), relayNoiseNewKey(t), relayNoiseNewKey(t)
	callID, rvID := relayNoiseIDs(t)
	p := relayNoisePrologue(callID, rvID)
	msg1, _, _ := relayNoiseInitiator(dev.priv, rel.pub, p)
	_, _, _, err := relayNoiseResponder(other.priv, dev.pub, p, msg1, nil)
	if err == nil {
		t.Fatal("expected a refusal")
	}
	for _, k := range [][32]byte{dev.priv, dev.pub, rel.priv, rel.pub, other.priv, other.pub} {
		if strings.Contains(err.Error(), hex.EncodeToString(k[:8])) || strings.Contains(err.Error(), string(k[:8])) {
			t.Fatalf("error %q carries key bytes", err)
		}
	}
	if !strings.HasPrefix(err.Error(), "relay noise: ") {
		t.Fatalf("error %q is not one of the fixed strings", err)
	}
}
