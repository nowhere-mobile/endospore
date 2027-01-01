package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"testing"
	"time"
)

// NWP-20261209-02: the per-unit content digest (pkg_sum.go, chunkManifest.PkgSum / PkgIdx). Every test drives the
// real pushProfile against the test store. A DK is random per vault (createVault), so every comparison inside one
// test uses ONE store and ONE vault, and seals again into it. test-pkg-sum.sh --mutate convicts a broken copy of each
// guard.

// pksEnv gives a test its own blob cache dir (so the scan and group caches persist between its seals) and no
// periodic full re-hash.
func pksEnv(t *testing.T) {
	t.Helper()
	t.Setenv("NOWHERE_BLOBCACHE", t.TempDir())
	t.Setenv("NOWHERE_SEAL_FULL_EVERY", "0")
	t.Setenv("NOWHERE_ONDEMAND_MEDIA", "0")
	t.Setenv("NOWHERE_DEFER_LIST", "")
	t.Setenv("NOWHERE_DROP_LIST", "")
	resetSealCaches()
}

// pksKnown marks every chunk of the head known-present, as the login restore seeds the blob cache on a device (the
// test store's postBlob marks nothing), so the scan and group caches can serve the next seal.
func pksKnown(t *testing.T, m chunkManifest) {
	t.Helper()
	for _, h := range m.Chunks {
		blobCacheAdd(h)
	}
}

// pksFirst seals dir as scope into a fresh store and vault and returns the store.
func pksFirst(t *testing.T, scope, dir string) string {
	t.Helper()
	base := newHTTPStore(t)
	createVault(base, strings.SplitN(scope, "#", 2)[0], unfPass)
	pksSeal(t, base, scope, dir)
	return base
}

// pksSeal seals dir as scope into base, requires it to land, and returns the head and the seal's output.
func pksSeal(t *testing.T, base, scope, dir string) (chunkManifest, string) {
	t.Helper()
	refused, why, out := unfSeal(t, base, scope, dir)
	if refused {
		t.Fatalf("the %s seal was refused (%s)\n%s", scope, why, out)
	}
	return headManifestOf(t, base, scope, unfPass), out
}

// pksRaw is the decrypted head as raw JSON fields.
func pksRaw(t *testing.T, base, scope string) map[string]json.RawMessage {
	t.Helper()
	key, mb, ok := resolveKey(base, scope, unfPass)
	if !ok {
		t.Fatalf("no %s head", scope)
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(unseal(key, mb)[len(cdcMagic):], &raw); err != nil {
		t.Fatalf("manifest parse: %v", err)
	}
	return raw
}

// pksIndexed requires the head to be indexed and returns its digests.
func pksIndexed(t *testing.T, m chunkManifest) map[string]string {
	t.Helper()
	sum, ok := pkgSumOf(m)
	if !ok || !m.PkgIdx {
		t.Fatalf("the head is not indexed (pidx %v, psum %v)", m.PkgIdx, m.PkgSum)
	}
	for u, d := range sum {
		if !isPsumHex(d) {
			t.Fatalf("unit %q has a malformed digest %q", u, d)
		}
	}
	return sum
}

// pksMoved is the sorted units whose digest differs between a and b (a unit in only one of them included).
func pksMoved(a, b map[string]string) []string {
	var out []string
	for u, d := range a {
		if b[u] != d {
			out = append(out, u)
		}
	}
	for u := range b {
		if _, ok := a[u]; !ok {
			out = append(out, u)
		}
	}
	sort.Strings(out)
	return out
}

func pksKeys(m map[string]string) []string {
	var out []string
	for u := range m {
		out = append(out, u)
	}
	sort.Strings(out)
	return out
}

// pksTouch rewrites rel with body and sets its mtime to at.
func pksTouch(t *testing.T, dir, rel string, body []byte, at time.Time) {
	t.Helper()
	p := filepath.Join(dir, filepath.FromSlash(rel))
	if err := os.WriteFile(p, body, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(p, at, at); err != nil {
		t.Fatal(err)
	}
}

// pksFlip changes one byte of rel in place (same size) and gives it a new mtime.
func pksFlip(t *testing.T, dir, rel string, at time.Time) {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	b[len(b)/2] ^= 0x5a
	pksTouch(t, dir, rel, b, at)
}

func pksStable(t *testing.T, scope string) {
	pksEnv(t)
	dir := psWrite(t, psFiles())
	base := pksFirst(t, scope, dir)
	m1 := headManifestOf(t, base, scope, unfPass)
	m2, _ := pksSeal(t, base, scope, dir)
	s1, s2 := pksIndexed(t, m1), pksIndexed(t, m2)
	if len(s1) == 0 {
		t.Fatal("the index holds no unit")
	}
	j1, _ := json.Marshal(m1.PkgSum)
	j2, _ := json.Marshal(m2.PkgSum)
	if string(j1) != string(j2) {
		t.Errorf("an unchanged tree sealed to a different psum:\n%s\n%s", j1, j2)
	}
	for _, u := range []string{psInst, psH1, psH2, chooserPkg} {
		if s2[u] == "" {
			t.Errorf("unit %q has no digest (psum %v)", u, s2)
		}
	}
}

func TestPkgSumStable(t *testing.T) {
	t.Run("vault", func(t *testing.T) { pksStable(t, "pkgsum1") })
	t.Run("de", func(t *testing.T) { pksStable(t, "pkgsum1de#de") })
}

func TestPkgSumMtimeOnly(t *testing.T) {
	pksEnv(t)
	const scope = "pkgsum2"
	const pkg = "com.example.mt"
	small := []byte(strings.Repeat("small-mt ", 300))
	big := ucRand(1209, int(sealFileThreshold())+4096)
	files := map[string][]byte{
		pkg + "/shared_prefs/s.xml": small,
		pkg + "/files/big.bin":      big,
		"com.example.other/f.txt":   []byte(strings.Repeat("other ", 200)),
	}
	dir := psWrite(t, files)
	base := pksFirst(t, scope, dir)
	m1 := headManifestOf(t, base, scope, unfPass)
	at := time.Now().Add(time.Hour)
	pksTouch(t, dir, pkg+"/shared_prefs/s.xml", small, at)
	pksTouch(t, dir, pkg+"/files/big.bin", big, at)
	tmp := filepath.Join(dir, pkg, "files", "tmp-gone")
	if err := os.WriteFile(tmp, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(tmp); err != nil {
		t.Fatal(err)
	}
	m2, _ := pksSeal(t, base, scope, dir)
	if reflect.DeepEqual(m1.Chunks, m2.Chunks) {
		t.Fatal("fixture: the chunks did not change, so the test proves nothing")
	}
	if mv := pksMoved(pksIndexed(t, m1), pksIndexed(t, m2)); len(mv) != 0 {
		t.Errorf("a same-bytes rewrite moved the digest of %v", mv)
	}
}

func TestPkgSumOneByte(t *testing.T) {
	pksEnv(t)
	const scope = "pkgsum3"
	const a, b = "com.example.a", "com.example.b"
	files := map[string][]byte{
		a + "/shared_prefs/a.xml": []byte(strings.Repeat("aaa ", 400)),
		a + "/files/big.bin":      ucRand(1210, int(sealFileThreshold())+4096),
		b + "/shared_prefs/b.xml": []byte(strings.Repeat("bbb ", 400)),
	}
	dir := psWrite(t, files)
	base := pksFirst(t, scope, dir)
	prev := pksIndexed(t, headManifestOf(t, base, scope, unfPass))
	at := time.Now().Add(time.Hour)
	steps := []struct {
		what, want string
		do         func()
	}{
		{"one byte of a small file", a, func() { pksFlip(t, dir, a+"/shared_prefs/a.xml", at) }},
		{"one byte of a large file", a, func() { pksFlip(t, dir, a+"/files/big.bin", at.Add(time.Second)) }},
		{"a mode change", b, func() {
			if err := os.Chmod(filepath.Join(dir, b, "shared_prefs", "b.xml"), 0o640); err != nil {
				t.Fatal(err)
			}
		}},
		// NWP-20261224-56: a restore gives folders its own modes, so a folder's mode is no part of an app's digest.
		{"a folder's mode change", "", func() {
			if err := os.Chmod(filepath.Join(dir, b, "shared_prefs"), 0o771); err != nil {
				t.Fatal(err)
			}
		}},
		{"a new empty folder", b, func() {
			if err := os.Mkdir(filepath.Join(dir, b, "empty"), 0o700); err != nil {
				t.Fatal(err)
			}
		}},
	}
	for _, s := range steps {
		s.do()
		m, _ := pksSeal(t, base, scope, dir)
		cur := pksIndexed(t, m)
		var want []string // "" moves nothing
		if s.want != "" {
			want = []string{s.want}
		}
		if mv := pksMoved(prev, cur); !reflect.DeepEqual(mv, want) {
			t.Errorf("%s: moved %q, want exactly %q", s.what, mv, want)
		}
		prev = cur
	}
}

func TestPkgSumCoverage(t *testing.T) {
	pksEnv(t)
	const scope = "pkgsum4"
	big := int(sealFileThreshold()) + 4096
	type ent struct {
		rel, unit string
		body      []byte
	}
	fixture := []ent{
		{"a-root.txt", "", []byte(strings.Repeat("loose ", 200))},
		{"b.mixed.pkg/files/m.txt", "", []byte(strings.Repeat("mixed ", 300))},
		{"b.mixed.pkg/zz-big.bin", "", ucRand(1211, big)},
		{"c.both.pkg/big.bin", "c.both.pkg", ucRand(1212, big)},
		{"c.both.pkg/shared_prefs/c.xml", "c.both.pkg", []byte(strings.Repeat("both ", 300))},
		{chooserPkg + "/files/own.txt", chooserPkg, []byte(strings.Repeat("own ", 300))},
		{psHold("d.held.pkg") + "/files/h.txt", "d.held.pkg", []byte(strings.Repeat("held ", 300))},
		{"tmp/x", "", []byte(strings.Repeat("dotless ", 300))},
	}
	files := map[string][]byte{}
	var rels []string
	for _, e := range fixture {
		files[e.rel] = e.body
		rels = append(rels, e.rel)
	}
	sort.Strings(rels)
	if rels[0] != "a-root.txt" {
		t.Fatalf("fixture: %q sorts before a-root.txt, so it would open the mixed group", rels[0])
	}
	dir := psWrite(t, files)
	base := pksFirst(t, scope, dir)
	m := headManifestOf(t, base, scope, unfPass)
	if _, ok := m.PkgSpan["b.mixed.pkg"]; ok {
		t.Fatalf("fixture: b.mixed.pkg has a span, so its group is not mixed (pspan %v)", m.PkgSpan)
	}
	if _, ok := m.PkgSpan["c.both.pkg"]; !ok {
		t.Fatalf("fixture: c.both.pkg has no span (pspan %v)", m.PkgSpan)
	}
	prev := pksIndexed(t, m)
	if got, want := pksKeys(prev), []string{"", "c.both.pkg", chooserPkg, "d.held.pkg"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("units %q, want %q", got, want)
	}
	at := time.Now().Add(time.Hour)
	for i, e := range fixture {
		pksFlip(t, dir, e.rel, at.Add(time.Duration(i)*time.Second))
		m, _ := pksSeal(t, base, scope, dir)
		cur := pksIndexed(t, m)
		if mv := pksMoved(prev, cur); !reflect.DeepEqual(mv, []string{e.unit}) {
			t.Errorf("a change to %s moved %q, want exactly [%q]", e.rel, mv, e.unit)
		}
		prev = cur
	}
}

var pksGroupLine = regexp.MustCompile(`group cache: (\d+) of (\d+) group\(s\) reused`)

// pksGroups is the (reused, total) of the seal's group cache line.
func pksGroups(t *testing.T, out string) (int, int) {
	t.Helper()
	g := pksGroupLine.FindStringSubmatch(out)
	if g == nil {
		t.Fatalf("no group cache line in:\n%s", out)
	}
	a, _ := strconv.Atoi(g[1])
	b, _ := strconv.Atoi(g[2])
	return a, b
}

// pksStripHashes rewrites every scan and group cache file in dir without its content hashes: what an older build
// wrote.
func pksStripHashes(t *testing.T, dir string) {
	t.Helper()
	ents, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	n := 0
	for _, de := range ents {
		name := de.Name()
		scan, group := strings.HasPrefix(name, "scancache."), strings.HasPrefix(name, "groupcache.")
		if !scan && !group || strings.HasSuffix(name, ".tmp") {
			continue
		}
		p := filepath.Join(dir, name)
		b, err := os.ReadFile(p)
		if err != nil {
			t.Fatal(err)
		}
		var out []string
		for _, line := range strings.Split(string(b), "\n") {
			if line == "" {
				continue
			}
			if scan {
				var r scanRec
				if err := json.Unmarshal([]byte(line), &r); err != nil {
					t.Fatal(err)
				}
				r.E.H = ""
				nb, _ := json.Marshal(r)
				line = string(nb)
			} else {
				var r groupRec
				if err := json.Unmarshal([]byte(line), &r); err != nil {
					t.Fatal(err)
				}
				r.H = nil
				nb, _ := json.Marshal(r)
				line = string(nb)
			}
			out = append(out, line)
			n++
		}
		if err := os.WriteFile(p, []byte(strings.Join(out, "\n")+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if n == 0 {
		t.Fatal("fixture: no cache record to strip")
	}
}

func TestPkgSumCacheHit(t *testing.T) {
	pksEnv(t)
	const scope = "pkgsum5"
	files := psFiles()
	dir := psWrite(t, files)
	opens := 0
	orig := sealOpenFile
	sealOpenFile = func(p string) (*os.File, error) {
		if strings.HasPrefix(p, dir) {
			opens++
		}
		return orig(p)
	}
	t.Cleanup(func() { sealOpenFile = orig })
	base := pksFirst(t, scope, dir)
	first := headManifestOf(t, base, scope, unfPass)
	want := pksIndexed(t, first)
	pksKnown(t, first)
	if opens == 0 {
		t.Fatal("fixture: the first seal opened no file")
	}

	opens = 0
	m, out := pksSeal(t, base, scope, dir)
	if hit, total := pksGroups(t, out); opens != 0 || hit != total || total == 0 {
		t.Errorf("seal 2: %d file(s) opened, %d of %d group(s) reused; want 0 opened and every group reused", opens, hit, total)
	}
	if mv := pksMoved(want, pksIndexed(t, m)); len(mv) != 0 {
		t.Errorf("seal 2 (cache hits): the digest of %q moved", mv)
	}

	pksStripHashes(t, os.Getenv("NOWHERE_BLOBCACHE"))
	opens = 0
	m, out = pksSeal(t, base, scope, dir)
	if hit, _ := pksGroups(t, out); opens == 0 || hit != 0 {
		t.Errorf("seal 3 (records without hashes): %d file(s) opened, %d group(s) reused; want a read and no group reused", opens, hit)
	}
	if mv := pksMoved(want, pksIndexed(t, m)); len(mv) != 0 {
		t.Errorf("seal 3 (re-read): the digest of %q moved", mv)
	}

	opens = 0
	m, out = pksSeal(t, base, scope, dir)
	if hit, total := pksGroups(t, out); opens != 0 || hit != total {
		t.Errorf("seal 4: %d file(s) opened, %d of %d group(s) reused; want 0 opened and every group reused", opens, hit, total)
	}
	if mv := pksMoved(want, pksIndexed(t, m)); len(mv) != 0 {
		t.Errorf("seal 4 (cache hits again): the digest of %q moved", mv)
	}
}

func TestPkgSumUnindexed(t *testing.T) {
	good := "0123456789abcdef0123456789abcdef"
	t.Run("reader", func(t *testing.T) {
		cases := []struct {
			what string
			m    chunkManifest
			ok   bool
		}{
			{"no pidx (an old head)", chunkManifest{PkgSum: map[string]string{"com.example.a": good}}, false},
			{"upper-case hex", chunkManifest{PkgIdx: true, PkgSum: map[string]string{"com.example.a": strings.ToUpper(good)}}, false},
			{"31 chars", chunkManifest{PkgIdx: true, PkgSum: map[string]string{"com.example.a": good[:31]}}, false},
			{"not hex", chunkManifest{PkgIdx: true, PkgSum: map[string]string{"com.example.a": "g" + good[1:]}}, false},
			{"valid", chunkManifest{PkgIdx: true, PkgSum: map[string]string{"com.example.a": good, "": good}}, true},
			{"indexed, no unit", chunkManifest{PkgIdx: true}, true},
		}
		for _, c := range cases {
			sum, ok := pkgSumOf(c.m)
			if ok != c.ok {
				t.Errorf("%s: ok = %v, want %v", c.what, ok, c.ok)
			}
			if ok && sum == nil {
				t.Errorf("%s: ok with a nil map", c.what)
			}
		}
	})
	carry := func(t *testing.T, scope string, plant bool) (map[string]json.RawMessage, chunkManifest, chunkManifest, string) {
		pksEnv(t)
		all := ucUnion(ucAFiles(), ucBFiles(1<<20))
		base := pksFirst(t, scope, psWrite(t, all))
		first := headManifestOf(t, base, scope, unfPass)
		if pksIndexed(t, first)[ucB] == "" || len(first.PkgSpan[ucB]) == 0 {
			t.Fatalf("fixture: the first head has no digest or span for com.b (psum %v)", first.PkgSum)
		}
		if plant {
			ucPlantHead(t, base, scope, func(m *chunkManifest) { delete(m.PkgSum, ucB) })
		}
		t.Setenv("NOWHERE_UNFETCHED_LIST", unfList(t, ucB))
		m, out := pksSeal(t, base, scope, psWrite(t, ucAFiles()))
		ucLine(t, out, "1 package(s) carried by span, 0 left to the guard")
		return pksRaw(t, base, scope), first, m, out
	}
	// NWP-20261225-12: a unit carried unread with no digest is unknown, not missing (it gave no index before).
	t.Run("carried without a digest", pksUnknownCarry)
	t.Run("partial reader", pksPartReader)
	t.Run("deferred", pksUnknownDeferred)
	t.Run("carried with its digest", func(t *testing.T) {
		_, first, m, _ := carry(t, "pkgsum7", false)
		if got, want := pksIndexed(t, m)[ucB], first.PkgSum[ucB]; got != want {
			t.Errorf("the carried com.b digest is %q, want the first head's %q", got, want)
		}
	})
}

// NWP-20261225-12: a unit carried unread with no known digest is UNKNOWN, not missing. pksUnkPkgs are the frankel
// shape's 18 held packages; pksUnkFiles holds their small files.
var pksUnkPkgs = func() []string {
	var l []string
	for i := 1; i <= 18; i++ {
		l = append(l, "com.example.u"+fmt.Sprintf("%02d", i))
	}
	return l
}()

func pksUnkFiles(pkgs ...string) map[string][]byte {
	out := map[string][]byte{}
	for i, p := range pkgs {
		out[psHold(p)+"/shared_prefs/u.xml"] = []byte(strings.Repeat("held-"+p+" ", 200+i))
	}
	return out
}

// pksUnkSeal seals the tree files with carry unfetched into base and requires the carry to take every listed package.
func pksUnkSeal(t *testing.T, base, scope string, files map[string][]byte, carry []string) (map[string]json.RawMessage, string) {
	t.Helper()
	t.Setenv("NOWHERE_UNFETCHED_LIST", unfList(t, carry...))
	_, out := pksSeal(t, base, scope, psWrite(t, files))
	ucLine(t, out, strconv.Itoa(len(carry))+" package(s) carried by span, 0 left to the guard")
	return pksRaw(t, base, scope), out
}

// pksUnkHead requires a partial head: no pidx, punk exactly want, and psum holding ucA and none of want.
func pksUnkHead(t *testing.T, raw map[string]json.RawMessage, want []string) map[string]string {
	t.Helper()
	if _, ok := raw["pidx"]; ok {
		t.Errorf("the head holds pidx although %d unit(s) are unknown", len(want))
	}
	var unk []string
	if b, ok := raw["punk"]; !ok {
		t.Errorf("the head holds no punk")
	} else if err := json.Unmarshal(b, &unk); err != nil {
		t.Errorf("punk does not parse: %v", err)
	}
	if !reflect.DeepEqual(unk, want) {
		t.Errorf("punk = %q, want %q", unk, want)
	}
	var sum map[string]string
	if b, ok := raw["psum"]; !ok {
		t.Errorf("the head holds no psum, though every other unit has a digest")
	} else if err := json.Unmarshal(b, &sum); err != nil {
		t.Errorf("psum does not parse: %v", err)
	}
	if !isPsumHex(sum[ucA]) {
		t.Errorf("psum has no digest for %s: %v", ucA, sum)
	}
	for _, u := range want {
		if _, has := sum[u]; has {
			t.Errorf("unknown unit %s also has a digest", u)
		}
	}
	return sum
}

// pksUnkLine requires the pkg sum line's counts and no unit name in it.
func pksUnkLine(t *testing.T, out, want string) {
	t.Helper()
	var line string
	for _, l := range strings.Split(out, "\n") {
		if strings.Contains(l, "pkg sum index:") {
			line = l
		}
	}
	if !strings.Contains(line, want) {
		t.Errorf("the pkg sum line is %q, want it to hold %q", line, want)
	}
	if strings.Contains(line, "com.") {
		t.Errorf("the pkg sum line names a unit: %q", line)
	}
}

// pksUnknownCarry is P1-P3 (TestPkgSumUnindexed "carried without a digest").
func pksUnknownCarry(t *testing.T) {
	pksEnv(t)
	const scope = "pkgsumunk1"
	all := ucUnion(ucAFiles(), pksUnkFiles(pksUnkPkgs...))
	base := pksFirst(t, scope, psWrite(t, all))
	// frankel 0.5.62: the stored head was written by a build that did not index.
	ucPlantHead(t, base, scope, func(m *chunkManifest) { m.PkgSum, m.PkgIdx = nil, false })

	// P1: 18 packages carried unread from the unindexed head.
	raw, out := pksUnkSeal(t, base, scope, ucAFiles(), pksUnkPkgs)
	pksUnkHead(t, raw, pksUnkPkgs)
	pksUnkLine(t, out, " 0 without a digest, 18 unknown (NWP-20261209-02)")
	if t.Failed() {
		t.FailNow()
	}

	// P2: a later seal that reads one of them drops it from punk and digests it.
	read, rest := pksUnkPkgs[0], pksUnkPkgs[1:]
	raw, out = pksUnkSeal(t, base, scope, ucUnion(ucAFiles(), pksUnkFiles(read)), rest)
	sum := pksUnkHead(t, raw, rest)
	if !isPsumHex(sum[read]) {
		t.Errorf("the unit read this seal has no digest: %v", sum)
	}
	pksUnkLine(t, out, " 0 without a digest, 17 unknown (NWP-20261209-02)")

	// P3: carried again from that partial head, the units it lists unknown stay unknown, and the unit it knows keeps
	// the digest it holds there.
	raw, out = pksUnkSeal(t, base, scope, ucAFiles(), pksUnkPkgs)
	if got := pksUnkHead(t, raw, rest); got[read] != sum[read] {
		t.Errorf("the carried unit's digest is %q, want the partial head's %q", got[read], sum[read])
	}
	pksUnkLine(t, out, " 0 without a digest, 17 unknown (NWP-20261209-02)")

	// Every unit read again: the head is fully indexed, with no punk.
	t.Setenv("NOWHERE_UNFETCHED_LIST", "")
	_, out = pksSeal(t, base, scope, psWrite(t, all))
	m := headManifestOf(t, base, scope, unfPass)
	if len(m.PkgUnk) != 0 || !m.PkgIdx {
		t.Errorf("a seal that read every unit wrote pidx %v, punk %q", m.PkgIdx, m.PkgUnk)
	}
	pksUnkLine(t, out, " 0 without a digest, 0 unknown (NWP-20261209-02)")
}

// pksPartReader is P4 (TestPkgSumUnindexed "partial reader"): a head with neither pidx nor punk is unindexed; a
// malformed punk is not ok.
func pksPartReader(t *testing.T) {
	good := "0123456789abcdef0123456789abcdef"
	ps := map[string]string{"com.example.a": good, "": good}
	cases := []struct {
		what string
		m    chunkManifest
		ok   bool
		unk  int
	}{
		{"no pidx and no punk", chunkManifest{PkgSum: ps}, false, 0},
		{"no pidx, no psum, no punk", chunkManifest{}, false, 0},
		{"pidx", chunkManifest{PkgIdx: true, PkgSum: ps}, true, 0},
		{"pidx and punk", chunkManifest{PkgIdx: true, PkgSum: ps, PkgUnk: []string{"com.example.u"}}, false, 0},
		{"partial", chunkManifest{PkgSum: ps, PkgUnk: []string{"com.example.u", "com.example.v"}}, true, 2},
		{"partial, no psum", chunkManifest{PkgUnk: []string{"com.example.u"}}, true, 1},
		{"a punk unit with a digest", chunkManifest{PkgSum: ps, PkgUnk: []string{"com.example.a"}}, false, 0},
		{"unsorted", chunkManifest{PkgSum: ps, PkgUnk: []string{"com.example.v", "com.example.u"}}, false, 0},
		{"repeated", chunkManifest{PkgSum: ps, PkgUnk: []string{"com.example.u", "com.example.u"}}, false, 0},
		{"empty name", chunkManifest{PkgSum: ps, PkgUnk: []string{""}}, false, 0},
		{"malformed digest", chunkManifest{PkgSum: map[string]string{"com.example.a": good[:31]}, PkgUnk: []string{"com.example.u"}}, false, 0},
	}
	for _, c := range cases {
		sum, unk, ok := pkgSumPartOf(c.m)
		if ok != c.ok {
			t.Errorf("%s: ok = %v, want %v", c.what, ok, c.ok)
			continue
		}
		if ok && (sum == nil || len(unk) != c.unk) {
			t.Errorf("%s: sum %v, unk %v (want %d unknown)", c.what, sum, unk, c.unk)
		}
		if _, full := pkgSumOf(c.m); full && !c.m.PkgIdx {
			t.Errorf("%s: pkgSumOf reads a head with no pidx as fully indexed", c.what)
		}
	}
}

// pksUnknownDeferred is P5 (TestPkgSumUnindexed "deferred"): a deferred entry still gives no index at all, and no
// unknown list, though a unit is carried with no digest.
func pksUnknownDeferred(t *testing.T) {
	b := newPkgSumBuilder(pkgSumData, []byte("pkgsumunk5 dk"))
	b.add(entrySum{rel: ucA + "/f", typ: '0', mode: 0o600, size: 1, h: "0123456789abcdef0123456789abcdef", ok: true})
	sum, idx, missing := b.finish(pkgSumFinishIn{
		deferred: map[string]deferredFile{ucB + "/big": {}},
		excluded: map[string]bool{ucC: true},
		carried:  map[string][][2]int{ucC: {{0, 1}}},
	})
	if sum != nil || idx || missing != 1 || len(b.unknown()) != 0 {
		t.Errorf("a deferred entry: sum %v, idx %v, missing %d, unknown %q; want no index, 1 missing, none unknown", sum, idx, missing, b.unknown())
	}
	sum, idx, missing = b.finish(pkgSumFinishIn{excluded: map[string]bool{ucC: true}, carried: map[string][][2]int{ucC: {{0, 1}}}})
	if sum[ucA] == "" || idx || missing != 0 || !reflect.DeepEqual(b.unknown(), []string{ucC}) {
		t.Errorf("no deferred entry: sum %v, idx %v, missing %d, unknown %q; want a partial index", sum, idx, missing, b.unknown())
	}
}

func TestPkgSumKeys(t *testing.T) {
	pksEnv(t)
	const scope = "pkgsum8#keys"
	files := map[string][]byte{
		"com.a.app.keys": ucRand(1213, 900),
		"com.b.app.keys": ucRand(1214, 700),
		"notes.txt":      []byte("not a bundle"),
	}
	dir := psWrite(t, files)
	base := pksFirst(t, scope, dir)
	prev := pksIndexed(t, headManifestOf(t, base, scope, unfPass))
	if got, want := pksKeys(prev), []string{"", "com.a.app", "com.b.app"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("units %q, want %q", got, want)
	}
	pksFlip(t, dir, "com.a.app.keys", time.Now().Add(time.Hour))
	m, _ := pksSeal(t, base, scope, dir)
	if mv := pksMoved(prev, pksIndexed(t, m)); !reflect.DeepEqual(mv, []string{"com.a.app"}) {
		t.Errorf("a change to com.a.app.keys moved %q, want exactly [com.a.app]", mv)
	}
}

func TestPkgSumOtherScopes(t *testing.T) {
	noKeys := func(t *testing.T, raw map[string]json.RawMessage, what string) {
		t.Helper()
		for _, k := range []string{"psum", "pidx"} {
			if _, ok := raw[k]; ok {
				t.Errorf("%s: the head holds %q", what, k)
			}
		}
	}
	for _, scope := range []string{"pkgsum9m#media", "pkgsum9s#sys", "pkgsum9w#wallet"} {
		t.Run(scope, func(t *testing.T) {
			pksEnv(t)
			base := pksFirst(t, scope, psWrite(t, psFiles()))
			noKeys(t, pksRaw(t, base, scope), scope)
		})
	}
	t.Run("apps", func(t *testing.T) {
		pksEnv(t)
		const scope = "pkgsum9a#apps"
		base := pksFirst(t, scope, stageApps(t, "com.example.a", "com.example.b"))
		noKeys(t, pksRaw(t, base, scope), scope)
	})
	t.Run("fullseal", func(t *testing.T) {
		pksEnv(t)
		t.Setenv("NOWHERE_SEAL_FULL", "1")
		const scope = "pkgsum9f"
		base := pksFirst(t, scope, psWrite(t, psFiles()))
		noKeys(t, pksRaw(t, base, scope), "full-tar vault")
	})
	t.Run("vault unchanged but for psum", func(t *testing.T) {
		pksEnv(t)
		const scope = "pkgsum9v"
		dir := psWrite(t, psFiles())
		base := pksFirst(t, scope, dir)
		on := pksRaw(t, base, scope)
		for _, k := range []string{"psum", "pidx"} {
			if _, ok := on[k]; !ok {
				t.Fatalf("fixture: the vault head lacks %q", k)
			}
		}
		pkgSumOff = true
		t.Cleanup(func() { pkgSumOff = false })
		pksSeal(t, base, scope, dir)
		off := pksRaw(t, base, scope)
		noKeys(t, off, "vault with the digest off")
		for _, k := range []string{"claims", "labels", "gone"} {
			if _, ok := on[k]; ok {
				t.Fatalf("fixture: the head holds %q, which may differ between two seals", k)
			}
		}
		delete(on, "psum")
		delete(on, "pidx")
		if !reflect.DeepEqual(on, off) {
			for k := range on {
				if string(on[k]) != string(off[k]) {
					t.Errorf("field %q differs with the digest off", k)
				}
			}
			for k := range off {
				if _, ok := on[k]; !ok {
					t.Errorf("field %q appears with the digest off", k)
				}
			}
		}
	})
}
