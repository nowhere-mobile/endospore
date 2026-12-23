package main

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

// NWP-20270103-05: each save's sealed bytes and changed files by folder kind (save_kinds.go). The walk tests run the
// real walkChunks with group_cache_test.go's fake store and a fresh map built as pushProfile's sealChunk builds it: a
// chunk the store did not hold is sealed afresh; a chunk the walk reuses (emitCached) or the store already holds is not.

// skSource reads a source file, or the mutant copy test-seal-writer.sh --mutate names in SAVE_KINDS_SRC_OVERLAY
// (<file>=<path>), since `go test -overlay` changes what compiles and not what a test reads.
func skSource(t *testing.T, name string) string {
	t.Helper()
	p := name
	if f, m, ok := strings.Cut(os.Getenv("SAVE_KINDS_SRC_OVERLAY"), "="); ok && f == name {
		p = m
	}
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// skWalk is one push's walk with accounting on. fresh holds the emit index of each chunk sealed afresh.
func skWalk(t *testing.T, src string, sc *fileScanCache, store map[string][]byte) (gcOut, *pkgAcct, map[int]int64) {
	t.Helper()
	var o gcOut
	acct := newPkgAcct()
	fresh := map[int]int64{}
	emitSeal := func(c []byte) int {
		h := chunkHash(c)
		i := len(o.order)
		if _, held := store[h]; !held { // a content-cache hit seals nothing afresh
			store[h] = append([]byte(nil), c...)
			fresh[i] = int64(len(c))
		}
		blobCacheAdd(h)
		o.order = append(o.order, h)
		return i
	}
	emitCached := func(h string) int {
		o.order = append(o.order, h)
		return len(o.order) - 1
	}
	o.ranges, o.seen, _, _, _, _, _, _ = walkChunks(src, sc, gcThreshold, false, false, nil, nil, nil, nil, 0, emitSeal, emitCached, func(int64) {}, acct)
	return o, acct, fresh
}

// The fixture: four packages, each one save kind. The large file is one package's chunks alone.
var skPkgs = map[string]string{ // group unit -> its one save kind
	"com.example.alpha": "cache",
	"com.example.beta":  "databases",
	"com.example.delta": "code_cache",
	"com.example.gamma": "other",
}

func skFixture(t *testing.T, src string) {
	t.Helper()
	// NWP-20270104-05: the seal leaves cache files out; keep-list the two cache packages so their files still seal.
	keepAppCache(t, "com.example.alpha", "com.example.delta")
	for i := 0; i < 40; i++ {
		iwrite(t, src, fmt.Sprintf("com.example.alpha/cache/c%02d", i), []byte(strings.Repeat(fmt.Sprintf("alpha cache %02d; ", i), 256)))
	}
	for i := 0; i < 20; i++ {
		iwrite(t, src, fmt.Sprintf("com.example.beta/databases/d%02d", i), []byte(strings.Repeat(fmt.Sprintf("beta db %02d; ", i), 300)))
	}
	for i := 0; i < 5; i++ {
		iwrite(t, src, fmt.Sprintf("com.example.delta/code_cache/x%02d", i), []byte(strings.Repeat(fmt.Sprintf("delta code %02d; ", i), 200)))
	}
	big := make([]byte, 3*gcThreshold/2)
	for i := range big {
		big[i] = byte(i*7 + i/251)
	}
	iwrite(t, src, "com.example.gamma/app_webview/big", big)
}

// skWant is what the fixture's fresh chunks give by kind: each group's span to its unit's kind, each large chunk to its
// file's kind. Bytes, then the total of those spans.
func skWant(t *testing.T, acct *pkgAcct, fresh map[int]int64) (map[string]int64, int64) {
	t.Helper()
	want := map[string]int64{}
	var total int64 // the fresh bytes of chunks a regular file owns: not the tar trailer, not a group of directories
	for _, g := range acct.groups {
		var span int64
		for i := g.start; i < g.end; i++ {
			span += fresh[i]
		}
		if len(g.kinds) > 0 {
			want[skPkgs[g.unit]] += span
			total += span
		}
	}
	for i := range acct.singleKind {
		want["other"] += fresh[i]
		total += fresh[i]
	}
	return want, total
}

func skPairs(m map[string]int64, shift uint) string {
	out := []string{}
	for _, k := range saveKindWords {
		out = append(out, fmt.Sprintf("%s=%d", k, m[k]>>shift))
	}
	return strings.Join(out, " ")
}

// (a) the seven words, held rels included, code_cache distinct from cache.
func TestSealWriterSaveKindsOf(t *testing.T) {
	const hold = "com.nowhere.chooser/.nowhere-odhold/"
	for _, c := range []struct{ rel, want string }{
		{"com.example.app/cache/a", "cache"},
		{"com.example.app/code_cache/a", "code_cache"},
		{"com.example.app/files/a", "files"},
		{"com.example.app/databases/x", "databases"},
		{"com.example.app/shared_prefs/p", "shared_prefs"},
		{"com.example.app/no_backup/a", "no_backup"},
		{"com.example.app/app_webview/a", "other"},
		{"com.example.app/lib/a", "other"},
		{"com.example.app", "other"},
		{hold + "com.example.held/cache/a", "cache"},
		{hold + "com.example.held/code_cache/a", "code_cache"},
		{"Android/data/" + hold + "com.example.held/no_backup/a", "no_backup"},
		{"Android/obb/" + hold + "com.example.held/databases/a", "databases"},
		{"Android/data/com.example.app/cache/a", "cache"},
		{"Android/data/com.example.app/files/a", "files"},
		{"DCIM/cache/a", "other"}, // a media folder has no package
		{"Download/files/a", "other"},
		{"Android", "other"},
		{"", "other"},
	} {
		if got := saveKindOf(c.rel); got != c.want {
			t.Errorf("saveKindOf(%q) = %q, want %q", c.rel, got, c.want)
		}
	}
	if got := strings.Join(saveKindWords, " "); got != "cache code_cache files databases shared_prefs no_backup other" {
		t.Errorf("the print order is %q", got)
	}
}

// attributeFresh counts only the fresh chunks, and a group's parts round DOWN, so they never exceed its fresh bytes.
func TestSealWriterSaveKindsAttributeFresh(t *testing.T) {
	a := newPkgAcct()
	a.own(0, "com.example.one")
	a.ownKind(0, "files", "com.example.one")
	a.own(1, "com.example.one")
	a.ownKind(1, "files", "com.example.one")
	gs := groupSpan{start: 2, end: 5}
	gs.weighKind("com.example.one", "com.example.one/cache/a", 1)
	gs.weighKind("com.example.two", "com.example.two/code_cache/b", 1)
	gs.weighKind("", "DCIM/c", 1)
	a.groups = append(a.groups, gs)
	fresh := map[int]int64{0: 4096, 2: 1000, 4: 1001} // chunks 1 and 3 reused: no fresh bytes
	kinds, pkgs := attributeFresh(a, fresh)
	want := map[string]int64{"files": 4096, "cache": 667, "code_cache": 667, "other": 667}
	for _, k := range saveKindWords {
		if kinds[k] != want[k] {
			t.Errorf("kind %s = %d, want %d (all %v)", k, kinds[k], want[k], kinds)
		}
	}
	var parts int64
	for _, k := range []string{"cache", "code_cache", "other"} {
		parts += kinds[k]
	}
	if parts > 2001 {
		t.Errorf("the group's parts sum to %d, over its 2001 fresh bytes", parts)
	}
	one, two := pkgs["com.example.one"], pkgs["com.example.two"]
	if one == nil || two == nil || one.bytes != 4096+667 || one.kinds["files"] != 4096 || one.kinds["cache"] != 667 ||
		two.bytes != 667 || two.kinds["code_cache"] != 667 {
		t.Errorf("by package: %v %v", one, two)
	}
	if len(pkgs) != 2 {
		t.Errorf("a package-less member was ranked: %v", pkgs)
	}
	if k, p := attributeFresh(nil, fresh); len(k) != 0 || len(p) != 0 {
		t.Errorf("no accounting attributed %v %v", k, p)
	}
}

// A deferred file (an on-demand APK in NOWHERE_DEFER_LIST, as roamd's #apps push names them) is ranked by its package,
// with no name in the record, while the manifest's per-package accounting (single) still leaves it out.
func TestSealWriterSaveKindsDeferredApk(t *testing.T) {
	gcReset(t)
	dk := gcDK(t.Name())
	src := t.TempDir()
	apk := make([]byte, 64<<10)
	for i := range apk {
		apk[i] = byte(i*13 + i/257)
	}
	iwrite(t, src, "com.example.ondemand/base.apk", apk)
	dp := filepath.Join(t.TempDir(), "defer")
	if err := os.WriteFile(dp, []byte("com.example.ondemand/base.apk\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("NOWHERE_DEFER_LIST", dp)
	state := t.TempDir()
	t.Setenv("NOWHERE_PUSH_STAT", filepath.Join(state, "pushstat.apps"))
	sc := newFileScanCache(dk)
	sc.setSealWriterSince(time.Now().Add(-time.Hour))
	_, acct, fresh := skWalk(t, src, sc, map[string][]byte{})
	if len(acct.singleKind) == 0 {
		t.Fatal("the APK was not chunked into the deferred region")
	}
	for i := range acct.singleKind {
		if _, ok := acct.single[i]; ok {
			t.Errorf("deferred chunk %d entered the manifest's per-package accounting", i)
		}
	}
	writeSaveKindsFromEnv(measureSaveKinds(acct, fresh))
	rec, _ := os.ReadFile(filepath.Join(state, "save-kinds.apps"))
	if !strings.Contains(string(rec), "\nv=1 top 1=64:other\n") {
		t.Errorf("the deferred APK has no rank: %q", rec)
	}
	if strings.Contains(string(rec), "ondemand") || strings.Contains(string(rec), "apk") {
		t.Errorf("the record names the APK: %q", rec)
	}
}

// A group of many small files can weigh more than 4 GiB: span*w overflows int64, and the share must still hold.
func TestSealWriterSaveKindsLargeGroup(t *testing.T) {
	a := newPkgAcct()
	gs := groupSpan{start: 0, end: 3}
	gs.weighKind("com.example.huge", "com.example.huge/cache/a", 4<<30)
	gs.weighKind("com.example.huge", "com.example.huge/databases/b", 1<<30)
	a.groups = append(a.groups, gs)
	fresh := map[int]int64{0: 1 << 30, 1: 1 << 30, 2: 1 << 30} // 3 GiB sealed
	kinds, _ := attributeFresh(a, fresh)
	if kinds["cache"] != (3<<30)*4/5 || kinds["databases"] != (3<<30)/5 {
		t.Errorf("kinds = %v, want cache %d databases %d", kinds, int64(3<<30)*4/5, int64(3<<30)/5)
	}
	p := measureSaveKinds(a, fresh)
	if len(p.top) != 1 || p.top[0].kib != 3<<20 || p.top[0].kind != "cache" {
		t.Errorf("top = %v, want one package of %d KiB, cache", p.top, 3<<20)
	}
	if got := skShare(1<<62, 1<<62, 1<<62); got != 1<<62 {
		t.Errorf("skShare at 2^62 = %d", got)
	}
	for _, c := range [][3]int64{{0, 1, 1}, {1, 0, 1}, {1, 1, 0}, {1, 2, 1}, {-1, 1, 1}} {
		if got := skShare(c[0], c[1], c[2]); got != 0 {
			t.Errorf("skShare%v = %d, want 0", c, got)
		}
	}
}

// A package's share is taken once from its combined weight: 1,024 cache and 2,048 database bytes of a group that seals
// 1,024 bytes are 1 KiB for the app, not 341 + 682 bytes rounded down to 0 KiB.
func TestSealWriterSaveKindsMixedKindShare(t *testing.T) {
	a := newPkgAcct()
	gs := groupSpan{start: 0, end: 1}
	gs.weighKind("com.example.mixed", "com.example.mixed/cache/a", 1024)
	gs.weighKind("com.example.mixed", "com.example.mixed/databases/b", 2048)
	a.groups = append(a.groups, gs)
	p := measureSaveKinds(a, map[int]int64{0: 1024})
	if len(p.top) != 1 || p.top[0] != (saveKindsTop{kib: 1, kind: "databases"}) {
		t.Errorf("top = %v, want 1 KiB of databases", p.top)
	}
}

// (b) two pushes through the real walk: the first splits by the fixture's fresh chunks, the second (nothing changed)
// attributes nothing and so writes no record (NWP-20270104-14): the record stays push 1's, saves=1.
func TestSealWriterSaveKindsTwoPushes(t *testing.T) {
	gcReset(t)
	dk := gcDK(t.Name())
	src := t.TempDir()
	skFixture(t, src)
	old := time.Now().Add(-48 * time.Hour)
	swSetOld(t, src, old)
	state := t.TempDir()
	t.Setenv("NOWHERE_PUSH_STAT", filepath.Join(state, "pushstat.vault"))
	store := map[string][]byte{}

	sc := newFileScanCache(dk)
	sc.setSealWriterSince(old.Add(-time.Hour)) // every fixture file is changed since the baseline
	o, acct, fresh := skWalk(t, src, sc, store)
	if len(fresh) == 0 {
		t.Fatal("the first push sealed nothing afresh")
	}
	want, total := skWant(t, acct, fresh)
	p1 := measureSaveKinds(acct, fresh)
	var sum int64
	for _, k := range saveKindWords {
		if p1.kib[k] != want[k]>>10 {
			t.Errorf("push 1 kind %s = %d KiB, want %d", k, p1.kib[k], want[k]>>10)
		}
		sum += want[k]
	}
	if sum != total {
		t.Errorf("the kinds hold %d of the %d fresh bytes of regular files", sum, total)
	}
	if want["cache"] == 0 || want["databases"] == 0 || want["code_cache"] == 0 || want["other"] == 0 {
		t.Fatalf("the fixture did not reach every kind: %v", want)
	}
	files1 := map[string]int64{"cache": 40, "databases": 20, "code_cache": 5, "other": 1}
	for _, k := range saveKindWords {
		if int64(p1.files[k]) != files1[k] {
			t.Errorf("push 1 changed files %s = %d, want %d", k, p1.files[k], files1[k])
		}
	}
	if len(p1.top) != 4 || p1.top[0].kind != "other" || p1.top[0].kib != want["other"]>>10 {
		t.Errorf("push 1 top = %v, want the large file's package first", p1.top)
	}
	writeSaveKindsFromEnv(p1)
	gcRefresh(sc, o)
	recPath := filepath.Join(state, "save-kinds.vault")
	snap, err := os.ReadFile(recPath)
	if err != nil {
		t.Fatal(err)
	}

	sc2 := newFileScanCache(dk)
	sc2.setSealWriterSince(old.Add(time.Hour)) // nothing written since
	_, acct2, fresh2 := skWalk(t, src, sc2, store)
	if len(fresh2) != 0 {
		t.Errorf("an unchanged push sealed %d chunk(s) afresh", len(fresh2))
	}
	// NWP-20270104-14: the unchanged push attributed nothing, so it writes no record: the file is push 1's, byte for byte.
	writeSaveKindsFromEnv(measureSaveKinds(acct2, fresh2))
	b, err := os.ReadFile(recPath)
	if err != nil {
		t.Fatal(err)
	}
	if string(b) != string(snap) {
		t.Errorf("the unchanged push rewrote the record:\n got  %q\n want %q", b, snap)
	}
	lines := strings.Split(strings.TrimSuffix(string(b), "\n"), "\n")
	if !regexp.MustCompile(`^v=1 t=[0-9]+ saves=1 kib ` + regexp.QuoteMeta(skPairs(want, 10)) + `$`).MatchString(lines[0]) {
		t.Errorf("the push line after two pushes: %s, want push 1's with saves=1", lines[0])
	}
	wantSum := "v=1 sum kib " + skPairs(want, 10) + " files " + skPairs(files1, 0)
	if len(lines) < 3 || lines[1] != wantSum || !strings.HasPrefix(lines[2], "v=1 other kib ") {
		t.Errorf("the record after two pushes:\n got  %q\n want the sum %q, the other line", lines, wantSum)
	}
}

// (c) the line shapes, byte for byte, and any other line makes the key unreadable.
func TestSealWriterSaveKindsRecordShape(t *testing.T) {
	dir := t.TempDir()
	at := time.Unix(1767400000, 0)
	p := &saveKindsPush{
		kib:   map[string]int64{"cache": 1384, "code_cache": 2, "files": 3, "databases": 40, "shared_prefs": 5, "no_backup": 6, "other": 7},
		files: map[string]int{"cache": 1706, "databases": 9, "other": 1},
		top:   []saveKindsTop{{kib: 1200, kind: "cache"}, {kib: 30, kind: "databases"}},
	}
	writeSaveKinds(dir, "de", p, at)
	writeSaveKinds(dir, "de", &saveKindsPush{kib: map[string]int64{"cache": 10}, files: map[string]int{"cache": 2}}, at.Add(time.Minute))
	got, err := os.ReadFile(filepath.Join(dir, "save-kinds.de"))
	if err != nil {
		t.Fatal(err)
	}
	const want = "v=1 t=1767400060 saves=2 kib cache=10 code_cache=0 files=0 databases=0 shared_prefs=0 no_backup=0 other=0\n" +
		"v=1 sum kib cache=1394 code_cache=2 files=3 databases=40 shared_prefs=5 no_backup=6 other=7 " +
		"files cache=1708 code_cache=0 files=0 databases=9 shared_prefs=0 no_backup=0 other=1\n" + skOtherZero
	if string(got) != want {
		t.Errorf("the record:\n got  %q\n want %q", got, want)
	}
	if fi, err := os.Stat(filepath.Join(dir, "save-kinds.de")); err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("the record's mode: %v %v", fi, err)
	}
	if _, err := os.Stat(filepath.Join(dir, "save-kinds.de.tmp")); !os.IsNotExist(err) {
		t.Errorf("the temp file stayed: %v", err)
	}
	writeSaveKinds(dir, "vault", p, at)
	top, _ := os.ReadFile(filepath.Join(dir, "save-kinds.vault"))
	const wantTop = "v=1 t=1767400000 saves=1 kib cache=1384 code_cache=2 files=3 databases=40 shared_prefs=5 no_backup=6 other=7\n" +
		"v=1 sum kib cache=1384 code_cache=2 files=3 databases=40 shared_prefs=5 no_backup=6 other=7 " +
		"files cache=1706 code_cache=0 files=0 databases=9 shared_prefs=0 no_backup=0 other=1\n" + skOtherZero +
		"v=1 top 1=1200:cache\nv=1 top 2=30:databases\n"
	if string(top) != wantTop {
		t.Errorf("the record with top lines:\n got  %q\n want %q", top, wantTop)
	}
	status := map[string]string{}
	mergeSaveKinds(status, dir, false)
	if v := status["save_kinds_vault"]; v != strings.ReplaceAll(strings.TrimSuffix(wantTop, "\n"), "\n", ";") {
		t.Errorf("save_kinds_vault = %q", v)
	}
	if v := status["save_kinds_de"]; v != strings.ReplaceAll(strings.TrimSuffix(want, "\n"), "\n", ";") {
		t.Errorf("save_kinds_de = %q", v)
	}
	if len(status) != 2 {
		t.Errorf("keys for files that do not exist: %v", status)
	}
	good := strings.Split(strings.TrimSuffix(wantTop, "\n"), "\n")
	for label, bad := range map[string]string{
		"an extra field":   good[0] + " x=1\n" + good[1] + "\n" + good[2] + "\n",
		"a foreign line":   good[0] + "\n" + good[1] + "\n" + good[2] + "\nhello\n",
		"a name in a top":  good[0] + "\n" + good[1] + "\n" + good[2] + "\nv=1 top 1=3:com.example.app\n",
		"a skipped rank":   good[0] + "\n" + good[1] + "\n" + good[2] + "\n" + strings.Replace(good[3], "top 1=", "top 2=", 1) + "\n",
		"a blank line":     good[0] + "\n\n" + good[1] + "\n" + good[2] + "\n",
		"no sum line":      good[0] + "\n",
		"a kind missing":   strings.Replace(good[0], " other=7", "", 1) + "\n" + good[1] + "\n" + good[2] + "\n",
		"the words out of": strings.Replace(good[0], "cache=1384 code_cache=2", "code_cache=2 cache=1384", 1) + "\n" + good[1] + "\n" + good[2] + "\n",
		"over 2 KiB":       good[0] + "\n" + good[1] + "\n" + good[2] + "\n" + strings.Repeat("v=1 top 1=1:cache\n", 200),
	} {
		if err := os.WriteFile(filepath.Join(dir, "save-kinds.sys"), []byte(bad), 0o600); err != nil {
			t.Fatal(err)
		}
		status := map[string]string{}
		mergeSaveKinds(status, dir, false)
		if status["save_kinds_sys"] != "unreadable" {
			t.Errorf("%s: save_kinds_sys = %q, want unreadable", label, status["save_kinds_sys"])
		}
	}
	// A record that does not read starts the sum again: its text is never copied.
	writeSaveKinds(dir, "sys", &saveKindsPush{}, at)
	if b, _ := os.ReadFile(filepath.Join(dir, "save-kinds.sys")); !strings.HasPrefix(string(b), "v=1 t=1767400000 saves=1 kib ") {
		t.Errorf("after an unreadable record: %q", b)
	}
}

// (d) no package name in the record, the status keys or stdout.
func TestSealWriterSaveKindsNamesNoPackage(t *testing.T) {
	gcReset(t)
	dk := gcDK(t.Name())
	src := t.TempDir()
	skFixture(t, src)
	state := t.TempDir()
	t.Setenv("NOWHERE_PUSH_STAT", filepath.Join(state, "pushstat.apps"))
	sc := newFileScanCache(dk)
	sc.setSealWriterSince(time.Now().Add(-time.Hour))
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout := os.Stdout
	os.Stdout = w
	_, acct, fresh := skWalk(t, src, sc, map[string][]byte{})
	writeSaveKindsFromEnv(measureSaveKinds(acct, fresh))
	status := map[string]string{}
	mergeSaveKinds(status, state, false)
	os.Stdout = stdout
	w.Close()
	out, _ := io.ReadAll(r)
	rec, _ := os.ReadFile(filepath.Join(state, "save-kinds.apps"))
	if !strings.Contains(string(rec), "v=1 top 4=") {
		t.Fatalf("the record ranks fewer than the fixture's four packages: %q", rec)
	}
	var keys []string
	for k, v := range status {
		keys = append(keys, k+"="+v)
	}
	for pkg := range skPkgs {
		// app_webview is not searched for: it is a fixed word of saveOtherWords since NWP-20270104-13, the WebView
		// engine's own folder name and no app's. TestSealWriterSaveKindsOtherNamesNothing searches for an app_ folder.
		for _, part := range []string{pkg, strings.TrimPrefix(pkg, "com.example."), "big"} {
			for where, text := range map[string]string{"the record": string(rec), "the status": strings.Join(keys, "\n"), "stdout": string(out)} {
				if strings.Contains(text, part) {
					t.Errorf("%s names %q: %s", where, part, text)
				}
			}
		}
	}
	if !strings.HasPrefix(status["save_kinds_apps"], "v=1 t=") {
		t.Errorf("save_kinds_apps = %q", status["save_kinds_apps"])
	}
}

// (e) device scope sets nothing and drops a caller-sent key.
func TestSealWriterSaveKindsDeviceScope(t *testing.T) {
	dir := t.TempDir()
	writeSaveKinds(dir, "media", &saveKindsPush{}, time.Unix(1767400000, 0))
	status := map[string]string{"save_kinds_media": "v=1 forged", "save_kinds_x": "1", "other": "kept"}
	mergeSaveKinds(status, dir, true)
	if len(status) != 1 || status["other"] != "kept" {
		t.Errorf("device scope left %v", status)
	}
	status = map[string]string{"save_kinds_vault": "forged"}
	mergeSaveKinds(status, dir, false)
	if _, ok := status["save_kinds_vault"]; ok || !strings.HasPrefix(status["save_kinds_media"], "v=1 t=1767400000 saves=1 ") {
		t.Errorf("session scope: %v", status)
	}
	mergeSaveKinds(nil, dir, false) // a nil map: no panic
}

// (f) a pushstat path of an unknown label, or another name, writes nothing. The pushes attribute a KiB, since a push
// that attributed nothing writes no record whatever its label (NWP-20270104-14).
func TestSealWriterSaveKindsUnknownLabel(t *testing.T) {
	dir := t.TempDir()
	one := skKindsPush(1, 0, 0, 0, 0, 0, 0)
	for _, name := range []string{"pushstat.bogus", "pushstat.", "pushstat.vault.x", "seal-split", "vault"} {
		t.Setenv("NOWHERE_PUSH_STAT", filepath.Join(dir, name))
		writeSaveKindsFromEnv(one)
	}
	t.Setenv("NOWHERE_PUSH_STAT", "")
	writeSaveKindsFromEnv(one)
	if ents, _ := os.ReadDir(dir); len(ents) != 0 {
		t.Errorf("an unknown label wrote %v", ents)
	}
	for _, l := range saveKindsLabels {
		t.Setenv("NOWHERE_PUSH_STAT", filepath.Join(dir, "pushstat."+l))
		writeSaveKindsFromEnv(one)
	}
	if ents, _ := os.ReadDir(dir); len(ents) != len(saveKindsLabels) {
		t.Errorf("the five labels wrote %v", ents)
	}
	removeSaveKinds(dir)
	if ents, _ := os.ReadDir(dir); len(ents) != 0 {
		t.Errorf("removeSaveKinds left %v", ents)
	}
	os.WriteFile(filepath.Join(dir, "save-kinds.vault.tmp"), nil, 0o600)
	os.WriteFile(filepath.Join(dir, "pushstat.vault"), nil, 0o600)
	removeSaveKinds(dir)
	if ents, _ := os.ReadDir(dir); len(ents) != 1 || ents[0].Name() != "pushstat.vault" {
		t.Errorf("removeSaveKinds: %v", ents)
	}
}

// pushProfile's wiring, pinned in its source: the fresh map is written in sealChunk's fresh-seal arm only, the
// measurement is taken beside attributePkgBytes and written beside the push stat.
func TestSealWriterSaveKindsFreshArm(t *testing.T) {
	src := skSource(t, "main.go")
	if n := strings.Count(src, "freshOf["); n != 1 {
		t.Errorf("main.go writes freshOf at %d site(s), want 1: sealChunk's fresh-seal arm", n)
	}
	arm := regexp.MustCompile(`if sealedLen > 0 \{\n\t+sizeOf\[h\] = sealedLen\n\t+freshOf\[i\] = sealedLen `)
	if !arm.MatchString(src) {
		t.Error("freshOf is not written in the sealedLen > 0 arm of sealChunk")
	}
	cached := regexp.MustCompile(`(?s)cachedChunk := func\(h string\) int \{.*?\n\t\}\n`).FindString(src)
	if cached == "" || strings.Contains(cached, "freshOf") {
		t.Errorf("cachedChunk counts a reused chunk as fresh: %q", cached)
	}
	if !strings.Contains(src, "pkgBytes := attributePkgBytes(acct, essIdx, sizes)\n") ||
		strings.Count(src, "skPush = measureSaveKinds(acct, freshOf)\n") != 1 {
		t.Error("the measurement is not taken beside attributePkgBytes")
	}
	if !regexp.MustCompile(`writePushStatFromEnv\(statT0\)\n\t+writeSaveKindsFromEnv\(skPush\)`).MatchString(src) {
		t.Error("the record is not written beside writePushStatFromEnv")
	}
}

// Both sign-in sites remove the departed session's records beside forgetShrinkIntents, after resetSealSignals. In
// handleRoamIn the call does not sit directly after resetSealSignals: TestAnrSnapshot_TakenWhereASessionBeginsAndOnlyThere
// pins what may stand between the markRoamSession error block and recordAnrSeen.
func TestSealWriterSaveKindsSignInRemoval(t *testing.T) {
	src := skSource(t, "main.go")
	re := regexp.MustCompile(`\n\t+removeSaveKinds\(dest\)\n(?:\t+//[^\n]*\n)*\t+forgetShrinkIntents\(dest\)\n`)
	if n := len(re.FindAllString(src, -1)); n != 2 {
		t.Errorf("removeSaveKinds(dest) precedes forgetShrinkIntents at %d sign-in site(s), want 2", n)
	}
	for _, fn := range []string{"handleRoamIn", "handleRoamInOffline"} {
		body := fileFuncBody(t, "main.go", fn)
		r, k := strings.Index(body, "resetSealSignals()"), strings.Index(body, "removeSaveKinds(dest)")
		if r < 0 || k < r {
			t.Errorf("%s must remove the save-kinds records after resetSealSignals", fn)
		}
	}
}

// NWP-20270104-13: the "other" kind split by folder shape (saveOtherOf), in the record's third line.

// skOtherZero is the other line of a push that attributed nothing to the "other" kind, on a record with no other sum.
const skOtherZero = "v=1 other kib webcache=0 app_webview=0 app_chrome=0 app_other=0 nopkg=0 rest=0 " +
	"sum kib webcache=0 app_webview=0 app_chrome=0 app_other=0 nopkg=0 rest=0 " +
	"files webcache=0 app_webview=0 app_chrome=0 app_other=0 nopkg=0 rest=0\n"

func skOtherPairs(m map[string]int64, shift uint) string {
	out := []string{}
	for _, w := range saveOtherWords {
		out = append(out, fmt.Sprintf("%s=%d", w, m[w]>>shift))
	}
	return strings.Join(out, " ")
}

// (a) each word, held and Android/data rels included; a near-miss name is not the word it resembles.
func TestSealWriterSaveKindsOtherOf(t *testing.T) {
	const hold = "com.nowhere.chooser/.nowhere-odhold/"
	cases := []struct{ rel, want string }{
		{"com.example.app/app_webview/Default/Cache/x", "webcache"},
		{"com.example.app/app_webview/Default/HTTP Cache/x", "webcache"},
		{"com.example.app/app_webview/Default/Code Cache/js/x", "webcache"},
		{"com.example.app/app_chrome/Default/GPUCache/x", "webcache"},
		{"com.example.app/app_chrome/GrShaderCache/x", "webcache"},
		{"com.example.app/app_textures/ShaderCache/x", "webcache"},
		{"com.example.app/app_webview/Default/Service Worker/CacheStorage/x", "webcache"},
		{"com.example.app/app_webview/Local Storage/x", "app_webview"},
		{"com.example.app/app_webview/Default/Cachex/x", "app_webview"},
		{"com.example.app/app_webview/Default/XCache/x", "app_webview"},
		{"com.example.app/app_chrome/Default/Cookies", "app_chrome"},
		{"com.example.app/app_textures/x", "app_other"},
		{"com.example.app/app_webviewx/a", "app_other"},
		{"com.example.app/app_chromex/a", "app_other"},
		{"com.example.app/app_/a", "app_other"},
		{"DCIM/a.jpg", "nopkg"},
		{"Download/app_webview/Cache/a", "nopkg"},
		{"Android", "nopkg"},
		{"", "nopkg"},
		{"com.example.app/lib/x", "rest"},
		{"com.example.app/oat/arm64/base.odex", "rest"},
		{"com.example.app/Cache/x", "rest"},
		{"com.example.app", "rest"},
		{hold + "com.example.held/app_webview/Default/Cache/x", "webcache"},
		{hold + "com.example.held/app_webview/x", "app_webview"},
		{hold + "com.example.held/app_chrome/x", "app_chrome"},
		{hold + "com.example.held/app_textures/x", "app_other"},
		{hold + "com.example.held/lib/x", "rest"},
		{"Android/data/" + hold + "com.example.held/app_webview/HTTP Cache/x", "webcache"},
		{"Android/data/" + hold + "com.example.held/app_chrome/x", "app_chrome"},
		{"Android/data/com.example.app/app_webview/GPUCache/x", "webcache"},
		{"Android/data/com.example.app/app_webview/x", "app_webview"},
		{"Android/data/com.example.app/app_other_thing/x", "app_other"},
		{"Android/obb/com.example.app/main.obb", "rest"},
	}
	for _, c := range cases {
		if saveKindOf(c.rel) != "other" {
			t.Errorf("fixture %q is of kind %q, not other", c.rel, saveKindOf(c.rel))
		}
		if got := saveOtherOf(c.rel); got != c.want {
			t.Errorf("saveOtherOf(%q) = %q, want %q", c.rel, got, c.want)
		}
	}
	if got := strings.Join(saveOtherWords, " "); got != "webcache app_webview app_chrome app_other nopkg rest" {
		t.Errorf("the print order is %q", got)
	}
	if got := strings.Join(saveKindWords, " "); got != "cache code_cache files databases shared_prefs no_backup other" {
		t.Errorf("the kinds changed: %q", got)
	}
}

// The fixture of the other split: a large file under app_webview/Default/HTTP Cache, a group of app_chrome files beside
// databases (so a group's other share is over all its kinds), a group of app_textures files beside lib files, and a
// media folder. Each map: the fixture's plaintext bytes by word, then its regular files by word.
func skOtherFixture(t *testing.T, src string) (weights map[string]int64, files map[string]int64) {
	t.Helper()
	weights, files = map[string]int64{}, map[string]int64{}
	put := func(rel, word string, b []byte) {
		iwrite(t, src, rel, b)
		if word != "" {
			weights[word] += int64(len(b))
			files[word]++
		}
	}
	for i := 0; i < 30; i++ {
		put(fmt.Sprintf("com.example.chrome/app_chrome/Default/c%02d", i), "app_chrome", []byte(strings.Repeat(fmt.Sprintf("chrome %02d; ", i), 400)))
	}
	for i := 0; i < 10; i++ {
		put(fmt.Sprintf("com.example.chrome/databases/d%02d", i), "", []byte(strings.Repeat(fmt.Sprintf("chrome db %02d; ", i), 300)))
	}
	for i := 0; i < 20; i++ {
		put(fmt.Sprintf("com.example.textures/app_textures/t%02d", i), "app_other", []byte(strings.Repeat(fmt.Sprintf("texture %02d; ", i), 350)))
	}
	for i := 0; i < 5; i++ {
		put(fmt.Sprintf("com.example.textures/lib/l%02d", i), "rest", []byte(strings.Repeat(fmt.Sprintf("lib %02d; ", i), 500)))
	}
	for i := 0; i < 8; i++ {
		put(fmt.Sprintf("DCIM/p%02d.jpg", i), "nopkg", []byte(strings.Repeat(fmt.Sprintf("photo %02d; ", i), 300)))
	}
	big := make([]byte, 3*gcThreshold/2)
	for i := range big {
		big[i] = byte(i*11 + i/253)
	}
	iwrite(t, src, "com.example.web/app_webview/Default/HTTP Cache/big", big)
	files["webcache"]++
	return weights, files
}

// skOtherWant is what a push's fresh chunks give by word: each large chunk (singleKind: the fixture's one large file is
// the HTTP Cache file) to webcache, each group's fresh span pro rata by its other weights over all its kinds.
func skOtherWant(acct *pkgAcct, fresh map[int]int64) map[string]int64 {
	want := map[string]int64{}
	for i := range acct.singleKind {
		want["webcache"] += fresh[i]
	}
	for _, g := range acct.groups {
		var span, wsum int64
		for i := g.start; i < g.end; i++ {
			span += fresh[i]
		}
		for _, w := range g.kinds {
			wsum += w
		}
		for _, word := range saveOtherWords {
			if w := g.others[word]; w > 0 && wsum > 0 {
				want[word] += int64((float64(span) * float64(w)) / float64(wsum)) // rounds down (small figures)
			}
		}
	}
	return want
}

// skRecordLine returns the record's line starting with prefix.
func skRecordLine(t *testing.T, rec []byte, prefix string) string {
	t.Helper()
	for _, l := range strings.Split(string(rec), "\n") {
		if strings.HasPrefix(l, prefix) {
			return l
		}
	}
	t.Fatalf("the record has no %q line: %q", prefix, rec)
	return ""
}

// (b) two pushes through the real walk: the other line splits the fresh chunks by word, the words never exceed other=,
// and a second push after a change adds to the sum.
func TestSealWriterSaveKindsOtherWalk(t *testing.T) {
	gcReset(t)
	dk := gcDK(t.Name())
	src := t.TempDir()
	weights, files1 := skOtherFixture(t, src)
	old := time.Now().Add(-48 * time.Hour)
	swSetOld(t, src, old)
	state := t.TempDir()
	t.Setenv("NOWHERE_PUSH_STAT", filepath.Join(state, "pushstat.vault"))
	store := map[string][]byte{}

	sc := newFileScanCache(dk)
	sc.setSealWriterSince(old.Add(-time.Hour))
	o, acct, fresh := skWalk(t, src, sc, store)
	if len(acct.singleKind) == 0 {
		t.Fatal("the HTTP Cache file was not chunked as a large file")
	}
	got := map[string]int64{}
	for _, g := range acct.groups {
		for w, n := range g.others {
			got[w] += n
		}
	}
	for _, w := range saveOtherWords {
		if got[w] != weights[w] {
			t.Errorf("the groups weigh %s at %d bytes, the fixture's files at %d", w, got[w], weights[w])
		}
	}
	want1 := skOtherWant(acct, fresh)
	for _, w := range []string{"webcache", "app_chrome", "app_other", "nopkg", "rest"} {
		if want1[w] < 1<<10 {
			t.Fatalf("the fixture's fresh chunks give %s only %d bytes: %v", w, want1[w], want1)
		}
	}
	p1 := measureSaveKinds(acct, fresh)
	writeSaveKindsFromEnv(p1)
	rec1, _ := os.ReadFile(filepath.Join(state, "save-kinds.vault"))
	line := skRecordLine(t, rec1, "v=1 other ")
	wantLine := "v=1 other kib " + skOtherPairs(want1, 10) + " sum kib " + skOtherPairs(want1, 10) + " files " + skOtherPairs(files1, 0)
	if line != wantLine {
		t.Errorf("push 1's other line:\n got  %q\n want %q", line, wantLine)
	}
	var words int64
	for _, w := range saveOtherWords {
		words += p1.other[w]
	}
	if words > p1.kib["other"] || words == 0 {
		t.Errorf("the words sum to %d KiB, other= is %d", words, p1.kib["other"])
	}
	gcRefresh(sc, o)

	// One app_textures file changes: the second push reseals its group, and the sum adds the second push's figures.
	changed := []byte(strings.Repeat("texture changed; ", 4000))
	iwrite(t, src, "com.example.textures/app_textures/t03", changed)
	sc2 := newFileScanCache(dk)
	sc2.setSealWriterSince(old.Add(time.Hour))
	_, acct2, fresh2 := skWalk(t, src, sc2, store)
	want2 := skOtherWant(acct2, fresh2)
	if want2["app_other"] < 1<<10 {
		t.Fatalf("the change sealed only %d app_other bytes afresh", want2["app_other"])
	}
	writeSaveKindsFromEnv(measureSaveKinds(acct2, fresh2))
	rec2, _ := os.ReadFile(filepath.Join(state, "save-kinds.vault"))
	sum := map[string]int64{}
	for _, w := range saveOtherWords {
		sum[w] = want1[w]>>10 + want2[w]>>10
	}
	files := map[string]int64{}
	for w, n := range files1 {
		files[w] = n
	}
	files["app_other"]++
	wantLine2 := "v=1 other kib " + skOtherPairs(want2, 10) + " sum kib " + skOtherPairs(sum, 0) + " files " + skOtherPairs(files, 0)
	if line2 := skRecordLine(t, rec2, "v=1 other "); line2 != wantLine2 {
		t.Errorf("push 2's other line:\n got  %q\n want %q", line2, wantLine2)
	}
}

// (c) the other line byte for byte, its place in the record and its words.
func TestSealWriterSaveKindsOtherShape(t *testing.T) {
	dir := t.TempDir()
	at := time.Unix(1767400000, 0)
	p := &saveKindsPush{
		kib:        map[string]int64{"other": 900},
		files:      map[string]int{"other": 12},
		other:      map[string]int64{"webcache": 700, "app_webview": 100, "app_chrome": 50, "app_other": 30, "nopkg": 10, "rest": 8},
		otherFiles: map[string]int{"webcache": 5, "app_webview": 3, "app_chrome": 1, "app_other": 1, "nopkg": 1, "rest": 1},
		top:        []saveKindsTop{{kib: 880, kind: "other"}},
	}
	writeSaveKinds(dir, "apps", p, at)
	writeSaveKinds(dir, "apps", &saveKindsPush{other: map[string]int64{"webcache": 2}, otherFiles: map[string]int{"rest": 4}}, at.Add(time.Minute))
	rec, err := os.ReadFile(filepath.Join(dir, "save-kinds.apps"))
	if err != nil {
		t.Fatal(err)
	}
	const wantOther = "v=1 other kib webcache=2 app_webview=0 app_chrome=0 app_other=0 nopkg=0 rest=0 " +
		"sum kib webcache=702 app_webview=100 app_chrome=50 app_other=30 nopkg=10 rest=8 " +
		"files webcache=5 app_webview=3 app_chrome=1 app_other=1 nopkg=1 rest=5"
	lines := strings.Split(strings.TrimSuffix(string(rec), "\n"), "\n")
	if len(lines) != 3 || lines[2] != wantOther {
		t.Errorf("the record:\n got  %q\n want the other line third: %q", lines, wantOther)
	}
	status := map[string]string{}
	mergeSaveKinds(status, dir, false)
	if v := status["save_kinds_apps"]; v != strings.Join(lines, ";") {
		t.Errorf("save_kinds_apps = %q", v)
	}

	writeSaveKinds(dir, "media", p, at)
	rec, _ = os.ReadFile(filepath.Join(dir, "save-kinds.media"))
	good := strings.Split(strings.TrimSuffix(string(rec), "\n"), "\n")
	if len(good) != 4 || !strings.HasPrefix(good[2], "v=1 other kib webcache=700 ") || !strings.HasPrefix(good[3], "v=1 top 1=") {
		t.Fatalf("the record with a top line: %q", good)
	}
	for label, bad := range map[string]string{
		"no other line":         good[0] + "\n" + good[1] + "\n" + good[3] + "\n",
		"other after a top":     good[0] + "\n" + good[1] + "\n" + good[3] + "\n" + good[2] + "\n",
		"other before the sum":  good[0] + "\n" + good[2] + "\n" + good[1] + "\n" + good[3] + "\n",
		"a seventh word":        good[0] + "\n" + good[1] + "\n" + strings.Replace(good[2], " rest=8 sum", " rest=8 gpu=1 sum", 1) + "\n",
		"a word missing":        good[0] + "\n" + good[1] + "\n" + strings.Replace(good[2], " nopkg=10 rest=8 sum", " rest=8 sum", 1) + "\n",
		"the other line twice":  good[0] + "\n" + good[1] + "\n" + good[2] + "\n" + good[2] + "\n",
		"a folder name for one": good[0] + "\n" + good[1] + "\n" + strings.Replace(good[2], "app_other=30", "app_zzunique=30", 1) + "\n",
	} {
		if err := os.WriteFile(filepath.Join(dir, "save-kinds.sys"), []byte(bad), 0o600); err != nil {
			t.Fatal(err)
		}
		status := map[string]string{}
		mergeSaveKinds(status, dir, false)
		if status["save_kinds_sys"] != "unreadable" {
			t.Errorf("%s: save_kinds_sys = %q, want unreadable", label, status["save_kinds_sys"])
		}
	}

	// The largest record, every figure 18 digits and ten top lines, still fits saveKindsMax and reads. Each sum is
	// the previous record's half plus this push's half, so it stays 18 digits too.
	const big, half = 999999999999999999, 499999999999999999
	all := func(words []string) map[string]int64 {
		m := map[string]int64{}
		for _, w := range words {
			m[w] = half
		}
		return m
	}
	n := map[string]int{}
	for _, w := range saveKindWords {
		n[w] = half
	}
	on := map[string]int{}
	for _, w := range saveOtherWords {
		on[w] = half
	}
	prev := strings.Split(strings.TrimSuffix(fmt.Sprintf("v=1 t=%d saves=%d kib %s\nv=1 sum kib %s files %s\n"+
		"v=1 other kib %s sum kib %s files %s\n", int64(big), int64(big)-1, saveKindsPairs(all(saveKindWords)),
		saveKindsPairs(all(saveKindWords)), saveKindsPairs(all(saveKindWords)), saveOtherPairs(all(saveOtherWords)),
		saveOtherPairs(all(saveOtherWords)), saveOtherPairs(all(saveOtherWords))), "\n"), "\n")
	tops := []saveKindsTop{}
	for i := 0; i < saveKindsTopN; i++ {
		tops = append(tops, saveKindsTop{kib: big, kind: "shared_prefs"})
	}
	max := saveKindsRecord(prev, &saveKindsPush{kib: all(saveKindWords), files: n, other: all(saveOtherWords), otherFiles: on, top: tops}, time.Unix(big, 0))
	if !strings.Contains(max, "=999999999999999998 ") || len(max) > saveKindsMax || saveKindsLines(max) == nil {
		t.Errorf("the largest record is %d bytes (max %d), readable %v: %q", len(max), saveKindsMax, saveKindsLines(max) != nil, max)
	}
}

// (d) neither a package name nor an app_ folder's own name reaches the record, the status keys or stdout.
func TestSealWriterSaveKindsOtherNamesNothing(t *testing.T) {
	gcReset(t)
	dk := gcDK(t.Name())
	src := t.TempDir()
	skOtherFixture(t, src)
	for i := 0; i < 12; i++ {
		iwrite(t, src, fmt.Sprintf("com.example.zzpkg/app_zzunique/z%02d", i), []byte(strings.Repeat(fmt.Sprintf("zz %02d; ", i), 300)))
	}
	state := t.TempDir()
	t.Setenv("NOWHERE_PUSH_STAT", filepath.Join(state, "pushstat.de"))
	sc := newFileScanCache(dk)
	sc.setSealWriterSince(time.Now().Add(-time.Hour))
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout := os.Stdout
	os.Stdout = w
	_, acct, fresh := skWalk(t, src, sc, map[string][]byte{})
	writeSaveKindsFromEnv(measureSaveKinds(acct, fresh))
	status := map[string]string{}
	mergeSaveKinds(status, state, false)
	os.Stdout = stdout
	w.Close()
	out, _ := io.ReadAll(r)
	rec, _ := os.ReadFile(filepath.Join(state, "save-kinds.de"))
	if !strings.Contains(string(rec), "\nv=1 other kib ") || !strings.HasPrefix(status["save_kinds_de"], "v=1 t=") {
		t.Fatalf("no record to search: %q %v", rec, status)
	}
	var keys []string
	for k, v := range status {
		keys = append(keys, k+"="+v)
	}
	for _, part := range []string{"com.example", "chrome.", "textures", "zzpkg", "zzunique", "app_textures", "HTTP", "Default", "DCIM", "big"} {
		for where, text := range map[string]string{"the record": string(rec), "the status": strings.Join(keys, "\n"), "stdout": string(out)} {
			if strings.Contains(text, part) {
				t.Errorf("%s names %q: %s", where, part, text)
			}
		}
	}
}

// NWP-20270104-14: the day summary's save line carries that run's sealed KiB by kind.

// skKindsPush is a push of the given KiB per kind, in saveKindWords' order, with one changed file per kind.
func skKindsPush(kib ...int64) *saveKindsPush {
	p := &saveKindsPush{kib: map[string]int64{}, files: map[string]int{}}
	for i, k := range saveKindWords {
		p.kib[k] = kib[i]
		p.files[k] = 1
	}
	return p
}

// skRecord writes a record through writeSaveKinds and sets its mtime.
func skRecord(t *testing.T, dest, label string, p *saveKindsPush, mtime time.Time) {
	t.Helper()
	writeSaveKinds(dest, label, p, mtime)
	if err := os.Chtimes(filepath.Join(dest, saveKindsPrefix+label), mtime, mtime); err != nil {
		t.Fatal(err)
	}
}

// (a) the save line's kinds: this run's records summed by kind, byte for byte; an older record, a missing one, an
// unreadable one of this run and a reply outside sealSplitVerdicts each as the rule says.
func TestSealWriterSaveKindsDaySummaryLine(t *testing.T) {
	dest := dsSetup(t, "sktest-ds1", "1401", 1401*100000+10123)
	dsMarkerOn(t, "1401")
	t0 := time.Now().Round(0)
	fresh := t0.Add(time.Second)
	dsSplit(t, dest, dsSplitBody, fresh)
	// A first save's records, older than t0: an earlier run's, not summed.
	skRecord(t, dest, "media", skKindsPush(9000, 9000, 9000, 9000, 9000, 9000, 9000), t0.Add(-time.Hour))
	skRecord(t, dest, "vault", skKindsPush(1000, 5, 0, 0, 0, 0, 0), t0.Add(-time.Hour))
	// This run's two pushes: vault (a second push over the earlier one, so its sum line holds both) and de.
	skRecord(t, dest, "vault", skKindsPush(1706, 20, 300, 41, 2, 0, 7), fresh)
	skRecord(t, dest, "de", skKindsPush(4, 1, 10, 3, 1, 9, 0), fresh)
	got := dsSave(t, dest, "1401", "OK", t0)
	wantEnd := " rc=ok kib=2069 kinds=1710,21,310,44,3,9,7\n"
	if !strings.HasSuffix(got, wantEnd) || !regexp.MustCompile(`^v=1 t=1800000000 ev=save ms=[0-9]+ rc=ok kib=2069 kinds=`).MatchString(got) {
		t.Errorf("two records of this run: %q, want a save line ending %q", got, wantEnd)
	}
	if got := daySummarySaveKinds(dest, t0, "OK"); got != "1710,21,310,44,3,9,7" {
		t.Errorf("daySummarySaveKinds = %q, want this run's push lines summed, the older media record left out", got)
	}
	// A reply that is not a verdict roamd's out arm wrote reads no record.
	for out, rc := range map[string]string{"ERR-TIMEOUT": "timeout", workerBusy: "busy", "SKIP-SUPERSEDED": "err"} {
		if got := dsSave(t, dest, "1401", out, t0); !strings.HasSuffix(got, " rc="+rc+" kib=- kinds=-\n") {
			t.Errorf("reply %q with records of this run: %q, want kinds=-", out, got)
		}
	}
	// An unreadable record of this run makes the whole field "-".
	p := filepath.Join(dest, saveKindsPrefix+"sys")
	skRecord(t, dest, "sys", skKindsPush(1, 1, 1, 1, 1, 1, 1), fresh)
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, append(b, "v=1 junk\n"...), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(p, fresh, fresh); err != nil {
		t.Fatal(err)
	}
	if got := dsSave(t, dest, "1401", "OK", t0); !strings.HasSuffix(got, " rc=ok kib=2069 kinds=-\n") {
		t.Errorf("an unreadable record of this run: %q, want kinds=-", got)
	}
	// No record at all.
	dest2 := t.TempDir()
	if got := dsSave(t, dest2, "1401", "OK", t0); !strings.HasSuffix(got, " rc=ok kib=- kinds=-\n") {
		t.Errorf("no record: %q, want kinds=-", got)
	}
}

// (b) the save line's shapes: kinds only after kib, "-" or exactly seven numbers of at most 15 digits.
func TestSealWriterSaveKindsDaySummaryShape(t *testing.T) {
	n15 := strings.Repeat("9", 15)
	for _, l := range []string{
		"v=1 t=1 ev=save ms=1 rc=ok",
		"v=1 t=1 ev=save ms=1 rc=ok kib=2069",
		"v=1 t=1 ev=save ms=1 rc=ok kib=- kinds=-",
		"v=1 t=1 ev=save ms=1 rc=ok kib=2069 kinds=-",
		"v=1 t=1 ev=save ms=1 rc=partial kib=2069 kinds=1710,21,310,44,3,9,7",
		"v=1 t=1 ev=save ms=1 rc=ok kib=1 kinds=" + strings.TrimSuffix(strings.Repeat(n15+",", 7), ","),
	} {
		if _, ok := daySummaryLineT(l); !ok {
			t.Errorf("%q does not read", l)
		}
	}
	for _, l := range []string{
		"v=1 t=1 ev=save ms=1 rc=ok kinds=-",
		"v=1 t=1 ev=save ms=1 rc=ok kinds=1,2,3,4,5,6,7",
		"v=1 t=1 ev=save ms=1 rc=ok kinds=- kib=1",
		"v=1 t=1 ev=save ms=1 rc=ok kib=1 kinds=1,2,3,4,5,6",
		"v=1 t=1 ev=save ms=1 rc=ok kib=1 kinds=1,2,3,4,5,6,7,8",
		"v=1 t=1 ev=save ms=1 rc=ok kib=1 kinds=1,2,3,4,5,6," + n15 + "9",
		"v=1 t=1 ev=save ms=1 rc=ok kib=1 kinds=1,2,3,x,5,6,7",
		"v=1 t=1 ev=save ms=1 rc=ok kib=1 kinds=",
		"v=1 t=1 ev=save ms=1 rc=ok kib=1 kinds=-,-,-,-,-,-,-",
		"v=1 t=1 ev=save ms=1 rc=ok kib=1 kinds=1,2,3,4,5,6,7 x=1",
	} {
		if _, ok := daySummaryLineT(l); ok {
			t.Errorf("%q reads", l)
		}
	}
}

// (c) a push that attributed nothing writes no record, and leaves an existing one as it was.
func TestSealWriterSaveKindsUnchangedNoRecord(t *testing.T) {
	state := t.TempDir()
	t.Setenv("NOWHERE_PUSH_STAT", filepath.Join(state, "pushstat.de"))
	p := filepath.Join(state, saveKindsPrefix+"de")
	zero := skKindsPush(0, 0, 0, 0, 0, 0, 0)
	zero.files = map[string]int{}
	for _, c := range []struct {
		what string
		p    *saveKindsPush
	}{{"a nil push", nil}, {"an all-zero push", zero}, {"an empty push", &saveKindsPush{}}} {
		writeSaveKindsFromEnv(c.p)
		if _, err := os.Stat(p); !os.IsNotExist(err) {
			t.Errorf("%s left a record (%v)", c.what, err)
		}
	}
	writeSaveKindsFromEnv(skKindsPush(3, 0, 0, 0, 0, 0, 0))
	old := time.Now().Add(-time.Hour).Round(time.Second)
	if err := os.Chtimes(p, old, old); err != nil {
		t.Fatal(err)
	}
	snap, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range []*saveKindsPush{nil, zero} {
		writeSaveKindsFromEnv(c)
	}
	b, err := os.ReadFile(p)
	st, serr := os.Stat(p)
	if err != nil || serr != nil {
		t.Fatal(err, serr)
	}
	if string(b) != string(snap) || !st.ModTime().Equal(old) {
		t.Errorf("an unchanged push rewrote the record:\n got  %q (%v)\n want %q (%v)", b, st.ModTime(), snap, old)
	}
	if _, err := os.Stat(p + ".tmp"); !os.IsNotExist(err) {
		t.Errorf("an unchanged push left a temp file (%v)", err)
	}
}

// (d) the landed sign-out removes the records, beside daySummaryForget in the same block, after every arm that
// re-arms the session (a refused or failed sign-out keeps them).
func TestSealWriterSaveKindsSignOutRemoval(t *testing.T) {
	body := strings.Join(funcBody(t, skSource(t, "main.go"), "handleLogout"), "\n")
	re := regexp.MustCompile(`\n(\t+)daySummaryForget\(uid\)[^\n]*\n(?:\t+//[^\n]*\n)*(\t+)removeSaveKinds\(dest\)\n`)
	m := re.FindStringSubmatch(body)
	if m == nil || m[1] != m[2] {
		t.Fatal("handleLogout does not call removeSaveKinds(dest) right after daySummaryForget(uid), in the same block")
	}
	if n := strings.Count(body, "removeSaveKinds("); n != 1 {
		t.Errorf("handleLogout calls removeSaveKinds %d time(s), want once, at the landed sign-out", n)
	}
	r, k := strings.LastIndex(body, "rearmRoamSession("), strings.Index(body, "removeSaveKinds(dest)")
	if r < 0 || k < r {
		t.Errorf("removeSaveKinds(dest) must come after every arm that re-arms the session (rearmRoamSession)")
	}
}
