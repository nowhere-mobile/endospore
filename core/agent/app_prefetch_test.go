package main

import (
	"bytes"
	"encoding/hex"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// NWP-20261214-01: MATERIALIZE-APP downloads the APK set in the login daemon (prefetchAppSet) before it queues for the
// RW slot; the worker op (kind "staged") only fetches the app's skipped data and copies the set in.

// Every other test in the package that reaches handleMaterializeApp keeps today's path: a stage root under
// /dev/null can never be made, even as root, so the handler asks the worker with kind "" exactly as before.
func init() { appPrefetchStageBase = "/dev/null/nowhere-matapp-tests" }

const prefetchPkg = "com.big"

type prefetchEnv struct {
	f     odFetchFixture
	store string // the fake store the fixture sealed into
	dest  string // the login daemon's state dir, with the session marker
	stage string // appPrefetchStageBase
}

// newPrefetchEnv seals a fresh #apps scope for its own profile name and seats a session for uid 12 on it.
func newPrefetchEnv(t *testing.T, name string) prefetchEnv {
	t.Helper()
	store := newHTTPStore(t)
	e := prefetchEnv{f: resumeFixture(t, store, name), store: store, dest: t.TempDir()}
	e.stage = filepath.Join(t.TempDir(), "matapp")
	oldBase, oldStore, oldRetry := appPrefetchStageBase, appPrefetchStore, s3RetryBase
	appPrefetchStageBase, appPrefetchStore, s3RetryBase = e.stage, store, time.Millisecond
	t.Cleanup(func() { appPrefetchStageBase, appPrefetchStore, s3RetryBase = oldBase, oldStore, oldRetry })
	// A test that ends at the tap leaves its materialise lease, which holds back a later test's periodic save.
	t.Cleanup(resetOdWindow)
	if err := markRoamSession(e.dest, e.f.name, e.f.pass, "12", ""); err != nil {
		t.Fatal(err)
	}
	return e
}

// prefetchFetchSeam replaces the explicit-cache chunk fetch for one test; fn may block or plant markers. Its cleanup
// waits for every fetch it started (a failed fetch returns while started ones still write the resume cache), and is
// registered after the env's temp dirs, so it runs before they are removed.
func prefetchFetchSeam(t *testing.T, fn func(call int32)) {
	t.Helper()
	old := healFetchChunkIn
	var wg sync.WaitGroup
	var calls int32
	healFetchChunkIn = func(cacheDir, base string, key []byte, v int, h string) ([]byte, error) {
		wg.Add(1)
		defer wg.Done()
		if fn != nil {
			fn(atomic.AddInt32(&calls, 1))
		}
		return old(cacheDir, base, key, v, h)
	}
	t.Cleanup(func() { wg.Wait(); healFetchChunkIn = old })
}

// prefetchWorker replaces the worker op. A staged call answers OK only when the whole set is at the stage, byte for
// byte; an unstaged call answers OK.
type prefetchWorker struct {
	mu    sync.Mutex
	kinds []string
	n     atomic.Int32
}

func swapPrefetchWorker(t *testing.T, e prefetchEnv) *prefetchWorker {
	t.Helper()
	w := &prefetchWorker{}
	old := materializeWorker
	materializeWorker = func(dest, op, name, pass, uid, seSecret, kind, srcUnit, intent string, onProg func(string)) string {
		w.mu.Lock()
		w.kinds = append(w.kinds, kind)
		w.mu.Unlock()
		defer w.n.Add(1)
		if op != "materializeapp" || srcUnit != prefetchPkg {
			return "ERR-PKG"
		}
		if kind == "staged" {
			for rel, want := range e.f.files {
				got, err := os.ReadFile(filepath.Join(e.stage, uid, srcUnit, rel))
				if err != nil || !bytes.Equal(got, want) {
					return "ERR-FETCH"
				}
			}
		}
		return "OK " + srcUnit
	}
	t.Cleanup(func() { materializeWorker = old })
	return w
}

func (w *prefetchWorker) seen() []string {
	w.mu.Lock()
	defer w.mu.Unlock()
	return append([]string(nil), w.kinds...)
}

// prefetchLocked calls prefetchAppSet the way handleMaterializeApp does: under the package's lock.
func prefetchLocked(e prefetchEnv, pkg string) (bool, string) {
	unlock := lockAppPkg(pkg)
	defer unlock()
	return prefetchAppSet(e.dest, e.f.name, e.f.pass, "12", pkg, nil)
}

func prefetchExists(p string) bool { _, err := os.Lstat(p); return err == nil }

// P1: the set lands whole at <base>/<uid>/<pkg>/ with no .part, the same bytes restoreAppCode writes; through the
// handler the worker is asked with kind "staged" and the stage is gone after the reply.
func TestAppPrefetchP1StagesTheWholeSet(t *testing.T) {
	e := newPrefetchEnv(t, "prefetch-p1")
	prefetchFetchSeam(t, nil)
	var lines []string
	unlock := lockAppPkg(prefetchPkg)
	staged, reply := prefetchAppSet(e.dest, e.f.name, e.f.pass, "12", prefetchPkg, func(l string) { lines = append(lines, l) })
	unlock()
	if !staged || reply != "" {
		t.Fatalf("prefetchAppSet = (%v, %q), want (true, \"\")", staged, reply)
	}
	final := filepath.Join(e.stage, "12", prefetchPkg)
	for rel, want := range e.f.files {
		got, err := os.ReadFile(filepath.Join(final, rel))
		if err != nil || !bytes.Equal(got, want) {
			t.Fatalf("stage %s is not the sealed bytes (err=%v, %d bytes, want %d)", rel, err, len(got), len(want))
		}
	}
	if prefetchExists(final + ".part") {
		t.Fatal("the .part dir remains after a whole set landed")
	}
	if len(lines) == 0 || !strings.HasPrefix(lines[0], "apps 0 ") {
		t.Fatalf("progress lines %q, want an `apps 0 <total>` line first", lines)
	}
	ref := t.TempDir()
	n, err := restoreAppCode(e.store, e.f.name+"#apps", e.f.pass, prefetchPkg, ref)
	e.f.check(t, ref, n, err)
	for rel := range e.f.files {
		a, _ := os.ReadFile(filepath.Join(final, rel))
		b, _ := os.ReadFile(filepath.Join(ref, prefetchPkg, rel))
		if !bytes.Equal(a, b) {
			t.Fatalf("%s: the stage and restoreAppCode wrote different bytes", rel)
		}
	}
	_ = os.RemoveAll(final)

	w := swapPrefetchWorker(t, e)
	if got := odMaterialize(e.dest, prefetchPkg, true)(); got != "OK "+prefetchPkg {
		t.Fatalf("MATERIALIZE-APP = %q, want OK %s", got, prefetchPkg)
	}
	if k := w.seen(); len(k) != 1 || k[0] != "staged" {
		t.Fatalf("worker kinds %q, want one \"staged\"", k)
	}
	if prefetchExists(final) || prefetchExists(final+".part") {
		t.Fatal("the stage remains after the reply")
	}
}

// P2: a sign-out marker present before the fetch answers ERR-CANCELLED with nothing staged and no store read; one
// raised during the fetch answers ERR-CANCELLED and removes the stage.
func TestAppPrefetchP2CancelBeforeAndDuring(t *testing.T) {
	e := newPrefetchEnv(t, "prefetch-p2")
	var reqs atomic.Int32
	counting := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reqs.Add(1)
		req, _ := http.NewRequest(r.Method, e.store+r.URL.Path, r.Body)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			w.WriteHeader(http.StatusBadGateway)
			return
		}
		defer resp.Body.Close()
		w.WriteHeader(resp.StatusCode)
		io.Copy(w, resp.Body)
	}))
	t.Cleanup(counting.Close)
	appPrefetchStore = counting.URL
	marker := filepath.Join(e.dest, odCancelFile)
	if err := os.WriteFile(marker, []byte("1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if staged, reply := prefetchLocked(e, prefetchPkg); staged || reply != "ERR-CANCELLED" {
		t.Fatalf("marker before: prefetchAppSet = (%v, %q), want (false, ERR-CANCELLED)", staged, reply)
	}
	if n := reqs.Load(); n != 0 {
		t.Fatalf("marker before: %d store request(s), want 0", n)
	}
	if prefetchExists(filepath.Join(e.stage, "12")) {
		t.Fatal("marker before: a stage was made")
	}
	if err := os.Remove(marker); err != nil {
		t.Fatal(err)
	}

	t.Setenv("NOWHERE_DOWNLOAD_WORKERS", "1")
	prefetchFetchSeam(t, func(call int32) {
		if call == 2 {
			_ = os.WriteFile(marker, []byte("1\n"), 0o600)
		}
	})
	staged, reply := prefetchLocked(e, prefetchPkg)
	if staged || reply != "ERR-CANCELLED" {
		t.Fatalf("marker during: prefetchAppSet = (%v, %q), want (false, ERR-CANCELLED)", staged, reply)
	}
	final := filepath.Join(e.stage, "12", prefetchPkg)
	if prefetchExists(final) || prefetchExists(final+".part") {
		t.Fatal("marker during: the stage remains after a cancelled fetch")
	}
}

// P3: a package the scope does not hold answers ERR-FETCH, removes its stage and never asks the worker.
func TestAppPrefetchP3NoSuchPackage(t *testing.T) {
	e := newPrefetchEnv(t, "prefetch-p3")
	const absent = "com.absent"
	if staged, reply := prefetchLocked(e, absent); staged || reply != "ERR-FETCH" {
		t.Fatalf("prefetchAppSet = (%v, %q), want (false, ERR-FETCH)", staged, reply)
	}
	if p := filepath.Join(e.stage, "12", absent); prefetchExists(p) || prefetchExists(p+".part") {
		t.Fatal("a failed fetch left its stage")
	}
	w := swapPrefetchWorker(t, e)
	cli := odMaterialize(e.dest, absent, true)
	if got := cli(); got != "ERR-FETCH" {
		t.Fatalf("MATERIALIZE-APP = %q, want ERR-FETCH", got)
	}
	if n := w.n.Load(); n != 0 {
		t.Fatalf("the worker was asked %d time(s), want 0", n)
	}
}

// P4: a stage root that cannot be made answers nothing, and the handler asks the worker with kind "" (today's path).
func TestAppPrefetchP4StageUnavailableFallsBack(t *testing.T) {
	e := newPrefetchEnv(t, "prefetch-p4")
	file := filepath.Join(t.TempDir(), "a-file")
	if err := os.WriteFile(file, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	appPrefetchStageBase = filepath.Join(file, "matapp") // ENOTDIR, even for root
	if staged, reply := prefetchLocked(e, prefetchPkg); staged || reply != "" {
		t.Fatalf("prefetchAppSet = (%v, %q), want (false, \"\")", staged, reply)
	}
	w := swapPrefetchWorker(t, e)
	if got := odMaterialize(e.dest, prefetchPkg, true)(); got != "OK "+prefetchPkg {
		t.Fatalf("MATERIALIZE-APP = %q, want OK %s", got, prefetchPkg)
	}
	if k := w.seen(); len(k) != 1 || k[0] != "" {
		t.Fatalf("worker kinds %q, want one \"\"", k)
	}
}

// P5: the session changes while the set downloads: ERR-CANCELLED, and the worker is never asked.
func TestAppPrefetchP5SessionChangedBeforeTheSlot(t *testing.T) {
	e := newPrefetchEnv(t, "prefetch-p5")
	prefetchFetchSeam(t, func(call int32) {
		if call == 1 {
			if err := markRoamSession(e.dest, e.f.name, e.f.pass, "13", ""); err != nil {
				t.Errorf("re-seating the session: %v", err)
			}
		}
	})
	w := swapPrefetchWorker(t, e)
	if got := odMaterialize(e.dest, prefetchPkg, true)(); got != "ERR-CANCELLED" {
		t.Fatalf("MATERIALIZE-APP = %q, want ERR-CANCELLED", got)
	}
	if n := w.n.Load(); n != 0 {
		t.Fatalf("the worker was asked %d time(s), want 0", n)
	}
	if p := filepath.Join(e.stage, "12", prefetchPkg); prefetchExists(p) || prefetchExists(p+".part") {
		t.Fatal("the stage remains after the reply")
	}
}

// P6: a second try after a cut fetch takes the chunks the first one landed from .odchunks.
func TestAppPrefetchP6ResumesFromOdchunks(t *testing.T) {
	e := newPrefetchEnv(t, "prefetch-p6")
	t.Setenv("NOWHERE_DOWNLOAD_WORKERS", "1")
	prefetchFetchSeam(t, nil)
	victim := e.f.chunks[len(e.f.chunks)/2]
	bad, _ := corruptingStore(t, e.store, victim, -1)
	appPrefetchStore = bad
	if staged, reply := prefetchLocked(e, prefetchPkg); staged || reply != "ERR-FETCH" {
		t.Fatalf("cut fetch: prefetchAppSet = (%v, %q), want (false, ERR-FETCH)", staged, reply)
	}
	appPrefetchStore = e.store
	before := atomic.LoadInt64(&chunkHits)
	if staged, reply := prefetchLocked(e, prefetchPkg); !staged || reply != "" {
		t.Fatalf("second try: prefetchAppSet = (%v, %q), want (true, \"\")", staged, reply)
	}
	if hits := atomic.LoadInt64(&chunkHits) - before; hits <= 0 {
		t.Fatalf("the second try took %d chunk(s) from .odchunks, want at least 1", hits)
	}
}

// P7: no line the prefetch prints holds the package or the profile name, on success, failure or fallback.
func TestAppPrefetchP7LogsNoNames(t *testing.T) {
	e := newPrefetchEnv(t, "prefetch-p7-secretname")
	prefetchFetchSeam(t, nil)
	r, wr, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	oldOut, oldErr := os.Stdout, os.Stderr
	os.Stdout, os.Stderr = wr, wr
	got := make(chan string, 1)
	go func() { b, _ := io.ReadAll(r); got <- string(b) }()
	_, _ = prefetchLocked(e, prefetchPkg)
	_, _ = prefetchLocked(e, "com.absent")
	appPrefetchStageBase = "/dev/null/matapp"
	_, _ = prefetchLocked(e, prefetchPkg)
	os.Stdout, os.Stderr = oldOut, oldErr
	wr.Close()
	out := <-got
	if !strings.Contains(out, "[matapp]") {
		t.Fatalf("captured no [matapp] line: %q", out)
	}
	for _, s := range []string{prefetchPkg, "com.absent", e.f.name, e.f.pass} {
		if strings.Contains(out, s) {
			t.Fatalf("a log line holds %q:\n%s", s, out)
		}
	}
}

// P8: two requests for one package, the first held inside its fetch: both answer OK, each from a whole set.
func TestAppPrefetchP8OnePackageTwoRequests(t *testing.T) {
	e := newPrefetchEnv(t, "prefetch-p8")
	t.Setenv("NOWHERE_DOWNLOAD_WORKERS", "1")
	w := swapPrefetchWorker(t, e)
	entered := make(chan struct{})
	prefetchFetchSeam(t, func(call int32) {
		if call != 1 {
			return
		}
		close(entered)
		// Held until the other request reached the worker, or long enough that it would have.
		for end := time.Now().Add(time.Second); time.Now().Before(end) && w.n.Load() == 0; {
			time.Sleep(5 * time.Millisecond)
		}
	})
	first := odMaterialize(e.dest, prefetchPkg, true)
	select {
	case <-entered:
	case <-time.After(30 * time.Second):
		t.Fatal("the first request never reached its fetch")
	}
	second := odMaterialize(e.dest, prefetchPkg, true)
	a, b := first(), second()
	if a != "OK "+prefetchPkg || b != "OK "+prefetchPkg {
		t.Fatalf("replies %q, %q; want both OK %s", a, b, prefetchPkg)
	}
	if k := w.seen(); len(k) != 2 || k[0] != "staged" || k[1] != "staged" {
		t.Fatalf("worker kinds %q, want two \"staged\"", k)
	}
}

// P9: a hardened profile -- an se slot only, its secret in the session's SE line, NOWHERE_SE_SECRET unset (the
// daemon's environment) -- stages.
func TestAppPrefetchP9HardenedProfileStages(t *testing.T) {
	e := newPrefetchEnv(t, "prefetch-p9")
	prefetchFetchSeam(t, nil)
	se := bytes.Repeat([]byte{9}, 32)
	if err := enrollSE(e.store, e.f.name, e.f.pass, se); err != nil {
		t.Fatalf("enrollSE: %v", err)
	}
	t.Setenv("NOWHERE_SE_SECRET", "")
	if _, _, ok := resolveKey(e.store, e.f.name, e.f.pass); ok {
		t.Fatal("control: the hardened vault opened with the passphrase alone")
	}
	if err := markRoamSession(e.dest, e.f.name, e.f.pass, "12", hex.EncodeToString(se)); err != nil {
		t.Fatal(err)
	}
	if staged, reply := prefetchLocked(e, prefetchPkg); !staged || reply != "" {
		t.Fatalf("prefetchAppSet = (%v, %q), want (true, \"\")", staged, reply)
	}
}

// The stage removal never follows a link at <uid>.
func TestAppPrefetchRemoveRefusesALink(t *testing.T) {
	e := newPrefetchEnv(t, "prefetch-link")
	target := t.TempDir()
	keep := filepath.Join(target, prefetchPkg)
	if err := os.MkdirAll(keep, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(e.stage, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, filepath.Join(e.stage, "12")); err != nil {
		t.Fatal(err)
	}
	removeAppPrefetchStage("12", prefetchPkg)
	if !prefetchExists(keep) {
		t.Fatal("the removal followed a link at <uid>")
	}
	if staged, _ := prefetchLocked(e, prefetchPkg); !staged {
		t.Fatal("a link at <uid> was not replaced by a real stage")
	}
	if !prefetchExists(keep) {
		t.Fatal("the stage preparation followed a link at <uid>")
	}
}
