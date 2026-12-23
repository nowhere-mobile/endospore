package main

// NWP-20261224-02 (slice 4 of docs/multi-device-convergence.md, §10 row 4; §5.3 B2, §6.3 K2; D2 of the 2026-11-17
// decision "the profile roams beyond Nowhere phones, browser first: ten answers to the roam-anywhere plan"): THE SMS
// AND MMS IDENTITIES AND BASE TABLES, and the size measurement D2 asks for before `#rec`'s text record format is
// fixed. Slice 3's call half (rec_base.go) is the template. Behind NOWHERE_CONVERGE, through recBaseRun: off reads
// nothing, resolves nothing, writes nothing and prints nothing.
//
// THE VERB: rec-base <store> <profile> <pass> sms. recBaseRun checks the flag and the arguments and hands the kind sms
// to recSmsRun, with the rows of `nowhere_db_fix sms-rows <copy of mmssms.db>` on stdin (CV4a's contract), one line
// a row, TAB-separated, then `end <n>` with n the row lines:
//
//	s  type  address  date  date_sent  body  read  seen  locked                         one `sms` row
//	m  m_id  msg_box  date  date_sent  read  seen  locked  addrs  texts  media          one `pdu` row
//	end <n>
//
// address, body and m_id are hex, `x` (empty) or `-` (NULL); the integers are decimal, `-` NULL, `?` a non-integer,
// as calllog-rows prints them. addrs is `.` (no addr row) or the sorted `<type>:<hex|x|->` tokens joined by `,`;
// texts is `.` (no text part) or the text parts, each hex, `x` or `-`, joined by `,` in part order; media is the
// count of the message's other parts (decimal). Any other shape is a parse failure: no partial base. An EMPTY stdin
// is roamd's no-db or no-tool path and reads `unread empty`, with no key resolved.
//
// K2 (§6.3), under rec_base.go's mergeKey, every field framed with recFrame (class byte, uvarint length, bytes):
//
//	recSmsID = HMAC-SHA256(mergeKey, "sms" | type | address | date | date_sent | body)[:16]
//	recMmsID = HMAC-SHA256(mergeKey, "mms" | m_id | msg_box)[:16]                          m_id a value, 1+ bytes
//	recMmsID = HMAC-SHA256(mergeKey, "mms" | msg_box | date | date_sent | A | X)[:16]       m_id NULL or empty
//
// A is one `v` field holding the addrs field's bytes AS PRINTED (`.` included; CV4a sorts the tokens), X one `v` field
// holding SHA-256 over the concatenation of recFrame of each text part in order (no part: SHA-256 of zero bytes).
// The digests, HMAC("smsrec" | id | read | seen | locked)[:16] and HMAC("mmsrec" | id | read | seen | locked)[:16]:
// the flags a phone may change move the digest, never the id.
//
// THE BASE (B2, §5.3): two tables, recBaseFile(bare, pass, "sms") and recBaseFile(bare, pass, "mms"), each JSON
// {"v":1,"kind":<sms|mms>,"ids":{<id>: <digest>}}, as the call table. BOTH are removed before the read, and any failure
// removes both again: a read, key or write that fails leaves neither, and no base means no merge.
//
// THE MEASUREMENT (§1, the #rec row):
//
//	rec base sms: rows=<n> dup=<n> field_bytes=<n> table_bytes=<n>
//	rec base mms: rows=<n> dup=<n> field_bytes=<n> media=<n> table_bytes=<n> media_msgs=<n> part_files=<n|?>
//	              part_bytes=<bucket|?> part_max=<bucket|?>
//
// rows counts the input rows of the kind, duplicates included. field_bytes is the payload a `#rec` record would hold:
// for an SMS its address and body bytes and the decimal lengths of its six integers; for an MMS its m_id bytes, the
// decimal lengths of its six integers, the addrs field's printed bytes and the decoded text parts' bytes. media sums
// the media counts; table_bytes is the written file's size. With an absolute NOWHERE_SIGNIN_SUMMARY the same counts go
// to the sign-in summary as `v=1 recbase kind=sms ...` and `v=1 recbase kind=mms ...` (signin_summary.go). A failure
// prints ONE line, `rec base sms: unread <empty|parse|key|write>`.
//
// THE PART-BYTES MEASUREMENT (NWP-20270103-01; docs/multi-device-convergence.md: a `#rec` text record v2 that carries
// part files is sized on it). media_msgs counts the MMS rows whose media count is above 0 (the ones v1 holds out,
// rec_text_set.go). part_files, part_bytes and part_max come from roamd's NOWHERE_MMS_PARTS, one bounded stat of the
// provider's app_parts dir (rec_base_sms): `none` (no dir) reads 0 0 0; `<files> <total> <largest>` reads the count
// as is and the two sizes as recMmsBytesBucket's words; anything else (roamd's `unread`, an empty or unset value)
// reads `?` for all three, and the raw value is never printed. The tail goes AFTER table_bytes, so a reader of the
// leading fields is unaffected. The files are the whole profile's parts, not only the media MMS rows read here.
//
// PRIVACY: no line holds a number, a body, an identity, a digest, a profile or a path. Counts and fixed words only.
//
// BUILT SINCE (NWP-20261226-03, pure functions nothing calls yet): the merge-in plans over decoded records
// (rec_text_plan.go) and the deletion record's sms and mms kinds (rec_del.go).
//
// BUILT SINCE (NWP-20261227-01, pure functions nothing calls yet): the `#rec` text record sets v1 (rec_text_set.go),
// sized on husky 0.5.63's measurement of these counts (sms rows=6 table_bytes=448, mms rows=1).
//
// BUILT SINCE (NWP-20261228-04, behind NOWHERE_CONVERGE=1): the texts' sign-in plans. After both tables are written,
// recSmsRun calls rec_text_wire.go's recPlanSigninText, which plans SMS and MMS from the restored `#rec` sets, trims the
// remote deletion ids from these two tables and writes the plans GET-REC-TEXT-PLAN serves.
//
// NOT HERE: the text save (rec-save sms and mms), the chooser applying a plan, MMS part files (a v2 of the text
// record, after a part-bytes measurement), and TelIngest's lookup by this identity (CV4c).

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

// recSmsRow is one `sms` row as the tool printed it.
type recSmsRow struct {
	typ, address, date, dateSent, body, read, seen, locked recField
}

// recMmsRow is one `pdu` row as the tool printed it: addrs as printed, the text parts decoded, the media count.
type recMmsRow struct {
	mID, msgBox, date, dateSent, read, seen, locked recField
	addrs                                           []byte
	texts                                           []recField
	media                                           int64
}

// recMmsParseAddrs checks the addrs field: `.`, or `<type>:<hex|x|->` tokens joined by `,`. The caller keeps the
// field's bytes as printed.
func recMmsParseAddrs(s string) bool {
	if s == "." {
		return true
	}
	for _, tok := range strings.Split(s, ",") {
		typ, val, ok := strings.Cut(tok, ":")
		if !ok {
			return false
		}
		if _, ok := recParseInt(typ); !ok {
			return false
		}
		if _, ok := recParseNumber(val); !ok {
			return false
		}
	}
	return true
}

// recMmsParseTexts reads the texts field: `.` (no part), or the parts, each hex, `x` or `-`, joined by `,`.
func recMmsParseTexts(s string) ([]recField, bool) {
	if s == "." {
		return []recField{}, true
	}
	toks := strings.Split(s, ",")
	out := make([]recField, 0, len(toks))
	for _, tok := range toks {
		f, ok := recParseNumber(tok)
		if !ok {
			return nil, false
		}
		out = append(out, f)
	}
	return out, true
}

// recSmsParse parses the tool's output strictly: nine fields an `s` row, eleven an `m` row, then `end <n>` with n the
// row lines, and nothing after it. Any other shape is not a base.
func recSmsParse(in []byte) ([]recSmsRow, []recMmsRow, bool) {
	s := strings.TrimSuffix(string(in), "\n")
	if s == "" {
		return nil, nil, false
	}
	lines := strings.Split(s, "\n")
	n, ok := strings.CutPrefix(lines[len(lines)-1], "end ")
	if !ok || n == "" || strings.Trim(n, "0123456789") != "" || len(n) > 9 {
		return nil, nil, false
	}
	want, err := strconv.Atoi(n)
	if err != nil || want != len(lines)-1 {
		return nil, nil, false
	}
	var sms []recSmsRow
	var mms []recMmsRow
	for _, l := range lines[:len(lines)-1] {
		f := strings.Split(l, "\t")
		switch {
		case f[0] == "s" && len(f) == 9:
			var r recSmsRow
			var okF bool
			if r.address, okF = recParseNumber(f[2]); !okF {
				return nil, nil, false
			}
			if r.body, okF = recParseNumber(f[5]); !okF {
				return nil, nil, false
			}
			for _, p := range []struct {
				dst *recField
				i   int
			}{{&r.typ, 1}, {&r.date, 3}, {&r.dateSent, 4}, {&r.read, 6}, {&r.seen, 7}, {&r.locked, 8}} {
				if *p.dst, okF = recParseInt(f[p.i]); !okF {
					return nil, nil, false
				}
			}
			sms = append(sms, r)
		case f[0] == "m" && len(f) == 11:
			var r recMmsRow
			var okF bool
			if r.mID, okF = recParseNumber(f[1]); !okF {
				return nil, nil, false
			}
			for i, p := range []*recField{&r.msgBox, &r.date, &r.dateSent, &r.read, &r.seen, &r.locked} {
				if *p, okF = recParseInt(f[i+2]); !okF {
					return nil, nil, false
				}
			}
			if !recMmsParseAddrs(f[8]) {
				return nil, nil, false
			}
			r.addrs = []byte(f[8])
			if r.texts, okF = recMmsParseTexts(f[9]); !okF {
				return nil, nil, false
			}
			m := f[10]
			if m == "" || len(m) > 9 || strings.Trim(m, "0123456789") != "" {
				return nil, nil, false
			}
			r.media, _ = strconv.ParseInt(m, 10, 64) // at most nine digits, so it cannot fail
			mms = append(mms, r)
		default:
			return nil, nil, false
		}
	}
	return sms, mms, true
}

// recSmsMac is HMAC-SHA256 under the merge key, the first 16 bytes.
func recSmsMac(mk, b []byte) []byte {
	m := hmac.New(sha256.New, mk)
	m.Write(b)
	return m.Sum(nil)[:16]
}

// recSmsID is an SMS's K2 identity: the fields no phone changes.
func recSmsID(mk []byte, r recSmsRow) []byte {
	b := []byte("sms")
	for _, f := range []recField{r.typ, r.address, r.date, r.dateSent, r.body} {
		b = recFrame(b, f)
	}
	return recSmsMac(mk, b)
}

// recMmsHasID is whether the MMSC's Message-ID is there to key on: a value of at least one byte.
func recMmsHasID(r recMmsRow) bool { return r.mID.class == 'v' && len(r.mID.b) > 0 }

// recMmsID is an MMS's K2 identity: m_id and msg_box when m_id is set, else msg_box, the dates, the addrs field as
// printed (A) and a hash of the framed text parts (X).
func recMmsID(mk []byte, r recMmsRow) []byte {
	b := []byte("mms")
	if recMmsHasID(r) {
		for _, f := range []recField{r.mID, r.msgBox} {
			b = recFrame(b, f)
		}
		return recSmsMac(mk, b)
	}
	var tx []byte
	for _, f := range r.texts {
		tx = recFrame(tx, f)
	}
	x := sha256.Sum256(tx)
	for _, f := range []recField{r.msgBox, r.date, r.dateSent, {class: 'v', b: r.addrs}, {class: 'v', b: x[:]}} {
		b = recFrame(b, f)
	}
	return recSmsMac(mk, b)
}

// recSmsDigest is a text record's digest: its domain ("smsrec" or "mmsrec"), its identity and its three flags.
func recSmsDigest(mk []byte, domain string, id []byte, read, seen, locked recField) []byte {
	b := append([]byte(domain), id...)
	for _, f := range []recField{read, seen, locked} {
		b = recFrame(b, f)
	}
	return recSmsMac(mk, b)
}

// recSmsBuildBase keys each SMS by its identity. A repeated identity keeps the first row's digest and counts a dup.
func recSmsBuildBase(mk []byte, rows []recSmsRow) (recBaseTable, int) {
	t := recBaseTable{V: 1, Kind: "sms", IDs: make(map[string]string, len(rows))}
	dup := 0
	for _, r := range rows {
		id := recSmsID(mk, r)
		k := hex.EncodeToString(id)
		if _, seen := t.IDs[k]; seen {
			dup++
			continue
		}
		t.IDs[k] = hex.EncodeToString(recSmsDigest(mk, "smsrec", id, r.read, r.seen, r.locked))
	}
	return t, dup
}

// recMmsBuildBase keys each MMS by its identity, as recSmsBuildBase does.
func recMmsBuildBase(mk []byte, rows []recMmsRow) (recBaseTable, int) {
	t := recBaseTable{V: 1, Kind: "mms", IDs: make(map[string]string, len(rows))}
	dup := 0
	for _, r := range rows {
		id := recMmsID(mk, r)
		k := hex.EncodeToString(id)
		if _, seen := t.IDs[k]; seen {
			dup++
			continue
		}
		t.IDs[k] = hex.EncodeToString(recSmsDigest(mk, "mmsrec", id, r.read, r.seen, r.locked))
	}
	return t, dup
}

// recSmsFieldBytes is an SMS's `#rec` payload: its address and body bytes and the decimal lengths of its six integers.
func recSmsFieldBytes(r recSmsRow) int64 {
	n := len(r.address.b) + len(r.body.b)
	for _, f := range []recField{r.typ, r.date, r.dateSent, r.read, r.seen, r.locked} {
		n += len(f.b)
	}
	return int64(n)
}

// recMmsFieldBytes is an MMS's `#rec` payload: its m_id bytes, the decimal lengths of its six integers, the addrs
// field's printed bytes and the decoded text parts' bytes.
func recMmsFieldBytes(r recMmsRow) int64 {
	n := len(r.mID.b) + len(r.addrs)
	for _, f := range []recField{r.msgBox, r.date, r.dateSent, r.read, r.seen, r.locked} {
		n += len(f.b)
	}
	for _, f := range r.texts {
		n += len(f.b)
	}
	return int64(n)
}

// recSmsResolve resolves the DK through recBaseResolveDK. A panic reads as no key; its value is not printed: a store
// failure names the key it failed on.
func recSmsResolve(base, bare, pass string) (dk []byte) {
	defer func() {
		if recover() != nil {
			dk = nil
		}
	}()
	return recBaseResolveDK(base, bare, pass)
}

// recSmsSummaryAppend appends the two measurement lines to NOWHERE_SIGNIN_SUMMARY. Every error is ignored: a
// diagnostic never fails a sign-in.
func recSmsSummaryAppend(sms, mms string) {
	path := os.Getenv("NOWHERE_SIGNIN_SUMMARY")
	if path == "" || !filepath.IsAbs(path) {
		return
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
	if err != nil {
		return
	}
	_, _ = fmt.Fprintf(f, "v=1 recbase kind=sms %s\nv=1 recbase kind=mms %s\n", sms, mms)
	_ = f.Close()
}

// recMmsBytesLadder is recMmsBytesBucket's fixed ladder: each word holds the sizes strictly below its bound.
var recMmsBytesLadder = []struct {
	lt   int64
	word string
}{
	{16 << 10, "lt16k"}, {64 << 10, "lt64k"}, {256 << 10, "lt256k"}, {1 << 20, "lt1m"}, {4 << 20, "lt4m"},
	{16 << 20, "lt16m"}, {64 << 20, "lt64m"}, {256 << 20, "lt256m"}, {1 << 30, "lt1g"},
}

// recMmsBytesBucket is a byte count's word on the fixed ladder 0, lt16k, lt64k, lt256k, lt1m, lt4m, lt16m, lt64m,
// lt256m, lt1g, ge1g (k = 1024, each bound strict), so the report carries a size class, never an exact size.
func recMmsBytesBucket(n int64) string {
	if n <= 0 {
		return "0"
	}
	for _, b := range recMmsBytesLadder {
		if n < b.lt {
			return b.word
		}
	}
	return "ge1g"
}

// recMmsPartsMeasure reads roamd's NOWHERE_MMS_PARTS: `none` is 0 0 0; exactly three space-separated decimals of 1 to
// 15 digits are the file count as is and the total and largest sizes bucketed; anything else is ? ? ?.
func recMmsPartsMeasure(env string) (files, total, largest string) {
	if env == "none" {
		return "0", "0", "0"
	}
	f := strings.Split(env, " ")
	if len(f) != 3 {
		return "?", "?", "?"
	}
	var n [3]int64
	for i, v := range f {
		if len(v) == 0 || len(v) > 15 || strings.Trim(v, "0123456789") != "" {
			return "?", "?", "?"
		}
		x, err := strconv.ParseInt(v, 10, 64)
		if err != nil {
			return "?", "?", "?"
		}
		n[i] = x
	}
	return f[0], recMmsBytesBucket(n[1]), recMmsBytesBucket(n[2])
}

// recSmsRun is the rec-base verb's sms kind, after recBaseRun's flag and argument checks. It returns 0 when both
// tables were written and 1 unread.
func recSmsRun(base, bare, pass string, in io.Reader, out io.Writer) int {
	fs, fm := recBaseFile(bare, pass, "sms"), recBaseFile(bare, pass, "mms")
	os.Remove(fs) // no base until this read has passed: a failure below leaves neither table
	os.Remove(fm)
	unread := func(why string) int {
		os.Remove(fs) // both, again: a failed second write must not leave the first table
		os.Remove(fm)
		fmt.Fprintf(out, "rec base sms: unread %s\n", why)
		return 1
	}
	b, err := io.ReadAll(io.LimitReader(in, recBaseMaxInput+1))
	if err != nil || len(b) > recBaseMaxInput {
		return unread("parse")
	}
	if len(b) == 0 { // roamd had no mmssms.db or no tool (its own line names why); no key is resolved
		return unread("empty")
	}
	sms, mms, ok := recSmsParse(b)
	if !ok {
		return unread("parse")
	}
	dk := recSmsResolve(base, bare, pass)
	if dk == nil {
		return unread("key")
	}
	mk := mergeKey(dk)
	ts, sdup := recSmsBuildBase(mk, sms)
	tm, mdup := recMmsBuildBase(mk, mms)
	if convergeWrite(fs, ts) != nil || convergeWrite(fm, tm) != nil {
		return unread("write")
	}
	ss, err := os.Stat(fs)
	if err != nil {
		return unread("write")
	}
	sm, err := os.Stat(fm)
	if err != nil {
		return unread("write")
	}
	var sfb, mfb, media, mediaMsgs int64
	for _, r := range sms {
		sfb += recSmsFieldBytes(r)
	}
	for _, r := range mms {
		mfb += recMmsFieldBytes(r)
		media += r.media
		if r.media > 0 {
			mediaMsgs++
		}
	}
	pf, pb, px := recMmsPartsMeasure(os.Getenv("NOWHERE_MMS_PARTS"))
	sl := fmt.Sprintf("rows=%d dup=%d field_bytes=%d table_bytes=%d", len(sms), sdup, sfb, ss.Size())
	ml := fmt.Sprintf("rows=%d dup=%d field_bytes=%d media=%d table_bytes=%d media_msgs=%d part_files=%s part_bytes=%s part_max=%s",
		len(mms), mdup, mfb, media, sm.Size(), mediaMsgs, pf, pb, px)
	fmt.Fprintf(out, "rec base sms: %s\nrec base mms: %s\n", sl, ml)
	recSmsSummaryAppend(sl, ml)
	recPlanSigninText(out, bare, pass, mk, sms, mms, ts, fs, tm, fm) // NWP-20261228-04: the texts' merge-in plans (rec_text_wire.go)
	return 0
}
