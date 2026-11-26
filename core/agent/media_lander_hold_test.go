package main

// NWP-20261217-02: a parked app's background file lands in its hold (docs/media-after-gate.md §3-§5, the 2026-11-22
// decision). TestMediaLanderHold A to H, the cases test-media-lander-hold.sh runs and mutates. They select Android/data
// and Android/obb rels through the landerBgSplit seam: today's bgSplit selects only Q106's folders, and MGa
// (NOWHERE-2078) owns the wider split. No test sleeps: the sleep seam counts its calls and ends the run.

import (
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

const mlhPkg = "org.example.parked"

var mlhMT = time.Unix(1700000000, 0)

// mlhNew is mlNew's head for rels that bgSplit does not select: landerBgSplit returns them all as background rels for
// this test only. Each test has its own ref and state, so no two share a roster.
func mlhNew(t *testing.T, rels ...string) *mlRun {
	t.Helper()
	orig := landerBgSplit
	t.Cleanup(func() { landerBgSplit = orig })
	landerBgSplit = func(m chunkManifest, _ bool) ([]string, []string) {
		var bg []string
		for rel := range m.Ess {
			bg = append(bg, rel)
		}
		slices.Sort(bg)
		return bg, nil
	}
	mlReset(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	r := &mlRun{t: t, rels: map[int]string{}, maxWait: 2}
	r.m = chunkManifest{EssIdx: true, Ess: map[string]essRegion{}}
	for i, rel := range rels {
		r.m.Chunks = append(r.m.Chunks, "c"+rel)
		r.m.Ess[rel] = essRegion{S: i, E: i + 1, Size: int64(len(mlBody(rel))), MT: int64(1000 + i)}
		r.rels[i] = rel
	}
	r.in = landerInput{dk: mlDK, ref: "mlhref", dest: t.TempDir(), key: []byte("unused")}
	r.in.fetch = func(_ string, _ []byte, _ chunkManifest, reg essRegion) ([]byte, error) {
		rel := r.rels[reg.S]
		r.fetched = append(r.fetched, rel)
		if r.hook != nil {
			if frag, err, handled := r.hook(rel); handled {
				return frag, err
			}
		}
		return mlFrag(t, rel, mlBody(rel), 0o640, mlhMT), nil
	}
	r.in.sleep = func(d time.Duration) bool {
		r.sleeps = append(r.sleeps, d)
		return len(r.sleeps) < r.maxWait
	}
	r.in.onDamaged = func(rel string) { r.damaged = append(r.damaged, rel) }
	return r
}

// mlhHoldPkg is the hold's package dir for kind (data or obb).
func mlhHoldPkg(dest, kind string) string {
	return filepath.Join(dest, "Android", kind, chooserPkg, odHoldDirName, mlhPkg)
}

// mlhHeld is where rel lands while its app is parked.
func mlhHeld(dest, rel string) string {
	kind, rest, _ := strings.Cut(strings.TrimPrefix(rel, "Android/"), "/")
	return filepath.Join(mlhHoldPkg(dest, kind), strings.TrimPrefix(rest, mlhPkg+"/"))
}

func mlhMkdir(t *testing.T, p string) {
	t.Helper()
	if err := os.MkdirAll(p, 0o770); err != nil {
		t.Fatal(err)
	}
}

// mlhSettled records onSettled.
func mlhSettled(r *mlRun) *[]string {
	var got []string
	inner := r.in.onSettled
	r.in.onSettled = func(rel string, here bool) {
		got = append(got, rel)
		if inner != nil {
			inner(rel, here)
		}
	}
	return &got
}

// mlhTree lists every entry under root, relative, sorted.
func mlhTree(t *testing.T, root string) []string {
	t.Helper()
	var out []string
	filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err == nil && p != root {
			rel, _ := filepath.Rel(root, p)
			out = append(out, filepath.ToSlash(rel))
		}
		return nil
	})
	return out
}

const (
	mlhData = "Android/data/" + mlhPkg + "/files/notes.bin"
	mlhObb  = "Android/obb/" + mlhPkg + "/main.1.obb"
)

// A: the canonical package dir is absent and the hold's is present with the rel's parent. Both rels land in the hold
// with their bytes, mode and mtime and the chooser dir's owner; the roster holds no digest, nothing settles, the rels
// stay pending, the second pass fetches nothing, and media-bg.list names neither.
func TestMediaLanderHold_A_AParkedAppsFileLandsInItsHold(t *testing.T) {
	r := mlhNew(t, mlhData, mlhObb)
	dest := r.in.dest
	mlhMkdir(t, filepath.Join(mlhHoldPkg(dest, "data"), "files"))
	mlhMkdir(t, mlhHoldPkg(dest, "obb"))

	origOwner, origChown := materializeOwnerOf, materializeChown
	t.Cleanup(func() { materializeOwnerOf, materializeChown = origOwner, origChown })
	materializeOwnerOf = func(p string) (int, int, bool) {
		if p == filepath.Join(dest, "Android", "data", chooserPkg) || p == filepath.Join(dest, "Android", "obb", chooserPkg) {
			return 4242, 4243, true
		}
		return origOwner(p)
	}
	chowned := map[string][2]int{}
	materializeChown = func(p string, uid, gid int) error {
		chowned[filepath.Dir(p)] = [2]int{uid, gid}
		return nil
	}

	state := t.TempDir()
	l := newBgLander(state, dest, nil, r.m, &mediaServer{progPath: filepath.Join(state, mediaProgressFile)})
	sleep := r.in.sleep
	r.in = l.wire(r.in)
	r.in.sleep = sleep // no real back-off wait
	settled := mlhSettled(r)
	c := r.land()
	l.finish()

	for _, rel := range []string{mlhData, mlhObb} {
		p := mlhHeld(dest, rel)
		if got := mlRead(t, p); got != mlBody(rel) {
			t.Fatalf("A: the held file holds %q", got)
		}
		st, err := os.Stat(p)
		if err != nil {
			t.Fatal(err)
		}
		if st.Mode().Perm() != 0o640 || !st.ModTime().Equal(mlhMT) {
			t.Fatalf("A: the held file's mode %v mtime %v", st.Mode().Perm(), st.ModTime())
		}
		if got := chowned[filepath.Dir(p)]; got != [2]int{4242, 4243} {
			t.Fatalf("A: the held file's owner is %v, want the chooser dir's 4242:4243", got)
		}
	}
	mlGone(t, filepath.Join(dest, "Android", "data", mlhPkg))
	mlGone(t, filepath.Join(dest, "Android", "obb", mlhPkg))
	mlWant(t, mlRoster(t, r.in.ref), nil, "A: the landed roster after a held landing")
	if len(*settled) != 0 {
		t.Fatalf("A: onSettled ran for a held landing: %v", *settled)
	}
	if c.pending != 2 || c.held != 2 || c.landed != 0 || c.skipped != 0 {
		t.Fatalf("A: counts %+v, want 2 pending and 2 held", c)
	}
	if len(r.fetched) != 2 || len(r.sleeps) != 2 {
		t.Fatalf("A: a second pass fetched a held rel again: fetched %v over %d pass(es)", r.fetched, len(r.sleeps))
	}
	if got := mbrList(state); got != "" {
		t.Fatalf("A: media-bg.list names a held file: %q", got)
	}
	mlNoTemp(t, dest)
}

// B: the canonical package dir is present: the rel lands there exactly as today, even beside a complete hold.
func TestMediaLanderHold_B_AnAppThatIsHereLandsCanonically(t *testing.T) {
	r := mlhNew(t, mlhData)
	dest := r.in.dest
	mlhMkdir(t, filepath.Join(dest, "Android", "data", mlhPkg))
	mlhMkdir(t, filepath.Join(mlhHoldPkg(dest, "data"), "files"))
	c := r.land()
	if got := mlRead(t, r.path(mlhData)); got != mlBody(mlhData) {
		t.Fatalf("B: the canonical file holds %q", got)
	}
	mlGone(t, mlhHeld(dest, mlhData))
	mlWant(t, mlRoster(t, r.in.ref), mlDigests(mlDK, mlhData), "B: the landed roster")
	if c.landed != 1 || c.held != 0 || c.pending != 0 {
		t.Fatalf("B: counts %+v", c)
	}
}

// C: neither package dir is here: the rel stays pending and nothing is created.
func TestMediaLanderHold_C_NoDirStaysPendingAndCreatesNothing(t *testing.T) {
	r := mlhNew(t, mlhData)
	c := r.land()
	if c.pending != 1 || c.held != 0 || c.landed != 0 {
		t.Fatalf("C: counts %+v", c)
	}
	mlWant(t, mlhTree(t, r.in.dest), nil, "C: the media root")
	mlWant(t, mlRoster(t, r.in.ref), nil, "C: the landed roster")
}

// D: the hold's package dir is here but the held rel's parent is not: pending, and no directory is created anywhere.
func TestMediaLanderHold_D_AMissingHeldParentStaysPending(t *testing.T) {
	r := mlhNew(t, mlhData)
	dest := r.in.dest
	mlhMkdir(t, mlhHoldPkg(dest, "data"))
	if _, ok := landerHoldTarget(dest, mlhData); ok {
		t.Fatalf("D: the hold resolves with no parent dir")
	}
	c := r.land()
	if c.pending != 1 || c.held != 0 {
		t.Fatalf("D: counts %+v", c)
	}
	mlWant(t, mlhTree(t, mlhHoldPkg(dest, "data")), nil, "D: the hold's package dir")
	mlGone(t, filepath.Join(dest, "Android", "data", mlhPkg))
	mlWant(t, mlRoster(t, r.in.ref), nil, "D: the landed roster")
}

// D2: the hand-back removes the held parent during the fetch: the held write creates no directory, and the rel stays
// pending.
func TestMediaLanderHold_D2_AParentGoneDuringTheFetchIsNotMadeAgain(t *testing.T) {
	r := mlhNew(t, mlhData)
	dest := r.in.dest
	parent := filepath.Join(mlhHoldPkg(dest, "data"), "files")
	mlhMkdir(t, parent)
	r.maxWait = 1
	r.hook = func(string) ([]byte, error, bool) {
		if err := os.Remove(parent); err != nil {
			t.Fatal(err)
		}
		return nil, nil, false
	}
	c := r.land()
	mlGone(t, parent)
	if c.pending != 1 || c.held != 0 || c.landed != 0 {
		t.Fatalf("D2: counts %+v", c)
	}
	mlWant(t, mlRoster(t, r.in.ref), nil, "D2: the landed roster")
}

// E: a link at the hold's package dir is refused: the resolver says no and nothing lands through it.
func TestMediaLanderHold_E_ALinkAtTheHoldIsRefused(t *testing.T) {
	r := mlhNew(t, mlhData)
	dest := r.in.dest
	elsewhere := t.TempDir()
	mlhMkdir(t, filepath.Join(elsewhere, "files"))
	mlhMkdir(t, filepath.Dir(mlhHoldPkg(dest, "data")))
	if err := os.Symlink(elsewhere, mlhHoldPkg(dest, "data")); err != nil {
		t.Fatal(err)
	}
	if held, ok := landerHoldTarget(dest, mlhData); ok {
		t.Fatalf("E: a link at the hold's package dir resolves to %q", held)
	}
	c := r.land()
	if c.pending != 1 || c.held != 0 {
		t.Fatalf("E: counts %+v", c)
	}
	mlWant(t, mlhTree(t, filepath.Join(elsewhere, "files")), nil, "E: the link's target")
	mlWant(t, mlRoster(t, r.in.ref), nil, "E: the landed roster")
}

// F: a file already at the held path is not fetched, not recorded, not settled, keeps its bytes and stays pending.
func TestMediaLanderHold_F_AFileInTheHoldIsLeftAndNotRecorded(t *testing.T) {
	r := mlhNew(t, mlhData)
	dest := r.in.dest
	mlWrite(t, mlhHeld(dest, mlhData), "the app's own bytes")
	settled := mlhSettled(r)
	c := r.land()
	if got := mlRead(t, mlhHeld(dest, mlhData)); got != "the app's own bytes" {
		t.Fatalf("F: the held file holds %q", got)
	}
	if len(r.fetched) != 0 {
		t.Fatalf("F: fetched %v", r.fetched)
	}
	mlWant(t, mlRoster(t, r.in.ref), nil, "F: the landed roster with a file in the hold")
	if len(*settled) != 0 || c.pending != 1 || c.skipped != 0 {
		t.Fatalf("F: settled %v, counts %+v", *settled, c)
	}
}

// G: the resolver. A parked app's data and obb rels resolve to the hold; the chooser's own rels, a rel outside
// Android/data and Android/obb, a rel with no path under the package and an app that is here never do.
func TestMediaLanderHold_G_TheResolver(t *testing.T) {
	dest := t.TempDir()
	mlhMkdir(t, filepath.Join(mlhHoldPkg(dest, "data"), "files"))
	mlhMkdir(t, mlhHoldPkg(dest, "obb"))
	mlhMkdir(t, filepath.Join(dest, "Android", "data", chooserPkg, odHoldDirName, chooserPkg, "files"))
	mlhMkdir(t, filepath.Join(dest, "Android", "media", chooserPkg, odHoldDirName, mlhPkg))
	for rel, want := range map[string]string{
		mlhData: "Android/data/" + chooserPkg + "/" + odHoldDirName + "/" + mlhPkg + "/files/notes.bin",
		mlhObb:  "Android/obb/" + chooserPkg + "/" + odHoldDirName + "/" + mlhPkg + "/main.1.obb",
	} {
		if got, ok := landerHoldTarget(dest, rel); !ok || got != want {
			t.Fatalf("G: %q resolves to %q, %v; want %q", rel, got, ok, want)
		}
	}
	for _, rel := range []string{
		"Android/data/" + chooserPkg + "/files/a.bin",
		"Android/data/" + chooserPkg + "/" + odHoldDirName + "/" + mlhPkg + "/files/a.bin",
		"Android/media/" + mlhPkg + "/a.bin",
		"DCIM/" + mlhPkg + "/a.jpg",
		"Android/data/" + mlhPkg,
		"Android/data/" + mlhPkg + "/",
		"Android/data/" + mlhPkg + "//files/a.bin",
	} {
		if got, ok := landerHoldTarget(dest, rel); ok {
			t.Fatalf("G: %q resolves to the hold %q", rel, got)
		}
	}
	mlhMkdir(t, filepath.Join(dest, "Android", "data", mlhPkg))
	if got, ok := landerHoldTarget(dest, mlhData); ok {
		t.Fatalf("G: an app that is here resolves to the hold %q", got)
	}
	if !landerHeldRel("Android/obb/"+chooserPkg+"/"+odHoldDirName+"/"+mlhPkg+"/x") || landerHeldRel(mlhData) {
		t.Fatalf("G: landerHeldRel")
	}
}

// H: the hand-back race. After a held landing the hand-back runs (mkdir of the canonical dir, a copy of the hold, the
// hold removed). A copy WITHOUT the file: the next pass lands it at the canonical path and only then records it. A
// copy that carried it: the next pass present-skips it and records it.
func TestMediaLanderHold_H_TheHandBackRace(t *testing.T) {
	for _, carried := range []bool{false, true} {
		t.Run(map[bool]string{false: "lost", true: "carried"}[carried], func(t *testing.T) {
			r := mlhNew(t, mlhData)
			dest := r.in.dest
			hold := mlhHoldPkg(dest, "data")
			mlhMkdir(t, filepath.Join(hold, "files"))
			canon := filepath.Join(dest, "Android", "data", mlhPkg)
			settled := mlhSettled(r)
			var rosterAtHandBack []string
			sleep := r.in.sleep
			r.in.sleep = func(d time.Duration) bool {
				if len(r.sleeps) == 0 {
					rosterAtHandBack = mlRoster(t, r.in.ref)
					if got := mlRead(t, mlhHeld(dest, mlhData)); got != mlBody(mlhData) {
						t.Fatalf("H: the held file holds %q", got)
					}
					mlhMkdir(t, filepath.Join(canon, "files"))
					if carried {
						mlWrite(t, r.path(mlhData), mlBody(mlhData))
					}
					if err := os.RemoveAll(hold); err != nil {
						t.Fatal(err)
					}
				}
				return sleep(d)
			}
			r.maxWait = 4
			c := r.land()
			mlWant(t, rosterAtHandBack, nil, "H: the landed roster before the hand-back")
			if got := mlRead(t, r.path(mlhData)); got != mlBody(mlhData) {
				t.Fatalf("H: the canonical file holds %q", got)
			}
			mlWant(t, mlRoster(t, r.in.ref), mlDigests(mlDK, mlhData), "H: the landed roster after the hand-back")
			mlWant(t, *settled, []string{mlhData}, "H: onSettled")
			wantFetch, wantLanded, wantSkipped := 2, 1, 0
			if carried {
				wantFetch, wantLanded, wantSkipped = 1, 0, 1
			}
			if len(r.fetched) != wantFetch || c.landed != wantLanded || c.skipped != wantSkipped || c.held != 1 || c.pending != 0 {
				t.Fatalf("H: fetched %v, counts %+v", r.fetched, c)
			}
		})
	}
}
