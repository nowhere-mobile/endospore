package main

// NWP-20261128-02: the store client's lazy setup returns what it read under its lock. Before this slice every caller of
// s3Init read s3client and s3bucket after s3Init had dropped s3InitMu, inside a retry closure, while applyStoreConf and
// applyManagedStore set s3client to nil under that lock (and wrote the S3_* environment outside it). A store switch
// during a store call was an unsynchronised read, a nil *minio.Client dereference, or one store's client paired with
// the other store's bucket.
//
// R1 (TestS3InitRace_StoreSwitchDuringStoreCalls) runs store calls against concurrent SET-STORE switches between two
// fake stores; run it with -race (test-race.sh, test-s3-init-race.sh). R2 (TestS3InitGlobalsOnlyInSetupAndResets) is
// the deterministic half: a go/ast scan that keeps the two globals inside s3Init and the two resets.
//
// NWP-20261218-21: R1 orders the switches and the store calls by events, not by timing. Each switch applies its own
// access key, and the switcher waits (up to s3irSwitchWait) until the store it switched to gets a request signed with
// that key. The workers keep calling until the switcher closes its done channel. Why: on 2026-11-25, under load on the
// build box, R1 failed with "store b got no request: the switch did not move a store call there" and then passed 10 of
// 10 alone. The 80 switches had no reference to the workers, so they could all finish before one call reached store b.

import (
	"crypto/md5"
	"encoding/hex"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime/debug"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/minio/minio-go/v7"
)

// s3irStore is a fake S3 store with one bucket. It answers HEAD of its bucket, HEAD/GET of an object (404 for one it
// does not hold) and PUT (200 with an ETag), and records "METHOD /path" of every request. It does not refuse a
// request for another bucket: the test reads the recorded paths, so a cross-store request is a named failure. It also
// counts the requests signed with each access key, and signals hit after each request, so R1 can wait for the first
// request a switch sent to it.
type s3irStore struct {
	name   string
	bucket string
	mu     sync.Mutex
	objs   map[string][]byte
	paths  []string
	byKey  map[string]int // access key of the SigV4 Credential -> requests signed with it
	hit    chan struct{}  // capacity 1; a send after each request, dropped when one is pending
	srv    *httptest.Server
}

// s3irSwitchWait bounds R1's wait, after one switch, for the first request that switch sent to its store. A pass
// waits about 10 ms per switch, so the bound costs nothing on a pass; only a switch that moves no call waits it out.
// It is 10 s, not 2 s: a CPU-quota stall on a loaded farm runner can last longer than 2 s.
const s3irSwitchWait = 10 * time.Second

func newS3irStore(t *testing.T, name, bucket string) *s3irStore {
	t.Helper()
	s := &s3irStore{name: name, bucket: bucket, objs: map[string][]byte{}, byKey: map[string]int{}}
	s.hit = make(chan struct{}, 1)
	s.srv = httptest.NewServer(http.HandlerFunc(s.serve))
	t.Cleanup(s.srv.Close)
	return s
}

func (s *s3irStore) serve(w http.ResponseWriter, r *http.Request) {
	var body []byte
	if r.Method == http.MethodPut {
		body, _ = io.ReadAll(r.Body)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.paths = append(s.paths, r.Method+" "+r.URL.Path)
	s.byKey[s3irAccessKey(r)]++
	select {
	case s.hit <- struct{}{}:
	default:
	}
	p := strings.TrimPrefix(r.URL.Path, "/")
	bk, key, _ := strings.Cut(p, "/")
	if key == "" { // the bucket itself
		if r.Method == http.MethodHead && bk == s.bucket {
			w.WriteHeader(http.StatusOK)
			return
		}
		w.WriteHeader(http.StatusNotFound)
		return
	}
	switch r.Method {
	case http.MethodPut:
		s.objs[key] = body
		sum := md5.Sum(body)
		w.Header().Set("ETag", `"`+hex.EncodeToString(sum[:])+`"`)
		w.WriteHeader(http.StatusOK)
	case http.MethodHead, http.MethodGet:
		data, ok := s.objs[key]
		if !ok {
			if r.Method == http.MethodHead {
				w.WriteHeader(http.StatusNotFound)
				return
			}
			w.Header().Set("Content-Type", "application/xml")
			w.WriteHeader(http.StatusNotFound)
			fmt.Fprintf(w, "<Error><Code>NoSuchKey</Code><Message>no such key</Message><Key>%s</Key><BucketName>%s</BucketName></Error>", key, bk)
			return
		}
		sum := md5.Sum(data)
		w.Header().Set("ETag", `"`+hex.EncodeToString(sum[:])+`"`)
		w.Header().Set("Content-Length", fmt.Sprint(len(data)))
		w.Header().Set("Last-Modified", time.Unix(1700000000, 0).UTC().Format(http.TimeFormat))
		w.Header().Set("Content-Type", "application/octet-stream")
		w.WriteHeader(http.StatusOK)
		if r.Method == http.MethodGet {
			w.Write(data)
		}
	default:
		w.WriteHeader(http.StatusMethodNotAllowed)
	}
}

func (s *s3irStore) seen() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.paths...)
}

// s3irAccessKey is the access key of a SigV4 Authorization header ("... Credential=<ak>/<date>/..."), or "".
func s3irAccessKey(r *http.Request) string {
	_, cred, ok := strings.Cut(r.Header.Get("Authorization"), "Credential=")
	if !ok {
		return ""
	}
	ak, _, _ := strings.Cut(cred, "/")
	return ak
}

// signedWith is the number of requests the store got that were signed with access key ak.
func (s *s3irStore) signedWith(ak string) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.byKey[ak]
}

// waitSignedWith waits until the store got a request signed with ak, for up to max. It reports whether one came.
func (s *s3irStore) waitSignedWith(ak string, max time.Duration) bool {
	deadline := time.NewTimer(max)
	defer deadline.Stop()
	for s.signedWith(ak) == 0 {
		select {
		case <-s.hit:
		case <-deadline.C:
			return s.signedWith(ak) > 0
		}
	}
	return true
}

func (s *s3irStore) hold(key string, data []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.objs[key] = data
}

// apply switches to the store with access key ak (nwtest-ak-<name>-<gen>), so its requests are told from those of
// a client an earlier switch built.
func (s *s3irStore) apply(gen int) (ak string, err error) {
	ak = fmt.Sprintf("nwtest-ak-%s-%d", s.name, gen)
	return ak, applyStoreConf(s.srv.URL, "us-east-1", s.bucket, ak, "nwtest-sk-"+s.name)
}

// checkOwnBucket: every request the store got names its own bucket, as /<bucket> or /<bucket>/<key>.
func (s *s3irStore) checkOwnBucket(t *testing.T) int {
	t.Helper()
	paths := s.seen()
	for _, p := range paths {
		_, path, _ := strings.Cut(p, " ")
		if path != "/"+s.bucket && !strings.HasPrefix(path, "/"+s.bucket+"/") {
			t.Errorf("store %s (bucket %s) got a request for another bucket: %q", s.name, s.bucket, p)
		}
	}
	return len(paths)
}

// TestS3InitRace_StoreSwitchDuringStoreCalls is R1. Workers call s3Exists, s3GetMax and s3PutGuarded in a loop while
// one more goroutine switches the store between A and B with applyStoreConf. PASS: no panic, no DATA RACE under -race,
// and every request each store got names that store's own bucket.
//
// Each switch waits for a store call to reach the store it switched to: after switch i the switcher waits until that
// store got a request signed with switch i's access key, then makes the next switch. The workers run at least iters
// rounds each, and keep calling until the switcher is done. So the positive control (each store got requests) does not
// depend on timing: when it fails, a switch really did not move a store call.
//
// applyManagedStore is NOT in the concurrent loop. It unsets every S3_* variable, so a store call made after it
// builds a client against an empty endpoint, and check() panics in s3Init by design (a managed daemon makes no
// direct-S3 call). That panic would fail the fixed code too. Its reset is the same guarded write; R2 holds it as one of
// the only writers, and the sequential phase below runs it with no store call in flight.
func TestS3InitRace_StoreSwitchDuringStoreCalls(t *testing.T) {
	a := newS3irStore(t, "a", "nwtest-s3ir-a")
	b := newS3irStore(t, "b", "nwtest-s3ir-b")
	for _, s := range []*s3irStore{a, b} {
		s.hold("k-held", []byte("held"))
	}

	oldConf, oldBase, oldRetry := storeConfPath, s3RetryBase, minio.MaxRetry
	oldClient, oldBucket := s3client, s3bucket
	storeConfPath = filepath.Join(t.TempDir(), "nowhere.conf")
	s3RetryBase, minio.MaxRetry = time.Millisecond, 1
	t.Cleanup(func() {
		storeConfPath, s3RetryBase, minio.MaxRetry = oldConf, oldBase, oldRetry
		s3client, s3bucket = oldClient, oldBucket
	})
	// t.Setenv restores each variable after the test, also after applyStoreConf/applyManagedStore wrote it.
	t.Setenv("S3_ENDPOINT", a.srv.URL)
	t.Setenv("S3_REGION", "us-east-1")
	t.Setenv("S3_BUCKET", a.bucket)
	t.Setenv("S3_ACCESS_KEY", "nwtest-ak-a")
	t.Setenv("S3_SECRET_KEY", "nwtest-sk-a")
	t.Setenv("GATEWAY_URL", "")
	s3client = nil

	const workers, iters, switches = 4, 150, 80
	var wg sync.WaitGroup
	switcherDone := make(chan struct{})
	switching := func() bool {
		select {
		case <-switcherDone:
			return false
		default:
			return true
		}
	}
	call := func(w int) {
		defer wg.Done()
		defer func() {
			if r := recover(); r != nil {
				t.Errorf("worker %d panicked in a store call: %v\n%s", w, r, debug.Stack())
			}
		}()
		for i := 0; i < iters || switching(); i++ {
			s3Exists("k-held")
			s3Exists("k-miss")
			s3GetMax("k-held", 0)
			s3GetMax("k-miss", 0)
			if err := s3PutGuarded(fmt.Sprintf("k-put-%d-%d", w, i), []byte("put"), nil); err != nil {
				t.Errorf("worker %d: s3PutGuarded: %v", w, err)
				return
			}
		}
	}
	for w := 0; w < workers; w++ {
		wg.Add(1)
		go call(w)
	}
	wg.Add(1)
	go func() {
		defer wg.Done()
		defer close(switcherDone)
		defer func() {
			if r := recover(); r != nil {
				t.Errorf("the store switcher panicked: %v\n%s", r, debug.Stack())
			}
		}()
		for i := 0; i < switches; i++ {
			s := a
			if i%2 == 0 {
				s = b
			}
			ak, err := s.apply(i)
			if err != nil {
				t.Errorf("applyStoreConf(%s): %v", s.name, err)
				return
			}
			if !s.waitSignedWith(ak, s3irSwitchWait) {
				t.Errorf("switch %d to store %s: no request signed with %s reached store %s within %v: the switch did not move a store call there",
					i, s.name, ak, s.name, s3irSwitchWait)
				return
			}
		}
	}()
	wg.Wait()

	// Positive control: the switch really moved calls between the two stores.
	for _, s := range []*s3irStore{a, b} {
		if n := s.checkOwnBucket(t); n == 0 {
			t.Errorf("store %s got no request: the switch did not move a store call there", s.name)
		}
	}

	// Sequential managed phase: no store call is in flight.
	if err := applyManagedStore("http://127.0.0.1:1"); err != nil {
		t.Fatalf("applyManagedStore: %v", err)
	}
	if ep, gw := os.Getenv("S3_ENDPOINT"), os.Getenv("GATEWAY_URL"); ep != "" || gw == "" {
		t.Errorf("after applyManagedStore: S3_ENDPOINT=%q GATEWAY_URL=%q, want empty and set", ep, gw)
	}
	if s3client != nil {
		t.Errorf("applyManagedStore left the store client in place")
	}
	before := len(a.seen())
	if _, err := a.apply(switches); err != nil {
		t.Fatalf("applyStoreConf(a): %v", err)
	}
	t.Setenv("GATEWAY_URL", "")
	if !s3Exists("k-held") {
		t.Errorf("after the switch back to store a, s3Exists(k-held) = false")
	}
	if len(a.seen()) == before {
		t.Errorf("after the switch back to store a, store a got no request")
	}
	a.checkOwnBucket(t)
	b.checkOwnBucket(t)
}

// TestS3InitGlobalsOnlyInSetupAndResets is R2: in the package's non-test .go files, the identifiers s3client and
// s3bucket appear only inside s3Init, applyManagedStore and applyStoreConf, and in their own var declarations. Every
// other function must use the client and bucket that s3Init returns.
func TestS3InitGlobalsOnlyInSetupAndResets(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	allowed := map[string]bool{"s3Init": true, "applyManagedStore": true, "applyStoreConf": true}
	globals := map[string]bool{"s3client": true, "s3bucket": true}
	named := map[string]map[string]bool{} // allowed function -> globals it names
	declared := map[string]bool{}
	fset := token.NewFileSet()
	scanned := 0
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		af, err := parser.ParseFile(fset, f, nil, 0)
		if err != nil {
			t.Fatalf("parse %s: %v", f, err)
		}
		scanned++
		for _, d := range af.Decls {
			switch d := d.(type) {
			case *ast.FuncDecl:
				fn := d.Name.Name
				hits := map[string]token.Pos{}
				ast.Inspect(d, func(n ast.Node) bool {
					if id, ok := n.(*ast.Ident); ok && globals[id.Name] {
						if _, seen := hits[id.Name]; !seen {
							hits[id.Name] = id.Pos()
						}
					}
					return true
				})
				if allowed[fn] && d.Recv == nil {
					if named[fn] == nil {
						named[fn] = map[string]bool{}
					}
					for g := range hits {
						named[fn][g] = true
					}
					continue
				}
				var gs []string
				for g := range hits {
					gs = append(gs, g)
				}
				sort.Strings(gs)
				for _, g := range gs {
					t.Errorf("%s: %s names %s; product code must use the client and bucket s3Init returns", fset.Position(hits[g]), fn, g)
				}
			case *ast.GenDecl:
				for _, sp := range d.Specs {
					ast.Inspect(sp, func(n ast.Node) bool {
						if vs, ok := n.(*ast.ValueSpec); ok && d.Tok == token.VAR {
							for _, nm := range vs.Names {
								if globals[nm.Name] {
									declared[nm.Name] = true
								}
							}
							for _, v := range vs.Values {
								ast.Inspect(v, func(m ast.Node) bool {
									if id, ok := m.(*ast.Ident); ok && globals[id.Name] {
										t.Errorf("%s: a top-level declaration names %s", fset.Position(id.Pos()), id.Name)
									}
									return true
								})
							}
							return false
						}
						if id, ok := n.(*ast.Ident); ok && globals[id.Name] {
							t.Errorf("%s: a top-level declaration names %s", fset.Position(id.Pos()), id.Name)
						}
						return true
					})
				}
			}
		}
	}
	// Positive controls: without them a scan of the wrong directory would pass with nothing found.
	if scanned == 0 {
		t.Fatal("no non-test .go file was scanned")
	}
	for g := range globals {
		if !declared[g] {
			t.Errorf("no top-level var declares %s: the scan read the wrong package", g)
		}
		if !named["s3Init"][g] {
			t.Errorf("s3Init does not name %s: the scan did not find the store client's setup", g)
		}
	}
	for _, fn := range []string{"applyManagedStore", "applyStoreConf"} {
		if !named[fn]["s3client"] {
			t.Errorf("%s does not name s3client: the scan did not find its reset", fn)
		}
	}
}
