package main

// NWP-20261228-12 (roam-anywhere phase B1, slice U4): THE LATE RE-READ BEFORE THE #media HEAD WRITE.
//
// A browser upload (nowhere-cloud's U1) publishes a new #media head that differs from the one it read in ONE
// way: it ADDS entries to "deferred". When that publish lands while a phone is sealing #media, the phone's head
// write meets the stale-publish guard (seal_cas.go). That guard is unflagged: pushProfile arms it at the head it
// reads, and putRefBytesGuarded refuses a moved head at the PUT. So without this step the browser's file
// SURVIVES and the phone's save is REFUSED -- a periodic save fails, and at sign-out the session is not saved.
//
// This turns that one refusal into a merged save. Just before the publish it re-reads the head. When the head
// moved ONLY by deferred entries added since the first read, it folds them into the manifest this seal is about
// to publish, re-seals it, and re-arms the guard at the head it just read. Any other move keeps the refusal:
//
//   - every top-level key except "deferred" must be byte-identical between the two manifests (raw JSON, so a
//     field this build does not know is compared too);
//   - every deferred entry of the first read must be byte-identical in the late one (nothing changed or left);
//   - the late one must only ADD deferred keys, and no added rel may be one this seal writes or walked.
//
// ⚠ IT IS NOT A COMPARE-AND-SWAP, as seal_cas.go says of the guard. One re-read narrows the window to about one
// round trip; the guard still re-checks at the PUT. In cap mode the head is buffered and PUT after the blobs
// (capFlush, "PUT the pointers LAST"), so an append that lands during that upload is still refused at the
// flush -- safe, and left as is.
//
// ⚠ #media ONLY. The browser writes no other scope, and every other scope's head has no deferred-only shape
// another writer is allowed to produce.
//
// LOGS COUNTS ONLY: never a rel, a ref or a head. A no-merge returns a fixed reason word for the caller to log.

import (
	"bytes"
	"encoding/json"
	"fmt"
)

// The reason words mediaLateCarry returns when it does not merge.
const (
	lateCarryMovedOther = "moved-other" // the head moved by more than added deferred entries
	lateCarryCollision  = "collision"   // an added rel is one this seal writes or walked
	lateCarryUnreadable = "unreadable"  // a manifest could not be read, opened or decoded
)

// mediaLateCarry re-reads the #media head just before the publish and, when another writer only added deferred
// entries since this seal read it at head, adds those entries to newM, seals and uploads the merged manifest, and
// re-arms the stale-publish guard at the head it read. It returns the merged manifest's hash, or "" and a reason
// word ("" when the head did not move or is absent: nothing to merge and nothing to say). oldManifest is the
// manifest hash this seal read first (the scope head itself); seen is the walk's roster.
func mediaLateCarry(base, profile, ref, head string, dk []byte, oldManifest string, newM *chunkManifest, seen map[string]bool) (newHash string, why string) {
	if !isSharedMediaScope(profile) {
		return "", ""
	}
	var late string
	if err := recovered(func() { late = getRef(base, ref) }); err != nil {
		return "", lateCarryUnreadable
	}
	if late == "" || late == head || oldManifest == "" {
		return "", ""
	}
	first, ok := lateCarryRaw(base, dk, oldManifest)
	if !ok {
		return "", lateCarryUnreadable
	}
	now, ok := lateCarryRaw(base, dk, late)
	if !ok {
		return "", lateCarryUnreadable
	}
	if !lateCarrySameOtherKeys(first, now) {
		return "", lateCarryMovedOther
	}
	firstDef, ok := lateCarryDeferred(first["deferred"])
	if !ok {
		return "", lateCarryUnreadable
	}
	nowDef, ok := lateCarryDeferred(now["deferred"])
	if !ok {
		return "", lateCarryUnreadable
	}
	for rel, v := range firstDef {
		if w, ok := nowDef[rel]; !ok || !bytes.Equal(v, w) {
			return "", lateCarryMovedOther
		}
	}
	added := map[string]deferredFile{}
	for rel, v := range nowDef {
		if _, ok := firstDef[rel]; ok {
			continue
		}
		_, inDef := newM.Deferred[rel]
		_, inEss := newM.Ess[rel]
		_, walked := seen[rel]
		if inDef || inEss || walked {
			return "", lateCarryCollision
		}
		var d deferredFile
		if json.Unmarshal(v, &d) != nil {
			return "", lateCarryUnreadable
		}
		added[rel] = d
	}
	if len(added) == 0 {
		return "", lateCarryMovedOther // the deferred objects differ only in shape: not an append
	}
	if newM.Deferred == nil {
		newM.Deferred = map[string]deferredFile{}
	}
	for rel, d := range added {
		newM.Deferred[rel] = d
	}
	mj, _ := json.Marshal(*newM)
	newHash = postBlob(base, seal(dk, append(append([]byte{}, cdcMagic...), mj...)))
	expectRef(ref, late) // the guard now judges the publish against the head this merge read
	fmt.Printf("push: profile %s late carry: %d entr(ies) another writer added during this save were kept (B1 U4)\n",
		logProfile(profile), len(added))
	return newHash, ""
}

// lateCarrySameOtherKeys reports whether a and b hold the same top-level keys, "deferred" aside, each with
// byte-identical raw JSON.
func lateCarrySameOtherKeys(a, b map[string]json.RawMessage) bool {
	for k, v := range a {
		if w, ok := b[k]; k != "deferred" && (!ok || !bytes.Equal(v, w)) {
			return false
		}
	}
	for k := range b {
		if _, ok := a[k]; !ok && k != "deferred" {
			return false
		}
	}
	return true
}

// lateCarryRaw fetches and opens one CDC manifest as raw top-level JSON, the way classifyManifestLoad reads it.
func lateCarryRaw(base string, dk []byte, hash string) (map[string]json.RawMessage, bool) {
	var pt []byte
	if err := recovered(func() { pt = unseal(dk, getBlob(base, hash)) }); err != nil {
		return nil, false
	}
	if !bytes.HasPrefix(pt, cdcMagic) {
		return nil, false
	}
	var m map[string]json.RawMessage
	if json.Unmarshal(pt[len(cdcMagic):], &m) != nil || m == nil {
		return nil, false
	}
	return m, true
}

// lateCarryDeferred splits a raw "deferred" value into its entries. Absent (or null) is the empty set; anything
// that is not an object is unreadable.
func lateCarryDeferred(raw json.RawMessage) (map[string]json.RawMessage, bool) {
	if raw == nil || bytes.Equal(bytes.TrimSpace(raw), []byte("null")) {
		return map[string]json.RawMessage{}, true
	}
	var m map[string]json.RawMessage
	if json.Unmarshal(raw, &m) != nil || m == nil {
		return nil, false
	}
	return m, true
}
