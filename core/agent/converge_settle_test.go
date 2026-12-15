package main

// NWP-20261230-01: the settle record of the sign-in boot wake (converge_settle.go), on converge_test.go's handset
// model. Every test has its own profile name and its own store.

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const cvWakePkg = "com.w.wake"

// cvWake is the sign-in boot wake on this phone: the app's boot receiver writes its data in the vault and #de, and
// roamd's bootwake op appends the package to the session's woke list.
func (p *cvPhone) cvWake(pkg string) {
	p.t.Helper()
	p.write("", pkg+"/files/boot", "woken")
	p.write("#de", pkg+"/shared_prefs/boot.xml", "woken de")
	p.cvWokeList(pkg + "\n")
}

// cvWokeList appends lines to the session's woke list.
func (p *cvPhone) cvWokeList(lines string) {
	p.t.Helper()
	p.do(func() {
		f := convergeWokeFile()
		if f == "" {
			p.t.Fatal("no state directory for the woke list")
		}
		fh, err := os.OpenFile(f, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
		if err != nil {
			p.t.Fatal(err)
		}
		fh.WriteString(lines)
		fh.Close()
	})
}

// cvSettle runs the converge-settle verb's work on this phone's trees.
func (p *cvPhone) cvSettle() (settled, skipped int, word string) {
	p.t.Helper()
	p.do(func() { settled, skipped, word = convergeSettle(p.name, p.pass, p.dirs[""], p.dirs["#de"]) })
	return
}

// cvSettleRec reads this phone's settle record and its raw bytes ("" when there is none).
func (p *cvPhone) cvSettleRec() (rec convergeSettleRec, raw string) {
	p.t.Helper()
	p.do(func() {
		f := convergeSettleFile(p.name, p.pass)
		if f == "" {
			return
		}
		b, err := os.ReadFile(f)
		if err != nil {
			return
		}
		raw = string(b)
		if r, _, _, ok := convergeReadSettle(f); ok {
			rec = r
		}
	})
	return rec, raw
}

// cvStoredSum is the stored head's digest of one unit in one scope ("" when it holds none).
func (p *cvPhone) cvStoredSum(scope, pkg string) (d string) {
	p.t.Helper()
	p.do(func() {
		_, m, ok := convergeRemoteHead(p.base, p.name+scope, p.pass)
		if !ok {
			p.t.Fatalf("scope %q: the stored head is unreadable", scope)
		}
		if s, ok := pkgSumOf(m); ok {
			d = s[pkg]
		}
	})
	return d
}

func cvWantSettled(t *testing.T, p *cvPhone, wantSettled, wantSkipped int) {
	t.Helper()
	n, k, w := p.cvSettle()
	if w != "" || n != wantSettled || k != wantSkipped {
		t.Fatalf("settle: settled=%d skipped=%d word=%q, want settled=%d skipped=%d", n, k, w, wantSettled, wantSkipped)
	}
}

// B's only local write after its restore is the boot wake's, and it is settled. A edits that app and publishes. B's
// round reads the wake's write as no change here: it carries the stored copy, counts woke=1 and lists no discard.
func TestConvergeSettleWakeIsNotAChange(t *testing.T) {
	ps := cvWorld(t, "cvsettlewake", "1", 2, cvWakePkg, "com.o.other")
	a, b := ps[0], ps[1]
	b.cvWake(cvWakePkg)
	cvWantSettled(t, b, 2, 0)
	a.change(cvWakePkg, "A1", cvAllScopes...)
	a.save("w1")
	l := b.save("w2")
	for _, sc := range []string{"vault", "de"} {
		ln := cvLine(l, sc)
		if !strings.Contains(ln, " remote=1 ") || !strings.Contains(ln, " discard=0 ") || !strings.Contains(ln, " woke=1 ") {
			t.Fatalf("B's %s line: %q\n%s", sc, ln, l)
		}
	}
	if d := cvDiscards(b); d != "" {
		t.Fatalf("the wake's write was listed as a discard: %q", d)
	}
	a.save("w3")
	for _, sc := range cvAllScopes {
		cvWant(t, b, sc, cvWakePkg, "A1 "+sc)
	}
	if got := b.stored("", cvWakePkg+"/files/boot"); got != "" {
		t.Fatalf("B's wake bytes were published: %q", got)
	}
	if got := b.stored("#de", cvWakePkg+"/shared_prefs/boot.xml"); got != "" {
		t.Fatalf("B's #de wake bytes were published: %q", got)
	}
}

// One phone: with the flag on, a woken app whose stored digest equals its base is carried, so its stored digest does
// not move and the wake's bytes are not published. Measure publishes the local copy and counts woke=1.
func TestConvergeSettleWakeWithNoRemoteEditPublishesNothing(t *testing.T) {
	t.Run("on", func(t *testing.T) {
		b := cvWorld(t, "cvsettlequieton", "1", 1, cvWakePkg)[0]
		before := map[string]string{"": b.cvStoredSum("", cvWakePkg), "#de": b.cvStoredSum("#de", cvWakePkg)}
		b.cvWake(cvWakePkg)
		cvWantSettled(t, b, 2, 0)
		l := b.save("q1")
		for sc, d := range before {
			if d == "" || b.cvStoredSum(sc, cvWakePkg) != d {
				t.Fatalf("scope %q: the stored digest of the woken app moved (%q)\n%s", sc, d, l)
			}
			ln := cvLine(l, convergeScopeWord(sc))
			if !strings.Contains(ln, " woke=1 ") || !strings.Contains(ln, " unchanged=1 ") || !strings.Contains(ln, " local=0 ") {
				t.Fatalf("scope %q line: %q", sc, ln)
			}
		}
		if got := b.stored("", cvWakePkg+"/files/boot"); got != "" {
			t.Fatalf("the wake's bytes were published: %q", got)
		}
		cvWant(t, b, "", cvWakePkg, "seed "+cvWakePkg+" ")
	})
	t.Run("measure", func(t *testing.T) {
		b := cvWorld(t, "cvsettlequietmeasure", "measure", 1, cvWakePkg)[0]
		b.cvWake(cvWakePkg)
		cvWantSettled(t, b, 2, 0)
		l := b.save("q1")
		if ln := cvLine(l, "vault"); !strings.HasPrefix(ln, "converge measure: ") || !strings.Contains(ln, " woke=1 ") {
			t.Fatalf("measure's vault line: %q\n%s", ln, l)
		}
		if got := b.stored("", cvWakePkg+"/files/boot"); got != "woken" {
			t.Fatalf("measure did not publish the local copy: %q", got)
		}
	})
}

// After the settle, the user edits the woken app: the edit is published as local. The entry then dies with the base
// advance: a later return of the tree to the settled bytes is a real change and is published too.
func TestConvergeSettleLaterEditPublishes(t *testing.T) {
	b := cvWorld(t, "cvsettlelater", "1", 1, cvWakePkg)[0]
	b.cvWake(cvWakePkg)
	cvWantSettled(t, b, 2, 0)
	if l := b.save("e1"); !strings.Contains(cvLine(l, "vault"), " woke=1 ") {
		t.Fatalf("the first round read no wake: %q", cvLine(l, "vault"))
	}
	b.change(cvWakePkg, "E1", "", "#de")
	l := b.save("e2")
	for _, sc := range []string{"", "#de"} {
		cvWant(t, b, sc, cvWakePkg, "E1 "+sc)
		if ln := cvLine(l, convergeScopeWord(sc)); !strings.Contains(ln, " local=1 ") || !strings.Contains(ln, " woke=0 ") {
			t.Fatalf("scope %q: the edit after the settle: %q", sc, ln)
		}
	}
	rec, _ := b.cvSettleRec()
	for _, sc := range []string{"", "#de"} {
		e, has := rec.S[sc][cvWakePkg]
		var live bool
		b.do(func() {
			bs, ok := convergeReadBase(profileRefV2(b.name+sc, b.pass))
			live = ok && convergeLive(e, bs.Sum, cvWakePkg)
		})
		if !has || live {
			t.Fatalf("scope %q: the entry is still live after the base advanced (has=%v)", sc, has)
		}
	}
	// The tree goes back to exactly the settled bytes: the dead entry must not read it as the wake's.
	b.write("", cvRel("", cvWakePkg), "seed "+cvWakePkg+" ")
	b.write("#de", cvRel("#de", cvWakePkg), "seed "+cvWakePkg+" #de")
	l = b.save("e3")
	for _, sc := range []string{"", "#de"} {
		cvWant(t, b, sc, cvWakePkg, "seed "+cvWakePkg+" "+sc)
		if ln := cvLine(l, convergeScopeWord(sc)); !strings.Contains(ln, " woke=0 ") {
			t.Fatalf("scope %q: a dead entry read as woke: %q", sc, ln)
		}
	}
}

// A second settle after an edit does not overwrite a live entry, so the edit is still a change here.
func TestConvergeSettleNotTwice(t *testing.T) {
	b := cvWorld(t, "cvsettletwice", "1", 1, cvWakePkg)[0]
	b.cvWake(cvWakePkg)
	cvWantSettled(t, b, 2, 0)
	rec, raw := b.cvSettleRec()
	if raw == "" || len(rec.K) != 64 || len(rec.S[""]) != 1 || len(rec.S["#de"]) != 1 {
		t.Fatalf("the first settle's record: %s", raw)
	}
	b.do(func() {
		info, err := os.Stat(convergeSettleFile(b.name, b.pass))
		if err != nil || info.Mode().Perm() != 0o600 {
			t.Fatalf("the record's mode: %v %v", info, err)
		}
	})
	b.change(cvWakePkg, "E1", "", "#de")
	b.cvWokeList(cvWakePkg + "\n") // a second wake line for the same app: no second candidate
	cvWantSettled(t, b, 0, 2)
	if _, raw2 := b.cvSettleRec(); raw2 != raw {
		t.Fatalf("a live entry was overwritten:\n%s\n%s", raw, raw2)
	}
	l := b.save("t1")
	for _, sc := range []string{"", "#de"} {
		cvWant(t, b, sc, cvWakePkg, "E1 "+sc)
		if ln := cvLine(l, convergeScopeWord(sc)); !strings.Contains(ln, " local=1 ") || !strings.Contains(ln, " woke=0 ") {
			t.Fatalf("scope %q: %q", sc, ln)
		}
	}
}

// Own units settle nothing, and neither does a session with no own list. Invalid and repeated lines add no
// candidate; a unit absent from the base is skipped; a missing woke list is refused; the flag off writes nothing.
func TestConvergeSettleOwnAndMissingList(t *testing.T) {
	const own = "com.h.own"
	b := cvWorld(t, "cvsettleown", "1", 1, cvWakePkg, own)[0]
	if n, _, w := b.cvSettle(); w != "list" || n != 0 {
		t.Fatalf("a missing woke list: settled=%d word=%q", n, w)
	}
	b.cvWake(cvWakePkg)
	b.write("", own+"/files/boot", "woken own")
	b.write("", "com.n.new/files/boot", "woken new") // not in the base
	b.cvWokeList(own + "\nnot a package!\n" + cvWakePkg + "\ncom.n.new\n")
	var ownFile string
	b.do(func() { ownFile = convergeOwnFile() })
	saved, err := os.ReadFile(ownFile)
	if err != nil {
		t.Fatal(err)
	}
	os.Remove(ownFile)
	if n, _, w := b.cvSettle(); w != "no-own" || n != 0 {
		t.Fatalf("no own list: settled=%d word=%q", n, w)
	}
	if _, raw := b.cvSettleRec(); raw != "" {
		t.Fatalf("no own list wrote a record: %s", raw)
	}
	os.WriteFile(ownFile, append(saved, []byte(own+"\n")...), 0o600)
	cvWantSettled(t, b, 2, 2) // com.n.new is absent from both bases
	rec, raw := b.cvSettleRec()
	for _, sc := range []string{"", "#de"} {
		if _, has := rec.S[sc][own]; has {
			t.Fatalf("scope %q: an own unit was settled: %s", sc, raw)
		}
		if _, has := rec.S[sc][cvWakePkg]; !has {
			t.Fatalf("scope %q: the woken app was not settled: %s", sc, raw)
		}
		if len(rec.S[sc]) != 1 {
			t.Fatalf("scope %q: %s", sc, raw)
		}
	}
	if n, _, w := convergeSettle("bad#de", b.pass, b.dirs[""], b.dirs["#de"]); w != "usage" || n != 0 {
		t.Fatalf("a scoped name: settled=%d word=%q", n, w)
	}
	t.Setenv("NOWHERE_CONVERGE", "0")
	off := cvWorld(t, "cvsettleoff", "0", 1, cvWakePkg)[0]
	off.cvWake(cvWakePkg)
	if n, k, w := off.cvSettle(); n != 0 || k != 0 || w != "" {
		t.Fatalf("off: settled=%d skipped=%d word=%q", n, k, w)
	}
	off.do(func() {
		if _, err := os.Stat(filepath.Join(restoreReceiptDir(), "converge", "settled")); !os.IsNotExist(err) {
			t.Fatalf("off wrote a settle record: %v", err)
		}
	})
}
