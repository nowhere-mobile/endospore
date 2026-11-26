package main

import (
	"bytes"
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"unicode/utf8"
)

// NWP-20261217-12: call relay R4, the ring's format, seal, rules and push (relay_ring.go). Run by test-relay-ring.sh,
// plain and --mutate. Every test gets its own bindings.conf and relay-pairs under t.TempDir().

const (
	relayRingTestICCID = "89440000000000000931"
	relayRingTestLabel = "Work line"
)

var (
	relayRingTestRefA = strings.Repeat("a1", 32) // an owner of the SIM
	relayRingTestRefB = strings.Repeat("b2", 32) // a second owner of the SIM
	relayRingTestRefC = strings.Repeat("c3", 32) // a profile that does not own the SIM
)

// relayRingFixture points bindings.conf and relay-pairs at temp files and clears the emergency mark and clock.
func relayRingFixture(t *testing.T) {
	t.Helper()
	dir := t.TempDir()
	oldB, oldP, oldSync := bindingsPath, relayPairsPath, relayPairsDirSync
	oldNow, oldMark, oldClient := emergencyNowMs, emergencyMarkedAtMs.Load(), relayRingClient
	bindingsPath = filepath.Join(dir, "bindings.conf")
	relayPairsPath = filepath.Join(dir, "relay-pairs")
	emergencyMarkedAtMs.Store(0)
	emergencyNowMs = func() int64 { return 100 * 60 * 1000 }
	t.Cleanup(func() {
		bindingsPath, relayPairsPath, relayPairsDirSync = oldB, oldP, oldSync
		emergencyNowMs, relayRingClient = oldNow, oldClient
		emergencyMarkedAtMs.Store(oldMark)
	})
}

// relayRingPub is a fresh base64 X25519 public key.
func relayRingPub(t *testing.T) string {
	t.Helper()
	pub, _, err := newTelephonyKeypair()
	if err != nil {
		t.Fatal(err)
	}
	return pub
}

// relayRingBind writes one bindings.conf line for relayRingTestICCID, owned by refs.
func relayRingBind(t *testing.T, visibility string, relayOff bool, refs ...string) {
	t.Helper()
	b := simBinding{SubID: 1, ICCID: relayRingTestICCID, Label: relayRingTestLabel, Visibility: visibility, RelayOff: relayOff}
	for _, r := range refs {
		b.Owners = append(b.Owners, bindingOwner{ProfileRef: r, TelPub: relayRingPub(t)})
	}
	if err := writeBindings([]simBinding{b}, nil); err != nil {
		t.Fatal(err)
	}
}

// relayRingRecord is a well-formed relay-pairs record for (the test SIM, ref).
func relayRingRecord(t *testing.T, ref, endpoint string) relayPair {
	t.Helper()
	dpub, dpriv, err := newRelayDeviceKey()
	if err != nil {
		t.Fatal(err)
	}
	return relayPair{Tag: simTag(relayRingTestICCID), Ref: ref, RelayPub: relayRingPub(t), Endpoint: endpoint,
		DevPub: dpub, DevPriv: dpriv}
}

// relayRingWritePairs writes relay-pairs as given, backed or not.
func relayRingWritePairs(t *testing.T, ps ...relayPair) {
	t.Helper()
	if err := writeRelayPairsFile(ps); err != nil {
		t.Fatal(err)
	}
	got, bad, err := readRelayPairs()
	if err != nil || bad != 0 || len(got) != len(ps) {
		t.Fatalf("relay-pairs fixture did not read back: %d of %d, bad %d, err %v", len(got), len(ps), bad, err)
	}
}

func relayRingMsg(kind byte) relayRingMessage {
	m := relayRingMessage{Kind: kind, CallID: bytes.Repeat([]byte{0x11}, 16), Rendezvous: bytes.Repeat([]byte{0x22}, 16),
		TimeMs: 0x0102030405060708}
	if kind == relayRingKindRing {
		m.Number, m.Label, m.HS1 = "+15550100", relayRingTestLabel, bytes.Repeat([]byte{0x33}, 48)
	}
	return m
}

func TestRelayRingCodec(t *testing.T) {
	for _, kind := range []byte{relayRingKindRing, relayRingKindCancel} {
		m := relayRingMsg(kind)
		b, err := relayRingEncode(m)
		if err != nil {
			t.Fatalf("kind %d: encode: %v", kind, err)
		}
		if len(b) != relayRingSize {
			t.Fatalf("kind %d: the plaintext is %d bytes, want exactly %d", kind, len(b), relayRingSize)
		}
		if b[0] != 1 || b[1] != kind || !bytes.Equal(b[2:18], m.CallID) || !bytes.Equal(b[18:34], m.Rendezvous) ||
			!bytes.Equal(b[34:42], []byte{1, 2, 3, 4, 5, 6, 7, 8}) {
			t.Fatalf("kind %d: the header is not version, kind, call id, rendezvous id, time big-endian: % x", kind, b[:42])
		}
		got, err := relayRingDecode(b)
		if err != nil {
			t.Fatalf("kind %d: decode: %v", kind, err)
		}
		if got.Kind != m.Kind || !bytes.Equal(got.CallID, m.CallID) || !bytes.Equal(got.Rendezvous, m.Rendezvous) ||
			got.TimeMs != m.TimeMs || got.Number != m.Number || got.Label != m.Label || !bytes.Equal(got.HS1, m.HS1) {
			t.Fatalf("kind %d: the round trip changed the message: %+v -> %+v", kind, m, got)
		}
	}
	if b, err := relayRingEncode(relayRingMessage{Kind: relayRingKindRing, CallID: make([]byte, 16),
		Rendezvous: make([]byte, 16)}); err != nil || len(b) != relayRingSize {
		t.Fatalf("an empty number refused or not padded: %d bytes, %v", len(b), err)
	}
}

func TestRelayRingMalformed(t *testing.T) {
	good, err := relayRingEncode(relayRingMsg(relayRingKindRing))
	if err != nil {
		t.Fatal(err)
	}
	bad := map[string][]byte{}
	bad["short"] = good[:relayRingSize-1]
	bad["long"] = append(append([]byte(nil), good...), 0)
	v := append([]byte(nil), good...)
	v[0] = 2
	bad["version 2"] = v
	k := append([]byte(nil), good...)
	k[1] = 3
	bad["kind 3"] = k
	pad := append([]byte(nil), good...)
	pad[relayRingSize-1] = 1
	bad["non-zero padding"] = pad
	n := append([]byte(nil), good...)
	n[relayRingHeaderLen] = 65
	bad["number length 65"] = n
	h := append([]byte(nil), good...)
	h[relayRingHeaderLen+1+len("+15550100")+1+len(relayRingTestLabel)] = 255 // the hs1 length byte
	bad["hs1 length 255"] = h
	cancel, err := relayRingEncode(relayRingMsg(relayRingKindCancel))
	if err != nil {
		t.Fatal(err)
	}
	c := append([]byte(nil), cancel...)
	c[relayRingHeaderLen] = 1
	c[relayRingHeaderLen+1] = '5'
	bad["a cancel with a number"] = c
	for name, b := range bad {
		if _, err := relayRingDecode(b); err == nil {
			t.Errorf("relayRingDecode accepted %s", name)
		}
	}
	for name, m := range map[string]relayRingMessage{
		"a 15-byte call id":      {Kind: 1, CallID: make([]byte, 15), Rendezvous: make([]byte, 16)},
		"a missing rendezvous":   {Kind: 1, CallID: make([]byte, 16)},
		"kind 0":                 {Kind: 0, CallID: make([]byte, 16), Rendezvous: make([]byte, 16)},
		"a cancel with an hs1":   {Kind: 2, CallID: make([]byte, 16), Rendezvous: make([]byte, 16), HS1: []byte{1}},
		"a cancel with a label":  {Kind: 2, CallID: make([]byte, 16), Rendezvous: make([]byte, 16), Label: "x"},
		"a cancel with a number": {Kind: 2, CallID: make([]byte, 16), Rendezvous: make([]byte, 16), Number: "5"},
	} {
		if _, err := relayRingEncode(m); err == nil {
			t.Errorf("relayRingEncode accepted %s", name)
		}
	}
}

func TestRelayRingCaps(t *testing.T) {
	m := relayRingMsg(relayRingKindRing)
	m.Number = strings.Repeat("5", 64)
	m.HS1 = bytes.Repeat([]byte{7}, 96)
	if _, err := relayRingEncode(m); err != nil {
		t.Fatalf("a 64-byte number and a 96-byte hs1 refused: %v", err)
	}
	m.Number = strings.Repeat("5", 65)
	if b, err := relayRingEncode(m); err == nil {
		t.Fatalf("a 65-byte number was not refused (%d bytes out)", len(b))
	}
	m.Number = "+15550100"
	m.HS1 = bytes.Repeat([]byte{7}, 97)
	if b, err := relayRingEncode(m); err == nil {
		t.Fatalf("a 97-byte hs1 was not refused (%d bytes out)", len(b))
	}
}

func TestRelayRingLabel(t *testing.T) {
	long := strings.Repeat("é", 50) // 100 bytes of two-byte runes
	for _, label := range []string{long, strings.Repeat("€", 34)[1:] + "abc", "\xff\xfe" + long} {
		m := relayRingMsg(relayRingKindRing)
		m.Label = label
		b, err := relayRingEncode(m)
		if err != nil {
			t.Fatalf("a long label stopped the ring: %v", err)
		}
		got, err := relayRingDecode(b)
		if err != nil {
			t.Fatalf("decode: %v", err)
		}
		if len(got.Label) > relayRingLabelMax || !utf8.ValidString(got.Label) {
			t.Fatalf("the label came out %d bytes, valid UTF-8 %v", len(got.Label), utf8.ValidString(got.Label))
		}
	}
	m := relayRingMsg(relayRingKindRing)
	m.Label = long
	b, _ := relayRingEncode(m)
	got, _ := relayRingDecode(b)
	if got.Label != strings.Repeat("é", 32) {
		t.Fatalf("a 100-byte label of two-byte runes was not cut to the first 32 runes: %q", got.Label)
	}
	m.Label = strings.Repeat("€", 22) // 66 bytes of three-byte runes: 21 whole runes fit, 63 bytes
	b, _ = relayRingEncode(m)
	got, _ = relayRingDecode(b)
	if got.Label != strings.Repeat("€", 21) {
		t.Fatalf("the cut was not at a rune boundary: %q", got.Label)
	}
}

func TestRelayRingSeal(t *testing.T) {
	pub, priv, err := newTelephonyKeypair()
	if err != nil {
		t.Fatal(err)
	}
	for _, kind := range []byte{relayRingKindRing, relayRingKindCancel} {
		plain, err := relayRingEncode(relayRingMsg(kind))
		if err != nil {
			t.Fatal(err)
		}
		sealed, err := relayRingSeal(pub, plain)
		if err != nil {
			t.Fatalf("kind %d: seal: %v", kind, err)
		}
		if len(sealed) != 572 {
			t.Fatalf("kind %d: sealed to %d bytes, want exactly 572", kind, len(sealed))
		}
		got, err := relayRingOpen(priv, sealed)
		if err != nil || !bytes.Equal(got, plain) {
			t.Fatalf("kind %d: open: %v, equal %v", kind, err, bytes.Equal(got, plain))
		}
	}
	if _, err := relayRingSeal(pub, make([]byte, 100)); err == nil {
		t.Fatal("a plaintext that is not 512 bytes was sealed")
	}
}

func TestRelayRingSealReject(t *testing.T) {
	pub, priv, err := newTelephonyKeypair()
	if err != nil {
		t.Fatal(err)
	}
	_, other, err := newTelephonyKeypair()
	if err != nil {
		t.Fatal(err)
	}
	plain, err := relayRingEncode(relayRingMsg(relayRingKindRing))
	if err != nil {
		t.Fatal(err)
	}
	sealed, err := relayRingSeal(pub, plain)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := relayRingOpen(other, sealed); err == nil {
		t.Error("a ring opened with the wrong key")
	}
	for _, i := range []int{0, 40, 100, len(sealed) - 1} {
		flip := append([]byte(nil), sealed...)
		flip[i] ^= 0x01
		if _, err := relayRingOpen(priv, flip); err == nil {
			t.Errorf("a ring with byte %d flipped opened", i)
		}
	}
	if _, err := relayRingOpen(priv, sealed[:len(sealed)-1]); err == nil {
		t.Error("a short ring opened")
	}
	if _, err := relayRingOpen(priv[:31], sealed); err == nil {
		t.Error("a short private key opened a ring")
	}
	if _, err := relayRingSeal("not base64!", plain); err == nil {
		t.Error("a ring sealed to a key that is not base64")
	}
	tel, err := sealToProfile(pub, plain) // the telephony seal of the same 512 bytes: the same size as a ring
	if err != nil {
		t.Fatal(err)
	}
	telRaw, err := base64.StdEncoding.DecodeString(tel)
	if err != nil || len(telRaw) != relayRingSealedSize {
		t.Fatalf("the telephony blob is %d bytes, %v", len(telRaw), err)
	}
	if _, err := relayRingOpen(priv, telRaw); err == nil {
		t.Error("a telephony-sealed blob opened as a ring: the HKDF info is not domain-separated")
	}
	if _, err := openSealed(priv, base64.StdEncoding.EncodeToString(sealed)); err == nil {
		t.Error("a ring opened as a telephony item: the HKDF info is not domain-separated")
	}
}

func TestRelayRingTargets(t *testing.T) {
	tag := simTag(relayRingTestICCID)
	type tc struct {
		name  string
		setup func(t *testing.T) relayRingState
		class string
		refs  []string // the refs rung, in file order, for "ring"
	}
	// base: one owner (A), the gate switch on, a backed record with an endpoint, user 0 in front.
	base := func(t *testing.T, visibility string, off bool, refs ...string) {
		relayRingBind(t, visibility, off, refs...)
		var ps []relayPair
		for _, r := range refs {
			ps = append(ps, relayRingRecord(t, r, "https://push.example/"+r[:8]))
		}
		relayRingWritePairs(t, ps...)
	}
	cases := []tc{
		{"unbound", func(t *testing.T) relayRingState {
			relayRingWritePairs(t, relayRingRecord(t, relayRingTestRefA, "https://push.example/a"))
			return relayRingState{}
		}, relayRingUnbound, nil},
		{"unbound-other-sim", func(t *testing.T) relayRingState {
			b := simBinding{SubID: 1, ICCID: "89440000000000000942", Label: "x", Visibility: "open",
				Owners: []bindingOwner{{ProfileRef: relayRingTestRefA, TelPub: relayRingPub(t)}}}
			if err := writeBindings([]simBinding{b}, nil); err != nil {
				t.Fatal(err)
			}
			return relayRingState{}
		}, relayRingUnbound, nil},
		{"unbound-damaged", func(t *testing.T) relayRingState {
			if err := os.WriteFile(bindingsPath, []byte("v1\n1|"+relayRingTestICCID+"|!!|open|"+relayRingTestRefA+":x\n"), 0o600); err != nil {
				t.Fatal(err)
			}
			return relayRingState{}
		}, relayRingUnbound, nil},
		{"gate-off", func(t *testing.T) relayRingState {
			base(t, "open", true, relayRingTestRefA)
			emergencyMarkedAtMs.Store(emergencyNowMs() - 1000)
			return relayRingState{OtherCallUp: true, EmergencyRecent: true, FrontUser: 11}
		}, relayRingGateOff, nil},
		{"emergency", func(t *testing.T) relayRingState {
			base(t, "open", false, relayRingTestRefA)
			emergencyMarkedAtMs.Store(emergencyNowMs() - 60*1000)
			return relayRingState{OtherCallUp: true, FrontUser: 11}
		}, relayRingEmergencyClass, nil},
		{"emergency-chooser", func(t *testing.T) relayRingState {
			base(t, "open", false, relayRingTestRefA)
			return relayRingState{EmergencyRecent: true}
		}, relayRingEmergencyClass, nil},
		{"emergency-clock-0", func(t *testing.T) relayRingState {
			base(t, "open", false, relayRingTestRefA)
			emergencyMarkedAtMs.Store(5000)
			emergencyNowMs = func() int64 { return 0 }
			return relayRingState{}
		}, relayRingEmergencyClass, nil},
		{"emergency-expired", func(t *testing.T) relayRingState {
			base(t, "open", false, relayRingTestRefA)
			emergencyMarkedAtMs.Store(emergencyNowMs() - emergencyCallbackWindowMs)
			return relayRingState{}
		}, relayRingRing, []string{relayRingTestRefA}},
		{"other-call", func(t *testing.T) relayRingState {
			base(t, "open", false, relayRingTestRefA)
			return relayRingState{OtherCallUp: true, FrontUser: 11}
		}, relayRingOtherCall, nil},
		{"foreign-session", func(t *testing.T) relayRingState {
			base(t, "open", false, relayRingTestRefA)
			return relayRingState{FrontUser: 11, FrontRef: relayRingTestRefC}
		}, relayRingForeign, nil},
		{"foreign-session-no-live-ref", func(t *testing.T) relayRingState {
			base(t, "open", false, relayRingTestRefA)
			return relayRingState{FrontUser: 11, OwnSessionOK: true}
		}, relayRingForeign, nil},
		{"own-session", func(t *testing.T) relayRingState {
			base(t, "open", false, relayRingTestRefA)
			return relayRingState{FrontUser: 11, FrontRef: relayRingTestRefA}
		}, relayRingOwnSession, nil},
		{"own-session-ok", func(t *testing.T) relayRingState {
			base(t, "open", false, relayRingTestRefA)
			return relayRingState{FrontUser: 11, FrontRef: relayRingTestRefA, OwnSessionOK: true}
		}, relayRingRing, []string{relayRingTestRefA}},
		{"no-pair", func(t *testing.T) relayRingState {
			relayRingBind(t, "open", false, relayRingTestRefA)
			other := relayRingRecord(t, relayRingTestRefA, "https://push.example/o")
			other.Tag = simTag("89440000000000000942")
			relayRingWritePairs(t, other)
			return relayRingState{}
		}, relayRingNoPair, nil},
		{"stale", func(t *testing.T) relayRingState {
			relayRingBind(t, "open", false, relayRingTestRefA)
			// a record of a profile the line does not bind, with an endpoint: relayBacked is false, never rung
			relayRingWritePairs(t, relayRingRecord(t, relayRingTestRefC, "https://push.example/c"))
			return relayRingState{}
		}, relayRingNoPair, nil},
		{"no-endpoint", func(t *testing.T) relayRingState {
			relayRingBind(t, "open", false, relayRingTestRefA)
			relayRingWritePairs(t, relayRingRecord(t, relayRingTestRefA, ""))
			return relayRingState{}
		}, relayRingNoEndpoint, nil},
		{"private", func(t *testing.T) relayRingState {
			base(t, "private", false, relayRingTestRefA)
			return relayRingState{}
		}, relayRingRing, []string{relayRingTestRefA}},
		{"notify", func(t *testing.T) relayRingState {
			base(t, "notify", false, relayRingTestRefA)
			return relayRingState{}
		}, relayRingRing, []string{relayRingTestRefA}},
		{"two-owners", func(t *testing.T) relayRingState {
			base(t, "open", false, relayRingTestRefA, relayRingTestRefB)
			return relayRingState{}
		}, relayRingRing, []string{relayRingTestRefA, relayRingTestRefB}},
		{"endpoint-skipped", func(t *testing.T) relayRingState {
			relayRingBind(t, "open", false, relayRingTestRefA, relayRingTestRefB)
			relayRingWritePairs(t, relayRingRecord(t, relayRingTestRefA, ""),
				relayRingRecord(t, relayRingTestRefB, "https://push.example/b"),
				relayRingRecord(t, relayRingTestRefC, "https://push.example/c"))
			return relayRingState{}
		}, relayRingRing, []string{relayRingTestRefB}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			relayRingFixture(t)
			st := c.setup(t)
			bBefore, _ := os.ReadFile(bindingsPath)
			pBefore, _ := os.ReadFile(relayPairsPath)
			got, class := relayRingTargets(relayRingTestICCID, st)
			if class != c.class {
				t.Fatalf("%s: class %q, want %q", c.name, class, c.class)
			}
			var refs []string
			for _, p := range got {
				if p.Tag != tag || p.Endpoint == "" {
					t.Fatalf("%s: a target of another SIM or with no endpoint", c.name)
				}
				refs = append(refs, p.Ref)
			}
			if strings.Join(refs, ",") != strings.Join(c.refs, ",") {
				t.Fatalf("%s: rang %d record(s), want %d: %v", c.name, len(refs), len(c.refs), refs)
			}
			bAfter, _ := os.ReadFile(bindingsPath)
			pAfter, _ := os.ReadFile(relayPairsPath)
			if !bytes.Equal(bBefore, bAfter) || !bytes.Equal(pBefore, pAfter) {
				t.Fatalf("%s: relayRingTargets wrote a file", c.name)
			}
		})
	}
}

// relayRingPushSetup binds the test SIM to A and B, writes both records with endpoints on srv, and returns them.
func relayRingPushSetup(t *testing.T, srv *httptest.Server) (a, b relayPair, sealed []byte) {
	t.Helper()
	relayRingFixture(t)
	relayRingClient = srv.Client()
	relayRingBind(t, "open", false, relayRingTestRefA, relayRingTestRefB)
	a = relayRingRecord(t, relayRingTestRefA, srv.URL+"/push/relayRingEndpointA")
	b = relayRingRecord(t, relayRingTestRefB, srv.URL+"/push/relayRingEndpointB")
	relayRingWritePairs(t, a, b)
	plain, err := relayRingEncode(relayRingMsg(relayRingKindRing))
	if err != nil {
		t.Fatal(err)
	}
	if sealed, err = relayRingSeal(a.RelayPub, plain); err != nil {
		t.Fatal(err)
	}
	return a, b, sealed
}

// relayRingHas reports whether relay-pairs holds the record for ref.
func relayRingHas(t *testing.T, ref string) bool {
	t.Helper()
	ok, err := hasRelayPair(simTag(relayRingTestICCID), ref)
	if err != nil {
		t.Fatal(err)
	}
	return ok
}

// relayRingCaptureStderr runs fn with os.Stderr sent to a temp file and returns what was written.
func relayRingCaptureStderr(t *testing.T, fn func()) string {
	t.Helper()
	f, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	old := os.Stderr
	os.Stderr = f
	defer func() { os.Stderr = old }()
	fn()
	f.Close()
	out, err := os.ReadFile(f.Name())
	if err != nil {
		t.Fatal(err)
	}
	return string(out)
}

func TestRelayRingPushSent(t *testing.T) {
	var gotTTL, gotCT, gotMethod []string
	var gotBody []byte
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotTTL, gotCT, gotMethod = r.Header.Values("TTL"), r.Header.Values("Content-Type"), []string{r.Method}
		buf := new(bytes.Buffer)
		buf.ReadFrom(r.Body)
		gotBody = buf.Bytes()
		w.WriteHeader(http.StatusCreated)
	}))
	defer srv.Close()
	a, _, sealed := relayRingPushSetup(t, srv)
	if got := relayRingPush(a, sealed); got != "sent" {
		t.Fatalf("201: %q, want sent", got)
	}
	if len(gotTTL) != 1 || gotTTL[0] != "0" {
		t.Fatalf("the push carried TTL %q, want exactly one TTL: 0", gotTTL)
	}
	if len(gotCT) != 1 || gotCT[0] != "application/octet-stream" || gotMethod[0] != http.MethodPost {
		t.Fatalf("the push was %v with Content-Type %q", gotMethod, gotCT)
	}
	if !bytes.Equal(gotBody, sealed) {
		t.Fatalf("the body was %d bytes, not the %d sealed bytes", len(gotBody), len(sealed))
	}
	if !relayRingHas(t, relayRingTestRefA) {
		t.Fatal("201 dropped the record")
	}
	if got := relayRingPush(a, sealed[:100]); got != "failed" {
		t.Fatalf("a body that is not one sealed ring: %q, want failed", got)
	}
}

func TestRelayRingPushGone(t *testing.T) {
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "unknown or expired endpoint", http.StatusNotFound)
	}))
	defer srv.Close()
	a, _, sealed := relayRingPushSetup(t, srv)
	if got := relayRingPush(a, sealed); got != "gone" {
		t.Fatalf("404: %q, want gone", got)
	}
	if relayRingHas(t, relayRingTestRefA) {
		t.Fatal("404 kept the record of the endpoint that is gone")
	}
	if !relayRingHas(t, relayRingTestRefB) {
		t.Fatal("404 dropped another owner's record")
	}
}

func TestRelayRingPushUnavailable(t *testing.T) {
	for _, code := range []int{http.StatusServiceUnavailable, http.StatusTooManyRequests, http.StatusOK} {
		srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Retry-After", "1")
			w.WriteHeader(code)
		}))
		a, _, sealed := relayRingPushSetup(t, srv)
		if got := relayRingPush(a, sealed); got != "failed" {
			t.Fatalf("%d: %q, want failed", code, got)
		}
		if !relayRingHas(t, relayRingTestRefA) {
			t.Fatalf("%d dropped the record", code)
		}
		srv.Close()
	}
}

func TestRelayRingPushTransport(t *testing.T) {
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusCreated)
	}))
	a, _, sealed := relayRingPushSetup(t, srv)
	srv.Close()
	if got := relayRingPush(a, sealed); got != "failed" {
		t.Fatalf("a closed server: %q, want failed", got)
	}
	if !relayRingHas(t, relayRingTestRefA) {
		t.Fatal("a transport error dropped the record")
	}
	plain := a
	plain.Endpoint = strings.Replace(a.Endpoint, "https://", "http://", 1)
	if got := relayRingPush(plain, sealed); got != "failed" {
		t.Fatalf("an http:// endpoint: %q, want failed", got)
	}
}

func TestRelayRingPushRedirect(t *testing.T) {
	var hits atomic.Int32
	second := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		w.WriteHeader(http.StatusCreated)
	}))
	defer second.Close()
	first := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, second.URL+"/elsewhere", http.StatusTemporaryRedirect)
	}))
	defer first.Close()
	a, _, sealed := relayRingPushSetup(t, first)
	got := relayRingPush(a, sealed)
	if n := hits.Load(); n != 0 {
		t.Fatalf("the redirect was followed: the second server received %d request(s)", n)
	}
	if got != "failed" {
		t.Fatalf("a 307: %q, want failed", got)
	}
	if !relayRingHas(t, relayRingTestRefA) {
		t.Fatal("a 307 dropped the record")
	}
}

func TestRelayRingPushLog(t *testing.T) {
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "unknown or expired endpoint", http.StatusNotFound)
	}))
	defer srv.Close()
	a, _, sealed := relayRingPushSetup(t, srv)
	var got string
	out := relayRingCaptureStderr(t, func() { got = relayRingPush(a, sealed) })
	if got != "gone" {
		t.Fatalf("404: %q, want gone", got)
	}
	if !strings.Contains(out, "relay-ring push: gone") {
		t.Fatalf("the log does not hold the class: %q", out)
	}
	for what, s := range map[string]string{"endpoint": a.Endpoint, "endpoint path": "relayRingEndpointA",
		"tag": a.Tag, "ref": a.Ref, "status body": "unknown or expired"} {
		if strings.Contains(out, s) {
			t.Fatalf("the push log holds the %s: %q", what, out)
		}
	}
	if n := strings.Count(out, "relay-ring push:"); n != 1 {
		t.Fatalf("%d push lines, want one: %q", n, out)
	}
}
