package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
)

// NWP-20261120-44: an app's stored code is replaced as one set. frankel 0.5.60 (NW-93d10124d97d) refused an Auto app
// at every sign-in, "version code 26091819 inconsistent with 26111619": the #apps carry had kept a split of the old
// version beside the new version's APKs.

func TestApkSetPkg(t *testing.T) {
	for rel, want := range map[string]string{
		"com.od/base.apk":            "com.od",
		"com.od/split_config.apk":    "com.od",
		"com.od/_meta/meta":          "",
		"com.od/_meta/x.apk":         "",
		"manifest.tsv":               "",
		"base.apk":                   "",
		"/base.apk":                  "",
		"com.od/.apk":                "",
		"com.od/base.apk.part":       "",
		"com.od/sub/dir/split_x.apk": "",
	} {
		if got := apkSetPkg(rel); got != want {
			t.Errorf("apkSetPkg(%q) = %q, want %q", rel, got, want)
		}
	}
	got := restagedApkPkgs(map[string]bool{"com.a/base.apk": true, "com.b/_meta/meta": true, "com.c/base.apk": false, "manifest.tsv": true})
	if len(got) != 1 || !got["com.a"] {
		t.Errorf("restagedApkPkgs = %v, want only com.a (an APK seen; _meta alone or a false entry is not a re-stage)", got)
	}
	if restagedApkPkgs(nil) != nil {
		t.Error("restagedApkPkgs(nil) must be nil: no walk, no re-stage evidence")
	}
}

// TestAppCodeSetReplacedWhole: the first seal stores com.od's version 1 (base + split_old, deferred) and com.other's
// APK. The next seal re-stages com.od's version 2 (base + split_new, deferred) and stages com.other only as an
// archived placeholder. After it, com.od's stored set is exactly version 2's, and com.other's archived APK is still
// carried (the #204 carry this must not break).
func TestAppCodeSetReplacedWhole(t *testing.T) {
	t.Setenv("NOWHERE_ONDEMAND_MEDIA", "0")
	t.Setenv("NOWHERE_SEAL_FILE_THRESHOLD", "4096")
	t.Setenv("NOWHERE_CARRY_DEFERRED", "1")
	write := func(p string, b []byte) {
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, b, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	v1Base, v1Old := prBytes(2<<20), prBytes(1<<20)
	v2Base, v2New := append(prBytes(2<<20), 'v', '2'), append(prBytes(1<<20), 'n', 'e', 'w')
	otherApk := append(prBytes(1<<20), 'o')

	base := newHTTPStore(t)
	name, pass := "codeset", "replace the whole set please"
	createVault(base, name, pass)

	seal := func(files map[string][]byte, defer_ string, tsv string) {
		src := t.TempDir()
		for rel, b := range files {
			write(filepath.Join(src, filepath.FromSlash(rel)), b)
		}
		write(filepath.Join(src, "manifest.tsv"), []byte(tsv))
		dp := filepath.Join(t.TempDir(), "defer")
		write(dp, []byte(defer_))
		t.Setenv("NOWHERE_DEFER_LIST", dp)
		pushProfile(base, name+"#apps", pass, src)
	}
	seal(map[string][]byte{
		"com.od/base.apk":      v1Base,
		"com.od/split_old.apk": v1Old,
		"com.od/_meta/meta":    []byte("vc\t1\n"),
		"com.other/base.apk":   otherApk,
		"com.other/_meta/meta": []byte("vc\t9\n"),
	}, "com.od/base.apk\ncom.od/split_old.apk\ncom.other/base.apk\n",
		"com.od\t1\t1\tauto\tbase.apk\tsplit_old.apk\ncom.other\t9\t1\tondemand\tbase.apk\n")
	seal(map[string][]byte{
		"com.od/base.apk":      v2Base,
		"com.od/split_new.apk": v2New,
		"com.od/_meta/meta":    []byte("vc\t2\n"),
		"com.other/_meta/meta": []byte("vc\t9\n"),
	}, "com.od/base.apk\ncom.od/split_new.apk\n",
		"com.od\t2\t1\tauto\tbase.apk\tsplit_new.apk\ncom.other\t9\t1\tondemand\n")

	key, mb, ok := resolveKey(base, name+"#apps", pass)
	if !ok {
		t.Fatal("no #apps head")
	}
	var m chunkManifest
	if err := json.Unmarshal(unseal(key, mb)[len(cdcMagic):], &m); err != nil {
		t.Fatalf("decode #apps manifest: %v", err)
	}
	rels := deferredRels(m.Deferred)
	sort.Strings(rels)
	if strings.Join(rels, " ") != "com.od/base.apk com.od/split_new.apk com.other/base.apk" {
		t.Fatalf("deferred set = %v, want com.od's version-2 set and com.other's carried APK only", rels)
	}

	tap := t.TempDir()
	n, err := restoreAppCode(base, name+"#apps", pass, "com.od", tap)
	if err != nil || n != 2 {
		t.Fatalf("restoreAppCode com.od: n=%d err=%v, want 2 APKs", n, err)
	}
	if got, _ := os.ReadFile(filepath.Join(tap, "com.od", "base.apk")); !bytes.Equal(got, v2Base) {
		t.Fatal("com.od/base.apk is not version 2's")
	}
	if _, err := os.Stat(filepath.Join(tap, "com.od", "split_old.apk")); !os.IsNotExist(err) {
		t.Fatalf("version 1's split came back beside version 2 (the mixed set); stat err=%v", err)
	}
	if n, err := restoreAppCode(base, name+"#apps", pass, "com.other", t.TempDir()); err != nil || n != 1 {
		t.Fatalf("the archived com.other's APK must still be carried: n=%d err=%v", n, err)
	}
}
