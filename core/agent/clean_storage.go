package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// The clean-up after a removed user (NWP-20270107-27): the gate's CLEAN-STORAGE, and the one BOOT-SWEEP starts itself.

// cleanStorage is the whole work of CLEAN-STORAGE for the removed user uid. how is the cleanstorage op's name field:
// "x" is a placeholder (the gate asked, and it saw the user go), and "late" says that Android started again since the
// removal, so that roamd checks first whether a new user has the id (finishCutOffReap). The caller holds sessionMu.
func cleanStorage(dest, uid, how string) {
	// NWP-20261006-14: the reaped session's plaintext mailbox goes with it -- its rows keep sealed pending copies for
	// the profile's next sign-in -- and so does any other ended session's (sweepGoneMailboxes). Before the worker:
	// telMu is never held across a worker op.
	if n, err := strconv.Atoi(uid); err == nil && n >= 10 {
		underTelMu(func() {
			removeMailboxes(uid)
			sweepGoneMailboxes()
		})
		clearMarkerOfGoneUser(dest) // NWP-20261006-15: and a marker that names a gone user (this verb holds sessionMu)
		// NWP-20270107-25: and this user's own marker while the gate's claim on it stands. Android has accepted the
		// removal but deletes for seconds more, and with the marker left the phone reads as signed in at the gate.
		clearMarkerIf(dest, func(marked string) bool { return marked == uid && leftoverClaimed(marked) })
		reapSessionLists(dest)       // NWP-20261129-19: and, with no session live or parked, its plaintext file-name lists (h59 #11)
		reapSigninRecords(dest, uid) // NWP-20270108-21: and this user's own sign-in records, whoever is signed in now
	}
	out := triggerRoamWorker(dest, "cleanstorage", how, "", uid, "", nil)
	// DIA-20260812-11 (#115): the reap's verdict was discarded at THREE layers -- roamd published a
	// hardcoded OK, this call dropped the return, and ChooserActivity.cleanUserStorage drops the reply.
	// So a reap that left a departed identity's data on disk was indistinguishable from a clean one, and
	// nothing retried it because the framework user record was already gone. roamd now classifies:
	//   ERR-REAP-RESIDUE      the departed identity's DATA is still there -- an amnesia violation
	//   OK PARTIAL:reap=husk  emptied but the directory could not be unlinked -- untidy, not a leak
	//   OK PARTIAL:keys=...   the #keys dump could not be sealed (and has now been destroyed)
	// This is the only hop that can log it: the chooser's socket read caps at 5s while a reap can take
	// minutes, so the reply channel is not a reliable carrier and the durable record is roamd's ledger at
	// /data/nowhere/reap-ledger. Logged here so a device with adb, and the issue report, both show it.
	if v := sealVerb(out); v != "OK" || sealPartsOf(out) != "" {
		fmt.Fprintf(os.Stderr, "[logind] reap user %s -> %s (see /data/nowhere/reap-ledger)\n", uid, out)
	}
	// dn-1106 #1 (NWP-20261107-04): the gate sends this after removeUser for the reap of a landed sign-out, a
	// throwaway's sign-out, END-UNSAVED and a delete, and each queued its reap only once its seal had landed (or
	// with none), so the reaped session's keys have no user left.
	if n, err := strconv.Atoi(uid); err == nil && n >= 10 {
		forgetSessionKeys("reap")
		reapMediaState(dest) // NWP-20261224-64: behind the op, which stops mediad
	}
}

// reapSigninRecords removes the departed user uid's sign-in records from the state tmpfs (NWP-20270108-21): the save
// notes lastsave.<uid> and lastsave.<uid>.rnd.<scope> (round_tag.go), mediazero.<uid>, signin-summary.<uid>, and
// signin-home.last when the uid in it is this one. The names are this uid's, so unlike reapSessionLists it runs beside
// another session too. The caller clears the marker of a gone user first, and each daemon writer of the last two reads
// the marker under the lock taken here, so none of them can write a file again after this. The other names are written
// by a sign-in only, under the sessionMu that the caller holds.
//
// Regular files only, never through a link. A signin-home.last that does not parse, or is longer than
// signinHomeLastMaxBytes, names nobody: signinHomeForget takes it at the next sign-in. The one line holds counts, never a name or an error from os (it holds the path).
func reapSigninRecords(dest, uid string) {
	removed, failed := 0, 0
	lost := func(err error) {
		if !errors.Is(err, fs.ErrNotExist) {
			failed++
		}
	}
	regular := func(p string) bool {
		fi, err := os.Lstat(p)
		if err != nil {
			lost(err)
			return false
		}
		return fi.Mode().IsRegular()
	}
	take := func(p string) {
		if !regular(p) {
			return
		}
		if err := os.Remove(p); err != nil {
			lost(err)
			return
		}
		removed++
	}

	entries, err := os.ReadDir(dest)
	if err != nil {
		lost(err)
	}
	last := "lastsave." + uid
	for _, e := range entries {
		n := e.Name()
		if n == last || strings.HasPrefix(n, roundTagFile(last, "")) || n == "mediazero."+uid {
			take(filepath.Join(dest, n))
		}
	}

	signinMemWriteMu.Lock()
	take(signinMemPath(uid))
	signinMemWriteMu.Unlock()

	signinHomeLastMu.Lock()
	home := filepath.Join(loginStateDir(), signinHomeLastFile)
	if regular(home) {
		b, err := os.ReadFile(home)
		if err != nil {
			lost(err)
		} else if len(b) <= signinHomeLastMaxBytes { // the seal reader's limit (signinSealSample)
			if m := signinHomeLastRe.FindSubmatch(b); m != nil && string(m[1]) == uid {
				take(home)
			}
		}
	}
	signinHomeLastMu.Unlock()

	if removed == 0 && failed == 0 {
		return
	}
	tail := ""
	if failed > 0 {
		tail = fmt.Sprintf(", %d failed", failed)
	}
	fmt.Fprintf(os.Stderr, "[logind] reap user %s: removed %d sign-in record(s) from the state tmpfs%s\n", uid, removed, tail)
}

// finishCutOffReap runs the clean-up that an Android restart cut off. A landed sign-out ends in three steps of the
// gate: it removes the user, takes the REAP off the queue at once, and sends CLEAN-STORAGE when a later look finds the
// user gone (ChooserActivity.doRemove). The removal can crash Android's system server. When Android is back, no user
// and no queue entry is left, so nobody asks: the app keys keystore2 wrote out at the removal are never saved, and the
// credentials file (name, passphrase, user id, chip secret) stays in memory until the next sign-in or power-off.
//
// That file names the user. The clean-up runs only for a file with all its parts (one that was cut short names
// nobody), for a secondary user's id, for a user that is definitely gone, and for one that no queue holds: a queued one
// ends in the gate's own CLEAN-STORAGE. The gate can give the id to a new user at any moment, also while this runs
// (createRoamUser does not ask the daemon), so roamd's cleanstorage looks again before it deletes a folder ("late").
// The caller holds sessionMu. The log line holds the user id only.
func finishCutOffReap(dest string) {
	b, err := os.ReadFile(filepath.Join(dest, ksLogoffCredsFile))
	if err != nil {
		return
	}
	parts := strings.SplitN(string(b), "\n", 4)
	if len(parts) != 4 {
		return
	}
	uid := parts[2]
	if !rerunReapUIDOK(uid) {
		return
	}
	if !androidUserGone(uid) {
		return
	}
	pendingReapMu.Lock()
	queued := uid == pendingSwitchUID || uid == pendingReapUID || uid == pendingLockUID
	pendingReapMu.Unlock()
	if queued {
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] boot sweep: user %s was removed and its clean-up never ran -- running it now\n", uid)
	cleanStorage(dest, uid, "late")
}
