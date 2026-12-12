package main

// NWP-20261227-01 (slice 4 of docs/multi-device-convergence.md, §10 row 4; §6.3 K2 and "#rec text record v1"; D2 of
// the 2026-11-17 decision "the profile roams beyond Nowhere phones, browser first: ten answers to the roam-anywhere
// plan"): THE `#rec` TEXT RECORD SETS, v1, the SMS and MMS counterparts of the call set (rec_call.go). Pure functions:
// nothing calls them yet, nothing here logs, reads or writes a file, and nothing runs at sign-in or at a save, on any
// ring. The later slices call them behind NOWHERE_CONVERGE, as the built halves are.
//
// THE FORMAT, as the call set's, with its own kind byte:
//
//	"NRC" | uvarint version (recSetVersion, 1) | 's' or 'm' | uvarint count | count records, sorted by id ascending
//	SMS record = the 16-byte recSmsID | type | address | date | date_sent | body | read | seen | locked
//	MMS record = the 16-byte recMmsID | m_id | msg_box | date | date_sent | read | seen | locked | A
//	             | uvarint text-part count | each text part | media
//
// Every field is framed as the identity hashes it (recFrame: class byte `n`/`q`/`v`, uvarint length, bytes). A is one
// `v` field holding the addrs field's bytes as printed (rec_sms.go); media is one `v` field holding the decimal media
// count, and in v1 it is always `0`. A decoded record re-derives its id under the merge key, and a decoder refuses one
// that does not.
//
// MMS PART FILES ARE NOT IN v1. Husky 0.5.63's sign-in measured how many texts a profile holds (sms rows=6
// table_bytes=448, mms rows=1), not how large its part files are, and an inserted MMS without its parts would look like
// a lost picture. So recMmsSetEncode writes only the records whose media count is 0 and returns how many it held out,
// and recMmsSetDecode refuses a record whose media field is not `0`. A held MMS stays on the phone that has it: the
// plans delete only by the deletion record (rec_text_plan.go), never by absence from a set. A v2 that carries part
// files, sized on a part-bytes measurement, is a later slice. A re-measure that moves this layout bumps the version.
//
// NOT HERE (later slices): the sign-in plan and save wiring for texts, GET-REC-PLAN's text ops, the chooser applying a
// plan through the providers, and MMS part files (v2).

import (
	"bytes"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"strconv"
)

const (
	recTextKindSms = 's'
	recTextKindMms = 'm'
	// recSmsSetMinRecord is the fewest bytes an SMS record can take: its 16-byte id and eight empty fields.
	recSmsSetMinRecord = 16 + 8*2
	// recMmsSetMinRecord is the fewest bytes an MMS record can take: its id, seven empty fields, an empty A, a one-byte
	// part count of 0 and the media field `0` (class, length 1, the digit).
	recMmsSetMinRecord = 16 + 7*2 + 2 + 1 + 3
	// recMmsSetMediaBytes is what the media field takes after the last text part.
	recMmsSetMediaBytes = 3
)

// Each refusal of the text decoders has its own error. None holds a byte of the input.
var (
	errRecTextMagic    = errors.New("rec text set: bad magic")
	errRecTextVersion  = errors.New("rec text set: unsupported version")
	errRecTextKind     = errors.New("rec text set: not a set of this kind")
	errRecTextCount    = errors.New("rec text set: bad record or part count")
	errRecTextClass    = errors.New("rec text set: bad field class")
	errRecTextLength   = errors.New("rec text set: field past the end")
	errRecTextOrder    = errors.New("rec text set: ids unsorted or repeated")
	errRecTextTrailing = errors.New("rec text set: trailing bytes")
	errRecTextIdentity = errors.New("rec text set: id does not match the record")
	errRecTextAddrs    = errors.New("rec text set: bad addrs field")
	errRecTextMedia    = errors.New("rec text set: an MMS with media parts")
)

// recSmsSetFields is an SMS row's eight fields in the record's order.
func recSmsSetFields(r recSmsRow) [8]recField {
	return [8]recField{r.typ, r.address, r.date, r.dateSent, r.body, r.read, r.seen, r.locked}
}

// recSmsSetFrame is an SMS row's fields framed, in order: what a record holds after its id.
func recSmsSetFrame(r recSmsRow) []byte {
	var b []byte
	for _, f := range recSmsSetFields(r) {
		b = recFrame(b, f)
	}
	return b
}

// recMmsSetFrame is a text-only MMS row framed: what a record holds after its id.
func recMmsSetFrame(r recMmsRow) []byte {
	var b []byte
	for _, f := range []recField{r.mID, r.msgBox, r.date, r.dateSent, r.read, r.seen, r.locked} {
		b = recFrame(b, f)
	}
	b = recFrame(b, recField{class: 'v', b: r.addrs})
	b = binary.AppendUvarint(b, uint64(len(r.texts)))
	for _, f := range r.texts {
		b = recFrame(b, f)
	}
	return recFrame(b, recField{class: 'v', b: []byte(strconv.FormatInt(r.media, 10))})
}

// recTextSetEncode encodes a set of one kind, sorted by id; the caller's slice keeps its order. An id that is not 32
// hex characters is a programming error, as recSetEncode's is, and panics.
func recTextSetEncode[R any](kind byte, recs []recTextSet[R], frame func(R) []byte) []byte {
	s := append([]recTextSet[R](nil), recs...)
	recTextSort(s)
	b := []byte(recSetMagic)
	b = binary.AppendUvarint(b, recSetVersion)
	b = append(b, kind)
	b = binary.AppendUvarint(b, uint64(len(s)))
	for _, r := range s {
		id, err := hex.DecodeString(r.ID)
		if err != nil || len(id) != 16 {
			panic("rec text set: a record id is not 32 hex characters")
		}
		b = append(b, id...)
		b = append(b, frame(r.Row)...)
	}
	return b
}

// recSmsSetEncode encodes an SMS set.
func recSmsSetEncode(recs []recSetSms) []byte {
	return recTextSetEncode(recTextKindSms, recs, recSmsSetFrame)
}

// recMmsSetEncode encodes an MMS set of the text-only records and returns the number of media records it held out.
func recMmsSetEncode(recs []recSetMms) ([]byte, int) {
	keep := make([]recSetMms, 0, len(recs))
	held := 0
	for _, r := range recs {
		if r.Row.media != 0 {
			held++
			continue
		}
		keep = append(keep, r)
	}
	return recTextSetEncode(recTextKindMms, keep, recMmsSetFrame), held
}

// recTextSetField reads one framed field from the front of b, as recSetField does, with the text set's errors.
func recTextSetField(b []byte) (recField, []byte, error) {
	f, rest, err := recSetField(b)
	switch err {
	case nil:
		return f, rest, nil
	case errRecSetClass:
		return recField{}, nil, errRecTextClass
	default:
		return recField{}, nil, errRecTextLength
	}
}

// recTextSetDecode decodes a set of one kind. It refuses, each with its own error, a bad magic, another version,
// another kind, a count the bytes cannot hold (checked before anything is allocated), ids unsorted or repeated,
// trailing bytes and a record whose id is not the one its fields derive; read refuses a bad field.
func recTextSetDecode[R any](mk, b []byte, kind byte, minRec int, read func([]byte) (R, []byte, error),
	id func([]byte, R) []byte) ([]recTextSet[R], error) {
	if len(b) < len(recSetMagic) || string(b[:len(recSetMagic)]) != recSetMagic {
		return nil, errRecTextMagic
	}
	b = b[len(recSetMagic):]
	v, n := binary.Uvarint(b)
	if n <= 0 || v != recSetVersion {
		return nil, errRecTextVersion
	}
	b = b[n:]
	if len(b) == 0 || b[0] != kind {
		return nil, errRecTextKind
	}
	b = b[1:]
	cnt, n := binary.Uvarint(b)
	if n <= 0 {
		return nil, errRecTextCount
	}
	b = b[n:]
	room := uint64(len(b) / minRec)
	if cnt > room {
		return nil, errRecTextCount
	}
	out := make([]recTextSet[R], 0, cnt)
	var prev []byte
	for i := uint64(0); i < cnt; i++ {
		if len(b) < 16 {
			return nil, errRecTextLength
		}
		rid := b[:16]
		row, rest, err := read(b[16:])
		if err != nil {
			return nil, err
		}
		b = rest
		if prev != nil && bytes.Compare(prev, rid) >= 0 {
			return nil, errRecTextOrder
		}
		prev = rid
		if !bytes.Equal(id(mk, row), rid) {
			return nil, errRecTextIdentity
		}
		out = append(out, recTextSet[R]{ID: hex.EncodeToString(rid), Row: row})
	}
	if len(b) != 0 {
		return nil, errRecTextTrailing
	}
	return out, nil
}

// recSmsSetRead reads one SMS record's fields, in recSmsSetFields' order.
func recSmsSetRead(b []byte) (recSmsRow, []byte, error) {
	fs := make([]recField, len(recSmsSetFields(recSmsRow{})))
	for k := range fs {
		var err error
		if fs[k], b, err = recTextSetField(b); err != nil {
			return recSmsRow{}, nil, err
		}
	}
	return recSmsRow{typ: fs[0], address: fs[1], date: fs[2], dateSent: fs[3], body: fs[4], read: fs[5], seen: fs[6],
		locked: fs[7]}, b, nil
}

// recMmsSetRead reads one MMS record's fields: the seven scalars, A (a `v` field the addrs syntax holds), the text
// parts (their count bounded by the bytes left before anything is allocated) and the media field, which must be `0`.
func recMmsSetRead(b []byte) (recMmsRow, []byte, error) {
	var fs [7]recField
	for k := range fs {
		var err error
		if fs[k], b, err = recTextSetField(b); err != nil {
			return recMmsRow{}, nil, err
		}
	}
	r := recMmsRow{mID: fs[0], msgBox: fs[1], date: fs[2], dateSent: fs[3], read: fs[4], seen: fs[5], locked: fs[6]}
	a, b, err := recTextSetField(b)
	if err != nil {
		return recMmsRow{}, nil, err
	}
	if a.class != 'v' || !recMmsParseAddrs(string(a.b)) {
		return recMmsRow{}, nil, errRecTextAddrs
	}
	r.addrs = a.b
	pc, n := binary.Uvarint(b)
	if n <= 0 {
		return recMmsRow{}, nil, errRecTextCount
	}
	b = b[n:]
	if len(b) < recMmsSetMediaBytes || pc > uint64((len(b)-recMmsSetMediaBytes)/2) {
		return recMmsRow{}, nil, errRecTextCount
	}
	r.texts = make([]recField, 0, pc)
	for i := uint64(0); i < pc; i++ {
		var f recField
		if f, b, err = recTextSetField(b); err != nil {
			return recMmsRow{}, nil, err
		}
		r.texts = append(r.texts, f)
	}
	m, b, err := recTextSetField(b)
	if err != nil {
		return recMmsRow{}, nil, err
	}
	if m.class != 'v' || string(m.b) != "0" {
		return recMmsRow{}, nil, errRecTextMedia
	}
	return r, b, nil
}

// recSmsSetDecode decodes a `#rec` SMS set under the profile's merge key.
func recSmsSetDecode(mk, b []byte) ([]recSetSms, error) {
	return recTextSetDecode(mk, b, recTextKindSms, recSmsSetMinRecord, recSmsSetRead, recSmsID)
}

// recMmsSetDecode decodes a `#rec` MMS set under the profile's merge key: text-only records, media `0`.
func recMmsSetDecode(mk, b []byte) ([]recSetMms, error) {
	return recTextSetDecode(mk, b, recTextKindMms, recMmsSetMinRecord, recMmsSetRead, recMmsID)
}
