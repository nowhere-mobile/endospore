package main

import (
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
)

// NWP-20261217-23 (h47 #2, docs/product-decisions.md 2026-10-28; h48 #2, 2026-10-30): the gate verb that hands the
// session's chooser the list of kept apps its sign-in did not restore. excuseAppsSkips (media_server.go,
// NWP-20261207-08) writes the list to $NOWHERE_STATE/appsNotRestoredFile(<profile>#apps, pass); the reap removes it.
// Framing only: the chooser's Your apps row (Not restored, Retry) and the one retry after the Auto sweep read it.

// appsNotRestoredMaxBytes and appsNotRestoredMaxLines bound the list the verb serves. validPkgName caps a name at 255
// bytes, so 256 lines of valid names always fit in 64 KiB; the byte bound stops a damaged file from being read whole.
const (
	appsNotRestoredMaxBytes = 64 << 10
	appsNotRestoredMaxLines = 256
)

// appsNotRestoredWire returns "NOTRESTORED <n>" and the n package lines (LF-joined, no final LF) from <dir>/<file>,
// or "NONE" when the file is absent, unreadable, empty, over 64 KiB or 256 lines, or holds any line that fails
// validPkgName. A damaged list is NONE, never a partial answer.
func appsNotRestoredWire(dir, file string) string {
	f, err := os.Open(filepath.Join(dir, file))
	if err != nil {
		return "NONE"
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, appsNotRestoredMaxBytes+1))
	if err != nil || len(b) == 0 || len(b) > appsNotRestoredMaxBytes {
		return "NONE"
	}
	lines := strings.Split(strings.TrimSuffix(string(b), "\n"), "\n")
	if len(lines) > appsNotRestoredMaxLines {
		return "NONE"
	}
	for _, l := range lines {
		if !validPkgName(l) {
			return "NONE"
		}
	}
	return fmt.Sprintf("NOTRESTORED %d\n", len(lines)) + strings.Join(lines, "\n")
}

// handleGetAppsNotRestored answers "GET-APPS-NOT-RESTORED" with appsNotRestoredWire for the live session's own
// profile. No session, a throwaway or offline session and any caller outside the session's Android user all get
// NONE, the same as no list (blind rule, skipNoticeSession's gate). One count line: no package, no name, no path.
// No lock, no store, no worker op, no write.
func handleGetAppsNotRestored(conn net.Conn, dest string) {
	reply := "NONE"
	name, pass, uid := readRoamSession(dest)
	switch {
	case name == "" || uid == "":
	case localOnlySession(dest):
	case !sessionCaller(conn, uid):
	default:
		reply = appsNotRestoredWire(dest, appsNotRestoredFile(name+"#apps", pass))
	}
	if reply == "NONE" {
		fmt.Fprint(os.Stderr, "[logind] get-apps-not-restored: none\n")
	} else {
		// The header line and one line per package: the count is the reply's LF count.
		fmt.Fprintf(os.Stderr, "[logind] get-apps-not-restored: %d\n", strings.Count(reply, "\n"))
	}
	fmt.Fprint(conn, reply+"\n")
}
