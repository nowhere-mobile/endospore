package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// NWP-20261216-03 (U2c): MATERIALIZE-APP downloads the SEALED chunks of an app's skipped data in the login daemon
// (prefetchOdData) before it queues for the RW slot; the worker's fetch-oddata reads them through that stage
// (fetchOdDataStaged) and fetches from the store only what the stage lacks. test-oddata-prefetch.sh --mutate convicts
// a broken copy of each.

// odpReads counts the store's GETs of chunk hashes, by hash.
type odpReads struct {
	mu sync.Mutex
	by map[string]int
}

func (r *odpReads) reset() {
	r.mu.Lock()
	r.by = map[string]int{}
	r.mu.Unlock()
}

// of returns the reads of the hashes in want, sorted, one entry per read.
func (r *odpReads) of(want []string) []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []string
	for _, h := range want {
		for i := 0; i < r.by[h]; i++ {
			out = append(out, h)
		}
	}
	sort.Strings(out)
	return out
}

type odpEnv struct {
	name, scope    string
	store          string // the counting proxy in front of the fixture's store
	daemon         string // the login daemon's state dir ($STATE), with the session and odfetch.12
	odDir          string // $STATE/odfetch.12
	ceRoot, deRoot string // the user's CE and DE trees
	chunks         []string
	files          map[string][]byte
	reads          *odpReads
}

// newOdpEnv seals ufFiles() as scope (a CE profile, or <name>#de), restores it with the skip on, as roamd's sign-in
// does, and seats a session for uid 12 whose odfetch dir holds that restore's lists and plans. The stage root and the
// prefetch's store are this test's own.
func newOdpEnv(t *testing.T, scope string) odpEnv {
	t.Helper()
	files := ufFiles()
	e, _, _ := ufSkipRestore(t, scope, files)
	name := strings.SplitN(scope, "#", 2)[0]
	o := odpEnv{name: name, scope: scope, daemon: t.TempDir(), files: files, reads: &odpReads{by: map[string]int{}}}
	o.odDir = odFetchDirOf(o.daemon, "12")
	if err := os.Rename(e.dir, o.odDir); err != nil {
		t.Fatal(err)
	}
	// The restore's list env names the moved dir; a second fixture in one test must seal as the first did, with none.
	t.Setenv("NOWHERE_UNFETCHED_LIST", "")
	os.Unsetenv("NOWHERE_UNFETCHED_LIST")
	o.ceRoot, o.deRoot = e.dest, t.TempDir()
	if strings.HasSuffix(scope, "#de") {
		o.ceRoot, o.deRoot = t.TempDir(), e.dest
	}
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "GET" && strings.HasPrefix(r.URL.Path, "/blob/") {
			o.reads.mu.Lock()
			o.reads.by[strings.TrimPrefix(r.URL.Path, "/blob/")]++
			o.reads.mu.Unlock()
		}
		req, _ := http.NewRequest(r.Method, e.base+r.URL.Path, r.Body)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			w.WriteHeader(http.StatusBadGateway)
			return
		}
		defer resp.Body.Close()
		w.WriteHeader(resp.StatusCode)
		io.Copy(w, resp.Body)
	}))
	t.Cleanup(proxy.Close)
	o.store = proxy.URL
	oldBase, oldStore, oldRetry := appPrefetchStageBase, appPrefetchStore, s3RetryBase
	appPrefetchStageBase, appPrefetchStore, s3RetryBase = filepath.Join(t.TempDir(), "matapp"), o.store, time.Millisecond
	t.Cleanup(func() { appPrefetchStageBase, appPrefetchStore, s3RetryBase = oldBase, oldStore, oldRetry })
	if err := markRoamSession(o.daemon, name, unfPass, "12", ""); err != nil {
		t.Fatal(err)
	}
	// The chunks fetch-oddata reads, from the scope's plan file itself (not through odDataPlanChunks): the span, then
	// the footer.
	sc, _ := odScopeOf(scope)
	_, planPath := odScopeFiles(o.odDir, sc)
	plan, err := readOdPlan(planPath)
	if err != nil {
		t.Fatal(err)
	}
	o.chunks = append(append([]string{}, plan.Pkgs[ufOD].Chunks...), plan.Footer)
	if len(o.chunks) < 3 {
		t.Fatalf("fixture: %s's plan has %d chunk(s), want at least 3", ufOD, len(o.chunks))
	}
	return o
}

func (o odpEnv) stage() string { return odDataStageDir("12", ufOD) }

// prefetch runs prefetchOdData as handleMaterializeApp does: under the package's lock.
func (o odpEnv) prefetch(pkg string) (int, string) {
	unlock := lockAppPkg(pkg)
	defer unlock()
	return prefetchOdData(o.daemon, o.name, "12", pkg)
}

// work runs the worker's fetch-oddata body through stage, as runFetchOdData does, counting only its own reads.
func (o odpEnv) work(t *testing.T, stage string) (*odStageReader, error) {
	t.Helper()
	o.reads.reset()
	var sr *odStageReader
	var err error
	var fetched bool
	captureStdout(t, func() {
		_, _, fetched, sr, err = fetchOdDataStaged(o.store, o.name, unfPass, ufOD, o.ceRoot, o.deRoot, o.odDir, stage)
	})
	if err == nil && !fetched {
		t.Fatalf("fetch-oddata: %s was not unfetched", ufOD)
	}
	return sr, err
}

// hold is every regular file of the placed hold, rel -> bytes and mode.
func (o odpEnv) hold(t *testing.T) map[string]string {
	t.Helper()
	root := o.ceRoot
	if strings.HasSuffix(o.scope, "#de") {
		root = o.deRoot
	}
	dir := filepath.Join(root, chooserPkg, odHoldDirName, ufOD)
	out := map[string]string{}
	for rel, b := range psRegularFiles(t, dir) {
		fi, err := os.Stat(filepath.Join(dir, rel))
		if err != nil {
			t.Fatal(err)
		}
		out[rel] = fi.Mode().String() + " " + hex.EncodeToString(b)
	}
	return out
}

// tree is every path under root with its mode and, for a file, its bytes: a snapshot of the user's tree.
func odpTree(t *testing.T, root string) map[string]string {
	t.Helper()
	out := map[string]string{}
	filepath.Walk(root, func(p string, fi os.FileInfo, err error) error {
		if err != nil {
			return nil
		}
		v := fi.Mode().String()
		if fi.Mode().IsRegular() {
			b, _ := os.ReadFile(p)
			v += " " + hex.EncodeToString(b)
		}
		out[p] = v
		return nil
	})
	return out
}

func odpSameTree(a, b map[string]string) bool {
	if len(a) != len(b) {
		return false
	}
	for k, v := range a {
		if b[k] != v {
			return false
		}
	}
	return true
}

// odpStaged is the chunk files at the stage, name -> bytes.
func odpStaged(t *testing.T, stage string) map[string][]byte {
	t.Helper()
	out := map[string][]byte{}
	ents, err := os.ReadDir(stage)
	if err != nil {
		t.Fatalf("the stage: %v", err)
	}
	for _, e := range ents {
		b, err := os.ReadFile(filepath.Join(stage, e.Name()))
		if err != nil {
			t.Fatal(err)
		}
		out[e.Name()] = b
	}
	return out
}

// odpWorker replaces the worker op. at runs at the call, before the reply; reply is what it answers.
func odpWorker(t *testing.T, reply string, at func()) *atomic.Int32 {
	t.Helper()
	var n atomic.Int32
	old := materializeWorker
	materializeWorker = func(dest, op, name, pass, uid, seSecret, kind, srcUnit, intent string, onProg func(string)) string {
		n.Add(1)
		if at != nil {
			at()
		}
		if reply == "OK" {
			return "OK " + srcUnit
		}
		return reply
	}
	t.Cleanup(func() { materializeWorker = old })
	return &n
}

// odpNoAppSet replaces the APK prefetch with "no stage" (this fixture has no #apps scope): the data prefetch runs.
func odpNoAppSet(t *testing.T) {
	t.Helper()
	old := materializeAppSet
	materializeAppSet = func(dest, name, pass, uid, pkg string, onProg func(string)) (bool, string) { return false, "" }
	t.Cleanup(func() { materializeAppSet = old })
}

var odpCountsLine = regexp.MustCompile(`^fetch-oddata: chunks staged=(\d+) fetched=(\d+) \(NWP-20261216-03\)$`)

// OdDataFullStage: with the whole stage, the worker places what today's one-shot fetch places, byte for byte and mode
// for mode, and reads no chunk from the store. Both scopes.
func TestOdDataFullStage(t *testing.T) {
	for _, scope := range []string{"odp-full", "odp-full-de#de"} {
		t.Run(strings.ReplaceAll(scope, "#", "_"), func(t *testing.T) {
			ref := newOdpEnv(t, strings.Replace(scope, "odp-full", "odp-ref", 1))
			if _, err := ref.work(t, ""); err != nil {
				t.Fatalf("today's fetch: %v", err)
			}
			want := ref.hold(t)
			o := newOdpEnv(t, scope)
			n, reply := o.prefetch(ufOD)
			if reply != "" || n != len(o.chunks) {
				t.Fatalf("prefetchOdData = (%d, %q), want (%d, \"\")", n, reply, len(o.chunks))
			}
			sr, err := o.work(t, o.stage())
			if err != nil {
				t.Fatalf("the staged fetch: %v", err)
			}
			if r := o.reads.of(o.chunks); len(r) != 0 {
				t.Fatalf("the staged fetch read %d chunk(s) from the store, want 0", len(r))
			}
			if got := o.hold(t); !odpSameTree(got, want) {
				t.Fatalf("the staged placement (%d files) is not today's one-shot placement (%d files)", len(got), len(want))
			}
			m := odpCountsLine.FindStringSubmatch(odStageCountsLine(sr))
			if m == nil || m[1] != strconv.Itoa(len(o.chunks)) || m[2] != "0" {
				t.Fatalf("counts line %q, want staged=%d fetched=0", odStageCountsLine(sr), len(o.chunks))
			}
		})
	}
}

// odpPlain is plaintext the fixture's ufOD data holds: a run of its prefs text and a window of its random file. Neither
// can occur in sealed bytes by chance.
func odpPlain(files map[string][]byte) [][]byte {
	big := files[psHold(ufOD)+"/files/big.bin"]
	return [][]byte{[]byte(strings.Repeat("od-prefs ", 16)), big[4096 : 4096+64]}
}

// OdDataBeforeWorker + OdDataNoEarlyPlacement, through the handler: when the worker op starts, every chunk of the
// plan is at the stage, each file the sealed chunk of its own name's hash, and neither of the user's trees nor the
// odfetch lists and plans has changed. The stage is gone after the reply.
func TestOdDataBeforeWorker(t *testing.T) {
	o := newOdpEnv(t, "odp-before")
	odpNoAppSet(t)
	ce0, de0, od0 := odpTree(t, o.ceRoot), odpTree(t, o.deRoot), odpTree(t, o.odDir)
	var staged map[string][]byte
	var early []string
	w := odpWorker(t, "OK", func() {
		if !odpSameTree(odpTree(t, o.ceRoot), ce0) || !odpSameTree(odpTree(t, o.deRoot), de0) {
			early = append(early, "the user's tree changed before the worker ran")
		}
		if !odpSameTree(odpTree(t, o.odDir), od0) {
			early = append(early, "the odfetch lists or plans changed before the worker ran")
		}
		if _, err := os.Lstat(o.stage()); err != nil {
			early = append(early, "no stage when the worker ran")
			return
		}
		staged = odpStaged(t, o.stage())
	})
	if got := odMaterialize(o.daemon, ufOD, true)(); got != "OK "+ufOD {
		t.Fatalf("MATERIALIZE-APP = %q, want OK %s", got, ufOD)
	}
	if w.Load() != 1 {
		t.Fatalf("the worker was asked %d time(s), want 1", w.Load())
	}
	for _, e := range early {
		t.Error(e)
	}
	if t.Failed() {
		t.FailNow()
	}
	if len(staged) != len(o.chunks) {
		t.Fatalf("the stage held %d file(s) when the worker ran, want the plan's %d chunk(s)", len(staged), len(o.chunks))
	}
	for _, h := range o.chunks {
		b, ok := staged[h]
		if !ok {
			t.Fatalf("chunk %s.. was not staged before the worker ran", h[:12])
		}
		sum := sha256.Sum256(b)
		if hex.EncodeToString(sum[:]) != h {
			t.Fatalf("staged file %s.. is not the sealed chunk of that hash", h[:12])
		}
	}
	if prefetchExists(o.stage()) {
		t.Fatal("the stage remains after the reply")
	}
}

// OdDataCiphertextOnly, through the handler: when the worker op starts, no file anywhere under the stage root holds the
// fixture's plaintext. Control: the worker, run after, places that plaintext in the clear.
func TestOdDataCiphertextOnly(t *testing.T) {
	o := newOdpEnv(t, "odp-cipher")
	odpNoAppSet(t)
	plain := odpPlain(o.files)
	var files int
	var leaks []string
	odpWorker(t, "OK", func() {
		filepath.Walk(appPrefetchStageBase, func(p string, fi os.FileInfo, err error) error {
			if err != nil || !fi.Mode().IsRegular() {
				return nil
			}
			files++
			b, _ := os.ReadFile(p)
			for i, n := range plain {
				if bytes.Contains(b, n) {
					leaks = append(leaks, fmtLeak(i))
				}
			}
			return nil
		})
	})
	if got := odMaterialize(o.daemon, ufOD, true)(); !strings.HasPrefix(got, "OK") {
		t.Fatalf("MATERIALIZE-APP = %q", got)
	}
	if files == 0 {
		t.Fatal("no staged file when the worker ran")
	}
	if len(leaks) > 0 {
		t.Fatalf("the stage held the app's plaintext when the worker ran: %v", leaks)
	}
	// Control: the needles are real -- the worker's own placement holds them in the clear.
	if _, err := o.work(t, ""); err != nil {
		t.Fatalf("the worker's fetch: %v", err)
	}
	var all []byte
	for _, v := range o.hold(t) {
		b, _ := hex.DecodeString(v[strings.IndexByte(v, ' ')+1:])
		all = append(all, b...)
	}
	for i, p := range plain {
		if !bytes.Contains(all, p) {
			t.Fatalf("control: plaintext needle %d is not in the placed hold", i)
		}
	}
}

func fmtLeak(i int) string { return "needle " + strconv.Itoa(i) }

// OdDataPartialStage: a stage that lacks two chunks, the footer one of them, makes the worker read exactly those two
// from the store, and the placement is whole.
func TestOdDataPartialStage(t *testing.T) {
	ref := newOdpEnv(t, "odp-partref")
	if _, err := ref.work(t, ""); err != nil {
		t.Fatal(err)
	}
	want := ref.hold(t)
	o := newOdpEnv(t, "odp-partial")
	if n, reply := o.prefetch(ufOD); reply != "" || n != len(o.chunks) {
		t.Fatalf("prefetchOdData = (%d, %q)", n, reply)
	}
	plan, _ := readOdPlan(filepath.Join(o.odDir, odPlanCE))
	gone := []string{o.chunks[1], plan.Footer}
	for _, h := range gone {
		if err := os.Remove(filepath.Join(o.stage(), h)); err != nil {
			t.Fatal(err)
		}
	}
	sort.Strings(gone)
	sr, err := o.work(t, o.stage())
	if err != nil {
		t.Fatalf("the fetch over a partial stage: %v", err)
	}
	if r := o.reads.of(o.chunks); strings.Join(r, ",") != strings.Join(gone, ",") {
		t.Fatalf("store chunk reads %d, want exactly the 2 the stage lacks", len(r))
	}
	if got := o.hold(t); !odpSameTree(got, want) {
		t.Fatal("the placement over a partial stage is not today's placement")
	}
	if sr.staged.Load() != int64(len(o.chunks)-2) || sr.fetched.Load() != 2 {
		t.Fatalf("counts staged=%d fetched=%d, want %d and 2", sr.staged.Load(), sr.fetched.Load(), len(o.chunks)-2)
	}
}

// OdDataCorruptStage: a staged chunk whose bytes do not hash to its name is not used: the worker reads exactly that
// chunk from the store, and the placement is whole.
func TestOdDataCorruptStage(t *testing.T) {
	ref := newOdpEnv(t, "odp-corrref")
	if _, err := ref.work(t, ""); err != nil {
		t.Fatal(err)
	}
	want := ref.hold(t)
	o := newOdpEnv(t, "odp-corrupt")
	if n, reply := o.prefetch(ufOD); reply != "" || n != len(o.chunks) {
		t.Fatalf("prefetchOdData = (%d, %q)", n, reply)
	}
	bad := o.chunks[0]
	p := filepath.Join(o.stage(), bad)
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	b[len(b)/2] ^= 0xff
	if err := os.WriteFile(p, b, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := o.work(t, o.stage()); err != nil {
		t.Fatalf("the fetch over a corrupt stage: %v", err)
	}
	if r := o.reads.of(o.chunks); len(r) != 1 || r[0] != bad {
		t.Fatalf("store chunk reads %d, want exactly the 1 corrupt chunk", len(r))
	}
	if got := o.hold(t); !odpSameTree(got, want) {
		t.Fatal("the placement over a corrupt stage is not today's placement")
	}
}

// OdDataNoStage: with no stage at the path, every chunk comes from the store and the placement is whole.
func TestOdDataNoStage(t *testing.T) {
	o := newOdpEnv(t, "odp-nostage")
	sr, err := o.work(t, o.stage())
	if err != nil {
		t.Fatalf("the fetch with no stage: %v", err)
	}
	if r := o.reads.of(o.chunks); len(r) != len(o.chunks) {
		t.Fatalf("store chunk reads %d, want every one of %d", len(r), len(o.chunks))
	}
	if sr.staged.Load() != 0 || sr.fetched.Load() != int64(len(o.chunks)) {
		t.Fatalf("counts staged=%d fetched=%d", sr.staged.Load(), sr.fetched.Load())
	}
	if len(o.hold(t)) == 0 {
		t.Fatal("nothing placed")
	}
}

// OdDataUnlisted: a package on neither list stages nothing and reads nothing.
func TestOdDataUnlisted(t *testing.T) {
	o := newOdpEnv(t, "odp-unlisted")
	o.reads.reset()
	if n, reply := o.prefetch(ufInst); n != 0 || reply != "" {
		t.Fatalf("prefetchOdData(unlisted) = (%d, %q), want (0, \"\")", n, reply)
	}
	if prefetchExists(odDataStageDir("12", ufInst)) {
		t.Fatal("a stage was made for a package on neither list")
	}
	// A plan entry is not a listing: once the list no longer names the package, nothing is staged.
	if err := os.WriteFile(filepath.Join(o.odDir, odUnfetchedCE), []byte(ufAuto+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if n, reply := o.prefetch(ufOD); n != 0 || reply != "" {
		t.Fatalf("prefetchOdData(off the list) = (%d, %q), want (0, \"\")", n, reply)
	}
	if prefetchExists(o.stage()) {
		t.Fatal("a stage was made for a package its list no longer names")
	}
	if r := o.reads.of(o.chunks); len(r) != 0 {
		t.Fatalf("%d store read(s) for an unlisted package", len(r))
	}
}

// OdDataPlanChunks: a hash that is not a content hash is never a stage file name, and a hash is listed once.
func TestOdDataPlanChunksRefusesBadHashes(t *testing.T) {
	dir := t.TempDir()
	good := strings.Repeat("ab", 32)
	if err := os.WriteFile(filepath.Join(dir, odUnfetchedCE), []byte(ufOD+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, odUnfetchedDE), []byte(ufOD+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, f := range []string{odPlanCE, odPlanDE} {
		if err := writeOdPlan(filepath.Join(dir, f), odPlan{V: 2, Footer: good, Pkgs: map[string]odPlanPkg{
			ufOD: {Chunks: []string{"../../etc/x", good, strings.ToUpper(good), "", good[:63]}}}}); err != nil {
			t.Fatal(err)
		}
	}
	if got := odDataPlanChunks(dir, ufOD); len(got) != 1 || got[0] != good {
		t.Fatalf("odDataPlanChunks = %q, want only the one valid hash, once", got)
	}
}

// OdDataStageUnavailable: a file at the stage root means no stage can be made. That is no answer: no stage, no
// reply, and the worker fetches.
func TestOdDataStageUnavailable(t *testing.T) {
	o := newOdpEnv(t, "odp-unavail")
	file := filepath.Join(t.TempDir(), "a-file")
	if err := os.WriteFile(file, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	appPrefetchStageBase = file
	if n, reply := o.prefetch(ufOD); n != 0 || reply != "" {
		t.Fatalf("prefetchOdData = (%d, %q), want (0, \"\")", n, reply)
	}
	if fi, err := os.Lstat(file); err != nil || !fi.Mode().IsRegular() {
		t.Fatal("the file at the stage root was replaced")
	}
}

// OdDataCancel: a sign-out marker raised during the download stops it -- no chunk read after the one in flight --
// answers ERR-CANCELLED and removes the stage; through the handler the worker is never asked.
func TestOdDataCancel(t *testing.T) {
	o := newOdpEnv(t, "odp-cancel")
	odpNoAppSet(t)
	t.Setenv("NOWHERE_DOWNLOAD_WORKERS", "1")
	var calls atomic.Int32
	old := odDataFetchChunk
	odDataFetchChunk = func(stage, base, h string) error {
		if calls.Add(1) == 2 {
			os.WriteFile(filepath.Join(o.daemon, odCancelFile), nil, 0o600)
		}
		return old(stage, base, h)
	}
	t.Cleanup(func() { odDataFetchChunk = old })
	w := odpWorker(t, "OK", nil)
	if got := odMaterialize(o.daemon, ufOD, true)(); got != "ERR-CANCELLED" {
		t.Fatalf("MATERIALIZE-APP = %q, want ERR-CANCELLED", got)
	}
	if c := calls.Load(); c != 2 {
		t.Fatalf("%d chunk read(s), want 2: the download went on after the marker", c)
	}
	if w.Load() != 0 {
		t.Fatalf("the worker was asked %d time(s), want 0", w.Load())
	}
	if prefetchExists(o.stage()) {
		t.Fatal("the cancelled prefetch left its stage")
	}
	// Direct, with the marker raised after the last chunk: the stage still goes.
	os.Remove(filepath.Join(o.daemon, odCancelFile))
	calls.Store(0)
	odDataFetchChunk = func(stage, base, h string) error {
		err := old(stage, base, h)
		if int(calls.Add(1)) == len(o.chunks) {
			os.WriteFile(filepath.Join(o.daemon, odCancelFile), nil, 0o600)
		}
		return err
	}
	if n, reply := o.prefetch(ufOD); reply != "ERR-CANCELLED" || n != 0 {
		t.Fatalf("prefetchOdData = (%d, %q), want (0, ERR-CANCELLED)", n, reply)
	}
	if prefetchExists(o.stage()) {
		t.Fatal("the prefetch cancelled after its last chunk left its stage")
	}
}

// OdDataSessionChanged: a sign-out and a new sign-in during the download: ERR-CANCELLED, no worker, no stage.
func TestOdDataSessionChanged(t *testing.T) {
	o := newOdpEnv(t, "odp-session")
	odpNoAppSet(t)
	var calls atomic.Int32
	old := odDataFetchChunk
	odDataFetchChunk = func(stage, base, h string) error {
		if calls.Add(1) == 1 {
			if err := markRoamSession(o.daemon, o.name, unfPass, "13", ""); err != nil {
				t.Errorf("re-seating the session: %v", err)
			}
		}
		return old(stage, base, h)
	}
	t.Cleanup(func() { odDataFetchChunk = old })
	w := odpWorker(t, "OK", nil)
	if got := odMaterialize(o.daemon, ufOD, true)(); got != "ERR-CANCELLED" {
		t.Fatalf("MATERIALIZE-APP = %q, want ERR-CANCELLED", got)
	}
	if w.Load() != 0 {
		t.Fatalf("the worker was asked %d time(s), want 0", w.Load())
	}
	if prefetchExists(o.stage()) {
		t.Fatal("the stage remains after the reply")
	}
}

// OdDataEveryReply: the stage goes after a failed worker reply too, and after a reply nobody read.
func TestOdDataEveryReply(t *testing.T) {
	o := newOdpEnv(t, "odp-reply")
	odpNoAppSet(t)
	for _, c := range []struct {
		reply string
		read  bool
	}{{"ERR-FETCH", true}, {"OK", true}, {"ERR-TIMEOUT", false}} {
		var had bool
		odpWorker(t, c.reply, func() { had = prefetchExists(o.stage()) })
		odMaterialize(o.daemon, ufOD, c.read)()
		if !had {
			t.Fatalf("%s: no stage when the worker ran", c.reply)
		}
		if prefetchExists(o.stage()) {
			t.Fatalf("%s: the stage remains after the reply", c.reply)
		}
	}
}

// OdDataPlanChanged: the worker reads its own current plan, not the one the prefetch staged from: a chunk the plan names
// that the stage never held is fetched from the store, and a staged chunk the plan no longer names is not read.
func TestOdDataPlanChanged(t *testing.T) {
	o := newOdpEnv(t, "odp-plan")
	if n, reply := o.prefetch(ufOD); reply != "" || n != len(o.chunks) {
		t.Fatalf("prefetchOdData = (%d, %q)", n, reply)
	}
	extra := strings.Repeat("cd", 32)
	if err := os.WriteFile(filepath.Join(o.stage(), extra), []byte("not in any plan"), 0o600); err != nil {
		t.Fatal(err)
	}
	newer := o.chunks[2]
	if err := os.Remove(filepath.Join(o.stage(), newer)); err != nil { // as if the plan gained it after the prefetch
		t.Fatal(err)
	}
	if _, err := o.work(t, o.stage()); err != nil {
		t.Fatalf("the fetch: %v", err)
	}
	if r := o.reads.of(o.chunks); len(r) != 1 || r[0] != newer {
		t.Fatalf("store chunk reads %d, want exactly the 1 chunk the stage lacks", len(r))
	}
}

// OdDataCounts: the counts line names no package, profile, hash or path.
func TestOdDataCountsLine(t *testing.T) {
	sr := &odStageReader{}
	sr.staged.Store(7)
	sr.fetched.Store(2)
	l := odStageCountsLine(sr)
	if !odpCountsLine.MatchString(l) || l != "fetch-oddata: chunks staged=7 fetched=2 (NWP-20261216-03)" {
		t.Fatalf("counts line %q", l)
	}
}

// The prefetch's own log lines carry counts and milliseconds only.
func TestOdDataPrefetchLogsNoNames(t *testing.T) {
	o := newOdpEnv(t, "odp-logs")
	out := captureStderr(t, func() { o.prefetch(ufOD) })
	for _, s := range []string{ufOD, o.name, o.daemon, appPrefetchStageBase, o.chunks[0][:12]} {
		if strings.Contains(out, s) {
			t.Fatalf("the prefetch log holds %q:\n%s", s, out)
		}
	}
	if !strings.Contains(out, "[matapp] oddata staged ") {
		t.Fatalf("no staged line:\n%s", out)
	}
}

// odpStageRoot gives the test its own stage root and a live session for uid 12 of profile name (RF-001).
func odpStageRoot(t *testing.T, name string) (daemon string) {
	t.Helper()
	daemon = t.TempDir()
	old := appPrefetchStageBase
	appPrefetchStageBase = filepath.Join(t.TempDir(), "matapp")
	t.Cleanup(func() { appPrefetchStageBase = old })
	if err := markRoamSession(daemon, name, unfPass, "12", ""); err != nil {
		t.Fatal(err)
	}
	return daemon
}

// OdDataSiblingPackage (RF-001): com.example.app.odd is a valid package name, and its APK set
// (matapp/12/com.example.app.odd) must survive the data stage of com.example.app being prepared and removed. Their
// locks are separate, so the two requests can run together; the data stage must never be another package's set.
func TestOdDataSiblingPackage(t *testing.T) {
	const pkg, sib = "com.example.app", "com.example.app.odd"
	if !validPkgName(sib) {
		t.Fatalf("fixture: %s is not a valid package name", sib)
	}
	daemon := odpStageRoot(t, "odp-sibling")
	set, _ := appPrefetchStageDirs("12", sib)
	apk := filepath.Join(set, "base.apk")
	if err := os.MkdirAll(set, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(apk, []byte("sibling apk"), 0o600); err != nil {
		t.Fatal(err)
	}
	stage, changed, err := odDataPrepare(daemon, "odp-sibling", "12", pkg)
	if err != nil || changed {
		t.Fatalf("odDataPrepare = (%q, %v, %v)", stage, changed, err)
	}
	if b, err := os.ReadFile(apk); err != nil || string(b) != "sibling apk" {
		t.Fatalf("preparing %s's data stage removed %s's APK set (%v)", pkg, sib, err)
	}
	if strings.HasPrefix(stage+"/", set+"/") || strings.HasPrefix(set+"/", stage+"/") {
		t.Fatalf("%s's data stage %s overlaps %s's APK set %s", pkg, stage, sib, set)
	}
	removeAppPrefetchStage("12", pkg)
	if b, err := os.ReadFile(apk); err != nil || string(b) != "sibling apk" {
		t.Fatalf("the reply of %s removed %s's APK set (%v)", pkg, sib, err)
	}
	if prefetchExists(stage) {
		t.Fatalf("the reply of %s left its data stage", pkg)
	}
	// And the other way: the sibling's reply leaves this package's data stage.
	if stage, _, err = odDataPrepare(daemon, "odp-sibling", "12", pkg); err != nil {
		t.Fatal(err)
	}
	removeAppPrefetchStage("12", sib)
	if !prefetchExists(stage) {
		t.Fatalf("the reply of %s removed %s's data stage", sib, pkg)
	}
}

// OdDataStageLinkRefused: a link at matapp/<uid>/.oddata is never followed. A reply removes nothing through it, and
// the next prepare replaces the link with a directory of its own, leaving the link's target as it was.
func TestOdDataStageLinkRefused(t *testing.T) {
	const pkg = "com.example.app"
	daemon := odpStageRoot(t, "odp-link")
	outside := t.TempDir()
	victim := filepath.Join(outside, pkg, "keep")
	if err := os.MkdirAll(filepath.Dir(victim), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(victim, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	ud := filepath.Join(appPrefetchStageBase, "12")
	if err := os.MkdirAll(ud, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(ud, odDataStageDirName)); err != nil {
		t.Fatal(err)
	}
	removeAppPrefetchStage("12", pkg)
	if _, err := os.Stat(victim); err != nil {
		t.Fatalf("a reply removed a file through a link at .oddata: %v", err)
	}
	stage, _, err := odDataPrepare(daemon, "odp-link", "12", pkg)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(victim); err != nil {
		t.Fatalf("a prepare removed a file through a link at .oddata: %v", err)
	}
	if fi, err := os.Lstat(filepath.Dir(stage)); err != nil || !fi.IsDir() {
		t.Fatalf("the prepare left %s a link or missing (%v)", filepath.Dir(stage), err)
	}
}
