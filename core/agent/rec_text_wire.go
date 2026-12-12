package main

// NWP-20261228-04 (slice 4 of docs/multi-device-convergence.md, §10 row 4; §6.3 "Texts wired, the sign-in half"): THE
// TEXTS' SIGN-IN PLANS AND THEIR TWO DAEMON VERBS, the texts' twin of rec_wire.go's call half, on the pure functions of
// rec_text_plan.go (the plans), rec_text_set.go (the `#rec` text record sets v1) and rec_del.go (the sms and mms kinds).
// Behind NOWHERE_CONVERGE=1 for the sign-in. Store I/O is roamd's: every function here reads and writes local files
// only. The save half (rec-save sms and mms, and its commit) is a later slice.
//
// SIGN-IN (recPlanSigninText, from recSmsRun after both base tables are written): it removes the earlier "smsplan",
// "mmsplan" (each with its ".ins") and "textkey" FIRST, in any mode, then returns unless the flag is 1. It writes the
// merge key (mergeKey(dk), 32 bytes, 0600) to recBaseFile(bare, pass, "textkey"), as recPlanSigninCall writes
// "callkey": the text save makes no store read. With NOWHERE_REC_SET set and NOWHERE_REC_SET_RC "0" it reads that
// `#rec` directory's sms.set and mms.set (recSmsSetDecode, recMmsSetDecode) and sms.del and mms.del (recDelDecodeKind
// with the file's own kind); a missing file is an empty set. Each kind is then planned on its own (recPlanSms,
// recPlanMms), its remote deletion ids leave its base table (a failed rewrite removes that table: no base, no merge),
// and its plan goes to recBaseFile(bare, pass, "smsplan" | "mmsplan"), with the inserted records' `<id> TAB <digest>`
// pairs (the kind's digest, rec_sms.go's recSmsDigest) at that path + ".ins". A kind that fails leaves no plan; the
// other kind is unaffected.
//
// THE WIRE (the login daemon; the chooser applies the plan through the Telephony provider):
//
//	GET-REC-TEXT-PLAN\n<sms|mms>\n                              -> NONE\n | ERR\n | OK <n>\n, n op lines, END\n
//	REC-TEXT-PLAN-DONE\n<sms|mms>\t<ins>\t<del>\t<flg>\t<failed>\n -> OK\n | ERR\n | NONE\n
//
// An op line is the op letter, then the row's fields exactly as `nowhere_db_fix sms-rows` prints them (rec_sms.go's
// header), TAB-separated:
//
//	SMS: d|f|i  type  address  date  date_sent  body  read  seen  locked
//	MMS: d|f|i  m_id  msg_box  date  date_sent  read  seen  locked  addrs  texts  media
//
// d is a live row to delete, printed as it is; f is a live row printed with its merged read, seen and locked; i is the
// record to insert. The live handle H is the row's identity fields as printed (SMS: type address date date_sent body;
// MMS: m_id msg_box date date_sent addrs texts media), so rows that differ only in their flags share one handle and one
// op. The order is d, f, i. A record with a `?` field is never on the wire; the line's skip= counts it. A kind other
// than sms or mms is ERR; no plan is NONE; a refused caller is NONE (the blind rule, through skipNoticeSession). The
// login daemon has no NOWHERE_CONVERGE, so both verbs find the files through recWireFile and the files alone gate them.
// GET-REC-PLAN and REC-PLAN-DONE stay byte-identical and carry the call log only: RecCallPlan.parse returns null on an
// op it does not know, so a text op in that reply would void the call plan.
//
// REC-TEXT-PLAN-DONE with failed 0 adds that kind's .ins pairs to that kind's base table (recWireAddIns), so a text the
// user deletes after the apply is a deletion candidate at the next save; then the plan and its .ins go. With failed
// above 0 the plan and its .ins stay and the base does not move. A bad line, or a base that did not write, is ERR and
// keeps the plan.
//
// THE LINES: `rec plan <sms|mms>: insert=<n> delete=<n> flags=<n> dup=<n> skip=<n>` (recTextPlanLine and the skip
// count), or `rec plan <sms|mms>: doubt <key|set|decode|write>`. Counts and fixed words only: no line holds a body, an
// address, an id, a digest, a profile or a path. The wire carries the fields the chooser needs; no log line copies them.
//
// NOT HERE (later slices of slice 4): the text save (rec-save sms and mms and its commit), roamd's text save and its
// `#rec` restore for the text kinds, the chooser's SMS apply, the MMS apply, and MMS part files (a v2 of the text
// record, after a part-bytes measurement).

import (
	"bufio"
	"bytes"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

// recTextWireSmsRow is an SMS row's eight fields as sms-rows prints them, in its order.
func recTextWireSmsRow(r recSmsRow) []string {
	return []string{recWireField(r.typ, false), recWireField(r.address, true), recWireField(r.date, false),
		recWireField(r.dateSent, false), recWireField(r.body, true), recWireField(r.read, false),
		recWireField(r.seen, false), recWireField(r.locked, false)}
}

// recTextWireSmsH is an SMS row's handle: its identity fields as printed (type address date date_sent body).
func recTextWireSmsH(r recSmsRow) string {
	return strings.Join(recTextWireSmsRow(r)[:5], "\t")
}

// recTextWireTexts prints an MMS's text parts as sms-rows does: `.` for none, else each part joined by `,`.
func recTextWireTexts(ts []recField) string {
	if len(ts) == 0 {
		return "."
	}
	s := make([]string, len(ts))
	for i, f := range ts {
		s[i] = recWireField(f, true)
	}
	return strings.Join(s, ",")
}

// recTextWireMmsRow is an MMS row's ten fields as sms-rows prints them, in its order.
func recTextWireMmsRow(r recMmsRow) []string {
	return []string{recWireField(r.mID, true), recWireField(r.msgBox, false), recWireField(r.date, false),
		recWireField(r.dateSent, false), recWireField(r.read, false), recWireField(r.seen, false),
		recWireField(r.locked, false), string(r.addrs), recTextWireTexts(r.texts), strconv.FormatInt(r.media, 10)}
}

// recTextWireMmsH is an MMS row's handle: m_id msg_box date date_sent addrs texts media as printed, never its flags.
func recTextWireMmsH(r recMmsRow) string {
	f := recTextWireMmsRow(r)
	return strings.Join(append(f[:4:4], f[7:]...), "\t")
}

// recTextWireKind is what the sign-in and the daemon need of one text kind.
type recTextWireKind[R any] struct {
	name   string                                      // the fixed word: sms or mms
	domain string                                      // the digest's domain: smsrec or mmsrec
	decode func(mk, b []byte) ([]recTextSet[R], error) // the set decoder
	id     func(mk []byte, r R) []byte                 // K2
	flags  func(R) [3]recField                         // read, seen, locked
	frame  func(R) []byte                              // the canonical order key
	h      func(R) string                              // the live handle
	row    func(R) []string                            // the row as printed
	plan   func([]recTextLive[R], []recTextSet[R], map[string]bool) recTextPlanT[R]
	nflag  int // the index of read in row(); seen and locked follow it
}

var recTextWireSms = recTextWireKind[recSmsRow]{
	name: "sms", domain: "smsrec", decode: recSmsSetDecode, id: recSmsID,
	flags: recTextSms.flags, frame: recTextSmsFrame, h: recTextWireSmsH, row: recTextWireSmsRow,
	plan: recPlanSms, nflag: 5,
}

var recTextWireMms = recTextWireKind[recMmsRow]{
	name: "mms", domain: "mmsrec", decode: recMmsSetDecode, id: recMmsID,
	flags: recTextMms.flags, frame: recTextMmsFrame, h: recTextWireMmsH, row: recTextWireMmsRow,
	plan: recPlanMms, nflag: 4,
}

// recTextWireRead reads dir's <kind>.set and <kind>.del for kind k under mk. A missing file is an empty set; a file that
// does not read or decode, or a deletion set of another kind, is an error. The caller has checked the restore exited 0.
func recTextWireRead[R any](k recTextWireKind[R], dir string, mk []byte) ([]recTextSet[R], recDelSet, error) {
	var recs []recTextSet[R]
	del := recDelSet{Kind: k.name}
	b, err := os.ReadFile(filepath.Join(dir, k.name+".set"))
	switch {
	case err == nil:
		if recs, err = k.decode(mk, b); err != nil {
			return nil, recDelSet{}, err
		}
	case !errors.Is(err, os.ErrNotExist):
		return nil, recDelSet{}, errRecWireRead
	}
	b, err = os.ReadFile(filepath.Join(dir, k.name+".del"))
	switch {
	case err == nil:
		if del, err = recDelDecodeKind(b, k.name); err != nil {
			return nil, recDelSet{}, err
		}
	case !errors.Is(err, os.ErrNotExist):
		return nil, recDelSet{}, errRecWireRead
	}
	return recs, del, nil
}

// recTextWirePlanKind plans one kind at sign-in: the plan, the base trim and the two files. It prints the kind's line.
func recTextWirePlanKind[R any](out io.Writer, k recTextWireKind[R], bare, pass string, mk []byte, rows []R,
	t recBaseTable, f, setDir string) {
	plan := recBaseFile(bare, pass, k.name+"plan")
	doubt := func(why string) { fmt.Fprintf(out, "rec plan %s: doubt %s\n", k.name, why) }
	remote, del, err := recTextWireRead(k, setDir, mk)
	if err != nil {
		doubt("decode")
		return
	}
	remoteDel := recWireDelIDs(del)

	// The live rows by handle: the first row of each handle in canonical order (rows of one handle differ only in
	// their flags), and one recTextLive a row.
	sorted := append([]R(nil), rows...)
	sort.SliceStable(sorted, func(i, j int) bool { return bytes.Compare(k.frame(sorted[i]), k.frame(sorted[j])) < 0 })
	byH := map[string]R{}
	live := make([]recTextLive[R], 0, len(sorted))
	for _, r := range sorted {
		h := k.h(r)
		if _, ok := byH[h]; !ok {
			byH[h] = r
		}
		live = append(live, recTextLive[R]{H: h, ID: hex.EncodeToString(k.id(mk, r)), Row: r})
	}
	p := k.plan(live, remote, remoteDel)

	// The remote deletions leave the base: they are deleted by record, not new candidates at the next save.
	trimmed := false
	for id := range remoteDel {
		if _, ok := t.IDs[id]; ok {
			delete(t.IDs, id)
			trimmed = true
		}
	}
	if trimmed && convergeWrite(f, t) != nil {
		os.Remove(f) // no base, no merge: a base still holding them would count them again
		doubt("write")
		return
	}

	var ops, ins bytes.Buffer
	nIns, nDel, nFlg, skip := 0, 0, 0, 0
	seen := map[string]bool{}
	for _, h := range p.Delete { // rows of one handle share one op
		r, ok := byH[h]
		if !ok {
			doubt("write")
			return
		}
		l := strings.Join(k.row(r), "\t")
		if seen["d"+l] {
			continue
		}
		seen["d"+l] = true
		if strings.Contains(l, "?") {
			skip++
			continue
		}
		fmt.Fprintf(&ops, "d\t%s\n", l)
		nDel++
	}
	for _, fl := range p.Flags {
		r, ok := byH[fl.H]
		if !ok {
			doubt("write")
			return
		}
		fs := k.row(r)
		fs[k.nflag], fs[k.nflag+1], fs[k.nflag+2] = recWireField(fl.Read, false), recWireField(fl.Seen, false),
			recWireField(fl.Locked, false)
		l := strings.Join(fs, "\t")
		if seen["f"+l] {
			continue
		}
		seen["f"+l] = true
		if strings.Contains(l, "?") {
			skip++
			continue
		}
		fmt.Fprintf(&ops, "f\t%s\n", l)
		nFlg++
	}
	for _, r := range p.Insert {
		l := strings.Join(k.row(r.Row), "\t")
		if strings.Contains(l, "?") {
			skip++
			continue
		}
		id, _ := hex.DecodeString(r.ID)
		fl := k.flags(r.Row)
		fmt.Fprintf(&ops, "i\t%s\n", l)
		fmt.Fprintf(&ins, "%s\t%s\n", r.ID, hex.EncodeToString(recSmsDigest(mk, k.domain, id, fl[0], fl[1], fl[2])))
		nIns++
	}
	if ops.Len() > 0 {
		if publishReceiptFile(plan+".ins", ins.Bytes()) != nil || publishReceiptFile(plan, ops.Bytes()) != nil {
			recWirePlanFiles(plan)
			doubt("write")
			return
		}
	}
	c := p.Counts()
	c.Ins, c.Del, c.Flg = nIns, nDel, nFlg
	fmt.Fprintf(out, "%s skip=%d\n", recTextPlanLine(k.name, c), skip)
}

// recPlanSigninText plans the texts' merge-in at sign-in, after recSmsRun has written the SMS table ts to fs and the
// MMS table tm to fm. It runs with NOWHERE_CONVERGE=1 and NOWHERE_REC_SET set only; the earlier plans and key are
// removed first in any case.
func recPlanSigninText(out io.Writer, bare, pass string, mk []byte, sms []recSmsRow, mms []recMmsRow,
	ts recBaseTable, fs string, tm recBaseTable, fm string) {
	key := recBaseFile(bare, pass, "textkey")
	if key == "" {
		return
	}
	for _, k := range []string{"smsplan", "mmsplan"} {
		recWirePlanFiles(recBaseFile(bare, pass, k)) // a plan is this sign-in's or none
	}
	os.Remove(key) // a key is this sign-in's or none
	if convergeMode() != cvOn {
		return
	}
	both := func(why string) {
		fmt.Fprintf(out, "rec plan sms: doubt %s\nrec plan mms: doubt %s\n", why, why)
	}
	if publishReceiptFile(key, mk) != nil { // the text save reads the key here: it makes no store read
		os.Remove(key)
		both("key")
		return
	}
	setDir := os.Getenv("NOWHERE_REC_SET")
	if setDir == "" {
		return
	}
	if os.Getenv("NOWHERE_REC_SET_RC") != "0" {
		both("set")
		return
	}
	recTextWirePlanKind(out, recTextWireSms, bare, pass, mk, sms, ts, fs, setDir)
	recTextWirePlanKind(out, recTextWireMms, bare, pass, mk, mms, tm, fm, setDir)
}

// ---------------------------------------------------------------------------------------------------
// the login daemon's two verbs
// ---------------------------------------------------------------------------------------------------

// recTextWireKindOK is whether s names a text kind on the wire.
func recTextWireKindOK(s string) bool { return s == "sms" || s == "mms" }

// handleGetRecTextPlan answers "GET-REC-TEXT-PLAN\n<sms|mms>\n": that kind's plan as `OK <n>`, n op lines and `END`,
// or NONE (no plan, or a refused caller: the blind rule), or ERR (another kind, or the plan did not read).
func handleGetRecTextPlan(conn net.Conn, r *bufio.Reader, dest string) {
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	line, err := r.ReadString('\n')
	kind := strings.TrimSuffix(line, "\n")
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "get-rec-text-plan")
		return
	}
	if err != nil || len(line) > 8 || !recTextWireKindOK(kind) {
		fmt.Fprint(os.Stderr, "[logind] get-rec-text-plan: err\n")
		fmt.Fprint(conn, "ERR\n")
		return
	}
	plan := recWireFile(name, pass, kind+"plan")
	if plan == "" {
		discardNoticeRefuse(conn, "get-rec-text-plan")
		return
	}
	b, err := os.ReadFile(plan)
	switch {
	case errors.Is(err, os.ErrNotExist) || (err == nil && len(b) == 0):
		discardNoticeRefuse(conn, "get-rec-text-plan")
	case err != nil || b[len(b)-1] != '\n':
		fmt.Fprint(os.Stderr, "[logind] get-rec-text-plan: err\n")
		fmt.Fprint(conn, "ERR\n")
	default:
		n := bytes.Count(b, []byte("\n"))
		fmt.Fprintf(os.Stderr, "[logind] get-rec-text-plan: %s n=%d\n", kind, n)
		fmt.Fprintf(conn, "OK %d\n%sEND\n", n, b)
	}
}

// handleRecTextPlanDone answers "REC-TEXT-PLAN-DONE\n<sms|mms>\t<ins>\t<del>\t<flg>\t<failed>\n". With failed 0 the
// kind's inserted records join its base table (the .ins pairs; no key is resolved) and the plan goes; with failed
// above 0 the plan stays and the base does not move. Either is OK. A bad line, or a base that did not write, is ERR
// and keeps the plan. No plan is NONE; a refused caller gets NONE.
func handleRecTextPlanDone(conn net.Conn, r *bufio.Reader, dest string) {
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	line, err := r.ReadString('\n')
	kind, counts, _ := strings.Cut(line, "\t")
	c, lineOK := recWireCounts(counts)
	if err != nil || len(line) > 72 || !recTextWireKindOK(kind) {
		lineOK = false
	}
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "rec-text-plan-done")
		return
	}
	if !lineOK {
		fmt.Fprint(os.Stderr, "[logind] rec-text-plan-done: err\n")
		fmt.Fprint(conn, "ERR\n")
		return
	}
	plan := recWireFile(name, pass, kind+"plan")
	if plan == "" {
		discardNoticeRefuse(conn, "rec-text-plan-done")
		return
	}
	if _, err := os.Stat(plan); err != nil {
		discardNoticeRefuse(conn, "rec-text-plan-done")
		return
	}
	if c[3] == 0 {
		if recWireAddIns(recWireFile(name, pass, kind), plan+".ins", kind) != nil {
			fmt.Fprint(os.Stderr, "[logind] rec-text-plan-done: err\n")
			fmt.Fprint(conn, "ERR\n")
			return
		}
		recWirePlanFiles(plan)
	}
	fmt.Fprintf(os.Stderr, "[logind] rec-text-plan-done: %s ins=%d del=%d flg=%d failed=%d\n", kind, c[0], c[1], c[2], c[3])
	fmt.Fprint(conn, "OK\n")
}
