package main

import (
	"archive/tar"
	"bytes"
	"crypto/rand"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// NWP-20270104-05: saves stop carrying an app's cache/ and code_cache/ (docs/product-decisions.md, 2026-12-20). Each
// seal walker keeps the two folders as empty directory entries and leaves their contents out; the deferred carry
// drops an old head's record there; convergence digests a unit by the same rule; the exception list ships empty.
// These tests change the process-global keep list, so none of them runs in parallel.

// keepAppCache puts pkgs in appCacheKeepPkgs for the test and restores each prior entry (value and presence).
func keepAppCache(t *testing.T, pkgs ...string) {
	t.Helper()
	for _, p := range pkgs {
		prev, had := appCacheKeepPkgs[p]
		appCacheKeepPkgs[p] = true
		t.Cleanup(func() {
			if had {
				appCacheKeepPkgs[p] = prev
			} else {
				delete(appCacheKeepPkgs, p)
			}
		})
	}
}

func TestAppCacheRel(t *testing.T) {
	keepAppCache(t, "com.example.keep")
	const hold = "com.nowhere.chooser/.nowhere-odhold/"
	const xhold = "Android/data/com.nowhere.chooser/.nowhere-odhold/"
	for _, c := range []struct {
		rel         string
		dir, inside bool
	}{
		{"com.example.app/cache", true, false},
		{"com.example.app/cache/a", false, true},
		{"com.example.app/cache/a/b", false, true},
		{"com.example.app/code_cache", true, false},
		{"com.example.app/code_cache/x.prof", false, true},
		{"android/cache/x", false, true},
		{"Android/data/com.example.app/cache", true, false},
		{"Android/data/com.example.app/cache/img", false, true},
		{"Android/obb/com.example.app/code_cache/x", false, true},
		{hold + "com.example.app/cache", true, false},
		{hold + "com.example.app/cache/a", false, true},
		{hold + "com.example.app/code_cache/a", false, true},
		{xhold + "com.example.app/cache", true, false},
		{xhold + "com.example.app/cache/a", false, true},
		{"com.example.app", false, false},
		{"com.example.app/files", false, false},
		{"com.example.app/files/cache", false, false},
		{"com.example.app/files/cache/a", false, false},
		{"com.example.app/cache2", false, false},
		{"com.example.app/cache2/a", false, false},
		{"com.example.app/databases/cache", false, false},
		{"Android/data/com.example.app/files/cache/a", false, false},
		{"Android/media/com.example.app/cache/a", false, false},
		{"DCIM/cache", false, false},
		{"DCIM/cache/a.jpg", false, false},
		{"cache/a", false, false},
		{"noapp/cache/a", false, false},
		{hold + "com.example.app/files/cache/a", false, false},
		{hold + "noapp/cache", false, false},
		{hold + "noapp/cache/keep", false, false},
		{hold + "DCIM/code_cache/keep", false, false},
		{xhold + "noapp/cache/keep", false, false},
		{xhold + "DCIM/code_cache", false, false},
		{xhold + "DCIM/code_cache/keep", false, false},
		{hold + "android/cache/x", false, true},
		{xhold + "com.example.app/code_cache/x", false, true},
		{"com.example.keep/cache", false, false},
		{"com.example.keep/cache/a", false, false},
		{"com.example.keep/code_cache/a", false, false},
		{hold + "com.example.keep/cache/a", false, false},
	} {
		dir, inside := isAppCacheRel(c.rel)
		if dir != c.dir || inside != c.inside {
			t.Errorf("isAppCacheRel(%q) = (%v, %v), want (%v, %v)", c.rel, dir, inside, c.dir, c.inside)
		}
	}
}

const acPkg = "com.example.cachy"

// acTree writes one app with non-empty cache/, code_cache/ and files/, and returns the cache bytes written.
func acTree(t *testing.T, src string) int64 {
	t.Helper()
	var n int64
	for rel, size := range map[string]int{
		acPkg + "/cache/img/a.bin":      7000,
		acPkg + "/cache/b.bin":          3000,
		acPkg + "/code_cache/x.prof":    2000,
		acPkg + "/files/keep.txt":       0,
		acPkg + "/files/cache/inner.db": 0,
	} {
		b := bytes.Repeat([]byte("C"), size)
		if size == 0 {
			b = []byte("the user's own data: " + rel)
		} else {
			n += int64(size)
		}
		iwrite(t, src, rel, b)
	}
	return n
}

// acWalk runs walkChunks over src with a fresh scan cache, everything essential, and returns the stream it emitted
// (the chunks concatenate to the seal's tar), what it priced as dropped, and the tar's entries by name.
func acWalk(t *testing.T, src string) ([]byte, int64, map[string]byte) {
	t.Helper()
	var stream []byte
	next := 0
	emit := func(c []byte) int { stream = append(stream, c...); i := next; next++; return i }
	cached := func(string) int { t.Fatal("walkChunks reused a chunk with a fresh scan cache"); return 0 }
	_, _, _, _, _, dropped, _, _ := walkChunks(src, newFileScanCache(make([]byte, 32)), 1<<30, true, false,
		nil, nil, nil, nil, 0, emit, cached, func(int64) {}, nil)
	return stream, dropped, acTarNames(t, stream)
}

func acTarNames(t *testing.T, stream []byte) map[string]byte {
	t.Helper()
	names := map[string]byte{}
	tr := tar.NewReader(bytes.NewReader(stream))
	for {
		h, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		names[strings.TrimSuffix(h.Name, "/")] = h.Typeflag
	}
	return names
}

// acCheckNames requires both cache folders as directory entries, nothing below them, and the files/ files present.
func acCheckNames(t *testing.T, who string, names map[string]byte) {
	t.Helper()
	for _, d := range []string{acPkg + "/cache", acPkg + "/code_cache"} {
		if names[d] != tar.TypeDir {
			t.Errorf("%s: no directory entry for %q", who, d)
		}
	}
	for name := range names {
		if _, in := isAppCacheRel(name); in {
			t.Errorf("%s: the seal holds %q, below an app cache folder", who, name)
		}
	}
	for _, f := range []string{acPkg + "/files/keep.txt", acPkg + "/files/cache/inner.db"} {
		if names[f] != tar.TypeReg {
			t.Errorf("%s: %q was not sealed", who, f)
		}
	}
}

func TestAppCacheWalk(t *testing.T) {
	src := t.TempDir()
	cacheBytes := acTree(t, src)
	stream, dropped, names := acWalk(t, src)
	acCheckNames(t, "walkChunks", names)
	if dropped < cacheBytes {
		t.Errorf("walkChunks dropped = %d, want >= %d: the shrink guard must price the cache files", dropped, cacheBytes)
	}

	var buf bytes.Buffer
	tdropped, err := tarDirTo(src, &buf)
	if err != nil {
		t.Fatal(err)
	}
	acCheckNames(t, "tarDirTo", acTarNames(t, buf.Bytes()))
	if tdropped < cacheBytes {
		t.Errorf("tarDirTo dropped = %d, want >= %d: the shrink guard must price the cache files", tdropped, cacheBytes)
	}
	if !bytes.Equal(stream, buf.Bytes()) {
		t.Error("walkChunks' chunks do not concatenate to tarDirTo's tar")
	}
}

// TestAppCacheHeldWalk seals both hold layouts: a held real package loses its cache contents and keeps the folder,
// a held name with no real package keeps every file.
func TestAppCacheHeldWalk(t *testing.T) {
	src := t.TempDir()
	const hold = "com.nowhere.chooser/.nowhere-odhold/"
	const xhold = "Android/data/com.nowhere.chooser/.nowhere-odhold/"
	kept := []string{
		hold + "noapp/cache/keep",
		hold + "DCIM/code_cache/keep",
		xhold + "noapp/cache/keep",
		xhold + "DCIM/code_cache/keep",
		hold + "com.example.held/files/keep",
		xhold + "com.example.held/files/keep",
	}
	gone := []string{
		hold + "com.example.held/cache/a",
		hold + "com.example.held/code_cache/b",
		xhold + "com.example.held/cache/a",
		xhold + "com.example.held/code_cache/b",
	}
	for _, rel := range append(append([]string{}, kept...), gone...) {
		iwrite(t, src, rel, []byte("held data: "+rel))
	}
	_, _, names := acWalk(t, src)
	var buf bytes.Buffer
	if _, err := tarDirTo(src, &buf); err != nil {
		t.Fatal(err)
	}
	for who, ns := range map[string]map[string]byte{"walkChunks": names, "tarDirTo": acTarNames(t, buf.Bytes())} {
		for _, f := range kept {
			if ns[f] != tar.TypeReg {
				t.Errorf("%s: %q was not sealed", who, f)
			}
		}
		for _, f := range gone {
			if _, ok := ns[f]; ok {
				t.Errorf("%s: the seal holds %q, below a held app cache folder", who, f)
			}
			if d := filepath.ToSlash(filepath.Dir(f)); ns[d] != tar.TypeDir {
				t.Errorf("%s: no directory entry for %q", who, d)
			}
		}
	}
}

// acCheckRestored requires cache/ and code_cache/ to be EMPTY directories and files/ to match src byte for byte.
func acCheckRestored(t *testing.T, src, dst string) {
	t.Helper()
	for _, d := range []string{"cache", "code_cache"} {
		p := filepath.Join(dst, acPkg, d)
		fi, err := os.Stat(p)
		if err != nil || !fi.IsDir() {
			t.Errorf("restore: %s is not a directory (%v)", d, err)
			continue
		}
		if ents, _ := os.ReadDir(p); len(ents) != 0 {
			t.Errorf("restore: %s holds %d entries, want none", d, len(ents))
		}
	}
	for _, f := range []string{"files/keep.txt", "files/cache/inner.db"} {
		want, _ := os.ReadFile(filepath.Join(src, acPkg, f))
		got, err := os.ReadFile(filepath.Join(dst, acPkg, f))
		if err != nil || !bytes.Equal(got, want) {
			t.Errorf("restore: %s = %q (%v), want %q", f, got, err, want)
		}
	}
}

func TestAppCacheRestore(t *testing.T) {
	base := newHTTPStore(t)
	name, pass := "accache-restore", "app cache restore horse battery staple"
	createVault(base, name, pass)
	src := t.TempDir()
	acTree(t, src)
	pushProfile(base, name, pass, src)
	if sealRefused {
		t.Fatalf("the seal was refused: %s", sealRefusedWhy)
	}
	_, dst := restoreManifest(t, base, name, pass)
	acCheckRestored(t, src, dst)
}

// An old head (sealed while the package's cache was still saved) restores its cache files; the next save under this
// build drops them without a shrink refusal, and its restore brings the folders back empty.
func TestAppCacheOldHead(t *testing.T) {
	base := newHTTPStore(t)
	name, pass := "accache-oldhead", "app cache old head horse battery staple"
	createVault(base, name, pass)
	src := t.TempDir()
	acTree(t, src)
	// The bulk of the old head is cache, so its drop is a collapse the shrink guard must find explained.
	big := make([]byte, 6<<20)
	if _, err := rand.Read(big); err != nil {
		t.Fatal(err)
	}
	iwrite(t, src, acPkg+"/cache/big.bin", big)

	sealOld := func() {
		keepAppCache(t, acPkg) // the old shape: this package's cache is saved
		pushProfile(base, name, pass, src)
		delete(appCacheKeepPkgs, acPkg) // this build from here on
	}
	sealOld()
	if sealRefused {
		t.Fatalf("the old-shape seal was refused: %s", sealRefusedWhy)
	}
	_, dst := restoreManifest(t, base, name, pass)
	if got, err := os.ReadFile(filepath.Join(dst, acPkg, "cache/big.bin")); err != nil || !bytes.Equal(got, big) {
		t.Fatalf("the old head did not restore its cache file (%v)", err)
	}
	if _, err := os.Stat(filepath.Join(dst, acPkg, "code_cache/x.prof")); err != nil {
		t.Fatalf("the old head did not restore its code_cache file (%v)", err)
	}

	time.Sleep(5 * time.Millisecond)
	pushProfile(base, name, pass, src)
	if sealRefused {
		t.Fatalf("the first save without the cache was refused: %s", sealRefusedWhy)
	}
	_, dst = restoreManifest(t, base, name, pass)
	acCheckRestored(t, src, dst)
}

// acOldHead seals two big files at neutral rels under a deferring build, then renames their deferred records to
// cacheRel and filesRel, as the head an older handset wrote. Neither file is on disk afterwards (pdlOldHead's shape).
func acOldHead(t *testing.T, base, name, pass string, dk []byte, src, cacheRel, filesRel string) {
	t.Helper()
	stages := map[string]string{acPkg + "/files/stage/a": cacheRel, acPkg + "/files/stage/b": filesRel}
	preGateSeal(t)
	for st := range stages {
		iwrite(t, src, st, bytes.Repeat([]byte("AC-DEF-"+st), 2000))
	}
	iwrite(t, src, "app.a/note.txt", []byte("v1"))
	pushProfile(base, name, pass, src)
	m := headManifest(t, base, dk, name, pass)
	for st, rel := range stages {
		rec, ok := m.Deferred[st]
		if !ok {
			t.Fatalf("fixture: %q not deferred (%d deferred)", st, len(m.Deferred))
		}
		delete(m.Deferred, st)
		m.Deferred[rel] = rec
		os.Remove(filepath.Join(src, st))
	}
	body, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	mh := postBlob(base, seal(dk, append(append([]byte{}, cdcMagic...), body...)))
	v, ok := openVaultHead(base, name, pass)
	if !ok {
		t.Fatal("fixture: no vault head")
	}
	v.Manifest = mh
	signVault(v, dk)
	putHead(base, name, pass, postBlob(base, serializeVault(v)))
	for _, rel := range stages {
		if _, ok := headManifest(t, base, dk, name, pass).Deferred[rel]; !ok {
			t.Fatalf("fixture: renamed record %q missing from the head", rel)
		}
	}
	sealScopeDefers = scopeDefersMedia // this build from here on
	t.Setenv("NOWHERE_ONDEMAND_MEDIA", "0")
}

func TestAppCacheCarry(t *testing.T) {
	state := healTestEnv(t)
	base := newHTTPStore(t)
	name, pass := "accache-carry", "app cache carry horse battery staple"
	createVault(base, name, pass)
	dk := resolveDK(base, name, pass, nil)
	src := t.TempDir()
	cacheRel, filesRel := acPkg+"/cache/old/a", acPkg+"/files/old/b"
	acOldHead(t, base, name, pass, dk, src, cacheRel, filesRel)

	clearHealList(state, name, pass) // the heal handled neither: only the deliberate exclusion may drop a record
	time.Sleep(5 * time.Millisecond)
	os.WriteFile(filepath.Join(src, "app.a/note.txt"), []byte("v2 -- a real second seal"), 0o644)
	pushProfile(base, name, pass, src)
	if sealRefused {
		t.Fatalf("the seal was refused: %s", sealRefusedWhy)
	}
	m := headManifest(t, base, dk, name, pass)
	if _, ok := m.Deferred[cacheRel]; ok {
		t.Errorf("an old head's deferred record inside an app cache folder (%q) was carried", cacheRel)
	}
	if _, ok := m.Deferred[filesRel]; !ok {
		t.Errorf("an unfetched deferred record under files/ (%q) was dropped", filesRel)
	}
}

func TestAppCacheConvergeDigest(t *testing.T) {
	dk := make([]byte, 32)
	mk := func(withCache bool, filesBody string) map[string]string {
		src := t.TempDir()
		for _, d := range []string{acPkg, acPkg + "/cache", acPkg + "/code_cache", acPkg + "/files"} {
			if err := os.MkdirAll(filepath.Join(src, d), 0o700); err != nil {
				t.Fatal(err)
			}
		}
		if withCache {
			iwrite(t, src, acPkg+"/cache/a/b.bin", bytes.Repeat([]byte("Z"), 5000))
			iwrite(t, src, acPkg+"/code_cache/x.prof", []byte("profile"))
		}
		iwrite(t, src, acPkg+"/files/keep.txt", []byte(filesBody))
		// Equal directory metadata on both sides: only the contents differ.
		fixed := time.Unix(1700000000, 0)
		for _, d := range []string{acPkg + "/files", acPkg + "/cache", acPkg + "/code_cache", acPkg} {
			os.Chtimes(filepath.Join(src, d), fixed, fixed)
		}
		return convergeUnitDigests("accache-converge", dk, src, map[string]bool{acPkg: true})
	}
	empty := mk(false, "user data v1")
	full := mk(true, "user data v1")
	if empty[acPkg] == "" {
		t.Fatal("fixture: no digest for the unit")
	}
	if full[acPkg] != empty[acPkg] {
		t.Errorf("a unit that differs only in cache contents digests differently: %q vs %q", full[acPkg], empty[acPkg])
	}
	if moved := mk(true, "user data v2"); moved[acPkg] == empty[acPkg] {
		t.Error("a change under files/ did not move the unit's digest")
	}
}

func TestAppCacheKeepListShipsEmpty(t *testing.T) {
	if len(appCacheKeepPkgs) != 0 {
		t.Fatalf("appCacheKeepPkgs ships %d package(s), want none: the decision's exception list ships empty", len(appCacheKeepPkgs))
	}
	keepAppCache(t, acPkg)
	src := t.TempDir()
	acTree(t, src)
	_, _, names := acWalk(t, src)
	for _, f := range []string{acPkg + "/cache/img/a.bin", acPkg + "/cache/b.bin", acPkg + "/code_cache/x.prof"} {
		if names[f] != tar.TypeReg {
			t.Errorf("a keep-listed package's cache file %q was not sealed", f)
		}
	}
}

// NWP-20270105-05: the save-change estimate (sealDeltaWalk, plain and change mode) and the legacy NOWHERE_SEAL_FULL=1
// progress pre-walk skip what the seal skips: the contents of an app's cache/ and code_cache/. Cache writes alone
// then count as no change, and the bar's total is the sealed bytes.

// acAge sets the mtime of each path below root (or root itself for "") to at.
func acAge(t *testing.T, root string, at time.Time, rels ...string) {
	t.Helper()
	for _, rel := range rels {
		if err := os.Chtimes(filepath.Join(root, filepath.FromSlash(rel)), at, at); err != nil {
			t.Fatal(err)
		}
	}
}

func TestAppCacheDeltaWalkPlain(t *testing.T) {
	const pkg = "com.example.dwa"
	root := t.TempDir()
	since := time.Now().Add(-10 * time.Minute)
	fresh := since.Add(time.Minute)
	writeAged(t, filepath.Join(root, pkg, "cache", "a"), 4000, fresh)
	writeAged(t, filepath.Join(root, pkg, "code_cache", "b"), 3000, fresh)
	writeAged(t, filepath.Join(root, pkg, "files", "c"), 10, fresh)
	roots := map[string]string{"vault": root}
	out := sealDeltaWalk(roots, nil, nil, nil, since.Unix())
	if out.ChangedFiles != 1 || out.ChangedBytes != 10 {
		t.Errorf("changed = %d files / %d bytes, want 1/10: the estimate counted an app's cache/ or code_cache/",
			out.ChangedFiles, out.ChangedBytes)
	}
	keepAppCache(t, pkg) // the control: a keep-listed package's caches are saved, so they count
	out = sealDeltaWalk(roots, nil, nil, nil, since.Unix())
	if out.ChangedFiles != 3 || out.ChangedBytes != 7010 {
		t.Errorf("keep-listed: changed = %d files / %d bytes, want 3/7010", out.ChangedFiles, out.ChangedBytes)
	}
}

func TestAppCacheDeltaWalkChangeMode(t *testing.T) {
	const pkg = "com.example.dwb"
	root := t.TempDir()
	since := time.Now().Add(-10 * time.Minute)
	old, fresh := since.Add(-time.Hour), since.Add(time.Minute)
	writeAged(t, filepath.Join(root, pkg, "cache", "a"), 4000, fresh)
	writeAged(t, filepath.Join(root, pkg, "files", "c"), 10, old)
	acAge(t, root, fresh, pkg+"/cache")
	acAge(t, root, old, pkg+"/files", pkg, "")
	roots := map[string]string{"vault": root}
	out, cc := sealDeltaWalkMode(roots, nil, nil, nil, since.Unix(), true)
	if cc.ChangedDirs != 0 {
		t.Errorf("ChangedDirs = %d, want 0: a write in an app's cache/ moved the change walk", cc.ChangedDirs)
	}
	if out.ChangedFiles != 0 {
		t.Errorf("ChangedFiles = %d, want 0: a cache file counted as a change", out.ChangedFiles)
	}
	acAge(t, root, fresh, pkg+"/files/c", pkg+"/files")
	out, cc = sealDeltaWalkMode(roots, nil, nil, nil, since.Unix(), true)
	if cc.ChangedDirs != 1 || out.ChangedFiles != 1 {
		t.Errorf("after a files/ change: ChangedDirs %d, ChangedFiles %d, want 1 and 1", cc.ChangedDirs, out.ChangedFiles)
	}
}

func TestAppCacheDeltaWalkDeleted(t *testing.T) {
	const pkg = "com.example.dwc"
	root := t.TempDir()
	old := time.Now().Add(-time.Hour)
	writeAged(t, filepath.Join(root, pkg, "cache", "rec"), 500, old)
	writeAged(t, filepath.Join(root, pkg, "files", "kept"), 10, old)
	listed := map[string]int64{
		sealDeltaIdxKey("vault", pkg+"/cache/x"): 4096, // absent: the seal never carries it, so it is not deleted
		sealDeltaIdxKey("vault", pkg+"/files/y"): 2048, // absent: a real deletion
	}
	// A deferred record inside cache/ that no longer matches the file: rule A must not read it.
	idx := map[string]sealDeltaIdxEnt{sealDeltaIdxKey("vault", pkg+"/cache/rec"): {size: 9999, mtime: old.UnixNano()}}
	out := sddWalk(map[string]string{"vault": root}, nil, idx, listed)
	if out.DeletedFiles != 1 || out.DeletedBytes != 2048 {
		t.Errorf("deleted = %d files / %d bytes, want 1/2048 (files/y only)", out.DeletedFiles, out.DeletedBytes)
	}
	if out.DeferredFiles != 0 {
		t.Errorf("DeferredFiles = %d, want 0: a deferred record in an app's cache/ counted", out.DeferredFiles)
	}
}

func TestAppCacheFullSealTotal(t *testing.T) {
	blobCache = nil
	contentCache = nil
	contentCacheLoadedTag = ""
	t.Setenv("NOWHERE_BLOBCACHE", t.TempDir())
	t.Setenv("NOWHERE_SEAL_FULL", "1")
	t.Setenv("NOWHERE_ONDEMAND_MEDIA", "0")
	base := newHTTPStore(t)
	name, pass := "accache-fulltotal", "app cache full seal total horse staple"
	createVault(base, name, pass)
	const pkg = "com.example.dwd"
	src := t.TempDir()
	iwrite(t, src, pkg+"/cache/a", bytes.Repeat([]byte("C"), 4000))
	iwrite(t, src, pkg+"/code_cache/b", bytes.Repeat([]byte("K"), 3000))
	iwrite(t, src, pkg+"/files/c", bytes.Repeat([]byte("F"), 10))
	var total *atomic.Int64
	prev := sealProgTotalHook
	sealProgTotalHook = func(tot *atomic.Int64) { total = tot }
	t.Cleanup(func() { sealProgTotalHook = prev })
	pushProfile(base, name, pass, src)
	if sealRefused {
		t.Fatalf("the full seal was refused: %s", sealRefusedWhy)
	}
	if total == nil {
		t.Fatal("the seal never handed its progress total")
	}
	if got := total.Load(); got != 10 {
		t.Errorf("the progress total is %d, want 10 (files/ only): the pre-walk priced an app's cache/ or code_cache/", got)
	}
}
