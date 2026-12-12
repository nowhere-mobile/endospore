package main

// NWP-20261226-03 (slice 4 of docs/multi-device-convergence.md, §10 row 4; §6.3 "The rule"; decided 2026-10-20 and
// 2026-11-17): THE TEXTS' MERGE-IN PLANS, as pure functions over DECODED records. NOTHING CALLS THESE YET: no verb, no
// store access, no clock read, nothing at sign-in or at a save, on any ring. The later slices wire them behind
// NOWHERE_CONVERGE, as rec_wire.go wires the call log's plan.
//
// THE RECORDS: recSetSms and recSetMms, ID the lowercase hex of recSmsID / recMmsID (rec_sms.go, K2), Row the row as
// the tool printed it. recSmsFromRows and recMmsFromRows make one record an identity: the first row in canonical order
// (sorted by its framed fields, as recSetFold sorts a call's), with read, seen and locked OR'd over every row.
//
// THE PLANS, recPlanSms and recPlanMms: recPlanCall's rules (§6.3, "The rule") for texts:
//   - INSERT a remote record whose id no live row holds and which is not in deleted;
//   - DELETE every live handle whose id is in deleted;
//   - FLAGS: read, seen and locked each merged as OR (§6.3: read on any phone is read); one op for each live row whose
//     merged flags differ from its own;
//   - OUT: the live records not deleted and the inserted ones, flags OR'd with the remote side, sorted, one an id.
//
// Two live rows of one id are one record: neither is deleted, Out holds one record and Dup counts the second. Two remote
// records of one id fold as recSmsFromRows folds them. deleted holds ids; only a true value deletes. The inputs are not
// changed; the same inputs, in any order, give the same plan.
//
// MMS PARTS: an MMS is a record like any other under "The rule". A remote MMS no live row holds and not deleted is
// INSERTED, media or not, and Insert carries its whole decoded row (addrs, text parts and the media count unchanged), so
// the later format and the chooser's apply can move its part files. Superseded by §6.3's `#rec text record v1
// (engineering, NWP-20261227-01)`: v1 excludes part files (rec_text_set.go holds a media MMS out of the set and counts
// it). A later v2 requires a part-bytes measurement; nothing here holds, skips or rewrites a media MMS.
//
// THE LINE, recTextPlanLine: `rec plan <sms|mms>: insert=<n> delete=<n> flags=<n> dup=<n>`. Counts and fixed words
// only, never a body, an address or an id.
//
// BUILT SINCE (NWP-20261227-01, pure functions nothing calls yet): the `#rec` text record sets v1 (rec_text_set.go).
//
// BUILT SINCE (NWP-20261228-04, behind NOWHERE_CONVERGE=1): the sign-in calls recPlanSms and recPlanMms
// (rec_text_wire.go's recPlanSigninText), and the login daemon serves the plans through GET-REC-TEXT-PLAN and
// REC-TEXT-PLAN-DONE. GET-REC-PLAN stays the call log's only.
//
// NOT HERE: the save wiring for texts, the chooser applying the plan, and MMS part files (a v2 of the text record,
// after a part-bytes measurement).

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"sort"
	"strconv"
)

// recTextSet is one decoded text record: its K2 identity (hex) and its row.
type recTextSet[R any] struct {
	ID  string
	Row R
}

// recTextLive is one live text row: H the caller's opaque handle (the provider's key), ID its identity.
type recTextLive[R any] struct {
	H   string
	ID  string
	Row R
}

// recPlanTextFlag sets one live row's three flags.
type recPlanTextFlag struct {
	H                  string
	Read, Seen, Locked recField
}

// recTextPlanT is a text kind's merge-in plan, as recPlanT is the call log's: the records to insert, the live handles
// to delete, the flags to set and Out, the set this phone would publish. Ins, Del and Flg are Insert's, Delete's and
// Flags' lengths; Dup counts the live rows that repeat an id another live row holds.
type recTextPlanT[R any] struct {
	Insert []recTextSet[R]
	Delete []string
	Flags  []recPlanTextFlag
	Out    []recTextSet[R]

	Ins, Del, Flg, Dup int
}

type (
	recSetSms      = recTextSet[recSmsRow]
	recSetMms      = recTextSet[recMmsRow]
	recPlanLiveSms = recTextLive[recSmsRow]
	recPlanLiveMms = recTextLive[recMmsRow]
	recPlanSmsT    = recTextPlanT[recSmsRow]
	recPlanMmsT    = recTextPlanT[recMmsRow]
)

// recTextPlanCounts is what recTextPlanLine prints: counts only.
type recTextPlanCounts struct{ Ins, Del, Flg, Dup int }

// Counts is the plan's four counts.
func (p recTextPlanT[R]) Counts() recTextPlanCounts {
	return recTextPlanCounts{Ins: p.Ins, Del: p.Del, Flg: p.Flg, Dup: p.Dup}
}

// recTextKind is what the shared plan needs of a kind: its canonical frame, its three flags, and a copy of a row with
// the flags replaced.
type recTextKind[R any] struct {
	frame    func(R) []byte
	flags    func(R) [3]recField
	setFlags func(R, [3]recField) R
}

// recTextOr merges three flags, read, seen and locked, each as recPlanOr.
func recTextOr(a, b [3]recField) [3]recField {
	return [3]recField{recPlanOr(a[0], b[0]), recPlanOr(a[1], b[1]), recPlanOr(a[2], b[2])}
}

// recTextFlagsEq reports whether two flag triples are the same class and bytes.
func recTextFlagsEq(a, b [3]recField) bool {
	return recPlanFieldEq(a[0], b[0]) && recPlanFieldEq(a[1], b[1]) && recPlanFieldEq(a[2], b[2])
}

// recTextSmsFrame is an SMS row's eight fields framed in declaration order: its canonical order key.
func recTextSmsFrame(r recSmsRow) []byte {
	var b []byte
	for _, f := range []recField{r.typ, r.address, r.date, r.dateSent, r.body, r.read, r.seen, r.locked} {
		b = recFrame(b, f)
	}
	return b
}

// recTextMmsFrame is an MMS row's order key: its seven scalar fields, then the addrs field, the number of text parts
// and each part, then the media count, every one framed. The part count marks the list's end, so two different part
// lists never give one key. A memory key only, not a record encoding.
func recTextMmsFrame(r recMmsRow) []byte {
	var b []byte
	for _, f := range []recField{r.mID, r.msgBox, r.date, r.dateSent, r.read, r.seen, r.locked} {
		b = recFrame(b, f)
	}
	b = recFrame(b, recField{class: 'v', b: r.addrs})
	b = recFrame(b, recField{class: 'v', b: []byte(strconv.Itoa(len(r.texts)))})
	for _, f := range r.texts {
		b = recFrame(b, f)
	}
	return recFrame(b, recField{class: 'v', b: []byte(strconv.FormatInt(r.media, 10))})
}

var recTextSms = recTextKind[recSmsRow]{
	frame: recTextSmsFrame,
	flags: func(r recSmsRow) [3]recField { return [3]recField{r.read, r.seen, r.locked} },
	setFlags: func(r recSmsRow, f [3]recField) recSmsRow {
		r.read, r.seen, r.locked = f[0], f[1], f[2]
		return r
	},
}

var recTextMms = recTextKind[recMmsRow]{
	frame: recTextMmsFrame,
	flags: func(r recMmsRow) [3]recField { return [3]recField{r.read, r.seen, r.locked} },
	setFlags: func(r recMmsRow, f [3]recField) recMmsRow {
		r.read, r.seen, r.locked = f[0], f[1], f[2]
		return r
	},
}

// recTextFold folds the rows of one identity into one: the first row in canonical order, with every row's flags OR'd
// into it. The caller's slice keeps its order.
func recTextFold[R any](k recTextKind[R], rows []R) R {
	s := append([]R(nil), rows...)
	sort.SliceStable(s, func(i, j int) bool { return bytes.Compare(k.frame(s[i]), k.frame(s[j])) < 0 })
	fl := k.flags(s[0])
	for _, o := range s[1:] {
		fl = recTextOr(fl, k.flags(o))
	}
	return k.setFlags(s[0], fl)
}

// recTextSort sorts records by id.
func recTextSort[R any](s []recTextSet[R]) {
	sort.Slice(s, func(i, j int) bool { return s[i].ID < s[j].ID })
}

// recTextFromRows is the set a phone's rows make: one record an identity, sorted by id.
func recTextFromRows[R any](k recTextKind[R], id func(R) []byte, rows []R) []recTextSet[R] {
	by := map[string][]R{}
	for _, r := range rows {
		h := hex.EncodeToString(id(r))
		by[h] = append(by[h], r)
	}
	out := make([]recTextSet[R], 0, len(by))
	for h, rs := range by {
		out = append(out, recTextSet[R]{ID: h, Row: recTextFold(k, rs)})
	}
	recTextSort(out)
	return out
}

// recSmsFromRows is the SMS set the rows make under the merge key mk.
func recSmsFromRows(mk []byte, rows []recSmsRow) []recSetSms {
	return recTextFromRows(recTextSms, func(r recSmsRow) []byte { return recSmsID(mk, r) }, rows)
}

// recMmsFromRows is the MMS set the rows make under the merge key mk.
func recMmsFromRows(mk []byte, rows []recMmsRow) []recSetMms {
	return recTextFromRows(recTextMms, func(r recMmsRow) []byte { return recMmsID(mk, r) }, rows)
}

// recTextPlan is the shared merge-in plan; the header states its rules.
func recTextPlan[R any](k recTextKind[R], live []recTextLive[R], remote []recTextSet[R], deleted map[string]bool) recTextPlanT[R] {
	byID := map[string][]recTextLive[R]{}
	for _, l := range live {
		byID[l.ID] = append(byID[l.ID], l)
	}
	remRows := map[string][]R{}
	for _, r := range remote {
		remRows[r.ID] = append(remRows[r.ID], r.Row)
	}
	rem := make(map[string]R, len(remRows))
	for id, rs := range remRows {
		rem[id] = recTextFold(k, rs)
	}
	var p recTextPlanT[R]
	for id, ls := range byID {
		p.Dup += len(ls) - 1
		if deleted[id] {
			for _, l := range ls {
				p.Delete = append(p.Delete, l.H)
			}
			continue
		}
		rows := make([]R, len(ls))
		for i, l := range ls {
			rows[i] = l.Row
		}
		row := recTextFold(k, rows)
		fl := k.flags(row)
		if r, ok := rem[id]; ok {
			fl = recTextOr(fl, k.flags(r))
			row = k.setFlags(row, fl)
		}
		for _, l := range ls {
			if !recTextFlagsEq(k.flags(l.Row), fl) {
				p.Flags = append(p.Flags, recPlanTextFlag{H: l.H, Read: fl[0], Seen: fl[1], Locked: fl[2]})
			}
		}
		p.Out = append(p.Out, recTextSet[R]{ID: id, Row: row})
	}
	for id, r := range rem {
		if _, held := byID[id]; held || deleted[id] {
			continue
		}
		p.Insert = append(p.Insert, recTextSet[R]{ID: id, Row: r})
		p.Out = append(p.Out, recTextSet[R]{ID: id, Row: r})
	}
	recTextSort(p.Insert)
	recTextSort(p.Out)
	sort.Strings(p.Delete)
	sort.SliceStable(p.Flags, func(i, j int) bool {
		a, b := p.Flags[i], p.Flags[j]
		if a.H != b.H {
			return a.H < b.H
		}
		return bytes.Compare(recTextFlagFrame(a), recTextFlagFrame(b)) < 0
	})
	p.Ins, p.Del, p.Flg = len(p.Insert), len(p.Delete), len(p.Flags)
	return p
}

// recTextFlagFrame orders two flag ops of one handle (a caller that repeats a handle still gets one order).
func recTextFlagFrame(f recPlanTextFlag) []byte {
	return recFrame(recFrame(recFrame(nil, f.Read), f.Seen), f.Locked)
}

// recPlanSms plans the SMS merge-in (the header's rules).
func recPlanSms(live []recPlanLiveSms, remote []recSetSms, deleted map[string]bool) recPlanSmsT {
	return recTextPlan(recTextSms, live, remote, deleted)
}

// recPlanMms plans the MMS merge-in: the header's rules, media or not.
func recPlanMms(live []recPlanLiveMms, remote []recSetMms, deleted map[string]bool) recPlanMmsT {
	return recTextPlan(recTextMms, live, remote, deleted)
}

// recTextPlanLine is the per-kind plan line: fixed words and counts, never a body, an address or an id. kind is the
// caller's fixed word, sms or mms. No newline.
func recTextPlanLine(kind string, c recTextPlanCounts) string {
	return fmt.Sprintf("rec plan %s: insert=%d delete=%d flags=%d dup=%d", kind, c.Ins, c.Del, c.Flg, c.Dup)
}
