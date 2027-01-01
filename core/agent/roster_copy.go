package main

// NWP-20270107-20: THE SEALED #MEDIA LIST THIS PHONE RESTORED, KEPT BESIDE THE LOGIN ROSTER.
//
// The login roster (loginRosterFile) holds only the NAME of the #media head this session restored. Three readers
// opened that head's list from the store each time, to tell a photo deleted HERE from one another phone added:
//
//   - the seal's carry (pushProfile, main.go);
//   - the after-gate lander's start (startBgLander, media_lander_run.go);
//   - Delete from store's pending set (deleteMediaPendingOf, delete_media_folder.go).
//
// With two phones signed in to one profile, the other phone's retention can drop that head and its release then frees
// the list, before this session's first #media save could list the head as live (media_live.go, "The window"). From
// then on every photo save and sign-out of an after-gate session was refused (aftergate-no-carry), and in any other
// session the save went out from this phone's files alone, without the other phone's new photos. The phones never talk
// to each other (docs/product-decisions.md, 2026-11-17, "two phones on one profile", answer 7), so the cure is here:
// the sign-in keeps the list's sealed bytes, and those three readers use them.
//
// THE FILE is rostermf.<ref> in the restore-receipts directory: `<head>\n`, then the sealed list exactly as the store
// holds it. It is ciphertext in the state tmpfs, and it has the login roster's life: it is written at the same sign-in,
// moves with it at a passphrase change (migrateRestoreReceipts), is parked with the directory at the next sign-in and
// is gone at power-off. Nothing new reaches the flash, the store or a log. The first line ties the copy to the roster:
// a copy of another head is never used. When it could not be written, or does not open, the store is read as before.
//
// THE OTHER USERS OF loginRosterHead AND rosterManifest NEED NO COPY:
//
//   - splitRH (pushProfile) and mediaLivePush (media_live.go) use the head's name only;
//   - noHeadCarryMayExcuse (restore_receipt.go) asks for the "none" mark, which names no list;
//   - sealPruneMediaRestored (seal_prune_release.go) and sealPruneMediaLive (media_live.go) must know which blobs the
//     STORE still has. A list they cannot read there frees nothing, which is the safe side, so they must not read the
//     copy.
//
// THE COST: once this session lists a head the store has lost, the other phone's #media release frees nothing until
// this phone signs out or mediaLiveDays pass, and this phone's own release frees nothing in this session. That is
// storage only; nothing is lost.
//
// The copy is the list, never the files' chunks: a chunk the store has collected does not come back from here.

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
)

// rosterCopyFile maps a store ref to the sealed list's copy, or "" when receipts are not in use.
func rosterCopyFile(ref string) string {
	d := restoreReceiptDir()
	if d == "" || ref == "" {
		return ""
	}
	return filepath.Join(d, "rostermf."+ref)
}

// keepRosterCopy keeps sealed, the sealed list of the #media head this sign-in restored, beside the login roster. It
// holds every condition, so the restore verb calls it always: only a complete restore (skipped 0, as the roster
// itself) of a #media scope, with a real head (the "none" mark is not one) and a list in hand. Best-effort: a write
// that fails prints one fixed line and changes nothing else, and a copy an earlier sign-in left names another head,
// so it is not read.
func keepRosterCopy(profile, pass, head string, sealed []byte, skipped int) {
	if skipped != 0 || !isSharedMediaScope(profile) || !isContentHash(head) || len(sealed) == 0 {
		return
	}
	f := rosterCopyFile(profileRefV2(profile, pass))
	if f == "" {
		return
	}
	b := make([]byte, 0, len(head)+1+len(sealed))
	b = append(b, head...)
	b = append(b, '\n')
	b = append(b, sealed...)
	if publishReceiptFile(f, b) != nil {
		fmt.Fprintln(os.Stderr, "restore: the restored #media list was not kept -- it is read from the store (NWP-20270107-20)")
	}
}

// loadRosterCopy opens the copy kept for ref. True only when its first line is exactly rh, the head the login roster
// names, and the rest opens under dk as a CDC manifest. Any doubt is false, and the caller reads the store.
func loadRosterCopy(dk []byte, ref, rh string) (chunkManifest, bool) {
	f := rosterCopyFile(ref)
	if f == "" {
		return chunkManifest{}, false
	}
	b, err := os.ReadFile(f)
	if err != nil {
		return chunkManifest{}, false
	}
	head, sealed, ok := bytes.Cut(b, []byte("\n"))
	if !ok || string(head) != rh {
		return chunkManifest{}, false
	}
	var pt []byte
	if recovered(func() { pt = unseal(dk, sealed) }) != nil || !bytes.HasPrefix(pt, cdcMagic) {
		return chunkManifest{}, false
	}
	var m chunkManifest
	if json.Unmarshal(pt[len(cdcMagic):], &m) != nil {
		return chunkManifest{}, false
	}
	return m, true
}

// classifyRosterLoad loads the list of rh, the head the login roster of ref names: the copy kept at sign-in, else the
// store's, with classifyManifestLoad's answer. A vault head names its manifest (rosterManifest, NWP-20261119-33).
func classifyRosterLoad(base string, dk []byte, ref, rh string) (chunkManifest, manifestLoad) {
	if m, ok := loadRosterCopy(dk, ref, rh); ok {
		return m, mlOK
	}
	return classifyManifestLoad(base, dk, rosterManifest(base, rh))
}
