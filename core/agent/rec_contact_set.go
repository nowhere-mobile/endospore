package main

// NWP-20261228-08 (slice 5 of docs/multi-device-convergence.md, §10 row 5; §8 "#rec contact record v1"; answer 4 of
// the 2026-11-17 decision "two phones on one profile, the design questions (six answers), and N phones, not two"; D2 of
// the 2026-11-17 decision "the profile roams beyond Nowhere phones, browser first: ten answers to the roam-anywhere
// plan"): THE `#rec` CONTACT RECORD SET, v1, the counterpart of the event set (rec_event_set.go). Pure functions:
// nothing calls them yet, nothing here logs, reads or writes a file, and nothing runs at sign-in or at a seal, on any
// ring. The later slices call them behind NOWHERE_CONVERGE, as the built halves are.
//
// THE FORMAT, binary as the call and event sets are:
//
//	"NRC" | uvarint version (recContactSetVersion, 1) | 'k' | uvarint count | count records, sorted by id ascending
//	record = the 16-byte recContactID | nid | uvarint d-row count | each d row's sixteen fields
//
// nid is one `v` field of the Nowhere id's decoded bytes, as recContactID frames it. A d row is the mimetype and
// data1 .. data15, each framed as recContactDigest frames it (class byte `n` or `v`, uvarint length, bytes), and the
// rows come in byte order, repeats kept, as contacts-rows prints them (rec_contact.go). So a decoded record re-derives
// its id from its nid, and its digest from its rows. raw_contacts.version, deleted, rows and bytes are not in a
// record: the version is this phone's provider counter, a record is never of a deleted contact, and the two counts
// are this phone's measurement. A starred-only change is not in the digest either (§12, lynx 2026120802: the version
// does not move on it, and the digest is over the data rows), so it is not in a record. A re-measure that moves the
// layout bumps recContactSetVersion; an older reader refuses a newer version rather than misreading it.
//
// recContactSetFromRows keeps the rows recContactBuildBase keys, and no other: a minted nid, one id row, not deleted,
// and the first row of an id. recContactSetDigests maps each record's id to hex(recContactDigest): the `remote` map
// recContactVerdict takes, so a decoded set feeds the per-record verdict directly.
//
// NOT HERE (later slices): minting the Nowhere id, the contact and event wiring (the `#rec` head, the base advance),
// any write to the contacts provider and the record notice's wiring.

import (
	"bytes"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"sort"
	"strings"
)

const (
	recContactSetVersion = 1
	recContactSetKind    = 'k'
	// recContactSetMinRecord is the fewest bytes a record can take: its 16-byte id, a one-byte nid (class, length 1,
	// the byte) and a d-row count of 0.
	recContactSetMinRecord = 16 + 3 + 1
	// recContactSetMinRow is the fewest bytes a d row can take: sixteen empty fields (class, length 0).
	recContactSetMinRow = 16 * 2
	// The two mimetypes contacts-rows never prints a d line for (rec_contact.go): a record holding one is refused.
	recContactMimeID    = "vnd.android.cursor.item/vnd.nowhere.id"
	recContactMimeGroup = "vnd.android.cursor.item/group_membership"
)

// Each refusal of recContactSetDecode has its own error. None holds a byte of the input.
var (
	errRecContactSetMagic    = errors.New("rec contact set: bad magic")
	errRecContactSetVersion  = errors.New("rec contact set: unsupported version")
	errRecContactSetKind     = errors.New("rec contact set: not a contact set")
	errRecContactSetCount    = errors.New("rec contact set: bad record or row count")
	errRecContactSetClass    = errors.New("rec contact set: bad field class")
	errRecContactSetLength   = errors.New("rec contact set: field past the end")
	errRecContactSetOrder    = errors.New("rec contact set: ids unsorted or repeated")
	errRecContactSetNoNid    = errors.New("rec contact set: a record with an empty nid")
	errRecContactSetRowOrder = errors.New("rec contact set: data rows out of byte order")
	errRecContactSetMime     = errors.New("rec contact set: a data row of a mimetype never carried")
	errRecContactSetTrailing = errors.New("rec contact set: trailing bytes")
	errRecContactSetIdentity = errors.New("rec contact set: id does not match the record")
)

// recSetContact is one `#rec` contact record: its identity (32 lowercase hex, hex(recContactID)) and its row. A
// decoded row holds the nid as lower-case hex, deleted "0" and its d rows; version, rows and bytes are not in a
// record and stay empty.
type recSetContact struct {
	ID  string
	Row recContactRow
}

// recContactSetFromRows is the set of rows as recContactBuildBase keys them: a row it leaves out (unminted, multi,
// deleted, a nid that does not decode, a later row of an id) is left out here, in the same order. The set is sorted by
// id; the rows themselves are not copied or changed.
func recContactSetFromRows(mk []byte, rows []recContactRow) []recSetContact {
	seen := make(map[string]bool, len(rows))
	out := make([]recSetContact, 0, len(rows))
	for _, r := range rows {
		if r.nid == "-" || r.nid == "x" || r.nid == "+" || r.deleted != "0" {
			continue
		}
		nid, err := hex.DecodeString(r.nid)
		if err != nil || len(nid) == 0 {
			continue
		}
		k := hex.EncodeToString(recContactID(mk, nid))
		if seen[k] {
			continue
		}
		seen[k] = true
		out = append(out, recSetContact{ID: k, Row: r})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out
}

// recContactSetFrame is a row framed: the nid, the d-row count and each d row's sixteen fields, what a record holds
// after its id. A nid that is not hex is a programming error, as an id that is not 32 hex characters is, and panics.
func recContactSetFrame(r recContactRow) []byte {
	nid, err := hex.DecodeString(r.nid)
	if err != nil {
		panic("rec contact set: a record nid is not hex")
	}
	b := recFrame(nil, recField{class: 'v', b: nid})
	b = binary.AppendUvarint(b, uint64(len(r.data)))
	for _, d := range r.data {
		for _, f := range d {
			b = recFrame(b, f)
		}
	}
	return b
}

// recContactSetEncode encodes a set, sorted by id; the caller's slice keeps its order. The records come from
// recContactSetFromRows or recContactSetDecode, one an id, each row's d rows in printed order: an id that is not 32 hex
// characters is a programming error, as recSetEncode's is, and panics.
func recContactSetEncode(recs []recSetContact) []byte {
	s := append([]recSetContact(nil), recs...)
	sort.Slice(s, func(i, j int) bool { return s[i].ID < s[j].ID })
	b := []byte(recSetMagic)
	b = binary.AppendUvarint(b, recContactSetVersion)
	b = append(b, recContactSetKind)
	b = binary.AppendUvarint(b, uint64(len(s)))
	for _, r := range s {
		id, err := hex.DecodeString(r.ID)
		if err != nil || len(id) != 16 {
			panic("rec contact set: a record id is not 32 hex characters")
		}
		b = append(b, id...)
		b = append(b, recContactSetFrame(r.Row)...)
	}
	return b
}

// recContactSetField reads one framed field as rec_call.go's recSetField does, with this format's errors, and takes
// only what contacts-rows prints: a `v` value, or an `n` NULL with no bytes.
func recContactSetField(b []byte) (recField, []byte, error) {
	f, rest, err := recSetField(b)
	switch {
	case errors.Is(err, errRecSetClass):
		return recField{}, nil, errRecContactSetClass
	case err != nil:
		return recField{}, nil, errRecContactSetLength
	}
	if f.class == 'q' || (f.class == 'n' && len(f.b) != 0) {
		return recField{}, nil, errRecContactSetClass
	}
	return f, rest, nil
}

// recContactSetLine is a d row as contacts-rows prints it: the tag, then each field TAB-separated, `-` NULL, `x` empty
// or lower-case hex. Its byte order is the tool's (strcmp) and recContactParse's.
func recContactSetLine(d [16]recField) string {
	var sb strings.Builder
	sb.WriteString("d")
	for _, f := range d {
		sb.WriteByte('\t')
		switch {
		case f.class == 'n':
			sb.WriteString("-")
		case len(f.b) == 0:
			sb.WriteString("x")
		default:
			sb.WriteString(hex.EncodeToString(f.b))
		}
	}
	return sb.String()
}

// recContactSetMimeRefused reports whether a d row's mimetype is one contacts-rows never prints.
func recContactSetMimeRefused(f recField) bool {
	if f.class != 'v' {
		return false
	}
	m := string(f.b)
	return m == recContactMimeID || m == recContactMimeGroup
}

// recContactSetDecode decodes a `#rec` contact set under the profile's merge key. It refuses, each with its own error,
// a bad magic, another version, another kind (a call, event or text set), a record or d-row count the bytes cannot hold
// (checked before anything is allocated), a field class other than `v` (the nid) or `n`/`v` (a d field; an `n` with
// bytes too), a length past the end, ids unsorted or repeated, an empty nid, d rows out of byte order (equal rows are
// kept, as the tool prints them), a d row of the private id or group-membership mimetype, trailing bytes, and a record
// whose id is not the one its nid derives.
func recContactSetDecode(mk, b []byte) ([]recSetContact, error) {
	if len(b) < len(recSetMagic) || string(b[:len(recSetMagic)]) != recSetMagic {
		return nil, errRecContactSetMagic
	}
	b = b[len(recSetMagic):]
	v, n := binary.Uvarint(b)
	if n <= 0 || v != recContactSetVersion {
		return nil, errRecContactSetVersion
	}
	b = b[n:]
	if len(b) == 0 || b[0] != recContactSetKind {
		return nil, errRecContactSetKind
	}
	b = b[1:]
	cnt, n := binary.Uvarint(b)
	if n <= 0 {
		return nil, errRecContactSetCount
	}
	b = b[n:]
	room := uint64(len(b) / recContactSetMinRecord)
	if cnt > room {
		return nil, errRecContactSetCount
	}
	out := make([]recSetContact, 0, min(cnt, room))
	var prev []byte
	for i := uint64(0); i < cnt; i++ {
		if len(b) < 16 {
			return nil, errRecContactSetLength
		}
		id := b[:16]
		b = b[16:]
		nf, rest, err := recContactSetField(b)
		if err != nil {
			return nil, err
		}
		b = rest
		if nf.class != 'v' {
			return nil, errRecContactSetClass
		}
		if len(nf.b) == 0 {
			return nil, errRecContactSetNoNid
		}
		rc, n := binary.Uvarint(b)
		if n <= 0 {
			return nil, errRecContactSetCount
		}
		b = b[n:]
		if rc > uint64(len(b)/recContactSetMinRow) {
			return nil, errRecContactSetCount
		}
		row := recContactRow{nid: hex.EncodeToString(nf.b), deleted: "0"}
		if rc > 0 {
			row.data = make([][16]recField, 0, rc)
		}
		last := ""
		for j := uint64(0); j < rc; j++ {
			var d [16]recField
			for k := range d {
				if d[k], b, err = recContactSetField(b); err != nil {
					return nil, err
				}
			}
			if recContactSetMimeRefused(d[0]) {
				return nil, errRecContactSetMime
			}
			l := recContactSetLine(d)
			if l < last {
				return nil, errRecContactSetRowOrder
			}
			last = l
			row.data = append(row.data, d)
		}
		if prev != nil && bytes.Compare(prev, id) >= 0 {
			return nil, errRecContactSetOrder
		}
		prev = id
		if !bytes.Equal(recContactID(mk, nf.b), id) {
			return nil, errRecContactSetIdentity
		}
		out = append(out, recSetContact{ID: hex.EncodeToString(id), Row: row})
	}
	if len(b) != 0 {
		return nil, errRecContactSetTrailing
	}
	return out, nil
}

// recContactSetDigests maps each record's id to hex(recContactDigest), the value a contact base table holds for it:
// the `remote` argument of recContactVerdict. The set is one recContactSetDecode or recContactSetFromRows returned;
// an id that is not 32 hex characters is a programming error and panics, as in recContactSetEncode.
func recContactSetDigests(mk []byte, set []recSetContact) map[string]string {
	out := make(map[string]string, len(set))
	for _, r := range set {
		id, err := hex.DecodeString(r.ID)
		if err != nil || len(id) != 16 {
			panic("rec contact set: a record id is not 32 hex characters")
		}
		out[r.ID] = hex.EncodeToString(recContactDigest(mk, id, r.Row))
	}
	return out
}
