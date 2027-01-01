package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"os"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
)

// NWP-20270108-09: the scope restore's head read and the strict and the soft read of the stored wallet open a raw-head
// envelope (docs/rotating-head-names-design.md section 12.2). A refused envelope stops the read: it is never an absent
// scope, and no phone may replace a #wallet one. Every test has its own profile name, because the blob and content
// caches are keyed by a profile's key.

const herPass = "head-envelope-read-pass"

// herEnv puts the test in direct mode with an empty head-blob cache.
func herEnv(t *testing.T) {
	t.Helper()
	t.Setenv("GATEWAY_URL", "")
	t.Setenv("S3_ACCESS_KEY", "")
	t.Setenv("NOWHERE_STATE", t.TempDir())
}

// herSeal is the envelope of scoped's head that names manifest, made under key.
func herSeal(t *testing.T, key []byte, scoped, manifest string) []byte {
	t.Helper()
	b, err := sealHeadEnvelope(key, scoped, manifest, nil)
	if err != nil {
		t.Fatalf("sealHeadEnvelope(%q): %v", scoped, err)
	}
	return b
}

// herPlant stores blob under its own hash and points scoped's head at it.
func herPlant(base, scoped, pass string, blob []byte) string {
	e := postBlob(base, blob)
	putRef(base, profileRefV2(scoped, pass), e)
	return e
}

// herAltered is env with one byte changed after the 8 of the magic.
func herAltered(env []byte) []byte {
	b := append([]byte{}, env...)
	b[len(headEnvelopeMagic)+20] ^= 1
	return b
}

// herNoBlob is the hash of a blob that no test stores.
func herNoBlob() string {
	h := sha256.Sum256([]byte("head-envelope-read: never stored"))
	return hex.EncodeToString(h[:])
}

type herRead struct {
	key, manifest []byte
	head          string
	ok            bool
	stop          error // the recovered fail(), nil when the read returned
}

func herResolve(base, name, pass string) (r herRead) {
	defer func() {
		if p := recover(); p != nil {
			r = herRead{stop: panicAsErr(p)}
		}
	}()
	r.key, r.manifest, r.head, r.ok = resolveKeyHeadSEWith(base, name, pass, nil, nil)
	return r
}

// herScope posts a raw #media manifest and points the head at it.
func herScope(base, scoped string) (key, raw []byte, h string) {
	key = deriveKey(scoped, herPass)
	raw = seal(key, []byte(`{"scope":"head-envelope-read"}`))
	return key, raw, herPlant(base, scoped, herPass, raw)
}

func TestHeadEnvelopeRead_Media(t *testing.T) {
	herEnv(t)
	base := newHTTPStore(t)
	const scoped = "her-media#media"
	key, raw, h := herScope(base, scoped)
	want := herResolve(base, scoped, herPass)
	if want.stop != nil || !want.ok || want.head != h || !bytes.Equal(want.manifest, raw) {
		t.Fatalf("the raw head: ok=%v head=%q stop=%v, want the raw manifest at %q", want.ok, want.head, want.stop, h)
	}
	e := herPlant(base, scoped, herPass, herSeal(t, key, scoped, h))
	got := herResolve(base, scoped, herPass)
	if got.stop != nil || !got.ok {
		t.Fatalf("a good envelope: ok=%v stop=%v, want a read", got.ok, got.stop)
	}
	if !bytes.Equal(got.key, want.key) || !bytes.Equal(got.manifest, want.manifest) {
		t.Error("the envelope did not give the raw head's key and manifest bytes")
	}
	if got.head != e || got.head == h {
		t.Errorf("the returned head is %q, want the ref's value %q and not the inner hash %q", got.head, e, h)
	}
}

func TestHeadEnvelopeRead_RawUnchanged(t *testing.T) {
	herEnv(t)
	base, refReads, blobReads := countingStore(t)
	const scoped = "her-raw#media"
	key, raw, h := herScope(base, scoped)
	r0, b0 := *refReads, *blobReads
	got := herResolve(base, scoped, herPass)
	if got.stop != nil || !got.ok || got.head != h || !bytes.Equal(got.key, key) || !bytes.Equal(got.manifest, raw) {
		t.Fatalf("a raw head: ok=%v head=%q stop=%v, want its own bytes at %q", got.ok, got.head, got.stop, h)
	}
	// Measured on main at 89adc1199, before the envelope branch.
	if refs, blobs := *refReads-r0, *blobReads-b0; refs != 2 || blobs != 1 {
		t.Errorf("a raw head took %d ref and %d blob reads, want main's 2 and 1", refs, blobs)
	}
}

func TestHeadEnvelopeRead_MediaRefused(t *testing.T) {
	herEnv(t)
	base := newHTTPStore(t)
	const scoped = "her-refused#media"
	key, _, h := herScope(base, scoped)
	for _, c := range []struct {
		what string
		blob []byte
	}{
		{"one byte altered", herAltered(herSeal(t, key, scoped, h))},
		{"the envelope of another scope", herSeal(t, key, "her-refused#apps", h)},
		{"made under another key", herSeal(t, deriveKey("her-refused-other#media", herPass), scoped, h)},
		{"the inner blob missing", herSeal(t, key, scoped, herNoBlob())},
	} {
		herPlant(base, scoped, herPass, c.blob)
		got := herResolve(base, scoped, herPass)
		if got.stop == nil {
			t.Errorf("%s: returned ok=%v head=%q, want a stop with an error", c.what, got.ok, got.head)
		} else if strings.Contains(got.stop.Error(), "her-refused") {
			t.Errorf("%s: the error names the profile: %v", c.what, got.stop)
		}
	}
}

func TestHeadEnvelopeRead_BareRefused(t *testing.T) {
	herEnv(t)
	base := newHTTPStore(t)
	const hashed, plain, scopedOfPlain = "her-a#b", "her-plain", "her-plain#media"
	h := postBlob(base, seal(deriveKey(hashed, herPass), []byte("{}")))
	herPlant(base, hashed, herPass, herSeal(t, deriveKey(hashed, herPass), hashed, h))
	herPlant(base, plain, herPass, herSeal(t, deriveKey(plain, herPass), scopedOfPlain, h))
	for _, name := range []string{hashed, plain} {
		got := herResolve(base, name, herPass)
		if got.stop == nil {
			t.Errorf("an envelope at the bare head of %q: returned ok=%v, want a stop with an error", name, got.ok)
		} else if strings.Contains(got.stop.Error(), name) {
			t.Errorf("the error names the profile: %v", got.stop)
		}
	}
}

func TestHeadEnvelopeRead_WalletStrict(t *testing.T) {
	f := walletRepairSetup(t, "her-wstrict")
	w0, pt0, err := readStoredWalletStrict(f.px.URL, f.name, f.pass, f.dk)
	if err != nil || w0 == nil || len(w0.BlindTokens) != 10 {
		t.Fatalf("the raw head: %+v, %v", w0, err)
	}
	scoped := f.name + "#wallet"
	herPlant(f.px.URL, scoped, f.pass, herSeal(t, f.dk, scoped, f.head))
	w, pt, err := readStoredWalletStrict(f.px.URL, f.name, f.pass, f.dk)
	if err != nil {
		t.Fatalf("a good envelope: %v", err)
	}
	if !reflect.DeepEqual(w, w0) || !bytes.Equal(pt, pt0) {
		t.Errorf("a good envelope gave %+v (%d bytes), want the raw head's %+v (%d bytes)", w, len(pt), w0, len(pt0))
	}
}

// herRefusedWallets are the three refused envelopes of name's wallet head: they name h, a wallet that opens under dk.
func herRefusedWallets(t *testing.T, name string, dk []byte, h string) map[string][]byte {
	t.Helper()
	scoped := name + "#wallet"
	return map[string][]byte{
		"altered":     herAltered(herSeal(t, dk, scoped, h)),
		"other scope": herSeal(t, dk, name+"#media", h),
		"other key":   herSeal(t, deriveKey(name+"-other#wallet", herPass), scoped, h),
	}
}

func TestHeadEnvelopeRead_WalletRefused(t *testing.T) {
	f := walletRepairSetup(t, "her-wrefused")
	for what, blob := range herRefusedWallets(t, f.name, f.dk, f.head) {
		e := herPlant(f.px.URL, f.name+"#wallet", f.pass, blob)
		w, pt, err := readStoredWalletStrict(f.px.URL, f.name, f.pass, f.dk)
		if !errors.Is(err, errWalletEnvelopeRefused) || w != nil || pt != nil {
			t.Errorf("%s: strict read = %+v, %v; want nil and errWalletEnvelopeRefused", what, w, err)
		}
		if walletDamage(err) {
			t.Errorf("%s: a refused envelope is walletDamage, so a phone may replace it", what)
		}
		if w, readable := storedWalletForPublish(f.px.URL, f.name, f.pass, f.dk); w != nil || readable {
			t.Errorf("%s: storedWalletForPublish = %+v, %v; want nil, false", what, w, readable)
		}
		if got := f.verb(t, "CHECK"); got != "UNKNOWN" {
			t.Errorf("%s: REPAIR-WALLET CHECK = %q, want UNKNOWN", what, got)
		}
		if got := f.verb(t, "CONFIRM"); got != "REFUSED UNKNOWN" {
			t.Errorf("%s: REPAIR-WALLET CONFIRM = %q, want REFUSED UNKNOWN", what, got)
		}
		if !walletNotRestored(f.wp, walletGeneration(f.wp)) {
			t.Errorf("%s: CONFIRM wrote a restore proof", what)
		}
		if got := getRef(f.px.URL, f.ref); got != e {
			t.Errorf("%s: the #wallet ref is %q, want %q unchanged", what, got, e)
		}
	}
}

func TestHeadEnvelopeRead_WalletInner(t *testing.T) {
	f := walletRepairSetup(t, "her-winner")
	scoped := f.name + "#wallet"
	herPlant(f.px.URL, scoped, f.pass, herSeal(t, f.dk, scoped, herNoBlob()))
	w, _, err := readStoredWalletStrict(f.px.URL, f.name, f.pass, f.dk)
	if err == nil || walletDamage(err) || errors.Is(err, errWalletEnvelopeRefused) || w != nil {
		t.Errorf("a missing inner blob = %+v, %v; want a failed read that is neither damage nor a refusal", w, err)
	}
	herPlant(f.px.URL, scoped, f.pass, herSeal(t, f.dk, scoped, f.head))
	f.damageHash() // answers for the inner blob: a wallet that opens, but not the bytes its key names
	w, _, err = readStoredWalletStrict(f.px.URL, f.name, f.pass, f.dk)
	if !errors.Is(err, errWalletBlobDamaged) || w != nil {
		t.Errorf("an inner blob served with other bytes = %+v, %v; want errWalletBlobDamaged", w, err)
	}
}

// herWallet stores a wallet that holds toks and returns its blob's hash.
func herWallet(base string, dk []byte, toks string) string {
	return postBlob(base, seal(dk, []byte(`{"blind_tokens":[{"msg":"`+toks+`-m1","sig":"`+toks+`-s1"},{"msg":"`+toks+`-m2","sig":"`+toks+`-s2"}]}`)))
}

func TestHeadEnvelopeRead_WalletSoft(t *testing.T) {
	herEnv(t)
	base := newHTTPStore(t)
	const name = "her-wsoft"
	dk := deriveKey(name, herPass)
	h := herWallet(base, dk, "soft")
	herPlant(base, name+"#wallet", herPass, herSeal(t, dk, name+"#wallet", h))
	if w := readStoredWallet(base, name, herPass, dk); !dwgHas(w, "soft-m1") || !dwgHas(w, "soft-m2") {
		t.Errorf("readStoredWallet over a good envelope = %+v, want the stored tokens", w)
	}
	if w, refused := readStoredWalletSoft(base, name, herPass, dk); w == nil || refused {
		t.Errorf("a good envelope = %+v, refused=%v; want the wallet and not refused", w, refused)
	}
	for what, blob := range herRefusedWallets(t, name, dk, h) {
		herPlant(base, name+"#wallet", herPass, blob)
		if w, refused := readStoredWalletSoft(base, name, herPass, dk); w != nil || !refused {
			t.Errorf("%s: soft read = %+v, refused=%v; want nil and refused", what, w, refused)
		}
	}
	herPlant(base, name+"#wallet", herPass, herSeal(t, dk, name+"#wallet", herNoBlob()))
	if w, refused := readStoredWalletSoft(base, name, herPass, dk); w != nil || refused {
		t.Errorf("a missing inner blob = %+v, refused=%v; want nil and not refused", w, refused)
	}
	herPlant(base, name+"#wallet", herPass, []byte("her-wsoft: a raw blob that does not open"))
	if w, refused := readStoredWalletSoft(base, name, herPass, dk); w != nil || refused {
		t.Errorf("a raw blob that does not open = %+v, refused=%v; want nil and not refused", w, refused)
	}
}

// herWriteCount fronts store with a proxy that counts the requests that write.
func herWriteCount(t *testing.T, store string) (string, *atomic.Int64) {
	t.Helper()
	u, err := url.Parse(store)
	if err != nil {
		t.Fatal(err)
	}
	var writes atomic.Int64
	proxy := httputil.NewSingleHostReverseProxy(u)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			writes.Add(1)
		}
		proxy.ServeHTTP(w, r)
	}))
	t.Cleanup(srv.Close)
	return srv.URL, &writes
}

func TestHeadEnvelopeRead_DirectPublish(t *testing.T) {
	directBracketEnv(t)
	base, writes := herWriteCount(t, newHTTPStore(t))
	const name = "her-direct"
	dk := deriveKey(name, herPass)
	wp := directBracketWallet(t) // holds m1 and m2
	ref := profileRefV2(name+"#wallet", herPass)
	stored := dwgTokens("her-stored")
	h := herWallet(base, dk, "her-stored")

	for what, blob := range herRefusedWallets(t, name, dk, h) {
		e := herPlant(base, name+"#wallet", herPass, blob)
		n := writes.Load()
		got, err := sealWallet(base, name, herPass, dk, wp)
		if !errors.Is(err, errStoredWalletUnreadable) || got != "" {
			t.Errorf("%s: sealWallet = %q, %v; want errStoredWalletUnreadable", what, got, err)
		}
		if now := getRef(base, ref); now != e {
			t.Errorf("%s: the ref is %q, want the envelope %q", what, now, e)
		}
		if d := writes.Load() - n; d != 0 {
			t.Errorf("%s: sealWallet made %d store writes, want none", what, d)
		}
	}

	herPlant(base, name+"#wallet", herPass, herSeal(t, dk, name+"#wallet", h))
	if _, err := sealWallet(base, name, herPass, dk, wp); err != nil {
		t.Fatalf("sealWallet over a good envelope: %v", err)
	}
	w := readStoredWallet(base, name, herPass, dk)
	for _, msg := range []string{"m1", "m2", stored[0].Msg, stored[1].Msg} {
		if !dwgHas(w, msg) {
			t.Errorf("after a publish over a good envelope the stored wallet has no %q: %+v", msg, w)
		}
	}

	herPlant(base, name+"#wallet", herPass, []byte("her-direct: a raw blob that does not open"))
	if got, err := sealWallet(base, name, herPass, dk, wp); err != nil || got == "" || getRef(base, ref) != got {
		t.Errorf("sealWallet over a damaged raw blob = %q, %v; want it to publish, as before", got, err)
	}

	// A local file that does not parse has nothing to merge, and it does not go over a refused envelope either.
	e := herPlant(base, name+"#wallet", herPass, herAltered(herSeal(t, dk, name+"#wallet", h)))
	if err := os.WriteFile(wp, []byte("not a wallet"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got, err := sealWallet(base, name, herPass, dk, wp); !errors.Is(err, errStoredWalletUnreadable) || getRef(base, ref) != e {
		t.Errorf("a local file that does not parse: sealWallet = %q, %v; want errStoredWalletUnreadable and the ref unchanged", got, err)
	}
}

func TestHeadEnvelopeRead_DurableSoft(t *testing.T) {
	herEnv(t)
	base := newHTTPStore(t)
	const name = "her-durable"
	dk := deriveKey(name, herPass)
	h := herWallet(base, dk, "durable")
	for what, blob := range herRefusedWallets(t, name, dk, h) {
		herPlant(base, name+"#wallet", herPass, blob)
		if w, err := storedWalletForDurable(false, base, name, herPass, dk); !errors.Is(err, errStoredWalletUnreadable) || w != nil {
			t.Errorf("%s: storedWalletForDurable(false) = %+v, %v; want errStoredWalletUnreadable", what, w, err)
		}
	}
	herPlant(base, name+"#wallet", herPass, herSeal(t, dk, name+"#wallet", h))
	if w, err := storedWalletForDurable(false, base, name, herPass, dk); err != nil || !dwgHas(w, "durable-m1") {
		t.Errorf("a good envelope: storedWalletForDurable(false) = %+v, %v; want the stored wallet", w, err)
	}
}
