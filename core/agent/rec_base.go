package main

// NWP-20261217-05 (slice 3 of docs/multi-device-convergence.md, §10 row 3; §5.3 B2, §6.3 K2; D2 of the 2026-11-17
// decision "the profile roams beyond Nowhere phones, browser first: ten answers to the roam-anywhere plan"): THE CALL
// LOG'S IDENTITY AND BASE TABLE, and the size measurement D2 asks for before `#rec`'s format is fixed. Behind
// NOWHERE_CONVERGE: off (unset, "", "0" or any other value) reads nothing, resolves nothing, writes nothing and prints
// nothing.
//
// THE VERB: rec-base <store> <profile> <pass> call. roamd's rec_base_call runs it at sign-in, before the switch, with
// the rows of `nowhere_db_fix calllog-rows <copy of calllog.db>` on stdin (CV3a's contract):
//
//	<number hex|x|->\t<date>\t<duration>\t<type>\t<new>\t<is_read>     one line per `calls` row
//	end <n>                                                             the row count, last
//
// The integers are decimal, `-` is NULL and `?` a non-integer; `x` is an empty number. A tool that failed prints no
// `end` line, so a short or failed read is a parse failure here, whatever the shell's pipeline status says. An EMPTY
// stdin (zero bytes) is not a parse failure: it is roamd's no-db, no-tool or copy path, which runs the verb on
// /dev/null to remove the earlier table, and reads `unread empty` (NWP-20261218-05). A table with no rows is `end 0`.
//
// K2 (§6.3): the merge key is HKDF-SHA256(DK, nil, "nowhere-merge-id-v1"), 32 bytes, so two phones on one profile
// agree on every identity and nobody without the DK can compute one. Each field is FRAMED: one class byte (`n` NULL,
// `q` non-integer, `v` a value), a uvarint length and the bytes (the number hex-decoded, an integer as the tool's
// decimal ASCII), so a NULL and an empty number differ and no two field splits share an encoding.
//
//	callID    = HMAC-SHA256(mergeKey, "call" | number | date | duration | type)[:16]
//	recDigest = HMAC-SHA256(mergeKey, "callrec" | callID | new | is_read)[:16]
//
// The flags (new, is_read) are what a phone may change on a call it did not place; they move the digest, never the id.
//
// THE BASE (B2, §5.3): convergeDir()/rec/<convergeKey(convergeSessionKey(bare, pass), "call")>, JSON
// {"v":1,"kind":"call","ids":{<id>: <digest>}}, temp + rename, 0600. It sits under the restore-receipts directory, so
// it has the receipts' lifecycle (in_park.go parks, restores or drops that directory whole). The earlier table is
// removed BEFORE the read: a read, key or write that fails leaves no base, and no base means no merge.
//
// THE MEASUREMENT (§1, last row): `rec base call: rows=<n> dup=<n> field_bytes=<n> table_bytes=<n>`. rows counts the
// input rows, duplicates included; field_bytes is the payload a `#rec` call record would hold (each row's number bytes
// plus the decimal lengths of its five other fields); table_bytes is the written file's size. With an absolute
// NOWHERE_SIGNIN_SUMMARY the same counts go to the sign-in summary (signin_summary.go). A failure prints
// `rec base call: unread <empty|parse|key|write>`.
//
// PRIVACY: no line holds a number, an identity, a digest, a profile or a path. Counts and fixed words only.
//
// NOT HERE: the provider writes, the deletion record and the base advance after a publish (1c). SMS and MMS are
// rec_sms.go (NWP-20261224-02); contacts are rec_contact.go (NWP-20261225-06), the calendar rec_event.go (NWP-20261225-08).
// `#rec`'s call record format and the merge-in plan are rec_call.go (NWP-20261223-01).
// NWP-20261225-03: with NOWHERE_CONVERGE=1 and NOWHERE_REC_SET, the call path then plans the call log's merge-in from
// the restored `#rec` set (rec_wire.go's recPlanSigninCall).

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"golang.org/x/crypto/hkdf"
)

// recBaseMaxInput bounds what the verb reads of the tool's output.
const recBaseMaxInput = 64 << 20

// recField is one framed field: its class (`n` NULL, `q` non-integer, `v` a value) and its bytes.
type recField struct {
	class byte
	b     []byte
}

// recCallRow is one `calls` row as the tool printed it.
type recCallRow struct {
	number, date, duration, typ, isNew, isRead recField
}

// recBaseResolveDK resolves the profile's DK. A var, so tests need no store.
var recBaseResolveDK = func(base, name, pass string) []byte {
	dk, _ := resolveDKVault(base, name, pass, nil) // NOWHERE_SE_SECRET and NOWHERE_FIDO2_HMAC come from roamd's environment
	return dk
}

// mergeKey is K2's key: HKDF-SHA256 of the DK, as pkgSumKey derives its own.
func mergeKey(dk []byte) []byte {
	k := make([]byte, 32)
	if _, err := io.ReadFull(hkdf.New(sha256.New, dk, nil, []byte("nowhere-merge-id-v1")), k); err != nil {
		panic(err) // HKDF-SHA256 can always give 32 bytes
	}
	return k
}

// recFrame appends one field: its class byte, a uvarint length and its bytes.
func recFrame(dst []byte, f recField) []byte {
	dst = append(dst, f.class)
	dst = binary.AppendUvarint(dst, uint64(len(f.b)))
	return append(dst, f.b...)
}

// callID is a call's K2 identity: the fields no phone changes after the call ends.
func callID(mk []byte, r recCallRow) []byte {
	m := hmac.New(sha256.New, mk)
	b := []byte("call")
	for _, f := range []recField{r.number, r.date, r.duration, r.typ} {
		b = recFrame(b, f)
	}
	m.Write(b)
	return m.Sum(nil)[:16]
}

// recDigest is a call record's digest: its identity and the flags a phone may change.
func recDigest(mk, id []byte, r recCallRow) []byte {
	m := hmac.New(sha256.New, mk)
	b := append([]byte("callrec"), id...)
	b = recFrame(b, r.isNew)
	b = recFrame(b, r.isRead)
	m.Write(b)
	return m.Sum(nil)[:16]
}

// recParseNumber reads the number field: hex, `x` (empty) or `-` (NULL).
func recParseNumber(s string) (recField, bool) {
	switch s {
	case "-":
		return recField{class: 'n'}, true
	case "x":
		return recField{class: 'v', b: []byte{}}, true
	case "":
		return recField{}, false
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		return recField{}, false
	}
	return recField{class: 'v', b: b}, true
}

// recParseInt reads an integer field: decimal ASCII (kept as printed), `-` (NULL) or `?` (non-integer).
func recParseInt(s string) (recField, bool) {
	switch s {
	case "-":
		return recField{class: 'n'}, true
	case "?":
		return recField{class: 'q'}, true
	}
	d := strings.TrimPrefix(s, "-")
	if d == "" || len(d) > 20 || strings.Trim(d, "0123456789") != "" {
		return recField{}, false
	}
	return recField{class: 'v', b: []byte(s)}, true
}

// parseCallRows parses the tool's output strictly: six fields a row, then `end <n>` with n the row count, and
// nothing after it. Any other shape is not a base.
func parseCallRows(in []byte) ([]recCallRow, bool) {
	s := strings.TrimSuffix(string(in), "\n")
	if s == "" {
		return nil, false
	}
	lines := strings.Split(s, "\n")
	last := lines[len(lines)-1]
	n, ok := strings.CutPrefix(last, "end ")
	if !ok || n == "" || strings.Trim(n, "0123456789") != "" || len(n) > 9 {
		return nil, false
	}
	want, err := strconv.Atoi(n)
	if err != nil || want != len(lines)-1 {
		return nil, false
	}
	rows := make([]recCallRow, 0, want)
	for _, l := range lines[:len(lines)-1] {
		f := strings.Split(l, "\t")
		if len(f) != 6 {
			return nil, false
		}
		var r recCallRow
		var okN bool
		if r.number, okN = recParseNumber(f[0]); !okN {
			return nil, false
		}
		ints := []*recField{&r.date, &r.duration, &r.typ, &r.isNew, &r.isRead}
		for i, p := range ints {
			if *p, okN = recParseInt(f[i+1]); !okN {
				return nil, false
			}
		}
		rows = append(rows, r)
	}
	return rows, true
}

// recFieldBytes is a row's `#rec` payload: its number bytes and the decimal lengths of its five other fields.
func recFieldBytes(r recCallRow) int64 {
	return int64(len(r.number.b) + len(r.date.b) + len(r.duration.b) + len(r.typ.b) + len(r.isNew.b) + len(r.isRead.b))
}

// recBaseTable is the base table's file. NWP-20261224-56: the last four are rec_beside.go's: the ids `#rec` held as deleted
// at the sign-in that this database still held, what the database holds beside its records, the tie to the merge key, and
// the newest deletion the table knows.
type recBaseTable struct {
	V    int               `json:"v"`
	Kind string            `json:"kind"`
	IDs  map[string]string `json:"ids"`
	Gone []string          `json:"gone,omitempty"`
	Rest string            `json:"rest,omitempty"`
	Tie  string            `json:"tie,omitempty"`
	At   int64             `json:"at,omitempty"` // the newest deletion's minute in the `#rec` it was last compared with (recDelNewest)
}

// buildCallBase keys each row by its identity. A repeated identity keeps the first row's digest and counts a dup.
func buildCallBase(dk []byte, rows []recCallRow) (recBaseTable, int) {
	return buildCallBaseMK(mergeKey(dk), rows)
}

// buildCallBaseMK is buildCallBase under a merge key already derived: rec-save holds the session's key, not the DK.
func buildCallBaseMK(mk []byte, rows []recCallRow) (recBaseTable, int) {
	t := recBaseTable{V: 1, Kind: "call", IDs: make(map[string]string, len(rows))}
	dup := 0
	for _, r := range rows {
		id := callID(mk, r)
		k := hex.EncodeToString(id)
		if _, seen := t.IDs[k]; seen {
			dup++
			continue
		}
		t.IDs[k] = hex.EncodeToString(recDigest(mk, id, r))
	}
	return t, dup
}

// recBaseFile is this profile's call base table, or "" when the flag is off or there is no state tmpfs.
func recBaseFile(bare, pass, kind string) string {
	d := convergeDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "rec", convergeKey(convergeSessionKey(bare, pass), kind))
}

// recBaseSummaryAppend appends the measurement to NOWHERE_SIGNIN_SUMMARY. Every error is ignored: a diagnostic never
// fails a sign-in.
func recBaseSummaryAppend(rows, dup int, fieldBytes, tableBytes int64) {
	path := os.Getenv("NOWHERE_SIGNIN_SUMMARY")
	if path == "" || !filepath.IsAbs(path) {
		return
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
	if err != nil {
		return
	}
	_, _ = fmt.Fprintf(f, "v=1 recbase kind=call rows=%d dup=%d field_bytes=%d table_bytes=%d\n", rows, dup, fieldBytes, tableBytes)
	_ = f.Close()
}

// recBaseRun is the rec-base verb: args are <store> <profile> <pass> <kind>, the kind call, sms (rec_sms.go's
// recSmsRun), contact (rec_contact.go's recContactRun) or event (rec_event.go's recEventRun, NWP-20261225-08). It returns the exit code: 0 the table was written or the flag is off, 1 unread, 2 refused (a scoped
// profile, another kind, a wrong argument count).
func recBaseRun(args []string, in io.Reader, out io.Writer) int {
	if convergeDir() == "" {
		return 0
	}
	if len(args) != 4 || strings.Contains(args[1], "#") || (args[3] != "call" && args[3] != "sms" && args[3] != "contact" && args[3] != "event") {
		fmt.Fprintln(out, "rec base: refused (usage: rec-base <store> <profile> <pass> <call|sms|contact|event>)")
		return 2
	}
	if args[3] == "sms" { // NWP-20261224-02: the sms and mms base tables (rec_sms.go)
		return recSmsRun(args[0], args[1], args[2], in, out)
	}
	if args[3] == "contact" { // NWP-20261225-06: the contacts base table (rec_contact.go)
		return recContactRun(args[0], args[1], args[2], in, out)
	}
	if args[3] == "event" { // NWP-20261225-08: the calendar's base table (rec_event.go)
		return recEventRun(args[0], args[1], args[2], in, out)
	}
	base, bare, pass := args[0], args[1], args[2]
	f := recBaseFile(bare, pass, "call")
	os.Remove(f) // no base until this read has passed: a failure below leaves none
	unread := func(why string) int {
		os.Remove(f)
		fmt.Fprintf(out, "rec base call: unread %s\n", why)
		return 1
	}
	b, err := io.ReadAll(io.LimitReader(in, recBaseMaxInput+1))
	if err != nil || len(b) > recBaseMaxInput {
		return unread("parse")
	}
	if len(b) == 0 { // NWP-20261218-05: roamd had no call log to read (its own line names why); no key is resolved
		return unread("empty")
	}
	rows, ok := parseCallRows(b)
	if !ok {
		return unread("parse")
	}
	dk := func() (dk []byte) {
		defer func() {
			if recover() != nil { // the panic value is not printed: a store failure names the key it failed on
				dk = nil
			}
		}()
		return recBaseResolveDK(base, bare, pass)
	}()
	if dk == nil {
		return unread("key")
	}
	t, dup := buildCallBase(dk, rows)
	if convergeWrite(f, t) != nil {
		return unread("write")
	}
	st, err := os.Stat(f)
	if err != nil {
		return unread("write")
	}
	var fb int64
	for _, r := range rows {
		fb += recFieldBytes(r)
	}
	fmt.Fprintf(out, "rec base call: rows=%d dup=%d field_bytes=%d table_bytes=%d\n", len(rows), dup, fb, st.Size())
	recBaseSummaryAppend(len(rows), dup, fb, st.Size())
	recPlanSigninCall(out, bare, pass, mergeKey(dk), rows, t, f) // NWP-20261225-03: the merge-in plan (rec_wire.go)
	return 0
}
