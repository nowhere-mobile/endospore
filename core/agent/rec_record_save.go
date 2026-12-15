package main

// NWP-20261229-03 (slice 5 of docs/multi-device-convergence.md, §10 row 5; §8 "Records wired, the save half"; decided
// 2026-12-03, M2; answers 3, 5 and 6 of the 2026-11-17 decision "two phones on one profile, the design questions (six
// answers), and N phones, not two"): THE RECORDS' SAVE, the contact and event twin of the texts' save
// (rec_text_save.go), on the per-record verdict (rec_verdict.go). Behind NOWHERE_CONVERGE=1 (recSaveRun's gate). Store
// I/O is roamd's: this reads and writes local files only.
//
// THE VERB: `rec-save <store> <profile> <pass> contact`, nowhere_db_fix's contacts-rows on stdin, and `... event`,
// calendar-rows on stdin; NOWHERE_REC_SET, NOWHERE_REC_SET_RC and NOWHERE_REC_OUT as for the call kind. Exit codes: 0
// out written, 3 nothing changed (or the flag off), 1 unread or doubt (nothing left written), 2 usage.
//
// THE SESSION'S FILES (written at sign-in, with the flag on, by the sign-in half): the merge key at
// recBaseFile(bare, pass, "contactkey") or "eventkey" (mergeKey(dk), 32 bytes; a missing or short file is `unread
// key`), and the kind's base table, recContactRun's (v 2) or recEventRun's (v 1). A missing table, or one of another
// version or kind, is `doubt no-base`; one older than 90 days is `doubt old-base`.
//
// EACH SAVE: the live rows are keyed as the base read keys them (recContactBuildBase, recEventBuildBase: the same rows
// left out). The restored `<kind>.set` and `<kind>.del` are read only under NOWHERE_REC_SET_RC=0 (else `unread set`).
// Deletion detection runs against the sign-in base (recDelDetect with the restore receipt; only an "ok" verdict
// records), the result is merged with the remote deletion set and pruned at 90 days. The verdict
// (recContactVerdict, recEventVerdict) takes the base, the live table, the remote digests and the merged deletions: a
// deletion wins over a remote edit, and a record both phones changed keeps the remote copy and counts one discard. The
// new set is every id of the verdict's Out, its record from the live rows ('l') or the remote set ('r'). The live
// table, not the published set, goes to the base's ".next": a local edit the remote copy beat is still this phone's
// record, so the next save sees it as unchanged here and does not publish it again.
//
// THE OUT DIRECTORY holds every kind of one `#rec` push (rec_text_save.go's header). This verb writes ONLY its own
// kind's `<kind>.set` and `<kind>.del` there, and its base's ".next"; it never writes or removes another kind's file.
// Both files are written when either differs from what was restored. A failed write puts both back as restored
// (rec_text_save.go's rollback rule), removes the ".next" and exits 1.
//
// THE COMMIT: `rec-save ... commit` (recSaveCommit) renames every kind's ".next" that exists, after the one push.
//
// PRIVACY: no line holds a name, a number, a title, an identity, a digest, a profile or a path. Counts and fixed
// words only.
//
// THE DISCARD NOTICE (NWP-20261230-03, §9.5 "Record kinds, wired"): a save that exits 0 with discards writes the
// count, never a record, to this kind's PENDING file (recDiscardPendingFile): one discard-list line, unit
// "#<kind>:<n>", scope rec, the winner "" (the per-record author is not known: the chooser says "your other device")
// and this phone's label as the loser. This verb reads no store and holds no DK, so it cannot seal; the `#rec` push
// that follows it in roamd's save moves the file into the session's discard list once its head landed
// (recordAfterPush), and seals it into the record notice. Every run removes its kind's pending file on entry, as it
// removes the ".next": a pending count is this save's or none, so a refused push's count is never told twice.

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

// recRecordFold is one kind's save after the shared checks: the live table, the remote digests, and the encoder of the
// set a verdict publishes.
type recRecordFold struct {
	live   recBaseTable
	remote map[string]string
	enc    func(out map[string]byte) []byte
}

// recRecordKind is what differs between the contact and the event save.
type recRecordKind struct {
	kind, key string
	v         int // the base table's version
	// parse reads the tool's rows; ok false is `unread parse`.
	parse func(b []byte) (any, bool)
	// fold keys the parsed rows under mk and decodes the restored set (nil: none restored). err is `doubt decode`.
	fold    func(mk []byte, rows any, set []byte) (recRecordFold, error)
	verdict func(base, live recBaseTable, remote map[string]string, deleted map[string]bool) (recVerdictT, bool)
}

var recRecordContact = recRecordKind{
	kind: "contact", key: "contactkey", v: 2,
	parse: func(b []byte) (any, bool) {
		rows, _, ok := recContactParse(b)
		return rows, ok
	},
	fold: func(mk []byte, rows any, set []byte) (recRecordFold, error) {
		r := rows.([]recContactRow)
		live, _ := recContactBuildBase(mk, r)
		local := map[string]recSetContact{}
		for _, c := range recContactSetFromRows(mk, r) {
			local[c.ID] = c
		}
		var rs []recSetContact
		if set != nil {
			var err error
			if rs, err = recContactSetDecode(mk, set); err != nil {
				return recRecordFold{}, err
			}
		}
		remote := map[string]recSetContact{}
		for _, c := range rs {
			remote[c.ID] = c
		}
		return recRecordFold{live: live, remote: recContactSetDigests(mk, rs), enc: func(out map[string]byte) []byte {
			recs := make([]recSetContact, 0, len(out))
			for id, side := range out {
				if side == 'l' {
					recs = append(recs, local[id])
				} else {
					recs = append(recs, remote[id])
				}
			}
			return recContactSetEncode(recs)
		}}, nil
	},
	verdict: recContactVerdict,
}

var recRecordEvent = recRecordKind{
	kind: "event", key: "eventkey", v: 1,
	parse: func(b []byte) (any, bool) {
		rows, _, ok := recEventParse(b)
		return rows, ok
	},
	fold: func(mk []byte, rows any, set []byte) (recRecordFold, error) {
		live, kept, _ := recEventBuildBase(mk, rows.([]recEventRow))
		local := make(map[string]recSetEvent, len(kept))
		for _, r := range kept {
			id := hex.EncodeToString(recEventID(mk, r))
			local[id] = recSetEvent{ID: id, Row: r}
		}
		var rs []recSetEvent
		if set != nil {
			var err error
			if rs, err = recEventSetDecode(mk, set); err != nil {
				return recRecordFold{}, err
			}
		}
		remote := map[string]recSetEvent{}
		for _, e := range rs {
			remote[e.ID] = e
		}
		return recRecordFold{live: live, remote: recEventSetDigests(mk, rs), enc: func(out map[string]byte) []byte {
			recs := make([]recSetEvent, 0, len(out))
			for id, side := range out {
				if side == 'l' {
					recs = append(recs, local[id])
				} else {
					recs = append(recs, remote[id])
				}
			}
			return recEventSetEncode(recs)
		}}, nil
	},
	verdict: recEventVerdict,
}

// recRecordReadSet reads dir's `<kind>.set` and `<kind>.del` as restored. A missing file is an empty set (set nil); a
// file that does not read, or a deletion set of another kind, is an error.
func recRecordReadSet(dir, kind string) ([]byte, recDelSet, [2]recTextFile, error) {
	var files [2]recTextFile
	del := recDelSet{Kind: kind}
	var set []byte
	for i, n := range []string{kind + ".set", kind + ".del"} {
		b, err := os.ReadFile(filepath.Join(dir, n))
		if errors.Is(err, os.ErrNotExist) {
			files[i] = recTextFile{Name: n}
			continue
		}
		if err != nil {
			return nil, recDelSet{}, files, errRecWireRead
		}
		files[i] = recTextFile{Name: n, Exists: true, Raw: b}
		if i == 0 {
			set = b
		} else if del, err = recDelDecodeKind(b, kind); err != nil {
			return nil, recDelSet{}, files, err
		}
	}
	return set, del, files, nil
}

// recSaveRecord folds this save's contacts or events into `#rec` (the header's rules). f is the kind's base table.
func recSaveRecord(out io.Writer, k recRecordKind, bare, pass, f string, in io.Reader) int {
	if f != "" {
		os.Remove(f + ".next") // a pending base is this save's or none
	}
	if pf := recDiscardPendingFile(bare, pass, k.kind); pf != "" {
		os.Remove(pf) // a pending discard count is this save's or none
	}
	say := func(w string) int {
		fmt.Fprintf(out, "rec save %s: %s\n", k.kind, w)
		return 1
	}
	b, err := io.ReadAll(io.LimitReader(in, recBaseMaxInput+1))
	if err != nil || len(b) > recBaseMaxInput {
		return say("unread parse")
	}
	if len(b) == 0 {
		return say("unread empty")
	}
	rows, ok := k.parse(b)
	if !ok {
		return say("unread parse")
	}
	var tb recBaseTable
	if f == "" || !convergeRead(f, &tb) || tb.V != k.v || tb.Kind != k.kind {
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
		return say("unread set")
	}
	if outDir == "" {
		return say("doubt out")
	}
	keyF := recBaseFile(bare, pass, k.key)
	mk, err := os.ReadFile(keyF) // the session's merge key, never the store (RF-001)
	if keyF == "" || err != nil || len(mk) != 32 {
		return say("unread key")
	}
	setB, remoteDel, files, err := recRecordReadSet(setDir, k.kind)
	if err != nil {
		return say("doubt decode")
	}
	fd, err := k.fold(mk, rows, setB)
	if err != nil {
		return say("doubt decode")
	}

	liveIDs := make(map[string]bool, len(fd.live.IDs))
	for id := range fd.live.IDs {
		liveIDs[id] = true
	}
	del, _ := recTextDetect(out, k.kind, tb, liveIDs, haveRestoreReceipt(profileRefV2(bare, pass)), remoteDel, now)
	v, ok := k.verdict(tb, fd.live, fd.remote, recWireDelIDs(del))
	if !ok {
		return say("doubt no-base")
	}
	fmt.Fprintln(out, recVerdictLine(k.kind, v))
	enc := [2][]byte{fd.enc(v.Out), recDelEncode(del)}
	same := true
	for i, rf := range files {
		if !rf.Exists || !bytes.Equal(enc[i], rf.Raw) {
			same = false
		}
	}
	if same {
		fmt.Fprintf(out, "rec save %s: unchanged\n", k.kind)
		return 3
	}

	if !recRecordPublish(outDir, files, enc, func() error { return convergeWrite(f+".next", fd.live) }) {
		os.Remove(f + ".next")
		return say("unread write")
	}
	if len(v.Discard) > 0 && recDiscardPendingWrite(bare, pass, k.kind, v.Discard) != nil {
		fmt.Fprintf(out, "rec save %s: discard notice not pending (could not write)\n", k.kind)
	}
	fmt.Fprintf(out, "rec save %s: out=%d del=%d discard=%d\n", k.kind, len(v.Out), len(del.Del), len(v.Discard))
	return 0
}

// recDiscardPendingFile is kind's pending discard count, beside the session's discard list; "" when there is no
// state directory (never a relative path).
func recDiscardPendingFile(bare, pass, kind string) string {
	f := discardListFile(bare, pass)
	if f == "" {
		return ""
	}
	return f + ".rec-" + kind
}

// recDiscardPendingWrite writes kind's pending file for the verdict's discarded ids: one line in
// convergeAppendDiscards' format, "#<kind>:<n>" with n the number of ids (capped at discardNoticeRecordMax; no id is
// written), scope rec, this minute, the winner "" and this phone's label. Temp and rename, 0600.
func recDiscardPendingWrite(bare, pass, kind string, discard []string) error {
	f := recDiscardPendingFile(bare, pass, kind)
	if f == "" {
		return errors.New("no state directory")
	}
	n := len(discard)
	if n > discardNoticeRecordMax {
		n = discardNoticeRecordMax
	}
	e, ok := discardNoticeRecordEntry(kind, n, "", deviceLabel(), discardNoticeNow().Unix()/60)
	if !ok {
		return errors.New("no entry")
	}
	w, _ := json.Marshal(e.W)
	l, _ := json.Marshal(e.L)
	return publishReceiptFile(f, []byte(fmt.Sprintf("%s\trec\t%d\t%s\t%s\n", e.U, e.T, w, l)))
}

// recRecordPublish is recTextPublish's rule for one kind's two files: rollback copies of the restored files first (a
// failed copy changes no out file), then each replace, then pending; a failure puts each file back as restored (an
// existing one from its rollback copy, one restored absent removed only when this run wrote it). The rollback copies
// never outlive the call. It returns true when every write landed.
func recRecordPublish(outDir string, restored [2]recTextFile, enc [2][]byte, pending func() error) bool {
	var rb [2]string
	defer func() {
		for _, f := range rb {
			if f != "" {
				os.Remove(f)
			}
		}
	}()
	for i, f := range restored {
		if !f.Exists {
			continue
		}
		rb[i] = recTextRollbackName(outDir, f.Name)
		if publishReceiptFile(rb[i], f.Raw) != nil {
			return false
		}
	}
	var wrote [2]bool
	failed := false
	for i, f := range restored {
		if publishReceiptFile(filepath.Join(outDir, f.Name), enc[i]) != nil {
			failed = true
			break
		}
		wrote[i] = true
	}
	if !failed && pending() == nil {
		return true
	}
	for i, f := range restored {
		p := filepath.Join(outDir, f.Name)
		switch {
		case f.Exists:
			if os.Rename(rb[i], p) == nil {
				rb[i] = ""
			}
		case wrote[i]:
			os.Remove(p)
		}
	}
	return false
}
