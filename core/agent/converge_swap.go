package main

// NWP-20261211-03 (slice 2 of docs/multi-device-convergence.md, §9.3 and §10 row 2): THE SWAP, agent half, behind
// NOWHERE_CONVERGE. Decision: docs/product-decisions.md, 2026-11-17 ("two phones on one profile, the design questions
// (six answers), and N phones, not two"), answer 1: "After a discard, the losing phone swaps in the saved copy the next
// time the app is not on screen (it stops the app and places the stored copy)".
//
// THE PROBLEM. Slice 1b (converge.go) pins a unit this phone lost: every later round of the session carries the stored
// span and never publishes the live copy. The live copy itself stays on the phone, so the app goes on running on data
// the store no longer holds.
//
// THE MECHANISM is the per-package placement fetch-oddata already does (unfetched_fetch.go), in three steps:
//
//  1. converge-park (this file): re-park the lost package from the CURRENT stored heads of the bare vault and #de. A
//     plan entry per scope that holds the package (that head's chunks and sizes, and its version and footer IN THE
//     ENTRY, so the plan-level footer the sign-in's parked packages still use is untouched), then the list line. The
//     plan goes first and the list last, each by temp and rename (publishReceiptFile): a listed package always has a
//     plan entry to fetch from. Nothing is written to the store.
//  2. roamd's `convswap` op: converge-park, od_block_app, od_fetch_data (which places the stored copy in the hold and
//     takes the package off the lists), and only then empties the live CE and DE data dirs, keeping the dirs. The hold
//     is the current head's copy only (RF-001): the fetch of a converge-park entry REPLACES a hold an earlier attempt
//     or the sign-in left (placeOdStageMode), and convswap drops the old hold of a scope the current head holds no
//     data in, after the fetch.
//  3. the existing `odrestore` op, unchanged: it finds the package off the lists and the hold in place, copies the hold
//     into the emptied dirs, re-grants and unblocks. odrestore's copy OVERLAYS the hold onto the dest, which is why step
//     2 empties the dest first: an overlay would leave the losing copy's extra files beside the stored ones.
//
// NOT HERE: #keys (fetch-oddata places CE and DE only: the losing copy's Keystore keys stay until sign-out, and the next
// sign-in restores the stored ones; the unit stays pinned, so nothing the app does meanwhile is published), the external
// Android/data and obb volumes, #apps code, and the chooser's "not on screen" trigger.
//
// PRIVACY: the agent's lines hold fixed words only, never a package or profile name. roamd's own lines name the package,
// as odrestore's do.

import (
	"bufio"
	"errors"
	"fmt"
	"io/fs"
	"net"
	"os"
	"strings"
	"time"
)

// convergeParkScope is one scope's prepared change: the plan with the new entry, and the list it is added to.
type convergeParkScope struct {
	list, planPath string
	plan           odPlan
}

// convergePark re-parks pkg from the current stored heads into the session's odfetch dir. It returns "" when the
// package is parked (or every scope that holds it already lists it), else the fixed refusal word; a refusal writes
// nothing. Every scope is read and checked before anything is written.
func convergePark(base, name, pass, pkg, dir string) (word string) {
	switch {
	case convergeMode() != cvOn:
		return "off"
	case !validPkgName(pkg):
		return "pkg"
	case dir == "":
		return "dir"
	case !convergeLoadPins(name, pass)[pkg]:
		return "unpinned"
	}
	var todo []convergeParkScope
	for _, sc := range []struct{ scope, profile string }{{"ce", name}, {"de", name + "#de"}} {
		list, planPath := odScopeFiles(dir, sc.scope)
		lb, err := os.ReadFile(list)
		if err != nil {
			return "list"
		}
		if parseUnfetched(lb)[pkg] {
			continue // parked already: a retry, or a park whose other scope failed later
		}
		head, m, ok := convergeRemoteHead(base, sc.profile, pass)
		switch {
		case !ok:
			return "read"
		case head == "":
			return "head"
		case !m.PkgIdx:
			return "unindexed"
		}
		if _, held := m.PkgSum[pkg]; !held {
			continue // the winning copy holds no data in this scope: nothing to place
		}
		chunks, sizes, trusted := pkgSpanChunks(m, pkg)
		if !trusted || len(m.Chunks) == 0 {
			return "span"
		}
		footer := len(m.Chunks) - 1
		for _, r := range m.PkgSpan[pkg] {
			if r[0] <= footer && footer < r[1] {
				return "span" // the footer chunk is fetched apart; a span holding it is not a span the fetch can take
			}
		}
		plan, err := readOdPlan(planPath)
		switch {
		case errors.Is(err, fs.ErrNotExist):
			plan = odPlan{}
		case err != nil:
			return "plan"
		}
		if plan.Pkgs == nil {
			plan.Pkgs = map[string]odPlanPkg{}
		}
		e := odPlanPkg{Chunks: chunks, Sizes: sizes, Bytes: m.Pkg[pkg], V: m.Version, Footer: m.Chunks[footer]}
		if len(m.Sizes) == len(m.Chunks) {
			e.FSize = m.Sizes[footer]
		}
		plan.Pkgs[pkg] = e
		todo = append(todo, convergeParkScope{list: list, planPath: planPath, plan: plan})
	}
	// The plans first, then the lists: a failure between them leaves an unused plan entry, never a listed package
	// without one.
	for _, s := range todo {
		if writeOdPlan(s.planPath, s.plan) != nil {
			return "write"
		}
	}
	for _, s := range todo {
		if addUnfetched(s.list, map[string]bool{pkg: true}) != nil {
			return "write"
		}
	}
	return ""
}

// runConvergePark is the converge-park verb: converge-park <store> <name> <pass> <pkg>, the odfetch dir in
// NOWHERE_ODFETCH_DIR. Exit 0 when parked, 1 on a refusal, exitStoreUnreachable when a head could not be read. One line,
// fixed words only.
func runConvergePark(args []string) {
	if len(args) < 4 {
		fmt.Println("converge-park: refused usage (NWP-20261211-03)")
		os.Exit(1)
	}
	word := convergePark(args[0], args[1], args[2], args[3], os.Getenv("NOWHERE_ODFETCH_DIR"))
	if word != "" {
		fmt.Printf("converge-park: refused %s (NWP-20261211-03)\n", word)
		if word == "read" {
			os.Exit(exitStoreUnreachable)
		}
		os.Exit(1)
	}
	fmt.Println("converge-park: ok (NWP-20261211-03)")
}

// convergeSwapWorker runs the `convswap` worker op (RW lane, laneFor's default). Tests replace it.
var convergeSwapWorker = triggerRoamWorkerKind

// handleConvergeSwap answers "CONVERGE-SWAP\n<pkg>\n": OK once the stored copy is placed, else ERR. The session's own
// chooser only (skipNoticeSession). It runs `convswap`, and on its OK the `odrestore` op with the arguments restoreOdOne
// gives it. Background upkeep, not a tap: it is not in userInitiatedOp. One log line, `converge swap: ok|refused
// <reason>`, never the package.
func handleConvergeSwap(conn net.Conn, r *bufio.Reader, dest string) {
	word := convergeSwap(conn, r, dest)
	if word != "" {
		fmt.Fprintf(os.Stderr, "[logind] converge swap: refused %s (NWP-20261211-03)\n", word)
		fmt.Fprint(conn, "ERR\n")
		return
	}
	fmt.Fprint(os.Stderr, "[logind] converge swap: ok (NWP-20261211-03)\n")
	fmt.Fprint(conn, "OK\n")
}

// convergeSwap is handleConvergeSwap's work: "" on success, else the fixed refusal word.
func convergeSwap(conn net.Conn, r *bufio.Reader, dest string) string {
	line, err := r.ReadString('\n')
	pkg := strings.TrimRight(line, "\r\n")
	if err != nil || !validPkgName(pkg) {
		return "pkg"
	}
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		return "session"
	}
	_, _, uid := readRoamSession(dest)
	se := readRoamSessionSE(dest)
	conn.SetDeadline(time.Now().Add(odRestoreConnWindow))
	// The fetch lease keeps a periodic seal from starting between the two ops, as restoreOdOne's does.
	armOdLease(pkg, time.Now(), odFetchLease)
	defer endOdLease(pkg, time.Now())
	switch strings.TrimSpace(convergeSwapWorker(dest, "convswap", name, pass, uid, se, "", pkg, "", nil)) {
	case "OK":
	case "ERR-PKG":
		return "pkg"
	case "ERR-NOTREADY":
		return "notready"
	default:
		return "worker"
	}
	conn.SetDeadline(time.Now().Add(odRestoreConnWindow))
	out := strings.TrimSpace(odRestoreWorker(dest, "odrestore", name, pass, uid, se, "", pkg, "", nil))
	if out != "OK NOSRC" && out != "OK "+pkg {
		return "restore"
	}
	return ""
}
