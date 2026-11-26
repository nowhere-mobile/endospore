package main

// NWP-20261217-01: the widened after-gate split (docs/product-decisions.md, 2026-11-22: "all of shared storage
// restores after the gate, not only Q106's folders; executable and database files and `.nomedia` still restore
// first; apps' private data is not part of this"; docs/media-after-gate.md §2).
//
// The rule is NOWHERE_MEDIA_AFTER_GATE_ALL, read ONCE by the restore (mediaRestorePlan) and recorded in the
// after-gate marker as "<head> all". The seal (unlandedBackground) and the lander (landBackground, startBgLander)
// read it from the marker (aftergateAll), never from the env. Every test here gives its own profile name, so the
// blob and content caches of one cannot answer for another.

import (
	"archive/tar"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"
)

const magaPass = "correct horse battery staple"

// magaBg is what the widened rule moves after the gate: Android/data and Android/obb files, a Documents file, a file
// in a root folder outside Q106's list, a file at the root, and a Q106 photo. Every body is a few bytes, far under
// the size floor, so each stays in Ess, and each has its own length, so a region mix-up shows.
var magaBg = map[string]string{
	"Android/data/com.example/files/x.bin": "an app's file in shared storage",
	"Android/obb/com.example/main.obb":     "an expansion file, of some length",
	"Documents/a.pdf":                      "a document",
	"Notes/n.txt":                          "a note in a root folder of its own",
	"top.txt":                              "a file at the root",
	"DCIM/a.jpg":                           "a photo, in Q106's list",
}

// magaPre is what stays before the gate under the widened rule: the forbidden set, .nomedia and the on-demand hold.
var magaPre = map[string]string{
	"Documents/k.db":                                                 "a database file",
	"Android/data/com.example/files/lib.so":                          "a native library!",
	"Android/data/com.example/databases/l":                           "a databases dir",
	"Android/data/com.example/shared_prefs/p.xml":                    "<map/>",
	"Documents/.nomedia":                                             "",
	"Android/data/com.nowhere.chooser/.nowhere-odhold/com.example/j": "the on-demand hold",
}

// magaHead seals one #media head holding magaBg and magaPre and an empty directory, and returns the head's manifest
// and its key.
func magaHead(t *testing.T, name string) (*handset, chunkManifest, []byte) {
	t.Helper()
	essentialMediaEnv(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_SEAL_FULL", "")
	t.Setenv("NOWHERE_SEAL_FORCE", "")
	a, _ := twoWriters(t, name, magaPass)
	for _, set := range []map[string]string{magaBg, magaPre} {
		for rel, body := range set {
			a.put(rel, body)
		}
	}
	if err := os.MkdirAll(filepath.Join(a.work, "Notes", "empty"), 0o700); err != nil {
		t.Fatal(err)
	}
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("setup seal: %s", msg)
	}
	m := headManifestOf(t, a.base, a.name+"#media", a.pass)
	if !m.EssIdx {
		t.Fatal("the head carries no EssIdx -- this fixture proves nothing")
	}
	for _, set := range []map[string]string{magaBg, magaPre} {
		for rel := range set {
			if _, ok := m.Ess[rel]; !ok {
				t.Fatalf("%s is not in the Ess index; index=%v", rel, keysOfEss(m.Ess))
			}
		}
	}
	return a, m, resolveDK(a.base, a.name+"#media", a.pass, nil)
}

func magaKeys(set map[string]string) []string {
	out := make([]string, 0, len(set))
	for k := range set {
		out = append(out, k)
	}
	slices.Sort(out)
	return out
}

// (a) all=true moves all of shared storage but the forbidden set, and the pre-gate chunks untar to exactly the rest.
func TestMediaAfterGateAll_A_WideSplitMovesSharedStorage(t *testing.T) {
	a, m, key := magaHead(t, "magaa")
	bg, pre := bgSplitRule(m, true)
	if want := magaKeys(magaBg); !reflect.DeepEqual(bg, want) {
		t.Fatalf("bg = %v, want %v", bg, want)
	}

	full := bgSplitTarOf(t, a.base, key, m.Version, m.Chunks)
	got := bgSplitTarOf(t, a.base, key, m.Version, pre)
	var want []bgSplitEntry
	for _, e := range full {
		if _, isBg := magaBg[e.name]; !isBg {
			want = append(want, e)
		}
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("the pre-gate chunks untar to\n  %v\nwant every non-background entry of the head, in order:\n  %v", got, want)
	}
	byName := map[string]bgSplitEntry{}
	for _, e := range got {
		byName[e.name] = e
	}
	if e, ok := byName["Notes/empty"]; !ok || e.flag != tar.TypeDir {
		t.Errorf("the empty directory Notes/empty is not in the pre-gate stream (got %+v)", e)
	}
	for rel, body := range magaPre {
		if e, ok := byName[rel]; !ok || e.body != body {
			t.Errorf("pre-gate file %s: in the stream %v, body %q, want %q", rel, ok, e.body, body)
		}
	}
	for rel := range magaBg {
		if _, ok := byName[rel]; ok {
			t.Errorf("background file %s is still in the pre-gate stream", rel)
		}
	}
}

// (b) under all=true the forbidden set, .nomedia and the on-demand hold stay before the gate.
func TestMediaAfterGateAll_B_ForbiddenStaysPreGate(t *testing.T) {
	_, m, _ := magaHead(t, "magab")
	bg, _ := bgSplitRule(m, true)
	for rel := range magaPre {
		if slices.Contains(bg, rel) {
			t.Errorf("%s goes after the gate under the widened rule; it must restore first", rel)
		}
	}
}

// (c) all=false is bgSplit, on a mixed head: only the Q106 photo moves.
func TestMediaAfterGateAll_C_NarrowIsBgSplit(t *testing.T) {
	_, m, _ := magaHead(t, "magac")
	bg, pre := bgSplitRule(m, false)
	bg0, pre0 := bgSplit(m)
	if !reflect.DeepEqual(bg, bg0) || !reflect.DeepEqual(pre, pre0) {
		t.Fatalf("bgSplitRule(m, false) = %v / %d chunks, bgSplit(m) = %v / %d chunks", bg, len(pre), bg0, len(pre0))
	}
	if want := []string{"DCIM/a.jpg"}; !reflect.DeepEqual(bg, want) {
		t.Fatalf("the narrow rule moves %v, want %v", bg, want)
	}
}

// (d) the marker records the rule: "<head> all" with both flags, exactly "<head>" with the split flag only, nothing
// with neither.
func TestMediaAfterGateAll_D_MarkerRecordsTheRule(t *testing.T) {
	p := mrPlanFixture(t, "magad")
	marker := aftergateFile(p.ref())
	if marker == "" {
		t.Fatal("receipts are off -- this test proves nothing")
	}

	t.Setenv("NOWHERE_MEDIA_AFTER_GATE", "1")
	t.Setenv("NOWHERE_MEDIA_AFTER_GATE_ALL", "1")
	got, out := p.plan(t, p.profile, p.m)
	if b, err := os.ReadFile(marker); err != nil || string(b) != p.head+" all" {
		t.Errorf("both flags: the marker = %q (err %v), want %q", b, err, p.head+" all")
	}
	if _, pre := bgSplitRule(p.m, true); !reflect.DeepEqual(got.Chunks, pre) {
		t.Errorf("both flags: the plan streams %d chunks, want the widened rule's %d", len(got.Chunks), len(pre))
	}
	if !strings.Contains(out, ", rule all (NWP-20261125-03)") {
		t.Errorf("both flags: the split line does not name the rule all: %q", out)
	}

	t.Setenv("NOWHERE_MEDIA_AFTER_GATE_ALL", "")
	_, out = p.plan(t, p.profile, p.m)
	if b, err := os.ReadFile(marker); err != nil || string(b) != p.head {
		t.Errorf("the split flag only: the marker = %q (err %v), want exactly %q", b, err, p.head)
	}
	if !strings.Contains(out, ", rule q106 (NWP-20261125-03)") {
		t.Errorf("the split flag only: the split line does not name the rule q106: %q", out)
	}

	for _, v := range []string{"", "1"} {
		t.Setenv("NOWHERE_MEDIA_AFTER_GATE", "")
		t.Setenv("NOWHERE_MEDIA_AFTER_GATE_ALL", v)
		os.Remove(marker)
		got, out := p.plan(t, p.profile, p.m)
		mrPlanSame(t, "NOWHERE_MEDIA_AFTER_GATE off, NOWHERE_MEDIA_AFTER_GATE_ALL="+v, got, p.m, out, marker)
	}
}

// (e) aftergateActive accepts both marker forms; aftergateAll reads the rule, unreadable as all.
func TestMediaAfterGateAll_E_MarkerReaders(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	ref, head := "magaeref", strings.Repeat("ef", 32)
	put := func(body string) {
		t.Helper()
		os.RemoveAll(aftergateFile(ref))
		if err := publishReceiptFile(aftergateFile(ref), []byte(body)); err != nil {
			t.Fatal(err)
		}
	}
	if aftergateAll(ref) {
		t.Error("aftergateAll: an absent marker reads as all")
	}
	put(head)
	if !aftergateActive(ref, head) || aftergateAll(ref) {
		t.Errorf("a narrow marker: active %v (want true), all %v (want false)", aftergateActive(ref, head), aftergateAll(ref))
	}
	put(head + " all")
	if !aftergateActive(ref, head) || !aftergateAll(ref) {
		t.Errorf("a widened marker: active %v, all %v, want both true", aftergateActive(ref, head), aftergateAll(ref))
	}
	if aftergateActive(ref, "other") {
		t.Error("a widened marker naming another head is active")
	}
	put(head + " q106")
	if aftergateAll(ref) {
		t.Error("a marker whose second field is not exactly all reads as all")
	}
	os.RemoveAll(aftergateFile(ref))
	if err := os.MkdirAll(aftergateFile(ref), 0o700); err != nil {
		t.Fatal(err)
	}
	if !aftergateAll(ref) {
		t.Error("aftergateAll: an unreadable marker (a directory) reads as narrow, which drops an unlanded file")
	}
	if aftergateAll("") {
		t.Error("aftergateAll: an empty ref reads as all")
	}
	t.Setenv("NOWHERE_STATE", "")
	if aftergateAll(ref) {
		t.Error("aftergateAll: receipts off reads as all")
	}
}

// magaSealFix: a seals a head with an Android/data file, a Q106 photo and a pre-gate database file; b signs in to it
// with the plan under the given rule, holding only the pre-gate file, and seals.
func magaSealB(t *testing.T, name string, all bool) (old, now chunkManifest, out string) {
	t.Helper()
	essentialMediaEnv(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_SEAL_FULL", "")
	t.Setenv("NOWHERE_SEAL_FORCE", "")
	t.Setenv("NOWHERE_MEDIA_AFTER_GATE", "1")
	t.Setenv("NOWHERE_MEDIA_AFTER_GATE_ALL", "")
	if all {
		t.Setenv("NOWHERE_MEDIA_AFTER_GATE_ALL", "1")
	}
	a, b := twoWriters(t, name, magaPass)
	profile := name + "#media"
	ref := profileRefV2(profile, magaPass)
	a.put("Documents/k.db", "a database file: pre-gate")
	a.putAt("Android/data/com.example/files/x.bin", "an app's file "+strings.Repeat("x", 80), time.Unix(1700000000, 0))
	a.putAt("DCIM/bg.jpg", "a photo "+strings.Repeat("y", 40), time.Unix(1700000060, 0))
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("setup seal: %s", msg)
	}
	atLogin := a.head("#media")
	old = headManifestOf(t, a.base, profile, magaPass)
	b.put("Documents/k.db", "a database file: pre-gate")
	b.as(func() {
		captureStdout(t, func() { mediaRestorePlan(profile, magaPass, atLogin, old) })
		if _, err := os.Stat(aftergateFile(ref)); err != nil {
			t.Fatalf("mediaRestorePlan wrote no marker: %v", err)
		}
		loginArrived(ref, atLogin)
	})
	// The rule comes from the marker: the env the seal sees must not matter.
	t.Setenv("NOWHERE_MEDIA_AFTER_GATE_ALL", "")
	var refused string
	out = captureStdout(t, func() { refused = b.seal("#media") })
	if refused != "" {
		t.Fatalf("seal: %s\n%s", outcome(refused), out)
	}
	return old, headManifestOf(t, b.base, profile, magaPass), out
}

// (f) the seal: under an "all" marker an unlanded Android/data rel is carried by span byte for byte; under a narrow
// marker the same rel, absent from the phone, is dropped as a deletion, as today.
func TestMediaAfterGateAll_F_SealCarriesByTheMarkersRule(t *testing.T) {
	const rel = "Android/data/com.example/files/x.bin"
	t.Run("all", func(t *testing.T) {
		old, m, out := magaSealB(t, "magafall", true)
		o, r := old.Ess[rel], m.Ess[rel]
		if _, ok := m.Ess[rel]; !ok {
			t.Fatalf("%s dropped under an all marker: an unlanded file read as a deletion\n%s", rel, out)
		}
		if !slices.Equal(m.Chunks[r.S:r.E], old.Chunks[o.S:o.E]) || r.Size != o.Size || r.MT != o.MT {
			t.Errorf("%s: region %+v is not the stored span %+v", rel, r, o)
		}
		if _, ok := m.Ess["DCIM/bg.jpg"]; !ok {
			t.Error("the unlanded Q106 photo was dropped")
		}
	})
	t.Run("narrow", func(t *testing.T) {
		_, m, out := magaSealB(t, "magafnarrow", false)
		if _, ok := m.Ess[rel]; ok {
			t.Errorf("%s carried under a narrow marker: it is pre-gate there, so absent is a deletion\n%s", rel, out)
		}
		if _, ok := m.Ess["DCIM/bg.jpg"]; !ok {
			t.Error("the unlanded Q106 photo was dropped")
		}
	})
}

// magaLanderHead seals a head with one Android/data file and returns what the lander needs.
func magaLanderHead(t *testing.T, name string) (a *handset, scope, rel string, m chunkManifest, dk []byte, dest string) {
	t.Helper()
	mlReset(t)
	essentialMediaEnv(t)
	t.Setenv("NOWHERE_SEAL_FULL", "")
	t.Setenv("NOWHERE_SEAL_FORCE", "")
	rel = "Android/data/com.example/files/x.bin"
	a, _ = twoWriters(t, name, mlPass)
	a.putAt(rel, mlBody(rel), time.Unix(1700000000, 0))
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("setup seal: %s", msg)
	}
	scope = name + "#media"
	m = headManifestOf(t, a.base, scope, mlPass)
	dk = resolveDK(a.base, scope, mlPass, nil)
	dest = t.TempDir()
	if err := os.MkdirAll(filepath.Join(dest, "Android", "data", "com.example"), 0o700); err != nil {
		t.Fatal(err)
	}
	return a, scope, rel, m, dk, dest
}

// (g) landBackground with in.all lands an Android/data rel into an existing package dir; without it, it does not.
func TestMediaAfterGateAll_G_LanderLandsByTheRule(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	a, scope, rel, m, dk, dest := magaLanderHead(t, "magag")
	ref := profileRefV2(scope, mlPass)
	sleep := func(time.Duration) bool { return false }
	p := filepath.Join(dest, filepath.FromSlash(rel))

	captureStdout(t, func() {
		landBackground(landerInput{base: a.base, key: dk, dk: dk, ref: ref, dest: dest, sleep: sleep}, m)
	})
	if _, err := os.Lstat(p); err == nil {
		t.Fatal("the narrow rule landed an Android/data file")
	}
	var c landerCounts
	captureStdout(t, func() {
		c = landBackground(landerInput{base: a.base, key: dk, dk: dk, ref: ref, dest: dest, sleep: sleep, all: true}, m)
	})
	if got := mlRead(t, p); got != mlBody(rel) || c.landed != 1 {
		t.Fatalf("in.all: %s holds %q, landed %d", rel, got, c.landed)
	}
}

// (h) startBgLander over a "<head> all" marker lands an Android/data rel, with NOWHERE_MEDIA_AFTER_GATE_ALL unset.
func TestMediaAfterGateAll_H_StartReadsTheMarker(t *testing.T) {
	state := t.TempDir()
	t.Setenv("NOWHERE_STATE", state)
	t.Setenv("NOWHERE_MEDIA_AFTER_GATE", "1")
	t.Setenv("NOWHERE_MEDIA_AFTER_GATE_ALL", "")
	mediaScopeServer.Store(nil)
	t.Cleanup(func() { mediaScopeServer.Store(nil) })
	a, scope, rel, _, _, dest := magaLanderHead(t, "magah")
	rh := a.head("#media")
	ref := profileRefV2(scope, mlPass)
	writeLoginRoster(ref, rh)
	if err := publishReceiptFile(aftergateFile(ref), []byte(rh+" all")); err != nil {
		t.Fatal(err)
	}
	l := startBgLander(a.base, scope, mlPass, dest, state, nil)
	if l == nil {
		t.Fatal("no lander started over a widened marker")
	}
	mbrWaitClosed(t, l.done, "the run")
	if got := mlRead(t, filepath.Join(dest, filepath.FromSlash(rel))); got != mlBody(rel) {
		t.Fatalf("the lander did not land %s under the marker's rule: %q", rel, got)
	}
}
