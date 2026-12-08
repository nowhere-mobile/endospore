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
// (NWP-20261224-05's contract), one line per LOCAL raw contact, TAB-separated, then `end <n> <synced>`:
//
//	c  nid  version  deleted  rows  bytes          one local raw contact
//	end <n> <synced>                                n the c lines, synced the synced-account raw contacts (§8.3)
//
// nid is lower-case hex, `x` (empty), `-` (no id row, or a NULL one) or `+` (more than one id row). version and deleted
// are calllog-rows' integers (decimal, `-` NULL, `?` a non-integer); rows and bytes are counts, decimal digits only.
// Any other shape is a parse failure: no partial base. An EMPTY stdin is roamd's no-db, no-tool or copy path and reads
// `unread empty`, with no key resolved.
//
// C1 (§8.1), under rec_base.go's mergeKey, the nid framed with recFrame as one `v` field of its decoded bytes:
//
//	recContactID = HMAC-SHA256(mergeKey, "contact" | nid)[:16]                         nid a value, 1+ bytes
//
// THE BASE (B2, §5.3; §8.2 "The base table holds id -> version"): recBaseFile(bare, pass, "contact"), JSON
// {"v":1,"kind":"contact","ids":{<id>: <version as printed>}}. An edit moves the version, never the id. The table is
// removed before the read, and any failure removes it again: no base means no merge.
//
// NOT IN THE TABLE, each row counted once, in this order: nid `-` or `x` (unminted: no id is minted before M2), nid
// `+` (multi), deleted not `0` (deleted), an id an earlier row already has (dup; the first row is kept).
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
// NOT HERE (M2): minting the Nowhere id, any write to the contacts provider, the `#rec` contact record format, the
// merge-in plan and the contact deletion record.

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
// printed, the size.
type recContactRow struct {
	nid, version, deleted string
	rows, bytes           int64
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

// recContactParse parses the tool's output strictly: six fields a `c` row, then `end <n> <synced>` with n the row
// lines, and nothing after it. Any other shape is not a base. It returns the rows and the synced count.
func recContactParse(in []byte) ([]recContactRow, int64, bool) {
	s := strings.TrimSuffix(string(in), "\n")
	if s == "" {
		return nil, 0, false
	}
	lines := strings.Split(s, "\n")
	e := strings.Split(lines[len(lines)-1], " ")
	if len(e) != 3 || e[0] != "end" {
		return nil, 0, false
	}
	want, ok := recContactCount(e[1])
	if !ok || want != int64(len(lines)-1) {
		return nil, 0, false
	}
	synced, ok := recContactCount(e[2])
	if !ok {
		return nil, 0, false
	}
	rows := make([]recContactRow, 0, len(lines)-1)
	for _, l := range lines[:len(lines)-1] {
		f := strings.Split(l, "\t")
		if len(f) != 6 || f[0] != "c" || !recContactParseNid(f[1]) {
			return nil, 0, false
		}
		if _, ok := recParseInt(f[2]); !ok {
			return nil, 0, false
		}
		if _, ok := recParseInt(f[3]); !ok {
			return nil, 0, false
		}
		r := recContactRow{nid: f[1], version: f[2], deleted: f[3]}
		if r.rows, ok = recContactCount(f[4]); !ok {
			return nil, 0, false
		}
		if r.bytes, ok = recContactCount(f[5]); !ok {
			return nil, 0, false
		}
		rows = append(rows, r)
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

// recContactCounts is what the base left out, and the payload of what it kept.
type recContactCounts struct {
	unminted, multi, deleted, dup int
	fieldBytes                    int64
}

// recContactBuildBase keys each local raw contact that has one Nowhere id and is not deleted by that id, its value the
// version as printed. Every other row is counted, once, in the order unminted, multi, deleted, dup.
func recContactBuildBase(mk []byte, rows []recContactRow) (recBaseTable, recContactCounts) {
	t := recBaseTable{V: 1, Kind: "contact", IDs: make(map[string]string, len(rows))}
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
		k := hex.EncodeToString(recContactID(mk, nid))
		if _, seen := t.IDs[k]; seen {
			c.dup++
			continue
		}
		t.IDs[k] = r.version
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
	return 0
}
