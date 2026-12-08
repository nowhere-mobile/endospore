package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// NWP-20261218-02 (docs/backlog.md §B, "All of shared storage restores after the gate, not only the six user-media
// folders"; docs/product-decisions.md 2026-11-23, option (a); Chester 2026-11-25, option 2): roamd's
// od_hold_land_first writes media.holdwait while an odrestore hand-back waits for the lander, and removes it when the
// wait ends. A ctl.stop from this daemon's give-up (worker_stop.go) is a SIGKILL from init, so that removal never
// runs: HOLD-WAIT (hold_open_verb.go) would answer WAITING for a wait that no longer exists, and HOLD-OPEN-NOW would
// queue an open request that no waiter reads. This daemon survives the stop, so it removes the record once init
// reports the instance stopped: media.holdwait goes, and the waited package's lines leave media.holdfirst (the
// lander's land-first request) and media.holdopen. Every other line is kept. One count-only line, no package.

// holdLandFiles are the two request files that hold package lines for the stopped wait: media.holdfirst (roamd ->
// the lander) and media.holdopen (HOLD-OPEN-NOW -> roamd).
// The names are this file's own (MGd's hold_open_verb.go declares holdWaitFile and holdOpenFile for the same two
// files), so the two slices merge in any order.
var holdLandFiles = []string{"media.holdfirst", "media.holdopen"}

// holdLandWaitFile is roamd's wait record, the file HOLD-WAIT reads.
const holdLandWaitFile = "media.holdwait"

// holdLandDropLine returns b without its lines equal to pkg, and whether any was dropped. PURE.
func holdLandDropLine(b []byte, pkg string) ([]byte, bool) {
	var keep []string
	dropped := false
	for _, l := range strings.Split(string(b), "\n") {
		if l == "" {
			continue
		}
		if l == pkg {
			dropped = true
			continue
		}
		keep = append(keep, l)
	}
	if len(keep) == 0 {
		return nil, dropped
	}
	return []byte(strings.Join(keep, "\n") + "\n"), dropped
}

// clearHoldLandAfterStop removes a stopped odrestore's wait record from the state dir dest. Call it only after init
// reported the instance stopped: a running waiter rewrites media.holdwait at every poll. It returns the number of
// request lines it dropped, and -1 when there was no record. Each rewrite is a temp file + rename in dest; a file left
// with no line is removed.
func clearHoldLandAfterStop(dest string) int {
	hw := filepath.Join(dest, holdLandWaitFile)
	b, err := os.ReadFile(hw)
	if err != nil {
		return -1
	}
	os.Remove(hw)
	pkg := ""
	if f := strings.Fields(string(b)); len(f) > 0 && validPkgName(f[0]) {
		pkg = f[0]
	}
	n := 0
	for _, name := range holdLandFiles {
		if pkg == "" {
			break
		}
		p := filepath.Join(dest, name)
		old, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		out, dropped := holdLandDropLine(old, pkg)
		if !dropped {
			continue
		}
		n++
		if out == nil {
			os.Remove(p)
			continue
		}
		tmp, err := os.CreateTemp(dest, "."+name+".")
		if err != nil {
			continue
		}
		_, werr := tmp.Write(out)
		cerr := tmp.Close()
		if werr != nil || cerr != nil || os.Rename(tmp.Name(), p) != nil {
			os.Remove(tmp.Name())
		}
	}
	fmt.Fprintf(os.Stderr, "[logind] od hold-land: stopped with the instance, wait record cleared, %d request line(s) dropped (NWP-20261218-02)\n", n)
	return n
}

// holdLandFresh is how recent media.holdwait must be for holdLandWaiting. The waiter rewrites it every 0.5 s, so ten
// missed polls mean the waiter is gone (a SIGKILL leaves the record until clearHoldLandAfterStop runs).
const holdLandFresh = 5 * time.Second

// holdLandWaiting reports whether an odrestore hand-back wait is live in the state dir dest: media.holdwait exists, is
// a regular file and was rewritten within holdLandFresh. runWorkerHeld lifts its absolute cap for odrestore only while
// this holds (RF-004): the wait has no time bound, and the stall check still ends a waiter whose progress stops.
func holdLandWaiting(dest string) bool {
	fi, err := os.Lstat(filepath.Join(dest, holdLandWaitFile))
	if err != nil || !fi.Mode().IsRegular() {
		return false
	}
	return time.Since(fi.ModTime()) < holdLandFresh
}
