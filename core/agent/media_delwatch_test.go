package main

// NWP-20270101-01: the Q013 delete-watch measurement (media_delwatch.go). Real inotify on a temp tree where the kernel
// event is the point; hand-built buffers into onEvents where it is not. test-media-delwatch.sh runs these plain and
// with --mutate.

import (
	"encoding/binary"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

// delWatchSeams saves and restores every seam, and captures the printed lines.
func delWatchSeams(t *testing.T) func() []string {
	t.Helper()
	add, max, every, pair, print := delWatchAdd, delWatchMaxDirs, delWatchEvery, delWatchPair, delWatchPrint
	var mu sync.Mutex
	var lines []string
	delWatchPrint = func(line string) {
		mu.Lock()
		lines = append(lines, line)
		mu.Unlock()
	}
	t.Cleanup(func() {
		delWatchAdd, delWatchMaxDirs, delWatchEvery, delWatchPair, delWatchPrint = add, max, every, pair, print
	})
	t.Setenv(delWatchFlag, delWatchOn)
	return func() []string {
		mu.Lock()
		defer mu.Unlock()
		return append([]string(nil), lines...)
	}
}

// delWatchStart starts a watch on root and fails the test when there is none.
func delWatchStart(t *testing.T, root string) *mediaDelWatch {
	t.Helper()
	w := startMediaDelWatch(root)
	if w == nil {
		t.Fatal("startMediaDelWatch returned nil with NOWHERE_MEDIA_DELWATCH=measure")
	}
	t.Cleanup(w.Stop)
	return w
}

// delWatchWait polls the counts until ok holds or five seconds pass.
func delWatchWait(t *testing.T, w *mediaDelWatch, what string, ok func(delWatchCounts) bool) delWatchCounts {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		c := w.counts()
		if ok(c) {
			return c
		}
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s; counts %+v", what, c)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func delWatchMkdirs(t *testing.T, dirs ...string) {
	t.Helper()
	for _, d := range dirs {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
}

func delWatchTouch(t *testing.T, files ...string) {
	t.Helper()
	for _, f := range files {
		if err := os.WriteFile(f, []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
}

// delWatchRecord builds one inotify record as the kernel lays it out (name NUL-padded to 16 bytes).
func delWatchRecord(wd int32, mask, cookie uint32, name string) []byte {
	n := 0
	if name != "" {
		n = (len(name)/16 + 1) * 16
	}
	b := make([]byte, unix.SizeofInotifyEvent+n)
	binary.NativeEndian.PutUint32(b[0:], uint32(wd))
	binary.NativeEndian.PutUint32(b[4:], mask)
	binary.NativeEndian.PutUint32(b[8:], cookie)
	binary.NativeEndian.PutUint32(b[12:], uint32(n))
	copy(b[unix.SizeofInotifyEvent:], name)
	return b
}

// D1: off unless the exact value measure; Stop on nil is safe.
func TestMediaDelWatchOffUnlessMeasure(t *testing.T) {
	delWatchSeams(t)
	root := t.TempDir()
	for _, v := range []string{"", "1", "on", "MEASURE", "measure ", " measure"} {
		t.Setenv(delWatchFlag, v)
		if w := startMediaDelWatch(root); w != nil {
			w.Stop()
			t.Errorf("NOWHERE_MEDIA_DELWATCH=%q started a watch", v)
		}
	}
	os.Unsetenv(delWatchFlag)
	if w := startMediaDelWatch(root); w != nil {
		w.Stop()
		t.Error("an unset NOWHERE_MEDIA_DELWATCH started a watch")
	}
	var w *mediaDelWatch
	w.Stop()
}

// D2: removing a file counts del=1, own=0.
func TestMediaDelWatchFileDeletion(t *testing.T) {
	delWatchSeams(t)
	root := t.TempDir()
	delWatchMkdirs(t, filepath.Join(root, "a"))
	f := filepath.Join(root, "a", "p.jpg")
	delWatchTouch(t, f)
	w := delWatchStart(t, root)
	if err := os.Remove(f); err != nil {
		t.Fatal(err)
	}
	c := delWatchWait(t, w, "del=1", func(c delWatchCounts) bool { return c.del >= 1 })
	if c.del != 1 || c.own != 0 || c.deldir != 0 {
		t.Fatalf("one file removed: want del=1 own=0 deldir=0, got %+v", c)
	}
}

// D3: Nowhere's own four temporaries count in own, never in del.
func TestMediaDelWatchOwnTemps(t *testing.T) {
	delWatchSeams(t)
	root := t.TempDir()
	d := filepath.Join(root, "DCIM")
	delWatchMkdirs(t, d)
	names := []string{".nwsync-x", ".nowhere-delete-y", ".nwseed-z", ".a.nowhere-heal"}
	for _, n := range names {
		delWatchTouch(t, filepath.Join(d, n))
	}
	w := delWatchStart(t, root)
	for _, n := range names {
		if err := os.Remove(filepath.Join(d, n)); err != nil {
			t.Fatal(err)
		}
	}
	c := delWatchWait(t, w, "four deletions", func(c delWatchCounts) bool { return c.own+c.del >= 4 })
	if c.own != 4 || c.del != 0 {
		t.Fatalf("four own temps removed: want own=4 del=0, got %+v", c)
	}
}

// D4: a rename inside the tree counts nothing; a move out of the tree is mvout=1.
func TestMediaDelWatchMoves(t *testing.T) {
	delWatchSeams(t)
	delWatchPair = time.Second // a busy machine can stop the renaming thread between the two halves
	root, out := t.TempDir(), t.TempDir()
	delWatchMkdirs(t, filepath.Join(root, "a"), filepath.Join(root, "b"))
	in1, in2 := filepath.Join(root, "a", "x.jpg"), filepath.Join(root, "a", "z.jpg")
	sentinel := filepath.Join(root, "b", "s.jpg")
	delWatchTouch(t, in1, in2, sentinel)
	w := delWatchStart(t, root)
	if err := os.Rename(in1, filepath.Join(root, "b", "y.jpg")); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(in2, filepath.Join(out, "z.jpg")); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(sentinel); err != nil {
		t.Fatal(err)
	}
	c := delWatchWait(t, w, "the sentinel's deletion", func(c delWatchCounts) bool { return c.del >= 1 })
	if c.mvout != 1 || c.mvin != 0 || c.del != 1 || c.own != 0 {
		t.Fatalf("one rename inside, one move out: want mvout=1 mvin=0 del=1, got %+v", c)
	}

	// The same pairing, decoded without a kernel: a paired move counts nothing, unpaired halves count once each.
	h := newMediaDelWatch(-1)
	h.wds[1], h.wds[2] = "r/a", "r/b"
	var buf []byte
	buf = append(buf, delWatchRecord(1, unix.IN_MOVED_FROM, 7, "x.jpg")...)
	buf = append(buf, delWatchRecord(2, unix.IN_MOVED_TO, 7, "y.jpg")...)
	h.onEvents(buf)
	if c := h.counts(); c.mvout != 0 || c.mvin != 0 {
		t.Fatalf("a paired move: want mvout=0 mvin=0, got %+v", c)
	}
	h.onEvents(append(delWatchRecord(1, unix.IN_MOVED_FROM, 8, "o.jpg"), delWatchRecord(2, unix.IN_MOVED_TO, 9, "i.jpg")...))
	if c := h.counts(); c.mvout != 1 || c.mvin != 1 {
		t.Fatalf("two unpaired halves: want mvout=1 mvin=1, got %+v", c)
	}
}

// A read that ends between the two halves of a move waits for the second one; a half that stays alone is still counted.
// A pipe gives the two reads, whatever the machine is doing.
func TestMediaDelWatchMoveOverTwoReads(t *testing.T) {
	delWatchSeams(t)
	var p [2]int
	if err := unix.Pipe2(p[:], unix.O_CLOEXEC|unix.O_NONBLOCK); err != nil {
		t.Fatal(err)
	}
	defer unix.Close(p[0])
	defer unix.Close(p[1])
	h := newMediaDelWatch(p[0])
	h.wds[1], h.wds[2] = "r/a", "r/b"
	put := func(rec []byte) {
		if n, err := unix.Write(p[1], rec); n != len(rec) || err != nil {
			t.Errorf("fixture: wrote %d of %d (%v)", n, len(rec), err)
		}
	}
	buf := make([]byte, 64<<10)

	delWatchPair = 30 * time.Second
	put(delWatchRecord(1, unix.IN_MOVED_FROM, 7, "x.jpg"))
	late := time.AfterFunc(20*time.Millisecond, func() { put(delWatchRecord(2, unix.IN_MOVED_TO, 7, "y.jpg")) })
	defer late.Stop()
	n, err := h.fill(buf)
	if err != nil {
		t.Fatal(err)
	}
	h.onEvents(buf[:n])
	if c := h.counts(); c.mvout != 0 || c.mvin != 0 {
		t.Fatalf("a move over two reads: want mvout=0 mvin=0, got %+v", c)
	}

	delWatchPair = 10 * time.Millisecond
	put(delWatchRecord(1, unix.IN_MOVED_FROM, 8, "o.jpg"))
	if n, err = h.fill(buf); err != nil {
		t.Fatal(err)
	}
	h.onEvents(buf[:n])
	if c := h.counts(); c.mvout != 1 || c.mvin != 0 {
		t.Fatalf("a move out of the tree: want mvout=1 mvin=0, got %+v", c)
	}
}

// RF-001: a directory moved out of the tree, then a file deleted in it, both queued before the read. The move is
// mvout=1; the deletion happened outside the tree and counts nothing. Real kernel records, read in one buffer.
func TestMediaDelWatchRetiredWatchIgnored(t *testing.T) {
	delWatchSeams(t)
	root, out := t.TempDir(), t.TempDir()
	child := filepath.Join(root, "c")
	delWatchMkdirs(t, child)
	delWatchTouch(t, filepath.Join(child, "f.jpg"))
	fd, err := unix.InotifyInit1(unix.IN_CLOEXEC | unix.IN_NONBLOCK)
	if err != nil {
		t.Skipf("no inotify instance: %v", err)
	}
	defer unix.Close(fd)
	w := newMediaDelWatch(fd)
	w.mu.Lock()
	w.walk(root)
	w.mu.Unlock()
	if c := w.counts(); c.dirs != 2 {
		t.Fatalf("root and its child: want dirs=2, got %+v", c)
	}
	var childWd int32 = -2
	for wd, p := range w.wds {
		if p == child {
			childWd = wd
		}
	}
	moved := filepath.Join(out, "c")
	if err := os.Rename(child, moved); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(filepath.Join(moved, "f.jpg")); err != nil {
		t.Fatal(err)
	}
	buf := make([]byte, 64<<10)
	n, err := unix.Read(fd, buf)
	if err != nil || n <= 0 {
		t.Fatalf("reading the queued records: n=%d err=%v", n, err)
	}
	w.onEvents(buf[:n])
	if c := w.counts(); c.mvout != 1 || c.del != 0 || c.deldir != 0 || c.own != 0 {
		t.Fatalf("a directory moved out, then a file deleted in it: want mvout=1 del=0, got %+v", c)
	}
	// A later buffer from the retired watch counts nothing either.
	w.onEvents(delWatchRecord(childWd, unix.IN_DELETE, 0, "g.jpg"))
	if c := w.counts(); c.del != 0 {
		t.Fatalf("a record from a retired watch: want del=0, got %+v", c)
	}
}

// RF-002: an own-named directory (".nwseed-album", with a subdirectory) moved out of the tree, then a file deleted in
// it and in its subdirectory, all queued before the read. The move is own=1; both watches retire with it, so neither
// deletion counts. Real kernel records, read in one buffer.
func TestMediaDelWatchOwnDirectoryLeavesTree(t *testing.T) {
	delWatchSeams(t)
	root, out := t.TempDir(), t.TempDir()
	album := filepath.Join(root, ".nwseed-album")
	delWatchMkdirs(t, filepath.Join(album, "sub"))
	delWatchTouch(t, filepath.Join(album, "p.jpg"), filepath.Join(album, "sub", "q.jpg"))
	fd, err := unix.InotifyInit1(unix.IN_CLOEXEC | unix.IN_NONBLOCK)
	if err != nil {
		t.Skipf("no inotify instance: %v", err)
	}
	defer unix.Close(fd)
	w := newMediaDelWatch(fd)
	w.mu.Lock()
	w.walk(root)
	w.mu.Unlock()
	if c := w.counts(); c.dirs != 3 {
		t.Fatalf("root, the album and its subdirectory: want dirs=3, got %+v", c)
	}
	moved := filepath.Join(out, ".nwseed-album")
	if err := os.Rename(album, moved); err != nil {
		t.Fatal(err)
	}
	for _, f := range []string{filepath.Join(moved, "p.jpg"), filepath.Join(moved, "sub", "q.jpg")} {
		if err := os.Remove(f); err != nil {
			t.Fatal(err)
		}
	}
	buf := make([]byte, 64<<10)
	n, err := unix.Read(fd, buf)
	if err != nil || n <= 0 {
		t.Fatalf("reading the queued records: n=%d err=%v", n, err)
	}
	w.onEvents(buf[:n])
	if c := w.counts(); c.own != 1 || c.del != 0 || c.deldir != 0 || c.mvout != 0 {
		t.Fatalf("an own-named directory moved out, then files deleted in it: want own=1 del=0 mvout=0, got %+v", c)
	}
	w.mu.Lock()
	held := len(w.wds)
	w.mu.Unlock()
	if held != 1 {
		t.Fatalf("the album and its subdirectory left the tree: want only the root's watch held, got %d", held)
	}
}

// D5: a directory made after the start gets a watch, and a file removed in it counts.
func TestMediaDelWatchNewDirectory(t *testing.T) {
	delWatchSeams(t)
	root := t.TempDir()
	w := delWatchStart(t, root)
	before := w.counts().dirs
	nd := filepath.Join(root, "new")
	delWatchMkdirs(t, nd)
	delWatchWait(t, w, "the new directory's watch", func(c delWatchCounts) bool { return c.dirs > before })
	f := filepath.Join(nd, "p.jpg")
	delWatchTouch(t, f)
	if err := os.Remove(f); err != nil {
		t.Fatal(err)
	}
	c := delWatchWait(t, w, "del=1", func(c delWatchCounts) bool { return c.del >= 1 })
	if c.del != 1 || c.dirs != before+1 {
		t.Fatalf("a file removed in a new directory: want del=1 dirs=%d, got %+v", before+1, c)
	}
}

// D6: add failures are split by errno.
func TestMediaDelWatchAddFailures(t *testing.T) {
	delWatchSeams(t)
	root := t.TempDir()
	delWatchMkdirs(t, filepath.Join(root, "deny"), filepath.Join(root, "full"), filepath.Join(root, "io"))
	delWatchAdd = func(fd int, p string, mask uint32) (int, error) {
		switch filepath.Base(p) {
		case "deny":
			return -1, unix.EACCES
		case "full":
			return -1, unix.ENOSPC
		case "io":
			return -1, unix.EIO
		}
		return unix.InotifyAddWatch(fd, p, mask)
	}
	w := delWatchStart(t, root)
	c := w.counts()
	if c.eacces != 1 || c.enospc != 1 || c.other != 1 || c.dirs != 1 {
		t.Fatalf("EACCES, ENOSPC, EIO: want eacces=1 enospc=1 other=1 dirs=1, got %+v", c)
	}
	if !strings.Contains(c.line(), " addfail=3 ") {
		t.Fatalf("the counts line does not say addfail=3: %q", c.line())
	}
}

// D7: the cap stops the adds and says so.
func TestMediaDelWatchCap(t *testing.T) {
	delWatchSeams(t)
	delWatchMaxDirs = 2
	root := t.TempDir()
	delWatchMkdirs(t, filepath.Join(root, "a"), filepath.Join(root, "b"))
	w := delWatchStart(t, root)
	if c := w.counts(); c.dirs != 2 || c.capped != 1 {
		t.Fatalf("cap 2 on 3 directories: want dirs=2 capped=1, got %+v", c)
	}
}

// D8: an IN_Q_OVERFLOW record counts overflow=1 and nothing else.
func TestMediaDelWatchOverflow(t *testing.T) {
	h := newMediaDelWatch(-1)
	h.onEvents(delWatchRecord(-1, unix.IN_Q_OVERFLOW, 0, ""))
	if c := h.counts(); c != (delWatchCounts{overflow: 1}) {
		t.Fatalf("one overflow record: want overflow=1 only, got %+v", c)
	}
}

// D9: the lines hold numbers only, in the documented formats, and no name or path of the tree.
func TestMediaDelWatchLinesHoldNoNames(t *testing.T) {
	lines := delWatchSeams(t)
	delWatchEvery = 0
	root := t.TempDir()
	d := filepath.Join(root, "privatealbum")
	delWatchMkdirs(t, d)
	f, g := filepath.Join(d, "secretphoto.jpg"), filepath.Join(d, "otherphoto.jpg")
	delWatchTouch(t, f, g)
	w := delWatchStart(t, root)
	if err := os.Remove(f); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(g, filepath.Join(d, "renamedphoto.jpg")); err != nil {
		t.Fatal(err)
	}
	delWatchWait(t, w, "del=1", func(c delWatchCounts) bool { return c.del >= 1 })
	w.Stop()
	start := regexp.MustCompile(`^mediad: delwatch measure: dirs=\d+ capped=[01] addfail=\d+ \(eacces=\d+ enospc=\d+ other=\d+\) \(NWP-20270101-01\)\n$`)
	counts := regexp.MustCompile(`^mediad: delwatch dirs=\d+ capped=[01] addfail=\d+ \(eacces=\d+ enospc=\d+ other=\d+\) del=\d+ deldir=\d+ mvout=\d+ mvin=\d+ own=\d+ overflow=\d+ \(NWP-20270101-01\)\n$`)
	got := lines()
	if len(got) < 2 || !start.MatchString(got[0]) {
		t.Fatalf("want a start line then counts lines, got %q", got)
	}
	sawDel := false
	for _, l := range got[1:] {
		if !counts.MatchString(l) {
			t.Errorf("not the counts line format: %q", l)
		}
		sawDel = sawDel || strings.Contains(l, " del=1 ")
	}
	if !sawDel {
		t.Errorf("no counts line says del=1: %q", got)
	}
	for _, l := range got {
		for _, bad := range []string{"/", "privatealbum", "secretphoto", "otherphoto", "renamedphoto", filepath.Base(root)} {
			if strings.Contains(l, bad) {
				t.Errorf("a line holds %q: %q", bad, l)
			}
		}
	}
}

// D10: the own names are the ones mediad's writers really use.
func TestMediaDelWatchOwnNamesPinned(t *testing.T) {
	for file, lit := range map[string]string{
		"media_span.go":          `".nwsync-*"`,
		"delete_media_folder.go": `".nowhere-delete-"`,
		"media_heal_late.go":     `".nwseed-*"`,
		"media_heal.go":          `".nowhere-heal"`,
	} {
		b, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		if !strings.Contains(string(b), lit) {
			t.Errorf("%s no longer holds %s: media_delwatch.go's own names are stale", file, lit)
		}
	}
	for _, n := range []string{".nwsync-1", ".nowhere-delete-ab", ".nwseed-2", ".p.jpg.nowhere-heal"} {
		if !delWatchOwn(n) {
			t.Errorf("%q is not counted as own", n)
		}
	}
	for _, n := range []string{"nwsync-1", "p.jpg", "x.nowhere-heal.jpg"} {
		if delWatchOwn(n) {
			t.Errorf("%q is counted as own", n)
		}
	}
}

// D11: runMediad starts the watch after every overlay is announced and stops it before the lander and the unmounts.
func TestMediaDelWatchRunMediadOrder(t *testing.T) {
	b, err := os.ReadFile("mediafs.go")
	if err != nil {
		t.Fatal(err)
	}
	src := regexp.MustCompile(`(?m)//.*$`).ReplaceAllString(string(b), "")
	i := strings.Index(src, "func runMediad(")
	if i < 0 {
		t.Fatal("runMediad not found in mediafs.go")
	}
	body := src[i:]
	if j := strings.Index(body, "\n}\n"); j >= 0 {
		body = body[:j]
	}
	at := func(s string) int {
		if strings.Count(body, s) != 1 {
			t.Fatalf("runMediad holds %q %d times, want once", s, strings.Count(body, s))
		}
		return strings.Index(body, s)
	}
	ann, start := at("announceMediaOverlays("), at("startMediaDelWatch(args[5])")
	serve, lander, unmount := at("if !mediadServe("), at("lander.Stop()"), at(".Unmount()")
	if start < ann {
		t.Error("the watch starts before announceMediaOverlays: its walk would miss the overlays")
	}
	// One Stop on the early return (nothing mounted), one on the main path; both after mediadServe returns.
	if n := strings.Count(body, "delWatch.Stop()"); n != 2 {
		t.Fatalf("runMediad holds delWatch.Stop() %d times, want 2 (the early return and the main path)", n)
	}
	first, last := strings.Index(body, "delWatch.Stop()"), strings.LastIndex(body, "delWatch.Stop()")
	early := serve + strings.Index(body[serve:], "return")
	if !(serve < first && first < early) {
		t.Error("delWatch.Stop() must run on mediadServe's early return, before it returns")
	}
	if !(early < last && last < lander && last < unmount) {
		t.Error("delWatch.Stop() must come after mediadServe returns, before lander.Stop and the unmounts")
	}
}
