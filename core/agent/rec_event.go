package main

// NWP-20261225-08 (slice 5 of docs/multi-device-convergence.md, §10 row 5; §5.3 B2, §8.1, §8.2, §8.3; answer 4 of the
// 2026-11-17 decision "two phones on one profile, the design questions (six answers), and N phones, not two"; D2 of
// "the profile roams beyond Nowhere phones, browser first"): THE CALENDAR'S BASE TABLE, and the size measurement D2
// asks for before `#rec`'s event record format is fixed. rec_sms.go is the template. Behind NOWHERE_CONVERGE, through
// recBaseRun: off reads nothing, resolves nothing, writes nothing and prints nothing.
//
// THE VERB: rec-base <store> <profile> <pass> event. recBaseRun checks the flag and the arguments and hands the kind
// event to recEventRun, with the rows of `nowhere_db_fix calendar-rows <copy of calendar.db>` on stdin
// (NWP-20261224-06's contract): one line an event of a LOCAL calendar, `e` and nineteen TAB-separated fields, then
// `end <n> <synced>` with n the event lines and synced the events of every other calendar (§8.3: counted, never
// printed):
//
//	e  uid2445  deleted  title  eventLocation  description  dtstart  dtend  duration  eventTimezone  eventEndTimezone
//	   allDay  rrule  rdate  exrule  exdate  availability  accessLevel  reminders  attendees
//	end <n> <synced>
//
// The text fields (uid2445, title, eventLocation, description, duration, eventTimezone, eventEndTimezone, rrule,
// rdate, exrule, exdate) are hex, `x` (empty) or `-` (NULL); the integers (deleted, dtstart, dtend, allDay,
// availability, accessLevel) decimal, `-` NULL, `?` a non-integer. reminders is `.` or `<minutes>:<method>` tokens
// (integers), attendees `.` or `<email>:<name>:<relationship>:<type>:<status>` tokens (two hex, three integers), each
// list sorted by bytes and joined by `,`. Any other shape, an unsorted list included, is a parse failure: no partial
// base. An EMPTY stdin is roamd's no-db, no-tool or copy path and reads `unread empty`, with no key resolved.
//
// IDENTITY (§8.1, C1's event half: UID_2445), under rec_base.go's mergeKey, every field framed with recFrame:
//
//	recEventID     = HMAC-SHA256(mergeKey, "event" | uid)[:16]          uid one `v` field of its decoded bytes, 1+ bytes
//	recEventDigest = HMAC-SHA256(mergeKey, "eventrec" | id | title .. accessLevel | R | A)[:16]
//
// The fifteen fields title through accessLevel are framed as the call rules read them (a text field's decoded bytes,
// an integer's decimal ASCII, `n` NULL, `q` non-integer); R and A are one `v` field each, holding the reminders and the
// attendees fields' bytes AS PRINTED. An edit, a reminder or an attendee moves the digest, never the id.
//
// NOT IN THE TABLE, each counted once, in this order: an event with no UID (`-` or `x`: nouid; the chooser mints it
// after this read, below), an event whose deleted is not exactly 0 (deleted), and an event whose id an earlier event already has (dup; the
// first is kept).
//
// THE BASE (B2, §5.3): recBaseFile(bare, pass, "event"), JSON {"v":1,"kind":"event","ids":{<id>: <digest>}}, as the
// call table. It is removed before the read, and any failure removes it again: no base means no merge.
//
// THE MEASUREMENT (§1, the #rec row):
//
//	rec base event: rows=<n> nouid=<n> deleted=<n> dup=<n> synced=<n> field_bytes=<n> table_bytes=<n>
//
// rows counts the events in the table. field_bytes is the payload a `#rec` event record would hold, over those
// events: the decoded bytes of the eleven text fields, the decimal lengths of the six integers, and the reminders and
// attendees fields' printed bytes. table_bytes is the written file's size. With an absolute NOWHERE_SIGNIN_SUMMARY the
// same counts go to the sign-in summary as `v=1 recbase kind=event ...` (signin_summary.go). A failure prints ONE line,
// `rec base event: unread <empty|parse|key|write>`.
//
// PRIVACY: no line holds a title, a UID, an address, an identity, a digest, a profile or a path. Counts and fixed words
// only.
//
// MINTING (NWP-20261228-09, rec_mint.go): with NOWHERE_CONVERGE=1 a table written here also writes the marker
// recBaseFile(bare, pass, "minte"), removed before the read like the table; the session chooser (RecMintApply) then
// gives each event of a LOCAL calendar without a UID one derived from its content (§8.1, "Minting as built"). A
// recurring event's exception (ORIGINAL_ID set) is not minted and stays nouid.
//
// NOT HERE (M2): the event record wiring, the merge-in plan and its calendar provider writes. The per-record verdict
// over this table's digests is built (rec_verdict.go recEventVerdict, NWP-20261226-04), and so is the `#rec` event
// record set v1 (rec_event_set.go, NWP-20261227-02: a decoded set's recEventSetDigests is recEventVerdict's remote
// map); the wiring and the notice's entry wait.

import (
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// recEventFields is the number of TAB-separated fields of an event line, the `e` included.
const recEventFields = 20

// recEventKinds is each event line field's rule, by index: e the kind letter, h the hex rule, i the integer rule, r the
// reminders list, a the attendees list.
const recEventKinds = "ehihhhiihhhihhhhiira"

// recEventRow is one event as the tool printed it: the uid and deleted, the fifteen fields title through accessLevel
// as read, and the two lists as printed.
type recEventRow struct {
	uid, deleted         recField
	fields               [15]recField
	reminders, attendees []byte
}

// recEventParseList checks a reminders or attendees field: `.`, or tokens of len(kinds) `:`-separated parts (h hex
// rule, i integer rule) joined by `,`, sorted by bytes. The caller keeps the field's bytes as printed.
func recEventParseList(s, kinds string) bool {
	if s == "." {
		return true
	}
	toks := strings.Split(s, ",")
	for i, tok := range toks {
		if i > 0 && toks[i-1] > tok {
			return false
		}
		parts := strings.Split(tok, ":")
		if len(parts) != len(kinds) {
			return false
		}
		for j, p := range parts {
			ok := false
			if kinds[j] == 'h' {
				_, ok = recParseNumber(p)
			} else {
				_, ok = recParseInt(p)
			}
			if !ok {
				return false
			}
		}
	}
	return true
}

// recEventParse parses the tool's output strictly: twenty fields an event line, then `end <n> <synced>` with n the
// event lines, and nothing after it. Any other shape is not a base.
func recEventParse(in []byte) ([]recEventRow, int64, bool) {
	s := strings.TrimSuffix(string(in), "\n")
	if s == "" {
		return nil, 0, false
	}
	lines := strings.Split(s, "\n")
	tail, ok := strings.CutPrefix(lines[len(lines)-1], "end ")
	if !ok {
		return nil, 0, false
	}
	n, sy, ok := strings.Cut(tail, " ")
	if !ok {
		return nil, 0, false
	}
	if x, rest, more := strings.Cut(sy, " "); more && recEndRestOK(rest) { // NWP-20261224-56: recEndRest reads it
		sy = x
	}
	for _, d := range []string{n, sy} {
		if d == "" || strings.Trim(d, "0123456789") != "" || len(d) > 9 {
			return nil, 0, false
		}
	}
	want, err := strconv.Atoi(n)
	if err != nil || want != len(lines)-1 {
		return nil, 0, false
	}
	synced, _ := strconv.ParseInt(sy, 10, 64) // at most nine digits, so it cannot fail
	rows := make([]recEventRow, 0, want)
	for _, l := range lines[:len(lines)-1] {
		f := strings.Split(l, "\t")
		if len(f) != recEventFields || f[0] != "e" {
			return nil, 0, false
		}
		var r recEventRow
		for i := 1; i < recEventFields; i++ {
			var v recField
			var okF bool
			switch recEventKinds[i] {
			case 'h':
				if v, okF = recParseNumber(f[i]); i == 1 && f[i] == "?" { // NWP-20261224-56: a recurring event's exception, never keyed
					v, okF = recField{class: 'q'}, true
				}
			case 'i':
				v, okF = recParseInt(f[i])
			case 'r':
				okF = recEventParseList(f[i], "ii")
				r.reminders = []byte(f[i])
			case 'a':
				okF = recEventParseList(f[i], "hhiii")
				r.attendees = []byte(f[i])
			}
			if !okF {
				return nil, 0, false
			}
			switch {
			case i == 1:
				r.uid = v
			case i == 2:
				r.deleted = v
			case i <= 17:
				r.fields[i-3] = v
			}
		}
		rows = append(rows, r)
	}
	return rows, synced, true
}

// recEventHasUID is whether the event has a UID to key on: a value of at least one byte.
func recEventHasUID(r recEventRow) bool { return r.uid.class == 'v' && len(r.uid.b) > 0 }

// recEventIsDeleted is whether the event is not live: deleted is anything but exactly 0.
func recEventIsDeleted(r recEventRow) bool {
	return r.deleted.class != 'v' || string(r.deleted.b) != "0"
}

// recEventID is an event's identity (§8.1): its UID_2445.
func recEventID(mk []byte, r recEventRow) []byte {
	return recSmsMac(mk, recFrame([]byte("event"), r.uid))
}

// recEventDigest is an event record's digest (§8.2): its identity, the fifteen fields title through accessLevel, and
// the reminders and attendees as printed.
func recEventDigest(mk, id []byte, r recEventRow) []byte {
	b := append([]byte("eventrec"), id...)
	for _, f := range r.fields {
		b = recFrame(b, f)
	}
	b = recFrame(b, recField{class: 'v', b: r.reminders})
	b = recFrame(b, recField{class: 'v', b: r.attendees})
	return recSmsMac(mk, b)
}

// recEventFieldBytes is an event's `#rec` payload: the decoded bytes of its text fields, the decimal lengths of its
// integers, and its reminders and attendees as printed.
func recEventFieldBytes(r recEventRow) int64 {
	n := len(r.uid.b) + len(r.deleted.b) + len(r.reminders) + len(r.attendees)
	for _, f := range r.fields {
		n += len(f.b)
	}
	return int64(n)
}

// recEventCounts are the events left out of the table, by reason.
type recEventCounts struct {
	nouid, deleted, dup int
}

// recEventBuildBase keys each live event with a UID by its identity. A repeated identity keeps the first event's
// digest. It returns the table, the events it holds, and the events it left out.
func recEventBuildBase(mk []byte, rows []recEventRow) (recBaseTable, []recEventRow, recEventCounts) {
	t := recBaseTable{V: 1, Kind: "event", IDs: make(map[string]string, len(rows))}
	var kept []recEventRow
	var c recEventCounts
	for _, r := range rows {
		if !recEventHasUID(r) {
			c.nouid++
			continue
		}
		if recEventIsDeleted(r) {
			c.deleted++
			continue
		}
		id := recEventID(mk, r)
		k := hex.EncodeToString(id)
		if _, seen := t.IDs[k]; seen {
			c.dup++
			continue
		}
		t.IDs[k] = hex.EncodeToString(recEventDigest(mk, id, r))
		kept = append(kept, r)
	}
	return t, kept, c
}

// recEventSummaryAppend appends the measurement line to NOWHERE_SIGNIN_SUMMARY. Every error is ignored: a diagnostic
// never fails a sign-in.
func recEventSummaryAppend(line string) {
	path := os.Getenv("NOWHERE_SIGNIN_SUMMARY")
	if path == "" || !filepath.IsAbs(path) {
		return
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
	if err != nil {
		return
	}
	_, _ = fmt.Fprintf(f, "v=1 recbase kind=event %s\n", line)
	_ = f.Close()
}

// recEventRun is the rec-base verb's event kind, after recBaseRun's flag and argument checks. It returns 0 when the
// table was written and 1 unread.
func recEventRun(base, bare, pass string, in io.Reader, out io.Writer) int {
	fe := recBaseFile(bare, pass, "event")
	os.Remove(fe) // no base until this read has passed: a failure below leaves none
	// NWP-20261228-09: no mint marker until this read has passed (rec_mint.go)
	recMintClear(bare, pass, "minte")
	unread := func(why string) int {
		os.Remove(fe)
		fmt.Fprintf(out, "rec base event: unread %s\n", why)
		return 1
	}
	b, err := io.ReadAll(io.LimitReader(in, recBaseMaxInput+1))
	if err != nil || len(b) > recBaseMaxInput {
		return unread("parse")
	}
	if len(b) == 0 { // roamd had no calendar.db, no tool or a failed copy (its own line names why); no key is resolved
		return unread("empty")
	}
	rows, synced, ok := recEventParse(b)
	if !ok {
		return unread("parse")
	}
	dk := recSmsResolve(base, bare, pass)
	if dk == nil {
		return unread("key")
	}
	t, kept, c := recEventBuildBase(mergeKey(dk), rows)
	if convergeWrite(fe, t) != nil {
		return unread("write")
	}
	st, err := os.Stat(fe)
	if err != nil {
		return unread("write")
	}
	var fb int64
	for _, r := range kept {
		fb += recEventFieldBytes(r)
	}
	l := fmt.Sprintf("rows=%d nouid=%d deleted=%d dup=%d synced=%d field_bytes=%d table_bytes=%d",
		len(kept), c.nouid, c.deleted, c.dup, synced, fb, st.Size())
	fmt.Fprintf(out, "rec base event: %s\n", l)
	recEventSummaryAppend(l)
	// NWP-20261229-02: the merge-in plan from `#rec`, NOWHERE_CONVERGE=1 only (rec_record_wire.go)
	recPlanSigninRecord(out, "event", bare, pass, mergeKey(dk), rows, t, fe)
	recMintMark(bare, pass, "minte") // NWP-20261228-09: NOWHERE_CONVERGE=1 only (rec_mint.go)
	return 0
}
