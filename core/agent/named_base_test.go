package main

import (
	"bytes"
	"errors"
	"fmt"
	"net/http"
	"reflect"
	"strings"
	"testing"
	"time"
)

// openName names r for the test and closes the name when the test ends.
func openName(t *testing.T, r storeReader) string {
	t.Helper()
	base, forget := nameStore(r)
	t.Cleanup(forget)
	return base
}

// namedLeaves calls each of the seven leaf readers with base. The two ref readers and the two blob readers that return
// bytes put them in the answer, the others their number or bool.
var namedLeaves = []struct {
	name string
	read func(base, ref, blob string) string
}{
	{"getRefBytes", func(base, ref, _ string) string { b, ok := getRefBytes(base, ref); return fmt.Sprintf("%q %v", b, ok) }},
	{"getRefBytesStrict", func(base, ref, _ string) string {
		b, ok := getRefBytesStrict(base, ref)
		return fmt.Sprintf("%q %v", b, ok)
	}},
	{"refExists", func(base, ref, _ string) string { return fmt.Sprint(refExists(base, ref)) }},
	{"getBlob", func(base, _, blob string) string { return fmt.Sprintf("%q", getBlob(base, blob)) }},
	{"getBlobSoft", func(base, _, blob string) string {
		b, ok := getBlobSoft(base, blob)
		return fmt.Sprintf("%q %v", b, ok)
	}},
	{"blobPresent", func(base, _, blob string) string { return fmt.Sprint(blobPresent(base, blob)) }},
	{"blobSize", func(base, _, blob string) string { return fmt.Sprint(blobSize(base, blob)) }},
}

func TestNamedBase_EachReaderAsksItsOwnStore(t *testing.T) {
	const ref, blob = "named-each", "named-each-blob"
	const onlyRef, onlyBlob = "named-source-only", "named-source-only-blob" // what the source holds and the destination lacks
	srcRef, srcBlob := " the source's ref\n", "the source's blob"
	dstRef, dstBlob := " destination ref\n", "a blob of the destination"
	src, dst, process, r, w := twoStores(t,
		map[string][]byte{"ref/" + ref: []byte(srcRef), "blob/" + blob: []byte(srcBlob),
			"ref/" + onlyRef: []byte("x"), "blob/" + onlyBlob: []byte("x")},
		map[string][]byte{"ref/" + ref: []byte(dstRef), "blob/" + blob: []byte(dstBlob)})
	sb, db := openName(t, r), openName(t, w.storeReader)
	if sb == db {
		t.Fatalf("two stores share the name %s", sb)
	}

	want := func(ref, blob string) map[string]string {
		return map[string]string{
			"getRefBytes": fmt.Sprintf("%q true", ref), "getRefBytesStrict": fmt.Sprintf("%q true", ref), "refExists": "true",
			"getBlob": fmt.Sprintf("%q", blob), "getBlobSoft": fmt.Sprintf("%q true", blob), "blobPresent": "true",
			"blobSize": fmt.Sprint(len(blob)),
		}
	}
	for _, s := range []struct {
		who, base  string
		own, other *twoStoreFake
		want       map[string]string
	}{
		{"source", sb, src, dst, want(srcRef, srcBlob)},
		{"destination", db, dst, src, want(dstRef, dstBlob)},
	} {
		for _, l := range namedLeaves {
			own, other := len(s.own.requests()), len(s.other.requests())
			var got string
			if err := recovered(func() { got = l.read(s.base, ref, blob) }); err != nil {
				t.Errorf("%s at the %s failed: %v", l.name, s.who, err)
			} else if got != s.want[l.name] {
				t.Errorf("%s at the %s = %s, want %s", l.name, s.who, got, s.want[l.name])
			}
			if len(s.own.requests()) == own {
				t.Errorf("%s never asked the %s", l.name, s.who)
			}
			if len(s.other.requests()) != other {
				t.Errorf("%s at the %s asked the move's other store", l.name, s.who)
			}
		}
		var got string
		if err := recovered(func() { got = getRef(s.base, ref) }); err != nil {
			t.Errorf("getRef at the %s failed: %v", s.who, err)
		} else if w := strings.TrimSpace(map[string]string{sb: srcRef, db: dstRef}[s.base]); got != w {
			t.Errorf("getRef at the %s = %q, want %q", s.who, got, w)
		}
	}

	// What only the source holds is absent at the destination, and an absent blob still fails getBlob.
	if err := recovered(func() {
		if !refExists(sb, onlyRef) || refExists(db, onlyRef) || !blobPresent(sb, onlyBlob) || blobPresent(db, onlyBlob) {
			t.Error("a source-only object is not present at the source and absent at the destination")
		}
		if _, ok := getBlobSoft(db, onlyBlob); ok {
			t.Error("getBlobSoft found a source-only blob at the destination")
		}
	}); err != nil {
		t.Errorf("presence reads failed: %v", err)
	}
	if err := recovered(func() { getBlob(db, onlyBlob) }); err == nil || !strings.Contains(err.Error(), "blob not found") {
		t.Errorf("getBlob of an absent blob = %v, want blob not found", err)
	}

	// A size probe the store refuses costs a full read at the same store, as in cap mode.
	src.mu.Lock()
	next := src.getNo + 1
	src.refuse = func(_ string, n int) bool { return n == next }
	src.mu.Unlock()
	var size int64
	if err := recovered(func() { size = blobSize(sb, blob) }); err != nil || size != int64(len(srcBlob)) {
		t.Errorf("blobSize after a refused probe = %d, %v, want %d", size, err, len(srcBlob))
	}
	process.wantSilent(t, "process's")
}

const namedPass = "named base passphrase"

// namedSealed seals profile (bare and #de) into a plain HTTP store and returns its export manifest together with every
// object that names, by store key. Call it BEFORE twoStores, which sets GATEWAY_URL: the plain store is read without one.
func namedSealed(t *testing.T, profile string) (*ExportManifest, map[string][]byte) {
	t.Helper()
	t.Setenv("GATEWAY_URL", "")
	t.Setenv("S3_ACCESS_KEY", "")
	t.Setenv("NOWHERE_STATE", t.TempDir())
	plain := newHTTPStore(t)
	if createVault(plain, profile, namedPass) == "" {
		t.Fatal("createVault returned no recovery code")
	}
	for _, scope := range []string{profile, profile + "#de"} {
		pushProfile(plain, scope, namedPass, fpRefusedSealDir(t, "the data of "+scope))
		pushFenceSeq, pushFenceSampled = 0, false // see sealDEInSession
	}
	m, err := buildExportManifest(plain, profile, namedPass, nil, nil)
	if err != nil {
		t.Fatalf("the manifest at the plain store: %v", err)
	}
	objs := map[string][]byte{}
	for _, r := range m.Refs {
		b, ok := getRefBytes(plain, strings.TrimPrefix(r.Key, "ref/"))
		if !ok {
			t.Fatalf("%s is not in the plain store", r.Key)
		}
		objs[r.Key] = b
	}
	for _, b := range m.Blobs {
		objs[b.Key] = getBlob(plain, strings.TrimPrefix(b.Key, "blob/"))
	}
	for _, scope := range []string{profile, profile + "#de"} {
		if _, ok := objs["ref/"+profileRefV2(scope, namedPass)]; !ok {
			t.Fatal("the fixture's manifest lacks the bare or the #de head")
		}
	}
	return m, objs
}

func TestNamedBase_ManifestOfTheSource(t *testing.T) {
	const profile = "named-manifest"
	want, objs := namedSealed(t, profile)
	_, dst, process, r, w := twoStores(t, objs, nil)
	base := openName(t, r)
	openName(t, w.storeReader)
	var got *ExportManifest
	var err error
	if perr := recovered(func() { got, err = buildExportManifest(base, profile, namedPass, nil, nil) }); perr != nil || err != nil {
		t.Fatalf("the manifest through the source's name: %v, %v", perr, err)
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("the manifest through the source's name = %+v, want %+v", got, want)
	}
	dst.wantSilent(t, "destination")
	process.wantSilent(t, "process's")
}

func TestNamedBase_PreflightAndVerifyReadTheDestination(t *testing.T) {
	const profile = "named-preflight"
	m, objs := namedSealed(t, profile)
	src, dst, process, r, w := twoStores(t, nil, nil)
	openName(t, r)
	base := openName(t, w.storeReader)
	set := func(change func(o map[string][]byte)) { // the destination: a full copy, then change
		dst.mu.Lock()
		defer dst.mu.Unlock()
		dst.objs = map[string][]byte{}
		for k, v := range objs {
			dst.objs[k] = v
		}
		change(dst.objs)
	}
	preflight := func() (rep *PreflightReport) {
		t.Helper()
		if err := recovered(func() { rep = preflightRestore(base, m) }); err != nil {
			t.Fatalf("preflight: %v", err)
		}
		return rep
	}
	verify := func(deep bool) (rep *VerifyReport) {
		t.Helper()
		if err := recovered(func() { rep = verifyExportManifest(base, m, deep) }); err != nil {
			t.Fatalf("verify: %v", err)
		}
		return rep
	}
	allIn := func(rep *PreflightReport, state string) {
		t.Helper()
		if len(rep.Verdicts) != len(m.Refs) {
			t.Errorf("%d verdicts for %d refs", len(rep.Verdicts), len(m.Refs))
		}
		for _, v := range rep.Verdicts {
			if v.State != state {
				t.Errorf("%s is %q, want %q", v.Key, v.State, state)
			}
		}
	}

	// Empty.
	rep := preflight()
	allIn(rep, "absent")
	if !rep.Safe() {
		t.Error("an empty destination is not safe")
	}
	if verify(false).ok() {
		t.Error("an empty destination verified")
	}

	// A full copy.
	set(func(map[string][]byte) {})
	rep = preflight()
	allIn(rep, "same")
	if !rep.Safe() {
		t.Error("a full copy is not safe")
	}
	for _, deep := range []bool{false, true} {
		if v := verify(deep); !v.ok() || v.CheckedBlobs != len(m.Blobs) || v.CheckedRefs != len(m.Refs) {
			t.Errorf("a full copy (deep=%v): %s", deep, v.summary())
		}
	}

	// One blob missing.
	gone := m.Blobs[0].Key
	set(func(o map[string][]byte) { delete(o, gone) })
	for _, deep := range []bool{false, true} {
		if v := verify(deep); v.ok() || !reflect.DeepEqual(v.MissingBlobs, []string{gone}) {
			t.Errorf("one blob missing (deep=%v): missing %q, want %q", deep, v.MissingBlobs, gone)
		}
	}

	// One head different: the bare head's ref holds the #de head. The export's own head blob is still at the destination,
	// so its version can only have been read there.
	bare, de := "ref/"+profileRefV2(profile, namedPass), "ref/"+profileRefV2(profile+"#de", namedPass)
	set(func(o map[string][]byte) { o[bare] = objs[de] })
	rep = preflight()
	if rep.Safe() || rep.Blocking != 1 {
		t.Errorf("one head different: Blocking = %d, want 1", rep.Blocking)
	}
	for _, v := range rep.Verdicts {
		if v.Key == bare && (v.State != "differs" || v.SrcVersion == 0) {
			t.Errorf("the differing head's verdict: %+v, want differs with the export's version read", v)
		}
	}
	if v := verify(false); !reflect.DeepEqual(v.WrongRefs, []string{bare}) {
		t.Errorf("one head different: verify's wrong refs = %q", v.WrongRefs)
	}

	// Every object GET refused.
	set(func(map[string][]byte) {})
	dst.mu.Lock()
	dst.refuse = func(method string, _ int) bool { return method == http.MethodGet }
	dst.mu.Unlock()
	rep = preflight()
	allIn(rep, "unreadable")
	if rep.Safe() {
		t.Error("a destination that answers 403 to every read is safe")
	}
	for _, deep := range []bool{false, true} {
		if verify(deep).ok() {
			t.Errorf("a destination that answers 403 to every read verified (deep=%v)", deep)
		}
	}
	src.wantSilent(t, "source")
	process.wantSilent(t, "process's")
}

func TestNamedBase_ForgottenNameFails(t *testing.T) {
	const ref, blob = "named-forgotten", "named-forgotten-blob"
	objs := map[string][]byte{"ref/" + ref: []byte("a"), "blob/" + blob: []byte("b")}
	src, dst, process, r, w := twoStores(t, objs, objs)
	openName(t, w.storeReader) // another open name must not answer for it
	base, forget := nameStore(r)
	forget()
	forget() // a second call changes nothing
	for _, b := range []string{base, namedStorePrefix + "never-opened"} {
		for _, l := range namedLeaves {
			var got string
			err := recovered(func() { got = l.read(b, ref, blob) })
			if !errors.Is(err, errStoreUnreachable) {
				t.Errorf("%s through %s = %s, %v, want errStoreUnreachable", l.name, b, got, err)
			}
		}
	}
	src.wantSilent(t, "source")
	dst.wantSilent(t, "destination")
	process.wantSilent(t, "process's")
}

// dropRecorder is a capSource that records every invalidate and passes it on.
type dropRecorder struct {
	capSource
	drops []string
}

func (d *dropRecorder) invalidate(key string) {
	d.drops = append(d.drops, key)
	d.capSource.invalidate(key)
}

func TestNamedBase_DamagedHeadBlobDropsItsOwnCap(t *testing.T) {
	head := strings.Repeat("ab", 32)
	key := "blob/" + head
	src, dst, process, r, _ := twoStores(t, map[string][]byte{key: []byte("not the bytes its name is the hash of")}, nil)
	rec := &dropRecorder{capSource: r.src}
	base := openName(t, storeReader{src: rec})
	capReadMu.Lock()
	capReadCache[key] = capEntry{url: "http://127.0.0.1/unused", exp: time.Now().Add(time.Hour)}
	capReadMu.Unlock()

	if err := recovered(func() { getHeadBlob(base, head) }); err == nil || !strings.Contains(err.Error(), "corrupt head blob") {
		t.Errorf("getHeadBlob of a damaged head = %v, want corrupt head blob", err)
	}
	if n := src.count("GET /obj"); n != 3 {
		t.Errorf("the source saw %d reads, want 3", n)
	}
	if want := []string{key, key}; !reflect.DeepEqual(rec.drops, want) {
		t.Errorf("the named store was told to drop %q, want %q", rec.drops, want)
	}
	capReadMu.Lock()
	_, kept := capReadCache[key]
	capReadMu.Unlock()
	if !kept {
		t.Error("a named store's damaged head dropped the process's cap under the same key")
	}
	dst.wantSilent(t, "destination")
	process.wantSilent(t, "process's")
}

func TestNamedBase_NoWriteThroughAName(t *testing.T) {
	const ref = "named-no-write"
	held := []byte("held before")
	src, dst, process, r, w := twoStores(t, map[string][]byte{"ref/" + ref: held}, map[string][]byte{"ref/" + ref: held})
	pushFenceSeq, pushFenceSampled = 0, false // a fence another test sampled would refuse putRef before it writes
	for _, base := range []string{openName(t, r), openName(t, w.storeReader)} {
		for name, write := range map[string]func() error{
			"postBlob": func() error { postBlob(base, []byte("a chunk")); return nil },
			"putRef":   func() error { putRef(base, ref, "a head"); return nil },
			"delRef":   func() error { return delRef(base, ref, "named-writer", nil) },
		} {
			var werr error
			if err := recovered(func() { werr = write() }); err == nil && werr == nil {
				t.Errorf("%s through %s did not fail", name, base)
			}
		}
	}
	for who, f := range map[string]*twoStoreFake{"source": src, "destination": dst, "process's": process} {
		for _, e := range f.requests() {
			if strings.HasPrefix(e, "PUT ") || e == "POST /cap" {
				t.Errorf("the %s gateway logged %q", who, e)
			}
		}
	}
	for _, f := range []*twoStoreFake{src, dst} {
		if b, _ := f.object("ref/" + ref); !bytes.Equal(b, held) {
			t.Errorf("the ref now holds %q, want it unchanged", b)
		}
	}
}
