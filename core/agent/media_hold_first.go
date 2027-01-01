package main

// NWP-20261218-01: HELD FIRST (docs/media-after-gate.md §6, the 2026-11-23 decision, option (a): "an app's own
// shared-storage folders that are not yet downloaded are downloaded into its hold before the hand-back").
//
// roamd (MGb, NOWHERE-2114) names the apps whose install has finished in $NOWHERE_STATE/media.holdfirst, one package
// name per line, by temp file and rename. The running lander re-reads that file between files, never during one, and
// takes every pending rel under Android/data/<pkg>/ and Android/obb/<pkg>/ of each listed package before any other
// rel, in the order listed (holdFirstPick). An absent file is today's order exactly.
//
// The lander answers in $NOWHERE_STATE/media.holdpending: one line `<pkg> <pending rels> <pending bytes>` per listed
// package, in request order (holdPendingBody). PENDING is a rel of that package whose file is NOT PRESENT, neither in
// the hold nor at its canonical path. ⚠ IT IS NOT THE LANDER'S UNSETTLED SET: a held landing writes no digest and keeps
// its rel unsettled until the hand-back (landBackground), so a count of unsettled rels never reaches 0 before the
// hand-back, and roamd, which waits with no time bound, would hand back only when the user chose Open now. A listed name
// with no rels in the head reads `<pkg> 0 0` at once, so roamd never waits on an unknown name. The file is published by
// rename when its bytes change and removed when the lander ends (bgLander.finish, Stop).
//
// NWP-20261223-24: a rel whose folder the hold lacks now lands there (the lander makes the folder), so its count falls.
// A rel that cannot be put in the hold at all (no hold package dir on its volume, a link on its path, a damaged span, a
// write that keeps failing) still counts, with no end to roamd's wait but Open now anyway or a sign-out:
// docs/backlog.md, the row "An On-demand app's hand-back waits with no end when a file of the app cannot be put in its
// hold ...".
//
// Neither file is logged: a package name says which apps a profile holds. The lander logs one line of counts.

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

const (
	mediaHoldFirstFile   = "media.holdfirst"   // roamd's request, a leaf under NOWHERE_STATE
	mediaHoldPendingFile = "media.holdpending" // the lander's answer, a leaf under NOWHERE_STATE
	holdFirstMaxBytes    = 64 << 10            // a longer request is read up to here: a cut last line is malformed
)

// holdFirstName is true for a package name: [A-Za-z0-9_.] only, not empty, and not "." or "..".
func holdFirstName(s string) bool {
	if s == "" || s == "." || s == ".." {
		return false
	}
	for _, r := range s {
		ok := r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '_' || r == '.'
		if !ok {
			return false
		}
	}
	return true
}

// parseHoldFirst is the request's package names in line order, each once. A line that is not a package name is
// ignored. A last line with no newline counts only when the file is complete (whole).
func parseHoldFirst(b []byte, whole bool) []string {
	lines := strings.Split(string(b), "\n")
	if !whole && len(lines) > 0 {
		lines = lines[:len(lines)-1]
	}
	var out []string
	seen := map[string]bool{}
	for _, ln := range lines {
		if holdFirstName(ln) && !seen[ln] {
			seen[ln] = true
			out = append(out, ln)
		}
	}
	return out
}

// readHoldFirst reads stateDir's request. An absent or unreadable file is no request.
func readHoldFirst(stateDir string) []string {
	if stateDir == "" {
		return nil
	}
	f, err := os.Open(filepath.Join(stateDir, mediaHoldFirstFile))
	if err != nil {
		return nil
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, holdFirstMaxBytes+1))
	if err != nil {
		return nil
	}
	whole := len(b) <= holdFirstMaxBytes
	if !whole {
		b = b[:holdFirstMaxBytes]
	}
	return parseHoldFirst(b, whole)
}

// holdFirstPkgOf is the package whose Android/data or Android/obb holds rel, with a file below it, or "".
func holdFirstPkgOf(rel string) string {
	parts := strings.SplitN(rel, "/", 4)
	if len(parts) != 4 || parts[0] != "Android" || (parts[1] != "data" && parts[1] != "obb") || parts[3] == "" {
		return ""
	}
	return parts[2]
}

// holdFirstQueue is one pass's rels in landerOrder, taken one at a time: the first untaken rel of the first listed
// package that has one, else the first untaken rel. Each take is amortised O(1): a pass of many files never rescans.
type holdFirstQueue struct {
	todo   []string
	taken  []bool
	n      int              // untaken
	cur    int              // no untaken rel before it
	pkgIdx map[string][]int // per package, its rels' indexes in todo; built at the first take with a request
	pkgCur map[string]int   // per package, no untaken index of pkgIdx before it
}

func newHoldFirstQueue(todo []string) *holdFirstQueue {
	return &holdFirstQueue{todo: todo, taken: make([]bool, len(todo)), n: len(todo)}
}

func (q *holdFirstQueue) left() int { return q.n }

// take removes and returns the next rel; byPkg is true when req chose it. The queue must not be empty.
func (q *holdFirstQueue) take(req []string) (rel string, byPkg bool) {
	if len(req) > 0 && q.pkgIdx == nil {
		q.pkgIdx, q.pkgCur = map[string][]int{}, map[string]int{}
		for j, rel := range q.todo {
			if p := holdFirstPkgOf(rel); p != "" {
				q.pkgIdx[p] = append(q.pkgIdx[p], j)
			}
		}
	}
	for _, p := range req {
		idx, c := q.pkgIdx[p], q.pkgCur[p]
		for c < len(idx) && q.taken[idx[c]] {
			c++
		}
		q.pkgCur[p] = c
		if c < len(idx) {
			return q.takeAt(idx[c]), true
		}
	}
	for q.taken[q.cur] {
		q.cur++
	}
	return q.takeAt(q.cur), false
}

func (q *holdFirstQueue) takeAt(j int) string {
	q.taken[j] = true
	q.n--
	return q.todo[j]
}

// rest is the untaken rels, in order.
func (q *holdFirstQueue) rest() []string {
	var out []string
	for j, rel := range q.todo {
		if !q.taken[j] {
			out = append(out, rel)
		}
	}
	return out
}

// holdFirstPresent is true when rel's file is at its canonical path or in the hold, each resolved through unders as
// the lander resolves it. A link on the way is not presence: the lander would not have placed that file.
func holdFirstPresent(dest, rel string, unders map[string]string) bool {
	at := func(r string) bool {
		target, root := landerTarget(dest, r, unders)
		if noLinkBelow(root, filepath.Dir(target)) != nil {
			return false
		}
		st, err := os.Lstat(target)
		return err == nil && !st.IsDir()
	}
	if at(rel) {
		return true
	}
	parts := strings.SplitN(rel, "/", 4)
	if len(parts) != 4 {
		return false
	}
	return at("Android/" + parts[1] + "/" + chooserPkg + "/" + odHoldDirName + "/" + parts[2] + "/" + parts[3])
}

// holdFirstCounts counts, per package, the run's rels whose file is not present. Its set is the run's unsettled rels
// at the start, fixed: never the lander's shrinking set, and never its unsettled roster, which keeps a held rel until
// the hand-back. A file once seen present is not looked at again, so a pass of many files does not Lstat a listed
// package's every rel at each file.
type holdFirstCounts struct {
	byPkg   map[string][]string
	present map[string]bool
	m       chunkManifest
	dest    string
	unders  map[string]string
}

func newHoldFirstCounts(inv []string, m chunkManifest, dest string, unders map[string]string) *holdFirstCounts {
	h := &holdFirstCounts{byPkg: map[string][]string{}, present: map[string]bool{}, m: m, dest: dest, unders: unders}
	for _, rel := range inv {
		if p := holdFirstPkgOf(rel); p != "" {
			h.byPkg[p] = append(h.byPkg[p], rel)
		}
	}
	return h
}

// letGo stops counting rel: its pieces are gone and the list stored now does not hold it (NWP-20270107-32), so its file
// never comes and an app's open must not wait for it.
func (h *holdFirstCounts) letGo(rel string) { h.present[rel] = true }

// body is media.holdpending's text for req: `<pkg> <pending rels> <pending bytes>` per listed package, in req's order;
// a package with no rels reads `<pkg> 0 0`. "" when req names none.
func (h *holdFirstCounts) body(req []string) string {
	var sb strings.Builder
	for _, p := range req {
		n, b := 0, int64(0)
		for _, rel := range h.byPkg[p] {
			if h.present[rel] {
				continue
			}
			if holdFirstPresent(h.dest, rel, h.unders) {
				h.present[rel] = true
				continue
			}
			n++
			b += h.m.Ess[rel].Size
		}
		fmt.Fprintf(&sb, "%s %d %d\n", p, n, b)
	}
	return sb.String()
}

// writeHoldPending publishes body to stateDir by temp file and rename, 0600, or removes the file when body is "".
func writeHoldPending(stateDir, body string) error {
	f := filepath.Join(stateDir, mediaHoldPendingFile)
	if body == "" {
		if err := os.Remove(f); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		return nil
	}
	tmp := f + ".tmp"
	if err := os.WriteFile(tmp, []byte(body), 0o600); err != nil {
		os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, f); err != nil {
		os.Remove(tmp)
		return err
	}
	return nil
}
