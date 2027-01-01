package main

import (
	"archive/tar"
	"bytes"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"slices"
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
		dir, inside := isAppCacheRel(c.rel, false)
		if dir != c.dir || inside != c.inside {
			t.Errorf("isAppCacheRel(%q, false) = (%v, %v), want (%v, %v)", c.rel, dir, inside, c.dir, c.inside)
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
		if _, in := isAppCacheRel(name, false); in {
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

// NWP-20270107-12: on shared storage (the #media scope) the top folders are the person's own, so a folder with a dot in
// its name (a website copy, example.com) is no app and its cache/ and code_cache/ are saved whole. Only Android/data,
// Android/obb and the hold under them hold app folders there. In app data every top folder is still a package's.

func TestAppCacheSharedRel(t *testing.T) {
	keepAppCache(t, "com.example.keep")
	const hold = "com.nowhere.chooser/.nowhere-odhold/"
	for _, c := range []struct {
		rel         string
		dir, inside bool
	}{
		{"example.com/cache", false, false},
		{"example.com/cache/a", false, false},
		{"example.com/code_cache/x", false, false},
		{"android/cache/x", false, false},
		{hold + "com.example.app/cache", false, false},
		{hold + "com.example.app/cache/a", false, false},
		{"Android.old/cache/a", false, false},
		{"Android", false, false},
		{"Android/media/com.example.app/cache/a", false, false},
		{"DCIM/cache/a.jpg", false, false},
		{"Android/data/com.example.app/cache", true, false},
		{"Android/data/com.example.app/cache/a", false, true},
		{"Android/data/com.example.app/files/cache/a", false, false},
		{"Android/obb/com.example.app/code_cache/x", false, true},
		{"Android/data/" + hold + "com.example.app/cache", true, false},
		{"Android/data/" + hold + "com.example.app/cache/a", false, true},
		{"Android/data/" + hold + "noapp/cache/a", false, false},
		{"Android/data/com.example.keep/cache/a", false, false},
	} {
		dir, inside := isAppCacheRel(c.rel, true)
		if dir != c.dir || inside != c.inside {
			t.Errorf("isAppCacheRel(%q, true) = (%v, %v), want (%v, %v)", c.rel, dir, inside, c.dir, c.inside)
		}
	}
}

// acSharedWalk is acWalk through walkChunksExcl and tarDirToExcl, told whether src is shared storage. It requires the
// same bytes and the same dropped price of both and returns that price and the tar's entries.
func acSharedWalk(t *testing.T, src string, shared bool) (int64, map[string]byte) {
	t.Helper()
	var stream, buf bytes.Buffer
	next := 0
	emit := func(c []byte) int { stream.Write(c); i := next; next++; return i }
	cached := func(string) int { t.Fatal("walkChunksExcl reused a chunk with a fresh scan cache"); return 0 }
	_, _, _, _, _, dropped, _, _ := walkChunksExcl(src, newFileScanCache(make([]byte, 32)), 1<<30, true, false,
		nil, nil, nil, nil, 0, emit, cached, func(int64) {}, nil, nil, shared)
	tdropped, err := tarDirToExcl(src, &buf, nil, shared)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(stream.Bytes(), buf.Bytes()) {
		t.Errorf("shared=%v: walkChunksExcl's chunks do not concatenate to tarDirToExcl's tar", shared)
	}
	if dropped != tdropped {
		t.Errorf("shared=%v: walkChunksExcl dropped %d, tarDirToExcl %d", shared, dropped, tdropped)
	}
	return dropped, acTarNames(t, stream.Bytes())
}

func TestAppCacheSharedWalk(t *testing.T) {
	src := t.TempDir()
	const own, app = "example.com/cache", "Android/data/com.example.app/cache"
	iwrite(t, src, own+"/a", bytes.Repeat([]byte("O"), 5000))
	iwrite(t, src, app+"/b", bytes.Repeat([]byte("A"), 3000))
	appPrice := subtreeBytes(filepath.Join(src, app))
	ownPrice := subtreeBytes(filepath.Join(src, own))

	dropped, names := acSharedWalk(t, src, true)
	if names[own+"/a"] != tar.TypeReg {
		t.Errorf("shared storage: %q was not sealed", own+"/a")
	}
	if dropped != appPrice {
		t.Errorf("shared storage: dropped = %d, want %d (the app's cache only)", dropped, appPrice)
	}
	dropped, names2 := acSharedWalk(t, src, false)
	if _, ok := names2[own+"/a"]; ok || names2[own] != tar.TypeDir {
		t.Errorf("app data: want %q as an empty folder; file sealed = %v, folder entry = %q", own, ok, names2[own])
	}
	if dropped != appPrice+ownPrice {
		t.Errorf("app data: dropped = %d, want %d", dropped, appPrice+ownPrice)
	}
	for who, ns := range map[string]map[string]byte{"shared storage": names, "app data": names2} {
		if _, ok := ns[app+"/b"]; ok || ns[app] != tar.TypeDir {
			t.Errorf("%s: want %q as an empty folder; file sealed = %v, folder entry = %q", who, app, ok, ns[app])
		}
	}
}

func TestAppCacheSharedPush(t *testing.T) {
	big := make([]byte, 3<<19) // 1.5 MiB: over the per-file threshold, so it takes the large-file path
	if _, err := rand.Read(big); err != nil {
		t.Fatal(err)
	}
	files := map[string][]byte{
		"example.com/cache/a":       []byte("a page of the person's own website copy"),
		"example.com/cache/big.bin": big,
	}
	for _, c := range []struct{ label, full string }{{"incremental", ""}, {"full", "1"}} {
		t.Run(c.label, func(t *testing.T) {
			t.Setenv("NOWHERE_SEAL_FULL", c.full)
			t.Setenv("NOWHERE_ONDEMAND_MEDIA", "0")
			base := newHTTPStore(t)
			name, pass := "accache-shpush-"+c.label, "app cache shared push horse staple"
			createVault(base, name, pass)
			src := t.TempDir()
			for rel, b := range files {
				iwrite(t, src, rel, b)
			}
			iwrite(t, src, "example.com/index.html", []byte("<html>"))
			for _, scope := range []string{"#media", ""} {
				sealRefused = false
				pushProfile(base, name+scope, pass, src)
				if sealRefused {
					t.Fatalf("scope %q: the seal was refused: %s", scope, sealRefusedWhy)
				}
				_, dst := restoreManifest(t, base, name+scope, pass)
				if _, err := os.Stat(filepath.Join(dst, "example.com/index.html")); err != nil {
					t.Errorf("scope %q: index.html did not come back: %v", scope, err)
				}
				for rel, want := range files {
					got, err := os.ReadFile(filepath.Join(dst, rel))
					if scope == "#media" {
						if err != nil || !bytes.Equal(got, want) {
							t.Errorf("shared storage: %s came back as %d bytes (%v), want its %d bytes", rel, len(got), err, len(want))
						}
					} else if !os.IsNotExist(err) {
						t.Errorf("app data: %s was sealed (%d bytes, %v), want it left out", rel, len(got), err)
					}
				}
			}
		})
	}
}

func TestAppCacheSharedFullSealTotal(t *testing.T) {
	t.Setenv("NOWHERE_SEAL_FULL", "1")
	t.Setenv("NOWHERE_ONDEMAND_MEDIA", "0")
	base := newHTTPStore(t)
	name, pass := "accache-shtotal", "app cache shared total horse staple"
	createVault(base, name, pass)
	src := t.TempDir()
	iwrite(t, src, "example.com/cache/a", bytes.Repeat([]byte("C"), 4000))
	iwrite(t, src, "example.com/code_cache/b", bytes.Repeat([]byte("K"), 3000))
	iwrite(t, src, "example.com/c", bytes.Repeat([]byte("F"), 10))
	iwrite(t, src, "Android/data/com.example.app/cache/d", bytes.Repeat([]byte("D"), 500))
	var total *atomic.Int64
	prev := sealProgTotalHook
	sealProgTotalHook = func(tot *atomic.Int64) { total = tot }
	t.Cleanup(func() { sealProgTotalHook = prev })
	sealRefused = false
	pushProfile(base, name+"#media", pass, src)
	if sealRefused {
		t.Fatalf("the full seal was refused: %s", sealRefusedWhy)
	}
	if total == nil {
		t.Fatal("the seal never handed its progress total")
	}
	if got := total.Load(); got != 7010 {
		t.Errorf("the progress total is %d, want 7010: the person's own folder whole, the app's cache/ not", got)
	}
}

// Two deferred records whose files left the phone: the one in the person's own folder is carried, the one in an app's
// cache/ (sealed while the exception list named the app) is dropped.
func TestAppCacheSharedCarry(t *testing.T) {
	mediaSealEnv(t)
	const app = "com.example.app"
	const own, cached = "example.com/cache/Pictures/p.jpg", "Android/data/" + app + "/cache/Pictures/q.jpg"
	a, _ := twoWriters(t, "accache-shcarry", "app cache shared carry horse staple")
	keepAppCache(t, app)
	a.put(own, bulk('p', 4096))
	a.put(cached, bulk('q', 4096))
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("the first #media seal: %s", msg)
	}
	m := headManifestOf(t, a.base, a.name+"#media", a.pass)
	for _, rel := range []string{own, cached} {
		if _, ok := m.Deferred[rel]; !ok {
			t.Fatalf("fixture: %q is not a deferred record: %v", rel, keysOf(m.Deferred))
		}
	}

	delete(appCacheKeepPkgs, app) // the entry goes: this build from here on
	a.rm(own)
	a.rm(cached)
	a.put("DCIM/next.jpg", bulk('n', 4096))
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("the second #media seal: %s", msg)
	}
	m = headManifestOf(t, a.base, a.name+"#media", a.pass)
	if _, ok := m.Deferred["DCIM/next.jpg"]; !ok {
		t.Fatalf("fixture: the second seal did not land: %v", keysOf(m.Deferred))
	}
	if _, ok := m.Deferred[own]; !ok {
		t.Errorf("the record of %q, in the person's own folder, was dropped", own)
	}
	if _, ok := m.Deferred[cached]; ok {
		t.Errorf("the record of %q, in an app's cache/, was carried", cached)
	}
}

func TestAppCacheSharedConvergeDigest(t *testing.T) {
	const unit = "example.com"
	digest := func(profile, body string) string {
		src := t.TempDir()
		iwrite(t, src, unit+"/cache/a", []byte(body))
		iwrite(t, src, unit+"/index.html", []byte("<html>"))
		fixed := time.Unix(1700000000, 0) // equal metadata on both sides: only the cache file's bytes differ
		acAge(t, src, fixed, unit+"/cache/a", unit+"/index.html", unit+"/cache", unit)
		d := convergeUnitDigests(profile, make([]byte, 32), src, map[string]bool{unit: true})[unit]
		if d == "" {
			t.Fatalf("fixture: no digest for the unit in %q", profile)
		}
		return d
	}
	const name = "accache-shdigest"
	if digest(name+"#media", "v1") == digest(name+"#media", "v2") {
		t.Error("shared storage: a change under the person's own cache/ did not move the unit's digest")
	}
	if digest(name, "v1") != digest(name, "v2") {
		t.Error("app data: a change under an app's cache/ moved the unit's digest")
	}
}

func TestAppCacheSharedDeltaWalk(t *testing.T) {
	root := t.TempDir()
	since := time.Now().Add(-10 * time.Minute)
	fresh := since.Add(time.Minute)
	writeAged(t, filepath.Join(root, "example.com", "cache", "a"), 4000, fresh)
	writeAged(t, filepath.Join(root, "Android", "data", "com.example.app", "cache", "b"), 3000, fresh)
	for scope, want := range map[string]int64{"media": 1, "vault": 0} {
		out := sealDeltaWalk(map[string]string{scope: root}, nil, nil, nil, since.Unix())
		if out.ChangedFiles != want || out.ChangedBytes != want*4000 {
			t.Errorf("%s: changed = %d files / %d bytes, want %d/%d", scope, out.ChangedFiles, out.ChangedBytes, want, want*4000)
		}
	}
}

// NWP-20270108-05: the #media essential carry leaves out a file below an app's cache/ or code_cache/, whatever this phone
// knows of it, and counts it as excluded: never as unread, never as a deletion.
func TestAppCacheEssentialCarryArm(t *testing.T) {
	const dataCache, obbCache = "Android/data/com.example.app/cache/a", "Android/obb/com.example.app/code_cache/b"
	const keptCache = "Android/data/com.example.keep/cache/k"
	keepAppCache(t, "com.example.keep")
	carried := []string{
		"Android/data/com.example.app/cache", // the folder's own entry
		"Android/data/com.example.app/files/a",
		keptCache,             // a package on the exception list
		"example.com/cache/c", // a person's own top folder
	}
	stored := essOf(append([]string{dataCache, obbCache}, carried...)...)
	for _, c := range []struct {
		label    string
		restored map[string]essRegion
		seen     map[string]bool
		walked   func(string) bool
	}{
		{"in no roster", nil, nil, nil},
		{"restored at sign-in", essOf(dataCache, obbCache), nil, nil},
		{"walked by an earlier save", nil, nil, func(rel string) bool { return rel == dataCache || rel == obbCache }},
		{"visited and unread", nil, map[string]bool{dataCache: false, obbCache: false}, nil},
		{"restored, visited and unread", essOf(dataCache, obbCache), map[string]bool{dataCache: false, obbCache: false}, nil},
	} {
		t.Run(c.label, func(t *testing.T) {
			got, st := carryMediaEssentialRels(stored, c.restored, c.seen, nil, nil, nil, len(stored), c.walked)
			if !slices.Equal(got, carried) {
				t.Errorf("carried %v, want %v", got, carried)
			}
			if want := []string{dataCache, obbCache}; !slices.Equal(st.AppCache, want) {
				t.Errorf("AppCache = %v, want %v", st.AppCache, want)
			}
			if st.Excluded != 2 || st.Deleted != 0 || st.Unread != 0 || st.Carried != len(carried) {
				t.Errorf("stats %+v, want Excluded=2 Deleted=0 Unread=0 Carried=%d", st, len(carried))
			}
		})
	}
}

// acParkedApp is the package whose shared-storage files the phone under test never landed.
const acParkedApp = "com.example.parked"

// acRandom writes n files of 32 KiB of random bytes under dir on h and returns their rels. Random, as an image cache is:
// sealed, each file is a little LARGER than its raw size, so no credit of raw sizes would cover the loss.
func acRandom(t *testing.T, h *handset, dir string, n int) []string {
	t.Helper()
	var rels []string
	for i := 0; i < n; i++ {
		b := make([]byte, 32<<10)
		if _, err := rand.Read(b); err != nil {
			t.Fatal(err)
		}
		rel := fmt.Sprintf("%s/f%02d.bin", dir, i)
		h.put(rel, string(b))
		rels = append(rels, rel)
	}
	return rels
}

// acParkedHead leaves a #media head in the old shape: a wrote it while the parked app was on the exception list, so it
// names the app's cache files and its other files. b signed in to the head before it, which held own files of the
// person's, and never landed the app. b's tree holds only a changed note, so its next save is a real one and every own
// file is one b restored and lost. present puts the cache files at their own path on b too.
func acParkedHead(t *testing.T, name string, own, cache int, present bool) (b *handset, old chunkManifest, cacheRels, appRels []string) {
	t.Helper()
	essentialMediaEnv(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	pass := "app cache essential carry horse staple"
	a, b := twoWriters(t, name, pass)
	a.put("Documents/note.txt", "v1")
	acRandom(t, a, "DCIM/own", own)
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("fixture: the first seal: %s", msg)
	}
	atLogin := a.head("#media")
	b.as(func() { loginArrived(profileRefV2(name+"#media", pass), atLogin) })
	b.put("Documents/note.txt", "v2 -- changed on this phone")

	keepAppCache(t, acParkedApp)
	root := "Android/data/" + acParkedApp
	cacheRels = append(acRandom(t, a, root+"/cache/img", cache), root+"/code_cache/x.prof")
	appRels = []string{root + "/files/keep.txt", root + "/files/cache/inner.db"}
	for _, rel := range append([]string{root + "/code_cache/x.prof"}, appRels...) {
		a.put(rel, "stored for "+rel)
	}
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("fixture: the old-shape seal: %s", msg)
	}
	delete(appCacheKeepPkgs, acParkedApp) // this build from here on

	old = headManifestOf(t, a.base, name+"#media", pass)
	requireSmall(t, "fixture: the old head", old, append(append([]string{}, cacheRels...), appRels...)...)
	if len(old.Deferred) != 0 {
		t.Fatalf("fixture: %d deferred record(s), want every file essential", len(old.Deferred))
	}
	if present {
		for _, rel := range cacheRels {
			acCopy(t, a, b, rel)
		}
	}
	return b, old, cacheRels, appRels
}

// acCopy puts from's file rel on to, with the same bytes.
func acCopy(t *testing.T, from, to *handset, rel string) {
	t.Helper()
	body, err := os.ReadFile(filepath.Join(from.work, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	to.put(rel, string(body))
}

// acHere runs fn for a phone without the cache files and for one that has them.
func acHere(t *testing.T, fn func(t *testing.T, label string, present bool)) {
	t.Helper()
	for _, c := range []struct {
		label   string
		present bool
	}{{"absent", false}, {"present", true}} {
		t.Run(c.label, func(t *testing.T) { fn(t, c.label, c.present) })
	}
}

// acCheckCarried requires m to name every one of appRels and none of cacheRels.
func acCheckCarried(t *testing.T, m chunkManifest, cacheRels, appRels []string) {
	t.Helper()
	requireSmall(t, "the next head", m, append([]string{"Documents/note.txt"}, appRels...)...)
	for _, rel := range cacheRels {
		if _, ok := m.Ess[rel]; ok {
			t.Errorf("the next head still names %q, inside a parked app's cache folder", rel)
		}
	}
}

// One changed save takes a parked app's old cache files out of the head and keeps its other files.
func TestAppCacheEssentialCarryHead(t *testing.T) {
	b, _, cacheRels, appRels := acParkedHead(t, "accache-esshead", 0, 2, false)
	m, _ := mustLand(t, b, "the changed save")
	acCheckCarried(t, m, cacheRels, appRels)
}

// A head that is mostly such files collapses at that save, and the save is not refused, whether the files are on this
// phone or not: the shrink guard judges the stored head without them.
func TestAppCacheEssentialCarryShrink(t *testing.T) {
	acHere(t, func(t *testing.T, label string, present bool) {
		b, old, cacheRels, appRels := acParkedHead(t, "accache-essshrink-"+label, 0, 40, present)
		m, out := mustLand(t, b, "the save that drops the cache files")
		acCheckCarried(t, m, cacheRels, appRels)
		if len(old.Chunks) < 4 || len(m.Chunks)*5 >= len(old.Chunks) {
			t.Fatalf("fixture: %d -> %d chunks is no collapse, so the guard was never asked", len(old.Chunks), len(m.Chunks))
		}
		want := fmt.Sprintf("shrink check: %d app cache file(s) of the stored head left out of the comparison (%d of %d chunks count)",
			len(cacheRels), headWithoutAppCache(old).chunks, len(old.Chunks))
		if !strings.Contains(out, want) {
			t.Errorf("the save does not print %q:\n%s", want, out)
		}
		if strings.Contains(out, acParkedApp) {
			t.Errorf("the save prints the app's name:\n%s", out)
		}
	})
}

// The same head with a loss of similar size beside it, which nothing explains: still refused, and the head stands. The
// cache files are more than the loss, so a credit for the ones on this phone would excuse it.
func TestAppCacheEssentialCarryUnexplainedLoss(t *testing.T) {
	acHere(t, func(t *testing.T, label string, present bool) {
		b, _, _, _ := acParkedHead(t, "accache-essloss-"+label, 40, 45, present)
		before := b.head("#media")
		sealRefusedWhy = ""
		var msg string
		out := captureStdout(t, func() { msg = b.seal("#media") })
		if msg == "" || sealRefusedWhy != "shrink" {
			t.Fatalf("the save lost 40 files nothing explains: %s (why=%q), want the shrink refusal\n%s", outcome(msg), sealRefusedWhy, out)
		}
		if b.head("#media") != before {
			t.Error("the refused save moved the head")
		}
	})
}

// headWithoutAppCache on a hand-made head: which chunks, bytes, package bytes and deferred records leave with the cache
// files, and that the stored head itself is not changed.
func TestAppCacheHeadTable(t *testing.T) {
	const app, held = "com.example.app", "com.example.held"
	const root = "Android/data/" + app
	const hold = "Android/data/" + chooserPkg + "/" + odHoldDirName + "/" + held
	head := func() chunkManifest {
		m := chunkManifest{
			Ess: map[string]essRegion{
				root + "/a.txt":     {S: 1, E: 2},
				root + "/cache/x":   {S: 3, E: 5},
				root + "/cache/d/y": {S: 6, E: 7},
				root + "/files/b":   {S: 8, E: 9},
				hold + "/cache/h":   {S: 10, E: 11},
				"DCIM/1.jpg":        {S: 12, E: 13},
				root + "/cache/bad": {S: 20, E: 25}, // outside Chunks: it backs nothing
			},
			Deferred: map[string]deferredFile{root + "/cache/big": {Size: 9000}, "DCIM/film.mp4": {Size: 7000}},
			Pkg:      map[string]int64{app: 2 + 8 + 16 + 64 + 256, held: 1024, "example.com": 5},
		}
		for i := 0; i < 14; i++ { // chunk i seals to 1<<i bytes; 0, 2, 5, 7, 9 and 11 are folder entries, 13 the footer
			m.Chunks = append(m.Chunks, fmt.Sprintf("c%d", i))
			m.Sizes = append(m.Sizes, 1<<i)
		}
		return m
	}
	kept := map[string]deferredFile{"DCIM/film.mp4": {Size: 7000}}

	// 3, 4, 6 and 10 are the cache files' own chunks and 5 is the folder entry between two of them. 7 is one group with
	// 2 without the cache files: a chunk less, its bytes stay. 11 stands before another top folder, so it counts.
	old := head()
	g := headWithoutAppCache(old)
	if g.cacheFiles != 3 || g.chunks != 14-5-1 {
		t.Errorf("%d cache file(s) and %d chunks, want 3 and %d", g.cacheFiles, g.chunks, 14-5-1)
	}
	if want := int64(1<<14 - 1 - (8 + 16 + 32 + 64 + 1024)); g.bytes != want {
		t.Errorf("%d bytes, want %d", g.bytes, want)
	}
	if want := map[string]int64{app: 2 + 256, "example.com": 5}; !reflect.DeepEqual(g.pkg, want) {
		t.Errorf("pkg = %v, want %v", g.pkg, want)
	}
	if !reflect.DeepEqual(g.deferred, kept) {
		t.Errorf("deferred = %v, want %v", g.deferred, kept)
	}
	if !reflect.DeepEqual(old, head()) {
		t.Errorf("the stored head was changed: %+v", old)
	}

	// Android cleared that app, and this save lost 88 bytes of something else. The app's own files are all here, so its
	// marker explains nothing. With the stored index the cache files would read as the app's shortfall (the control).
	now := map[string]int64{app: 2 + 256, "example.com": 5}
	if ok, short := shrinkAndroidExplains([]string{app}, g.pkg, now, true, nil, 0, 0, 88); ok || short != 0 {
		t.Errorf("the app's marker explains an unrelated loss (shortfall %d)", short)
	}
	if ok, short := shrinkAndroidExplains([]string{app}, old.Pkg, now, true, nil, 0, 0, 88); !ok || short != 88 {
		t.Errorf("control: with the stored index explained=%v shortfall=%d, want true and 88", ok, short)
	}

	// A head that never measured its chunks: only the chunk count changes, and the deferred records as before.
	bare := head()
	bare.Sizes = nil
	if g := headWithoutAppCache(bare); g.chunks != 14-5-1 || g.bytes != 0 || !reflect.DeepEqual(g.pkg, bare.Pkg) || !reflect.DeepEqual(g.deferred, kept) {
		t.Errorf("without Sizes: %+v", g)
	}

	// A head that names no cache file is judged as it stands.
	plain := chunkManifest{Chunks: []string{"0", "1", "2"}, Sizes: []int64{1, 2, 4}, Ess: map[string]essRegion{"DCIM/1.jpg": {S: 1, E: 2}},
		Pkg: map[string]int64{app: 3}, Deferred: kept}
	if g, want := headWithoutAppCache(plain), (guardHead{chunks: 3, bytes: 7, pkg: plain.Pkg, deferred: kept}); !reflect.DeepEqual(g, want) {
		t.Errorf("no cache file: %+v, want %+v", g, want)
	}
}

// acFiles names n files, all in dir, or each in a folder of its own below dir.
func acFiles(dir string, n int, own bool) []string {
	var rels []string
	for i := 0; i < n; i++ {
		if own {
			rels = append(rels, fmt.Sprintf("%s/d%03d/f.txt", dir, i))
		} else {
			rels = append(rels, fmt.Sprintf("%s/f%03d.txt", dir, i))
		}
	}
	return rels
}

// acGuardAnswer stores a head of the stored files and cache files of a parked app, each in its own folder, and saves
// from a phone that restored the stored files and has only kept left, one of them changed. It returns the stored head
// and whether the shrink guard refused the save. size 0 writes small text files, another size random ones.
func acGuardAnswer(t *testing.T, name string, stored, kept []string, size, cache int, present bool) (old chunkManifest, refused bool) {
	t.Helper()
	essentialMediaEnv(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	pass := "app cache same answer horse staple"
	a, b := twoWriters(t, name, pass)
	body := func(rel string) string {
		if size == 0 {
			return "text of " + rel
		}
		p := make([]byte, size)
		if _, err := rand.Read(p); err != nil {
			t.Fatal(err)
		}
		return string(p)
	}
	root := "Android/data/" + acParkedApp
	if err := os.MkdirAll(filepath.Join(a.work, root, "cache"), 0o700); err != nil { // the app's folders, with and without files
		t.Fatal(err)
	}
	for _, rel := range stored {
		a.put(rel, body(rel))
	}
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("fixture: the first seal: %s", msg)
	}
	atLogin := a.head("#media")
	b.as(func() { loginArrived(profileRefV2(name+"#media", pass), atLogin) })
	for _, rel := range kept {
		acCopy(t, a, b, rel)
	}
	b.put(kept[0], "changed on this phone")
	if cache > 0 {
		had := appCacheKeepPkgs[acParkedApp]
		appCacheKeepPkgs[acParkedApp] = true
		rels := acFiles(root+"/cache", cache, true)
		for _, rel := range rels {
			a.put(rel, body(rel))
		}
		msg := a.seal("#media")
		if !had {
			delete(appCacheKeepPkgs, acParkedApp)
		}
		if msg != "" {
			t.Fatalf("fixture: the old-shape seal: %s", msg)
		}
		if present {
			for _, rel := range rels {
				acCopy(t, a, b, rel)
			}
		}
	}
	old = headManifestOf(t, a.base, name+"#media", pass)
	if len(old.Ess) != len(stored)+cache {
		t.Fatalf("fixture: the stored head names %d files, want %d", len(old.Ess), len(stored)+cache)
	}
	sealRefusedWhy = ""
	var msg string
	out := captureStdout(t, func() { msg = b.seal("#media") })
	if msg != "" && sealRefusedWhy != "shrink" {
		t.Fatalf("%s (why=%q), want a save or the shrink refusal\n%s", outcome(msg), sealRefusedWhy, out)
	}
	return old, msg != ""
}

// The guard gives one answer for a tree, however many cache files of a parked app the stored head also names and whether
// they are on this phone. The guard refuses a collapse of more than five times, not the loss of one file.
func TestAppCacheSameAnswer(t *testing.T) {
	const kb32 = 32 << 10
	note := []string{"Documents/note.txt"}
	own90, one30 := acFiles("Documents/a", 90, true), acFiles("Documents/b", 30, false)
	five5 := append(acFiles("Documents/a", 5, false), acFiles("Documents/b", 5, false)...)
	one6, one40 := acFiles("Documents/a", 6, false), acFiles("Documents/a", 40, false)
	few, many := acFiles("DCIM/own", 4, false), acFiles("DCIM/own", 20, false)
	for i, c := range []struct {
		label        string
		stored, kept []string
		size         int
		caches       []int
		refused      bool
	}{
		{"90 in own folders and 30 in one, the 30 left", append(append([]string{}, own90...), one30...), one30, 0, []int{1, 60}, true},
		{"6 in one folder, 1 left", one6, one6[:1], 0, []int{1, 60}, false},
		{"5 and 5, all left", five5, five5, 0, []int{1, 60}, false},
		{"40 in one folder, 2 left", one40, one40[:2], 0, []int{1, 60}, true},
		{"one 32 KiB file of a few lost", append(note, few...), append(note, few[1:]...), kb32, []int{120}, false},
		{"20 such files lost", append(note, many...), note, kb32, []int{120}, true},
	} {
		t.Run(c.label, func(t *testing.T) {
			plain, refused := acGuardAnswer(t, fmt.Sprintf("accache-same-%d", i), c.stored, c.kept, c.size, 0, false)
			if refused != c.refused {
				t.Fatalf("no cache file: refused=%v, want %v", refused, c.refused)
			}
			for _, n := range c.caches {
				acHere(t, func(t *testing.T, label string, present bool) {
					old, refused := acGuardAnswer(t, fmt.Sprintf("accache-same-%d-%d-%s", i, n, label), c.stored, c.kept, c.size, n, present)
					if refused != c.refused {
						t.Errorf("%d cache file(s): refused=%v, want %v as with none", n, refused, c.refused)
					}
					if g := headWithoutAppCache(old); g.cacheFiles != n || g.chunks != len(plain.Chunks) {
						t.Errorf("%d cache file(s): %d left out and %d chunks count, want %d and the %d of the head with none",
							n, g.cacheFiles, g.chunks, n, len(plain.Chunks))
					}
				})
			}
		})
	}
}
