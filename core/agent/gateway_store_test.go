package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"regexp"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

// twoStoreFake is one gateway together with the store its caps point at. Everything it holds is its own, so a request
// that went to the wrong one of three fakes shows in that fake's log (mockCapStore's hooks are package globals and
// cannot tell two apart).
type twoStoreFake struct {
	srv *httptest.Server

	mu     sync.Mutex
	objs   map[string][]byte
	log    []string      // one entry per request: method, route, and a /caps body's op or a ranged GET's mark
	mints  []capBoundReq // the POST /cap bodies, in order
	getNo  int           // object GETs so far
	putNo  int           // object PUTs so far
	refuse func(method string, n int) bool

	capsKeys   []int            // how many keys each /caps body named, in order
	refuseCaps func(n int) bool // answers 500 to the n-th /caps
	emptyCaps  bool             // answers a /caps with no cap in it
	noTTL      bool             // leaves the lifetime out of a /caps reply
}

func newTwoStoreFake(t *testing.T, objs map[string][]byte) *twoStoreFake {
	t.Helper()
	f := &twoStoreFake{objs: map[string][]byte{}}
	for k, v := range objs {
		f.objs[k] = v
	}
	f.srv = httptest.NewServer(http.HandlerFunc(f.serve))
	t.Cleanup(f.srv.Close)
	return f
}

func (f *twoStoreFake) serve(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	f.mu.Lock()
	defer f.mu.Unlock()
	entry := r.Method + " " + r.URL.Path
	switch entry {
	case "POST /caps":
		var q struct {
			Op   string   `json:"op"`
			Refs []string `json:"refs"`
		}
		_ = json.Unmarshal(body, &q)
		f.log = append(f.log, entry+" "+q.Op)
		f.capsKeys = append(f.capsKeys, len(q.Refs))
		if f.refuseCaps != nil && f.refuseCaps(len(f.capsKeys)) {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		resp := capsResp{Caps: map[string]string{}, TTLSeconds: 60}
		if f.noTTL {
			resp.TTLSeconds = 0
		}
		for _, k := range q.Refs {
			if !f.emptyCaps {
				resp.Caps[k] = f.srv.URL + "/obj/" + k
			}
		}
		_ = json.NewEncoder(w).Encode(resp)
	case "POST /cap":
		f.log = append(f.log, entry)
		var q capBoundReq
		_ = json.Unmarshal(body, &q)
		f.mints = append(f.mints, q)
		resp := capBoundResp{URL: f.srv.URL + "/obj/" + q.Ref}
		if strings.HasPrefix(q.Ref, "blob/") {
			resp.Headers = map[string]string{"If-None-Match": "*"}
		}
		_ = json.NewEncoder(w).Encode(resp)
	default:
		key, isObj := strings.CutPrefix(r.URL.Path, "/obj/")
		if !isObj {
			f.log = append(f.log, entry)
			w.WriteHeader(http.StatusNotFound)
			return
		}
		switch r.Method {
		case http.MethodGet:
			f.log = append(f.log, "GET /obj"+map[bool]string{true: " range"}[r.Header.Get("Range") == "bytes=0-0"])
			f.getNo++
			if f.refuse != nil && f.refuse(r.Method, f.getNo) {
				w.WriteHeader(http.StatusForbidden)
				return
			}
			b, ok := f.objs[key]
			if !ok {
				w.WriteHeader(http.StatusNotFound)
				return
			}
			http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(b)) // answers a Range with its Content-Range
		case http.MethodPut:
			f.log = append(f.log, "PUT /obj")
			f.putNo++
			// A blob's cap signs If-None-Match, so a PUT without it is refused as the store refuses one.
			unsigned := strings.HasPrefix(key, "blob/") && r.Header.Get("If-None-Match") != "*"
			if unsigned || (f.refuse != nil && f.refuse(r.Method, f.putNo)) {
				w.WriteHeader(http.StatusForbidden)
				return
			}
			f.objs[key] = body
		default:
			f.log = append(f.log, r.Method+" /obj")
			w.WriteHeader(http.StatusMethodNotAllowed)
		}
	}
}

func (f *twoStoreFake) requests() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.log...)
}

func (f *twoStoreFake) count(entry string) int {
	n := 0
	for _, e := range f.requests() {
		if e == entry {
			n++
		}
	}
	return n
}

// batches is how many keys each /caps so far named.
func (f *twoStoreFake) batches() []int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]int(nil), f.capsKeys...)
}

func (f *twoStoreFake) object(key string) ([]byte, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	b, ok := f.objs[key]
	return b, ok
}

func (f *twoStoreFake) wantSilent(t *testing.T, who string) {
	t.Helper()
	if l := f.requests(); len(l) != 0 {
		t.Errorf("the %s gateway was asked %q, want nothing", who, l)
	}
}

// twoStores stands up the source, the destination and a third gateway that GATEWAY_URL names, and builds the move's
// two stores.
func twoStores(t *testing.T, srcObjs, dstObjs map[string][]byte) (src, dst, process *twoStoreFake, r storeReader, w storeWriter) {
	t.Helper()
	src, dst, process = newTwoStoreFake(t, srcObjs), newTwoStoreFake(t, dstObjs), newTwoStoreFake(t, nil)
	t.Setenv("GATEWAY_URL", process.srv.URL)
	t.Setenv("S3_ACCESS_KEY", "")
	resetCache := func() {
		capReadMu.Lock()
		capReadCache = map[string]capEntry{}
		capReadMu.Unlock()
	}
	resetCache()
	oldRetry := s3RetryBase
	s3RetryBase = time.Millisecond
	t.Cleanup(func() { s3RetryBase = oldRetry; resetCache() })
	r, w, err := moveStores(src.srv.URL, dst.srv.URL)
	if err != nil {
		t.Fatalf("moveStores: %v", err)
	}
	return src, dst, process, r, w
}

func TestTwoStores_ReadsGoOnlyToTheSource(t *testing.T) {
	const key = "ref/two-stores-reads"
	atSrc, atDst := []byte("the source's bytes"), []byte("destination")
	src, dst, process, r, w := twoStores(t, map[string][]byte{key: atSrc}, map[string][]byte{key: atDst})

	if b, ok := r.get(key); !ok || !bytes.Equal(b, atSrc) {
		t.Errorf("the reader's get = %q, %v, want the source's bytes", b, ok)
	}
	if b, ok := r.getStrict(key); !ok || !bytes.Equal(b, atSrc) {
		t.Errorf("the reader's getStrict = %q, %v, want the source's bytes", b, ok)
	}
	if n := r.size(key); n != int64(len(atSrc)) {
		t.Errorf("the reader's size = %d, want the source's %d", n, len(atSrc))
	}
	want := []string{"POST /caps read", "GET /obj", "GET /obj", "GET /obj range"} // one cap, kept for the three reads
	if got := src.requests(); !reflect.DeepEqual(got, want) {
		t.Errorf("the source logged %q, want %q", got, want)
	}
	dst.wantSilent(t, "destination") // nothing has read the writer yet

	before := len(src.requests()) // the count seen, not len(want): a missing request is already reported above
	if b, ok := w.get(key); !ok || !bytes.Equal(b, atDst) {
		t.Errorf("the writer's get = %q, %v, want the destination's bytes", b, ok)
	}
	if got := src.requests(); len(got) != before {
		t.Errorf("the writer's read reached the source: it had %d requests before, its log is now %q", before, got)
	}
	process.wantSilent(t, "process's")
	capReadMu.Lock()
	_, cached := capReadCache[key]
	capReadMu.Unlock()
	if cached {
		t.Error("a named store's cap is in capReadCache, which one key shares between both stores")
	}
}

func TestTwoStores_WritesGoOnlyToTheDestination(t *testing.T) {
	src, dst, process, _, w := twoStores(t, nil, nil)
	const profile = "two-stores-writer"
	for key, data := range map[string][]byte{
		"blob/two-stores-writes": []byte("a sealed chunk"),
		"ref/two-stores-writes":  []byte("a head"),
	} {
		u, h, err := w.mint(key, profile, nil, bodySum(data))
		if err != nil {
			t.Fatalf("mint %s: %v", key, err)
		}
		if err := w.put(key, u, h, data, profile, nil); err != nil {
			t.Fatalf("put %s: %v", key, err)
		}
		if b, ok := dst.object(key); !ok || !bytes.Equal(b, data) {
			t.Errorf("the destination holds %q, %v under %s, want %q", b, ok, key, data)
		}
	}
	if m, p := dst.count("POST /cap"), dst.count("PUT /obj"); m != 2 || p != 2 {
		t.Errorf("the destination saw %d mints and %d PUTs, want 2 and 2", m, p)
	}
	src.wantSilent(t, "source")
	process.wantSilent(t, "process's")
}

func TestTwoStores_RemintGoesToTheDestination(t *testing.T) {
	src, dst, process, _, w := twoStores(t, nil, nil)
	dst.refuse = func(method string, n int) bool { return method == http.MethodPut && n == 1 }
	const key, profile = "ref/two-stores-remint", "two-stores-remint"
	data := []byte("a head whose first cap went stale")
	u, h, err := w.mint(key, profile, nil, bodySum(data))
	if err != nil {
		t.Fatalf("mint: %v", err)
	}
	if err := w.put(key, u, h, data, profile, nil); err != nil {
		t.Errorf("put after one 403: %v", err)
	}
	if b, ok := dst.object(key); !ok || !bytes.Equal(b, data) {
		t.Errorf("the destination holds %q, %v, want the bytes put", b, ok)
	}
	want := []string{"POST /cap", "PUT /obj", "POST /cap", "PUT /obj"}
	if got := dst.requests(); !reflect.DeepEqual(got, want) {
		t.Errorf("the destination logged %q, want %q", got, want)
	}
	for i, m := range dst.mints {
		if m.Ref != key || m.Profile != profile || m.Sum != bodySum(data) {
			t.Errorf("mint %d did not carry the key, the profile and the body's sum: %+v", i+1, m)
		}
	}
	src.wantSilent(t, "source")
	process.wantSilent(t, "process's")
}

func TestTwoStores_StaleCapIsAskedAgain(t *testing.T) {
	const key = "ref/two-stores-stale"
	data := []byte("read on the second cap")
	src, dst, process, r, _ := twoStores(t, map[string][]byte{key: data}, nil)
	src.refuse = func(method string, n int) bool { return n == 1 }
	if b, ok := r.get(key); !ok || !bytes.Equal(b, data) {
		t.Errorf("get after one 403 = %q, %v, want the source's bytes", b, ok)
	}
	want := []string{"POST /caps read", "GET /obj", "POST /caps read", "GET /obj"}
	if got := src.requests(); !reflect.DeepEqual(got, want) {
		t.Errorf("the source logged %q, want %q", got, want)
	}

	src.mu.Lock()
	src.refuse = func(string, int) bool { return true }
	src.mu.Unlock()
	if b, ok := r.get(key); ok {
		t.Errorf("get with every GET refused = %q, want absence", b)
	}
	var ok bool
	if err := recovered(func() { _, ok = r.getStrict(key) }); err == nil {
		t.Errorf("getStrict with every GET refused returned ok=%v, want a failed read", ok)
	}
	dst.wantSilent(t, "destination")
	process.wantSilent(t, "process's")
}

// namedCaps is the capSource behind r, whose kept caps a test looks at or ages.
func namedCaps(t *testing.T, r storeReader) *gatewayStore {
	t.Helper()
	s, ok := r.src.(*gatewayStore)
	if !ok {
		t.Fatalf("the reader's capSource is a %T, want a *gatewayStore", r.src)
	}
	return s
}

func (s *gatewayStore) kept(key string) (capEntry, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	e, ok := s.caps[key]
	return e, ok
}

// age sets the kept cap of key back past its expiry.
func (s *gatewayStore) age(key string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	e := s.caps[key]
	e.exp = time.Now().Add(-time.Second)
	s.caps[key] = e
}

// batchKeys is 1,300 blob keys, and an object under one key of each of the three batches they make.
func batchKeys(name string) (keys, probes []string, objs map[string][]byte) {
	for i := 0; i < 1300; i++ {
		keys = append(keys, fmt.Sprintf("blob/%s-%04d", name, i))
	}
	probes = []string{keys[0], keys[600], keys[1299]}
	objs = map[string][]byte{}
	for _, k := range probes {
		objs[k] = []byte("the bytes of " + k)
	}
	return keys, probes, objs
}

func TestTwoStores_PrefetchAsksInBatches(t *testing.T) {
	keys, probes, objs := batchKeys("two-stores-batches")
	src, dst, process, r, _ := twoStores(t, objs, nil)
	if !r.prefetch(nil) || len(src.requests()) != 0 {
		t.Errorf("a prefetch of no keys failed or asked the source %q", src.requests())
	}
	if !r.prefetch(keys) {
		t.Error("prefetch = false, want true")
	}
	want := []int{512, 512, 276}
	if got := src.batches(); !reflect.DeepEqual(got, want) {
		t.Errorf("the /caps bodies named %v keys, want %v", got, want)
	}
	for _, k := range probes {
		if b, ok := r.get(k); !ok || !bytes.Equal(b, objs[k]) {
			t.Errorf("get %s = %q, %v, want its bytes", k, b, ok)
		}
	}
	if got := src.batches(); !reflect.DeepEqual(got, want) {
		t.Errorf("after the reads the /caps bodies named %v keys, want still %v", got, want)
	}
	dst.wantSilent(t, "destination")
	process.wantSilent(t, "process's")
	capReadMu.Lock()
	defer capReadMu.Unlock()
	for _, k := range keys {
		if _, cached := capReadCache[k]; cached {
			t.Fatalf("a named store's prefetched cap for %s is in capReadCache", k)
		}
	}
}

func TestTwoStores_EachStoreKeepsItsOwnCaps(t *testing.T) {
	const key = "blob/two-stores-own-caps"
	atSrc, atDst := []byte("the source's chunk"), []byte("the destination's chunk")
	src, dst, process, r, w := twoStores(t, map[string][]byte{key: atSrc}, map[string][]byte{key: atDst})
	if !r.prefetch([]string{key}) || !w.prefetch([]string{key}) {
		t.Error("a prefetch failed")
	}
	if b, ok := r.get(key); !ok || !bytes.Equal(b, atSrc) {
		t.Errorf("the reader's get = %q, %v, want the source's bytes", b, ok)
	}
	if b, ok := w.get(key); !ok || !bytes.Equal(b, atDst) {
		t.Errorf("the writer's get = %q, %v, want the destination's bytes", b, ok)
	}
	want := []string{"POST /caps read", "GET /obj"}
	for who, f := range map[string]*twoStoreFake{"source": src, "destination": dst} {
		if got := f.requests(); !reflect.DeepEqual(got, want) {
			t.Errorf("the %s logged %q, want %q", who, got, want)
		}
	}
	process.wantSilent(t, "process's")
}

func TestTwoStores_StaleCapAfterAPrefetchIsAskedAgain(t *testing.T) {
	const key = "blob/two-stores-stale-prefetch"
	data := []byte("read on the cap after the prefetched one")
	src, dst, process, r, _ := twoStores(t, map[string][]byte{key: data}, nil)
	src.refuse = func(method string, n int) bool { return n == 1 }
	if !r.prefetch([]string{key}) {
		t.Error("prefetch = false, want true")
	}
	if b, ok := r.get(key); !ok || !bytes.Equal(b, data) {
		t.Errorf("get after one 403 = %q, %v, want the source's bytes", b, ok)
	}
	want := []string{"POST /caps read", "GET /obj", "POST /caps read", "GET /obj"}
	if got := src.requests(); !reflect.DeepEqual(got, want) {
		t.Errorf("the source logged %q, want %q", got, want)
	}
	dst.wantSilent(t, "destination")
	process.wantSilent(t, "process's")
}

func TestTwoStores_ExpiredCapIsAskedAgain(t *testing.T) {
	const key, other, noTTL = "blob/two-stores-expired", "blob/two-stores-expired-next", "blob/two-stores-expired-no-ttl"
	data := []byte("read on a cap that has not expired")
	src, _, _, r, _ := twoStores(t, map[string][]byte{key: data}, nil)
	s := namedCaps(t, r)
	// wantLife runs ask and requires key's kept cap to expire life after it: neither before that nor after.
	wantLife := func(what, key string, life time.Duration, ask func()) {
		t.Helper()
		t0 := time.Now()
		ask()
		t1 := time.Now()
		e, ok := s.kept(key)
		if !ok || e.exp.Before(t0.Add(life)) || e.exp.After(t1.Add(life)) {
			t.Errorf("%s: kept=%v, expires %v after the call, want %v", what, ok, e.exp.Sub(t0), life)
		}
	}
	prefetch := func(key string) {
		if !r.prefetch([]string{key}) {
			t.Errorf("prefetch %s = false, want true", key)
		}
	}
	wantLife("a prefetched cap of 60 s", key, 45*time.Second, func() { prefetch(key) })

	s.age(key)
	wantLife("a cap asked for alone", key, 30*time.Second, func() {
		if b, ok := r.get(key); !ok || !bytes.Equal(b, data) {
			t.Errorf("get on an expired cap = %q, %v, want the source's bytes", b, ok)
		}
	})
	if n := src.count("POST /caps read"); n != 2 {
		t.Errorf("the source was asked for caps %d times, want 2: the prefetch and the expired cap's read", n)
	}

	s.age(key)
	prefetch(other)
	if _, ok := s.kept(key); ok {
		t.Error("an expired cap is still held after the next batch")
	}
	if _, ok := s.kept(other); !ok {
		t.Error("the next batch's own cap is not held")
	}

	src.mu.Lock()
	src.noTTL = true
	src.mu.Unlock()
	wantLife("a prefetched cap with no lifetime named", noTTL, 22500*time.Millisecond, func() { prefetch(noTTL) })
}

func TestTwoStores_FailedBatchFallsBack(t *testing.T) {
	keys, probes, objs := batchKeys("two-stores-failed-batch")
	src, dst, process, r, _ := twoStores(t, objs, nil)
	src.refuseCaps = func(n int) bool { return n == 2 }
	if r.prefetch(keys) {
		t.Error("prefetch = true with its second batch refused, want false")
	}
	if got, want := src.batches(), []int{512, 512}; !reflect.DeepEqual(got, want) {
		t.Errorf("the /caps bodies named %v keys, want %v and no third batch", got, want)
	}
	for _, k := range probes {
		if b, ok := r.get(k); !ok || !bytes.Equal(b, objs[k]) {
			t.Errorf("get %s = %q, %v, want its bytes", k, b, ok)
		}
	}
	if got, want := src.batches(), []int{512, 512, 1, 1}; !reflect.DeepEqual(got, want) {
		t.Errorf("after the reads the /caps bodies named %v keys, want %v: the first batch's caps are kept", got, want)
	}

	src.mu.Lock()
	src.capsKeys, src.emptyCaps = nil, true
	src.mu.Unlock()
	if r.prefetch(keys) {
		t.Error("prefetch = true with an empty first batch, want false")
	}
	if got, want := src.batches(), []int{512}; !reflect.DeepEqual(got, want) {
		t.Errorf("the /caps bodies named %v keys, want %v: an empty batch is the last", got, want)
	}
	dst.wantSilent(t, "destination")
	process.wantSilent(t, "process's")
}

// lockProbe is a gateway client's transport that notes a request sent while the store's mutex was held.
type lockProbe struct {
	s          *gatewayStore
	sent, held int
}

func (p *lockProbe) RoundTrip(req *http.Request) (*http.Response, error) {
	p.sent++
	if p.s.mu.TryLock() {
		p.s.mu.Unlock()
	} else {
		p.held++
	}
	return http.DefaultTransport.RoundTrip(req)
}

func TestTwoStores_NoRequestHoldsTheLock(t *testing.T) {
	_, _, _, r, _ := twoStores(t, nil, nil)
	s := namedCaps(t, r)
	p := &lockProbe{s: s}
	s.gw.hc.Transport = p
	if _, err := s.readURL("blob/two-stores-lock-one"); err != nil {
		t.Errorf("readURL: %v", err)
	}
	if !s.prefetch([]string{"blob/two-stores-lock-batch"}) {
		t.Error("prefetch = false, want true")
	}
	if p.sent != 2 || p.held != 0 {
		t.Errorf("%d requests, %d with the store's mutex held, want 2 and 0: a copy's parallel reads would wait", p.sent, p.held)
	}
}

// The source is read only by construction: a storeReader is one capSource, three reads and a prefetch of read caps,
// and a capSource can give a read URL, drop one or ask for many.
func TestStoreReaderHasNoWritePath(t *testing.T) {
	writes := regexp.MustCompile(`(?i)writeCap|capPut|lease|postJSON`)
	var fields, sourceMethods, methods []string
	for name, src := range agentSources(t) {
		if strings.HasSuffix(name, "_test.go") || !(strings.Contains(src, "storeReader") || strings.Contains(src, "capSource")) {
			continue
		}
		fset := token.NewFileSet()
		file, err := parser.ParseFile(fset, name, src, 0)
		if err != nil {
			t.Fatal(err)
		}
		text := func(n ast.Node) string { return src[fset.Position(n.Pos()).Offset:fset.Position(n.End()).Offset] }
		for _, d := range file.Decls {
			switch d := d.(type) {
			case *ast.GenDecl:
				for _, s := range d.Specs {
					ts, ok := s.(*ast.TypeSpec)
					if !ok {
						continue
					}
					if st, ok := ts.Type.(*ast.StructType); ok && ts.Name.Name == "storeReader" {
						for _, f := range st.Fields.List {
							fields = append(fields, text(f))
						}
					}
					if it, ok := ts.Type.(*ast.InterfaceType); ok && ts.Name.Name == "capSource" {
						for _, m := range it.Methods.List {
							sourceMethods = append(sourceMethods, text(m))
						}
					}
				}
			case *ast.FuncDecl:
				if d.Recv == nil || strings.TrimPrefix(text(d.Recv.List[0].Type), "*") != "storeReader" {
					continue
				}
				methods = append(methods, d.Name.Name)
				if m := writes.FindString(text(d.Body)); m != "" {
					t.Errorf("storeReader.%s names %s: a reader must not reach a write", d.Name.Name, m)
				}
			}
		}
	}
	sort.Strings(methods)
	if want := []string{"src capSource"}; !reflect.DeepEqual(fields, want) {
		t.Errorf("storeReader's fields are %q, want %q", fields, want)
	}
	if want := []string{"get", "getStrict", "prefetch", "size"}; !reflect.DeepEqual(methods, want) {
		t.Errorf("storeReader's methods are %q, want %q", methods, want)
	}
	if want := []string{"readURL(key string) (string, error)", "invalidate(key string)", "prefetch(keys []string) bool"}; !reflect.DeepEqual(sourceMethods, want) {
		t.Errorf("capSource's methods are %q, want %q", sourceMethods, want)
	}
}

func TestMoveStores_RefusesOneGatewayTwice(t *testing.T) {
	const a, b = "https://gw-a.invalid", "https://gw-b.invalid"
	for _, c := range []struct{ src, dst string }{
		{a, a}, {a + "/", a}, {a, a + "/"}, {"", b}, {a, ""}, {"", ""}, {"/", b},
	} {
		r, w, err := moveStores(c.src, c.dst)
		if err == nil {
			t.Errorf("moveStores(%q, %q) was accepted", c.src, c.dst)
			continue
		}
		if r.src != nil || w.src != nil || w.gw != nil {
			t.Errorf("moveStores(%q, %q) refused and still returned a store", c.src, c.dst)
		}
		if s := fmt.Sprint(err); strings.Contains(s, "://") || strings.Contains(s, "gw-") {
			t.Errorf("the refusal prints a gateway: %q", s)
		}
	}
	if _, _, err := moveStores(a, b+"/"); err != nil {
		t.Errorf("two gateways were refused: %v", err)
	}
}
