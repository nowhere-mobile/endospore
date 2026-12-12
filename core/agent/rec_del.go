package main

// NWP-20261223-02 (slice 3 of docs/multi-device-convergence.md, §10 row 3; §7 the deletion record; decided
// 2026-11-17, answers 5 and 6): THE CALL LOG'S DELETION RECORD, as pure functions. NOTHING CALLS THESE YET: no verb, no
// store access, no clock read, nothing at sign-in or at a seal, on any ring. The later slices wire them behind
// NOWHERE_CONVERGE, as the built halves are.
//
// THE FORMAT (§7.3): per kind a list of {id, t}, sorted by id, one entry an id. id is the kind's K2 identity as
// rec_base.go and rec_sms.go write it in recBaseTable.IDs (32 lowercase hex characters); t is a unix minute, above 0:
//
//	{"v":1,"kind":"call","del":[{"id":"<32 lowercase hex>","t":<unix minute>}, ...]}
//
// THE KINDS: "call", since NWP-20261226-03 (slice 4) "sms" and "mms", the text kinds §7.3 lists, with recSmsID
// and recMmsID as their ids, and since NWP-20261227-02 (slice 5) "contact" and "event", with rec_contact.go's C1 id
// and recEventID. Any other kind, the empty one included, stays refused. Nothing records or reads a contact or event
// set yet: the wiring waits for slice 5's formats and minting (§10 row 5).
//
// recDelDecode refuses a version other than 1 (errRecDelVersion), a kind other than these five, an id that is not 32
// lowercase hex, unsorted or repeated ids and a t of 0 or below. It never sorts or repairs what it reads.
// recDelDecodeKind is recDelDecode for ONE kind's file: it refuses a set of any other kind, so a reader of call.del
// (recWireReadSet) never takes an sms or mms set as the call log's, and recSaveCall never merges into one.
//
// THE RULES, one function each:
//   - recDelMerge: the union of two sets; an id on both sides keeps the EARLIER t. A writer never drops another
//     writer's entry, except by age.
//   - recDelPrune: drops every entry more than recDelKeepMin (90 days, answer 5) older than now.
//   - recDelBaseTooOld: a base more than 90 days old; that round does not record-merge (§7.4).
//   - recDelDetect: a deletion is an id in the BASE that the live database no longer holds (§7.3, "from the base").
//     It records nothing on doubt (Q013): the live database unread, this scope's restore receipt missing, or a base it
//     does not read (recDelBaseKindOK). It records nothing at all past recDelMaxCount (200) candidates or a quarter of the base (answer 6).
//   - recDelLine: `rec del <kind>: <verdict> would=<n> base=<n>`, the line the wiring prints per kind and per save.
//     Counts and fixed words only, never an id.
//
// ONLY AN "ok" VERDICT'S CANDIDATES join the deletions CV3a's merge-in plan acts on (its `deleted` set). On "doubt"
// or "bound" nothing joins it, so a call the base held and the live database lost comes back from the remote copy
// (§7.3: if the deletion was real, the user deletes it again). Entries already learned from another writer's set stay
// whatever the verdict.
//
// NOT HERE (the later slices): the set riding the head as D1 says (§7.2, a sealed blob named from the head of the
// provider's scope), its merge with the remote set at each round, pruning at each publish, and the base-age check
// before a record-merge (with §5.3's "no base, no merge").

import (
	"encoding/json"
	"errors"
	"fmt"
	"sort"
)

const (
	recDelKeepMin  = 90 * 24 * 60 // minutes an entry is kept (decided 2026-11-17, answer 5)
	recDelMaxCount = 200          // more candidates than this in one save record nothing (answer 6)
)

var errRecDelVersion = errors.New("rec del: unsupported version")

// recDelEntry is one deletion: the record's identity and the unix minute it was first recorded.
type recDelEntry struct {
	ID string
	T  int64
}

// recDelSet is one kind's deletion set, sorted by ID, one entry an ID.
type recDelSet struct {
	Kind string
	Del  []recDelEntry
}

type recDelWireEntry struct {
	ID string `json:"id"`
	T  int64  `json:"t"`
}

type recDelWire struct {
	V    int               `json:"v"`
	Kind string            `json:"kind"`
	Del  []recDelWireEntry `json:"del"`
}

// recDelEncode writes s as version 1. s is a set this file built (decoded, merged, pruned or detected), so sorted and
// unique; s is not changed. An empty set writes "del":[].
func recDelEncode(s recDelSet) []byte {
	w := recDelWire{V: 1, Kind: s.Kind, Del: make([]recDelWireEntry, 0, len(s.Del))}
	for _, e := range s.Del {
		w.Del = append(w.Del, recDelWireEntry{ID: e.ID, T: e.T})
	}
	b, _ := json.Marshal(w) // strings and integers only: Marshal cannot fail
	return b
}

// recDelValidID is 32 lowercase hex characters.
func recDelValidID(id string) bool {
	if len(id) != 32 {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// recDelDecode reads a set and refuses anything §7.3's format does not allow. No error holds an id or the input.
func recDelDecode(b []byte) (recDelSet, error) {
	var w recDelWire
	// Unmarshal checks the WHOLE input is one JSON value: a decoder's More() reads a trailing `}` or `]` as the end of
	// a list and would accept `{...}}` (RF-001).
	if err := json.Unmarshal(b, &w); err != nil {
		return recDelSet{}, errors.New("rec del: not a deletion set")
	}
	if w.V != 1 {
		return recDelSet{}, errRecDelVersion
	}
	if w.Kind != "call" && w.Kind != "sms" && w.Kind != "mms" && w.Kind != "contact" && w.Kind != "event" {
		return recDelSet{}, errors.New("rec del: unknown kind")
	}
	s := recDelSet{Kind: w.Kind, Del: make([]recDelEntry, 0, len(w.Del))}
	for i, e := range w.Del {
		if !recDelValidID(e.ID) {
			return recDelSet{}, fmt.Errorf("rec del: entry %d: not an identity", i)
		}
		if i > 0 && e.ID <= w.Del[i-1].ID {
			return recDelSet{}, fmt.Errorf("rec del: entry %d: unsorted or repeated", i)
		}
		if e.T <= 0 {
			return recDelSet{}, fmt.Errorf("rec del: entry %d: time not above 0", i)
		}
		s.Del = append(s.Del, recDelEntry{ID: e.ID, T: e.T})
	}
	return s, nil
}

// recDelDecodeKind decodes b as recDelDecode does and refuses a set whose kind is not kind. A reader of one kind's
// file calls it, so a set of another kind is never read, merged or written back as that kind's.
func recDelDecodeKind(b []byte, kind string) (recDelSet, error) {
	s, err := recDelDecode(b)
	if err != nil {
		return recDelSet{}, err
	}
	if s.Kind != kind {
		return recDelSet{}, errors.New("rec del: a set of another kind")
	}
	return s, nil
}

// recDelMerge is the union of a and b, sorted by ID; an ID on both sides keeps the earlier T (§7.3). Neither input is
// changed, and no entry is dropped: age is recDelPrune's rule alone.
func recDelMerge(a, b recDelSet) recDelSet {
	kind := a.Kind
	if kind == "" {
		kind = b.Kind
	}
	at := make(map[string]int64, len(a.Del)+len(b.Del))
	for _, side := range [][]recDelEntry{a.Del, b.Del} {
		for _, e := range side {
			if old, seen := at[e.ID]; !seen || e.T < old {
				at[e.ID] = e.T
			}
		}
	}
	out := recDelSet{Kind: kind, Del: make([]recDelEntry, 0, len(at))}
	for id, t := range at {
		out.Del = append(out.Del, recDelEntry{ID: id, T: t})
	}
	sort.Slice(out.Del, func(i, j int) bool { return out.Del[i].ID < out.Del[j].ID })
	return out
}

// recDelPrune drops every entry more than recDelKeepMin older than nowMin (§7.4). An entry exactly 90 days old stays.
func recDelPrune(s recDelSet, nowMin int64) recDelSet {
	out := recDelSet{Kind: s.Kind, Del: make([]recDelEntry, 0, len(s.Del))}
	for _, e := range s.Del {
		if nowMin-e.T > recDelKeepMin {
			continue
		}
		out.Del = append(out.Del, e)
	}
	return out
}

// recDelBaseTooOld: a base taken more than recDelKeepMin before nowMin. That round does not record-merge (§7.4).
func recDelBaseTooOld(baseMin, nowMin int64) bool {
	return nowMin-baseMin > recDelKeepMin
}

// recDelBaseKindOK is whether recDelDetect reads a base: of kind call, sms or mms (as before, any v), of kind event at
// v 1, or of kind contact at v 1 or v 2 (NWP-20261227-02; v 2 is the contact table slice 5's contact format writes).
// Detection reads only the ids, so each contact version this build writes is one it reads.
func recDelBaseKindOK(t recBaseTable) bool {
	switch t.Kind {
	case "call", "sms", "mms":
		return true
	case "event":
		return t.V == 1
	case "contact":
		return t.V == 1 || t.V == 2
	}
	return false
}

// recDelDetect returns the deletions this save records for one kind (call, sms, mms, contact or event), and a verdict:
//   - "doubt", nothing: the live database was not read (liveOK), this scope's restore receipt is missing (receiptOK),
//     or recDelBaseKindOK refuses the base (Q013, record nothing on doubt);
//   - "bound", nothing: more than recDelMaxCount candidates, or more than a quarter of the base (answer 6);
//   - "ok": every base ID absent from live, at T = nowMin, sorted. An empty base is "ok" with none.
func recDelDetect(base recBaseTable, live map[string]bool, liveOK, receiptOK bool, nowMin int64) ([]recDelEntry, string) {
	if !liveOK || !receiptOK || !recDelBaseKindOK(base) {
		return nil, "doubt"
	}
	var add []recDelEntry
	for id := range base.IDs {
		if !live[id] {
			add = append(add, recDelEntry{ID: id, T: nowMin})
		}
	}
	if len(add) > recDelMaxCount || 4*len(add) > len(base.IDs) {
		return nil, "bound"
	}
	sort.Slice(add, func(i, j int) bool { return add[i].ID < add[j].ID })
	return add, "ok"
}

// recDelLine is the per-kind, per-save line: fixed words and counts, never an ID or a profile, no newline.
func recDelLine(kind, verdict string, would, baseN int) string {
	return fmt.Sprintf("rec del %s: %s would=%d base=%d", kind, verdict, would, baseN)
}
