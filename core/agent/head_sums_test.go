package main

// head_sums_test.go (NWP-20261215-03, docs/store-write-authorization.md §11.7): every lease that PUTs a head declares
// the SHA-256 of the exact bytes it will PUT (ref_sums), computed at that call, after any re-fold; a POST /cap re-mint
// of a head declares the sum of the bytes its PUT sends, and a tombstone the empty body's sum.
//
// The rig wraps mockCapStore's handler with a C1c-shaped gateway and store. The gateway signs
// x-amz-checksum-sha256 = base64(the declared sum) into a head's cap_headers (from ref_sums on /lease, from sum on
// POST /cap), and the store answers 400 BadDigest to a PUT whose body does not hash to that header, as R2 does.
// Every request is read as raw JSON, so these tests compile against a tree whose request structs lack the fields.

import (
	"bytes"
	"crypto/md5"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"testing"
)

// hsEmptySum is the SHA-256 of zero bytes: what a tombstone declares.
const hsEmptySum = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

type hsLease struct {
	refs    map[string]int64
	sums    map[string]string
	free    bool
	profile string
}

type hsPost struct {
	ref, sum string
	hasSum   bool
}

type hsPut struct {
	key  string
	hdr  http.Header
	body []byte
	code int
}

type hsRig struct {
	t       *testing.T
	mu      sync.Mutex
	objs    map[string][]byte
	objsMu  *sync.Mutex
	leases  []hsLease
	posts   []hsPost
	puts    []hsPut
	cur     map[string]string // the ref_sums of the lease being answered
	postSum map[string]string // ref -> the sum of the POST /cap being answered
	bind    bool              // a C1c gateway: sign the declared sums into head caps
}

func hsSum(b []byte) string { s := sha256.Sum256(b); return hex.EncodeToString(s[:]) }

func hsB64(sum string) string {
	raw, _ := hex.DecodeString(sum)
	return base64.StdEncoding.EncodeToString(raw)
}

// hsFixture is capFixture plus the rig. bind=false models today's gateway: no cap_headers for a ref and no POST /cap.
func hsFixture(t *testing.T, bind bool) *hsRig {
	t.Helper()
	srv, objs, omu := mockCapStore(t)
	t.Setenv("GATEWAY_URL", srv.URL)
	t.Setenv("S3_ACCESS_KEY", "")
	capReadCache = map[string]capEntry{}
	t.Setenv("NOWHERE_STATE", t.TempDir())
	blobCache = nil
	freeRenewedThrough = map[string]int64{}
	t.Cleanup(func() { capPutNoMD5.Store(false) })
	wpath := filepath.Join(t.TempDir(), "wallet.json")
	t.Setenv("NOWHERE_WALLET", wpath)
	hsWallet(t, &Wallet{})
	r := &hsRig{t: t, objs: objs, objsMu: omu, bind: bind, postSum: map[string]string{}}
	capStoreCapHeaders = func(ref string) map[string]string {
		if strings.HasPrefix(ref, "blob/") {
			return boundHeadersFor(t, ref)
		}
		if !r.bind {
			return nil
		}
		if s, ok := r.cur[ref]; ok {
			return map[string]string{"x-amz-checksum-sha256": hsB64(s)}
		}
		return nil
	}
	if bind {
		capStorePostCap = func(req capBoundReq, objURL string) (int, capBoundResp) {
			if strings.HasPrefix(req.Ref, "blob/") {
				return http.StatusOK, capBoundResp{URL: objURL, Headers: boundHeadersFor(t, req.Ref)}
			}
			r.mu.Lock()
			s, ok := r.postSum[req.Ref]
			r.mu.Unlock()
			if !ok {
				return http.StatusOK, capBoundResp{URL: objURL}
			}
			return http.StatusOK, capBoundResp{URL: objURL, Headers: map[string]string{"x-amz-checksum-sha256": hsB64(s)}}
		}
	}
	inner := srv.Config.Handler
	srv.Config.Handler = http.HandlerFunc(func(w http.ResponseWriter, q *http.Request) {
		body, _ := io.ReadAll(q.Body)
		q.Body = io.NopCloser(bytes.NewReader(body))
		switch {
		case q.Method == http.MethodPost && q.URL.Path == "/lease":
			var l struct {
				Refs    map[string]int64  `json:"refs"`
				RefSums map[string]string `json:"ref_sums"`
				Free    bool              `json:"free"`
				Profile string            `json:"profile"`
			}
			_ = json.Unmarshal(body, &l)
			r.mu.Lock()
			r.leases = append(r.leases, hsLease{refs: l.Refs, sums: l.RefSums, free: l.Free, profile: l.Profile})
			r.cur = l.RefSums
			r.mu.Unlock()
		case q.Method == http.MethodPost && q.URL.Path == "/cap":
			var c map[string]any
			_ = json.Unmarshal(body, &c)
			ref, _ := c["ref"].(string)
			s, has := c["sum"].(string)
			r.mu.Lock()
			r.posts = append(r.posts, hsPost{ref: ref, sum: s, hasSum: has})
			if has {
				r.postSum[ref] = s
			} else {
				delete(r.postSum, ref)
			}
			r.mu.Unlock()
		case q.Method == http.MethodPut && q.URL.Path == "/obj":
			key := q.URL.Query().Get("k")
			code := 0
			msg := ""
			if h := q.Header.Get("x-amz-checksum-sha256"); h != "" {
				switch {
				case q.Header.Get("Content-MD5") != "":
					code, msg = http.StatusBadRequest, `<Error><Code>InvalidRequest</Code></Error>`
				case h != hsB64(hsSum(body)):
					code, msg = http.StatusBadRequest, badDigestBody
				}
			}
			r.mu.Lock()
			r.puts = append(r.puts, hsPut{key: key, hdr: q.Header.Clone(), body: body, code: code})
			r.mu.Unlock()
			if code != 0 {
				w.WriteHeader(code)
				_, _ = io.WriteString(w, msg)
				return
			}
		}
		inner.ServeHTTP(w, q)
	})
	return r
}

// stored is the object the store holds for key.
func (r *hsRig) stored(key string) ([]byte, bool) {
	r.objsMu.Lock()
	defer r.objsMu.Unlock()
	b, ok := r.objs[key]
	return b, ok
}

// noBadDigest fails the test on any PUT the store refused 400.
func (r *hsRig) noBadDigest() {
	r.t.Helper()
	r.mu.Lock()
	defer r.mu.Unlock()
	for _, p := range r.puts {
		if p.code == http.StatusBadRequest {
			r.t.Errorf("the store refused a PUT 400 (%s): its body does not hash to its signed checksum", hsKind(p.key))
		}
	}
}

// boundHeadPuts checks every landed head PUT carried the signed checksum and no Content-MD5.
func (r *hsRig) boundHeadPuts() int {
	r.t.Helper()
	r.mu.Lock()
	defer r.mu.Unlock()
	n := 0
	for _, p := range r.puts {
		if !strings.HasPrefix(p.key, "ref/") {
			continue
		}
		n++
		if got, want := p.hdr.Get("x-amz-checksum-sha256"), hsB64(hsSum(p.body)); got != want {
			r.t.Errorf("a head PUT (%s) carried x-amz-checksum-sha256 %q, want %q: the lease's declared sum signed into its cap", hsKind(p.key), got, want)
		}
		if p.hdr.Get("Content-MD5") != "" {
			r.t.Errorf("a bound head PUT (%s) carried Content-MD5 beside the signed checksum (R2 answers 400 InvalidRequest)", hsKind(p.key))
		}
	}
	return n
}

func hsKind(key string) string {
	if strings.HasPrefix(key, "ref/") {
		return "a head"
	}
	return "a blob"
}

// leaseSums checks a lease's ref_sums names exactly its ref/ keys, no blob key, each with want(key).
func (r *hsRig) leaseSums(i int, l hsLease, want func(key string, l hsLease) string) {
	r.t.Helper()
	var heads []string
	for k := range l.refs {
		if strings.HasPrefix(k, "ref/") {
			heads = append(heads, k)
		}
	}
	sort.Strings(heads)
	for k := range l.sums {
		if !strings.HasPrefix(k, "ref/") {
			r.t.Errorf("lease %d declares a sum for a blob key: a blob's key binds it, and ref_sums names heads only", i)
		} else if _, in := l.refs[k]; !in {
			r.t.Errorf("lease %d declares a sum for a head outside its batch", i)
		}
	}
	if len(l.sums) != len(heads) {
		r.t.Errorf("lease %d declares %d sum(s) for %d head(s) in its batch", i, len(l.sums), len(heads))
	}
	for _, k := range heads {
		if got, w := l.sums[k], want(k, l); got != w {
			r.t.Errorf("lease %d declares %q for a head, want %q: the sum of the bytes at that call", i, got, w)
		}
	}
}

// walletBlobOf is the one blob key of l other than dataBlob: the fold's wallet blob. The wallet head's bytes are its hex.
func walletBlobOf(t *testing.T, l hsLease, dataBlob string) string {
	t.Helper()
	var out []string
	for k := range l.refs {
		if strings.HasPrefix(k, "blob/") && k != dataBlob {
			out = append(out, k)
		}
	}
	if len(out) != 1 {
		t.Fatalf("a lease carries %d wallet blob(s), want the one the fold minted", len(out))
	}
	return out[0]
}

// wantSums is the expected sum of each head in a lease of a profile flush: the data head's stored bytes, the wallet
// head's bytes (the hex of the fold blob the same lease carries) and, for a tombstone, the empty sum.
func (r *hsRig) wantSums(dataHead, dataBlob string, tombs ...string) func(string, hsLease) string {
	return func(k string, l hsLease) string {
		for _, tk := range tombs {
			if k == tk {
				return hsEmptySum
			}
		}
		if k == dataHead {
			b, _ := r.stored(k)
			return hsSum(b)
		}
		return hsSum([]byte(strings.TrimPrefix(walletBlobOf(r.t, l, dataBlob), "blob/")))
	}
}

// hsSeal buffers one blob and the profile's head in a bracket and flushes it; it reports the data head and blob keys.
func hsSeal(t *testing.T, name, pass string, prior []string, extra func()) (dataHead, dataBlob string, failed bool) {
	t.Helper()
	bn := capBegin()
	capSetSession(name, pass, deriveKey(name, pass))
	if prior != nil {
		capSetSessionPrior(prior)
	}
	h := postBlob("s3", []byte("head sums test blob of "+name))
	putRef("s3", profileRefV2(name, pass), h)
	if extra != nil {
		extra()
	}
	failed = didPanic(func() { capFlush(bn) })
	return "ref/" + profileRefV2(name, pass), "blob/" + h, failed
}

// H1: a plain in-quota flush. The free lease names exactly its heads (the data head and the folded wallet head) with
// the sums of their bytes, no blob key, and every head PUT lands with the signed checksum and no Content-MD5.
func TestHeadSums_H1APlainFlushDeclaresItsHeads(t *testing.T) {
	r := hsFixture(t, true)
	dataHead, dataBlob, failed := hsSeal(t, "hsplain", "head sums plain passphrase", nil, nil)
	if failed {
		t.Fatal("the flush failed")
	}
	r.noBadDigest()
	if n := r.boundHeadPuts(); n != 2 {
		t.Errorf("%d head PUT(s), want 2 (the data head and the wallet head)", n)
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.leases) != 1 || !r.leases[0].free {
		t.Fatalf("%d lease(s), want the one free lease", len(r.leases))
	}
	r.leaseSums(0, r.leases[0], r.wantSums(dataHead, dataBlob))
}

// H2: free 402, then the entitled lease after the re-fold. FreeFullEpoch changes the folded wallet, so the wallet
// head's bytes differ between the two leases, and each declares the bytes at its own call.
func TestHeadSums_H2EachLeaseDeclaresTheBytesAtItsCall(t *testing.T) {
	r := hsFixture(t, true)
	capStoreLeaseStatus = func(req leaseReq) (int, string) {
		if req.Free {
			return http.StatusPaymentRequired, `{"error":"free quota exceeded"}`
		}
		return http.StatusOK, ""
	}
	dataHead, dataBlob, failed := hsSeal(t, "hsrefold", "head sums re-fold passphrase", nil, nil)
	if failed {
		t.Fatal("the flush failed")
	}
	r.noBadDigest()
	r.boundHeadPuts()
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.leases) != 2 || !r.leases[0].free || r.leases[1].free {
		t.Fatalf("%d lease(s), want free 402 -> entitled", len(r.leases))
	}
	want := r.wantSums(dataHead, dataBlob)
	for i, l := range r.leases {
		r.leaseSums(i, l, want)
	}
	wh := ""
	for k := range r.leases[1].refs {
		if strings.HasPrefix(k, "ref/") && k != dataHead {
			wh = k
		}
	}
	if wh == "" || r.leases[0].sums[wh] == r.leases[1].sums[wh] {
		t.Error("the wallet head declared the same sum before and after the re-fold: the fixture did not change its bytes, or the sums were not recomputed")
	}
}

// H3: free 402 -> entitled 409 -> the token-less retry after the third fold (TestCapFlush_The409RetryCarriesPrior's
// setup). The wallet holds tokens, so the take changes the folded wallet and the 409's settle changes it back: the
// retry's sums are the re-folded bytes, and the flush lands.
func TestHeadSums_H3The409RetryDeclaresTheReFoldedBytes(t *testing.T) {
	r := hsFixture(t, true)
	hsWallet(t, &Wallet{Tokens: []Token{{Denom: "1GBmo", Nonce: "hs409a", Exp: 1 << 62, Sig: "sig"}}})
	var n int
	capStoreLeaseStatus = func(req leaseReq) (int, string) {
		n++
		switch {
		case req.Free:
			return http.StatusPaymentRequired, `{"error":"free quota exceeded"}`
		case n == 2:
			return http.StatusConflict, `{"error":"token already spent"}`
		}
		return http.StatusOK, ""
	}
	x := strings.Repeat("e5", 32)
	dataHead, dataBlob, failed := hsSeal(t, "hsretry409", "head sums retry passphrase", []string{x}, nil)
	if failed {
		t.Fatal("the flush failed")
	}
	r.noBadDigest()
	r.boundHeadPuts()
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.leases) != 3 || r.leases[2].free {
		t.Fatalf("%d lease(s), want free 402 -> entitled 409 -> entitled retry", len(r.leases))
	}
	want := r.wantSums(dataHead, dataBlob)
	for i, l := range r.leases {
		r.leaseSums(i, l, want)
	}
	wh := ""
	for k := range r.leases[2].refs {
		if strings.HasPrefix(k, "ref/") && k != dataHead {
			wh = k
		}
	}
	if wh == "" || r.leases[1].sums[wh] == r.leases[2].sums[wh] {
		t.Error("the 409 retry declared the wallet head's pre-settle sum: the third fold changed its bytes")
	}
}

// H4: a tombstone in a flush and one through delRef both declare the empty sum and land as empty bodies.
func TestHeadSums_H4ATombstoneDeclaresTheEmptySum(t *testing.T) {
	r := hsFixture(t, true)
	name, pass := "hstomb", "head sums tombstone passphrase"
	tomb := "ref/" + profileRefV2(name+"#gone", pass)
	dataHead, dataBlob, failed := hsSeal(t, name, pass, nil, func() { putRef("s3", strings.TrimPrefix(tomb, "ref/"), "") })
	if failed {
		t.Fatal("the flush failed")
	}
	if b, ok := r.stored(tomb); !ok || len(b) != 0 {
		t.Fatal("the flush's tombstone did not land as an empty body")
	}
	r.mu.Lock()
	if len(r.leases) != 1 {
		r.mu.Unlock()
		t.Fatalf("%d lease(s), want 1", len(r.leases))
	}
	r.leaseSums(0, r.leases[0], r.wantSums(dataHead, dataBlob, tomb))
	r.mu.Unlock()

	other := profileRefV2(name+"#other", pass)
	if err := delRef("s3", other, profileRefV2(name, pass), nil); err != nil {
		t.Fatalf("delRef: %v", err)
	}
	if b, ok := r.stored("ref/" + other); !ok || len(b) != 0 {
		t.Error("delRef's tombstone did not land as an empty body")
	}
	r.noBadDigest()
	r.boundHeadPuts()
	r.mu.Lock()
	defer r.mu.Unlock()
	seen := false
	for _, p := range r.posts {
		if p.ref == "ref/"+other {
			seen = true
			if !p.hasSum || p.sum != hsEmptySum {
				t.Errorf("delRef's POST /cap declared sum %q (present %v), want the empty body's %s", p.sum, p.hasSum, hsEmptySum)
			}
		}
	}
	if !seen {
		t.Error("delRef sent no POST /cap")
	}
}

// H5: a 403 on a head PUT re-mints through POST /cap declaring the sum of the same bytes, and the resend lands bound.
func TestHeadSums_H5AReMintDeclaresTheSameBytes(t *testing.T) {
	fastRetries(t)
	r := hsFixture(t, true)
	name, pass := "hsremint", "head sums re-mint passphrase"
	dataHead := "ref/" + profileRefV2(name, pass)
	var once sync.Once
	capStorePutStatus = func(key string, hdr http.Header) (int, string) {
		code := 0
		if key == dataHead {
			once.Do(func() { code = http.StatusForbidden })
		}
		if code != 0 {
			return code, sigMismatchBody
		}
		return 0, ""
	}
	_, _, failed := hsSeal(t, name, pass, nil, nil)
	if failed {
		t.Fatal("the flush failed")
	}
	r.noBadDigest()
	r.boundHeadPuts()
	b, ok := r.stored(dataHead)
	if !ok {
		t.Fatal("the data head did not land after the re-mint")
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	seen := false
	for _, p := range r.posts {
		if p.ref == dataHead {
			seen = true
			if !p.hasSum || p.sum != hsSum(b) {
				t.Errorf("the head's POST /cap declared sum %q (present %v), want %q: the bytes its PUT sends", p.sum, p.hasSum, hsSum(b))
			}
		}
		if strings.HasPrefix(p.ref, "blob/") && p.hasSum {
			t.Error("a blob re-mint declared a sum: its key binds it")
		}
	}
	if !seen {
		t.Error("the refused head was never re-minted through POST /cap")
	}
}

// H6: today's gateway (no cap_headers for a ref, POST /cap 405). Every head PUT is byte for byte today's: Content-MD5
// of the body and no x-amz header, also delRef's tombstone, re-minted through the GET fallback.
func TestHeadSums_H6AnOlderGatewaySendsTodaysPuts(t *testing.T) {
	r := hsFixture(t, false)
	name, pass := "hsolder", "head sums older gateway passphrase"
	dataHead, _, failed := hsSeal(t, name, pass, nil, nil)
	if failed {
		t.Fatal("the flush failed")
	}
	if _, ok := r.stored(dataHead); !ok {
		t.Fatal("the data head did not land")
	}
	other := profileRefV2(name+"#other", pass)
	if err := delRef("s3", other, profileRefV2(name, pass), nil); err != nil {
		t.Fatalf("delRef through the GET fallback: %v", err)
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	heads := 0
	for _, p := range r.puts {
		if !strings.HasPrefix(p.key, "ref/") {
			continue
		}
		heads++
		m := md5.Sum(p.body)
		if p.hdr.Get("Content-MD5") != base64.StdEncoding.EncodeToString(m[:]) || hasAmzHeader(p.hdr) || p.hdr.Get("If-None-Match") != "" {
			t.Errorf("a head PUT changed shape against an older gateway: %v", p.hdr)
		}
	}
	if heads != 3 {
		t.Errorf("%d head PUT(s), want the data head, the wallet head and delRef's tombstone", heads)
	}
	if len(r.posts) == 0 {
		t.Error("delRef sent no POST /cap before its GET fallback")
	}
}

// H7: a throwaway's seal takes the legacy paid lease, which declares the sums of its heads.
func TestHeadSums_H7AThrowawayLeaseDeclaresItsHeads(t *testing.T) {
	r := hsFixture(t, true)
	hsWallet(t, &Wallet{Tokens: []Token{{Denom: "1GBmo", Nonce: "hsthrow", Exp: 1 << 62, Sig: "sig"}}})
	head := profileRefV2("hsthrowaway", "head sums throwaway passphrase")
	bn := capBegin()
	h := postBlob("s3", []byte("head sums throwaway blob"))
	putRef("s3", head, h)
	if didPanic(func() { capFlush(bn) }) {
		t.Fatal("the throwaway flush failed")
	}
	r.noBadDigest()
	if n := r.boundHeadPuts(); n != 1 {
		t.Errorf("%d head PUT(s), want 1", n)
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.leases) != 1 || r.leases[0].free || r.leases[0].profile != "" {
		t.Fatalf("%d lease(s), want the one profile-less paid lease", len(r.leases))
	}
	r.leaseSums(0, r.leases[0], func(k string, _ hsLease) string {
		b, _ := r.stored(k)
		return hsSum(b)
	})
}

// hsWallet saves w as the test's wallet and marks its generation restored, so the fold may publish it.
func hsWallet(t *testing.T, w *Wallet) {
	t.Helper()
	wp := os.Getenv("NOWHERE_WALLET")
	if err := saveWallet(wp, w); err != nil {
		t.Fatal(err)
	}
	if err := markWalletRestoreLanded(wp, walletGeneration(wp)); err != nil {
		t.Fatal(err)
	}
}
