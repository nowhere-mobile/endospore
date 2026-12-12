package main

// NWP-20261226-04 (slice 5 of docs/multi-device-convergence.md, §8.2; §10.1 M2 "slice 5's formats and its per-record
// verdict with the notice"): THE PER-RECORD VERDICT for contacts and calendar events. Pure functions: nothing calls
// them yet, they read no flag, file, key or clock, and they change none of their inputs.
//
// THE RULE (§8.2, first-wins per record): a record's values are opaque strings, compared for equality, and "changed"
// means different from the base's value. Per id in the base, the live table or the remote set:
//
//	in deleted (a true value)                  -> a live record is Delete; nothing is published (Out lacks it)
//	base, live, remote; neither changed        -> Same
//	only live changed                          -> Local
//	only remote changed                        -> Remote
//	both changed to one value                  -> Same
//	both changed, to different values          -> Remote and Discard (the stored copy wins, the local edit is discarded)
//	base and remote, no live                   -> Insert (absence is not a deletion: only deleted deletes, §7.3, §9.1)
//	base and live, no remote                   -> Local (§9.1: keep local)
//	no base: live only -> Local; remote only -> Insert; both equal -> Same; both different -> Remote and Discard
//	base only                                  -> nothing
//
// Out maps each published id to the side its record comes from: 'l' live, 'r' remote. Discard counts the local edits
// the notice names (§9.5: record kinds and counts, never a record).
//
// THE INSTANCES: recEventVerdict compares the calendar's base digests (rec_event.go recEventDigest: an HMAC under the
// profile's merge key over the record's content, the same on every phone). recContactVerdict compares the contacts'
// base digests (NWP-20261227-03, rec_contact.go recContactDigest: an HMAC under the merge key over the contact's data
// rows as contacts-rows prints them, with no value local to one phone's provider, so the same on every phone). It
// takes only v 2 contact tables: a v 1 table holds raw_contacts.version, which does not compare across phones.
//
// NOT HERE: the notice's record-kind entry, the wiring, minting (after §12's lynx check) and any provider write. The
// event `#rec` format is built (rec_event_set.go, NWP-20261227-02): recEventSetDigests of a decoded set is
// recEventVerdict's remote map. The contact `#rec` format is built (rec_contact_set.go, NWP-20261228-08):
// recContactSetDigests of a decoded set is recContactVerdict's remote map.

import (
	"fmt"
	"sort"
)

// recVerdictT is a kind's per-record verdict: sorted id lists, and Out, the side each published record comes from.
type recVerdictT struct {
	Same, Local, Remote, Insert, Delete, Discard []string
	Out                                          map[string]byte
}

// recVerdict decides every id of base, live and remote by the rule above. The same inputs, in any order, give the
// same verdict.
func recVerdict(base, live, remote map[string]string, deleted map[string]bool) recVerdictT {
	ids := map[string]bool{}
	for _, m := range []map[string]string{base, live, remote} {
		for id := range m {
			ids[id] = true
		}
	}
	sorted := make([]string, 0, len(ids))
	for id := range ids {
		sorted = append(sorted, id)
	}
	sort.Strings(sorted)
	v := recVerdictT{Out: map[string]byte{}}
	for _, id := range sorted {
		b, inB := base[id]
		l, inL := live[id]
		r, inR := remote[id]
		switch {
		case deleted[id]:
			if inL {
				v.Delete = append(v.Delete, id)
			}
		case inL && inR:
			lc := !inB || l != b
			rc := !inB || r != b
			switch {
			case l == r:
				v.Same = append(v.Same, id)
				v.Out[id] = 'l'
			case lc && rc:
				v.Remote = append(v.Remote, id)
				v.Discard = append(v.Discard, id)
				v.Out[id] = 'r'
			case lc:
				v.Local = append(v.Local, id)
				v.Out[id] = 'l'
			default:
				v.Remote = append(v.Remote, id)
				v.Out[id] = 'r'
			}
		case inR:
			v.Insert = append(v.Insert, id)
			v.Out[id] = 'r'
		case inL:
			v.Local = append(v.Local, id)
			v.Out[id] = 'l'
		}
	}
	return v
}

// recEventVerdict is the calendar's instance: the verdict over the base and live event tables' digests and the remote
// digests. It returns false, and no verdict, unless both tables are v 1 of kind event.
func recEventVerdict(base, live recBaseTable, remote map[string]string, deleted map[string]bool) (recVerdictT, bool) {
	for _, t := range []recBaseTable{base, live} {
		if t.V != 1 || t.Kind != "event" {
			return recVerdictT{}, false
		}
	}
	return recVerdict(base.IDs, live.IDs, remote, deleted), true
}

// recContactVerdict is the contacts' instance: the verdict over the base and live contact tables' digests and the
// remote digests. It returns false, and no verdict, unless both tables are v 2 of kind contact.
func recContactVerdict(base, live recBaseTable, remote map[string]string, deleted map[string]bool) (recVerdictT, bool) {
	for _, t := range []recBaseTable{base, live} {
		if t.V != 2 || t.Kind != "contact" {
			return recVerdictT{}, false
		}
	}
	return recVerdict(base.IDs, live.IDs, remote, deleted), true
}

// recVerdictLine is a verdict's log line: the kind and the counts, no id and no value.
func recVerdictLine(kind string, v recVerdictT) string {
	return fmt.Sprintf("rec verdict %s: same=%d local=%d remote=%d insert=%d delete=%d discard=%d",
		kind, len(v.Same), len(v.Local), len(v.Remote), len(v.Insert), len(v.Delete), len(v.Discard))
}
