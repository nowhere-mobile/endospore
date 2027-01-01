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
		if _, err := os.Stat(convergeOwnFile()); convergeDir() != "" && os.IsNotExist(err) {
			cvWriteOwn(p.t, cvOwnDefault) // roamd writes the session's own list at sign-in (NWP-20261228-01)
		}
	})
}

// cvOwnDefault is the own list a converge test phone gets at sign-in (NWP-20261228-01): one headless package that no
// test uses as a user app, so every plan applies as it did before the list existed.
const cvOwnDefault = "com.example.headless\n"

// cvWriteOwn writes the session's own list (convergeOwnFile) under the current NOWHERE_STATE.
func cvWriteOwn(t *testing.T, list string) {
	t.Helper()
	f := convergeOwnFile()
	if f == "" {
		t.Fatal("no state directory for the own list")
	}
	if err := os.MkdirAll(filepath.Dir(f), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(f, []byte(list), 0o600); err != nil {
		t.Fatal(err)
	}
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
	// NWP-20261230-21: com.example.headless is own on every phone (cvOwnDefault), so a measure seal that wrote pown
	// would publish different bytes.
	ps, st := cvWorldFrom(t, name, mode, 2, seed, "com.a.x", "com.b.y", "com.example.headless")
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
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " discard=1 ") || !strings.Contains(ln, " pinned=0 ") {
		t.Fatalf("a later change on the old copy is not counted as a loss: %q", ln)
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

// TestConvergeDoubt: each doubt word takes today's path. NWP-20261228-01 removed the uncarryable case (another phone
// changed the unit ""): "" is this phone's own unit now and takes no verdict
// (TestTwoWriters_ConvergeKeepsEachPhonesOwnUnits); the uncarryable guard stays for a span that cannot be carried.
func TestConvergeDoubt(t *testing.T) {
	t.Run("no-base", func(t *testing.T) {
		ps := cvWorld(t, "cvdoubt1", "1", 2, "com.a.x")
		a, b := ps[0], ps[1]
		a.change("com.a.x", "A", cvAllScopes...)
		a.save("d1")
		b.do(func() { os.RemoveAll(filepath.Dir(convergeBaseFile(profileRefV2(b.name, b.pass)))) })
		r, l := b.sealIn("d2", "")
		if !strings.Contains(cvLine(l, "vault"), "why=no-base") {
			t.Fatalf("no base: %q", cvLine(l, "vault"))
		}
		// NWP-20261228-03: the flag arms the stale-base guard, so B's stale push in doubt is refused and A's work stays.
		if r == "" {
			t.Fatalf("no base: B's stale push in doubt was published\n%s", l)
		}
		cvWant(t, b, "", "com.a.x", "A ")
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
	t.Run("unindexed-base", func(t *testing.T) { // NWP-20261225-12: a head with no index at all, neither pidx nor punk
		pkgSumOff = true
		t.Cleanup(func() { pkgSumOff = false })
		ps := cvWorld(t, "cvdoubt5", "1", 2, "com.a.x")
		pkgSumOff = false
		_, l := ps[1].sealIn("v1", "")
		if !strings.Contains(cvLine(l, "vault"), "why=unindexed-base") {
			t.Fatalf("unindexed base: %q\n%s", cvLine(l, "vault"), l)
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
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " discard=1 ") || !strings.Contains(ln, " local=0 ") {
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

// §9.1, "absent in remote, present in base": A's #apps head no longer lists Y and its Gone does not name it. Absence
// is not a deletion, so B's #apps plan keeps B's line of Y (no apps-moved doubt, no STALE BASE refusal) and carries
// A's stored line of X.
func TestConvergeAppsAbsentRemoteKeepsLocal(t *testing.T) {
	ps := cvAppsWorld(t, "cvappsabsent", "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A", "", "#de", "#keys", "#apps")
	os.RemoveAll(filepath.Join(a.dirs["#apps"], "com.b.y"))
	a.write("#apps", appManifestRel, cvAppsLines(map[string]int{"com.a.x": 2}))
	a.save("ar1", "", "#de", "#keys")
	// A's drop list names Y, so the carry does not re-emit Y's stored line. There is no gone list, so Gone stays empty.
	t.Setenv("NOWHERE_DROP_LIST", filepath.Join(t.TempDir(), "drop.list"))
	if err := os.WriteFile(os.Getenv("NOWHERE_DROP_LIST"), []byte("com.b.y\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	a.save("ar1", "#apps")
	os.Unsetenv("NOWHERE_DROP_LIST")
	a.do(func() {
		key, mb, _, ok := resolveKeyHead(a.base, a.name+"#apps", a.pass)
		if !ok {
			t.Fatal("A's #apps head is not readable")
		}
		pt := unseal(key, mb)
		var m chunkManifest
		if !bytes.HasPrefix(pt, cdcMagic) || json.Unmarshal(pt[len(cdcMagic):], &m) != nil {
			t.Fatal("A's #apps head is not a CDC manifest")
		}
		if _, has := m.Apps["com.b.y"]; has || len(m.Gone) != 0 || m.Apps["com.a.x"] == "" {
			t.Fatalf("A's #apps head must list X only, with an empty Gone: apps=%v gone=%v", m.Apps, m.Gone)
		}
	})
	b.change("com.b.y", "B", "", "#de", "#keys", "#apps")
	b.write("#apps", appManifestRel, cvAppsLines(map[string]int{"com.a.x": 1, "com.b.y": 3}))
	b.save("ar2", "", "#de", "#keys")
	r, l := b.sealIn("ar2", "#apps")
	if ln := cvLine(l, "apps"); strings.Contains(ln, "apps-moved") {
		t.Fatalf("an app absent from the stored head, not named in Gone, is doubt: %q\n%s", ln, l)
	}
	if r != "" || strings.Contains(l, "SEAL REFUSED") {
		t.Fatalf("B's #apps push was refused: %s\n%s", r, l)
	}
	m := b.stored("#apps", appManifestRel)
	if !strings.Contains(m, "com.a.x\t2\t") || !strings.Contains(m, "com.b.y\t3\t") {
		t.Fatalf("B's #apps head does not hold the stored line of X and B's line of Y: %q", m)
	}
	cvWant(t, b, "#apps", "com.a.x", "A #apps")
	cvWant(t, b, "#apps", "com.b.y", "B #apps")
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

// ---------------------------------------------------------------------------------------------------
// NWP-20261225-12: unknown units (a head that carried a unit unread with no known digest)
// ---------------------------------------------------------------------------------------------------

// cvSkeleton leaves of pkg on this phone what an install makes: its two empty folders in each data tree.
func (p *cvPhone) cvSkeleton(pkg string) {
	p.t.Helper()
	for _, sc := range []string{"", "#de"} {
		root := filepath.Join(p.dirs[sc], pkg)
		if err := os.RemoveAll(root); err != nil {
			p.t.Fatal(err)
		}
		for _, d := range []string{"cache", "code_cache"} {
			if err := os.MkdirAll(filepath.Join(root, d), 0o700); err != nil {
				p.t.Fatal(err)
			}
		}
	}
}

// cvUnfetched is this phone not having fetched pkg's data: of pkg only the install's empty folders are in its vault and
// #de trees, and the next seal of those scopes carries it unread from the stored head (NOWHERE_UNFETCHED_LIST).
// cvFetched ends it.
func (p *cvPhone) cvUnfetched(pkg string) {
	p.t.Helper()
	p.cvSkeleton(pkg)
	p.t.Setenv("NOWHERE_UNFETCHED_LIST", unfList(p.t, pkg))
}

func cvFetched(t *testing.T) { t.Setenv("NOWHERE_UNFETCHED_LIST", "") }

// cvPartial requires the stored vault and #de heads to be partial: no pidx, punk exactly [unk].
func cvPartial(t *testing.T, p *cvPhone, unk string) {
	t.Helper()
	for _, sc := range []string{"", "#de"} {
		var m chunkManifest
		p.do(func() { _, m, _ = convergeRemoteHead(p.base, p.name+sc, p.pass) })
		if _, u, ok := pkgSumPartOf(m); m.PkgIdx || !ok || len(u) != 1 || !u[unk] {
			t.Fatalf("fixture: scope %q head is not partial (pidx %v, punk %q)", sc, m.PkgIdx, m.PkgUnk)
		}
	}
}

// cvUnkWorld is frankel 0.5.62's shape on two phones: the profile was seeded by a build that did not index, then
// phone 0 sealed the vault and #de with unk carried unread, so those heads are partial (every other unit's digest,
// punk naming unk). Both phones then sign in again: their vault and #de bases are partial.
func cvUnkWorld(t *testing.T, name, unk string, pkgs ...string) []*cvPhone {
	t.Helper()
	pkgSumOff = true
	t.Cleanup(func() { pkgSumOff = false })
	ps := cvWorld(t, name, "1", 2, append(append([]string{}, pkgs...), unk)...)
	pkgSumOff = false
	ps[0].cvUnfetched(unk)
	ps[0].save("p0")
	cvFetched(t)
	cvPartial(t, ps[0], unk)
	for _, p := range ps {
		p.login()
	}
	return ps
}

// cvGoneHead writes an #apps head whose Gone names pkg (another phone deleted it).
func cvGoneHead(p *cvPhone, pkg string) {
	p.do(func() {
		dk := deriveKey(p.name+"#apps", p.pass)
		mj, _ := json.Marshal(chunkManifest{Version: 1, Gone: map[string]int64{pkg: 1}})
		putHead(p.base, p.name+"#apps", p.pass, postBlob(p.base, seal(dk, append(append([]byte{}, cdcMagic...), mj...))))
	})
}

// C1: bases with an unknown unit (and a stored head that knows it again). The known units converge: A's change is
// carried, B's own change is kept. The unknown unit takes today's path in every scope (one verdict per unit): B's
// copy is published, nothing of it is carried, deleted, discarded or pinned, and the scope reads unknown=1 doubt=0.
func TestConvergeUnknownUnits(t *testing.T) {
	const unk = "com.u.k"
	ps := cvUnkWorld(t, "cvunk1", unk, "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A", cvAllScopes...)
	a.change(unk, "A", cvAllScopes...)
	if ln := cvLine(a.save("k1"), "vault"); !strings.Contains(ln, " unknown=1 own=0 other=0 woke=0 doubt=0 ") {
		t.Fatalf("A's vault line over a partial base and head: %q", ln)
	}
	b.change("com.b.y", "B", cvAllScopes...)
	b.change(unk, "B", cvAllScopes...)
	l := b.save("k2")
	for _, sc := range cvAllScopes {
		cvWant(t, b, sc, "com.a.x", "A "+sc)
		cvWant(t, b, sc, "com.b.y", "B "+sc)
		cvWant(t, b, sc, unk, "B "+sc)
	}
	for _, w := range []string{"vault", "de"} {
		ln := cvLine(l, w)
		for _, want := range []string{" remote=1 ", " discard=0 ", " deleted=0 ", " pinned=0 unknown=1 own=0 other=0 woke=0 doubt=0 "} {
			if !strings.Contains(ln, want) {
				t.Errorf("B's %s line lacks %q: %q", w, want, ln)
			}
		}
	}
	// keys knows the unit, but the round lists it unknown, so keys gives it no verdict either (one verdict per unit).
	if ln := cvLine(l, "keys"); !strings.Contains(ln, " remote=1 ") || !strings.Contains(ln, " unknown=1 own=0 other=0 woke=0 doubt=0 ") {
		t.Errorf("B's keys line: %q", ln)
	}
	if d := cvDiscards(b); strings.Contains(d, unk) {
		t.Errorf("the unknown unit was listed as a discard: %q", d)
	}
	b.do(func() {
		if convergeLoadPins(b.name, b.pass)[unk] {
			t.Error("the unknown unit was pinned")
		}
	})
}

// C2: the #apps head's Gone names a unit the stored head lists unknown. Its absence from the stored digests is not a
// deletion: B's copy stays.
func TestConvergeUnknownGone(t *testing.T) {
	const unk = "com.u.k"
	ps := cvWorld(t, "cvunk2", "1", 2, "com.a.x", unk)
	a, b := ps[0], ps[1]
	pkgSumOff = true // an older build seals: its heads are unindexed
	t.Cleanup(func() { pkgSumOff = false })
	a.save("g0", "", "#de")
	pkgSumOff = false
	a.cvUnfetched(unk)
	a.save("g1", "", "#de")
	cvFetched(t)
	cvPartial(t, a, unk)
	cvGoneHead(a, unk)
	b.change("com.a.x", "B", "", "#de")
	l := b.save("g2", "", "#de")
	for _, sc := range []string{"", "#de"} {
		cvWant(t, b, sc, unk, "seed "+unk+" "+sc)
		cvWant(t, b, sc, "com.a.x", "B "+sc)
	}
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " deleted=0 ") || !strings.Contains(ln, " unknown=1 own=0 other=0 woke=0 doubt=0 ") {
		t.Fatalf("B's vault line: %q", ln)
	}
}

// C4: B's own seal is partial (it has not fetched the unknown unit) and B changed a unit A also changed. The partial
// local index still counts: the loss is a discard, listed and counted.
func TestConvergeUnknownDiscard(t *testing.T) {
	const unk = "com.u.k"
	ps := cvUnkWorld(t, "cvunk4", unk, "com.a.x")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A", cvAllScopes...)
	a.cvUnfetched(unk)
	a.save("q1")
	cvFetched(t)
	b.change("com.a.x", "B", cvAllScopes...)
	b.cvUnfetched(unk)
	l := b.save("q2")
	cvFetched(t)
	for _, sc := range cvAllScopes {
		cvWant(t, b, sc, "com.a.x", "A "+sc)
	}
	if !strings.Contains(l, "0 without a digest, 1 unknown (NWP-20261209-02)") {
		t.Fatalf("fixture: B's seal is not partial:\n%s", l)
	}
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " discard=1 ") || !strings.Contains(ln, " unknown=1 own=0 other=0 woke=0 doubt=0 ") {
		t.Fatalf("B's vault line: %q", ln)
	}
	if d := cvDiscards(b); !strings.Contains(d, "com.a.x\tvault\t") {
		t.Fatalf("B's discard list does not name the lost unit: %q", d)
	}
}

// C5: a retry never takes a verdict on a unit its round could not judge: retake refuses a plan with an unknown unit,
// and takes the same plan without one.
func TestConvergeUnknownRetake(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	d := "0123456789abcdef0123456789abcdef"
	m := chunkManifest{Version: 2, Chunks: []string{"c0", "footer"}, PkgIdx: true, PkgSum: map[string]string{"com.a.x": d}}
	run := func(unk map[string]bool) bool {
		c := &convergeRun{profile: "cvunk5", plan: &convergePlan{mode: cvOn, unk: unk, bsum: map[string]string{"com.a.x": d}, pinned: map[string]bool{}},
			local: map[string]string{"com.a.x": d}, walked: m, old: m}
		_, ok := c.retake(m)
		return ok
	}
	if !run(nil) {
		t.Fatal("fixture: retake refused a plan with no unknown unit")
	}
	if run(map[string]bool{"com.u.k": true}) {
		t.Fatal("retake took a verdict over a plan with an unknown unit")
	}
}

// C6: the round collects a unit's unknown state even when the other side of that scope has no index. An unindexed
// vault base, a pin on the unit and a partial stored head that lists it unknown: the unit never enters Remote, and
// the round records it unknown.
func TestConvergeUnknownUnindexedCounterpart(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_ROUND", "r6")
	const bare, pass, unk = "cvunk6", "pw6", "com.u.k"
	d := "0123456789abcdef0123456789abcdef"
	convergeWriteBaseOf(profileRefV2(bare, pass), "h0", chunkManifest{Version: 2, Chunks: []string{"c0", "footer"}}, true)
	if b, ok := convergeReadBase(profileRefV2(bare, pass)); !ok || b.Idx {
		t.Fatalf("fixture: the vault base is not an unindexed base: %+v %v", b, ok)
	}
	convergePin(bare, pass, map[string]bool{unk: true})
	rm := chunkManifest{Version: 2, Chunks: []string{"c1", "footer"}, PkgSum: map[string]string{"com.a.x": d}, PkgUnk: []string{unk}}
	convergePlanRound("bad://nowhere", bare, pass, "h1", rm) // the other scopes' heads do not read: they are skipped
	var r convergeRound
	if !convergeRead(convergeRoundFile(bare, pass, "r6"), &r) {
		t.Fatal("no round was written")
	}
	for _, u := range r.Remote {
		if u == unk {
			t.Fatalf("an unknown unit entered Remote when its base was unindexed: %v", r.Remote)
		}
	}
	if len(r.Unk) != 1 || r.Unk[0] != unk {
		t.Fatalf("the round does not record the unknown unit: %v", r.Unk)
	}
}

// C7: one verdict per unit across scopes. The vault lists a unit unknown; #de holds its digest in the base and the
// indexed #de head lacks it, and Gone names it. The #de plan neither deletes it nor gives it the remote side, and a
// retry of that plan is refused.
func TestConvergeUnknownGoneAcrossScopes(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", "1")
	cvWriteOwn(t, cvOwnDefault)
	t.Setenv("NOWHERE_ROUND", "r7")
	const bare, pass, unk = "cvunk7", "pw7", "com.u.k"
	d := "0123456789abcdef0123456789abcdef"
	vm := chunkManifest{Version: 2, Chunks: []string{"c0", "footer"}, PkgSum: map[string]string{"com.a.x": d}, PkgUnk: []string{unk}}
	convergeWriteBaseOf(profileRefV2(bare, pass), "hv", vm, true)
	de := chunkManifest{Version: 2, Chunks: []string{"c0", "footer"}, PkgIdx: true, PkgSum: map[string]string{"com.a.x": d, unk: d}}
	convergeWriteBaseOf(profileRefV2(bare+"#de", pass), "hd0", de, true)
	convergePlanRound("bad://nowhere", bare, pass, "hv", vm)
	f := convergeRoundFile(bare, pass, "r7")
	var r convergeRound
	if !convergeRead(f, &r) {
		t.Fatal("no round was written")
	}
	r.Heads["#de"], r.Gone = "hd1", []string{unk} // the #de head moved past the base, and the #apps head's Gone names it
	if err := convergeWrite(f, r); err != nil {
		t.Fatal(err)
	}
	rde := chunkManifest{Version: 2, Chunks: []string{"c2", "footer"}, PkgIdx: true, PkgSum: map[string]string{"com.a.x": d}}
	p := convergePlanFor(bare+"#de", pass, "hd1", rde)
	if p == nil || p.why != "" {
		t.Fatalf("fixture: the #de plan is not a converging plan: %+v", p)
	}
	if p.del[unk] || p.remote[unk] {
		t.Fatalf("Gone deletes #de while the same round keeps the unknown vault unit: del=%v remote=%v", p.del, p.remote)
	}
	if !p.unk[unk] {
		t.Fatalf("the #de plan does not hold the round's unknown unit: %v", p.unk)
	}
}

// C8: the round collects a base's unknown units even when that scope's stored head does not read. An indexed vault
// base, a partial #de base that lists the unit unknown, and a pin on the unit; the #de head is unreadable. The unit
// never enters Remote, and the round records it unknown (RF-001).
func TestConvergeUnknownBaseUnreadableRemote(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_ROUND", "r8")
	const bare, pass, unk = "cvunk8", "pw8", "com.u.k"
	d := "0123456789abcdef0123456789abcdef"
	vm := chunkManifest{Version: 2, Chunks: []string{"c0", "footer"}, PkgIdx: true, PkgSum: map[string]string{"com.a.x": d}}
	convergeWriteBaseOf(profileRefV2(bare, pass), "hv", vm, true)
	de := chunkManifest{Version: 2, Chunks: []string{"c0", "footer"}, PkgSum: map[string]string{"com.a.x": d}, PkgUnk: []string{unk}}
	convergeWriteBaseOf(profileRefV2(bare+"#de", pass), "hd0", de, true)
	if b, ok := convergeReadBase(profileRefV2(bare+"#de", pass)); !ok || len(b.Unk) != 1 || b.Unk[0] != unk {
		t.Fatalf("fixture: the #de base is not a partial base listing %s: %+v %v", unk, b, ok)
	}
	convergePin(bare, pass, map[string]bool{unk: true})
	convergePlanRound("bad://nowhere", bare, pass, "hv", vm) // the #de, #keys and #apps heads do not read
	var r convergeRound
	if !convergeRead(convergeRoundFile(bare, pass, "r8"), &r) {
		t.Fatal("no round was written")
	}
	for _, u := range r.Remote {
		if u == unk {
			t.Fatalf("a unit unknown in a base whose stored head did not read entered Remote: %v", r.Remote)
		}
	}
	if len(r.Unk) != 1 || r.Unk[0] != unk {
		t.Fatalf("the round does not record the unknown unit: %v", r.Unk)
	}
}

// ---------------------------------------------------------------------------------------------------
// NWP-20261228-01: this phone's own units (the header's THIS PHONE'S OWN UNITS, docs/multi-device-convergence.md §9.1)
// ---------------------------------------------------------------------------------------------------

// TestConvergeOwnListMissing: with no own list, an empty one or one with a line that is not a package name, every
// scope's plan doubts no-own (#apps included) and takes today's path; a moved head is still refused as head-moved.
func TestConvergeOwnListMissing(t *testing.T) {
	cases := []struct {
		name string
		set  func(t *testing.T)
	}{
		{"missing", func(t *testing.T) { os.Remove(convergeOwnFile()) }},
		{"empty", func(t *testing.T) { cvWriteOwn(t, "") }},
		{"bad-line", func(t *testing.T) { cvWriteOwn(t, "com.example.headless\ncom.example/bad\n") }},
	}
	for i, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			ps := cvAppsWorld(t, fmt.Sprintf("cvownmiss%d", i), "com.a.x", "com.b.y")
			b := ps[1]
			b.do(func() { c.set(t) })
			b.change("com.b.y", "B", "", "#de", "#keys", "#apps")
			for _, sc := range []string{"", "#de", "#keys", "#apps"} {
				_, l := b.sealIn("om1", sc)
				if ln := cvLine(l, convergeScopeWord(sc)); !strings.Contains(ln, " doubt=1 why=no-own ") {
					t.Fatalf("scope %q with the own list %s: %q\n%s", sc, c.name, ln, l)
				}
			}
		})
	}
	t.Run("head-moved", func(t *testing.T) {
		ps := cvWorld(t, "cvownmoved", "1", 2, "com.a.x", "com.b.y")
		a, b := ps[0], ps[1]
		b.do(func() { os.Remove(convergeOwnFile()) })
		b.change("com.b.y", "B", cvAllScopes...)
		if r, l := b.sealIn("mm1", ""); r != "" {
			t.Fatalf("B's vault: %s\n%s", r, l)
		}
		a.change("com.a.x", "A", "#de")
		if r, l := a.sealIn("mm2", "#de"); r != "" {
			t.Fatalf("A's #de: %s\n%s", r, l)
		}
		r, l := b.sealIn("mm1", "#de")
		if ln := cvLine(l, "de"); r == "" || !strings.Contains(ln, "why=head-moved -- refused") {
			t.Fatalf("a moved head with no own list: refused=%q line=%q\n%s", r, ln, l)
		}
	})
	t.Run("reader", func(t *testing.T) {
		t.Setenv("NOWHERE_STATE", "")
		if own, ok := convergeOwn(); ok || own != nil {
			t.Fatalf("no state directory: own=%v ok=%v", own, ok)
		}
		t.Setenv("NOWHERE_STATE", t.TempDir())
		if err := os.MkdirAll(convergeOwnFile(), 0o700); err != nil { // a directory where the list is: unreadable
			t.Fatal(err)
		}
		if own, ok := convergeOwn(); ok || own != nil {
			t.Fatalf("an unreadable list: own=%v ok=%v", own, ok)
		}
		os.Remove(convergeOwnFile())
		for _, bad := range []string{"\n", "com.a\n\ncom.b\n", "com.a-b\n", "com a\n", "com.a\r\n", "com/a\n", "com.ä\n"} {
			cvWriteOwn(t, bad)
			if own, ok := convergeOwn(); ok || own != nil {
				t.Fatalf("the list %q: own=%v ok=%v", bad, own, ok)
			}
		}
		cvWriteOwn(t, "Com.A_9.z\ncom.b")
		own, ok := convergeOwn()
		if !ok || len(own) != 4 || !own["Com.A_9.z"] || !own["com.b"] || !own[""] || !own[chooserPkg] {
			t.Fatalf("a valid list: own=%v ok=%v", own, ok)
		}
	})
}

// TestConvergeOwnNotDeleted: Gone names a unit that is this phone's own, absent from the stored head and present in
// its base. The plan does not delete it: the walk publishes this phone's copy, counted as own.
func TestConvergeOwnNotDeleted(t *testing.T) {
	ps := cvWorld(t, "cvowndel", "1", 2, "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	for _, sc := range cvAllScopes {
		os.RemoveAll(filepath.Join(a.dirs[sc], "com.a.x"))
		os.Remove(filepath.Join(a.dirs[sc], "com.a.x.keys"))
	}
	a.save("od1")
	a.do(func() {
		dk := deriveKey(a.name+"#apps", a.pass)
		mj, _ := json.Marshal(chunkManifest{Version: 1, Gone: map[string]int64{"com.a.x": 1}})
		putHead(a.base, a.name+"#apps", a.pass, postBlob(a.base, seal(dk, append(append([]byte{}, cdcMagic...), mj...))))
	})
	b.do(func() { cvWriteOwn(t, "com.a.x\n") })
	b.change("com.b.y", "B", cvAllScopes...)
	l := b.save("od2")
	for _, sc := range cvAllScopes {
		cvWant(t, b, sc, "com.a.x", "seed com.a.x "+sc)
		cvWant(t, b, sc, "com.b.y", "B "+sc)
	}
	if ln := cvLine(l, "vault"); !strings.Contains(ln, " deleted=0 ") || !strings.Contains(ln, " own=1 ") {
		t.Fatalf("vault line: %q\n%s", ln, l)
	}
}

// TestConvergeOwnAppsNotMoved: an app this phone counts as its own moved only in #apps on another phone. It is not
// "an app moved outside the verdicts": the #apps plan applies (no apps-moved doubt) and publishes this phone's line.
func TestConvergeOwnAppsNotMoved(t *testing.T) {
	ps := cvAppsWorld(t, "cvownapps", "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	a.change("com.a.x", "A", "#apps")
	a.write("#apps", appManifestRel, cvAppsLines(map[string]int{"com.a.x": 2, "com.b.y": 1}))
	a.save("oa1", "#apps")
	b.do(func() { cvWriteOwn(t, "com.a.x\n") })
	b.change("com.b.y", "B", "", "#apps")
	b.write("#apps", appManifestRel, cvAppsLines(map[string]int{"com.a.x": 1, "com.b.y": 3}))
	b.save("oa2", "", "#de", "#keys")
	_, l := b.sealIn("oa2", "#apps")
	if ln := cvLine(l, "apps"); strings.Contains(ln, "apps-moved") || !strings.Contains(ln, " remote=0 ") {
		t.Fatalf("an own app that moved in #apps: %q\n%s", ln, l)
	}
}

// TestConvergeOwnNeverProviders: the record providers are never this phone's own, whatever the list names.
func TestConvergeOwnNeverProviders(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	cvWriteOwn(t, strings.Join(convergeNotOwn, "\n")+"\ncom.example.headless\n")
	own, ok := convergeOwn()
	if !ok {
		t.Fatal("a valid list read as no list")
	}
	for _, u := range []string{"com.android.providers.telephony", "com.android.providers.contacts",
		"com.android.providers.calendar", "com.android.providers.blockednumber", "com.android.providers.userdictionary"} {
		if own[u] {
			t.Errorf("the record provider %s is this phone's own", u)
		}
	}
	if !own["com.example.headless"] || !own[""] || !own[chooserPkg] || len(own) != 3 {
		t.Fatalf("own=%v", own)
	}
	cvWriteOwn(t, "com.android.providers.contacts\n") // a list of providers only is still a list
	if own, ok := convergeOwn(); !ok || len(own) != 2 || !own[""] || !own[chooserPkg] {
		t.Fatalf("a providers-only list: own=%v ok=%v", own, ok)
	}
}

// NWP-20261228-03: the carry arms the stale-base guard only where it runs. Under measure and off the same doubt
// publishes, logged refusal=false; NOWHERE_SEQ_GUARD=1 still refuses as before. NWP-20261230-10: with NOWHERE_CONVERGE=1
// a stale #sys base is refused too (#sys is one first-wins unit, docs/multi-device-convergence.md section 9.1) and A's
// stored #sys stays; a full seal and a scope outside both (#wallet) are not refused by the flag alone.
func TestConvergeGuardArmedOnlyWhenOn(t *testing.T) {
	full := false // B's seal is a full seal: it takes part in no round
	stored := ""  // the stored sys.xml after B's seal, for #sys and #wallet
	// staleSeal: A publishes a change, B (signed in before it, its base gone) seals scope over A's head.
	staleSeal := func(t *testing.T, name, mode, guard, scope string) (refused, log string) {
		t.Helper()
		ps := cvWorld(t, name, mode, 2, "com.a.x")
		t.Setenv("NOWHERE_SEQ_GUARD", guard)
		a, b := ps[0], ps[1]
		if scope == "#sys" || scope == "#wallet" {
			for _, p := range ps {
				p.dirs[scope] = t.TempDir()
			}
			a.write(scope, "sys.xml", "seed sys")
			if r, l := a.sealIn("q0", scope); r != "" {
				t.Fatalf("setup %s seal: %s\n%s", scope, r, l)
			}
			b.login(scope)
			a.write(scope, "sys.xml", "A sys")
			b.write(scope, "sys.xml", "B sys")
		} else {
			a.change("com.a.x", "A", scope)
		}
		if r, l := a.sealIn("q1", scope); r != "" {
			t.Fatalf("A's seal: %s\n%s", r, l)
		}
		b.do(func() { os.RemoveAll(filepath.Dir(convergeBaseFile(profileRefV2(b.name, b.pass)))) })
		sealRefusedWhy = ""
		if full {
			t.Setenv("NOWHERE_SEAL_FULL", "1")
		}
		r, l := b.sealIn("q2", scope)
		if scope == "#sys" || scope == "#wallet" {
			stored = a.stored(scope, "sys.xml")
		}
		return r, l
	}
	for _, mode := range []string{"measure", "0"} {
		for _, sc := range []string{"", "#de", "#keys"} {
			r, l := staleSeal(t, "cvarm"+mode+strings.TrimPrefix(sc, "#"), mode, "0", sc)
			if r != "" || !strings.Contains(l, "refusal=false") || strings.Contains(l, "arms the guard") {
				t.Fatalf("%s, scope %q: a stale seal was %s; it must publish with refusal=false\n%s", mode, sc, outcome(r), l)
			}
		}
	}
	for _, mode := range []string{"measure", "0"} {
		r, l := staleSeal(t, "cvarmsys"+mode, mode, "0", "#sys")
		if !strings.Contains(l, "STALE BASE --") {
			t.Fatalf("setup: the %s #sys seal saw no stale base\n%s", mode, l)
		}
		if r != "" || !strings.Contains(l, "refusal=false") || strings.Contains(l, "STALE BASE refused") || stored != "B sys" {
			t.Fatalf("%s: a stale #sys seal was %s (stored %q); it must publish with refusal=false\n%s", mode, outcome(r), stored, l)
		}
	}
	r, l := staleSeal(t, "cvarmsys", "1", "0", "#sys")
	if !strings.Contains(l, "STALE BASE --") {
		t.Fatalf("setup: the #sys seal saw no stale base\n%s", l)
	}
	if r == "" || sealRefusedWhy != "stale-base" || strings.Contains(l, "arms the guard") ||
		!strings.Contains(l, "STALE BASE refused -- NOWHERE_CONVERGE=1: #sys is first-wins, the stored copy stays (NWP-20261230-10)") {
		t.Fatalf("on: a stale #sys seal was %s (why %q); #sys is first-wins, so it must be refused\n%s", outcome(r), sealRefusedWhy, l)
	}
	if stored != "A sys" {
		t.Fatalf("on: the refused #sys seal left the stored sys.xml %q; A's copy must stay\n%s", stored, l)
	}
	r, l = staleSeal(t, "cvarmwallet", "1", "0", "#wallet")
	if !strings.Contains(l, "STALE BASE --") {
		t.Fatalf("setup: the #wallet seal saw no stale base\n%s", l)
	}
	if r != "" || !strings.Contains(l, "refusal=false") || strings.Contains(l, "STALE BASE refused") || stored != "B sys" {
		t.Fatalf("on: a #wallet seal was %s (stored %q) by the flag alone\n%s", outcome(r), stored, l)
	}
	r, l = staleSeal(t, "cvarmsysg", "1", "1", "#sys")
	if r == "" || sealRefusedWhy != "stale-base" || strings.Contains(l, "arms the guard") {
		t.Fatalf("NOWHERE_SEQ_GUARD=1: a stale #sys seal was %s (why %q)\n%s", outcome(r), sealRefusedWhy, l)
	}
	r, l = staleSeal(t, "cvarmmeasg", "measure", "1", "")
	if r == "" || sealRefusedWhy != "stale-base" || strings.Contains(l, "arms the guard") {
		t.Fatalf("measure, NOWHERE_SEQ_GUARD=1: a stale vault seal was %s (why %q)\n%s", outcome(r), sealRefusedWhy, l)
	}
	// With the flag on, every convergence scope's doubt is refused, and a full seal (no round) keeps the flag out.
	for _, sc := range []string{"", "#de", "#keys"} {
		r, l = staleSeal(t, "cvarmon"+strings.TrimPrefix(sc, "#"), "1", "0", sc)
		if r == "" || sealRefusedWhy != "stale-base" || !strings.Contains(l, "arms the guard") {
			t.Fatalf("on, scope %q: a stale seal in doubt was %s (why %q)\n%s", sc, outcome(r), sealRefusedWhy, l)
		}
	}
	full = true
	r, l = staleSeal(t, "cvarmfull", "1", "0", "")
	if r != "" || !strings.Contains(l, "refusal=false") || strings.Contains(l, "arms the guard") {
		t.Fatalf("on: a full seal takes part in no round, yet it was %s by the flag alone\n%s", outcome(r), l)
	}
	r, l = staleSeal(t, "cvarmfullsys", "1", "0", "#sys")
	if r != "" || !strings.Contains(l, "refusal=false") || strings.Contains(l, "STALE BASE refused") || stored != "B sys" {
		t.Fatalf("on: a full #sys seal was %s (stored %q) by the flag alone\n%s", outcome(r), stored, l)
	}
}

// NWP-20261230-10: with NOWHERE_CONVERGE=1 and NOWHERE_SEQ_GUARD=0 the #media site after the walk is armed as M3's
// NOWHERE_SEQ_GUARD=1 arms it (docs/multi-device-convergence.md section 9.1, "#media keeps its own carry"): a stale base
// publishes when the essential carry folded the stored head in, and is refused when the carry declined. Measure arms
// nothing, and with the carry off the flag alone does not arm the pre-walk guard for #media.
func TestConvergeGuardMediaUnderConverge(t *testing.T) {
	const pass = "correct horse battery staple"
	// bSeal is B's stale #media seal: its refusal, the reason and the log.
	bSeal := func(t *testing.T, b *handset) (refused, why, log string) {
		t.Helper()
		sealRefusedWhy = ""
		log = captureStdout(t, func() { refused = b.seal("#media") })
		if !strings.Contains(log, "STALE BASE --") {
			t.Fatalf("setup: B's #media seal saw no stale base\n%s", log)
		}
		return refused, sealRefusedWhy, log
	}
	// folding: B restored the head, A then adds a photo and seals; B's carry folds A's head in.
	folding := func(t *testing.T, name, mode string) (a, b *handset) {
		t.Helper()
		essentialMediaEnv(t)
		t.Setenv("NOWHERE_STATE", t.TempDir())
		t.Setenv("NOWHERE_CONVERGE", mode)
		t.Setenv("NOWHERE_SEQ_GUARD", "0")
		a, b = twoWriters(t, name, pass)
		a.put("Documents/shared.txt", "both handsets hold this")
		if msg := a.seal("#media"); msg != "" {
			t.Fatalf("setup seal: %s", msg)
		}
		atLogin := a.head("#media")
		b.put("Documents/shared.txt", "both handsets hold this")
		b.as(func() { loginArrived(profileRefV2(name+"#media", pass), atLogin) })
		a.put("DCIM/from-a.jpg", "a small photo")
		if msg := a.seal("#media"); msg != "" {
			t.Fatalf("A's photo seal: %s", msg)
		}
		return a, b
	}
	// declining: B restored a head sealed before the carry's index (TestMediaCarry_APreFlagRestoredHeadStillSkipsTheCarry),
	// so with the carry on B's carry skips and does not fold A's newer head in.
	declining := func(t *testing.T, name, mode string) (a, b *handset) {
		t.Helper()
		essentialMediaEnv(t)
		t.Setenv("NOWHERE_STATE", t.TempDir())
		t.Setenv("NOWHERE_CONVERGE", mode)
		t.Setenv("NOWHERE_SEQ_GUARD", "0")
		a, b = twoWriters(t, name, pass)
		t.Setenv("NOWHERE_CARRY_ESSENTIAL_MEDIA", "0")
		a.put("DCIM/old.jpg", "sealed before the flag existed")
		if msg := a.seal("#media"); msg != "" {
			t.Fatalf("pre-flag seal: %s", msg)
		}
		atLogin := a.head("#media")
		b.as(func() { loginArrived(profileRefV2(name+"#media", pass), atLogin) })
		t.Setenv("NOWHERE_CARRY_ESSENTIAL_MEDIA", "1")
		if msg := a.seal("#media"); msg != "" {
			t.Fatalf("indexed seal: %s", msg)
		}
		return a, b
	}

	t.Run("on folding", func(t *testing.T) {
		_, b := folding(t, "cvmedfold", "1")
		r, _, l := bSeal(t, b)
		if r != "" || !strings.Contains(l, "refusal=true") ||
			!strings.Contains(l, "STALE BASE allowed -- the media carry folded the current head in") {
			t.Fatalf("on: a #media seal whose carry folded the head in was %s; it must publish with the allowed line\n%s", outcome(r), l)
		}
		m := headManifestOf(t, b.base, b.name+"#media", b.pass)
		if _, ok := m.Ess["DCIM/from-a.jpg"]; !ok {
			t.Fatalf("on: B's published head dropped A's essential file (head indexes %v)\n%s", keysOfEss(m.Ess), l)
		}
	})
	t.Run("on declining", func(t *testing.T) {
		a, b := declining(t, "cvmeddecl", "1")
		want := a.head("#media")
		r, why, l := bSeal(t, b)
		if !strings.Contains(l, "carry SKIPPED") {
			t.Fatalf("setup: B's carry did not decline\n%s", l)
		}
		if r == "" || why != "stale-base" || strings.Contains(l, "STALE BASE allowed") {
			t.Fatalf("on: a #media seal whose carry did not fold the head in was %s (why %q); it must be refused\n%s", outcome(r), why, l)
		}
		if got := a.head("#media"); got != want {
			t.Fatalf("on: the refused #media seal moved the head from %s to %s", short(want), short(got))
		}
	})
	t.Run("measure declining", func(t *testing.T) {
		_, b := declining(t, "cvmedmeas", "measure")
		r, _, l := bSeal(t, b)
		if r != "" || !strings.Contains(l, "refusal=false") || strings.Contains(l, "STALE BASE allowed") {
			t.Fatalf("measure: a stale #media seal was %s; it must publish with refusal=false\n%s", outcome(r), l)
		}
	})
	t.Run("on with the carry off", func(t *testing.T) {
		_, b := folding(t, "cvmedoff", "1")
		t.Setenv("NOWHERE_CARRY_ESSENTIAL_MEDIA", "0")
		r, _, l := bSeal(t, b)
		if r != "" || !strings.Contains(l, "refusal=false") || strings.Contains(l, "arms the guard") ||
			strings.Contains(l, "STALE BASE refused") {
			t.Fatalf("on, carry off: a stale #media seal was %s by the flag alone; it must publish with refusal=false\n%s", outcome(r), l)
		}
	})
}

// TestConvergeOtherOwnFallbacks (NWP-20261230-21): the cases where another phone's own index changes nothing. A head
// with no pown (B's own list is missing, so B's seal takes today's path and writes none) leaves B's unit a remote one;
// one label on both phones reads B's entry as this phone's, so the unit stays remote too; and a unit own on both phones
// publishes this phone's copy and is named under this phone's label only.
func TestConvergeOtherOwnFallbacks(t *testing.T) {
	const hw = "com.b.hw"
	run := func(name, la, lb, listB string) (*cvPhone, *cvPhone, string) {
		t.Helper()
		ps := cvWorld(t, name, "1", 2, "com.a.x", hw)
		a, b := ps[0], ps[1]
		a.setLabel(la)
		b.setLabel(lb)
		b.do(func() {
			if listB == "" {
				os.Remove(convergeOwnFile())
			} else {
				cvWriteOwn(t, listB)
			}
		})
		b.change(hw, "B", cvAllScopes...)
		for _, sc := range cvAllScopes {
			b.sealIn("f1", sc)
		}
		return a, b, a.save("f2")
	}
	t.Run("no-pown", func(t *testing.T) {
		a, _, l := run("cvothnopown", "Phone A", "Phone B", "")
		if ln := cvLine(l, "vault"); !strings.Contains(ln, " remote=1 ") || !strings.Contains(ln, " other=0 ") {
			t.Fatalf("A's vault line: %q\n%s", ln, l)
		}
		cvWant(t, a, "", hw, "B ")
	})
	t.Run("one-label", func(t *testing.T) {
		a, _, l := run("cvothlabel", "Same", "Same", hw+"\n")
		for _, sc := range []string{"vault", "de", "keys"} {
			if ln := cvLine(l, sc); !strings.Contains(ln, " remote=1 ") || !strings.Contains(ln, " other=0 ") {
				t.Fatalf("A's %s line: %q\n%s", sc, ln, l)
			}
		}
		cvWant(t, a, "#de", hw, "B #de")
	})
	t.Run("own-on-both", func(t *testing.T) {
		ps := cvWorld(t, "cvothboth", "1", 2, "com.a.x", hw)
		a, b := ps[0], ps[1]
		a.setLabel("Phone A")
		b.setLabel("Phone B")
		for _, p := range ps {
			p.do(func() { cvWriteOwn(t, hw+"\n") })
		}
		b.change(hw, "B", cvAllScopes...)
		b.save("f1")
		a.change(hw, "A", cvAllScopes...)
		l := a.save("f2")
		for _, sc := range []string{"vault", "de", "keys"} {
			if ln := cvLine(l, sc); !strings.Contains(ln, " other=0 ") || !strings.Contains(ln, " discard=0 ") || !strings.Contains(ln, " remote=0 ") {
				t.Fatalf("A's %s line: %q\n%s", sc, ln, l)
			}
		}
		for _, sc := range cvAllScopes {
			cvWant(t, a, sc, hw, "A "+sc)
			po := twPown(a, sc)
			for _, u := range po["Phone B"] {
				if u == hw {
					t.Fatalf("scope %q: the unit own on both phones is still named under B's label: %v", sc, po)
				}
			}
			has := false
			for _, u := range po["Phone A"] {
				has = has || u == hw
			}
			if !has {
				t.Fatalf("scope %q: the unit own on both phones is not named under A's label: %v", sc, po)
			}
		}
	})
}

// TestConvergeRetakeOtherOwn (NWP-20261230-21): a retry that flips a unit the re-read head names as another phone's
// own carries it as any flip, but it is no discard and no pin, and the re-assembled head names it under that label.
func TestConvergeRetakeOtherOwn(t *testing.T) {
	old := deviceLabelPath
	deviceLabelPath = filepath.Join(t.TempDir(), "device-label")
	t.Cleanup(func() { deviceLabelPath = old })
	if err := os.WriteFile(deviceLabelPath, []byte("Phone A\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	const hw, app = "com.b.hw", "com.a.x"
	rt := convergeRetaken{
		m:       chunkManifest{PkgOwn: map[string][]string{"Phone A": {"", hw}}},
		flip:    map[string]bool{hw: true, app: true},
		discard: map[string]bool{hw: true, app: true},
		pin:     map[string]bool{hw: true, app: true},
	}
	walked := rt.m.PkgOwn
	convergeRetakeOther(&rt, map[string]bool{"": true}, chunkManifest{PkgOwn: map[string][]string{"Phone B": {hw}, "Phone A": {app}}})
	if rt.discard[hw] || rt.pin[hw] || !rt.discard[app] || !rt.pin[app] {
		t.Fatalf("discard %v pin %v: want only %s in each", rt.discard, rt.pin, app)
	}
	if got := fmt.Sprint(rt.m.PkgOwn); got != fmt.Sprint(map[string][]string{"Phone A": {""}, "Phone B": {hw}}) {
		t.Fatalf("pown %s", got)
	}
	if fmt.Sprint(walked) != fmt.Sprint(map[string][]string{"Phone A": {"", hw}}) {
		t.Fatalf("the walked manifest's pown changed in place: %v", walked)
	}
}

// TestConvergeOtherOwnPartialBase (NWP-20261230-21, review RF-001): A's base lists B's hardware unit unknown (an older
// build sealed it unread), then B seals an indexed head that names the unit under B's label. The pown entry wins over
// the missing base digest: A carries B's span, keeps the entry, and counts the unit other=1, never unknown.
func TestConvergeOtherOwnPartialBase(t *testing.T) {
	const hw = "com.b.hw"
	ps := cvUnkWorld(t, "cvothpart", hw, "com.a.x")
	a, b := ps[0], ps[1]
	a.setLabel("Phone A")
	b.setLabel("Phone B")
	b.do(func() { cvWriteOwn(t, hw+"\n") })
	b.change(hw, "B", "", "#de")
	b.save("op1", "", "#de")
	for _, sc := range []string{"", "#de"} {
		if po := twPown(b, sc); len(po["Phone B"]) == 0 || po["Phone B"][len(po["Phone B"])-1] != hw {
			t.Fatalf("fixture: B's %q head does not name its unit under B's label: %v", sc, po)
		}
	}
	a.change("com.a.x", "A", "", "#de")
	l := a.save("op2", "", "#de")
	for _, sc := range []string{"vault", "de"} {
		ln := cvLine(l, sc)
		for _, w := range []string{" other=1 ", " unknown=0 ", " remote=0 ", " discard=0 ", " doubt=0 "} {
			if !strings.Contains(ln, w) {
				t.Errorf("A's %s line: %q, want%s", sc, ln, w)
			}
		}
	}
	for _, sc := range []string{"", "#de"} {
		cvWant(t, a, sc, hw, "B "+sc)
		cvWant(t, a, sc, "com.a.x", "A "+sc)
		po := twPown(a, sc)
		has := false
		for _, u := range po["Phone B"] {
			has = has || u == hw
		}
		if !has {
			t.Errorf("scope %q: A's head lost B's pown entry: %v", sc, po)
		}
	}
}

// TestConvergeOtherOwnRetryReturnToBase (NWP-20261230-21, review RF-002): A's base holds B's hardware unit at S0, A's
// walk carried B's S1 under B's label, and before A's publish lands B returns the unit to S0. The retry takes the
// re-read head's copy of another phone's own unit whatever the base says, so it publishes S0, not S1.
func TestConvergeOtherOwnRetryReturnToBase(t *testing.T) {
	old := deviceLabelPath
	deviceLabelPath = filepath.Join(t.TempDir(), "device-label")
	t.Cleanup(func() { deviceLabelPath = old })
	if err := os.WriteFile(deviceLabelPath, []byte("Phone A\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	const hw, app = "com.b.hw", "com.a.x"
	s0, s1, d := strings.Repeat("0", 32), strings.Repeat("1", 32), strings.Repeat("a", 32)
	pown := map[string][]string{"Phone B": {hw}}
	walked := chunkManifest{Version: 2, Chunks: []string{"ca", "c-s1", "footer"}, PkgIdx: true,
		PkgSum: map[string]string{app: d, hw: s1}, PkgSpan: map[string][][2]int{app: {{0, 1}}, hw: {{1, 2}}}, PkgOwn: pown}
	rm := chunkManifest{Version: 2, Chunks: []string{"ca", "c-s0", "footer"}, PkgIdx: true,
		PkgSum: map[string]string{app: d, hw: s0}, PkgSpan: map[string][][2]int{app: {{0, 1}}, hw: {{1, 2}}}, PkgOwn: pown}
	c := &convergeRun{profile: "cvothretry", plan: &convergePlan{mode: cvOn, bsum: map[string]string{app: d, hw: s0},
		pinned: map[string]bool{}, own: map[string]bool{"": true}},
		local: map[string]string{app: d, hw: s0}, walked: walked, old: walked}
	rt, ok := c.retake(rm)
	if !ok {
		t.Fatal("the retry refused")
	}
	if got := rt.m.PkgSum[hw]; got != s0 {
		t.Fatalf("the retry publishes %s of B's own unit, want B's latest %s", got, s0)
	}
	if ch, _, ok := pkgSpanChunks(rt.m, hw); !ok || fmt.Sprint(ch) != "[c-s0]" {
		t.Fatalf("the retry's span of B's own unit holds %v (%v), want [c-s0]", ch, ok)
	}
	if rt.discard[hw] || rt.pin[hw] {
		t.Fatalf("B's own unit is a discard (%v) or a pin (%v)", rt.discard[hw], rt.pin[hw])
	}
	if fmt.Sprint(rt.m.PkgOwn) != fmt.Sprint(pown) {
		t.Fatalf("pown %v, want %v", rt.m.PkgOwn, pown)
	}
}

// TestConvergeOtherOwnRetrySameDigestOwnership (NWP-20261230-21, review RF-003): A's walk read a head with no pown,
// and before A's publish lands B names its hardware unit under B's label with the unit's bytes unchanged. The retry
// flips nothing for the unit (the digests match), yet the published head names it under B's label, so A's next round
// still leaves it out of its verdicts.
func TestConvergeOtherOwnRetrySameDigestOwnership(t *testing.T) {
	old := deviceLabelPath
	deviceLabelPath = filepath.Join(t.TempDir(), "device-label")
	t.Cleanup(func() { deviceLabelPath = old })
	if err := os.WriteFile(deviceLabelPath, []byte("Phone A\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	const hw, app = "com.b.hw", "com.a.x"
	s0, d := strings.Repeat("0", 32), strings.Repeat("a", 32)
	pown := map[string][]string{"Phone B": {hw}}
	walked := chunkManifest{Version: 2, Chunks: []string{"ca", "c-s0", "footer"}, PkgIdx: true,
		PkgSum: map[string]string{app: d, hw: s0}, PkgSpan: map[string][][2]int{app: {{0, 1}}, hw: {{1, 2}}}}
	rm := chunkManifest{Version: 2, Chunks: []string{"ca", "c-s0", "footer"}, PkgIdx: true,
		PkgSum: map[string]string{app: d, hw: s0}, PkgSpan: map[string][][2]int{app: {{0, 1}}, hw: {{1, 2}}}, PkgOwn: pown}
	c := &convergeRun{profile: "cvothsame", plan: &convergePlan{mode: cvOn, bsum: map[string]string{app: d, hw: s0},
		pinned: map[string]bool{}, own: map[string]bool{"": true}},
		local: map[string]string{app: d, hw: s0}, walked: walked, old: walked}
	rt, ok := c.retake(rm)
	if !ok {
		t.Fatal("the retry refused")
	}
	if rt.flip[hw] {
		t.Fatalf("fixture: the equal digests flipped %s", hw)
	}
	if fmt.Sprint(rt.m.PkgOwn) != fmt.Sprint(pown) {
		t.Fatalf("pown %v, want %v", rt.m.PkgOwn, pown)
	}
	if walked.PkgOwn != nil {
		t.Fatalf("the walked manifest's pown changed in place: %v", walked.PkgOwn)
	}
}

// The other phone saves an app again and again; nobody touches it here. This phone must not be told anything.
func TestS18AppsUntouchedIsNotTold(t *testing.T) {
	ps := cvWorld(t, "s18aquiet", "1", 2, s18aX, s18aY)
	a, b := ps[0], ps[1]
	for i := 1; i <= 3; i++ {
		text := fmt.Sprintf("A%d", i)
		a.change(s18aX, text, cvAllScopes...)
		a.save("a" + text)
		b.save("b" + text)
		for _, sc := range cvAllScopes {
			cvWant(t, b, sc, s18aX, text+" "+sc)
		}
		s18aNotTold(t, b, "after the other phone's save "+text)
	}
}

// This phone holds an older copy of an app that the other phone changed. An edit made here on that older copy cannot
// be kept (the first saved copy wins); the person must be told, once for each edit, and not again when nothing is new.
func TestS18AppsEditOnAnOldCopyIsToldOnce(t *testing.T) {
	ps := cvWorld(t, "s18aold", "1", 2, s18aX, s18aY)
	a, b := ps[0], ps[1]
	a.change(s18aX, "A1", s18aData...)
	a.save("a1", s18aData...)
	b.save("b1", s18aData...)
	s18aNotTold(t, b, "after a quiet save")
	b.change(s18aX, "B1", s18aData...)
	b.save("b2", s18aData...)
	if n := b.s18aTold(s18aX); n != 2 {
		t.Fatalf("B's edit is not in the store, and B lists %d of 2 scopes as lost: %q", n, cvDiscards(b))
	}
	b.save("b3", s18aData...)
	a.change(s18aX, "A2", s18aData...)
	a.save("a2", s18aData...)
	b.save("b4", s18aData...)
	if n := b.s18aTold(s18aX); n != 2 {
		t.Fatalf("B did nothing more and is told again (%d lines): %q", n, cvDiscards(b))
	}
	b.change(s18aX, "B2", s18aData...)
	b.save("b5", s18aData...)
	if n := b.s18aTold(s18aX); n != 4 {
		t.Fatalf("B's second edit is not told (%d lines, want 4): %q", n, cvDiscards(b))
	}
	s18aWant(t, b, s18aX, "A2")
}

// A change of the PIN on this phone writes a new stored head over the other phone's save, with the same data in it.
// This phone's next save must still see that the other phone changed an app. (A renewal of the storage plan and a phone
// pairing write such a head too.)
func TestS18AppsPinChangeDoesNotHideTheOther(t *testing.T) {
	ps := cvWorld(t, "s18apin", "1", 2, s18aX, s18aY)
	a, b := ps[0], ps[1]
	a.change(s18aX, "A1", s18aData...)
	a.save("a1", s18aData...)
	b.do(func() {
		if err := setStoredPIN(b.base, b.name, b.pass, "123456", nil); err != nil {
			t.Fatalf("fixture: the PIN was not set: %v", err)
		}
	})
	b.change(s18aY, "B1", s18aData...)
	b.save("b1", s18aData...)
	s18aWant(t, b, s18aX, "A1")
	s18aWant(t, b, s18aY, "B1")
	s18aNotTold(t, b, "after a PIN change")
}

// An On-demand app whose data this phone never fetched: the other phone changes it. Nothing was changed here. A save that
// cannot read which apps those are is refused, and says nothing of any app: nobody is told, and no app is behind for it.
func TestS18AppsUnfetchedIsNotTold(t *testing.T) {
	ps := cvWorld(t, "s18aunf", "1", 2, s18aX, s18aY)
	a, b := ps[0], ps[1]
	for i := 1; i <= 2; i++ {
		text := fmt.Sprintf("A%d", i)
		cvFetched(t)
		a.change(s18aX, text, s18aData...)
		a.save("a"+text, s18aData...)
		b.cvUnfetched(s18aX)
		list := os.Getenv("NOWHERE_UNFETCHED_LIST")
		t.Setenv("NOWHERE_UNFETCHED_LIST", filepath.Join(t.TempDir(), "gone"))
		for _, sc := range s18aData {
			if rf, l := b.sealIn("unread"+text, sc); rf == "" || sealRefusedWhy != "unfetched-unknown" || !strings.Contains(l, "why=unfetched-list") {
				t.Fatalf("scope %q: refused %q, why %q, want unfetched-unknown\n%s", sc, rf, sealRefusedWhy, l)
			}
		}
		s18aNotTold(t, b, "a save that could not read which apps are not here")
		if n := len(b.critBehind()); n != 0 {
			t.Fatalf("a save that could not read which apps are not here left %d app(s) behind", n)
		}
		t.Setenv("NOWHERE_UNFETCHED_LIST", list)
		b.save("b"+text, s18aData...)
		s18aWant(t, b, s18aX, text)
		s18aNotTold(t, b, "an app whose data is not on this phone")
	}
}

// The other phone's head lands between this phone's look at the store and its own save. The retry takes that head in. An
// app that only the sign-in wake wrote here, and an app whose older copy was already judged, are not lost changes.
func TestS18AppsOvertakenSaveTellsNothing(t *testing.T) {
	r := s18aRace(t, "s18aretry", s18aX, s18aY, cvWakePkg)
	a, b := r.a, r.b
	a.cvWake(cvWakePkg)
	s18aSettle(t, a)
	b.change(s18aX, "B1", "")
	b.save("b1", "")
	a.save("a1", "") // X is behind here, and judged
	s18aNotTold(t, a, "after the first save")
	h1 := r.get()
	b.change(s18aX, "B2", "")
	b.change(cvWakePkg, "B2", "")
	b.save("b2", "")
	r.hb = r.get()
	r.set(h1)
	a.change(s18aY, "A2", "")
	rf, l := r.sealLosing(t, "a2")
	if rf != "" || !strings.Contains(l, "landed flipped=2") {
		t.Fatalf("the staging did not hold: %q\n%s", rf, l)
	}
	cvWant(t, a, "", s18aX, "B2 ")
	cvWant(t, a, "", cvWakePkg, "B2 ")
	cvWant(t, a, "", s18aY, "A2 ")
	s18aNotTold(t, a, "a save that the other phone overtook")
	// The edit made here on the older copy after that is a lost change, and is told.
	a.change(s18aX, "A3", "")
	a.save("a3", "")
	if n := a.s18aTold(s18aX); n != 1 {
		t.Fatalf("an edit on the older copy: told %d times, want 1", n)
	}
}

// The person puts back an earlier version of the profile on phone B while phone A is signed in. That version was
// saved before the switch was on (its head has no round tag). A's next save must not undo it.
func TestS18CritEarlierVersionIsNotUndone(t *testing.T) {
	ps := cvWorld(t, "s18critroll", "measure", 2, s18aX, s18aY)
	a, b := ps[0], ps[1]
	var before uint64
	b.do(func() {
		_, v, _ := readVaultHead(b.base, b.name, b.pass)
		before = v.Version
	})
	t.Setenv("NOWHERE_CONVERGE", "1")
	a.login(s18aData...)
	b.login(s18aData...)
	a.change(s18aX, "A1", s18aData...)
	a.save("a1", s18aData...)
	a.change(s18aX, "A2", s18aData...)
	a.save("a2", s18aData...)
	b.do(func() {
		if _, err := rollbackHead(b.base, b.name, b.pass, before, nil); err != nil {
			t.Fatalf("fixture: the earlier version was not put back: %v", err)
		}
	})
	cvWant(t, b, "", s18aX, "seed "+s18aX+" ")
	a.change(s18aY, "A3", s18aData...)
	l := a.save("a3", s18aData...)
	if got := a.stored("", cvRel("", s18aX)); got != "seed "+s18aX+" " {
		t.Errorf("the person put the earlier version back, and the other phone's next save undid it: the store holds %q\n%s", got, cvLine(l, "vault"))
	}
}

// The older versions of a profile are in its vault's header. When that header does not open with the vault's key, the
// re-read answers "unreadable" and the save takes no verdict; it never answers "not an earlier version".
func TestS18EarlierVersionNeedsTheHeader(t *testing.T) {
	a := cvWorld(t, "s18hdr", "1", 1, s18aX)[0]
	vaultOf := func() (v *vault) {
		a.do(func() { _, v, _ = readVaultHead(a.base, a.name, a.pass) })
		return v
	}
	older := vaultOf().Manifest
	a.change(s18aX, "A1", s18aData...)
	a.save("a1", s18aData...)
	read := func() (ok bool, m chunkManifest) {
		a.do(func() { _, m, ok = convergeRemoteHead(a.base, a.name, a.pass) })
		return ok, m
	}
	if ok, m := read(); !ok || m.sealed == 0 || m.sealed != vaultOf().LastSeal || !m.past[older] || len(m.past) != 1 {
		t.Fatalf("a head this phone just saved: readable %v, saved at %d, older versions %v; want the time of that save and the one version before it", ok, m.sealed, m.past)
	}
	keys := recRefUnread(t)
	if ok, _ := read(); ok {
		t.Fatal("the vault's header did not open, and the head still counted as read")
	}
	if len(*keys) != 1 || len((*keys)[0]) != 32 {
		t.Fatalf("the header was asked for with %d keys, want the vault's own", len(*keys))
	}
}

// A vault whose header does not open is a head that does not read: its older versions and the time of its last save are
// unknown, and no save goes over it, whatever the switch says.
func TestS18UnreadHeaderRefusesTheSave(t *testing.T) {
	for _, mode := range []string{"1", "measure", ""} {
		t.Run("mode "+mode, func(t *testing.T) {
			a := cvWorld(t, "s18hdrsave"+mode, mode, 1, s18aX)[0]
			head := a.headOf("")
			a.change(s18aX, "A1", "")
			recRefUnread(t)
			sealRefusedWhy = ""
			if rf, l := a.sealIn("a1", ""); rf == "" || sealRefusedWhy != "unreadable-head" {
				t.Fatalf("refused %q, why %q, want unreadable-head\n%s", rf, sealRefusedWhy, l)
			}
			if got := a.headOf(""); got != head {
				t.Fatalf("the stored head moved from %s to %s", short(head), short(got))
			}
		})
	}
}

// An On-demand app is opened here after the other phone saved it again. The fetch places the copy stored then, so an edit
// made after it is an edit of that copy and is stored; without an edit nothing is judged, told or put behind.
func TestS18FetchedAppIsOnTheCopyPlaced(t *testing.T) {
	for i, c := range []struct {
		what                string
		edit                bool
		saveCut, fetchTwice bool
	}{
		{what: "nothing changed here"},
		{what: "changed here", edit: true},
		{what: "after a save that was cut", saveCut: true},
		{what: "changed here, after a save that was cut", edit: true, saveCut: true},
		{what: "changed here, after a fetch that was cut", edit: true, fetchTwice: true},
	} {
		t.Run(c.what, func(t *testing.T) {
			ps := cvWorld(t, fmt.Sprintf("s18fetched%d", i), "1", 2, s18aX, s18aY)
			a, b := ps[0], ps[1]
			f := b.s18SignInWithout(s18aX)
			a.change(s18aX, "A1", s18aData...)
			a.save("a1", s18aData...)
			if c.saveCut { // carries the app's stored copy, and gives it no verdict
				f.cut("b1")
			} else {
				f.save("b1")
			}
			s18aWant(t, b, s18aX, "A1")
			a.change(s18aX, "A2", s18aData...)
			a.save("a2", s18aData...)
			if c.fetchTwice {
				f.tapCut()
			}
			f.tap()
			s18aWantLive(t, b, s18aX, "A2")
			want := "A2"
			if c.edit {
				want = "B1"
				b.change(s18aX, want, s18aData...)
			}
			f.save("b2")
			s18aWant(t, b, s18aX, want)
			s18aNotTold(t, b, "an app whose data were just fetched")
			if n := len(b.critBehind()); n != 0 {
				t.Fatalf("%d app(s) behind after a fetch of the stored copy", n)
			}
		})
	}
}

// No phone has read the app's data since apps have digests, so this phone's base lists the app as unknown. The other phone
// saves it, this phone fetches that copy, and the other phone saves the app again. This phone knows by then which copy lies
// here: its next save takes the newer one, and does not publish the fetched one over it.
func TestS18FetchMakesAnUnknownAppKnown(t *testing.T) {
	ps := cvUnkWorld(t, "s18fetchunk", s18aU, s18aX)
	a, b := ps[0], ps[1]
	f := b.s18SignInWithout(s18aU)
	a.change(s18aU, "A1", s18aData...)
	a.save("a1", s18aData...)
	f.tap()
	s18aWantLive(t, b, s18aU, "A1")
	a.change(s18aU, "A2", s18aData...)
	a.save("a2", s18aData...)
	f.save("b1")
	s18aWant(t, b, s18aU, "A2")
	s18aNotTold(t, b, "an app whose data were just fetched")
}

// The list stored now gives no answer for the app (here: it has no span of it), so the fetch places the sign-in's older
// copy. The base must name that copy: against the newer one that this phone's last save carried, the older data would read
// as an edit made here and go over the other phone's.
func TestS18FetchOfTheSignInsCopyIsNoEdit(t *testing.T) {
	ps := cvWorld(t, "s18fetchold", "1", 2, s18aX, s18aY)
	a, b := ps[0], ps[1]
	seed := b.s18BaseSum("", s18aX)
	f := b.s18SignInWithout(s18aX)
	a.change(s18aX, "A1", s18aData...)
	a.save("a1", s18aData...)
	f.save("b1")
	if d := b.s18BaseSum("", s18aX); d == "" || d == seed {
		t.Fatal("fixture: this phone's save did not take the other phone's copy into its base")
	}
	for _, sc := range s18aData {
		csPlant(b, sc, func(m *chunkManifest) { delete(m.PkgSpan, s18aX) })
	}
	f.tap()
	s18aWantLive(t, b, s18aX, "seed "+s18aX)
	if d := b.s18BaseSum("", s18aX); d != seed {
		t.Fatalf("the base names the digest %.8s, want the placed copy's %.8s", d, seed)
	}
}

// An app whose data were never fetched to this phone is turned Off here, while the other phone changed it: the removal is
// not kept (the first saved copy wins), and the person is told, once. The same for a removed app while another one is
// still not fetched.
func TestS18RemovedAppBesideUnfetchedOnesIsTold(t *testing.T) {
	for i, c := range []struct{ what, listed string }{{"the listed app itself", s18aX}, {"another app is listed", s18aU}} {
		t.Run(c.what, func(t *testing.T) {
			ps := cvWorld(t, fmt.Sprintf("s18offunf%d", i), "1", 2, s18aX, s18aY, s18aU)
			a, b := ps[0], ps[1]
			a.change(s18aX, "A1", s18aData...)
			a.save("a1", s18aData...)
			for _, sc := range s18aData {
				if err := os.RemoveAll(filepath.Join(b.dirs[sc], s18aX)); err != nil {
					t.Fatal(err)
				}
			}
			b.cvUnfetched(c.listed)
			t.Setenv("NOWHERE_DROP_LIST", dropListAt(t, s18aX))
			b.save("b1", s18aData...)
			s18aWant(t, b, s18aX, "A1")
			if n, lines := b.s18aNotices(s18aX), b.s18aTold(s18aX); n != 1 || lines != len(s18aData) {
				t.Fatalf("the removal was not kept, and the person is told %d times in %d lines, want 1 and one line a part: %q", n, lines, cvDiscards(b))
			}
			b.save("b2", s18aData...)
			if lines := b.s18aTold(s18aX); lines != len(s18aData) {
				t.Fatalf("nothing new, and the list has %d lines, want %d: %q", lines, len(s18aData), cvDiscards(b))
			}
		})
	}
}

// Android gives an app's folders modes (0771) that a restore does not put back (0700). An app that nobody touched must not
// read as changed on the phone that was signed in later.
func TestS18FolderModesAreNoChange(t *testing.T) {
	ps := cvWorld(t, "s18modes", "1", 2, s18aX, s18aY)
	a, b := ps[0], ps[1]
	a.change(s18aX, "A1", s18aData...)
	if err := os.Chmod(filepath.Join(a.dirs[""], s18aX, "files"), 0o771); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(filepath.Join(a.dirs["#de"], s18aX, "shared_prefs"), 0o771); err != nil {
		t.Fatal(err)
	}
	a.save("a1", s18aData...)
	b.login(s18aData...)
	l := b.save("b1", s18aData...)
	for _, w := range []string{"vault", "de"} {
		if ln := cvLine(l, w); !strings.Contains(ln, " local=0 ") || !strings.Contains(ln, " remote=0 ") {
			t.Errorf("nobody changed anything since the sign-in: %q", ln)
		}
	}
	a.change(s18aX, "A2", s18aData...)
	a.save("a2", s18aData...)
	b.save("b2", s18aData...)
	s18aWant(t, b, s18aX, "A2")
	s18aNotTold(t, b, "an app that this phone never touched")
}

// An app that falls behind between two parts of one save is held back in the parts still to come, although the save took
// its verdicts before.
func TestS18AnAppThatFallsBehindWithinASaveIsHeldBack(t *testing.T) {
	b := cvWorld(t, "s18late", "1", 2, s18aX, s18aY)[1]
	b.change(s18aX, "B", "#de")
	b.save("late", "") // takes the verdicts: nothing moved, and nothing is behind
	b.do(func() { convergePin(b.name, b.pass, map[string]bool{s18aX: true}) })
	b.save("late", "#de")
	cvWant(t, b, "#de", s18aX, "seed "+s18aX+" #de")
}

// With the switch on "measure" a save writes the files and the lines that the release writes. The base of a head whose list
// this phone did not see holds no digest, the round's file names no app that was opened here, and an app never fetched here
// counts like any other.
func TestS18MeasureWritesTheReleasesFiles(t *testing.T) {
	p := cvWorld(t, "s18measfiles", "measure", 1, s18aX, s18aY)[0]
	held := filepath.Join(t.TempDir(), "held.list")
	if err := os.WriteFile(held, []byte("# what this handset is holding\n#stamp 13\n#opened\n"+s18aX+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("NOWHERE_HELD_LIST", held)
	t.Setenv("NOWHERE_HELD_FRESH", "1")
	p.do(func() {
		if err := setStoredPIN(p.base, p.name, p.pass, "123456", nil); err != nil {
			t.Fatalf("fixture: the PIN was not set: %v", err)
		}
	})
	p.change(s18aY, "A1", "")
	if ln := cvLine(p.save("m1", ""), "vault"); !strings.Contains(ln, " why=unindexed-base ") {
		t.Errorf("after a head whose list this phone did not see: %q, want why=unindexed-base", ln)
	}
	p.do(func() {
		b, err := os.ReadFile(convergeRoundFile(p.name, p.pass, "m1"))
		if err != nil || !bytes.Contains(b, []byte(`"round":"m1"`)) || bytes.Contains(b, []byte(`"opened"`)) || bytes.Contains(b, []byte(`"fresh"`)) {
			t.Errorf("the round's file names what was opened here, or did not read (%v): %s", err, b)
		}
	})
	q := &convergePlan{mode: cvMeasure}
	q.noteUnfetched(map[string]bool{s18aX: true}, true)
	q.noteUnfetched(nil, false)
	if q.unf != nil || q.logged {
		t.Errorf("measure takes the apps that were never fetched here apart (%v), or gives no verdict without their list (%v)", q.unf, q.logged)
	}
}

// One phone alone. Two saves of one part in rounds whose vault save made no round file (it could not read the
// store). The second one never lands. The person's edit must still be saved by the next save.
func TestS18CritSavesWithoutARound(t *testing.T) {
	r := s18aRace(t, "s18critq0", s18aX, s18aY)
	a := r.a
	a.do(func() { r.key = strings.TrimPrefix(headKey(a.base, a.name+"#de", a.pass), "ref/") })
	a.change(s18aX, "A1", "#de")
	if rf, l := a.sealIn("n1", "#de"); rf != "" {
		t.Fatalf("fixture: %s\n%s", rf, l)
	}
	landed := r.get()
	a.change(s18aX, "A2", "#de")
	a.s18aCut("n2", "#de")
	r.set(landed) // the store never had it
	a.save("n3", s18aData...)
	cvWant(t, a, "#de", s18aX, "A2 #de")
	a.change(s18aX, "A3", "#de")
	a.save("n4", s18aData...)
	cvWant(t, a, "#de", s18aX, "A3 #de")
	s18aNotTold(t, a, "one phone alone")
}
