package main

// NWP-20270107-29: a save that runs while Android removes its user keeps the stored copy (seal_user_gone.go).
// NWP-20270108-23: a save counts the files it could not open and says so in one line without a name (TestSealOpenMiss_).

import (
	"bytes"
	"crypto/rand"
	"errors"
	"fmt"
	"io/fs"
	mrand "math/rand"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

// goneTree is one handset, its vault, and what its last landed save holds.
type goneTree struct {
	*handset
	saved map[string][]byte // rel -> bytes
}

func newGoneTree(t *testing.T, name string) *goneTree {
	t.Helper()
	t.Setenv("NOWHERE_SEAL_FULL", "")
	t.Setenv("NOWHERE_SEAL_FORCE", "")
	t.Setenv("NOWHERE_STATE", t.TempDir())
	resetSealCaches()
	prevUnders, prevOpen := mediaUndersFn, sealOpenFile
	t.Cleanup(func() {
		mediaUndersFn, sealOpenFile = prevUnders, prevOpen
		sealChunkDispatchHook, sealAfterWalkHook = nil, nil
		sealKeyGone.Store(false)
		sealOpenMissReset()
		sealRefused, sealRefusedWhy = false, ""
	})
	mediaUndersFn = func(string) (map[string]string, error) { return nil, nil }
	pass := "user gone horse staple " + name
	base := newHTTPStore(t)
	createVault(base, name, pass)
	return &goneTree{handset: newHandset(t, base, name, pass)}
}

func goneFolder(i int) string { return fmt.Sprintf("app%02d", i) }

// fill writes n folders with one file of size random bytes each, and returns what it wrote.
func (g *goneTree) fill(n, size int) map[string][]byte {
	g.t.Helper()
	m := map[string][]byte{}
	for i := 0; i < n; i++ {
		b := make([]byte, size)
		if _, err := rand.Read(b); err != nil {
			g.t.Fatal(err)
		}
		rel := goneFolder(i) + "/data.bin"
		g.put(rel, string(b))
		m[rel] = b
	}
	return m
}

// drop removes the folders from..to-1.
func (g *goneTree) drop(from, to int) {
	for i := from; i < to; i++ {
		if err := os.RemoveAll(filepath.Join(g.work, goneFolder(i))); err != nil {
			g.t.Error(err)
		}
	}
}

// atDispatch runs fn once, when the save dispatches its n-th chunk.
func atDispatch(n int64, fn func()) {
	var seen atomic.Int64
	sealChunkDispatchHook = func() {
		if seen.Add(1) == n {
			fn()
		}
	}
}

// lands saves the tree and wants it stored, as exactly want.
func (g *goneTree) lands(what string, want map[string][]byte) {
	g.t.Helper()
	if msg := g.seal(""); msg != "" {
		g.t.Fatalf("%s: the save did not land: %s (%s)", what, msg, sealRefusedWhy)
	}
	g.saved = want
	g.kept(what)
}

// refuses saves the tree and wants it refused as user-gone, the stored copy whole. It returns the refusal line.
func (g *goneTree) refuses(what string) string {
	g.t.Helper()
	var msg string
	out := captureStdout(g.t, func() { msg = g.seal("") })
	if msg == "" || !sealRefused || sealRefusedWhy != "user-gone" {
		g.t.Errorf("%s: seal=%q sealRefused=%v why=%q, want a user-gone refusal", what, msg, sealRefused, sealRefusedWhy)
	}
	g.kept(what)
	line := ""
	for _, l := range strings.Split(out, "\n") {
		if strings.Contains(l, "SEAL REFUSED") {
			line += l
		}
	}
	if line == "" {
		g.t.Errorf("%s: no SEAL REFUSED line in %q", what, out)
	}
	for _, leak := range []string{"app0", "app1", "app2", "data.bin", g.work} {
		if strings.Contains(line, leak) {
			g.t.Errorf("%s: the refusal line names %q: %q", what, leak, line)
		}
	}
	return line
}

// kept restores the stored head and wants exactly the files of the last landed save.
func (g *goneTree) kept(what string) {
	g.t.Helper()
	_, dst := restoreManifest(g.t, g.base, g.name, g.pass)
	files, same := 0, 0
	filepath.WalkDir(dst, func(p string, d fs.DirEntry, err error) error {
		if err != nil || !d.Type().IsRegular() {
			return err
		}
		files++
		rel, _ := filepath.Rel(dst, p)
		if b, rerr := os.ReadFile(p); rerr == nil && bytes.Equal(b, g.saved[filepath.ToSlash(rel)]) {
			same++
		}
		return nil
	})
	if files != len(g.saved) || same != files {
		g.t.Errorf("%s: %d file(s) kept, %d of them as last saved, want %d", what, files, same, len(g.saved))
	}
}

func TestSealUserGone_Removed(t *testing.T) {
	g := newGoneTree(t, "usergone-removed")
	g.lands("set-up", g.fill(30, 300<<10))
	for _, at := range []int64{1, 12, 24} {
		g.fill(30, 300<<10)
		atDispatch(at, func() { g.drop(0, 30) })
		line := g.refuses(fmt.Sprintf("removed at chunk %d", at))
		sealChunkDispatchHook = nil
		if !strings.Contains(line, "30 of 30") {
			t.Errorf("the line does not count the folders: %q", line)
		}
	}
}

func TestSealUserGone_Part(t *testing.T) {
	g := newGoneTree(t, "usergone-part")
	g.lands("set-up", g.fill(30, 300<<10))
	now := g.fill(30, 300<<10)
	atDispatch(12, func() { g.drop(10, 30) })
	g.refuses("20 of 30 removed")
	sealChunkDispatchHook = nil
	for i := 10; i < 30; i++ {
		delete(now, goneFolder(i)+"/data.bin")
	}
	g.lands("the next save", now)
}

func TestSealUserGone_OneApp(t *testing.T) {
	g := newGoneTree(t, "usergone-oneapp")
	g.lands("set-up", g.fill(30, 300<<10))
	now := g.fill(30, 300<<10)
	atDispatch(1, func() { g.drop(29, 30) })
	delete(now, goneFolder(29)+"/data.bin")
	g.lands("one app uninstalled", now)
}

func TestSealUserGone_NoTree(t *testing.T) {
	g := newGoneTree(t, "usergone-notree")
	g.put("one.txt", "one small file")
	g.lands("set-up", map[string][]byte{"one.txt": []byte("one small file")})
	if err := os.RemoveAll(g.work); err != nil {
		t.Fatal(err)
	}
	g.refuses("the tree is gone")
}

func TestSealUserGone_KeyGone(t *testing.T) {
	for _, c := range []struct {
		name    string
		n, size int
	}{{"small", 30, 4 << 10}, {"large", 12, 1200 << 10}} {
		t.Run(c.name, func(t *testing.T) {
			g := newGoneTree(t, "usergone-key-"+c.name)
			g.lands("set-up", g.fill(c.n, c.size))
			// failOpens answers errno for the opens fails picks (1 is the first) and counts them all.
			var opens, failed atomic.Int64
			failOpens := func(errno syscall.Errno, fails func(i int64) bool) {
				opens.Store(0)
				failed.Store(0)
				sealOpenFile = func(p string) (*os.File, error) {
					if fails(opens.Add(1)) {
						failed.Add(1)
						return nil, &fs.PathError{Op: "open", Path: p, Err: errno}
					}
					return os.Open(p)
				}
			}
			for _, from := range []int{1, c.n / 2, c.n} {
				g.fill(c.n, c.size)
				failOpens(unix.ENOKEY, func(i int64) bool { return i >= int64(from) })
				line := g.refuses(fmt.Sprintf("no key from open %d on", from))
				if want := int64(c.n - from + 1); failed.Load() != want {
					t.Errorf("%d open(s) failed, want %d: the case did not run as written", failed.Load(), want)
				}
				if !strings.Contains(line, "0 of ") {
					t.Errorf("the line does not say that no folder went away: %q", line)
				}
			}
			sealOpenFile = os.Open
			g.lands("the next ordinary save", g.fill(c.n, c.size))

			now := g.fill(c.n, c.size)
			mid := int64(c.n / 2)
			failOpens(unix.ENOENT, func(i int64) bool { return i == mid })
			delete(now, goneFolder(int(mid)-1)+"/data.bin")
			g.lands("one file vanished", now)
		})
	}
}

func TestSealUserGone_AfterWalk(t *testing.T) {
	g := newGoneTree(t, "usergone-afterwalk")
	g.lands("set-up", g.fill(30, 4<<10))
	now := g.fill(30, 4<<10)
	sealAfterWalkHook = func() { g.drop(0, 30) }
	g.lands("removed behind the look", now)
}

func TestSealUserGone_Legacy(t *testing.T) {
	g := newGoneTree(t, "usergone-legacy")
	t.Setenv("NOWHERE_SEAL_FULL", "1")
	g.lands("set-up", g.fill(30, 300<<10))
	g.fill(30, 300<<10)
	atDispatch(3, func() { g.drop(0, 30) })
	g.refuses("a whole-tar save")
}

// An unchanged #media tree ends its save right behind the walk, before the common refusal. A tree that went away
// during that walk must not be answered as "no change". Such a walk dispatches one chunk, the tar footer, once every
// path has been looked at, so the walk's digest is the stored one.
func TestSealUserGone_MediaNoChange(t *testing.T) {
	_, a, h1 := ncSetup(t, "usergone-media")
	t.Cleanup(func() { sealChunkDispatchHook = nil; sealRefused, sealRefusedWhy = false, "" })
	removed := false
	atDispatch(1, func() { removed = os.RemoveAll(a.work) == nil })
	out, msg := a.push(t)
	if !removed {
		t.Fatal("the walk dispatched no chunk, so nothing was removed under it")
	}
	if msg == "" || sealRefusedWhy != "user-gone" || strings.Contains(out, ncNoChangeMark) {
		t.Errorf("seal=%q why=%q, want a user-gone refusal and no no-change line:\n%s", msg, sealRefusedWhy, out)
	}
	if got := a.head("#media"); got != h1 {
		t.Errorf("the stored head moved: %s -> %s", short(h1), short(got))
	}
}

func TestSealUserGone_Rule(t *testing.T) {
	for _, c := range []struct {
		all, gone int
		want      bool
	}{{0, 0, false}, {1, 1, true}, {2, 1, false}, {2, 2, true}, {3, 1, false}, {3, 2, true}} {
		src := t.TempDir()
		if err := os.WriteFile(filepath.Join(src, "a-file"), nil, 0o600); err != nil {
			t.Fatal(err)
		}
		for i := 0; i < c.all; i++ {
			if err := os.Mkdir(filepath.Join(src, goneFolder(i)), 0o700); err != nil {
				t.Fatal(err)
			}
		}
		tops := sealTopFolders(src)
		if len(tops) != c.all {
			t.Fatalf("sealTopFolders = %v, want %d folder(s) and no file", tops, c.all)
		}
		for i := 0; i < c.gone; i++ {
			if err := os.Remove(filepath.Join(src, goneFolder(i))); err != nil {
				t.Fatal(err)
			}
		}
		if gone, user := sealTopsGone(src, tops); gone != c.gone || user != c.want {
			t.Errorf("%d of %d gone: sealTopsGone = (%d, %v), want (%d, %v)", c.gone, c.all, gone, user, c.gone, c.want)
		}
	}
	// ENAMETOOLONG is an error, and not one that says the folder does not exist.
	if gone, user := sealTopsGone(t.TempDir(), []string{strings.Repeat("n", 300)}); gone != 0 || user {
		t.Errorf("a look that failed with another error: sealTopsGone = (%d, %v), want (0, false)", gone, user)
	}
	if tops := sealTopFolders(filepath.Join(t.TempDir(), "none")); tops != nil {
		t.Errorf("sealTopFolders of a missing tree = %v, want none", tops)
	}
}

func TestSealUserGone_ReasonIsRetry(t *testing.T) {
	if refusalReasonFinal("user-gone") {
		t.Error("user-gone is classed FINAL, but the next save reads its folder list anew and can land")
	}
}

// failRels makes every sealOpenFile of a rel in bad, under the tree work, answer its error. from is the first open of a
// rel that fails (1: every one). It returns how many opens of a rel failed.
func failRels(work string, from int, bad map[string]error) func(rel string) int {
	var mu sync.Mutex
	opens, failed := map[string]int{}, map[string]int{}
	sealOpenFile = func(p string) (*os.File, error) {
		rel, _ := filepath.Rel(work, p)
		rel = filepath.ToSlash(rel)
		if err := bad[rel]; err != nil {
			mu.Lock()
			defer mu.Unlock()
			if opens[rel]++; opens[rel] >= from {
				failed[rel]++
				return nil, &fs.PathError{Op: "open", Path: p, Err: err}
			}
		}
		return os.Open(p)
	}
	return func(rel string) int {
		mu.Lock()
		defer mu.Unlock()
		return failed[rel]
	}
}

// openMissLines returns the lines of out about files that could not be opened. None may stand before the summary.
func openMissLines(t *testing.T, out string) []string {
	t.Helper()
	var got []string
	summary := false
	for _, l := range strings.Split(out, "\n") {
		summary = summary || strings.HasPrefix(l, "push: profile ") && strings.Contains(l, " net-skipped, ")
		summary = summary || strings.HasPrefix(l, "converge on: retry scope ") // the summary of a push whose retry ran
		if strings.Contains(l, "could not be opened") {
			got = append(got, l)
			if !summary {
				t.Errorf("the line stands before the summary: %q", l)
			}
		}
	}
	return got
}

// wantOpenMiss wants exactly the line want in out, or no line when want is "".
func wantOpenMiss(t *testing.T, what, out, want string) {
	t.Helper()
	got := openMissLines(t, out)
	if want == "" && len(got) == 0 || want != "" && len(got) == 1 && got[0] == want {
		return
	}
	t.Errorf("%s: open-miss line(s) %q, want %q", what, got, want)
}

// says saves the scope, wants it published and wants its open-miss line to be want.
func (g *goneTree) says(what, scope, want string) {
	g.t.Helper()
	before := g.head(scope)
	var msg string
	out := captureStdout(g.t, func() { msg = g.seal(scope) })
	if msg != "" || g.head(scope) == before {
		g.t.Fatalf("%s: the save did not land: %q (%s)", what, msg, sealRefusedWhy)
	}
	wantOpenMiss(g.t, what, out, want)
}

// smallMisses saves 30 small files of which two answer EACCES and one EIO.
func (g *goneTree) smallMisses() {
	g.t.Helper()
	g.lands("set-up", g.fill(30, 4<<10))
	now := g.fill(30, 4<<10)
	bad := map[string]error{goneFolder(3) + "/data.bin": unix.EACCES, goneFolder(9) + "/data.bin": unix.EIO, goneFolder(20) + "/data.bin": unix.EACCES}
	failed := failRels(g.work, 1, bad)
	g.says("three small files", "", "[seal] 3 file(s) could not be opened and are not in this save (EACCES 2, EIO 1)")
	for rel := range bad {
		if failed(rel) != 1 {
			g.t.Errorf("%d open(s) of a file failed, want 1: the case did not run as written", failed(rel))
		}
		delete(now, rel)
	}
	g.saved = now
	g.kept("three small files")
}

func TestSealOpenMiss_Small(t *testing.T) {
	newGoneTree(t, "openmiss-small").smallMisses()
}

func TestSealOpenMiss_Full(t *testing.T) {
	g := newGoneTree(t, "openmiss-full")
	t.Setenv("NOWHERE_SEAL_FULL", "1")
	g.smallMisses()
}

// The walk prints "keeping the stored essential span" for a large file in every scope, but the vault carries no span.
func TestSealOpenMiss_Large(t *testing.T) {
	g := newGoneTree(t, "openmiss-large")
	g.lands("set-up", g.fill(6, 1200<<10))
	now := g.fill(6, 1200<<10)
	rel := goneFolder(2) + "/data.bin"
	failRels(g.work, 1, map[string]error{rel: unix.EACCES})
	stderr := captureStderr(t, func() {
		g.says("one large file", "", "[seal] 1 file(s) could not be opened and are not in this save (EACCES 1)")
	})
	if !strings.Contains(stderr, "keeping the stored essential span") {
		t.Errorf("the walk did not print its keeping line, so the case did not run as written: %q", stderr)
	}
	delete(now, rel)
	g.saved = now
	g.kept("one large file")
}

func TestSealOpenMiss_Once(t *testing.T) {
	g := newGoneTree(t, "openmiss-once")
	t.Setenv("NOWHERE_SEAL_FILE_THRESHOLD", fmt.Sprint(32<<20)) // so a file over groupedReadMax joins a group
	g.lands("set-up", g.fill(6, 4<<10))
	now := g.fill(6, 4<<10)

	// The first open is read well, the file then grows past groupedReadMax, and the open of the per-file writer fails.
	grown := goneFolder(1) + "/data.bin"
	prev := sealAfterGroupedRead
	t.Cleanup(func() { sealAfterGroupedRead = prev })
	var once sync.Once
	sealAfterGroupedRead = func(p string) {
		if strings.HasSuffix(filepath.ToSlash(p), "/"+grown) {
			once.Do(func() {
				if err := os.Truncate(p, groupedReadMax+4096); err != nil {
					t.Error(err)
				}
			})
		}
	}
	failed := failRels(g.work, 2, map[string]error{grown: unix.EACCES})
	g.says("a grouped file whose second open fails", "", "[seal] 1 file(s) could not be opened and are not in this save (EACCES 1)")
	if failed(grown) != 1 {
		t.Errorf("%d open(s) of the grown file failed, want 1", failed(grown))
	}
	delete(now, grown)
	g.saved = now
	g.kept("a grouped file whose second open fails")

	// A file over groupedReadMax from the start goes through fallback.
	now = g.fill(6, 4<<10)
	big := goneFolder(4) + "/data.bin"
	g.put(big, strings.Repeat("b", groupedReadMax+4096))
	failed = failRels(g.work, 1, map[string]error{big: unix.EIO})
	g.says("a file through fallback", "", "[seal] 1 file(s) could not be opened and are not in this save (EIO 1)")
	if failed(big) != 1 {
		t.Errorf("%d open(s) of the big file failed, want 1", failed(big))
	}
	delete(now, big)
	g.saved = now
	g.kept("a file through fallback")

	// No path of a real save notes one rel twice, so the rule is asked directly.
	sealOpenMissReset()
	noteSealOpenErr("one/file", unix.EACCES)
	noteSealOpenErr("one/file", unix.EACCES)
	want := "[seal] 1 file(s) could not be opened and are not in this save (EACCES 1)\n"
	if got := sealOpenMissLine(func(string) bool { return false }, nil); got != want {
		t.Errorf("one rel noted twice: %q, want %q", got, want)
	}
}

func TestSealOpenMiss_Gone(t *testing.T) {
	g := newGoneTree(t, "openmiss-gone")
	g.lands("set-up", g.fill(6, 4<<10))
	now := g.fill(6, 4<<10)
	rel := goneFolder(2) + "/data.bin"
	failed := failRels(g.work, 1, map[string]error{rel: unix.ENOENT})
	g.says("one file vanished", "", "")
	if failed(rel) != 1 {
		t.Errorf("%d open(s) failed, want 1", failed(rel))
	}
	delete(now, rel)
	g.saved = now
	g.kept("one file vanished")
}

func TestSealOpenMiss_Key(t *testing.T) {
	g := newGoneTree(t, "openmiss-key")
	g.lands("set-up", g.fill(6, 4<<10))
	g.fill(6, 4<<10)
	failRels(g.work, 1, map[string]error{goneFolder(1) + "/data.bin": unix.EACCES, goneFolder(2) + "/data.bin": unix.ENOKEY})
	var msg string
	out := captureStdout(t, func() { msg = g.seal("") })
	if msg == "" || sealRefusedWhy != "user-gone" {
		t.Errorf("seal=%q why=%q, want a user-gone refusal", msg, sealRefusedWhy)
	}
	wantOpenMiss(t, "the key is gone", out, "")
	g.kept("the key is gone")
}

// keptTree is a #media scope this session restored, with the photos a.jpg and b.jpg in the stored head.
func keptTree(t *testing.T, name string) *goneTree {
	t.Helper()
	g := newGoneTree(t, name)
	essentialMediaEnv(t)
	g.put("DCIM/a.jpg", "the first photo")
	g.put("DCIM/b.jpg", "the second photo")
	if msg := g.seal("#media"); msg != "" {
		t.Fatalf("set-up: %s", msg)
	}
	g.as(func() { loginArrived(profileRefV2(name+"#media", g.pass), g.head("#media")) })
	return g
}

func TestSealOpenMiss_Kept(t *testing.T) {
	const name = "openmiss-kept"
	g := keptTree(t, name)
	restored := func(rel string) string {
		m, dst := restoreManifest(t, g.base, name+"#media", g.pass)
		b, _ := os.ReadFile(filepath.Join(dst, filepath.FromSlash(rel)))
		if _, ok := m.Ess[rel]; ok != (len(b) > 0) {
			t.Errorf("%s: named %v, restored %q", rel, ok, b)
		}
		return string(b)
	}
	g.put("DCIM/c.jpg", "a third photo") // so that the save has something to publish
	failRels(g.work, 1, map[string]error{"DCIM/b.jpg": unix.EACCES})
	g.says("one kept", "#media", "[seal] 1 file(s) could not be opened; kept from the last save (EACCES 1)")
	if got := restored("DCIM/b.jpg"); got != "the second photo" {
		t.Errorf("the kept photo restores as %q", got)
	}

	g.put("DCIM/d.jpg", "a new photo no save has read")
	g.put("DCIM/e.jpg", "a fifth photo")
	failRels(g.work, 1, map[string]error{"DCIM/b.jpg": unix.EACCES, "DCIM/d.jpg": unix.EIO})
	g.says("one kept, one missing", "#media", "[seal] 1 file(s) could not be opened and are not in this save (EIO 1); 1 more kept from the last save (EACCES 1)")
	if b, d := restored("DCIM/b.jpg"), restored("DCIM/d.jpg"); b != "the second photo" || d != "" {
		t.Errorf("restored b=%q d=%q, want the stored photo and no file", b, d)
	}
}

// openMissAppsRace is an #apps save of phone A whose head moved to phone B's before the PUT, so the retry lands. B
// updated com.a.x, and A cannot open the split APK of that app; bad adds more files that A cannot open. It returns A and
// the log of its save.
func openMissAppsRace(t *testing.T, name string, bad map[string]error) (*cvPhone, string) {
	t.Helper()
	crNoSleep(t)
	t.Cleanup(func() { sealOpenFile = os.Open; sealOpenMissReset(); convergeAfterPlanHook = nil })
	ps, st := cvWorldFrom(t, name, "1", 2, cvSeed(t, name), "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	a.write("#apps", appManifestRel, "com.a.x\t1\t0\tauto\tbase.apk\ncom.b.y\t1\t0\tauto\tbase.apk\n")
	a.change("com.a.x", "seed", "#apps")
	a.change("com.b.y", "seed", "#apps")
	a.write("#apps", "com.a.x/split.apk", "the stored split")
	a.save("x0", "#apps")
	a.login("#apps")
	b.login("#apps")
	var key string
	a.do(func() { key = strings.TrimPrefix(headKey(a.base, a.name+"#apps", a.pass), "ref/") })
	setHead := func(v string) {
		st.mu.Lock()
		st.refs[key] = v
		st.mu.Unlock()
	}
	h0 := a.headOf("#apps")
	b.change("com.a.x", "B", "#apps")
	if rf, l := b.sealIn("r1", "#apps"); rf != "" {
		t.Fatalf("B's #apps: %s\n%s", rf, l)
	}
	hb := b.headOf("#apps")
	setHead(h0)
	a.change("com.b.y", "A", "#apps")
	a.write("#apps", "com.a.x/split.apk", "a split no save can read")
	for rel := range bad {
		a.write("#apps", rel, "a new file no save can read")
	}
	if rf, l := a.sealIn("r2", ""); rf != "" {
		t.Fatalf("A's vault: %s\n%s", rf, l)
	}
	fails := map[string]error{"com.a.x/split.apk": unix.EACCES}
	for rel, err := range bad {
		fails[rel] = err
	}
	failed := failRels(a.dirs["#apps"], 1, fails)
	var once sync.Once
	convergeAfterPlanHook = func() { once.Do(func() { setHead(hb) }) }
	rf, l := a.sealIn("r2", "#apps")
	if rf != "" || !strings.Contains(l, "retry scope apps attempts=1 landed flipped=1") {
		t.Fatalf("A's #apps retry did not land: %q\n%s", rf, l)
	}
	for rel := range fails {
		if failed(rel) != 1 {
			t.Fatalf("%d open(s) of %s failed, want 1: the case did not run as written", failed(rel), rel)
		}
	}
	cvWant(t, a, "#apps", "com.a.x", "B #apps")
	cvWant(t, a, "#apps", "com.b.y", "A #apps")
	if got := a.stored("#apps", "com.a.x/split.apk"); got != "the stored split" {
		t.Errorf("the split APK restores as %q, want the stored bytes", got)
	}
	return a, l
}

// A converge retry that lands replaces the manifest: the line is judged by the head it published (RF-001).
func TestSealOpenMiss_Retry(t *testing.T) {
	t.Run("kept", func(t *testing.T) {
		_, l := openMissAppsRace(t, "openmiss-retry", nil)
		wantOpenMiss(t, "a split the other phone's head holds", l, "[seal] 1 file(s) could not be opened; kept from the last save (EACCES 1)")
	})
	t.Run("kept and missing", func(t *testing.T) {
		const rel = "com.b.y/new.apk"
		a, l := openMissAppsRace(t, "openmiss-retry-both", map[string]error{rel: unix.EIO})
		wantOpenMiss(t, "and a new file of this phone's app", l, "[seal] 1 file(s) could not be opened and are not in this save (EIO 1); 1 more kept from the last save (EACCES 1)")
		if got := a.stored("#apps", rel); got != "" {
			t.Errorf("the file counted as missing restores as %q", got)
		}
	})
}

// The vault's manifest names packages, not files: a file of a package the retry took from the other phone is kept only
// when that phone's copy holds the file, and missing only when the whole copy was read without it.
func TestSealOpenMiss_VaultRetry(t *testing.T) {
	const (
		kept      = "[seal] 1 file(s) could not be opened; kept from the last save (EACCES 1)"
		missing   = "[seal] 1 file(s) could not be opened and are not in this save (EACCES 1)"
		unchecked = "[seal] 1 file(s) could not be opened; the check of the stored copy did not finish (EACCES 1)"
		newRel    = "com.a.x/files/new" // only A has it
	)
	old := cvRel("", "com.a.x")
	oldBad, newBad := map[string]error{old: unix.EACCES}, map[string]error{newRel: unix.EACCES}
	wait := sealOpenMissWait
	for _, c := range []struct {
		name   string
		shared bool // B changed com.a.x too, so the retry takes B's copy of it
		bad    map[string]error
		big    int           // bytes of a file of B's com.a.x that stands before every other one in the archive
		wait   time.Duration // sealOpenMissWait
		lost   bool          // a stored chunk of B's com.a.x cannot be read while A saves
		want   string
		stored string // com.a.x's old file in the landed head
	}{
		{"both phones have the file", true, oldBad, 0, wait, false, kept, "B1 "},
		{"a new file of this phone", true, newBad, 0, wait, false, missing, "B1 "},
		{"one of each", true, map[string]error{old: unix.EACCES, newRel: unix.EIO}, 0, wait, false,
			"[seal] 1 file(s) could not be opened and are not in this save (EIO 1); 1 more kept from the last save (EACCES 1)", "B1 "},
		{"behind a large file", true, oldBad, 40 << 20, wait, false, kept, "B1 "},
		{"a new file behind a large file", true, newBad, 40 << 20, wait, false, missing, "B1 "},
		{"no time to look", true, oldBad, 0, 0, false, unchecked, "B1 "},
		{"no time to look for a new file", true, newBad, 0, 0, false, unchecked, "B1 "},
		{"a chunk that cannot be read", true, oldBad, 0, wait, true, unchecked, "B1 "},
		{"this phone's own package", false, oldBad, 0, wait, false, missing, ""},
	} {
		t.Run(c.name, func(t *testing.T) {
			t.Cleanup(func() { sealOpenFile = os.Open; sealOpenMissReset(); sealOpenMissWait = wait })
			sealOpenMissWait = c.wait
			r := crSetup(t, "openmiss-retryvault-"+strings.ReplaceAll(c.name, " ", "-"), "1", c.shared)
			if c.big > 0 {
				b := make([]byte, c.big)
				mrand.New(mrand.NewSource(1)).Read(b)
				r.set(r.hb)
				r.b.write("", "com.a.x/files/a", string(b))
				if rf, l := r.b.sealIn("r1", ""); rf != "" {
					t.Fatalf("B's large file: %s\n%s", rf, l)
				}
				r.hb = r.b.headOf("")
				r.set(r.h0)
			}
			if c.bad[newRel] != nil {
				r.a.write("", newRel, "a new file no save can read")
			}
			lost := map[string][]byte{}
			if c.lost {
				r.set(r.hb)
				var m chunkManifest
				r.b.do(func() { m, _ = restoreManifest(t, r.b.base, r.b.name, r.b.pass) })
				r.set(r.h0)
				chunks, _, ok := pkgSpanChunks(m, "com.a.x")
				if !ok {
					t.Fatal("B's head has no span for com.a.x")
				}
				r.st.mu.Lock()
				for _, h := range chunks {
					lost[h] = r.st.blobs[h]
					delete(r.st.blobs, h)
				}
				r.st.mu.Unlock()
			}
			failed := failRels(r.a.dirs[""], 1, c.bad)
			rf, l := r.sealLosing(t, "r2")
			r.st.mu.Lock()
			for h, b := range lost {
				r.st.blobs[h] = b
			}
			r.st.mu.Unlock()
			if rf != "" || !strings.Contains(l, "retry scope vault attempts=1 landed") {
				t.Fatalf("refused %q: the case did not run as written\n%s", rf, l)
			}
			for rel := range c.bad {
				if failed(rel) != 1 {
					t.Fatalf("%d open(s) of %s failed, want 1: the case did not run as written\n%s", failed(rel), rel, l)
				}
			}
			wantOpenMiss(t, "a vault retry", l, c.want)
			cvWant(t, r.a, "", "com.a.x", c.stored)
			cvWant(t, r.a, "", "com.b.y", "B1 ")
			if got := r.a.stored("", newRel); got != "" {
				t.Errorf("this phone's unreadable new file restores as %q", got)
			}
			if got := r.a.stored("", "com.a.x/files/a"); len(got) != c.big {
				t.Errorf("the large file restores with %d bytes, want %d", len(got), c.big)
			}
		})
	}
}

// Every form of the line, with all three figures and with two of them.
func TestSealOpenMiss_Forms(t *testing.T) {
	t.Cleanup(sealOpenMissReset)
	all := map[string]error{"m1": unix.EIO, "m2": unix.EACCES, "k": unix.EACCES, "u": errors.New("odd")}
	for want, rels := range map[string][]string{
		"[seal] 2 file(s) could not be opened and are not in this save (EACCES 1, EIO 1); 1 more kept from the last save (EACCES 1); 1 more with an unfinished check of the stored copy (error 1)\n": {"m1", "m2", "k", "u"},
		"[seal] 1 file(s) could not be opened and are not in this save (EIO 1); 1 more with an unfinished check of the stored copy (error 1)\n":                                                      {"m1", "u"},
		"[seal] 1 file(s) could not be opened; kept from the last save (EACCES 1); 1 more with an unfinished check of the stored copy (error 1)\n":                                                   {"k", "u"},
		"": nil,
	} {
		sealOpenMissReset()
		for _, rel := range rels {
			noteSealOpenErr(rel, all[rel])
		}
		if got := sealOpenMissLine(func(rel string) bool { return rel == "k" }, map[string]bool{"u": true, "k": true}); got != want {
			t.Errorf("%v: %q, want %q", rels, got, want)
		}
	}
}

func TestSealOpenMiss_Reset(t *testing.T) {
	g := newGoneTree(t, "openmiss-reset")
	g.fill(6, 4<<10)
	failRels(g.work, 1, map[string]error{goneFolder(2) + "/data.bin": unix.EACCES})
	g.says("the save with a miss", "", "[seal] 1 file(s) could not be opened and are not in this save (EACCES 1)")
	sealOpenFile = os.Open
	g.saved = g.fill(6, 4<<10)
	g.says("the next save", "", "")
	g.kept("the next save")
}

func TestSealOpenMiss_Quiet(t *testing.T) {
	t.Run("stopped in the walk", func(t *testing.T) {
		g := newGoneTree(t, "openmiss-stop")
		sealStopSetup(t, true)
		g.lands("set-up", g.fill(12, 300<<10))
		g.fill(12, 300<<10)
		rel := goneFolder(0) + "/data.bin"
		failed := failRels(g.work, 1, map[string]error{rel: unix.EACCES})
		atDispatch(6, func() { raiseSealStop(t, g.state) })
		var msg string
		out := captureStdout(t, func() { msg = g.seal("") })
		if !sealStopped.Load() || failed(rel) != 1 {
			t.Fatalf("stopped=%v failed=%d seal=%q: the case did not run as written", sealStopped.Load(), failed(rel), msg)
		}
		wantOpenMiss(t, "a stopped save", out, "")
		sealChunkDispatchHook = nil
		g.kept("a stopped save")
	})

	// The next three end at the flush, when the line is ready and the summary is set.
	flushCase := func(t *testing.T, name string, arm func(f *raFront, objs map[string][]byte, mu *sync.Mutex, name, pass string)) (out string, panicked any) {
		f, objs, mu := raFlushEnv(t)
		pass := "open miss at the flush " + name
		src, h1 := raFirstSeal(t, objs, mu, name, pass)
		raWrite(t, src, "a second payload")
		if err := os.WriteFile(filepath.Join(src, "closed.txt"), []byte("no save can read this"), 0o600); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { sealOpenFile = os.Open; sealOpenMissReset(); capStorePutHook = nil })
		failed := failRels(src, 1, map[string]error{"closed.txt": unix.EACCES})
		arm(f, objs, mu, name, pass)
		out, panicked = raSeal(t, name, pass, src)
		if failed("closed.txt") != 1 || sealOpenMissLine(func(string) bool { return false }, nil) == "" {
			t.Fatalf("no miss was noted, the case did not run as written:\n%s", out)
		}
		if got := raStored(objs, mu, raHeadKey(name, pass)); got != h1 && got != strings.Repeat("cd", 32) {
			t.Fatalf("the save published its head %s:\n%s", short(got), out)
		}
		return out, panicked
	}
	t.Run("refused at the flush", func(t *testing.T) {
		out, _ := flushCase(t, "openmiss-stale", func(_ *raFront, objs map[string][]byte, mu *sync.Mutex, name, pass string) {
			moveHeadAtFlush(objs, mu, name, pass)
		})
		if !sealStaleHit || !strings.Contains(out, " net-skipped, ") {
			t.Fatalf("stale=%v, want a stale refusal behind a summary:\n%s", sealStaleHit, out)
		}
		wantOpenMiss(t, "a refused save", out, "")
	})
	t.Run("stopped at the flush", func(t *testing.T) {
		sealStopSetup(t, true)
		out, _ := flushCase(t, "openmiss-stopflush", func(*raFront, map[string][]byte, *sync.Mutex, string, string) {
			var once sync.Once
			capStorePutHook = func(string, []byte) error {
				once.Do(func() { raiseSealStop(t, os.Getenv("NOWHERE_STATE")) })
				return nil
			}
		})
		if !sealStopped.Load() {
			t.Fatalf("the save was not stopped:\n%s", out)
		}
		wantOpenMiss(t, "a save stopped at the flush", out, "")
	})
	t.Run("failed at the flush", func(t *testing.T) {
		out, panicked := flushCase(t, "openmiss-failflush", func(f *raFront, _ map[string][]byte, _ *sync.Mutex, _, _ string) {
			f.set(func(string) int { return raResetBefore })
		})
		if panicked == nil {
			t.Fatalf("the upload did not fail:\n%s", out)
		}
		wantOpenMiss(t, "a save whose upload failed", out, "")
	})
}

// Every form of the line, with names that must not show: a package, a folder, a file and the profile.
func TestSealOpenMiss_Names(t *testing.T) {
	marks := []string{"org.marker.pkg", "markerdir", "markerfile", "openmiss-names", "DCIM", ".jpg", ".txt"}
	check := func(what, out string) {
		t.Helper()
		lines := openMissLines(t, out)
		if len(lines) != 1 {
			t.Fatalf("%s: %d line(s), want 1:\n%s", what, len(lines), out)
		}
		for _, m := range marks {
			if strings.Contains(lines[0], m) {
				t.Errorf("%s: the line names %q: %q", what, m, lines[0])
			}
		}
	}
	const secret = "org.marker.pkg/markerdir/markerfile.txt"
	g := newGoneTree(t, "openmiss-names")
	g.fill(6, 4<<10)
	g.put(secret, "one private file")
	// An error with no errno holds the path: it is counted as "error", never quoted.
	failRels(g.work, 1, map[string]error{secret: errors.New("cannot open " + secret)})
	out := captureStdout(t, func() { g.seal("") })
	check("missing", out)
	wantOpenMiss(t, "missing", out, "[seal] 1 file(s) could not be opened and are not in this save (error 1)")

	k := keptTree(t, "openmiss-names-kept")
	k.put("DCIM/c.jpg", "a third photo")
	failRels(k.work, 1, map[string]error{"DCIM/b.jpg": unix.EACCES})
	check("kept", captureStdout(t, func() { k.seal("#media") }))
	k.put("DCIM/markerdir/markerfile.jpg", "a new photo")
	k.put("DCIM/e.jpg", "a fifth photo")
	failRels(k.work, 1, map[string]error{"DCIM/b.jpg": unix.EACCES, "DCIM/markerdir/markerfile.jpg": unix.EACCES})
	check("both", captureStdout(t, func() { k.seal("#media") }))
}
