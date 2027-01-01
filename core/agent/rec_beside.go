package main

// NWP-20261224-56 (two phones, merging on): THE BASE TABLE BESIDE ITS DATABASE, and the one rule every record merge follows.
//
// THE RULE. A record database (calls, texts, contacts, calendar) and the table of what it held when it last agreed with
// `#rec` stay together: the table lies in the database's own folder, so the vault saves, carries and restores the two as
// one. Every merge, at a sign-in and at every save, compares three sides through that table: what this database changed
// since, and what `#rec` changed since.
//
//	table  here  `#rec`  deleted in `#rec`
//	 no    yes   no      no       new here: added to `#rec`
//	 no    yes   no      yes      put back here after the deletion: added, and the deletion goes
//	 no    no    yes     no       new in `#rec`: inserted here
//	 yes   no    yes     no       deleted here: recorded, and never inserted again
//	 yes   yes   no      yes      deleted elsewhere: deleted here (a contact or event also edited here is told)
//	 yes   yes   no      no       taken out by a mass deletion elsewhere: added back
//	 yes   yes   yes     no       the side that changed since stands; both changed: the kind's own rule
//
// Without the table a restored database cannot say which of its differences from `#rec` are its own: a phone without the
// switch, an older release, a vault whose `#rec` push failed and an earlier version all looked like "not merged yet",
// and `#rec` undid them.
//
// THE FILE. NOWHERE_REC_BASE_DIR (roamd: the folder of the database the verb reads) + "/nowhere-rec-<kind>": the
// session's base table (recBaseTable) with `tie`, a keyed word that ties it to the merge key (a table made under another
// key is no base). It holds keyed digests only. Read and written while the records merge only (recOn); without the variable
// nothing here runs and a base is what it was before. It is rewritten only when its bytes change, so an untouched
// database's folder stays untouched. It carries no age: a base that came with the database describes that database
// whatever its age, and an id `#rec` forgot after 90 days reads as "added back", as it does without a table.
//
// What a read of it found is one of four words (recBesideWord). A file that does not read says nothing, so its kind does
// nothing this time. A file that reads and is no table of this profile's (another key, an older version, broken) is no
// base either, and no ground to delete a row here: only the next stamp replaces it, so it must not stop the kind for good.
//
// WHEN IT MOVES. `rec-save ... stamp`, once a save, after the record step and before the vault push, whatever became of
// the step: it copies the session's tables, which the commit moved when the `#rec` push landed and nothing else moves. So
// the vault holds a database with the table of its last agreement at every point of a failure, and a table never says
// "agreed" about rows `#rec` did not get.
//
// PRIVACY: no line holds an id, a digest, a profile or a path.

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"syscall"
)

// recOn is whether this phone merges the records: the switch is on, and NOWHERE_CONVERGE_REC=0 does not hold them back.
// While they are held back the app data of two phones converge, no record verb writes a plan or a set, and the storages of
// the records are apps like any other. Nothing on a phone sets the variable yet: until the step that gives roamd its own
// default, NOWHERE_CONVERGE=1 merges the records too.
func recOn() bool { return convergeMode() == cvOn && os.Getenv("NOWHERE_CONVERGE_REC") != "0" }

// recNoDigest is the base value of an id that this database and `#rec` both hold without an agreed value: no digest
// equals it, so both sides read as changed.
var recNoDigest = strings.Repeat("0", 32)

// recKindV is each base table's kind and the version its sign-in writes.
var recKindV = map[string]int{"call": 1, "sms": 1, "mms": 1, "contact": 2, "event": 1}

// recBesideDir is the folder roamd named for this verb's database.
func recBesideDir() string { return os.Getenv("NOWHERE_REC_BASE_DIR") }

// recBesideFile is kind's table in the folder dir, "" when dir is not an absolute path or the flag is not 1.
func recBesideFile(dir, kind string) string {
	if !filepath.IsAbs(dir) || !recOn() {
		return ""
	}
	return filepath.Join(dir, "nowhere-rec-"+kind)
}

// recBesideTie is the word that ties a table to the merge key its ids and digests were made under.
func recBesideTie(mk []byte) string { return hex.EncodeToString(recSmsMac(mk, []byte("rec-beside"))) }

// recBesideWord is what a read of the file beside a database found.
type recBesideWord int

const (
	recBesideNone   recBesideWord = iota // no file: the database as it came is its own base
	recBesideTable                       // this profile's table
	recBesideOther                       // a file that is no table of this profile's: no base, and no ground to delete a row here
	recBesideUnread                      // a file that did not read: this kind does nothing this time
)

// recBesideBytes is the file f, never through a link.
func recBesideBytes(f string) ([]byte, recBesideWord) {
	st, err := os.Lstat(f)
	if err == nil && !st.Mode().IsRegular() {
		return nil, recBesideOther
	}
	var b []byte
	if err == nil {
		b, err = os.ReadFile(f)
	}
	switch {
	case errors.Is(err, os.ErrNotExist):
		return nil, recBesideNone
	case err != nil:
		return nil, recBesideUnread
	}
	return b, recBesideTable
}

// recBesideRead reads kind's table beside its database. The table is empty unless the word is recBesideTable.
func recBesideRead(dir, kind string, mk []byte) (recBaseTable, recBesideWord) {
	f := recBesideFile(dir, kind)
	if f == "" || len(mk) != 32 {
		return recBaseTable{}, recBesideNone
	}
	b, w := recBesideBytes(f)
	if w != recBesideTable {
		return recBaseTable{}, w
	}
	var t recBaseTable
	if json.Unmarshal(b, &t) != nil || t.V != recKindV[kind] || t.Kind != kind || t.Tie != recBesideTie(mk) {
		return recBaseTable{}, recBesideOther
	}
	t.Tie = ""
	if t.IDs == nil {
		t.IDs = map[string]string{}
	}
	return t, recBesideTable
}

// recBesideWrite puts t beside its database, with the folder's owner and SELinux label, when the table there differs. It
// never makes the folder (no folder: no database, nothing to do), and never writes through a link.
func recBesideWrite(dir string, t recBaseTable, mk []byte) (wrote bool, err error) {
	f := recBesideFile(dir, t.Kind)
	if f == "" || len(mk) != 32 {
		return false, nil
	}
	t.Tie = recBesideTie(mk)
	b, err := json.Marshal(t)
	if err != nil {
		return false, err
	}
	if o, w := recBesideBytes(f); w == recBesideTable && bytes.Equal(o, b) {
		return false, nil // an untouched database's folder stays untouched
	}
	st, err := os.Lstat(dir)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if !st.IsDir() {
		return false, errors.New("rec beside: no folder")
	}
	tmp := f + ".tmp"
	os.Remove(tmp)
	w, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return false, err
	}
	_, err = w.Write(b)
	if s, ok := st.Sys().(*syscall.Stat_t); ok && err == nil {
		err = w.Chown(int(s.Uid), int(s.Gid))
	}
	if cerr := w.Close(); err == nil {
		err = cerr
	}
	if l := make([]byte, 256); err == nil {
		if n, e := syscall.Getxattr(dir, "security.selinux", l); e == nil {
			_ = syscall.Setxattr(tmp, "security.selinux", l[:n], 0) // refused: the next restore labels it with the rest
		}
		err = os.Rename(tmp, f)
	}
	if err != nil {
		os.Remove(tmp)
	}
	return err == nil, err
}

// recIDSet is a table's ids.
func recIDSet(m map[string]string) map[string]bool {
	out := make(map[string]bool, len(m))
	for id := range m {
		out[id] = true
	}
	return out
}

// recPutBack is the ids of deleted that this database got after base was taken: the person put the record back, so its
// deletion goes. An id base names, or names as deleted elsewhere and not yet removed here (Gone), is not one. Nor is one
// deleted after the newest deletion base knows (At): this phone did not know of that deletion, so its copy is the old one
// (it came in on a phone without the switch, or a save of this phone was stopped before its base moved).
func recPutBack(base recBaseTable, live map[string]string, deleted recDelSet) map[string]bool {
	gone := map[string]bool{}
	for _, id := range base.Gone {
		gone[id] = true
	}
	out := map[string]bool{}
	for _, e := range deleted.Del {
		_, here := live[e.ID]
		if _, held := base.IDs[e.ID]; here && !held && !gone[e.ID] && e.T <= base.At {
			out[e.ID] = true
		}
	}
	return out
}

// recDelNewest is the minute of the newest deletion in s, 0 for none: what a table compared with that set knows (At). Not
// the clock: a deletion that another phone recorded since then is one this table does not know, whatever minute its save
// or this one ran, and the table of an untouched database stays the same bytes.
func recDelNewest(s recDelSet) (t int64) {
	for _, e := range s.Del {
		if e.T > t {
			t = e.T
		}
	}
	return t
}

// recDelWithout is s without the ids of drop.
func recDelWithout(s recDelSet, drop map[string]bool) recDelSet {
	if len(drop) == 0 {
		return s
	}
	out := recDelSet{Kind: s.Kind}
	for _, e := range s.Del {
		if !drop[e.ID] {
			out.Del = append(out.Del, e)
		}
	}
	return out
}

// recSides is, for each id this database and `#rec` hold with different values, the side that changed since base: 'l'
// this database alone, 'r' `#rec` alone. An id both changed, or without an agreed value, is absent: the kind's own rule.
func recSides(base, live, remote map[string]string) map[string]byte {
	out := map[string]byte{}
	for id, l := range live {
		r, held := remote[id]
		b, known := base[id]
		switch {
		case !held || !known || l == r:
		case r == b:
			out[id] = 'l'
		case l == b:
			out[id] = 'r'
		}
	}
	return out
}

// ---------------------------------------------------------------------------------------------------
// the sign-in
// ---------------------------------------------------------------------------------------------------

// recSigninT is a sign-in's reading of one kind.
type recSigninT struct {
	base    recBaseTable      // the session's base table
	prev    map[string]string // the agreed values the plan compares with: the table beside the database, else the database
	deleted map[string]bool   // ids the plan never inserts, and deletes where this database holds them
}

// recSigninOf reads one kind at a sign-in: live is the restored database's table, remote the digests of `#rec`, del the
// ids it holds as deleted, beside the table that came with the database and w what its read found. recBesideNone: the
// database as restored is the base. recBesideOther: the same, but nothing says which rows are older than a deletion, so a
// row that is here stays, and the next save records it as put back. recBesideUnread is the caller's: it does nothing for
// this kind. With tell (contacts, events) a record deleted in `#rec` and changed here stays in the base, and undeleted,
// until the first save has told it.
func recSigninOf(live, beside recBaseTable, w recBesideWord, remote map[string]string, del recDelSet, tell bool) recSigninT {
	s := recSigninT{base: recBaseTable{V: live.V, Kind: live.Kind, Rest: live.Rest, IDs: make(map[string]string, len(live.IDs)),
		At: recDelNewest(del)}, prev: live.IDs, deleted: map[string]bool{}}
	known := w == recBesideTable
	back := map[string]bool{}
	if known {
		s.prev, s.base.Rest = beside.IDs, beside.Rest
		back = recPutBack(beside, live.IDs, del)
		for id, d := range beside.IDs {
			s.base.IDs[id] = d
			if _, here := live.IDs[id]; !here {
				s.deleted[id] = true // deleted here since: the next save records it
			}
		}
		for id, l := range live.IDs { // what both hold joins the base, so deleting it in this session is seen
			r, held := remote[id]
			if !held {
				continue
			}
			if _, b := s.base.IDs[id]; l == r {
				s.base.IDs[id] = l
			} else if !b {
				s.base.IDs[id] = recNoDigest
			}
		}
	} else {
		for id, l := range live.IDs {
			s.base.IDs[id] = l
		}
	}
	for id := range recWireDelIDs(del) {
		if back[id] {
			continue
		}
		l, here := live.IDs[id]
		if here && w == recBesideOther {
			delete(s.base.IDs, id) // not in the base and here: put back (recPutBack)
			continue
		}
		b, held := s.prev[id]
		if tell && known && here && held && b != l {
			continue
		}
		s.deleted[id] = true
		delete(s.base.IDs, id) // deleted by record: no new candidate at the next save
		if here {
			s.base.Gone = append(s.base.Gone, id)
		}
	}
	sort.Strings(s.base.Gone)
	return s
}

// recSigninWrite puts the sign-in's base in place of the live table the base read wrote at f, which names no deletion it
// knows (At). False: it did not write, and no base is left (no base, no merge).
func recSigninWrite(f string, s recSigninT) bool {
	if convergeWrite(f, s.base) != nil {
		os.Remove(f)
		return false
	}
	return true
}

// recSigninUnset is the sign-in whose `#rec` was not read: with a table beside the database, that table is the
// session's base, so what changed since is still seen at the first save that reads `#rec`. A table that did not read, and
// a file that is no table of this profile's, leave no base: the live table would hide those changes, and call a record
// that was put back here agreed, so that the first save deletes it. The save tries the read again (recSaveBase).
func recSigninUnset(f string, live recBaseTable, mk []byte) {
	switch beside, w := recBesideRead(recBesideDir(), live.Kind, mk); w {
	case recBesideTable:
		s := recSigninOf(live, beside, w, nil, recDelSet{}, false)
		s.base.At, s.base.Gone = beside.At, beside.Gone // `#rec` was not read: what it holds as deleted is what it held then
		recSigninWrite(f, s)
	case recBesideOther, recBesideUnread:
		os.Remove(f)
	}
}

// recSigninClear removes a session's base table f and what a stopped save of an earlier session left beside it.
func recSigninClear(f string) {
	for _, x := range []string{"", ".next", ".sent"} {
		os.Remove(f + x)
	}
}

// recSigninUnread is a sign-in whose rows did not read: with a folder to hold a table, the session's merge key still goes
// to key's file, so the saves merge from the table beside the database. The one store read is this failure's only.
func recSigninUnread(base, bare, pass, key string) {
	f := recBaseFile(bare, pass, key)
	if f == "" || recBesideFile(recBesideDir(), "x") == "" {
		return
	}
	dk := recSmsResolve(base, bare, pass)
	if dk == nil || publishReceiptFile(f, mergeKey(dk)) != nil {
		os.Remove(f)
	}
}

// ---------------------------------------------------------------------------------------------------
// the save
// ---------------------------------------------------------------------------------------------------

// recSaveKey is the session's merge key: this kind's file, else another kind's (all hold the one key; a kind whose
// sign-in read failed may have none). nil: no sign-in of this session wrote one.
func recSaveKey(bare, pass, keyF string) []byte {
	fs := []string{keyF}
	for _, k := range []string{"callkey", "textkey", "contactkey", "eventkey"} {
		fs = append(fs, recBaseFile(bare, pass, k))
	}
	for _, f := range fs {
		if f == "" {
			continue
		}
		if mk, err := os.ReadFile(f); err == nil && len(mk) == 32 {
			return mk
		}
	}
	return nil
}

// recPendKeep starts a save: a base that an earlier save left pending is kept as `.sent`. That save was stopped between
// its push of `#rec` and its commit, so the set may hold what it wrote.
func recPendKeep(f string) {
	if st, err := os.Lstat(f + ".next"); f != "" && err == nil && st.Mode().IsRegular() {
		os.Rename(f+".next", f+".sent")
	}
}

// recPendLanded is base with every value of the `.sent` table that the set is seen to hold (remote): `#rec` got it from
// this database, so a record deleted here since is seen as deleted. The corrected base is written back.
func recPendLanded(f string, base recBaseTable, remote map[string]string) recBaseTable {
	var sent recBaseTable
	if f == "" || !convergeRead(f+".sent", &sent) || sent.Kind != base.Kind || sent.V != base.V {
		return base
	}
	n := 0
	ids := make(map[string]string, len(base.IDs))
	for id, d := range base.IDs {
		ids[id] = d
	}
	for id, d := range sent.IDs {
		if remote[id] == d && ids[id] != d {
			ids[id] = d
			n++
		}
	}
	if n > 0 {
		base.IDs = ids
		if convergeWrite(f, base) != nil {
			return base // `.sent` stays for the next save
		}
	}
	os.Remove(f + ".sent")
	return base
}

// recSaveBase is the base a save starts from and its age in unix minutes: the session's table f, or without one the table
// beside the database (a sign-in whose read of this kind failed). ok false: no base. A session table that is there and
// does not read is no reason to take the one beside: that one may be older than what this session agreed on since.
func recSaveBase(f, kind string, mk []byte) (recBaseTable, int64, bool) {
	if f == "" {
		return recBaseTable{}, 0, false
	}
	st, err := os.Lstat(f)
	if errors.Is(err, os.ErrNotExist) {
		t, w := recBesideRead(recBesideDir(), kind, mk)
		return t, recWireNow(), w == recBesideTable
	}
	var t recBaseTable
	if err != nil || !convergeRead(f, &t) || t.V != recKindV[kind] || t.Kind != kind {
		return recBaseTable{}, 0, false
	}
	return t, st.ModTime().Unix() / 60, true
}

// recStepT is a save's reading of one kind's deletions.
type recStepT struct {
	del      recDelSet       // `#rec`'s deletions after this save
	out      map[string]bool // ids that leave the set: del's, and those a mass deletion took out without a record
	recorded int
}

// recSaveStep is one kind's deletion step. It prints recDelLine. "ok": every base id this database lacks is recorded.
// "bound" (a mass deletion, answer 6 of 2026-11-17): none is recorded, and the rows leave the set, so another phone that
// still holds them adds them back and one phone alone keeps what the person did. "doubt": nothing is recorded and the
// rows stay in the set, so the next plan brings them back here.
func recSaveStep(out io.Writer, base recBaseTable, live map[string]string, remote recDelSet, receipt bool, now int64) recStepT {
	remote = recDelWithout(remote, recPutBack(base, live, remote))
	gone := recWireDelIDs(remote)
	b := recBaseTable{V: base.V, Kind: base.Kind, IDs: make(map[string]string, len(base.IDs))}
	for id, d := range base.IDs {
		if _, here := live[id]; here || !gone[id] { // a deletion the set holds already is no candidate of this save's
			b.IDs[id] = d
		}
	}
	has := recIDSet(live)
	cands := recTextCands(b, has, now)
	_, verdict := recDelDetect(b, has, true, receipt, now)
	fmt.Fprintln(out, recDelLine(base.Kind, verdict, len(cands), len(b.IDs)))
	s := recStepT{out: map[string]bool{}}
	var add []recDelEntry
	for _, c := range cands {
		switch verdict {
		case "ok":
			add = append(add, c)
		case "bound":
			s.out[c.ID] = true
		}
	}
	s.recorded = len(add)
	s.del = recDelPrune(recDelMerge(remote, recDelSet{Kind: base.Kind, Del: add}), now)
	for _, e := range s.del.Del {
		s.out[e.ID] = true
	}
	return s
}

// recSaveStamp is the verb `rec-save <store> <profile> <pass> stamp`: it puts the session's tables beside their
// databases. in holds one "<call|sms|contact|event> TAB <folder>" line a database; sms stands for both text kinds. A word
// that is no kind, and a kind without a session table, are passed over: the table beside that database stays as it is. A
// session table that is there and does not read counts as failed.
func recSaveStamp(out io.Writer, bare, pass string, in io.Reader) int {
	b, err := io.ReadAll(io.LimitReader(in, 1<<16))
	mk := recSaveKey(bare, pass, "")
	if err != nil || mk == nil {
		fmt.Fprintln(out, "rec save stamp: unread key")
		return 1
	}
	n, failed := 0, 0
	for _, l := range strings.Split(strings.TrimSuffix(string(b), "\n"), "\n") {
		kind, dir, _ := strings.Cut(l, "\t")
		kinds := []string{kind}
		if kind == "sms" {
			kinds = append(kinds, "mms")
		}
		for _, k := range kinds {
			f := recBaseFile(bare, pass, k)
			if recKindV[k] == 0 || f == "" {
				continue
			}
			if _, err := os.Lstat(f); errors.Is(err, os.ErrNotExist) {
				continue
			}
			var t recBaseTable
			if !convergeRead(f, &t) || t.Kind != k || t.V != recKindV[k] {
				failed++
				continue
			}
			wrote, werr := recBesideWrite(dir, t, mk)
			if werr != nil {
				failed++
			} else if wrote {
				n++
			}
		}
	}
	fmt.Fprintf(out, "rec save stamp: written=%d failed=%d\n", n, failed)
	if failed > 0 {
		return 1
	}
	return 0
}

// ---------------------------------------------------------------------------------------------------
// what the person is told of a record provider that lost in the vault
// ---------------------------------------------------------------------------------------------------

// recProviders are the packages whose databases hold what `#rec` merges row by row, with the kinds each holds. A swap
// never takes one (convergePark): it would replace the rows this phone added since its last save, which the next record
// step would then read as deleted. The database stays, and the other phone's rows come in through the record plan.
var recProviders = map[string][]string{
	"com.android.providers.contacts":  {"call", "contact"},
	"com.android.providers.telephony": {"sms"},
	"com.android.providers.calendar":  {"event"},
}

// recMergedFile marks that the running save took everything kind's database holds into `#rec`. The kind's writer removes
// it on entry and leaves it pending; an unchanged set or the commit puts it.
func recMergedFile(bare, pass, kind string) string { return recBaseFile(bare, pass, kind+"merged") }

func recMergedClear(bare, pass, kind string) {
	if f := recMergedFile(bare, pass, kind); f != "" {
		os.Remove(f)
		os.Remove(f + ".next")
	}
}

// recMergedPend leaves the mark pending. all false: the database also holds something new that `#rec` does not carry (a
// picture message, a star, a label), so there is no mark, and the person is told when the vault did not keep it either.
func recMergedPend(bare, pass, kind string, all bool) {
	if f := recMergedFile(bare, pass, kind); f != "" && all {
		_ = publishReceiptFile(f+".next", []byte("1\n"))
	}
}

func recMergedPut(bare, pass, kind string) {
	if f := recMergedFile(bare, pass, kind); f != "" {
		_ = os.Rename(f+".next", f) // none is pending: no mark
	}
}

// recMerged is whether this save's record step took everything the provider pkg holds, so that its copy losing in the
// vault loses nothing. False for every other package.
func recMerged(bare, pass, pkg string) bool {
	kinds := recProviders[pkg]
	for _, k := range kinds {
		if _, err := os.Stat(recMergedFile(bare, pass, k)); err != nil {
			return false
		}
	}
	return len(kinds) > 0
}

// recEndRest is the last word of a contacts or calendar end line, `r` and hex: a value that moves when something the
// lines do not print moves (stars, labels, ringtones, full-size photos; a calendar's own settings, a recurring event's
// exceptions). "" when the tool prints none.
func recEndRest(b []byte) string {
	s := strings.TrimSuffix(string(b), "\n")
	e := strings.Split(s[strings.LastIndex(s, "\n")+1:], " ")
	if len(e) != 4 || !recEndRestOK(e[3]) {
		return ""
	}
	return e[3]
}

func recEndRestOK(w string) bool {
	h, ok := strings.CutPrefix(w, "r")
	return ok && h != "" && len(h) <= 64 && strings.Trim(h, "0123456789abcdef") == ""
}

// recRestMac is rest as a table holds it, "" for none.
func recRestMac(mk []byte, kind, rest string) string {
	if rest == "" {
		return ""
	}
	return hex.EncodeToString(recSmsMac(mk, []byte("rec-rest "+kind+" "+rest)))
}

// ---------------------------------------------------------------------------------------------------
// the plan a save leaves for the chooser (decided 2026-10-20: "its next periodic save-and-merge, or its next sign-in")
// ---------------------------------------------------------------------------------------------------

// recPlanPend leaves a save's plan (its op lines and .ins pairs) pending until the `#rec` push landed; with no op it
// removes a pending one.
func recPlanPend(plan string, ops, ins []byte) {
	if plan == "" {
		return
	}
	os.Remove(plan + ".next")
	os.Remove(plan + ".ins.next")
	if len(ops) == 0 {
		return
	}
	if publishReceiptFile(plan+".ins.next", ins) != nil || publishReceiptFile(plan+".next", ops) != nil {
		os.Remove(plan + ".next")
		os.Remove(plan + ".ins.next")
	}
}

// recPlanReady makes a pending plan the one the daemon serves. A plan the chooser has not reported yet stays: it may be
// applying it, and the rows of the pending one are in the next save's plan again. A reported plan is gone, whatever failed
// in it: the next save plans from the database as it is, so a row that landed and does not show (no SIM) is not asked for
// a second time.
func recPlanReady(plan string) {
	if plan == "" {
		return
	}
	if _, err := os.Stat(plan + ".next"); err != nil {
		return
	}
	if _, err := os.Stat(plan); err == nil {
		recPlanPend(plan, nil, nil)
		return
	}
	if os.Rename(plan+".ins.next", plan+".ins") != nil || os.Rename(plan+".next", plan) != nil {
		recPlanPend(plan, nil, nil)
		recWirePlanFiles(plan)
	}
}

// recPlanServed is the plan the daemon last served at each path. A DONE that meets another plan there reports one a save
// has replaced since: its rows must not join the base on the other's pairs.
var recPlanServed sync.Map // path -> [32]byte

func recPlanServe(plan string, b []byte) { recPlanServed.Store(plan, sha256.Sum256(b)) }

// recPlanReplaced is whether the plan at path is not the one last served.
func recPlanReplaced(plan string) bool {
	h, ok := recPlanServed.Load(plan)
	if !ok {
		return false
	}
	b, err := os.ReadFile(plan)
	return err == nil && sha256.Sum256(b) != h.([32]byte)
}
