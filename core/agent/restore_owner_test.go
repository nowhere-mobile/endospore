package main

// NWP-20261122-21: OWNED AT RESTORE (restore_owner.go). The tests run unprivileged, so the dirs a test makes are owned
// by the test's own uid; appUIDMin is lowered to 0 so that uid counts as an app's, and the rules are checked through
// want(), the one function both apply paths ask.

import (
	"archive/tar"
	"bytes"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func roTree(t *testing.T) (root string, me ownerPair) {
	t.Helper()
	old := appUIDMin
	appUIDMin = 0
	t.Cleanup(func() { appUIDMin = old })
	t.Setenv("NOWHERE_RESTORE_OWNER", "pkgdirs")
	root = t.TempDir()
	for _, d := range []string{"com.a/cache", "com.a/databases"} {
		if err := os.MkdirAll(filepath.Join(root, d), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	return root, statOwner(filepath.Join(root, "com.a"))
}

// The rules, entry by entry: what remap_per_pkg would give each of them.
func TestRestoreOwner_TheRemapRules(t *testing.T) {
	root, me := roTree(t)
	o := newRestoreOwner(root)
	cache := statOwner(filepath.Join(root, "com.a", "cache"))
	cases := []struct {
		name string
		want ownerPair
		ok   bool
	}{
		{"com.a", ownerPair{}, false},                                // the package dir itself: Android's
		{"com.a/", ownerPair{}, false},                               // the same, as a dir entry
		{"com.a/databases", ownerPair{me.uid, me.uid}, true},         // `$own:$own`, not the dir's gid
		{"com.a/databases/x.db", ownerPair{me.uid, me.uid}, true},    // deep entries too
		{"com.a/.hidden/y", ownerPair{me.uid, me.uid}, true},         // dot-named children too
		{"com.a/cache", ownerPair{}, false},                          // installd's cache dir: never
		{"com.a/cache/img/z", ownerPair{cache.uid, cache.gid}, true}, // its contents: the cache dir's own pair
		{"com.a/code_cache/c", ownerPair{}, false},                   // a cache dir that did not exist before
		{"com.a/sub/cache/q", ownerPair{me.uid, me.uid}, true},       // a nested "cache" is an ordinary dir
		{"com.new/shared_prefs/p.xml", ownerPair{}, false},           // a package dir the restore creates
		{"top.txt", ownerPair{}, false},                              // not below a package dir
		{"./com.a/files/f", ownerPair{me.uid, me.uid}, true},         // a ./ prefix names the same entry
	}
	for _, c := range cases {
		o.prime(c.name)
	}
	for _, c := range cases {
		got, ok := o.want(c.name)
		if ok != c.ok || (ok && got != c.want) {
			t.Errorf("%-28s -> %v %v, want %v %v", c.name, got, ok, c.want, c.ok)
		}
	}
}

// A package dir is judged by its owner BEFORE the restore touched it: one the restore creates (as root on a device) is
// never treated as Android's, even after it exists.
func TestRestoreOwner_ADirTheRestoreMakesIsNotAndroids(t *testing.T) {
	root, _ := roTree(t)
	o := newRestoreOwner(root)
	o.prime("com.late/files/f") // seen before it exists
	if err := os.MkdirAll(filepath.Join(root, "com.late", "files"), 0o700); err != nil {
		t.Fatal(err)
	}
	o.prime("com.late/files/g") // seen again after the restore made it
	if _, ok := o.want("com.late/files/g"); ok {
		t.Errorf("a package dir the restore created was treated as an app's")
	}
}

// A root-owned package dir (below appUIDMin) is reown_restored's, never this code's.
func TestRestoreOwner_ARootPackageDirIsLeftToRoamd(t *testing.T) {
	root, me := roTree(t)
	appUIDMin = me.uid + 1 // the test uid now reads as below the app range, as root does on a device
	o := newRestoreOwner(root)
	o.prime("com.a/databases/x.db")
	if _, ok := o.want("com.a/databases/x.db"); ok {
		t.Errorf("a package dir below the app uid range was re-owned")
	}
}

// Unset, nothing is ever re-owned: the untar behaves exactly as before.
func TestRestoreOwner_OffUnlessAsked(t *testing.T) {
	root, _ := roTree(t)
	for _, v := range []string{"", "1", "PKGDIRS"} {
		t.Setenv("NOWHERE_RESTORE_OWNER", v)
		o := newRestoreOwner(root)
		o.prime("com.a/databases/x.db")
		if _, ok := o.want("com.a/databases/x.db"); ok {
			t.Errorf("NOWHERE_RESTORE_OWNER=%q re-owned an entry", v)
		}
	}
}

// The untar asks before it creates anything: through a real untarTo, an entry in an app's existing package dir is
// owned as it is made (its file by descriptor), and nothing in a package dir the restore creates is touched.
func TestRestoreOwner_UntarOwnsAsItCreates(t *testing.T) {
	root, me := roTree(t)
	// NWP-20270104-05: the seal leaves cache files out; keep-list com.a so the tar still holds one, as an old head does.
	keepAppCache(t, "com.a")
	src := t.TempDir()
	for rel, body := range map[string]string{
		"com.a/databases/x.db": "x", "com.a/cache/img/z": "z", "com.made/files/f": "f", "top.txt": "t",
	} {
		p := filepath.Join(src, rel)
		if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	cache := statOwner(filepath.Join(root, "com.a", "cache"))
	got := map[string]ownerPair{}
	oldL, oldF := restoreLchown, restoreFchown
	t.Cleanup(func() { restoreLchown, restoreFchown = oldL, oldF })
	restoreLchown = func(p string, u, g int) error {
		r, _ := filepath.Rel(root, p)
		got[filepath.ToSlash(r)] = ownerPair{u, g}
		return nil
	}
	restoreFchown = func(f *os.File, u, g int) error {
		r, _ := filepath.Rel(root, f.Name())
		got[filepath.ToSlash(r)] = ownerPair{u, g}
		return nil
	}
	untarTo(root, tarDir(src))
	want := map[string]ownerPair{
		"com.a/databases/x.db": {me.uid, me.uid},
		"com.a/cache/img":      {cache.uid, cache.gid},
		"com.a/cache/img/z":    {cache.uid, cache.gid},
	}
	for rel, w := range want {
		if g, ok := got[rel]; !ok || g != w {
			t.Errorf("%s owned %v (seen %v), want %v", rel, g, ok, w)
		}
	}
	for rel := range got {
		switch rel {
		case "com.a", "com.a/cache", "top.txt":
			t.Errorf("%s was re-owned; it never is", rel)
		}
		if len(rel) >= len("com.made") && rel[:len("com.made")] == "com.made" {
			t.Errorf("%s, in a package dir the restore made, was re-owned", rel)
		}
	}
}

// roRecord swaps both chown calls for recorders; fail names entries whose chown fails.
func roRecord(t *testing.T, root string, fail map[string]bool) map[string]ownerPair {
	t.Helper()
	got := map[string]ownerPair{}
	oldL, oldF := restoreLchown, restoreFchown
	t.Cleanup(func() { restoreLchown, restoreFchown = oldL, oldF })
	rec := func(p string, u, g int) error {
		r, _ := filepath.Rel(root, p)
		r = filepath.ToSlash(r)
		if fail[r] {
			return os.ErrPermission
		}
		got[r] = ownerPair{u, g}
		return nil
	}
	restoreLchown = rec
	restoreFchown = func(f *os.File, u, g int) error { return rec(f.Name(), u, g) }
	return got
}

// roTar is a tar stream of regular files only: no directory entries, as a parked package's later span can be.
func roTar(t *testing.T, files map[string]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	for name, body := range files {
		if err := tw.WriteHeader(&tar.Header{Name: name, Mode: 0o600, Size: int64(len(body)), Typeflag: tar.TypeReg}); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write([]byte(body)); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// A parent dir the untar has to make for a file (no entry of its own) is owned too, every level of it.
func TestRestoreOwner_ParentsWithoutAnEntryAreOwned(t *testing.T) {
	root, me := roTree(t)
	got := roRecord(t, root, nil)
	untarTo(root, roTar(t, map[string]string{"com.a/no_entry/deeper/f": "f"}))
	for _, rel := range []string{"com.a/no_entry", "com.a/no_entry/deeper", "com.a/no_entry/deeper/f"} {
		if g, ok := got[rel]; !ok || g != (ownerPair{me.uid, me.uid}) {
			t.Errorf("%s owned %v (seen %v), want %v", rel, g, ok, ownerPair{me.uid, me.uid})
		}
	}
}

// The owned marker exists only while every pass owned everything: a clean pass makes it, a pass with a failed chown
// removes it for the rest of the process, and a later clean pass does not bring it back.
func TestRestoreOwner_TheOwnedMarkerIsHonest(t *testing.T) {
	root, _ := roTree(t)
	old := restoreOwnFailed
	restoreOwnFailed = false
	t.Cleanup(func() { restoreOwnFailed = old })
	marker := filepath.Join(t.TempDir(), "owned")
	t.Setenv("NOWHERE_RESTORE_OWNED", marker)
	fail := map[string]bool{}
	roRecord(t, root, fail)
	untarTo(root, roTar(t, map[string]string{"com.a/files/one": "1"}))
	if _, err := os.Stat(marker); err != nil {
		t.Fatalf("a clean pass left no owned marker: %v", err)
	}
	fail["com.a/files/two"] = true
	untarTo(root, roTar(t, map[string]string{"com.a/files/two": "2"}))
	if _, err := os.Stat(marker); err == nil {
		t.Fatalf("a pass with a failed chown left the owned marker")
	}
	untarTo(root, roTar(t, map[string]string{"com.a/files/three": "3"}))
	if _, err := os.Stat(marker); err == nil {
		t.Fatalf("a clean pass after a failed one brought the owned marker back")
	}
}

// A heal writes root's files, so it takes the marker away for good.
func TestRestoreOwner_AHealInvalidatesTheMarker(t *testing.T) {
	root, _ := roTree(t)
	old := restoreOwnFailed
	restoreOwnFailed = false
	t.Cleanup(func() { restoreOwnFailed = old })
	marker := filepath.Join(t.TempDir(), "owned")
	t.Setenv("NOWHERE_RESTORE_OWNED", marker)
	roRecord(t, root, nil)
	untarTo(root, roTar(t, map[string]string{"com.a/files/one": "1"}))
	restoreOwnInvalidate()
	if _, err := os.Stat(marker); err == nil {
		t.Fatalf("the owned marker survived a heal")
	}
	untarTo(root, roTar(t, map[string]string{"com.a/files/two": "2"}))
	if _, err := os.Stat(marker); err == nil {
		t.Fatalf("a clean pass after a heal brought the owned marker back")
	}
}

// healFile itself takes the marker away, before it writes anything and whether or not it then succeeds.
func TestRestoreOwner_HealFileInvalidates(t *testing.T) {
	old := restoreOwnFailed
	restoreOwnFailed = false
	t.Cleanup(func() { restoreOwnFailed = old })
	marker := filepath.Join(t.TempDir(), "owned")
	if err := os.WriteFile(marker, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("NOWHERE_RESTORE_OWNED", marker)
	dest := t.TempDir()
	_ = healFile("", nil, 0, deferredFile{}, dest, filepath.Join(t.TempDir(), "outside", "f"), time.Now(), nil)
	if _, err := os.Stat(marker); err == nil || !restoreOwnFailed {
		t.Fatalf("healFile left the owned marker (failed flag %v)", restoreOwnFailed)
	}
}
