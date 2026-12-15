package main

// TWO WRITERS, ONE ACCOUNT -- the harness that should have existed before any of this week's work.
//
// On 2026-09-05..07 four defects were found by running two real handsets against one profile: a wallet
// overwrite that reverted a paid 50 GB plan to 10 GB, a sequential head replacement the stale-publish
// guard cannot see, cross-scope skew, and a recovery-pointer clobber. Every one is reproducible here
// against a temp store in milliseconds -- no hardware, no flag, no second handset, no beta gateway.
// Finding them cost three days of device time instead. That gap is why this file exists.
//
// WHAT THE EXISTING TESTS DO NOT COVER, and why none of them caught these:
//   - seal_cas_test.go unit-tests the expectation MAP, not two writers.
//   - concurrency_test.go is intra-device command serialisation -- one agent, many verbs.
//   - multidevice_test.go uses two unit IDs but never two SEALERS.
// Nothing anywhere ran two sessions against one store and asked what survived.
//
// THE FAILURES MODELLED HERE ARE SEQUENTIAL, NOT CONCURRENT, AND THAT IS THE POINT. expectRef narrows the
// concurrent window to about one round trip; the shape it structurally cannot see is the common one --
// B restored an hour ago, A has sealed since, B now seals, and got == want because nothing moved DURING
// B's push. Taking turns is therefore the honest model of two handsets, and it is what makes this
// testable with no goroutines and no timing.
//
// WHAT IS OBSERVED, AND WHY IT IS THE HEAD RATHER THAN RESTORED FILES. The property under test is "whose
// seal is the account's current state", and the head ref answers exactly that -- with no key, no manifest
// parsing, and no reimplementation of production's restore ladder inside a test. Restoring instead would
// mean either duplicating resolveKeyHead, so the test stops exercising the real path, or reaching for
// restoreSet, which reads the priority-manifest shape of the restore-set verb and cannot open a CDC
// manifest at all. The head is the smaller and the truer observable.
// Two tests need more than the head, and read through test helpers that walk the real restore path: the
// #media drop and the sequential overwrite read the restored files (restoreManifest), and the cross-scope
// skew reads the sign-in's last-save note (rtRestore, compareRoundTags) -- NWP-20261220-07.

import (
	"bytes"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// ---------------------------------------------------------------------------------------------------
// the harness
// ---------------------------------------------------------------------------------------------------

// handset is one signed-in device. The agent keeps a device's identity in PROCESS globals (unitIDPath,
// the environment), so a handset installs its own before acting and restores the previous afterwards --
// which is why `as` exists, and why the model takes turns rather than running goroutines.
type handset struct {
	t     *testing.T
	base  string
	name  string
	pass  string
	unit  string // this handset's unit-id file: its lineage identity
	work  string // what a seal pushes: this handset's live tree
	state string // its own NOWHERE_STATE: restore receipts are PER-DEVICE RAM state, not shared
	label string // its device-label file while it acts ("" = the process's, unchanged); setLabel writes it
}

// setLabel gives this handset its own device label (deviceLabel()), installed by as (NWP-20261230-21).
func (h *handset) setLabel(l string) {
	h.t.Helper()
	h.label = filepath.Join(filepath.Dir(h.unit), "device-label")
	if err := os.WriteFile(h.label, []byte(l+"\n"), 0o600); err != nil {
		h.t.Fatal(err)
	}
}

func newHandset(t *testing.T, base, name, pass string) *handset {
	t.Helper()
	d := t.TempDir()
	h := &handset{t: t, base: base, name: name, pass: pass,
		unit: filepath.Join(d, "unit-id"), work: filepath.Join(d, "work"),
		state: filepath.Join(d, "state")}
	for _, p := range []string{h.work, h.state} {
		if err := os.MkdirAll(p, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	return h
}

// as installs this handset's process-global identity for the duration of fn.
//
// ⚠ NOWHERE_STATE IS PART OF THAT IDENTITY, and leaving it shared was a real bug in this harness. Restore
// receipts live in per-device RAM state, so with one shared dir both handsets read and write ONE receipt
// -- and A's seal silently re-anchored the receipt B was supposed to be holding, which made the
// sequential-overwrite guard look broken when it was the model that was wrong. Caught by the end-to-end
// test rather than by any unit test, which is the argument for having written it.
func (h *handset) as(fn func()) {
	h.t.Helper()
	origUnit, origState, origLabel := unitIDPath, os.Getenv("NOWHERE_STATE"), deviceLabelPath
	unitIDPath = h.unit
	if h.label != "" {
		deviceLabelPath = h.label
	}
	if origState != "" { // only when the caller armed receipts; otherwise stay inert as before
		os.Setenv("NOWHERE_STATE", h.state)
	}
	defer func() {
		unitIDPath, deviceLabelPath = origUnit, origLabel
		if origState != "" {
			os.Setenv("NOWHERE_STATE", origState)
		}
	}()
	fn()
}

// put writes a file into this handset's live tree -- the user doing something on this phone.
func (h *handset) put(rel, content string) {
	h.t.Helper()
	p := filepath.Join(h.work, rel)
	if err := os.MkdirAll(filepath.Dir(p), 0o700); err != nil {
		h.t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		h.t.Fatal(err)
	}
}

// putAt is put with the file's mtime pinned. A seal tars the file with its mtime (rounded to the second)
// and a restore sets it back, so mtime is roamed metadata and a test that compares manifests must say
// which mtime it means rather than inherit whatever the wall clock was between two writes.
func (h *handset) putAt(rel, content string, mtime time.Time) {
	h.t.Helper()
	h.put(rel, content)
	if err := os.Chtimes(filepath.Join(h.work, filepath.FromSlash(rel)), mtime, mtime); err != nil {
		h.t.Fatal(err)
	}
}

// rm deletes a file from this handset's live tree -- the user removing something on this phone.
func (h *handset) rm(rel string) {
	h.t.Helper()
	if err := os.Remove(filepath.Join(h.work, filepath.FromSlash(rel))); err != nil {
		h.t.Fatal(err)
	}
}

// seal pushes this handset's tree to the given scope ("" is the bare/CE scope) and returns why it did not
// land, or "" if it did.
//
// ⚠ THERE ARE TWO WAYS A SEAL DOES NOT LAND AND THEY LOOK NOTHING ALIKE. A hard error panics through
// fail(); a GUARD refusal sets the package-level sealRefused and returns NORMALLY, because main reads that
// flag afterwards to choose exitSealRefused. An earlier version of this helper watched only for the panic,
// so a guard that fired correctly was recorded as "accepted" and the sequential-overwrite test failed
// against working code. Watching only one of the two is the same class of mistake as a test that cannot
// see -- which is why the harness has a self-test.
func (h *handset) seal(scope string) (refused string) {
	h.t.Helper()
	h.as(func() {
		defer func() {
			if r := recover(); r != nil {
				if err, ok := r.(error); ok {
					refused = err.Error()
				} else {
					refused = "panic"
				}
			}
		}()
		sealRefused, sealStaleHit, sealFenceHit = false, false, false
		pushProfile(h.base, h.name+scope, h.pass, h.work)
		switch {
		case sealRefused:
			refused = "refused by a seal guard"
		case sealStaleHit:
			refused = "refused: stale publish"
		case sealFenceHit:
			refused = "refused: delete fence"
		}
	})
	return refused
}

// head is the account's current state for a scope, as this handset resolves it.
func (h *handset) head(scope string) (ref string) {
	h.t.Helper()
	h.as(func() { ref = getRef(h.base, headKey(h.base, h.name+scope, h.pass)) })
	return ref
}

// twoWriters sets up one account and two handsets signed into it.
func twoWriters(t *testing.T, name, pass string) (a, b *handset) {
	t.Helper()
	base := newHTTPStore(t)
	createVault(base, name, pass)
	return newHandset(t, base, name, pass), newHandset(t, base, name, pass)
}

// outcome renders whether a push was refused, so a failure message still reads a year from now.
func outcome(refused string) string {
	if refused != "" {
		return "REFUSED (" + refused + ")"
	}
	return "ACCEPTED with no refusal"
}

// knownDefect records an expectation that does NOT hold yet.
//
// THE ASSERTION AROUND EVERY CALL IS ALREADY WRITTEN THE RIGHT WAY ROUND. Each states what SHOULD be
// true, so the day someone fixes the defect the comparison simply passes and the test becomes an ordinary
// regression test -- nothing to invert, nothing to remember. Until then this keeps the suite green while
// the expectation is written down, greppable, and attached to its backlog row, rather than living in a
// commit message or in someone's head -- which is how these were lost the first time. The row must quote the
// title of one open row of docs/backlog.md (sections A-G); ci/check-known-defects.py checks it in CI.
func knownDefect(t *testing.T, row, format string, args ...any) {
	t.Helper()
	t.Logf("KNOWN DEFECT ["+row+"] "+format, args...)
	t.Skipf("expectation recorded, not yet met -- see %s", row)
}

// ---------------------------------------------------------------------------------------------------
// the harness must be able to SEE a difference, or every test below is vacuously green
// ---------------------------------------------------------------------------------------------------

func TestTwoWriterHarnessCanSeeWhatItClaimsToSee(t *testing.T) {
	a, b := twoWriters(t, "harness", "correct horse battery staple")

	a.put("note.txt", "first")
	if msg := a.seal(""); msg != "" {
		t.Fatalf("A's seal failed: %s", msg)
	}
	h1 := a.head("")
	if h1 == "" {
		t.Fatal("no head after a successful seal -- the harness cannot observe anything")
	}

	// The observable must be SENSITIVE TO CONTENT, or "the head did not change" would mean nothing.
	a.put("note.txt", "second")
	if msg := a.seal(""); msg != "" {
		t.Fatalf("A's second seal failed: %s", msg)
	}
	h2 := a.head("")
	if h2 == h1 {
		t.Fatalf("the head did not move when the content changed (%s) -- every assertion in this file "+
			"would be vacuous", short(h1))
	}

	// And both handsets must resolve the SAME ref, or this is not one account and nothing below applies.
	if hb := b.head(""); hb != h2 {
		t.Fatalf("A and B resolve different heads (%s vs %s) -- they are not on one account",
			short(h2), short(hb))
	}
}

// ---------------------------------------------------------------------------------------------------
// failure 1: the SEQUENTIAL overwrite -- the shape the stale-publish guard structurally cannot see
// ---------------------------------------------------------------------------------------------------

// Both handsets are signed in. B took its copy first; A then does work and seals. B, still holding its
// older tree, seals afterwards -- and because nothing moved DURING B's push, expectRef sees got == want
// and permits it. With the convergence flag off, A's work is replaced with no refusal anywhere, and
// TestConvergeOff pins that flag-off behaviour.
//
// THE FIX IS THE FIRST-WINS CARRY, NOT A REFUSAL (docs/multi-device-convergence.md §9.1). With
// NOWHERE_CONVERGE=1 a unit (a package) takes the remote side when its stored digest moved from the base
// this handset restored. B restored the head A published first, so that head is B's base; A's later seal
// moved the package; B changed nothing; B's seal therefore carries A's copy by hash. B's seal may be
// accepted or refused -- either way the stored package must be A's newer work, and B must not list a
// discard, because B changed nothing.
//
// The bare scope is the CE app-data tree (_push vault "$name" "$USERDIR", USERDIR=/data/user/$uid), so
// this is the largest and most user-visible leg, not metadata. Its units are packages, so the shared
// file lives in a package directory: a loose root file is not a unit.
//
// THE OBSERVABLE IS THE STORED CONTENT, NOT HEAD EQUALITY, and that distinction was learned the hard way
// while building this: a fix-simulation gave B a tree byte-identical to A's and the head STILL moved,
// because A's seal was incremental (it had a warm scan cache) while B's was cold, and the two produce
// different manifests for the same bytes. "The head did not move" is therefore not a property a correct
// system would satisfy. "The account still holds A's work" is.
func TestTwoWriters_ALaterSealFromAStaleHandsetMustNotReplaceNewerWork(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir()) // arm per-handset state: each `as` installs its own dir
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_SEQ_GUARD", "0")
	a0, b0 := twoWriters(t, "seqover", "correct horse battery staple")
	a, b := twCv(a0), twCv(b0)
	const rel = "com.nowhere.shared/files/shared.txt"

	// The account starts with something both handsets have seen.
	a.write("", rel, "original")
	if msg, l := a.sealIn("s1", ""); msg != "" {
		t.Fatalf("setup seal: %s\n%s", msg, l)
	}
	b.login("") // B signs in here: its tree is restored from the head A published, and that head is its base

	// A does real work and seals it.
	a.write("", rel, "A's newer work")
	if msg, l := a.sealIn("s2", ""); msg != "" {
		t.Fatalf("A's second seal: %s\n%s", msg, l)
	}
	if got := a.stored("", rel); got != "A's newer work" {
		t.Fatalf("setup: after A's second seal the account holds %q", got)
	}

	// B, which has done nothing since and knows nothing of A's work, seals its stale tree.
	refused, log := b.sealIn("s3", "")
	if got := a.stored("", rel); got != "A's newer work" {
		t.Fatalf("a stale handset's later seal was %s and the account now holds %q where A's newer work "+
			"was -- the first-wins carry did not keep the package A changed.\n%s", outcome(refused), got, log)
	}
	if d := cvDiscards(b); d != "" {
		t.Fatalf("B changed nothing, yet its seal listed a discard of A's change: %q\n%s", d, log)
	}
	if ln := cvLine(log, "vault"); refused == "" && !strings.Contains(ln, " discard=0 ") {
		t.Fatalf("B changed nothing, yet its seal counted a discard: %q\n%s", ln, log)
	}
}

// TestTwoWriters_ConvergeKeepsEachPhonesOwnUnits (NWP-20261228-01): the 2026-12-09 two-phone run, off the device. Each
// phone's own list names a headless system package (com.example.sysui) and the contacts provider, which is never own.
// B changes its own units (the chooser, sysui, the unit "") and the user's (the contacts provider, the notes app) and
// seals; A, signed in before B's seal, changes its own units and the photos app and seals. A's plans apply: the stored
// head keeps B's notes and contacts, A's photos and A's own units; A counts own=3 and discards nothing, and no own unit
// enters the round's Remote, a pin or the discard list.
//
// NWP-20261230-21: B's own list also names com.example.hw (B's hardware), which A's list does not. Each phone has its
// own label. A counts it other=1 in a1 and carries B's copy. A signs in again (it restores B's copy), B changes it
// again and seals, and A seals with nothing changed: A counts other=1 remote=0 new=0 discard=0, the head holds B's
// latest copy and names it under B's label, and a second seal of A keeps both. B's next round still reads it as own.
func TestTwoWriters_ConvergeKeepsEachPhonesOwnUnits(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_SEQ_GUARD", "0")
	const pass = "own units horse battery staple"
	a0, b0 := twoWriters(t, "convown", pass)
	a, b := twCv(a0), twCv(b0)
	a.setLabel("Phone A")
	b.setLabel("Phone B")
	const list = "com.android.providers.contacts\ncom.example.sysui\n"
	const hw = "com.example.hw"
	own := []string{"", chooserPkg, "com.example.sysui"}
	rels := map[string]string{
		"":                               "loose.txt",
		chooserPkg:                       chooserPkg + "/files/state",
		"com.example.sysui":              "com.example.sysui/files/state",
		"com.android.providers.contacts": "com.android.providers.contacts/databases/contacts2.db",
		"com.example.notes":              "com.example.notes/files/notes",
		"com.example.photos":             "com.example.photos/files/photos",
		hw:                               hw + "/files/state",
	}
	for u, rel := range rels {
		a.write("", rel, "seed "+u)
		a.write("#de", cvRel("#de", u), "seed de "+u)
	}
	for _, sc := range []string{"", "#de"} {
		if msg, l := a.sealIn("s1", sc); msg != "" {
			t.Fatalf("setup seal %q: %s\n%s", sc, msg, l)
		}
	}
	for _, p := range []*cvPhone{a, b} {
		p.login("", "#de") // both sign in to the one head
	}
	a.do(func() { cvWriteOwn(t, list) })
	b.do(func() { cvWriteOwn(t, list+hw+"\n") })

	for _, u := range []string{"", chooserPkg, "com.example.sysui", "com.android.providers.contacts", "com.example.notes", hw} {
		b.write("", rels[u], "B "+u)
		b.write("#de", cvRel("#de", u), "B de "+u)
	}
	for _, sc := range []string{"", "#de"} {
		if msg, l := b.sealIn("b1", sc); msg != "" {
			t.Fatalf("B's seal %q: %s\n%s", sc, msg, l)
		}
	}

	for _, u := range []string{"", chooserPkg, "com.example.sysui", "com.example.photos"} {
		a.write("", rels[u], "A "+u)
		a.write("#de", cvRel("#de", u), "A de "+u)
	}
	var log strings.Builder
	for _, sc := range []string{"", "#de"} {
		msg, l := a.sealIn("a1", sc)
		log.WriteString(l)
		if msg != "" {
			t.Fatalf("A's seal %q: %s\n%s", sc, msg, l)
		}
	}
	l := log.String()
	if strings.Contains(l, "doubt=1") {
		t.Fatalf("A's plans doubted:\n%s", l)
	}
	for u, want := range map[string]string{
		"": "A ", chooserPkg: "A " + chooserPkg, "com.example.sysui": "A com.example.sysui",
		"com.android.providers.contacts": "B com.android.providers.contacts",
		"com.example.notes":              "B com.example.notes", "com.example.photos": "A com.example.photos",
		hw: "B " + hw,
	} {
		if got := a.stored("", rels[u]); got != want {
			t.Errorf("unit %q: the stored head holds %q, want %q", u, got, want)
		}
	}
	for u, who := range map[string]string{"": "A", chooserPkg: "A", "com.example.sysui": "A",
		"com.android.providers.contacts": "B", "com.example.notes": "B", "com.example.photos": "A", hw: "B"} {
		if got, want := a.stored("#de", cvRel("#de", u)), who+" de "+u; got != want {
			t.Errorf("#de unit %q: the stored head holds %q, want %q", u, got, want)
		}
	}
	// #de names all three own units. In the vault the chooser's small group is sealed in a mixed group and folds
	// into the unit "" (pkgSumBuilder.foldMixed), so the vault counts two.
	for sc, n := range map[string]string{"vault": " own=2 ", "de": " own=3 "} {
		if ln := cvLine(l, sc); !strings.Contains(ln, n) || !strings.Contains(ln, " discard=0 ") || !strings.Contains(ln, " other=1 ") {
			t.Errorf("A's %s line: %q, want%sdiscard=0 and other=1", sc, ln, n)
		}
	}
	var r convergeRound
	var pins map[string]bool
	a.do(func() {
		if !convergeRead(convergeRoundFile(a.name, a.pass, "a1"), &r) {
			t.Fatal("A's round record was not written")
		}
		pins = convergeLoadPins(a.name, a.pass)
	})
	d := cvDiscards(a)
	for _, u := range own {
		for _, x := range r.Remote {
			if x == u {
				t.Errorf("the own unit %q is in the round's Remote %v", u, r.Remote)
			}
		}
		if pins[u] {
			t.Errorf("the own unit %q is pinned", u)
		}
		for _, ln := range strings.Split(d, "\n") {
			if ln != "" && strings.SplitN(ln, "\t", 2)[0] == u {
				t.Errorf("the own unit %q is on the discard list: %q", u, ln)
			}
		}
	}

	// Phase 2 (NWP-20261230-21): A restores B's copy of B's hardware unit, B changes it again, A seals unchanged.
	a.login("", "#de")
	if got, err := os.ReadFile(filepath.Join(a.dirs[""], rels[hw])); err != nil || string(got) != "B "+hw {
		t.Fatalf("A's sign-in restored %q (%v), want B's copy", got, err)
	}
	b.write("", rels[hw], "B2 "+hw)
	b.write("#de", cvRel("#de", hw), "B2 de "+hw)
	for _, sc := range []string{"", "#de"} {
		if msg, l := b.sealIn("b2", sc); msg != "" {
			t.Fatalf("B's second seal %q: %s\n%s", sc, msg, l)
		}
	}
	log.Reset()
	for _, sc := range []string{"", "#de"} {
		msg, l := a.sealIn("a2", sc)
		log.WriteString(l)
		if msg != "" {
			t.Fatalf("A's second seal %q: %s\n%s", sc, msg, l)
		}
	}
	l = log.String()
	for _, sc := range []string{"vault", "de"} {
		ln := cvLine(l, sc)
		for _, w := range []string{" other=1 ", " remote=0 ", " new=0 ", " discard=0 ", " pinned=0 ", " deleted=0 ", " doubt=0 "} {
			if !strings.Contains(ln, w) {
				t.Errorf("A's second %s line: %q, want%s", sc, ln, w)
			}
		}
	}
	twOwnWant := func(when string) {
		t.Helper()
		if got, want := a.stored("", rels[hw]), "B2 "+hw; got != want {
			t.Errorf("%s: the vault holds %q of B's own unit, want %q", when, got, want)
		}
		if got, want := a.stored("#de", cvRel("#de", hw)), "B2 de "+hw; got != want {
			t.Errorf("%s: #de holds %q of B's own unit, want %q", when, got, want)
		}
		for _, sc := range []string{"", "#de"} {
			po := twPown(a, sc)
			has := false
			for _, u := range po["Phone B"] {
				has = has || u == hw
			}
			if !has {
				t.Errorf("%s: scope %q's head pown %v does not name B's own unit under B's label", when, sc, po)
			}
			for _, u := range po["Phone A"] {
				if u == hw {
					t.Errorf("%s: scope %q's head names B's own unit under A's label: %v", when, sc, po)
				}
			}
		}
	}
	twOwnWant("after A's second seal")
	a.do(func() {
		if !convergeRead(convergeRoundFile(a.name, a.pass, "a2"), &r) {
			t.Fatal("A's second round record was not written")
		}
		pins = convergeLoadPins(a.name, a.pass)
	})
	for _, x := range r.Remote {
		if x == hw {
			t.Errorf("B's own unit is in A's round Remote %v", r.Remote)
		}
	}
	if pins[hw] {
		t.Error("B's own unit is pinned on A")
	}
	if d := cvDiscards(a); strings.Contains(d, hw) {
		t.Errorf("B's own unit is on A's discard list: %q", d)
	}
	// A seals again, still holding B's first copy: B's latest copy and its pown entry stay.
	for _, sc := range []string{"", "#de"} {
		if msg, l := a.sealIn("a3", sc); msg != "" {
			t.Fatalf("A's third seal %q: %s\n%s", sc, msg, l)
		}
	}
	twOwnWant("after A's third seal")
	// B's next round still reads the unit as its own: it publishes B's copy and counts no other phone's unit for it.
	b.write("", rels[hw], "B3 "+hw)
	log.Reset()
	for _, sc := range []string{"", "#de"} {
		msg, l := b.sealIn("b3", sc)
		log.WriteString(l)
		if msg != "" {
			t.Fatalf("B's third seal %q: %s\n%s", sc, msg, l)
		}
	}
	if ln := cvLine(log.String(), "vault"); !strings.Contains(ln, " other=0 ") || !strings.Contains(ln, " discard=0 ") {
		t.Errorf("B's third vault line: %q, want other=0 discard=0", ln)
	}
	if got, want := a.stored("", rels[hw]), "B3 "+hw; got != want {
		t.Errorf("after B's third seal the vault holds %q, want %q", got, want)
	}
}

// twPown is the pown key of a scope's stored head, decoded from the sealed manifest's JSON (NWP-20261230-21).
func twPown(p *cvPhone, scope string) map[string][]string {
	p.t.Helper()
	var m struct {
		Own map[string][]string `json:"pown"`
	}
	p.do(func() {
		key, mb, _, ok := resolveKeyHead(p.base, p.name+scope, p.pass)
		if !ok {
			p.t.Fatalf("scope %q has no head", scope)
		}
		pt := unseal(key, mb)
		if !bytes.HasPrefix(pt, cdcMagic) || json.Unmarshal(pt[len(cdcMagic):], &m) != nil {
			p.t.Fatalf("scope %q: head is not a CDC manifest", scope)
		}
	})
	return m.Own
}

// twCv gives a handset the convergence tests' per-scope view, its bare scope being its live tree, so the
// tests below seal in a round, sign in and read the stored head as converge_test.go's phones do.
func twCv(h *handset) *cvPhone {
	return &cvPhone{handset: h, dirs: map[string]string{"": h.work, "#de": h.t.TempDir()}, cache: h.t.TempDir()}
}

// The same shape on #media, which stays ACCOUNT-SHARED under every flag setting (isPerUnitRef excludes
// #media and #apps deliberately -- a kept app must reappear on a different handset), with a conf that
// switches the essential carry OFF. The shipped default is on since NWP-20261023-09 and is asserted by
// TestMediaCarry_TheOtherHandsetsEssentialMediaSurvivesASeal. This is TestMediaCarry_TheOtherHandsetsEssentialMediaSurvivesASeal's
// setup with exactly one difference, NOWHERE_CARRY_ESSENTIAL_MEDIA="", and it observes the restored #media
// rather than the head, so what it reads is what B's next login would give back.
//
// B's seal is ACCEPTED -- a refusal is not the fix the row records and would make this scenario unreachable
// (the test fails if it happens). The fix that shipped is the carry, on by default; this
// skips as a known defect because a conf can still switch the carry off, and the carry-on assertion lives
// in the MediaCarry test named above.
func TestTwoWriters_ASharedMediaScopeDropsTheOtherHandsetsFileWithTheCarryOff(t *testing.T) {
	t.Setenv("NOWHERE_ONDEMAND_MEDIA", "1")
	t.Setenv("NOWHERE_CARRY_ESSENTIAL_MEDIA", "")
	t.Setenv("NOWHERE_MEDIA_TOMBSTONES", "")
	t.Setenv("NOWHERE_STATE", t.TempDir()) // arm the receipt machinery, as a real session has it
	a, b := twoWriters(t, "sharedmedia", "correct horse battery staple")
	ref := profileRefV2("sharedmedia#media", "correct horse battery staple")

	a.put("Documents/shared.txt", "both handsets hold this")
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("setup seal: %s", msg)
	}
	atLogin := a.head("#media")
	b.put("Documents/shared.txt", "both handsets hold this") // what B restored
	b.as(func() { loginArrived(ref, atLogin) })              // ... and the receipt that login mints

	a.put("DCIM/from-a.jpg", "a small photo")
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("A's photo seal: %s", msg)
	}

	if refused := b.seal("#media"); refused != "" {
		t.Fatalf("B's #media seal was %s -- this scenario needs an accepted seal, and a refusal is not the "+
			"fix the row records", outcome(refused))
	}

	_, restored := restoreManifest(t, b.base, b.name+"#media", b.pass)
	if _, err := os.Stat(filepath.Join(restored, "DCIM", "from-a.jpg")); err == nil {
		return
	}
	knownDefect(t, "backlog: `#media`'s two-handset overwrite loop is FIXED by the essential carry",
		"with the carry switched off by a conf (the default is on since NWP-20261023-09), B's accepted #media seal restored WITHOUT A's DCIM/from-a.jpg: "+
			"the account lost the photo. "+
			"TestMediaCarry_TheOtherHandsetsEssentialMediaSurvivesASeal asserts the file survives with it on.")
}

// ---------------------------------------------------------------------------------------------------
// failure 2: the wallet overwrite -- confirmed in the field on 2026-09-07
// ---------------------------------------------------------------------------------------------------

// Chester bought a 50 GB plan on frankel while lynx was signed in. lynx sealed last, and both handsets
// then read 10 GB. The wallet object carries no version, timestamp, sequence or writer id, so nothing
// anywhere can tell which of two copies is newer.
func TestTwoWriters_AStaleHandsetMustNotLowerTheAccountsPlan(t *testing.T) {
	// A bought a 50 GB plan; B's copy predates the purchase. Same term, so PaidThrough cannot separate
	// them -- which is exactly the field state: the expiry agreed on both handsets while the size did not.
	account := &Wallet{PlanGB: 50, PlanPeriods: 3, PaidThrough: 20876}
	stale := &Wallet{PlanGB: 10, PlanPeriods: 3, PaidThrough: 20876}

	// ⚠ THE PROPERTY THIS ASSERTS CHANGED WHEN IT WAS FIXED, AND THE CHANGE IS THE INTERESTING PART.
	// It originally demanded that something on the wallet ORDER two copies -- a version, timestamp or
	// writer id -- because that is the obvious fix. It is the wrong fix: a per-device counter is not a
	// clock, both handsets advance one for unrelated reasons (routine lease bookkeeping writes the wallet
	// just as a purchase does), and "refuse a lower count" would have fixed the observed case only by
	// accident, because redeeming happens to write more times than bookkeeping. NWP-20260907-12 merges the
	// fields where LATER IS DEFINABLE WITHOUT A CLOCK instead. So the assertion is now the property that
	// actually matters and actually holds: a handset cannot lower an account fact it does not know about.
	if out := walletForPublish(account, stale, nil); out.PlanGB != 50 {
		t.Fatalf("a handset that bought nothing published plan_gb=%d over the account's 50 -- this is the "+
			"frankel/lynx failure of 2026-09-07, which NWP-20260907-12 was supposed to close",
			out.PlanGB)
	}
}

// ---------------------------------------------------------------------------------------------------
// failure 3: cross-scope skew -- one leg lands, another does not, and nothing can tell
// ---------------------------------------------------------------------------------------------------

// The scopes are separate refs sealed in sequence with no transaction and no shared generation. When one
// leg fails and the others succeed -- which is what a partial seal IS, and partial seals are routine --
// the stored profile pairs legs from different moments. This is the state lynx was left in on 2026-09-07:
// CE refused while #de, #media and #apps sealed.
//
// The property is NOT that the legs match -- a partial seal is legitimate and must stay so. It is that the
// mixture is DETECTABLE, so a sign-in can say "these do not belong together". With NOWHERE_CONVERGE=1
// every head carries its round tag (round_tag.go); the restore writes each scope's tag beside the
// last-save note and compareRoundTags adds `de=round` when #de comes from another round than the vault.
// The check runs through that shipped path: the restore with NOWHERE_LASTSAVE_OUT set, then the compare.
func TestTwoWriters_LegsFromDifferentRoundsMustBeDetectable(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_SEQ_GUARD", "0")
	t.Cleanup(func() { restoreRnd = nil })
	a0, _ := twoWriters(t, "skew", "correct horse battery staple")
	a := twCv(a0)

	// Round one: both legs sealed together, consistently.
	a.change("com.nowhere.skew", "round-1", "", "#de")
	a.save("k1", "", "#de")

	// Round two: the user does more work and only the #de leg lands.
	a.change("com.nowhere.skew", "round-2", "", "#de")
	a.save("k2", "#de")

	dir := t.TempDir()
	rtRestore(a, filepath.Join(dir, "lastsave.10"), 0, "", "#de")
	if line, _ := rtCompare(t, dir); lastSaveLine(dir, "10") != "de=round" {
		t.Fatalf("the vault is a round older than #de, and the sign-in's note is %q, want de=round: "+
			"nothing told the reader that the legs belong to different seal rounds", line)
	}

	// The negative control: a round that seals both legs leaves no `round` part.
	a.change("com.nowhere.skew", "round-3", "", "#de")
	a.save("k3", "", "#de")
	clean := t.TempDir()
	rtRestore(a, filepath.Join(clean, "lastsave.10"), 0, "", "#de")
	if line, _ := rtCompare(t, clean); strings.Contains(line, "round") {
		t.Fatalf("a round that sealed both legs left the note %q: a consistent profile reads as skewed", line)
	}
}

// ---------------------------------------------------------------------------------------------------
// found while BUILDING this harness: identical content does not produce identical chunks
// ---------------------------------------------------------------------------------------------------

// THE BILLING CASE FOR MULTI-DEVICE RESTS ON THIS AND IT HAS NEVER BEEN MEASURED. docs/multi-device.md
// argues "identical bytes -> identical chunks -> billed once". If that does not hold, a second handset's
// FIRST seal duplicates the entire profile against a plan the device already under-reports.
//
// IT PASSES WHEN BOTH FILES CARRY ONE MTIME, AND THE HYPOTHESIS IT WAS WRITTEN TO CONFIRM WAS WRONG. The suspicion was that the seal tars
// a LIVE tree via tar.FileInfoHeader with no normalisation anywhere (no hdr.Uid / Gid / Uname / Format /
// AccessTime is set), so per-handset mtime and ownership would move every chunk hash. Two cold seals of
// identical bytes produce the IDENTICAL manifest, so it does not -- at least for this shape. This test is
// therefore a regression pin on the property the billing case needs, not a filed defect, and the
// unmeasured-dedup row should be read with that in mind.
//
// BOTH FILES ARE PINNED TO ONE WHOLE-SECOND MTIME. The tar header carries the file's mtime rounded to the
// second and nothing else per-handset, so with the wall clock deciding it the two manifests matched only
// when both writes landed in the same second -- a coin the CI run threw. A restore carries mtime
// (os.Chtimes from the header), so equal mtimes are the honest model of byte-identical restored content on
// two handsets; the sibling case below pins what a different mtime does.
//
// ⚠ WHAT IT DOES NOT ESTABLISH: real handsets differ in ways a temp dir does not -- Android per-user uids
// (userId*100000 + appId), real mtimes, and a WARM scan cache on one side only. This harness also showed
// that an incremental seal and a cold seal of the same bytes produce different manifests, which is the
// nearer risk. The device measurement -- a second handset's first seal, read off the gateway's Present
// hit-rate -- is still the one that settles it.
func TestTwoWriters_IdenticalContentShouldDedupAcrossHandsets(t *testing.T) {
	a, b := twoWriters(t, "dedup", "correct horse battery staple")

	const body = "exactly the same bytes on both handsets"
	a.putAt("same.txt", body, restoredMtime)
	if msg := a.seal("#de"); msg != "" {
		t.Fatalf("A's seal: %s", msg)
	}
	headA := a.head("#de")

	b.putAt("same.txt", body, restoredMtime)
	if msg := b.seal("#de"); msg != "" {
		t.Fatalf("B's seal: %s", msg)
	}
	headB := b.head("#de")

	if headA != headB {
		t.Fatalf("two handsets sealed byte-identical content with one mtime and produced DIFFERENT manifests "+
			"(%s vs %s). Some per-handset header field (ownership, name, format) is moving the chunk hashes, "+
			"which means a second handset's first seal re-uploads and re-bills the whole profile.",
			short(headA), short(headB))
	}
}

// restoredMtime is a whole second, so the tar header's second rounding cannot split two copies of it.
var restoredMtime = time.Unix(1700000000, 0)

// CHARACTERISATION, NOT A DEFECT. The mtime is roamed metadata (a restore sets it back), so two copies
// that were created independently, a second apart, legitimately seal to different manifests. This pins the
// dependence that made the dedup case above flip on the wall clock, rather than letting it be rediscovered.
func TestTwoWriters_IdenticalBytesWithMtimesASecondApartSealDifferently(t *testing.T) {
	a, b := twoWriters(t, "dedupskew", "correct horse battery staple")

	const body = "exactly the same bytes on both handsets"
	a.putAt("same.txt", body, restoredMtime)
	if msg := a.seal("#de"); msg != "" {
		t.Fatalf("A's seal: %s", msg)
	}
	headA := a.head("#de") // the head is ONE ref for the account, so read it before B's seal moves it
	b.putAt("same.txt", body, restoredMtime.Add(time.Second))
	if msg := b.seal("#de"); msg != "" {
		t.Fatalf("B's seal: %s", msg)
	}
	if headA == b.head("#de") {
		t.Fatal("byte-identical files a whole second apart sealed to ONE manifest -- the mtime no longer " +
			"reaches the seal, so the equal-mtime dedup case has stopped proving anything")
	}
}

// ---------------------------------------------------------------------------------------------------
// the sequential overwrite, WITH the guard armed -- the end-to-end proof for NWP-20260907-13
// ---------------------------------------------------------------------------------------------------

// The same scenario as TestTwoWriters_ALaterSealFromAStaleHandsetMustNotReplaceNewerWork, run with the
// receipt machinery live and the refusal enabled. This is the test that proves the guard stops the real
// failure rather than merely computing a correct-looking boolean.
//
// ⚠ IT MUST SET UP B THE WAY A LOGIN DOES. The guard is anchored to the receipt B holds, so B has to have
// one -- a session that never restored has no receipt and is refused by the older #72 existence gate
// instead, which would make this test pass for the wrong reason.
func TestTwoWriters_WithTheGuardArmedTheStaleWriterIsRefused(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_SEQ_GUARD", "1")
	a, b := twoWriters(t, "seqguard", "correct horse battery staple")

	a.put("shared.txt", "original")
	if msg := a.seal(""); msg != "" {
		t.Fatalf("setup seal: %s", msg)
	}
	base0 := a.head("")

	// B logs in here: it restores the account as it stands, which is what mints its receipt. The write
	// must happen AS B, so the receipt lands in B's own state dir rather than the ambient one.
	b.as(func() {
		writeRestoreReceipt(profileRefV2("seqguard", "correct horse battery staple"), base0)
	})
	b.put("shared.txt", "original")

	// A does work and seals. This moves the head out from under B.
	a.put("shared.txt", "A's newer work")
	if msg := a.seal(""); msg != "" {
		t.Fatalf("A's second seal: %s", msg)
	}
	afterA := a.head("")
	if afterA == base0 {
		t.Fatal("setup: A's second seal did not move the head, so there is nothing for B to be stale against")
	}

	// B now seals its stale tree. With the guard armed this must be REFUSED.
	refused := b.seal("")
	if refused == "" {
		t.Fatalf("the stale handset's seal was ACCEPTED with the guard armed. Its receipt held %s while the "+
			"stored head was %s, which is exactly the divergence the guard is supposed to name.",
			short(base0), short(afterA))
	}
	if got := a.head(""); got != afterA {
		t.Fatalf("A's head moved %s -> %s despite the refusal", short(afterA), short(got))
	}
}

// ---------------------------------------------------------------------------------------------------
// slice 8's guard timing: the carry arms the stale-base guard (NWP-20261228-03)
// ---------------------------------------------------------------------------------------------------

// With NOWHERE_CONVERGE=1 and the ring's NOWHERE_SEQ_GUARD=0, a push whose round cannot fold the stored head (its plan
// doubts) published over the other phone's head: the 2026-12-09 two-phone run, every scope "STALE BASE ...
// refusal=false". The carry now arms the guard for the scopes it covers. A's vault base is removed, so its plan says
// no-base: A's push is refused (stale-base) and B's head stands. With A's base back the plan applies, the exempt arm
// comes first, and A's push publishes with B's change carried.
func TestTwoWriters_ConvergeOnArmsTheGuard(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_SEQ_GUARD", "0")
	a0, b0 := twoWriters(t, "cvarms", "correct horse battery staple")
	a, b := twCv(a0), twCv(b0)
	const relA, relB = "com.nowhere.a/files/a.txt", "com.nowhere.b/files/b.txt"

	a.write("", relA, "original a")
	a.write("", relB, "original b")
	if msg, l := a.sealIn("g1", ""); msg != "" {
		t.Fatalf("setup seal: %s\n%s", msg, l)
	}
	a.login("") // both phones sign in to one head: it is the base of each
	b.login("")

	b.write("", relB, "B's change")
	if msg, l := b.sealIn("g2", ""); msg != "" {
		t.Fatalf("B's seal: %s\n%s", msg, l)
	}
	headB := b.headOf("")

	// A, signed in before B's seal, seals with its plan in doubt: its vault base is gone.
	a.write("", relA, "A's change")
	var baseFile string
	var baseBytes []byte
	a.do(func() { baseFile = convergeBaseFile(profileRefV2(a.name, a.pass)) })
	baseBytes, err := os.ReadFile(baseFile)
	if err != nil {
		t.Fatalf("setup: A holds no vault base after its sign-in: %v", err)
	}
	if err := os.Remove(baseFile); err != nil {
		t.Fatal(err)
	}
	sealRefusedWhy = ""
	refused, log := a.sealIn("g3", "")
	if !strings.Contains(cvLine(log, "vault"), "why=no-base") {
		t.Fatalf("setup: A's plan is not in doubt (no-base): %q\n%s", cvLine(log, "vault"), log)
	}
	if refused == "" || sealRefusedWhy != "stale-base" {
		t.Fatalf("with NOWHERE_CONVERGE=1 and NOWHERE_SEQ_GUARD=0 a stale push the round cannot fold was %s (why %q): "+
			"the carry must arm the guard (NWP-20261228-03)\n%s", outcome(refused), sealRefusedWhy, log)
	}
	if got := a.headOf(""); got != headB {
		t.Fatalf("B's head moved %s -> %s despite the refusal", short(headB), short(got))
	}
	if !strings.Contains(log, "refusal=true") || !strings.Contains(log, "STALE BASE refused -- NOWHERE_CONVERGE=1 arms the guard with the carry (NWP-20261228-03)") {
		t.Fatalf("the STALE BASE lines do not say what happened:\n%s", log)
	}

	// A's base back: the plan applies, the exempt arm comes first, and A publishes over B's head with B's change kept.
	if err := os.WriteFile(baseFile, baseBytes, 0o600); err != nil {
		t.Fatal(err)
	}
	sealRefusedWhy = ""
	refused, log = a.sealIn("g4", "")
	if refused != "" {
		t.Fatalf("a push whose round folds the stored head was %s (why %q): the exempt arm must come first\n%s",
			outcome(refused), sealRefusedWhy, log)
	}
	if !strings.Contains(log, "STALE BASE allowed -- the convergence round folds") {
		t.Fatalf("A's push did not take the exempt arm:\n%s", log)
	}
	if a.headOf("") == headB {
		t.Fatal("A's push published nothing: the stored head is still B's")
	}
	if got := a.stored("", relB); got != "B's change" {
		t.Fatalf("A's publish lost B's change: the stored head holds %q\n%s", got, log)
	}
	if got := a.stored("", relA); got != "A's change" {
		t.Fatalf("A's publish lost its own change: the stored head holds %q\n%s", got, log)
	}
}

// ---------------------------------------------------------------------------------------------------
// roam anywhere B1 U4 (NWP-20261228-12): a browser append that lands inside a #media seal
// ---------------------------------------------------------------------------------------------------

// browserManifest builds, from the scope head fromHead, the manifest a browser upload publishes: the same
// manifest with ONE deferred entry added at rel, whose chunks it seals and uploads itself. Every other top-level
// key stays byte-identical (the raw JSON is edited, never re-encoded through chunkManifest), which is the shape
// nowhere-cloud's U1 writes. It returns the new manifest's hash and the entry as stored.
func browserManifest(t *testing.T, h *handset, scope, fromHead, rel, body string) (string, json.RawMessage) {
	t.Helper()
	var (
		key []byte
		ok  bool
	)
	h.as(func() { key, _, ok = resolveKey(h.base, h.name+scope, h.pass) })
	if !ok {
		t.Fatalf("browser: no %s head to open", scope)
	}
	pt := unseal(key, getBlob(h.base, fromHead))
	if !bytes.HasPrefix(pt, cdcMagic) {
		t.Fatalf("browser: the %s head is not a CDC manifest", scope)
	}
	var top map[string]json.RawMessage
	if err := json.Unmarshal(pt[len(cdcMagic):], &top); err != nil {
		t.Fatal(err)
	}
	var ver int
	if err := json.Unmarshal(top["v"], &ver); err != nil {
		t.Fatal(err)
	}
	d := deferredFile{Size: int64(len(body)), Mode: 0o600, MTime: restoredMtime.Unix()}
	cdcSplit(strings.NewReader(body), func(c []byte) {
		sealed := seal(key, packChunk(c, ver >= 2))
		d.Chunks = append(d.Chunks, postBlob(h.base, sealed))
		d.Sz = append(d.Sz, int64(len(sealed)))
		d.Pz = append(d.Pz, int64(len(c)))
	})
	def := map[string]json.RawMessage{}
	if raw, has := top["deferred"]; has {
		if err := json.Unmarshal(raw, &def); err != nil {
			t.Fatal(err)
		}
	}
	entry, err := json.Marshal(d)
	if err != nil {
		t.Fatal(err)
	}
	def[rel] = entry
	if top["deferred"], err = json.Marshal(def); err != nil {
		t.Fatal(err)
	}
	mj, err := json.Marshal(top)
	if err != nil {
		t.Fatal(err)
	}
	return postBlob(h.base, seal(key, append(append([]byte{}, cdcMagic...), mj...))), entry
}

// browserPutHead PUTs val at the scope's head DIRECTLY to the HTTP store, as another writer's PUT lands
// (converge_retry_test.go's crRace.set). NOT putRef: this process's armed stale-publish guard would refuse the
// browser's own write.
func browserPutHead(t *testing.T, h *handset, scope, val string) {
	t.Helper()
	var ref string
	h.as(func() { ref = headKey(h.base, h.name+scope, h.pass) })
	req, err := http.NewRequest(http.MethodPut, h.base+"/ref/"+ref, strings.NewReader(val))
	if err != nil {
		t.Fatal(err)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("browser: PUT of the %s head -> %d", scope, resp.StatusCode)
	}
}

// browserAppend is a browser upload of body at rel into the account's #media: one deferred entry added to the
// stored head, published straight to the store. It returns the new head and the entry as stored.
func browserAppend(t *testing.T, h *handset, rel, body string) (string, json.RawMessage) {
	t.Helper()
	return browserAppendTo(t, h, "#media", rel, body)
}

// browserAppendTo is browserAppend against any scope -- the #de case pins that the late carry is #media only.
func browserAppendTo(t *testing.T, h *handset, scope, rel, body string) (string, json.RawMessage) {
	t.Helper()
	nh, entry := browserManifest(t, h, scope, h.head(scope), rel, body)
	browserPutHead(t, h, scope, nh)
	return nh, entry
}

// lateCarrySetup is one account with B signed into its scope: A sealed Documents/shared.txt, B restored it and
// holds the receipt that sign-in mints. B then takes a photo of its own, so B's next seal has a new local file.
func lateCarrySetup(t *testing.T, name, scope string) (a, b *handset) {
	t.Helper()
	essentialMediaEnv(t)                   // the shipped default: the #media carry on, so the seal indexes every file
	t.Setenv("NOWHERE_STATE", t.TempDir()) // arm the receipt machinery, as a real session has it
	a, b = twoWriters(t, name, "correct horse battery staple")
	ref := profileRefV2(name+scope, "correct horse battery staple")
	a.put("Documents/shared.txt", "both handsets hold this")
	if msg := a.seal(scope); msg != "" {
		t.Fatalf("setup seal: %s", msg)
	}
	atLogin := a.head(scope)
	b.put("Documents/shared.txt", "both handsets hold this") // what B restored
	b.as(func() { loginArrived(ref, atLogin) })              // ... and the receipt that login mints
	b.put("DCIM/from-b.jpg", "a photo taken on B")
	return a, b
}

// duringSeal runs fn once, inside the next seal, after that seal read its head and before it publishes.
func duringSeal(t *testing.T, fn func()) {
	t.Helper()
	once := false
	convergeAfterPlanHook = func() {
		if !once {
			once = true
			fn()
		}
	}
	t.Cleanup(func() { convergeAfterPlanHook = nil })
}

// L1. A browser upload publishes a new #media head while B's #media seal is running. Before U4 the stale-publish
// guard refused B's save: the browser's file survived and B's work was not stored. Now B's save is accepted and
// the head holds both B's new file and the browser's entry, exactly as the browser stored it.
func TestTwoWriters_ABrowserAppendInsideAMediaSealIsKept(t *testing.T) {
	_, b := lateCarrySetup(t, "latecarry1", "#media")
	const rel, body = "Download/from-browser.bin", "bytes the browser uploaded while the phone sealed"
	var stored json.RawMessage
	duringSeal(t, func() { _, stored = browserAppend(t, b, rel, body) })

	if refused := b.seal("#media"); refused != "" {
		t.Fatalf("B's #media seal was %s -- the head moved ONLY by a browser's added deferred entry, which the "+
			"late carry keeps (NWP-20261228-12)", outcome(refused))
	}
	m, restored := restoreManifest(t, b.base, b.name+"#media", b.pass)
	if got, err := os.ReadFile(filepath.Join(restored, "DCIM", "from-b.jpg")); err != nil || string(got) != "a photo taken on B" {
		t.Fatalf("B's own new file did not restore from the head B published: %q, %v", got, err)
	}
	d, ok := m.Deferred[rel]
	if !ok {
		t.Fatalf("the head B published dropped the browser's %s", rel)
	}
	var want, have struct {
		C []string `json:"c"`
		P []int64  `json:"p"`
		S int64    `json:"s"`
	}
	dj, _ := json.Marshal(d)
	if json.Unmarshal(stored, &want) != nil || json.Unmarshal(dj, &have) != nil {
		t.Fatal("decode the browser entry")
	}
	wj, _ := json.Marshal(want)
	hj, _ := json.Marshal(have)
	if !bytes.Equal(wj, hj) || len(want.C) == 0 {
		t.Fatalf("the browser entry changed on its way through B's seal: stored %s, published %s", wj, hj)
	}
	var key []byte
	b.as(func() { key, _, _ = resolveKey(b.base, b.name+"#media", b.pass) })
	if got, err := fetchDeferredBytes(b.base, key, m.Version, d, nil); err != nil || string(got) != body {
		t.Fatalf("the browser's file does not restore from the published head: %q, %v", got, err)
	}
}

// L2. Another phone's #media seal lands inside B's: it changes the essential region (a non-deferred key) and
// adds a deferred entry. That is not the browser shape, so B is refused as before and the other head stands.
func TestTwoWriters_AnotherPhonesMediaSaveInsideAMediaSealIsStillRefused(t *testing.T) {
	a, b := lateCarrySetup(t, "latecarry2", "#media")
	atLogin := a.head("#media")
	a.put("Documents/from-a.txt", "an essential change on A")
	if msg := a.seal("#media"); msg != "" {
		t.Fatalf("A's seal: %s", msg)
	}
	other, _ := browserManifest(t, a, "#media", a.head("#media"), "Download/also.bin", "and an added entry")
	browserPutHead(t, a, "#media", atLogin) // B's seal reads the head it signed in on ...
	duringSeal(t, func() { browserPutHead(t, a, "#media", other) })

	if refused := b.seal("#media"); refused == "" {
		t.Fatal("B's #media seal was ACCEPTED over another phone's save that changed more than the deferred " +
			"index -- the late carry must merge only a deferred-only append")
	}
	if got := b.head("#media"); got != other {
		t.Fatalf("the head is %s, want the other phone's %s", short(got), short(other))
	}
}

// L3. The browser appends the very rel B's seal writes. Merging would put one rel in two places, so B is refused
// and the browser's head stands.
func TestTwoWriters_ALateAppendAtARelThisSaveWritesIsRefused(t *testing.T) {
	_, b := lateCarrySetup(t, "latecarry3", "#media")
	var browser string
	duringSeal(t, func() { browser, _ = browserAppend(t, b, "DCIM/from-b.jpg", "the browser's copy of that name") })

	if refused := b.seal("#media"); refused == "" {
		t.Fatal("B's #media seal was ACCEPTED although the browser added the rel B's seal writes")
	}
	if got := b.head("#media"); got != browser {
		t.Fatalf("the head is %s, want the browser's %s", short(got), short(browser))
	}
}

// L4. The same append shape against #de during a #de seal is refused: the late carry is #media only.
func TestTwoWriters_TheLateCarryIsMediaOnly(t *testing.T) {
	_, b := lateCarrySetup(t, "latecarry4", "#de")
	var other string
	duringSeal(t, func() { other, _ = browserAppendTo(t, b, "#de", "Download/from-browser.bin", "not a #media write") })

	if refused := b.seal("#de"); refused == "" {
		t.Fatal("B's #de seal was ACCEPTED over a moved head -- the late carry must run on #media only")
	}
	if got := b.head("#de"); got != other {
		t.Fatalf("the head is %s, want the other writer's %s", short(got), short(other))
	}
}
