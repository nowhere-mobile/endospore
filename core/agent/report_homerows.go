package main

// report_homerows.go: the last home-rows check of a session, as the issue-report status key `home_rows`
// (NWP-20270106-04, backlog row "A pinned home-screen shortcut (Chrome or Vanadium "Add shortcut") is lost at every
// sign-out: the icon is gone after a roam", its NW-68fddc8218b1 paragraph).
//
// At every save roamd's home_rows_check (NWP-20270105-04) writes one roam.log line that says how many pinned-shortcut
// rows the launcher dropped while their pins stayed. A session report keeps only each log's last 300 lines, so it can
// miss that line. A status key is never trimmed.
//
// THE LINE (one contract with nowhere_roamd.sh; each side works without the other's newest change):
//
//	[roamd] shortcuts: home rows check for user <uid>: owners=<o> rows=<r> dropped=<d> dropowners=<k> session=<n>[ pending=<n> putback=<n> occupied=<n> putfail=<n>] (<cls>) (NWP-<date>-<nn>) <date>
//
// The four fields in [] are the put-back counts. A line holds all four or none.
//
// HOW TO READ THE KEY: `dropped=` is what the last save found dropped; `session=` is the dropped rows of the whole
// session so far. `class=` is the check's own word (ok, first, noowners, notool, nodb, nomode, dbfail, writefail).
//
//	"none (no snapshot)" no check of this session has saved a snapshot. roam.log outlives a session and a uid is used
//	                     again after a reboot, so a line for this uid may belong to an earlier session: it is not read.
//	"none (no roam.log)" the log does not exist
//	"none"               the log's tail holds no line for this uid
//	"unreadable"         any other error, or a last line that breaks the contract (an earlier good line is not used)
//
// THE LOSS IT ACCEPTS: a session whose every check failed before its first snapshot (notool, nodb, dbfail) reads
// "none (no snapshot)". Its class words are in roam.log.
//
// Privacy: digits, the eight class words and the fixed answers only, so the key skips statusValue. The snapshot holds
// owner names, titles and intents: it is only Lstat-ed, never opened. The counts are a profile fact: a gate report
// never carries the key.

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// homeRowsPrefix starts the one roam.log line this reader looks at; the uid and ": " follow it.
const homeRowsPrefix = "[roamd] shortcuts: home rows check for user "

// homeRowsLineRe is what follows the prefix, whole. Groups: the five counts, the put-back counts (with their leading
// space, or empty), the class word. The date after the work ID is matched and never captured.
var homeRowsLineRe = regexp.MustCompile(`^(owners=[0-9]{1,9} rows=[0-9]{1,9} dropped=[0-9]{1,9} dropowners=[0-9]{1,9} session=[0-9]{1,9})` +
	`( pending=[0-9]{1,9} putback=[0-9]{1,9} occupied=[0-9]{1,9} putfail=[0-9]{1,9})?` +
	` \((ok|first|noowners|notool|nodb|nomode|dbfail|writefail)\) \(NWP-[0-9]{8}-[0-9]{2}\) .*$`)

// homeRowsStatus renders the last home-rows check of uid in logPath's last bootsweepSiblingsTailBytes. snapPath is
// this session's snapshot; see the file's header for each answer.
func homeRowsStatus(logPath, snapPath, uid string) string {
	fi, err := os.Lstat(snapPath)
	if errors.Is(err, fs.ErrNotExist) || (err == nil && !fi.Mode().IsRegular()) {
		return "none (no snapshot)"
	}
	if err != nil {
		return "unreadable"
	}
	f, err := os.Open(logPath)
	if errors.Is(err, fs.ErrNotExist) {
		return "none (no roam.log)"
	}
	if err != nil {
		return "unreadable"
	}
	defer f.Close()
	b, err := bootsweepSiblingsTail(f)
	if err != nil {
		return "unreadable"
	}
	prefix := homeRowsPrefix + uid + ": "
	last, found := "", false
	for _, ln := range strings.Split(string(b), "\n") {
		if body, ok := strings.CutPrefix(ln, prefix); ok {
			last, found = body, true
		}
	}
	if !found {
		return "none"
	}
	m := homeRowsLineRe.FindStringSubmatch(last)
	if m == nil {
		return "unreadable"
	}
	return m[1] + " class=" + m[3] + m[2]
}

// mergeHomeRows sets the report's `home_rows`: session scope only, this session's uid only. A caller-sent value is
// always dropped.
func mergeHomeRows(status map[string]string, dest, uid string, deviceScope bool) {
	delete(status, "home_rows") // a nil map is safe
	if deviceScope || status == nil || uid == "" || strings.Trim(uid, "0123456789") != "" {
		return
	}
	status["home_rows"] = homeRowsStatus(filepath.Join(issueLogDir(), "roam.log"), filepath.Join(dest, ".homesnap."+uid), uid)
}
