package main

// NWP-20261216-09 (#24, h53 #3, h57 #6; docs/product-decisions.md): REISSUE-RECOVERY mints a replacement 12-word
// recovery code for the signed-in profile and revokes the old one. Every test drives the verb through handleLogin on
// its own profile and its own cap-mode fake store (capLockEnv), with roamd's fido2adopt stubbed (adoptFido2Worker):
// no test reaches a real worker. A code "recovers" when recoverVault opens the vault with it, on a read cache reset
// as a fresh device's would be. test-recovery-reissue.sh re-runs these against mutants of recovery_reissue.go.

import (
	"bufio"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/tyler-smith/go-bip39"
)

type rrArm struct {
	name, pass, dest string
	words            string // the code createVault returned
	keys             []rktKey
	reply            string // what the stubbed fido2adopt answers
	write            []byte // the hmac it writes to .fido2hmac before it answers OK; nil writes nothing
	calls            int
}

// rrSetup is a stored session of name with one enrolled key per tag (none = a keyless vault). The sign-in cached the
// first key's hmac in .fido2hmac (ten seconds old) and in NOWHERE_FIDO2_HMAC, as a real session holds it, so only the
// rule that the cached answer is never the tap keeps a test from opening through it.
func rrSetup(t *testing.T, name string, tags ...string) *rrArm {
	t.Helper()
	capLockEnv(t)
	contentCache = nil
	// One test binary shares the push's fence sample (see rotateFixture): a pushProfile in an earlier test leaves
	// pushFenceSampled set, and the fence arm/lift of TestRecoveryReissue_StoreRefusal then moves the sequence under
	// it, so every later publish in this process reads as fenced.
	pushFenceSeq, pushFenceSampled = 0, false
	t.Cleanup(func() { pushFenceSeq, pushFenceSampled = 0, false })
	t.Cleanup(clearStaleHit)
	t.Setenv("NOWHERE_FIDO2_HMAC", "")
	a := &rrArm{name: name, pass: "pw " + name, dest: t.TempDir(), reply: "OK"}
	a.words = createVault("s3", a.name, a.pass)
	if a.words == "" {
		t.Fatal("createVault returned no recovery code")
	}
	for _, tag := range tags {
		k := rktNewKey(t, tag)
		if err := enrollFido2("s3", a.name, a.pass, k.cred, k.salt, hex.EncodeToString(k.hmac), false, "usb", nil); err != nil {
			t.Fatalf("enrol %s: %v", tag, err)
		}
		a.keys = append(a.keys, k)
		t.Setenv("NOWHERE_FIDO2_HMAC", hex.EncodeToString(a.keys[0].hmac)) // the next enrol opens with the first key
	}
	t.Setenv("NOWHERE_STATE", a.dest)
	if err := markRoamSession(a.dest, a.name, a.pass, euUID, ""); err != nil {
		t.Fatal(err)
	}
	stash := filepath.Join(a.dest, ".fido2hmac")
	if len(a.keys) > 0 {
		if err := os.WriteFile(stash, []byte(hex.EncodeToString(a.keys[0].hmac)), 0o600); err != nil {
			t.Fatal(err)
		}
		past := time.Now().Add(-10 * time.Second)
		if err := os.Chtimes(stash, past, past); err != nil {
			t.Fatal(err)
		}
	}
	old := adoptFido2Worker
	t.Cleanup(func() { adoptFido2Worker = old })
	adoptFido2Worker = func(dest, op, name, pass, uid, se string, onProg func(string)) string {
		a.calls++
		if a.reply == "OK" && a.write != nil {
			if err := os.WriteFile(stash, []byte(hex.EncodeToString(a.write)), 0o600); err != nil {
				t.Error(err)
			}
			future := time.Now().Add(10 * time.Second)
			if err := os.Chtimes(stash, future, future); err != nil {
				t.Error(err)
			}
		}
		return a.reply
	}
	return a
}

// send drives one REISSUE-RECOVERY request through handleLogin and returns its reply line.
func (a *rrArm) send(t *testing.T, pass string) string {
	t.Helper()
	cli, srv := net.Pipe()
	done := make(chan struct{})
	go func() { handleLogin(srv, a.dest); close(done) }()
	if _, err := cli.Write([]byte("REISSUE-RECOVERY\n" + pass + "\n")); err != nil {
		t.Fatalf("write: %v", err)
	}
	line, err := bufio.NewReader(cli).ReadString('\n')
	cli.Close()
	<-done
	if err != nil {
		t.Fatalf("REISSUE-RECOVERY: no reply line (%v), got %q", err, line)
	}
	return strings.TrimSpace(line)
}

// rrWords returns the 12 words of an OK reply, failing t on any other reply.
func rrWords(t *testing.T, reply string) string {
	t.Helper()
	w, ok := strings.CutPrefix(reply, "OK RECOVERY ")
	if !ok || len(strings.Fields(w)) != 12 || !bip39.IsMnemonicValid(w) {
		t.Fatalf("reply %q, want OK RECOVERY <12 valid words>", reply)
	}
	return w
}

// rrRecovers reports whether words recover name's vault, as a fresh device would try them (an empty read cache).
func rrRecovers(t *testing.T, name, words, newpass string) bool {
	t.Helper()
	capReadCache = map[string]capEntry{}
	t.Cleanup(clearSealExpectations)
	err := daemonVaultErr(func() error { return recoverVault("s3", name, words, newpass) })
	if err != nil {
		t.Logf("%s: recovery refused: %v", name, err)
	}
	return err == nil
}

// rrRef is the recovery ref the words name.
func rrRef(t *testing.T, name, words string) string {
	t.Helper()
	e, err := bip39.EntropyFromMnemonic(words)
	if err != nil {
		t.Fatal(err)
	}
	return recoveryRef(name, e)
}

func rrHead(t *testing.T, name, pass string) string {
	t.Helper()
	hd, _, ok := readVaultHead("s3", name, pass)
	if hd.val == "" || !ok {
		t.Fatalf("%s: no vault head", name)
	}
	return hd.val
}

// rrCapture runs fn with os.Stdout and os.Stderr each sent into a pipe, and returns all both received.
func rrCapture(t *testing.T, fn func()) string {
	t.Helper()
	oldOut, oldErr := os.Stdout, os.Stderr
	pr, pw, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	var b strings.Builder
	var wg sync.WaitGroup
	wg.Add(1)
	go func() { defer wg.Done(); io.Copy(&b, pr) }()
	os.Stdout, os.Stderr = pw, pw
	func() {
		defer func() { os.Stdout, os.Stderr = oldOut, oldErr }()
		fn()
	}()
	pw.Close()
	wg.Wait()
	pr.Close()
	return b.String()
}

// The fresh tap of a key replaces the code: the new words recover, the old words are refused, and the head keeps its
// key slot, its manifest and its other fields.
func TestRecoveryReissue_ReplacesCode(t *testing.T) {
	a := rrSetup(t, "rr-replace", "rr-replace-a")
	a.write = a.keys[0].hmac
	before, err := readSessionVault("s3", a.name, a.pass)
	if err != nil {
		t.Fatal(err)
	}
	words := rrWords(t, a.send(t, a.pass))
	if a.calls != 1 {
		t.Errorf("the worker ran %d times, want fido2adopt once", a.calls)
	}
	if words == a.words {
		t.Fatal("the reissue answered the old code")
	}
	after, err := readSessionVault("s3", a.name, a.pass)
	if err != nil {
		t.Fatal(err)
	}
	if after.RecoveryRef != rrRef(t, a.name, words) || after.Version != before.Version+1 {
		t.Errorf("the head names recovery ref %.8s.. at version %d, want the new code's ref at %d",
			after.RecoveryRef, after.Version, before.Version+1)
	}
	if after.Manifest != before.Manifest || after.TelPub != before.TelPub || after.Scopes != before.Scopes ||
		len(listFido2Slots(after)) != 1 || len(after.Slots) != len(before.Slots) {
		t.Error("the reissue changed a field other than the recovery slot and its ref")
	}
	if rrRecovers(t, a.name, a.words, "pw rr-replace old") {
		t.Fatal("the OLD words still recover after the reissue answered OK: the old ref was not tombstoned")
	}
	if !rrRecovers(t, a.name, words, "pw rr-replace new") {
		t.Fatal("the NEW words do not recover the vault")
	}
}

func TestRecoveryReissue_WrongPassphrase(t *testing.T) {
	a := rrSetup(t, "rr-wrongpass")
	head := rrHead(t, a.name, a.pass)
	for _, p := range []string{"pw rr-wrongpasx", "", a.pass + " "} {
		if got := a.send(t, p); got != "ERR-PASS" {
			t.Errorf("passphrase %q: reply %q, want ERR-PASS", p, got)
		}
	}
	if rrHead(t, a.name, a.pass) != head {
		t.Error("a refused passphrase moved the head")
	}
	if !rrRecovers(t, a.name, a.words, "pw rr-wrongpass new") {
		t.Error("the old words stopped recovering after a refused passphrase")
	}
}

// A key-enrolled vault with no fresh tap: the worker found no key, or answered OK and wrote nothing. The hmac cached
// at sign-in (in .fido2hmac and NOWHERE_FIDO2_HMAC) opens the vault, and must never answer for the tap.
func TestRecoveryReissue_MissingTap(t *testing.T) {
	a := rrSetup(t, "rr-notap", "rr-notap-a")
	head := rrHead(t, a.name, a.pass)
	for _, reply := range []string{"ERR-NOKEY", "OK"} {
		a.reply = reply
		if got := a.send(t, a.pass); got != "ERR-TAP" {
			t.Errorf("fido2adopt %s with no new hmac: reply %q, want ERR-TAP", reply, got)
		}
	}
	if a.calls != 2 {
		t.Errorf("the worker ran %d times, want twice", a.calls)
	}
	if rrHead(t, a.name, a.pass) != head {
		t.Error("a refused tap moved the head")
	}
}

func TestRecoveryReissue_WrongTap(t *testing.T) {
	a := rrSetup(t, "rr-wrongtap", "rr-wrongtap-a")
	head := rrHead(t, a.name, a.pass)
	a.write = rktNewKey(t, "rr-wrongtap-stranger").hmac
	if got := a.send(t, a.pass); got != "ERR-TAP" {
		t.Errorf("a fresh tap of a never-enrolled key: reply %q, want ERR-TAP", got)
	}
	if rrHead(t, a.name, a.pass) != head {
		t.Error("a refused tap moved the head")
	}
	if os.Getenv("NOWHERE_FIDO2_HMAC") != hex.EncodeToString(a.keys[0].hmac) {
		t.Error("a refused tap replaced the session's hmac")
	}
}

// h53 #3: a fresh tap of ANY enrolled key, not only the first.
func TestRecoveryReissue_AnyEnrolledKey(t *testing.T) {
	a := rrSetup(t, "rr-anykey", "rr-anykey-a", "rr-anykey-b")
	a.write = a.keys[1].hmac
	words := rrWords(t, a.send(t, a.pass))
	if v, err := readSessionVault("s3", a.name, a.pass); err != nil || len(listFido2Slots(v)) != 2 {
		t.Fatalf("after the reissue the head lost a key (err %v)", err)
	}
	if !rrRecovers(t, a.name, words, "pw rr-anykey new") {
		t.Fatal("the new words do not recover the vault")
	}
}

// No key = the passphrase only; a tie to this phone adds nothing. Neither runs the worker.
func TestRecoveryReissue_KeylessAndTied(t *testing.T) {
	a := rrSetup(t, "rr-keyless")
	words := rrWords(t, a.send(t, a.pass))
	if a.calls != 0 {
		t.Errorf("a keyless vault ran the worker %d times", a.calls)
	}
	if rrRecovers(t, a.name, a.words, "pw rr-keyless old") || !rrRecovers(t, a.name, words, "pw rr-keyless new") {
		t.Error("keyless: the old words still recover, or the new ones do not")
	}

	b := rrSetup(t, "rr-tied")
	secret := []byte("rr-tied handset secret")
	if err := enrollSE("s3", b.name, b.pass, secret); err != nil {
		t.Fatal(err)
	}
	if err := markRoamSession(b.dest, b.name, b.pass, euUID, hex.EncodeToString(secret)); err != nil {
		t.Fatal(err)
	}
	words = rrWords(t, b.send(t, b.pass))
	if b.calls != 0 {
		t.Errorf("a tied vault ran the worker %d times", b.calls)
	}
	if v, err := readSessionVault("s3", b.name, b.pass); err == nil && !v.Hardened {
		t.Error("the reissue un-hardened a tied vault")
	}
	if rrRecovers(t, b.name, b.words, "pw rr-tied old") || !rrRecovers(t, b.name, words, "pw rr-tied new") {
		t.Error("tied: the old words still recover, or the new ones do not")
	}
}

func TestRecoveryReissue_SessionRefusals(t *testing.T) {
	a := rrSetup(t, "rr-nosession")
	if err := os.Remove(filepath.Join(a.dest, roamSessionFile)); err != nil {
		t.Fatal(err)
	}
	if got := a.send(t, a.pass); got != "ERR-NOSESSION" {
		t.Errorf("no session: reply %q, want ERR-NOSESSION", got)
	}
	for i, mark := range []func(string){markLocalSession, markOfflineSession} {
		b := rrSetup(t, []string{"rr-local", "rr-offline"}[i], "rr-nostore-a")
		mark(b.dest)
		if got := b.send(t, b.pass); got != "ERR-NOTSTORED" {
			t.Errorf("reply %q, want ERR-NOTSTORED", got)
		}
		if b.calls != 0 {
			t.Errorf("the worker ran %d times for a session with no stored profile", b.calls)
		}
	}
}

// The passphrase line counts only with its LF: a request cut after it never reaches the tap or the store.
func TestRecoveryReissue_TruncatedLine(t *testing.T) {
	a := rrSetup(t, "rr-trunc", "rr-trunc-a")
	a.write = a.keys[0].hmac
	head := rrHead(t, a.name, a.pass)
	if got := strictArgDrive(t, a.dest, "REISSUE-RECOVERY\n"+a.pass); strings.TrimSpace(got) != "ERR" {
		t.Errorf("an unterminated passphrase line: reply %q, want ERR", got)
	}
	if a.calls != 0 || rrHead(t, a.name, a.pass) != head {
		t.Error("an unterminated passphrase line reached the tap or the store")
	}
}

// A store refusal before the head lands (the delete fence on the head) answers ERR-STORE and no words, and the old
// words keep recovering.
func TestRecoveryReissue_StoreRefusal(t *testing.T) {
	a := rrSetup(t, "rr-storeref")
	head := rrHead(t, a.name, a.pass)
	wref, _ := headWriteRef(a.name, a.pass)
	armSealFence([]string{wref})
	t.Cleanup(func() { liftSealFence([]string{wref}); clearSealExpectations(); sealFenceHit = false })
	if got := a.send(t, a.pass); got != "ERR-STORE" {
		t.Errorf("a refused head: reply %q, want ERR-STORE", got)
	}
	liftSealFence([]string{wref})
	clearSealExpectations()
	sealFenceHit = false
	if rrHead(t, a.name, a.pass) != head {
		t.Error("the head moved although the store refused it")
	}
	if !rrRecovers(t, a.name, a.words, "pw rr-storeref new") {
		t.Error("the old words stopped recovering after a refused reissue")
	}
}

// The tombstone of the old code refused after the new head landed: ERR-STORE and no words. The old words still
// recover until a retry (the residual handleReissueRecovery states); the retry tombstones both the old code and the
// one the refused attempt minted.
func TestRecoveryReissue_TombstoneRefusal(t *testing.T) {
	a := rrSetup(t, "rr-tombref")
	oldRef := rrRef(t, a.name, a.words)
	capStorePutStatus = func(k string, _ http.Header) (int, string) {
		if k == "ref/"+oldRef {
			return http.StatusForbidden, "refused"
		}
		return 0, ""
	}
	var reply string
	out := rrCapture(t, func() { reply = a.send(t, a.pass) })
	if reply != "ERR-STORE" {
		t.Fatalf("a refused tombstone: reply %q, want ERR-STORE", reply)
	}
	if !strings.Contains(out, "1 old-code tombstone(s) refused") || strings.Contains(out, oldRef) || strings.Contains(out, a.name) {
		t.Errorf("the refusal's log line is not the count-only line: %q", out)
	}
	mid, err := readSessionVault("s3", a.name, a.pass)
	if err != nil || mid.RecoveryRef == oldRef {
		t.Fatal("the new head did not land before the tombstone")
	}
	capStorePutStatus = nil
	words := rrWords(t, a.send(t, a.pass))
	if rrRecovers(t, a.name, a.words, "pw rr-tombref old") {
		t.Error("the retry left the first old code recovering")
	}
	if got := getRef("s3", mid.RecoveryRef); got != "" {
		t.Error("the retry left the refused attempt's code resolving")
	}
	if !rrRecovers(t, a.name, words, "pw rr-tombref new") {
		t.Error("the retry's words do not recover the vault")
	}
}

// The authority is checked again on the head the bracket reads: a key enrolled after the first read needs the tap.
func TestRecoveryReissue_CurrentHead(t *testing.T) {
	a := rrSetup(t, "rr-curhead")
	v, err := readSessionVault("s3", a.name, a.pass)
	if err != nil {
		t.Fatal(err)
	}
	dk := unwrapDK(v, "pass", deriveKey(a.name, a.pass))
	k := rktNewKey(t, "rr-curhead-a")
	if err := enrollFido2("s3", a.name, a.pass, k.cred, k.salt, hex.EncodeToString(k.hmac), false, "usb", nil); err != nil {
		t.Fatal(err)
	}
	head := rrHead(t, a.name, a.pass)
	if _, _, err := reissueRecoveryCode("s3", a.name, a.pass, dk, v.Sig != "", nil, nil); !errors.Is(err, errReissueTap) {
		t.Errorf("a key enrolled since the first read, and no tap: err %v, want errReissueTap", err)
	}
	if rrHead(t, a.name, a.pass) != head {
		t.Error("the refused reissue moved the head")
	}
	if w, _, err := reissueRecoveryCode("s3", a.name, a.pass, dk, v.Sig != "", k.hmac, nil); err != nil || w == "" {
		t.Errorf("the same reissue with a tap of the new key: err %v", err)
	}
}

// The words reach the socket and nothing else: no stdout, no stderr, no create-code memo, no file in the state dir.
func TestRecoveryReissue_NoSecretOutput(t *testing.T) {
	a := rrSetup(t, "rr-secret", "rr-secret-a")
	var reply, wrong string
	out := rrCapture(t, func() {
		a.write = rktNewKey(t, "rr-secret-stranger").hmac
		wrong = a.send(t, a.pass) // a refusal's log lines
		a.write = a.keys[0].hmac
		reply = a.send(t, a.pass)
	})
	if wrong != "ERR-TAP" {
		t.Errorf("the stranger's tap: reply %q, want ERR-TAP", wrong)
	}
	words := rrWords(t, reply) // the control: the reply holds the words
	if !strings.Contains(out, "reissue-recovery") {
		t.Fatalf("the capture saw no log line at all, so it proves nothing: %q", out)
	}
	f := strings.Fields(words)
	for i := 0; i+1 < len(f); i++ { // any two words in their order, so a log line holding part of the code fails too
		if strings.Contains(out, f[i]+" "+f[i+1]) {
			t.Fatalf("the recovery words reached stdout or stderr: %q", out)
		}
	}
	if strings.Contains(out, a.pass) {
		t.Fatalf("the passphrase reached stdout or stderr: %q", out)
	}
	if !strings.Contains(out, `"`+a.name+`"`) {
		t.Errorf("the success line does not name the profile with %%q: %q", out)
	}
	_ = filepath.Walk(a.dest, func(p string, fi os.FileInfo, err error) error {
		if err == nil && !fi.IsDir() {
			if b, _ := os.ReadFile(p); strings.Contains(string(b), words) {
				t.Errorf("the words were written to %s", filepath.Base(p))
			}
		}
		return nil
	})
	if takeCreatedCode(a.name, a.pass) != "" || takePromotedCode(a.name, a.pass) != "" {
		t.Error("a reissue put its words in the create-code memo")
	}
}

// REISSUE-RECOVERY answers BUSY at once while another session verb holds sessionMu.
func TestRecoveryReissue_Busy(t *testing.T) {
	a := rrSetup(t, "rr-busy")
	sessionMu.Lock()
	got := a.send(t, a.pass)
	sessionMu.Unlock()
	if got != "BUSY" {
		t.Errorf("reply %q while sessionMu is held, want BUSY", got)
	}
}
