package main

// NWP-20261229-03: the records' save, `rec-save ... contact` and `rec-save ... event` (rec_record_save.go), and the
// commit that advances every kind (recSaveCommit). The tool's rows are strings; roamd and the store are not run. Every
// test has its own profile names and, through rwSetup (rec_wire_test.go), its own NOWHERE_STATE and a fixed clock. The
// session's record files (the merge key and the base table) are written here as the sign-in half writes them. These
// tests call only rwSave and the pre-existing record functions, so they build against a tree without this slice and
// fail there on the verb's usage refusal.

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

// The fixture's private values: no line may print them, plain or hex.
func rrsNid(i int) string             { return fmt.Sprintf("rrs-contact-nid-%d", i) }
func rrsName(i int, v string) string  { return fmt.Sprintf("Rrs Person %d %s", i, v) }
func rrsUID(i int) string             { return fmt.Sprintf("rrs-evt-%d@nowhere.test", i) }
func rrsTitle(i int, v string) string { return fmt.Sprintf("Rrs meeting %d %s", i, v) }

// rrsKind is one record kind's fixture: its record i in variant v as the tool prints it, the end line, and the set
// encoder and digests.
type rrsKind struct {
	kind string
	rec  func(i int, v string) string
	end  func(n int) string
	// set encodes the records of rows as the sign-in or an earlier push left them.
	set func(t *testing.T, rows string) []byte
	// digests is each id's digest: from rows (as the tool prints them) or from an encoded set.
	digests    func(t *testing.T, rows string) map[string]string
	setDigests func(t *testing.T, b []byte) map[string]string
	base       func(t *testing.T, rows string) recBaseTable
}

func rrsContactRows(t *testing.T, in string) []recContactRow {
	t.Helper()
	rows, _, ok := recContactParse([]byte(in))
	if !ok {
		t.Fatalf("fixture contact rows do not parse")
	}
	return rows
}

func rrsEventRows(t *testing.T, in string) []recEventRow {
	t.Helper()
	rows, _, ok := recEventParse([]byte(in))
	if !ok {
		t.Fatalf("fixture event rows do not parse")
	}
	return rows
}

func rrsEventSet(mk []byte, rows []recEventRow) []recSetEvent {
	_, kept, _ := recEventBuildBase(mk, rows)
	var s []recSetEvent
	for _, r := range kept {
		s = append(s, recSetEvent{ID: hex.EncodeToString(recEventID(mk, r)), Row: r})
	}
	return s
}

var rrsContact = rrsKind{
	kind: "contact",
	rec: func(i int, v string) string {
		return "c\t" + recSmsHx(rrsNid(i)) + "\t1\t0\t2\t20\n" + recContactD(recContactName, rrsName(i, v)) +
			recContactD(recContactPhone, fmt.Sprintf("555019%02d", i), "2")
	},
	end: func(n int) string { return fmt.Sprintf("end %d 0\n", n) },
	set: func(t *testing.T, rows string) []byte {
		mk := mergeKey(rwDK)
		return recContactSetEncode(recContactSetFromRows(mk, rrsContactRows(t, rows)))
	},
	digests: func(t *testing.T, rows string) map[string]string {
		mk := mergeKey(rwDK)
		return recContactSetDigests(mk, recContactSetFromRows(mk, rrsContactRows(t, rows)))
	},
	setDigests: func(t *testing.T, b []byte) map[string]string {
		mk := mergeKey(rwDK)
		s, err := recContactSetDecode(mk, b)
		if err != nil {
			t.Fatalf("contact.set does not decode: %v", err)
		}
		return recContactSetDigests(mk, s)
	},
	base: func(t *testing.T, rows string) recBaseTable {
		tb, _ := recContactBuildBase(mergeKey(rwDK), rrsContactRows(t, rows))
		return tb
	},
}

var rrsEvent = rrsKind{
	kind: "event",
	rec: func(i int, v string) string {
		return recEventLine(map[int]string{1: recSmsHx(rrsUID(i)), 3: recSmsHx(rrsTitle(i, v))}) + "\n"
	},
	end: func(n int) string { return fmt.Sprintf("end %d 0\n", n) },
	set: func(t *testing.T, rows string) []byte {
		mk := mergeKey(rwDK)
		return recEventSetEncode(rrsEventSet(mk, rrsEventRows(t, rows)))
	},
	digests: func(t *testing.T, rows string) map[string]string {
		mk := mergeKey(rwDK)
		return recEventSetDigests(mk, rrsEventSet(mk, rrsEventRows(t, rows)))
	},
	setDigests: func(t *testing.T, b []byte) map[string]string {
		mk := mergeKey(rwDK)
		s, err := recEventSetDecode(mk, b)
		if err != nil {
			t.Fatalf("event.set does not decode: %v", err)
		}
		return recEventSetDigests(mk, s)
	},
	base: func(t *testing.T, rows string) recBaseTable {
		tb, _, _ := recEventBuildBase(mergeKey(rwDK), rrsEventRows(t, rows))
		return tb
	},
}

var rrsKinds = []rrsKind{rrsContact, rrsEvent}

// rows is the tool's output for records 1..n, each in variant "a" unless vs names another (i -> variant, "" left
// out: deleted on this phone).
func (k rrsKind) rows(n int, vs map[int]string) string {
	var b strings.Builder
	c := 0
	for i := 1; i <= n; i++ {
		v, ok := vs[i]
		if !ok {
			v = "a"
		}
		if v == "" {
			continue
		}
		b.WriteString(k.rec(i, v))
		c++
	}
	b.WriteString(k.end(c))
	return b.String()
}

// id is record i's identity.
func (k rrsKind) id(t *testing.T, i int) string {
	for id := range k.digests(t, k.rec(i, "a")+k.end(1)) {
		return id
	}
	t.Fatal("no id")
	return ""
}

// digest is record i's digest in variant v.
func (k rrsKind) digest(t *testing.T, i int, v string) string {
	for _, d := range k.digests(t, k.rec(i, v)+k.end(1)) {
		return d
	}
	t.Fatal("no digest")
	return ""
}

// The out dir's sentinels of other kinds: the record save never writes or removes them.
var rrsSentinels = []string{"call.set", "sms.set"}

// rrsWorld is a signed-in session of p with base rows: the flag on, the kind's merge key and base table written as the
// sign-in half writes them, the vault's restore receipt (when receipt), a restored set dir holding the base records as
// the last push left them (set.del none), and an out dir holding call.set and sms.set of other kinds. It returns the set
// dir and the out dir.
func rrsWorld(t *testing.T, k rrsKind, p, base string, receipt bool) (string, string) {
	t.Helper()
	rwSetup(t, "1", p)
	if err := publishReceiptFile(recBaseFile(p, rwPass, k.kind+"key"), mergeKey(rwDK)); err != nil {
		t.Fatal(err)
	}
	if convergeWrite(recBaseFile(p, rwPass, k.kind), k.base(t, base)) != nil {
		t.Fatal("the base table did not write")
	}
	if receipt {
		rwReceipt(t, p)
	}
	set, out := t.TempDir(), t.TempDir()
	for _, n := range rrsSentinels {
		if err := os.WriteFile(filepath.Join(out, n), []byte(n+" sentinel"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	rrsPut(t, set, k.kind+".set", k.set(t, base))
	t.Setenv("NOWHERE_REC_SET", set)
	t.Setenv("NOWHERE_REC_SET_RC", "0")
	t.Setenv("NOWHERE_REC_OUT", out)
	return set, out
}

func rrsPut(t *testing.T, dir, name string, b []byte) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, name), b, 0o600); err != nil {
		t.Fatal(err)
	}
}

// rrsUntouched fails when another kind's file in out changed.
func rrsUntouched(t *testing.T, out string) {
	t.Helper()
	for _, n := range rrsSentinels {
		if got := rwRead(filepath.Join(out, n)); got != n+" sentinel" {
			t.Errorf("another kind's file %s changed: %q", n, got)
		}
	}
}

// rrsOut is the published set's digests, by id.
func rrsOut(t *testing.T, k rrsKind, out string) map[string]string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(out, k.kind+".set"))
	if err != nil {
		t.Fatalf("no %s.set", k.kind)
	}
	return k.setDigests(t, b)
}

// rrsDel is the published deletion set's ids.
func rrsDel(t *testing.T, k rrsKind, out string) map[string]bool {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(out, k.kind+".del"))
	if err != nil {
		t.Fatalf("no %s.del", k.kind)
	}
	d, err := recDelDecodeKind(b, k.kind)
	if err != nil {
		t.Fatalf("%s.del: %v", k.kind, err)
	}
	return recWireDelIDs(d)
}

// rrsNone fails when the save left its own files or a pending base.
func rrsNone(t *testing.T, k rrsKind, p, out, why string) {
	t.Helper()
	for _, n := range []string{k.kind + ".set", k.kind + ".del"} {
		if rwExists(filepath.Join(out, n)) {
			t.Errorf("%s: wrote %s", why, n)
		}
	}
	if rwExists(recBaseFile(p, rwPass, k.kind) + ".next") {
		t.Errorf("%s: left a pending base", why)
	}
}

func TestRecRecordSave(t *testing.T) {
	for _, k := range rrsKinds {
		k := k
		base := k.rows(4, nil)
		pre := "rrs" + k.kind

		t.Run(k.kind+": a local-only edit publishes the live record", func(t *testing.T) {
			p := pre + "local"
			_, o := rrsWorld(t, k, p, base, true)
			rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{1: "b"}))
			if rc != 0 || !strings.Contains(out, "rec verdict "+k.kind+": same=3 local=1 remote=0 insert=0 delete=0 discard=0\n") ||
				!strings.HasSuffix(out, "rec save "+k.kind+": out=4 del=0 discard=0\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
			got := rrsOut(t, k, o)
			if len(got) != 4 || got[k.id(t, 1)] != k.digest(t, 1, "b") {
				t.Errorf("the local edit was not published")
			}
			rrsUntouched(t, o)
			var nt recBaseTable
			if !convergeRead(recBaseFile(p, rwPass, k.kind)+".next", &nt) || nt.IDs[k.id(t, 1)] != k.digest(t, 1, "b") {
				t.Errorf("the pending base is not the live table")
			}
			var bt recBaseTable
			if !convergeRead(recBaseFile(p, rwPass, k.kind), &bt) || bt.IDs[k.id(t, 1)] != k.digest(t, 1, "a") {
				t.Errorf("the base advanced before the commit")
			}
		})

		t.Run(k.kind+": a remote-only edit keeps the remote record", func(t *testing.T) {
			p := pre + "remote"
			set, o := rrsWorld(t, k, p, base, true)
			rrsPut(t, set, k.kind+".set", k.set(t, k.rows(4, map[int]string{2: "c"})))
			rc, out := rwSave(p, k.kind, base)
			if rc != 0 || !strings.HasSuffix(out, "rec save "+k.kind+": out=4 del=0 discard=0\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
			if got := rrsOut(t, k, o); got[k.id(t, 2)] != k.digest(t, 2, "c") {
				t.Errorf("the remote edit was not kept")
			}
			rrsUntouched(t, o)
		})

		t.Run(k.kind+": both edited keeps the remote record and counts a discard", func(t *testing.T) {
			p := pre + "both"
			set, o := rrsWorld(t, k, p, base, true)
			rrsPut(t, set, k.kind+".set", k.set(t, k.rows(4, map[int]string{3: "c"})))
			rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{3: "b"}))
			if rc != 0 || !strings.Contains(out, "rec verdict "+k.kind+": same=3 local=0 remote=1 insert=0 delete=0 discard=1\n") ||
				!strings.HasSuffix(out, "rec save "+k.kind+": out=4 del=0 discard=1\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
			if got := rrsOut(t, k, o); got[k.id(t, 3)] != k.digest(t, 3, "c") {
				t.Errorf("the remote copy did not win")
			}
			var nt recBaseTable
			if !convergeRead(recBaseFile(p, rwPass, k.kind)+".next", &nt) || nt.IDs[k.id(t, 3)] != k.digest(t, 3, "b") {
				t.Errorf("the pending base is not the live table (the discarded local edit)")
			}
			rrsUntouched(t, o)
		})

		t.Run(k.kind+": a deleted base record is recorded on an ok verdict and leaves the set", func(t *testing.T) {
			p := pre + "del"
			_, o := rrsWorld(t, k, p, base, true)
			rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{4: ""}))
			if rc != 0 || !strings.Contains(out, "rec del "+k.kind+": ok would=1 base=4\n") ||
				!strings.HasSuffix(out, "rec save "+k.kind+": out=3 del=1 discard=0\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
			if d := rrsDel(t, k, o); len(d) != 1 || !d[k.id(t, 4)] {
				t.Errorf("%s.del does not hold exactly the deleted record: %d ids", k.kind, len(d))
			}
			if got := rrsOut(t, k, o); len(got) != 3 || got[k.id(t, 4)] != "" {
				t.Errorf("the deleted record is still in the set")
			}
			rrsUntouched(t, o)
		})

		t.Run(k.kind+": a doubt verdict records nothing and keeps the record", func(t *testing.T) {
			p := pre + "doubt"
			_, o := rrsWorld(t, k, p, base, false) // no restore receipt: doubt
			rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{4: ""}))
			if rc != 0 || !strings.Contains(out, "rec del "+k.kind+": doubt would=1 base=4\n") ||
				!strings.HasSuffix(out, "rec save "+k.kind+": out=4 del=0 discard=0\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
			if len(rrsDel(t, k, o)) != 0 {
				t.Errorf("a doubt verdict recorded a deletion")
			}
			if got := rrsOut(t, k, o); got[k.id(t, 4)] != k.digest(t, 4, "a") {
				t.Errorf("an unrecorded absence dropped the remote record")
			}
		})

		t.Run(k.kind+": a remote deletion wins over a remote edit", func(t *testing.T) {
			p := pre + "rdel"
			set, o := rrsWorld(t, k, p, base, true)
			rrsPut(t, set, k.kind+".set", k.set(t, k.rows(4, map[int]string{2: "c"})))
			rrsPut(t, set, k.kind+".del", recDelEncode(recDelSet{Kind: k.kind, Del: []recDelEntry{{ID: k.id(t, 2), T: rwNow - 10}}}))
			rc, out := rwSave(p, k.kind, base)
			if rc != 0 || !strings.HasSuffix(out, "rec save "+k.kind+": out=3 del=1 discard=0\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
			if got := rrsOut(t, k, o); got[k.id(t, 2)] != "" {
				t.Errorf("a remotely deleted record was published")
			}
		})

		t.Run(k.kind+": unchanged gives 3", func(t *testing.T) {
			p := pre + "same"
			set, o := rrsWorld(t, k, p, base, true)
			if rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{1: "b"})); rc != 0 {
				t.Fatalf("first save rc %d: %q", rc, out)
			}
			for _, n := range []string{k.kind + ".set", k.kind + ".del"} {
				rrsPut(t, set, n, []byte(rwRead(filepath.Join(o, n))))
			}
			o2 := t.TempDir()
			t.Setenv("NOWHERE_REC_OUT", o2)
			rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{1: "b"}))
			if rc != 3 || !strings.HasSuffix(out, "rec save "+k.kind+": unchanged\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
			rrsNone(t, k, p, o2, "unchanged")
		})

		t.Run(k.kind+": no key is unread key, nothing written", func(t *testing.T) {
			p := pre + "nokey"
			_, o := rrsWorld(t, k, p, base, true)
			os.Remove(recBaseFile(p, rwPass, k.kind+"key"))
			if rc, out := rwSave(p, k.kind, base); rc != 1 || out != "rec save "+k.kind+": unread key\n" {
				t.Fatalf("rc %d: %q", rc, out)
			}
			rrsNone(t, k, p, o, "no key")
			if err := os.WriteFile(recBaseFile(p, rwPass, k.kind+"key"), mergeKey(rwDK)[:16], 0o600); err != nil {
				t.Fatal(err)
			}
			if rc, out := rwSave(p, k.kind, base); rc != 1 || out != "rec save "+k.kind+": unread key\n" {
				t.Fatalf("short key: rc %d: %q", rc, out)
			}
			rrsNone(t, k, p, o, "a short key")
			rrsUntouched(t, o)
		})

		t.Run(k.kind+": refusals write nothing", func(t *testing.T) {
			cases := []struct {
				name, want string
				prep       func(p string)
				in         string
			}{
				{"no base", "doubt no-base", func(p string) { os.Remove(recBaseFile(p, rwPass, k.kind)) }, base},
				{"a base of another version", "doubt no-base", func(p string) {
					convergeWrite(recBaseFile(p, rwPass, k.kind), recBaseTable{V: 9, Kind: k.kind})
				}, base},
				{"an old base", "doubt old-base", func(p string) {
					old := time.Unix((rwNow-recDelKeepMin-1)*60, 0)
					os.Chtimes(recBaseFile(p, rwPass, k.kind), old, old)
				}, base},
				{"a restore that did not exit 0", "unread set", func(string) { os.Setenv("NOWHERE_REC_SET_RC", "1") }, base},
				{"no out dir", "doubt out", func(string) { os.Setenv("NOWHERE_REC_OUT", "") }, base},
				{"a corrupt set", "doubt decode", func(string) {
					rrsPut(t, os.Getenv("NOWHERE_REC_SET"), k.kind+".set", []byte("NRCjunk"))
				}, base},
				{"a call deletion set", "doubt decode", func(string) {
					rrsPut(t, os.Getenv("NOWHERE_REC_SET"), k.kind+".del", recDelEncode(recDelSet{Kind: "call"}))
				}, base},
				{"an empty stdin", "unread empty", func(string) {}, ""},
				{"a bad end count", "unread parse", func(string) {}, strings.Replace(base, "end 4 0", "end 3 0", 1)},
			}
			for i, c := range cases {
				p := fmt.Sprintf("%srefuse%d", pre, i)
				_, o := rrsWorld(t, k, p, base, true)
				c.prep(p)
				rc, out := rwSave(p, k.kind, c.in)
				if rc != 1 || out != "rec save "+k.kind+": "+c.want+"\n" {
					t.Errorf("%s: rc %d: %q", c.name, rc, out)
				}
				rrsNone(t, k, p, o, c.name)
				rrsUntouched(t, o)
			}
		})

		t.Run(k.kind+": a failed write puts the restored files back", func(t *testing.T) {
			p := pre + "fail"
			set, o := rrsWorld(t, k, p, base, true)
			setB := []byte(rwRead(filepath.Join(set, k.kind+".set")))
			rrsPut(t, o, k.kind+".set", setB) // roamd copied the restored set into out
			// <kind>.del in out is a non-empty directory: its replace fails after <kind>.set was replaced.
			if os.MkdirAll(filepath.Join(o, k.kind+".del", "x"), 0o700) != nil {
				t.Fatal("mkdir")
			}
			rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{1: "b"}))
			if rc != 1 || !strings.HasSuffix(out, "rec save "+k.kind+": unread write\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
			if !bytes.Equal([]byte(rwRead(filepath.Join(o, k.kind+".set"))), setB) {
				t.Errorf("the restored set was not put back")
			}
			if rwExists(recBaseFile(p, rwPass, k.kind) + ".next") {
				t.Errorf("a failed write left a pending base")
			}
			ents, _ := os.ReadDir(o)
			for _, e := range ents {
				if strings.HasPrefix(e.Name(), ".") {
					t.Errorf("a staging file was left: %s", e.Name())
				}
			}
			rrsUntouched(t, o)
		})

		t.Run(k.kind+": a failed pending base puts the out files back", func(t *testing.T) {
			p := pre + "failnext"
			set, o := rrsWorld(t, k, p, base, true)
			setB := []byte(rwRead(filepath.Join(set, k.kind+".set")))
			rrsPut(t, o, k.kind+".set", setB) // roamd copied the restored set into out; no deletion set was restored
			if os.MkdirAll(filepath.Join(recBaseFile(p, rwPass, k.kind)+".next", "x"), 0o700) != nil {
				t.Fatal("mkdir")
			}
			rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{1: "b"}))
			if rc != 1 || !strings.HasSuffix(out, "rec save "+k.kind+": unread write\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
			if !bytes.Equal([]byte(rwRead(filepath.Join(o, k.kind+".set"))), setB) {
				t.Errorf("the restored set was not put back")
			}
			if rwExists(filepath.Join(o, k.kind+".del")) {
				t.Errorf("%s.del, restored absent, was left written", k.kind)
			}
			rrsUntouched(t, o)
		})

		t.Run(k.kind+": off, measure and the records held back change nothing", func(t *testing.T) {
			for _, mode := range []string{"", "0", "measure", "1"} {
				p := pre + "off" + mode
				_, o := rrsWorld(t, k, p, base, true)
				t.Setenv("NOWHERE_CONVERGE", mode)
				if mode == "1" {
					t.Setenv("NOWHERE_CONVERGE_REC", "0")
				}
				if rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{1: "b"})); rc != 3 || out != "" {
					t.Errorf("mode %q: rc %d: %q", mode, rc, out)
				}
				rrsNone(t, k, p, o, "mode "+mode)
			}
		})
	}

	t.Run("a scoped profile is usage", func(t *testing.T) {
		rwSetup(t, "1", "rrsusage")
		if rc, out := rwSave("rrsusage#rec", "contact", ""); rc != 2 ||
			out != "rec save: refused (usage: rec-save <store> <profile> <pass> <call|sms|contact|event|commit|stamp>)\n" {
			t.Errorf("rc %d: %q", rc, out)
		}
	})
}

func TestRecRecordSaveCommit(t *testing.T) {
	const p = "rrscommit"
	rwSetup(t, "1", p)
	fc, fk, fe := recBaseFile(p, rwPass, "call"), recBaseFile(p, rwPass, "contact"), recBaseFile(p, rwPass, "event")
	tsvPending(t, fc, "call old", "call new")
	tsvPending(t, fk, "contact old", "contact new")
	tsvPending(t, fe, "event old", "event new")
	if rc, out := rwSave(p, "commit", ""); rc != 0 || out != "rec save commit: ok n=3\n" {
		t.Fatalf("rc %d: %q", rc, out)
	}
	for _, f := range []struct{ f, want string }{{fc, "call new"}, {fk, "contact new"}, {fe, "event new"}} {
		if rwRead(f.f) != f.want || rwExists(f.f+".next") {
			t.Errorf("one commit did not advance %q", f.want)
		}
	}

	// The record saves' own pending bases advance through the same commit.
	for _, k := range rrsKinds {
		q := "rrscommitsave" + k.kind
		rrsWorld(t, k, q, k.rows(4, nil), true)
		live := k.rows(4, map[int]string{1: "b"})
		if rc, out := rwSave(q, k.kind, live); rc != 0 {
			t.Fatalf("%s save: rc %d: %q", k.kind, rc, out)
		}
		if rc, out := rwSave(q, "commit", ""); rc != 0 || out != "rec save commit: ok n=1\n" {
			t.Fatalf("%s commit: rc %d: %q", k.kind, rc, out)
		}
		var bt recBaseTable
		if !convergeRead(recBaseFile(q, rwPass, k.kind), &bt) || bt.IDs[k.id(t, 1)] != k.digest(t, 1, "b") {
			t.Errorf("the %s base is not the saved live table", k.kind)
		}
	}
}

func TestRecRecordSaveNoNames(t *testing.T) {
	var all strings.Builder
	var forbidden []string
	for _, k := range rrsKinds {
		base := k.rows(4, nil)
		run := func(p string, receipt bool, in string) {
			set, _ := rrsWorld(t, k, p, base, receipt)
			rrsPut(t, set, k.kind+".set", k.set(t, k.rows(4, map[int]string{2: "c"})))
			_, out := rwSave(p, k.kind, in)
			all.WriteString(out)
			_, out = rwSave(p, "commit", "")
			all.WriteString(out)
		}
		run("rrsnames-ok-"+k.kind, true, k.rows(4, map[int]string{1: "b", 2: "b", 4: ""}))
		run("rrsnames-doubt-"+k.kind, false, k.rows(4, map[int]string{4: ""}))
		run("rrsnames-parse-"+k.kind, true, "c\tjunk\nend 1 0\n")
		for _, tb := range []recBaseTable{k.base(t, base), k.base(t, k.rows(4, map[int]string{1: "b", 2: "c"}))} {
			for id, dg := range tb.IDs {
				forbidden = append(forbidden, id, dg)
			}
		}
	}
	got := all.String()
	if !strings.Contains(got, "rec save contact: out=") || !strings.Contains(got, "rec save event: out=") {
		t.Fatalf("the saves did not run: %q", got)
	}
	for i := 1; i <= 4; i++ {
		for _, v := range []string{"a", "b", "c"} {
			forbidden = append(forbidden, rrsName(i, v), recSmsHx(rrsName(i, v)), rrsTitle(i, v), recSmsHx(rrsTitle(i, v)))
		}
		forbidden = append(forbidden, rrsNid(i), recSmsHx(rrsNid(i)), rrsUID(i), recSmsHx(rrsUID(i)),
			fmt.Sprintf("555019%02d", i), recSmsHx(fmt.Sprintf("555019%02d", i)))
	}
	forbidden = append(forbidden, "rrsnames", rwPass, hex.EncodeToString(mergeKey(rwDK)), os.Getenv("NOWHERE_STATE"))
	for _, f := range forbidden {
		if strings.Contains(got, f) {
			t.Errorf("a line holds a private value (%d bytes)", len(f))
		}
	}
}

// TestRecRecordSaveDiscardPending (NWP-20261230-03): a save that discards hands its count, and nothing else, to the
// `#rec` push through its kind's pending file beside the session's discard list; a save that discards nothing leaves
// none, and every run removes an earlier one.
func TestRecRecordSaveDiscardPending(t *testing.T) {
	for _, k := range rrsKinds {
		k := k
		base := k.rows(4, nil)
		pre := "rrsdp" + k.kind
		line := func(n int) string {
			return fmt.Sprintf("#%s:%d\trec\t%d\t\"\"\t\"Phone B\"\n", k.kind, n, dnMinute(0))
		}
		pending := func(p string) string { return discardListFile(p, rwPass) + ".rec-" + k.kind }
		private := func(t *testing.T, what, s string) {
			t.Helper()
			for i := 1; i <= 4; i++ {
				for _, v := range []string{k.id(t, i), k.digest(t, i, "b"), k.digest(t, i, "c"), rrsName(i, "b"),
					rrsTitle(i, "b"), rrsNid(i), rrsUID(i), "Rrs"} {
					if strings.Contains(s, v) {
						t.Errorf("%s holds a private value of record %d", what, i)
					}
				}
			}
		}

		t.Run(k.kind+": two records both edited pend one count-only line", func(t *testing.T) {
			setLabel, _ := dnSetup(t)
			setLabel("Phone B")
			p := pre + "both"
			set, _ := rrsWorld(t, k, p, base, true)
			rrsPut(t, set, k.kind+".set", k.set(t, k.rows(4, map[int]string{2: "c", 3: "c"})))
			rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{2: "b", 3: "b"}))
			if rc != 0 || !strings.HasSuffix(out, "rec save "+k.kind+": out=4 del=0 discard=2\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
			got := rwRead(pending(p))
			if got != line(2) {
				t.Fatalf("pending %q, want %q", got, line(2))
			}
			if fi, err := os.Stat(pending(p)); err != nil || fi.Mode().Perm() != 0o600 {
				t.Errorf("the pending file is not 0600")
			}
			if e := discardListEntries([]byte(got)); len(e) != 1 || e[0] != (discardNoticeEntry{U: "#" + k.kind + ":2", L: "Phone B", T: dnMinute(0)}) {
				t.Errorf("the pending line does not read as one record-kind entry: %+v", e)
			}
			if rwExists(discardListFile(p, rwPass)) {
				t.Errorf("rec-save appended to the discard list itself (only the landed #rec push may)")
			}
			private(t, "the pending file", got)
			private(t, "the output", out)
		})

		t.Run(k.kind+": one record both edited pends #"+k.kind+":1", func(t *testing.T) {
			setLabel, _ := dnSetup(t)
			setLabel("Phone B")
			p := pre + "one"
			set, _ := rrsWorld(t, k, p, base, true)
			rrsPut(t, set, k.kind+".set", k.set(t, k.rows(4, map[int]string{3: "c"})))
			if rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{3: "b"})); rc != 0 {
				t.Fatalf("rc %d: %q", rc, out)
			}
			if got := rwRead(pending(p)); got != line(1) {
				t.Fatalf("pending %q, want %q", got, line(1))
			}
		})

		t.Run(k.kind+": no discard pends nothing and removes an earlier count", func(t *testing.T) {
			setLabel, _ := dnSetup(t)
			setLabel("Phone B")
			p := pre + "none"
			rrsWorld(t, k, p, base, true)
			rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{1: "b"}))
			if rc != 0 || rwExists(pending(p)) {
				t.Fatalf("rc %d, pending %v: %q", rc, rwExists(pending(p)), out)
			}
			if err := publishReceiptFile(pending(p), []byte(line(7))); err != nil {
				t.Fatal(err)
			}
			if rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{1: "b", 2: "b"})); rc != 0 || rwExists(pending(p)) {
				t.Fatalf("an earlier count survived a save that discards nothing: rc %d, pending %q: %q", rc, rwRead(pending(p)), out)
			}
		})

		t.Run(k.kind+": an unchanged or failed save removes an earlier count and pends nothing", func(t *testing.T) {
			setLabel, _ := dnSetup(t)
			setLabel("Phone B")
			p := pre + "same"
			set, o := rrsWorld(t, k, p, base, true)
			if rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{1: "b"})); rc != 0 {
				t.Fatalf("first save rc %d: %q", rc, out)
			}
			for _, n := range []string{k.kind + ".set", k.kind + ".del"} {
				rrsPut(t, set, n, []byte(rwRead(filepath.Join(o, n))))
			}
			if err := publishReceiptFile(pending(p), []byte(line(7))); err != nil {
				t.Fatal(err)
			}
			if rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{1: "b"})); rc != 3 || rwExists(pending(p)) {
				t.Fatalf("unchanged: rc %d, pending %q: %q", rc, rwRead(pending(p)), out)
			}
			if err := publishReceiptFile(pending(p), []byte(line(7))); err != nil {
				t.Fatal(err)
			}
			if rc, out := rwSave(p, k.kind, "garbage\n"); rc != 1 || rwExists(pending(p)) {
				t.Fatalf("unread: rc %d, pending %q: %q", rc, rwRead(pending(p)), out)
			}
		})

		t.Run(k.kind+": a pending write that fails keeps exit 0 and says so in fixed words", func(t *testing.T) {
			setLabel, _ := dnSetup(t)
			setLabel("Phone B")
			p := pre + "fail"
			set, _ := rrsWorld(t, k, p, base, true)
			if err := os.MkdirAll(filepath.Join(pending(p), "blocker"), 0o700); err != nil {
				t.Fatal(err)
			}
			rrsPut(t, set, k.kind+".set", k.set(t, k.rows(4, map[int]string{3: "c"})))
			rc, out := rwSave(p, k.kind, k.rows(4, map[int]string{3: "b"}))
			if rc != 0 || !strings.Contains(out, "rec save "+k.kind+": discard notice not pending (could not write)\n") ||
				!strings.HasSuffix(out, "rec save "+k.kind+": out=4 del=0 discard=1\n") {
				t.Fatalf("rc %d: %q", rc, out)
			}
		})
	}

	t.Run("the count is capped at the chooser's bound", func(t *testing.T) {
		setLabel, _ := dnSetup(t)
		setLabel("Phone B")
		p := "rrsdpcap"
		rwSetup(t, "1", p)
		ids := make([]string, discardNoticeRecordMax+2)
		if err := recDiscardPendingWrite(p, rwPass, "event", ids); err != nil {
			t.Fatal(err)
		}
		want := fmt.Sprintf("#event:99999\trec\t%d\t\"\"\t\"Phone B\"\n", dnMinute(0))
		if got := rwRead(discardListFile(p, rwPass) + ".rec-event"); got != want {
			t.Fatalf("capped: %q, want %q", got, want)
		}
	})
}
