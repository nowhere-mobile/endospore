package main

// NWP-20261209-03 (slice 1b of docs/multi-device-convergence.md, §5.3, §9.1-§9.3, §10): FIRST-WINS CARRY, behind
// NOWHERE_CONVERGE. Decisions: docs/product-decisions.md, 2026-11-17 ("two phones on one profile, the design
// questions (six answers), and N phones, not two", answers 1 and 7; "seven answers to harvest 69", item 2).
//
// THE PROBLEM. Two (or N) phones signed into one profile each seal their whole tree. The later seal replaces the
// whole scope, so every app the earlier phone changed is lost. NOWHERE_SEQ_GUARD can only refuse the later seal.
//
// THE RULE (§9.1): one verdict per unit (a package) across the vault, #de and #keys. A unit takes the REMOTE side
// when its stored digest moved from the BASE (what this phone last restored or published) in ANY of the three scopes;
// otherwise it takes the LOCAL side. Taking the remote side means: the walk skips the unit, and the stored head's span
// of it is carried by hash (carryUnfetched's mechanism). Nothing is fetched or decrypted. The first phone to publish a
// change to a unit wins it; a phone whose own change to that unit loses is a DISCARD, listed for slice 2's notice and
// PINNED: the unit takes the remote side in every later round of this session (§9.3, the first half; the swap of the
// live copy is slice 2).
//
// THE BASE (B2, §5.3): written beside the restore receipt, on the state tmpfs, from the manifest of the receipt's
// head. No base, no merge: a scope without one takes today's path.
//
// THE ROUND: roamd sets one NOWHERE_ROUND per save pass. The bare vault push reads the stored heads and the bases of
// the vault, #de and #keys (and the #apps head's Gone), takes the sides and writes them to the round record. The #de,
// #keys and #apps pushes of the same round read that record and check that their stored head is still the one the
// sides were taken against. With the flag on, a recorded head that moved before its push REFUSES that push, whatever
// NOWHERE_SEQ_GUARD says: publishing it without the round's verdicts would replace the scope (RETRY class).
//
// THE SESSION: every file here lives under the restore-receipts directory, so it has the receipts' lifecycle. roamd
// moves that directory to the park at a sign-in's commit, puts it back when the sign-in does not land and drops it
// when it does (in_park.go). A fresh session therefore starts with no base, no pin, no deletion and no discard; a
// failed sign-in over a live or cold-locked session leaves that session's state as it was.
//
// THIS PHONE'S OWN UNITS (NWP-20261228-01, docs/multi-device-convergence.md §9.1). A unit that holds this phone's
// device state is not the user's data and takes no verdict: it is this phone's own. A unit is own when it is the unit
// "", the chooser (chooserPkg), or a package named in the session's own list, minus convergeNotOwn. THE LIST (roamd
// writes it, CONVFIXb; the path and format are pinned in both): $NOWHERE_STATE/restore-receipts/converge.own, one
// package a line, sorted: the packages the image ships (od_shipped_prep's rule: in `pm list packages -s -u`, not in
// `-3 -u`) that have NO launcher activity in this user. It lives in restore-receipts, so it has the round file's
// session lifecycle. An own unit leaves the round's Remote and every plan's remote side: it is never carried, never
// deleted by Gone, never compared in #apps, never discarded or pinned, and the walk publishes this phone's copy. The
// counts line counts it as own=<n> only. convergeNotOwn (the telephony, contacts, calendar, blocked-number and
// user-dictionary providers) is NEVER own: those packages hold the user's texts, calls, contacts, calendar, blocks and
// words, and keep 1b's opaque verdict until their records merge (NOT HERE). No list (NOWHERE_STATE unset, the file
// missing, unreadable or empty, or a line that is not a package name) is the doubt no-own in every scope, #apps
// included: fail closed, today's path. WHY NOT "every shipped package": the image ships user apps
// (default-apps.manifest: the calendar, notes, 2FA, mail and chat apps; GrapheneOS's own apps; an updated system app
// stays in the -s listing), and their data is the user's. On 2026-12-09 the first two-phone run with the plan on read
// 42 units as changed by the other phone, the chooser and about 25 system and model-specific packages among them: the
// plan doubted (uncarryable, apps-moved), and the other phone's task and calendar changes were lost. A user-installed
// app (the sandboxed Play stack included: it is in the -3 listing on GrapheneOS) is not own and converges as before.
// RESIDUAL: a shipped headless package's state (the launcher's home layout, overlays, settings providers, a keyboard's
// learned words) is this phone's; the other phone's change to it is not kept and is counted as own=, never noticed.
//
// ANOTHER PHONE'S OWN UNITS (NWP-20261230-21, §9.1). One phone cannot list another's packages, so each seal with the
// flag on names its own units in the head it publishes: PkgOwn (`pown`), device label -> sorted units
// (convergePkgOwn). A unit is ANOTHER PHONE'S OWN in a scope when that scope's stored head names it under a label
// that is not this phone's (deviceLabel()) and it is not own here (convergeOwn) (convergeOtherOwn). It takes no
// verdict either: it leaves the round's Remote and the plan's remote, carry-by-verdict, del and pin sets, and Gone
// never deletes it. The plan carries its stored span by hash when it can (the walk skips it, so this phone's restored
// copy never replaces the other phone's device state) and keeps its pown entry; when it cannot, the local copy stays
// with no entry and no doubt. A digest missing from this phone's base does not make it unknown, and a retry takes the
// re-read head's copy whatever the base says (convergeRun.retake). The counts line counts it as other=<n> only. Two phones with one label read each
// other's units as this phone's label, so nothing is left out (today's path); a head with no pown changes nothing.
//
// MODES: unset, "" or "0" = off (nothing here runs and no file is written); "measure" = the bases, the round and the
// verdicts are written and logged, and nothing published changes; "1" = on. Any other value is off.
//
// NOT HERE: ~~the retry and the read-back base advance (1c);~~ (built by NWP-20261211-01, converge_retry.go) the notice and the swap (2); the record merge of the
// telephony, contacts and calendar providers (3-5: in 1b their units are verdicted as any opaque unit); the deletion
// record; ~~the knownDefect conversions in twowriter_test.go (7)~~ (built by NWP-20261220-07, twowriter_test.go, except the #media carry-off shape).
//
// PRIVACY: state files hold unit (package) names, on the state tmpfs only. Log lines hold counts and fixed words,
// never a unit, profile or round.

import (
	"archive/tar"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
)

type convergeModeT int

const (
	cvOff convergeModeT = iota
	cvMeasure
	cvOn
)

// convergeMode reads NOWHERE_CONVERGE. Only "measure" and "1" turn anything on.
func convergeMode() convergeModeT {
	switch os.Getenv("NOWHERE_CONVERGE") {
	case "measure":
		return cvMeasure
	case "1":
		return cvOn
	}
	return cvOff
}

func (m convergeModeT) String() string {
	switch m {
	case cvMeasure:
		return "measure"
	case cvOn:
		return "on"
	}
	return "off"
}

// convergeDir is the state directory, or "" when the flag is off or there is no state tmpfs (off-device). It is inside
// the restore-receipts directory, so it is session state with the receipts' lifecycle (the header's THE SESSION).
func convergeDir() string {
	if convergeMode() == cvOff {
		return ""
	}
	d := restoreReceiptDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "converge")
}

// convergeOwnName is the line rule of the own list: a package name of letters, digits, '_' and '.'.
func convergeOwnName(s string) bool {
	if s == "" {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '.') {
			return false
		}
	}
	return true
}

// convergeNotOwn are the record providers: they hold the user's texts, calls, contacts, calendar, blocks and words,
// so they are never this phone's own, whatever the list names (the header's THIS PHONE'S OWN UNITS).
var convergeNotOwn = []string{
	"com.android.providers.telephony",
	"com.android.providers.contacts",
	"com.android.providers.calendar",
	"com.android.providers.blockednumber",
	"com.android.providers.userdictionary",
}

// convergeOwnFile is the session's own list (roamd writes it), or "" off-device.
func convergeOwnFile() string {
	d := restoreReceiptDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "converge.own")
}

// convergeOwn is this phone's own units (NWP-20261228-01): the list, the unit "" and the chooser, minus
// convergeNotOwn. ok is false when there is no state directory, or the list is missing, unreadable, empty or holds a
// line that is not a package name; the plan then doubts no-own.
func convergeOwn() (map[string]bool, bool) {
	f := convergeOwnFile()
	if f == "" {
		return nil, false
	}
	b, err := os.ReadFile(f)
	if err != nil || len(b) == 0 {
		return nil, false
	}
	own := map[string]bool{}
	for _, ln := range strings.Split(strings.TrimSuffix(string(b), "\n"), "\n") {
		if !convergeOwnName(ln) {
			return nil, false
		}
		own[ln] = true
	}
	own[""], own[chooserPkg] = true, true
	for _, u := range convergeNotOwn {
		delete(own, u)
	}
	return own, true
}

// convergeOtherOwn is another phone's own units in a stored head (NWP-20261230-21, the header's ANOTHER PHONE'S OWN
// UNITS): unit -> the label m's PkgOwn names it under, for each label that is not this phone's deviceLabel(), minus
// this phone's own units. A unit under two such labels takes the first label in sort order. A head with no PkgOwn
// gives none.
func convergeOtherOwn(m chunkManifest, own map[string]bool) map[string]string {
	out := map[string]string{}
	if len(m.PkgOwn) == 0 {
		return out
	}
	me := deviceLabel()
	labels := make([]string, 0, len(m.PkgOwn))
	for l := range m.PkgOwn {
		labels = append(labels, l)
	}
	sort.Strings(labels)
	for _, l := range labels {
		if l == me {
			continue // one label on both phones: the unit reads as this phone's, today's path
		}
		for _, u := range m.PkgOwn[l] {
			if _, has := out[u]; !has && !own[u] {
				out[u] = l
			}
		}
	}
	return out
}

// convergePkgOwn is the head's PkgOwn for a data-scope seal with the flag on (NWP-20261230-21); nil otherwise (no
// pown key, so off and measure heads stay byte-identical). sum is the digests this seal publishes: each unit of it
// that is own here is named under this phone's label, and each the plan carried as another phone's own keeps the
// stored head's label. A local copy of another phone's unit (its span could not be carried) is named by no one.
func convergePkgOwn(p *convergePlan, sum map[string]string) map[string][]string {
	if p == nil || p.mode != cvOn || p.scope == "#apps" || p.own == nil || len(sum) == 0 {
		return nil
	}
	carried := p.apply && p.why == ""
	me := deviceLabel()
	out := map[string][]string{}
	for u := range sum {
		switch {
		case p.own[u]:
			out[me] = append(out[me], u)
		case carried && p.othc[u]:
			out[p.other[u]] = append(out[p.other[u]], u)
		}
	}
	if len(out) == 0 {
		return nil
	}
	for l := range out {
		sort.Strings(out[l])
	}
	return out
}

// convergeScopes are the data scopes a verdict spans (§9.1). #apps follows the verdict but holds no digest.
var convergeScopes = []string{"", "#de", "#keys"}

// convergeSplit splits a pushed profile into the bare name and its scope ("" for the vault).
func convergeSplit(profile string) (bare, scope string) {
	if i := strings.IndexByte(profile, '#'); i >= 0 {
		return profile[:i], profile[i:]
	}
	return profile, ""
}

// convergeScopeWord is the fixed word a log line names a scope by.
func convergeScopeWord(scope string) string {
	if scope == "" {
		return "vault"
	}
	return strings.TrimPrefix(scope, "#")
}

func convergeKey(parts ...string) string {
	h := sha256.Sum256([]byte(strings.Join(parts, "\x00")))
	return hex.EncodeToString(h[:])
}

func convergeWrite(f string, v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return publishReceiptFile(f, b) // temp + rename, 0600, in a 0700 dir
}

func convergeRead(f string, v any) bool {
	b, err := os.ReadFile(f)
	if err != nil {
		return false
	}
	return json.Unmarshal(b, v) == nil
}

// ---------------------------------------------------------------------------------------------------
// the base (B2)
// ---------------------------------------------------------------------------------------------------

// convergeBase is one scope's base: the receipt's head and that head's pkgSumPartOf result.
type convergeBase struct {
	V    int               `json:"v"`
	Head string            `json:"head"`
	Idx  bool              `json:"idx"` // false: the head was unindexed, or its manifest was not known here
	Sum  map[string]string `json:"sum,omitempty"`
	// Unk is the units the head listed unknown (PkgUnk, NWP-20261225-12), sorted. Idx is true for such a partial head:
	// each unit in Unk takes today's path, and the rest of the scope converges.
	Unk []string `json:"unk,omitempty"`
	// AppsOK and Apps are the #apps half: the head's manifest was known here, and each package's digest of its Apps
	// line and its stored files (convergeAppsSums). The #apps plan exempts a push from STALE BASE only when no app
	// moved there outside the round's verdicts.
	AppsOK bool              `json:"appsok,omitempty"`
	Apps   map[string]string `json:"apps,omitempty"`
}

var (
	convergeHeadsMu sync.Mutex
	convergeHeads   = map[string]chunkManifest{} // head value -> its manifest, for the receipt writes of that head
	convergeSame    = map[string]string{}        // head value -> the head whose manifest it carries unchanged
)

// convergeSameManifest tells the base writer that newHead carries oldHead's manifest unchanged: a vault edit that
// changes only the scope index (roundRecord's own-head arm, NWP-20270102-02). The receipt write for newHead then keeps
// the base that names oldHead (idx, sum, unk, appsok and apps), with only its head moved. A base that names another
// head, or none, takes the path of an unnoted head. A no-op when the flag is off.
func convergeSameManifest(newHead, oldHead string) {
	if newHead == "" || oldHead == "" || convergeDir() == "" {
		return
	}
	convergeHeadsMu.Lock()
	if len(convergeSame) >= 8 {
		convergeSame = map[string]string{} // one process records a few rounds; never let it grow
	}
	convergeSame[newHead] = oldHead
	convergeHeadsMu.Unlock()
}

// convergeNoteHead tells the base writer which manifest a head carries: the restore of a head, or the head a seal is
// about to publish. The receipt write for that head consumes it. A no-op when the flag is off.
func convergeNoteHead(head string, m chunkManifest) {
	if head == "" || convergeDir() == "" {
		return
	}
	convergeHeadsMu.Lock()
	if len(convergeHeads) >= 8 {
		convergeHeads = map[string]chunkManifest{} // one process seals a few scopes; never let it grow
	}
	convergeHeads[head] = m
	convergeHeadsMu.Unlock()
}

func convergeBaseFile(ref string) string {
	d := convergeDir()
	if d == "" || ref == "" {
		return ""
	}
	return filepath.Join(d, "base", ref)
}

// convergeWriteBase is writeRestoreReceipt's half: the base of ref is the head the receipt now names. A head whose
// manifest was not noted (or is unindexed) writes an "unindexed" base, never an empty index.
//
// NWP-20261211-01 (slice 1c, §5.3): while a push holds the base (convergeHoldBase), the receipt writes of the publish
// path write no base. The push advances it itself, only on a read-back that shows the head it wrote (convergeReadBack).
func convergeWriteBase(ref, head string) {
	convergeHeadsMu.Lock()
	m, known := convergeHeads[head] // kept: a seal writes the receipt of one head twice (reanchorReceipt and its own)
	old, same := convergeSame[head]
	held := convergeBaseHeld
	convergeHeadsMu.Unlock()
	if held {
		return
	}
	if same && !known && convergeMoveBase(ref, old, head) {
		return
	}
	convergeWriteBaseOf(ref, head, m, known)
}

// convergeMoveBase rewrites the base of ref from oldHead to head, every other field kept (convergeSameManifest). False
// when the base does not name oldHead: the caller then writes the base of an unnoted head.
func convergeMoveBase(ref, oldHead, head string) bool {
	b, ok := convergeReadBase(ref)
	if !ok || b.Head != oldHead {
		return false
	}
	b.Head = head
	if f := convergeBaseFile(ref); convergeWrite(f, b) != nil {
		os.Remove(f) // a base that may be stale is worse than none: none takes today's path
		fmt.Println("converge: a base was not written; that scope takes today's path (NWP-20261209-03)")
	}
	return true
}

// convergeBaseHeld is set by convergeHoldBase for the length of one push (NWP-20261211-01).
var convergeBaseHeld bool

// convergeHoldBase holds (true) or releases (false) the publish path's base writes.
func convergeHoldBase(on bool) {
	convergeHeadsMu.Lock()
	convergeBaseHeld = on
	convergeHeadsMu.Unlock()
}

// convergeWriteBaseOf writes the base of ref: head, and m's digests when known.
func convergeWriteBaseOf(ref, head string, m chunkManifest, known bool) {
	f := convergeBaseFile(ref)
	if f == "" {
		return
	}
	b := convergeBase{V: 1, Head: head}
	if known {
		var unk map[string]bool
		b.Sum, unk, b.Idx = pkgSumPartOf(m) // NWP-20261225-12: a partial head is a base too
		b.Unk = convergeSortedSet(unk)
		b.AppsOK, b.Apps = true, convergeAppsSums(m)
	}
	if convergeWrite(f, b) != nil {
		os.Remove(f) // a base that may be stale is worse than none: none takes today's path
		fmt.Println("converge: a base was not written; that scope takes today's path (NWP-20261209-03)")
	}
}

// convergeSortedSet is the sorted members of a set (nil when empty).
func convergeSortedSet(m map[string]bool) []string {
	var l []string
	for u := range m {
		l = append(l, u)
	}
	sort.Strings(l)
	return l
}

// convergeAppsSums is one digest per package of an #apps head: its Apps line, and each of its stored files (rel,
// size, mode and the chunk hashes of its span). Two heads give one package the same digest only when a carry of it
// from either publishes the same line and the same bytes.
func convergeAppsSums(m chunkManifest) map[string]string {
	rels := map[string][]string{}
	for rel := range m.Ess {
		if u := carryPkgOf(rel); u != "" {
			rels[u] = append(rels[u], rel)
		}
	}
	out := map[string]string{}
	for u := range m.Apps {
		if _, ok := rels[u]; !ok {
			rels[u] = nil // a line with no stored files still has a digest
		}
	}
	for u, rl := range rels {
		sort.Strings(rl)
		h := sha256.New()
		fmt.Fprintf(h, "line\x00%s\x00", m.Apps[u])
		for _, rel := range rl {
			r := m.Ess[rel]
			fmt.Fprintf(h, "rel\x00%s\x00%d\x00%d\x00", rel, r.Size, r.Mode)
			if r.S >= 0 && r.E <= len(m.Chunks) && r.S < r.E {
				h.Write([]byte(strings.Join(m.Chunks[r.S:r.E], ",")))
			} else {
				h.Write([]byte("bad-span"))
			}
		}
		out[u] = hex.EncodeToString(h.Sum(nil))
	}
	return out
}

func convergeReadBase(ref string) (convergeBase, bool) {
	var b convergeBase
	f := convergeBaseFile(ref)
	if f == "" || !convergeRead(f, &b) || b.V != 1 {
		return convergeBase{}, false
	}
	return b, true
}

// ---------------------------------------------------------------------------------------------------
// pins and discards (session state)
// ---------------------------------------------------------------------------------------------------

func convergeSessionKey(bare, pass string) string { return profileRefV2(bare, pass) }

func convergePinFile(bare, pass string) string {
	d := convergeDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "pins", convergeSessionKey(bare, pass))
}

func convergeLoadPins(bare, pass string) map[string]bool {
	var l []string
	out := map[string]bool{}
	if f := convergePinFile(bare, pass); f != "" && convergeRead(f, &l) {
		for _, u := range l {
			out[u] = true
		}
	}
	return out
}

// convergePin records the units this phone lost or carried over a different live copy. Only the "on" mode pins: a pin changes what a later round publishes.
func convergePin(bare, pass string, units map[string]bool) {
	f := convergePinFile(bare, pass)
	if f == "" || len(units) == 0 || convergeMode() != cvOn {
		return
	}
	all := convergeLoadPins(bare, pass)
	for u := range units {
		all[u] = true
	}
	l := make([]string, 0, len(all))
	for u := range all {
		l = append(l, u)
	}
	sort.Strings(l)
	if convergeWrite(f, l) != nil {
		fmt.Println("converge: the session pins were not written (NWP-20261209-03)")
	}
}

// convergeDelFile is the units this session deleted because the #apps head's Gone names them. The live copy stays
// until slice 2 removes it, and the base no longer holds the unit after the deletion is published, so without this
// record the next round would read the stale live copy as a new local unit and publish it again.
func convergeDelFile(bare, pass string) string {
	d := convergeDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "deleted", convergeSessionKey(bare, pass))
}

func convergeLoadDels(bare, pass string) map[string]bool {
	var l []string
	out := map[string]bool{}
	if f := convergeDelFile(bare, pass); f != "" && convergeRead(f, &l) {
		for _, u := range l {
			out[u] = true
		}
	}
	return out
}

// convergeRecordDels adds the units this round deleted to the session's deletion record. Only the "on" mode.
func convergeRecordDels(bare, pass string, units map[string]bool) {
	f := convergeDelFile(bare, pass)
	if f == "" || len(units) == 0 || convergeMode() != cvOn {
		return
	}
	all := convergeLoadDels(bare, pass)
	n := len(all)
	for u := range units {
		all[u] = true
	}
	if len(all) == n {
		return
	}
	l := make([]string, 0, len(all))
	for u := range all {
		l = append(l, u)
	}
	sort.Strings(l)
	if convergeWrite(f, l) != nil {
		fmt.Println("converge: the session deletion record was not written (NWP-20261209-03)")
	}
}

// convergeDiscardFile is slice 2's input: one line per lost unit, "<unit>\t<scope>\t<unix minute>\t<winner>\t<loser>".
// NWP-20261211-02: the two labels are JSON strings (a tab or a newline cannot split the line): the winner is the
// stored head's PkgBy entry for the unit, the loser this phone's deviceLabel(). discard_notice.go reads the list.
func convergeDiscardFile(bare, pass string) string {
	d := convergeDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "discards", convergeSessionKey(bare, pass))
}

func convergeAppendDiscards(bare, pass, scope string, units map[string]bool, won map[string]string) {
	f := convergeDiscardFile(bare, pass)
	if f == "" || len(units) == 0 || convergeMode() != cvOn {
		return
	}
	l := make([]string, 0, len(units))
	for u := range units {
		l = append(l, u)
	}
	sort.Strings(l)
	minute := discardNoticeNow().Unix() / 60
	lost, _ := json.Marshal(deviceLabel())
	var b strings.Builder
	for _, u := range l {
		w, _ := json.Marshal(won[u])
		fmt.Fprintf(&b, "%s\t%s\t%d\t%s\t%s\n", u, convergeScopeWord(scope), minute, w, lost)
	}
	if err := os.MkdirAll(filepath.Dir(f), 0o700); err == nil {
		if fh, err := os.OpenFile(f, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600); err == nil {
			fh.WriteString(b.String())
			fh.Close()
			return
		}
	}
	fmt.Println("converge: the discard list was not written (NWP-20261209-03)")
}

// ---------------------------------------------------------------------------------------------------
// the round
// ---------------------------------------------------------------------------------------------------

// convergeRound is what the bare vault push of a round decided, for every push of that round.
type convergeRound struct {
	V      int               `json:"v"`
	Round  string            `json:"round"`
	Heads  map[string]string `json:"heads"`  // scope -> the stored head the sides were taken against
	Remote []string          `json:"remote"` // units that take the remote side in every scope
	Gone   []string          `json:"gone"`   // units the #apps head's Gone names
	// Unk is every unit unknown in any scope's base or stored head (NWP-20261225-12), sorted. Each scope's plan reads
	// it, so no scope carries, deletes or discards a unit another scope could not judge (one verdict per unit, §9.1).
	Unk []string `json:"unk,omitempty"`
	// Q is the round's sequence: every push of the round tags its head with it (NWP-20261217-06, round_tag.go).
	Q uint64 `json:"q,omitempty"`
}

func convergeRoundFile(bare, pass, round string) string {
	d := convergeDir()
	if d == "" || round == "" {
		return ""
	}
	return filepath.Join(d, "round", convergeKey(convergeSessionKey(bare, pass), round))
}

// convergeRemoteHead reads a scope's stored head and its manifest. ok is false when it could not be read; a head that
// does not exist gives "", an empty manifest and ok.
func convergeRemoteHead(base, scoped, pass string) (head string, m chunkManifest, ok bool) {
	err := recovered(func() {
		dk, blob, h, have := resolveKeyHead(base, scoped, pass)
		if !have {
			ok = true
			return
		}
		pt := unseal(dk, blob)
		if !bytes.HasPrefix(pt, cdcMagic) {
			return
		}
		if json.Unmarshal(pt[len(cdcMagic):], &m) != nil {
			return
		}
		head, ok = h, true
	})
	if err != nil {
		return "", chunkManifest{}, false
	}
	return head, m, ok
}

// convergeMoved is the units whose remote digest moved from the base: changed, or new in the remote. A unit absent in
// the remote and present in the base is NOT moved here; only Gone deletes it.
func convergeMoved(base, remote map[string]string) map[string]bool {
	out := map[string]bool{}
	for u, d := range remote {
		if bd, has := base[u]; !has || bd != d {
			out[u] = true
		}
	}
	return out
}

// convergePlanRound is the bare vault push's half: take the sides for this round and write them. oldM and head are
// the vault head the push already read.
func convergePlanRound(base, profile, pass, head string, oldM chunkManifest) {
	if convergeDir() == "" {
		return
	}
	round := os.Getenv("NOWHERE_ROUND")
	f := convergeRoundFile(profile, pass, round)
	if f == "" {
		return // every push of this pass logs no-round
	}
	r := convergeRound{V: 1, Round: round, Heads: map[string]string{}}
	remote := map[string]bool{}
	unk := map[string]bool{} // NWP-20261225-12: units unknown in a scope's base or stored head: no verdict for them
	var maxQ uint64          // NWP-20261217-06: the largest round sequence among the heads read here
	own, _ := convergeOwn()
	other := map[string]bool{} // NWP-20261230-21: another phone's own units in any scope's stored head
	for _, sc := range convergeScopes {
		// The base is read first: its unknown set counts even when the stored head is unreadable or the other side
		// has no index, so a pin or another scope's movement never puts such a unit in Remote.
		b, hasB := convergeReadBase(profileRefV2(profile+sc, pass))
		if hasB {
			for _, u := range b.Unk {
				unk[u] = true
			}
		}
		h, m := head, oldM
		if sc != "" {
			var ok bool
			if h, m, ok = convergeRemoteHead(base, profile+sc, pass); !ok {
				continue // that scope's own push will find its head unreadable
			}
		}
		if m.Rnd != nil && m.Rnd.Q > maxQ {
			maxQ = m.Rnd.Q
		}
		r.Heads[sc] = h
		for u := range convergeOtherOwn(m, own) {
			other[u] = true
		}
		rs, rUnk, rIdx := pkgSumPartOf(m)
		for u := range rUnk {
			unk[u] = true
		}
		if !hasB || !b.Idx || !rIdx {
			continue // doubt: this scope's movement is not knowable, and its own push takes today's path
		}
		for u := range convergeMoved(b.Sum, rs) {
			remote[u] = true
		}
	}
	if ah, am, ok := convergeRemoteHead(base, profile+"#apps", pass); ok {
		r.Heads["#apps"] = ah
		for u := range am.Gone {
			r.Gone = append(r.Gone, u)
		}
	}
	for u := range convergeLoadPins(profile, pass) {
		remote[u] = true
	}
	for u := range unk {
		delete(remote, u) // a unit no digest says moved takes today's path, in every scope (one verdict per unit)
	}
	for u := range own {
		delete(remote, u) // NWP-20261228-01: this phone's own unit takes no verdict; with no list each plan doubts
	}
	for u := range other {
		delete(remote, u) // NWP-20261230-21: another phone's own unit takes no verdict in any scope
	}
	for u := range remote {
		r.Remote = append(r.Remote, u)
	}
	r.Unk = convergeSortedSet(unk)
	sort.Strings(r.Remote)
	sort.Strings(r.Gone)
	r.Q = roundTagNext(maxQ)
	if convergeWrite(f, r) != nil {
		os.Remove(f)
	}
}

// ---------------------------------------------------------------------------------------------------
// one scope's plan, and its counts
// ---------------------------------------------------------------------------------------------------

// convergePlan is one push's verdicts. apply is true only in the "on" mode with no doubt: then carry is excluded from
// the walk and carried by hash from the stored head, and del is excluded and not carried.
type convergePlan struct {
	mode    convergeModeT
	scope   string
	bare    string
	pass    string
	why     string          // "" or the fixed doubt word
	refuse  bool            // on, and the stored head moved after the round took its verdicts: the push is refused
	apply   bool            // on, no doubt: the walk excludes carry+del and the carry runs
	remote  map[string]bool // every unit taking the remote side (pins included)
	carry   map[string]bool // remote-side units the stored head holds: carried by hash
	del     map[string]bool // remote-side units absent in the stored head, named in Gone: deleted
	pinned  map[string]bool
	unk     map[string]bool // NWP-20261225-12: units unknown in this scope's base or stored head: no verdict, counted
	own     map[string]bool // NWP-20261228-01: this phone's own units: no verdict, the local copy, counted as own
	bsum    map[string]string
	rsum    map[string]string
	carried bool // the carry ran and carried every unit in carry
	logged  bool // finish ran: one line per round and scope
	// rby is the stored head's PkgBy (NWP-20261211-02): unit -> the label of the phone that won it. A discard's entry
	// names it as the winner.
	rby map[string]string
	// woke is the units whose only local write is the sign-in boot wake's (NWP-20261230-01, applySettled): finish
	// reads them as not moved here.
	woke map[string]bool
	oldM chunkManifest // the stored manifest the plan was taken against, for applySettled's span check
	// other is another phone's own units in this scope's stored head (NWP-20261230-21, convergeOtherOwn): unit -> that
	// phone's label. No verdict, counted as other. othc is those the plan carries by hash (the walk skips them).
	other map[string]string
	othc  map[string]bool
}

// convergeTesting is test-only: a hook run after a plan is made, before the walk (to move a head under it).
var convergeAfterPlanHook func()

// convergeScopeOn reports whether a push takes part in a round: an incremental seal of the vault, #de, #keys or #apps.
func convergeScopeOn(profile string) bool {
	if !incrementalSeal() {
		return false
	}
	_, sc := convergeSplit(profile)
	return sc == "" || sc == "#de" || sc == "#keys" || sc == "#apps"
}

// convergePlanFor makes this push's plan. nil when the flag is off or off-device: today's path, no log line.
func convergePlanFor(profile, pass, head string, oldM chunkManifest) *convergePlan {
	if convergeDir() == "" || !convergeScopeOn(profile) {
		return nil
	}
	bare, sc := convergeSplit(profile)
	p := &convergePlan{mode: convergeMode(), scope: sc, bare: bare, pass: pass}
	doubt := func(w string) *convergePlan { p.why = w; return p }
	var r convergeRound
	f := convergeRoundFile(bare, pass, os.Getenv("NOWHERE_ROUND"))
	if f == "" || !convergeRead(f, &r) || r.V != 1 {
		return doubt("no-round")
	}
	rh, ok := r.Heads[sc]
	if !ok {
		return doubt("no-head")
	}
	if rh != head {
		// The verdicts were taken against another head. Today's path would publish this scope without them and
		// replace what moved it, so the "on" mode refuses (measure only logs). expectRef cannot see this: the push
		// read the moved head itself, and it may not move again before the publish.
		p.refuse = p.mode == cvOn
		return doubt("head-moved")
	}
	own, ok := convergeOwn()
	if !ok {
		return doubt("no-own") // NWP-20261228-01: which units are this phone's is not known: fail closed
	}
	p.own = own
	p.remote, p.pinned = map[string]bool{}, convergeLoadPins(bare, pass)
	for _, u := range r.Remote {
		p.remote[u] = true
	}
	for u := range p.own {
		delete(p.remote, u) // this phone's own unit is never carried, deleted, discarded or pinned
	}
	gone := map[string]bool{}
	for _, u := range r.Gone {
		gone[u] = true
	}
	if sc == "#apps" {
		p.unk = map[string]bool{} // NWP-20261225-12: the round's unknown units; a retry of this plan is refused
		for _, u := range r.Unk {
			p.unk[u] = true
		}
		// #apps holds no digest in the verdict (§9.1): the data scopes decide each unit's side. The plan applies, and
		// lifts STALE BASE (exempt), only when the round accounts for every app that moved here since the base: a
		// moved app outside the remote side would be replaced by this phone's copy, so that is doubt (today's path).
		if !carryEssential() {
			return doubt("uncarryable") // the essential carry is what takes the stored line and files
		}
		b, hasB := convergeReadBase(profileRefV2(profile, pass))
		if !hasB || !b.AppsOK {
			return doubt("no-base")
		}
		rs := convergeAppsSums(oldM)
		for _, m := range []map[string]string{b.Apps, rs} {
			for u := range m {
				bd, inB := b.Apps[u]
				rd, inR := rs[u]
				// Each continue is a row of §9.1's "The rule" table. Unchanged since the base: nothing moved. On the
				// remote side: the round takes the stored side. Absent in the stored head, present in the base (the
				// loop ranges over the base and the stored sums, so !inR implies inB): a deletion only if Gone names
				// it, which the carry drops; otherwise keep local, the walk publishes this phone's line
				// (NWP-20270104-11). Absence is never read as a deletion on its own. This phone's own unit
				// (NWP-20261228-01): its local line is published. Any other unit moved outside the verdicts: doubt.
				if inB == inR && bd == rd || p.remote[u] || !inR || p.own[u] {
					continue
				}
				return doubt("apps-moved")
			}
		}
		p.carry = map[string]bool{}
		for u := range p.remote {
			if _, has := oldM.Apps[u]; !has {
				continue
			}
			n := 0
			for rel, r := range oldM.Ess {
				if carryPkgOf(rel) != u {
					continue
				}
				if r.S < 0 || r.E > len(oldM.Chunks) || r.E <= r.S {
					return doubt("uncarryable")
				}
				n++
			}
			if n == 0 {
				return doubt("uncarryable") // a line with no stored files: the carry would publish an app it cannot install
			}
			p.carry[u] = true
		}
		p.apply = p.mode == cvOn
		return p
	}
	b, hasB := convergeReadBase(profileRefV2(profile, pass))
	switch {
	case !hasB:
		return doubt("no-base")
	case !b.Idx:
		return doubt("unindexed-base")
	}
	rs, rUnk, rIdx := pkgSumPartOf(oldM)
	if !rIdx {
		if head == "" && len(oldM.Chunks) == 0 {
			rs = map[string]string{} // no stored head in this scope: nothing to carry, nothing moved
		} else {
			return doubt("unindexed-remote")
		}
	}
	p.bsum, p.rsum = b.Sum, rs
	// NWP-20261225-12: a unit unknown in the base or the stored head is never carried, deleted, discarded or pinned:
	// it takes today's path (the local copy), and the rest of the scope converges. The round's set holds the units
	// unknown in every scope, so a unit unknown in the vault is not deleted in #de either.
	p.unk = map[string]bool{}
	for _, l := range [][]string{r.Unk, b.Unk} {
		for _, u := range l {
			p.unk[u] = true
		}
	}
	for u := range rUnk {
		p.unk[u] = true
	}
	for u := range p.unk {
		delete(p.remote, u)
	}
	// NWP-20261230-21: another phone's own unit takes no verdict. Its owner's stored head names it, so a digest missing
	// from this phone's base (or the round's) does not make it unknown here: the owner's span is carried below.
	p.other, p.othc = convergeOtherOwn(oldM, p.own), map[string]bool{}
	for u := range p.other {
		delete(p.remote, u)
		delete(p.unk, u)
	}
	p.carry, p.del = map[string]bool{}, map[string]bool{}
	dels := convergeLoadDels(bare, pass) // deleted by an earlier round of this session: the base no longer holds them
	for u := range p.remote {
		if _, has := rs[u]; has {
			if u == "" || u == chooserPkg {
				return doubt("uncarryable")
			}
			if _, _, ok := pkgSpanChunks(oldM, u); !ok {
				return doubt("uncarryable")
			}
			p.carry[u] = true
		} else if _, inBase := b.Sum[u]; (inBase || dels[u]) && gone[u] {
			p.del[u] = true
		}
	}
	for _, from := range []map[string]bool{convergeKeySet(b.Sum), dels} {
		for u := range from {
			if _, has := rs[u]; !p.own[u] && p.other[u] == "" && !has && gone[u] && !p.remote[u] && !p.unk[u] {
				p.remote[u], p.del[u] = true, true // deleted on another phone (Gone names it), or by this session earlier
			}
		}
	}
	p.oldM = oldM // NWP-20261230-01: applySettled carries a woke unit by this head's span
	for u := range p.other {
		// NWP-20261230-21: the stored span is carried by hash, so this phone's restored copy never replaces the other
		// phone's device state. A span that cannot be carried leaves the local copy in the walk: no doubt.
		if _, has := rs[u]; !has {
			continue
		}
		if _, _, ok := pkgSpanChunks(oldM, u); !ok {
			continue
		}
		p.carry[u], p.othc[u] = true, true
	}
	p.rby = oldM.PkgBy // NWP-20261211-02: the winner of each unit, for the discard list
	p.apply = p.mode == cvOn
	return p
}

// convergeKeySet is the units of a digest map.
func convergeKeySet(m map[string]string) map[string]bool {
	out := make(map[string]bool, len(m))
	for u := range m {
		out[u] = true
	}
	return out
}

// refused reports whether the "on" mode refuses this push: its stored head moved after the round took its verdicts.
func (p *convergePlan) refused() bool { return p != nil && p.refuse }

// exempt reports whether the STALE BASE refusal is lifted for this push: on, no doubt, and the plan was taken against
// the head this push read (convergePlanFor checked the round's binding). The in-flight expectRef check is untouched.
func (p *convergePlan) exempt() bool {
	return p != nil && p.apply && p.why == ""
}

// appsCarried is the #apps half of p.carried: after the essential carry, every remote-side app holds the stored head's
// Apps line in the index this seal publishes, and every stored file of it is carried with the stored chunk hashes. A
// miss leaves p.carried false, so the exempt push is refused (converge-carry) instead of losing the stored copy.
func (p *convergePlan) appsCarried(oldM chunkManifest, src string, chunks []string, carried map[string]essRegion) {
	if p == nil || p.scope != "#apps" || !p.apply || p.why != "" {
		return
	}
	p.carried = false
	idx := appManifestLines(src)
	for u := range p.carry {
		if line, ok := idx[u]; !ok || line != oldM.Apps[u] {
			return
		}
		n := 0
		for rel, r := range oldM.Ess {
			if carryPkgOf(rel) != u {
				continue
			}
			c, ok := carried[rel]
			if !ok || c.S < 0 || c.E > len(chunks) || c.E-c.S != r.E-r.S ||
				strings.Join(chunks[c.S:c.E], ",") != strings.Join(oldM.Chunks[r.S:r.E], ",") {
				return
			}
			n++
		}
		if n == 0 {
			return
		}
	}
	p.carried = true
}

// exclude adds the units the walk must skip to excl (nil-safe). Only when the plan applies.
func (p *convergePlan) exclude(excl map[string]bool) map[string]bool {
	if p == nil || !p.apply || p.why != "" || p.scope == "#apps" {
		return excl
	}
	for u := range p.carry {
		if excl == nil {
			excl = map[string]bool{}
		}
		excl[u] = true
	}
	for u := range p.del {
		if excl == nil {
			excl = map[string]bool{}
		}
		excl[u] = true
	}
	return excl
}

// carryExcluded is what pkgSumFinishIn.excluded gets: the carried units, never the deleted ones (they are absent).
func (p *convergePlan) carryExcluded(excl map[string]bool) map[string]bool {
	if p == nil || !p.apply || p.why != "" || p.scope == "#apps" {
		return excl
	}
	out := map[string]bool{}
	for u := range excl {
		if !p.del[u] {
			out[u] = true
		}
	}
	return out
}

// runCarry re-emits each carried unit's stored span by hash, before the footer (carryUnfetched). already is the spans
// the unfetched carry put into this seal (sealCarryUnfetched): both carries read the same stored head, so a unit in
// already is carried, and is never carried twice. A second copy would stay outside PkgSpan (the later span map entry
// replaces the earlier), so the next sign-in's unfetched plan would skip one copy and fetch the other (RF-004).
func (p *convergePlan) runCarry(oldM chunkManifest, chunks []string, already map[string][][2]int) ([]string, map[string][][2]int, map[string]int64, int) {
	if p == nil || !p.apply || p.why != "" || p.scope == "#apps" || len(p.carry) == 0 || len(chunks) == 0 {
		if p != nil {
			p.carried = p.apply && p.why == "" && len(p.carry) == 0
		}
		return chunks, nil, nil, 0
	}
	want, done := map[string]bool{}, 0
	for u := range p.carry {
		if _, ok := already[u]; ok {
			done++
			continue
		}
		want[u] = true
	}
	if len(want) == 0 {
		p.carried = true
		return chunks, nil, nil, 0
	}
	out, spans, pkgB, n := carryUnfetched(oldM, chunks, nil, want, nil)
	p.carried = len(spans)+done == len(p.carry)
	return out, spans, pkgB, n
}

// convergeLocalDigests digests the units in want from the local tree src, by the seal's own entry rule
// (writeTarEntryChecked: the tar header's type and mode, and for a regular file its size and a keyed hash of its
// bytes). Used for the units the walk skipped because they take the remote side, so a discard is told from same bytes.
func convergeLocalDigests(profile string, dk []byte, src string, want map[string]bool) map[string]string {
	return convergeUnitDigests(profile, dk, src, want)
}

// convergeUnitDigests is convergeLocalDigests' walk, keyed with key in place of the data key (NWP-20261230-01: the
// settle record digests with its own key, by the same entry rule and the same od-hold walk).
func convergeUnitDigests(profile string, key []byte, src string, want map[string]bool) map[string]string {
	if len(want) == 0 {
		return nil
	}
	kind := pkgSumKindOf(profile)
	b := newPkgSumBuilder(kind, key)
	visit := func(p, rel string, info os.FileInfo) {
		if info.Mode()&os.ModeSymlink != 0 || !(info.IsDir() || info.Mode().IsRegular()) {
			return
		}
		hdr, err := tar.FileInfoHeader(info, "")
		if err != nil {
			return
		}
		es := entrySum{rel: filepath.ToSlash(rel), typ: hdr.Typeflag, mode: hdr.Mode, ok: true}
		if info.Mode().IsRegular() {
			fh, err := os.Open(p)
			if err != nil {
				return
			}
			mac := newContentMAC(b.key)
			n, err := io.Copy(mac, fh)
			fh.Close()
			if err != nil {
				return
			}
			es.size, es.h = n, sumHex(mac)
		}
		b.add(es)
	}
	walk := func(root string) {
		filepath.Walk(filepath.Join(src, root), func(p string, info os.FileInfo, err error) error {
			if err != nil {
				return nil
			}
			rel, _ := filepath.Rel(src, p)
			if info.IsDir() && (isPlayDownloadPath(rel) || strings.HasPrefix(info.Name(), mediaCacheDirName) || isOdFetchStagePath(rel) || isAppCodeStagePath(rel)) {
				return filepath.SkipDir
			}
			if cacheDir, _ := isAppCacheRel(rel); info.IsDir() && cacheDir {
				visit(p, rel, info) // NWP-20270104-05: the seal's entry rule -- the folder's entry, none of its files
				return filepath.SkipDir
			}
			if info.Mode().IsRegular() && isMediaTempName(info.Name()) {
				return nil
			}
			visit(p, rel, info)
			return nil
		})
	}
	for u := range want {
		if kind == pkgSumKeys {
			if info, err := os.Lstat(filepath.Join(src, u+".keys")); err == nil {
				visit(filepath.Join(src, u+".keys"), u+".keys", info)
			}
			continue
		}
		walk(u)
		walk(filepath.Join(chooserPkg, odHoldDirName, u))
	}
	sum, _, _ := b.finish(pkgSumFinishIn{})
	out := map[string]string{}
	for u := range want {
		if d, ok := sum[u]; ok {
			out[u] = d
		}
	}
	return out
}

// convergeCounts are one round's per-verdict counts for one scope.
type convergeCounts struct {
	unchanged, local, remote, same, discard, newRemote, deleted, pinned, unknown, own, woke, other int
}

// finish counts the verdicts, records this scope's discards and pins them, and logs the round's line. local is the
// local digest of every unit (the walk's index merged with convergeLocalDigests for the skipped ones); nil when the
// local tree had no index (then only the remote-side counts are known).
func (p *convergePlan) finish(local map[string]string) {
	if p == nil || p.logged {
		return
	}
	p.logged = true
	if p.refuse {
		fmt.Printf("converge %s: scope %s doubt=1 why=%s -- refused (NWP-20261209-03)\n", p.mode, convergeScopeWord(p.scope), p.why)
		return
	}
	if p.why != "" {
		fmt.Printf("converge %s: scope %s doubt=1 why=%s -- today's path (NWP-20261209-03)\n", p.mode, convergeScopeWord(p.scope), p.why)
		return
	}
	if p.scope == "#apps" {
		fmt.Printf("converge %s: scope apps remote=%d -- the stored line and files carried (NWP-20261209-03)\n", p.mode, len(p.carry))
		return
	}
	var c convergeCounts
	lost := map[string]bool{}
	// pin is every unit carried from the stored head while this phone's live copy differs from it: until slice 2 swaps
	// the live copy, that copy is stale, and a later round would read it as a local change and publish it over the
	// stored one. A lost unit (a discard) is one of them.
	pin := map[string]bool{}
	units := map[string]bool{}
	for _, m := range []map[string]string{p.bsum, p.rsum, local} {
		for u := range m {
			units[u] = true
		}
	}
	for u := range p.unk {
		units[u] = true
	}
	for u := range units {
		if p.own[u] {
			c.own++ // NWP-20261228-01: this phone's own unit: no verdict, no discard, no pin
			continue
		}
		if p.other[u] != "" {
			c.other++ // NWP-20261230-21: another phone's own unit: no verdict, no discard, no pin
			continue
		}
		if p.unk[u] {
			c.unknown++ // NWP-20261225-12: no digest says what moved: no verdict, no discard, no pin
			continue
		}
		bd, inB := p.bsum[u]
		rd, inR := p.rsum[u]
		ld, inL := local[u]
		localMoved := inL != inB || ld != bd
		if p.woke[u] {
			// NWP-20261230-01: the local copy still holds what the settle recorded after the sign-in boot wake: the
			// wake's write is not a change here. A local-side woke unit is carried, never pinned.
			localMoved = false
			c.woke++
		}
		if !p.remote[u] {
			if localMoved {
				c.local++
			} else {
				c.unchanged++
			}
			continue
		}
		if inR && !p.del[u] && !(inL && ld == rd) {
			pin[u] = true
		}
		switch {
		case p.del[u]:
			c.deleted++
		case !inR:
			c.local++ // the stored head does not hold it in this scope: the local copy stays
		case inL && ld == rd:
			c.same++
		case p.pinned[u] && inB && rd == bd:
			c.pinned++ // the remote did not move: the unit takes the remote side because this phone lost it earlier
		case localMoved && local != nil:
			// a known local change, a removal included: the base held the unit and this phone's tree no longer does
			// (RF-007). With no local index (local nil) absence is unknown, never a change.
			c.discard++
			lost[u] = true
		case !inB:
			c.newRemote++
		default:
			c.remote++
		}
	}
	convergeAppendDiscards(p.bare, p.pass, p.scope, lost, p.rby)
	convergePin(p.bare, p.pass, pin)
	convergeRecordDels(p.bare, p.pass, p.del)
	fmt.Printf("converge %s: scope %s unchanged=%d local=%d remote=%d same=%d discard=%d new=%d deleted=%d pinned=%d unknown=%d own=%d other=%d woke=%d doubt=0 (NWP-20261209-03)\n",
		p.mode, convergeScopeWord(p.scope), c.unchanged, c.local, c.remote, c.same, c.discard, c.newRemote, c.deleted, c.pinned, c.unknown, c.own, c.other, c.woke)
}

// ---------------------------------------------------------------------------------------------------
// #keys: one group per bundle, under the flag on only (item 6)
// ---------------------------------------------------------------------------------------------------

// convergeKeysGroups is set by pushProfile for a #keys seal with the flag on. groupUnit then makes each root
// <pkg>.keys file its own unit, so the head gets a PkgSpan per bundle. Off and measure keep today's loose-root group.
var convergeKeysGroups bool

// convergeKeysExcl is the #keys bundles the walk skips (the remote side), set with convergeKeysGroups.
var convergeKeysExcl map[string]bool

// convergeKeysUnit is groupUnit's #keys arm: the package of a root <pkg>.keys file, or "".
func convergeKeysUnit(r string, isDir bool) string {
	if !convergeKeysGroups || isDir {
		return ""
	}
	return pkgSumUnit(pkgSumKeys, r, false)
}

// convergeKeysSkip reports whether the walk skips this root bundle: it takes the remote side.
func convergeKeysSkip(rel string, isDir bool) bool {
	if len(convergeKeysExcl) == 0 || isDir {
		return false
	}
	u := pkgSumUnit(pkgSumKeys, filepath.ToSlash(rel), false)
	return u != "" && convergeKeysExcl[u]
}

// convergeLocalSums is the local digest of every unit, for the counts: the walk's index, with the units the walk
// skipped (the remote side) digested from the local tree. nil when the walk built no index. NWP-20261225-12: a
// partial index (idx true, a seal with unknown units) counts too; its unknown units are absent from walk, and a unit
// this seal carried unread with no digest is unknown in the stored head too, so the plan gives it no verdict.
func convergeLocalSums(profile string, dk []byte, src string, p *convergePlan, walk map[string]string, idx bool) map[string]string {
	if p == nil || p.why != "" || p.scope == "#apps" || !idx {
		return nil
	}
	out := map[string]string{}
	for u, d := range walk {
		out[u] = d
	}
	if !p.apply {
		return out // measure: the walk read every unit
	}
	skipped := map[string]bool{}
	for u := range p.carry {
		skipped[u] = true
		delete(out, u) // the index holds the carried (stored) digest, not this phone's
	}
	for u := range p.del {
		skipped[u] = true
		delete(out, u)
	}
	for u, d := range convergeLocalDigests(profile, dk, src, skipped) {
		out[u] = d
	}
	return out
}

// convergeAppsStage applies the #apps verdict: each remote-side app the stored #apps head holds leaves this seal's
// stage (roamd's scratch copy, rebuilt on every seal; app_carry.go's unionAppManifest writes into it the same way), so
// the existing essential carry takes the stored line and the stored files by hash. Only with the flag on.
func convergeAppsStage(src string, p *convergePlan) {
	if p == nil || !p.apply || p.why != "" || p.scope != "#apps" || len(p.carry) == 0 {
		return
	}
	mf := filepath.Join(src, appManifestRel)
	if b, err := os.ReadFile(mf); err == nil {
		var keep []string
		for _, ln := range strings.Split(string(b), "\n") {
			pkg := strings.TrimRight(ln, "\r")
			if i := strings.IndexByte(pkg, '\t'); i > 0 {
				pkg = pkg[:i]
			}
			if ln != "" && p.carry[pkg] {
				continue
			}
			keep = append(keep, ln)
		}
		if os.WriteFile(mf, []byte(strings.Join(keep, "\n")), 0o600) != nil {
			p.why = "uncarryable"
			return
		}
	}
	for u := range p.carry {
		os.RemoveAll(filepath.Join(src, u))
	}
}

// carriedSpans is the unfetched carry's spans plus the convergence carry's, for the digest finish, in a map of its
// own (neither input changes). With no convergence carry it is the unfetched carry's map itself, as before 1b.
func carriedSpans(unf, cv map[string][][2]int) map[string][][2]int {
	if len(cv) == 0 {
		return unf
	}
	out := make(map[string][][2]int, len(unf)+len(cv))
	for k, v := range unf {
		out[k] = v
	}
	for k, v := range cv {
		out[k] = v
	}
	return out
}
