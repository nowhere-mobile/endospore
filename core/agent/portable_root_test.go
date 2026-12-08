package main

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"reflect"
	"strings"
	"testing"

	"golang.org/x/crypto/hkdf"
)

// NWP-20261223-09: portable Keystore keys, slice 1 -- the key-root envelope (portable_root.go). Every test uses its
// own profile name, and fido2KeyAssertFn is stubbed and counted: no key is ever touched.

type portRootCall struct {
	CredID string
	UV     bool
}

// portRootStub replaces the assertion for one test; answer maps a base64 CredID to its hmac (absent: a CTAP-level
// rejection, the "that credential is not on this key" answer). It returns the recorded calls.
func portRootStub(t *testing.T, answer map[string][]byte) *[]portRootCall {
	t.Helper()
	calls := &[]portRootCall{}
	adoptStub(t, func(credID, salt []byte, uv bool) ([]byte, error) {
		c := base64.StdEncoding.EncodeToString(credID)
		*calls = append(*calls, portRootCall{c, uv})
		if h, ok := answer[c]; ok {
			return h, nil
		}
		return nil, errors.New("CTAP2_ERR_NO_CREDENTIALS")
	})
	return calls
}

// portRootTestKey derives a key the way §7.1 specifies it, independently of portable_root.go.
func portRootTestKey(t *testing.T, info string, ikm ...[]byte) []byte {
	t.Helper()
	r := hkdf.New(sha256.New, bytes.Join(ikm, nil), nil, []byte(info))
	out := make([]byte, 32)
	if _, err := io.ReadFull(r, out); err != nil {
		t.Fatal(err)
	}
	return out
}

// portRootTestOpen opens an envelope with an independently built AD: "nowhere-portroot" || 1 || RecoveryRef || Gen.
func portRootTestOpen(t *testing.T, key []byte, wrapped, rref string, gen uint64) ([]byte, bool) {
	t.Helper()
	ct, err := base64.StdEncoding.DecodeString(wrapped)
	if err != nil {
		return nil, false
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		t.Fatal(err)
	}
	if len(ct) < gcm.NonceSize() {
		return nil, false
	}
	ad := append([]byte("nowhere-portroot"), 1)
	ad = append(ad, rref...)
	ad = binary.BigEndian.AppendUint64(ad, gen)
	pt, err := gcm.Open(nil, ct[:gcm.NonceSize()], ct[gcm.NonceSize():], ad)
	return pt, err == nil
}

func portRootB64(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }

// portRootSalt is a 32-byte salt, as enrollFido2 requires.
func portRootSalt(cred string) string {
	s := sha256.Sum256([]byte("salt-" + cred))
	return base64.StdEncoding.EncodeToString(s[:])
}

func portRootKeyFor(t *testing.T, cred string, uv bool) portRootKeyIn {
	t.Helper()
	return portRootKeyIn{Info: fido2SlotInfo{CredID: portRootB64(cred), Salt: portRootSalt(cred), UV: uv,
		Added: 1700000000, Label: "key " + cred, Transport: "usb"}, HMAC: adoptRandom(t, fido2HMACLen)}
}

// portRootBare is a vault with a recovery ref and a fresh DK and key-root, for the tests that need no store.
func portRootBare(t *testing.T, name string) (*vault, []byte, []byte) {
	t.Helper()
	root, gen, err := portRootMake()
	if err != nil || len(root) != 32 || gen != 1 {
		t.Fatalf("portRootMake = %d bytes, gen %d, %v; want 32 bytes, gen 1", len(root), gen, err)
	}
	return &vault{V: 1, Slots: []keyslot{{Kind: "pass", Wrapped: "x"}}, RecoveryRef: "rref-" + name}, adoptRandom(t, 32), root
}

func portRootClone(t *testing.T, v *vault) *vault {
	t.Helper()
	nv, ok := parseVault(serializeVault(v))
	if !ok {
		t.Fatal("control failed: the vault does not round-trip")
	}
	return nv
}

// portRootHead reads the profile's stored head under (name, pass) and checks its signature under dk.
func portRootHead(t *testing.T, base, name, pass string, dk []byte) *vault {
	t.Helper()
	v, ok := parseVault(getHeadBlob(base, getRef(base, headKey(base, name, pass))))
	if !ok {
		t.Fatalf("no vault head under the passphrase")
	}
	if !verifyVault(v, dk) {
		t.Fatal("the stored head does not verify under the DK")
	}
	return v
}

// portRootPublish changes the stored head, signs it and publishes it at the profile ref AND the recovery ref, as a
// caller of these functions does.
func portRootPublish(t *testing.T, base, name, pass string, dk []byte, change func(v *vault)) *vault {
	t.Helper()
	v := portRootHead(t, base, name, pass, dk)
	change(v)
	signVault(v, dk)
	vh := postBlob(base, serializeVault(v))
	putHead(base, name, pass, vh)
	putRef(base, v.RecoveryRef, vh)
	return portRootHead(t, base, name, pass, dk)
}

// portRootWantOpen opens v and wants root at gen 1.
func portRootWantOpen(t *testing.T, what string, v *vault, dk, root []byte, login *portRootLogin) {
	t.Helper()
	got, gen, err := portRootOpen(v, dk, login)
	if err != nil {
		t.Fatalf("%s: portRootOpen: %v", what, err)
	}
	if !bytes.Equal(got, root) || gen != 1 {
		t.Fatalf("%s: portRootOpen returned another root (gen %d)", what, gen)
	}
}

// portRootKeyFixture: a vault whose only login key slot is a security key (enrollFido2 drops the pass slot), a
// key-root sealed for that key alone and published. Returns the recovery phrase, the DK, the key and the root.
func portRootKeyFixture(t *testing.T, base, name, pass string) (string, []byte, portRootKeyIn, []byte) {
	t.Helper()
	mn := createVault(base, name, pass)
	if mn == "" {
		t.Fatal("createVault returned no recovery phrase")
	}
	in := portRootKeyFor(t, name, true)
	if err := enrollFido2(base, name, pass, in.Info.CredID, in.Info.Salt, hex.EncodeToString(in.HMAC), true, "usb", nil); err != nil {
		t.Fatalf("enrollFido2: %v", err)
	}
	t.Setenv("NOWHERE_FIDO2_HMAC", hex.EncodeToString(in.HMAC))
	dk := resolveDK(base, name, pass, nil)
	if dk == nil {
		t.Fatal("control failed: pass + key does not open the vault")
	}
	os.Unsetenv("NOWHERE_FIDO2_HMAC")
	root, gen, _ := portRootMake()
	v := portRootPublish(t, base, name, pass, dk, func(v *vault) {
		in.Info = listFido2Slots(v)[0]
		if err := portRootSeal(v, dk, root, gen, []portRootKeyIn{in}); err != nil {
			t.Fatalf("portRootSeal: %v", err)
		}
	})
	if v.PortRoot == nil || len(v.PortRoot.Keys) != 1 || v.PortRoot.DK != "" {
		t.Fatal("control failed: the published head does not hold exactly one key record")
	}
	return mn, dk, in, root
}

// T1: the DK-only envelope seals and opens; a nil field changes nothing in the serialised head.
func TestPortRootDKOnlySealAndOpen(t *testing.T) {
	v, dk, root := portRootBare(t, "portroott1")
	if strings.Contains(string(serializeVault(v)), "port_root") {
		t.Fatal("a vault without the field serialises a port_root key: old heads would not stay byte-identical")
	}
	calls := portRootStub(t, nil)
	if _, _, err := portRootOpen(v, dk, nil); !errors.Is(err, errPortRootNone) {
		t.Fatalf("no field: %v, want errPortRootNone", err)
	}
	if err := portRootSeal(v, dk, root, 1, nil); err != nil {
		t.Fatal(err)
	}
	if v.PortRoot.V != 1 || v.PortRoot.Gen != 1 || v.PortRoot.On || v.PortRoot.DK == "" || len(v.PortRoot.Keys) != 0 {
		t.Fatalf("sealed field = %+v; want v1, gen 1, off, one DK-only envelope, no records", *v.PortRoot)
	}
	portRootWantOpen(t, "DK-only", v, dk, root, nil)
	if len(*calls) != 0 {
		t.Fatalf("a DK-only envelope asked the key %d times", len(*calls))
	}
	if _, _, err := portRootOpen(v, adoptRandom(t, 32), nil); err == nil || errors.Is(err, errPortRootNoKey) {
		t.Fatalf("a wrong DK: %v, want an authentication error", err)
	}
	other := portRootClone(t, v)
	other.RecoveryRef = "rref-another-profile"
	if _, _, err := portRootOpen(other, dk, nil); err == nil {
		t.Fatal("the envelope opened under another profile's recovery ref")
	}
	badv := portRootClone(t, v)
	badv.PortRoot.V = 2
	if _, _, err := portRootOpen(badv, dk, nil); err == nil {
		t.Fatal("an unsupported envelope version opened")
	}
	bad := portRootClone(t, v)
	bad.PortRoot.DK = "not base64!"
	if _, _, err := portRootOpen(bad, dk, nil); err == nil {
		t.Fatal("a malformed envelope opened")
	}
	if err := portRootSeal(&vault{}, dk, root, 1, nil); err == nil {
		t.Fatal("portRootSeal accepted a vault with an empty RecoveryRef")
	}
	if err := portRootSeal(v, dk, root[:16], 1, nil); err == nil {
		t.Fatal("portRootSeal accepted a 16-byte key-root")
	}
}

// T2: a DK-only envelope opens after the real rotateVault and the real recoverVault, and opens under the key §7.1
// specifies (HKDF(DK, "nowhere-portroot-dk-v1")), never a passphrase KEK.
func TestPortRootSurvivesRotateAndRecover(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass, pass2, pass3 = "portroott2", "portroot t2 first passphrase", "portroot t2 second one", "portroot t2 third"
	mn := createVault(base, name, pass)
	dk := resolveDK(base, name, pass, nil)
	if mn == "" || dk == nil {
		t.Fatal("control failed: no vault")
	}
	root, gen, _ := portRootMake()
	portRootPublish(t, base, name, pass, dk, func(v *vault) {
		if err := portRootSeal(v, dk, root, gen, nil); err != nil {
			t.Fatal(err)
		}
	})
	check := func(what string, v *vault) {
		t.Helper()
		if v.PortRoot == nil {
			t.Fatalf("%s: the head lost port_root", what)
		}
		portRootWantOpen(t, what, v, dk, root, nil)
		got, ok := portRootTestOpen(t, portRootTestKey(t, "nowhere-portroot-dk-v1", dk), v.PortRoot.DK, v.RecoveryRef, 1)
		if !ok || !bytes.Equal(got, root) {
			t.Fatalf("%s: the DK-only envelope does not open under HKDF(DK, nowhere-portroot-dk-v1)", what)
		}
	}
	if _, err := rotateVault(base, name, pass, pass2, nil, true); err != nil {
		t.Fatalf("rotateVault: %v", err)
	}
	check("after a passphrase change", portRootHead(t, base, name, pass2, dk))
	if err := recoverVault(base, name, mn, pass3); err != nil {
		t.Fatalf("recoverVault: %v", err)
	}
	takeRecoverCarry()
	check("after a recovery", portRootHead(t, base, name, pass3, dk))
}

// T3: after a recovery the vault has no fido2 login slot; the original security key still opens its record.
func TestPortRootRecoveryKeyOpensRecordWithNoLoginSlot(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass, newpass = "portroott3", "portroot t3 passphrase", "portroot t3 after recovery"
	mn, dk, in, root := portRootKeyFixture(t, base, name, pass)
	if err := recoverVault(base, name, mn, newpass); err != nil {
		t.Fatalf("recoverVault: %v", err)
	}
	takeRecoverCarry()
	nv := portRootHead(t, base, name, newpass, dk)
	if n := len(listFido2Slots(nv)); n != 0 {
		t.Fatalf("control failed: the recovered vault still has %d fido2 login slots", n)
	}
	calls := portRootStub(t, map[string][]byte{in.Info.CredID: in.HMAC})
	portRootWantOpen(t, "the original key after a recovery", nv, dk, root, nil)
	if len(*calls) != 1 || (*calls)[0] != (portRootCall{in.Info.CredID, true}) {
		t.Fatalf("assertions = %+v; want one, with the record's credential and uv", *calls)
	}
}

// T4: the real rotateVault with that key absent drops its login slot (a pass slot stays beside it, as
// adoptAddKeyKeepingPass builds it); the same key then opens its record.
func TestPortRootAbsentKeyRotationThenKeyOpens(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass, newpass = "portroott4", "portroot t4 passphrase", "portroot t4 changed passphrase"
	h := adoptAddKeyKeepingPass(t, base, name, pass)
	dk := resolveDK(base, name, pass, nil)
	root, gen, _ := portRootMake()
	var in portRootKeyIn
	portRootPublish(t, base, name, pass, dk, func(v *vault) {
		in = portRootKeyIn{Info: listFido2Slots(v)[0], HMAC: h}
		if err := portRootSeal(v, dk, root, gen, []portRootKeyIn{in}); err != nil {
			t.Fatal(err)
		}
	})
	os.Unsetenv("NOWHERE_FIDO2_HMAC") // the key is absent at the change
	if _, err := rotateVault(base, name, pass, newpass, nil, true); err != nil {
		t.Fatalf("rotateVault: %v", err)
	}
	nv := portRootHead(t, base, name, newpass, dk)
	if n := len(listFido2Slots(nv)); n != 0 {
		t.Fatalf("control failed: the absent key's login slot was not dropped (%d left)", n)
	}
	calls := portRootStub(t, map[string][]byte{in.Info.CredID: h})
	portRootWantOpen(t, "the key after a change made without it", nv, dk, root, nil)
	if len(*calls) != 1 {
		t.Fatalf("assertions = %+v; want one", *calls)
	}
}

// T5: each record asserts with its own uv.
func TestPortRootEachRecordAssertsWithItsOwnUV(t *testing.T) {
	v, dk, root := portRootBare(t, "portroott5")
	k1, k2 := portRootKeyFor(t, "t5-uv", true), portRootKeyFor(t, "t5-nouv", false)
	if err := portRootSeal(v, dk, root, 1, []portRootKeyIn{k1, k2}); err != nil {
		t.Fatal(err)
	}
	calls := portRootStub(t, map[string][]byte{k2.Info.CredID: k2.HMAC})
	portRootWantOpen(t, "the second key", v, dk, root, nil)
	want := []portRootCall{{k1.Info.CredID, true}, {k2.Info.CredID, false}}
	if !reflect.DeepEqual(*calls, want) {
		t.Fatalf("assertions = %+v; want %+v (each record with its own uv)", *calls, want)
	}
}

// T6: the sign-in's assertion is reused when its CredID and Salt match a record: no second touch.
func TestPortRootLoginAssertionIsReused(t *testing.T) {
	v, dk, root := portRootBare(t, "portroott6")
	k1, k2 := portRootKeyFor(t, "t6-a", false), portRootKeyFor(t, "t6-b", true)
	if err := portRootSeal(v, dk, root, 1, []portRootKeyIn{k1, k2}); err != nil {
		t.Fatal(err)
	}
	calls := portRootStub(t, map[string][]byte{k2.Info.CredID: k2.HMAC})
	cred, _ := base64.StdEncoding.DecodeString(k2.Info.CredID)
	salt, _ := base64.StdEncoding.DecodeString(k2.Info.Salt)
	h, err := fido2KeyAssertFn(cred, salt, true) // the sign-in's own assertion
	if err != nil || len(*calls) != 1 {
		t.Fatal("control failed: the sign-in assertion")
	}
	portRootWantOpen(t, "the sign-in's key", v, dk, root, &portRootLogin{CredID: k2.Info.CredID, Salt: k2.Info.Salt, HMAC: h})
	if len(*calls) != 1 {
		t.Fatalf("portRootOpen asserted %d more times; the sign-in's assertion matched a record", len(*calls)-1)
	}
	// Same credential, another salt: not the record's assertion, so it is not reused.
	*calls = nil
	portRootWantOpen(t, "another salt", v, dk, root, &portRootLogin{CredID: k2.Info.CredID, Salt: portRootB64("other"), HMAC: h})
	if len(*calls) == 0 {
		t.Fatal("an assertion over another salt was reused")
	}
}

// T7: no DK-only envelope while a security key is enrolled; it returns after the last removal.
func TestPortRootNoDKEnvelopeWhileAKeyIsEnrolled(t *testing.T) {
	v, dk, root := portRootBare(t, "portroott7")
	k1, k2 := portRootKeyFor(t, "t7-a", false), portRootKeyFor(t, "t7-b", false)
	calls := portRootStub(t, nil)
	if err := portRootSeal(v, dk, root, 1, []portRootKeyIn{k1}); err != nil {
		t.Fatal(err)
	}
	if v.PortRoot.DK != "" {
		t.Fatal("portRootSeal with a security key wrote a DK-only envelope")
	}
	if err := portRootSeal(v, dk, root, 1, nil); err != nil || v.PortRoot.DK == "" {
		t.Fatalf("control failed: the DK-only envelope (%v)", err)
	}
	if err := portRootSetOn(v, true); err != nil {
		t.Fatal(err)
	}
	if err := portRootAddKey(v, dk, root, k1); err != nil {
		t.Fatal(err)
	}
	if v.PortRoot.DK != "" {
		t.Fatal("THE DK-ONLY ENVELOPE SURVIVED THE FIRST SECURITY KEY: the passphrase alone opens the key-root")
	}
	if !v.PortRoot.On || len(v.PortRoot.Keys) != 1 {
		t.Fatal("portRootAddKey lost the switch or the record")
	}
	if _, _, err := portRootOpen(v, dk, nil); !errors.Is(err, errPortRootNoKey) {
		t.Fatalf("with no key answering: %v, want errPortRootNoKey", err)
	}
	before := portRootClone(t, v).PortRoot
	if err := portRootAddKey(v, dk, root, k1); err == nil || !reflect.DeepEqual(v.PortRoot, before) {
		t.Fatal("a second record for the same key was accepted, or the field changed")
	}
	if err := portRootAddKey(v, dk, root, k2); err != nil || v.PortRoot.DK != "" {
		t.Fatalf("the second key: %v, DK-only envelope %q", err, v.PortRoot.DK)
	}
	if err := portRootRemoveKey(v, dk, root, k1.Info.CredID); err != nil || v.PortRoot.DK != "" || len(v.PortRoot.Keys) != 1 {
		t.Fatalf("removing one of two keys: %v; want one record and no DK-only envelope", err)
	}
	before = portRootClone(t, v).PortRoot
	if err := portRootRemoveKey(v, dk, root, k1.Info.CredID); err == nil || !reflect.DeepEqual(v.PortRoot, before) {
		t.Fatal("removing an absent record was accepted, or the field changed")
	}
	if err := portRootRemoveKey(v, dk, root, k2.Info.CredID); err != nil {
		t.Fatal(err)
	}
	if v.PortRoot.DK == "" || len(v.PortRoot.Keys) != 0 || !v.PortRoot.On {
		t.Fatalf("after the last removal: %+v; want the DK-only envelope back, the switch kept", *v.PortRoot)
	}
	portRootWantOpen(t, "after the last removal", v, dk, root, nil)
	if len(*calls) != 1 {
		t.Fatalf("assertions = %d; want the one of the open with no key answering", len(*calls))
	}
	// Switch off keeps the envelope (answer 6 (a)); discard removes the field (answer 10 (b)).
	if err := portRootSetOn(v, false); err != nil || v.PortRoot == nil || v.PortRoot.DK == "" {
		t.Fatal("switch off dropped the envelope")
	}
	portRootDiscard(v)
	if v.PortRoot != nil {
		t.Fatal("portRootDiscard kept the field")
	}
	if err := portRootSetOn(v, true); !errors.Is(err, errPortRootNone) {
		t.Fatalf("portRootSetOn with no field: %v", err)
	}
}

// T8: tamper is refused: a flipped Wrapped and a changed Gen at portRootOpen (the AD), the cleartext UV at the
// head's signature.
func TestPortRootTamperRefused(t *testing.T) {
	v, dk, root := portRootBare(t, "portroott8")
	if err := portRootSeal(v, dk, root, 1, nil); err != nil {
		t.Fatal(err)
	}
	signVault(v, dk)
	flip := func(s string) string {
		b, _ := base64.StdEncoding.DecodeString(s)
		b[len(b)-1] ^= 1
		return base64.StdEncoding.EncodeToString(b)
	}
	refused := func(what string, tv *vault, stub map[string][]byte) {
		t.Helper()
		portRootStub(t, stub)
		got, _, err := portRootOpen(tv, dk, nil)
		if err == nil || got != nil {
			t.Fatalf("%s: the envelope opened", what)
		}
		if errors.Is(err, errPortRootNoKey) {
			t.Fatalf("%s: a tampered envelope reads as no key: %v", what, err)
		}
	}
	w := portRootClone(t, v)
	w.PortRoot.DK = flip(w.PortRoot.DK)
	refused("DK-only Wrapped flipped", w, nil)
	g := portRootClone(t, v)
	g.PortRoot.Gen = 2
	refused("Gen changed", g, nil)

	kv, _, _ := portRootBare(t, "portroott8k")
	k := portRootKeyFor(t, "t8", true)
	if err := portRootSeal(kv, dk, root, 1, []portRootKeyIn{k}); err != nil {
		t.Fatal(err)
	}
	signVault(kv, dk)
	r := portRootClone(t, kv)
	r.PortRoot.Keys[0].Wrapped = flip(r.PortRoot.Keys[0].Wrapped)
	refused("record Wrapped flipped", r, map[string][]byte{k.Info.CredID: k.HMAC})
	rg := portRootClone(t, kv)
	rg.PortRoot.Gen = 7
	refused("record Gen changed", rg, map[string][]byte{k.Info.CredID: k.HMAC})
	u := portRootClone(t, kv)
	u.PortRoot.Keys[0].UV = false
	if verifyVault(u, dk) {
		t.Fatal("the head still verifies with a record's cleartext UV flipped")
	}
	if !verifyVault(portRootClone(t, kv), dk) {
		t.Fatal("control failed: the untouched head does not verify")
	}
}

// T9: a recovery without the security key keeps its record sealed: no root, errPortRootNoKey, the field unchanged.
func TestPortRootRecoveryWithoutKeyKeepsRecordSealed(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass, newpass = "portroott9", "portroot t9 passphrase", "portroot t9 after recovery"
	mn, dk, _, _ := portRootKeyFixture(t, base, name, pass)
	sealed := portRootHead(t, base, name, pass, dk).PortRoot
	if err := recoverVault(base, name, mn, newpass); err != nil {
		t.Fatalf("recoverVault: %v", err)
	}
	takeRecoverCarry()
	nv := portRootHead(t, base, name, newpass, dk)
	calls := portRootStub(t, nil) // another key, or none: the CTAP rejection
	got, _, err := portRootOpen(nv, dk, nil)
	if got != nil || !errors.Is(err, errPortRootNoKey) {
		t.Fatalf("without the key: root %v, %v; want no root and errPortRootNoKey", got != nil, err)
	}
	if len(*calls) != 1 {
		t.Fatalf("assertions = %d, want 1", len(*calls))
	}
	if !reflect.DeepEqual(nv.PortRoot, sealed) {
		t.Fatal("the recovery changed the sealed field")
	}
}

// The security-key record opens under HKDF(DK || hmac, "nowhere-portroot-fido2-v1") -- not kekFido2's label.
func TestPortRootKeyDerivationLabels(t *testing.T) {
	v, dk, root := portRootBare(t, "portroottk")
	k := portRootKeyFor(t, "tk", false)
	if err := portRootSeal(v, dk, root, 1, []portRootKeyIn{k}); err != nil {
		t.Fatal(err)
	}
	rec := v.PortRoot.Keys[0]
	got, ok := portRootTestOpen(t, portRootTestKey(t, "nowhere-portroot-fido2-v1", dk, k.HMAC), rec.Wrapped, v.RecoveryRef, 1)
	if !ok || !bytes.Equal(got, root) {
		t.Fatal("the record does not open under HKDF(DK || hmac, nowhere-portroot-fido2-v1)")
	}
	if rec.CredID != k.Info.CredID || rec.Salt != k.Info.Salt || rec.UV != k.Info.UV || rec.Added != k.Info.Added ||
		rec.Label != k.Info.Label || rec.Transport != k.Info.Transport {
		t.Fatalf("record metadata %+v; want the enrolment's six values", rec)
	}
}

// A dead USB link or no key on the port ends the attempt after one assertion; any other error tries the next.
func TestPortRootTransportErrorsEndTheAttempt(t *testing.T) {
	v, dk, root := portRootBare(t, "portroottx")
	k1, k2 := portRootKeyFor(t, "tx-a", false), portRootKeyFor(t, "tx-b", false)
	if err := portRootSeal(v, dk, root, 1, []portRootKeyIn{k1, k2}); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		what  string
		cause error
	}{{"dead link", &hidLinkError{err: errors.New("read: EIO")}}, {"no hidraw", errNoFidoHidraw}} {
		n := 0
		adoptStub(t, func(credID, salt []byte, uv bool) ([]byte, error) { n++; return nil, c.cause })
		got, _, err := portRootOpen(v, dk, nil)
		if got != nil || !errors.Is(err, errPortRootNoKey) || n != 1 {
			t.Fatalf("%s: root %v, %v after %d assertions; want no root, errPortRootNoKey, one assertion", c.what, got != nil, err, n)
		}
		var le *hidLinkError
		if !errors.Is(err, c.cause) && !errors.As(err, &le) {
			t.Fatalf("%s: the transport cause is not in the error chain: %v", c.what, err)
		}
	}
	calls := portRootStub(t, nil)
	if got, _, err := portRootOpen(v, dk, nil); got != nil || !errors.Is(err, errPortRootNoKey) || len(*calls) != 2 {
		t.Fatalf("every record rejected: %v after %d assertions; want errPortRootNoKey after 2", err, len(*calls))
	}
}
