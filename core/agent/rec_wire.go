package main

// NWP-20261225-03 (slice 3 wired, the agent half; docs/multi-device-convergence.md §6.3 "Slice 3 wired" and §7.3
// "Wired for the call log"): the call log's `#rec` merge, wired on the pure functions of rec_call.go and rec_del.go.
// Behind NOWHERE_CONVERGE=1 for the two roamd verbs. Store I/O is roamd's: every function here reads and writes local
// files only.
//
// THE #rec SCOPE: `<name>#rec` is an ordinary small scope that roamd pushes and restores with the agent's own `push`
// and `restore` verbs. Its directory holds call.set (recSetEncode's bytes) and call.del (recDelEncode's bytes). A
// missing file is an empty set, but only after a restore that exited 0: roamd passes that exit code as
// NOWHERE_REC_SET_RC, and any value other than "0" (unset included) is an unread set, so nothing is planned or
// recorded.
//
// SIGN-IN (recPlanSigninCall, from recBaseRun after the call base table is written): the live rows, the remote set
// and the remote deletion ids give recPlanCall's plan. The plan's op lines go to recBaseFile(bare, pass, "callplan")
// and the inserted records' `<id> TAB <digest>` pairs to that path + ".ins". The remote deletion ids leave the base
// table: those calls are already deleted by record, so they are not new deletion candidates at the next save.
//
// THE PLAN WIRE (the login daemon; the chooser applies the plan through the call-log provider):
//
//	GET-REC-PLAN\n                              -> NONE\n | OK <n>\n, n op lines, END\n
//	REC-PLAN-DONE\n<ins>\t<del>\t<flg>\t<failed>\n -> OK\n | ERR\n | NONE\n (a refused caller)
//
// An op line is TAB-separated, in `nowhere_db_fix calllog-rows` encoding: `i <number> <date> <duration> <type> <new>
// <is_read>`, `d <number> <date> <duration> <type>`, `f <number> <date> <duration> <type> <new> <is_read>`, in the
// order d, f, i. A record with a `?` field is never in the plan. The login daemon has no NOWHERE_CONVERGE, so both
// verbs find the files through recWireFile, the flag-free twin of recBaseFile, and the files alone gate them.
//
// EACH SAVE (rec-save <store> <profile> <pass> call, rows on stdin): deletion detection against the sign-in base
// (recDelDetect; only an "ok" verdict records), the merge with the remote deletion set, the prune at 90 days and the
// union plan give the new call.set and call.del in NOWHERE_REC_OUT, and the live rows' table goes to the base path +
// ".next". roamd pushes NOWHERE_REC_OUT as `<name>#rec` and only then runs `rec-save ... commit`, which renames ".next"
// over the base. So the base advances only after the push. Since NWP-20261228-05 the out dir carries every kind of one
// push (`rec-save ... sms` writes the texts' files beside call.set, rec_text_save.go) and the commit advances every
// kind's ".next" that exists. Exit codes: 0 out written, 3 nothing changed or the flag off, 1 unread or doubt (nothing
// written), 2 usage.
//
// THE SESSION KEY (RF-001): rec-save makes no store read, so it cannot resolve the DK. At sign-in, with the flag on,
// recPlanSigninCall writes the merge key (mergeKey(dk), not the DK) to recBaseFile(bare, pass, "callkey"), 0600, beside
// the base table. That file is on the state tmpfs, in restore-receipts/converge: roamd parks that directory at every
// sign-in and removes it at the session end, and power-off wipes the tmpfs. rec-save reads the key from there; a
// missing or short key file is `unread key`, exit 1, nothing written.
//
// PRIVACY: no line holds a number, an identity, a digest, a profile or a path. Counts and fixed words only. The plan
// wire carries the call fields the chooser needs to apply the plan; no log line copies them.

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

// recWireNow is the current unix minute. A var, so tests set the clock.
var recWireNow = func() int64 { return time.Now().Unix() / 60 }

// recWireFile is recBaseFile's path whatever this process's NOWHERE_CONVERGE says: the login daemon has no flag and
// reads the files the sign-in wrote. "" when there is no state tmpfs.
func recWireFile(bare, pass, kind string) string {
	d := restoreReceiptDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "converge", "rec", convergeKey(convergeSessionKey(bare, pass), kind))
}

// recWireField prints one field in `nowhere_db_fix calllog-rows` encoding. number: lower-case hex, `x` empty, `-`
// NULL; an integer: its decimal bytes, `-` NULL, `?` a non-integer.
func recWireField(f recField, number bool) string {
	switch {
	case f.class == 'n':
		return "-"
	case f.class == 'q':
		return "?"
	case number && len(f.b) == 0:
		return "x"
	case number:
		return hex.EncodeToString(f.b)
	}
	return string(f.b)
}

// recWireIdentity is a row's four identity fields as printed, joined by TAB: the handle a live row has in the plan.
func recWireIdentity(r recCallRow) string {
	return strings.Join([]string{recWireField(r.number, true), recWireField(r.date, false),
		recWireField(r.duration, false), recWireField(r.typ, false)}, "\t")
}

// recWireFlags is a new and an is_read field as printed, joined by TAB.
func recWireFlags(n, rd recField) string {
	return recWireField(n, false) + "\t" + recWireField(rd, false)
}

// recWireSet is a `#rec` directory as read: the call set and the deletion set, and the bytes they were read from
// (nil for a missing file).
type recWireSet struct {
	Calls          []recSetCall
	Del            recDelSet
	RawSet, RawDel []byte
}

var errRecWireRead = errors.New("rec wire: a set file did not read")

// recWireReadSet reads dir's call.set and call.del under mk. A missing file is an empty set; a file that does not
// read or decode, or a call.del of another kind (recDelDecodeKind), is an error. The caller has checked the restore
// exited 0.
func recWireReadSet(dir string, mk []byte) (recWireSet, error) {
	s := recWireSet{Del: recDelSet{Kind: "call"}}
	b, err := os.ReadFile(filepath.Join(dir, "call.set"))
	switch {
	case err == nil:
		if s.Calls, err = recSetDecode(mk, b); err != nil {
			return recWireSet{}, err
		}
		s.RawSet = b
	case !errors.Is(err, os.ErrNotExist):
		return recWireSet{}, errRecWireRead
	}
	b, err = os.ReadFile(filepath.Join(dir, "call.del"))
	switch {
	case err == nil:
		if s.Del, err = recDelDecodeKind(b, "call"); err != nil {
			return recWireSet{}, err
		}
		s.RawDel = b
	case !errors.Is(err, os.ErrNotExist):
		return recWireSet{}, errRecWireRead
	}
	return s, nil
}

// recWireDelIDs is a deletion set's ids as recPlanCall's `deleted`.
func recWireDelIDs(s recDelSet) map[string]bool {
	m := make(map[string]bool, len(s.Del))
	for _, e := range s.Del {
		m[e.ID] = true
	}
	return m
}

// recWireLive is one recPlanLive a row: H its identity as printed, ID hex(callID).
func recWireLive(mk []byte, rows []recCallRow) []recPlanLive {
	live := make([]recPlanLive, 0, len(rows))
	for _, r := range rows {
		live = append(live, recPlanLive{H: recWireIdentity(r), ID: hex.EncodeToString(callID(mk, r)), Row: r})
	}
	return live
}

// recWirePlanFiles removes a session's plan and its .ins pairs, and (NWP-20261224-56) a save's pending plan.
func recWirePlanFiles(plan string) {
	for _, x := range []string{"", ".ins", ".next", ".ins.next"} {
		os.Remove(plan + x)
	}
}

// recPlanSigninCall plans the call log's merge-in at sign-in, after recBaseRun has written the base table t to f. It
// runs with NOWHERE_CONVERGE=1 and NOWHERE_REC_SET set only; an earlier plan is removed first in any case.
func recPlanSigninCall(out io.Writer, bare, pass string, mk []byte, rows []recCallRow, t recBaseTable, f string) {
	plan := recBaseFile(bare, pass, "callplan")
	if plan == "" {
		return
	}
	recWirePlanFiles(plan) // a plan is this sign-in's or none
	key := recBaseFile(bare, pass, "callkey")
	os.Remove(key) // a key is this sign-in's or none
	if !recOn() {
		return
	}
	if publishReceiptFile(key, mk) != nil { // rec-save reads the key here: it makes no store read (RF-001)
		os.Remove(key)
		fmt.Fprintln(out, "rec plan call: doubt key")
		return
	}
	setDir := os.Getenv("NOWHERE_REC_SET")
	if setDir == "" {
		return
	}
	if os.Getenv("NOWHERE_REC_SET_RC") != "0" {
		fmt.Fprintln(out, "rec plan call: doubt set")
		return
	}
	set, err := recWireReadSet(setDir, mk)
	if err != nil {
		fmt.Fprintln(out, "rec plan call: doubt decode")
		return
	}
	remoteDel := recWireDelIDs(set.Del)
	p := recPlanCall(recWireLive(mk, rows), set.Calls, remoteDel)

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
		fmt.Fprintln(out, "rec plan call: doubt write")
		return
	}

	var ops, ins bytes.Buffer
	nIns, nDel, nFlg, skip := 0, 0, 0, 0
	seen := map[string]bool{}
	for _, h := range p.Delete { // two live rows of one identity share a handle: one op deletes both
		if seen["d"+h] {
			continue
		}
		seen["d"+h] = true
		if strings.Contains(h, "?") {
			skip++
			continue
		}
		fmt.Fprintf(&ops, "d\t%s\n", h)
		nDel++
	}
	for _, fl := range p.Flags {
		l := recWireJoin(fl.H, recWireFlags(fl.New, fl.IsRead))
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
		l := recWireJoin(recWireIdentity(r.Row), recWireFlags(r.Row.isNew, r.Row.isRead))
		if strings.Contains(l, "?") {
			skip++
			continue
		}
		id, _ := hex.DecodeString(r.ID)
		fmt.Fprintf(&ops, "i\t%s\n", l)
		fmt.Fprintf(&ins, "%s\t%s\n", r.ID, hex.EncodeToString(recDigest(mk, id, r.Row)))
		nIns++
	}
	if ops.Len() > 0 {
		if publishReceiptFile(plan+".ins", ins.Bytes()) != nil || publishReceiptFile(plan, ops.Bytes()) != nil {
			recWirePlanFiles(plan)
			fmt.Fprintln(out, "rec plan call: doubt write")
			return
		}
	}
	fmt.Fprintf(out, "rec plan call: insert=%d delete=%d flags=%d dup=%d skip=%d\n", nIns, nDel, nFlg, p.Dup, skip)
}

// recWireJoin joins two TAB-separated parts.
func recWireJoin(a, b string) string { return a + "\t" + b }

// ---------------------------------------------------------------------------------------------------
// the login daemon's two verbs
// ---------------------------------------------------------------------------------------------------

// handleGetRecPlan answers "GET-REC-PLAN\n": the session's plan as `OK <n>`, n op lines and `END`, or NONE (no plan,
// or a refused caller: the blind rule), or ERR (the plan did not read).
func handleGetRecPlan(conn net.Conn, dest string) {
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "get-rec-plan")
		return
	}
	plan := recWireFile(name, pass, "callplan")
	if plan == "" {
		discardNoticeRefuse(conn, "get-rec-plan")
		return
	}
	b, err := os.ReadFile(plan)
	switch {
	case errors.Is(err, os.ErrNotExist) || (err == nil && len(b) == 0):
		discardNoticeRefuse(conn, "get-rec-plan")
	case err != nil || b[len(b)-1] != '\n':
		fmt.Fprint(os.Stderr, "[logind] get-rec-plan: err\n")
		fmt.Fprint(conn, "ERR\n")
	default:
		n := bytes.Count(b, []byte("\n"))
		fmt.Fprintf(os.Stderr, "[logind] get-rec-plan: n=%d\n", n)
		fmt.Fprintf(conn, "OK %d\n%sEND\n", n, b)
	}
}

// recWireCounts parses "<ins>\t<del>\t<flg>\t<failed>": four decimal counts, nothing else.
func recWireCounts(line string) ([4]uint64, bool) {
	var c [4]uint64
	f := strings.Split(strings.TrimSuffix(line, "\n"), "\t")
	if len(f) != 4 {
		return c, false
	}
	for i, s := range f {
		if s == "" || len(s) > 9 || strings.Trim(s, "0123456789") != "" {
			return c, false
		}
		v, err := strconv.ParseUint(s, 10, 64)
		if err != nil {
			return c, false
		}
		c[i] = v
	}
	return c, true
}

// recWireReport is a call or text plan's report: the four counts and, since NWP-20261224-56, a fifth, how many of the plan's inserts
// the chooser found when it looked them up again. Where the phone's SIM belongs to another profile, Android refuses the
// chooser the call log and the texts without an error (an empty look-up, a uri ending in /0), so "inserted" alone is no
// evidence. Every insert that was not found counts as failed; without the fifth count, every insert.
func recWireReport(line, plan string) ([4]uint64, bool) {
	line = strings.TrimSuffix(line, "\n")
	var seen uint64
	if strings.Count(line, "\t") == 4 {
		i := strings.LastIndexByte(line, '\t')
		s, ok := recWireCounts("0\t0\t0" + line[i:])
		if !ok {
			return s, false
		}
		seen, line = s[3], line[:i]
	}
	c, ok := recWireCounts(line)
	if plan != "" {
		b, _ := os.ReadFile(plan + ".ins")
		if n := uint64(bytes.Count(b, []byte("\n"))); ok && c[3] == 0 && seen != n {
			if c[3] = 1; seen < n { // more than were planned: a report about another plan
				c[3] = n - seen
			}
		}
	}
	return c, ok
}

// handleRecPlanDone answers "REC-PLAN-DONE\n<ins>\t<del>\t<flg>\t<failed>\n" (recWireCounts). With failed 0 the
// inserted calls join the base table (their .ins pairs; no key is resolved), so a call the user deletes after the apply
// is recorded at the next save. Then both plan files go and the reply is OK. A bad line, or a base that did not write, is
// ERR and keeps the plan for a retry. A refused caller gets NONE. The chooser's fifth count (recWireReport) is a bad line
// here until the step that applies the plans by it (docs/multi-device-convergence.md, "What a DONE line proves").
func handleRecPlanDone(conn net.Conn, r *bufio.Reader, dest string) {
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	line, err := r.ReadString('\n')
	c, lineOK := recWireCounts(line)
	if err != nil || len(line) > 64 {
		lineOK = false
	}
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "rec-plan-done")
		return
	}
	plan := recWireFile(name, pass, "callplan")
	if !lineOK || plan == "" {
		fmt.Fprint(os.Stderr, "[logind] rec-plan-done: err\n")
		fmt.Fprint(conn, "ERR\n")
		return
	}
	failed := c[3]
	if failed == 0 {
		if recWireAddIns(recWireFile(name, pass, "call"), plan+".ins", "call") != nil {
			fmt.Fprint(os.Stderr, "[logind] rec-plan-done: err\n")
			fmt.Fprint(conn, "ERR\n")
			return
		}
	}
	recWirePlanFiles(plan)
	fmt.Fprintf(os.Stderr, "[logind] rec-plan-done: ins=%d del=%d flg=%d failed=%d\n", c[0], c[1], c[2], c[3])
	fmt.Fprint(conn, "OK\n")
}

// recWireAddIns adds ins's `<id> TAB <digest>` pairs to the base table f of kind (call; since NWP-20261228-04 also sms
// and mms, rec_text_wire.go). No pairs, no .ins file or no base of that kind: nothing to add (no base, no merge). A
// pair that is not two 32-hex values is skipped.
func recWireAddIns(f, ins, kind string) error {
	b, err := os.ReadFile(ins)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var t recBaseTable
	if !convergeRead(f, &t) || t.V != 1 || t.Kind != kind {
		return nil
	}
	if t.IDs == nil {
		t.IDs = map[string]string{}
	}
	added := 0
	for _, l := range strings.Split(string(b), "\n") {
		p := strings.Split(l, "\t")
		if len(p) != 2 || !recDelValidID(p[0]) || !recDelValidID(p[1]) {
			continue
		}
		if _, held := t.IDs[p[0]]; !held {
			t.IDs[p[0]] = p[1]
			added++
		}
	}
	if added == 0 {
		return nil
	}
	return convergeWrite(f, t)
}

// ---------------------------------------------------------------------------------------------------
// rec-save: the fold at each save, and the commit after the push
// ---------------------------------------------------------------------------------------------------

// recSaveRun is the rec-save verb: args are <store> <profile> <pass> <call|sms|contact|event|commit|stamp>. It returns the
// exit code (the header's list). The sms kind is recSaveText (rec_text_save.go), both text kinds from one sms-rows
// stdin; the contact and event kinds are recSaveRecord (rec_record_save.go, NWP-20261229-03).
func recSaveRun(args []string, in io.Reader, out io.Writer) int {
	if !recOn() {
		return 3
	}
	if len(args) != 4 || strings.Contains(args[1], "#") || (args[3] != "call" && args[3] != "sms" && args[3] != "contact" &&
		args[3] != "event" && args[3] != "commit" && args[3] != "stamp") {
		fmt.Fprintln(out, "rec save: refused (usage: rec-save <store> <profile> <pass> <call|sms|contact|event|commit|stamp>)")
		return 2
	}
	base, bare, pass := args[0], args[1], args[2]
	f := recBaseFile(bare, pass, "call")
	_ = base // store I/O is roamd's: rec-save reads local files only
	switch args[3] {
	case "commit":
		rc := recSaveCommit(out, f, recBaseFile(bare, pass, "sms"), recBaseFile(bare, pass, "mms"),
			recBaseFile(bare, pass, "contact"), recBaseFile(bare, pass, "event"))
		if rc == 0 { // NWP-20261224-56: the set the plans were made against landed
			for _, k := range []string{"call", "sms", "mms", "contact", "event"} {
				recPlanReady(recBaseFile(bare, pass, k+"plan"))
				recMergedPut(bare, pass, k)
			}
		}
		return rc
	case "stamp": // NWP-20261224-56 (rec_beside.go)
		return recSaveStamp(out, bare, pass, in)
	case "contact":
		return recSaveRecord(out, recRecordContact, bare, pass, recBaseFile(bare, pass, "contact"), in)
	case "event":
		return recSaveRecord(out, recRecordEvent, bare, pass, recBaseFile(bare, pass, "event"), in)
	case "sms":
		return recSaveText(out, bare, pass, recBaseFile(bare, pass, "textkey"), recBaseFile(bare, pass, "sms"),
			recBaseFile(bare, pass, "mms"), in)
	}
	return recSaveCall(out, bare, pass, recBaseFile(bare, pass, "callkey"), f, in)
}

// recSaveCommit renames every pending base over its base (fs: the call, sms, mms, contact and event base tables, in
// that order): the one push of `#rec` has landed. A base with no ".next" is skipped. `ok n=<k>` names how many
// advanced, `none` that none was pending; a rename or a stat that fails stops at that base, prints `failed` and leaves
// the rest pending for a later commit.
func recSaveCommit(out io.Writer, fs ...string) int {
	n := 0
	for _, f := range fs {
		if f == "" {
			continue
		}
		if _, err := os.Stat(f + ".next"); errors.Is(err, os.ErrNotExist) {
			continue
		} else if err != nil || os.Rename(f+".next", f) != nil {
			fmt.Fprintln(out, "rec save commit: failed")
			return 1
		}
		n++
	}
	if n == 0 {
		fmt.Fprintln(out, "rec save commit: none")
		return 0
	}
	fmt.Fprintf(out, "rec save commit: ok n=%d\n", n)
	return 0
}

// recSaveCall folds this save's call log into `#rec`.
// keyF is the session's merge key (recPlanSigninCall writes it at sign-in); f is the base table.
func recSaveCall(out io.Writer, bare, pass, keyF, f string, in io.Reader) int {
	if f != "" {
		os.Remove(f + ".next") // a pending base is this save's or none
	}
	say := func(w string) int {
		fmt.Fprintf(out, "rec save call: %s\n", w)
		return 1
	}
	b, err := io.ReadAll(io.LimitReader(in, recBaseMaxInput+1))
	if err != nil || len(b) > recBaseMaxInput {
		return say("unread parse")
	}
	if len(b) == 0 {
		return say("unread empty")
	}
	rows, ok := parseCallRows(b)
	if !ok {
		return say("unread parse")
	}
	var tb recBaseTable
	if f == "" || !convergeRead(f, &tb) || tb.V != 1 || tb.Kind != "call" {
		return say("doubt no-base")
	}
	st, err := os.Stat(f)
	if err != nil {
		return say("doubt no-base")
	}
	now := recWireNow()
	if recDelBaseTooOld(st.ModTime().Unix()/60, now) {
		return say("doubt old-base")
	}
	setDir, outDir := os.Getenv("NOWHERE_REC_SET"), os.Getenv("NOWHERE_REC_OUT")
	if setDir == "" || os.Getenv("NOWHERE_REC_SET_RC") != "0" {
		return say("doubt set")
	}
	if outDir == "" {
		return say("doubt out")
	}
	mk, err := os.ReadFile(keyF) // the session's merge key, never the store (RF-001)
	if keyF == "" || err != nil || len(mk) != 32 {
		return say("unread key")
	}
	set, err := recWireReadSet(setDir, mk)
	if err != nil {
		return say("doubt decode")
	}

	live := recWireLive(mk, rows)
	liveIDs := make(map[string]bool, len(live))
	for _, l := range live {
		liveIDs[l.ID] = true
	}
	// The candidates whatever the verdict (the line's would=); recDelDetect decides whether they are recorded.
	var cands []recDelEntry
	for id := range tb.IDs {
		if !liveIDs[id] {
			cands = append(cands, recDelEntry{ID: id, T: now})
		}
	}
	sort.Slice(cands, func(i, j int) bool { return cands[i].ID < cands[j].ID })
	_, verdict := recDelDetect(tb, liveIDs, true, haveRestoreReceipt(profileRefV2(bare, pass)), now)
	fmt.Fprintln(out, recDelLine("call", verdict, len(cands), len(tb.IDs)))
	var recorded []recDelEntry
	if verdict == "ok" {
		recorded = cands
	}
	del := recDelPrune(recDelMerge(set.Del, recDelSet{Kind: "call", Del: recorded}), now)
	p := recPlanCall(live, set.Calls, recWireDelIDs(del))
	outB, delB := recSetEncode(p.Out), recDelEncode(del)
	if bytes.Equal(outB, set.RawSet) && bytes.Equal(delB, set.RawDel) {
		fmt.Fprintln(out, "rec save call: unchanged")
		return 3
	}

	next := f + ".next"
	nt, _ := buildCallBaseMK(mk, rows)
	setF, delF := filepath.Join(outDir, "call.set"), filepath.Join(outDir, "call.del")
	if publishReceiptFile(setF, outB) != nil || publishReceiptFile(delF, delB) != nil || convergeWrite(next, nt) != nil {
		os.Remove(setF)
		os.Remove(delF)
		os.Remove(next)
		return say("unread write")
	}
	fmt.Fprintf(out, "rec save call: out=%d recorded=%d del=%d\n", len(p.Out), len(recorded), len(del.Del))
	return 0
}
