package main

import (
	"encoding/json"
	mrand "math/rand"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// NWP-20261214-08: snapshotBytes says how much of a profile's usage only its rollback history keeps, split into what the
// automatic saves keep and what only the pinned Back up now saves keep. The oracle is independent of scopeFootprintSink:
// each case reads the vault itself and sums the objects its live manifest names, so the split must make the total
// footprint add up as live + auto + manual.

// sbLive is the bytes of everything the vault's LIVE head reaches: the head blob, its ref and the live manifest's
// chunks, read here without the code under test.
func sbLive(t *testing.T, base, name, pass string) (int64, map[string]int64) {
	t.Helper()
	hk := headKey(base, name, pass)
	head := getRef(base, hk)
	hb := getHeadBlob(base, head)
	v, ok := parseVault(hb)
	if !ok {
		t.Fatal("the bare head is not a vault")
	}
	dk := openVaultDKSE(v, name, pass, nil)
	if dk == nil {
		t.Fatal("the test vault does not open by its passphrase")
	}
	m := map[string]int64{"blob/" + head: int64(len(hb)), "ref/" + hk: 0}
	addManifestChunks(base, dk, v.Manifest, m)
	var n int64
	for _, sz := range m {
		n += sz
	}
	return n, m
}

// sbTotal is the GET-USAGE figure: every object of the profile's footprint.
func sbTotal(t *testing.T, base, name, pass string) int64 {
	t.Helper()
	fp, measured := profileFootprint(base, name, pass, nil)
	if !measured {
		t.Fatal("the footprint of the test profile is not measured")
	}
	var n int64
	for _, sz := range fp {
		n += sz
	}
	return n
}

// sbSeal seals one file with distinct content; kind "manual" makes it a Back up now save, which the NEXT seal keeps as
// a pinned snapshot (HeadKind, #58).
func sbSeal(t *testing.T, base, name, pass, content string, create bool, kind string) {
	t.Helper()
	t.Setenv("NOWHERE_SEAL_KIND", kind)
	fpTransportSeal(t, base, name, pass, content, create)
}

func sbHistKinds(t *testing.T, base, name, pass string) []string {
	t.Helper()
	v := fpTransportVault(t, base, name, pass)
	var ks []string
	for _, sn := range v.History {
		ks = append(ks, sn.Kind)
	}
	return ks
}

// B1: automatic saves only. Two rewrites of one file leave two automatic snapshots whose bytes the live head does not
// hold: auto > 0, manual 0, and live + auto + manual is the whole footprint.
func TestSnapshotBytes_AutomaticOnly(t *testing.T) {
	base := newHTTPStore(t)
	const name, pass = "snapbytes1", "horse battery staple correct"
	sbSeal(t, base, name, pass, "one", true, "")
	sbSeal(t, base, name, pass, "two", false, "")
	sbSeal(t, base, name, pass, "three", false, "")
	if k := sbHistKinds(t, base, name, pass); len(k) != 2 || k[0] != "" || k[1] != "" {
		t.Fatalf("history kinds %q, want two automatic snapshots -- the case proves nothing", k)
	}
	auto, manual, measured := snapshotBytes(base, name, pass, nil)
	live, _ := sbLive(t, base, name, pass)
	total := sbTotal(t, base, name, pass)
	if !measured || auto <= 0 || manual != 0 {
		t.Fatalf("B1 automatic only: auto=%d manual=%d measured=%v, want auto>0, manual 0, measured", auto, manual, measured)
	}
	if live+auto+manual != total {
		t.Errorf("B1 live %d + auto %d + manual %d = %d, want the footprint %d", live, auto, manual, live+auto+manual, total)
	}
}

// B2: a Back up now save kept as a pinned snapshot. Its bytes count as manual, not automatic.
func TestSnapshotBytes_ManualSave(t *testing.T) {
	base := newHTTPStore(t)
	const name, pass = "snapbytes2", "horse battery staple correct"
	sbSeal(t, base, name, pass, "pinned", true, "manual")
	sbSeal(t, base, name, pass, "later", false, "")
	// createVault seals an empty first version, so the history is the pinned save and, behind it, that automatic one.
	if k := sbHistKinds(t, base, name, pass); len(k) != 2 || k[0] != "manual" || k[1] != "" {
		t.Fatalf("history kinds %q, want the manual save then the empty first version -- the case proves nothing", k)
	}
	auto, manual, measured := snapshotBytes(base, name, pass, nil)
	live, _ := sbLive(t, base, name, pass)
	total := sbTotal(t, base, name, pass)
	if !measured || manual <= 0 {
		t.Fatalf("B2 manual save: auto=%d manual=%d measured=%v, want manual>0, measured", auto, manual, measured)
	}
	if live+auto+manual != total {
		t.Errorf("B2 live %d + auto %d + manual %d = %d, want the footprint %d", live, auto, manual, live+auto+manual, total)
	}
}

// sbSealFiles seals the given files (name -> bytes) in one push.
func sbSealFiles(t *testing.T, base, name, pass string, files map[string][]byte, create bool, kind string) {
	t.Helper()
	t.Setenv("NOWHERE_SEAL_KIND", kind)
	if create {
		createVault(base, name, pass)
	}
	src := t.TempDir()
	for f, b := range files {
		if err := os.WriteFile(filepath.Join(src, f), b, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	pushProfile(base, name, pass, src)
}

// sbNoise is n bytes no compressor shrinks, the same for the same seed, so a file sealed twice yields the same chunks.
func sbNoise(seed int64, n int) []byte {
	b := make([]byte, n)
	mrand.New(mrand.NewSource(seed)).Read(b)
	return b
}

// B3: a chunk both kinds keep is counted once, as automatic: manual is only what the pinned saves alone keep. The
// pinned save and the automatic one after it both hold a large file the live head no longer holds; counted twice,
// live + auto + manual would exceed the footprint.
func TestSnapshotBytes_SharedCountsOnceAsAutomatic(t *testing.T) {
	base := newHTTPStore(t)
	const name, pass = "snapbytes3", "horse battery staple correct"
	shared := sbNoise(3, 12<<20) // several chunks: CDC cuts at 256 KiB..4 MiB (main.go cdcMin, cdcMax)
	sbSealFiles(t, base, name, pass, map[string][]byte{"shared.bin": shared, "pinned.bin": sbNoise(4, 64<<10)}, true, "manual")
	sbSealFiles(t, base, name, pass, map[string][]byte{"shared.bin": shared, "auto.bin": sbNoise(5, 64<<10)}, false, "")
	// The live head replaces the shared file with one of the same size: a seal that drops most of a profile is refused.
	sbSealFiles(t, base, name, pass, map[string][]byte{"final.bin": sbNoise(6, len(shared))}, false, "")
	// The empty first version may be pruned already (pruneSnapshots keeps one recent and one hourly automatic save).
	if v := fpTransportVault(t, base, name, pass); v.Version != 4 {
		t.Fatalf("the vault is at version %d after three seals, want 4 -- a seal was refused and the case proves nothing", v.Version)
	}
	if k := sbHistKinds(t, base, name, pass); len(k) < 2 || k[0] != "" || k[1] != "manual" {
		t.Fatalf("history kinds %q, want automatic then manual first -- the case proves nothing", k)
	}
	auto, manual, measured := snapshotBytes(base, name, pass, nil)
	live, _ := sbLive(t, base, name, pass)
	total := sbTotal(t, base, name, pass)
	if !measured || auto < int64(len(shared))/2 || manual <= 0 {
		t.Fatalf("B3: auto=%d manual=%d measured=%v, want auto to hold the shared file (%d B) and manual>0", auto, manual,
			measured, len(shared))
	}
	if manual >= int64(len(shared))/2 {
		t.Errorf("B3: manual=%d holds the shared file too (%d B): a chunk both kinds keep must count as automatic", manual, len(shared))
	}
	if live+auto+manual != total {
		t.Errorf("B3 live %d + auto %d + manual %d = %d, want the footprint %d (a shared chunk counted twice?)",
			live, auto, manual, live+auto+manual, total)
	}
}

// B4: no history at all (a new profile): zero and measured. No head at all: not measured, never a confident zero.
func TestSnapshotBytes_NoHistoryAndNoHead(t *testing.T) {
	base := newHTTPStore(t)
	const name, pass = "snapbytes4", "horse battery staple correct"
	if a, m, ok := snapshotBytes(base, name, pass, nil); ok || a != 0 || m != 0 {
		t.Errorf("B4 no head: auto=%d manual=%d measured=%v, want 0, 0, not measured", a, m, ok)
	}
	createVault(base, name, pass) // a head and its first version, no history yet
	if k := sbHistKinds(t, base, name, pass); len(k) != 0 {
		t.Fatalf("history kinds %q after create, want none -- the case proves nothing", k)
	}
	if a, m, ok := snapshotBytes(base, name, pass, nil); !ok || a != 0 || m != 0 {
		t.Errorf("B4 no history: auto=%d manual=%d measured=%v, want 0, 0, measured", a, m, ok)
	}
}

// B5: a vault no keyslot opens (a hardened profile read without this phone's secret) is not measured, so the history
// never reads as empty; with the secret it is measured.
func TestSnapshotBytes_UnopenedVaultIsNotMeasured(t *testing.T) {
	base := newHTTPStore(t)
	const name, pass = "snapbytes5", "horse battery staple correct"
	se := hardenedWithData(t, base, name, pass)
	if a, m, ok := snapshotBytes(base, name, pass, nil); ok {
		t.Errorf("B5 without the secret: auto=%d manual=%d measured=true, want not measured", a, m)
	}
	if _, _, ok := snapshotBytes(base, name, pass, se); !ok {
		t.Error("B5 with the secret: not measured, want measured")
	}
}

// B6: the breakdown merge carries the split, and omits it when not measured.
func TestSnapshotBytes_BreakdownCarriesTheSplit(t *testing.T) {
	sfStubSeams(t, map[string]int64{"com.a": 100}, map[string]int64{"Download": 300, "": 70}, true, 2000)
	old := snapshotBytesOf
	t.Cleanup(func() { snapshotBytesOf = old })

	snapshotBytesOf = func(base, profile, pass string, se []byte) (int64, int64, bool) {
		if base != "s3" {
			t.Errorf("snapshotBytesOf base %q, want s3", base)
		}
		return 700, 250, true
	}
	out, err := withStoreBytes(sfWorkerJSON, "n", "p", nil)
	if err != nil {
		t.Fatal(err)
	}
	var b storageBreakdown
	if err := json.Unmarshal([]byte(out), &b); err != nil {
		t.Fatal(err)
	}
	if !b.SnapMeasured || b.SnapAuto != 700 || b.SnapManual != 250 {
		t.Errorf("B6 measured: snap_auto=%d snap_manual=%d snap_measured=%v, want 700, 250, true", b.SnapAuto, b.SnapManual, b.SnapMeasured)
	}
	if b.StoreTotal != 2000 {
		t.Errorf("B6 store_total %d, want 2000 unchanged by the split", b.StoreTotal)
	}

	snapshotBytesOf = func(base, profile, pass string, se []byte) (int64, int64, bool) { return 700, 250, false }
	out, err = withStoreBytes(sfWorkerJSON, "n", "p", nil)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(out, "snap_") {
		t.Errorf("B6 not measured: the reply carries a snap_ field: %s", out)
	}
}
