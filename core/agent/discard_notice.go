package main

// NWP-20261211-02 (slice 2 of docs/multi-device-convergence.md, the agent half, §9.5 and §10 row 2): THE DISCARD
// NOTICE, behind NOWHERE_CONVERGE=1.
//
// Backlog rows "⚠⚠ TELL THE USER WHEN A DIVERGENT COPY WAS DISCARDED" and "TWO SIGNED-IN HANDSETS DESTROY EACH
// OTHER'S APP DATA, ON THE SHIPPED DEFAULT". Decisions (docs/product-decisions.md): 2026-09-10 "the first device
// wins; the loser's changes are DISCARDED, and the user is TOLD"; 2026-11-17 answer 2, a discard shows at once (an
// ordinary notification on the losing phone) and at the next sign-in, shown once; 2026-09-12 "name the other device
// only when its name is not ambiguous; otherwise say 'your other device'" (the comparison runs here, in the agent, as
// AppClaim.java records for h54 #1).
//
// WHO WON A UNIT. A data scope's head carries PkgBy: unit -> the label (deviceLabel()) of the phone whose LOCAL change
// produced the unit's digest. convergePkgBy writes it at the seal's assembly, with the flag on only: this phone's
// label for a unit taken local whose digest moved from the base, and the stored head's entry for a unit taken remote
// or unchanged. Off and measure write no pby key, so their heads are byte-identical to slice 1b's. A `#sys` head
// (NWP-20261231-01) has no plan: the scope is one unit (docs/multi-device-convergence.md section 3.1), so with the flag
// on its head carries {"#sys": this phone's label}, the phone that published it; no pby key when the label is "".
//
// THE RECORD. One per profile, at hex(HMAC-SHA256(dk, "nowhere-discard-notice-v1")), sealed under the profile's DK
// (skip_notice.go's pattern): the gateway sees an opaque address and ciphertext, nothing new. Its body is
// {e: [{u, w, l, t}]}: the unit (a package name, sealed), the winning and the losing phone's raw labels and the unix
// minute. No profile name, no device unit id and no scope list. At most discardNoticeMax entries; the newest stay.
//
// WRITING IT. After a push whose head landed (or a refused push that listed the `#sys` entry, below), the entries of the
// session's discard list (converge.go) that the stored record does not have yet are merged into it, in the record's own
// cap bracket under recovered(). They are this round's, and those that an earlier push listed without landing
// (discardNoticeSealedFile). The list counts as written only when the store took the record. Never for measure or off,
// never when the profile's recovery entry point is tombstoned, never when the fence blocks. The write arms expectRef on
// what it read: a refused (moved) record is read, merged and written once more. A failure never changes the seal's
// verdict or exit. The shown record is one minute for all phones of the profile, so an entry that comes to the record
// after a later one was shown (its save landed late, or this phone's clock is behind) gets the minute after that one
// (discardNoticeUnshown): with its own it would never be shown.
//
// THE VERBS (each behind skipNoticeSession's gate; every refusal reads NONE):
//   - GET-DISCARD-NOTICE: the stored entries later than the shown record, one line each, then END.
//   - GET-BEHIND: the apps whose stored copy is to be put in place on this phone (convergeBehindList), then END.
//   - DISCARD-NOTICE-SHOWN\n<minute>\n: records that minute shown (never lowered), at hex(HMAC-SHA256(dk,
//     "nowhere-discard-notice-shown-v1")).
//   - GET-DISCARD-NOW\n<cursor minute>\n: this session's own discard list, no store read, for the immediate
//     notification on the losing phone. The chooser keeps the cursor.
//
// One line per entry: "<unit>\t<won>\t<lost>\t<minute>". won and lost are the raw labels passed through the
// 2026-09-12 rule against THIS phone's label: the label when it differs, "" when it is the same or unknown.
//
// RECORD KINDS (NWP-20261227-04, §9.5 "Record kinds in the notice"): a unit is a package name, "#sys" (below), or
// "#<kind>:<n>" for n per-record edits of one kind that this phone lost (recVerdictT.Discard's length), kind contact or
// event, n 1-99999 decimal. A '#' never starts a package name, so an older chooser drops that line and shows the rest.
// The entry rides discardNoticeEntry.U like any unit: the record, the merge and the wire are unchanged. It names a kind
// and a count, never a record. discardNoticeRecordEntry builds one; its caller is the records' save (NWP-20261230-03,
// §9.5 "Record kinds, wired"): rec-save contact and event write their count to a pending file beside the discard list
// (recDiscardPendingFile), and the `#rec` push that publishes that save moves it into the list once its head landed and
// before recordAfterPush reads the list (discardNoticeMoveRecPending), so the same push seals it and GET-DISCARD-NOW
// tells it. A refused or unlanded push leaves it; the next save's rec-save replaces it.
//
// `#sys` (NWP-20261231-01, section 9.5 "`#sys` in the notice"): the account data is one first-wins unit, so with the
// flag on a stale `#sys` base is refused before the walk (NWP-20261230-10, main.go) and this phone's copy is discarded.
// That refusal lists ONE entry, unit "#sys", scope word sys, in the session's discard list
// (discardNoticeSysRefused): the winner is the stored head's PkgBy["#sys"] ("" for a head sealed before this slice:
// "your other device"), the loser this phone's label. A refused `#sys` push never advances the session's base, so
// every later `#sys` push of the session is refused too: a list that already holds a `#sys` line gets no second one.
// The push that listed it seals it into the record although it was refused (discardNoticePending.sysTell): the
// stored `#sys` head that beat this phone is already the published one. A chooser that does not know the unit drops
// the line; ConvergeSwap never swaps `#sys`.
//
// NOT HERE: the chooser's notification and sign-in notice (words by mockup), and the swap of the live copy.
//
// PRIVACY: log lines hold counts and fixed words only, never a unit, a label or a profile.

import (
	"bufio"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	discardNoticeInfo      = "nowhere-discard-notice-v1"
	discardNoticeShownInfo = "nowhere-discard-notice-shown-v1"
	discardNoticeMax       = 64
)

// discardNoticeNow is the discard list's clock (convergeAppendDiscards). A var so a test can move it.
var discardNoticeNow = time.Now

// discardNoticeBeforeWrite is test-only: run after the record is read and before it is written (a race).
var discardNoticeBeforeWrite func()

// discardNoticeEntry is one discard: unit, winner label, loser label, unix minute.
type discardNoticeEntry struct {
	U string `json:"u"`
	W string `json:"w"`
	L string `json:"l"`
	T int64  `json:"t"`
}

// discardNoticeRecordMax is the largest count a record-kind entry carries (five digits, the chooser's bound).
const discardNoticeRecordMax = 99999

// discardNoticeRecordEntry is the entry for n lost edits of one record kind: U is "#<kind>:<n>". false for a kind
// other than contact or event, for n < 1 (nothing to tell) and for n over discardNoticeRecordMax.
func discardNoticeRecordEntry(kind string, n int, won, lost string, minute int64) (discardNoticeEntry, bool) {
	if kind != "contact" && kind != "event" {
		return discardNoticeEntry{}, false
	}
	if n < 1 || n > discardNoticeRecordMax {
		return discardNoticeEntry{}, false
	}
	return discardNoticeEntry{U: "#" + kind + ":" + strconv.Itoa(n), W: won, L: lost, T: minute}, true
}

// discardNoticeRecord is the sealed body.
type discardNoticeRecord struct {
	E []discardNoticeEntry `json:"e"`
}

// discardNoticeShownRecord is the shown record's sealed body: the latest minute shown.
type discardNoticeShownRecord struct {
	T int64 `json:"t"`
}

func discardNoticeHMAC(dk []byte, info string) string {
	m := hmac.New(sha256.New, dk)
	m.Write([]byte(info))
	return hex.EncodeToString(m.Sum(nil))
}

// discardNoticeRef is the record's fixed address, the leaseable 64-hex ref shape, keyed by the DK.
func discardNoticeRef(dk []byte) string { return discardNoticeHMAC(dk, discardNoticeInfo) }

// discardNoticeShownRef is the shown record's fixed address.
func discardNoticeShownRef(dk []byte) string { return discardNoticeHMAC(dk, discardNoticeShownInfo) }

// ---------------------------------------------------------------------------------------------------
// who won a unit (PkgBy)
// ---------------------------------------------------------------------------------------------------

// convergePkgBy is the head's PkgBy for a data-scope seal with the flag on; nil otherwise (no pby key). sum and idx
// are the digests this seal publishes; oldM is the stored head the push read.
func convergePkgBy(p *convergePlan, profile, pass string, sum map[string]string, idx bool, oldM chunkManifest) map[string]string {
	if p == nil {
		// NWP-20261231-01: `#sys` has no plan (convergeScopeOn); its head names the phone that published the scope.
		if _, sc := convergeSplit(profile); sc == "#sys" && convergeMode() == cvOn {
			if me := deviceLabel(); me != "" {
				return map[string]string{"#sys": me}
			}
		}
		return nil
	}
	if p.mode != cvOn || p.scope == "#apps" || !idx || len(sum) == 0 {
		return nil
	}
	bsum, hasB := p.bsum, p.bsum != nil
	if !hasB {
		if b, ok := convergeReadBase(profileRefV2(profile, pass)); ok && b.Idx {
			bsum, hasB = b.Sum, true
		}
	}
	rsum, _ := pkgSumOf(oldM)
	me := deviceLabel()
	out := map[string]string{}
	for u, d := range sum {
		carry := false
		switch {
		case p.apply && p.why == "" && (p.remote[u] || p.othc[u]):
			carry = true // taken remote, or carried as another phone's own (NWP-20261230-21): the stored head's author
		case hasB:
			bd, inB := bsum[u]
			carry = inB && bd == d // unchanged from the base
		default:
			rd, inR := rsum[u]
			carry = inR && rd == d // no base: the same digest as the stored head
		}
		if !carry {
			out[u] = me
			continue
		}
		if w, ok := oldM.PkgBy[u]; ok {
			out[u] = w
		}
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

// ---------------------------------------------------------------------------------------------------
// the session's discard list (converge.go writes it)
// ---------------------------------------------------------------------------------------------------

// discardListFile is the session's discard list, whatever this process's NOWHERE_CONVERGE says: the login daemon
// reads the list the push wrote.
func discardListFile(bare, pass string) string {
	d := restoreReceiptDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "converge", "discards", convergeSessionKey(bare, pass))
}

// discardListEntries parses the list's lines from byte offset from on: "<unit>\t<scope>\t<minute>\t<w>\t<l>", the two
// labels JSON strings. A line without labels (slice 1b's) has empty labels. A line that does not parse is skipped.
func discardListEntries(b []byte) []discardNoticeEntry {
	var out []discardNoticeEntry
	for _, ln := range strings.Split(string(b), "\n") {
		f := strings.Split(ln, "\t")
		if len(f) < 3 || f[0] == "" {
			continue
		}
		t, err := strconv.ParseInt(f[2], 10, 64)
		if err != nil {
			continue
		}
		e := discardNoticeEntry{U: f[0], T: t}
		if len(f) >= 5 {
			if json.Unmarshal([]byte(f[3]), &e.W) != nil || json.Unmarshal([]byte(f[4]), &e.L) != nil {
				continue
			}
		}
		out = append(out, e)
	}
	return out
}

// discardNoticeUnion merges add into cur by (u, t, l): an entry already there stays as it is. The result is sorted
// oldest first (then unit, then loser) and keeps the newest discardNoticeMax: the cap of the stored record.
func discardNoticeUnion(cur, add []discardNoticeEntry) []discardNoticeEntry {
	out := discardNoticeMerge(cur, add)
	if len(out) > discardNoticeMax {
		out = out[len(out)-discardNoticeMax:]
	}
	return out
}

// discardNoticeMerge is discardNoticeUnion without the cap: a reply lists every entry it is given.
func discardNoticeMerge(cur, add []discardNoticeEntry) []discardNoticeEntry {
	type key struct {
		u, l string
		t    int64
	}
	seen := map[key]bool{}
	var out []discardNoticeEntry
	for _, l := range [][]discardNoticeEntry{cur, add} {
		for _, e := range l {
			k := key{e.U, e.L, e.T}
			if seen[k] {
				continue
			}
			seen[k] = true
			out = append(out, e)
		}
	}
	sort.SliceStable(out, func(i, j int) bool {
		a, b := out[i], out[j]
		if a.T != b.T {
			return a.T < b.T
		}
		if a.U != b.U {
			return a.U < b.U
		}
		return a.L < b.L
	})
	return out
}

// discardNoticeSame reports whether two entry lists are equal, element by element.
func discardNoticeSame(a, b []discardNoticeEntry) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------------------------------
// writing the record (pushProfile's deferred step)
// ---------------------------------------------------------------------------------------------------

// discardNoticePending is one push's state for the record step. nil when the flag is not on.
type discardNoticePending struct {
	base, profile, pass string
	from                int64 // how much of the discard list is in the record already (discardNoticeSealed)
	landed              bool  // the push's head PUT landed (capAfterPublish)
	sysTell             bool  // this push's stale `#sys` refusal listed the session's `#sys` entry (NWP-20261231-01)
}

// discardNoticeBegin is taken at the top of pushProfile: nil unless NOWHERE_CONVERGE=1 and the push has state.
func discardNoticeBegin(base, profile, pass string) *discardNoticePending {
	if convergeMode() != cvOn || convergeDir() == "" {
		return nil
	}
	bare, _ := convergeSplit(profile)
	return &discardNoticePending{base: base, profile: profile, pass: pass, from: discardNoticeSealed(bare, pass)}
}

// discardNoticeSealedFile holds how many bytes of the session's discard list the stored record has. The entries of a
// push that did not land, and those a swap listed between two saves, are past it: the next push that lands seals them.
func discardNoticeSealedFile(bare, pass string) string {
	d := convergeDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "told", convergeSessionKey(bare, pass))
}

// discardNoticeSealed reads it: 0 when there is none, or when the list is shorter (another list).
func discardNoticeSealed(bare, pass string) int64 {
	b, err := os.ReadFile(discardNoticeSealedFile(bare, pass))
	if err != nil {
		return 0
	}
	n, err := strconv.ParseInt(strings.TrimSpace(string(b)), 10, 64)
	fi, serr := os.Stat(discardListFile(bare, pass))
	if err != nil || serr != nil || n < 0 || n > fi.Size() {
		return 0
	}
	return n
}

// headLanded is the capAfterPublish hook on the push's head key.
func (dn *discardNoticePending) headLanded() {
	if dn != nil {
		dn.landed = true
	}
}

// sysRefusalListed marks that this push listed the session's `#sys` entry (discardNoticeSysRefused): recordAfterPush
// seals it although the push was refused.
func (dn *discardNoticePending) sysRefusalListed() {
	if dn != nil {
		dn.sysTell = true
	}
}

// discardNoticeSysRefused lists the session's `#sys` entry after a stale `#sys` base was refused with the flag on
// (NWP-20261231-01): one line in convergeAppendDiscards' format, unit "#sys", the winner the stored head's
// PkgBy["#sys"] ("" when absent), the loser this phone's label. It writes nothing and returns false when the flag is
// not on, when there is no list path, or when the list already holds a `#sys` line (once per session). true only when
// the whole line was appended. A failure prints one fixed line; the refusal's verdict never changes.
func discardNoticeSysRefused(bare, pass string, oldM chunkManifest) bool {
	if convergeMode() != cvOn {
		return false
	}
	f := discardListFile(bare, pass)
	if f == "" {
		return false
	}
	if b, err := os.ReadFile(f); err == nil {
		for _, ln := range strings.Split(string(b), "\n") {
			if u, _, _ := strings.Cut(ln, "\t"); u == "#sys" {
				return false
			}
		}
	}
	w, _ := json.Marshal(oldM.PkgBy["#sys"])
	l, _ := json.Marshal(deviceLabel())
	line := fmt.Sprintf("#sys\tsys\t%d\t%s\t%s\n", discardNoticeNow().Unix()/60, w, l)
	if err := os.MkdirAll(filepath.Dir(f), 0o700); err == nil {
		if fh, err := os.OpenFile(f, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600); err == nil {
			_, werr := fh.WriteString(line)
			if cerr := fh.Close(); werr == nil && cerr == nil {
				return true
			}
		}
	}
	fmt.Println("push: discard notice not listed (could not write)")
	return false
}

// recordAfterPush runs after capFlush (registered before it): the entries that the record does not have yet (dn.from),
// merged into it when the head landed, or when this push listed the session's `#sys` entry (sysTell) although it was
// refused. It never
// changes the push's verdict. Its name is unique in the package on purpose:
// TestNoBracketOpensInsideABracket follows calls by name, and a shared name such as finish joins other call chains.
func (dn *discardNoticePending) recordAfterPush(refused bool) {
	if dn == nil || (!dn.sysTell && (!dn.landed || refused)) {
		return
	}
	bare, scope := convergeSplit(dn.profile)
	if scope == "#rec" {
		discardNoticeMoveRecPending(bare, dn.pass)
	}
	b, err := os.ReadFile(discardListFile(bare, dn.pass))
	if err != nil || int64(len(b)) <= dn.from {
		return
	}
	add := discardNoticeUnion(nil, discardListEntries(b[dn.from:]))
	if len(add) == 0 {
		return
	}
	// The record's refusals are its own: pushProfile restores the push's verdict after this returns (only a bracket
	// owner may name the verdict globals, TestBracketVerdictGlobalsAreReadOnlyInsideABracket).
	held := false
	if err := recovered(func() { held = writeDiscardNotice(dn.base, dn.profile, dn.pass, add) }); err != nil {
		fmt.Println("push: discard notice not written (could not store)")
	} else if f := discardNoticeSealedFile(bare, dn.pass); held && f != "" {
		publishReceiptFile(f, []byte(strconv.FormatInt(int64(len(b)), 10)+"\n"))
	}
}

// discardNoticeMoveRecPending appends each record kind's pending file (rec-save's, recDiscardPendingFile) to the
// session's discard list and removes it, contact then event. A file is removed only when its bytes were appended;
// a failure leaves it and prints one fixed line.
func discardNoticeMoveRecPending(bare, pass string) {
	lf := discardListFile(bare, pass)
	if lf == "" {
		return
	}
	for _, kind := range []string{"contact", "event"} {
		pf := recDiscardPendingFile(bare, pass, kind)
		b, err := os.ReadFile(pf)
		if err != nil || len(b) == 0 {
			continue
		}
		fh, err := os.OpenFile(lf, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
		if err != nil {
			fmt.Println("push: discard notice not listed (could not write)")
			continue
		}
		_, werr := fh.Write(b)
		if cerr := fh.Close(); werr != nil || cerr != nil {
			fmt.Println("push: discard notice not listed (could not write)")
			continue
		}
		os.Remove(pf)
	}
}

// discardNoticeLoad reads the record strictly: absent is ("", empty, nil); a failed read or a record that does not
// open is an error, and nothing overwrites it. raw is the stored value as getRef reads it (expectRef's form).
func discardNoticeLoad(base, ref string, dk []byte, into any) (raw string, err error) {
	var b []byte
	var present bool
	if err = recovered(func() { b, present = getRefBytesStrict(base, ref) }); err != nil {
		return "", err
	}
	if !present {
		return "", nil
	}
	raw = strings.TrimSpace(string(b))
	pt, ok := unwrap(dk, raw)
	if !ok {
		return raw, errors.New("record does not open")
	}
	return raw, json.Unmarshal(pt, into)
}

// discardNoticePut writes body at ref against the value read (expectRef), in its own capWrite bracket. stale is true
// when the store refused it because the record moved since the read. It reads the bracket's capVerdict, never the
// verdict globals (NWP-20261009-07). A nil error means that the store took it: a sign-out's stop ends the bracket's
// flush before its first request, without a verdict.
func discardNoticePut(base, ref, raw, body, bare, pass string, dk []byte) (stale bool, err error) {
	expectRef(ref, raw)
	defer disarmExpect(ref)
	var vd capVerdict
	landed := false
	err = recovered(func() {
		vd = capWriteAttr(bare, pass, dk, true, func() { // walletNotOurs: no spend, no fold
			putRef(base, ref, body)
			capAfterPublish(ref, func() { landed = true })
		})
	})
	switch {
	case err != nil:
	case vd.FenceHit:
		err = errors.New("fence")
	case !vd.StaleHit && !landed:
		err = errors.New("not landed")
	}
	return vd.StaleHit, err
}

// discardNoticeUnshown is add with the minute after shown (the last minute a card has shown) on each entry that no card
// would show any more. An entry that the record cur holds already keeps its minute.
func discardNoticeUnshown(cur, add []discardNoticeEntry, shown int64) []discardNoticeEntry {
	key := func(e discardNoticeEntry) discardNoticeEntry { e.W = ""; return e } // discardNoticeMerge's
	held := map[discardNoticeEntry]bool{}
	for _, e := range cur {
		held[key(e)] = true
	}
	out := append([]discardNoticeEntry(nil), add...)
	for i, e := range out {
		if e.T <= shown && !held[key(e)] {
			out[i].T = shown + 1
		}
	}
	return out
}

// writeDiscardNotice merges add into the profile's record. held is true when the record holds every entry of add. One
// log line, counts and fixed words only.
func writeDiscardNotice(base, profile, pass string, add []discardNoticeEntry) (held bool) {
	dk, v, ok := skipNoticeDK(base, profile, pass)
	if !ok {
		fmt.Println("push: discard notice not written (could not read)")
		return false
	}
	if write, why := skipNoticeRecoveryLive(base, v); !write {
		fmt.Println("push: discard notice not written (" + why + ")")
		return false
	}
	bare, _ := convergeSplit(profile)
	ref := discardNoticeRef(dk)
	var cur discardNoticeRecord
	var shown discardNoticeShownRecord
	raw, err := discardNoticeLoad(base, ref, dk, &cur)
	if err == nil {
		_, err = discardNoticeLoad(base, discardNoticeShownRef(dk), dk, &shown)
	}
	for attempt := 0; ; attempt++ {
		if err != nil {
			fmt.Println("push: discard notice not written (could not read)")
			return false
		}
		if sealFencePublishBlocked("ref/" + ref) { // a delete on this phone moved the fence: publish nothing
			fmt.Println("push: discard notice not written (could not store)")
			return false
		}
		merged := discardNoticeUnion(cur.E, discardNoticeUnshown(cur.E, add, shown.T))
		if raw != "" && discardNoticeSame(merged, cur.E) {
			fmt.Println("push: discard notice already holds n=" + strconv.Itoa(len(add))) // another scope of the round wrote it
			return true
		}
		js, jerr := json.Marshal(discardNoticeRecord{E: merged})
		if jerr != nil {
			fmt.Println("push: discard notice not written (could not store)")
			return false
		}
		if discardNoticeBeforeWrite != nil {
			discardNoticeBeforeWrite()
		}
		stale, perr := discardNoticePut(base, ref, raw, base64.StdEncoding.EncodeToString(seal(dk, js)), bare, pass, nil)
		if perr != nil {
			fmt.Println("push: discard notice not written (could not store)")
			return false
		}
		if !stale {
			fmt.Printf("push: discard notice written n=%d\n", len(add))
			return true
		}
		if attempt == 1 {
			fmt.Printf("push: discard notice lost a race n=%d\n", len(add))
			return false
		}
		if write, why := skipNoticeRecoveryLive(base, v); !write {
			fmt.Println("push: discard notice not written (" + why + ")")
			return false
		}
		cur = discardNoticeRecord{}
		raw, err = discardNoticeLoad(base, ref, dk, &cur) // the re-merge: read the moved record again
	}
}

// ---------------------------------------------------------------------------------------------------
// the verbs
// ---------------------------------------------------------------------------------------------------

// discardNoticeName is the 2026-09-12 rule for one label against this phone's: "" when unknown or the same (the
// chooser then says "your other device" or "this phone"), else the label, one line.
func discardNoticeName(label, mine string) string {
	if label == "" || label == mine {
		return ""
	}
	return skipNoticeLabelForWire(label)
}

// discardNoticeLines renders entries later than after, oldest first, with no cap. perLoser keeps one line per
// (unit, minute, loser): the stored record's reply, where two phones can lose one unit in one minute. Without it the
// reply keeps one line per (unit, minute): the local list's reply, which names one unit once per scope.
func discardNoticeLines(es []discardNoticeEntry, after int64, perLoser bool) string {
	es = discardNoticeMerge(nil, es)
	mine := deviceLabel()
	type key struct {
		u, l string
		t    int64
	}
	seen := map[key]bool{}
	var b strings.Builder
	for _, e := range es {
		k := key{u: e.U, t: e.T}
		if perLoser {
			k.l = e.L
		}
		if e.T <= after || seen[k] {
			continue
		}
		seen[k] = true
		fmt.Fprintf(&b, "%s\t%s\t%s\t%d\n", skipNoticeLabelForWire(e.U), discardNoticeName(e.W, mine), discardNoticeName(e.L, mine), e.T)
	}
	return b.String()
}

// readDiscardNotice is GET-DISCARD-NOTICE's store half: the lines later than the shown record ("" for none).
func readDiscardNotice(base, name, pass string, se []byte) (string, error) {
	dk, err := skipNoticeReadDK(base, name, pass, se)
	if err != nil {
		return "", err
	}
	var rec discardNoticeRecord
	if _, err = discardNoticeLoad(base, discardNoticeRef(dk), dk, &rec); err != nil {
		return "", err
	}
	var shown discardNoticeShownRecord
	if _, err = discardNoticeLoad(base, discardNoticeShownRef(dk), dk, &shown); err != nil {
		return "", err
	}
	return discardNoticeLines(rec.E, shown.T, true), nil
}

// markDiscardNoticeShown records minute t shown. It never lowers the minute there, never overwrites a shown record it
// cannot open, and arms expectRef on what it read, so a concurrent writer's mark is never overwritten blind.
func markDiscardNoticeShown(base, name, pass string, se []byte, t int64) error {
	dk, err := skipNoticeReadDK(base, name, pass, se)
	if err != nil {
		return err
	}
	sref := discardNoticeShownRef(dk)
	var cur discardNoticeShownRecord
	raw, err := discardNoticeLoad(base, sref, dk, &cur)
	if err != nil {
		return err
	}
	if raw != "" && cur.T >= t {
		return nil
	}
	if sealFencePublishBlocked("ref/" + sref) {
		return errors.New("seal fence blocks the shown record")
	}
	js, err := json.Marshal(discardNoticeShownRecord{T: t})
	if err != nil {
		return err
	}
	stale, err := discardNoticePut(base, sref, raw, base64.StdEncoding.EncodeToString(seal(dk, js)), name, pass, dk)
	if err == nil && stale {
		err = errors.New("the shown record moved")
	}
	return err
}

// readDiscardNow is GET-DISCARD-NOW's half: this session's own discard list, later than cursor. No store read.
func readDiscardNow(name, pass string, cursor int64) (string, error) {
	f := discardListFile(name, pass)
	if f == "" {
		return "", nil
	}
	b, err := os.ReadFile(f)
	if errors.Is(err, os.ErrNotExist) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	return discardNoticeLines(discardListEntries(b), cursor, false), nil
}

// discardNoticeMinuteLine reads one strict minute line (its LF included); ok is false otherwise.
func discardNoticeMinuteLine(r *bufio.Reader, min int64) (int64, bool) {
	line, err := r.ReadString('\n')
	if err != nil {
		return 0, false
	}
	v, err := strconv.ParseInt(strings.TrimRight(line, "\r\n"), 10, 64)
	if err != nil || v < min {
		return 0, false
	}
	return v, true
}

// discardNoticeReply writes lines then END, or NONE, or ERR, with one fixed log word.
func discardNoticeReply(conn net.Conn, verb, lines string, err error) {
	switch {
	case err != nil:
		fmt.Fprintf(os.Stderr, "[logind] %s: err\n", verb)
		fmt.Fprint(conn, "ERR\n")
	case lines == "":
		fmt.Fprintf(os.Stderr, "[logind] %s: none\n", verb)
		fmt.Fprint(conn, "NONE\n")
	default:
		fmt.Fprintf(os.Stderr, "[logind] %s: n=%d\n", verb, strings.Count(lines, "\n"))
		fmt.Fprint(conn, lines+"END\n")
	}
}

// discardNoticeRefuse is every verb's refusal: NONE (the blind rule).
func discardNoticeRefuse(conn net.Conn, verb string) {
	fmt.Fprintf(os.Stderr, "[logind] %s: none\n", verb)
	fmt.Fprint(conn, "NONE\n")
}

// handleGetDiscardNotice answers "GET-DISCARD-NOTICE".
func handleGetDiscardNotice(conn net.Conn, dest, base string) {
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "get-discard-notice")
		return
	}
	loadFido2HmacEnv(dest)
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	lines, err := readDiscardNotice(base, name, pass, seFromSession(dest))
	discardNoticeReply(conn, "get-discard-notice", lines, err)
}

// handleDiscardNoticeShown answers "DISCARD-NOTICE-SHOWN\n<minute>\n": OK once recorded, else ERR. The line is read
// first (the caller's write must not meet a closed peer), but a refused caller gets NONE whatever it sent.
func handleDiscardNoticeShown(conn net.Conn, r *bufio.Reader, dest, base string) {
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	t, lineOK := discardNoticeMinuteLine(r, 1)
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "discard-notice-shown")
		return
	}
	if !lineOK {
		fmt.Fprint(os.Stderr, "[logind] discard-notice-shown: err\n")
		fmt.Fprint(conn, "ERR\n")
		return
	}
	loadFido2HmacEnv(dest)
	if err := markDiscardNoticeShown(base, name, pass, seFromSession(dest), t); err != nil {
		fmt.Fprint(os.Stderr, "[logind] discard-notice-shown: err\n")
		fmt.Fprint(conn, "ERR\n")
		return
	}
	fmt.Fprint(os.Stderr, "[logind] discard-notice-shown: ok\n")
	fmt.Fprint(conn, "OK\n")
}

// handleGetDiscardNow answers "GET-DISCARD-NOW\n<cursor minute>\n".
func handleGetDiscardNow(conn net.Conn, r *bufio.Reader, dest string) {
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	cursor, lineOK := discardNoticeMinuteLine(r, 0)
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "get-discard-now")
		return
	}
	if !lineOK {
		discardNoticeReply(conn, "get-discard-now", "", errors.New("bad cursor"))
		return
	}
	lines, err := readDiscardNow(name, pass, cursor)
	discardNoticeReply(conn, "get-discard-now", lines, err)
}

// convergeBehindList is the apps whose stored copy is to be put in place on this phone, sorted: every behind app less the
// storages whose rows this phone merges one by one (convergePins.R). keys is those that may have Keystore keys, whichever
// phone made them: after the swap such an app has the other phone's data and this phone's keys, so what it encrypted with
// a key does not open here. Today that is every app but Android's own storages (convergeNotOwn), which have none: the
// stored data do not say whether their app has keys, and this phone's own record of #keys is as old as its last sign-in or
// key push, so an app the person signed in to on the other phone since then would be missing. idle is those whose stored
// copy holds nothing a person did that is not here (convergePins.Q). It reads the session's file whatever NOWHERE_CONVERGE
// says: the login daemon has none. An error means that the file did not read, so which apps are behind is not known.
func convergeBehindList(name, pass string) (apps []string, keys, idle map[string]bool, err error) {
	d := restoreReceiptDir()
	if d == "" {
		return nil, nil, nil, nil
	}
	p, err := convergePinsAt(filepath.Join(d, "converge", "pins", convergeSessionKey(name, pass)))
	if err != nil {
		return nil, nil, nil, err
	}
	set := map[string]bool{}
	for u := range p.U {
		if validPkgName(u) {
			set[u] = true
		}
	}
	for _, u := range p.R {
		delete(set, u)
	}
	keys = map[string]bool{}
	for u := range set {
		keys[u] = true
	}
	for _, u := range convergeNotOwn {
		delete(keys, u)
	}
	return convergeSortedSet(set), keys, p.Q, nil
}

// handleGetBehind answers "GET-BEHIND": one line a package, "<pkg>" and then "\tkeys" and "\tidle" where they hold, then
// END; NONE when no app is behind; ERR when the list did not read. No store read. Blind as GET-DISCARD-NOW.
func handleGetBehind(conn net.Conn, dest string) {
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "get-behind")
		return
	}
	apps, keys, idle, err := convergeBehindList(name, pass)
	lines := ""
	for _, u := range apps {
		lines += u
		if keys[u] {
			lines += "\tkeys"
		}
		if idle[u] {
			lines += "\tidle"
		}
		lines += "\n"
	}
	discardNoticeReply(conn, "get-behind", lines, err)
}
