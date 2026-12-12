package main

// NWP-20261228-05 (slice 4 of docs/multi-device-convergence.md, §10 row 4; §6.3 "Texts wired, the save half"; decided
// 2026-12-03, M2): THE TEXTS' SAVE, the SMS and MMS twin of recSaveCall (rec_wire.go), rule for rule. Behind
// NOWHERE_CONVERGE=1 (recSaveRun's gate). Store I/O is roamd's: this reads and writes local files only.
//
// THE VERB: `rec-save <store> <profile> <pass> sms`, nowhere_db_fix's sms-rows on stdin (both kinds in one stream,
// recSmsParse), NOWHERE_REC_SET, NOWHERE_REC_SET_RC and NOWHERE_REC_OUT as for the call kind. Exit codes: 0 out
// written, 3 nothing changed (or the flag off), 1 unread or doubt (nothing written), 2 usage.
//
// THE SESSION'S FILES (written at sign-in, with the flag on, by the sign-in half): the merge key at
// recBaseFile(bare, pass, "textkey") (mergeKey(dk), 32 bytes; a missing or short file is `unread key`), and the two base
// tables recSmsRun writes at recBaseFile(bare, pass, "sms") and "mms". Either table missing is `doubt no-base`; either
// older than 90 days is `doubt old-base`.
//
// EACH KIND, as the call kind: deletion detection against its own base (recDelDetect; only an "ok" verdict records, and
// one kind's verdict never licenses the other's candidates), the merge with the remote deletion set, the prune at 90
// days and the union plan (recPlanSms, recPlanMms). The live MMS identities include every media MMS, so an MMS the
// encoder holds out of mms.set (recMmsSetEncode, v1 carries no part files) is never a deletion candidate: it is held,
// counted in `held=`, and never recorded deleted by its absence from the set.
//
// THE OUT DIRECTORY holds every kind of one `#rec` push: roamd copies the restored set into it first, then runs each
// kind's rec-save. This verb writes ONLY sms.set, sms.del, mms.set and mms.del there, and each base's ".next"; it never
// writes or removes another kind's file. All four files are written when anything changed. A failed write puts each of
// the four back as it was restored (the restored bytes, or no file when none was restored), through rollback copies
// made in the out directory before the first replace, so the rollback never needs new space; then both ".next" go and
// the exit is 1. So a failed text save never takes the restored texts out of a push the call kind still makes.
//
// THE COMMIT: `rec-save ... commit` (recSaveCommit) renames every kind's ".next" that exists, after the one push.
//
// PRIVACY: no line holds a body, an address, an identity, a digest, a profile or a path. Counts and fixed words only.

import (
	"bytes"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
)

// recTextFile is one of the four text files of a `#rec` directory as restored: whether it was there and its bytes.
type recTextFile struct {
	Name   string
	Exists bool
	Raw    []byte
}

// recTextSetDir is a `#rec` directory's text half as read: both kinds' records and deletion sets, and the four files.
type recTextSetDir struct {
	Sms            []recSetSms
	Mms            []recSetMms
	SmsDel, MmsDel recDelSet
	Files          [4]recTextFile // sms.set, sms.del, mms.set, mms.del
}

// recTextFileNames is the four files this verb owns, in recTextSetDir.Files' order.
var recTextFileNames = [4]string{"sms.set", "sms.del", "mms.set", "mms.del"}

// recTextReadSet reads dir's four text files under mk. A missing file is an empty set; a file that does not read or
// decode, or a deletion set of another kind (recDelDecodeKind), is an error. The caller has checked the restore exited 0.
func recTextReadSet(dir string, mk []byte) (recTextSetDir, error) {
	s := recTextSetDir{SmsDel: recDelSet{Kind: "sms"}, MmsDel: recDelSet{Kind: "mms"}}
	for i, n := range recTextFileNames {
		b, err := os.ReadFile(filepath.Join(dir, n))
		if errors.Is(err, os.ErrNotExist) {
			s.Files[i] = recTextFile{Name: n}
			continue
		}
		if err != nil {
			return recTextSetDir{}, errRecWireRead
		}
		s.Files[i] = recTextFile{Name: n, Exists: true, Raw: b}
		switch n {
		case "sms.set":
			s.Sms, err = recSmsSetDecode(mk, b)
		case "sms.del":
			s.SmsDel, err = recDelDecodeKind(b, "sms")
		case "mms.set":
			s.Mms, err = recMmsSetDecode(mk, b)
		case "mms.del":
			s.MmsDel, err = recDelDecodeKind(b, "mms")
		}
		if err != nil {
			return recTextSetDir{}, err
		}
	}
	return s, nil
}

// recTextReadBase reads one text kind's base table f: v 1, of kind, and its age in unix minutes. ok false: no base.
func recTextReadBase(f, kind string) (recBaseTable, int64, bool) {
	var t recBaseTable
	if f == "" || !convergeRead(f, &t) || t.V != 1 || t.Kind != kind {
		return recBaseTable{}, 0, false
	}
	st, err := os.Stat(f)
	if err != nil {
		return recBaseTable{}, 0, false
	}
	return t, st.ModTime().Unix() / 60, true
}

// recTextCands is every base id the live ids lack, at t = now, sorted: the candidates whatever the verdict.
func recTextCands(base recBaseTable, live map[string]bool, now int64) []recDelEntry {
	var c []recDelEntry
	for id := range base.IDs {
		if !live[id] {
			c = append(c, recDelEntry{ID: id, T: now})
		}
	}
	sort.Slice(c, func(i, j int) bool { return c[i].ID < c[j].ID })
	return c
}

// recTextDetect is one kind's deletion step: it prints recDelLine and returns the merged, pruned deletion set and the
// count this save recorded (only on an "ok" verdict).
func recTextDetect(out io.Writer, kind string, base recBaseTable, live map[string]bool, receipt bool, remote recDelSet, now int64) (recDelSet, int) {
	cands := recTextCands(base, live, now)
	_, verdict := recDelDetect(base, live, true, receipt, now)
	fmt.Fprintln(out, recDelLine(kind, verdict, len(cands), len(base.IDs)))
	var recorded []recDelEntry
	if verdict == "ok" {
		recorded = cands
	}
	return recDelPrune(recDelMerge(remote, recDelSet{Kind: kind, Del: recorded}), now), len(recorded)
}

// recSaveText folds this save's SMS and MMS into `#rec` (the header's rules). keyF is the session's merge key, fs and
// fm the two base tables.
func recSaveText(out io.Writer, bare, pass, keyF, fs, fm string, in io.Reader) int {
	for _, f := range []string{fs, fm} {
		if f != "" {
			os.Remove(f + ".next") // a pending base is this save's or none
		}
	}
	say := func(w string) int {
		fmt.Fprintf(out, "rec save sms: %s\n", w)
		return 1
	}
	b, err := io.ReadAll(io.LimitReader(in, recBaseMaxInput+1))
	if err != nil || len(b) > recBaseMaxInput {
		return say("unread parse")
	}
	if len(b) == 0 {
		return say("unread empty")
	}
	sms, mms, ok := recSmsParse(b)
	if !ok {
		return say("unread parse")
	}
	ts, ageS, okS := recTextReadBase(fs, "sms")
	tm, ageM, okM := recTextReadBase(fm, "mms")
	if !okS || !okM {
		return say("doubt no-base")
	}
	now := recWireNow()
	if recDelBaseTooOld(ageS, now) || recDelBaseTooOld(ageM, now) {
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
	set, err := recTextReadSet(setDir, mk)
	if err != nil {
		return say("doubt decode")
	}

	receipt := haveRestoreReceipt(profileRefV2(bare, pass))
	liveS := make([]recPlanLiveSms, 0, len(sms))
	idsS := make(map[string]bool, len(sms))
	for _, r := range sms {
		id := hex.EncodeToString(recSmsID(mk, r))
		liveS = append(liveS, recPlanLiveSms{H: id, ID: id, Row: r})
		idsS[id] = true
	}
	liveM := make([]recPlanLiveMms, 0, len(mms))
	idsM := make(map[string]bool, len(mms))
	for _, r := range mms { // every MMS, media or not: a held MMS is live, never a candidate
		id := hex.EncodeToString(recMmsID(mk, r))
		liveM = append(liveM, recPlanLiveMms{H: id, ID: id, Row: r})
		idsM[id] = true
	}
	delS, recS := recTextDetect(out, "sms", ts, idsS, receipt, set.SmsDel, now)
	delM, recM := recTextDetect(out, "mms", tm, idsM, receipt, set.MmsDel, now)
	pS := recPlanSms(liveS, set.Sms, recWireDelIDs(delS))
	pM := recPlanMms(liveM, set.Mms, recWireDelIDs(delM))
	mSet, held := recMmsSetEncode(pM.Out)
	enc := [4][]byte{recSmsSetEncode(pS.Out), recDelEncode(delS), mSet, recDelEncode(delM)}
	same := true
	for i, f := range set.Files {
		if !f.Exists || !bytes.Equal(enc[i], f.Raw) {
			same = false
		}
	}
	if same {
		fmt.Fprintln(out, "rec save sms: unchanged")
		return 3
	}

	nts, _ := recSmsBuildBase(mk, sms)
	ntm, _ := recMmsBuildBase(mk, mms)
	if !recTextPublish(outDir, set.Files, enc, func() error {
		if err := convergeWrite(fs+".next", nts); err != nil {
			return err
		}
		return convergeWrite(fm+".next", ntm)
	}) {
		os.Remove(fs + ".next")
		os.Remove(fm + ".next")
		return say("unread write")
	}
	fmt.Fprintf(out, "rec save sms: out=%d recorded=%d del=%d\n", len(pS.Out), recS, len(delS.Del))
	fmt.Fprintf(out, "rec save mms: out=%d recorded=%d del=%d held=%d\n", len(pM.Out)-held, recM, len(delM.Del), held)
	return 0
}

// recTextRollbackName is the rollback copy of one out file, in the out directory (so a rollback is a rename).
func recTextRollbackName(outDir, name string) string {
	return filepath.Join(outDir, ".rb-"+name)
}

// recTextPublish writes enc over the four out files, then runs pending (the ".next" writes). Before the first replace
// it copies each restored file to its rollback name; a failed copy changes no out file. A failed write puts every out
// file back as restored: an existing one from its rollback copy, one restored absent removed only when this run wrote
// it. The rollback copies never outlive the call. It returns true when every write landed.
func recTextPublish(outDir string, restored [4]recTextFile, enc [4][]byte, pending func() error) bool {
	var rb [4]string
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
	var wrote [4]bool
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
