package main

// NWP-20261229-02 (slice 5 of docs/multi-device-convergence.md, §10 row 5; §8 "Records wired, the sign-in half"): THE
// CONTACTS' AND EVENTS' SIGN-IN PLANS AND THEIR TWO DAEMON VERBS, slice 5's counterpart of the texts' sign-in wiring
// (rec_text_wire.go), on the built pure halves: the per-record verdict (rec_verdict.go recContactVerdict and
// recEventVerdict), the `#rec` contact and event record sets v1 (rec_contact_set.go, rec_event_set.go) and the deletion
// record's contact and event kinds (rec_del.go). Behind NOWHERE_CONVERGE=1 for the sign-in. Store I/O is roamd's: every
// function here reads and writes local files only. The save half (rec-save contact and event) is B161b's.
//
// SIGN-IN (recPlanSigninRecord, from recContactRun and recEventRun after the kind's base table is written and before
// its mint marker): it removes the kind's earlier plan ("contactplan" | "eventplan", each with its ".ins") and its key
// ("contactkey" | "eventkey") FIRST, in any mode, then returns unless the flag is 1. It writes the merge key
// (mergeKey(dk), 32 bytes, 0600), as recPlanSigninText writes "textkey". With NOWHERE_REC_SET set and
// NOWHERE_REC_SET_RC "0" it reads that `#rec` directory's <kind>.set (recContactSetDecode | recEventSetDecode) and
// <kind>.del (recDelDecodeKind with the kind); a missing file is an empty set. The plan is the kind's verdict with the
// sign-in table as BOTH the base and the live table: no local edit exists yet at sign-in, so a remote record that
// differs from the table's is a remote edit (Remote), a remote record the table lacks is new (Insert) and a held id in
// the deletion set is a deletion (Delete); Same and Local give no op. The remote deletion ids leave the base table (a
// failed rewrite removes it: no base, no merge). The plan goes to recBaseFile(bare, pass, "<kind>plan"), with the
// `<id> TAB <remote digest>` pairs of every r and i op at that path + ".ins".
//
// THE WIRE (the login daemon; the chooser applies the plan through the contacts and calendar providers):
//
//	GET-REC-RECORD-PLAN\n<contact|event>\n                                -> NONE\n | ERR\n | OK <n>\n, n lines, END\n
//	REC-RECORD-PLAN-DONE\n<contact|event>\t<ins>\t<rep>\t<del>\t<failed>\n -> OK\n | ERR\n | NONE\n
//
// n counts EVERY line. The ops come in the order d, r, i, TAB-separated, each field exactly as the read tools print it
// (hex, `x` empty, `-` NULL; an integer's decimal):
//
//	contact:  d  nid                    the local raw contact holding that Nowhere id is deleted
//	          r  nid  k                 its data rows are replaced by the k lines that follow
//	          i  nid  k                 a raw contact is inserted with the k lines that follow
//	          +  mimetype  data1 ... data15        one data row: contacts-rows' d-line fields, in its byte order
//	event:    d  uid2445                the local event holding that UID is deleted
//	          r  uid2445  deleted  title ... accessLevel  reminders  attendees    its content is replaced
//	          i  (the same nineteen fields, calendar-rows' order after `e`)      the event is inserted
//
// A record with a `?` field is never on the wire: the line's skip= counts it, and it has no .ins pair, so the DONE that
// follows never moves its base value. A kind other than contact or event is ERR; no plan is NONE; a refused caller is
// NONE (the blind rule, through skipNoticeSession). The login daemon has no NOWHERE_CONVERGE, so both verbs find the
// files through recWireFile and the files alone gate them. GET-REC-PLAN, GET-REC-TEXT-PLAN and their DONE verbs stay
// byte-identical.
//
// REC-RECORD-PLAN-DONE with failed 0 SETS each .ins pair in the kind's base table (recRecordWireSetIns, any version
// the kind's table writes: contact v 2, event v 1), OVERWRITING a held value (an r op moved the record), then the plan
// and its .ins go. recWireAddIns does not fit: it adds only, and only to a v 1 table. With failed above 0 the plan and
// its .ins stay and the base does not move. A bad line, or a base that did not write, is ERR and keeps the plan.
//
// THE LINES: `rec plan <contact|event>: insert=<n> replace=<n> delete=<n> skip=<n>`, or
// `rec plan <contact|event>: doubt <key|set|decode|write>`. Counts and fixed words only: no line holds a name, a
// field, a nid, a UID, an id, a digest, a profile or a path. The wire carries the fields the chooser needs; no log line
// copies them.
//
// NOT HERE (later slices of slice 5): the record save (rec-save contact and event, B161b), roamd's rec_base_contact and
// rec_base_event set hand-off and save fold (B161c), the chooser's contact apply (B161d) and event apply (B161e), and
// the record-notice wiring (B161f).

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
	"strings"
	"time"
)

// recRecordWireKind is what the sign-in needs of one record kind.
type recRecordWireKind[R any] struct {
	name    string                                                                              // contact or event
	decode  func(mk, b []byte) (map[string]R, map[string]string, error)                         // set: rows, digests by id
	live    func(mk []byte, rows []R) map[string]R                                              // the table's rows by id
	verdict func(b, l recBaseTable, r map[string]string, d map[string]bool) (recVerdictT, bool) // the verdict
	del     func(R) string                                                                      // a d op's identity
	rec     func(R) []string                                                                    // an r or i op's lines
}

// recRecordWireContactRec is a contact's r or i op after the letter: `<nid> TAB <k>`, then its k data rows as `+` lines.
func recRecordWireContactRec(r recContactRow) []string {
	l := []string{fmt.Sprintf("%s\t%d", r.nid, len(r.data))}
	for _, d := range r.data {
		l = append(l, "+"+strings.TrimPrefix(recContactSetLine(d), "d"))
	}
	return l
}

// recRecordWireContactLive is the contact table's rows by id: the rows recContactBuildBase keys, and no other.
func recRecordWireContactLive(mk []byte, rows []recContactRow) map[string]recContactRow {
	m := map[string]recContactRow{}
	for _, s := range recContactSetFromRows(mk, rows) {
		m[s.ID] = s.Row
	}
	return m
}

var recRecordWireContact = recRecordWireKind[recContactRow]{
	name: "contact",
	decode: func(mk, b []byte) (map[string]recContactRow, map[string]string, error) {
		set, err := recContactSetDecode(mk, b)
		if err != nil {
			return nil, nil, err
		}
		m := make(map[string]recContactRow, len(set))
		for _, s := range set {
			m[s.ID] = s.Row
		}
		return m, recContactSetDigests(mk, set), nil
	},
	live:    recRecordWireContactLive,
	verdict: recContactVerdict,
	del:     func(r recContactRow) string { return r.nid },
	rec:     recRecordWireContactRec,
}

// recRecordWireEventFields is an event's nineteen fields as calendar-rows prints them after `e`, in its order.
func recRecordWireEventFields(r recEventRow) []string {
	f := []string{recWireField(r.uid, true), recWireField(r.deleted, false)}
	for i, v := range r.fields {
		f = append(f, recWireField(v, recEventKinds[3+i] == 'h'))
	}
	return append(f, string(r.reminders), string(r.attendees))
}

// recRecordWireEventLive is the event table's rows by id: the events recEventBuildBase keys, and no other.
func recRecordWireEventLive(mk []byte, rows []recEventRow) map[string]recEventRow {
	m := map[string]recEventRow{}
	for _, r := range rows {
		if !recEventHasUID(r) || recEventIsDeleted(r) {
			continue
		}
		id := hex.EncodeToString(recEventID(mk, r))
		if _, seen := m[id]; !seen {
			m[id] = r
		}
	}
	return m
}

var recRecordWireEvent = recRecordWireKind[recEventRow]{
	name: "event",
	decode: func(mk, b []byte) (map[string]recEventRow, map[string]string, error) {
		set, err := recEventSetDecode(mk, b)
		if err != nil {
			return nil, nil, err
		}
		m := make(map[string]recEventRow, len(set))
		for _, s := range set {
			m[s.ID] = s.Row
		}
		return m, recEventSetDigests(mk, set), nil
	},
	live:    recRecordWireEventLive,
	verdict: recEventVerdict,
	del:     func(r recEventRow) string { return recWireField(r.uid, true) },
	rec:     func(r recEventRow) []string { return []string{strings.Join(recRecordWireEventFields(r), "\t")} },
}

// recRecordWireRead reads dir's <kind>.set and <kind>.del for kind k under mk: the remote rows and digests by id, and
// the deletion ids. A missing file is an empty set; a file that does not read or decode, or a deletion set of another
// kind, is an error. The caller has checked the restore exited 0.
func recRecordWireRead[R any](k recRecordWireKind[R], dir string, mk []byte) (map[string]R, map[string]string,
	map[string]bool, error) {
	rows, digs := map[string]R{}, map[string]string{}
	b, err := os.ReadFile(filepath.Join(dir, k.name+".set"))
	switch {
	case err == nil:
		if rows, digs, err = k.decode(mk, b); err != nil {
			return nil, nil, nil, err
		}
	case !errors.Is(err, os.ErrNotExist):
		return nil, nil, nil, errRecWireRead
	}
	del := recDelSet{Kind: k.name}
	b, err = os.ReadFile(filepath.Join(dir, k.name+".del"))
	switch {
	case err == nil:
		if del, err = recDelDecodeKind(b, k.name); err != nil {
			return nil, nil, nil, err
		}
	case !errors.Is(err, os.ErrNotExist):
		return nil, nil, nil, errRecWireRead
	}
	return rows, digs, recWireDelIDs(del), nil
}

// recRecordWirePlanKind plans kind k at sign-in, under NOWHERE_CONVERGE=1, after the key is written: the verdict, the
// base trim and the two files. It prints the kind's line.
func recRecordWirePlanKind[R any](out io.Writer, k recRecordWireKind[R], plan string, mk []byte, rows []R,
	t recBaseTable, f, setDir string) {
	doubt := func(why string) { fmt.Fprintf(out, "rec plan %s: doubt %s\n", k.name, why) }
	remote, remoteDig, remoteDel, err := recRecordWireRead(k, setDir, mk)
	if err != nil {
		doubt("decode")
		return
	}
	// The sign-in table is both the base and the live table: no local edit exists yet, so a remote value that
	// differs from the table's is a remote edit.
	v, ok := k.verdict(t, t, remoteDig, remoteDel)
	if !ok {
		doubt("decode")
		return
	}
	live := k.live(mk, rows)

	// The remote deletions leave the base: they are deleted by record, not new candidates at the next save.
	trimmed := false
	for id := range remoteDel {
		if _, held := t.IDs[id]; held {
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
	nIns, nRep, nDel, skip := 0, 0, 0, 0
	for _, id := range v.Delete {
		r, held := live[id]
		if !held {
			doubt("write")
			return
		}
		l := k.del(r)
		if strings.Contains(l, "?") {
			skip++
			continue
		}
		fmt.Fprintf(&ops, "d\t%s\n", l)
		nDel++
	}
	emit := func(op byte, ids []string, n *int) {
		for _, id := range ids {
			r, ok := remote[id]
			if !ok {
				continue
			}
			ls := k.rec(r)
			if strings.Contains(strings.Join(ls, "\n"), "?") { // the whole record, before either buffer is written
				skip++
				continue
			}
			fmt.Fprintf(&ops, "%c\t%s\n", op, ls[0])
			for _, c := range ls[1:] {
				fmt.Fprintf(&ops, "%s\n", c)
			}
			fmt.Fprintf(&ins, "%s\t%s\n", id, remoteDig[id])
			*n++
		}
	}
	var rep []string
	for _, id := range v.Remote {
		if _, held := live[id]; held { // a remote edit of a record this phone holds
			rep = append(rep, id)
		}
	}
	emit('r', rep, &nRep)
	emit('i', v.Insert, &nIns)
	if ops.Len() > 0 {
		if publishReceiptFile(plan+".ins", ins.Bytes()) != nil || publishReceiptFile(plan, ops.Bytes()) != nil {
			recWirePlanFiles(plan)
			doubt("write")
			return
		}
	}
	fmt.Fprintf(out, "rec plan %s: insert=%d replace=%d delete=%d skip=%d\n", k.name, nIns, nRep, nDel, skip)
}

// recPlanSigninRecord plans one record kind's merge-in at sign-in (kind contact or event, with that kind's rows), after
// recContactRun or recEventRun has written the base table t to f. It plans with NOWHERE_CONVERGE=1 and NOWHERE_REC_SET
// set only; the kind's earlier plan and key are removed first in any mode.
func recPlanSigninRecord(out io.Writer, kind, bare, pass string, mk []byte, rows any, t recBaseTable, f string) {
	plan, key := recWireFile(bare, pass, kind+"plan"), recWireFile(bare, pass, kind+"key")
	if plan == "" || key == "" || !recRecordWireKindOK(kind) {
		return
	}
	recWirePlanFiles(plan) // a plan is this sign-in's or none
	os.Remove(key)         // a key is this sign-in's or none
	if convergeMode() != cvOn {
		return
	}
	if publishReceiptFile(key, mk) != nil { // the record save reads the key here: it makes no store read
		os.Remove(key)
		fmt.Fprintf(out, "rec plan %s: doubt key\n", kind)
		return
	}
	setDir := os.Getenv("NOWHERE_REC_SET")
	if setDir == "" {
		return
	}
	if os.Getenv("NOWHERE_REC_SET_RC") != "0" {
		fmt.Fprintf(out, "rec plan %s: doubt set\n", kind)
		return
	}
	switch r := rows.(type) {
	case []recContactRow:
		recRecordWirePlanKind(out, recRecordWireContact, plan, mk, r, t, f, setDir)
	case []recEventRow:
		recRecordWirePlanKind(out, recRecordWireEvent, plan, mk, r, t, f, setDir)
	default:
		fmt.Fprintf(out, "rec plan %s: doubt decode\n", kind)
	}
}

// recRecordWireSetIns SETS ins's `<id> TAB <digest>` pairs in the base table f of kind at version v, overwriting a
// held value: an r op moved the record. No .ins file, or no base of that kind and version: nothing to set (no base, no
// merge). A pair that is not two 32-hex values is skipped.
func recRecordWireSetIns(f, ins, kind string, v int) error {
	b, err := os.ReadFile(ins)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var t recBaseTable
	if !convergeRead(f, &t) || t.V != v || t.Kind != kind {
		return nil
	}
	if t.IDs == nil {
		t.IDs = map[string]string{}
	}
	set := 0
	for _, l := range strings.Split(string(b), "\n") {
		p := strings.Split(l, "\t")
		if len(p) != 2 || !recDelValidID(p[0]) || !recDelValidID(p[1]) {
			continue
		}
		if t.IDs[p[0]] != p[1] {
			t.IDs[p[0]] = p[1]
			set++
		}
	}
	if set == 0 {
		return nil
	}
	return convergeWrite(f, t)
}

// ---------------------------------------------------------------------------------------------------
// the login daemon's two verbs
// ---------------------------------------------------------------------------------------------------

// recRecordWireKindOK is whether s names a record kind on the wire.
func recRecordWireKindOK(s string) bool { return s == "contact" || s == "event" }

// recRecordWireVersion is the base table version the kind's sign-in writes: contact v 2, event v 1.
func recRecordWireVersion(kind string) int {
	if kind == "contact" {
		return 2
	}
	return 1
}

// handleGetRecRecordPlan answers "GET-REC-RECORD-PLAN\n<contact|event>\n": that kind's plan as `OK <n>`, n lines and
// `END`, or NONE (no plan, or a refused caller: the blind rule), or ERR (another kind, or the plan did not read).
func handleGetRecRecordPlan(conn net.Conn, r *bufio.Reader, dest string) {
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	line, err := r.ReadString('\n')
	kind := strings.TrimSuffix(line, "\n")
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "get-rec-record-plan")
		return
	}
	if err != nil || len(line) > 8 || !recRecordWireKindOK(kind) {
		fmt.Fprint(os.Stderr, "[logind] get-rec-record-plan: err\n")
		fmt.Fprint(conn, "ERR\n")
		return
	}
	plan := recWireFile(name, pass, kind+"plan")
	if plan == "" {
		discardNoticeRefuse(conn, "get-rec-record-plan")
		return
	}
	b, err := os.ReadFile(plan)
	switch {
	case errors.Is(err, os.ErrNotExist) || (err == nil && len(b) == 0):
		discardNoticeRefuse(conn, "get-rec-record-plan")
	case err != nil || b[len(b)-1] != '\n':
		fmt.Fprint(os.Stderr, "[logind] get-rec-record-plan: err\n")
		fmt.Fprint(conn, "ERR\n")
	default:
		n := bytes.Count(b, []byte("\n"))
		fmt.Fprintf(os.Stderr, "[logind] get-rec-record-plan: %s n=%d\n", kind, n)
		fmt.Fprintf(conn, "OK %d\n%sEND\n", n, b)
	}
}

// handleRecRecordPlanDone answers "REC-RECORD-PLAN-DONE\n<contact|event>\t<ins>\t<rep>\t<del>\t<failed>\n". With
// failed 0 the kind's inserted and replaced records' digests are SET in its base table (the .ins pairs; no key is
// resolved) and the plan goes; with failed above 0 the plan stays and the base does not move. Either is OK. A bad line,
// or a base that did not write, is ERR and keeps the plan. No plan is NONE; a refused caller gets NONE.
func handleRecRecordPlanDone(conn net.Conn, r *bufio.Reader, dest string) {
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	line, err := r.ReadString('\n')
	kind, counts, _ := strings.Cut(line, "\t")
	c, lineOK := recWireCounts(counts)
	if err != nil || len(line) > 72 || !recRecordWireKindOK(kind) {
		lineOK = false
	}
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "rec-record-plan-done")
		return
	}
	if !lineOK {
		fmt.Fprint(os.Stderr, "[logind] rec-record-plan-done: err\n")
		fmt.Fprint(conn, "ERR\n")
		return
	}
	plan := recWireFile(name, pass, kind+"plan")
	if plan == "" {
		discardNoticeRefuse(conn, "rec-record-plan-done")
		return
	}
	if _, err := os.Stat(plan); err != nil {
		discardNoticeRefuse(conn, "rec-record-plan-done")
		return
	}
	if c[3] == 0 {
		if recRecordWireSetIns(recWireFile(name, pass, kind), plan+".ins", kind, recRecordWireVersion(kind)) != nil {
			fmt.Fprint(os.Stderr, "[logind] rec-record-plan-done: err\n")
			fmt.Fprint(conn, "ERR\n")
			return
		}
		recWirePlanFiles(plan)
	}
	fmt.Fprintf(os.Stderr, "[logind] rec-record-plan-done: %s ins=%d rep=%d del=%d failed=%d\n", kind, c[0], c[1], c[2], c[3])
	fmt.Fprint(conn, "OK\n")
}
