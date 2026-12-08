package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// NWP-20261218-04 (docs/product-decisions.md 2026-11-23, option (a); Chester 2026-11-25: "yes, go with option 2 with
// the open anyway button"; backlog "All of shared storage restores after the gate, not only the six user-media
// folders"): when an app is handed back, odrestore waits until the app's pending Android/data and obb are in its
// hold, with no time bound. The install notice shows that wait, and after 10 s it offers "Open now anyway".
//
// THE CONTRACT WITH roamd (MGb). Both files are root-owned under the state dir and written by temp file + rename:
//   - media.holdwait: roamd writes it while the hand-back waits. One line: <pkg> <pending-rels> <pending-bytes>
//     <since-epoch-s>. HOLD-WAIT reads it.
//   - media.holdopen: package lines, one per open-anyway request. HOLD-OPEN-NOW appends to it; roamd removes a line
//     when it acts on it.
//
// Without roamd's half there is no media.holdwait: HOLD-WAIT answers NONE and HOLD-OPEN-NOW writes nothing, so the
// notice stays as it is today.
//
// PRIVACY. No log line and no reply names a package: HOLD-WAIT answers numbers only and logs nothing, and
// HOLD-OPEN-NOW logs one count-only line.

const (
	holdWaitFile = "media.holdwait"
	holdOpenFile = "media.holdopen"
)

// holdOpenMu serializes HOLD-OPEN-NOW's read-modify-write of media.holdopen within the daemon, so two requests at
// once cannot drop each other's line.
var holdOpenMu sync.Mutex

// holdWaitNow is the clock HOLD-WAIT measures the wait with. A var so tests can fix it.
var holdWaitNow = time.Now

// holdDigits parses a non-negative decimal int64: ASCII digits only, no sign, no space, no overflow. PURE.
func holdDigits(s string) (int64, bool) {
	if s == "" || strings.Trim(s, "0123456789") != "" {
		return 0, false
	}
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		return 0, false
	}
	return n, true
}

// parseHoldWait reads media.holdwait's content for pkg. It answers the seconds the wait has lasted at now (0 when
// the since time is in the future) and the pending bytes, and ok only when the content is exactly one line of four
// single-space fields, the first is pkg and the other three are valid numbers. PURE.
func parseHoldWait(b []byte, pkg string, now int64) (secs, bytes int64, ok bool) {
	s := strings.TrimSuffix(string(b), "\n")
	if strings.ContainsAny(s, "\n\r\t") {
		return 0, 0, false
	}
	f := strings.Split(s, " ")
	if len(f) != 4 || f[0] != pkg || !validPkgName(f[0]) {
		return 0, 0, false
	}
	if _, ok := holdDigits(f[1]); !ok {
		return 0, 0, false
	}
	bytes, okB := holdDigits(f[2])
	since, okS := holdDigits(f[3])
	if !okB || !okS {
		return 0, 0, false
	}
	secs = now - since
	if secs < 0 {
		secs = 0
	}
	return secs, bytes, true
}

// holdWaitFor answers whether the state dir's media.holdwait names pkg, with the wait's seconds and pending bytes.
// An absent or unreadable file, another package and a malformed line all answer false.
func holdWaitFor(dest, pkg string) (secs, bytes int64, ok bool) {
	b, err := os.ReadFile(filepath.Join(dest, holdWaitFile))
	if err != nil {
		return 0, 0, false
	}
	return parseHoldWait(b, pkg, holdWaitNow().Unix())
}

// holdPkgLine reads the request's package line. It counts only with its LF (the NWP-20261119-29 strict-line rule)
// and only when it is a valid package name.
func holdPkgLine(r *bufio.Reader) (string, bool) {
	line, err := r.ReadString('\n')
	if err != nil {
		return "", false
	}
	pkg := strings.TrimSuffix(line, "\n")
	return pkg, validPkgName(pkg)
}

// holdWaitWire renders HOLD-WAIT's reply: "WAITING <seconds-since> <pending-bytes>", or "NONE". PURE.
func holdWaitWire(secs, bytes int64, ok bool) string {
	if !ok {
		return "NONE"
	}
	return fmt.Sprintf("WAITING %d %d", secs, bytes)
}

// handleHoldWait answers "HOLD-WAIT\n<pkg>\n" with holdWaitWire. No log line.
func handleHoldWait(conn net.Conn, r *bufio.Reader, dest string) {
	pkg, ok := holdPkgLine(r)
	var secs, bytes int64
	if ok {
		secs, bytes, ok = holdWaitFor(dest, pkg)
	}
	fmt.Fprint(conn, holdWaitWire(secs, bytes, ok)+"\n")
}

// holdOpenAdd returns media.holdopen's content with pkg added as its own line. Every other line is kept as it was,
// and a pkg already listed is not added again (added is then false). PURE.
func holdOpenAdd(old []byte, pkg string) (out []byte, lines int, added bool) {
	var keep []string
	found := false
	for _, l := range strings.Split(string(old), "\n") {
		if l == "" {
			continue
		}
		if l == pkg {
			found = true
		}
		keep = append(keep, l)
	}
	if found {
		return old, len(keep), false
	}
	keep = append(keep, pkg)
	return []byte(strings.Join(keep, "\n") + "\n"), len(keep), true
}

// writeHoldOpen replaces media.holdopen with b by a temp file in the same dir and a rename (0600), so roamd reads
// the old list or the new one, never a part.
func writeHoldOpen(dest string, b []byte) error {
	tmp, err := os.CreateTemp(dest, holdOpenFile+".tmp*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	if _, err = tmp.Write(b); err == nil {
		err = tmp.Chmod(0o600)
	}
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Rename(name, filepath.Join(dest, holdOpenFile))
	}
	if err != nil {
		os.Remove(name)
	}
	return err
}

// handleHoldOpenNow answers "HOLD-OPEN-NOW\n<pkg>\n": while HOLD-WAIT would answer WAITING for pkg, it adds pkg to
// media.holdopen and answers OK. Otherwise (a bad package, no wait for pkg, an unreadable list, a failed write) it
// answers NONE and writes nothing. One count-only log line.
func handleHoldOpenNow(conn net.Conn, r *bufio.Reader, dest string) {
	pkg, ok := holdPkgLine(r)
	if !ok {
		fmt.Fprint(os.Stderr, "[logind] hold open-now: refused (bad request)\n")
		fmt.Fprint(conn, "NONE\n")
		return
	}
	holdOpenMu.Lock()
	reply, msg := holdOpenNowLocked(dest, pkg)
	holdOpenMu.Unlock()
	fmt.Fprint(os.Stderr, "[logind] hold open-now: "+msg+"\n")
	fmt.Fprint(conn, reply+"\n")
}

// holdOpenNowLocked is handleHoldOpenNow's check and write, under holdOpenMu. It returns the reply and the log text,
// which holds counts only.
func holdOpenNowLocked(dest, pkg string) (reply, msg string) {
	if _, _, ok := holdWaitFor(dest, pkg); !ok {
		return "NONE", "refused (no wait)"
	}
	p := filepath.Join(dest, holdOpenFile)
	old, err := os.ReadFile(p)
	if err != nil && !os.IsNotExist(err) {
		return "NONE", "refused (list unreadable)"
	}
	out, n, added := holdOpenAdd(old, pkg)
	if !added {
		return "OK", fmt.Sprintf("already requested (%d request(s) listed)", n)
	}
	if err := writeHoldOpen(dest, out); err != nil {
		return "NONE", fmt.Sprintf("not written: %v", errCode(err))
	}
	return "OK", fmt.Sprintf("requested (%d request(s) listed)", n)
}
