package main

// NWP-20261223-01: the `#rec` call record set v1 and the call log's merge-in plan (rec_call.go). The suite
// test-rec-base.sh runs these (^TestRecSet, ^TestRecPlan) and mutates rec_call.go through `go test -overlay`.

import (
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"math/rand"
	"reflect"
	"strings"
	"testing"
)

// recCallSet is the set the given tool lines make under recBaseDK1's merge key.
func recCallSet(t *testing.T, lines ...string) []recSetCall {
	t.Helper()
	rows := make([]recCallRow, len(lines))
	for i, l := range lines {
		rows[i] = recBaseRow(t, l)
	}
	return recSetFromRows(mergeKey(recBaseDK1), rows)
}

// recCallFrame frames one field as the format does, written here independently of recFrame.
func recCallFrame(class byte, b ...byte) []byte {
	return append([]byte{class, byte(len(b))}, b...)
}

// recCallHeader is the set's header for n records, written here byte by byte.
func recCallHeader(n byte) []byte { return []byte{'N', 'R', 'C', 1, 'c', n} }

// recCallRecord is one encoded record: its id and its six framed fields, assembled without the encoder.
func recCallRecord(t *testing.T, r recSetCall) []byte {
	t.Helper()
	id, err := hex.DecodeString(r.ID)
	if err != nil || len(id) != 16 {
		t.Fatalf("fixture id %q is not 16 bytes of hex", r.ID)
	}
	b := append([]byte{}, id...)
	for _, f := range [6]recField{r.Row.number, r.Row.date, r.Row.duration, r.Row.typ, r.Row.isNew, r.Row.isRead} {
		b = append(b, recCallFrame(f.class, f.b...)...)
	}
	return b
}

func recCallFieldStr(f recField) string { return string(f.class) + ":" + string(f.b) }

// S1: three records, one with a NULL number, one an empty number and one a `?` field, come back field for field.
func TestRecSetRoundTrip(t *testing.T) {
	mk := mergeKey(recBaseDK1)
	in := recCallSet(t,
		"-\t1700000000000\t42\t1\t0\t1",
		"x\t1700000100000\t0\t3\t1\t0",
		"3135353530313031\t1700000200000\t?\t2\t-\t?")
	if len(in) != 3 {
		t.Fatalf("fixture: %d records, want 3", len(in))
	}
	out, err := recSetDecode(mk, recSetEncode(in))
	if err != nil {
		t.Fatalf("decode of an encoded set: %v", err)
	}
	if !reflect.DeepEqual(in, out) {
		t.Errorf("round trip differs:\n in  %+v\n out %+v", in, out)
	}
	classes := map[string]bool{}
	for _, r := range out {
		classes[recCallFieldStr(r.Row.number)] = true
		classes[recCallFieldStr(r.Row.duration)] = true
	}
	for _, want := range []string{"n:", "v:", "q:"} {
		if !classes[want] {
			t.Errorf("round trip lost the field %q (a NULL number, an empty number, a `?` duration)", want)
		}
	}
}

// S2: a fixed two-record set encodes to the bytes written out here by hand. The ids are hex(callID) of the two rows
// under recBaseDK1, which also pins the identity: the golden decodes.
func TestRecSetEncode(t *testing.T) {
	t.Run("golden", func(t *testing.T) {
		const idA = "cdc93c230cf47b161f315329a7ee49a5" // abcd 12 3 1 0 -
		const idB = "959254c8a5d64e45321f2688aed3ac45" // - 5 6 2 1 1
		a := recSetCall{ID: idA, Row: recBaseRow(t, "abcd\t12\t3\t1\t0\t-")}
		b := recSetCall{ID: idB, Row: recBaseRow(t, "-\t5\t6\t2\t1\t1")}
		golden := "4e5243" + "01" + "63" + "02" + // "NRC", version 1, 'c', two records
			idB + "6e00" + "760135" + "760136" + "760132" + "760131" + "760131" + // B sorts first: n, "5", "6", "2", "1", "1"
			idA + "7602abcd" + "76023132" + "760133" + "760131" + "760130" + "6e00" // A: abcd, "12", "3", "1", "0", n
		in := []recSetCall{a, b} // in reverse id order: the encoder sorts
		got := hex.EncodeToString(recSetEncode(in))
		if got != golden {
			t.Errorf("encoding differs from the golden:\n got  %s\n want %s", got, golden)
		}
		if in[0].ID != idA || in[1].ID != idB {
			t.Errorf("the encoder reordered the caller's slice")
		}
		raw, _ := hex.DecodeString(golden)
		dec, err := recSetDecode(mergeKey(recBaseDK1), raw)
		if err != nil || len(dec) != 2 || dec[0].ID != idB || dec[1].ID != idA {
			t.Errorf("the golden does not decode to B, A: %v %+v", err, dec)
		}
	})
}

// S3: every refusal, one case each, with its own error.
func TestRecSetDecode(t *testing.T) {
	mk := mergeKey(recBaseDK1)
	set := recCallSet(t, "abcd\t12\t3\t1\t0\t-", "-\t5\t6\t2\t1\t1")
	r0, r1 := recCallRecord(t, set[0]), recCallRecord(t, set[1]) // set[0].ID < set[1].ID
	one := append(recCallHeader(1), r0...)
	if _, err := recSetDecode(mk, one); err != nil {
		t.Fatalf("the valid one-record fixture is refused: %v", err)
	}
	mod := func(b []byte, i int, v byte) []byte { c := append([]byte{}, b...); c[i] = v; return c }
	const fld = 6 + 16 // the first field's class byte in `one`
	oversized := binary.AppendUvarint([]byte{'N', 'R', 'C', 1, 'c'}, 1<<40)
	oversized = append(oversized, make([]byte, 20)...)
	cases := []struct {
		name string
		b    []byte
		want error
	}{
		{"magic", mod(one, 2, 'X'), errRecSetMagic},
		{"magic_short", []byte("NR"), errRecSetMagic},
		{"version", mod(one, 3, 2), errRecSetVersion},
		{"version_bad_uvarint", []byte{'N', 'R', 'C', 0x80}, errRecSetVersion},
		{"kind", mod(one, 4, 's'), errRecSetKind},
		{"count", oversized, errRecSetCount},
		{"count_missing", []byte{'N', 'R', 'C', 1, 'c'}, errRecSetCount},
		{"class", mod(one, fld, 'z'), errRecSetClass},
		{"length", mod(one, fld+1, 0x7f), errRecSetLength},
		{"length_cut_record", append(recCallHeader(1), r0[:len(r0)-1]...), errRecSetLength},
		{"unsorted", append(append(recCallHeader(2), r1...), r0...), errRecSetOrder},
		{"repeated", append(append(recCallHeader(2), r0...), r0...), errRecSetOrder},
		{"trailing", append(append([]byte{}, one...), 0), errRecSetTrailing},
		{"identity", mod(one, 6, one[6]^0x01), errRecSetIdentity},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var got []recSetCall
			var err error
			func() {
				defer func() {
					if p := recover(); p != nil {
						t.Errorf("decode panicked: %v", p)
					}
				}()
				got, err = recSetDecode(mk, c.b)
			}()
			if !errors.Is(err, c.want) || got != nil {
				t.Errorf("got (%d records, %v), want %v", len(got), err, c.want)
			}
		})
	}
}

// S4: lynx's shape (rows=7, field_bytes 203) encodes to exactly its header, 16 + 12 a record and the payload.
func TestRecSetLynxSize(t *testing.T) {
	var lines []string
	for i := 0; i < 7; i++ {
		// 10 number bytes, 13 date, 3 duration, 1 type, 1 new, 1 is_read: 29 a row
		lines = append(lines, "30313233343536373839\t1700000000000\t10"+string(rune('0'+i))+"\t1\t0\t1")
	}
	rows := make([]recCallRow, len(lines))
	var fb int64
	for i, l := range lines {
		rows[i] = recBaseRow(t, l)
		fb += recFieldBytes(rows[i])
	}
	if fb != 203 {
		t.Fatalf("fixture field_bytes %d, want 203", fb)
	}
	set := recSetFromRows(mergeKey(recBaseDK1), rows)
	if len(set) != 7 {
		t.Fatalf("fixture: %d records, want 7", len(set))
	}
	uv := func(v uint64) int { return len(binary.AppendUvarint(nil, v)) }
	framing := 0
	for _, r := range rows {
		for _, f := range [6]recField{r.number, r.date, r.duration, r.typ, r.isNew, r.isRead} {
			framing += 1 + uv(uint64(len(f.b)))
		}
	}
	if framing != 7*12 {
		t.Fatalf("framing %d, want 7*12 (six class bytes, six one-byte lengths a record)", framing)
	}
	want := 3 + uv(recSetVersion) + 1 + uv(7) + 7*16 + framing + int(fb)
	if want != 3+1+1+1+7*(16+12)+203 {
		t.Fatalf("the counted size %d is not 3 + 1 + 1 + 1 + 7*(16+12) + 203", want)
	}
	got := len(recSetEncode(set))
	if got != want {
		t.Errorf("seven lynx-shaped calls encode to %d bytes, want %d", got, want)
	}
	if got >= 60*7 {
		t.Errorf("%d bytes is not under 60 a call", got)
	}
}

// S5: a repeated identity is one record, its flags OR'd, in either order.
func TestRecSetFromRows(t *testing.T) {
	for _, order := range [][2]string{{"0", "1"}, {"1", "0"}} {
		set := recCallSet(t,
			"3135353530313031\t1700000000000\t42\t1\t0\t"+order[0],
			"3135353530313031\t1700000000000\t42\t1\t0\t"+order[1])
		if len(set) != 1 {
			t.Fatalf("a repeated identity gave %d records, want 1", len(set))
		}
		if got := recCallFieldStr(set[0].Row.isRead); got != "v:1" {
			t.Errorf("is_read %s and %s fold to %s, want v:1", order[0], order[1], got)
		}
		if got := recCallFieldStr(set[0].Row.isNew); got != "v:0" {
			t.Errorf("new 0 and 0 fold to %s, want v:0", got)
		}
	}
}

// recPlanFix is the plan tests' calls: each a record under recBaseDK1, unread unless a test says otherwise.
func recPlanFix(t *testing.T) map[string]recSetCall {
	t.Helper()
	lines := map[string]string{
		"remote_only":  "3135353530313031\t1700000000000\t42\t1\t0\t0",
		"both":         "3135353530313032\t1700000100000\t0\t3\t0\t0",
		"del_remote":   "3135353530313033\t1700000200000\t7\t2\t0\t0",
		"del_live":     "3135353530313034\t1700000300000\t9\t1\t0\t0",
		"live_only":    "3135353530313035\t1700000400000\t11\t2\t0\t0",
		"read_remote":  "3135353530313036\t1700000500000\t13\t1\t1\t0",
		"read_remote2": "3135353530313036\t1700000500000\t13\t1\t0\t1",
	}
	out := map[string]recSetCall{}
	for k, l := range lines {
		out[k] = recCallSet(t, l)[0]
	}
	return out
}

func recPlanIDs(s []recSetCall) []string {
	ids := []string{}
	for _, r := range s {
		ids = append(ids, r.ID)
	}
	return ids
}

func recPlanHas(s []recSetCall, id string) bool {
	for _, r := range s {
		if r.ID == id {
			return true
		}
	}
	return false
}

// P1: the plan table, one case a rule.
func TestRecPlanCall(t *testing.T) {
	f := recPlanFix(t)
	live := func(h string, r recSetCall) recPlanLive { return recPlanLive{H: h, ID: r.ID, Row: r.Row} }
	t.Run("remote_only", func(t *testing.T) {
		p := recPlanCall(nil, []recSetCall{f["remote_only"]}, map[string]bool{f["remote_only"].ID: false})
		if p.Ins != 1 || len(p.Insert) != 1 || p.Insert[0].ID != f["remote_only"].ID {
			t.Errorf("a remote-only call not in deleted is not inserted: %+v", p)
		}
		if !reflect.DeepEqual(recPlanIDs(p.Out), []string{f["remote_only"].ID}) {
			t.Errorf("Out %v, want the remote call", recPlanIDs(p.Out))
		}
	})
	t.Run("live_and_remote", func(t *testing.T) {
		p := recPlanCall([]recPlanLive{live("h1", f["both"])}, []recSetCall{f["both"]}, nil)
		if p.Ins != 0 || len(p.Insert) != 0 {
			t.Errorf("a call a live row holds is inserted again: %+v", p.Insert)
		}
		if len(p.Out) != 1 || p.Out[0].ID != f["both"].ID {
			t.Errorf("Out %v, want one record", recPlanIDs(p.Out))
		}
		if p.Del != 0 || p.Flg != 0 || len(p.Flags) != 0 {
			t.Errorf("an unchanged call gives a delete or a flag: %+v", p)
		}
	})
	t.Run("deleted_remote", func(t *testing.T) {
		p := recPlanCall(nil, []recSetCall{f["del_remote"]}, map[string]bool{f["del_remote"].ID: true})
		if p.Ins != 0 || len(p.Insert) != 0 {
			t.Errorf("a deleted call is inserted from the remote copy: %+v", p.Insert)
		}
		if recPlanHas(p.Out, f["del_remote"].ID) {
			t.Errorf("a deleted call is in Out")
		}
	})
	t.Run("deleted_live", func(t *testing.T) {
		p := recPlanCall([]recPlanLive{live("h2", f["del_live"])}, []recSetCall{f["del_live"]}, map[string]bool{f["del_live"].ID: true})
		if p.Del != 1 || !reflect.DeepEqual(p.Delete, []string{"h2"}) {
			t.Errorf("Delete %v, want [h2]", p.Delete)
		}
		if recPlanHas(p.Out, f["del_live"].ID) || p.Ins != 0 || p.Flg != 0 {
			t.Errorf("a deleted live call is still in the plan: %+v", p)
		}
	})
	t.Run("live_only", func(t *testing.T) {
		p := recPlanCall([]recPlanLive{live("h3", f["live_only"])}, nil, nil)
		if !reflect.DeepEqual(recPlanIDs(p.Out), []string{f["live_only"].ID}) || p.Ins+p.Del+p.Flg != 0 {
			t.Errorf("a live-only call: %+v", p)
		}
	})
	t.Run("remote_read", func(t *testing.T) {
		// live: new 1, is_read 0; remote: new 0, is_read 1. Both flags end set.
		p := recPlanCall([]recPlanLive{live("h4", f["read_remote"])}, []recSetCall{f["read_remote2"]}, nil)
		if f["read_remote"].ID != f["read_remote2"].ID {
			t.Fatalf("fixture: the flags moved the id")
		}
		if p.Flg != 1 || len(p.Flags) != 1 || p.Flags[0].H != "h4" ||
			recCallFieldStr(p.Flags[0].IsRead) != "v:1" || recCallFieldStr(p.Flags[0].New) != "v:1" {
			t.Errorf("Flags %+v, want h4 new v:1 is_read v:1", p.Flags)
		}
		if len(p.Out) != 1 || recCallFieldStr(p.Out[0].Row.isRead) != "v:1" || recCallFieldStr(p.Out[0].Row.isNew) != "v:1" {
			t.Errorf("Out %+v, want the flags OR'd", p.Out)
		}
		if p.Ins != 0 || p.Del != 0 {
			t.Errorf("a flag change inserts or deletes: %+v", p)
		}
		// the live row's own flags are left as they were
		if recCallFieldStr(f["read_remote"].Row.isRead) != "v:0" {
			t.Errorf("the plan changed its input")
		}
	})
	t.Run("all_together", func(t *testing.T) {
		ls := []recPlanLive{live("h1", f["both"]), live("h2", f["del_live"]), live("h3", f["live_only"]), live("h4", f["read_remote"])}
		rs := []recSetCall{f["remote_only"], f["both"], f["del_remote"], f["del_live"], f["read_remote2"]}
		del := map[string]bool{f["del_remote"].ID: true, f["del_live"].ID: true}
		p := recPlanCall(ls, rs, del)
		want := recSetFromRows(mergeKey(recBaseDK1), []recCallRow{f["remote_only"].Row, f["both"].Row, f["live_only"].Row,
			f["read_remote"].Row, f["read_remote2"].Row})
		if !reflect.DeepEqual(p.Out, want) {
			t.Errorf("Out %v, want %v", recPlanIDs(p.Out), recPlanIDs(want))
		}
		if p.Ins != 1 || p.Del != 1 || p.Flg != 1 || p.Dup != 0 {
			t.Errorf("counts ins=%d del=%d flg=%d dup=%d, want 1 1 1 0", p.Ins, p.Del, p.Flg, p.Dup)
		}
		if len(del) != 2 || len(ls) != 4 || len(rs) != 5 {
			t.Errorf("the plan changed its inputs")
		}
	})
}

// P2: the same inputs in any order give byte-identical plans.
func TestRecPlanDeterministic(t *testing.T) {
	f := recPlanFix(t)
	// two live rows of one call whose unset flags differ in class (a NULL and a `?`): the fold must not depend on
	// their order
	nullRow := recBaseRow(t, "3135353530313037\t1700000600000\t5\t1\t-\t?")
	qRow := recBaseRow(t, "3135353530313037\t1700000600000\t5\t1\t?\t-")
	dupID := recCallSet(t, "3135353530313037\t1700000600000\t5\t1\t-\t?")[0].ID
	ls := []recPlanLive{
		{H: "h1", ID: f["both"].ID, Row: f["both"].Row},
		{H: "h2", ID: f["del_live"].ID, Row: f["del_live"].Row},
		{H: "h3", ID: f["live_only"].ID, Row: f["live_only"].Row},
		{H: "h4", ID: f["read_remote"].ID, Row: f["read_remote"].Row},
		{H: "h5", ID: dupID, Row: nullRow},
		{H: "h6", ID: dupID, Row: qRow},
	}
	rs := []recSetCall{f["remote_only"], f["both"], f["del_remote"], f["del_live"], f["read_remote2"]}
	del := map[string]bool{f["del_remote"].ID: true, f["del_live"].ID: true}
	enc := func(p recPlanT) string {
		var b strings.Builder
		b.WriteString(hex.EncodeToString(recSetEncode(p.Insert)) + "|" + hex.EncodeToString(recSetEncode(p.Out)) + "|")
		b.WriteString(strings.Join(p.Delete, ",") + "|")
		for _, fl := range p.Flags {
			b.WriteString(fl.H + "=" + recCallFieldStr(fl.New) + "/" + recCallFieldStr(fl.IsRead) + ",")
		}
		b.WriteString("|")
		fmt.Fprintf(&b, "%d,%d,%d,%d", p.Ins, p.Del, p.Flg, p.Dup)
		return b.String()
	}
	p0 := recPlanCall(ls, rs, del)
	if p0.Dup != 1 || p0.Ins != 1 || p0.Del != 1 || p0.Flg != 1 {
		t.Fatalf("fixture counts ins=%d del=%d flg=%d dup=%d, want 1 1 1 1", p0.Ins, p0.Del, p0.Flg, p0.Dup)
	}
	first := enc(p0)
	rng := rand.New(rand.NewSource(1))
	for i := 0; i < 20; i++ {
		l2 := append([]recPlanLive(nil), ls...)
		r2 := append([]recSetCall(nil), rs...)
		rng.Shuffle(len(l2), func(a, b int) { l2[a], l2[b] = l2[b], l2[a] })
		rng.Shuffle(len(r2), func(a, b int) { r2[a], r2[b] = r2[b], r2[a] })
		if got := enc(recPlanCall(l2, r2, del)); got != first {
			t.Fatalf("a shuffled input gave another plan:\n first %s\n got   %s", first, got)
		}
	}
}

// P3: two live rows with one id are one call: no delete, one Out record, Dup 1.
func TestRecPlanDuplicateLive(t *testing.T) {
	f := recPlanFix(t)
	c := f["live_only"]
	p := recPlanCall([]recPlanLive{{H: "a", ID: c.ID, Row: c.Row}, {H: "b", ID: c.ID, Row: c.Row}}, nil, nil)
	if p.Del != 0 || len(p.Delete) != 0 {
		t.Errorf("a duplicate live row is deleted: %v", p.Delete)
	}
	if len(p.Out) != 1 || p.Out[0].ID != c.ID {
		t.Errorf("Out %v, want one record", recPlanIDs(p.Out))
	}
	if p.Dup != 1 {
		t.Errorf("Dup %d, want 1", p.Dup)
	}
}

// P4: a base call absent from live, which the remote holds, with nothing recorded (the deletion detection said
// "bound" or "doubt"): the call comes back from the remote copy. An emptied provider must not erase the other
// phones' calls.
func TestRecPlanBaseAbsentNotDeleted(t *testing.T) {
	f := recPlanFix(t)
	c := f["both"] // in the base (the base is not an input), gone from live, still remote
	p := recPlanCall(nil, []recSetCall{c}, map[string]bool{})
	if p.Ins != 1 || len(p.Insert) != 1 || p.Insert[0].ID != c.ID {
		t.Errorf("a base call absent from live is not inserted back: %+v", p)
	}
	if !recPlanHas(p.Out, c.ID) {
		t.Errorf("Out lacks the call")
	}
}
