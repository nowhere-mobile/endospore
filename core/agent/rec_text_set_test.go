package main

// NWP-20261227-01: the `#rec` text record sets v1 (rec_text_set.go). test-rec-base.sh runs these (RecTextSet) and
// mutates rec_text_set.go through `go test -overlay` (A1-A7).

import (
	"bytes"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"math/rand"
	"reflect"
	"testing"
)

// rtsMK is this file's merge key: its own DK, shared with no other test.
var rtsMK = mergeKey(bytes.Repeat([]byte{0x27}, 32))

func rtsV(s string) recField { return recField{class: 'v', b: []byte(s)} }

// rtsSmsRows is a fixture `sms-rows` output: values, an empty body (`x`), a NULL address (`-`), a non-integer date
// (`?`), a long body (a two-byte length) and one row twice with other flags (the fold ORs them).
func rtsSmsRows(t *testing.T) []recSmsRow {
	t.Helper()
	long := hex.EncodeToString(bytes.Repeat([]byte("abcdefgh"), 20))
	in := "s\t1\t2b3135353530303030313031\t1700000000000\t1700000000000\t68656c6c6f\t1\t1\t0\n" +
		"s\t2\t2b3135353530303030323032\t1700000001000\t0\tx\t0\t0\t0\n" +
		"s\t1\t-\t?\t1700000002000\t" + long + "\t0\t1\t1\n" +
		"s\t1\t2b3135353530303030313031\t1700000000000\t1700000000000\t68656c6c6f\t0\t0\t1\n" +
		"end 4\n"
	sms, mms, ok := recSmsParse([]byte(in))
	if !ok || len(sms) != 4 || len(mms) != 0 {
		t.Fatalf("fixture parse: ok=%v sms=%d mms=%d", ok, len(sms), len(mms))
	}
	return sms
}

// rtsMms is a text-only inbox MMS (msg_box 1); mid "" is a NULL m_id, so the fallback identity.
func rtsMms(mid, date, addrs string, texts []string, media int64) recMmsRow {
	r := recMmsRow{mID: recField{class: 'n'}, msgBox: rtsV("1"), date: rtsV(date), dateSent: rtsV(date),
		read: rtsV("1"), seen: rtsV("0"), locked: recField{class: 'n'}, addrs: []byte(addrs), texts: []recField{},
		media: media}
	if mid != "" {
		r.mID = rtsV(mid)
	}
	for _, s := range texts {
		if s == "-" {
			r.texts = append(r.texts, recField{class: 'n'})
			continue
		}
		r.texts = append(r.texts, rtsV(s))
	}
	return r
}

const rtsAddrs = "137:2b3135353530303030313031,151:2b3135353530303030323032"

// rtsSetHeader is a set's header as the format states it, written byte by byte.
func rtsSetHeader(kind byte, count uint64) []byte {
	b := []byte{'N', 'R', 'C', 1, kind}
	return binary.AppendUvarint(b, count)
}

// TestRecTextSetSmsRoundTrip: fixture rows through recSmsFromRows, encoded and decoded, come back equal, sorted, each
// id the one its row derives.
func TestRecTextSetSmsRoundTrip(t *testing.T) {
	in := recSmsFromRows(rtsMK, rtsSmsRows(t))
	if len(in) != 3 {
		t.Fatalf("records = %d, want 3 (one folded)", len(in))
	}
	out, err := recSmsSetDecode(rtsMK, recSmsSetEncode(in))
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	if !reflect.DeepEqual(out, in) {
		t.Fatalf("round trip differs:\n got %+v\nwant %+v", out, in)
	}
	for i, r := range out {
		if r.ID != hex.EncodeToString(recSmsID(rtsMK, r.Row)) {
			t.Fatalf("record %d: id is not the row's", i)
		}
		if i > 0 && out[i-1].ID >= r.ID {
			t.Fatalf("record %d: not sorted", i)
		}
	}
	empty, err := recSmsSetDecode(rtsMK, recSmsSetEncode(nil))
	if err != nil || len(empty) != 0 {
		t.Fatalf("empty set: %v %d", err, len(empty))
	}
}

// TestRecTextSetMmsRoundTrip: text-only MMS with and without an m_id, two ordered text parts, addrs `.` and a sorted
// list, come back equal with their ids re-derived.
func TestRecTextSetMmsRoundTrip(t *testing.T) {
	rows := []recMmsRow{
		rtsMms("", "1700000000000", rtsAddrs, []string{"photos from saturday", "-"}, 0),
		rtsMms("", "1700000001000", ".", []string{"second", "first"}, 0),
		rtsMms("mid-0001@mmsc", "1700000002000", rtsAddrs, []string{"one", ""}, 0),
		rtsMms("mid-0002@mmsc", "1700000003000", ".", nil, 0),
	}
	in := recMmsFromRows(rtsMK, rows)
	if len(in) != 4 {
		t.Fatalf("records = %d, want 4", len(in))
	}
	b, held := recMmsSetEncode(in)
	if held != 0 {
		t.Fatalf("held = %d, want 0", held)
	}
	out, err := recMmsSetDecode(rtsMK, b)
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	if !reflect.DeepEqual(out, in) {
		t.Fatalf("round trip differs:\n got %+v\nwant %+v", out, in)
	}
	for i, r := range out {
		if r.ID != hex.EncodeToString(recMmsID(rtsMK, r.Row)) {
			t.Fatalf("record %d: id is not the row's", i)
		}
	}
	for _, r := range out {
		if !recMmsHasID(r.Row) && string(r.Row.addrs) == "." {
			if len(r.Row.texts) != 2 || string(r.Row.texts[0].b) != "second" || string(r.Row.texts[1].b) != "first" {
				t.Fatalf("text parts out of order: %+v", r.Row.texts)
			}
		}
	}
}

// rtsMmsRecord is one MMS record written byte by byte as the format states, with the given media field bytes.
func rtsMmsRecord(r recMmsRow, media string) []byte {
	b := append([]byte(nil), recMmsID(rtsMK, r)...)
	for _, f := range []recField{r.mID, r.msgBox, r.date, r.dateSent, r.read, r.seen, r.locked} {
		b = recFrame(b, f)
	}
	b = recFrame(b, rtsV(string(r.addrs)))
	b = binary.AppendUvarint(b, uint64(len(r.texts)))
	for _, f := range r.texts {
		b = recFrame(b, f)
	}
	return recFrame(b, rtsV(media))
}

// TestRecTextSetMediaHeld: a media MMS is not encoded and is counted; a record with media `2` is refused.
func TestRecTextSetMediaHeld(t *testing.T) {
	text := rtsMms("mid-text@mmsc", "1700000000000", rtsAddrs, []string{"hello"}, 0)
	pic := rtsMms("mid-pic@mmsc", "1700000001000", rtsAddrs, []string{"look"}, 2)
	in := recMmsFromRows(rtsMK, []recMmsRow{text, pic})
	b, held := recMmsSetEncode(in)
	if held != 1 {
		t.Fatalf("held = %d, want 1", held)
	}
	out, err := recMmsSetDecode(rtsMK, b)
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(out) != 1 || out[0].ID != hex.EncodeToString(recMmsID(rtsMK, text)) {
		t.Fatalf("encoded set = %+v, want only the text MMS", out)
	}
	if len(in) != 2 || in[0].Row.media+in[1].Row.media != 2 {
		t.Fatalf("the caller's records changed: %+v", in)
	}
	for _, media := range []string{"2", "00", ""} {
		raw := append(rtsSetHeader('m', 1), rtsMmsRecord(pic, media)...)
		if _, err := recMmsSetDecode(rtsMK, raw); !errors.Is(err, errRecTextMedia) {
			t.Fatalf("media %q: err = %v, want %v", media, err, errRecTextMedia)
		}
	}
	nul := append(rtsSetHeader('m', 1), rtsMmsRecord(text, "0")...)
	nul[len(nul)-3] = 'n'
	if _, err := recMmsSetDecode(rtsMK, nul); !errors.Is(err, errRecTextMedia) {
		t.Fatalf("media class n: err = %v, want %v", err, errRecTextMedia)
	}
	ok := append(rtsSetHeader('m', 1), rtsMmsRecord(text, "0")...)
	if _, err := recMmsSetDecode(rtsMK, ok); err != nil {
		t.Fatalf("the hand-built text MMS: %v", err)
	}
}

// TestRecTextSetRefusals: one case per refusal, each its own error.
func TestRecTextSetRefusals(t *testing.T) {
	sms := recSmsFromRows(rtsMK, rtsSmsRows(t))
	one := recSmsSetEncode(sms[:1])
	two := recSmsSetEncode(sms[:2])
	rec0 := one[6:] // the header is 6 bytes: NRC, version, kind, count
	rec1 := two[6+len(rec0):]
	mmsText := rtsMms("", "1700000000000", rtsAddrs, []string{"a", "b"}, 0)
	mmsOne := append(rtsSetHeader('m', 1), rtsMmsRecord(mmsText, "0")...)
	mod := func(b []byte, i int, c byte) []byte {
		o := append([]byte(nil), b...)
		o[i] = c
		return o
	}
	cat := func(parts ...[]byte) []byte { return bytes.Join(parts, nil) }
	calls := recSetEncode(recCallSetFromRowsT(t))
	var hello []byte // a set of the one record whose body is "hello"
	for _, r := range sms {
		if string(r.Row.body.b) == "hello" {
			hello = recSmsSetEncode([]recSetSms{r})
		}
	}
	bodyAt := bytes.Index(hello, []byte("hello"))
	if bodyAt < 0 {
		t.Fatalf("fixture: no record holds the body")
	}
	textAt := bytes.LastIndex(mmsOne, []byte("a"))
	badAddrs := rtsMms("mid-bad@mmsc", "1700000000000", "zz", nil, 0)
	partCount := len(mmsOne) - 3*3 - 1 // the part count byte: before two one-byte parts and the media field, 3 bytes each
	for _, c := range []struct {
		name string
		mms  bool
		b    []byte
		want error
	}{
		{"magic", false, mod(one, 0, 'X'), errRecTextMagic},
		{"short", false, []byte("NR"), errRecTextMagic},
		{"version", false, mod(one, 3, 2), errRecTextVersion},
		{"kind mms to sms", false, mod(one, 4, 'm'), errRecTextKind},
		{"call set to sms", false, calls, errRecTextKind},
		{"call set to mms", true, calls, errRecTextKind},
		{"sms set to mms", true, one, errRecTextKind},
		{"count past the bytes", false, mod(one, 5, 9), errRecTextCount},
		{"count not a uvarint", false, rtsSetHeader('s', 0)[:5], errRecTextCount},
		{"count huge", false, cat(rtsSetHeader('s', 1<<62), rec0), errRecTextCount},
		{"part count past the bytes", true, mod(mmsOne, partCount, 40), errRecTextCount},
		{"class", false, mod(one, 6+16, 'x'), errRecTextClass},
		{"class mms part", true, mod(mmsOne, textAt-2, 'x'), errRecTextClass},
		{"field past the end", false, one[:len(one)-1], errRecTextLength},
		{"field past the end mms", true, mmsOne[:len(mmsOne)-1], errRecTextLength},
		{"unsorted", false, cat(rtsSetHeader('s', 2), rec1, rec0), errRecTextOrder},
		{"repeated", false, cat(rtsSetHeader('s', 2), rec0, rec0), errRecTextOrder},
		{"trailing", false, append(append([]byte(nil), one...), 0), errRecTextTrailing},
		{"trailing mms", true, append(append([]byte(nil), mmsOne...), 'v'), errRecTextTrailing},
		{"identity", false, mod(hello, bodyAt, 'j'), errRecTextIdentity},
		{"identity mms", true, mod(mmsOne, textAt, 'z'), errRecTextIdentity},
		{"addrs", true, append(rtsSetHeader('m', 1), rtsMmsRecord(badAddrs, "0")...), errRecTextAddrs},
	} {
		t.Run(c.name, func(t *testing.T) {
			var err error
			if c.mms {
				_, err = recMmsSetDecode(rtsMK, c.b)
			} else {
				_, err = recSmsSetDecode(rtsMK, c.b)
			}
			if !errors.Is(err, c.want) {
				t.Fatalf("err = %v, want %v", err, c.want)
			}
		})
	}
	t.Run("sms set to the call decoder", func(t *testing.T) {
		if _, err := recSetDecode(rtsMK, one); !errors.Is(err, errRecSetKind) {
			t.Fatalf("err = %v, want %v", err, errRecSetKind)
		}
	})
	t.Run("errors hold no input byte", func(t *testing.T) {
		for _, e := range []error{errRecTextMagic, errRecTextVersion, errRecTextKind, errRecTextCount, errRecTextClass,
			errRecTextLength, errRecTextOrder, errRecTextTrailing, errRecTextIdentity, errRecTextAddrs, errRecTextMedia} {
			if bytes.Contains([]byte(e.Error()), []byte("hello")) || bytes.Contains([]byte(e.Error()), []byte("+1555")) {
				t.Fatalf("%q holds input", e)
			}
		}
	})
}

// recCallSetFromRowsT is a one-call set for the kind refusals.
func recCallSetFromRowsT(t *testing.T) []recSetCall {
	t.Helper()
	row := recCallRow{number: rtsV("15550101"), date: rtsV("1700000000000"), duration: rtsV("42"), typ: rtsV("1"),
		isNew: rtsV("0"), isRead: rtsV("1")}
	return []recSetCall{{ID: hex.EncodeToString(callID(rtsMK, row)), Row: row}}
}

// TestRecTextSetOrder: shuffled input encodes to identical bytes, and the caller's slice keeps its order.
func TestRecTextSetOrder(t *testing.T) {
	sms := recSmsFromRows(rtsMK, rtsSmsRows(t))
	mms := recMmsFromRows(rtsMK, []recMmsRow{
		rtsMms("", "1700000000000", rtsAddrs, []string{"x"}, 0),
		rtsMms("mid-1@mmsc", "1700000001000", ".", nil, 0),
		rtsMms("mid-2@mmsc", "1700000002000", ".", []string{"y"}, 0),
	})
	wantS := recSmsSetEncode(sms)
	wantM, _ := recMmsSetEncode(mms)
	rng := rand.New(rand.NewSource(27))
	for i := 0; i < 20; i++ {
		s := append([]recSetSms(nil), sms...)
		rng.Shuffle(len(s), func(a, b int) { s[a], s[b] = s[b], s[a] })
		before := append([]recSetSms(nil), s...)
		if got := recSmsSetEncode(s); !bytes.Equal(got, wantS) {
			t.Fatalf("shuffle %d: SMS bytes differ", i)
		}
		if !reflect.DeepEqual(s, before) {
			t.Fatalf("shuffle %d: the caller's SMS slice was reordered", i)
		}
		m := append([]recSetMms(nil), mms...)
		rng.Shuffle(len(m), func(a, b int) { m[a], m[b] = m[b], m[a] })
		if got, _ := recMmsSetEncode(m); !bytes.Equal(got, wantM) {
			t.Fatalf("shuffle %d: MMS bytes differ", i)
		}
	}
}

// TestRecTextSetBytesPinned: one SMS set's exact bytes, written out field by field. A layout change fails here and
// must bump recSetVersion.
func TestRecTextSetBytesPinned(t *testing.T) {
	row := recSmsRow{typ: rtsV("1"), address: rtsV("+1"), date: rtsV("17"), dateSent: recField{class: 'q'},
		body: rtsV("hi"), read: rtsV("1"), seen: rtsV("0"), locked: recField{class: 'n'}}
	id := recSmsID(rtsMK, row)
	want := []byte{'N', 'R', 'C', 0x01, 's', 0x01}
	want = append(want, id...)
	want = append(want,
		'v', 1, '1', // type
		'v', 2, '+', '1', // address
		'v', 2, '1', '7', // date
		'q', 0, // date_sent
		'v', 2, 'h', 'i', // body
		'v', 1, '1', // read
		'v', 1, '0', // seen
		'n', 0, // locked
	)
	got := recSmsSetEncode([]recSetSms{{ID: hex.EncodeToString(id), Row: row}})
	if !bytes.Equal(got, want) {
		t.Fatalf("bytes:\n got %x\nwant %x", got, want)
	}
	if len(got)-6 != 16+16+len("1+117hi10") {
		t.Fatalf("an SMS record is not id + 16 framing bytes + payload: %d", len(got)-6)
	}
}
