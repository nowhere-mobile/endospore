package main

import (
	"bytes"
	"encoding/base64"
	"encoding/hex"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// NWP-20261227-23: the portable-keys verbs (portable_verbs.go) through handleLogin's real dispatch, over the managed
// test store capLockEnv stands up ("s3"). Requests go through strictArgDrive, which half-closes the socket, so a build
// without the verbs answers at once instead of waiting out the 60s entry deadline. Every test has its own profile name; fido2KeyAssertFn is stubbed and
// counted, so no key is touched. test-portable-root.sh runs these and convicts its V mutants with them.

// pkvFix is one profile with a live session marker in dest.
type pkvFix struct {
	name, pass, dest string
	dk               []byte
}

// pkvEnv gives a test the managed test store and no fido2 hmac in the process env; loadFido2HmacEnv sets and unsets
// it inside the handler, and t.Setenv puts the old value back afterwards.
func pkvEnv(t *testing.T) {
	t.Helper()
	capLockEnv(t)
	t.Cleanup(clearStaleHit)
	t.Setenv("NOWHERE_FIDO2_HMAC", "")
	os.Unsetenv("NOWHERE_FIDO2_HMAC")
}

// pkvSession writes the session marker of (name, pass) to a new dest, with the secure-element secret se (nil: none).
func pkvSession(t *testing.T, name, pass string, se []byte) string {
	t.Helper()
	dest := t.TempDir()
	if err := writeRoamSession(dest, name, pass, "10", hex.EncodeToString(se), true); err != nil {
		t.Fatal(err)
	}
	return dest
}

// pkvPassProfile is a passphrase-only profile with a live session.
func pkvPassProfile(t *testing.T, name string) *pkvFix {
	t.Helper()
	pass := "pkv " + name + " correct horse"
	_, dk := sessionVaultForTest(t, name, pass)
	return &pkvFix{name: name, pass: pass, dest: pkvSession(t, name, pass, nil), dk: dk}
}

// pkvKey enrols one security key on (name, pass) and returns its hmac. env is the hmac an already enrolled key
// answers with (nil: none), for a second enrolment on a vault whose pass slot the first one dropped.
func pkvKey(t *testing.T, name, pass, cred string, se, env []byte) ([]byte, string) {
	t.Helper()
	h := adoptRandom(t, fido2HMACLen)
	c := base64.StdEncoding.EncodeToString([]byte("pkv-cred-" + cred))
	if env != nil {
		os.Setenv("NOWHERE_FIDO2_HMAC", hex.EncodeToString(env))
	}
	err := enrollFido2("s3", name, pass, c, portRootSalt(cred), hex.EncodeToString(h), true, "usb", se)
	os.Unsetenv("NOWHERE_FIDO2_HMAC")
	if err != nil {
		t.Fatalf("enrollFido2 %s: %v", cred, err)
	}
	return h, c
}

// pkvStash writes h as this session's cached assertion, as roamd's "in" does.
func pkvStash(t *testing.T, dest string, h []byte) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dest, ".fido2hmac"), []byte(hex.EncodeToString(h)), 0o600); err != nil {
		t.Fatal(err)
	}
}

// pkvHead is the profile's head, which must verify under dk.
func pkvHead(t *testing.T, name, pass string, dk []byte) *vault {
	t.Helper()
	v, err := readSessionVault("s3", name, pass)
	if err != nil || v == nil {
		t.Fatalf("no vault head: %v", err)
	}
	if v.Sig == "" || !verifyVault(v, dk) {
		t.Fatal("the published head is not signed by the profile's DK")
	}
	return v
}

func pkvSet(t *testing.T, dest, arg string) string {
	t.Helper()
	return strictArgDrive(t, dest, "PORTABLE-KEYS-SET\n"+arg+"\n")
}

func pkvStatus(t *testing.T, dest string) string {
	t.Helper()
	return strictArgDrive(t, dest, "PORTABLE-KEYS-STATUS\n")
}

// T1: a passphrase-only profile turns the switch on: a DK-only envelope, generation 1, On. The SET arrives while
// another bracket for the profile is open and publishes a newer head: the edit lands on THAT head (re-read inside
// the bracket, NWP-20261009-07), one version on, its mark kept.
func TestPortRootVerbOnMakesDKOnlyRoot(t *testing.T) {
	pkvEnv(t)
	f := pkvPassProfile(t, "pkvt1")
	if got := pkvStatus(t, f.dest); got != "NONE" {
		t.Fatalf("STATUS before = %q, want NONE", got)
	}
	var got string
	rv := publishBehindAnotherBracket(t, f.name, f.pass, f.dk, func() { got = pkvSet(t, f.dest, "on") })
	if got != "OK" {
		t.Fatalf("SET on = %q, want OK", got)
	}
	landedOnTheOtherBracket(t, "PORTABLE-KEYS-SET on", f.name, f.pass, rv)
	v := pkvHead(t, f.name, f.pass, f.dk)
	p := v.PortRoot
	if p == nil || !p.On || p.DK == "" || len(p.Keys) != 0 || p.Gen != 1 || p.V != 1 {
		t.Fatalf("port_root = %+v; want v1, gen 1, on, one DK-only envelope and no record", p)
	}
	calls := portRootStub(t, nil)
	root, gen, err := portRootOpen(v, f.dk, nil)
	if err != nil || len(root) != portRootLen || gen != 1 {
		t.Fatalf("portRootOpen with the DK: %d bytes, gen %d, %v; want 32 bytes at gen 1", len(root), gen, err)
	}
	if len(*calls) != 0 {
		t.Fatalf("a DK-only envelope asked a key %d times", len(*calls))
	}
	if got := pkvStatus(t, f.dest); got != "ON" {
		t.Fatalf("STATUS after = %q, want ON", got)
	}
}

// T2: off keeps the envelope and its generation (answer 6 (a)); on again opens the SAME key-root (answer 11).
func TestPortRootVerbOffKeepsEnvelope(t *testing.T) {
	pkvEnv(t)
	f := pkvPassProfile(t, "pkvt2")
	if got := pkvSet(t, f.dest, "on"); got != "OK" {
		t.Fatalf("SET on = %q, want OK", got)
	}
	on := pkvHead(t, f.name, f.pass, f.dk)
	root, _, err := portRootOpen(on, f.dk, nil)
	if err != nil {
		t.Fatalf("control failed: %v", err)
	}
	if got := pkvSet(t, f.dest, "off"); got != "OK" {
		t.Fatalf("SET off = %q, want OK", got)
	}
	if got := pkvStatus(t, f.dest); got != "OFF" {
		t.Fatalf("STATUS after off = %q, want OFF", got)
	}
	off := pkvHead(t, f.name, f.pass, f.dk)
	if off.PortRoot == nil || off.PortRoot.On || off.PortRoot.DK != on.PortRoot.DK || off.PortRoot.Gen != on.PortRoot.Gen {
		t.Fatalf("after off port_root = %+v; want the same DK envelope and generation, the switch off", off.PortRoot)
	}
	if off.Version != on.Version+1 {
		t.Fatalf("off published version %d, want %d", off.Version, on.Version+1)
	}
	if got := pkvSet(t, f.dest, "on"); got != "OK" {
		t.Fatalf("SET on again = %q, want OK", got)
	}
	again := pkvHead(t, f.name, f.pass, f.dk)
	root2, gen, err := portRootOpen(again, f.dk, nil)
	if err != nil || !bytes.Equal(root2, root) || gen != on.PortRoot.Gen || !again.PortRoot.On {
		t.Fatalf("on again: %v, gen %d, same root %v; want the first key-root at its generation, the switch on", err, gen,
			bytes.Equal(root2, root))
	}
	if got := pkvStatus(t, f.dest); got != "ON" {
		t.Fatalf("STATUS after on again = %q, want ON", got)
	}
	// An unchanged switch publishes nothing.
	if got := pkvSet(t, f.dest, "on"); got != "OK" {
		t.Fatalf("SET on while on = %q, want OK", got)
	}
	if v := pkvHead(t, f.name, f.pass, f.dk); v.Version != again.Version {
		t.Fatalf("SET on while on published version %d over %d", v.Version, again.Version)
	}
}

// T3: a one-key profile whose session assertion opens its slot: one record with that slot's metadata, no DK-only
// envelope, and the root opens through portRootOpen's login path with no second touch.
func TestPortRootVerbOnWithKey(t *testing.T) {
	pkvEnv(t)
	const name, pass = "pkvt3", "pkv t3 correct horse"
	createVault("s3", name, pass)
	h, cred := pkvKey(t, name, pass, "t3", nil, nil)
	before, err := readSessionVault("s3", name, pass)
	if err != nil {
		t.Fatal(err)
	}
	dk := fido2DKWith(before, deriveKey(name, pass), h)
	slots := listFido2Slots(before)
	if dk == nil || len(slots) != 1 || before.PortRoot != nil || unwrapDK(before, "pass", deriveKey(name, pass)) != nil {
		t.Fatal("control failed: want a key-only vault with one key and no port_root")
	}
	dest := pkvSession(t, name, pass, nil)
	pkvStash(t, dest, h)
	if got := pkvSet(t, dest, "on"); got != "OK" {
		t.Fatalf("SET on = %q, want OK", got)
	}
	v := pkvHead(t, name, pass, dk)
	p := v.PortRoot
	if p == nil || !p.On || len(p.Keys) != 1 {
		t.Fatalf("port_root = %+v; want the switch on and one record", p)
	}
	if p.DK != "" {
		t.Fatal("A DK-ONLY ENVELOPE BESIDE A KEY RECORD: the passphrase alone opens the key-root")
	}
	r, s := p.Keys[0], slots[0]
	if r.CredID != cred || r.CredID != s.CredID || r.Salt != s.Salt || r.UV != s.UV || r.Added != s.Added ||
		r.Label != s.Label || r.Transport != s.Transport {
		t.Fatalf("record %+v; want the slot's six values %+v", r, s)
	}
	calls := portRootStub(t, nil)
	root, gen, err := portRootOpen(v, dk, &portRootLogin{CredID: s.CredID, Salt: s.Salt, HMAC: h})
	if err != nil || len(root) != portRootLen || gen != 1 {
		t.Fatalf("portRootOpen with the sign-in's assertion: %v, gen %d", err, gen)
	}
	if len(*calls) != 0 {
		t.Fatalf("the open asserted %d times; the sign-in's assertion matched the record", len(*calls))
	}
	if got := pkvStatus(t, dest); got != "ON" {
		t.Fatalf("STATUS = %q, want ON", got)
	}
}

// pkvUnchanged fails unless the profile's head is still before: same version, same blob, no port_root.
func pkvUnchanged(t *testing.T, name, pass string, before *vault) {
	t.Helper()
	v, err := readSessionVault("s3", name, pass)
	if err != nil {
		t.Fatal(err)
	}
	if v.Version != before.Version || v.PortRoot != nil || !bytes.Equal(serializeVault(v), serializeVault(before)) {
		t.Errorf("the head moved: version %d (was %d), port_root %+v", v.Version, before.Version, v.PortRoot)
	}
}

// T4: an enrolled key whose assertion this session does not hold answers ERR-NEEDKEY and publishes nothing.
func TestPortRootVerbNeedKey(t *testing.T) {
	pkvEnv(t)
	t.Run("onekey", func(t *testing.T) {
		// The secure element opens the DK (the first key enrolment dropped the pass slot); no assertion is cached.
		const name, pass = "pkvt4a", "pkv t4a correct horse"
		createVault("s3", name, pass)
		se := adoptRandom(t, 32)
		if err := enrollSE("s3", name, pass, se); err != nil {
			t.Fatalf("enrollSE: %v", err)
		}
		pkvKey(t, name, pass, "t4a", se, nil)
		before, err := readSessionVault("s3", name, pass)
		if err != nil || before.PortRoot != nil || len(listFido2Slots(before)) != 1 ||
			unwrapDK(before, "se", kekSE(name, pass, se)) == nil {
			t.Fatalf("control failed: want one key, an se slot that opens, no port_root (%v)", err)
		}
		dest := pkvSession(t, name, pass, se)
		if got := pkvSet(t, dest, "on"); got != "ERR-NEEDKEY" {
			t.Errorf("SET on = %q, want ERR-NEEDKEY", got)
		}
		pkvUnchanged(t, name, pass, before)
		if got := pkvStatus(t, dest); got != "NONE" {
			t.Errorf("STATUS = %q, want NONE", got)
		}
	})
	t.Run("twokey", func(t *testing.T) {
		// Key A's assertion is cached and opens the DK; key B's is not.
		const name, pass = "pkvt4b", "pkv t4b correct horse"
		createVault("s3", name, pass)
		ha, _ := pkvKey(t, name, pass, "t4b-a", nil, nil)
		pkvKey(t, name, pass, "t4b-b", nil, ha)
		before, err := readSessionVault("s3", name, pass)
		if err != nil || before.PortRoot != nil || len(listFido2Slots(before)) != 2 ||
			fido2DKWith(before, deriveKey(name, pass), ha) == nil {
			t.Fatalf("control failed: want two keys, key A opening, no port_root (%v)", err)
		}
		dest := pkvSession(t, name, pass, nil)
		pkvStash(t, dest, ha)
		if got := pkvSet(t, dest, "on"); got != "ERR-NEEDKEY" {
			t.Errorf("SET on = %q, want ERR-NEEDKEY", got)
		}
		pkvUnchanged(t, name, pass, before)
	})
}

// T5: the refusals: no session, a local and an offline session, a cut line, a missing line and a value that is not
// on or off. Each answers its reply and publishes nothing.
func TestPortRootVerbRefusals(t *testing.T) {
	pkvEnv(t)
	f := pkvPassProfile(t, "pkvt5")
	before, err := readSessionVault("s3", f.name, f.pass)
	if err != nil {
		t.Fatal(err)
	}
	none := t.TempDir()
	for _, req := range []string{"PORTABLE-KEYS-SET\non\n", "PORTABLE-KEYS-STATUS\n"} {
		if got := strictArgDrive(t, none, req); got != "ERR-NOSESSION" {
			t.Errorf("no session: %q = %q, want ERR-NOSESSION", req, got)
		}
	}
	for _, marker := range []string{".localsession", ".offlinesession"} {
		d := pkvSession(t, f.name, f.pass, nil)
		if err := os.WriteFile(filepath.Join(d, marker), []byte("1\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		for _, req := range []string{"PORTABLE-KEYS-SET\non\n", "PORTABLE-KEYS-STATUS\n"} {
			if got := strictArgDrive(t, d, req); got != "ERR-NOTSTORED" {
				t.Errorf("%s: %q = %q, want ERR-NOTSTORED", marker, req, got)
			}
		}
	}
	for _, c := range []struct{ req, want string }{
		{"PORTABLE-KEYS-SET\n", "ERR"},            // no line
		{"PORTABLE-KEYS-SET\non", "ERR"},          // a cut line
		{"PORTABLE-KEYS-SET\nmaybe\n", "ERR-ARG"}, // not on or off
		{"PORTABLE-KEYS-SET\nON\n", "ERR-ARG"},
		{"PORTABLE-KEYS-SET\n on\n", "ERR-ARG"},
	} {
		if got := strictArgDrive(t, f.dest, c.req); got != c.want {
			t.Errorf("%q = %q, want %q", c.req, got, c.want)
		}
	}
	// The line is refused before the session is read: the same requests with no session answer the same.
	if got := strictArgDrive(t, none, "PORTABLE-KEYS-SET\nmaybe\n"); got != "ERR-ARG" {
		t.Errorf("maybe with no session = %q, want ERR-ARG", got)
	}
	if got := strictArgDrive(t, none, "PORTABLE-KEYS-SET\non"); got != "ERR" {
		t.Errorf("a cut line with no session = %q, want ERR", got)
	}
	// A session whose passphrase opens no vault: STATUS and SET answer ERR.
	wrong := pkvSession(t, f.name, "pkv t5 not the passphrase", nil)
	if got := pkvStatus(t, wrong); got != "ERR" {
		t.Errorf("STATUS with no vault = %q, want ERR", got)
	}
	if got := pkvSet(t, wrong, "on"); got != "ERR" {
		t.Errorf("SET with no vault = %q, want ERR", got)
	}
	pkvUnchanged(t, f.name, f.pass, before)
	// Off with no field: OK, nothing published.
	if got := pkvSet(t, f.dest, "off"); got != "OK" {
		t.Errorf("SET off with no field = %q, want OK", got)
	}
	pkvUnchanged(t, f.name, f.pass, before)
}

// T6: both verbs answer BUSY at once while sessionMu is held (#197's TryLock set), and reach their handler once it is
// free; a SET whose caller gave up is dropped before it runs.
func TestPortRootVerbBusy(t *testing.T) {
	for _, req := range []string{"PORTABLE-KEYS-STATUS\n", "PORTABLE-KEYS-SET\non\n"} {
		func() {
			sessionMu.Lock()
			defer sessionMu.Unlock()
			if got := replyWhileHeld(t, 5*time.Second, req, req); got != "BUSY" {
				t.Fatalf("%q while sessionMu is held = %q, want BUSY", req, got)
			}
		}()
		if got := strictArgDrive(t, t.TempDir(), req); got != "ERR-NOSESSION" {
			t.Errorf("%q with sessionMu free = %q, want ERR-NOSESSION", req, got)
		}
	}
	if !callerGoneVerb("PORTABLE-KEYS-SET") {
		t.Error("callerGoneVerb(PORTABLE-KEYS-SET) = false: a SET whose caller gave up would still run")
	}
}
