package main

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

// NWP-20261219-01: the cold lock pushes the DRM park after the switch (coldlock_drm.go), and #drm is a sibling scope
// in every list that names #keys or #sys beside the main scopes. test-drm-roam.sh runs these, plain and with --mutate.

// drmLockAndWait runs one explicit cold lock to its end and returns the teardown's recorder.
func drmLockAndWait(t *testing.T, dest string) {
	t.Helper()
	clwLock(t, dest, 0)
	if !clwWaitFor(5*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the teardown never finished")
	}
	if !clwExists(dest, ".coldlock") {
		t.Fatal("control failed: the lock did not commit")
	}
}

func TestColdLockDRMPushAfterSwitch(t *testing.T) {
	dest, rec, _ := clwSetup(t)
	drmLockAndWait(t, dest)
	rec.mu.Lock()
	drms := append([]clwCall(nil), rec.drms...)
	rec.mu.Unlock()
	if len(drms) != 1 {
		t.Fatalf("the DRM park push ran %d times, want 1", len(drms))
	}
	d := drms[0]
	if d.switchUID != "10" {
		t.Errorf("the DRM push ran before the switch was published (pendingSwitchUID %q): it delays the gate", d.switchUID)
	}
	if d.lockUID != "" {
		t.Errorf("the DRM push ran after the LOCK was published (pendingLockUID %q)", d.lockUID)
	}
	if d.pass != "pw" {
		t.Errorf("the DRM push did not get the cold-lock request's passphrase")
	}
	if !d.rwHeld || d.slotLen != 1 {
		t.Errorf("the DRM push ran outside the held RW slot (held %v, slot %d)", d.rwHeld, d.slotLen)
	}
	relays, sweeps := rec.preStops()
	if len(relays) != 1 || len(sweeps) != 1 || relays[0].switchUID != "10" || sweeps[0].lockUID != "" {
		t.Errorf("control: relay %v sweep %v", relays, sweeps)
	}
	for _, c := range rec.snapshot() {
		if c.op == "btpark" && (c.switchUID != "" || c.lockUID != "") {
			t.Errorf("btpark saw the switch (%q) or the lock (%q)", c.switchUID, c.lockUID)
		}
	}
}

func TestColdLockDRMPushBlockedKeepsTheSwitchVisible(t *testing.T) {
	dest, rec, _ := clwSetup(t)
	block := make(chan struct{})
	rec.drmBlock = block
	var once sync.Once
	t.Cleanup(func() { once.Do(func() { close(block) }) })
	clwLock(t, dest, 0)
	if !clwWaitFor(5*time.Second, func() bool { rec.mu.Lock(); defer rec.mu.Unlock(); return len(rec.drms) == 1 }) {
		t.Fatal("the DRM push never started")
	}
	pendingReapMu.Lock()
	sw, lk := pendingSwitchUID, pendingLockUID
	pendingReapMu.Unlock()
	if sw != "10" || lk != "" {
		t.Errorf("while the DRM push is blocked: switch %q lock %q, want switch 10 and no lock", sw, lk)
	}
	if len(laneRW.slot) != 1 {
		t.Errorf("the teardown released the RW slot while its DRM push still ran")
	}
	once.Do(func() { close(block) })
	if !clwWaitFor(5*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the teardown never finished")
	}
}

func TestColdLockDRMPushNotSentByARevokedLock(t *testing.T) {
	dest, rec, hold := clwSetup(t)
	hold.take()
	par := coldLockParks.Load()
	clwLock(t, dest, 1000)
	if !clwWaitFor(2*time.Second, func() bool { return len(rec.ops()) >= 1 }) {
		t.Fatal("the credential step never ran")
	}
	clwParked(t, par)
	lastPresentAt.Store(2000)
	hold.give()
	if !clwWaitFor(2*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the teardown never finished")
	}
	if clwExists(dest, ".coldlock") {
		t.Fatal("control failed: the lock committed")
	}
	rec.mu.Lock()
	n := len(rec.drms)
	rec.mu.Unlock()
	if n != 0 {
		t.Errorf("a revoked lock pushed the DRM park %d time(s)", n)
	}
}

// drmWorkerRec stands in for coldLockWorker and records every op it is sent.
type drmWorkerRec struct {
	mu    sync.Mutex
	calls []string
}

func (r *drmWorkerRec) worker(dest, op, name, pass, uid, seSecret string, rwHeld bool) string {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.calls = append(r.calls, strings.Join([]string{op, name, pass, uid, "se=" + seSecret, map[bool]string{true: "held", false: "free"}[rwHeld]}, "|"))
	return "OK"
}

func TestColdLockDRMTieFlag(t *testing.T) {
	// The state read from the marker.
	for _, c := range []struct {
		label, se string
		write     bool
		want      drmTieState
	}{
		{"untied", "", true, drmTieUntied},
		{"tied", "a1b2c3d4", true, drmTieTied},
		{"malformed chip field", "zz-not-hex", true, drmTieUnknown},
		{"no marker", "", false, drmTieUnknown},
	} {
		dest := t.TempDir()
		if c.write {
			if err := writeRoamSession(dest, "drmtie-"+c.label, "pw", "10", c.se, false); err != nil {
				t.Fatal(err)
			}
		}
		if got := coldLockDRMTie(dest); got != c.want {
			t.Errorf("%s: coldLockDRMTie = %s, want %s", c.label, got, c.want)
		}
	}
	// A damaged marker (a uid that is not a number) is not complete: unknown.
	dest := t.TempDir()
	if err := os.WriteFile(filepath.Join(dest, ".roamsession"), []byte("drmtie-damaged\npw\n\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := coldLockDRMTie(dest); got != drmTieUnknown {
		t.Errorf("damaged marker: coldLockDRMTie = %s, want unknown", got)
	}
	// Only an explicit untied state sends drmparkpush; it carries the request's credentials, no chip input, the hold.
	prev := coldLockWorker
	t.Cleanup(func() { coldLockWorker = prev })
	for _, c := range []struct {
		tie  drmTieState
		want []string
	}{
		{drmTieUntied, []string{"drmparkpush|drmtie-p|pw|10|se=|held"}},
		{drmTieTied, nil},
		{drmTieUnknown, nil},
	} {
		r := &drmWorkerRec{}
		coldLockWorker = r.worker
		drmPushAtLock(t.TempDir(), "drmtie-p", "pw", "10", c.tie)
		if !slices.Equal(r.calls, c.want) {
			t.Errorf("tie %s: worker calls %q, want %q", c.tie, r.calls, c.want)
		}
	}
	// Through the real cold lock: a tied session's teardown hands the push the tied state.
	dest, rec, _ := clwSetup(t)
	if err := markRoamSession(dest, "alice", "pw", "10", "a1b2c3d4"); err != nil {
		t.Fatal(err)
	}
	drmLockAndWait(t, dest)
	rec.mu.Lock()
	ties := append([]drmTieState(nil), rec.drmTies...)
	rec.mu.Unlock()
	if len(ties) != 1 || ties[0] != drmTieTied {
		t.Errorf("the teardown handed the DRM push tie states %v, want [tied]", ties)
	}
}

func TestDRMDeleteHead(t *testing.T) {
	base := newHTTPStore(t)
	name, pass := "drmdel-p", "drm delete horse battery"
	createVault(base, name, pass)
	putRef(base, profileRefV2(name+"#drm", pass), "head-drm")
	if got := deleteProfile(base, name, pass); got != "deleted" {
		t.Fatalf("delete: got %q, want deleted", got)
	}
	if got := getRef(base, profileRefV2(name+"#drm", pass)); got != "" {
		t.Errorf("the #drm head still resolves after the profile was deleted: %q", got)
	}
}

func TestDRMScopeIndex(t *testing.T) {
	if !slices.Contains(scopeIndexSuffixes, "#drm") {
		t.Errorf("scopeIndexSuffixes %q lacks #drm: recovery and deletion cannot find its head", scopeIndexSuffixes)
	}
}

func TestDRMFootprint(t *testing.T) {
	base := newHTTPStore(t)
	name, pass := "drmfp-p", "drm footprint horse battery"
	createVault(base, name, pass)
	src := t.TempDir()
	if err := os.MkdirAll(filepath.Join(src, "L3"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(src, "L3", "ksidfp.lic"), []byte("drm footprint license"), 0o600); err != nil {
		t.Fatal(err)
	}
	pushProfile(base, name+"#drm", pass, src)
	head := headKey(base, name+"#drm", pass)
	if getRef(base, head) == "" {
		t.Fatal("control failed: the #drm push published no head")
	}
	refs, _ := profileFootprint(base, name, pass, nil)
	if _, ok := refs["ref/"+head]; !ok {
		t.Error("the profile footprint does not lease the #drm head: the gateway GC would reap it")
	}
}

func TestDRMDeferredPresence(t *testing.T) {
	if !slices.Contains(deferredPresenceScopes, "#drm") {
		t.Errorf("deferredPresenceScopes %q lacks #drm", deferredPresenceScopes)
	}
}

func TestDRMReleaseGeneration(t *testing.T) {
	if !relGenScope("drmrel-p#drm") {
		t.Error("relGenScope(<name>#drm) is false: a release generation would not distrust its cached chunks")
	}
}

func TestDRMScopeDropRecorded(t *testing.T) {
	if !scopeDropSuffix("drmsd-p#drm") {
		t.Error("scopeDropSuffix(<name>#drm) is false: its freed chunks are not recorded")
	}
}

func TestDRMScopeDropChecksBare(t *testing.T) {
	if !scopeDropChecksBare("drmsd-p#drm") {
		t.Error("scopeDropChecksBare(<name>#drm) is false: its push skips the bare release generation check")
	}
}

func TestDRMTie(t *testing.T) {
	if !slices.Contains(tieSmallScopes, "#drm") {
		t.Errorf("tieSmallScopes %q lacks #drm: a tie would leave the viewing traces open to the passphrase", tieSmallScopes)
	}
}

func TestDRMUntie(t *testing.T) {
	if !slices.Contains(untieScopes, "#drm") {
		t.Errorf("untieScopes %q lacks #drm: an untie would strand the head the tie re-keyed", untieScopes)
	}
}

func TestDRMPrefetch(t *testing.T) {
	if !slices.Contains(prefetchScopeSuffixes, "#drm") {
		t.Errorf("prefetchScopeSuffixes %q lacks #drm: the login does not warm its head", prefetchScopeSuffixes)
	}
}

// NWP-20261225-07: slice 3's record scope (docs/multi-device-convergence.md §1, the #rec row) joins the lists #drm is in:
// delete, the scope index, the tie and untie and the lease footprint. Each test plants a #rec head and also runs a
// profile with none, as every profile is today. test-kdf-goldens.sh runs these, plain and with --mutate.

// recPlant pushes one #rec head whose f.txt holds want, as roamd's `push` of the scope would.
func recPlant(t *testing.T, base, name, pass, want string) {
	t.Helper()
	d := t.TempDir()
	if err := os.WriteFile(filepath.Join(d, "f.txt"), []byte(want), 0o600); err != nil {
		t.Fatal(err)
	}
	pushProfile(base, name+"#rec", pass, d)
	pushFenceSeq, pushFenceSampled = 0, false // one test binary shares the fence sample (see newTiedFixture)
	if getRef(base, headKey(base, name+"#rec", pass)) == "" {
		t.Fatal("control failed: the #rec push published no head")
	}
}

func TestRecScopeDelete(t *testing.T) {
	for _, planted := range []bool{true, false} {
		base := newHTTPStore(t)
		name, pass := "recdel-none", "rec delete horse battery"
		if planted {
			name = "recdel-p"
		}
		createVault(base, name, pass)
		if planted {
			putRef(base, profileRefV2(name+"#rec", pass), "head-rec")
		}
		if got := deleteProfile(base, name, pass); got != "deleted" {
			t.Fatalf("planted=%v: delete got %q, want deleted", planted, got)
		}
		if got := getRef(base, profileRefV2(name+"#rec", pass)); got != "" {
			t.Errorf("planted=%v: the #rec head still resolves after the profile was deleted: %q", planted, got)
		}
		if planted && !refExists(base, profileRefV2(name+"#rec", pass)) {
			t.Error("the delete did not tombstone the #rec ref: a re-created name could find the old head's ref free")
		}
	}
}

func TestRecScopeScopeIndex(t *testing.T) {
	// A fresh profile's minted index names #rec before any #rec head exists (derived, never observed).
	_, dk, idx := func() (*vault, []byte, map[string]scopeRec) {
		base := newHTTPStore(t)
		createVault(base, "recidx-fresh", "rec index horse battery")
		return sessionKeys(t, base, "recidx-fresh", "rec index horse battery")
	}()
	rec, ok := idx["#rec"]
	if !ok {
		t.Fatalf("the minted scope index has no #rec entry: a recovery cannot find its head (keys %q)", scopeIndexSuffixesSorted(idx))
	}
	if want, _ := headWriteRef("recidx-fresh#rec", "rec index horse battery"); rec.Ref != want {
		t.Errorf("#rec index ref %q, want the write ref %q", rec.Ref, want)
	}
	// The sealed index reads back with #rec in it.
	back, ok := openScopeIndex(dk, sealScopeIndex(dk, idx))
	if _, has := back["#rec"]; !ok || !has {
		t.Error("the sealed scope index loses #rec on the read")
	}

	// A recovery repoints a planted #rec head to the new passphrase, and tolerates a profile with none.
	for _, planted := range []bool{true, false} {
		const pass, p3 = "rec recover horse battery", "the recovered rec passphrase"
		name := "recidx-none"
		if planted {
			name = "recidx-p"
		}
		base := newHTTPStore(t)
		mnemonic := sealScopeFixture(t, base, name, pass)
		if planted {
			recPlant(t, base, name, pass, "calls#rec")
		}
		if err := recoverVault(base, name, mnemonic, p3); err != nil {
			t.Fatalf("planted=%v: recovery: %v", planted, err)
		}
		got, ok := readScopeFile(t, base, name+"#rec", p3, nil)
		switch {
		case planted && (!ok || got != "calls#rec"):
			t.Errorf("after recovery #rec reads %q (%v) under the new passphrase: the recovery did not carry its head", got, ok)
		case !planted && ok:
			t.Errorf("a recovery of a profile with no #rec created one (reads %q)", got)
		}
	}
}

func TestRecScopeTie(t *testing.T) {
	for _, planted := range []bool{true, false} {
		const pass = "horse battery staple correct"
		name := "rectie-none"
		if planted {
			name = "rectie-p"
		}
		base, _ := newTiedFixture(t, name, pass)
		if planted {
			recPlant(t, base, name, pass, "calls#rec")
		}
		tieWithScopes(t, base, name, pass, tieSE1, true)
		if _, ok := readScopeFile(t, base, name+"#rec", pass, nil); ok {
			t.Errorf("planted=%v: after the tie the passphrase ALONE still opens #rec: the scope is not protected", planted)
		}
		got, ok := readScopeFile(t, base, name+"#rec", pass, tieSE1)
		switch {
		case !ok:
			t.Errorf("planted=%v: the tied phone does not open #rec", planted)
		case planted && got != "calls#rec":
			t.Errorf("the tied phone reads #rec as %q, want its content unchanged", got)
		case !planted && got != "":
			t.Errorf("the tie of a profile with no #rec fabricated record content %q", got)
		}
	}
}

func TestRecScopeUntie(t *testing.T) {
	for _, planted := range []bool{true, false} {
		const pass = "horse battery staple correct"
		name := "recuntie-none"
		if planted {
			name = "recuntie-p"
		}
		base, _ := newTiedFixture(t, name, pass)
		if planted {
			recPlant(t, base, name, pass, "calls#rec")
			tieWithScopes(t, base, name, pass, tieSE1, true)
		}
		_, dk, _ := sessionKeys(t, base, name, pass)
		var uerr error
		capWrite(name, pass, dk, func() { uerr = untieScopeHeads(base, name, pass, tieSE1, untieScopes) }) // as sessionUntie runs it
		if uerr != nil {
			t.Fatalf("planted=%v: untie: %v", planted, uerr)
		}
		got, ok := readScopeFile(t, base, name+"#rec", pass, nil)
		switch {
		case planted && (!ok || got != "calls#rec"):
			t.Errorf("after untie the passphrase reads #rec as %q (%v): the untie stranded the head the tie re-keyed", got, ok)
		case !planted && ok:
			t.Errorf("an untie of a profile with no #rec created one (reads %q)", got)
		}
	}
}

func TestRecScopeFootprint(t *testing.T) {
	for _, planted := range []bool{true, false} {
		base := newHTTPStore(t)
		name, pass := "recfp-none", "rec footprint horse battery"
		if planted {
			name = "recfp-p"
		}
		createVault(base, name, pass)
		refs, ok := profileFootprint(base, name, pass, nil)
		if !ok || len(refs) == 0 {
			t.Fatalf("planted=%v: control failed: the footprint of the bare profile is empty (%v)", planted, ok)
		}
		if !planted {
			continue
		}
		recPlant(t, base, name, pass, "calls#rec")
		head := headKey(base, name+"#rec", pass)
		refs, ok = profileFootprint(base, name, pass, nil)
		if !ok {
			t.Fatal("the footprint fails with a #rec head")
		}
		if _, has := refs["ref/"+head]; !has {
			t.Error("the profile footprint does not lease the #rec head: the gateway GC would reap it, and a deleted call could come back")
		}
		if hb := getRef(base, head); hb == "" {
			t.Fatal("control failed: the #rec head names no blob")
		} else if _, has := refs["blob/"+hb]; !has {
			t.Errorf("the profile footprint does not lease the #rec head blob %s", hb)
		}
	}
}
