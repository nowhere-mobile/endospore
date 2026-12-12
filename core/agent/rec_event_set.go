package main

// NWP-20261227-02 (slice 5 of docs/multi-device-convergence.md, §10 row 5; §8 "#rec event record v1"; D2 of the
// 2026-11-17 decision "the profile roams beyond Nowhere phones, browser first: ten answers to the roam-anywhere plan"):
// THE `#rec` EVENT RECORD SET, v1. Pure functions: nothing calls them yet, nothing here logs, reads or writes a file,
// and nothing runs at sign-in or at a seal, on any ring. The later slices call them behind NOWHERE_CONVERGE, as the
// built halves are. rec_call.go's call set is the template.
//
// THE FORMAT, binary as the call set is:
//
//	"NRC" | uvarint version (recEventSetVersion, 1) | 'e' | uvarint count | count records, sorted by id ascending
//	record = the 16-byte recEventID | uid | deleted | title .. accessLevel | R | A, each field as recFrame writes it
//
// The fifteen fields title through accessLevel are rec_event.go's recEventRow.fields, in recEventDigest's order and
// framed as it frames them; R and A are one `v` field each, the reminders and the attendees as printed. deleted is in
// the record because it is in recEventRow: a record of a live event holds `v` "0", and decode refuses any other.
// Sizing: husky 0.5.63 (BN 2026120803) measured 0 events, so v1 follows calendar-rows' fields as the base reads them;
// a re-measure that moves the layout bumps recEventSetVersion, and an older reader refuses a newer version.
//
// recEventSetDigests maps each record's id to hex(recEventDigest): the `remote` map recEventVerdict takes, so a
// decoded set feeds the per-record verdict directly.
//
// NOT HERE (later slices): the wiring (the `#rec` head, the base advance), minting a UID for an event that has none
// (after §12's lynx check) and any write to the calendar provider. The contact format is rec_contact_set.go
// (NWP-20261228-08).

import (
	"bytes"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"sort"
)

const (
	recEventSetVersion = 1
	recEventSetKind    = 'e'
	// recEventSetFields is a record's framed fields: uid, deleted, the fifteen, reminders and attendees.
	recEventSetFields = 2 + 15 + 2
	// recEventSetMinRecord is the fewest bytes a record can take: its 16-byte id and every field empty (class, length
	// 0).
	recEventSetMinRecord = 16 + recEventSetFields*2
)

// Each refusal of recEventSetDecode has its own error. None holds a byte of the input.
var (
	errRecEventSetMagic    = errors.New("rec event set: bad magic")
	errRecEventSetVersion  = errors.New("rec event set: unsupported version")
	errRecEventSetKind     = errors.New("rec event set: not an event set")
	errRecEventSetCount    = errors.New("rec event set: bad record count")
	errRecEventSetClass    = errors.New("rec event set: bad field class")
	errRecEventSetLength   = errors.New("rec event set: field past the end")
	errRecEventSetOrder    = errors.New("rec event set: ids unsorted or repeated")
	errRecEventSetTrailing = errors.New("rec event set: trailing bytes")
	errRecEventSetIdentity = errors.New("rec event set: id does not match the record")
	errRecEventSetNoUID    = errors.New("rec event set: a record with no uid")
	errRecEventSetDeleted  = errors.New("rec event set: a deleted record")
)

// recSetEvent is one `#rec` event record: its identity (32 lowercase hex, hex(recEventID)) and its row.
type recSetEvent struct {
	ID  string
	Row recEventRow
}

// recEventSetFrame is a row's fields framed, in order: what a record holds after its id.
func recEventSetFrame(r recEventRow) []byte {
	b := recFrame(nil, r.uid)
	b = recFrame(b, r.deleted)
	for _, f := range r.fields {
		b = recFrame(b, f)
	}
	b = recFrame(b, recField{class: 'v', b: r.reminders})
	return recFrame(b, recField{class: 'v', b: r.attendees})
}

// recEventSetEncode encodes a set, sorted by id; the caller's slice keeps its order. The records come from
// recEventSetDecode or a base read, one an id: an id that is not 32 hex characters is a programming error, as
// recSetEncode's is, and panics.
func recEventSetEncode(recs []recSetEvent) []byte {
	s := append([]recSetEvent(nil), recs...)
	sort.Slice(s, func(i, j int) bool { return s[i].ID < s[j].ID })
	b := []byte(recSetMagic)
	b = binary.AppendUvarint(b, recEventSetVersion)
	b = append(b, recEventSetKind)
	b = binary.AppendUvarint(b, uint64(len(s)))
	for _, r := range s {
		id, err := hex.DecodeString(r.ID)
		if err != nil || len(id) != 16 {
			panic("rec event set: a record id is not 32 hex characters")
		}
		b = append(b, id...)
		b = append(b, recEventSetFrame(r.Row)...)
	}
	return b
}

// recEventSetField reads one framed field as rec_call.go's recSetField does, with this format's errors.
func recEventSetField(b []byte) (recField, []byte, error) {
	f, rest, err := recSetField(b)
	switch {
	case errors.Is(err, errRecSetClass):
		return recField{}, nil, errRecEventSetClass
	case err != nil:
		return recField{}, nil, errRecEventSetLength
	}
	return f, rest, nil
}

// recEventSetDecode decodes a `#rec` event set under the profile's merge key. It refuses, each with its own error, a
// bad magic, another version, another kind, a count the bytes cannot hold (checked before anything is allocated), a
// field class outside n/q/v (reminders and attendees: v only), a length past the end, ids unsorted or repeated, a
// record with no UID, a deleted record, a record whose id is not the one its UID derives, and trailing bytes.
func recEventSetDecode(mk, b []byte) ([]recSetEvent, error) {
	if len(b) < len(recSetMagic) || string(b[:len(recSetMagic)]) != recSetMagic {
		return nil, errRecEventSetMagic
	}
	b = b[len(recSetMagic):]
	v, n := binary.Uvarint(b)
	if n <= 0 || v != recEventSetVersion {
		return nil, errRecEventSetVersion
	}
	b = b[n:]
	if len(b) == 0 || b[0] != recEventSetKind {
		return nil, errRecEventSetKind
	}
	b = b[1:]
	cnt, n := binary.Uvarint(b)
	if n <= 0 {
		return nil, errRecEventSetCount
	}
	b = b[n:]
	room := uint64(len(b) / recEventSetMinRecord)
	if cnt > room {
		return nil, errRecEventSetCount
	}
	out := make([]recSetEvent, 0, min(cnt, room))
	var prev []byte
	for i := uint64(0); i < cnt; i++ {
		if len(b) < 16 {
			return nil, errRecEventSetLength
		}
		id := b[:16]
		b = b[16:]
		var fs [recEventSetFields]recField
		for k := range fs {
			var err error
			if fs[k], b, err = recEventSetField(b); err != nil {
				return nil, err
			}
		}
		if fs[17].class != 'v' || fs[18].class != 'v' {
			return nil, errRecEventSetClass
		}
		if prev != nil && bytes.Compare(prev, id) >= 0 {
			return nil, errRecEventSetOrder
		}
		prev = id
		row := recEventRow{uid: fs[0], deleted: fs[1], reminders: fs[17].b, attendees: fs[18].b}
		copy(row.fields[:], fs[2:17])
		if !recEventHasUID(row) {
			return nil, errRecEventSetNoUID
		}
		if recEventIsDeleted(row) {
			return nil, errRecEventSetDeleted
		}
		if !bytes.Equal(recEventID(mk, row), id) {
			return nil, errRecEventSetIdentity
		}
		out = append(out, recSetEvent{ID: hex.EncodeToString(id), Row: row})
	}
	if len(b) != 0 {
		return nil, errRecEventSetTrailing
	}
	return out, nil
}

// recEventSetDigests maps each record's id to hex(recEventDigest), the value an event base table holds for it: the
// `remote` argument of recEventVerdict. The set is one recEventSetDecode returned; an id that is not 32 hex
// characters is a programming error and panics, as in recEventSetEncode.
func recEventSetDigests(mk []byte, set []recSetEvent) map[string]string {
	out := make(map[string]string, len(set))
	for _, r := range set {
		id, err := hex.DecodeString(r.ID)
		if err != nil || len(id) != 16 {
			panic("rec event set: a record id is not 32 hex characters")
		}
		out[r.ID] = hex.EncodeToString(recEventDigest(mk, id, r.Row))
	}
	return out
}
