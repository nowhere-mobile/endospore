package main

// media_zero_test.go: the #media restore's census of empty files (NWP-20270102-05, media_zero.go).

import (
	"bytes"
	"go/ast"
	"go/parser"
	"go/printer"
	"go/token"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const mzReg = uint32(0o644)                           // a regular file's Go mode bits
const mzDir = uint32(os.ModeDir | os.FileMode(0o755)) // a directory's

func mzIndex(ents map[string]essRegion) chunkManifest {
	return chunkManifest{EssIdx: true, Ess: ents}
}

// Z1: the hand count. Two empty .jpg in one folder, one empty .mp4 in another, an empty .nomedia, a non-empty
// file and a directory entry.
func TestMediaZeroCensusCounts(t *testing.T) {
	m := mzIndex(map[string]essRegion{
		"DCIM/Camera/a.jpg":        {Mode: mzReg},
		"DCIM/Camera/b.jpg":        {Mode: mzReg},
		"Movies/c.mp4":             {Mode: mzReg},
		"Pictures/.nomedia":        {Mode: mzReg},
		"Download/d.pdf":           {Size: 1234, Mode: mzReg},
		"Download/emptydir":        {Mode: mzDir},
		"Download/emptydir/x.webp": {Size: 9, Mode: mzReg},
	})
	z := mediaZeroCensus(m)
	want := mediaZero{Files: 5, Zero: 3, Img: 2, Vid: 1, Aud: 0, Oth: 0, Dirs: 2}
	if z != want {
		t.Fatalf("census = %+v, want %+v", z, want)
	}
	if got := z.line(); got != "v=1 files=5 zero=3 img=2 vid=1 aud=0 oth=0 dirs=2" {
		t.Fatalf("line = %q", got)
	}
}

// Z2: classes are case-blind, and every listed extension lands in its class.
func TestMediaZeroCensusClassesCaseBlind(t *testing.T) {
	cases := map[string][]string{
		"img": {"jpg", "JPEG", "Png", "heic", "HEIF", "webp", "gif", "DNG"},
		"vid": {"MP4", "3gp", "mkv", "WebM", "MOV"},
		"aud": {"m4a", "MP3", "ogg", "Opus", "aac", "WAV", "amr", "flac"},
		"oth": {"pdf", "txt", "", "JPG~"},
	}
	for class, exts := range cases {
		for _, e := range exts {
			rel := "A/f"
			if e != "" {
				rel += "." + e
			}
			z := mediaZeroCensus(mzIndex(map[string]essRegion{rel: {Mode: mzReg}}))
			got := map[string]int{"img": z.Img, "vid": z.Vid, "aud": z.Aud, "oth": z.Oth}
			if got[class] != 1 || z.Img+z.Vid+z.Aud+z.Oth != 1 || z.Zero != 1 {
				t.Errorf("%q: %+v, want one %s", rel, z, class)
			}
		}
	}
}

// Z3: a head with no per-file index says so; an indexed empty head counts zero.
func TestMediaZeroCensusNoIndex(t *testing.T) {
	z := mediaZeroCensus(chunkManifest{})
	if !z.NoIdx || z.line() != "v=1 noidx" {
		t.Fatalf("no index: %+v %q", z, z.line())
	}
	if z.logLine() != "restore: #media census: no per-file index (NWP-20270102-05)" {
		t.Fatalf("no-index log line: %q", z.logLine())
	}
	z = mediaZeroCensus(chunkManifest{EssIdx: true})
	if z.NoIdx || z.line() != "v=1 files=0 zero=0 img=0 vid=0 aud=0 oth=0 dirs=0" {
		t.Fatalf("empty index: %+v %q", z, z.line())
	}
}

// mzRestoreCase returns main.go's `case "restore":` clause, printed without comments.
func mzRestoreCase(t *testing.T) string {
	t.Helper()
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, "main.go", nil, 0) // mode 0: no comments
	if err != nil {
		t.Fatal(err)
	}
	var found []string
	ast.Inspect(f, func(n ast.Node) bool {
		cc, ok := n.(*ast.CaseClause)
		if !ok || len(cc.List) != 1 {
			return true
		}
		if bl, ok := cc.List[0].(*ast.BasicLit); ok && bl.Value == `"restore"` {
			var b bytes.Buffer
			if err := printer.Fprint(&b, fset, cc); err != nil {
				t.Fatal(err)
			}
			found = append(found, b.String())
		}
		return true
	})
	if len(found) != 1 {
		t.Fatalf("main.go has %d `case \"restore\":` clauses, want 1", len(found))
	}
	return found[0]
}

// Z4: the restore verb's #media arm calls the census once, after m is decoded; a bare or #de restore never does.
func TestMediaZeroRestoreWiring(t *testing.T) {
	src := mzRestoreCase(t)
	decode := "check(json.Unmarshal(pt[len(cdcMagic):], &m))"
	guard := "if strings.HasSuffix(profile, \"#media\") {\n\t\t\tnoteMediaZero(m)\n\t\t}"
	if n := strings.Count(src, "noteMediaZero("); n != 1 {
		t.Fatalf("the restore case calls noteMediaZero %d time(s), want 1", n)
	}
	if n := strings.Count(src, guard); n != 1 {
		t.Fatalf("the census call is not alone under `strings.HasSuffix(profile, \"#media\")` (%d match(es))", n)
	}
	d, g := strings.Index(src, decode), strings.Index(src, guard)
	if d < 0 || g < d {
		t.Fatalf("the census does not follow the manifest decode (decode at %d, census at %d)", d, g)
	}
	// No other caller anywhere in the package.
	ents, err := os.ReadDir(".")
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range ents {
		n := e.Name()
		if !strings.HasSuffix(n, ".go") || strings.HasSuffix(n, "_test.go") || n == "main.go" || n == "media_zero.go" {
			continue
		}
		b, err := os.ReadFile(n)
		if err != nil {
			t.Fatal(err)
		}
		if bytes.Contains(b, []byte("noteMediaZero(")) {
			t.Fatalf("%s calls noteMediaZero", n)
		}
	}
}

// Z5: neither output carries a rel, a folder or an extension, and the state file is written 0600 by rename.
func TestMediaZeroOutputsCarryNoNames(t *testing.T) {
	m := mzIndex(map[string]essRegion{
		"Zebrafolderqq/Quokkaname.jpg":    {Mode: mzReg},
		"Wombatdirzz/Platypusfile.mp4":    {Mode: mzReg},
		"Narwhaldiryy/Axolotlfile.xyzext": {Mode: mzReg},
		"Narwhaldiryy/Pangolinfull.flac":  {Size: 5, Mode: mzReg},
		"Okapidirww/.nomedia":             {Mode: mzReg},
	})
	d := t.TempDir()
	out := filepath.Join(d, "mediazero.10")
	t.Setenv("NOWHERE_MEDIAZERO_OUT", out)
	log := captureStdout(t, func() { noteMediaZero(m) })
	b, err := os.ReadFile(out)
	if err != nil {
		t.Fatal(err)
	}
	if string(b) != "v=1 files=4 zero=3 img=1 vid=1 aud=0 oth=1 dirs=3\n" {
		t.Fatalf("state = %q", b)
	}
	if fi, err := os.Stat(out); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("state mode: %v %v", fi, err)
	}
	if ents, _ := os.ReadDir(d); len(ents) != 1 {
		t.Fatalf("temp file left beside the state: %d entries", len(ents))
	}
	// The whole stdout, unmodified: one fixed-scope line of counts, no profile, not even quoted (RF-001).
	if log != "restore: #media census: 3 of 4 file(s) empty (img 1, vid 1, aud 0, oth 1) in 3 folder(s); listed, never deleted (NWP-20270102-05)\n" {
		t.Fatalf("log = %q", log)
	}
	mzNoNames(t, log, string(b))
	// No index: the whole stdout is the fixed line.
	t.Setenv("NOWHERE_MEDIAZERO_OUT", "")
	if got := captureStdout(t, func() { noteMediaZero(chunkManifest{}) }); got != "restore: #media census: no per-file index (NWP-20270102-05)\n" {
		t.Fatalf("no-index log = %q", got)
	}
	// A failed write prints one fixed line and leaves no file.
	t.Setenv("NOWHERE_MEDIAZERO_OUT", filepath.Join(d, "missing", "mediazero.10"))
	log = captureStdout(t, func() { noteMediaZero(m) })
	if log != "restore: #media census: 3 of 4 file(s) empty (img 1, vid 1, aud 0, oth 1) in 3 folder(s); listed, never deleted (NWP-20270102-05)\nrestore: #media census was not written (NWP-20270102-05)\n" {
		t.Fatalf("failed write log = %q", log)
	}
	mzNoNames(t, log, "")
	if _, err := os.Stat(filepath.Join(d, "missing")); !os.IsNotExist(err) {
		t.Fatalf("a failed write created its folder: %v", err)
	}
}

// mzNoNames fails when an output carries a rel, a folder, an extension or a profile-like quoted text.
func mzNoNames(t *testing.T, outs ...string) {
	t.Helper()
	for _, o := range outs {
		for _, s := range []string{"Zebra", "Quokka", "Wombat", "Platypus", "Narwhal", "Axolotl", "xyzext", "Pangolin", "Okapi", "nomedia", ".jpg", ".mp4", "flac", "jpg", `"`, " p:"} {
			if strings.Contains(o, s) {
				t.Errorf("output carries %q:\n%s", s, o)
			}
		}
	}
}

// Z6: the report merge.
func TestMediaZeroMerge(t *testing.T) {
	d := t.TempDir()
	good := "v=1 files=5 zero=3 img=2 vid=1 aud=0 oth=0 dirs=2"
	write := func(uid, body string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(d, "mediazero."+uid), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write("10", good+"\n")
	write("11", "v=1 noidx\n")
	write("12", "v=1 files=5 zero=3 img=2 vid=1 aud=0 oth=0 dirs=2 name=DCIM\n")
	write("13", good+"\n\n")
	write("14", "v=1 files=-1 zero=3 img=2 vid=1 aud=0 oth=0 dirs=2\n")
	write("15", strings.Repeat("x", 300))
	write("16", " "+good+"\n")
	if err := os.Mkdir(filepath.Join(d, "mediazero.17"), 0o700); err != nil {
		t.Fatal(err)
	}
	run := func(uid string, device bool) (string, bool) {
		st := map[string]string{"media_zero": "caller sent"}
		mergeMediaZero(st, d, uid, device)
		v, ok := st["media_zero"]
		return v, ok
	}
	if v, ok := run("10", false); !ok || v != good {
		t.Fatalf("good line: %q %v", v, ok)
	}
	if v, ok := run("11", false); !ok || v != "v=1 noidx" {
		t.Fatalf("noidx: %q %v", v, ok)
	}
	if v, ok := run("10", true); ok {
		t.Fatalf("device scope carried %q", v)
	}
	if v, ok := run("20", false); ok {
		t.Fatalf("absent file (another uid's file present) carried %q", v)
	}
	for _, uid := range []string{"", "1x", "/../mediazero.10", "10/../10"} {
		if v, ok := run(uid, false); ok {
			t.Fatalf("uid %q carried %q", uid, v)
		}
	}
	for _, uid := range []string{"12", "13", "14", "15", "16", "17"} {
		if v, ok := run(uid, false); !ok || v != "unreadable" {
			t.Fatalf("uid %s: %q %v, want unreadable", uid, v, ok)
		}
	}
	mergeMediaZero(nil, d, "10", false) // a nil map is safe
}

func mzRoamd(t *testing.T) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("..", "vendor-common", "bin", "nowhere_roamd.sh"))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// Z7: roamd's #media restore line exports NOWHERE_MEDIAZERO_OUT="$STATE/mediazero.$uid", once, and no other line does.
func TestMediaZeroRoamdExport(t *testing.T) {
	src := mzRoamd(t)
	if n := strings.Count(src, "NOWHERE_MEDIAZERO_OUT"); n != 1 {
		t.Fatalf("roamd names NOWHERE_MEDIAZERO_OUT %d time(s), want 1", n)
	}
	for _, l := range strings.Split(src, "\n") {
		if strings.Contains(l, `NOWHERE_MEDIAZERO_OUT="$STATE/mediazero.$uid" `) &&
			strings.Contains(l, `NOWHERE_PHASE=media `) && strings.Contains(l, `"$AGENT" restore s3 "$(pw "${name}#media")"`) {
			return
		}
	}
	t.Fatal(`the #media restore line does not set NOWHERE_MEDIAZERO_OUT="$STATE/mediazero.$uid"`)
}

// Z8: the in arm's lastsave rm, inside its all-digits uid guard, also removes mediazero.<uid>.
func TestMediaZeroRoamdInClears(t *testing.T) {
	src := mzRoamd(t)
	n := 0
	for _, l := range strings.Split(src, "\n") {
		if strings.HasPrefix(strings.TrimSpace(l), `case "$uid" in ''|*[!0-9]*) ;; *) rm -f "$STATE/lastsave.$uid" `) &&
			strings.Contains(l, ` "$STATE/mediazero.$uid" `) {
			n++
		}
	}
	if n != 1 {
		t.Fatalf("the in arm's guarded lastsave rm removes mediazero.$uid on %d line(s), want 1", n)
	}
}
