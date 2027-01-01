package main

// The helpers of the tests that let two or three phones save, swap and sign in (the run S18, 2026-12-25), on the phone model
// of converge_test.go. The tests themselves stand beside the code they test.

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const (
	s18aX = "com.a.x"
	s18aY = "com.b.y"
	s18aU = "com.u.k"
)

// s18aData is what a periodic save pushes. #keys goes only at a sign-out or a cold lock.
var s18aData = []string{"", "#de"}

func s18aTree(t *testing.T, from, to string) {
	t.Helper()
	err := filepath.Walk(from, func(f string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(from, f)
		dst := filepath.Join(to, rel)
		if info.IsDir() {
			return os.MkdirAll(dst, info.Mode().Perm())
		}
		b, err := os.ReadFile(f)
		if err != nil {
			return err
		}
		if err := os.WriteFile(dst, b, info.Mode().Perm()); err != nil {
			return err
		}
		return os.Chtimes(dst, info.ModTime(), info.ModTime())
	})
	if err != nil {
		t.Fatal(err)
	}
}

func s18aHoldOf(root, pkg string) string {
	return filepath.Join(root, chooserPkg, odHoldDirName, pkg)
}

// s18aReads is what the app has on this phone now.
func (p *cvPhone) s18aReads(scope, pkg string) string {
	b, err := os.ReadFile(filepath.Join(p.dirs[scope], filepath.FromSlash(cvRel(scope, pkg))))
	if err != nil {
		return "<none>"
	}
	return string(b)
}

func s18aWantLive(t *testing.T, p *cvPhone, pkg, text string) {
	t.Helper()
	for _, sc := range s18aData {
		if got := p.s18aReads(sc, pkg); got != text+" "+sc {
			t.Fatalf("scope %q: the app has %q on this phone, want %q", sc, got, text+" "+sc)
		}
	}
}

func s18aWant(t *testing.T, p *cvPhone, pkg, text string) {
	t.Helper()
	for _, sc := range s18aData {
		cvWant(t, p, sc, pkg, text+" "+sc)
	}
}

// s18aTold is how many vault or #de lines of pkg this phone's lost list holds.
func (p *cvPhone) s18aTold(pkg string) (n int) {
	for _, ln := range strings.Split(cvDiscards(p), "\n") {
		if strings.HasPrefix(ln, pkg+"\t") {
			n++
		}
	}
	return n
}

func s18aNotTold(t *testing.T, p *cvPhone, when string) {
	t.Helper()
	if d := cvDiscards(p); d != "" {
		t.Fatalf("%s: this phone is told that changes were not kept, and none was lost: %q", when, d)
	}
}

// s18aCut is a save of one scope whose program stops right after the store took its head: the phone's own files are as
// they were at that moment (a cold lock's time limit, a kill, a lost answer).
func (p *cvPhone) s18aCut(round, scope string) {
	p.t.Helper()
	real, snap, took := p.base, p.t.TempDir(), false
	var copied error
	var key string
	p.do(func() { key = strings.TrimPrefix(headKey(real, p.name+scope, p.pass), "ref/") })
	px := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		req, err := http.NewRequest(r.Method, real+r.URL.RequestURI(), bytes.NewReader(body))
		if err != nil {
			w.WriteHeader(http.StatusBadGateway)
			return
		}
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			w.WriteHeader(http.StatusBadGateway)
			return
		}
		out, _ := io.ReadAll(res.Body)
		res.Body.Close()
		if r.Method == http.MethodPut && r.URL.Path == "/ref/"+key && !took {
			took = true
			copied = os.CopyFS(snap, os.DirFS(p.state)) // on the server's goroutine: no t.Fatal here
		}
		w.WriteHeader(res.StatusCode)
		w.Write(out)
	}))
	defer px.Close()
	p.base = px.URL
	r, l := p.sealIn(round, scope)
	p.base = real
	if r != "" || !took || copied != nil {
		p.t.Fatalf("the staging did not hold: refused %q, head taken %v, state copied: %v\n%s", r, took, copied, l)
	}
	if err := os.RemoveAll(p.state); err != nil {
		p.t.Fatal(err)
	}
	s18aTree(p.t, snap, p.state)
}

// s18aBaseHeld seals one scope, the one r.key names, while the store does not show the new head to the read right after it.
func (r *crRace) s18aBaseHeld(t *testing.T, round, scope string) {
	t.Helper()
	r.set(r.s18aInFlight(t, round, scope))
}

// s18aInFlight is a save whose head the store shows to nobody yet: it gives that head, for the test to put in place later.
func (r *crRace) s18aInFlight(t *testing.T, round, scope string) (own string) {
	t.Helper()
	h0 := r.get()
	convergeReadBackHook = func() { own = r.get(); r.set(h0) }
	defer func() { convergeReadBackHook = nil }()
	rf, l := r.a.sealIn(round, scope)
	if rf != "" || own == "" || !strings.Contains(l, "base-held") {
		t.Fatalf("the staging did not hold: %q\n%s", rf, l)
	}
	return own
}

// s18Block makes every write of the state file f fail: a folder that is not empty stands where the file is written first.
func s18Block(t *testing.T, f string) (unblock func()) {
	t.Helper()
	d := f + ".tmp"
	if err := os.MkdirAll(filepath.Join(d, "x"), 0o700); err != nil {
		t.Fatal(err)
	}
	return func() {
		t.Helper()
		if err := os.RemoveAll(d); err != nil {
			t.Fatal(err)
		}
	}
}

// s18aRace is a store the test can set, with two phones on it.
func s18aRace(t *testing.T, name string, pkgs ...string) *crRace {
	t.Helper()
	crNoSleep(t)
	ps, st := cvWorldFrom(t, name, "1", 2, cvSeed(t, name), pkgs...)
	r := &crRace{a: ps[0], b: ps[1], st: st}
	r.a.do(func() { r.key = strings.TrimPrefix(headKey(r.a.base, r.a.name, r.a.pass), "ref/") })
	return r
}

// s18Empty is two phones on an empty profile, neither signed in yet.
func s18Empty(t *testing.T, name string) *crRace {
	t.Helper()
	crNoSleep(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_SEQ_GUARD", "0")
	base, st := newCvStore(t, nil)
	createVault(base, name, cvPass)
	return &crRace{a: newCvPhone(t, base, name), b: newCvPhone(t, base, name), st: st}
}

// s18Scope turns r's head (get, set and the stagings on them) to that of one scope.
func (r *crRace) s18Scope(scope string) {
	r.a.do(func() { r.key = strings.TrimPrefix(headKey(r.a.base, r.a.name+scope, r.a.pass), "ref/") })
}

// s18ManagedWorld is cvWorld on the managed store: every read and write goes through a cap of the gateway.
func s18ManagedWorld(t *testing.T, name string, n int, pkgs ...string) (ps []*cvPhone) {
	t.Helper()
	crNoSleep(t)
	capLockEnv(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_SEQ_GUARD", "0")
	contentCache = nil
	t.Cleanup(resetSealCaches)
	t.Cleanup(clearStaleHit)
	createVault("s3", name, cvPass)
	for range n {
		ps = append(ps, newCvPhone(t, "s3", name))
	}
	for _, pkg := range pkgs {
		ps[0].change(pkg, "seed "+pkg, cvAllScopes...)
	}
	ps[0].save("seed")
	for _, p := range ps {
		p.login()
	}
	return ps
}

func s18aSettle(t *testing.T, p *cvPhone) {
	t.Helper()
	if _, _, w := p.cvSettle(); w != "" {
		t.Fatalf("settle: %s", w)
	}
}

// s18aNotices is how many notices pkg's lines of the lost list make: the lines of one lost edit, vault and #de, carry the
// same minute and the same two phones.
func (p *cvPhone) s18aNotices(pkg string) int {
	out := map[string]bool{}
	for _, ln := range strings.Split(cvDiscards(p), "\n") {
		if l := strings.SplitN(ln, "\t", 3); len(l) == 3 && l[0] == pkg {
			out[l[2]] = true
		}
	}
	return len(out)
}

func (p *cvPhone) critDK(scope string) (dk []byte) {
	p.do(func() { dk, _, _ = resolveKey(p.base, p.name+scope, p.pass) })
	return dk
}

// convergeBehind is convergeBehindList's apps and keys, for the tests that ask for no more.
func convergeBehind(name, pass string) (apps []string, keys map[string]bool) {
	apps, keys, _, _ = convergeBehindList(name, pass)
	return apps, keys
}

// critBehind is the apps to put in place on this phone, and whether each differs by nothing a person did.
func (p *cvPhone) critBehind() map[string]bool {
	out := map[string]bool{}
	p.do(func() {
		apps, _, idle, err := convergeBehindList(p.name, p.pass)
		if err != nil {
			p.t.Error(err)
		}
		for _, u := range apps {
			out[u] = idle[u]
		}
	})
	return out
}

// s18PutBack is a person who puts back, on this phone, the newest earlier version of the profile: the vault only, no scope is
// ever put back. A save's time is in whole seconds and a person takes longer than that, so it waits for the next one.
func (p *cvPhone) s18PutBack() {
	p.t.Helper()
	p.do(func() {
		_, v, _ := readVaultHead(p.base, p.name, p.pass)
		for v != nil && time.Now().Unix() <= v.LastSeal {
			time.Sleep(10 * time.Millisecond)
		}
		if _, err := rollbackHead(p.base, p.name, p.pass, 0, nil); err != nil {
			p.t.Fatalf("fixture: the earlier version was not put back: %v", err)
		}
	})
}

// s18Fetch is a session with one On-demand app whose data were left in the store: the folder of its two lists and plans.
type s18Fetch struct {
	p        *cvPhone
	dir, pkg string
}

// s18SignInWithout is a sign-in as roamd does it for an On-demand app: the other apps are restored, the two lists name pkg,
// the two plans hold its pieces, and the install leaves the app's two empty folders.
func (p *cvPhone) s18SignInWithout(pkg string) *s18Fetch {
	t := p.t
	t.Helper()
	f := &s18Fetch{p: p, dir: csDir(t), pkg: pkg}
	keep, shipped := filepath.Join(f.dir, "keep"), filepath.Join(f.dir, "shipped")
	if os.WriteFile(keep, []byte(pkg+"\tondemand\n"), 0o600) != nil || os.WriteFile(shipped, nil, 0o600) != nil {
		t.Fatal("fixture: the keep list")
	}
	t.Setenv("NOWHERE_PARK_KEEP", keep)
	t.Setenv("NOWHERE_PARK_SHIPPED", shipped)
	p.do(func() {
		for _, sc := range s18aData {
			key, mb, head, ok := resolveKeyHead(p.base, p.name+sc, p.pass)
			var m chunkManifest
			if !ok || json.Unmarshal(unseal(key, mb)[len(cdcMagic):], &m) != nil {
				t.Fatalf("fixture: scope %q has no list", sc)
			}
			if os.RemoveAll(p.dirs[sc]) != nil || os.MkdirAll(p.dirs[sc], 0o700) != nil {
				t.Fatal("fixture: the tree")
			}
			word, _ := odScopeOf(p.name + sc)
			list, _ := odScopeFiles(f.dir, word)
			t.Setenv("NOWHERE_UNFETCHED_LIST", list)
			captureStdout(t, func() { restoreSkippingParked(p.base, key, p.name+sc, m, p.dirs[sc]) })
			if !ufReadList(t, list)[pkg] {
				t.Fatalf("fixture: scope %q: the app was not left in the store", sc)
			}
			convergeNoteHead(head, m)
			writeRestoreReceipt(profileRefV2(p.name+sc, p.pass), head)
		}
	})
	cvFetched(t)
	p.cvSkeleton(pkg)
	return f
}

// save is this phone's save, with its lists as they stand.
func (f *s18Fetch) save(round string) string {
	f.p.t.Helper()
	f.p.t.Setenv("NOWHERE_UNFETCHED_LIST", filepath.Join(f.dir, odUnfetchedCE))
	defer cvFetched(f.p.t)
	return f.p.save(round, s18aData...)
}

// cut is save, with the vault's part stopped right after the store took its head (s18aCut).
func (f *s18Fetch) cut(round string) {
	f.p.t.Helper()
	f.p.t.Setenv("NOWHERE_UNFETCHED_LIST", filepath.Join(f.dir, odUnfetchedCE))
	defer cvFetched(f.p.t)
	f.p.s18aCut(round, "")
	f.p.save(round, "#de")
}

// tapCut is a tap whose fetch was stopped right after it put the vault's data in place: the app is still listed, and this
// phone's base is the one from before the fetch.
func (f *s18Fetch) tapCut() {
	t := f.p.t
	t.Helper()
	before := t.TempDir()
	s18aTree(t, f.p.state, before)
	unblock := s18Block(t, filepath.Join(f.dir, odUnfetchedCE))
	if csFetchInto(f.p, f.dir, f.pkg, f.p.dirs[""], f.p.dirs["#de"]) == nil {
		t.Fatal("fixture: the fetch was not cut")
	}
	unblock()
	if err := os.RemoveAll(f.p.state); err != nil {
		t.Fatal(err)
	}
	s18aTree(t, before, f.p.state)
}

// tap is the person opening the app: its data are fetched, and roamd puts them where the app reads them.
func (f *s18Fetch) tap() {
	t := f.p.t
	t.Helper()
	if err := csFetchInto(f.p, f.dir, f.pkg, f.p.dirs[""], f.p.dirs["#de"]); err != nil {
		t.Fatalf("the fetch: %v", err)
	}
	for _, sc := range s18aData {
		live := filepath.Join(f.p.dirs[sc], f.pkg)
		if err := os.RemoveAll(live); err != nil {
			t.Fatal(err)
		}
		if err := os.Rename(s18aHoldOf(f.p.dirs[sc], f.pkg), live); err != nil {
			t.Fatal(err)
		}
	}
}

// s18BaseFile and s18PinFile are this phone's base of one scope, and its list of the apps that are behind.
func (p *cvPhone) s18BaseFile(scope string) (f string) {
	p.do(func() { f = convergeBaseFile(profileRefV2(p.name+scope, p.pass)) })
	return f
}

func (p *cvPhone) s18PinFile() (f string) {
	p.do(func() { f = convergePinFile(p.name, p.pass) })
	return f
}

// s18BaseSum is the digest of pkg in this phone's base of one scope.
func (p *cvPhone) s18BaseSum(scope, pkg string) (d string) {
	p.t.Helper()
	p.do(func() {
		b, ok := convergeReadBase(profileRefV2(p.name+scope, p.pass))
		if !ok {
			p.t.Fatalf("scope %q: no base", scope)
		}
		d = b.Sum[pkg]
	})
	return d
}
