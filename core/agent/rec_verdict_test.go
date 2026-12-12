package main

// NWP-20261226-04: the per-record verdict (rec_verdict.go), slice 5's first-wins rule (§8.2) as a pure function, and
// its calendar instance over two event base tables built by recEventBuildBase. Nothing here touches a store, a flag or
// a file.

import (
	"fmt"
	"reflect"
	"strings"
	"testing"
)

// recVerdictWant is one case's expected verdict: the list the id lands in, the Out side ('l', 'r' or 0 for none), and
// whether it is a discard.
type recVerdictWant struct {
	list    string
	out     byte
	discard bool
}

// recVerdictLists maps each list name to its ids.
func recVerdictLists(v recVerdictT) map[string][]string {
	return map[string][]string{"same": v.Same, "local": v.Local, "remote": v.Remote, "insert": v.Insert,
		"delete": v.Delete}
}

// recVerdictCheck asserts that id is in exactly the wanted list (or none), on the wanted Out side, and in Discard only
// when wanted.
func recVerdictCheck(t *testing.T, name string, v recVerdictT, id string, w recVerdictWant) {
	t.Helper()
	for l, ids := range recVerdictLists(v) {
		in := false
		for _, x := range ids {
			if x == id {
				in = true
			}
		}
		if in != (l == w.list) {
			t.Errorf("%s: id in %s is %v, want list %q", name, l, in, w.list)
		}
	}
	got, ok := v.Out[id]
	if w.out == 0 && ok {
		t.Errorf("%s: Out[%s] = %q, want none", name, id, got)
	}
	if w.out != 0 && got != w.out {
		t.Errorf("%s: Out[%s] = %q, want %q", name, id, got, w.out)
	}
	disc := len(v.Discard) == 1 && v.Discard[0] == id
	if disc != w.discard || (!w.discard && len(v.Discard) != 0) {
		t.Errorf("%s: Discard %v, want discard %v", name, v.Discard, w.discard)
	}
}

// recVerdictCopy copies a map, so the test can check the inputs are not changed.
func recVerdictCopy(m map[string]string) map[string]string {
	if m == nil {
		return nil
	}
	c := make(map[string]string, len(m))
	for k, x := range m {
		c[k] = x
	}
	return c
}

// recVerdictOne is a map of one id, or nil when v is "-" (absent). An empty string is a present, empty value.
func recVerdictOne(id, v string) map[string]string {
	if v == "-" {
		return nil
	}
	return map[string]string{id: v}
}

// TestRecVerdictTable covers one case per row of the rule: base, live and remote values ("-" absent), the list, the
// Out side and the discard.
func TestRecVerdictTable(t *testing.T) {
	const id = "id-table"
	cases := []struct {
		name       string
		base, l, r string
		want       recVerdictWant
	}{
		{"neither changed", "a", "a", "a", recVerdictWant{"same", 'l', false}},
		{"only live changed", "a", "b", "a", recVerdictWant{"local", 'l', false}},
		{"only remote changed", "a", "a", "b", recVerdictWant{"remote", 'r', false}},
		{"both changed to one value", "a", "b", "b", recVerdictWant{"same", 'l', false}},
		{"both changed, different", "a", "b", "c", recVerdictWant{"remote", 'r', true}},
		{"both changed, one to empty", "a", "", "c", recVerdictWant{"remote", 'r', true}},
		{"base and remote, no live", "a", "-", "b", recVerdictWant{"insert", 'r', false}},
		{"base and live, no remote", "a", "b", "-", recVerdictWant{"local", 'l', false}},
		{"no base, live only", "-", "a", "-", recVerdictWant{"local", 'l', false}},
		{"no base, remote only", "-", "-", "a", recVerdictWant{"insert", 'r', false}},
		{"no base, both equal", "-", "a", "a", recVerdictWant{"same", 'l', false}},
		{"no base, both equal empty", "-", "", "", recVerdictWant{"same", 'l', false}},
		{"no base, both different", "-", "a", "b", recVerdictWant{"remote", 'r', true}},
		{"base only", "a", "-", "-", recVerdictWant{"", 0, false}},
	}
	for _, c := range cases {
		b, l, r := recVerdictOne(id, c.base), recVerdictOne(id, c.l), recVerdictOne(id, c.r)
		b0, l0, r0 := recVerdictCopy(b), recVerdictCopy(l), recVerdictCopy(r)
		del := map[string]bool{"other": true, id: false}
		v := recVerdict(b, l, r, del)
		recVerdictCheck(t, c.name, v, id, c.want)
		if !reflect.DeepEqual(b, b0) || !reflect.DeepEqual(l, l0) || !reflect.DeepEqual(r, r0) ||
			!reflect.DeepEqual(del, map[string]bool{"other": true, id: false}) {
			t.Errorf("%s: an input changed", c.name)
		}
		if len(v.Out) > 1 {
			t.Errorf("%s: Out %v holds more than the case's id", c.name, v.Out)
		}
	}
}

// TestRecVerdictDeleted: a deleted id with a live record is Delete and not in Out, whatever base and remote hold; a
// deleted remote-only id is not inserted; a false value does not delete.
func TestRecVerdictDeleted(t *testing.T) {
	const id = "id-deleted"
	for _, c := range []struct{ name, base, l, r string }{
		{"live only", "-", "a", "-"},
		{"live and remote", "a", "a", "a"},
		{"live changed, remote changed", "a", "b", "c"},
		{"live, no base", "-", "a", "b"},
	} {
		v := recVerdict(recVerdictOne(id, c.base), recVerdictOne(id, c.l), recVerdictOne(id, c.r), map[string]bool{id: true})
		recVerdictCheck(t, "deleted, "+c.name, v, id, recVerdictWant{"delete", 0, false})
	}
	for _, c := range []struct{ name, base string }{{"remote only", "-"}, {"base and remote", "a"}} {
		v := recVerdict(recVerdictOne(id, c.base), nil, recVerdictOne(id, "b"), map[string]bool{id: true})
		recVerdictCheck(t, "deleted, "+c.name, v, id, recVerdictWant{"", 0, false})
	}
	v := recVerdict(nil, map[string]string{id: "a"}, nil, map[string]bool{id: false})
	recVerdictCheck(t, "a false value", v, id, recVerdictWant{"local", 'l', false})
}

// TestRecVerdictAbsence: absence is never read as a deletion on its own (§9.1). A record with no live copy is
// inserted, a record with no remote copy is kept, both whether or not it changed.
func TestRecVerdictAbsence(t *testing.T) {
	const id = "id-absent"
	for _, r := range []string{"a", "b"} {
		v := recVerdict(map[string]string{id: "a"}, nil, map[string]string{id: r}, nil)
		recVerdictCheck(t, "live absent, remote "+r, v, id, recVerdictWant{"insert", 'r', false})
	}
	for _, l := range []string{"a", "b"} {
		v := recVerdict(map[string]string{id: "a"}, map[string]string{id: l}, nil, nil)
		recVerdictCheck(t, "remote absent, live "+l, v, id, recVerdictWant{"local", 'l', false})
	}
}

// TestRecVerdictOrder: the same maps built in different orders give an identical verdict, its lists sorted.
func TestRecVerdictOrder(t *testing.T) {
	type kv struct{ k, v string }
	base := []kv{{"k1", "a"}, {"k2", "a"}, {"k3", "a"}, {"k4", "a"}, {"k5", "a"}, {"k6", "a"}, {"k7", "a"}}
	live := []kv{{"k1", "a"}, {"k2", "b"}, {"k3", "a"}, {"k4", "x"}, {"k6", "a"}, {"k8", "n"}, {"k9", "n"}, {"k0", "z"}}
	remote := []kv{{"k1", "a"}, {"k2", "a"}, {"k3", "c"}, {"k4", "y"}, {"k5", "b"}, {"k9", "m"}, {"k10", "r"}, {"k0", "z"}}
	deleted := []string{"k6", "k10"}
	build := func(rev bool) recVerdictT {
		mk := func(s []kv) map[string]string {
			m := map[string]string{}
			for i := range s {
				e := s[i]
				if rev {
					e = s[len(s)-1-i]
				}
				m[e.k] = e.v
			}
			return m
		}
		d := map[string]bool{}
		for i := range deleted {
			if rev {
				d[deleted[len(deleted)-1-i]] = true
			} else {
				d[deleted[i]] = true
			}
		}
		return recVerdict(mk(base), mk(live), mk(remote), d)
	}
	a, b := build(false), build(true)
	if !reflect.DeepEqual(a, b) {
		t.Fatalf("the verdict depends on the build order:\n%+v\n%+v", a, b)
	}
	want := recVerdictT{
		Same: []string{"k0", "k1"}, Local: []string{"k2", "k8"}, Remote: []string{"k3", "k4", "k9"},
		Insert: []string{"k5"}, Delete: []string{"k6"}, Discard: []string{"k4", "k9"},
		Out: map[string]byte{"k0": 'l', "k1": 'l', "k2": 'l', "k8": 'l', "k3": 'r', "k4": 'r', "k9": 'r', "k5": 'r'},
	}
	if !reflect.DeepEqual(a, want) {
		t.Errorf("verdict\n%+v\nwant\n%+v", a, want)
	}
	for i := 0; i < 20; i++ {
		if c := build(i%2 == 1); !reflect.DeepEqual(c, a) {
			t.Fatalf("run %d differs", i)
		}
	}
}

// recVerdictEventTable builds an event base table from event lines, through recEventBuildBase.
func recVerdictEventTable(t *testing.T, lines ...string) recBaseTable {
	t.Helper()
	var rows []recEventRow
	for _, l := range lines {
		rows = append(rows, recEventOne(t, l))
	}
	tb, _, _ := recEventBuildBase(mergeKey(recBaseDK1), rows)
	return tb
}

// TestRecVerdictEvent: the calendar's instance over two tables from recEventBuildBase. An edit on this phone changes
// the event's digest and gives Local; an edit on another phone gives Remote; an edit on both gives Remote and a
// discard. A table of another kind or version gives false and no verdict.
func TestRecVerdictEvent(t *testing.T) {
	one := recEventLine(nil)
	two := recEventLine(map[int]string{1: recSmsHx(recEventUID2)})
	oneEdited := recEventLine(map[int]string{3: recSmsHx(recEventTitle2)})
	twoEdited := recEventLine(map[int]string{1: recSmsHx(recEventUID2), 6: "1700000000001"})
	base := recVerdictEventTable(t, one, two)
	if len(base.IDs) != 2 {
		t.Fatalf("the fixture table holds %d events, want 2", len(base.IDs))
	}
	id1 := recEventHexID(recBaseDK1, recEventOne(t, one))
	id2 := recEventHexID(recBaseDK1, recEventOne(t, two))

	live := recVerdictEventTable(t, oneEdited, two)
	if live.IDs[id1] == base.IDs[id1] {
		t.Fatalf("the edit did not change the event's digest")
	}
	v, ok := recEventVerdict(base, live, recVerdictCopy(base.IDs), nil)
	if !ok {
		t.Fatalf("two v1 event tables gave false")
	}
	recVerdictCheck(t, "edited here", v, id1, recVerdictWant{"local", 'l', false})
	recVerdictCheck(t, "unchanged", v, id2, recVerdictWant{"same", 'l', false})

	remote := recVerdictEventTable(t, one, twoEdited).IDs
	v, ok = recEventVerdict(base, base, remote, nil)
	if !ok {
		t.Fatalf("two v1 event tables gave false")
	}
	recVerdictCheck(t, "edited there", v, id2, recVerdictWant{"remote", 'r', false})

	remote = recVerdictEventTable(t, recEventLine(map[int]string{18: "."}), two).IDs
	v, _ = recEventVerdict(base, live, remote, nil)
	recVerdictCheck(t, "edited on both", v, id1, recVerdictWant{"remote", 'r', true})

	bad := []recBaseTable{
		{V: 1, Kind: "contact", IDs: base.IDs},
		{V: 1, Kind: "call", IDs: base.IDs},
		{V: 1, Kind: "", IDs: base.IDs},
		{V: 2, Kind: "event", IDs: base.IDs},
		{V: 0, Kind: "event", IDs: base.IDs},
	}
	for _, b := range bad {
		for _, pair := range [][2]recBaseTable{{b, base}, {base, b}} {
			v, ok := recEventVerdict(pair[0], pair[1], base.IDs, nil)
			if ok || !reflect.DeepEqual(v, recVerdictT{}) {
				t.Errorf("v %d kind %q: ok %v verdict %+v, want false and none", b.V, b.Kind, ok, v)
			}
		}
	}
}

// TestRecVerdictNoNames: the line holds the kind and the six counts, and no id and no value.
func TestRecVerdictNoNames(t *testing.T) {
	const idA, idB, idC, idD = "idmarkerAAAA", "idmarkerBBBB", "idmarkerCCCC", "idmarkerDDDD"
	base := map[string]string{idA: "valmarker1", idB: "valmarker1", idC: "valmarker1"}
	live := map[string]string{idA: "valmarker2", idB: "valmarker1", idD: "valmarker5"}
	remote := map[string]string{idA: "valmarker3", idB: "valmarker1", idC: "valmarker4"}
	v := recVerdict(base, live, remote, map[string]bool{idB: true})
	got := recVerdictLine("event", v)
	want := "rec verdict event: same=0 local=1 remote=1 insert=1 delete=1 discard=1"
	if got != want {
		t.Errorf("line %q, want %q", got, want)
	}
	for _, s := range []string{"idmarker", "valmarker"} {
		if strings.Contains(got, s) {
			t.Errorf("the line holds %q: %q", s, got)
		}
	}
}

// recVerdictContactTable builds a contact base table from contacts-rows output, through recContactBuildBase.
func recVerdictContactTable(t *testing.T, in string) recBaseTable {
	t.Helper()
	rows, _, ok := recContactParse([]byte(in))
	if !ok {
		t.Fatalf("%q does not parse", in)
	}
	tb, _ := recContactBuildBase(mergeKey(recBaseDK1), rows)
	return tb
}

// TestRecContactVerdict (NWP-20261227-03): the contacts' instance over two v 2 tables from recContactBuildBase. An
// edit of a data row on this phone gives Local; on another phone, Remote; on both, to different values, Remote and a
// discard. A version change alone is no edit. A v 1 table, or a table of another kind or version, gives false and no
// verdict.
func TestRecContactVerdict(t *testing.T) {
	cA := "c\t" + recSmsHx(recContactNidA) + "\t%s\t0\t1\t10\n"
	cB := "c\t" + recSmsHx(recContactNidB) + "\t1\t0\t1\t10\n"
	tbl := func(verA, nameA, nameB string) recBaseTable {
		return recVerdictContactTable(t, fmt.Sprintf(cA, verA)+recContactD(recContactName, nameA)+cB+
			recContactD(recContactName, nameB)+"end 2 0\n")
	}
	base := tbl("4", "Alpha", "Bravo")
	if base.V != 2 || base.Kind != "contact" || len(base.IDs) != 2 {
		t.Fatalf("the fixture table: v %d kind %q, %d ids", base.V, base.Kind, len(base.IDs))
	}
	idA := recContactHexID(recBaseDK1, recContactNidA)
	idB := recContactHexID(recBaseDK1, recContactNidB)

	v, ok := recContactVerdict(base, tbl("9", "Alpha", "Bravo"), recVerdictCopy(base.IDs), nil)
	if !ok {
		t.Fatalf("two v2 contact tables gave false")
	}
	recVerdictCheck(t, "a version change alone", v, idA, recVerdictWant{"same", 'l', false})

	live := tbl("5", "Alpha Edited", "Bravo")
	v, ok = recContactVerdict(base, live, recVerdictCopy(base.IDs), nil)
	if !ok {
		t.Fatalf("two v2 contact tables gave false")
	}
	recVerdictCheck(t, "edited here", v, idA, recVerdictWant{"local", 'l', false})
	recVerdictCheck(t, "unchanged", v, idB, recVerdictWant{"same", 'l', false})

	v, _ = recContactVerdict(base, base, tbl("4", "Alpha", "Bravo Edited").IDs, nil)
	recVerdictCheck(t, "edited there", v, idB, recVerdictWant{"remote", 'r', false})

	v, _ = recContactVerdict(base, live, tbl("4", "Alpha Other", "Bravo").IDs, nil)
	recVerdictCheck(t, "edited on both", v, idA, recVerdictWant{"remote", 'r', true})

	bad := []recBaseTable{
		{V: 1, Kind: "contact", IDs: base.IDs},
		{V: 2, Kind: "event", IDs: base.IDs},
		{V: 2, Kind: "call", IDs: base.IDs},
		{V: 2, Kind: "", IDs: base.IDs},
		{V: 3, Kind: "contact", IDs: base.IDs},
		{V: 0, Kind: "contact", IDs: base.IDs},
	}
	for _, b := range bad {
		for _, pair := range [][2]recBaseTable{{b, base}, {base, b}} {
			v, ok := recContactVerdict(pair[0], pair[1], base.IDs, nil)
			if ok || !reflect.DeepEqual(v, recVerdictT{}) {
				t.Errorf("v %d kind %q: ok %v verdict %+v, want false and none", b.V, b.Kind, ok, v)
			}
		}
	}
}
