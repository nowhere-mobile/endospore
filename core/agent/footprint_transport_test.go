package main

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// NWP-20261117-14: profileFootprint is the one walk of a profile's store objects, and its second return,
// `measured`, is what payRent, the export index, GET-USAGE and the install gate refuse on. A head read that
// failed in transport already raised errStoreUnreachable; a MANIFEST read that failed in transport was
// recovered and dropped, so the walk answered measured=true with that manifest and its chunks missing. These
// tests cut the connection on one manifest read (faultyStore: a transport failure) and require the walk to
// raise errStoreUnreachable, the NWP-20260903-01 rule. The guard: a manifest that ARRIVES damaged is still
// skipped, so one broken snapshot does not fail every renewal.

// fpTransportUnreachable reports whether a recovered value is an error marked errStoreUnreachable.
func fpTransportUnreachable(r any) bool {
	err, ok := r.(error)
	return ok && errors.Is(err, errStoreUnreachable)
}

// fpTransportSeal creates a pass-only profile and seals one file into it. The content differs per call, so a
// second call adds a retained snapshot with its own manifest.
func fpTransportSeal(t *testing.T, base, name, pass string, content string, create bool) {
	t.Helper()
	if create {
		createVault(base, name, pass)
	}
	src := t.TempDir()
	if err := os.WriteFile(filepath.Join(src, "f.txt"), bytes.Repeat([]byte(content), 2048), 0o600); err != nil {
		t.Fatal(err)
	}
	pushProfile(base, name, pass, src)
}

// fpTransportVault reads the bare vault the way the footprint does.
func fpTransportVault(t *testing.T, base, name, pass string) *vault {
	t.Helper()
	v, ok := parseVault(getHeadBlob(base, getRef(base, headKey(base, name, pass))))
	if !ok {
		t.Fatal("the bare head is not a vault")
	}
	if v.Manifest == "" {
		t.Fatal("the vault names no live manifest after a push")
	}
	return v
}

// T1: the bare vault's live manifest read fails in transport.
func TestFootprintTransport_LiveManifestCut(t *testing.T) {
	base := newHTTPStore(t)
	const name, pass = "fptransport1", "horse battery staple correct"
	fpTransportSeal(t, base, name, pass, "one", true)
	v := fpTransportVault(t, base, name, pass)
	front := faultyStore(t, base, map[string]bool{v.Manifest: true}, nil)

	var measured bool
	r := panicOf(func() { _, measured = profileFootprint(front, name, pass, nil) })
	if !fpTransportUnreachable(r) {
		t.Fatalf("a live manifest read that failed in transport gave recover()=%v measured=%v -- want a panic "+
			"marked errStoreUnreachable, never a measured footprint without that manifest", r, measured)
	}
}

// T2: a retained snapshot's manifest read fails in transport.
func TestFootprintTransport_SnapshotManifestCut(t *testing.T) {
	base := newHTTPStore(t)
	const name, pass = "fptransport2", "horse battery staple correct"
	fpTransportSeal(t, base, name, pass, "first", true)
	fpTransportSeal(t, base, name, pass, "second", false)
	v := fpTransportVault(t, base, name, pass)
	if len(v.History) == 0 || v.History[0].Manifest == "" || v.History[0].Manifest == v.Manifest {
		t.Fatalf("the second push left no distinct retained snapshot (history %d) -- the test proves nothing",
			len(v.History))
	}
	front := faultyStore(t, base, map[string]bool{v.History[0].Manifest: true}, nil)

	var measured bool
	r := panicOf(func() { _, measured = profileFootprint(front, name, pass, nil) })
	if !fpTransportUnreachable(r) {
		t.Fatalf("a snapshot manifest read that failed in transport gave recover()=%v measured=%v -- want "+
			"errStoreUnreachable", r, measured)
	}
}

// T3: the legacy arm. name#de's head is a bare CDC manifest with no Sizes, so addCDCChunks sizes each chunk with
// blobSize, which on a plain HTTP store is a full getBlob. The second chunk's read fails in transport.
func TestFootprintTransport_LegacyArmChunkCut(t *testing.T) {
	base := newHTTPStore(t)
	const name, pass = "fptransport3", "horse battery staple correct"
	fpTransportSeal(t, base, name, pass, "three", true)
	c1 := postBlob(base, []byte("legacy chunk one of fptransport3"))
	c2 := postBlob(base, []byte("legacy chunk two of fptransport3"))
	js, err := json.Marshal(chunkManifest{Version: 1, Chunks: []string{c1, c2}})
	if err != nil {
		t.Fatal(err)
	}
	pt := append(append([]byte{}, cdcMagic...), js...)
	head := postBlob(base, seal(deriveKey(name+"#de", pass), pt))
	putRef(base, profileRefV2(name+"#de", pass), head)

	// Uncut, the legacy arm adds both chunks: otherwise the cut below would prove nothing.
	if refs, measured := profileFootprint(base, name, pass, nil); !measured || refs["blob/"+c1] == 0 || refs["blob/"+c2] == 0 {
		t.Fatalf("uncut: measured=%v, chunk sizes %d/%d -- the legacy arm did not read the #de chunks",
			measured, refs["blob/"+c1], refs["blob/"+c2])
	}
	front := faultyStore(t, base, map[string]bool{c2: true}, nil)
	var measured bool
	r := panicOf(func() { _, measured = profileFootprint(front, name, pass, nil) })
	if !fpTransportUnreachable(r) {
		t.Fatalf("a legacy-arm chunk read that failed in transport gave recover()=%v measured=%v -- want "+
			"errStoreUnreachable", r, measured)
	}
}

// T4: addRekeyProgress's progress record read fails in transport. Uncut, it leases the record and its chunk.
func TestFootprintTransport_RekeyProgressCut(t *testing.T) {
	base := newHTTPStore(t)
	dk := make([]byte, 32)
	k := make([]byte, 32)
	if _, err := rand.Read(dk); err != nil {
		t.Fatal(err)
	}
	if _, err := rand.Read(k); err != nil {
		t.Fatal(err)
	}
	const chunk, n = "c0ffee00fptransport4", int64(4321)
	js, err := json.Marshal(rekeyProgress{Chunks: map[string]rekeyedChunk{"old": {H: chunk, N: n}}})
	if err != nil {
		t.Fatal(err)
	}
	pb := postBlob(base, seal(k, js))
	sealed := sealScopeIndex(dk, map[string]scopeRec{"#media": {Next: wrap(kekScopes(dk), k), Progress: pb}})

	refs := map[string]int64{}
	if r := panicOf(func() { addRekeyProgress(base, dk, sealed, refs) }); r != nil {
		t.Fatalf("uncut: addRekeyProgress panicked: %v", r)
	}
	if refs["blob/"+pb] == 0 || refs["blob/"+chunk] != n {
		t.Fatalf("uncut: refs = %v -- want the progress record and its chunk (%d bytes)", refs, n)
	}

	front := faultyStore(t, base, map[string]bool{pb: true}, nil)
	r := panicOf(func() { addRekeyProgress(front, dk, sealed, map[string]int64{}) })
	if !fpTransportUnreachable(r) {
		t.Fatalf("a progress record read that failed in transport gave recover()=%v -- want errStoreUnreachable", r)
	}
}

// T5 (guard): a snapshot manifest that ARRIVES DAMAGED is skipped as before. The walk does not panic, stays
// measured, and still holds the live manifest and its chunks.
func TestFootprintTransport_DamagedSnapshotStaysSkipped(t *testing.T) {
	base := newHTTPStore(t)
	const name, pass = "fptransport5", "horse battery staple correct"
	fpTransportSeal(t, base, name, pass, "first", true)
	fpTransportSeal(t, base, name, pass, "second", false)
	v := fpTransportVault(t, base, name, pass)
	if len(v.History) == 0 || v.History[0].Manifest == v.Manifest {
		t.Fatal("the second push left no distinct retained snapshot -- the test proves nothing")
	}
	dk, _, ok := resolveKey(base, name, pass)
	if !ok {
		t.Fatal("resolveKey failed after the push")
	}
	pt := unseal(dk, getBlob(base, v.Manifest))
	var live chunkManifest
	if !bytes.HasPrefix(pt, cdcMagic) || json.Unmarshal(pt[len(cdcMagic):], &live) != nil || len(live.Chunks) == 0 {
		t.Fatal("the live manifest does not parse as a CDC manifest with chunks")
	}
	front := faultyStore(t, base, nil, map[string]bool{v.History[0].Manifest: true})

	var refs map[string]int64
	var measured bool
	if r := panicOf(func() { refs, measured = profileFootprint(front, name, pass, nil) }); r != nil {
		t.Fatalf("a DAMAGED snapshot manifest panicked the footprint (%v) -- one broken snapshot must not fail "+
			"every renewal", r)
	}
	if !measured {
		t.Fatal("a damaged snapshot manifest made the footprint unmeasured")
	}
	if _, ok := refs["blob/"+v.Manifest]; !ok {
		t.Error("the live manifest blob is missing from the footprint")
	}
	for _, c := range live.Chunks {
		if _, ok := refs["blob/"+c]; !ok {
			t.Errorf("the live chunk %s is missing from the footprint", c)
		}
	}
}

// T6: payRent with the live manifest read failing in transport must not lease a short set, and must not latch
// the free renewal for the epoch.
func TestFootprintTransport_PayRentDoesNotRenewShort(t *testing.T) {
	g := newRentGateway(t)
	base := newHTTPStore(t)
	const name, pass = "fptransport6", "horse battery staple correct"
	fpTransportSeal(t, base, name, pass, "six", true)
	v := fpTransportVault(t, base, name, pass)
	wpath := filepath.Join(t.TempDir(), "wallet.json")
	provenWallet(t, wpath)
	if err := saveWallet(wpath, &Wallet{}); err != nil {
		t.Fatal(err)
	}
	freeRenewedThrough = map[string]int64{}
	t.Cleanup(func() { freeRenewedThrough = map[string]int64{} })
	front := faultyStore(t, base, map[string]bool{v.Manifest: true}, nil)

	var err error
	r := panicOf(func() { _, _, err = payRent(newGatewayClient(g.srv.URL, gwDefault), front, name, pass, wpath, nil) })
	if r == nil && err == nil {
		t.Error("payRent reported success with its live manifest unread")
	}
	if len(g.leased) != 0 {
		t.Errorf("payRent presented %d lease(s) without the live manifest and its chunks", len(g.leased))
	}
	if got := freeRenewedEpoch(profileRefV2(name, pass)); got == 42 {
		t.Error("payRent latched the free renewal for the epoch on a short footprint")
	}
}

// T7: installHeadroom fails open, as its comment documents for "a gateway or footprint error", when the
// footprint raises a transport failure: (a) on the live manifest read, (b) on the bare head blob read.
func TestFootprintTransport_InstallHeadroomFailsOpen(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /entitlement", func(w http.ResponseWriter, _ *http.Request) {
		json.NewEncoder(w).Encode(entitlementInfo{FreeBytes: 1 << 20, EntitledBytes: 1 << 20, CurrentEpoch: 42})
	})
	srv := httptest.NewServer(mux)
	defer srv.Close()
	g := newGatewayClient(srv.URL, gwDefault)

	for _, tc := range []struct{ label, name string }{{"live manifest", "fptransport7a"}, {"bare head blob", "fptransport7b"}} {
		base := newHTTPStore(t)
		const pass = "horse battery staple correct"
		fpTransportSeal(t, base, tc.name, pass, "seven", true)
		v := fpTransportVault(t, base, tc.name, pass)
		cut := v.Manifest
		if tc.label == "bare head blob" {
			cut = getRef(base, headKey(base, tc.name, pass))
		}
		front := faultyStore(t, base, map[string]bool{cut: true}, nil)
		wpath := filepath.Join(t.TempDir(), "wallet.json")
		saveWallet(wpath, &Wallet{})

		var fits bool
		if r := panicOf(func() { fits, _, _, _ = installHeadroom(g, front, tc.name, pass, wpath, 8<<30, nil) }); r != nil {
			t.Errorf("%s cut: installHeadroom panicked (%v) -- it must fail open", tc.label, r)
			continue
		}
		if !fits {
			t.Errorf("%s cut: installHeadroom answered fits=false from a footprint it could not read -- it must "+
				"fail open and let the lease decide", tc.label)
		}
	}
}

// NWP-20270108-22: a manifest the walk skips makes the export index SHORT. The walk still skips it, because a renewal
// must lease what is left, but buildExportManifest now refuses when it is a live head's, and counts it when it is a
// kept snapshot's.

const fpShortPass = "horse battery staple correct"

// fpShortHide fronts a newHTTPStore that answers 404 for every blob in gone, as a store that lost them does.
func fpShortHide(t *testing.T, inner string, gone ...string) string {
	t.Helper()
	u, err := url.Parse(inner)
	if err != nil {
		t.Fatal(err)
	}
	hidden := map[string]bool{}
	for _, h := range gone {
		hidden["/blob/"+h] = true
	}
	proxy := httputil.NewSingleHostReverseProxy(u)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if hidden[r.URL.Path] {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		proxy.ServeHTTP(w, r)
	}))
	t.Cleanup(srv.Close)
	return srv.URL
}

// fpShortExport builds the export index and fails the test if the walk panics.
func fpShortExport(t *testing.T, base, name string) (m *ExportManifest, err error) {
	t.Helper()
	if r := panicOf(func() { m, err = buildExportManifest(base, name, fpShortPass, nil, nil) }); r != nil {
		t.Fatalf("buildExportManifest panicked: %v", r)
	}
	return m, err
}

// fpShortWantRefused requires the refusal, with a count of one live manifest and no profile name in its text.
func fpShortWantRefused(t *testing.T, what string, m *ExportManifest, err error, name string) {
	t.Helper()
	if m != nil || !errors.Is(err, errExportShort) {
		t.Fatalf("%s: buildExportManifest gave index=%v err=%v -- want no index and errExportShort, because the copy "+
			"made from that index would pass its own verify", what, m != nil, err)
	}
	if want := "1 " + errExportShort.Error(); err.Error() != want {
		t.Errorf("%s: the refusal of %s says %q, want exactly %q", what, name, err, want)
	}
}

// fpShortWantWhole requires an index with no kept version unread, and returns its blob keys.
func fpShortWantWhole(t *testing.T, base, name string) map[string]bool {
	t.Helper()
	m, err := fpShortExport(t, base, name)
	if err != nil || m.KeptUnread != 0 {
		t.Fatalf("the untouched store: index=%+v err=%v -- want a whole index, or the case below proves nothing", m, err)
	}
	return fpShortBlobs(m)
}

func fpShortBlobs(m *ExportManifest) map[string]bool {
	keys := map[string]bool{}
	for _, b := range m.Blobs {
		keys[b.Key] = true
	}
	return keys
}

// fpShortCDC is the plaintext of a CDC manifest.
func fpShortCDC(t *testing.T, m chunkManifest) []byte {
	t.Helper()
	js, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	return append(append([]byte{}, cdcMagic...), js...)
}

// fpShortScopeVault publishes a vault head for scoped whose live manifest is pt, sealed, and returns the manifest's hash.
func fpShortScopeVault(t *testing.T, base, scoped string, pt []byte) string {
	t.Helper()
	key := deriveKey(scoped, fpShortPass)
	mh := postBlob(base, seal(key, pt))
	head := postBlob(base, serializeVault(buildScopeVault(key, scoped, fpShortPass, mh)))
	putRef(base, profileRefV2(scoped, fpShortPass), head)
	return mh
}

// fpShortBare seals name and its #de scope, and returns the store, the bare live manifest and the whole footprint.
func fpShortBare(t *testing.T, name string) (base, manifest string, whole map[string]int64) {
	t.Helper()
	base = newHTTPStore(t)
	fpTransportSeal(t, base, name, fpShortPass, name, true)
	fpTransportSeal(t, base, name+"#de", fpShortPass, name+" de", false)
	whole, measured := profileFootprint(base, name, fpShortPass, nil)
	if !measured {
		t.Fatal("the untouched profile is not measured")
	}
	return base, fpTransportVault(t, base, name, fpShortPass).Manifest, whole
}

// fpShortWantSkipped requires the plain footprint over a store without the bare live manifest to stay measured and to
// keep the bare head and every key of the #de scope. It returns that footprint.
func fpShortWantSkipped(t *testing.T, base, name, manifest string) map[string]int64 {
	t.Helper()
	var refs map[string]int64
	var measured bool
	if r := panicOf(func() { refs, measured = profileFootprint(base, name, fpShortPass, nil) }); r != nil || !measured {
		t.Fatalf("profileFootprint without the live manifest: recover()=%v measured=%v -- it must still skip it", r, measured)
	}
	if _, ok := refs["blob/"+manifest]; ok {
		t.Error("the footprint lists the manifest the store does not hold -- the case proves nothing")
	}
	hk := headKey(base, name, fpShortPass)
	want := []string{"ref/" + hk, "blob/" + getRef(base, hk)}
	de := map[string]int64{}
	scopeFootprint(base, name+"#de", fpShortPass, nil, de)
	if len(de) < 3 {
		t.Fatalf("the #de scope has %d keys -- the fixture sealed nothing there", len(de))
	}
	for k := range de {
		want = append(want, k)
	}
	for _, k := range want {
		if _, ok := refs[k]; !ok {
			t.Errorf("the footprint lost %s with the live manifest", k)
		}
	}
	return refs
}

// The bare head's live manifest is absent: the export refuses, and the plain footprint skips it as before.
func TestFootprintTransport_ShortBare(t *testing.T) {
	const name = "fpshortbare"
	base, manifest, _ := fpShortBare(t, name)
	fpShortWantWhole(t, base, name)
	front := fpShortHide(t, base, manifest)
	m, err := fpShortExport(t, front, name)
	fpShortWantRefused(t, "the bare live manifest absent", m, err, name)
	fpShortWantSkipped(t, front, name, manifest)
}

// A #media head that is a vault, with its manifest absent.
func TestFootprintTransport_ShortScope(t *testing.T) {
	base := newHTTPStore(t)
	const name = "fpshortscope"
	fpTransportSeal(t, base, name, fpShortPass, name, true)
	c := postBlob(base, []byte("a media chunk of fpshortscope"))
	mh := fpShortScopeVault(t, base, name+"#media", fpShortCDC(t, chunkManifest{Version: 1, Chunks: []string{c}, Sizes: []int64{29}}))
	if keys := fpShortWantWhole(t, base, name); !keys["blob/"+mh] || !keys["blob/"+c] {
		t.Fatal("the untouched index lacks the #media manifest or its chunk")
	}
	m, err := fpShortExport(t, fpShortHide(t, base, mh), name)
	fpShortWantRefused(t, "the #media manifest absent", m, err, name)
}

// A live manifest that arrives but is no use: it does not unseal, or its JSON does not parse.
func TestFootprintTransport_ShortDamaged(t *testing.T) {
	t.Run("does not unseal", func(t *testing.T) {
		const name = "fpshortdamaged1"
		base, manifest, _ := fpShortBare(t, name)
		fpShortWantWhole(t, base, name)
		m, err := fpShortExport(t, faultyStore(t, base, nil, map[string]bool{manifest: true}), name)
		fpShortWantRefused(t, "the live manifest does not unseal", m, err, name)
	})
	t.Run("does not parse", func(t *testing.T) {
		base := newHTTPStore(t)
		const name = "fpshortdamaged2"
		fpTransportSeal(t, base, name, fpShortPass, name, true)
		fpShortWantWhole(t, base, name)
		fpShortScopeVault(t, base, name+"#de", append(append([]byte{}, cdcMagic...), `{"v":1,"chunks":[`...))
		m, err := fpShortExport(t, base, name)
		fpShortWantRefused(t, "the live manifest's JSON is broken", m, err, name)
	})
}

// A legacy scope head (the blob IS the sealed manifest) that does not open.
func TestFootprintTransport_ShortLegacy(t *testing.T) {
	base := newHTTPStore(t)
	const name = "fpshortlegacy"
	fpTransportSeal(t, base, name, fpShortPass, name, true)
	fpShortWantWhole(t, base, name)
	pt := fpShortCDC(t, chunkManifest{Version: 1, Chunks: []string{strings.Repeat("a", 64)}, Sizes: []int64{1}})
	head := postBlob(base, seal(deriveKey(name+"#de", "another passphrase"), pt))
	putRef(base, profileRefV2(name+"#de", fpShortPass), head)
	m, err := fpShortExport(t, base, name)
	fpShortWantRefused(t, "a legacy head that does not open", m, err, name)
}

// A manifest without Sizes: the walk reads each chunk for its size, and the second one is absent.
func TestFootprintTransport_ShortSizes(t *testing.T) {
	base := newHTTPStore(t)
	const name = "fpshortsizes"
	fpTransportSeal(t, base, name, fpShortPass, name, true)
	c1 := postBlob(base, []byte("chunk one of fpshortsizes"))
	c2 := postBlob(base, []byte("chunk two of fpshortsizes"))
	fpShortScopeVault(t, base, name+"#de", fpShortCDC(t, chunkManifest{Version: 1, Chunks: []string{c1, c2}}))
	if keys := fpShortWantWhole(t, base, name); !keys["blob/"+c1] || !keys["blob/"+c2] {
		t.Fatal("the untouched index lacks a chunk of the manifest without Sizes")
	}
	m, err := fpShortExport(t, fpShortHide(t, base, c2), name)
	fpShortWantRefused(t, "a chunk-size read that fails part-way", m, err, name)
}

// A profile in its creation state: its manifest is a whole tar, which names only itself, so nothing is missing.
func TestFootprintTransport_ShortWholeTar(t *testing.T) {
	base := newHTTPStore(t)
	const name = "fpshorttar"
	createVault(base, name, fpShortPass)
	v := fpTransportVault(t, base, name, fpShortPass)
	dk, mb, ok := resolveKey(base, name, fpShortPass)
	if !ok || bytes.HasPrefix(unseal(dk, mb), cdcMagic) {
		t.Fatal("a profile in its creation state has no whole-tar manifest -- the case proves nothing")
	}
	if !fpShortWantWhole(t, base, name)["blob/"+v.Manifest] {
		t.Error("the index lacks the whole-tar manifest")
	}
}

// A kept snapshot's manifest is absent: counted, never a refusal, and the count is not in the file.
func TestFootprintTransport_ShortKept(t *testing.T) {
	base := newHTTPStore(t)
	const name = "fpshortkept"
	fpTransportSeal(t, base, name, fpShortPass, "first", true)
	fpTransportSeal(t, base, name, fpShortPass, "second", false)
	v := fpTransportVault(t, base, name, fpShortPass)
	if len(v.History) == 0 || v.History[0].Manifest == "" || v.History[0].Manifest == v.Manifest {
		t.Fatalf("the second push left no distinct retained snapshot (history %d) -- the test proves nothing", len(v.History))
	}
	kept := v.History[0].Manifest
	fpShortWantWhole(t, base, name)
	dk, mb, ok := resolveKey(base, name, fpShortPass)
	if !ok {
		t.Fatal("resolveKey failed after the push")
	}
	live := map[string]int64{}
	if !addCDCChunks(base, unseal(dk, mb), live) || len(live) == 0 {
		t.Fatal("the live manifest names no chunk")
	}

	m, err := fpShortExport(t, fpShortHide(t, base, kept), name)
	if err != nil {
		t.Fatalf("one absent kept version refused the export: %v -- the profile could never be copied", err)
	}
	if m.KeptUnread != 1 {
		t.Errorf("KeptUnread = %d, want 1", m.KeptUnread)
	}
	keys := fpShortBlobs(m)
	if keys["blob/"+kept] {
		t.Error("the index lists the kept manifest the store does not hold, so no copy of it could verify")
	}
	live["blob/"+v.Manifest] = 0
	for k := range live {
		if !keys[k] {
			t.Errorf("the live object %s is missing from the index", k)
		}
	}
	js, err := m.encode()
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(js, &fields); err != nil {
		t.Fatal(err)
	}
	if len(fields) != 3 || fields["version"] == nil || fields["blobs"] == nil || fields["refs"] == nil {
		t.Errorf("the encoded index has %d fields, want version, blobs and refs only: %s", len(fields), js)
	}

	// With the live manifest absent too, the live one refuses and the kept one is not in its count.
	m, err = fpShortExport(t, fpShortHide(t, base, kept, v.Manifest), name)
	fpShortWantRefused(t, "a live and a kept manifest absent", m, err, name)
}

// Bare again, read through a named store (one of a move's stores).
func TestFootprintTransport_ShortNamed(t *testing.T) {
	const name = "fpshortnamed"
	_, objs := namedSealed(t, name)
	v, ok := parseVault(objs["blob/"+strings.TrimSpace(string(objs["ref/"+profileRefV2(name, namedPass)]))])
	if !ok || v.Manifest == "" || objs["blob/"+v.Manifest] == nil {
		t.Fatal("the fixture's bare head is not a vault with a stored manifest")
	}
	delete(objs, "blob/"+v.Manifest)
	_, dst, process, r, _ := twoStores(t, objs, nil)
	base := openName(t, r)

	var m *ExportManifest
	var err error
	if perr := recovered(func() { m, err = buildExportManifest(base, name, namedPass, nil, nil) }); perr != nil {
		t.Fatalf("buildExportManifest panicked: %v", perr)
	}
	fpShortWantRefused(t, "the bare live manifest absent at a named store", m, err, name)

	var refs map[string]int64
	var measured bool
	if perr := recovered(func() { refs, measured = profileFootprint(base, name, namedPass, nil) }); perr != nil || !measured {
		t.Fatalf("profileFootprint at the named store: %v, measured=%v", perr, measured)
	}
	for _, scope := range []string{name, name + "#de"} {
		if _, ok := refs["ref/"+profileRefV2(scope, namedPass)]; !ok {
			t.Error("the footprint at the named store lost a head")
		}
	}
	dst.wantSilent(t, "destination")
	process.wantSilent(t, "process's")
}

// The renewal over the store that refuses the export still leases everything the store holds.
func TestFootprintTransport_ShortRenewal(t *testing.T) {
	g := newRentGateway(t)
	const name = "fpshortrenewal"
	base, manifest, whole := fpShortBare(t, name)
	front := fpShortHide(t, base, manifest)
	m, err := fpShortExport(t, front, name)
	fpShortWantRefused(t, "the bare live manifest absent", m, err, name)
	rest := fpShortWantSkipped(t, front, name, manifest)
	if len(rest) >= len(whole) {
		t.Fatalf("%d keys without the manifest, %d with it -- nothing was skipped", len(rest), len(whole))
	}

	wpath := filepath.Join(t.TempDir(), "wallet.json")
	provenWallet(t, wpath)
	if err := saveWallet(wpath, &Wallet{}); err != nil {
		t.Fatal(err)
	}
	freeRenewedThrough = map[string]int64{}
	t.Cleanup(func() { freeRenewedThrough = map[string]int64{} })
	if r := panicOf(func() {
		_, _, err = payRent(newGatewayClient(g.srv.URL, gwDefault), front, name, fpShortPass, wpath, nil)
	}); r != nil || err != nil {
		t.Fatalf("payRent with one live manifest absent: recover()=%v err=%v -- it must renew the rest", r, err)
	}
	leased := map[string]bool{}
	for _, batch := range g.leased {
		for k := range batch {
			leased[k] = true
		}
	}
	for k := range rest {
		if !leased[k] {
			t.Errorf("the renewal did not lease %s", k)
		}
	}
	if leased["blob/"+manifest] {
		t.Error("the renewal leased the manifest the store does not hold")
	}
}
