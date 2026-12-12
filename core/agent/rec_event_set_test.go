package main

// NWP-20261227-02: the `#rec` event record set v1 (rec_event_set.go). test-rec-base.sh runs these (RUN_RE
// `RecEventSet`) and mutates rec_event_set.go and rec_del.go through its mut() (J1-J7). The rows come from
// rec_event_test.go's fixture lines through recEventParse and recEventBuildBase; nothing is executed.

import (
	"bytes"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"reflect"
	"strings"
	"testing"
)

// recEventSetMK is the merge key every test here uses.
func recEventSetMK() []byte { return mergeKey(recBaseDK1) }

// recEventSetLines are the two fixture events: the default line and a second UID with NULL title, place, dtstart,
// zone, rrule, a `?` dtend and no reminders or attendees.
var recEventSetLines = []string{
	recEventLine(nil),
	recEventLine(map[int]string{1: recSmsHx(recEventUID2), 3: "-", 4: "-", 6: "-", 7: "?", 9: "-", 12: "-", 18: ".", 19: "."}),
}

// recEventSetFixture returns the base table and the set of the two fixture events, the rows recEventBuildBase kept.
func recEventSetFixture(t *testing.T) (recBaseTable, []recSetEvent) {
	t.Helper()
	mk := recEventSetMK()
	var rows []recEventRow
	for _, l := range recEventSetLines {
		rows = append(rows, recEventOne(t, l))
	}
	tb, kept, _ := recEventBuildBase(mk, rows)
	if len(kept) != 2 || len(tb.IDs) != 2 {
		t.Fatalf("the fixture keeps %d events, want 2", len(kept))
	}
	var set []recSetEvent
	for _, r := range kept {
		set = append(set, recSetEvent{ID: hex.EncodeToString(recEventID(mk, r)), Row: r})
	}
	return tb, set
}

// recEventSetSorted is set sorted by id, as decode returns it.
func recEventSetSorted(set []recSetEvent) []recSetEvent {
	s := append([]recSetEvent(nil), set...)
	if s[0].ID > s[1].ID {
		s[0], s[1] = s[1], s[0]
	}
	return s
}

// TestRecEventSetRoundTrip: two fixture events through encode and decode come back equal, every field included.
func TestRecEventSetRoundTrip(t *testing.T) {
	_, set := recEventSetFixture(t)
	if len(set[0].Row.reminders) < 2 || len(set[0].Row.attendees) < 2 {
		t.Fatalf("control: the first fixture event has no reminders or attendees")
	}
	got, err := recEventSetDecode(recEventSetMK(), recEventSetEncode(set))
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	if want := recEventSetSorted(set); !reflect.DeepEqual(got, want) {
		t.Errorf("round trip:\n got %+v\nwant %+v", got, want)
	}
	got, err = recEventSetDecode(recEventSetMK(), recEventSetEncode(nil))
	if err != nil || len(got) != 0 {
		t.Errorf("empty set: got %+v %v", got, err)
	}
}

// TestRecEventSetDigests: a decoded set's digests are the base table's for the same rows, and with an unchanged base
// recEventVerdict calls every record Same.
func TestRecEventSetDigests(t *testing.T) {
	tb, set := recEventSetFixture(t)
	dec, err := recEventSetDecode(recEventSetMK(), recEventSetEncode(set))
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	d := recEventSetDigests(recEventSetMK(), dec)
	if !reflect.DeepEqual(d, tb.IDs) {
		t.Fatalf("digests:\n got %v\nwant %v", d, tb.IDs)
	}
	v, ok := recEventVerdict(tb, tb, d, nil)
	if !ok {
		t.Fatalf("two v1 event tables gave false")
	}
	if len(v.Same) != 2 || len(v.Local)+len(v.Remote)+len(v.Insert)+len(v.Delete)+len(v.Discard) != 0 {
		t.Errorf("verdict over an unchanged base: %+v, want two Same and nothing else", v)
	}
}

// recEventSetHead is a set's header: magic, version, kind byte and count.
func recEventSetHead(magic string, v uint64, kind byte, n uint64) []byte {
	b := binary.AppendUvarint([]byte(magic), v)
	return binary.AppendUvarint(append(b, kind), n)
}

// recEventSetRec is one record's bytes: the id and the framed row.
func recEventSetRec(id string, r recEventRow) []byte {
	b, err := hex.DecodeString(id)
	if err != nil {
		panic(err)
	}
	return append(b, recEventSetFrame(r)...)
}

// TestRecEventSetRefusals: every refusal, each with its own error and no input byte in any.
func TestRecEventSetRefusals(t *testing.T) {
	mk := recEventSetMK()
	_, set := recEventSetFixture(t)
	s := recEventSetSorted(set)
	a, b := s[0], s[1]
	ra, rb := recEventSetRec(a.ID, a.Row), recEventSetRec(b.ID, b.Row)
	head := func(n uint64) []byte { return recEventSetHead("NRC", 1, 'e', n) }
	cat := func(parts ...[]byte) []byte { return bytes.Join(parts, nil) }
	if got, err := recEventSetDecode(mk, cat(head(2), ra, rb)); err != nil || len(got) != 2 {
		t.Fatalf("control: the two records decode: %v", err)
	}
	// A row with its id re-derived, so only the change under test is wrong.
	withID := func(r recEventRow) []byte { return recEventSetRec(hex.EncodeToString(recEventID(mk, r)), r) }
	noUID, emptyUID, deleted, nullDel := a.Row, a.Row, a.Row, a.Row
	noUID.uid = recField{class: 'n'}
	emptyUID.uid = recField{class: 'v', b: []byte{}}
	deleted.deleted = recField{class: 'v', b: []byte("1")}
	nullDel.deleted = recField{class: 'n'}
	// A field framed with another class: the title as `x`; the reminders as `n`.
	badTitle := append([]byte(nil), ra...)
	off := 16 + len(recFrame(nil, a.Row.uid)) + len(recFrame(nil, a.Row.deleted))
	badTitle[off] = 'x'
	badRem := recEventSetRec(a.ID, recEventRow{uid: a.Row.uid, deleted: a.Row.deleted, fields: a.Row.fields})
	badRem = append(badRem[:len(badRem)-4], 'n', 0, 'v', 0) // the empty reminders' `v` 0 made `n` 0
	// A length past the end: the title's length grown to 0x7f.
	longLen := append([]byte(nil), ra...)
	longLen[off+1] = 0x7f
	cases := []struct {
		name string
		in   []byte
		want error
	}{
		{"magic", cat(recEventSetHead("NRX", 1, 'e', 1), ra), errRecEventSetMagic},
		{"short magic", []byte("NR"), errRecEventSetMagic},
		{"newer version", cat(recEventSetHead("NRC", 2, 'e', 1), ra), errRecEventSetVersion},
		{"version 0", cat(recEventSetHead("NRC", 0, 'e', 1), ra), errRecEventSetVersion},
		{"a call set", recSetEncode(nil), errRecEventSetKind},
		{"kind sms", cat(recEventSetHead("NRC", 1, 's', 1), ra), errRecEventSetKind},
		{"kind mms", cat(recEventSetHead("NRC", 1, 'm', 1), ra), errRecEventSetKind},
		{"no kind", []byte("NRC\x01"), errRecEventSetKind},
		{"no count", []byte("NRC\x01e"), errRecEventSetCount},
		{"count past the bytes", cat(head(uint64((len(ra)+len(rb))/recEventSetMinRecord+1)), ra, rb), errRecEventSetCount},
		{"count huge", cat(recEventSetHead("NRC", 1, 'e', 1<<62), ra), errRecEventSetCount},
		{"class", cat(head(1), badTitle), errRecEventSetClass},
		{"reminders not v", cat(head(1), badRem), errRecEventSetClass},
		{"length past the end", cat(head(1), longLen), errRecEventSetLength},
		{"truncated", cat(head(1), ra[:len(ra)-1]), errRecEventSetLength},
		{"unsorted", cat(head(2), rb, ra), errRecEventSetOrder},
		{"repeated", cat(head(2), ra, ra), errRecEventSetOrder},
		{"trailing", cat(head(2), ra, rb, []byte{0}), errRecEventSetTrailing},
		{"id not re-derived", cat(head(1), recEventSetRec(a.ID, b.Row)), errRecEventSetIdentity},
		{"no uid", cat(head(1), withID(noUID)), errRecEventSetNoUID},
		{"empty uid", cat(head(1), withID(emptyUID)), errRecEventSetNoUID},
		{"deleted 1", cat(head(1), withID(deleted)), errRecEventSetDeleted},
		{"deleted NULL", cat(head(1), withID(nullDel)), errRecEventSetDeleted},
	}
	for _, c := range cases {
		got, err := recEventSetDecode(mk, c.in)
		if !errors.Is(err, c.want) {
			t.Errorf("%s: got %v (%d records), want %v", c.name, err, len(got), c.want)
			continue
		}
		for _, w := range []string{recEventUID1, recEventUID2, recEventTitle, a.ID, b.ID} {
			if strings.Contains(err.Error(), w) {
				t.Errorf("%s: the error holds input: %v", c.name, err)
			}
		}
	}
}

// TestRecEventSetOrder: shuffled input encodes to the same bytes, and the caller's slice keeps its order.
func TestRecEventSetOrder(t *testing.T) {
	_, set := recEventSetFixture(t)
	s := recEventSetSorted(set)
	rev := []recSetEvent{s[1], s[0]}
	if !bytes.Equal(recEventSetEncode(s), recEventSetEncode(rev)) {
		t.Errorf("sorted and reversed input encode to different bytes")
	}
	if rev[0].ID != s[1].ID {
		t.Errorf("the encoder reordered the caller's slice")
	}
	if _, err := recEventSetDecode(recEventSetMK(), recEventSetEncode(rev)); err != nil {
		t.Errorf("the reversed input's bytes do not decode: %v", err)
	}
}

// TestRecEventSetBytesPinned: one event's exact bytes, written here by hand (not through the encoder): the header, the
// id, then uid "u", deleted "0", title "T", fourteen NULL fields, reminders "." and attendees ".".
func TestRecEventSetBytesPinned(t *testing.T) {
	var r recEventRow
	r.uid = recField{class: 'v', b: []byte("u")}
	r.deleted = recField{class: 'v', b: []byte("0")}
	r.fields[0] = recField{class: 'v', b: []byte("T")}
	for i := 1; i < 15; i++ {
		r.fields[i] = recField{class: 'n'}
	}
	r.reminders, r.attendees = []byte("."), []byte(".")
	want := "4e5243" + "01" + "65" + "01" + // NRC, v1, 'e', one record
		"000102030405060708090a0b0c0d0e0f" + // the id
		"760175" + "760130" + "760154" + // uid "u", deleted "0", title "T"
		strings.Repeat("6e00", 14) + // fourteen NULLs
		"76012e" + "76012e" // reminders ".", attendees "."
	got := hex.EncodeToString(recEventSetEncode([]recSetEvent{{ID: "000102030405060708090a0b0c0d0e0f", Row: r}}))
	if got != want {
		t.Errorf("bytes:\n got %s\nwant %s", got, want)
	}
}
