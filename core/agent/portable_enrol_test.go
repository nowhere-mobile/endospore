package main

import (
	"bytes"
	"encoding/hex"
	"errors"
	"os"
	"reflect"
	"strings"
	"testing"
)

// NWP-20261229-12: the envelope record of a security key enrolled or removed later (portable_enrol.go, the two
// publishKeyslotVault edits in fido2.go; docs/portable-keys.md §7.1, answer 16 (a)(i)). The real enrollFido2 and
// removeFido2KeyTapped run over a test store; every test has its own profile, and fido2KeyAssertFn fails the test if
// anything calls it: opening the key-root for a record never asserts a key.

// peNoAssert stubs the USB assertion to fail the test, and returns the count of calls.
func peNoAssert(t *testing.T) *int {
	t.Helper()
	n := new(int)
	adoptStub(t, func(credID, salt []byte, uv bool) ([]byte, error) {
		*n++
		t.Errorf("fido2KeyAssertFn was called while a record was added or removed (CredID %d bytes)", len(credID))
		return nil, errors.New("no assertion at an enrolment or a removal")
	})
	return n
}

// peEnrol runs the real enrollFido2 for in (USB) and returns what it logged.
func peEnrol(t *testing.T, base, name, pass string, in portRootKeyIn) string {
	t.Helper()
	var err error
	log := portStageCapture(t, func() {
		err = enrollFido2(base, name, pass, in.Info.CredID, in.Info.Salt, hex.EncodeToString(in.HMAC), in.Info.UV, "usb", nil)
	})
	if err != nil {
		t.Fatalf("enrollFido2: %v", err)
	}
	return log
}

// peRemove runs the real removeFido2KeyTapped for credID with tap and returns what it logged.
func peRemove(t *testing.T, base, name, pass, credID string, tap []byte) string {
	t.Helper()
	var err error
	log := portStageCapture(t, func() { _, err = removeFido2KeyTapped(base, name, pass, credID, tap, nil) })
	if err != nil {
		t.Fatalf("removeFido2KeyTapped: %v", err)
	}
	return log
}

// peLog returns the portable-keys lines of log.
func peLog(log string) []string {
	var out []string
	for _, l := range strings.Split(log, "\n") {
		if strings.Contains(l, "portable keys") {
			out = append(out, l)
		}
	}
	return out
}

func peWantLog(t *testing.T, what, log, want string) {
	t.Helper()
	got := peLog(log)
	if len(got) != 1 || got[0] != "[logind] portable keys: "+want {
		t.Fatalf("%s: portable keys log = %q, want one line %q", what, got, want)
	}
}

// peHasSlot reports whether the head holds a fido2 slot for credID.
func peHasSlot(t *testing.T, base, name, pass, credID string) bool {
	t.Helper()
	for _, s := range adoptHeadSlots(t, base, name, pass) {
		if s.CredID == credID {
			return true
		}
	}
	return false
}

// peRecord returns the head's envelope record for credID, or nil.
func peRecord(v *vault, credID string) *portRootKey {
	if v.PortRoot == nil {
		return nil
	}
	for i := range v.PortRoot.Keys {
		if v.PortRoot.Keys[i].CredID == credID {
			return &v.PortRoot.Keys[i]
		}
	}
	return nil
}

// peLogin is the login of in for portRootOpen's no-assertion path.
func peLogin(in portRootKeyIn) *portRootLogin {
	return &portRootLogin{CredID: in.Info.CredID, Salt: in.Info.Salt, HMAC: in.HMAC}
}

// peDKOnlyProfile makes a passphrase profile whose head holds a DK-only key-root, switched on. It returns the DK and
// the root.
func peDKOnlyProfile(t *testing.T, base, name, pass string) ([]byte, []byte) {
	t.Helper()
	var root []byte
	_, dk := portStageProfile(t, base, name, pass, func(v *vault, dk []byte) {
		r, gen, err := portRootMake()
		if err != nil {
			t.Fatal(err)
		}
		root = r
		if err := portRootSeal(v, dk, r, gen, nil); err != nil {
			t.Fatalf("portRootSeal: %v", err)
		}
		v.PortRoot.On = true
	})
	return dk, root
}

// peTwoSlots makes a profile with login slots for k1 and k2 (k2 enrolled with k1's cached hmac) and no key-root,
// then publishes a key-root sealed with records for keys alone. It returns the DK and the root.
func peTwoSlots(t *testing.T, base, name, pass string, k1, k2 portRootKeyIn, keys ...portRootKeyIn) ([]byte, []byte) {
	t.Helper()
	if createVault(base, name, pass) == "" {
		t.Fatal("createVault returned no recovery phrase")
	}
	peEnrol(t, base, name, pass, k1)
	t.Setenv("NOWHERE_FIDO2_HMAC", hex.EncodeToString(k1.HMAC))
	peEnrol(t, base, name, pass, k2)
	dk := resolveDK(base, name, pass, nil)
	if dk == nil {
		t.Fatal("control failed: pass + key 1 does not open the vault")
	}
	root, gen, _ := portRootMake()
	portRootPublish(t, base, name, pass, dk, func(v *vault) {
		var ins []portRootKeyIn
		for _, in := range keys {
			for _, s := range listFido2Slots(v) {
				if s.CredID == in.Info.CredID {
					in.Info = s
				}
			}
			ins = append(ins, in)
		}
		if err := portRootSeal(v, dk, root, gen, ins); err != nil {
			t.Fatalf("portRootSeal: %v", err)
		}
	})
	return dk, root
}

// E1, E5: a DK-only root -- the first enrolment adds the new key's record, with the enrolment's metadata; the DK-only
// envelope is gone; the new key's hmac opens the same root at the same generation.
func TestPortRootEnrolAddsRecordFromDK(t *testing.T) {
	base, _ := adoptSetup(t)
	calls := peNoAssert(t)
	const name, pass = "portenrolt1", "portenrol t1 passphrase"
	dk, root := peDKOnlyProfile(t, base, name, pass)
	in := portRootKeyFor(t, name, true)
	log := peEnrol(t, base, name, pass, in)
	v := portRootHead(t, base, name, pass, dk)
	if !peHasSlot(t, base, name, pass, in.Info.CredID) {
		t.Fatal("the login slot did not land")
	}
	if v.PortRoot == nil {
		t.Fatal("the enrolment dropped the port_root field")
	}
	if v.PortRoot.DK != "" {
		t.Fatal("the DK-only envelope is still there beside the first record (§7.1 forbids it)")
	}
	if len(v.PortRoot.Keys) != 1 {
		t.Fatalf("port_root holds %d records, want 1", len(v.PortRoot.Keys))
	}
	rec := v.PortRoot.Keys[0]
	slot := listFido2Slots(v)[0]
	if rec.CredID != slot.CredID || rec.Salt != slot.Salt || rec.UV != slot.UV || rec.Added != slot.Added ||
		rec.Label != slot.Label || rec.Transport != "usb" || !v.PortRoot.On || v.PortRoot.Gen != 1 {
		t.Fatalf("the record does not carry the enrolment's metadata, or the field changed: %+v", rec)
	}
	peWantLog(t, "first enrolment over a DK-only root", log, "enrol record added")
	portRootWantOpen(t, "the new key's hmac", v, dk, root, peLogin(in))
	if *calls != 0 {
		t.Fatalf("%d assertions", *calls)
	}
}

// A one-record root and key 1's cached hmac: key 2 gets its record; both open the same root at the same Gen.
func TestPortRootEnrolAddsSecondKey(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass = "portenrolt2", "portenrol t2 passphrase"
	_, dk, k1, root := portRootKeyFixture(t, base, name, pass)
	calls := peNoAssert(t)
	t.Setenv("NOWHERE_FIDO2_HMAC", hex.EncodeToString(k1.HMAC))
	k2 := portRootKeyFor(t, name+"-2", false)
	log := peEnrol(t, base, name, pass, k2)
	v := portRootHead(t, base, name, pass, dk)
	if len(v.PortRoot.Keys) != 2 || peRecord(v, k1.Info.CredID) == nil || peRecord(v, k2.Info.CredID) == nil ||
		v.PortRoot.DK != "" {
		t.Fatalf("port_root holds %d records (DK envelope %v), want key 1's and key 2's", len(v.PortRoot.Keys),
			v.PortRoot.DK != "")
	}
	peWantLog(t, "second key", log, "enrol record added")
	portRootWantOpen(t, "key 1", v, dk, root, peLogin(k1))
	portRootWantOpen(t, "key 2", v, dk, root, peLogin(k2))
	if *calls != 0 {
		t.Fatalf("%d assertions", *calls)
	}
}

// A root that no cached hmac opens (a record for a key with no login slot, and a wrong cached hmac): the slot lands,
// and PortRoot is unchanged.
func TestPortRootEnrolNoRootNoRecord(t *testing.T) {
	base, _ := adoptSetup(t)
	calls := peNoAssert(t)
	const name, pass = "portenrolt3", "portenrol t3 passphrase"
	before, dk := portStageProfile(t, base, name, pass, func(v *vault, dk []byte) {
		root, gen, _ := portRootMake()
		if err := portRootSeal(v, dk, root, gen, []portRootKeyIn{portRootKeyFor(t, "portenrolt3-other", false)}); err != nil {
			t.Fatalf("portRootSeal: %v", err)
		}
	})
	t.Setenv("NOWHERE_FIDO2_HMAC", hex.EncodeToString(adoptRandom(t, fido2HMACLen)))
	in := portRootKeyFor(t, name, false)
	log := peEnrol(t, base, name, pass, in)
	peWantLog(t, "no key-root", log, "enrol record no-root")
	if !peHasSlot(t, base, name, pass, in.Info.CredID) {
		t.Fatal("the login slot did not land")
	}
	v := portRootHead(t, base, name, pass, dk)
	if !reflect.DeepEqual(v.PortRoot, before.PortRoot) {
		t.Fatal("port_root changed with no key-root opened")
	}
	if *calls != 0 {
		t.Fatalf("%d assertions", *calls)
	}
}

// No path asserts a key: absent field, DK-only, a matching cached hmac, a wrong one, none, a malformed one, an
// already-recorded key, and both removals.
func TestPortRootEnrolNeverAsserts(t *testing.T) {
	base, _ := adoptSetup(t)
	calls := peNoAssert(t)

	// No field: nothing is logged and nothing is added.
	const n0, p0 = "portenrolt4none", "portenrol t4 none passphrase"
	portStageProfile(t, base, n0, p0, nil)
	if got := peLog(peEnrol(t, base, n0, p0, portRootKeyFor(t, n0, false))); len(got) != 0 {
		t.Fatalf("no port_root field: logged %q", got)
	}

	// DK-only.
	const n1, p1 = "portenrolt4dk", "portenrol t4 dk passphrase"
	peDKOnlyProfile(t, base, n1, p1)
	peWantLog(t, "DK-only", peEnrol(t, base, n1, p1, portRootKeyFor(t, n1, false)), "enrol record added")

	// Records: key 1's cached hmac matches its record.
	const nm, pm = "portenrolt4match", "portenrol t4 match passphrase"
	_, _, km, _ := portRootKeyFixture(t, base, nm, pm)
	t.Setenv("NOWHERE_FIDO2_HMAC", hex.EncodeToString(km.HMAC))
	peWantLog(t, "match", peEnrol(t, base, nm, pm, portRootKeyFor(t, nm+"-2", false)), "enrol record added")

	// Records for a key not in the session, and the cached hmac wrong, absent or malformed. The passphrase slot
	// opens the DK, so the enrolment runs and only the record is in question.
	for _, c := range []struct{ sub, cached string }{
		{"wrong", hex.EncodeToString(bytes.Repeat([]byte{7}, fido2HMACLen))},
		{"absent", ""},
		{"malformed", "not-hex"},
	} {
		name, pass := "portenrolt4"+c.sub, "portenrol t4 "+c.sub+" passphrase"
		portStageProfile(t, base, name, pass, func(v *vault, dk []byte) {
			root, gen, _ := portRootMake()
			if err := portRootSeal(v, dk, root, gen, []portRootKeyIn{portRootKeyFor(t, name+"-other", false)}); err != nil {
				t.Fatalf("portRootSeal: %v", err)
			}
		})
		if c.cached == "" {
			os.Unsetenv("NOWHERE_FIDO2_HMAC")
		} else {
			t.Setenv("NOWHERE_FIDO2_HMAC", c.cached)
		}
		peWantLog(t, c.sub, peEnrol(t, base, name, pass, portRootKeyFor(t, name, false)), "enrol record no-root")
	}
	os.Unsetenv("NOWHERE_FIDO2_HMAC")

	// An already-recorded key enrolled again on a head that dropped its slot: the record is kept.
	const n2, p2 = "portenrolt4kept", "portenrol t4 kept passphrase"
	dk2, _ := peDKOnlyProfile(t, base, n2, p2)
	k := portRootKeyFor(t, n2, false)
	peEnrol(t, base, n2, p2, k)
	portRootPublish(t, base, n2, p2, dk2, func(v *vault) {
		v.Slots = append([]keyslot{{Kind: "pass", Wrapped: wrap(deriveKey(n2, p2), dk2)}}, v.Slots...)
		var kept []keyslot
		for _, s := range v.Slots {
			if s.CredID != k.Info.CredID {
				kept = append(kept, s)
			}
		}
		v.Slots = kept
	})
	peWantLog(t, "recorded key", peEnrol(t, base, n2, p2, k), "enrol record kept")

	// Both removals, through a tap.
	const n3, p3 = "portenrolt4rm", "portenrol t4 rm passphrase"
	r1, r2 := portRootKeyFor(t, n3, false), portRootKeyFor(t, n3+"-2", false)
	peTwoSlots(t, base, n3, p3, r1, r2, r1, r2)
	peRemove(t, base, n3, p3, r2.Info.CredID, r1.HMAC)
	peRemove(t, base, n3, p3, r1.Info.CredID, r1.HMAC)
	if *calls != 0 {
		t.Fatalf("%d assertions", *calls)
	}
}

// Removal: key 2 removed with key 1's tap drops key 2's record; the last key removed with its own tap writes the
// DK-only envelope again; a tap that opens no record leaves the removed key's record, even with a cached hmac that
// would open it (a tapped removal never reads the cache).
func TestPortRootEnrolRemoval(t *testing.T) {
	base, _ := adoptSetup(t)
	calls := peNoAssert(t)
	const name, pass = "portenrolt5", "portenrol t5 passphrase"
	k1, k2 := portRootKeyFor(t, name, false), portRootKeyFor(t, name+"-2", false)
	dk, root := peTwoSlots(t, base, name, pass, k1, k2, k1, k2)
	os.Unsetenv("NOWHERE_FIDO2_HMAC")

	log := peRemove(t, base, name, pass, k2.Info.CredID, k1.HMAC)
	v := portRootHead(t, base, name, pass, dk)
	if peHasSlot(t, base, name, pass, k2.Info.CredID) || peRecord(v, k2.Info.CredID) != nil {
		t.Fatal("key 2's slot or record is still there")
	}
	if len(v.PortRoot.Keys) != 1 || peRecord(v, k1.Info.CredID) == nil || v.PortRoot.DK != "" {
		t.Fatal("key 1's record did not stay as the only one")
	}
	portRootWantOpen(t, "key 1 after key 2's removal", v, dk, root, peLogin(k1))
	peWantLog(t, "key 2 removed", log, "removal record removed=1 kept=0")

	log = peRemove(t, base, name, pass, k1.Info.CredID, k1.HMAC)
	v = portRootHead(t, base, name, pass, dk)
	if len(v.PortRoot.Keys) != 0 || v.PortRoot.DK == "" {
		t.Fatal("removing the last record did not write the DK-only envelope again")
	}
	portRootWantOpen(t, "the DK after the last removal", v, dk, root, nil)
	peWantLog(t, "last key removed", log, "removal record removed=1 kept=0")

	// No root: key 2 holds the only record, key 1 (no record) taps, the cache holds key 2's hmac.
	const n2, p2 = "portenrolt5noroot", "portenrol t5 noroot passphrase"
	j1, j2 := portRootKeyFor(t, n2, false), portRootKeyFor(t, n2+"-2", false)
	dk2, _ := peTwoSlots(t, base, n2, p2, j1, j2, j2)
	before := portRootHead(t, base, n2, p2, dk2)
	t.Setenv("NOWHERE_FIDO2_HMAC", hex.EncodeToString(j2.HMAC))
	log = peRemove(t, base, n2, p2, j2.Info.CredID, j1.HMAC)
	if peHasSlot(t, base, n2, p2, j2.Info.CredID) {
		t.Fatal("key 2's login slot did not go")
	}
	v = portRootHead(t, base, n2, p2, dk2)
	if !reflect.DeepEqual(v.PortRoot, before.PortRoot) {
		t.Fatal("key 2's record did not stay when no key-root opened (answer 16 (i): listed for removal)")
	}
	peWantLog(t, "no root", log, "removal record removed=0 kept=1")
	if *calls != 0 {
		t.Fatalf("%d assertions", *calls)
	}
}
