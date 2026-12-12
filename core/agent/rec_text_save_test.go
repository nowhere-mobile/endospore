package main

// NWP-20261228-05: the texts' save, `rec-save ... sms` (rec_text_save.go), and the commit that advances every kind
// (recSaveCommit). The tool's rows are strings; roamd and the store are not run. Every test has its own profile names
// and, through rwSetup (rec_wire_test.go), its own NOWHERE_STATE and a fixed clock. The session's text files (the merge
// key and the two base tables) are written here as the sign-in half writes them.

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// tsvBody, tsvAddr and tsvMID are the fixture's private texts: no line may print them, plain or hex.
func tsvBody(i int) string { return fmt.Sprintf("rts secret body %d", i) }
func tsvAddr(i int) string { return fmt.Sprintf("+1555019%04d", i) }
func tsvMID(i int) string  { return fmt.Sprintf("rts-mid-%d@mmsc", i) }

// tsvSms is SMS i as sms-rows prints it.
func tsvSms(i int) string {
	return fmt.Sprintf("s\t1\t%s\t%d\t0\t%s\t1\t1\t0", recSmsHx(tsvAddr(i)), 1700000000000+int64(i)*1000, recSmsHx(tsvBody(i)))
}

// tsvMms is MMS i as sms-rows prints it: one text part, and media parts when media.
func tsvMms(i int, media bool) string {
	m := 0
	if media {
		m = 1
	}
	return fmt.Sprintf("m\t%s\t1\t%d\t0\t1\t1\t0\t137:%s\t%s\t%d", recSmsHx(tsvMID(i)), 1700000000+int64(i),
		recSmsHx(tsvAddr(i)), recSmsHx(tsvBody(100+i)), m)
}

// tsvRows is the tool's output for lines.
func tsvRows(lines ...string) string {
	return strings.Join(lines, "\n") + fmt.Sprintf("\nend %d\n", len(lines))
}

func tsvParse(t *testing.T, in string) ([]recSmsRow, []recMmsRow) {
	t.Helper()
	s, m, ok := recSmsParse([]byte(in))
	if !ok {
		t.Fatalf("fixture rows do not parse")
	}
	return s, m
}

// tsvWorld is a signed-in session of p with base rows: the flag on, the merge key and both base tables written as the
// sign-in half writes them, the vault's restore receipt (when receipt), an empty restored set and an out dir that holds
// a call.set of another kind. It returns the set dir and the out dir.
func tsvWorld(t *testing.T, p, base string, receipt bool) (string, string) {
	t.Helper()
	rwSetup(t, "1", p)
	mk := mergeKey(rwDK)
	if err := publishReceiptFile(recBaseFile(p, rwPass, "textkey"), mk); err != nil {
		t.Fatal(err)
	}
	s, m := tsvParse(t, base)
	ts, _ := recSmsBuildBase(mk, s)
	tm, _ := recMmsBuildBase(mk, m)
	if convergeWrite(recBaseFile(p, rwPass, "sms"), ts) != nil || convergeWrite(recBaseFile(p, rwPass, "mms"), tm) != nil {
		t.Fatal("the base tables did not write")
	}
	if receipt {
		rwReceipt(t, p)
	}
	set, out := t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(out, "call.set"), []byte("call kind sentinel"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("NOWHERE_REC_SET", set)
	t.Setenv("NOWHERE_REC_SET_RC", "0")
	t.Setenv("NOWHERE_REC_OUT", out)
	return set, out
}

// tsvBase is four SMS and five MMS, the fifth a media MMS.
var tsvBase = tsvRows(tsvSms(1), tsvSms(2), tsvSms(3), tsvSms(4), tsvMms(1, false), tsvMms(2, false), tsvMms(3, false),
	tsvMms(4, false), tsvMms(5, true))

// tsvLive is the base with SMS 4 and MMS 4 deleted on this phone; the media MMS is still here.
var tsvLive = tsvRows(tsvSms(1), tsvSms(2), tsvSms(3), tsvMms(1, false), tsvMms(2, false), tsvMms(3, false),
	tsvMms(5, true))

func tsvSmsID(t *testing.T, i int) string {
	s, _ := tsvParse(t, tsvRows(tsvSms(i)))
	return recSmsHexID(rwDK, s[0])
}

func tsvMmsID(t *testing.T, i int, media bool) string {
	_, m := tsvParse(t, tsvRows(tsvMms(i, media)))
	return recMmsHexID(rwDK, m[0])
}

// tsvDel reads one deletion file of the out dir as a set of ids.
func tsvDel(t *testing.T, dir, name, kind string) map[string]bool {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dir, name))
	if err != nil {
		t.Fatalf("no %s", name)
	}
	d, err := recDelDecodeKind(b, kind)
	if err != nil {
		t.Fatalf("%s: %v", name, err)
	}
	return recWireDelIDs(d)
}

// tsvNames is the four files the texts' save owns in a #rec directory.
var tsvNames = []string{"sms.set", "sms.del", "mms.set", "mms.del"}

// tsvCopy copies the four text files of src into dst (a restored set as the last push left it).
func tsvCopy(t *testing.T, src, dst string) {
	t.Helper()
	for _, n := range tsvNames {
		b, err := os.ReadFile(filepath.Join(src, n))
		if err != nil {
			t.Fatalf("no %s", n)
		}
		if err := os.WriteFile(filepath.Join(dst, n), b, 0o600); err != nil {
			t.Fatal(err)
		}
	}
}

func TestRecTextSave(t *testing.T) {
	mk := mergeKey(rwDK)

	t.Run("a live deletion recorded, both kinds written, the call kind's file untouched", func(t *testing.T) {
		const p = "rtssave"
		_, o := tsvWorld(t, p, tsvBase, true)
		rc, out := rwSave(p, "sms", tsvLive)
		for _, l := range []string{"rec del sms: ok would=1 base=4\n", "rec del mms: ok would=1 base=5\n",
			"rec save sms: out=3 recorded=1 del=1\n", "rec save mms: out=3 recorded=1 del=1 held=1\n"} {
			if !strings.Contains(out, l) {
				t.Errorf("no line %q", l)
			}
		}
		if rc != 0 {
			t.Fatalf("rc %d: %q", rc, out)
		}
		if got := rwRead(filepath.Join(o, "call.set")); got != "call kind sentinel" {
			t.Errorf("another kind's file changed: %q", got)
		}
		sd, md := tsvDel(t, o, "sms.del", "sms"), tsvDel(t, o, "mms.del", "mms")
		if len(sd) != 1 || !sd[tsvSmsID(t, 4)] {
			t.Errorf("sms.del does not hold exactly the deleted SMS: %d ids", len(sd))
		}
		if len(md) != 1 || !md[tsvMmsID(t, 4, false)] {
			t.Errorf("mms.del does not hold exactly the deleted MMS: %d ids", len(md))
		}
		if md[tsvMmsID(t, 5, true)] {
			t.Errorf("the held media MMS was recorded deleted")
		}
		sb, _ := os.ReadFile(filepath.Join(o, "sms.set"))
		ss, err := recSmsSetDecode(mk, sb)
		if err != nil || len(ss) != 3 {
			t.Errorf("sms.set: %d records, %v", len(ss), err)
		}
		mb, _ := os.ReadFile(filepath.Join(o, "mms.set"))
		ms, err := recMmsSetDecode(mk, mb)
		if err != nil || len(ms) != 3 {
			t.Errorf("mms.set: %d records, %v", len(ms), err)
		}
		for _, r := range ms {
			if r.ID == tsvMmsID(t, 5, true) {
				t.Errorf("the media MMS is in mms.set")
			}
		}
		fs, fm := recBaseFile(p, rwPass, "sms"), recBaseFile(p, rwPass, "mms")
		var nts, ntm recBaseTable
		if !convergeRead(fs+".next", &nts) || len(nts.IDs) != 3 || !convergeRead(fm+".next", &ntm) || len(ntm.IDs) != 4 {
			t.Errorf("the pending bases are not the live tables: sms %d, mms %d", len(nts.IDs), len(ntm.IDs))
		}
		if _, ok := ntm.IDs[tsvMmsID(t, 5, true)]; !ok {
			t.Errorf("the pending MMS base lacks the live media MMS")
		}
		var bs recBaseTable
		if !convergeRead(fs, &bs) || len(bs.IDs) != 4 {
			t.Errorf("the base advanced before the commit")
		}
	})

	t.Run("a doubt verdict records nothing", func(t *testing.T) {
		const p = "rtsdoubt"
		_, o := tsvWorld(t, p, tsvBase, false) // no restore receipt: doubt
		rc, out := rwSave(p, "sms", tsvLive)
		if rc != 0 || !strings.Contains(out, "rec del sms: doubt would=1 base=4\n") ||
			!strings.Contains(out, "rec del mms: doubt would=1 base=5\n") ||
			!strings.Contains(out, "rec save sms: out=3 recorded=0 del=0\n") ||
			!strings.Contains(out, "rec save mms: out=3 recorded=0 del=0 held=1\n") {
			t.Fatalf("rc %d: %q", rc, out)
		}
		if len(tsvDel(t, o, "sms.del", "sms")) != 0 || len(tsvDel(t, o, "mms.del", "mms")) != 0 {
			t.Errorf("a doubt verdict recorded a deletion")
		}
	})

	t.Run("a bound on one kind does not license the other", func(t *testing.T) {
		const p = "rtsbound"
		_, o := tsvWorld(t, p, tsvBase, true)
		// Two of four SMS gone: more than a quarter, bound. One of five MMS: ok.
		rc, out := rwSave(p, "sms", tsvRows(tsvSms(1), tsvSms(2), tsvMms(1, false), tsvMms(2, false), tsvMms(3, false),
			tsvMms(5, true)))
		if rc != 0 || !strings.Contains(out, "rec del sms: bound would=2 base=4\n") ||
			!strings.Contains(out, "rec del mms: ok would=1 base=5\n") {
			t.Fatalf("rc %d: %q", rc, out)
		}
		if len(tsvDel(t, o, "sms.del", "sms")) != 0 || len(tsvDel(t, o, "mms.del", "mms")) != 1 {
			t.Errorf("the verdicts were not per kind")
		}
	})

	t.Run("unchanged gives 3", func(t *testing.T) {
		const p = "rtssame"
		set, o := tsvWorld(t, p, tsvBase, true)
		if rc, out := rwSave(p, "sms", tsvLive); rc != 0 {
			t.Fatalf("first save rc %d: %q", rc, out)
		}
		tsvCopy(t, o, set)
		o2 := t.TempDir()
		t.Setenv("NOWHERE_REC_OUT", o2)
		rc, out := rwSave(p, "sms", tsvLive)
		if rc != 3 || !strings.HasSuffix(out, "rec save sms: unchanged\n") {
			t.Fatalf("rc %d: %q", rc, out)
		}
		for _, n := range tsvNames {
			if rwExists(filepath.Join(o2, n)) {
				t.Errorf("unchanged wrote %s", n)
			}
		}
		if rwExists(recBaseFile(p, rwPass, "sms")+".next") || rwExists(recBaseFile(p, rwPass, "mms")+".next") {
			t.Errorf("unchanged left a pending base")
		}
	})

	t.Run("a remote deletion deletes, a remote record is kept", func(t *testing.T) {
		const p = "rtsremote"
		set, o := tsvWorld(t, p, tsvBase, true)
		del := recDelEncode(recDelSet{Kind: "sms", Del: []recDelEntry{{ID: tsvSmsID(t, 2), T: rwNow - 10}}})
		s9, _ := tsvParse(t, tsvRows(tsvSms(9)))
		if os.WriteFile(filepath.Join(set, "sms.del"), del, 0o600) != nil ||
			os.WriteFile(filepath.Join(set, "sms.set"), recSmsSetEncode(recSmsFromRows(mk, s9)), 0o600) != nil {
			t.Fatal("the set did not write")
		}
		rc, out := rwSave(p, "sms", tsvRows(tsvSms(1), tsvSms(2), tsvSms(3), tsvSms(4), tsvMms(1, false), tsvMms(2, false),
			tsvMms(3, false), tsvMms(4, false), tsvMms(5, true)))
		if rc != 0 || !strings.Contains(out, "rec save sms: out=4 recorded=0 del=1\n") {
			t.Fatalf("rc %d: %q", rc, out)
		}
		sb, _ := os.ReadFile(filepath.Join(o, "sms.set"))
		ss, _ := recSmsSetDecode(mk, sb)
		ids := map[string]bool{}
		for _, r := range ss {
			ids[r.ID] = true
		}
		if ids[tsvSmsID(t, 2)] || !ids[tsvSmsID(t, 9)] {
			t.Errorf("the remote deletion or the remote record was not honoured")
		}
	})

	t.Run("no key is unread key", func(t *testing.T) {
		const p = "rtsnokey"
		_, o := tsvWorld(t, p, tsvBase, true)
		os.Remove(recBaseFile(p, rwPass, "textkey"))
		rc, out := rwSave(p, "sms", tsvLive)
		if rc != 1 || out != "rec save sms: unread key\n" {
			t.Fatalf("rc %d: %q", rc, out)
		}
		if err := os.WriteFile(recBaseFile(p, rwPass, "textkey"), mk[:16], 0o600); err != nil {
			t.Fatal(err)
		}
		if rc, out := rwSave(p, "sms", tsvLive); rc != 1 || out != "rec save sms: unread key\n" {
			t.Fatalf("short key: rc %d: %q", rc, out)
		}
		for _, n := range tsvNames {
			if rwExists(filepath.Join(o, n)) {
				t.Errorf("an unread key wrote %s", n)
			}
		}
	})

	t.Run("refusals write nothing", func(t *testing.T) {
		cases := []struct {
			name, want string
			prep       func(p string)
			in         string
		}{
			{"no sms base", "doubt no-base", func(p string) { os.Remove(recBaseFile(p, rwPass, "sms")) }, tsvLive},
			{"no mms base", "doubt no-base", func(p string) { os.Remove(recBaseFile(p, rwPass, "mms")) }, tsvLive},
			{"an old mms base", "doubt old-base", func(p string) {
				old := time.Unix((rwNow-recDelKeepMin-1)*60, 0)
				os.Chtimes(recBaseFile(p, rwPass, "mms"), old, old)
			}, tsvLive},
			{"a restore that did not exit 0", "doubt set", func(string) { os.Setenv("NOWHERE_REC_SET_RC", "1") }, tsvLive},
			{"no out dir", "doubt out", func(string) { os.Setenv("NOWHERE_REC_OUT", "") }, tsvLive},
			{"a corrupt mms.set", "doubt decode", func(string) {
				os.WriteFile(filepath.Join(os.Getenv("NOWHERE_REC_SET"), "mms.set"), []byte("NRCjunk"), 0o600)
			}, tsvLive},
			{"a call deletion set as sms.del", "doubt decode", func(string) {
				os.WriteFile(filepath.Join(os.Getenv("NOWHERE_REC_SET"), "sms.del"), recDelEncode(recDelSet{Kind: "call"}), 0o600)
			}, tsvLive},
			{"an empty stdin", "unread empty", func(string) {}, ""},
			{"a bad end count", "unread parse", func(string) {}, strings.Replace(tsvLive, "end 7", "end 6", 1)},
		}
		for i, c := range cases {
			p := fmt.Sprintf("rtsrefuse%d", i)
			_, o := tsvWorld(t, p, tsvBase, true)
			c.prep(p)
			rc, out := rwSave(p, "sms", c.in)
			if rc != 1 || out != "rec save sms: "+c.want+"\n" {
				t.Errorf("%s: rc %d: %q", c.name, rc, out)
			}
			for _, n := range tsvNames {
				if rwExists(filepath.Join(o, n)) {
					t.Errorf("%s: wrote %s", c.name, n)
				}
			}
			if rwExists(recBaseFile(p, rwPass, "sms")+".next") || rwExists(recBaseFile(p, rwPass, "mms")+".next") {
				t.Errorf("%s: left a pending base", c.name)
			}
		}
	})

	t.Run("a failed write puts the restored files back", func(t *testing.T) {
		const p = "rtsfail"
		set, o := tsvWorld(t, p, tsvBase, true)
		// A restored set as an earlier push left it: sms.set and sms.del, no mms files. roamd copied it into out.
		del := recDelEncode(recDelSet{Kind: "sms", Del: []recDelEntry{{ID: tsvSmsID(t, 7), T: rwNow - 10}}})
		s9, _ := tsvParse(t, tsvRows(tsvSms(9)))
		setB := recSmsSetEncode(recSmsFromRows(mk, s9))
		for _, d := range []string{set, o} {
			if os.WriteFile(filepath.Join(d, "sms.del"), del, 0o600) != nil ||
				os.WriteFile(filepath.Join(d, "sms.set"), setB, 0o600) != nil {
				t.Fatal("the set did not write")
			}
		}
		// mms.set in out is a non-empty directory: its replace fails after sms.set and sms.del were replaced.
		if os.MkdirAll(filepath.Join(o, "mms.set", "x"), 0o700) != nil {
			t.Fatal("mkdir")
		}
		rc, out := rwSave(p, "sms", tsvLive)
		if rc != 1 || !strings.HasSuffix(out, "rec save sms: unread write\n") {
			t.Fatalf("rc %d: %q", rc, out)
		}
		if !bytes.Equal([]byte(rwRead(filepath.Join(o, "sms.set"))), setB) ||
			!bytes.Equal([]byte(rwRead(filepath.Join(o, "sms.del"))), del) {
			t.Errorf("the restored sms files were not put back")
		}
		if rwExists(filepath.Join(o, "mms.del")) {
			t.Errorf("mms.del, restored absent, was left written")
		}
		if st, err := os.Stat(filepath.Join(o, "mms.set", "x")); err != nil || !st.IsDir() {
			t.Errorf("the directory at mms.set was touched")
		}
		if got := rwRead(filepath.Join(o, "call.set")); got != "call kind sentinel" {
			t.Errorf("another kind's file changed: %q", got)
		}
		if rwExists(recBaseFile(p, rwPass, "sms")+".next") || rwExists(recBaseFile(p, rwPass, "mms")+".next") {
			t.Errorf("a failed write left a pending base")
		}
		ents, _ := os.ReadDir(o)
		for _, e := range ents {
			if strings.HasPrefix(e.Name(), ".") {
				t.Errorf("a staging file was left: %s", e.Name())
			}
		}
		ents, _ = os.ReadDir(set)
		if len(ents) != 2 {
			t.Errorf("the restored dir changed: %d entries", len(ents))
		}
	})

	t.Run("a failed pending base puts the out files back", func(t *testing.T) {
		const p = "rtsfailnext"
		_, o := tsvWorld(t, p, tsvBase, true)
		next := recBaseFile(p, rwPass, "mms") + ".next"
		// A path that cannot be removed or replaced by a file: the mms pending base does not write.
		if os.MkdirAll(filepath.Join(next, "x"), 0o700) != nil {
			t.Fatal("mkdir")
		}
		rc, out := rwSave(p, "sms", tsvLive)
		if rc != 1 || !strings.HasSuffix(out, "rec save sms: unread write\n") {
			t.Fatalf("rc %d: %q", rc, out)
		}
		for _, n := range tsvNames {
			if rwExists(filepath.Join(o, n)) {
				t.Errorf("%s, restored absent, was left written", n)
			}
		}
		if rwExists(recBaseFile(p, rwPass, "sms") + ".next") {
			t.Errorf("the sms pending base was left")
		}
	})

	t.Run("off and measure change nothing", func(t *testing.T) {
		for _, mode := range []string{"", "0", "measure"} {
			p := "rtsoff" + mode
			_, o := tsvWorld(t, p, tsvBase, true)
			t.Setenv("NOWHERE_CONVERGE", mode)
			if rc, out := rwSave(p, "sms", tsvLive); rc != 3 || out != "" {
				t.Errorf("mode %q: rc %d: %q", mode, rc, out)
			}
			for _, n := range tsvNames {
				if rwExists(filepath.Join(o, n)) {
					t.Errorf("mode %q wrote %s", mode, n)
				}
			}
		}
	})

	t.Run("usage", func(t *testing.T) {
		rwSetup(t, "1", "rtsusage")
		if rc, _ := rwSave("rtsusage", "mms", tsvLive); rc != 2 {
			t.Errorf("kind mms: rc %d", rc)
		}
	})
}

// tsvPending writes base f and its ".next".
func tsvPending(t *testing.T, f, base, next string) {
	t.Helper()
	if publishReceiptFile(f, []byte(base)) != nil || publishReceiptFile(f+".next", []byte(next)) != nil {
		t.Fatal("the pending base did not write")
	}
}

func TestRecTextSaveCommit(t *testing.T) {
	const p = "rtscommit"
	rwSetup(t, "1", p)
	fc, fs, fm := recBaseFile(p, rwPass, "call"), recBaseFile(p, rwPass, "sms"), recBaseFile(p, rwPass, "mms")
	if rc, out := rwSave(p, "commit", ""); rc != 0 || out != "rec save commit: none\n" {
		t.Fatalf("nothing pending: rc %d: %q", rc, out)
	}
	tsvPending(t, fc, "call old", "call new")
	tsvPending(t, fs, "sms old", "sms new")
	if rc, out := rwSave(p, "commit", ""); rc != 0 || out != "rec save commit: ok n=2\n" {
		t.Fatalf("call and sms: rc %d: %q", rc, out)
	}
	if rwRead(fc) != "call new" || rwRead(fs) != "sms new" || rwExists(fc+".next") || rwExists(fs+".next") {
		t.Errorf("one commit did not advance both the call and the sms base")
	}
	if rc, out := rwSave(p, "commit", ""); rc != 0 || out != "rec save commit: none\n" {
		t.Fatalf("after the commit: rc %d: %q", rc, out)
	}
	tsvPending(t, fc, "call old", "call new")
	tsvPending(t, fs, "sms old", "sms new")
	tsvPending(t, fm, "mms old", "mms new")
	if rc, out := rwSave(p, "commit", ""); rc != 0 || out != "rec save commit: ok n=3\n" {
		t.Fatalf("every kind: rc %d: %q", rc, out)
	}
	if rwRead(fm) != "mms new" || rwExists(fm+".next") {
		t.Errorf("the mms base did not advance")
	}

	// A base that cannot be replaced: failed, and the later kinds stay pending for a later commit.
	tsvPending(t, fs, "sms old", "sms new")
	tsvPending(t, fm, "mms old", "mms new")
	os.Remove(fs)
	if os.MkdirAll(filepath.Join(fs, "x"), 0o700) != nil {
		t.Fatal("mkdir")
	}
	if rc, out := rwSave(p, "commit", ""); rc != 1 || out != "rec save commit: failed\n" {
		t.Fatalf("a failed rename: rc %d: %q", rc, out)
	}
	if !rwExists(fs+".next") || !rwExists(fm+".next") {
		t.Errorf("a failed commit dropped a pending base")
	}

	// The text save's own pending bases advance through the same commit.
	const q = "rtscommitsave"
	tsvWorld(t, q, tsvBase, true)
	if rc, out := rwSave(q, "sms", tsvLive); rc != 0 {
		t.Fatalf("save: rc %d: %q", rc, out)
	}
	if rc, out := rwSave(q, "commit", ""); rc != 0 || out != "rec save commit: ok n=2\n" {
		t.Fatalf("commit after a text save: rc %d: %q", rc, out)
	}
	var ts recBaseTable
	if !convergeRead(recBaseFile(q, rwPass, "sms"), &ts) || len(ts.IDs) != 3 {
		t.Errorf("the sms base is not the saved live table")
	}
}

func TestRecTextSaveNoNames(t *testing.T) {
	var all strings.Builder
	run := func(p string, receipt bool, in string) {
		tsvWorld(t, p, tsvBase, receipt)
		_, out := rwSave(p, "sms", in)
		all.WriteString(out)
		_, out = rwSave(p, "commit", "")
		all.WriteString(out)
	}
	run("rtsnames-ok", true, tsvLive)
	run("rtsnames-doubt", false, tsvLive)
	run("rtsnames-parse", true, "s\tjunk\nend 1\n")
	got := all.String()
	if !strings.Contains(got, "rec save sms: out=") {
		t.Fatalf("the save did not run: %q", got)
	}
	mk := mergeKey(rwDK)
	var forbidden []string
	for i := 1; i <= 5; i++ {
		forbidden = append(forbidden, tsvBody(i), recSmsHx(tsvBody(i)), tsvBody(100+i), recSmsHx(tsvBody(100+i)),
			tsvAddr(i), recSmsHx(tsvAddr(i)), tsvMID(i), recSmsHx(tsvMID(i)))
	}
	s, m := tsvParse(t, tsvBase)
	ts, _ := recSmsBuildBase(mk, s)
	tm, _ := recMmsBuildBase(mk, m)
	for _, tb := range []recBaseTable{ts, tm} {
		for id, dg := range tb.IDs {
			forbidden = append(forbidden, id, dg)
		}
	}
	forbidden = append(forbidden, "rtsnames", rwPass, hex.EncodeToString(mk), os.Getenv("NOWHERE_STATE"))
	for _, f := range forbidden {
		if strings.Contains(got, f) {
			t.Errorf("a line holds a private value (%d bytes)", len(f))
		}
	}
}
