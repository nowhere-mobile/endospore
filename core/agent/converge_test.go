package main

// NWP-20261209-03: slice 1b (converge.go) on twowriter_test.go's handset model. Each phone has its own NOWHERE_STATE,
// its own NOWHERE_BLOBCACHE and one live tree per scope; every test has its own profile name and its own store.

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

const cvPass = "converge horse battery staple"

// cvPhone is a handset with one tree per scope: the vault, #de, #keys and #apps.
type cvPhone struct {
	*handset
	dirs  map[string]string
	cache string
	fixed bool // a seeded world's phone: its directories' mtimes are pinned before each seal (cvWorldFrom)
}

var cvAllScopes = []string{"", "#de", "#keys"}

func newCvPhone(t *testing.T, base, name string) *cvPhone {
	t.Helper()
	p := &cvPhone{handset: newHandset(t, base, name, cvPass), dirs: map[string]string{}, cache: t.TempDir()}
	for _, sc := range append(append([]string{}, cvAllScopes...), "#apps") {
		d := t.TempDir()
		p.dirs[sc] = d
	}
	return p
}

// do runs fn as this phone: its unit id, its state dir and its blob cache.
func (p *cvPhone) do(fn func()) {
	old := os.Getenv("NOWHERE_BLOBCACHE")
	os.Setenv("NOWHERE_BLOBCACHE", p.cache)
	defer os.Setenv("NOWHERE_BLOBCACHE", old)
	p.as(fn)
}

// write puts a file into one scope's tree.
func (p *cvPhone) write(scope, rel, content string) {
	p.t.Helper()
	f := filepath.Join(p.dirs[scope], filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(f), 0o700); err != nil {
		p.t.Fatal(err)
	}
	if err := os.WriteFile(f, []byte(content), 0o600); err != nil {
		p.t.Fatal(err)
	}
	// The mtime is a function of the content: two worlds seal the same bytes, and a change of same-size content still
	// moves the mtime the seal's scan cache keys on (as a real write does).
	var h uint32
	for _, c := range content {
		h = h*31 + uint32(c)
	}
	mt := restoredMtime.Add(time.Duration(h%100000) * time.Second)
	if err := os.Chtimes(f, mt, mt); err != nil {
		p.t.Fatal(err)
	}
}

// cvRel is where a package's file lives in a scope's tree.
func cvRel(scope, pkg string) string {
	switch scope {
	case "#keys":
		return pkg + ".keys"
	case "#apps":
		return pkg + "/base.apk"
	case "#de":
		return pkg + "/shared_prefs/d.xml"
	}
	return pkg + "/files/f"
}

// change is the user changing one package on this phone, in the given scopes.
func (p *cvPhone) change(pkg, content string, scopes ...string) {
	p.t.Helper()
	for _, sc := range scopes {
		p.write(sc, cvRel(sc, pkg), content+" "+sc)
	}
}

// sealIn seals one scope in a round and returns its refusal ("" = published) and the log.
func (p *cvPhone) sealIn(round, scope string) (refused, log string) {
	p.t.Helper()
	os.Setenv("NOWHERE_ROUND", round)
	defer os.Unsetenv("NOWHERE_ROUND")
	if scope == "#apps" {
		os.Setenv("NOWHERE_CARRY_ESSENTIAL", "1")
		defer os.Unsetenv("NOWHERE_CARRY_ESSENTIAL")
	}
	if p.fixed { // a directory's tar header carries its mtime, which is the wall clock of the test's mkdir
		filepath.Walk(p.dirs[scope], func(f string, info os.FileInfo, err error) error {
			if err == nil && info.IsDir() {
				os.Chtimes(f, restoredMtime, restoredMtime)
			}
			return nil
		})
	}
	w := p.work
	p.work = p.dirs[scope]
	defer func() { p.work = w }()
	log = captureStdout(p.t, func() {
		os.Setenv("NOWHERE_BLOBCACHE", p.cache)
		refused = p.seal(scope)
	})
	return refused, log
}

// save is one save pass: the scopes in roamd's order, each must publish.
func (p *cvPhone) save(round string, scopes ...string) string {
	p.t.Helper()
	if len(scopes) == 0 {
		scopes = cvAllScopes
	}
	var all strings.Builder
	for _, sc := range scopes {
		r, l := p.sealIn(round, sc)
		all.WriteString(l)
		if r != "" {
			p.t.Fatalf("round %s scope %q: %s\n%s", round, sc, r, l)
		}
	}
	return all.String()
}

// login models a sign-in: every scope restored from the store, its receipt (and base) written.
func (p *cvPhone) login(scopes ...string) {
	p.t.Helper()
	if len(scopes) == 0 {
		scopes = cvAllScopes
	}
	p.do(func() {
		for _, sc := range scopes {
			key, mb, head, ok := resolveKeyHead(p.base, p.name+sc, p.pass)
			if !ok {
				continue
			}
			pt := unseal(key, mb)
			var m chunkManifest
			if !bytes.HasPrefix(pt, cdcMagic) || json.Unmarshal(pt[len(cdcMagic):], &m) != nil {
				p.t.Fatalf("scope %q: head is not a CDC manifest", sc)
			}
			os.RemoveAll(p.dirs[sc])
			os.MkdirAll(p.dirs[sc], 0o700)
			cdcRestore(p.base, key, m, p.dirs[sc])
			convergeNoteHead(head, m)
			writeRestoreReceipt(profileRefV2(p.name+sc, p.pass), head)
		}
	})
}

// signIn models roamd's sign-in commit arm over this phone's session (nowhere_roamd.sh `in)`): restore-receipts moves
// to the park, the attempt writes its own receipts, and the park is dropped when the sign-in lands (dropInPark) or put
// back when it does not (putBackInPark). A sign-in that lands restores every scope; one that does not leaves the live
// trees alone (it never became a session).
func (p *cvPhone) signIn(lands bool) {
	p.t.Helper()
	p.do(func() {
		st := os.Getenv("NOWHERE_STATE")
		park := filepath.Join(st, inParkDir)
		os.RemoveAll(park)
		if err := os.Mkdir(park, 0o700); err != nil {
			p.t.Fatal(err)
		}
		if err := os.Rename(filepath.Join(st, "restore-receipts"), filepath.Join(park, "restore-receipts")); err != nil {
			p.t.Fatal(err)
		}
	})
	if lands {
		p.login()
		p.do(func() { dropInPark(os.Getenv("NOWHERE_STATE")) })
		return
	}
	p.do(func() {
		writeRestoreReceipt(profileRefV2(p.name, p.pass), getRef(p.base, headKey(p.base, p.name, p.pass)))
		putBackInPark(os.Getenv("NOWHERE_STATE"), "test")
	})
}

// stored is the content of rel in the scope's stored head ("" when absent).
func (p *cvPhone) stored(scope, rel string) string {
	p.t.Helper()
	var got string
	p.do(func() {
		_, dir := restoreManifest(p.t, p.base, p.name+scope, p.pass)
		b, err := os.ReadFile(filepath.Join(dir, filepath.FromSlash(rel)))
		if err == nil {
			got = string(b)
		}
	})
	return got
}

func (p *cvPhone) headOf(scope string) (h string) {
	p.do(func() { h = getRef(p.base, headKey(p.base, p.name+scope, p.pass)) })
	return h
}

// cvWorld is one store, one profile, n phones signed in to the seeded profile.
func cvWorld(t *testing.T, name, mode string, n int, pkgs ...string) []*cvPhone {
	t.Helper()
	ps, _ := cvWorldFrom(t, name, mode, n, nil, pkgs...)
	return ps
}

// cvStore is newHTTPStore's protocol over maps a test can copy and read: two worlds started from one copy of a
// created vault have one vault key, and with fixed unit ids every byte they publish is comparable.
type cvStore struct {
	mu    sync.Mutex
	blobs map[string][]byte
	refs  map[string]string
	dk    []byte // the seeded vault's key, to open its scope index (dump)
}

func newCvStore(t *testing.T, from *cvStore) (string, *cvStore) {
	t.Helper()
	s := &cvStore{blobs: map[string][]byte{}, refs: map[string]string{}}
	if from != nil {
		s.dk = from.dk
		from.mu.Lock()
		for k, v := range from.blobs {
			s.blobs[k] = append([]byte{}, v...)
		}
		for k, v := range from.refs {
			s.refs[k] = v
		}
		from.mu.Unlock()
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s.mu.Lock()
		defer s.mu.Unlock()
		switch {
		case r.Method == "POST" && r.URL.Path == "/blob":
			body, _ := io.ReadAll(r.Body)
			h := sha256.Sum256(body)
			key := hex.EncodeToString(h[:])
			s.blobs[key] = body
			io.WriteString(w, key)
		case r.Method == "GET" && strings.HasPrefix(r.URL.Path, "/blob/"):
			if b, ok := s.blobs[strings.TrimPrefix(r.URL.Path, "/blob/")]; ok {
				w.Write(b)
			} else {
				w.WriteHeader(http.StatusNotFound)
			}
		case r.Method == "PUT" && strings.HasPrefix(r.URL.Path, "/ref/"):
			body, _ := io.ReadAll(r.Body)
			s.refs[strings.TrimPrefix(r.URL.Path, "/ref/")] = string(body)
		case r.Method == "DELETE" && strings.HasPrefix(r.URL.Path, "/ref/"):
			delete(s.refs, strings.TrimPrefix(r.URL.Path, "/ref/"))
		case r.Method == "GET" && strings.HasPrefix(r.URL.Path, "/ref/"):
			if v, ok := s.refs[strings.TrimPrefix(r.URL.Path, "/ref/")]; ok {
				io.WriteString(w, v)
			} else {
				w.WriteHeader(http.StatusNotFound)
			}
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	t.Cleanup(srv.Close)
	t.Cleanup(func() { capBracketLeakCheck(t) })
	return srv.URL, s
}

// cvScopesPlain is a vault's scope index opened: each entry's key unwrapped (wrap draws a random nonce) and the !round
// entry's unix second dropped. Every scope ref, key and round word is still compared.
func cvScopesPlain(dk []byte, sealed string) string {
	idx, ok := openScopeIndex(dk, sealed)
	if !ok {
		return "unopened:" + sealed
	}
	for k, r := range idx {
		if r.Wrapped != "" {
			if b, ok := unwrap(kekScopes(dk), r.Wrapped); ok {
				r.Wrapped = "key:" + hex.EncodeToString(b)
			}
		}
		if k == scopeRoundKey {
			if t, parts, ok := roundOf(idx); ok && t > 0 {
				r.Ref = "round:" + parts
			}
		}
		idx[k] = r
	}
	j, _ := json.Marshal(idx)
	return string(j)
}

// dump is every ref and every blob of the store. A blob's key is the sha256 of its bytes, so two equal dumps hold the
// same published bytes: every head, manifest (the vault's content manifest included), span, digest and chunk. The one
// exception is a vault header: it stamps the wall clock (LastSeal, History[].Time) and its Sig covers them, so a vault
// blob is compared as its JSON with those three zeroed. Its Manifest, Version, Slots and every other field are exact.
func (s *cvStore) dump() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	as := map[string]string{}
	for k, b := range s.blobs {
		as[k] = "blob " + k
		if v, ok := parseVault(b); ok {
			v.LastSeal, v.Sig = 0, ""
			for i := range v.History {
				v.History[i].Time = 0
			}
			v.Scopes = cvScopesPlain(s.dk, v.Scopes)
			j, _ := json.Marshal(v)
			as[k] = "vault " + string(j)
		}
	}
	var out []string
	for k, v := range s.refs {
		if a, ok := as[v]; ok {
			v = a
		}
		out = append(out, "ref "+k+"="+v)
	}
	for _, a := range as {
		out = append(out, a)
	}
	sort.Strings(out)
	return out
}

// cvSeed is a store holding one created vault, for worlds that must publish comparable bytes.
func cvSeed(t *testing.T, name string) *cvStore {
	t.Helper()
	base, s := newCvStore(t, nil)
	createVault(base, name, cvPass)
	dk, _, ok := resolveKey(base, name, cvPass)
	if !ok {
		t.Fatal("the seeded vault does not open")
	}
	s.dk = dk
	return s
}

// cvSameStore fails unless two worlds' stores hold the same refs and the same blobs.
func cvSameStore(t *testing.T, what string, a, b *cvStore) {
	t.Helper()
	da, db := a.dump(), b.dump()
	if strings.Join(da, "\n") == strings.Join(db, "\n") {
		return
	}
	in := map[string]int{}
	for _, x := range da {
		in[x] |= 1
	}
	for _, x := range db {
		in[x] |= 2
	}
	var diff []string
	for x, w := range in {
		if w != 3 {
			diff = append(diff, string("?ab"[w])+" "+x)
		}
	}
	sort.Strings(diff)
	t.Fatalf("%s: the stores differ (%d of %d/%d entries):\n%s", what, len(diff), len(da), len(db), strings.Join(diff, "\n"))
}

// cvWorldFrom is cvWorld over a copy of seed (nil: a fresh store and vault). A seeded world resets the process-wide
// blob caches (the other world wrote the same blobs under the same key) and gives phone i a fixed unit id.
func cvWorldFrom(t *testing.T, name, mode string, n int, seed *cvStore, pkgs ...string) ([]*cvPhone, *cvStore) {
	t.Helper()
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", mode)
	t.Setenv("NOWHERE_SEQ_GUARD", "0")
	var base string
	var st *cvStore
	if seed == nil {
		base = newHTTPStore(t)
		createVault(base, name, cvPass)
	} else {
		base, st = newCvStore(t, seed)
		blobCacheMu.Lock()
		blobCache = nil
		blobCacheMu.Unlock()
		contentCache = nil
	}
	var ps []*cvPhone
	for i := 0; i < n; i++ {
		p := newCvPhone(t, base, name)
		p.fixed = seed != nil
		if seed != nil {
			if err := os.WriteFile(p.unit, []byte(fmt.Sprintf("c0ffee00c0ffee00c0ffee00c0ffee%02d\n", i)), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		ps = append(ps, p)
	}
	for _, pkg := range pkgs {
		ps[0].change(pkg, "seed "+pkg, cvAllScopes...)
	}
	ps[0].save("seed")
	for _, p := range ps {
		p.login()
	}
	return ps, st
}

func cvWant(t *testing.T, p *cvPhone, scope, pkg, want string) {
	t.Helper()
	if got := p.stored(scope, cvRel(scope, pkg)); got != want {
		t.Fatalf("scope %q, %s: the stored head holds %q, want %q", scope, pkg, got, want)
	}
}

func cvLine(log, scope string) string {
	for _, ln := range strings.Split(log, "\n") {
		if strings.HasPrefix(ln, "converge ") && strings.Contains(ln, ": scope "+scope+" ") {
			return ln
		}
	}
	return ""
}

func cvDiscards(p *cvPhone) string {
	var b []byte
	p.do(func() { b, _ = os.ReadFile(convergeDiscardFile(p.name, p.pass)) })
	return string(b)
}

// ---------------------------------------------------------------------------------------------------

// cvConvergeState lists every file under a converge directory of the world's state dirs.
func cvConvergeState(ps []*cvPhone) []string {
	var files []string
	walk := func(root string) {
		filepath.Walk(root, func(f string, info os.FileInfo, err error) error {
			if err == nil && strings.Contains(f, string(filepath.Separator)+"converge") {
				files = append(files, f)
			}
			return nil
		})
	}
	walk(os.Getenv("NOWHERE_STATE"))
	for _, p := range ps {
		walk(p.state)
	}
	return files
}

// cvDivergedRun is the Off and Measure flow over a copy of seed: A changes X, B changes Y (and X's CE in the vault),
// both save every scope. It returns the store, B's save log and the converge state files.
func cvDivergedRun(t *testing.T, name, mode string, seed *cvStore) (*cvStore, string, []string, *cvPhone) {
	t.Helper()
	ps, st := cvWorldFrom(t, name, mode, 2, seed, "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A1", cvAllScopes...)
	a.save("r1")
	b.change("com.b.y", "B1", cvAllScopes...)
	b.change("com.a.x", "B1", "")
	l := b.save("r2")
	return st, l, cvConvergeState(ps), b
}

// Off (RF-006): unset and "0" publish byte-identical stores (every ref and every blob) from one seeded vault, and
// write no convergence state.
func TestConvergeOff(t *testing.T) {
	seed := cvSeed(t, "cvoff")
	stores := map[string]*cvStore{}
	for _, mode := range []string{"", "0"} {
		st, _, files, b := cvDivergedRun(t, "cvoff", mode, seed)
		if len(files) != 0 {
			t.Fatalf("NOWHERE_CONVERGE=%q wrote convergence state: %v", mode, files)
		}
		// off is today: B's later seal replaced the whole scope, A's change is gone.
		cvWant(t, b, "#de", "com.a.x", "seed com.a.x #de")
		stores[mode] = st
	}
	cvSameStore(t, "unset vs \"0\"", stores[""], stores["0"])
}

// Measure (RF-006): diverged phones under measure publish exactly the off store, byte for byte, and log the counts
// with no package or profile name.
func TestConvergeMeasure(t *testing.T) {
	seed := cvSeed(t, "cvmeasure")
	stores := map[string]*cvStore{}
	var mlog string
	for _, mode := range []string{"0", "measure"} {
		st, l, files, _ := cvDivergedRun(t, "cvmeasure", mode, seed)
		if mode == "measure" {
			mlog = l
			if len(files) == 0 {
				t.Fatal("measure kept no base")
			}
		}
		stores[mode] = st
	}
	cvSameStore(t, "off vs measure", stores["0"], stores["measure"])
	ln := cvLine(mlog, "vault")
	if !strings.HasPrefix(ln, "converge measure: scope vault ") || !strings.Contains(ln, " local=1 ") || !strings.Contains(ln, " discard=1 ") {
		t.Fatalf("measure's vault line: %q\n%s", ln, mlog)
	}
	if de := cvLine(mlog, "de"); !strings.Contains(de, " local=1 ") || !strings.Contains(de, " remote=1 ") {
		t.Fatalf("measure's de line: %q", de)
	}
	for _, ln := range strings.Split(mlog, "\n") {
		if strings.HasPrefix(ln, "converge") && (strings.Contains(ln, "com.") || strings.Contains(ln, "cvmeasure")) {
			t.Fatalf("a converge line names a package or profile: %q", ln)
		}
	}
}

func TestConvergeDifferentPackages(t *testing.T) {
	ps := cvWorld(t, "cvdiff", "1", 2, "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	want := map[string]string{"com.a.x": "seed com.a.x", "com.b.y": "seed com.b.y"}
	for i, step := range []struct {
		p   *cvPhone
		pkg string
	}{{a, "com.a.x"}, {b, "com.b.y"}, {a, "com.a.x"}, {b, "com.b.y"}} {
		v := "v" + string(rune('1'+i))
		step.p.change(step.pkg, v, cvAllScopes...)
		want[step.pkg] = v
		for _, sc := range cvAllScopes {
			r, l := step.p.sealIn("d"+v, sc)
			if r != "" {
				t.Fatalf("save %d scope %q refused: %s\n%s", i, sc, r, l)
			}
			t.Logf("save %d %q: %s", i, sc, cvLine(l, convergeScopeWord(sc)))
			for pkg, w := range want {
				cvWant(t, a, sc, pkg, w+" "+sc)
			}
		}
	}
}

func TestConvergeSamePackage(t *testing.T) {
	ps := cvWorld(t, "cvsame", "1", 2, "com.a.x")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A", cvAllScopes...)
	a.save("s1")
	b.change("com.a.x", "B", cvAllScopes...)
	b.save("s2")
	for _, sc := range cvAllScopes {
		cvWant(t, b, sc, "com.a.x", "A "+sc)
	}
	d := cvDiscards(b)
	if !strings.Contains(d, "com.a.x\tvault\t") || !strings.Contains(d, "com.a.x\tkeys\t") {
		t.Fatalf("B's discard list does not name the lost package in every scope: %q", d)
	}
	b.change("com.a.x", "B2", cvAllScopes...)
	l := b.save("s3")
	for _, sc := range cvAllScopes {
		cvWant(t, b, sc, "com.a.x", "A "+sc)
	}
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " pinned=1 ") {
		t.Fatalf("the later round did not count the pinned package: %q", ln)
	}
}

func TestConvergeSameBytes(t *testing.T) {
	ps := cvWorld(t, "cvbytes", "1", 2, "com.a.x")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "same", cvAllScopes...)
	a.save("b1")
	b.change("com.a.x", "same", cvAllScopes...)
	l := b.save("b2")
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " same=1 ") || !strings.Contains(ln, " discard=0 ") {
		t.Fatalf("identical changes on two phones: %q", ln)
	}
	if d := cvDiscards(b); d != "" {
		t.Fatalf("same bytes were listed as a discard: %q", d)
	}
}

func TestConvergeAcrossScopes(t *testing.T) {
	ps := cvWorld(t, "cvacross", "1", 2, "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	for _, p := range ps {
		p.write("#apps", appManifestRel, "com.a.x\t1\t0\tauto\tbase.apk\ncom.b.y\t1\t0\tauto\tbase.apk\n")
		p.change("com.a.x", "seed", "#apps")
		p.change("com.b.y", "seed", "#apps")
	}
	a.save("x0", "#apps")
	b.login("#apps")
	a.login("#apps")
	a.change("com.a.x", "A", "", "#apps")
	a.write("#apps", appManifestRel, "com.a.x\t2\t0\tauto\tbase.apk\ncom.b.y\t1\t0\tauto\tbase.apk\n")
	a.save("x1", "", "#de", "#keys", "#apps")
	b.change("com.a.x", "B", "#de", "#apps")
	b.write("#apps", appManifestRel, "com.a.x\t3\t0\tauto\tbase.apk\ncom.b.y\t1\t0\tauto\tbase.apk\n")
	b.save("x2", "", "#de", "#keys", "#apps")
	cvWant(t, b, "", "com.a.x", "A ")
	cvWant(t, b, "#de", "com.a.x", "seed com.a.x #de")
	cvWant(t, b, "#keys", "com.a.x", "seed com.a.x #keys")
	cvWant(t, b, "#apps", "com.a.x", "A #apps")
	if m := b.stored("#apps", appManifestRel); !strings.Contains(m, "com.a.x\t2\t") {
		t.Fatalf("B's #apps head does not carry A's line: %q", m)
	}
}

// The other way round: A changed only X's #de, B changed X's CE. The verdict is one per unit, so B keeps the stored
// CE of X too, although X did not move in the vault.
func TestConvergeAcrossScopesFromDE(t *testing.T) {
	ps := cvWorld(t, "cvacross2", "1", 2, "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A", "#de")
	a.save("y1")
	b.change("com.a.x", "B", "", "#keys")
	b.change("com.b.y", "B", "")
	b.save("y2")
	cvWant(t, b, "", "com.a.x", "seed com.a.x ")
	cvWant(t, b, "#de", "com.a.x", "A #de")
	cvWant(t, b, "#keys", "com.a.x", "seed com.a.x #keys")
	cvWant(t, b, "", "com.b.y", "B ")
}

func TestConvergeThreePhones(t *testing.T) {
	ps := cvWorld(t, "cvthree", "1", 3, "com.a.x", "com.b.y", "com.c.z")
	a, b, c := ps[0], ps[1], ps[2]
	pkg := map[*cvPhone]string{a: "com.a.x", b: "com.b.y", c: "com.c.z"}
	want := map[string]string{"com.a.x": "seed com.a.x", "com.b.y": "seed com.b.y", "com.c.z": "seed com.c.z"}
	n := 0
	for _, order := range [][]*cvPhone{{a, b, c}, {c, a, b}, {a, c, b}} {
		for _, p := range order {
			n++
			v := "n" + string(rune('a'+n))
			p.change(pkg[p], v, cvAllScopes...)
			want[pkg[p]] = v
			l := p.save("t" + v)
			t.Logf("%s by %s: %s", v, pkg[p], cvLine(l, "vault"))
		}
	}
	for _, sc := range cvAllScopes {
		for p, w := range want {
			cvWant(t, a, sc, p, w+" "+sc)
		}
	}
}

func TestConvergeDeletion(t *testing.T) {
	ps := cvWorld(t, "cvdel", "1", 2, "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	// A deletes both packages; the account's #apps head names only com.a.x in Gone.
	for _, sc := range cvAllScopes {
		os.RemoveAll(filepath.Join(a.dirs[sc], "com.a.x"))
		os.RemoveAll(filepath.Join(a.dirs[sc], "com.b.y"))
		os.Remove(filepath.Join(a.dirs[sc], "com.a.x.keys"))
		os.Remove(filepath.Join(a.dirs[sc], "com.b.y.keys"))
	}
	a.save("g1")
	a.do(func() {
		dk := deriveKey(a.name+"#apps", a.pass)
		mj, _ := json.Marshal(chunkManifest{Version: 1, Gone: map[string]int64{"com.a.x": 1}})
		putHead(a.base, a.name+"#apps", a.pass, postBlob(a.base, seal(dk, append(append([]byte{}, cdcMagic...), mj...))))
	})
	b.change("com.b.y", "seed com.b.y", cvAllScopes...) // B touches nothing new
	l := b.save("g2")
	if got := b.stored("", cvRel("", "com.a.x")); got != "" {
		t.Fatalf("a package Gone names survived B's seal: %q", got)
	}
	cvWant(t, b, "", "com.b.y", "seed com.b.y ")
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " deleted=1 ") {
		t.Fatalf("vault line: %q", ln)
	}
	// B's live copy of com.a.x is still there (slice 2 removes it), and its base no longer holds the package. Every later
	// round of the session keeps the deletion in every scope while Gone names it.
	for i, r := range []string{"g3", "g4"} {
		b.change("com.b.y", "B"+r, cvAllScopes...)
		l = b.save(r)
		for _, sc := range cvAllScopes {
			if got := b.stored(sc, cvRel(sc, "com.a.x")); got != "" {
				t.Fatalf("save %d after the deletion, scope %q: B's stale live copy was published again: %q", i+2, sc, got)
			}
			cvWant(t, b, sc, "com.b.y", "B"+r+" "+sc)
		}
		if ln := cvLine(l, "vault"); !strings.Contains(ln, " deleted=1 ") {
			t.Fatalf("save %d after the deletion, vault line: %q", i+2, ln)
		}
	}
}

func TestConvergeNewFromRemote(t *testing.T) {
	ps := cvWorld(t, "cvnew", "1", 2, "com.a.x")
	a, b := ps[0], ps[1]
	a.change("com.n.w", "new", cvAllScopes...)
	a.save("n1")
	l := b.save("n2")
	for _, sc := range cvAllScopes {
		cvWant(t, b, sc, "com.n.w", "new "+sc)
	}
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " new=1 ") {
		t.Fatalf("vault line: %q", ln)
	}
}

func TestConvergeDoubt(t *testing.T) {
	t.Run("no-base", func(t *testing.T) {
		ps := cvWorld(t, "cvdoubt1", "1", 2, "com.a.x")
		a, b := ps[0], ps[1]
		a.change("com.a.x", "A", cvAllScopes...)
		a.save("d1")
		b.do(func() { os.RemoveAll(filepath.Dir(convergeBaseFile(profileRefV2(b.name, b.pass)))) })
		_, l := b.sealIn("d2", "")
		if !strings.Contains(cvLine(l, "vault"), "why=no-base") {
			t.Fatalf("no base: %q", cvLine(l, "vault"))
		}
		cvWant(t, b, "", "com.a.x", "seed com.a.x ") // today's path: B's whole scope replaced A's
	})
	t.Run("unindexed-remote", func(t *testing.T) {
		ps := cvWorld(t, "cvdoubt2", "1", 2, "com.a.x")
		a, b := ps[0], ps[1]
		pkgSumOff = true
		a.change("com.a.x", "A", cvAllScopes...)
		a.save("u1")
		pkgSumOff = false
		b.sealIn("u2", "")
		_, l := b.sealIn("u2", "#de")
		if !strings.Contains(cvLine(l, "de"), "why=unindexed-remote") {
			t.Fatalf("unindexed remote: %q\n%s", cvLine(l, "de"), l)
		}
	})
	t.Run("uncarryable", func(t *testing.T) {
		ps := cvWorld(t, "cvdoubt3", "1", 2, "com.a.x")
		a, b := ps[0], ps[1]
		a.write("", "loose.txt", "a loose root file") // unit ""
		a.save("c1")
		_, l := b.sealIn("c2", "")
		if !strings.Contains(cvLine(l, "vault"), "why=uncarryable") {
			t.Fatalf("unit \"\": %q", cvLine(l, "vault"))
		}
	})
	t.Run("no-round", func(t *testing.T) {
		ps := cvWorld(t, "cvdoubt4", "1", 1, "com.a.x")
		_, l := ps[0].sealIn("", "")
		if !strings.Contains(cvLine(l, "vault"), "why=no-round") {
			t.Fatalf("no round: %q", cvLine(l, "vault"))
		}
	})
}

func TestConvergeStaleBase(t *testing.T) {
	ps := cvWorld(t, "cvstale", "1", 2, "com.a.x", "com.b.y")
	t.Setenv("NOWHERE_SEQ_GUARD", "1")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A", cvAllScopes...)
	a.save("s1")
	b.change("com.b.y", "B", cvAllScopes...)
	if r, l := b.sealIn("s2", ""); r != "" {
		t.Fatalf("a round that folded the head it read was refused: %s\n%s", r, l)
	}
	cvWant(t, b, "", "com.a.x", "A ")
	cvWant(t, b, "", "com.b.y", "B ")
	// A publishes #de after B's round took its verdicts: B's #de head moved after the verdicts.
	a.change("com.a.x", "A2", "#de")
	if r, _ := a.sealIn("s3", "#de"); r != "" {
		t.Fatalf("A's #de: %s", r)
	}
	if r, l := b.sealIn("s2", "#de"); r == "" {
		t.Fatalf("a head moved after the verdicts was published over\n%s", l)
	}
	cvWant(t, b, "#de", "com.a.x", "A2 #de")
	// A round with no verdicts takes today's guard.
	a.change("com.a.x", "A3", "#keys")
	a.sealIn("s4", "#keys")
	if r, _ := b.sealIn("none", "#keys"); r == "" {
		t.Fatal("a stale #keys seal with no verdicts for its round was published")
	}
}

func TestConvergeKeysSpan(t *testing.T) {
	heads := map[string]string{}
	for _, mode := range []string{"0", "measure", "1"} {
		ps := cvWorld(t, "cvkeys", mode, 1, "com.a.x", "com.b.y", "com.c.z")
		a := ps[0]
		a.change("com.a.x", "k2", "#keys")
		a.save("k1", "#keys")
		heads[mode] = a.headOf("#keys")
		var m chunkManifest
		a.do(func() { m, _ = restoreManifest(t, a.base, a.name+"#keys", a.pass) })
		var got []string
		for p := range m.PkgSpan {
			got = append(got, p)
		}
		sort.Strings(got)
		if mode == "1" {
			if strings.Join(got, ",") != "com.a.x,com.b.y,com.c.z" {
				t.Fatalf("on: the #keys head's spans are %v, want one per bundle", got)
			}
			for _, p := range got {
				if c, _, ok := pkgSpanChunks(m, p); !ok || len(c) == 0 {
					t.Fatalf("on: the span of %s is not carryable", p)
				}
			}
		} else if len(got) != 0 {
			t.Fatalf("%s: the #keys head has spans %v", mode, got)
		}
	}
	if heads["0"] != heads["measure"] {
		t.Fatal("measure changed the #keys head")
	}
}

// The pins, the discards and the deletion record are this session's (item 8, §9.3): a sign-in that does not land keeps
// the live or cold-locked session's state, and a sign-in that lands starts with none of it.
func TestConvergePinsEndWithSession(t *testing.T) {
	ps := cvWorld(t, "cvsession", "1", 2, "com.a.x")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A", cvAllScopes...)
	a.save("e1")
	b.change("com.a.x", "B", cvAllScopes...)
	b.save("e2") // B loses com.a.x and pins it
	// A sign-in over B's session (a straggler, or one over a cold lock) that does not land: B's session goes on, pinned.
	b.signIn(false)
	b.change("com.a.x", "B2", cvAllScopes...)
	l := b.save("e3")
	for _, sc := range cvAllScopes {
		cvWant(t, b, sc, "com.a.x", "A "+sc)
	}
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " pinned=1 ") {
		t.Fatalf("a sign-in that did not land dropped the live session's pin: %q", ln)
	}
	if d := cvDiscards(b); !strings.Contains(d, "com.a.x\tvault\t") {
		t.Fatalf("a sign-in that did not land dropped the live session's discard list: %q", d)
	}
	// B signs out and in again: a fresh session restores A's copy and its own change to com.a.x is published.
	b.signIn(true)
	if d := cvDiscards(b); d != "" {
		t.Fatalf("a fresh session starts with the old session's discard list: %q", d)
	}
	b.change("com.a.x", "fresh", cvAllScopes...)
	l = b.save("e4")
	for _, sc := range cvAllScopes {
		cvWant(t, b, sc, "com.a.x", "fresh "+sc)
	}
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " local=1 ") || !strings.Contains(ln, " pinned=0 ") {
		t.Fatalf("the fresh session's round: %q", ln)
	}
}

// A scope head that moves after the round took its verdicts refuses that scope's push with the flag on, whatever
// NOWHERE_SEQ_GUARD says; the next round folds the new head in.
func TestConvergeMovedHead(t *testing.T) {
	for _, guard := range []string{"0", "1"} {
		t.Run("seqguard="+guard, func(t *testing.T) {
			ps := cvWorld(t, "cvmoved"+guard, "1", 2, "com.a.x", "com.b.y")
			t.Setenv("NOWHERE_SEQ_GUARD", guard)
			a, b := ps[0], ps[1]
			a.change("com.a.x", "A", cvAllScopes...)
			a.save("m1")
			b.change("com.b.y", "B", cvAllScopes...)
			if r, l := b.sealIn("m2", ""); r != "" {
				t.Fatalf("B's vault: %s\n%s", r, l)
			}
			a.change("com.a.x", "A2", "#de") // A publishes #de between B's vault and #de pushes
			if r, l := a.sealIn("m3", "#de"); r != "" {
				t.Fatalf("A's #de: %s\n%s", r, l)
			}
			r, l := b.sealIn("m2", "#de")
			if r == "" {
				t.Fatalf("a #de head that moved after the verdicts was published over:\n%s", l)
			}
			if ln := cvLine(l, "de"); !strings.Contains(ln, "why=head-moved -- refused") {
				t.Fatalf("de line: %q", ln)
			}
			cvWant(t, b, "#de", "com.a.x", "A2 #de")
			b.save("m4")
			for _, sc := range cvAllScopes {
				cvWant(t, b, sc, "com.b.y", "B "+sc)
			}
			cvWant(t, b, "#de", "com.a.x", "A2 #de")
			cvWant(t, b, "", "com.a.x", "A ")
		})
	}
}

// TestConvergeCarryOverlap: a parked (unfetched) package that another phone changed is in both carries. Both read the
// same stored head, so the seal carries the package ONCE and its whole copy lies inside the PkgSpan it publishes: the
// next sign-in's unfetched plan then skips every chunk of it (RF-004). For the vault and #de.
func TestConvergeCarryOverlap(t *testing.T) {
	const pkg = "com.example.cvoverlap"
	for _, scope := range []string{"", "#de"} {
		oldM := chunkManifest{
			Chunks:  []string{"stored-other", "pkg-1", "pkg-2", "stored-footer"},
			PkgSpan: map[string][][2]int{pkg: {{1, 3}}},
			Pkg:     map[string]int64{pkg: 7},
		}
		chunks := []string{"local", "footer"}
		chunks, unfSpans, _, unfN := carryUnfetched(oldM, chunks, nil, map[string]bool{pkg: true}, nil)
		p := &convergePlan{mode: cvOn, scope: scope, apply: true, carry: map[string]bool{pkg: true}}
		chunks, cvSpans, _, cvN := p.runCarry(oldM, chunks, unfSpans)
		if !p.carried {
			t.Errorf("scope %q: the plan reports its unit not carried", scope)
		}
		if unfN+cvN != 2 {
			t.Errorf("scope %q: %d package chunk(s) carried, want 2 (one copy)", scope, unfN+cvN)
		}
		spans := mergeCarried(mergeCarried(nil, unfSpans), cvSpans)
		m := chunkManifest{Chunks: chunks, PkgSpan: spans}
		for i, h := range chunks {
			if !strings.HasPrefix(h, "pkg-") {
				continue
			}
			in := false
			for _, r := range spans[pkg] {
				in = in || (r[0] <= i && i < r[1])
			}
			if !in {
				t.Errorf("scope %q: chunk %d (%s) holds package data outside PkgSpan %v: %v", scope, i, h, spans[pkg], chunks)
			}
		}
		if got, _, ok := pkgSpanChunks(m, pkg); !ok || len(got) != 2 {
			t.Errorf("scope %q: the published span is not one trusted copy: %v ok=%v", scope, got, ok)
		}
		if chunks[len(chunks)-1] != "footer" {
			t.Errorf("scope %q: the footer is not last: %v", scope, chunks)
		}
	}
}

// cvAppsLines is an #apps stage manifest: one line per package, each with its version.
func cvAppsLines(vers map[string]int) string {
	var pk []string
	for p := range vers {
		pk = append(pk, p)
	}
	sort.Strings(pk)
	var b strings.Builder
	for _, p := range pk {
		b.WriteString(p + "\t" + string(rune('0'+vers[p])) + "\t0\tauto\tbase.apk\n")
	}
	return b.String()
}

// cvAppsWorld is cvWorld whose phones also share an #apps head of the seeded packages, with NOWHERE_SEQ_GUARD=1.
func cvAppsWorld(t *testing.T, name string, pkgs ...string) []*cvPhone {
	t.Helper()
	ps := cvWorld(t, name, "1", 2, pkgs...)
	vers := map[string]int{}
	for _, p := range pkgs {
		vers[p] = 1
	}
	ps[0].write("#apps", appManifestRel, cvAppsLines(vers))
	for _, p := range pkgs {
		ps[0].change(p, "seed", "#apps")
	}
	ps[0].save("apps0", "#apps")
	for _, p := range ps {
		p.login("#apps")
		p.write("#apps", appManifestRel, cvAppsLines(vers)) // roamd stages the manifest of what this phone holds
	}
	t.Setenv("NOWHERE_SEQ_GUARD", "1")
	return ps
}

// RF-005: with both flags on, a round whose phones changed different apps publishes every scope, #apps included: the
// #apps push folds the head it read (A's line and files of X carried by hash) and so is exempt from STALE BASE.
func TestConvergeAppsStaleBase(t *testing.T) {
	ps := cvAppsWorld(t, "cvappsstale", "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A", "", "#de", "#keys", "#apps")
	a.write("#apps", appManifestRel, cvAppsLines(map[string]int{"com.a.x": 2, "com.b.y": 1}))
	a.save("as1", "", "#de", "#keys", "#apps")
	b.change("com.b.y", "B", "", "#de", "#keys", "#apps")
	b.write("#apps", appManifestRel, cvAppsLines(map[string]int{"com.a.x": 1, "com.b.y": 3}))
	l := b.save("as2", "", "#de", "#keys", "#apps")
	if !strings.Contains(l, "STALE BASE allowed -- the convergence round folds") || strings.Contains(l, "SEAL REFUSED") {
		t.Fatalf("B's #apps push was not exempt from STALE BASE:\n%s", l)
	}
	for _, sc := range []string{"", "#de", "#keys", "#apps"} {
		cvWant(t, b, sc, "com.a.x", "A "+sc)
		cvWant(t, b, sc, "com.b.y", "B "+sc)
	}
	m := b.stored("#apps", appManifestRel)
	if !strings.Contains(m, "com.a.x\t2\t") || !strings.Contains(m, "com.b.y\t3\t") {
		t.Fatalf("B's #apps head does not hold A's line of X and B's line of Y: %q", m)
	}
}

// An app that moved only in #apps (A updated X's APK, no data scope moved) is outside the round's verdicts: B's #apps
// push takes today's path (doubt apps-moved) and STALE BASE refuses it, so A's APK is not replaced by B's copy.
func TestConvergeAppsMovedOutsideVerdict(t *testing.T) {
	ps := cvAppsWorld(t, "cvappsmoved", "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A", "#apps")
	a.write("#apps", appManifestRel, cvAppsLines(map[string]int{"com.a.x": 2, "com.b.y": 1}))
	a.save("am1", "#apps")
	b.change("com.b.y", "B", "", "#apps")
	b.write("#apps", appManifestRel, cvAppsLines(map[string]int{"com.a.x": 1, "com.b.y": 3}))
	b.save("am2", "", "#de", "#keys")
	r, l := b.sealIn("am2", "#apps")
	if r == "" {
		t.Fatalf("B's #apps push replaced an app that moved outside the round's verdicts:\n%s", l)
	}
	if ln := cvLine(l, "apps"); !strings.Contains(ln, "why=apps-moved") {
		t.Fatalf("apps line: %q\n%s", ln, l)
	}
	cvWant(t, b, "#apps", "com.a.x", "A #apps")
}

// The #apps half of the carried check (RF-005): the exempt push is published only when every remote-side app holds the
// stored line in the index it publishes and every stored file of it was carried with the stored chunk hashes.
func TestConvergeAppsCarryCheck(t *testing.T) {
	const x = "com.example.cvappscheck"
	oldM := chunkManifest{
		Apps:   map[string]string{x: x + "\t2\t0\tauto\tbase.apk"},
		Ess:    map[string]essRegion{x + "/base.apk": {S: 1, E: 3}},
		Chunks: []string{"other", "x-1", "x-2", "footer"},
	}
	full := map[string]essRegion{x + "/base.apk": {S: 1, E: 3}}
	for _, c := range []struct {
		name    string
		line    string
		chunks  []string
		carried map[string]essRegion
		want    bool
	}{
		{"complete", oldM.Apps[x], []string{"local", "x-1", "x-2", "footer"}, full, true},
		{"this phone's line", x + "\t3\t0\tauto\tbase.apk", []string{"local", "x-1", "x-2", "footer"}, full, false},
		{"no line", "", []string{"local", "x-1", "x-2", "footer"}, full, false},
		{"a file not carried", oldM.Apps[x], []string{"local", "footer"}, map[string]essRegion{}, false},
		{"other bytes", oldM.Apps[x], []string{"local", "x-1", "y-2", "footer"}, full, false},
	} {
		src := t.TempDir()
		if c.line != "" {
			if err := os.WriteFile(filepath.Join(src, appManifestRel), []byte(c.line+"\n"), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		p := &convergePlan{mode: cvOn, scope: "#apps", apply: true, carry: map[string]bool{x: true}}
		p.appsCarried(oldM, src, c.chunks, c.carried)
		if p.carried != c.want {
			t.Errorf("%s: carried=%v, want %v", c.name, p.carried, c.want)
		}
	}
}

// A unit this phone removed while another phone published a change to it is a discard (RF-007): the local copy moved
// from the base (it is gone) and differs from the stored copy that wins. Measure counts it; on lists it too. Under
// measure #keys has no per-bundle span (item 6), so its arm is #de there.
func TestConvergeRemovedLocalDiscard(t *testing.T) {
	for _, c := range []struct{ mode, scope, word, rm string }{
		{"measure", "#de", "de", "com.a.x"},
		{"1", "#de", "de", "com.a.x"},
		{"1", "#keys", "keys", "com.a.x.keys"},
	} {
		ps := cvWorld(t, "cvrmloc"+c.mode+c.word, c.mode, 2, "com.a.x")
		a, b := ps[0], ps[1]
		a.change("com.a.x", "A", c.scope)
		a.save("m1")
		if err := os.RemoveAll(filepath.Join(b.dirs[c.scope], c.rm)); err != nil {
			t.Fatal(err)
		}
		l := b.save("m2")
		if ln := cvLine(l, c.word); !strings.Contains(ln, " discard=1 ") || !strings.Contains(ln, " remote=0 ") {
			t.Fatalf("mode %s, scope %s: a locally removed unit the stored head changed is not counted as a discard: %q", c.mode, c.word, ln)
		}
		d := cvDiscards(b)
		if c.mode == "1" && !strings.Contains(d, "com.a.x\t"+c.word+"\t") {
			t.Fatalf("on, scope %s: the locally removed unit is not on the discard list: %q", c.word, d)
		}
		if c.mode == "measure" && d != "" {
			t.Fatalf("measure wrote a discard list: %q", d)
		}
		if c.mode == "1" {
			cvWant(t, b, c.scope, "com.a.x", "A "+c.scope)
		}
	}
}
