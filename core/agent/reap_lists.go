package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

// isSessionFileList says a top-level name in the state tmpfs is one of the plaintext file-name lists a session leaves
// there. contentcache.* and groupcache.* hold hashes, not rels, and are not lists: isSessionCache takes them at the reap
// (h60 #8). Only blobcache.* stays. apps-not-restored-<hash> is the kept #apps packages a sign-in did not restore (h47
// #2, NWP-20261207-08), its .tmp form included.
func isSessionFileList(name string) bool {
	switch name {
	case "sealdelta.idx", "sealdelta.idx.tmp", "sealdelta.listed", "sealdelta.listed.tmp",
		"media-bg.list", "media-bg.list.tmp", "media-bg.list.handoff":
		return true
	}
	return strings.HasPrefix(name, "scancache.") || strings.HasPrefix(name, "heal-handled-") ||
		strings.HasPrefix(name, "apps-not-restored-")
}

// isSessionCache says a top-level name in the state tmpfs is one of a session's content and group caches, its seal
// counter or its #media no-change record, their .tmp forms included (h60 #8), FREE-MEDIA-FOLDER's key list a crash
// left (NWP-20261207-14), and Delete from store's request and result files an interrupted hand-off left
// (media-delete.*, NWP-20261218-14, RF-008). The sign-out's two time files too (isSignoutEstFile, NWP-20270107-06):
// signout-save holds a hash of the profile's name.
func isSessionCache(name string) bool {
	for _, prefix := range []string{"contentcache.", "groupcache.", "sealcount.", "mnochange.", "freemedia.keys", "media-delete."} {
		if strings.HasPrefix(name, prefix) {
			return true
		}
	}
	return isSignoutEstFile(name)
}

// isSessionSecret says a top-level name in the state tmpfs is one of a session's plaintext credential files
// (NWP-20270108-19): .session (a profile name and passphrase, markSession), .sessionpin (the remembered PIN,
// stashSessionPIN) and .sessionpin.tmp (the same PIN, left when the daemon died before that writer's rename). Whole
// names only, never a prefix.
func isSessionSecret(name string) bool {
	switch name {
	case ".session", ".sessionpin", ".sessionpin.tmp":
		return true
	}
	return false
}

// sessionLiveOrParked says a session is live or cold-locked, by what the state tmpfs dest holds.
func sessionLiveOrParked(dest string) (kept bool) {
	if _, _, _, state := readRoamSessionState(dest); state != roamSessionAbsent {
		kept = true // a damaged marker is still a session
	}
	if _, err := os.Lstat(filepath.Join(dest, ".coldlock")); !errors.Is(err, fs.ErrNotExist) {
		kept = true // and so is a .coldlock this could not read
	}
	return kept
}

// reapSessionLists removes a departed session's plaintext file-name lists from the state tmpfs at the reap (h59 #11,
// docs/product-decisions.md, 2026-11-05, under #39's roster rule; NWP-20261129-19): scancache.<tag> (every large file
// of the vault, #de and #media), heal-handled-<hash> (the rels the sign-in heal handled) and the walk's sealdelta
// lists. sealdelta.listed is not one of the decision's three: it is the same class of roster, written beside
// sealdelta.idx by the same op after the question was asked, so taking it too is an inference. apps-not-restored-<hash>
// (the kept #apps packages a sign-in did not restore, h47 #2, NWP-20261207-08) is a list of the same class. In session the lists
// keep their form, which h56 #6 reads. The same pass removes the session's caches (isSessionCache; h60 #8,
// docs/product-decisions.md, 2026-11-06; NWP-20261201-35): the content cache is a plaintext fingerprint testable with no
// key. A later sign-in of the same profile in the same boot pays for that by re-reading its small files on its first
// save. The caller holds sessionMu and has already cleared a gone user's marker: on a usual reap the marker still names
// that user until then.
//
// ⚠ A reap while another session is live or parked removes NOTHING. The lists carry no owner, and a same-profile
// session reuses the same scancache and heal-handled names, so removing a live session's heal list would let its carry
// bring back a file the app deleted. They go at that session's own reap or at power-off. That kept case is the residual
// decided by h60 #7 (docs/product-decisions.md, 2026-11-06, "twenty answers to harvest 60 ..."): the lists stay until
// the next reap with no session live or parked, or power-off. It is bounded because a sign-in over a cold lock
// supersedes the parked session once it succeeds (2026-10-10), so two sessions coexist only during that sign-in or
// through the gap row "A sign-in during an explicit cold lock’s wait does not supersede the old session directly".
// Per-session owner records were not chosen.
// The caches follow the same rule (h60 #7, h62 #7): a cache stays until the next reap with no other session, or
// power-off.
//
// The credential files (isSessionSecret) go in the same pass (NWP-20270108-19; docs/product-decisions.md, 2026-11-24:
// nothing is kept after a log-off). GET-SESSION-PIN answers .sessionpin with no live-session check, so without this a
// departed session's PIN stays readable until the next sign-in or power-off. They have no owner record either, so they
// follow the rule above: a session that stays keeps its PIN. A new session's PIN is never met without its marker: both
// sign-ins write the marker before they stash a PIN, under the sessionMu this caller holds.
//
// ⚠ They need one guard more. handleLogout removes .roamsession first and saves in the background with sealInFlight
// true, and a failed save puts the marker back (rearmRoamSession). A clean-up of ANOTHER user in that time sees no
// marker and no .coldlock, so while sealInFlight is true the credential files stay; the lists and caches go as always.
// A small gap stays: a failed sign-out clears sealInFlight just before it puts the marker back. A clean-up exactly there
// costs the session its PIN, and its lock screen asks for the passphrase: no data is lost and nobody is locked out.
//
// A failed removal is counted, never named: an error from os holds the path. A later reap tries it again.
func reapSessionLists(dest string) (removed int, kept bool) {
	if sessionLiveOrParked(dest) {
		fmt.Fprintln(os.Stderr, "[logind] reap: kept the session file lists and caches -- a session is live or parked (h59 #11, h60 #8)")
		return 0, true
	}
	pendingReapMu.Lock()
	saveRunning := sealInFlight
	pendingReapMu.Unlock()
	failed, caches, cfailed := 0, 0, 0
	secrets, sfailed, secretsKept := 0, 0, false
	entries, err := os.ReadDir(dest)
	if err != nil {
		failed++
	}
	for _, e := range entries {
		count, lost := &removed, &failed
		secret := isSessionSecret(e.Name())
		if secret {
			count, lost = &secrets, &sfailed
		} else if !isSessionFileList(e.Name()) {
			if !isSessionCache(e.Name()) {
				continue
			}
			count, lost = &caches, &cfailed
		}
		p := filepath.Join(dest, e.Name())
		fi, err := os.Lstat(p) // never a directory, never through a symlink
		if err != nil {
			if !errors.Is(err, fs.ErrNotExist) {
				*lost++
			}
			continue
		}
		if !fi.Mode().IsRegular() {
			continue
		}
		if secret && saveRunning {
			secretsKept = true
			continue
		}
		if err := os.Remove(p); err != nil && !errors.Is(err, fs.ErrNotExist) {
			*lost++
			continue
		}
		*count++
	}
	resetSealDeltaCaches() // or the next walk skips rewriting the index its cache says is written
	// On a device seal and restore run in roamd's fresh agent processes and the daemon has no NOWHERE_BLOBCACHE
	// (nowhere_login.sh), so this drops only the daemon's own RAM copy; in-process (the tests) it makes a later restore
	// re-seed the file instead of skipping mappings still in memory.
	contentCacheMu.Lock()
	contentCache = nil
	contentCacheLoadedTag = ""
	contentCacheMu.Unlock()
	if failed > 0 {
		fmt.Fprintf(os.Stderr, "[logind] reap: removed %d session file list(s) from the state tmpfs, %d failed (h59 #11)\n", removed, failed)
	} else {
		fmt.Fprintf(os.Stderr, "[logind] reap: removed %d session file list(s) from the state tmpfs (h59 #11)\n", removed)
	}
	if cfailed > 0 {
		fmt.Fprintf(os.Stderr, "[logind] reap: removed %d session cache file(s) from the state tmpfs, %d failed (h60 #8)\n", caches, cfailed)
	} else {
		fmt.Fprintf(os.Stderr, "[logind] reap: removed %d session cache file(s) from the state tmpfs (h60 #8)\n", caches)
	}
	if secretsKept {
		fmt.Fprintln(os.Stderr, "[logind] reap: kept the session credential files -- a sign-out's save is running (NWP-20270108-19)")
	}
	if sfailed > 0 {
		fmt.Fprintf(os.Stderr, "[logind] reap: removed %d session credential file(s) from the state tmpfs, %d failed (NWP-20270108-19)\n", secrets, sfailed)
	} else if secrets > 0 {
		fmt.Fprintf(os.Stderr, "[logind] reap: removed %d session credential file(s) from the state tmpfs (NWP-20270108-19)\n", secrets)
	}
	return removed, false
}
