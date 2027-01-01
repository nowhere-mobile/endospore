package main

// NWP-20270107-23: is the list this session restored GONE from the store, or only unreadable this time? Backlog row
// "With two phones signed in to one profile, the other phone's saves can delete the photo list this phone restored; ...".
//
// classifyManifestLoad gives a missing list, a store that did not answer and a damaged list the one class mlUnreadable.
// Under an after-gate split every one of them refuses the #media seal, but only the first is FINAL (refusalReasonFinal):
// no later save of this session can pass once the list is gone. So the seal asks, after the load failed and only when it
// is refused anyway.

// restoredListGone reports whether the store ANSWERED that the list the restored head rh names is not there. A store
// that did not answer, and a blob that is there and does not open, are false: the refusal then stays a RETRY. It logs
// nothing.
func restoredListGone(base, rh string) bool {
	there, err := deferredChunkProbe(base, rh)
	if err != nil {
		return false // no answer is never "gone"
	}
	if !there {
		return true
	}
	mh := rosterManifest(base, rh)
	if mh == rh {
		return false // a bare head that is there and does not open: damage, not absence
	}
	there, err = deferredChunkProbe(base, mh) // a vault head: the list it names
	return err == nil && !there
}
