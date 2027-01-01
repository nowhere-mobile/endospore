package main

// NWP-20270107-20: the sealed #media list this phone restored, kept beside the login roster (roster_copy.go). Backlog row
// "With two phones signed in to one profile, the other phone's saves can delete the photo list this phone restored; from
// then on this phone can neither save its photos nor sign out, and its screen says "signing out again usually works"".
//
// Two handsets share one cap-mode store with the release on and the shipped snapshot retention. A is the other phone, B
// is this one. Everything a release names is deleted from the store after each save, as the gateway's collection does.
// The tests named TestMediaAfterGateSeal_Copy run in test-media-after-gate-seal.sh, which also breaks each rule in turn.

import (
	"bytes"
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const rcopyPass = "the other phone deletes the list"

type rcopyPhones struct {
	r        *sprel
	a, b     *handset
	profile  string // name + "#media"
	ref      string // the roster's key
	key      []byte // the #media key
	head     string // the vault head B signed in to
	manifest string // the sealed list that head names
	restored chunkManifest
	n        int // photos taken so far, on both phones
}

// use makes the running process handset h: its unit id, state and blob cache, with this process's caches dropped.
func (p *rcopyPhones) use(t *testing.T, h *handset) {
	t.Helper()
	mediaLiveUse(t, h.state)
	contentCache = nil
	unitIDPath = h.unit
}

func (p *rcopyPhones) photo(t *testing.T, h *handset, who string) string {
	t.Helper()
	p.n++
	rel := fmt.Sprintf("DCIM/%s%d.jpg", who, p.n)
	h.putAt(rel, fmt.Sprintf("photo %d of %s %s", p.n, who, strings.Repeat("x", 50*p.n)), time.Unix(1700000000+int64(p.n)*60, 0))
	return rel
}

// save seals h's #media and deletes what the releases of that seal named. It returns the refusal and the log.
func (p *rcopyPhones) save(t *testing.T, h *handset) (refused, out string) {
	t.Helper()
	p.use(t, h)
	out = captureStdout(t, func() { refused = h.seal("#media") })
	got := p.r.sent(t)
	p.r.mu.Lock()
	p.r.reqs = nil
	p.r.mu.Unlock()
	sprmsCollect(p.r, got)
	return refused, out
}

func (p *rcopyPhones) mustSave(t *testing.T, h *handset, what string) {
	t.Helper()
	if refused, out := p.save(t, h); refused != "" {
		t.Fatalf("%s: %s, why=%q\n%s", what, outcome(refused), sealRefusedWhy, out)
	}
}

// inStore reports whether the store holds the blob h.
func (p *rcopyPhones) inStore(h string) bool {
	p.r.mu.Lock()
	defer p.r.mu.Unlock()
	_, ok := p.r.objs["blob/"+h]
	return ok
}

func (p *rcopyPhones) current(t *testing.T) chunkManifest {
	t.Helper()
	capReadCache = map[string]capEntry{}
	return headManifestOf(t, p.r.base, p.profile, rcopyPass)
}

// rcopySetup: A makes the #media head a vault and saves twice, then B signs in the way the restore verb does: the plan,
// finishRestore, and the copy of the sealed list the resolve handed back. split false is a session with the after-gate
// restore off: B then holds every restored file.
func rcopySetup(t *testing.T, name string, split bool) *rcopyPhones {
	t.Helper()
	r := sprelSetup(t, name, rcopyPass, 0)
	sprscOn(t)
	for _, k := range []string{"NOWHERE_SNAP_AUTO", "NOWHERE_SNAP_AUTO_RECENT", "NOWHERE_SNAP_AUTO_HOURLY",
		"NOWHERE_SEAL_FORCE", "NOWHERE_SEAL_FULL", "NOWHERE_SEAL_KIND", "NOWHERE_PHASE", "NOWHERE_CONVERGE"} {
		t.Setenv(k, "")
	}
	essentialMediaEnv(t)
	after := "1"
	if !split {
		after = ""
	}
	t.Setenv("NOWHERE_MEDIA_AFTER_GATE", after)
	t.Setenv("NOWHERE_MEDIA_AFTER_GATE_ALL", after)
	oldUnit := unitIDPath
	t.Cleanup(func() { unitIDPath, contentCache = oldUnit, nil })

	p := &rcopyPhones{r: r, profile: name + "#media", a: newHandset(t, r.base, name, rcopyPass), b: newHandset(t, r.base, name, rcopyPass)}
	p.ref = profileRefV2(p.profile, rcopyPass)
	p.key = deriveKey(p.profile, rcopyPass)
	p.photo(t, p.a, "a")
	p.mustSave(t, p.a, "setup: A's first save")
	bare := readHead(r.base, p.profile, rcopyPass)
	p.a.as(func() {
		n := capBegin()
		capSetSession(p.profile, rcopyPass, p.key)
		vh := publishRepointVault(r.base, p.profile, rcopyPass, buildScopeVault(p.key, p.profile, rcopyPass, bare))
		capFlush(n)
		writeRestoreReceipt(p.ref, vh)
	})
	for i := 0; i < 2; i++ {
		p.photo(t, p.a, "a")
		p.mustSave(t, p.a, "setup: A's save before B signs in")
	}

	p.use(t, p.b)
	key, sealed, head, ok := resolveKeyHead(r.base, p.profile, rcopyPass)
	if !ok || !bytes.Equal(key, p.key) {
		t.Fatal("setup: B cannot open the #media head")
	}
	p.head, p.manifest = head, rosterManifest(r.base, head)
	if p.manifest == p.head {
		t.Fatal("setup: the head B signs in to is not a vault")
	}
	if err := json.Unmarshal(unseal(key, sealed)[len(cdcMagic):], &p.restored); err != nil {
		t.Fatal(err)
	}
	p.b.as(func() {
		captureStdout(t, func() {
			mediaRestorePlan(p.profile, rcopyPass, head, p.restored)
			finishRestore(p.profile, rcopyPass, head, 0)
			keepRosterCopy(p.profile, rcopyPass, head, sealed, 0)
		})
		if aftergateActive(p.ref, head) != split {
			t.Fatalf("setup: the after-gate split is %v, want %v", !split, split)
		}
	})
	if !split {
		if err := os.CopyFS(p.b.work, os.DirFS(p.a.work)); err != nil {
			t.Fatal(err)
		}
		for rel, e := range p.restored.Ess {
			mt := time.Unix(0, e.MT)
			if err := os.Chtimes(filepath.Join(p.b.work, filepath.FromSlash(rel)), mt, mt); err != nil {
				t.Fatal(err)
			}
		}
	}
	return p
}

// saves runs one save per letter, each phone with a new photo of its own.
func (p *rcopyPhones) saves(t *testing.T, order string) {
	t.Helper()
	for i, c := range order {
		h, who := p.a, "a"
		if c == 'B' {
			h, who = p.b, "b"
		}
		p.photo(t, h, who)
		p.mustSave(t, h, fmt.Sprintf("save %d (%s) of %s", i+1, who, order))
	}
}

// gone is the state the row is about: after AA the list B restored is not in the store.
func (p *rcopyPhones) gone(t *testing.T) {
	t.Helper()
	if p.inStore(p.manifest) {
		t.Fatal("the list B restored is still in the store -- this test proves nothing")
	}
}

// bothSave: B's next save and its sign-out save land, and each head keeps every file of A's newest one.
func (p *rcopyPhones) bothSave(t *testing.T) {
	t.Helper()
	want := p.current(t).Ess
	mine := p.photo(t, p.b, "b")
	check := func(what string) {
		t.Helper()
		m := p.current(t)
		for rel, w := range want {
			if e, ok := m.Ess[rel]; !ok || e.Size != w.Size {
				t.Errorf("%s: %s left the head", what, rel)
			}
		}
		if _, ok := m.Ess[mine]; !ok {
			t.Errorf("%s: this phone's new photo is not in the head", what)
		}
		for _, c := range m.Chunks {
			if !p.inStore(c) {
				t.Errorf("%s: the head names a chunk the store does not hold", what)
			}
		}
	}
	p.mustSave(t, p.b, "B's next save")
	check("B's next save")
	mine = p.photo(t, p.b, "b")
	t.Setenv("NOWHERE_SEAL_KIND", "logoff")
	p.mustSave(t, p.b, "B's sign-out save")
	t.Setenv("NOWHERE_SEAL_KIND", "")
	check("B's sign-out save")
}

// T1, the row's test: the four orders that locked this phone in.
func TestMediaAfterGateSeal_CopyKeepsThisPhoneSaving(t *testing.T) {
	for _, order := range []string{"AA", "AAA", "BA", "BAA"} {
		t.Run(order, func(t *testing.T) {
			p := rcopySetup(t, "rcopy-lost-"+strings.ToLower(order), true)
			p.saves(t, order)
			p.gone(t)
			p.bothSave(t)
		})
	}
}

// T2: the ten other orders. Not in the suite's selector: a plain run only.
func TestRosterCopyOrders_TheOtherTenStillSave(t *testing.T) {
	for _, order := range []string{"", "A", "B", "BB", "BBA", "BBAA", "AB", "ABA", "ABAA", "ABAAAA"} {
		t.Run("order "+order, func(t *testing.T) {
			p := rcopySetup(t, "rcopy-other-"+strings.ToLower(order), true)
			p.saves(t, order)
			p.bothSave(t)
		})
	}
}

// T3: a copy of another head is not this session's list. The word of the refusal is not this test's.
func TestMediaAfterGateSeal_CopyOfAnotherHeadIsIgnored(t *testing.T) {
	p := rcopySetup(t, "rcopy-otherhead", true)
	p.saves(t, "AA")
	p.gone(t)
	p.b.as(func() {
		b, err := os.ReadFile(rosterCopyFile(p.ref))
		if err != nil || !bytes.HasPrefix(b, []byte(p.head+"\n")) {
			t.Fatalf("the copy does not start with the head B restored (%v)", err)
		}
		copy(b, strings.Repeat("ab", 32))
		if err := os.WriteFile(rosterCopyFile(p.ref), b, 0o600); err != nil {
			t.Fatal(err)
		}
	})
	before := readHead(p.r.base, p.profile, rcopyPass)
	p.photo(t, p.b, "b")
	if refused, out := p.save(t, p.b); refused == "" {
		t.Errorf("the seal used the list of another head\n%s", out)
	}
	if now := readHead(p.r.base, p.profile, rcopyPass); now != before {
		t.Errorf("the stored head moved from %s to %s", short(before), short(now))
	}
}

// T4: what is kept, what is not, and a write that fails.
func TestMediaAfterGateSeal_CopyIsKeptOnlyForACompleteMediaRestore(t *testing.T) {
	f := magFixture(t, "rcopykeep")
	t.Setenv("NOWHERE_STATE", t.TempDir())
	sealed := getBlob(f.a.base, f.atLogin)
	kept := func() []string {
		t.Helper()
		got, err := filepath.Glob(filepath.Join(restoreReceiptDir(), "rostermf.*"))
		if err != nil {
			t.Fatal(err)
		}
		return got
	}
	for _, c := range []struct {
		what, profile, head string
		sealed              []byte
		skipped             int
	}{
		{"an incomplete restore", f.profile, f.atLogin, sealed, 1},
		{"the bare vault", "rcopykeep", f.atLogin, sealed, 0},
		{"#de", "rcopykeep#de", f.atLogin, sealed, 0},
		{"no head", f.profile, "", sealed, 0},
		{"the none mark", f.profile, loginRosterNone, sealed, 0},
		{"no list in hand", f.profile, f.atLogin, nil, 0},
	} {
		keepRosterCopy(c.profile, magPass, c.head, c.sealed, c.skipped)
		if got := kept(); len(got) != 0 {
			t.Fatalf("%s: kept %v, want nothing", c.what, got)
		}
	}

	// A write that fails: one fixed line, no part of a file, and the list comes from the store.
	file := rosterCopyFile(f.ref)
	if err := os.MkdirAll(filepath.Join(file+".tmp", "full"), 0o700); err != nil {
		t.Fatal(err)
	}
	line := captureStderr(t, func() { keepRosterCopy(f.profile, magPass, f.atLogin, sealed, 0) })
	if strings.Count(line, "\n") != 1 || strings.Contains(line, f.atLogin[:12]) || strings.Contains(line, f.ref[:12]) ||
		strings.Contains(line, restoreReceiptDir()) {
		t.Errorf("a failed write printed %q, want one line with no path and no hash", line)
	}
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Errorf("a failed write left a copy (%v)", err)
	}
	if m, l := classifyRosterLoad(f.a.base, f.landedDK, f.ref, f.atLogin); l != mlOK || !maps.Equal(m.Ess, f.old.Ess) {
		t.Errorf("with no copy the store's list was not used: load=%d, %d rel(s)", int(l), len(m.Ess))
	}
	if err := os.RemoveAll(file + ".tmp"); err != nil {
		t.Fatal(err)
	}

	// Kept: the head, a newline, the sealed bytes unchanged, 0600.
	keepRosterCopy(f.profile, magPass, f.atLogin, sealed, 0)
	good := append([]byte(f.atLogin+"\n"), sealed...)
	if b, err := os.ReadFile(file); err != nil || !bytes.Equal(b, good) {
		t.Fatalf("the copy is not the head's line and the sealed bytes (%v)", err)
	}
	if fi, err := os.Stat(file); err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("the copy's mode: %v, %v", fi, err)
	}
	if m, ok := loadRosterCopy(f.landedDK, f.ref, f.atLogin); !ok || !maps.Equal(m.Ess, f.old.Ess) {
		t.Error("the copy does not open as the list that was restored")
	}

	// Any doubt is no copy.
	if _, ok := loadRosterCopy(bytes.Repeat([]byte{7}, len(f.landedDK)), f.ref, f.atLogin); ok {
		t.Error("the copy opened under another key")
	}
	line1 := []byte(f.atLogin + "\n")
	for what, b := range map[string][]byte{
		"empty":             {},
		"no newline":        []byte(f.atLogin),
		"no list":           line1,
		"a short list":      good[:len(good)-1],
		"not a list":        append(line1[:len(line1):len(line1)], seal(f.landedDK, []byte("a whole tar"))...),
		"a list not parsed": append(line1[:len(line1):len(line1)], seal(f.landedDK, append(cdcMagic[:len(cdcMagic):len(cdcMagic)], '{'))...),
	} {
		if err := os.WriteFile(file, b, 0o600); err != nil {
			t.Fatal(err)
		}
		if _, ok := loadRosterCopy(f.landedDK, f.ref, f.atLogin); ok {
			t.Errorf("%s: read as a copy", what)
		}
	}
	t.Setenv("NOWHERE_STATE", "")
	if got := rosterCopyFile(f.ref); got != "" {
		t.Errorf("rosterCopyFile with receipts off = %q", got)
	}
}

// land runs B's lander on the head B restored and returns what B's blob cache then records.
func (p *rcopyPhones) land(t *testing.T) string {
	t.Helper()
	p.use(t, p.b)
	mediaScopeServer.Store(nil)
	t.Cleanup(func() { mediaScopeServer.Store(nil); mediaBgLander.Store(nil) })
	l := startBgLander(p.r.base, p.profile, rcopyPass, p.b.work, p.b.state, nil)
	if l == nil {
		t.Fatal("no lander started")
	}
	mbrWaitClosed(t, l.done, "the lander's run")
	for rel := range p.restored.Ess {
		want, err := os.ReadFile(filepath.Join(p.a.work, filepath.FromSlash(rel)))
		if err != nil {
			t.Fatal(err)
		}
		if got := mlRead(t, filepath.Join(p.b.work, filepath.FromSlash(rel))); got != string(want) {
			t.Errorf("%s landed as %q", rel, got)
		}
	}
	b, err := os.ReadFile(blobCachePathIn(p.b.state))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return string(b)
}

// T5: with the list gone from the store the lander starts from the copy, and does not record the lost list as present:
// a later save would skip its upload and publish a head that names nothing. The control has the list in the store.
func TestMediaAfterGateSeal_CopyStartsTheLander(t *testing.T) {
	t.Run("the list is gone", func(t *testing.T) {
		p := rcopySetup(t, "rcopy-land-gone", true)
		p.saves(t, "AA")
		p.gone(t)
		if cache := p.land(t); strings.Contains(cache, p.manifest) || strings.Contains(cache, p.head) {
			t.Error("the lander recorded a list the store has lost as present in it")
		}
	})
	t.Run("the list is in the store", func(t *testing.T) {
		p := rcopySetup(t, "rcopy-land-there", true)
		if !p.inStore(p.manifest) {
			t.Fatal("control: the list is not in the store")
		}
		if cache := p.land(t); !strings.Contains(cache, p.manifest) {
			t.Error("control: the lander did not record the stored list as present")
		}
	})
}

// T6: Delete from store still knows which photos are on their way.
func TestMediaAfterGateSeal_CopyGivesTheFolderDeleteItsPendingSet(t *testing.T) {
	p := rcopySetup(t, "rcopy-pending", true)
	p.saves(t, "AA")
	p.gone(t)
	p.use(t, p.b)
	got := deleteMediaPendingOf(p.r.base, p.b.name, rcopyPass, nil)
	if len(got) != len(p.restored.Ess) || len(got) == 0 {
		t.Fatalf("pending = %v, want the %d restored photos that have not landed", got, len(p.restored.Ess))
	}
	for rel := range p.restored.Ess {
		if !got[rel] {
			t.Errorf("%s is not pending", rel)
		}
	}
}

// T7: a passphrase change moves the copy with the roster, and the moved copy needs no store.
func TestMediaAfterGateSeal_CopyMovesWithAPassphraseChange(t *testing.T) {
	const newPass = "a completely different passphrase"
	f := magFixture(t, "rcopyrotate")
	t.Setenv("NOWHERE_STATE", t.TempDir())
	loginArrived(f.ref, f.atLogin)
	keepRosterCopy(f.profile, magPass, f.atLogin, getBlob(f.a.base, f.atLogin), 0)
	want, err := os.ReadFile(rosterCopyFile(f.ref))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := rotateVault(f.a.base, f.a.name, magPass, newPass, nil, true); err != nil {
		t.Fatalf("rotate: %v", err)
	}
	newRef := profileRefV2(f.profile, newPass)
	if got, err := os.ReadFile(rosterCopyFile(newRef)); err != nil || !bytes.Equal(got, want) {
		t.Fatalf("the copy did not move to the new passphrase's name (%v)", err)
	}
	if _, err := os.Stat(rosterCopyFile(f.ref)); !os.IsNotExist(err) {
		t.Errorf("the copy is still under the old passphrase's name (%v)", err)
	}
	m, l := classifyRosterLoad("http://127.0.0.1:1", f.landedDK, newRef, loginRosterHead(newRef))
	if l != mlOK || !maps.Equal(m.Ess, f.old.Ess) {
		t.Errorf("with no store to reach, load=%d with %d rel(s), want the copy", int(l), len(m.Ess))
	}
}

// T8: the restore verb keeps the copy right after finishRestore, and never a legacy head's whole tar.
func TestMediaAfterGateSeal_CopyIsKeptByTheRestoreVerb(t *testing.T) {
	src, err := readSource(t, "main.go")
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(src, "keepRosterCopy("); n != 1 {
		t.Errorf("main.go calls keepRosterCopy %d times, want once", n)
	}
	if !containsSrc(src, "\t\tfinishRestore(profile, pass, restoredHead, skipped)\n"+
		"\t\tkeepRosterCopy(profile, pass, restoredHead, manifestBlob, skipped)\n") {
		t.Error("the restore verb does not keep the copy on the line after finishRestore")
	}
	_, legacy, ok := strings.Cut(src, "skipped = untarFrom(dest, bytes.NewReader(pt)) // pre-CDC ref: the blob IS the tar\n")
	if !ok {
		t.Fatal("the legacy arm of the restore verb is not where this test looks")
	}
	if line, _, _ := strings.Cut(legacy, "\n"); !strings.HasPrefix(strings.TrimSpace(line), "manifestBlob = nil") {
		t.Errorf("the legacy arm goes on with %q: a whole tar would be kept in the state tmpfs", line)
	}
}

// T9: with no split there is no refusal, and without the list the other phone's new photo left the head.
func TestMediaAfterGateSeal_CopyKeepsTheOtherPhonesNewPhotoWithNoSplit(t *testing.T) {
	p := rcopySetup(t, "rcopy-nosplit", false)
	p.saves(t, "AA")
	p.gone(t)
	p.bothSave(t)
}
