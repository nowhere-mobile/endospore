package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

// NWP-20261224-64: the media service's state files end with their session. Every sign-out stops mediad with a SIGKILL
// (stopMediad), so the removal at the end of runMediad never runs, and a session that starts no mediad (a throwaway, an
// offline one) met the files of the session before: on 2026-12-31 an offline session showed the earlier one's media
// notice. media.progress can carry a file name and media.heldapps carries package names.

// isMediaState says a top-level name in the state tmpfs is one that mediad writes for one session, or one of the four
// media.hold* names through which its lander and roamd's od_hold_land_first hand an On-demand app back. A staged copy
// (.tmp, or a temp name of the same writer) counts too. Two names stay out on purpose: media.restore-ok, which the `in`
// op writes for the session that signs in, before its marker, and media-bg.list, which reapSessionLists takes.
func isMediaState(name string) bool {
	switch strings.TrimSuffix(name, ".tmp") {
	case mediaProgressFile, mediaHeldAppsFile, mediaAppProgFile, mediaLandedFile, mediaIOFile, mediaUndersFile,
		mediaHoldFirstFile, mediaHoldPendingFile, holdWaitFile, holdOpenFile:
		return true
	}
	for _, prefix := range []string{"." + mediaIOFile + ".", holdOpenFile + ".tmp", "." + mediaHoldFirstFile + ".", "." + holdOpenFile + "."} {
		if strings.HasPrefix(name, prefix) {
			return true
		}
	}
	return false
}

// clearMediaState removes them from dest: regular files only, never through a link. It counts and never names a
// failure, because an error from os holds the path.
func clearMediaState(dest string) (removed, failed int) {
	entries, err := os.ReadDir(dest)
	if err != nil {
		failed++
	}
	for _, e := range entries {
		if !isMediaState(e.Name()) {
			continue
		}
		p := filepath.Join(dest, e.Name())
		fi, err := os.Lstat(p)
		if err == nil && !fi.Mode().IsRegular() {
			continue
		}
		if err == nil {
			err = os.Remove(p)
		}
		if err == nil {
			removed++
		} else if !errors.Is(err, fs.ErrNotExist) {
			failed++
		}
	}
	return removed, failed
}

func logMediaState(when string, removed, failed int) {
	if removed == 0 && failed == 0 {
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] %s: removed %d media state file(s) of an ended session, %d failed (NWP-20261224-64)\n", when, removed, failed)
}

// reapMediaState is the end of a session: the clean-up of a removed user (cleanStorage: log off, END-UNSAVED, a
// throwaway, a restored earlier version, a delete, the cold-lock wipe) and BOOT-SWEEP. Call it AFTER the worker op:
// roamd's cleanstorage has then stopped mediad (stop_mediad), so nothing writes a file again, and no odrestore wait of
// the ended session is left on that lane.
//
// The files have no owner record, so a session that is live or parked keeps them, and so does one whose sign-out is
// still saving (a failed save gives it back). Its own end takes them. They are never an ended session's by then:
// signInMediaState ran before its marker. The caller holds sessionMu.
func reapMediaState(dest string) {
	pendingReapMu.Lock()
	saveRunning := sealInFlight
	pendingReapMu.Unlock()
	if saveRunning || sessionLiveOrParked(dest) {
		return
	}
	removed, failed := clearMediaState(dest)
	logMediaState("reap", removed, failed)
}

// signInMediaState is the start of a session, for an end that ran no clean-up (an Android restart, a superseded cold
// lock). Call it BEFORE the marker is written: until then the gate has no session to show a notice in, and kickMediad
// starts no mediad for the new one, so this never takes a file of the session that signs in. An earlier mediad is
// stopped by then: online by the `in` op (stop_mediad), offline by handleRoamInOffline. A parked session needs none of
// these files: its resume starts a new mediad, which begins them again. It runs in the same place for every sign-in
// that lands, so a wrong passphrase, an unknown name and a stored profile look the same.
func signInMediaState(dest string) {
	removed, failed := clearMediaState(dest)
	logMediaState("sign-in", removed, failed)
}
