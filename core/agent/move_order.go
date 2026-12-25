package main

import "errors"

// NWP-20270106-11: THE ORDER OF A MOVE'S COPY. docs/beta-prod-move.md §3.A, verb step 5, copies a profile between
// two managed stores "blobs, then refs, with the bare head last". This file turns what the caller measured into
// that list and does nothing else. No verb calls it yet; the copy executor of the `move-store` verb will.

// The kinds of a moveStep.
const (
	moveStepBlob = "blob" // Key and Size
	moveStepRef  = "ref"  // Key and Value
	moveStepHead = "head" // Key and Value: the bare head, the commit point
)

// moveStep is one object the move still has to write at the destination.
type moveStep struct {
	Kind  string
	Key   string
	Size  int64
	Value string
}

// moveWork is what is left of a move, in the order to do it, and what was already there.
type moveWork struct {
	Steps        []moveStep
	BlobsPresent int // blobs at the destination at their manifest size: not copied
	RefsSame     int // refs at the destination with the manifest's value, the head included: not written
	Tombstoned   int // refs the destination holds as deleted, the head included: written, and named to the caller
	// HeadPresent says the destination holds the bare head with the manifest's value. With steps left, it is a
	// state this copy never makes, and the steps repair it.
	HeadPresent bool
	Done        bool // the head is there and no step is left
}

// The refusals of moveOrder. Their texts are fixed: no key, value or size.
var (
	errMoveManifest     = errors.New("the move has no manifest, or a manifest that names no refs")
	errMoveHead         = errors.New("the bare head is not among the manifest's refs")
	errMovePreflight    = errors.New("the destination was not checked, or it holds a ref that differs or could not be read")
	errMoveVerdict      = errors.New("the destination check does not give every ref exactly one known answer")
	errMoveDuplicateKey = errors.New("the manifest names a key twice")
	errMoveBlobSize     = errors.New("the destination holds a blob at another size than the manifest's")
)

// moveOrder lists what a move still has to copy, in the order to copy it.
//
// THE INVARIANT (docs/beta-prod-move.md §3.A, step 5 and "Failure and resume"): the destination never holds the bare
// head while anything the manifest names is missing there. So the missing blobs come first, then the other refs,
// and the head is the last step. A copy cut after any step and asked again gets exactly the rest, on any phone that
// holds the profile's keys.
//
// headKey is the bare head's full key, "ref/" + profileRefV2's value. pf is the destination's preflightRestore
// report for m. destBlobs holds the size of every manifest blob the destination already has; a blob it lacks has no
// entry. The caller measures all three; this function reads nothing and changes none of its inputs. On a refusal
// the result is nil.
func moveOrder(m *ExportManifest, headKey string, pf *PreflightReport, destBlobs map[string]int64) (*moveWork, error) {
	if m == nil || len(m.Refs) == 0 {
		return nil, errMoveManifest
	}
	seen := make(map[string]bool, len(m.Blobs)+len(m.Refs))
	for _, b := range m.Blobs {
		if seen[b.Key] {
			return nil, errMoveDuplicateKey
		}
		seen[b.Key] = true
	}
	headNamed := false
	for _, r := range m.Refs {
		if seen[r.Key] {
			return nil, errMoveDuplicateKey
		}
		seen[r.Key] = true
		headNamed = headNamed || r.Key == headKey
	}
	if !headNamed {
		return nil, errMoveHead
	}

	if pf == nil || !pf.Safe() {
		return nil, errMovePreflight
	}
	states := make(map[string]string, len(pf.Verdicts))
	for _, v := range pf.Verdicts {
		// The states are read here, whatever the report's Blocking count says.
		switch v.State {
		case "absent", "same", "tombstone":
		case "differs", "unreadable":
			return nil, errMovePreflight
		default:
			return nil, errMoveVerdict
		}
		if _, twice := states[v.Key]; twice {
			return nil, errMoveVerdict
		}
		states[v.Key] = v.State
	}

	w := &moveWork{}
	var blobs, refs, head []moveStep
	for _, b := range m.Blobs {
		if size, present := destBlobs[b.Key]; present {
			// A blob's write cap is create-once, so the copy cannot rewrite this one, and skipping it would
			// certify a short store.
			if size != b.Size {
				return nil, errMoveBlobSize
			}
			w.BlobsPresent++
			continue
		}
		blobs = append(blobs, moveStep{Kind: moveStepBlob, Key: b.Key, Size: b.Size})
	}
	for _, r := range m.Refs {
		state, answered := states[r.Key]
		if !answered {
			return nil, errMoveVerdict // never read as absent
		}
		if state == "same" {
			w.RefsSame++
			w.HeadPresent = w.HeadPresent || r.Key == headKey
			continue
		}
		if state == "tombstone" {
			w.Tombstoned++
		}
		if r.Key == headKey {
			head = append(head, moveStep{Kind: moveStepHead, Key: r.Key, Value: r.Value})
			continue
		}
		refs = append(refs, moveStep{Kind: moveStepRef, Key: r.Key, Value: r.Value})
	}
	w.Steps = append(append(blobs, refs...), head...)
	w.Done = w.HeadPresent && len(w.Steps) == 0
	return w, nil
}
