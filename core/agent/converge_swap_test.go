package main

// NWP-20261211-03: the swap's agent half (converge_swap.go) on converge_test.go's handset model, and the CONVERGE-SWAP
// verb with its two worker ops stubbed. Every test has its own profile name and its own store; each phone has its own
// NOWHERE_STATE (cvPhone.do) and its own odfetch dir (csDir). test-converge-swap.sh --mutate convicts a broken copy of
// each step.

import (
	"bufio"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

const (
	csX = "com.a.x" // the package B loses to A
	csP = "com.a.p" // another package, never pinned
)

// csDir is a phone's odfetch dir as roamd's sign-in commit leaves it: both lists, empty.
func csDir(t *testing.T) string {
	t.Helper()
	d := t.TempDir()
	for _, f := range []string{odUnfetchedCE, odUnfetchedDE} {
		if err := os.WriteFile(filepath.Join(d, f), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return d
}

// csLose is the conflict: A changes X in scopes and saves first, B changes X and saves after, so B loses X and pins it.
func csLose(t *testing.T, a, b *cvPhone, scopes ...string) {
	t.Helper()
	a.change(csX, "A", scopes...)
	a.save("l1")
	b.change(csX, "B", scopes...)
	b.save("l2")
	var pinned bool
	b.do(func() { pinned = convergeLoadPins(b.name, b.pass)[csX] })
	if !pinned {
		t.Fatal("fixture: B did not pin the package it lost")
	}
}

// csPark runs convergePark as phone p.
func csPark(p *cvPhone, dir, pkg string) (word string) {
	captureStdout(p.t, func() { p.do(func() { word = convergePark(p.base, p.name, p.pass, pkg, dir) }) })
	return word
}

// csHead is the scope's current stored head manifest, read as phone p.
func csHead(p *cvPhone, scope string) chunkManifest {
	p.t.Helper()
	var m chunkManifest
	var ok bool
	captureStdout(p.t, func() { p.do(func() { _, m, ok = convergeRemoteHead(p.base, p.name+scope, p.pass) }) })
	if !ok {
		p.t.Fatalf("fixture: the %q head could not be read", scope)
	}
	return m
}

// csEntry is what the park must plan for pkg from head m.
func csEntry(t *testing.T, m chunkManifest, pkg string) odPlanPkg {
	t.Helper()
	c, s, ok := pkgSpanChunks(m, pkg)
	if !ok {
		t.Fatalf("fixture: no trusted span of %s", pkg)
	}
	e := odPlanPkg{Chunks: c, Sizes: s, Bytes: m.Pkg[pkg], V: m.Version, Footer: m.Chunks[len(m.Chunks)-1]}
	if len(m.Sizes) == len(m.Chunks) {
		e.FSize = m.Sizes[len(m.Sizes)-1]
	}
	return e
}

// csFiles is every file of dir, name -> bytes ("" when dir does not exist), to prove a refusal wrote nothing.
func csFiles(t *testing.T, dir string) map[string]string {
	t.Helper()
	out := map[string]string{}
	ents, _ := os.ReadDir(dir)
	for _, e := range ents {
		b, _ := os.ReadFile(filepath.Join(dir, e.Name()))
		out[e.Name()] = string(b)
	}
	return out
}

// csFetch runs fetchOdData as phone p into fresh roots; a panic (a chunk the store lacks) is an error.
func csFetch(p *cvPhone, dir, pkg string) (ceRoot, deRoot string, err error) {
	ceRoot, deRoot = p.t.TempDir(), p.t.TempDir()
	captureStdout(p.t, func() {
		p.do(func() {
			if rerr := recovered(func() { _, _, _, err = fetchOdData(p.base, p.name, p.pass, pkg, ceRoot, deRoot, dir) }); rerr != nil {
				err = rerr
			}
		})
	})
	return ceRoot, deRoot, err
}

func csHold(root, pkg, rel string) string {
	b, err := os.ReadFile(filepath.Join(root, chooserPkg, odHoldDirName, pkg, filepath.FromSlash(rel)))
	if err != nil {
		return "<none>"
	}
	return string(b)
}

// csPlant replaces scope's stored head with m changed by mut, as phone p (converge_test.go's cvPass vault).
func csPlant(p *cvPhone, scope string, mut func(*chunkManifest)) {
	p.t.Helper()
	m := csHead(p, scope)
	mut(&m)
	body, err := json.Marshal(m)
	if err != nil {
		p.t.Fatal(err)
	}
	p.do(func() {
		key, _, ok := resolveKey(p.base, p.name+scope, p.pass)
		if !ok {
			p.t.Fatalf("no %q head", scope)
		}
		mh := postBlob(p.base, seal(key, append(append([]byte{}, cdcMagic...), body...)))
		if v, ok := openVaultHead(p.base, p.name+scope, p.pass); ok {
			v.Manifest = mh
			signVault(v, key)
			putHead(p.base, p.name+scope, p.pass, postBlob(p.base, serializeVault(v)))
			return
		}
		putRef(p.base, profileRefV2(p.name+scope, p.pass), mh)
	})
}

// Park: B lost X to A. The park plans both scopes from the CURRENT heads, even over a stale entry a sign-in plan still
// holds for X, and lists X; the fetch then places A's bytes in B's holds.
func TestConvergeSwapPark(t *testing.T) {
	ps := cvWorld(t, "csprk", "1", 2, csX, csP)
	a, b := ps[0], ps[1]
	dir := csDir(t)
	// A sign-in plan entry for X from the sign-in head (the seed's bytes), with that head's footer plan-level.
	seed := csHead(b, "")
	_, cePlan := odScopeFiles(dir, "ce")
	stale := csEntry(t, seed, csX)
	stale.V, stale.Footer, stale.FSize = 0, "", 0
	if err := writeOdPlan(cePlan, odPlan{V: seed.Version, Footer: seed.Chunks[len(seed.Chunks)-1], Pkgs: map[string]odPlanPkg{csX: stale}}); err != nil {
		t.Fatal(err)
	}
	csLose(t, a, b, cvAllScopes...)
	if w := csPark(b, dir, csX); w != "" {
		t.Fatalf("the park refused: %s", w)
	}
	for _, sc := range []struct{ scope, profile string }{{"ce", ""}, {"de", "#de"}} {
		list, planPath := odScopeFiles(dir, sc.scope)
		if !ufReadList(t, list)[csX] {
			t.Errorf("%s: the park did not list the package", sc.scope)
		}
		p, err := readOdPlan(planPath)
		if err != nil {
			t.Fatalf("%s: no plan: %v", sc.scope, err)
		}
		if want := csEntry(t, csHead(b, sc.profile), csX); !reflect.DeepEqual(p.Pkgs[csX], want) {
			t.Errorf("%s: the plan entry is %+v, want the current head's %+v", sc.scope, p.Pkgs[csX], want)
		}
	}
	ce, de, err := csFetch(b, dir, csX)
	if err != nil {
		t.Fatalf("the fetch after the park: %v", err)
	}
	if got := csHold(ce, csX, "files/f"); got != "A " {
		t.Errorf("the CE hold holds %q, want A's stored copy", got)
	}
	if got := csHold(de, csX, "shared_prefs/d.xml"); got != "A #de" {
		t.Errorf("the DE hold holds %q, want A's stored copy", got)
	}
}

// Footer: a sign-in plan holds P with the old head's footer. X's park puts the current head's footer in X's entry, so
// X's fetch needs no chunk of the old head (its footer is deleted from the store), and P's entry and the plan's footer
// are untouched.
func TestConvergeSwapFooter(t *testing.T) {
	seed := cvSeed(t, "csftr")
	ps, st := cvWorldFrom(t, "csftr", "1", 2, seed, csX, csP)
	a, b := ps[0], ps[1]
	dir := csDir(t)
	old := csHead(b, "")
	ceList, cePlan := odScopeFiles(dir, "ce")
	// Every head sealed here ends in the same footer chunk (the tar trailer, sealed under one key), so the sign-in head's
	// footer is planted as a trailer of its own: three zero blocks, which ends a tar as two do.
	var oldFooter string
	var oldFSize int64
	b.do(func() {
		key, _, ok := resolveKey(b.base, b.name, b.pass)
		if !ok {
			t.Fatal("no vault key")
		}
		sealed := seal(key, make([]byte, 1536))
		oldFooter, oldFSize = postBlob(b.base, sealed), int64(len(sealed))
	})
	pe := csEntry(t, old, csP)
	before := odPlan{V: old.Version, Footer: oldFooter, FSize: oldFSize,
		Pkgs: map[string]odPlanPkg{csP: {Chunks: pe.Chunks, Sizes: pe.Sizes, Bytes: pe.Bytes}}}
	if err := writeOdPlan(cePlan, before); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(ceList, []byte(csP+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	csLose(t, a, b, cvAllScopes...)
	if w := csPark(b, dir, csX); w != "" {
		t.Fatalf("the park refused: %s", w)
	}
	after, err := readOdPlan(cePlan)
	if err != nil {
		t.Fatal(err)
	}
	if after.V != before.V || after.Footer != before.Footer || after.FSize != before.FSize {
		t.Errorf("the plan's own footer moved: %d/%s/%d, want %d/%s/%d", after.V, after.Footer, after.FSize, before.V, before.Footer, before.FSize)
	}
	if !reflect.DeepEqual(after.Pkgs[csP], before.Pkgs[csP]) {
		t.Errorf("P's entry changed: %+v, want %+v", after.Pkgs[csP], before.Pkgs[csP])
	}
	if l := ufReadList(t, ceList); !l[csP] || !l[csX] {
		t.Errorf("unfetched.ce = %v, want P and X", l)
	}
	if after.Pkgs[csX].Footer == "" || after.Pkgs[csX].Footer == oldFooter {
		t.Fatalf("X's entry footer is %q: not the current head's", after.Pkgs[csX].Footer)
	}
	// The old head's footer leaves the store and every cache: only the current head's footer can open X's span.
	st.mu.Lock()
	_, had := st.blobs[oldFooter]
	delete(st.blobs, oldFooter)
	st.mu.Unlock()
	if !had {
		t.Fatal("fixture: the old footer is not a blob of the store")
	}
	blobCacheMu.Lock()
	blobCache = nil
	blobCacheMu.Unlock()
	contentCache = nil
	b.cache = t.TempDir()
	ce, _, err := csFetch(b, dir, csX)
	if err != nil {
		t.Fatalf("X's fetch did not use its own footer: %v", err)
	}
	if got := csHold(ce, csX, "files/f"); got != "A " {
		t.Errorf("the CE hold holds %q, want A's stored copy", got)
	}
	if p, _ := readOdPlan(cePlan); !reflect.DeepEqual(p.Pkgs[csP], before.Pkgs[csP]) || p.Footer != before.Footer {
		t.Errorf("X's fetch changed P's entry or the plan's footer")
	}
}

// Absent: X is in the vault head only. The park plans and lists CE, leaves #de alone and succeeds.
func TestConvergeSwapAbsent(t *testing.T) {
	ps := cvWorld(t, "csabs", "1", 2, csP)
	a, b := ps[0], ps[1]
	dir := csDir(t)
	csLose(t, a, b, "")
	if _, in := csHead(b, "#de").PkgSum[csX]; in {
		t.Fatal("fixture: X is in the #de head")
	}
	if w := csPark(b, dir, csX); w != "" {
		t.Fatalf("the park refused: %s", w)
	}
	ceList, cePlan := odScopeFiles(dir, "ce")
	deList, dePlan := odScopeFiles(dir, "de")
	if !ufReadList(t, ceList)[csX] {
		t.Error("CE: not listed")
	}
	if p, err := readOdPlan(cePlan); err != nil || p.Pkgs[csX].Chunks == nil {
		t.Errorf("CE: no plan entry (%v)", err)
	}
	if l := ufReadList(t, deList); len(l) != 0 {
		t.Errorf("#de listed %v for a package its head does not hold", l)
	}
	if _, err := os.Stat(dePlan); err == nil {
		t.Error("#de: a plan was written for a package its head does not hold")
	}
}

// csFetchInto runs fetchOdData as phone p into the given roots, which persist across calls as a handset's do.
func csFetchInto(p *cvPhone, dir, pkg, ceRoot, deRoot string) (err error) {
	captureStdout(p.t, func() {
		p.do(func() {
			if rerr := recovered(func() { _, _, _, err = fetchOdData(p.base, p.name, p.pass, pkg, ceRoot, deRoot, dir) }); rerr != nil {
				err = rerr
			}
		})
	})
	return err
}

// Retry (RF-001): one handset's roots across two swap attempts. The first places CE and fails in #de. A then saves a
// head that deletes a file of X. The retry's park plans CE from that head, and its fetch REPLACES the CE hold: the
// deleted file is gone, not kept beside the current copy. A swap-in that fails keeps the hold it found.
func TestConvergeSwapRetry(t *testing.T) {
	ps := cvWorld(t, "csrty", "1", 2, csX, csP)
	a, b := ps[0], ps[1]
	dir := csDir(t)
	a.write("", csX+"/files/gone", "deleted later")
	csLose(t, a, b, cvAllScopes...)
	ce, de := t.TempDir(), t.TempDir()
	// The #de placement fails: a file where its hold dir goes.
	block := filepath.Join(de, chooserPkg, odHoldDirName)
	if err := os.MkdirAll(filepath.Dir(block), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(block, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if w := csPark(b, dir, csX); w != "" {
		t.Fatalf("the first park refused: %s", w)
	}
	if err := csFetchInto(b, dir, csX, ce, de); err == nil {
		t.Fatal("fixture: the first fetch did not fail in #de")
	}
	if got := csHold(ce, csX, "files/gone"); got != "deleted later" {
		t.Fatalf("fixture: the first attempt's CE hold holds %q", got)
	}
	ceList, _ := odScopeFiles(dir, "ce")
	if ufReadList(t, ceList)[csX] {
		t.Fatal("fixture: the placed CE scope is still listed")
	}
	if err := os.Remove(block); err != nil {
		t.Fatal(err)
	}
	// A deletes the file and changes X: the current CE head no longer holds files/gone.
	if err := os.Remove(filepath.Join(a.dirs[""], csX, "files", "gone")); err != nil {
		t.Fatal(err)
	}
	a.change(csX, "A2", "")
	a.save("l3", "")
	if w := csPark(b, dir, csX); w != "" {
		t.Fatalf("the retry's park refused: %s", w)
	}
	// A swap-in that fails keeps the hold it found, whole.
	prev := odHoldSwapIn
	t.Cleanup(func() { odHoldSwapIn = prev })
	odHoldSwapIn = func(string, string) error { return os.ErrPermission }
	if err := csFetchInto(b, dir, csX, ce, de); err == nil {
		t.Fatal("a failed swap-in reported success")
	}
	if got, gone := csHold(ce, csX, "files/f"), csHold(ce, csX, "files/gone"); got != "A " || gone != "deleted later" {
		t.Errorf("a failed swap-in changed the hold it found: files/f %q, files/gone %q", got, gone)
	}
	if !ufReadList(t, ceList)[csX] {
		t.Error("a failed swap-in took the package off the CE list")
	}
	odHoldSwapIn = prev
	if err := csFetchInto(b, dir, csX, ce, de); err != nil {
		t.Fatalf("the retry's fetch: %v", err)
	}
	if got := csHold(ce, csX, "files/f"); got != "A2 " {
		t.Errorf("the CE hold holds %q, want the current head's copy", got)
	}
	if got := csHold(ce, csX, "files/gone"); got != "<none>" {
		t.Errorf("the CE hold kept files/gone (%q), which the current head deleted", got)
	}
	if got := csHold(de, csX, "shared_prefs/d.xml"); got != "A #de" {
		t.Errorf("the DE hold holds %q, want A's stored copy", got)
	}
	if ents, _ := os.ReadDir(filepath.Join(ce, chooserPkg, odFetchStageName)); len(ents) != 0 {
		t.Errorf("the replaced hold was left in the stage: %v", ents)
	}
}

// NotPinned: a package this phone did not lose is refused, and nothing is written.
func TestConvergeSwapNotPinned(t *testing.T) {
	ps := cvWorld(t, "csnpn", "1", 2, csX, csP)
	a, b := ps[0], ps[1]
	dir := csDir(t)
	csLose(t, a, b, cvAllScopes...)
	if w := csPark(b, dir, csP); w != "unpinned" {
		t.Fatalf("an unpinned package: %q, want unpinned", w)
	}
	if got := csFiles(t, dir); len(got) != 2 || got[odUnfetchedCE] != "" || got[odUnfetchedDE] != "" {
		t.Errorf("a refused park wrote %v", got)
	}
}

// Off: the flag unset (or measure) refuses, and nothing is written.
func TestConvergeSwapOff(t *testing.T) {
	ps := cvWorld(t, "csoff", "1", 2, csX, csP)
	a, b := ps[0], ps[1]
	dir := csDir(t)
	csLose(t, a, b, cvAllScopes...)
	for _, mode := range []string{"", "0", "measure"} {
		t.Setenv("NOWHERE_CONVERGE", mode)
		if w := csPark(b, dir, csX); w != "off" {
			t.Errorf("NOWHERE_CONVERGE=%q: %q, want off", mode, w)
		}
	}
	if got := csFiles(t, dir); len(got) != 2 || got[odUnfetchedCE] != "" || got[odUnfetchedDE] != "" {
		t.Errorf("a refused park wrote %v", got)
	}
}

// NoSpan: X in the #de head without a carryable span refuses with its word: neither scope is planned or listed.
// Listed: a second park after a good one is a no-op.
func TestConvergeSwapNoSpan(t *testing.T) {
	ps := cvWorld(t, "csnsp", "1", 2, csX, csP)
	a, b := ps[0], ps[1]
	dir := csDir(t)
	csLose(t, a, b, cvAllScopes...)
	good := csHead(b, "#de")
	csPlant(b, "#de", func(m *chunkManifest) { m.PkgSpan[csX] = m.PkgSpan[csP] })
	if w := csPark(b, dir, csX); w != "span" {
		t.Fatalf("an untrusted span: %q, want span", w)
	}
	if got := csFiles(t, dir); len(got) != 2 || got[odUnfetchedCE] != "" || got[odUnfetchedDE] != "" {
		t.Errorf("a refused park wrote %v", got)
	}
	csPlant(b, "#de", func(m *chunkManifest) { *m = good })
	if w := csPark(b, dir, csX); w != "" {
		t.Fatalf("the park refused: %s", w)
	}
	first := csFiles(t, dir)
	time.Sleep(10 * time.Millisecond)
	var fi []os.FileInfo
	for _, f := range []string{odUnfetchedCE, odUnfetchedDE, odPlanCE, odPlanDE} {
		s, err := os.Stat(filepath.Join(dir, f))
		if err != nil {
			t.Fatalf("after the park: %v", err)
		}
		fi = append(fi, s)
	}
	if w := csPark(b, dir, csX); w != "" {
		t.Fatalf("the second park: %q, want a no-op", w)
	}
	if got := csFiles(t, dir); !reflect.DeepEqual(got, first) {
		t.Errorf("the second park changed the odfetch dir")
	}
	for i, f := range []string{odUnfetchedCE, odUnfetchedDE, odPlanCE, odPlanDE} {
		if s, _ := os.Stat(filepath.Join(dir, f)); !os.SameFile(s, fi[i]) {
			t.Errorf("the second park rewrote %s", f)
		}
	}
}

// Seal: after the park, B's next seal carries X's stored span; B's live copy of X is not published.
func TestConvergeSwapSeal(t *testing.T) {
	ps := cvWorld(t, "csseal", "1", 2, csX, csP)
	a, b := ps[0], ps[1]
	dir := csDir(t)
	csLose(t, a, b, cvAllScopes...)
	if w := csPark(b, dir, csX); w != "" {
		t.Fatalf("the park refused: %s", w)
	}
	b.change(csX, "B2", "", "#de")
	b.change(csP, "B2", "", "#de")
	for _, sc := range []struct{ scope, odScope string }{{"", "ce"}, {"#de", "de"}} {
		list, _ := odScopeFiles(dir, sc.odScope)
		t.Setenv("NOWHERE_UNFETCHED_LIST", list)
		if r, l := b.sealIn("s3", sc.scope); r != "" {
			t.Fatalf("scope %q: the seal after the park: %s\n%s", sc.scope, r, l)
		}
	}
	cvWant(t, b, "", csX, "A ")
	cvWant(t, b, "#de", csX, "A #de")
	cvWant(t, b, "", csP, "B2 ")
	cvWant(t, b, "#de", csP, "B2 #de")
}

// Order: the plans are on disk before any list line. A list write that fails leaves the plan entries and no line.
func TestConvergeSwapOrder(t *testing.T) {
	ps := cvWorld(t, "csord", "1", 2, csX, csP)
	a, b := ps[0], ps[1]
	dir := csDir(t)
	csLose(t, a, b, cvAllScopes...)
	ceList, cePlan := odScopeFiles(dir, "ce")
	deList, _ := odScopeFiles(dir, "de")
	block := ceList + ".tmp" // publishReceiptFile's temp: a non-empty directory there makes the list write fail
	if err := os.MkdirAll(filepath.Join(block, "x"), 0o700); err != nil {
		t.Fatal(err)
	}
	if w := csPark(b, dir, csX); w != "write" {
		t.Fatalf("a failed list write: %q, want write", w)
	}
	if p, err := readOdPlan(cePlan); err != nil || p.Pkgs[csX].Chunks == nil {
		t.Errorf("the plan was not on disk before the list write (%v)", err)
	}
	if ufReadList(t, ceList)[csX] || ufReadList(t, deList)[csX] {
		t.Error("a list names the package after the failed list write")
	}
}

// ---- the verb ----

type csCall struct{ op, name, pass, uid, srcUnit string }

type csVerb struct {
	dest           string
	swapRep, odRep string
	calls          []csCall
}

// csVerbSetup marks a stored session of name (each test its own profile) whose caller is the session's own user, and
// stubs both worker ops.
func csVerbSetup(t *testing.T, name string) *csVerb {
	t.Helper()
	v := &csVerb{dest: t.TempDir(), swapRep: "OK", odRep: "OK " + csX}
	t.Setenv("NOWHERE_STATE", v.dest)
	if err := markRoamSession(v.dest, name, "pw-"+name, euUID, ""); err != nil {
		t.Fatal(err)
	}
	oldS, oldO, oldP := convergeSwapWorker, odRestoreWorker, sessionPeerUID
	t.Cleanup(func() { convergeSwapWorker, odRestoreWorker, sessionPeerUID = oldS, oldO, oldP })
	sessionPeerUID = func(net.Conn) int { return 10*100000 + 10123 }
	convergeSwapWorker = func(dest, op, name, pass, uid, se, kind, src, intent string, onProg func(string)) string {
		v.calls = append(v.calls, csCall{op, name, pass, uid, src})
		return v.swapRep
	}
	odRestoreWorker = func(dest, op, name, pass, uid, se, kind, src, intent string, onProg func(string)) string {
		v.calls = append(v.calls, csCall{op, name, pass, uid, src})
		return v.odRep
	}
	return v
}

// csSend sends the verb with payload and returns the reply line and what the daemon logged.
func csSend(t *testing.T, dest, payload string) (reply, log string) {
	t.Helper()
	log = captureStderr(t, func() {
		cli, srv := net.Pipe()
		done := make(chan struct{})
		go func() { handleLogin(srv, dest); close(done) }()
		cli.SetDeadline(time.Now().Add(5 * time.Second))
		if _, err := cli.Write([]byte("CONVERGE-SWAP\n" + payload)); err != nil {
			t.Errorf("write: %v", err)
		}
		line, _ := bufio.NewReader(cli).ReadString('\n')
		cli.Close()
		<-done
		reply = strings.TrimSpace(line)
	})
	return reply, log
}

func csSwapLine(t *testing.T, log, want string) {
	t.Helper()
	var got []string
	for _, l := range strings.Split(log, "\n") {
		if strings.Contains(l, "converge swap:") {
			got = append(got, l)
		}
	}
	if len(got) != 1 || !strings.Contains(got[0], "converge swap: "+want+" ") {
		t.Errorf("log lines %q, want one `converge swap: %s`", got, want)
	}
	if strings.Contains(log, csX) || strings.Contains(log, "csverb") {
		t.Errorf("the log names the package or the profile: %q", log)
	}
}

func TestConvergeSwapVerbRunsBothOps(t *testing.T) {
	v := csVerbSetup(t, "csverb-ok")
	reply, log := csSend(t, v.dest, csX+"\n")
	if reply != "OK" {
		t.Fatalf("reply %q, want OK", reply)
	}
	want := []csCall{{"convswap", "csverb-ok", "pw-csverb-ok", euUID, csX}, {"odrestore", "csverb-ok", "pw-csverb-ok", euUID, csX}}
	if !reflect.DeepEqual(v.calls, want) {
		t.Errorf("worker calls %+v, want %+v", v.calls, want)
	}
	csSwapLine(t, log, "ok")
	v.calls, v.odRep = nil, "OK NOSRC"
	if reply, _ := csSend(t, v.dest, csX+"\n"); reply != "OK" {
		t.Errorf("odrestore OK NOSRC (the winner holds no data): reply %q, want OK", reply)
	}
}

func TestConvergeSwapVerbRefusals(t *testing.T) {
	cases := []struct {
		name, payload, swapRep, odRep, word string
		ops                                 int
	}{
		{"badpkg", "not a pkg\n", "OK", "OK " + csX, "pkg", 0},
		{"notready", csX + "\n", "ERR-NOTREADY", "OK " + csX, "notready", 1},
		{"workerpkg", csX + "\n", "ERR-PKG", "OK " + csX, "pkg", 1},
		{"busy", csX + "\n", "ERR-WORKER-BUSY", "OK " + csX, "worker", 1},
		{"restore", csX + "\n", "OK", "ERR-NOTREADY", "restore", 2},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			v := csVerbSetup(t, "csverb-"+c.name)
			v.swapRep, v.odRep = c.swapRep, c.odRep
			reply, log := csSend(t, v.dest, c.payload)
			if reply != "ERR" {
				t.Errorf("reply %q, want ERR", reply)
			}
			if len(v.calls) != c.ops {
				t.Errorf("worker ran %d ops, want %d: %+v", len(v.calls), c.ops, v.calls)
			}
			csSwapLine(t, log, "refused "+c.word)
		})
	}
}

func TestConvergeSwapVerbSessionGate(t *testing.T) {
	for _, puid := range []int{11*100000 + 10123, 0, -1} {
		v := csVerbSetup(t, "csverb-other")
		sessionPeerUID = func(net.Conn) int { return puid }
		if reply, log := csSend(t, v.dest, csX+"\n"); reply != "ERR" || len(v.calls) != 0 {
			t.Errorf("peer uid %d: reply %q, %d ops", puid, reply, len(v.calls))
		} else {
			csSwapLine(t, log, "refused session")
		}
	}
	v := csVerbSetup(t, "csverb-none")
	os.Remove(filepath.Join(v.dest, ".roamsession"))
	if reply, _ := csSend(t, v.dest, csX+"\n"); reply != "ERR" || len(v.calls) != 0 {
		t.Errorf("no session: reply %q, %d ops", reply, len(v.calls))
	}
	if userInitiatedOp("convswap") {
		t.Error("convswap counts as a user tap; it is background upkeep")
	}
	if laneFor("convswap").svc != laneRW.svc {
		t.Error("convswap is not on the RW lane")
	}
}
