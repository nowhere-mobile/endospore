package main

// NWP-20261228-08: the `#rec` contact record set v1 (rec_contact_set.go). test-rec-base.sh runs these (RUN_RE
// `RecContact`) and mutates rec_contact_set.go through its mut() (Z1-Z7). The rows come from contacts-rows text
// (rec_contact_test.go's recContactD lines) through recContactParse; nothing is executed.

import (
	"bytes"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"reflect"
	"strings"
	"testing"
)

// recContactSetMK is the merge key every test here uses.
func recContactSetMK() []byte { return mergeKey(recBaseDK1) }

// recContactSetC is a c line for a nid (its decoded bytes), version 1, not deleted.
func recContactSetC(nid string) string { return "c\t" + recSmsHx(nid) + "\t1\t0\t1\t10\n" }

// recContactSetText is three minted contacts as contacts-rows prints them. A holds a name, two equal phone rows (the
// tool keeps repeats) and a row whose data1 is a value, then one whose data1 is empty: printed `41` before `x`,
// though the empty value frames first. B holds a NULL-led row (`-` prints first) and a name. C has no d line.
var recContactSetText = recContactSetC(recContactNidA) +
	recContactD(recContactName, "Alpha") +
	recContactD(recContactPhone, "A") +
	recContactD(recContactPhone, "A") +
	recContactD(recContactPhone, "") +
	recContactSetC(recContactNidB) +
	recContactD(recContactName, "-", "Bravo") +
	recContactD(recContactName, "Bravo") +
	recContactSetC(recContactNidC) +
	"end 3 0\n"

// recContactSetRows parses contacts-rows text, or fails the test.
func recContactSetRows(t *testing.T, in string) []recContactRow {
	t.Helper()
	rows, _, ok := recContactParse([]byte(in))
	if !ok {
		t.Fatalf("the fixture does not parse")
	}
	return rows
}

// recContactSetFixture is the three fixture contacts as a set, sorted by id.
func recContactSetFixture(t *testing.T) []recSetContact {
	t.Helper()
	set := recContactSetFromRows(recContactSetMK(), recContactSetRows(t, recContactSetText))
	if len(set) != 3 {
		t.Fatalf("the fixture keeps %d contacts, want 3", len(set))
	}
	return set
}

// recContactSetSame compares two sets on what a record carries: the id, the nid, deleted "0" and the d rows.
func recContactSetSame(t *testing.T, name string, got, want []recSetContact) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("%s: %d records, want %d", name, len(got), len(want))
	}
	for i := range want {
		g, w := got[i], want[i]
		if g.ID != w.ID || g.Row.nid != w.Row.nid || g.Row.deleted != "0" || !reflect.DeepEqual(g.Row.data, w.Row.data) {
			t.Errorf("%s: record %d:\n got %+v\nwant %+v", name, i, g, w)
		}
	}
}

// TestRecContactSetRoundTrip: the fixture through encode and decode comes back equal; every id is the nid's C1
// identity, and the digests (equal rows included) are the base table's.
func TestRecContactSetRoundTrip(t *testing.T) {
	mk := recContactSetMK()
	set := recContactSetFixture(t)
	got, err := recContactSetDecode(mk, recContactSetEncode(set))
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	recContactSetSame(t, "round trip", got, set)
	ids := map[string]bool{}
	for _, nid := range []string{recContactNidA, recContactNidB, recContactNidC} {
		ids[recContactHexID(recBaseDK1, nid)] = true
	}
	for _, r := range got {
		if !ids[r.ID] {
			t.Errorf("decoded id %s is not a fixture nid's identity", r.ID)
		}
	}
	idA := recContactHexID(recBaseDK1, recContactNidA)
	for _, r := range got {
		if r.ID == idA && len(r.Row.data) != 4 {
			t.Errorf("contact A came back with %d d rows, want 4 (the equal pair kept)", len(r.Row.data))
		}
	}
	tb, _ := recContactBuildBase(mk, recContactSetRows(t, recContactSetText))
	if d := recContactSetDigests(mk, got); !reflect.DeepEqual(d, tb.IDs) {
		t.Errorf("decoded digests:\n got %v\nwant %v", d, tb.IDs)
	}
	got, err = recContactSetDecode(mk, recContactSetEncode(nil))
	if err != nil || len(got) != 0 {
		t.Errorf("empty set: got %+v %v", got, err)
	}
}

// TestRecContactSetLeftOut: rec_contact_test.go's fixture holds two kept contacts, two unminted, one multi, one
// deleted and a dup of A; only the two kept are in the set, A from its first row.
func TestRecContactSetLeftOut(t *testing.T) {
	mk := recContactSetMK()
	rows := recContactSetRows(t, recContactFixture)
	set := recContactSetFromRows(mk, rows)
	dec, err := recContactSetDecode(mk, recContactSetEncode(set))
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	idA := recContactHexID(recBaseDK1, recContactNidA)
	idB := recContactHexID(recBaseDK1, recContactNidB)
	if len(dec) != 2 {
		t.Fatalf("the set holds %d records, want 2 (A and B)", len(dec))
	}
	for _, r := range dec {
		switch r.ID {
		case idA:
			if !reflect.DeepEqual(r.Row.data, rows[0].data) {
				t.Errorf("A is not from its first row: %+v", r.Row.data)
			}
		case idB:
		default:
			t.Errorf("a record that is neither A nor B: %s", r.ID)
		}
	}
	tb, _ := recContactBuildBase(mk, rows)
	if d := recContactSetDigests(mk, dec); !reflect.DeepEqual(d, tb.IDs) {
		t.Errorf("the set's digests are not the base table's:\n got %v\nwant %v", d, tb.IDs)
	}
}

// recContactSetHead is a set's header: magic, version, kind byte and count.
func recContactSetHead(magic string, v uint64, kind byte, n uint64) []byte {
	b := binary.AppendUvarint([]byte(magic), v)
	return binary.AppendUvarint(append(b, kind), n)
}

// recContactSetRawRec is one record's bytes written field by field: the id, the nid as a framed field, the row count
// and each row's sixteen framed fields.
func recContactSetRawRec(id []byte, nid recField, rows ...[16]recField) []byte {
	b := recFrame(append([]byte(nil), id...), nid)
	b = binary.AppendUvarint(b, uint64(len(rows)))
	for _, d := range rows {
		for _, f := range d {
			b = recFrame(b, f)
		}
	}
	return b
}

// recContactSetDRow is a d row: the mimetype and data1 as values, the rest NULL.
func recContactSetDRow(mime string, data1 []byte) [16]recField {
	var d [16]recField
	d[0] = recField{class: 'v', b: []byte(mime)}
	d[1] = recField{class: 'v', b: data1}
	for i := 2; i < 16; i++ {
		d[i] = recField{class: 'n'}
	}
	return d
}

// TestRecContactSetRefusals: every refusal, each with its own error and no input byte in any; and a contact set
// given to the call, event and text decoders is refused by each.
func TestRecContactSetRefusals(t *testing.T) {
	mk := recContactSetMK()
	set := recContactSetFixture(t)
	ra := recContactSetEncode(set[:1])[6:] // header NRC, 1, k, 1: six bytes
	rb := recContactSetEncode(set[1:2])[6:]
	head := func(n uint64) []byte { return recContactSetHead("NRC", 1, 'k', n) }
	cat := func(parts ...[]byte) []byte { return bytes.Join(parts, nil) }
	if got, err := recContactSetDecode(mk, cat(head(2), ra, rb)); err != nil || len(got) != 2 {
		t.Fatalf("control: the two records decode: %v", err)
	}
	nidA := []byte(recContactNidA)
	idA := recContactID(mk, nidA)
	vNid := recField{class: 'v', b: nidA}
	rec := func(rows ...[16]recField) []byte { return recContactSetRawRec(idA, vNid, rows...) }
	name := recContactSetDRow(recContactName, []byte("Alpha"))
	phone := recContactSetDRow(recContactPhone, []byte("A"))
	phoneEmpty := recContactSetDRow(recContactPhone, []byte{})
	if _, err := recContactSetDecode(mk, cat(head(1), rec(name, phone, phone, phoneEmpty))); err != nil {
		t.Fatalf("control: rows in printed order, a repeat kept, decode: %v", err)
	}
	qField, nBytes := name, name
	qField[2] = recField{class: 'q'}
	nBytes[2] = recField{class: 'n', b: []byte("0")}
	badClass := rec(name)
	badClass[len(badClass)-2] = 'x' // the last field's `n` 0 made `x` 0
	longLen := rec(name)
	longLen[len(longLen)-1] = 0x7f // the last field's length grown past the end
	// The fewest bytes a record takes (id, a one-byte nid), with its row count truncated.
	shortCount := cat(head(1), idA, []byte{'v', 1, 'a', 0x80})
	nameBytes := rec(name)[len(rec()):] // one d row's sixteen framed fields
	cases := []struct {
		name string
		in   []byte
		want error
	}{
		{"magic", cat(recContactSetHead("NRX", 1, 'k', 1), ra), errRecContactSetMagic},
		{"short magic", []byte("NR"), errRecContactSetMagic},
		{"newer version", cat(recContactSetHead("NRC", 2, 'k', 1), ra), errRecContactSetVersion},
		{"version 0", cat(recContactSetHead("NRC", 0, 'k', 1), ra), errRecContactSetVersion},
		{"no version", []byte("NRC"), errRecContactSetVersion},
		{"a call set", recSetEncode(nil), errRecContactSetKind},
		{"an event set", recEventSetEncode(nil), errRecContactSetKind},
		{"an sms set", recSmsSetEncode(nil), errRecContactSetKind},
		{"kind c with a record", cat(recContactSetHead("NRC", 1, 'c', 1), ra), errRecContactSetKind},
		{"kind e with a record", cat(recContactSetHead("NRC", 1, 'e', 1), ra), errRecContactSetKind},
		{"kind m with a record", cat(recContactSetHead("NRC", 1, 'm', 1), ra), errRecContactSetKind},
		{"no kind", []byte("NRC\x01"), errRecContactSetKind},
		{"no count", []byte("NRC\x01k"), errRecContactSetCount},
		{"count past the bytes", cat(head(uint64((len(ra)+len(rb))/recContactSetMinRecord+1)), ra, rb), errRecContactSetCount},
		{"count huge", cat(recContactSetHead("NRC", 1, 'k', 1<<62), ra), errRecContactSetCount},
		{"row count past the bytes", cat(head(1), idA, recFrame(nil, vNid), []byte{100}, nameBytes), errRecContactSetCount},
		{"row count huge", cat(head(1), idA, recFrame(nil, vNid), binary.AppendUvarint(nil, 1<<62), make([]byte, 40)), errRecContactSetCount},
		{"row count truncated", shortCount, errRecContactSetCount},
		{"nid class n", cat(head(1), recContactSetRawRec(idA, recField{class: 'n'}, name)), errRecContactSetClass},
		{"nid class q", cat(head(1), recContactSetRawRec(idA, recField{class: 'q'}, name)), errRecContactSetClass},
		{"data class q", cat(head(1), rec(qField)), errRecContactSetClass},
		{"data n with bytes", cat(head(1), rec(nBytes)), errRecContactSetClass},
		{"data class x", cat(head(1), badClass), errRecContactSetClass},
		{"length past the end", cat(head(1), longLen), errRecContactSetLength},
		{"truncated", cat(head(1), ra[:len(ra)-1]), errRecContactSetLength},
		{"unsorted", cat(head(2), rb, ra), errRecContactSetOrder},
		{"repeated", cat(head(2), ra, ra), errRecContactSetOrder},
		{"empty nid", cat(head(1), recContactSetRawRec(idA, recField{class: 'v', b: []byte{}}, name)), errRecContactSetNoNid},
		{"rows reversed", cat(head(1), rec(phone, name)), errRecContactSetRowOrder},
		{"empty value before a value", cat(head(1), rec(name, phoneEmpty, phone)), errRecContactSetRowOrder},
		{"the private id row", cat(head(1), rec(recContactSetDRow(recContactMimeID, nidA))), errRecContactSetMime},
		{"a group-membership row", cat(head(1), rec(recContactSetDRow(recContactMimeGroup, []byte("7")))), errRecContactSetMime},
		{"trailing", cat(head(2), ra, rb, []byte{0}), errRecContactSetTrailing},
		{"id not re-derived", cat(head(1), recContactSetRawRec(idA, recField{class: 'v', b: []byte(recContactNidB)}, name)), errRecContactSetIdentity},
	}
	for _, c := range cases {
		got, err := recContactSetDecode(mk, c.in)
		if !errors.Is(err, c.want) {
			t.Errorf("%s: got %v (%d records), want %v", c.name, err, len(got), c.want)
			continue
		}
		if got != nil {
			t.Errorf("%s: a partial set came back with the error", c.name)
		}
		for _, w := range []string{recContactNidA, recContactNidB, "Alpha", hex.EncodeToString(idA), set[0].ID, set[1].ID} {
			if strings.Contains(err.Error(), w) {
				t.Errorf("%s: the error holds input: %v", c.name, err)
			}
		}
	}
	// A contact set given to the other kinds' decoders is refused by each, on its kind byte.
	cs := cat(head(2), ra, rb)
	if _, err := recSetDecode(mk, cs); !errors.Is(err, errRecSetKind) {
		t.Errorf("recSetDecode of a contact set: %v, want %v", err, errRecSetKind)
	}
	if _, err := recEventSetDecode(mk, cs); !errors.Is(err, errRecEventSetKind) {
		t.Errorf("recEventSetDecode of a contact set: %v, want %v", err, errRecEventSetKind)
	}
	if _, err := recSmsSetDecode(mk, cs); !errors.Is(err, errRecTextKind) {
		t.Errorf("recSmsSetDecode of a contact set: %v, want %v", err, errRecTextKind)
	}
	if _, err := recMmsSetDecode(mk, cs); !errors.Is(err, errRecTextKind) {
		t.Errorf("recMmsSetDecode of a contact set: %v, want %v", err, errRecTextKind)
	}
}

// TestRecContactSetOrder: the set in any order encodes to the same bytes, the caller's slice keeps its order, and the
// rows in any order give the same set.
func TestRecContactSetOrder(t *testing.T) {
	mk := recContactSetMK()
	set := recContactSetFixture(t)
	want := recContactSetEncode(set)
	for _, p := range [][3]int{{2, 1, 0}, {1, 2, 0}, {0, 2, 1}} {
		s := []recSetContact{set[p[0]], set[p[1]], set[p[2]]}
		ids := []string{s[0].ID, s[1].ID, s[2].ID}
		if !bytes.Equal(recContactSetEncode(s), want) {
			t.Errorf("order %v encodes to other bytes", p)
		}
		if s[0].ID != ids[0] || s[1].ID != ids[1] || s[2].ID != ids[2] {
			t.Errorf("order %v: the encoder reordered the caller's slice", p)
		}
		if _, err := recContactSetDecode(mk, recContactSetEncode(s)); err != nil {
			t.Errorf("order %v: the bytes do not decode: %v", p, err)
		}
	}
	rows := recContactSetRows(t, recContactSetText)
	rev := []recContactRow{rows[2], rows[1], rows[0]}
	if !bytes.Equal(recContactSetEncode(recContactSetFromRows(mk, rev)), want) {
		t.Errorf("the rows reversed give another set")
	}
	if rev[0].nid != rows[2].nid {
		t.Errorf("recContactSetFromRows reordered the caller's rows")
	}
}

// TestRecContactSetDigests: a decoded remote set's digests are recContactVerdict's remote map. Edited on the other
// phone only gives Remote; edited on both, to different values, Remote and a discard.
func TestRecContactSetDigests(t *testing.T) {
	mk := recContactSetMK()
	text := func(nameA, nameB string) string {
		return recContactSetC(recContactNidA) + recContactD(recContactName, nameA) +
			recContactSetC(recContactNidB) + recContactD(recContactName, nameB) + "end 2 0\n"
	}
	table := func(in string) recBaseTable {
		tb, _ := recContactBuildBase(mk, recContactSetRows(t, in))
		return tb
	}
	remote := func(in string) map[string]string {
		dec, err := recContactSetDecode(mk, recContactSetEncode(recContactSetFromRows(mk, recContactSetRows(t, in))))
		if err != nil {
			t.Fatalf("the remote set does not decode: %v", err)
		}
		return recContactSetDigests(mk, dec)
	}
	idA := recContactHexID(recBaseDK1, recContactNidA)
	idB := recContactHexID(recBaseDK1, recContactNidB)
	base := table(text("Alpha", "Bravo"))
	if r := remote(text("Alpha", "Bravo")); !reflect.DeepEqual(r, base.IDs) {
		t.Fatalf("an unchanged remote set's digests are not the base's:\n got %v\nwant %v", r, base.IDs)
	}

	v, ok := recContactVerdict(base, base, remote(text("Alpha", "Bravo Edited")), nil)
	if !ok {
		t.Fatalf("two v2 contact tables gave false")
	}
	recVerdictCheck(t, "edited there", v, idB, recVerdictWant{"remote", 'r', false})
	recVerdictCheck(t, "unchanged", v, idA, recVerdictWant{"same", 'l', false})

	v, _ = recContactVerdict(base, table(text("Alpha Here", "Bravo")), remote(text("Alpha There", "Bravo")), nil)
	recVerdictCheck(t, "edited on both", v, idA, recVerdictWant{"remote", 'r', true})
	if len(v.Discard) != 1 {
		t.Errorf("edited on both: %d discards, want 1", len(v.Discard))
	}
}

// TestRecContactSetBytesPinned: one contact's exact bytes, written here by hand (not through the encoder): the
// header, the id, the nid "n", two d rows; the first sixteen distinct one-byte values A .. P, the second B, an empty
// data1 and fourteen NULLs.
func TestRecContactSetBytesPinned(t *testing.T) {
	var d1, d2 [16]recField
	for i := range d1 {
		d1[i] = recField{class: 'v', b: []byte{byte('A' + i)}}
	}
	d2 = recContactSetDRow("B", []byte{})
	r := recContactRow{nid: hex.EncodeToString([]byte("n")), deleted: "0", data: [][16]recField{d1, d2}}
	want := "4e5243" + "01" + "6b" + "01" + // NRC, v1, 'k', one record
		"000102030405060708090a0b0c0d0e0f" + // the id
		"76016e" + "02" + // nid "n", two d rows
		"760141" + "760142" + "760143" + "760144" + "760145" + "760146" + "760147" + "760148" +
		"760149" + "76014a" + "76014b" + "76014c" + "76014d" + "76014e" + "76014f" + "760150" + // A .. P
		"760142" + "7600" + strings.Repeat("6e00", 14) // B, empty, fourteen NULLs
	got := hex.EncodeToString(recContactSetEncode([]recSetContact{{ID: "000102030405060708090a0b0c0d0e0f", Row: r}}))
	if got != want {
		t.Errorf("bytes:\n got %s\nwant %s", got, want)
	}
}
