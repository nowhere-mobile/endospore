package main

import (
	"encoding/hex"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// NWP-20270108-04: the vault reads around a sign-in and a resume use a vault only after it opened AND verified: the
// LASTSEAL line, the three entries of the sealed-telephony hand-off and the last-round note of a restore. An unsigned
// old vault goes on as before. "Altered" below means: parse the stored head, change one field, store it without
// signing again. Every test has its own profile name. test-vault-signin-read.sh re-runs this file against broken copies.

const (
	vsrPass = "vault signin read horse battery staple"
	vsrTime = int64(1700000000)
)

// vsrHead reads the stored bare head of (name, pass) and its key; se is the chip secret of a tied profile, or nil.
func vsrHead(t *testing.T, base, name string, se []byte) (*vault, []byte) {
	t.Helper()
	v, isV := parseVault(getHeadBlob(base, getRef(base, headKey(base, name, vsrPass))))
	if !isV {
		t.Fatalf("%q: the stored head is not a vault", name)
	}
	dk := openVaultDKSE(v, name, vsrPass, se)
	if dk == nil {
		t.Fatalf("%q: the stored head does not open", name)
	}
	return v, dk
}

// vsrPublish stores v exactly as it is, signature included, as the bare head of (name, vsrPass), and returns its hash.
func vsrPublish(t *testing.T, base, name string, v *vault) string {
	t.Helper()
	var head string
	put := func() {
		head = postBlob(base, serializeVault(v))
		putHead(base, name, vsrPass, head)
	}
	if isS3(base) {
		n := capBegin()
		put()
		capFlush(n)
	} else {
		put()
	}
	if got := getRef(base, headKey(base, name, vsrPass)); got != head {
		t.Fatalf("%q: the head was not published -- fixture bug", name)
	}
	return head
}

// vsrVaultKinds are the three forms of one head: signed, unsigned, and altered after it was signed.
var vsrVaultKinds = []struct {
	kind string
	make func(v *vault, dk []byte)
	used bool // the reader uses it
}{
	{"signed", func(v *vault, dk []byte) { v.LastSeal = vsrTime; signVault(v, dk) }, true},
	{"unsigned", func(v *vault, dk []byte) { v.LastSeal, v.Sig = vsrTime, "" }, true},
	{"altered", func(v *vault, dk []byte) { v.LastSeal = vsrTime - 1; signVault(v, dk); v.LastSeal = vsrTime }, false},
}

func TestVaultSignInRead_LastSeal(t *testing.T) {
	for _, c := range vsrVaultKinds {
		t.Run(c.kind, func(t *testing.T) {
			h := huRoamInSetup(t)
			name := "vsr-seal-" + c.kind
			h.vault(t, name, vsrPass)
			v, dk := vsrHead(t, "s3", name, nil)
			c.make(v, dk)
			vsrPublish(t, "s3", name, v)
			h.fresh()
			reply, log := huRoamIn(t, h, name, vsrPass)
			want := "LASTSEAL 1700000000\nOK 21"
			if !c.used {
				want = "OK 21"
			}
			if reply != want {
				t.Errorf("%s head: the reply is %q, want %q\n%s", c.kind, reply, want, log)
			}
			if huExists(h.dest, ".localsession") {
				t.Errorf("%s head: the sign-in became a throwaway", c.kind)
			}
		})
	}
}

func TestVaultSignInRead_LastSealOf(t *testing.T) {
	dk := randBytes(32)
	if got := lastSealOf(nil, dk); got != 0 {
		t.Errorf("no vault: lastSealOf = %d, want 0", got)
	}
	v := &vault{V: 1, LastSeal: vsrTime}
	if got := lastSealOf(v, nil); got != 0 {
		t.Errorf("an unsigned vault that did not open: lastSealOf = %d, want 0", got)
	}
	if got := lastSealOf(v, dk); got != vsrTime {
		t.Errorf("an unsigned vault that opened: lastSealOf = %d, want %d", got, vsrTime)
	}
	signVault(v, dk)
	if got := lastSealOf(v, dk); got != vsrTime {
		t.Errorf("a signed vault: lastSealOf = %d, want %d", got, vsrTime)
	}
	v.LastSeal++
	if got := lastSealOf(v, dk); got != 0 {
		t.Errorf("a signed vault with an altered time: lastSealOf = %d, want 0", got)
	}
}

// Each entry of the hand-off, over each form of the head. The altered field is last_seal: tel_priv is itself sealed, so
// an altered one stages nothing with or without the check.
func TestVaultSignInRead_HandoffNeedsAVerifiedVault(t *testing.T) {
	entries := []struct {
		entry, line string // the start of the entry's own log lines; %N is the quoted name
		run         func(base, name, head string)
	}{
		{"roamin", `roam-in %N`, func(_, name, head string) {
			telHandoffRoamInGuarded(name, vsrPass, head, nil, rbInboxUID, nil, nil)
		}},
		{"resume", `resume %N`, func(_, name, _ string) { telHandoffResume(name, vsrPass, rbInboxUID, nil) }},
		{"live", `%N user ` + rbInboxUID, func(base, name, _ string) {
			stageTelInboxForLiveSession(base, name, vsrPass, rbInboxUID, nil)
		}},
	}
	for _, e := range entries {
		for _, c := range vsrVaultKinds {
			t.Run(e.entry+"/"+c.kind, func(t *testing.T) {
				name := "vsr-tel-" + e.entry + "-" + c.kind
				base, ref, _ := rbInboxStore(t, name, vsrPass, false)
				t.Setenv("NOWHERE_FIDO2_HMAC", "")
				pinReadCapStore(t, base, 0) // the roam-in and resume entries read the literal "s3"
				v, dk := vsrHead(t, base, name, nil)
				c.make(v, dk)
				head := vsrPublish(t, base, name, v)
				out := captureStderr(t, func() { e.run(base, name, head) })
				rows, sealed, pending := len(rbInboxRows(t)), len(listSealed(ref)), len(listPending(ref))
				line := strings.ReplaceAll(e.line, "%N", `"`+name+`"`) +
					" -> telephony hand-off skipped: the stored vault did not verify -- the items stay sealed for the next sign-in\n"
				if c.used {
					if rows != 1 || pending != 1 {
						t.Errorf("staged %d rows with %d pending copies, want the one item staged\n%s", rows, pending, out)
					}
					if strings.Contains(out, "did not verify") {
						t.Errorf("a usable head printed the refusal:\n%s", out)
					}
					return
				}
				if rows != 0 || pending != 0 {
					t.Errorf("staged %d rows with %d pending copies from a vault that does not verify", rows, pending)
				}
				if sealed != 1 {
					t.Errorf("%d sealed items are left, want the 1 that waited", sealed)
				}
				if strings.Count(out, line) != 1 {
					t.Errorf("want this line once:\n%s\ngot:\n%s", line, out)
				}
			})
		}
	}
}

// The profile's ref can move between the sign-in's head read and the late job. The hand-off opens the vault it parsed
// (H1), never the one the ref names by then (H2, with another key).
func TestVaultSignInRead_HandoffOpensTheVaultItParsed(t *testing.T) {
	const name = "vsr-parsed"
	base, _, _ := rbInboxStore(t, name, vsrPass, false)
	t.Setenv("NOWHERE_FIDO2_HMAC", "")
	h1 := getRef(base, headKey(base, name, vsrPass))
	_, dk1 := vsrHead(t, base, name, nil)

	other := newHTTPStore(t)
	if createVault(other, name, vsrPass) == "" {
		t.Fatal("createVault returned no recovery code")
	}
	v2, dk2 := vsrHead(t, other, name, nil)
	if hex.EncodeToString(dk1) == hex.EncodeToString(dk2) {
		t.Fatal("the two vaults share one key -- fixture bug")
	}
	if h2 := vsrPublish(t, base, name, v2); h2 == h1 {
		t.Fatal("the ref did not move -- fixture bug")
	}
	pinReadCapStore(t, base, 0)
	out := captureStderr(t, func() { telHandoffRoamInGuarded(name, vsrPass, h1, nil, rbInboxUID, nil, nil) })
	if rows := rbInboxRows(t); len(rows) != 1 {
		t.Fatalf("mailbox rows %q, want the one item sealed to the parsed vault's key\n%s", rows, out)
	}
}

// The altered field is the scope index, replaced by another index sealed under the same key: it opens, so only the
// vault's signature tells it apart.
func TestVaultSignInRead_LastRoundNeedsAVerifiedVault(t *testing.T) {
	base := rrStore(t)
	const name = "vsr-round"
	rrProfile(t, base, name, vsrPass)
	v, idx, dk, _ := rrVault(t, base, name, vsrPass)
	if v.Sig == "" {
		t.Fatal("the sealed vault is not signed -- fixture bug")
	}
	idx[scopeRoundKey] = roundRec(vsrTime, "de=unreachable")
	v.Scopes = sealScopeIndex(dk, idx)
	const didNotRun = "the last-save check did not run (h58 #1)\n"
	note := func(v *vault) (log string, wrote bool) {
		out := filepath.Join(t.TempDir(), "lastsave.10")
		t.Setenv("NOWHERE_LASTSAVE_OUT", out)
		head := postBlob(base, serializeVault(v))
		log = captureStdout(t, func() { noteLastRound(base, name, dk, head) })
		_, err := os.Stat(out)
		return log, err == nil
	}

	log, wrote := note(v)
	if strings.Count(log, didNotRun) != 1 {
		t.Errorf("an altered vault: want one did-not-run line, got %q", log)
	}
	if wrote {
		t.Error("an altered vault: the last-save note was written")
	}
	if strings.Contains(log, "unsaved") || strings.Contains(log, "de=") {
		t.Errorf("an altered vault: the log names a part: %q", log)
	}

	signVault(v, dk)
	signedLog, signedWrote := note(v)
	v.Sig = ""
	unsignedLog, unsignedWrote := note(v)
	for _, c := range []struct {
		kind, log string
		wrote     bool
	}{{"signed", signedLog, signedWrote}, {"unsigned", unsignedLog, unsignedWrote}} {
		if !c.wrote || !strings.Contains(c.log, "the last save did not finish: de=unreachable unsaved") || strings.Contains(c.log, didNotRun) {
			t.Errorf("control: the %s vault with the same index: note written %v, log %q", c.kind, c.wrote, c.log)
		}
	}
}

// vsrKeyRuns is the number of kekSE runs of a tied profile's whole sign-in, its late job included, measured on main
// 89adc1199 with only the counter added. Each run is one Argon2id, so a second open for the LASTSEAL line delays the
// reply.
const vsrKeyRuns = 4

func TestVaultSignInRead_KeyRunsAtSignIn(t *testing.T) {
	h := huRoamInSetup(t)
	const name = "vsr-keyruns"
	h.vault(t, name, vsrPass)
	if err := sessionTie("s3", name, vsrPass, seA); err != nil {
		t.Fatal(err)
	}
	v, dk := vsrHead(t, "s3", name, seA)
	v.LastSeal = vsrTime
	signVault(v, dk)
	vsrPublish(t, "s3", name, v)
	h.fresh()
	lateWorkFresh(t)

	before := kekSERuns.Load()
	var reply string
	log := captureStderr(t, func() {
		reply = ropReply(t, func(c net.Conn) {
			handleRoamIn(c, h.dest, name, vsrPass, "21", hex.EncodeToString(seA), "")
		})
		lateWorkMu.Lock()
		lw := lateWorkCur
		lateWorkMu.Unlock()
		if lw == nil {
			t.Error("the sign-in started no late job")
			return
		}
		select {
		case <-lw.done:
		case <-time.After(30 * time.Second):
			t.Error("the late job did not end")
		}
	})
	if reply != "LASTSEAL 1700000000\nOK 21" {
		t.Fatalf("the tied sign-in's reply is %q\n%s", reply, log)
	}
	if got := kekSERuns.Load() - before; got != vsrKeyRuns {
		t.Errorf("the sign-in ran kekSE %d times, want %d (the count on main)\n%s", got, vsrKeyRuns, log)
	}
}
