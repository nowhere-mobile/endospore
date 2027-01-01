package main

// NWP-20261230-01 (docs/multi-device-convergence.md §9.1, "The sign-in boot wake"): THE SETTLE RECORD, behind
// NOWHERE_CONVERGE. Decisions: docs/product-decisions.md, 2026-12-03 (M1: app data on the beta ring), 2026-11-17
// (answer 1: first-wins per app with a discard notice) and 2026-10-24 (at sign-in, every app that asked to start at
// boot gets the boot broadcasts once the restore has landed).
//
// THE PROBLEM. The sign-in boot wake (boot_wake.go) sends the boot broadcasts to every app that asked for them, after
// the restore. Their receivers write the app's data. A round measures "changed here" against the base (what this
// phone restored), so every woken app read as changed on BOTH phones: the first phone to save published its wake
// bytes, and the second phone's real edit of that app was a discard.
//
// THE RECORD. After the wake, roamd runs `converge-settle <name> <pass> <ce-dir> <de-dir>` (CV1b). For each package in
// the session's woke list ($NOWHERE_STATE/restore-receipts/converge.woke, roamd's bootwake op appends one package a
// line) that is not this phone's own, the record keeps, per scope (the vault "" and "#de"): b, the base digest of the
// unit, and d, the unit's digest of the local tree now, by convergeLocalDigests' entry rule, keyed with the record's
// own random key k (the record never holds the profile's data key). The record is session state: it lives under the
// restore-receipts directory, so it has the receipts' lifecycle (converge.go, THE SESSION).
//
// LIVE. An entry is live while the scope's current base digest of its unit equals b. A round that advances the
// unit's base (this phone published a change, or took a remote copy) ends it. A live entry is never replaced.
//
// THE ROUND (applySettled, called right after convergePlanFor). A live unit whose settle-keyed digest of the local
// tree still equals d is WOKE: its only local write is the wake's. finish reads a woke unit as not moved here. A woke
// unit on the local side whose stored digest equals its base is carried by hash from the stored head (only when the
// plan applies), so this phone's wake bytes are never published and the stored digest does not move. It is not
// pinned: a later real edit (local digest != d) publishes as before. A woke unit that cannot be carried stays on
// today's path; the plan does not doubt.
//
// RESIDUALS. An edit made before the settle reads as the wake's until the next edit. A write the app makes after the
// settle (a job its receiver scheduled) still reads as a change here.
//
// PRIVACY. The record and the list hold package names, on the state tmpfs only. The command's line holds counts.

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// convergeSettleScopes are the scopes the sign-in boot wake writes and the settle records.
var convergeSettleScopes = []string{"", "#de"}

// convergeSettleEntry is one unit's settle: b, its base digest when settled, and d, its settle-keyed local digest.
type convergeSettleEntry struct {
	B string `json:"b"`
	D string `json:"d"`
}

// convergeSettleRec is the session's settle record: k is the hex of the 32-byte digest key, s is scope -> unit -> entry.
type convergeSettleRec struct {
	V int                                       `json:"v"`
	K string                                    `json:"k"`
	S map[string]map[string]convergeSettleEntry `json:"s"`
	// Seen is every unit a settle has looked at in this session, sorted.
	Seen []string `json:"seen,omitempty"`
}

// convergeWokeFile is the session's woke list (roamd's bootwake op appends it), or "" off-device.
func convergeWokeFile() string {
	d := restoreReceiptDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "converge.woke")
}

// convergeSettleFile is the session's settle record, or "" when the flag is off or off-device.
func convergeSettleFile(bare, pass string) string {
	d := convergeDir()
	if d == "" {
		return ""
	}
	return filepath.Join(d, "settled", convergeSessionKey(bare, pass))
}

// convergeReadSettle reads the record. exists is false when there is no file; ok is false when one exists and is not
// a version-1 record with a 32-byte key.
func convergeReadSettle(f string) (rec convergeSettleRec, key []byte, exists, ok bool) {
	if _, err := os.Stat(f); os.IsNotExist(err) {
		return convergeSettleRec{}, nil, false, true
	}
	if !convergeRead(f, &rec) || rec.V != 1 {
		return convergeSettleRec{}, nil, true, false
	}
	key, err := hex.DecodeString(rec.K)
	if err != nil || len(key) != 32 {
		return convergeSettleRec{}, nil, true, false
	}
	return rec, key, true, true
}

// convergeLive reports whether a settle entry is live: the scope's base holds the unit with the entry's base digest.
func convergeLive(e convergeSettleEntry, bsum map[string]string, u string) bool {
	bd, in := bsum[u]
	return in && bd == e.B
}

// convergeWokeUnits reads the woke list: the valid package names, deduplicated and sorted. ok is false when the list
// cannot be read (a missing list included).
func convergeWokeUnits() ([]string, bool) {
	f := convergeWokeFile()
	if f == "" {
		return nil, false
	}
	b, err := os.ReadFile(f)
	if err != nil {
		return nil, false
	}
	set := map[string]bool{}
	for _, ln := range strings.Split(string(b), "\n") {
		if ln = strings.TrimRight(ln, "\r"); convergeOwnName(ln) {
			set[ln] = true
		}
	}
	return convergeSortedSet(set), true
}

// convergeSettle settles the woken units of one session. word is "" or the fixed refusal word; on a refusal nothing
// was written.
func convergeSettle(bare, pass, ceDir, deDir string) (settled, skipped int, word string) {
	if bare == "" || pass == "" || ceDir == "" || deDir == "" || strings.IndexByte(bare, '#') >= 0 {
		return 0, 0, "usage"
	}
	f := convergeSettleFile(bare, pass)
	if f == "" {
		return 0, 0, "" // the flag is off, or off-device: nothing to do
	}
	woke, ok := convergeWokeUnits()
	if !ok {
		return 0, 0, "list"
	}
	own, ok := convergeOwn()
	if !ok {
		// Which units are this phone's own is not known: settle nothing (the plan doubts no-own anyway).
		return 0, len(woke) * len(convergeSettleScopes), "no-own"
	}
	rec, key, exists, ok := convergeReadSettle(f)
	if !ok {
		return 0, 0, "record" // never replace a record whose live entries cannot be read
	}
	if !exists {
		key = make([]byte, 32)
		if _, err := rand.Read(key); err != nil {
			return 0, 0, "key"
		}
		rec = convergeSettleRec{V: 1, K: hex.EncodeToString(key)}
	}
	if rec.S == nil {
		rec.S = map[string]map[string]convergeSettleEntry{}
	}
	dirs := map[string]string{"": ceDir, "#de": deDir}
	for _, sc := range convergeSettleScopes {
		b, hasB := convergeReadBase(profileRefV2(bare+sc, pass))
		want := map[string]bool{}
		for _, u := range woke {
			if own[u] {
				continue // this phone's own unit takes no verdict: nothing to settle
			}
			bd, in := b.Sum[u]
			e, had := rec.S[sc][u]
			switch {
			case !hasB || !b.Idx || !in:
				skipped++ // no base digest to tie the entry to
			case had && e.B == bd:
				skipped++ // live: never settled twice
			default:
				want[u] = true
			}
		}
		if len(want) == 0 {
			continue
		}
		now := convergeUnitDigests(bare+sc, key, dirs[sc], want)
		for _, u := range convergeSortedSet(want) {
			d, has := now[u]
			if !has {
				skipped++ // no local data: nothing the wake wrote
				continue
			}
			if rec.S[sc] == nil {
				rec.S[sc] = map[string]convergeSettleEntry{}
			}
			rec.S[sc][u] = convergeSettleEntry{B: b.Sum[u], D: d}
			settled++
		}
	}
	if settled == 0 {
		return 0, skipped, ""
	}
	if convergeWrite(f, rec) != nil { // temp + rename: a failed write leaves the previous record as it was
		return 0, 0, "write"
	}
	return settled, skipped, ""
}

// runConvergeSettle is the `converge-settle <name> <pass> <ce-dir> <de-dir>` verb. No store argument and no store
// read. Exit 0: written, nothing to do, or the flag off; exit 1: refused (usage, an unreadable woke list or record, a
// failed write). One line, counts only.
func runConvergeSettle(args []string) {
	if len(args) != 4 {
		fmt.Println("converge settle: refused usage (NWP-20261230-01)")
		os.Exit(1)
	}
	settled, skipped, word := convergeSettle(args[0], args[1], args[2], args[3])
	switch word {
	case "":
		fmt.Printf("converge settle: settled=%d skipped=%d (NWP-20261230-01)\n", settled, skipped)
	case "no-own":
		fmt.Printf("converge settle: settled=%d skipped=%d why=no-own (NWP-20261230-01)\n", settled, skipped)
	default:
		fmt.Printf("converge settle: refused %s (NWP-20261230-01)\n", word)
		os.Exit(1)
	}
}

// applySettled marks this round's woke units (the header's THE ROUND): every live entry of this scope whose unit's
// settle-keyed digest of src still equals d. When the plan applies, a woke unit on the local side whose stored digest
// equals its base digest is carried by hash, so the walk skips it and the stored digest does not move. nil-safe; the
// vault and #de only, and only a plan with no doubt.
func (p *convergePlan) applySettled(src string) {
	if p == nil || p.why != "" || (p.scope != "" && p.scope != "#de") {
		return
	}
	rec, key, exists, ok := convergeReadSettle(convergeSettleFile(p.bare, p.pass))
	if !exists || !ok {
		return
	}
	live := map[string]string{}
	for u, e := range rec.S[p.scope] {
		if convergeLive(e, p.bsum, u) && !p.own[u] && !p.unk[u] {
			live[u] = e.D
		}
	}
	if len(live) == 0 {
		return
	}
	want := map[string]bool{}
	for u := range live {
		want[u] = true
	}
	now := convergeUnitDigests(p.bare+p.scope, key, src, want)
	p.woke = map[string]bool{}
	for u, d := range live {
		if nd, has := now[u]; has && nd == d {
			p.woke[u] = true
		}
	}
	if !p.apply {
		return // measure: the woke units are counted, nothing published changes
	}
	for _, u := range convergeSortedSet(p.woke) {
		if p.remote[u] || u == "" || u == chooserPkg {
			continue // a remote-side unit is carried already; the root and the chooser are never carried
		}
		rd, inR := p.rsum[u]
		bd, inB := p.bsum[u]
		if !inR || !inB || rd != bd {
			continue
		}
		if _, _, ok := pkgSpanChunks(p.oldM, u); !ok {
			continue // today's path for this unit: the plan does not doubt
		}
		p.carry[u] = true
	}
}
