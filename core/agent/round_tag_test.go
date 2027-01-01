package main

// NWP-20261217-06: the round tag (round_tag.go), on slice 1b's handset model (converge_test.go). Each test has its own
// profile name, store, NOWHERE_STATE and unit-id file per phone.

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// rtWorld is cvWorldFrom with a #media tree (and a #sys tree) on every phone. The seed round runs under seedMode, then
// the flag is set to mode, so with seedMode "0" the first round of the test is the first tagged one.
func rtWorld(t *testing.T, name, seedMode, mode string, n int, seed *cvStore) ([]*cvPhone, *cvStore) {
	t.Helper()
	ps, st := cvWorldFrom(t, name, seedMode, n, seed, "com.a.x", "com.b.y")
	t.Setenv("NOWHERE_CONVERGE", mode)
	for _, p := range ps {
		p.dirs["#media"] = t.TempDir()
		p.dirs["#sys"] = t.TempDir()
	}
	t.Cleanup(func() { restoreRnd = nil })
	return ps, st
}

// rtChange changes one file in each given scope (#media and #sys included).
func rtChange(p *cvPhone, content string, scopes ...string) {
	for _, sc := range scopes {
		switch sc {
		case "#media":
			p.write(sc, "DCIM/p.jpg", content+" media")
		case "#sys":
			p.write(sc, "s.xml", content+" sys")
		default:
			p.write(sc, cvRel(sc, "com.a.x"), content+" "+sc)
		}
	}
}

// rtManifest is the content manifest the scope's stored head carries, with its raw JSON.
func rtManifest(p *cvPhone, scope string) (m chunkManifest, raw []byte) {
	p.t.Helper()
	p.do(func() {
		key, mb, _, ok := resolveKeyHead(p.base, p.name+scope, p.pass)
		if !ok {
			p.t.Fatalf("scope %q: no head", scope)
		}
		pt := unseal(key, mb)
		if !bytes.HasPrefix(pt, cdcMagic) {
			p.t.Fatalf("scope %q: the head is not a CDC manifest", scope)
		}
		raw = pt[len(cdcMagic):]
		if err := json.Unmarshal(raw, &m); err != nil {
			p.t.Fatal(err)
		}
	})
	return m, raw
}

// rtRestore models the restore verb over the scopes: the head decoded, restoreRnd taken from it as the restore case
// does, the tree restored, finishRestore(profile, pass, head, skipped). out is NOWHERE_LASTSAVE_OUT.
func rtRestore(p *cvPhone, out string, skipped int, scopes ...string) {
	p.t.Helper()
	old, had := os.LookupEnv("NOWHERE_LASTSAVE_OUT")
	os.Setenv("NOWHERE_LASTSAVE_OUT", out)
	defer func() {
		if had {
			os.Setenv("NOWHERE_LASTSAVE_OUT", old)
		} else {
			os.Unsetenv("NOWHERE_LASTSAVE_OUT")
		}
	}()
	p.do(func() {
		for _, sc := range scopes {
			key, mb, head, ok := resolveKeyHead(p.base, p.name+sc, p.pass)
			if !ok {
				continue
			}
			restoreRnd = nil
			pt := unseal(key, mb)
			if bytes.HasPrefix(pt, cdcMagic) {
				var m chunkManifest
				if err := json.Unmarshal(pt[len(cdcMagic):], &m); err != nil {
					p.t.Fatal(err)
				}
				restoreRnd = m.Rnd
				dest := p.t.TempDir()
				cdcRestore(p.base, key, m, dest)
			}
			captureStdout(p.t, func() { finishRestore(p.name+sc, p.pass, head, skipped) })
			restoreRnd = nil
		}
	})
}

// rtCompare runs the sign-in's compare for uid 10 in dir, and returns lastsave.10 ("" when absent) and the log.
func rtCompare(t *testing.T, dir string) (line, log string) {
	t.Helper()
	log = captureStderr(t, func() { compareRoundTags(dir, "10") })
	b, err := os.ReadFile(filepath.Join(dir, "lastsave.10"))
	if err == nil {
		line = string(b)
	}
	return line, log
}

// rtTagFiles lists the tag files beside lastsave.10 in dir.
func rtTagFiles(t *testing.T, dir string) []string {
	t.Helper()
	m, _ := filepath.Glob(filepath.Join(dir, "lastsave.10.rnd.*"))
	return m
}

func rtWantTag(t *testing.T, what string, m chunkManifest, u string, q uint64) {
	t.Helper()
	if m.Rnd == nil {
		t.Fatalf("%s: the manifest carries no round tag", what)
	}
	if m.Rnd.U != u || m.Rnd.Q != q {
		t.Fatalf("%s: the round tag is {%s %d}, want {%s %d}", what, m.Rnd.U, m.Rnd.Q, u, q)
	}
}

func rtUnit(p *cvPhone) (u string) {
	p.do(func() { u = deviceUnitID() })
	return u
}

var rtScopes = []string{"", "#de", "#media"}

// Written: every head of a round carries the same (unit, q); q is 1 for the first tagged round and grows by one each
// round, and a scope that skipped rounds takes the current round's q from the round file, not its own last q.
func TestRoundTagWritten(t *testing.T) {
	ps, _ := rtWorld(t, "rtwritten", "0", "1", 1, nil)
	a := ps[0]
	u := rtUnit(a)
	for i, round := range []string{"w1", "w2"} {
		rtChange(a, round, rtScopes...)
		a.save(round, rtScopes...)
		for _, sc := range rtScopes {
			m, raw := rtManifest(a, sc)
			rtWantTag(t, round+" scope "+convergeScopeWord(sc), m, u, uint64(i+1))
			if sc == "#media" {
				t.Logf("round %s: the #media manifest is %d bytes of JSON", round, len(raw))
			}
		}
	}
	rtChange(a, "w3", "", "#de")
	a.save("w3", "", "#de")
	rtChange(a, "w4", rtScopes...)
	a.save("w4", rtScopes...)
	for _, sc := range rtScopes {
		m, _ := rtManifest(a, sc)
		rtWantTag(t, "w4 scope "+convergeScopeWord(sc), m, u, 4)
	}
}

// Off and Measure: no manifest carries a tag, and the stores are byte-identical to the off store.
func TestRoundTagOffAndMeasure(t *testing.T) {
	seed := cvSeed(t, "rtoff")
	stores := map[string]*cvStore{}
	for _, mode := range []string{"", "0", "measure"} {
		ps, st := rtWorld(t, "rtoff", mode, mode, 1, seed)
		a := ps[0]
		rtChange(a, "o1", rtScopes...)
		a.save("o1", rtScopes...)
		rtChange(a, "o2", rtScopes...)
		a.save("o2", rtScopes...)
		for _, sc := range rtScopes {
			if m, raw := rtManifest(a, sc); m.Rnd != nil || bytes.Contains(raw, []byte(`"rnd"`)) {
				t.Fatalf("NOWHERE_CONVERGE=%q: scope %s carries a round tag: %s", mode, convergeScopeWord(sc), raw)
			}
		}
		stores[mode] = st
	}
	cvSameStore(t, "unset vs \"0\"", stores[""], stores["0"])
	cvSameStore(t, "off vs measure", stores["0"], stores["measure"])
}

// NoRound: a push whose round file is gone writes q=0, never an earlier round's q.
func TestRoundTagNoRound(t *testing.T) {
	ps, _ := rtWorld(t, "rtnoround", "0", "1", 1, nil)
	a := ps[0]
	rtChange(a, "n1", rtScopes...)
	a.save("n1", rtScopes...)
	rtChange(a, "n2", rtScopes...)
	a.save("n2", "")
	a.do(func() {
		f := convergeRoundFile(a.name, a.pass, "n2")
		if f == "" {
			t.Fatal("no round file path")
		}
		if err := os.Remove(f); err != nil {
			t.Fatalf("the vault push of n2 planned no round file: %v", err)
		}
	})
	a.save("n2", "#de")
	m, _ := rtManifest(a, "#de")
	rtWantTag(t, "#de without its round file", m, rtUnit(a), 0)
	if v, _ := rtManifest(a, ""); v.Rnd == nil || v.Rnd.Q != 2 {
		t.Fatalf("the vault of n2 carries %+v, want q=2", v.Rnd)
	}
}

// Unchanged: a scope that did not change in a round still publishes that round's tag.
func TestRoundTagUnchanged(t *testing.T) {
	ps, _ := rtWorld(t, "rtunchanged", "0", "1", 1, nil)
	a := ps[0]
	rtChange(a, "u1", rtScopes...)
	a.save("u1", rtScopes...)
	before, _ := rtManifest(a, "#media")
	rtChange(a, "u2", "", "#de")
	log := a.save("u2", rtScopes...)
	if !strings.Contains(log, "(#media) full path: round-tag ") {
		t.Fatalf("the unchanged #media did not refuse the no-change exit for its round tag:\n%s", log)
	}
	after, raw := rtManifest(a, "#media")
	rtWantTag(t, "the unchanged #media", after, rtUnit(a), 2)
	if strings.Join(before.Chunks, ",") != strings.Join(after.Chunks, ",") {
		t.Fatal("the #media content changed, so this is not the unchanged case")
	}
	t.Logf("the unchanged #media manifest is %d bytes of JSON", len(raw))
	// A second push in the same round carries the same tag, so the no-change exit still fires.
	if log := a.save("u2", "#media"); !strings.Contains(log, "(#media) no change since gen ") {
		t.Fatalf("a repeat #media push in the same round did not take the no-change exit:\n%s", log)
	}
}

// Same: a complete round restores three equal tag files; the compare writes no last-save note and removes them. An
// incomplete restore writes no tag.
func TestRoundTagSame(t *testing.T) {
	ps, _ := rtWorld(t, "rtsame", "0", "1", 1, nil)
	a := ps[0]
	rtChange(a, "s1", rtScopes...)
	a.save("s1", rtScopes...)
	dir := t.TempDir()
	out := filepath.Join(dir, "lastsave.10")

	rtRestore(a, out, 1, rtScopes...)
	if f := rtTagFiles(t, dir); len(f) != 0 {
		t.Fatalf("an incomplete restore wrote round tags: %v", f)
	}

	rtRestore(a, out, 0, rtScopes...)
	want := "v=1 u=" + rtUnit(a) + " q=1\n"
	for _, w := range []string{"vault", "de", "media"} {
		b, err := os.ReadFile(roundTagFile(out, w))
		if err != nil {
			t.Fatalf("the %s restore wrote no round tag: %v", w, err)
		}
		if string(b) != want {
			t.Fatalf("the %s tag is %q, want %q", w, b, want)
		}
		if st, _ := os.Stat(roundTagFile(out, w)); st.Mode().Perm() != 0o600 {
			t.Fatalf("the %s tag has mode %v", w, st.Mode().Perm())
		}
	}
	if ents, _ := os.ReadDir(dir); len(ents) != 3 {
		t.Fatalf("the restore left %d entries beside the tags, want only the three tags", len(ents)-3)
	}
	line, log := rtCompare(t, dir)
	if line != "" || log != "" {
		t.Fatalf("one round wrote a note %q, logged %q", line, log)
	}
	if f := rtTagFiles(t, dir); len(f) != 0 {
		t.Fatalf("the compare kept the tag files: %v", f)
	}

	// Wiring: the restore case takes the decoded head's tag, finishRestore's complete arm writes it, and the sign-in
	// compares right before it reads the note.
	body := fileFuncBody(t, "main.go", "main")
	if !strings.Contains(body, "restoreRnd = nil // NWP-20261217-06") || !strings.Contains(body, "\t\t\trestoreRnd = m.Rnd ") {
		t.Fatal("the restore case does not reset restoreRnd and take the manifest's Rnd")
	}
	fr := fileFuncBody(t, "media_server.go", "finishRestore")
	if i, j := strings.Index(fr, "} else {"), strings.Index(fr, "writeRestoreRoundTag(profile)"); i < 0 || j < i || strings.Count(fr, "writeRestoreRoundTag(") != 1 {
		t.Fatal("finishRestore's complete arm does not write the round tag once")
	}
	in := fileFuncBody(t, "main.go", "handleRoamIn")
	c, l := strings.Index(in, "compareRoundTags(loginStateDir(), uid)"), strings.Index(in, "lastSaveLine(loginStateDir(), uid)")
	if c < 0 || l < c || strings.Count(in[c:l], "\n") != 1 {
		t.Fatal("handleRoamIn does not compare the round tags right before it reads the last-save note")
	}
}

// rtSkewOne is one phone whose #media head is a round older than its vault and #de.
func rtSkewOne(t *testing.T, name string) *cvPhone {
	ps, _ := rtWorld(t, name, "0", "1", 1, nil)
	a := ps[0]
	rtChange(a, "k1", rtScopes...)
	a.save("k1", rtScopes...)
	rtChange(a, "k2", rtScopes...)
	a.save("k2", "", "#de")
	return a
}

// Skew: a refused #de push gives de=round; an earlier #media head gives media=round; an existing de=failed keeps its
// cause and gains media=round.
func TestRoundTagSkew(t *testing.T) {
	t.Run("de refused", func(t *testing.T) {
		ps, _ := rtWorld(t, "rtskewde", "0", "1", 2, nil)
		a, b := ps[0], ps[1]
		rtChange(b, "d1", rtScopes...)
		b.save("d1", rtScopes...)
		a.login("", "#de", "#media")
		b.login("", "#de", "#media")
		rtChange(b, "d2", rtScopes...)
		if r, l := b.sealIn("d2", ""); r != "" {
			t.Fatalf("B's vault: %s\n%s", r, l)
		}
		rtChange(a, "d3", "#de") // A publishes #de between B's vault and #de pushes
		if r, l := a.sealIn("d3", "#de"); r != "" {
			t.Fatalf("A's #de: %s\n%s", r, l)
		}
		if r, l := b.sealIn("d2", "#de"); r == "" {
			t.Fatalf("B's #de was published over a head that moved:\n%s", l)
		}
		if r, l := b.sealIn("d2", "#media"); r != "" {
			t.Fatalf("B's #media: %s\n%s", r, l)
		}
		dir := t.TempDir()
		rtRestore(b, filepath.Join(dir, "lastsave.10"), 0, rtScopes...)
		line, log := rtCompare(t, dir)
		if !strings.HasPrefix(line, "v=1 unsaved=de=round t=") || lastSaveLine(dir, "10") != "de=round" {
			t.Fatalf("the note is %q, want de=round", line)
		}
		if log != "[logind] sign-in: scopes from different saves: de\n" {
			t.Fatalf("the log is %q", log)
		}
	})
	t.Run("media earlier", func(t *testing.T) {
		a := rtSkewOne(t, "rtskewmedia")
		dir := t.TempDir()
		rtRestore(a, filepath.Join(dir, "lastsave.10"), 0, rtScopes...)
		line, _ := rtCompare(t, dir)
		if lastSaveLine(dir, "10") != "media=round" {
			t.Fatalf("the note is %q, want media=round", line)
		}
		if f := rtTagFiles(t, dir); len(f) != 0 {
			t.Fatalf("the compare kept the tag files: %v", f)
		}
	})
	t.Run("existing cause kept", func(t *testing.T) {
		a := rtSkewOne(t, "rtskewkeep")
		dir := t.TempDir()
		out := filepath.Join(dir, "lastsave.10")
		if err := os.WriteFile(out, []byte("v=1 unsaved=de=failed t=1700000000\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		rtRestore(a, out, 0, rtScopes...)
		line, _ := rtCompare(t, dir)
		if line != "v=1 unsaved=de=failed,media=round t=1700000000\n" {
			t.Fatalf("the note is %q, want de=failed kept and media=round added", line)
		}
		if lastSaveLine(dir, "10") != "de=failed,media=round" {
			t.Fatalf("lastSaveLine reads %q", lastSaveLine(dir, "10"))
		}
	})
}

// rtPut writes one tag file beside lastsave.10.
func rtPut(t *testing.T, dir, word, s string) {
	t.Helper()
	if err := os.WriteFile(roundTagFile(filepath.Join(dir, "lastsave.10"), word), []byte(s), 0o600); err != nil {
		t.Fatal(err)
	}
}

// Doubt: an untagged #de head, a malformed tag and an absent vault tag say nothing.
func TestRoundTagDoubt(t *testing.T) {
	t.Run("untagged de", func(t *testing.T) {
		ps, _ := rtWorld(t, "rtdoubtde", "0", "1", 1, nil)
		a := ps[0]
		rtChange(a, "b1", rtScopes...)
		a.save("b1", "", "#media")
		os.Setenv("NOWHERE_CONVERGE", "0")
		a.save("b1", "#de")
		os.Setenv("NOWHERE_CONVERGE", "1")
		if m, _ := rtManifest(a, "#de"); m.Rnd != nil {
			t.Fatal("the #de head pushed with the flag off carries a tag")
		}
		dir := t.TempDir()
		rtRestore(a, filepath.Join(dir, "lastsave.10"), 0, rtScopes...)
		if _, err := os.Stat(roundTagFile(filepath.Join(dir, "lastsave.10"), "de")); err == nil {
			t.Fatal("an untagged #de head wrote a tag file")
		}
		if line, log := rtCompare(t, dir); line != "" || log != "" {
			t.Fatalf("an untagged #de wrote %q, logged %q", line, log)
		}
	})
	const good = "v=1 u=c0ffee q=7\n"
	bad := map[string]string{
		"unit not hex":  "v=1 u=C0FFEE q=8\n",
		"unit too long": "v=1 u=" + strings.Repeat("a", 65) + " q=8\n",
		"q not digits":  "v=1 u=c0ffee q=-8\n",
		"q overflows":   "v=1 u=c0ffee q=18446744073709551616\n",
		"v=2":           "v=2 u=c0ffee q=8\n",
		"no newline":    "v=1 u=c0ffee q=8",
		"two lines":     "v=1 u=c0ffee q=8\nv=1 u=c0ffee q=8\n",
		"extra field":   "v=1 u=c0ffee q=8 x=1\n",
		"empty q":       "v=1 u=c0ffee q=\n",
		"oversized":     "v=1 u=c0ffee q=" + strings.Repeat("0", 200) + "8\n",
	}
	for what, s := range bad {
		t.Run("malformed "+what, func(t *testing.T) {
			dir := t.TempDir()
			rtPut(t, dir, "vault", good)
			rtPut(t, dir, "de", s)
			if line, log := rtCompare(t, dir); line != "" || log != "" {
				t.Fatalf("a malformed de tag wrote %q, logged %q", line, log)
			}
			if f := rtTagFiles(t, dir); len(f) != 0 {
				t.Fatalf("the compare kept the tag files: %v", f)
			}
		})
	}
	t.Run("absent vault", func(t *testing.T) {
		dir := t.TempDir()
		rtPut(t, dir, "de", "v=1 u=c0ffee q=7\n")
		rtPut(t, dir, "media", "v=1 u=beef q=3\n")
		if line, log := rtCompare(t, dir); line != "" || log != "" {
			t.Fatalf("no vault tag wrote %q, logged %q", line, log)
		}
		if f := rtTagFiles(t, dir); len(f) != 0 {
			t.Fatalf("the compare kept the tag files: %v", f)
		}
	})
	t.Run("malformed vault", func(t *testing.T) {
		dir := t.TempDir()
		rtPut(t, dir, "vault", "v=1 u=c0ffee q=x\n")
		rtPut(t, dir, "de", "v=1 u=c0ffee q=7\n")
		if line, log := rtCompare(t, dir); line != "" || log != "" {
			t.Fatalf("a malformed vault tag wrote %q, logged %q", line, log)
		}
	})
	t.Run("bad uid", func(t *testing.T) {
		dir := t.TempDir()
		compareRoundTags(dir, "../10")
		compareRoundTags(dir, "")
		if ents, _ := os.ReadDir(dir); len(ents) != 0 {
			t.Fatal("a bad uid wrote a file")
		}
	})
}

// OffReader: heads from two rounds, restored with the flag unset or in measure, write no tag, no note and no line.
func TestRoundTagOffReader(t *testing.T) {
	for _, mode := range []string{"", "0", "measure"} {
		t.Run("mode="+mode, func(t *testing.T) {
			a := rtSkewOne(t, "rtoffreader"+mode)
			os.Setenv("NOWHERE_CONVERGE", mode)
			dir := t.TempDir()
			rtRestore(a, filepath.Join(dir, "lastsave.10"), 0, rtScopes...)
			if f := rtTagFiles(t, dir); len(f) != 0 {
				t.Fatalf("NOWHERE_CONVERGE=%q wrote round tags: %v", mode, f)
			}
			if line, log := rtCompare(t, dir); line != "" || log != "" {
				t.Fatalf("NOWHERE_CONVERGE=%q wrote %q, logged %q", mode, line, log)
			}
		})
	}
}

// rtOldManifest is chunkManifest as it stood before this slice: no Rnd (and no PkgBy, NWP-20261211-02's field).
type rtOldManifest struct {
	Version  int                     `json:"v"`
	Chunks   []string                `json:"chunks"`
	Sizes    []int64                 `json:"sz,omitempty"`
	Deferred map[string]deferredFile `json:"deferred,omitempty"`
	Pkg      map[string]int64        `json:"pkg,omitempty"`
	Ess      map[string]essRegion    `json:"ess,omitempty"`
	EssIdx   bool                    `json:"essidx,omitempty"`
	Apps     map[string]string       `json:"apps,omitempty"`
	Gone     map[string]int64        `json:"gone,omitempty"`
	Claims   map[string]appClaim     `json:"claims,omitempty"`
	Labels   map[string]string       `json:"labels,omitempty"`
	PkgSpan  map[string][][2]int     `json:"pspan,omitempty"`
	PkgSum   map[string]string       `json:"psum,omitempty"`
	PkgIdx   bool                    `json:"pidx,omitempty"`
}

// OldReader: a tagged manifest decodes into the old shape with every other field equal.
func TestRoundTagOldReader(t *testing.T) {
	ps, _ := rtWorld(t, "rtoldreader", "0", "1", 1, nil)
	a := ps[0]
	rtChange(a, "r1", rtScopes...)
	a.save("r1", rtScopes...)
	for _, sc := range rtScopes {
		m, raw := rtManifest(a, sc)
		if m.Rnd == nil {
			t.Fatalf("scope %s: untagged", convergeScopeWord(sc))
		}
		var old rtOldManifest
		if err := json.Unmarshal(raw, &old); err != nil {
			t.Fatalf("scope %s: the old shape does not decode a tagged manifest: %v", convergeScopeWord(sc), err)
		}
		m.Rnd, m.PkgBy, m.Snd, m.PkgIdle = nil, nil, "", nil // pby, snd and pidl are also fields the old shape lacks
		jo, _ := json.Marshal(old)
		jn, _ := json.Marshal(m)
		if !bytes.Equal(jo, jn) {
			t.Fatalf("scope %s: the old reader sees\n%s\nwant\n%s", convergeScopeWord(sc), jo, jn)
		}
	}
}

// NotCompared: #apps and #sys heads of an earlier round say nothing; their restores write no tag.
func TestRoundTagNotCompared(t *testing.T) {
	ps, _ := rtWorld(t, "rtnotcompared", "0", "1", 1, nil)
	a := ps[0]
	rtChange(a, "c1", "", "#de", "#media", "#sys")
	a.save("c1", "", "#de", "#media", "#sys")
	rtChange(a, "c2", rtScopes...)
	a.save("c2", rtScopes...)
	if m, _ := rtManifest(a, "#sys"); m.Rnd == nil || m.Rnd.Q != 1 {
		t.Fatalf("the #sys head carries %+v, want round 1", m.Rnd)
	}
	dir := t.TempDir()
	out := filepath.Join(dir, "lastsave.10")
	rtRestore(a, out, 0, "", "#de", "#media", "#sys")
	if _, err := os.Stat(out + ".rnd.sys"); err == nil {
		t.Fatal("the #sys restore wrote a round tag")
	}
	// An #apps tag of an earlier round, as a restore that compared #apps would leave it.
	v, _ := readRoundTag(roundTagFile(out, "vault"))
	rtPut(t, dir, "apps", "v=1 u="+v.U+" q=1\n")
	rtPut(t, dir, "sys", "v=1 u="+v.U+" q=1\n")
	if line, log := rtCompare(t, dir); line != "" || log != "" {
		t.Fatalf("an earlier #apps or #sys head wrote %q, logged %q", line, log)
	}
}

// NoNames: the compare's log line holds fixed scope words, never a unit, a sequence or a profile.
func TestRoundTagNoNames(t *testing.T) {
	a := rtSkewOne(t, "rtnonames")
	u := rtUnit(a)
	dir := t.TempDir()
	rtRestore(a, filepath.Join(dir, "lastsave.10"), 0, rtScopes...)
	v, _ := readRoundTag(roundTagFile(filepath.Join(dir, "lastsave.10"), "vault"))
	_, log := rtCompare(t, dir)
	if log != "[logind] sign-in: scopes from different saves: media\n" {
		t.Fatalf("the log is %q", log)
	}
	for _, bad := range []string{u, "rtnonames", strconv.FormatUint(v.Q, 10), dir} {
		if strings.Contains(log, bad) {
			t.Fatalf("the log %q holds %q", log, bad)
		}
	}
}
