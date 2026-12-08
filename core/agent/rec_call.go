package main

// NWP-20261223-01 (slice 3 of docs/multi-device-convergence.md, §10 row 3; §6.3 K2 and "The rule"; D2 of the
// 2026-11-17 decision "the profile roams beyond Nowhere phones, browser first: ten answers to the roam-anywhere plan"):
// THE `#rec` CALL RECORD SET, v1, AND THE CALL LOG'S MERGE-IN PLAN. Pure functions: nothing calls them yet, nothing
// here logs, reads or writes a file, and nothing runs at sign-in or at a seal, on any ring. The later slices call them
// behind NOWHERE_CONVERGE, as the built halves are.
//
// THE FORMAT (§6.3, "#rec call record v1 (engineering)"), binary because JSON would about triple a 29-byte payload:
//
//	"NRC" | uvarint version (recSetVersion, 1) | 'c' | uvarint count | count records, sorted by id ascending
//	record = the 16-byte callID | number | date | duration | type | new | is_read, each field as recFrame writes it
//
// A field is the framing callID hashes (class byte `n`/`q`/`v`, uvarint length, bytes), so a decoded record
// re-derives its id, and recSetDecode refuses one that does not. Sized on lynx's measurement (rec_base.go's
// field_bytes 202-204 over rows=7, about 29 bytes of payload a call): with the 16-byte id and 12 bytes of framing (six
// class bytes, six one-byte lengths) a call is about 57 bytes encoded, 5,000 calls about 285 KB. A re-measure that
// moves the layout bumps recSetVersion; an older reader refuses a newer version rather than misreading it.
//
// THE PLAN (§6.3, "The rule"): union by identity minus the deletion record, the flags (new, is_read) merged as OR.
// recPlanCall takes the live rows, the remote `#rec` set and `deleted`, the caller's union of the remote deletion set
// and this round's recorded deletions. "In the base, absent from live" is NOT a deletion by itself: the base's part is
// the deletion detection's (§7.3), which reaches the plan only through `deleted`, and only on its "ok" verdict. On
// "bound" or "doubt" nothing is recorded, so a call absent from live comes back from the remote copy.
//
// NOT HERE (later slices): the deletion record; the round's wiring (the `#rec` head and the base advance after a
// publish); the tool's row handle (recPlanLive.H, the provider's key, which `nowhere_db_fix calllog-rows` does not
// print yet); the chooser applying the plan through the provider, as TelIngest does.

import (
	"bytes"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"sort"
)

const (
	recSetMagic   = "NRC"
	recSetVersion = 1
	recSetKind    = 'c'
	// recSetMinRecord is the fewest bytes a record can take: its 16-byte id and six empty fields (class, length 0).
	recSetMinRecord = 16 + 6*2
)

// Each refusal of recSetDecode has its own error. None holds a byte of the input.
var (
	errRecSetMagic    = errors.New("rec set: bad magic")
	errRecSetVersion  = errors.New("rec set: unsupported version")
	errRecSetKind     = errors.New("rec set: not a call set")
	errRecSetCount    = errors.New("rec set: bad record count")
	errRecSetClass    = errors.New("rec set: bad field class")
	errRecSetLength   = errors.New("rec set: field past the end")
	errRecSetOrder    = errors.New("rec set: ids unsorted or repeated")
	errRecSetTrailing = errors.New("rec set: trailing bytes")
	errRecSetIdentity = errors.New("rec set: id does not match the record")
)

// recSetCall is one `#rec` call record: its identity (32 lowercase hex, hex(callID)) and its row.
type recSetCall struct {
	ID  string
	Row recCallRow
}

// recSetFields is a row's six fields in the record's order.
func recSetFields(r recCallRow) [6]recField {
	return [6]recField{r.number, r.date, r.duration, r.typ, r.isNew, r.isRead}
}

// recSetFrame is a row's six fields framed, in order: what a record holds after its id.
func recSetFrame(r recCallRow) []byte {
	var b []byte
	for _, f := range recSetFields(r) {
		b = recFrame(b, f)
	}
	return b
}

// recSetSort sorts records by id; the order a set is encoded and returned in.
func recSetSort(s []recSetCall) {
	sort.Slice(s, func(i, j int) bool { return s[i].ID < s[j].ID })
}

// recSetEncode encodes a set, sorted by id; the caller's slice keeps its order. The records come from
// recSetFromRows, recSetDecode or recPlanCall, one an id: an id that is not 32 hex characters is a programming error,
// as mergeKey's is, and panics.
func recSetEncode(recs []recSetCall) []byte {
	s := append([]recSetCall(nil), recs...)
	recSetSort(s)
	b := []byte(recSetMagic)
	b = binary.AppendUvarint(b, recSetVersion)
	b = append(b, recSetKind)
	b = binary.AppendUvarint(b, uint64(len(s)))
	for _, r := range s {
		id, err := hex.DecodeString(r.ID)
		if err != nil || len(id) != 16 {
			panic("rec set: a record id is not 32 hex characters")
		}
		b = append(b, id...)
		b = append(b, recSetFrame(r.Row)...)
	}
	return b
}

// recSetField reads one framed field from the front of b and returns it with the rest.
func recSetField(b []byte) (recField, []byte, error) {
	if len(b) == 0 {
		return recField{}, nil, errRecSetLength
	}
	c := b[0]
	if c != 'n' && c != 'q' && c != 'v' {
		return recField{}, nil, errRecSetClass
	}
	l, n := binary.Uvarint(b[1:])
	if n <= 0 || l > uint64(len(b)-1-n) {
		return recField{}, nil, errRecSetLength
	}
	b = b[1+n:]
	f := recField{class: c}
	if l > 0 || c == 'v' { // as parseCallRows gives them: an empty value is empty, a NULL or `?` has no bytes
		f.b = append([]byte{}, b[:l]...)
	}
	return f, b[l:], nil
}

// recSetDecode decodes a `#rec` call set under the profile's merge key. It refuses, each with its own error, a bad
// magic, another version, another kind, a count the bytes cannot hold (checked before anything is allocated), a
// field class outside n/q/v, a length past the end, ids unsorted or repeated, trailing bytes and a record whose id is
// not the one its fields derive.
func recSetDecode(mk, b []byte) ([]recSetCall, error) {
	if len(b) < len(recSetMagic) || string(b[:len(recSetMagic)]) != recSetMagic {
		return nil, errRecSetMagic
	}
	b = b[len(recSetMagic):]
	v, n := binary.Uvarint(b)
	if n <= 0 || v != recSetVersion {
		return nil, errRecSetVersion
	}
	b = b[n:]
	if len(b) == 0 || b[0] != recSetKind {
		return nil, errRecSetKind
	}
	b = b[1:]
	cnt, n := binary.Uvarint(b)
	if n <= 0 {
		return nil, errRecSetCount
	}
	b = b[n:]
	room := uint64(len(b) / recSetMinRecord)
	if cnt > room {
		return nil, errRecSetCount
	}
	out := make([]recSetCall, 0, min(cnt, room))
	var prev []byte
	for i := uint64(0); i < cnt; i++ {
		if len(b) < 16 {
			return nil, errRecSetLength
		}
		id := b[:16]
		b = b[16:]
		var fs [6]recField
		for k := range fs {
			var err error
			if fs[k], b, err = recSetField(b); err != nil {
				return nil, err
			}
		}
		if prev != nil && bytes.Compare(prev, id) >= 0 {
			return nil, errRecSetOrder
		}
		prev = id
		row := recCallRow{number: fs[0], date: fs[1], duration: fs[2], typ: fs[3], isNew: fs[4], isRead: fs[5]}
		if !bytes.Equal(callID(mk, row), id) {
			return nil, errRecSetIdentity
		}
		out = append(out, recSetCall{ID: hex.EncodeToString(id), Row: row})
	}
	if len(b) != 0 {
		return nil, errRecSetTrailing
	}
	return out, nil
}

// recPlanFlagSet reports whether a flag is set: a value other than "0".
func recPlanFlagSet(f recField) bool { return f.class == 'v' && string(f.b) != "0" }

// recPlanOr merges one flag of two copies of a call: set on either side is set (v "1"); else a when it is a value,
// else b. Read on any phone is read.
func recPlanOr(a, b recField) recField {
	if recPlanFlagSet(a) || recPlanFlagSet(b) {
		return recField{class: 'v', b: []byte("1")}
	}
	if a.class == 'v' {
		return a
	}
	return b
}

// recPlanFieldEq reports whether two fields are the same class and bytes.
func recPlanFieldEq(a, b recField) bool { return a.class == b.class && bytes.Equal(a.b, b.b) }

// recSetFold folds the rows of one identity into one: the first row in canonical order (sorted by their framed
// fields, so the input's order does not matter) with every row's flags OR'd into it.
func recSetFold(rows []recCallRow) recCallRow {
	s := append([]recCallRow(nil), rows...)
	sort.SliceStable(s, func(i, j int) bool { return bytes.Compare(recSetFrame(s[i]), recSetFrame(s[j])) < 0 })
	r := s[0]
	for _, o := range s[1:] {
		r.isNew = recPlanOr(r.isNew, o.isNew)
		r.isRead = recPlanOr(r.isRead, o.isRead)
	}
	return r
}

// recSetFromRows is the set a phone's rows make: one record an identity, sorted; a repeated identity is one record
// whose flags are OR'd.
func recSetFromRows(mk []byte, rows []recCallRow) []recSetCall {
	by := map[string][]recCallRow{}
	for _, r := range rows {
		id := hex.EncodeToString(callID(mk, r))
		by[id] = append(by[id], r)
	}
	out := make([]recSetCall, 0, len(by))
	for id, rs := range by {
		out = append(out, recSetCall{ID: id, Row: recSetFold(rs)})
	}
	recSetSort(out)
	return out
}

// recPlanLive is one live call-log row: H the caller's opaque handle for it (the provider's key), ID its identity.
type recPlanLive struct {
	H   string
	ID  string
	Row recCallRow
}

// recPlanFlag sets one live row's flags.
type recPlanFlag struct {
	H           string
	New, IsRead recField
}

// recPlanT is the merge-in plan: the records to insert, the live handles to delete, the flags to set, and Out, the
// set this phone would publish as `#rec`. The counts are Insert's, Delete's and Flags' lengths, and Dup the live rows
// that repeat an identity another live row already holds.
type recPlanT struct {
	Insert []recSetCall
	Delete []string
	Flags  []recPlanFlag
	Out    []recSetCall

	Ins, Del, Flg, Dup int
}

// recPlanCall plans the call log's merge-in (§6.3, "The rule"):
//   - INSERT a remote record whose id no live row holds and which is not in deleted;
//   - DELETE every live handle whose id is in deleted;
//   - FLAGS: a live row whose id is also remote gets (H, new, is_read) when the OR of both sides differs from its own;
//   - OUT: the live records not deleted and the inserted ones, flags OR'd with the remote side, sorted, one an id.
//
// Two live rows with one id are one call: neither is deleted, Out holds one record and Dup counts the second.
// deleted holds ids; only a true value deletes. The inputs are not changed; the same inputs, in any order, give the
// same plan.
func recPlanCall(live []recPlanLive, remote []recSetCall, deleted map[string]bool) recPlanT {
	byID := map[string][]recPlanLive{}
	for _, l := range live {
		byID[l.ID] = append(byID[l.ID], l)
	}
	rem := map[string]recSetCall{}
	for _, r := range remote {
		if _, seen := rem[r.ID]; !seen {
			rem[r.ID] = r
		}
	}
	var p recPlanT
	for id, ls := range byID {
		p.Dup += len(ls) - 1
		if deleted[id] {
			for _, l := range ls {
				p.Delete = append(p.Delete, l.H)
			}
			continue
		}
		rows := make([]recCallRow, len(ls))
		for i, l := range ls {
			rows[i] = l.Row
		}
		row := recSetFold(rows)
		if r, ok := rem[id]; ok {
			row.isNew = recPlanOr(row.isNew, r.Row.isNew)
			row.isRead = recPlanOr(row.isRead, r.Row.isRead)
			for _, l := range ls {
				if !recPlanFieldEq(l.Row.isNew, row.isNew) || !recPlanFieldEq(l.Row.isRead, row.isRead) {
					p.Flags = append(p.Flags, recPlanFlag{H: l.H, New: row.isNew, IsRead: row.isRead})
				}
			}
		}
		p.Out = append(p.Out, recSetCall{ID: id, Row: row})
	}
	for id, r := range rem {
		if _, held := byID[id]; held {
			continue
		}
		if deleted[id] {
			continue
		}
		p.Insert = append(p.Insert, r)
		p.Out = append(p.Out, r)
	}
	recSetSort(p.Insert)
	recSetSort(p.Out)
	sort.Strings(p.Delete)
	sort.Slice(p.Flags, func(i, j int) bool { return p.Flags[i].H < p.Flags[j].H })
	p.Ins, p.Del, p.Flg = len(p.Insert), len(p.Delete), len(p.Flags)
	return p
}
