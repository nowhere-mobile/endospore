package main

import (
	"bufio"
	"bytes"
	"errors"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

// NWP-20261020-01: roamd's `in` op maps the exit status of `fido2-is-enrolled` -- 0 = key needed, 1 = not
// enrolled, 5 = the store could not be read -- and answers BLANK NET on 5 instead of committing a key-enrolled
// profile's sign-in keyless. This pins the premise on the real CLI case: only "no head / not a vault / no fido2
// slot" exits 1, and a read that failed in transport exits exitStoreUnreachable. It passes on the code as it
// stands; it exists so the mapping in roamd cannot silently lose its input.
//
// NWP-20270108-07 (TestFido2SlotsRead_*): every reader of an unopened vault's key slots asks fido2SlotsOf, which can
// answer that the slots could not be read. No reader may turn that into "no key". The shipped fido2SlotsReady never
// fails, so each test makes it fail, and runs the same reader with it as shipped as the control.
// test-fido2-adopt.sh re-runs these against mutants of the readers.

// TestFido2IsEnrolledHelperProcess is not a test: it is the agent, re-executed from the test binary by runFido2Verb,
// running a real verb through main(). NOWHERE_FIDO2_SLOTS_UNREAD makes fido2SlotsReady fail; only this helper reads it.
// The assertion is stubbed: it prints fido2AssertedMark and fails, so no run waits for a USB key.
func TestFido2IsEnrolledHelperProcess(t *testing.T) {
	a := os.Getenv("NOWHERE_FIDO2_ENROLLED_HELPER")
	if a == "" {
		return
	}
	if os.Getenv("NOWHERE_FIDO2_SLOTS_UNREAD") != "" {
		fido2SlotsReady = func(*vault, string, string) error { return errors.New("outer layer closed") }
	}
	fido2KeyAssertFn = func([]byte, []byte, bool) ([]byte, error) {
		fmt.Println(fido2AssertedMark)
		return nil, errors.New("no key in the helper")
	}
	os.Args = append([]string{"nowhere_agent"}, strings.Split(a, "\n")...)
	main()
	os.Exit(0)
}

const fido2AssertedMark = "HELPER: the key was asserted"

// runFido2Verb runs `<verb> <store> <name> <pass>` in a child process and returns its exit status and its output.
func runFido2Verb(t *testing.T, unread bool, verb, store, name, pass string) (int, string) {
	t.Helper()
	cmd := exec.Command(os.Args[0], "-test.run=^TestFido2IsEnrolledHelperProcess$", "-test.count=1")
	env := []string{"NOWHERE_FIDO2_ENROLLED_HELPER=" + strings.Join([]string{verb, store, name, pass}, "\n")}
	if unread {
		env = append(env, "NOWHERE_FIDO2_SLOTS_UNREAD=1")
	}
	for _, kv := range os.Environ() {
		k := kv[:strings.IndexByte(kv+"=", '=')]
		switch k {
		case "GATEWAY_URL", "S3_ACCESS_KEY", "NOWHERE_CHUNK_CACHE", "NOWHERE_STATE", "NOWHERE_PHASE", "NOWHERE_COMPRESS":
			continue // a plain-HTTP store, no cache, no session state
		}
		env = append(env, kv)
	}
	cmd.Env = append(env, "NOWHERE_STATE="+t.TempDir())
	out, err := cmd.CombinedOutput()
	if err == nil {
		return 0, string(out)
	}
	var ee *exec.ExitError
	if !errors.As(err, &ee) {
		t.Fatalf("running the agent: %v", err)
	}
	return ee.ExitCode(), string(out)
}

func TestFido2IsEnrolledExitStatus(t *testing.T) {
	os.Unsetenv("NOWHERE_FIDO2_HMAC")
	defer os.Unsetenv("NOWHERE_FIDO2_HMAC")
	const pass = "fido2 probe horse battery staple"
	live := newHTTPStore(t)
	createVault(live, "probekeyed", pass)
	c, s, h := fakeKey(t, "probe-key")
	if err := enrollFido2(live, "probekeyed", pass, c, s, h, false, "", nil); err != nil {
		t.Fatalf("enroll: %v", err)
	}
	createVault(live, "probeplain", pass)

	for _, c := range []struct {
		what, store, name string
		want              int
	}{
		{"a vault with an enrolled fido2 slot", live, "probekeyed", 0},
		{"a vault with no key", live, "probeplain", 1},
		{"an absent profile", live, "probeabsent", 1},
		{"a store that cannot be reached", deadStore(t), "probekeyed", exitStoreUnreachable},
	} {
		if code, out := runFido2Verb(t, false, "fido2-is-enrolled", c.store, c.name, pass); code != c.want {
			t.Errorf("fido2-is-enrolled on %s exited %d, want %d\n%s", c.what, code, c.want, out)
		}
	}
}

// slotsUnread makes fido2SlotsReady fail from its from-th call on (0 = never) and returns the count of its calls. It
// fails t when a reader asks with anything but the profile's own name and passphrase: the real body needs both.
func slotsUnread(t *testing.T, name, pass string, from int64) *atomic.Int64 {
	t.Helper()
	var n atomic.Int64
	old := fido2SlotsReady
	t.Cleanup(func() { fido2SlotsReady = old })
	fido2SlotsReady = func(v *vault, gotName, gotPass string) error {
		if v == nil || gotName != name || gotPass != pass {
			t.Error("a reader asked for the key slots without the vault, or with another name or passphrase")
		}
		if i := n.Add(1); from > 0 && i >= from {
			return errors.New("outer layer closed")
		}
		return nil
	}
	return &n
}

// slotsReadProfile makes a vault for name with one enrolled key on its own plain store, and returns the store and the
// key's credential id.
func slotsReadProfile(t *testing.T, name, pass string) (base, cred string) {
	t.Helper()
	base = newHTTPStore(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_FIDO2_HMAC", "")
	createVault(base, name, pass)
	cred, salt, h := fakeKey(t, "cred-"+name)
	if err := enrollFido2(base, name, pass, cred, salt, h, false, "", nil); err != nil {
		t.Fatalf("enroll: %v", err)
	}
	return base, cred
}

// Exit 1 is "no key" to roamd, which then signs a key-enrolled profile in with no key. Unread slots exit 2.
func TestFido2SlotsRead_IsEnrolled(t *testing.T) {
	const keyed, plain, pass = "slotsreadkeyed", "slotsreadplain", "pw slotsread enrolled"
	live, _ := slotsReadProfile(t, keyed, pass)
	createVault(live, plain, pass)
	for _, c := range []struct {
		what, store, name string
		unread            bool
		want              int
	}{
		{"unread slots, a vault with a key", live, keyed, true, 2},
		{"unread slots, a vault with no key", live, plain, true, 2},
		{"unread slots, an absent profile", live, "slotsreadabsent", true, 1},
		{"unread slots, a store that cannot be reached", deadStore(t), keyed, true, exitStoreUnreachable},
		{"control, a vault with a key", live, keyed, false, 0},
		{"control, a vault with no key", live, plain, false, 1},
		{"control, an absent profile", live, "slotsreadabsent", false, 1},
		{"control, a store that cannot be reached", deadStore(t), keyed, false, exitStoreUnreachable},
	} {
		code, out := runFido2Verb(t, c.unread, "fido2-is-enrolled", c.store, c.name, pass)
		if code != c.want {
			t.Errorf("%s: exited %d, want %d\n%s", c.what, code, c.want, out)
		}
		if (c.want == 2) != strings.Contains(out, errFido2SlotsUnread.Error()) {
			t.Errorf("%s: exit 2, and only exit 2, prints the fixed text; got %q", c.what, out)
		}
	}
}

// The other verbs fail with the fixed text, and never assert the key or print a slot.
func TestFido2SlotsRead_Verbs(t *testing.T) {
	const name, pass = "slotsreadverbs", "pw slotsread verbs"
	base, cred := slotsReadProfile(t, name, pass)
	for _, c := range []struct{ verb, control string }{
		{"fido2-hmac", fido2AssertedMark},
		{"fido2-list", cred},
		{"fido2-slots", cred},
		{"fido2-login", ""}, // no control: it asserts through fido2KeyAssert, which scans for a real USB key
	} {
		code, out := runFido2Verb(t, true, c.verb, base, name, pass)
		if code != 1 || !strings.Contains(out, c.verb+": "+errFido2SlotsUnread.Error()) {
			t.Errorf("%s with unread slots: exit %d, want 1 and the fixed text\n%s", c.verb, code, out)
		}
		for _, bad := range []string{fido2AssertedMark, "touch your key", "BLANK", cred, name} {
			if strings.Contains(out, bad) {
				t.Errorf("%s with unread slots printed %q", c.verb, bad)
			}
		}
		if c.control == "" {
			continue
		}
		if _, out := runFido2Verb(t, false, c.verb, base, name, pass); !strings.Contains(out, c.control) {
			t.Errorf("control: %s did not print %q\n%s", c.verb, c.control, out)
		}
	}
}

func TestFido2SlotsRead_List(t *testing.T) {
	const name, pass = "slotsreadlist", "pw slotsread list"
	base, _ := slotsReadProfile(t, name, pass)
	dest := sessionFor(t, name, pass)
	list := func() string {
		return firstLine(t, func(c net.Conn) { handleListFido2(c, dest, base) })
	}
	if got := list(); got != "OK 1" {
		t.Fatalf("control: LIST-FIDO2 answered %q, want OK 1", got)
	}
	slotsUnread(t, name, pass, 1)
	if got := list(); got != "ERR" {
		t.Errorf("LIST-FIDO2 with unread slots answered %q, want ERR", got)
	}
}

func TestFido2SlotsRead_Adopt(t *testing.T) {
	base, st := adoptSetup(t)
	const name, pass = "slotsreadadopt", "pw slotsread adopt"
	h := adoptEnrolKeyOnly(t, base, name, pass)
	asserted := 0
	adoptStub(t, func(credID, salt []byte, uv bool) ([]byte, error) { asserted++; return h, nil })
	t.Run("unread", func(t *testing.T) {
		slotsUnread(t, name, pass, 1)
		if got, err := adoptFido2Key(base, name, pass, st); !errors.Is(err, errFido2SlotsUnread) || got != nil {
			t.Errorf("adoptFido2Key with unread slots: hmac returned %v, err %v, want errFido2SlotsUnread", got != nil, err)
		}
		if asserted != 0 {
			t.Errorf("the key was asserted %d time(s) for slots that could not be read", asserted)
		}
		adoptNoPre(t, st)
	})
	if got, err := adoptFido2Key(base, name, pass, st); err != nil || !bytes.Equal(got, h) || asserted != 1 {
		t.Errorf("control: adopt err %v after %d assertion(s), want the key's hmac after one", err, asserted)
	}
}

// The two NFC verbs: the sign-in assertion and the key removal.
func TestFido2SlotsRead_NFC(t *testing.T) {
	const name, pass = "slotsreadnfc", "pw slotsread nfc"
	e := newNFCVerbEnv(t)
	t.Setenv("NOWHERE_FIDO2_HMAC", "")
	slot := e.fido2Profile(t, name, pass)
	asserted := 0
	old := nfcAssert
	t.Cleanup(func() { nfcAssert = old })
	nfcAssert = func(transceiver, []fido2SlotInfo) ([]byte, error) { asserted++; return nfcVerbHmac, nil }
	if err := markRoamSession(e.dest, name, pass, euUID, ""); err != nil {
		t.Fatal(err)
	}
	remove := func() string {
		return firstLine(t, func(c net.Conn) {
			handleRemoveFido2KeyNFC(c, bufio.NewReader(strings.NewReader(slot.CredID+"\n")), e.dest, e.direct)
		})
	}
	head := getRef(e.direct, headKey(e.direct, name, pass))
	t.Run("unread", func(t *testing.T) {
		slotsUnread(t, name, pass, 1)
		if got := e.run(t, "FIDO2-NFC-ASSERT", name, pass); got != "ERR\n" {
			t.Errorf("FIDO2-NFC-ASSERT with unread slots answered %q, want ERR", got)
		}
		if got := remove(); got != "ERR" {
			t.Errorf("REMOVE-FIDO2-KEY-NFC with unread slots answered %q, want ERR", got)
		}
		if asserted != 0 {
			t.Errorf("the key was asserted %d time(s) for slots that could not be read", asserted)
		}
		for _, f := range []string{".fido2slots.pre", ".fido2hmac.pre", ".fido2hmac"} {
			if e.has(f) {
				t.Errorf("a refused verb wrote %s", f)
			}
		}
		if getRef(e.direct, headKey(e.direct, name, pass)) != head {
			t.Error("a refused removal moved the head")
		}
	})
	if got := e.run(t, "FIDO2-NFC-ASSERT", name, pass); got != "OK\n" || asserted != 1 || !e.has(".fido2slots.pre") {
		t.Errorf("control: FIDO2-NFC-ASSERT answered %q after %d assertion(s), want OK after one", got, asserted)
	}
	if got := remove(); got != "OK false" || asserted != 2 {
		t.Errorf("control: REMOVE-FIDO2-KEY-NFC answered %q after %d assertion(s) in all, want OK false after two", got, asserted)
	}
}

// A vault with no key, so the passphrase would open it: unread slots must still refuse at each of the three reads, the
// handler's, reissueOpenDK's and the one inside the bracket.
func TestFido2SlotsRead_Reissue(t *testing.T) {
	for i, which := range []string{"first", "second", "third"} {
		t.Run(which, func(t *testing.T) {
			a := rrSetup(t, "slotsread-reissue-"+which)
			head, ref := rrHead(t, a.name, a.pass), rrRef(t, a.name, a.words)
			refHead := getRef("s3", ref)
			headBytes := getHeadBlob("s3", head)
			n := slotsUnread(t, a.name, a.pass, int64(i+1))
			var got string
			log := rrCapture(t, func() { got = a.send(t, a.pass) })
			if got != "ERR-STORE" {
				t.Errorf("unread from the %s read on: reply is not ERR-STORE (starts %.7q)", which, got)
			}
			// The third read fails inside the bracket, whose refusal is the handler's older store line.
			if i < 2 && (strings.Contains(log, a.name) || !strings.Contains(log, errFido2SlotsUnread.Error())) {
				t.Errorf("unread from the %s read on: the log must hold the fixed text and no profile name; got %q", which, log)
			}
			if got := n.Load(); got != int64(i+1) {
				t.Errorf("the reissue asked for the slots %d time(s), want it to stop at read %d", got, i+1)
			}
			if rrHead(t, a.name, a.pass) != head || !bytes.Equal(getHeadBlob("s3", head), headBytes) {
				t.Error("a refused reissue changed the head")
			}
			if refHead == "" || getRef("s3", ref) != refHead {
				t.Error("a refused reissue changed the recovery ref")
			}
		})
	}
	t.Run("control", func(t *testing.T) {
		a := rrSetup(t, "slotsread-reissue-control")
		n := slotsUnread(t, a.name, a.pass, 0)
		rrWords(t, a.send(t, a.pass))
		if got := n.Load(); got != 3 {
			t.Errorf("one reissue asked for the slots %d time(s), want 3: the three cases above no longer cover it", got)
		}
	})
}

func TestFido2SlotsRead_Remove(t *testing.T) {
	const name, pass = "slotsread-remove", "pw slotsread-remove"
	k := rktVault(t, name, pass, "slotsread-remove-a", "slotsread-remove-b")
	head, _ := rktHead(t, name, pass)
	for i, which := range []string{"removeFido2KeyTapped", "removeFido2KeyOpen"} {
		t.Run(which, func(t *testing.T) {
			n := slotsUnread(t, name, pass, int64(i+1))
			if _, err := removeFido2KeyTapped("s3", name, pass, k[1].cred, k[0].hmac, nil); !errors.Is(err, errFido2SlotsUnread) {
				t.Errorf("unread slots in %s: err %v, want errFido2SlotsUnread", which, err)
			}
			if got := n.Load(); got != int64(i+1) {
				t.Errorf("the removal asked for the slots %d time(s), want it to stop at read %d", got, i+1)
			}
			rktUnchanged(t, name, pass, head, 2)
		})
	}
	if still, err := removeFido2KeyTapped("s3", name, pass, k[1].cred, k[0].hmac, nil); err != nil || !still {
		t.Errorf("control: the same removal: still=%v err=%v, want true, nil", still, err)
	}
}

func TestFido2SlotsRead_Stranded(t *testing.T) {
	const name, pass = "slotsreadstranded", "pw slotsread stranded"
	stored := &vault{Slots: []keyslot{{Kind: "fido2", Wrapped: "wk", CredID: "cred", Salt: "salt"}, {Kind: "recovery", Wrapped: "r"}}}
	known := &vault{Slots: []keyslot{{Kind: "pass", Wrapped: "p"}, {Kind: "recovery", Wrapped: "r"}}}
	if got := strandedReason(stored, known, name, pass); got != "locks-changed-key" {
		t.Fatalf("control: strandedReason = %q, want locks-changed-key", got)
	}
	for which, unread := range map[string]*vault{"stored": stored, "known": known} {
		t.Run(which, func(t *testing.T) {
			old := fido2SlotsReady
			t.Cleanup(func() { fido2SlotsReady = old })
			fido2SlotsReady = func(v *vault, _, _ string) error {
				if v == unread {
					return errors.New("outer layer closed")
				}
				return nil
			}
			if got := strandedReason(stored, known, name, pass); got != "" {
				t.Errorf("the %s vault's slots are unread: strandedReason = %q, want \"\" (cannot tell)", which, got)
			}
		})
	}
	// The push itself then fails with its generic line and names no reason.
	t.Run("push", func(t *testing.T) {
		resetStrandedSeal(t)
		base := newHTTPStore(t)
		t.Setenv("NOWHERE_STATE", t.TempDir())
		t.Setenv("NOWHERE_FIDO2_HMAC", "")
		t.Setenv("NOWHERE_SE_SECRET", "")
		src, rcptRef, h0 := strandedSetup(t, base, name, pass)
		strandedEnrollKey(t, base, name, pass)
		writeRestoreReceipt(rcptRef, h0)
		n := slotsUnread(t, name, pass, 1)
		var got any
		func() {
			defer func() { got = recover() }()
			pushProfile(base, name, pass, src)
		}()
		if got == nil || !strings.Contains(fmt.Sprint(got), "no slot opens") || sealRefused {
			t.Errorf("a stranded push with unread slots: panic %v, refused %v (%s), want the generic failure", got, sealRefused, sealRefusedWhy)
		}
		if n.Load() == 0 {
			t.Error("the push never asked for the key slots")
		}
	})
}

// Only fido2SlotsOf, and code whose key already opened the vault, may use listFido2Slots.
func TestFido2SlotsRead_SourceCheck(t *testing.T) {
	allowed := map[string]bool{"fido2SlotsOf": true, "enrollFido2": true, "publishKeyslotVault": true,
		"removeFido2KeyOpen": true, "rotateVaultOnce": true, "untieSlots": true}
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	fset := token.NewFileSet()
	seen := map[string]int{}
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		file, err := parser.ParseFile(fset, f, nil, 0)
		if err != nil {
			t.Fatal(err)
		}
		for _, d := range file.Decls {
			owner := "a package-level declaration"
			var opened token.Pos // removeFido2KeyOpen: where it opens the vault
			if fd, ok := d.(*ast.FuncDecl); ok {
				owner = fd.Name.Name
				if owner == "listFido2Slots" {
					continue
				}
			}
			ast.Inspect(d, func(n ast.Node) bool {
				if c, ok := n.(*ast.CallExpr); ok && opened == token.NoPos {
					if id, ok := c.Fun.(*ast.Ident); ok && id.Name == "open" {
						opened = c.Pos()
					}
				}
				id, ok := n.(*ast.Ident)
				if !ok || id.Name != "listFido2Slots" {
					return true
				}
				seen[owner]++
				if !allowed[owner] {
					t.Errorf("%s: %s uses listFido2Slots on a vault that may not be open; use fido2SlotsOf", fset.Position(id.Pos()), owner)
				}
				if owner == "removeFido2KeyOpen" && opened == token.NoPos {
					t.Errorf("%s: removeFido2KeyOpen uses listFido2Slots before it opens the vault", fset.Position(id.Pos()))
				}
				return true
			})
		}
	}
	for f := range allowed {
		if seen[f] == 0 {
			t.Errorf("%s no longer uses listFido2Slots: remove it from this list", f)
		}
	}
}
