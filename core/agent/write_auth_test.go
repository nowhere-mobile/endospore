package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

// NWP-20261215-02: the write authority W (docs/store-write-authorization.md §11.2-11.5). Every test uses its own
// profile names, and forgets the KDF cache (and so the P -> W registry) when it ends.

func wauthCleanup(t *testing.T) {
	t.Helper()
	deriveKeyForget()
	t.Cleanup(deriveKeyForget)
}

// wauthSeen is one request a wauthFront saw: method, path, raw query and raw body.
type wauthSeen struct {
	method, path, query string
	body                []byte
}

// unknownWriteAuth is what decodeRebind names a W by when no head key is registered for it. It is no key, so it
// finds no grant and equals no expected key.
const unknownWriteAuth = "a write_auth no head key is registered for"

// decodeRebind applies the gateway's own rule to one raw /rebind body (NWP-20270108-06; nowhere-cloud
// internal/gateway/gateway.go, rebindTags) and returns the head keys it names. A W field that is present selects the
// write-authority form: a legacy field beside its own W is 400 "bad write_auth", and one W alone is 400 "write_auth
// required". (The gateway also takes a legacy old with new_write_auth, for grants not yet re-tagged. The agent never
// sends that form, so it is refused here.) With no W field it is the legacy {old, new}. Each W is mapped back to the
// head key it was registered for, so the stubs keep their grants by head key. When ok is false the refusal is
// already written.
func decodeRebind(w http.ResponseWriter, raw []byte) (oldKey, newKey string, ok bool) {
	refuse := func(reason string) (string, string, bool) {
		w.WriteHeader(http.StatusBadRequest)
		_ = json.NewEncoder(w).Encode(map[string]string{"error": reason})
		return "", "", false
	}
	var m map[string]json.RawMessage
	if json.Unmarshal(raw, &m) != nil {
		return refuse("bad request")
	}
	o, hasO := rawString(m, "old")
	n, hasN := rawString(m, "new")
	ow, hasOW := rawString(m, "old_write_auth")
	nw, hasNW := rawString(m, "new_write_auth")
	if !hasOW && !hasNW {
		if o == "" || n == "" {
			return refuse("no profile")
		}
		return o, n, true
	}
	if hasO && hasOW || hasN && hasNW {
		return refuse("bad write_auth")
	}
	if ow == "" || nw == "" {
		return refuse("write_auth required")
	}
	return headKeyOfWriteAuth(ow), headKeyOfWriteAuth(nw), true
}

// headKeyOfWriteAuth inverts writeAuthReg for one W.
func headKeyOfWriteAuth(wa string) string {
	writeAuthMu.Lock()
	defer writeAuthMu.Unlock()
	for p, w := range writeAuthReg {
		if w == wa {
			return p
		}
	}
	return unknownWriteAuth
}

// wauthFront puts a recording proxy in front of a mockCapStore server, so a test sees every request byte for byte
// (raw JSON, so an absent key and an empty one differ). The mock mints URLs from the request's Host, which the
// proxy keeps, so presigned GETs and PUTs come back through it too. /rebind and /entitlement, which the mock does
// not route, are answered here.
func wauthFront(t *testing.T, back *httptest.Server) (*httptest.Server, func() []wauthSeen) {
	t.Helper()
	bu, err := url.Parse(back.URL)
	if err != nil {
		t.Fatal(err)
	}
	proxy := httputil.NewSingleHostReverseProxy(bu)
	var mu sync.Mutex
	var seen []wauthSeen
	front := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		mu.Lock()
		seen = append(seen, wauthSeen{r.Method, r.URL.Path, r.URL.RawQuery, b})
		mu.Unlock()
		switch r.URL.Path {
		case "/rebind":
			if _, _, ok := decodeRebind(w, b); ok {
				_, _ = w.Write([]byte(`{"moved":1}`))
			}
			return
		case "/entitlement":
			_, _ = w.Write([]byte(`{"used_bytes":0,"current_epoch":1,"epoch_seconds":604800,"gb_per_token":1}`))
			return
		}
		r.Body = io.NopCloser(bytes.NewReader(b))
		proxy.ServeHTTP(w, r)
	}))
	t.Cleanup(front.Close)
	return front, func() []wauthSeen {
		mu.Lock()
		defer mu.Unlock()
		return append([]wauthSeen(nil), seen...)
	}
}

// wauthEcho is a bare gateway that records each raw body and answers every route with a 200 that each sender
// accepts, except a /rebind that breaks the gateway's rule (decodeRebind).
func wauthEcho(t *testing.T) (*gatewayClient, func() []map[string]json.RawMessage) {
	t.Helper()
	var mu sync.Mutex
	var bodies []map[string]json.RawMessage
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		var m map[string]json.RawMessage
		if err := json.Unmarshal(b, &m); err != nil {
			t.Errorf("decode %s: %v", r.URL.Path, err)
		}
		mu.Lock()
		bodies = append(bodies, m)
		mu.Unlock()
		switch r.URL.Path {
		case "/cap":
			_, _ = w.Write([]byte(`{"url":"http://store/x"}`))
		case "/rebind":
			if _, _, ok := decodeRebind(w, b); ok {
				_, _ = w.Write([]byte(`{"moved":1}`))
			}
		case "/entitlement":
			_, _ = w.Write([]byte(`{"used_bytes":0}`))
		default:
			_, _ = w.Write([]byte(`{"through_epoch":1,"spent":0,"write_caps":{}}`))
		}
	}))
	t.Cleanup(srv.Close)
	return newGatewayClient(srv.URL, gwDefault), func() []map[string]json.RawMessage {
		mu.Lock()
		defer mu.Unlock()
		return append([]map[string]json.RawMessage(nil), bodies...)
	}
}

func rawString(m map[string]json.RawMessage, k string) (string, bool) {
	raw, ok := m[k]
	if !ok {
		return "", false
	}
	var s string
	_ = json.Unmarshal(raw, &s)
	return s, true
}

// W1: the known-answer rows of §11.2 over kdf_golden_test.go's K. nowhere-cloud C2 pins the same rows.
func TestWriteAuthKnownAnswer(t *testing.T) {
	wauthCleanup(t)
	for _, c := range []struct{ name, pass, k, w string }{
		{"goldenprofile", "goldenpass",
			"5994f95be6056672ffdd9609c2c418177b3696e78ea8173a79b6bcad90ae477f",
			"b8c01f9f0f99828b611f3b83a63f139e1023af24fc9dc924c6b5d22e14d3dd44"},
		{"Alice Example", "correct horse",
			"5237afecd5e3991e1b3eb0b6227c2dcf0fdcdc74a7f962a5f36e5fd405c5a5f0",
			"43853d914d47c4628620e76281f16e261942b23de4ea9f3113a4e4f9ef19f34c"},
	} {
		if got := hexOf(deriveKey(c.name, c.pass)); got != c.k {
			t.Fatalf("fixture: K(%q) = %s, want %s (kdf_golden_test.go)", c.name, got, c.k)
		}
		if got := writeAuth(c.name, c.pass); got != c.w {
			t.Errorf("W(%q) = %s, want %s: HMAC-SHA256(K, \"nowhere-write-v1\") (§11.2)", c.name, got, c.w)
		}
	}
}

func hexOf(b []byte) string {
	const hx = "0123456789abcdef"
	out := make([]byte, 0, 2*len(b))
	for _, c := range b {
		out = append(out, hx[c>>4], hx[c&15])
	}
	return string(out)
}

// W2: W is not the head key, and it costs no Argon2 once profileRefV2 has run.
func TestWriteAuthIsNotTheHeadKeyAndCostsNoArgon2(t *testing.T) {
	wauthCleanup(t)
	const name, pass = "wauth-w2", "w2 passphrase lantern"
	p := profileRefV2(name, pass)
	m := deriveKeyMisses
	w := writeAuth(name, pass)
	if deriveKeyMisses != m {
		t.Errorf("writeAuth after profileRefV2 ran Argon2 again (misses %d -> %d): it must reuse the memoized K", m, deriveKeyMisses)
	}
	if w == p || !isContentHash(w) {
		t.Errorf("W = %s, P = %s: W must be 64 lowercase hex and differ from the head key", w, p)
	}
	if writeAuthFor(p) != w {
		t.Errorf("writeAuthFor(P) = %q, want the W profileRefV2 recorded", writeAuthFor(p))
	}
}

// W3: the three write senders carry write_auth = W beside profile for a derived profile, and send no write_auth key
// for an underived 64-hex profile or a throwaway.
func TestWriteAuthOnEveryWriteSender(t *testing.T) {
	wauthCleanup(t)
	const name, pass = "wauth-w3", "w3 passphrase stone"
	p := profileRefV2(name, pass)
	w := writeAuth(name, pass)
	stranger := strings.Repeat("5e", 32)
	refs := map[string]int64{"blob/a": 1}
	for _, prof := range []string{p, stranger, ""} {
		gw, bodies := wauthEcho(t)
		if _, _, err := gw.leaseFreeExpire(prof, refs, nil, nil, nil, nil); err != nil {
			t.Fatal(err)
		}
		if _, _, err := gw.leaseEntitledExpire(prof, nil, nil, refs, 1, 0, "", nil, nil, nil, nil); err != nil {
			t.Fatal(err)
		}
		if _, _, err := gw.writeCapBound("ref/x", prof, nil, ""); err != nil {
			t.Fatal(err)
		}
		names := []string{"leaseFreeExpire", "leaseEntitledExpire", "writeCapBound"}
		got := bodies()
		if len(got) != len(names) {
			t.Fatalf("got %d requests, want %d", len(got), len(names))
		}
		for i, b := range got {
			wa, has := rawString(b, "write_auth")
			switch prof {
			case p:
				if wa != w {
					t.Errorf("%s for a derived profile sent write_auth=%q, want its W", names[i], wa)
				}
				if pr, _ := rawString(b, "profile"); pr != p {
					t.Errorf("%s dropped profile (%q): it is still sent beside write_auth (§11.6 step 1)", names[i], pr)
				}
			default:
				if has {
					t.Errorf("%s for profile %q sent a write_auth key: an unknown P and a throwaway send today's request", names[i], short(prof))
				}
			}
		}
	}
}

// W3 (delete): deleteProfile, from a cleared registry, derives its own P and every tombstone POST /cap names it with
// its W.
func TestWriteAuthOnTheDeleteTombstones(t *testing.T) {
	wauthCleanup(t)
	back, _, _ := mockCapStore(t)
	front, seen := wauthFront(t, back)
	t.Setenv("GATEWAY_URL", front.URL)
	t.Setenv("S3_ACCESS_KEY", "")
	capReadCache = map[string]capEntry{}
	blobCache = nil
	t.Setenv("NOWHERE_STATE", t.TempDir())
	wpath := filepath.Join(t.TempDir(), "wallet.json")
	t.Setenv("NOWHERE_WALLET", wpath)
	if err := saveWallet(wpath, &Wallet{}); err != nil {
		t.Fatal(err)
	}
	capStorePostCap = func(req capBoundReq, objURL string) (int, capBoundResp) {
		return http.StatusOK, capBoundResp{URL: objURL}
	}
	const name, pass = "wauth-w3del", "w3 delete passphrase"
	if createVault("s3", name, pass) == "" {
		t.Fatal("createVault returned no recovery code")
	}
	p, w := profileRefV2(name, pass), writeAuth(name, pass)
	deriveKeyForget() // the delete must derive its own P (and so its W)
	if got := deleteProfile("s3", name, pass); got != "deleted" {
		t.Fatalf("deleteProfile = %q, want deleted", got)
	}
	n := 0
	for _, s := range seen() {
		if s.method != http.MethodPost || s.path != "/cap" {
			continue
		}
		var m map[string]json.RawMessage
		_ = json.Unmarshal(s.body, &m)
		if pr, _ := rawString(m, "profile"); pr != p {
			continue
		}
		n++
		if wa, _ := rawString(m, "write_auth"); wa != w {
			t.Errorf("a delete tombstone POST /cap named the profile with write_auth=%q, want its W", wa)
		}
	}
	if n == 0 {
		t.Fatal("the delete sent no tombstone POST /cap naming the profile: the check above proved nothing")
	}
}

// W4: entitlement sends write_auth; rebind sends both W fields INSTEAD of old/new when both keys are known, and neither
// W otherwise.
func TestWriteAuthOnEntitlementAndRebind(t *testing.T) {
	wauthCleanup(t)
	const name, a, b = "wauth-w4", "w4 old passphrase", "w4 new passphrase"
	pa, pb := profileRefV2(name, a), profileRefV2(name, b)
	wa, wb := writeAuth(name, a), writeAuth(name, b)
	stranger := strings.Repeat("7c", 32)
	gw, bodies := wauthEcho(t)
	if _, _, err := gw.entitlement(pa); err != nil {
		t.Fatal(err)
	}
	if _, _, err := gw.rebind(pa, pb); err != nil {
		t.Errorf("rebind of two derived keys: %v", err)
	}
	if _, _, err := gw.rebind(stranger, pb); err != nil {
		t.Fatal(err)
	}
	got := bodies()
	if len(got) != 3 {
		t.Fatalf("got %d requests, want 3", len(got))
	}
	if w, _ := rawString(got[0], "write_auth"); w != wa {
		t.Errorf("entitlement sent write_auth=%q, want the profile's W", w)
	}
	if pr, _ := rawString(got[0], "profile"); pr != pa {
		t.Errorf("entitlement dropped profile (%q)", pr)
	}
	ow, _ := rawString(got[1], "old_write_auth")
	nw, _ := rawString(got[1], "new_write_auth")
	if ow != wa || nw != wb {
		t.Errorf("rebind of two derived keys sent old_write_auth=%q new_write_auth=%q, want both W", ow, nw)
	}
	_, hasOld := got[1]["old"]
	_, hasNew := got[1]["new"]
	if hasOld || hasNew {
		t.Errorf("rebind sent old/new beside both W (old %v, new %v): the gateway refuses that body", hasOld, hasNew)
	}
	_, hasO := got[2]["old_write_auth"]
	_, hasN := got[2]["new_write_auth"]
	if hasO || hasN {
		t.Errorf("rebind with one unknown key sent a W field (old %v, new %v): one alone names nothing, send neither", hasO, hasN)
	}
}

// W5: the registry outlives deriveKey's 16-key cache reset, and ends at deriveKeyForget.
func TestWriteAuthOutlivesTheKDFCacheAndEndsWithTheSession(t *testing.T) {
	wauthCleanup(t)
	const name, pass = "wauth-w5", "w5 passphrase cloud"
	p, w := profileRefV2(name, pass), writeAuth(name, pass)
	for i := 0; i < 20; i++ {
		profileRefV2("wauth-w5-other", "other pass "+string(rune('a'+i)))
	}
	gw, bodies := wauthEcho(t)
	refs := map[string]int64{"blob/a": 1}
	if _, _, err := gw.leaseFreeExpire(p, refs, nil, nil, nil, nil); err != nil {
		t.Fatal(err)
	}
	deriveKeyForget()
	if _, _, err := gw.leaseFreeExpire(p, refs, nil, nil, nil, nil); err != nil {
		t.Fatal(err)
	}
	got := bodies()
	if len(got) != 2 {
		t.Fatalf("got %d requests, want 2", len(got))
	}
	if wa, _ := rawString(got[0], "write_auth"); wa != w {
		t.Errorf("after 20 other profiles (past the 16-key KDF cache) the lease sent write_auth=%q, want the first profile's W", wa)
	}
	if _, has := got[1]["write_auth"]; has {
		t.Error("after deriveKeyForget the lease still sent a write_auth: the registry must end with the session's keys")
	}
}

// W5 (bound): the registry resets past writeAuthRegMax entries and keeps the new one.
func TestWriteAuthRegistryIsBounded(t *testing.T) {
	wauthCleanup(t)
	for i := 0; i < writeAuthRegMax+5; i++ {
		noteWriteAuth(hexOf([]byte{byte(i >> 8), byte(i), 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30}), strings.Repeat("ab", 32))
	}
	writeAuthMu.Lock()
	n := len(writeAuthReg)
	writeAuthMu.Unlock()
	if n > writeAuthRegMax || n == 0 {
		t.Errorf("registry holds %d entries, want 1..%d", n, writeAuthRegMax)
	}
	noteWriteAuth("", strings.Repeat("ab", 32))
	if writeAuthFor("") != "" {
		t.Error("a throwaway (profile \"\") got a write authority")
	}
}

// W6: a capFlush sends write_auth on the free lease, the 402 -> entitled lease and the POST /cap re-mint, and
// never prints W.
func TestWriteAuthCapFlushSendsItAndNeverLogsIt(t *testing.T) {
	wauthCleanup(t)
	fastRetries(t)
	srv, objs, mu := mockCapStore(t)
	t.Setenv("GATEWAY_URL", srv.URL)
	t.Setenv("S3_ACCESS_KEY", "")
	capReadCache = map[string]capEntry{}
	blobCache = nil
	t.Cleanup(func() { capPutNoMD5.Store(false) })
	wpath := filepath.Join(t.TempDir(), "wallet.json")
	t.Setenv("NOWHERE_WALLET", wpath)
	if err := saveWallet(wpath, &Wallet{}); err != nil {
		t.Fatal(err)
	}
	capStoreCapHeaders = func(ref string) map[string]string {
		if !strings.HasPrefix(ref, "blob/") {
			return nil
		}
		return boundHeadersFor(t, ref)
	}
	var mu2 sync.Mutex
	var leases []leaseReq
	var posts []capBoundReq
	refused := map[string]bool{}
	capStoreLeaseSeen = func(req leaseReq) { mu2.Lock(); leases = append(leases, req); mu2.Unlock() }
	capStoreLeaseStatus = func(req leaseReq) (int, string) {
		if req.Free {
			return http.StatusPaymentRequired, `{"error":"free tier exceeded"}`
		}
		return http.StatusOK, ""
	}
	capStorePutStatus = func(key string, hdr http.Header) (int, string) {
		mu2.Lock()
		defer mu2.Unlock()
		if strings.HasPrefix(key, "blob/") && hdr.Get("x-amz-meta-remint") == "" && !refused[key] {
			refused[key] = true
			return http.StatusForbidden, sigMismatchBody
		}
		return 0, ""
	}
	capStorePostCap = func(req capBoundReq, objURL string) (int, capBoundResp) {
		mu2.Lock()
		posts = append(posts, req)
		mu2.Unlock()
		h := boundHeadersFor(t, req.Ref)
		h["x-amz-meta-remint"] = "1"
		return http.StatusOK, capBoundResp{URL: objURL, Headers: h}
	}

	const name, pass = "wauth-w6", "w6 passphrase for the flush"
	dk := deriveKey(name, pass)
	p, w := profileRefV2(name, pass), writeAuth(name, pass)
	logged := captureStderr(t, func() {
		bn := capBegin()
		capSetSession(name, pass, dk)
		h := postBlob("s3", []byte("w6 blob bytes"))
		putRef("s3", p, h)
		capFlush(bn)
	})
	mu.Lock()
	landed := objs["ref/"+p] != nil
	mu.Unlock()
	if !landed {
		t.Fatal("the flush did not land the pointer")
	}
	mu2.Lock()
	defer mu2.Unlock()
	var free, paid int
	for _, l := range leases {
		if l.Profile != p {
			continue
		}
		if l.WriteAuth != w {
			t.Errorf("a flush lease (free=%v) sent write_auth=%q, want the profile's W", l.Free, l.WriteAuth)
		}
		if l.Free {
			free++
		} else {
			paid++
		}
	}
	if free == 0 || paid == 0 {
		t.Fatalf("saw %d free and %d entitled lease(s) for the profile, want both (the 402 fallback)", free, paid)
	}
	if len(posts) == 0 {
		t.Fatal("no POST /cap re-mint was made")
	}
	for _, pc := range posts {
		if pc.Profile == p && pc.WriteAuth != w {
			t.Errorf("the POST /cap re-mint sent write_auth=%q, want the profile's W", pc.WriteAuth)
		}
	}
	// Controls: the capture is live (the flush always reports the refused PUT it re-mints), and the mock saw W above.
	if !strings.Contains(logged, "retry cap PUT") {
		t.Fatalf("the stderr capture holds no flush line, so its W check proves nothing:\n%s", logged)
	}
	if strings.Contains(logged, w) {
		t.Error("stderr carries the write authority W: it must never reach a log")
	}
}

// W7: every bare seal site records !wauth with Ref p2: and W in Wrapped; the four reserved keys are not scopes and
// cost no store I/O; and a published (0.5.60) walker that takes !wauth for a scope never asks for W.
func TestWriteAuthRecordAtEveryBareSeal(t *testing.T) {
	wauthCleanup(t)
	const name, pass, newpass = "wauth-w7", "w7 passphrase", "w7 new passphrase"
	dk := randBytes(32)
	check := func(where string, idx map[string]scopeRec, wantW string) {
		t.Helper()
		rec, ok := idx[scopeWauthKey]
		if !ok {
			t.Errorf("%s: no !wauth record", where)
			return
		}
		if rec.Ref != billRefPrefix || rec.Wrapped != wantW || rec.Observed {
			t.Errorf("%s: !wauth = {Ref %q, Wrapped %q, Observed %v}, want {p2:, W, false}", where, rec.Ref, rec.Wrapped, rec.Observed)
		}
		if wauthOf(idx) != wantW {
			t.Errorf("%s: wauthOf = %q, want W", where, wauthOf(idx))
		}
	}
	idx := deriveScopeIndex(name, pass, dk)
	check("deriveScopeIndex", idx, writeAuth(name, pass))
	for _, k := range []string{scopeWauthKey, scopeWauthPrevKey, scopeWauthRetagKey, scopeWauthMidKey} {
		if isScopeSuffix(k) {
			t.Errorf("isScopeSuffix(%q) = true: a walker would treat the record as a scope", k)
		}
	}

	back, _, _ := mockCapStore(t)
	front, seen := wauthFront(t, back)
	t.Setenv("GATEWAY_URL", front.URL)
	t.Setenv("S3_ACCESS_KEY", "")
	capReadCache = map[string]capEntry{}
	blobCache = nil
	t.Setenv("NOWHERE_STATE", t.TempDir())

	// observeScopes does no store I/O for the four reserved keys.
	only := map[string]scopeRec{}
	for _, k := range []string{scopeWauthKey, scopeWauthPrevKey, scopeWauthRetagKey, scopeWauthMidKey} {
		only[k] = scopeRec{Ref: billRefPrefix, Wrapped: writeAuth(name, pass)}
	}
	n0 := len(seen())
	observeScopes("s3", only)
	if n := len(seen()) - n0; n != 0 {
		t.Errorf("observeScopes made %d store request(s) for the reserved !wauth keys, want none", n)
	}

	// repointScopes for newpass.
	nidx, _, err := repointScopes("s3", name, idx, newpass, dk, pass, nil)
	if err != nil {
		t.Fatalf("repointScopes: %v", err)
	}
	check("repointScopes(newpass)", nidx, writeAuth(name, newpass))

	// A published walker (0.5.60, 88e1bc3e4): its isScopeSuffix knows the billing, round and SSAID records only,
	// and its observeScopes and repointScopes both call getRef(base, rec.Ref) for every other key before reading
	// Wrapped. Over the new index it must ask the store for "p2:" (and miss), never for anything carrying W.
	oldIsScope := func(k string) bool {
		return k != scopeBillKey && k != scopeBillPrevKey && k != scopeBillRetagKey && k != scopeBillMidKey &&
			k != scopeRoundKey && k != scopeSsaidKey
	}
	w := writeAuth(name, pass)
	n0 = len(seen())
	probedSentinel := false
	for _, suf := range scopeIndexSuffixesSorted(idx) {
		if !oldIsScope(suf) {
			continue
		}
		rec := idx[suf]
		if rec.Ref == "" {
			continue
		}
		if getRef("s3", rec.Ref) == "" && suf == scopeWauthKey {
			probedSentinel = rec.Ref == billRefPrefix
		}
	}
	if !probedSentinel {
		t.Error("the published walker did not probe !wauth at the bare p2: sentinel")
	}
	for _, s := range seen()[n0:] {
		if strings.Contains(s.query, w) || strings.Contains(string(s.body), w) || strings.Contains(s.path, w) {
			t.Errorf("a published walker asked the store for W (%s %s): W must not be in Ref", s.method, s.path)
		}
	}

	// The pushProfile backfill: an index stripped of !wauth gets it back at the next bare seal.
	t.Setenv("NOWHERE_WALLET", filepath.Join(t.TempDir(), "wallet.json"))
	if err := saveWallet(os.Getenv("NOWHERE_WALLET"), &Wallet{}); err != nil {
		t.Fatal(err)
	}
	const bname, bpass = "wauth-w7bf", "w7 backfill passphrase"
	if createVault("s3", bname, bpass) == "" {
		t.Fatal("createVault returned no recovery code")
	}
	bdk, _, ok := resolveKey("s3", bname, bpass)
	if !ok {
		t.Fatal("the vault does not resolve")
	}
	v, isV := openVaultHead("s3", bname, bpass)
	if !isV {
		t.Fatal("no vault")
	}
	bidx, ok := openScopeIndex(bdk, v.Scopes)
	if !ok {
		t.Fatal("no scope index")
	}
	bidx[scopeWauthKey] = scopeRec{Ref: billRefPrefix} // Ref already right, Wrapped missing: still backfilled
	v.Scopes = sealScopeIndex(bdk, bidx)
	signVault(v, bdk)
	capWrite(bname, bpass, bdk, func() {
		putHead("s3", bname, bpass, postBlob("s3", serializeVault(v)))
	})
	sealBareAndDe(t, bname, bpass)
	v2, _ := openVaultHead("s3", bname, bpass)
	if v2 == nil {
		t.Fatal("no vault after the seal")
	}
	i2, _ := openScopeIndex(bdk, v2.Scopes)
	check("pushProfile backfill", i2, writeAuth(bname, bpass))
}

// W8: cleanPrior drops an entry equal to the request's own write_auth.
func TestWriteAuthCleanPriorDropsTheOwnW(t *testing.T) {
	wauthCleanup(t)
	const name, pass = "wauth-w8", "w8 passphrase"
	p, w := profileRefV2(name, pass), writeAuth(name, pass)
	other := strings.Repeat("9d", 32)
	if got := cleanPrior(p, []string{w, other}); len(got) != 1 || got[0] != other {
		t.Errorf("cleanPrior(P, [W, other]) = %v, want [other]: write_auth may not equal a prior entry (400)", shortAll(got))
	}
}

// W9: a rotation's lease sends write_auth W_new and prior [P_old, W_old]; its compensation sends profile P_old,
// write_auth W_old and prior [P_new, W_new]; a prior P nobody derived goes alone.
func TestWriteAuthRotationAndCompensationPairPriorWithW(t *testing.T) {
	wauthCleanup(t)
	srv, _, _ := mockCapStore(t)
	t.Setenv("GATEWAY_URL", srv.URL)
	t.Setenv("S3_ACCESS_KEY", "")
	capReadCache = map[string]capEntry{}
	blobCache = nil
	t.Setenv("NOWHERE_STATE", t.TempDir())
	wpath := filepath.Join(t.TempDir(), "wallet.json")
	t.Setenv("NOWHERE_WALLET", wpath)
	if err := saveWallet(wpath, &Wallet{}); err != nil {
		t.Fatal(err)
	}
	const name, oldpass, newpass = "wauth-w9", "w9 old passphrase", "w9 new passphrase"
	if createVault("s3", name, oldpass) == "" {
		t.Fatal("createVault returned no recovery code")
	}
	var mu sync.Mutex
	var leases []leaseReq
	capStoreLeaseSeen = func(req leaseReq) { mu.Lock(); leases = append(leases, req); mu.Unlock() }
	deriveKeyForget() // the rotation's own bracket derives both keys
	if _, err := rotateVault("s3", name, oldpass, newpass, nil, true); err != nil {
		t.Fatalf("rotateVault: %v", err)
	}
	pOld, pNew := profileRefV2(name, oldpass), profileRefV2(name, newpass)
	wOld, wNew := writeAuth(name, oldpass), writeAuth(name, newpass)
	mu.Lock()
	rot := append([]leaseReq(nil), leases...)
	leases = nil
	mu.Unlock()
	if len(rot) == 0 {
		t.Fatal("the rotation sent no lease")
	}
	for i, l := range rot {
		if l.Profile != pNew || l.WriteAuth != wNew {
			t.Errorf("rotation lease %d: profile %s write_auth %q, want P_new and W_new", i, short(l.Profile), l.WriteAuth)
		}
		if len(l.Prior) != 2 || l.Prior[0] != pOld || l.Prior[1] != wOld {
			t.Errorf("rotation lease %d prior = %v, want [P_old, W_old]", i, shortAll(l.Prior))
		}
	}

	// The compensation hands the rows back: profile P_old, W_old, prior [P_new, W_new].
	compensateCredentialLease(pOld, &capVerdict{LeaseLanded: &capLeaseRec{profile: pNew, prior: []string{pOld, wOld}, refs: map[string]int64{"blob/c": 1}}})
	mu.Lock()
	comp := append([]leaseReq(nil), leases...)
	leases = nil
	mu.Unlock()
	if len(comp) == 0 {
		t.Fatal("the compensation sent no lease")
	}
	for i, l := range comp {
		if l.Profile != pOld || l.WriteAuth != wOld {
			t.Errorf("compensation lease %d: profile %s write_auth %q, want P_old and W_old", i, short(l.Profile), l.WriteAuth)
		}
		if len(l.Prior) != 2 || l.Prior[0] != pNew || l.Prior[1] != wNew {
			t.Errorf("compensation lease %d prior = %v, want [P_new, W_new]", i, shortAll(l.Prior))
		}
	}

	stranger := strings.Repeat("3f", 32)
	if got := cleanPrior(pNew, []string{stranger}); len(got) != 1 || got[0] != stranger {
		t.Errorf("cleanPrior with an underived prior P = %v, want it alone", shortAll(got))
	}
}

// W10: a recovery whose index holds !wauth names W_old in prior and in /rebind; an index without it sends P_old
// alone and no old_write_auth.
func TestWriteAuthRecoveryReadsTheOldW(t *testing.T) {
	for _, withRec := range []bool{true, false} {
		t.Run(map[bool]string{true: "with-wauth", false: "without-wauth"}[withRec], func(t *testing.T) {
			wauthCleanup(t)
			back, _, _ := mockCapStore(t)
			front, seen := wauthFront(t, back)
			t.Setenv("GATEWAY_URL", front.URL)
			t.Setenv("S3_ACCESS_KEY", "")
			capReadCache = map[string]capEntry{}
			blobCache = nil
			t.Setenv("NOWHERE_STATE", t.TempDir())
			wpath := filepath.Join(t.TempDir(), "wallet.json")
			t.Setenv("NOWHERE_WALLET", wpath)
			if err := saveWallet(wpath, &Wallet{}); err != nil {
				t.Fatal(err)
			}
			name := "wauth-w10a"
			if !withRec {
				name = "wauth-w10b"
			}
			const p1, p2 = "w10 old passphrase", "w10 new passphrase"
			mnemonic := createVault("s3", name, p1)
			if mnemonic == "" {
				t.Fatal("createVault returned no recovery code")
			}
			sealBareAndDe(t, name, p1)
			pOld, wOld := profileRefV2(name, p1), writeAuth(name, p1)
			if !withRec {
				dk, _, ok := resolveKey("s3", name, p1)
				if !ok {
					t.Fatal("the vault does not resolve")
				}
				v, _ := openVaultHead("s3", name, p1)
				idx, ok := openScopeIndex(dk, v.Scopes)
				if !ok {
					t.Fatal("no scope index")
				}
				delete(idx, scopeWauthKey)
				v.Scopes = sealScopeIndex(dk, idx)
				signVault(v, dk)
				capWrite(name, p1, dk, func() {
					vh := postBlob("s3", serializeVault(v))
					putHead("s3", name, p1, vh)
					putRef("s3", v.RecoveryRef, vh)
				})
			}
			var mu sync.Mutex
			var leases []leaseReq
			capStoreLeaseSeen = func(req leaseReq) { mu.Lock(); leases = append(leases, req); mu.Unlock() }
			deriveKeyForget() // a recovery holds no old passphrase: the old W can come only from the index
			n0 := len(seen())
			if ok := daemonVaultOp(func() error { return recoverVault("s3", name, mnemonic, p2) }); !ok {
				t.Fatal("recovery answered BLANK for a correct phrase")
			}
			mu.Lock()
			defer mu.Unlock()
			if len(leases) == 0 {
				t.Fatal("the recovery sent no lease")
			}
			// The bracket's lease names the old key. A later lease (the plan carry landed, so the !bill-prev record
			// is dropped in a follow-up seal) names nothing, and is not this check's concern.
			want := []string{pOld}
			if withRec {
				want = append(want, wOld)
			}
			named := 0
			for i, l := range leases {
				if len(l.Prior) == 0 {
					continue
				}
				named++
				if len(l.Prior) != len(want) || l.Prior[0] != want[0] || (withRec && l.Prior[1] != wOld) {
					t.Errorf("recovery lease %d prior = %v, want %v", i, shortAll(l.Prior), shortAll(want))
				}
			}
			if named == 0 {
				t.Fatalf("no recovery lease named a prior, want %v", shortAll(want))
			}
			rebinds := 0
			for _, s := range seen()[n0:] {
				if s.path != "/rebind" {
					continue
				}
				rebinds++
				var m map[string]json.RawMessage
				_ = json.Unmarshal(s.body, &m)
				ow, has := rawString(m, "old_write_auth")
				if withRec && ow != wOld {
					t.Errorf("the recovery's /rebind sent old_write_auth=%q, want W_old from !wauth", ow)
				}
				if !withRec && has {
					t.Error("a recovery with no !wauth sent old_write_auth: it can name the old key by P only")
				}
			}
			if rebinds == 0 {
				t.Fatal("the recovery sent no /rebind: the check above proved nothing")
			}
		})
	}
}
