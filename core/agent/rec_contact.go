package main

// NWP-20261225-06 (slice 5 of docs/multi-device-convergence.md, §10 row 5; §5.3 B2, §8.1 C1, §8.2; D2 of the
// 2026-11-17 decision "the profile roams beyond Nowhere phones, browser first: ten answers to the roam-anywhere plan";
// answer 4 of the 2026-11-17 decision "two phones on one profile, the design questions (six answers), and N phones, not
// two"): THE CONTACTS BASE TABLE, and the size measurement D2 asks for before `#rec`'s contact record format is fixed.
// rec_sms.go is the template. Behind NOWHERE_CONVERGE, through recBaseRun: off reads nothing, resolves nothing, writes
// nothing and prints nothing.
//
// THE VERB: rec-base <store> <profile> <pass> contact. recBaseRun checks the flag and the arguments and hands the kind
// contact to recContactRun, with the rows of `nowhere_db_fix contacts-rows <copy of contacts2.db>` on stdin
// (NWP-20261224-05's contract, and NWP-20261227-03's d lines), one c line per LOCAL raw contact, each followed by its
// d lines, TAB-separated, then `end <n> <synced>`:
//
//	c  nid  version  deleted  rows  bytes          one local raw contact
//	d  mimetype  data1 ... data15                  one of its data rows (§8.2), sixteen fields after the tag
//	end <n> <synced>                                n the c lines, synced the synced-account raw contacts (§8.3)
//
// nid is lower-case hex, `x` (empty), `-` (no id row, or a NULL one) or `+` (more than one id row). version and deleted
// are calllog-rows' integers (decimal, `-` NULL, `?` a non-integer); rows and bytes are counts, decimal digits only.
// Each d field is lower-case hex, `x` (empty) or `-` (NULL). A raw contact's d lines come in byte order (the tool
// sorts them); the tool prints none for the private id row or a group-membership row, and a photo row's data14 as `-`.
// Any other shape is a parse failure: no partial base. So is a d line before any c line, a d line of another field
// count, a bad field or d lines out of byte order. An EMPTY stdin is roamd's no-db, no-tool or copy path and reads
// `unread empty`, with no key resolved.
//
// C1 (§8.1), under rec_base.go's mergeKey, the nid framed with recFrame as one `v` field of its decoded bytes:
//
//	recContactID = HMAC-SHA256(mergeKey, "contact" | nid)[:16]                         nid a value, 1+ bytes
//
// The digest (§8.2, NWP-20261227-03), over the contact's d lines, each of the sixteen fields framed with recFrame, in
// printed order:
//
//	recContactDigest = HMAC-SHA256(mergeKey, "contactrec" | id | d1.mimetype | d1.data1 ... d1.data15 | d2 ...)[:16]
//
// Two phones holding one contact print the same d lines, so they key the same digest. raw_contacts.version is not in
// it: that counter is this phone's provider's and does not compare with another phone's record.
//
// THE BASE (B2, §5.3; §8.2): recBaseFile(bare, pass, "contact"). ~~§8.2 "The base table holds id -> version", JSON
// {"v":1,"kind":"contact","ids":{<id>: <version as printed>}}. An edit moves the version, never the id.~~
// (SUPERSEDED IN PLACE, NWP-20261227-03: the JSON is {"v":2,"kind":"contact","ids":{<id>: <hex digest>}}, the value
// recContactDigest. An edit moves the digest, never the id. The version is still parsed and keys nothing.)
// The table is removed before the read, and any failure removes it again: no base means no merge.
//
// NOT IN THE TABLE, each row counted once, in this order: nid `-` or `x` (unminted: the chooser mints its id after
// this read, below), nid `+` (multi), deleted not `0` (deleted), an id an earlier row already has (dup; the first row
// is kept).
//
// THE MEASUREMENT (§1, the #rec row):
//
//	rec base contact: rows=<n> unminted=<n> multi=<n> deleted=<n> dup=<n> synced=<n> field_bytes=<n> table_bytes=<n>
//
// rows counts the c lines; synced is the end line's; field_bytes sums `bytes` over the rows the table holds;
// table_bytes is the written file's size. With an absolute NOWHERE_SIGNIN_SUMMARY the same counts go to the sign-in
// summary as `v=1 recbase kind=contact ...` (signin_summary.go). A failure prints ONE line,
// `rec base contact: unread <empty|parse|key|write>`.
//
// PRIVACY: no line holds a name, a number, an id, a version, a profile or a path. Counts and fixed words only.
//
// MINTING (NWP-20261228-09, rec_mint.go): with NOWHERE_CONVERGE=1 a table written here also writes the marker
// recBaseFile(bare, pass, "mintc"), removed before the read like the table. The login daemon's GET-REC-MINT reads it,
// and the session chooser (RecMintApply) then gives each local raw contact without an id row its Nowhere id, derived
// from the contact's content (§8.1, "Minting as built"). This sign-in's table is the pre-mint read; the next one holds
// the minted contacts.
//
// NOT HERE (M2): the `#rec` contact record wiring, the merge-in plan and its provider writes, and the contact deletion
// record. The `#rec` contact record format is built (rec_contact_set.go, NWP-20261228-08: pure, nothing calls it yet).

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// recContactRow is one `c` row as the tool printed it: the nid as printed, the version and deleted flag kept as
// printed, the size, and its d lines decoded, sixteen fields each, in printed order.
type recContactRow struct {
	nid, version, deleted string
	rows, bytes           int64
	data                  [][16]recField
}

// recContactCount reads a count field: one to eighteen decimal digits.
func recContactCount(s string) (int64, bool) {
	if s == "" || len(s) > 18 || strings.Trim(s, "0123456789") != "" {
		return 0, false
	}
	n, err := strconv.ParseInt(s, 10, 64)
	return n, err == nil
}

// recContactParseNid checks the nid field: `-`, `x`, `+`, or lower-case hex of at least one byte.
func recContactParseNid(s string) bool {
	switch s {
	case "-", "x", "+":
		return true
	}
	if s != strings.ToLower(s) {
		return false
	}
	f, ok := recParseNumber(s)
	return ok && f.class == 'v' && len(f.b) > 0
}

// recContactParseC reads one `c` line's six fields.
func recContactParseC(f []string) (recContactRow, bool) {
	if len(f) != 6 || f[0] != "c" || !recContactParseNid(f[1]) {
		return recContactRow{}, false
	}
	if _, ok := recParseInt(f[2]); !ok {
		return recContactRow{}, false
	}
	if _, ok := recParseInt(f[3]); !ok {
		return recContactRow{}, false
	}
	r := recContactRow{nid: f[1], version: f[2], deleted: f[3]}
	var ok bool
	if r.rows, ok = recContactCount(f[4]); !ok {
		return recContactRow{}, false
	}
	if r.bytes, ok = recContactCount(f[5]); !ok {
		return recContactRow{}, false
	}
	return r, true
}

// recContactParseD reads one `d` line's seventeen fields: the tag, then the mimetype and data1..data15, each lower-case
// hex, `x` (empty) or `-` (NULL).
func recContactParseD(f []string) ([16]recField, bool) {
	var d [16]recField
	if len(f) != 17 || f[0] != "d" {
		return d, false
	}
	for i, x := range f[1:] {
		if x != strings.ToLower(x) {
			return d, false
		}
		v, ok := recParseNumber(x)
		if !ok {
			return d, false
		}
		d[i] = v
	}
	return d, true
}

// recContactParse parses the tool's output strictly: six fields a `c` row, each followed by its d lines in byte order,
// then `end <n> <synced>` with n the c lines, and nothing after it. Any other shape is not a base. It returns the rows
// and the synced count.
func recContactParse(in []byte) ([]recContactRow, int64, bool) {
	s := strings.TrimSuffix(string(in), "\n")
	if s == "" {
		return nil, 0, false
	}
	lines := strings.Split(s, "\n")
	e := strings.Split(lines[len(lines)-1], " ")
	if len(e) == 4 && recEndRestOK(e[3]) { // NWP-20261224-56: recEndRest reads it
		e = e[:3]
	}
	if len(e) != 3 || e[0] != "end" {
		return nil, 0, false
	}
	want, ok := recContactCount(e[1])
	synced, sok := recContactCount(e[2])
	if !sok {
		return nil, 0, false
	}
	rows := make([]recContactRow, 0, len(lines)-1)
	prev := "" // the contact's last d line, for the byte order
	for _, l := range lines[:len(lines)-1] {
		f := strings.Split(l, "\t")
		switch f[0] {
		case "c":
			r, cok := recContactParseC(f)
			if !cok {
				return nil, 0, false
			}
			rows = append(rows, r)
			prev = ""
		case "d":
			if len(rows) == 0 { // a d line before any c line belongs to no contact
				return nil, 0, false
			}
			d, dok := recContactParseD(f)
			if !dok || l < prev {
				return nil, 0, false
			}
			rows[len(rows)-1].data = append(rows[len(rows)-1].data, d)
			prev = l
		default:
			return nil, 0, false
		}
	}
	if !ok || want != int64(len(rows)) {
		return nil, 0, false
	}
	return rows, synced, true
}

// recContactID is a contact's C1 identity: its Nowhere id, one `v` field of the decoded bytes. The caller passes a nid
// of at least one byte.
func recContactID(mk []byte, nid []byte) []byte {
	m := hmac.New(sha256.New, mk)
	m.Write(recFrame([]byte("contact"), recField{class: 'v', b: nid}))
	return m.Sum(nil)[:16]
}

// recContactDigest is a contact record's digest (§8.2, NWP-20261227-03): its identity and its d lines, each line's
// sixteen fields framed in printed order. The version is not in it.
func recContactDigest(mk, id []byte, r recContactRow) []byte {
	b := append([]byte("contactrec"), id...)
	for _, d := range r.data {
		for _, f := range d {
			b = recFrame(b, f)
		}
	}
	return recSmsMac(mk, b)
}

// recContactCounts is what the base left out, and the payload of what it kept.
type recContactCounts struct {
	unminted, multi, deleted, dup int
	fieldBytes                    int64
}

// recContactBuildBase keys each local raw contact that has one Nowhere id and is not deleted by that id, its value the
// hex of recContactDigest. Every other row is counted, once, in the order unminted, multi, deleted, dup.
func recContactBuildBase(mk []byte, rows []recContactRow) (recBaseTable, recContactCounts) {
	t := recBaseTable{V: 2, Kind: "contact", IDs: make(map[string]string, len(rows))}
	var c recContactCounts
	for _, r := range rows {
		switch {
		case r.nid == "-" || r.nid == "x":
			c.unminted++
			continue
		case r.nid == "+":
			c.multi++
			continue
		case r.deleted != "0":
			c.deleted++
			continue
		}
		nid, err := hex.DecodeString(r.nid)
		if err != nil || len(nid) == 0 { // recContactParse refuses both; kept out all the same
			c.unminted++
			continue
		}
		id := recContactID(mk, nid)
		k := hex.EncodeToString(id)
		if _, seen := t.IDs[k]; seen {
			c.dup++
			continue
		}
		t.IDs[k] = hex.EncodeToString(recContactDigest(mk, id, r))
		c.fieldBytes += r.bytes
	}
	return t, c
}

// recContactSummaryAppend appends the measurement line to NOWHERE_SIGNIN_SUMMARY. Every error is ignored: a diagnostic
// never fails a sign-in.
func recContactSummaryAppend(line string) {
	path := os.Getenv("NOWHERE_SIGNIN_SUMMARY")
	if path == "" || !filepath.IsAbs(path) {
		return
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
	if err != nil {
		return
	}
	_, _ = fmt.Fprintf(f, "v=1 recbase kind=contact %s\n", line)
	_ = f.Close()
}

// recContactRun is the rec-base verb's contact kind, after recBaseRun's flag and argument checks. It returns 0 when
// the table was written and 1 unread.
func recContactRun(base, bare, pass string, in io.Reader, out io.Writer) int {
	f := recBaseFile(bare, pass, "contact")
	os.Remove(f) // no base until this read has passed: a failure below leaves none
	// NWP-20261228-09: no mint marker until this read has passed (rec_mint.go)
	recMintClear(bare, pass, "mintc")
	unread := func(why string) int {
		os.Remove(f)
		fmt.Fprintf(out, "rec base contact: unread %s\n", why)
		return 1
	}
	b, err := io.ReadAll(io.LimitReader(in, recBaseMaxInput+1))
	if err != nil || len(b) > recBaseMaxInput {
		return unread("parse")
	}
	if len(b) == 0 { // roamd had no contacts2.db, no tool or a failed copy (its own line names why); no key is resolved
		return unread("empty")
	}
	rows, synced, ok := recContactParse(b)
	if !ok {
		return unread("parse")
	}
	dk := recSmsResolve(base, bare, pass) // a panic reads as no key, and its value is not printed
	if dk == nil {
		return unread("key")
	}
	t, c := recContactBuildBase(mergeKey(dk), rows)
	if convergeWrite(f, t) != nil {
		return unread("write")
	}
	st, err := os.Stat(f)
	if err != nil {
		return unread("write")
	}
	l := fmt.Sprintf("rows=%d unminted=%d multi=%d deleted=%d dup=%d synced=%d field_bytes=%d table_bytes=%d",
		len(rows), c.unminted, c.multi, c.deleted, c.dup, synced, c.fieldBytes, st.Size())
	fmt.Fprintf(out, "rec base contact: %s\n", l)
	recContactSummaryAppend(l)
	// NWP-20261229-02: the merge-in plan from `#rec`, NOWHERE_CONVERGE=1 only (rec_record_wire.go)
	recPlanSigninRecord(out, "contact", bare, pass, mergeKey(dk), rows, t, f)
	recMintMark(bare, pass, "mintc") // NWP-20261228-09: NOWHERE_CONVERGE=1 only (rec_mint.go)
	return 0
}
