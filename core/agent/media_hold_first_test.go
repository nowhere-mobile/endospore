package main

// NWP-20261218-01: HELD FIRST (media_hold_first.go, docs/media-after-gate.md §6, the 2026-11-23 decision, option (a)).
// TestMediaHoldFirst A to M, the cases test-media-hold-first.sh runs and mutates. Each runs the lander through
// bgLander.wire, so the request and the state are the real files under its own state directory, and each has its own
// state, ref and package names. No test sleeps: the sleep seam ends the run after two passes.
// NWP-20261223-24 adds L (a held rel whose folder the hold lacks still reaches 0) and M (what that slice does not end).

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// mhfRun is one lander run on the files of media.holdfirst and media.holdpending.
type mhfRun struct {
	*mlRun
	l     *bgLander
	state string
	snaps []string // media.holdpending after each onHeld that changed it
}

// mhfNew is mlhNew's head, run through a real bgLander. Its back-off wait is the test's sleep seam.
func mhfNew(t *testing.T, rels ...string) *mhfRun {
	t.Helper()
	r := mlhNew(t, rels...)
	state := t.TempDir()
	h := &mhfRun{mlRun: r, state: state}
	h.l = newBgLander(state, r.in.dest, nil, r.m, &mediaServer{progPath: filepath.Join(state, mediaProgressFile)})
	sleep := r.in.sleep
	r.in = h.l.wire(r.in)
	r.in.sleep = sleep
	inner := r.in.onHeld
	r.in.onHeld = func(body string) {
		inner(body)
		last := "<absent>"
		if len(h.snaps) > 0 {
			last = h.snaps[len(h.snaps)-1]
		}
		if s := h.pending(); s != last {
			h.snaps = append(h.snaps, s) // each change, once: onHeld is called at every file and pass
		}
	}
	return h
}

// request writes media.holdfirst as roamd does, by temp file and rename.
func (h *mhfRun) request(body string) {
	h.t.Helper()
	tmp := filepath.Join(h.state, mediaHoldFirstFile+".tmp")
	if err := os.WriteFile(tmp, []byte(body), 0o600); err != nil {
		h.t.Fatal(err)
	}
	if err := os.Rename(tmp, filepath.Join(h.state, mediaHoldFirstFile)); err != nil {
		h.t.Fatal(err)
	}
}

// pending is media.holdpending now, or "<absent>".
func (h *mhfRun) pending() string {
	b, err := os.ReadFile(filepath.Join(h.state, mediaHoldPendingFile))
	if errors.Is(err, os.ErrNotExist) {
		return "<absent>"
	}
	if err != nil {
		h.t.Fatal(err)
	}
	return string(b)
}

// run lands, finishes as mediad's goroutine does, and returns the counts and the run's stdout.
func (h *mhfRun) run() (landerCounts, string) {
	h.t.Helper()
	var c landerCounts
	out := captureStdout(h.t, func() {
		c = landBackground(h.in, h.m)
		h.l.finish()
	})
	return c, out
}

// mhfHolds makes pkg's hold dirs (data with files/, and obb) for a parked app.
func mhfHolds(t *testing.T, dest, pkg string) {
	t.Helper()
	mlhMkdir(t, filepath.Join(dest, "Android", "data", chooserPkg, odHoldDirName, pkg, "files"))
	mlhMkdir(t, filepath.Join(dest, "Android", "obb", chooserPkg, odHoldDirName, pkg))
}

func mhfData(pkg string) string { return "Android/data/" + pkg + "/files/one.bin" }
func mhfObb(pkg string) string  { return "Android/obb/" + pkg + "/main.1.obb" }

// mhfLine is a media.holdpending line for pkg over rels.
func mhfLine(pkg string, rels ...string) string {
	n := int64(0)
	for _, rel := range rels {
		n += int64(len(mlBody(rel)))
	}
	return fmt.Sprintf("%s %d %d\n", pkg, len(rels), n)
}

const mhfDCIM = "DCIM/Camera/first.jpg"

// A: with a request naming B, B's held Android/data and obb rels land before a DCIM rel, which landerOrder puts first.
func TestMediaHoldFirst_A_ARequestedAppLandsFirst(t *testing.T) {
	const b = "org.example.hfa.bee"
	h := mhfNew(t, mhfDCIM, mhfData(b), mhfObb(b))
	mhfHolds(t, h.in.dest, b)
	h.request(b + "\n")
	h.run()
	if len(h.fetched) < 3 {
		t.Fatalf("A: fetched %v", h.fetched)
	}
	// B's two rels keep landerOrder between them: newest first, so the obb rel (the later index) before the data rel.
	if got, want := h.fetched[:3], []string{mhfObb(b), mhfData(b), mhfDCIM}; !slices.Equal(got, want) {
		t.Fatalf("A: the landing order is %v, want %v (B's held rels first)", got, want)
	}
	if got := mlRead(t, mhfHeldPath(h.in.dest, b, mhfData(b))); got != mlBody(mhfData(b)) {
		t.Fatalf("A: B's held file holds %q", got)
	}
}

// mhfHeldPath is where rel of pkg lands in the hold.
func mhfHeldPath(dest, pkg, rel string) string {
	kind, rest, _ := strings.Cut(strings.TrimPrefix(rel, "Android/"), "/")
	return filepath.Join(dest, "Android", kind, chooserPkg, odHoldDirName, pkg, strings.TrimPrefix(rest, pkg+"/"))
}

// B: media.holdpending reads B's two rels and bytes before the first fetch, then `B 0 0` once both are in the hold,
// while the landed roster still holds no digest for them and the lander counts them unsettled.
func TestMediaHoldFirst_B_HeldIsDoneWhileStillUnsettled(t *testing.T) {
	const b = "org.example.hfb.bee"
	h := mhfNew(t, mhfDCIM, mhfData(b), mhfObb(b))
	mhfHolds(t, h.in.dest, b)
	h.request(b + "\n")
	var atFirstFetch, atWait string
	var rosterAtWait []string
	fetch := h.in.fetch
	h.in.fetch = func(base string, key []byte, m chunkManifest, reg essRegion) ([]byte, error) {
		if atFirstFetch == "" {
			atFirstFetch = h.pending()
		}
		return fetch(base, key, m, reg)
	}
	sleep := h.in.sleep
	h.in.sleep = func(d time.Duration) bool {
		if atWait == "" {
			atWait = h.pending()
			rosterAtWait = mlRoster(t, h.in.ref)
		}
		return sleep(d)
	}
	c, _ := h.run()
	if want := mhfLine(b, mhfData(b), mhfObb(b)); atFirstFetch != want {
		t.Fatalf("B: media.holdpending before the first fetch reads %q, want %q", atFirstFetch, want)
	}
	if want := b + " 0 0\n"; atWait != want {
		t.Fatalf("B: media.holdpending with both rels in the hold reads %q, want %q", atWait, want)
	}
	mlWant(t, rosterAtWait, mlDigests(mlDK, mhfDCIM), "B: the landed roster holds only the DCIM rel")
	if c.pending != 2 || c.held != 2 {
		t.Fatalf("B: the lander's counts %+v, want B's 2 rels unsettled and held", c)
	}
	if got := h.pending(); got != "<absent>" {
		t.Fatalf("B: media.holdpending after finish reads %q, want it removed", got)
	}
}

// C: a listed name the head has no rel for reads `X 0 0` before any fetch.
func TestMediaHoldFirst_C_AnUnknownNameReadsZeroAtOnce(t *testing.T) {
	const x = "org.example.hfc.none"
	h := mhfNew(t, mhfDCIM)
	h.request(x + "\n")
	var atFirstFetch string
	fetch := h.in.fetch
	h.in.fetch = func(base string, key []byte, m chunkManifest, reg essRegion) ([]byte, error) {
		if atFirstFetch == "" {
			atFirstFetch = h.pending()
		}
		return fetch(base, key, m, reg)
	}
	h.run()
	if want := x + " 0 0\n"; atFirstFetch != want {
		t.Fatalf("C: media.holdpending before the first fetch reads %q, want %q", atFirstFetch, want)
	}
}

// C2: a head with nothing pending still publishes `X 0 0` once, and finish removes it.
func TestMediaHoldFirst_C2_NothingPendingStillAnswers(t *testing.T) {
	const x = "org.example.hfc2.none"
	h := mhfNew(t)
	h.request(x + "\n")
	h.run()
	if want := []string{x + " 0 0\n"}; !slices.Equal(h.snaps, want) {
		t.Fatalf("C2: media.holdpending was %q, want %q", h.snaps, want)
	}
	if got := h.pending(); got != "<absent>" {
		t.Fatalf("C2: media.holdpending after finish reads %q", got)
	}
}

// D: with no request file the landing order is landerOrder's, and the same as a run with no holdFirst seam at all.
func TestMediaHoldFirst_D_NoRequestIsTodaysOrder(t *testing.T) {
	const b = "org.example.hfd.bee"
	rels := []string{"Download/z.pdf", mhfData(b), "Pictures/p.png", mhfDCIM, "Music/m.mp3", mhfObb(b)}
	h := mhfNew(t, rels...)
	mhfHolds(t, h.in.dest, b)
	h.run()
	bg, _ := landerBgSplit(h.m, false)
	if want := landerOrder(h.m, bg); !slices.Equal(h.fetched, want) {
		t.Fatalf("D: the landing order with no request is %v, want landerOrder's %v", h.fetched, want)
	}
	r := mlhNew(t, rels...)
	mhfHolds(t, r.in.dest, b)
	r.in.ref = "hfdbare"
	r.land()
	if !slices.Equal(h.fetched, r.fetched) {
		t.Fatalf("D: the landing order with no request is %v, without the seam %v", h.fetched, r.fetched)
	}
	if !slices.Equal(h.snaps, nil) {
		t.Fatalf("D: media.holdpending was written with no request: %q", h.snaps)
	}
}

// E: a malformed line is ignored and the rest are honoured, in their order.
func TestMediaHoldFirst_E_AMalformedLineIsIgnored(t *testing.T) {
	const b, c = "org.example.hfe.bee", "org.example.hfe.cee"
	h := mhfNew(t, mhfDCIM, mhfData(b), mhfData(c))
	mhfHolds(t, h.in.dest, b)
	mhfHolds(t, h.in.dest, c)
	h.request(c + "\nnot a package\n../" + b + "\n" + b + "/x\n" + b + "\n")
	h.run()
	if len(h.fetched) < 3 {
		t.Fatalf("E: fetched %v", h.fetched)
	}
	if got, want := h.fetched[:3], []string{mhfData(c), mhfData(b), mhfDCIM}; !slices.Equal(got, want) {
		t.Fatalf("E: the landing order is %v, want %v", got, want)
	}
	if len(h.snaps) == 0 || h.snaps[0] != mhfLine(c, mhfData(c))+mhfLine(b, mhfData(b)) {
		t.Fatalf("E: media.holdpending first read %q", h.snaps)
	}
}

// F: a held rel whose fetch fails transiently keeps its count above 0 at every publish, and the run parks as today.
func TestMediaHoldFirst_F_AFailedFetchStaysPending(t *testing.T) {
	const b = "org.example.hff.bee"
	h := mhfNew(t, mhfDCIM, mhfData(b), mhfObb(b))
	mhfHolds(t, h.in.dest, b)
	h.request(b + "\n")
	h.hook = func(rel string) ([]byte, error, bool) {
		if rel == mhfObb(b) {
			return nil, errors.New("store unreachable"), true
		}
		return nil, nil, false
	}
	var parks []bool
	onPark := h.in.onPark
	h.in.onPark = func(p bool) { parks = append(parks, p); onPark(p) }
	var atWait string
	sleep := h.in.sleep
	h.in.sleep = func(d time.Duration) bool {
		if atWait == "" {
			atWait = h.pending()
		}
		return sleep(d)
	}
	h.run()
	if want := mhfLine(b, mhfObb(b)); atWait != want {
		t.Fatalf("F: media.holdpending with the obb fetch failing reads %q, want %q", atWait, want)
	}
	for _, s := range h.snaps {
		if strings.HasPrefix(s, b+" 0 ") {
			t.Fatalf("F: media.holdpending read %q while the obb rel was missing", s)
		}
	}
	if len(parks) == 0 || parks[len(parks)-1] != true {
		t.Fatalf("F: a pass of only failed fetches did not park: %v", parks)
	}
}

// G: no line the run writes names a package or a rel, and the count line says what landed early.
func TestMediaHoldFirst_G_TheLogHoldsCountsOnly(t *testing.T) {
	const b, x = "org.example.hfg.bee", "org.example.hfg.none"
	h := mhfNew(t, mhfDCIM, mhfData(b), mhfObb(b))
	mhfHolds(t, h.in.dest, b)
	h.request(b + "\n" + x + "\n")
	_, out := h.run()
	for _, s := range []string{b, x, "one.bin", "main.1.obb", "first.jpg", "Android/", chooserPkg} {
		if strings.Contains(out, s) {
			t.Fatalf("G: the run's log names %q:\n%s", s, out)
		}
	}
	if !strings.Contains(out, "lander: held-first 2 pkg(s), 2 rel(s) landed early") {
		t.Fatalf("G: the run's log has no held-first count line:\n%s", out)
	}
}

// H: the request is read only between files: never inside a fetch or a write. A request written during a fetch moves
// the next file, never the one being fetched.
func TestMediaHoldFirst_H_ReadOnlyBetweenFiles(t *testing.T) {
	const b = "org.example.hfh.bee"
	h := mhfNew(t, "DCIM/Camera/second.jpg", mhfDCIM, mhfData(b)) // first.jpg is the newer, so landerOrder's first
	mhfHolds(t, h.in.dest, b)
	inFile := false
	stop := h.in.stop
	h.in.stop = func() bool { inFile = false; return stop() }
	holdFirst := h.in.holdFirst
	h.in.holdFirst = func() []string {
		if inFile {
			t.Errorf("H: media.holdfirst was read inside a file")
		}
		return holdFirst()
	}
	h.hook = func(rel string) ([]byte, error, bool) {
		inFile = true
		if rel == mhfDCIM {
			h.request(b + "\n")
		}
		return nil, nil, false
	}
	h.run()
	if got, want := h.fetched[:3], []string{mhfDCIM, mhfData(b), "DCIM/Camera/second.jpg"}; !slices.Equal(got, want) {
		t.Fatalf("H: the landing order is %v, want %v", got, want)
	}
}

// I: a back-off wait ends early when the request changes, so a name added during the wait has its line soon.
func TestMediaHoldFirst_I_AWaitEndsOnANewRequest(t *testing.T) {
	orig := holdFirstPoll
	t.Cleanup(func() { holdFirstPoll = orig })
	holdFirstPoll = 5 * time.Millisecond
	state := t.TempDir()
	l := newBgLander(state, t.TempDir(), nil, chunkManifest{}, &mediaServer{progPath: filepath.Join(state, mediaProgressFile)})
	l.holdFirst() // the run read no request
	if err := os.WriteFile(filepath.Join(state, mediaHoldFirstFile), []byte("org.example.hfi.bee\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t0 := time.Now()
	if !l.sleep(10 * time.Second) {
		t.Fatalf("I: the wait reported a stop")
	}
	if d := time.Since(t0); d > 5*time.Second {
		t.Fatalf("I: the wait did not end on a new request (%v)", d)
	}
}

// J: after Stop the lander removes media.holdpending and writes it no more.
func TestMediaHoldFirst_J_StopRemovesAndSilences(t *testing.T) {
	state := t.TempDir()
	l := newBgLander(state, t.TempDir(), nil, chunkManifest{}, &mediaServer{progPath: filepath.Join(state, mediaProgressFile)})
	l.onHeld("org.example.hfj.bee 1 10\n")
	p := filepath.Join(state, mediaHoldPendingFile)
	if b, err := os.ReadFile(p); err != nil || string(b) != "org.example.hfj.bee 1 10\n" {
		t.Fatalf("J: media.holdpending reads %q (%v)", b, err)
	}
	l.Stop()
	mlGone(t, p)
	l.onHeld("org.example.hfj.bee 0 0\n")
	mlGone(t, p)
}

// K: a failed write of media.holdpending is tried again: the zero count whose write failed when the last held file
// landed is published at the next pass, though the body is the same as the one that failed (RF-001).
func TestMediaHoldFirst_K_AFailedWriteIsTriedAgain(t *testing.T) {
	const b = "org.example.hfk.bee"
	h := mhfNew(t, mhfData(b))
	mhfHolds(t, h.in.dest, b)
	h.request(b + "\n")
	tmp := filepath.Join(h.state, mediaHoldPendingFile+".tmp")
	h.hook = func(string) ([]byte, error, bool) {
		// A non-empty directory at the temp name: the next write of media.holdpending fails, and stays failed.
		mlhMkdir(t, filepath.Join(tmp, "block"))
		return nil, nil, false
	}
	var atWaits []string
	sleep := h.in.sleep
	h.in.sleep = func(d time.Duration) bool {
		atWaits = append(atWaits, h.pending())
		if len(atWaits) == 1 {
			if err := os.RemoveAll(tmp); err != nil {
				t.Fatal(err)
			}
		}
		return sleep(d)
	}
	h.run()
	want := []string{mhfLine(b, mhfData(b)), b + " 0 0\n"}
	if len(atWaits) < 2 || atWaits[0] != want[0] {
		t.Fatalf("K: media.holdpending at the first wait reads %q, want %q (the zero count's write must fail)", atWaits, want[0])
	}
	if atWaits[1] != want[1] {
		t.Fatalf("K: media.holdpending at the second wait reads %q, want %q (the failed write was not tried again)", atWaits[1], want[1])
	}
}

// L: the hold has the app's cache/ and nothing below it, as a save leaves it since NWP-20270104-05, and the head still
// lists a file below cache/img/. The lander makes the folder in the hold, so media.holdpending reads `B 0 0` at the
// first wait. Until NWP-20261223-24 the rel was fetched at every pass and never written, the count never fell, and
// roamd's hand-back, which waits for 0 with no time bound, never ended (seen on a phone 2026-12-23).
func TestMediaHoldFirst_L_AMissingFolderStillReachesZero(t *testing.T) {
	const b = "org.example.hfl.bee"
	cache := "Android/data/" + b + "/cache/img/t.bin"
	h := mhfNew(t, mhfDCIM, cache)
	mlhMkdir(t, filepath.Join(h.in.dest, "Android", "data", chooserPkg, odHoldDirName, b, "cache"))
	h.request(b + "\n")
	var atFirstFetch, atWait string
	fetch := h.in.fetch
	h.in.fetch = func(base string, key []byte, m chunkManifest, reg essRegion) ([]byte, error) {
		if atFirstFetch == "" {
			atFirstFetch = h.pending()
		}
		return fetch(base, key, m, reg)
	}
	sleep := h.in.sleep
	h.in.sleep = func(d time.Duration) bool {
		if atWait == "" {
			atWait = h.pending()
		}
		return sleep(d)
	}
	c, _ := h.run()
	if want := mhfLine(b, cache); atFirstFetch != want {
		t.Fatalf("L: media.holdpending at the first fetch reads %q, want %q", atFirstFetch, want)
	}
	if want := b + " 0 0\n"; atWait != want {
		t.Fatalf("L: media.holdpending at the first wait reads %q, want %q", atWait, want)
	}
	if got := mlRead(t, mhfHeldPath(h.in.dest, b, cache)); got != mlBody(cache) {
		t.Fatalf("L: B's held file holds %q", got)
	}
	if c.held != 1 || c.unplaced != 0 {
		t.Fatalf("L: the lander's counts %+v, want 1 held and none not put in place", c)
	}
}

// M: what NWP-20261223-24 does NOT end, pinned so the slice that ends it changes this test on purpose. B has a hold on
// the data volume and neither a hold nor a package dir on the obb volume, so its obb rel has nowhere to land: it is not
// fetched, it stays counted in media.holdpending, and roamd's wait for B ends only on "Open now anyway" or a sign-out
// (docs/backlog.md, the row "An On-demand app's hand-back waits with no end when a file of the app cannot be put in
// its hold ...").
func TestMediaHoldFirst_M_AVolumeWithNoHoldStaysCountedAndIsNotFetched(t *testing.T) {
	const b = "org.example.hfm.bee"
	h := mhfNew(t, mhfDCIM, mhfData(b), mhfObb(b))
	mlhMkdir(t, filepath.Join(h.in.dest, "Android", "data", chooserPkg, odHoldDirName, b, "files"))
	h.request(b + "\n")
	var atWait string
	sleep := h.in.sleep
	h.in.sleep = func(d time.Duration) bool {
		if atWait == "" {
			atWait = h.pending()
		}
		return sleep(d)
	}
	c, _ := h.run()
	if want := mhfLine(b, mhfObb(b)); atWait != want {
		t.Fatalf("M: media.holdpending at the first wait reads %q, want %q", atWait, want)
	}
	for _, s := range h.snaps {
		if strings.HasPrefix(s, b+" 0 ") {
			t.Fatalf("M: media.holdpending read %q while the obb rel had nowhere to land", s)
		}
	}
	if slices.Contains(h.fetched, mhfObb(b)) {
		t.Fatalf("M: fetched %v: a rel with no package dir to own it must not be fetched", h.fetched)
	}
	if c.unplaced != 1 || c.held != 1 {
		t.Fatalf("M: the lander's counts %+v, want 1 not put in place and 1 held", c)
	}
}
