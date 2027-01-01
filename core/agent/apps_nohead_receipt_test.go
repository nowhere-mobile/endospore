package main

// NWP-20270107-33: two phones sign in before a profile has a #apps head. Each sign-in that PROVED the absence holds the
// roster `none` and no restore receipt. Once one phone stores the first apps, the other phone's #apps push goes on only
// when it carries every stored app. Any other session without a receipt is refused, and before the walk where it can be.

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const (
	anhX = "com.a.x"
	anhY = "com.b.y"
)

// anhWorld is cvWorld on a recording store: two phones signed in to a profile that has no #apps head, before either
// sign-in noted it. pkgs have data in the profile from before both sign-ins.
func anhWorld(t *testing.T, name, mode string, pkgs ...string) (rs *recordingStore, a, b *cvPhone) {
	t.Helper()
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", mode)
	t.Setenv("NOWHERE_SEQ_GUARD", "0")
	t.Setenv("NOWHERE_CARRY_ESSENTIAL", "")
	t.Setenv("NOWHERE_SEAL_FULL", "")
	resetSealCaches()
	rs = newRecordingStore(t)
	createVault(rs.URL, name, cvPass)
	a, b = newCvPhone(t, rs.URL, name), newCvPhone(t, rs.URL, name)
	for _, pkg := range append([]string{"com.s.seed"}, pkgs...) {
		a.change(pkg, "seed "+pkg, "", "#de")
	}
	a.save("seed")
	a.login()
	b.login()
	return rs, a, b
}

func (p *cvPhone) appsRef() string { return profileRefV2(p.name+"#apps", p.pass) }

// noteAppsAt is the restore verb's empty arm for the #apps scope, read from the store at base with the carry on.
func (p *cvPhone) noteAppsAt(base string) (noted bool) {
	p.t.Helper()
	old := os.Getenv("NOWHERE_CARRY_ESSENTIAL")
	os.Setenv("NOWHERE_CARRY_ESSENTIAL", "1")
	defer os.Setenv("NOWHERE_CARRY_ESSENTIAL", old)
	p.do(func() { noted = noteNoAppsHeadAtLogin(base, p.name+"#apps", p.pass) })
	return noted
}

func anhNote(t *testing.T, ps ...*cvPhone) {
	t.Helper()
	for _, p := range ps {
		if !p.noteAppsAt(p.base) {
			t.Fatal("setup: a sign-in to a profile with no #apps head recorded no roster")
		}
	}
}

// stageApps writes this phone's #apps stage from nothing, as roamd does before every #apps push: a folder with the APK
// of each app installed here, and the manifest that names them.
func (p *cvPhone) stageApps(who string, vers map[string]int) {
	p.t.Helper()
	if err := os.RemoveAll(p.dirs["#apps"]); err != nil {
		p.t.Fatal(err)
	}
	for pkg := range vers {
		p.change(pkg, who, "#apps")
	}
	p.write("#apps", appManifestRel, cvAppsLines(vers))
}

// saveApps is one save pass: the vault and #de must land, then the #apps push is returned.
func (p *cvPhone) saveApps(round, who string, vers map[string]int) (refused, log string) {
	p.t.Helper()
	p.save(round, "", "#de")
	p.stageApps(who, vers)
	return p.sealIn(round, "#apps")
}

func (p *cvPhone) mustSaveApps(round, who string, vers map[string]int) {
	p.t.Helper()
	if r, l := p.saveApps(round, who, vers); r != "" {
		p.t.Fatalf("round %s: the #apps push did not land: %s (why=%q)\n%s", round, r, sealRefusedWhy, l)
	}
}

// anhRefusedEarly saves the vault and #de of a round, then requires the #apps push to be refused as no-receipt before
// it wrote or leased anything, and the stored head to stand. push nil is sealIn, which turns the carry on.
func anhRefusedEarly(t *testing.T, rs *recordingStore, p *cvPhone, what string, vers map[string]int, push func() string) {
	t.Helper()
	p.save("early", "", "#de")
	p.stageApps("B", vers)
	head := p.headOf("#apps")
	if head == "" {
		t.Fatalf("%s: setup: there is no stored #apps head", what)
	}
	if push == nil {
		push = func() string { r, _ := p.sealIn("early", "#apps"); return r }
	}
	rs.mark()
	sealRefusedWhy = ""
	if msg := push(); msg == "" || sealRefusedWhy != "no-receipt" {
		t.Fatalf("%s: seal=%q why=%q, want refused as no-receipt", what, msg, sealRefusedWhy)
	}
	rs.assertNothingSpent(t, what)
	if got := p.headOf("#apps"); got != head {
		t.Fatalf("%s: the stored head moved from %s to %s", what, short(head), short(got))
	}
}

// anhModes runs fn with the merging on and on measure, each with its own profile name.
func anhModes(t *testing.T, name string, fn func(t *testing.T, name, mode string)) {
	for _, m := range []struct{ word, mode string }{{"on", "1"}, {"measure", "measure"}} {
		t.Run(m.word, func(t *testing.T) { fn(t, name+m.word, m.mode) })
	}
}

// T1, the row's closing condition.
func TestAppsNoHeadReceipt_BothPhonesFirstAppsAreStored(t *testing.T) {
	anhModes(t, "anhboth", func(t *testing.T, name, mode string) {
		_, a, b := anhWorld(t, name, mode)
		anhNote(t, a, b)
		a.change(anhX, "A", "", "#de")
		b.change(anhY, "B", "", "#de")
		a.mustSaveApps("r1", "A", map[string]int{anhX: 1})
		b.mustSaveApps("r2", "B", map[string]int{anhY: 1})
		a.mustSaveApps("r3", "A", map[string]int{anhX: 1})
		t.Setenv("NOWHERE_SEAL_KIND", "logoff") // B signs out
		b.mustSaveApps("r4", "B", map[string]int{anhY: 1})

		m := b.stored("#apps", appManifestRel)
		for _, pkg := range []string{anhX, anhY} {
			if !strings.Contains(m, pkg+"\t1\t") {
				t.Errorf("the next sign-in's app index has no line for %s: %q", pkg, m)
			}
		}
		cvWant(t, b, "#apps", anhX, "A #apps")
		cvWant(t, b, "#apps", anhY, "B #apps")
		for _, sc := range []string{"", "#de"} {
			cvWant(t, b, sc, anhY, "B "+sc)
			if mode == "1" { // on measure the later save replaces the other phone's app data
				cvWant(t, b, sc, anhX, "A "+sc)
			}
		}
	})
}

// T2: the app's data was in the profile before both sign-ins, so no data scope names a side.
func TestAppsNoHeadReceipt_TheNewerStoredVersionStays(t *testing.T) {
	_, a, b := anhWorld(t, "anhnewer", "1", anhX)
	anhNote(t, a, b)
	a.mustSaveApps("r1", "A", map[string]int{anhX: 2})
	// Lands or is refused, by whether the plan can compare the versions: the store keeps A's app in both cases.
	b.saveApps("r2", "B", map[string]int{anhX: 1})
	if m := b.stored("#apps", appManifestRel); !strings.Contains(m, anhX+"\t2\t") {
		t.Fatalf("the store lost the newer version's line: %q", m)
	}
	cvWant(t, b, "#apps", anhX, "A #apps")
}

func TestAppsNoHeadReceipt_AnUndecidedAppIsRefusedBeforeTheWalk(t *testing.T) {
	rs, a, b := anhWorld(t, "anhundecided", "1", anhX)
	anhNote(t, a, b)
	a.mustSaveApps("r1", "A", map[string]int{anhX: 2})
	anhRefusedEarly(t, rs, b, "a version the plan cannot decide", map[string]int{anhX: 0}, nil)
	cvWant(t, b, "#apps", anhX, "A #apps")
}

// T3.
func TestAppsNoHeadReceipt_AFailedHeadReadRecordsNothing(t *testing.T) {
	broken := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer broken.Close()
	anhModes(t, "anhfailed", func(t *testing.T, name, mode string) {
		rs, a, b := anhWorld(t, name, mode)
		anhNote(t, a)
		if b.noteAppsAt(broken.URL) {
			t.Error("a head read that failed was taken for an absent head")
		}
		b.do(func() {
			if got := loginRosterHead(b.appsRef()); got != "" {
				t.Errorf("a roster stands after a failed head read: %q", got)
			}
		})
		a.mustSaveApps("r1", "A", map[string]int{anhX: 1})
		anhRefusedEarly(t, rs, b, "a sign-in whose head read failed", map[string]int{anhY: 1}, nil)
	})
}

// T4.
func TestAppsNoHeadReceipt_ARosterThatNamesAHeadIsRefusedBeforeTheWalk(t *testing.T) {
	anhModes(t, "anhroster", func(t *testing.T, name, mode string) {
		rs, a, b := anhWorld(t, name, mode)
		anhNote(t, a)
		a.mustSaveApps("r1", "A", map[string]int{anhX: 1})
		head := b.headOf("#apps")
		b.do(func() { writeLoginRoster(b.appsRef(), head) }) // a restore that named this head and never completed
		anhRefusedEarly(t, rs, b, "a roster that names a head", map[string]int{anhY: 1}, nil)
	})
}

// T5. sealIn turns the carry on, so these two save with seal.
func TestAppsNoHeadReceipt_WithoutTheCarryItIsRefusedBeforeTheWalk(t *testing.T) {
	for _, c := range []struct{ word, carry, full string }{{"carryoff", "", ""}, {"fullseal", "1", "1"}} {
		t.Run(c.word, func(t *testing.T) {
			rs, a, b := anhWorld(t, "anh"+c.word, "measure")
			anhNote(t, a, b)
			a.mustSaveApps("r1", "A", map[string]int{anhX: 1})
			anhRefusedEarly(t, rs, b, c.word, map[string]int{anhY: 1}, func() (msg string) {
				t.Setenv("NOWHERE_CARRY_ESSENTIAL", c.carry)
				t.Setenv("NOWHERE_SEAL_FULL", c.full)
				b.work = b.dirs["#apps"]
				captureStdout(t, func() { b.do(func() { msg = b.seal("#apps") }) })
				return msg
			})
		})
	}
}

// T6: the stored head has no app index, so the carry could take nothing, and B's own removal mark would excuse the loss.
func TestAppsNoHeadReceipt_AHeadTheCarryCannotTakeIsRefused(t *testing.T) {
	rs, a, b := anhWorld(t, "anhunindexed", "measure")
	anhNote(t, a, b)
	a.save("r1", "", "#de")
	a.stageApps("A", map[string]int{anhX: 1})
	a.work = a.dirs["#apps"]
	captureStdout(t, func() {
		if msg := a.seal("#apps"); msg != "" {
			t.Errorf("setup: A's seal with the carry off: %s", msg)
		}
	})
	if m := headManifestOf(t, b.base, b.name+"#apps", b.pass); len(m.Apps) != 0 || !pkgPresenceSet(m.Pkg, nil)[anhX] {
		t.Fatalf("setup: want a head that holds the app and no app index (apps=%d pkg=%v)", len(m.Apps), m.Pkg)
	}
	t.Setenv("NOWHERE_KEEP_LIST", kgFile(t, "keep.list", anhY+"\tinstalled\n"))
	b.do(func() { markShrinkIntent(b.appsRef()) })
	anhRefusedEarly(t, rs, b, "a head with no app index", map[string]int{anhY: 1}, nil)
}

func TestAppsNoHeadReceipt_AppsHeadIndexed(t *testing.T) {
	line := map[string]string{anhX: anhX + "\t1\t0\tauto\tbase.apk"}
	pkg := map[string]int64{anhX: 10}
	chunks := []string{"c0", "c1"}
	ess := func(s, e int) map[string]essRegion { return map[string]essRegion{anhX + "/base.apk": {S: s, E: e}} }
	def := map[string]deferredFile{anhX + "/base.apk": {Chunks: []string{"d0"}}}
	for _, c := range []struct {
		name string
		m    chunkManifest
		want bool
	}{
		{"a line and a whole span", chunkManifest{Pkg: pkg, Apps: line, Ess: ess(0, 2), Chunks: chunks}, true},
		{"a line and only a deferred file", chunkManifest{Apps: line, Deferred: def, Chunks: chunks}, true},
		{"an empty head", chunkManifest{Chunks: chunks}, true},
		{"a line with no file", chunkManifest{Pkg: pkg, Apps: line, Chunks: chunks}, false},
		{"files with no line", chunkManifest{Pkg: pkg, Ess: ess(0, 2), Chunks: chunks}, false},
		{"a deferred file with no line", chunkManifest{Deferred: def, Chunks: chunks}, false},
		{"a span past the chunk list", chunkManifest{Pkg: pkg, Apps: line, Ess: ess(0, 3), Chunks: chunks}, false},
		{"a span that starts below zero", chunkManifest{Pkg: pkg, Apps: line, Ess: ess(-1, 1), Chunks: chunks}, false},
		{"an empty span", chunkManifest{Pkg: pkg, Apps: line, Ess: ess(1, 1), Chunks: chunks}, false},
	} {
		if got := appsHeadIndexed(c.m); got != c.want {
			t.Errorf("%s: appsHeadIndexed = %v, want %v", c.name, got, c.want)
		}
	}
}

// T7.
func TestAppsNoHeadReceipt_AFailedUnionIsRefusedAsNoReceipt(t *testing.T) {
	_, a, b := anhWorld(t, "anhunion", "measure")
	anhNote(t, a, b)
	a.mustSaveApps("r1", "A", map[string]int{anhX: 1})
	b.save("r2", "", "#de")
	b.stageApps("B", map[string]int{anhY: 1})
	if err := os.Mkdir(filepath.Join(b.dirs["#apps"], appManifestRel+".tmp"), 0o700); err != nil {
		t.Fatal(err)
	}
	head := b.headOf("#apps")
	sealRefusedWhy = ""
	r, l := b.sealIn("r2", "#apps")
	if !strings.Contains(l, "app-index union failed") {
		t.Fatalf("setup: the union did not fail:\n%s", l)
	}
	if r == "" || sealRefusedWhy != "no-receipt" {
		t.Fatalf("seal=%q why=%q, want refused as no-receipt\n%s", r, sealRefusedWhy, l)
	}
	if got := b.headOf("#apps"); got != head {
		t.Fatalf("the stored head moved from %s to %s", short(head), short(got))
	}
}

// T8.
func TestAppsNoHeadReceipt_TheNoteIsForAnAbsentAppsHeadOnly(t *testing.T) {
	_, a, b := anhWorld(t, "anhnote", "measure")
	recorded := func(p *cvPhone, scope string) (r string) {
		p.do(func() { r = loginRosterHead(profileRefV2(p.name+scope, p.pass)) })
		return r
	}
	b.do(func() {
		if noteNoAppsHeadAtLogin(b.base, b.name+"#apps", b.pass) {
			t.Error("the note ran with the carry off")
		}
	})
	t.Setenv("NOWHERE_CARRY_ESSENTIAL", "1")
	for _, sc := range []string{"", "#media", "#keys", "#sys"} {
		b.do(func() {
			if noteNoAppsHeadAtLogin(b.base, b.name+sc, b.pass) {
				t.Errorf("the note ran for scope %q", sc)
			}
		})
	}
	anhNote(t, a)
	a.mustSaveApps("r1", "A", map[string]int{anhX: 1})
	if b.noteAppsAt(b.base) {
		t.Error("the note ran for a scope that has a head")
	}
	for _, sc := range []string{"", "#media", "#keys", "#sys", "#apps"} {
		if got := recorded(b, sc); got != "" {
			t.Errorf("scope %q holds the roster %q", sc, got)
		}
	}
	if got := recorded(a, "#apps"); got != loginRosterNone {
		t.Errorf("a sign-in with no #apps head holds the roster %q, want %q", got, loginRosterNone)
	}
}

func TestAppsNoHeadReceipt_TheRestoreVerbNotesItsEmptyArm(t *testing.T) {
	src, err := readSource(t, "main.go")
	if err != nil {
		t.Fatal(err)
	}
	at := strings.Index(src, `"restore: profile %s empty -> nothing [%s]\n"`)
	if at < 0 {
		t.Fatal("the restore verb's empty-nothing line is gone")
	}
	if arm := src[strings.LastIndex(src[:at], "if !ok {"):at]; !strings.Contains(arm, "\n\t\t\tnoteNoAppsHeadAtLogin(base, profile, pass)\n") {
		t.Fatal("the restore verb's `empty -> nothing` arm does not call noteNoAppsHeadAtLogin before it prints")
	}
}

// The case ends at the first push that lands: a base lost after that is unknown again, never empty. While the stored head
// is this phone's own push, that head says what the base was (NWP-20261224-56); under another phone's head nothing does,
// and not the record of a push that no save has settled either: other pushes of this phone landed before it.
func TestAppsNoHeadReceipt_ALostBaseAfterTheFirstPushIsADoubt(t *testing.T) {
	_, a, b := anhWorld(t, "anhlostbase", "1")
	anhNote(t, a, b)
	lose := func() {
		b.do(func() {
			if err := os.Remove(convergeBaseFile(b.appsRef())); err != nil {
				t.Fatal(err)
			}
		})
	}
	b.change(anhY, "B", "", "#de")
	b.mustSaveApps("r1", "B", map[string]int{anhY: 1})
	lose()
	if rf, l := b.saveApps("r2", "B", map[string]int{anhY: 2}); rf != "" || strings.Contains(cvLine(l, "apps"), "doubt=1") {
		t.Fatalf("this phone's own stored copy did not give the lost base back: %q\n%s", rf, l)
	}
	b.do(func() {
		if got, ok := convergeReadBase(b.appsRef()); !ok || got.Head != getRef(b.base, headKey(b.base, b.name+"#apps", b.pass)) {
			t.Fatalf("the base after that save names %q (read %v), want the stored head", got.Head, ok)
		}
	})
	b.save("cut", "", "#de")
	b.stageApps("B", map[string]int{anhY: 3})
	b.s18aCut("cut", "#apps")
	a.change(anhX, "A", "", "#de")
	a.mustSaveApps("r3", "A", map[string]int{anhX: 1})
	lose()
	if _, l := b.saveApps("r4", "B", map[string]int{anhY: 4}); !strings.Contains(cvLine(l, "apps"), "why=no-base") {
		t.Fatalf("a base lost under another phone's push was read as empty:\n%s", l)
	}
}
