package main

import (
	"encoding/json"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

// mkfile writes n bytes at path, creating parents.
func mkfile(t *testing.T, path string, n int) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, make([]byte, n), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestDirBytesSumsRegularFilesOnly(t *testing.T) {
	d := t.TempDir()
	mkfile(t, filepath.Join(d, "a.bin"), 1000)
	mkfile(t, filepath.Join(d, "sub", "b.bin"), 2000)
	if err := os.MkdirAll(filepath.Join(d, "emptydir"), 0o755); err != nil {
		t.Fatal(err)
	}
	// A symlink must contribute nothing: it is not IsRegular, and following it would let a link into
	// /data/media double-count the media tree against an app.
	if err := os.Symlink(filepath.Join(d, "a.bin"), filepath.Join(d, "link.bin")); err != nil {
		t.Fatal(err)
	}
	st := newWalkState(d)
	if got, want := dirBytes(d, st), int64(3000); got != want {
		t.Errorf("dirBytes = %d, want %d", got, want)
	}
	if st.blind != 0 {
		t.Errorf("a fully readable tree must not be blind, got %d", st.blind)
	}
}

// A missing tree reads as 0 and is NOT blind: absent is a normal state (a volume an app has no data on),
// while unreadable means real bytes we cannot see. Conflating them would make the "incomplete" warning fire
// constantly and stop meaning anything.
func TestDirBytesMissingTreeIsNotBlind(t *testing.T) {
	d := t.TempDir()
	st := newWalkState(d)
	if got := dirBytes(filepath.Join(d, "does-not-exist"), st); got != 0 {
		t.Errorf("missing dir: got %d, want 0", got)
	}
	if st.blind != 0 {
		t.Errorf("missing dir must not count as blind, got %d", st.blind)
	}
}

// An unreadable subtree must be COUNTED, not silently swallowed. This is the whole reason Blind exists:
// nowhere.te records a permission gap of exactly this shape that made the seal's walk short for a day
// without a single error. A screen that under-reports invites the user to delete the wrong thing.
func TestDirBytesCountsUnreadableSubtreeAsBlind(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root ignores directory permissions")
	}
	d := t.TempDir()
	mkfile(t, filepath.Join(d, "visible.bin"), 500)
	secret := filepath.Join(d, "secret")
	mkfile(t, filepath.Join(secret, "hidden.bin"), 9999)
	if err := os.Chmod(secret, 0o000); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(secret, 0o755) }) // so t.TempDir cleanup can remove it

	st := newWalkState(d)
	got := dirBytes(d, st)
	if got != 500 {
		t.Errorf("readable bytes = %d, want 500", got)
	}
	if st.blind == 0 {
		t.Error("an unreadable subtree must increment blind, else the screen under-reports in silence")
	}
}

// Hard links must be counted once. Two names for the same inode are one lot of bytes on disk, so counting
// both would tell the user that deleting the app frees more than it does.
func TestDirBytesCountsHardLinkOnce(t *testing.T) {
	d := t.TempDir()
	a := filepath.Join(d, "a.bin")
	mkfile(t, a, 4096)
	if err := os.Link(a, filepath.Join(d, "b.bin")); err != nil {
		t.Skipf("hard links unsupported here: %v", err)
	}
	st := newWalkState(d)
	if got, want := dirBytes(d, st), int64(4096); got != want {
		t.Errorf("hard-linked file counted twice: got %d, want %d", got, want)
	}
}

func TestParseKeepModes(t *testing.T) {
	// Exercises the REAL parser. readKeepModes is a thin os.ReadFile wrapper around it; the absolute
	// /data path is not reachable from a test, which is exactly why the parsing was split out.
	got := parseKeepModes([]byte(
		"com.example.installed\ncom.example.od\tondemand\n\ncom.example.group\tondemand\tgroup:sandboxed-play\n"))
	if got["com.example.installed"] != "installed" {
		t.Errorf("bare line should mean installed, got %q", got["com.example.installed"])
	}
	if got["com.example.od"] != "ondemand" {
		t.Errorf("tab-ondemand should mean ondemand, got %q", got["com.example.od"])
	}
	// A 3-token group row must read as ondemand: the mode is field 1 specifically, so a reader that split
	// once and kept "the rest" would produce "ondemand\tgroup:sandboxed-play" and match no mode at all.
	if got["com.example.group"] != "ondemand" {
		t.Errorf("group row should mean ondemand, got %q", got["com.example.group"])
	}
}

func TestCollectStorageBreakdownEmptyUid(t *testing.T) {
	// No session -> no uid -> an empty, non-nil Apps slice so the JSON is "[]" and the screen renders an
	// empty list rather than a null the UI has to special-case.
	b := collectStorageBreakdown("", nil)
	if b.Apps == nil {
		t.Error("Apps must be non-nil so it marshals as [] not null")
	}
	if b.TotalBytes != 0 {
		t.Errorf("TotalBytes = %d, want 0", b.TotalBytes)
	}
}

// addPkgDirs is where held data gets attributed back to the app that owns it, so it is worth pinning
// directly: package-named subdirs become rows, dotfiles do not, and the chooser is dropped only where it
// is a real package dir (the CE/DE roots) -- never in the hold, whose entries are all other apps.
func TestAddPkgDirsAttribution(t *testing.T) {
	base := t.TempDir()
	mkfile(t, filepath.Join(base, "com.example.a", "f"), 100)
	mkfile(t, filepath.Join(base, chooserPkg, "f"), 700)
	mkfile(t, filepath.Join(base, ".hidden", "f"), 900)

	perPkg := map[string]int64{}
	addPkgDirs(perPkg, base, newWalkState(base), true)
	if perPkg["com.example.a"] != 100 {
		t.Errorf("app row = %d, want 100", perPkg["com.example.a"])
	}
	if _, ok := perPkg[chooserPkg]; ok {
		t.Error("the chooser's own dir must not be offered as a saving at a volume root")
	}
	if _, ok := perPkg[".hidden"]; ok {
		t.Error("dot-dirs are not packages")
	}

	// Same base treated as a hold: the chooser is not skipped there, because in the hold a directory named
	// after a package IS that package's parked data.
	perHold := map[string]int64{}
	addPkgDirs(perHold, base, newWalkState(base), false)
	if perHold[chooserPkg] != 700 {
		t.Errorf("hold entry = %d, want 700 (held data must be attributed, not skipped)", perHold[chooserPkg])
	}
}

// A file an app deletes between the listing of its directory and its own lstat is gone, not unreadable: nothing is
// missing from the total (NWP-20270108-29). WalkDir has listed a and b before a is visited, in name order.
func TestWalkBytesFileGoneDuringTheWalkIsNotBlind(t *testing.T) {
	d := t.TempDir()
	mkfile(t, filepath.Join(d, "a"), 100)
	mkfile(t, filepath.Join(d, "b"), 2000)
	st := newWalkState(d)
	var visited []string
	var total int64
	walkBytes(d, st, func(p string, fi os.FileInfo) {
		visited = append(visited, filepath.Base(p))
		total += fi.Size()
		if filepath.Base(p) == "a" {
			if err := os.Remove(filepath.Join(d, "b")); err != nil {
				t.Fatal(err)
			}
		}
	})
	if len(visited) != 1 || visited[0] != "a" || total != 100 {
		t.Errorf("visited %v, %d bytes; want only a, 100 bytes", visited, total)
	}
	if st.blind != 0 {
		t.Errorf("a file that is gone must not be blind, got %d", st.blind)
	}
}

// An entry whose lstat fails for another reason still counts. A directory with r but no x can be listed, and the
// lstat of each of its entries answers EACCES.
func TestWalkBytesEntryLstatDeniedIsBlind(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root ignores directory permissions")
	}
	d := t.TempDir()
	sub := filepath.Join(d, "listed")
	mkfile(t, filepath.Join(sub, "f"), 100)
	st := newWalkState(d)
	if err := os.Chmod(sub, 0o444); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(sub, 0o755) })
	if got := dirBytes(d, st); got != 0 {
		t.Errorf("dirBytes = %d, want 0", got)
	}
	if st.blind != 1 || st.denied != 1 {
		t.Errorf("blind=%d denied=%d, want 1 and 1", st.blind, st.denied)
	}
}

// Which errors count inside a walk, and in which class raiseBlind puts each.
func TestWalkBytesErrorClasses(t *testing.T) {
	pe := func(e error) error { return &os.PathError{Op: "lstat", Path: "/x", Err: e} }
	for _, c := range []struct {
		name              string
		err               error
		blind             bool
		denied, io, other int
	}{
		// A missing path is not blind inside a walk; as a walk root newWalkState still raises it, as other.
		{"not exist", fs.ErrNotExist, false, 0, 0, 1},
		{"ENOENT", pe(syscall.ENOENT), false, 0, 0, 1},
		{"EACCES", pe(syscall.EACCES), true, 1, 0, 0},
		{"EIO", pe(syscall.EIO), true, 0, 1, 0},
		{"ENOTDIR", pe(syscall.ENOTDIR), true, 0, 0, 1},
	} {
		if got := walkErrBlind(c.err); got != c.blind {
			t.Errorf("%s: walkErrBlind = %v, want %v", c.name, got, c.blind)
		}
		st := &walkState{}
		st.raiseBlind(c.err)
		if st.blind != 1 || st.denied != c.denied || st.io != c.io || st.other != c.other {
			t.Errorf("%s: blind=%d denied=%d io=%d other=%d, want 1 %d %d %d",
				c.name, st.blind, st.denied, st.io, st.other, c.denied, c.io, c.other)
		}
	}
}

// blindTree lays out a fully readable device tree for user 10 and returns its root.
func blindTree(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	mkfile(t, filepath.Join(root, "data", "user", "10", "com.example.secretapp", "f"), 10)
	mkfile(t, filepath.Join(root, "data", "user", "10", chooserPkg, "files", ".nowhere-media-ext", "entry"), 10)
	mkfile(t, filepath.Join(root, "data", "user_de", "10", "com.example.secretapp", "f"), 10)
	mkfile(t, filepath.Join(root, "data", "app", "~~r==", "com.example.secretapp-r==", "base.apk"), 10)
	mkfile(t, filepath.Join(root, "data", "media", "10", "Android", "data", "com.example.secretapp", "f"), 10)
	return root
}

// Each tree and each class is told apart, and both groups add up to Blind. The JSON never carries the split.
func TestStorageBreakdownBlindSplit(t *testing.T) {
	deny := func(rel ...string) func(*testing.T, string) {
		return func(t *testing.T, root string) {
			p := filepath.Join(append([]string{root, "data"}, rel...)...)
			if err := os.Chmod(p, 0o000); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { os.Chmod(p, 0o755) })
		}
	}
	file := func(rel ...string) func(*testing.T, string) {
		return func(t *testing.T, root string) {
			replaceWithFile(t, filepath.Join(append([]string{root, "data"}, rel...)...))
		}
	}
	for _, c := range []struct {
		name    string
		nonRoot bool // needs directory permissions to bite
		mk      func(*testing.T, string)
		want    blindSplit
	}{
		{"all readable", false, func(*testing.T, string) {}, blindSplit{}},
		{"a CE app dir denied", true, deny("user", "10", "com.example.secretapp"), blindSplit{denied: 1, ce: 1}},
		{"a DE app dir denied", true, deny("user_de", "10", "com.example.secretapp"), blindSplit{denied: 1, de: 1}},
		{"an app's code denied", true, deny("app", "~~r=="), blindSplit{denied: 1, code: 1}},
		{"/data/app is a file", false, file("app"), blindSplit{other: 1, code: 1}},
		{"/data/app missing", false, func(t *testing.T, root string) {
			if err := os.RemoveAll(filepath.Join(root, "data", "app")); err != nil {
				t.Fatal(err)
			}
		}, blindSplit{}},
		{"the external cache is a file", false, file("user", "10", chooserPkg, "files", ".nowhere-media-ext"),
			blindSplit{other: 2, cache: 2}},
		{"Android/data is a file", false, file("media", "10", "Android", "data"), blindSplit{other: 1, files: 1}},
		{"the shared storage root missing", false, func(t *testing.T, root string) {
			if err := os.RemoveAll(filepath.Join(root, "data", "media")); err != nil {
				t.Fatal(err)
			}
		}, blindSplit{other: 1, files: 1}},
	} {
		t.Run(c.name, func(t *testing.T) {
			if c.nonRoot && os.Geteuid() == 0 {
				t.Skip("root ignores directory permissions")
			}
			root := blindTree(t)
			c.mk(t, root)
			b := collectStorageBreakdownAt(root, "10", nil)
			s := b.blindBy
			if s != c.want {
				t.Errorf("split = %+v, want %+v", s, c.want)
			}
			if n := s.denied + s.io + s.other; n != b.Blind {
				t.Errorf("the classes add up to %d, Blind is %d", n, b.Blind)
			}
			if n := s.ce + s.de + s.code + s.files + s.cache; n != b.Blind {
				t.Errorf("the trees add up to %d, Blind is %d", n, b.Blind)
			}
			line := blindLine(b)
			if (line == "") != (b.Blind == 0) {
				t.Errorf("Blind is %d and the line is %q", b.Blind, line)
			}
			for _, part := range []string{root, "/", "secretapp", chooserPkg, "Android", "no such", "not a directory"} {
				if strings.Contains(line, part) {
					t.Errorf("the line holds %q: %s", part, line)
				}
			}
			with, err := json.Marshal(b)
			if err != nil {
				t.Fatal(err)
			}
			b.blindBy = blindSplit{}
			without, err := json.Marshal(b)
			if err != nil {
				t.Fatal(err)
			}
			if string(with) != string(without) {
				t.Errorf("the split changes the JSON:\n%s\n%s", with, without)
			}
		})
	}
}

func TestStorageBreakdownBlindLine(t *testing.T) {
	b := storageBreakdown{Blind: 3, blindBy: blindSplit{denied: 2, io: 1, ce: 1, files: 2}}
	want := "storagebreakdown: 3 unreadable (denied=2 io=1 other=0; ce=1 de=0 code=0 files=2 cache=0)"
	if got := blindLine(b); got != want {
		t.Errorf("line = %q\nwant   %q", got, want)
	}
	if got := blindLine(storageBreakdown{}); got != "" {
		t.Errorf("a Blind of 0 must give no line, got %q", got)
	}
}

// The wrapper the `storagebreakdown` verb calls writes the line once, and nothing when Blind is 0. The uid has no
// directories on any host, so its CE, DE and shared storage roots are all missing and Blind is at least 3.
func TestStorageBreakdownWrapperWritesTheLineOnce(t *testing.T) {
	run := func(uid string) (storageBreakdown, string) {
		f, err := os.Create(filepath.Join(t.TempDir(), "stderr"))
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		old := os.Stderr
		os.Stderr = f
		defer func() { os.Stderr = old }()
		b := collectStorageBreakdown(uid, nil)
		got, err := os.ReadFile(f.Name())
		if err != nil {
			t.Fatal(err)
		}
		return b, string(got)
	}
	b, got := run("no-such-uid")
	if b.Blind < 3 || got != blindLine(b)+"\n" {
		t.Errorf("Blind=%d, stderr %q, want one line %q", b.Blind, got, blindLine(b))
	}
	if b, got := run(""); b.Blind != 0 || got != "" {
		t.Errorf("no uid: Blind=%d, stderr %q, want 0 and nothing", b.Blind, got)
	}
}
