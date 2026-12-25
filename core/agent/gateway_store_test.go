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
		caps := map[string]string{}
		for _, k := range q.Refs {
			caps[k] = f.srv.URL + "/obj/" + k
		}
		_ = json.NewEncoder(w).Encode(capsResp{Caps: caps, TTLSeconds: 60})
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
	want := []string{"POST /caps read", "GET /obj", "POST /caps read", "GET /obj", "POST /caps read", "GET /obj range"}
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

// The source is read only by construction: a storeReader is one capSource and three reads, and a capSource can give a
// read URL or drop one.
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
	if want := []string{"get", "getStrict", "size"}; !reflect.DeepEqual(methods, want) {
		t.Errorf("storeReader's methods are %q, want %q", methods, want)
	}
	if want := []string{"readURL(key string) (string, error)", "invalidate(key string)"}; !reflect.DeepEqual(sourceMethods, want) {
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
