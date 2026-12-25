package main

// NWP-20261114-05: the daemon's calls of roamd's bootwake op (NWP-20261114-01). The decision (docs/product-decisions.md,
// 2026-10-24): "at sign-in, every app that asked to start at boot gets the boot broadcasts once the restore has landed".
// Its inference: an app whose data lands later, at the Auto sweep's install or an on-demand tap, is sent the
// broadcasts at its own confirmed restore. So the op runs twice over a session's life:
//   - grantTail: after GRANT-PERMS (the sign-in's last step) and its seed-home, once for every declaring package;
//   - bootWakePackage: after each later RESTORE-ODDATA that answered `OK <pkg>`, for that one package;
//   - bootWakeVpnOnly (NWP-20261211-11): after each later RESTORE-ODDATA that answered `OK NOSRC` (the app is installed
//     but the store held no data for it), kind `vpnonly`: roamd runs only the deferred always-on VPN apply for that
//     package and sends no broadcast, because no data landed.
// roamd's replies: BOOTWAKE <sent> <declaring> | ERR-PKG | ERR-LIST (or a transport ERR-...); `vpnonly` answers
// BOOTWAKE 0 0 or ERR-PKG. It skips a package whose
// data is still parked and logs counts only, never a package name; the daemon's log lines here do the same.

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

// bootWakeOp runs roamd's bootwake op for user uid: pkg = one package, or "" for every declaring package. uid rides
// the name slot too, as seed-home does, so the worker's non-empty-name check passes. A var so tests replace it.
var bootWakeOp = func(dest, uid, pkg string) string {
	return triggerRoamWorkerKind(dest, "bootwake", uid, "", uid, "", "", pkg, "", nil)
}

// seedHomeOp is the seed-home worker op handleGrantPerms defers (E.5d). A var so tests replace it.
var seedHomeOp = func(dest, uid string) string {
	return triggerRoamWorker(dest, "seed-home", uid, "", uid, "", nil)
}

// recBaseOp runs roamd's recbase op for the signed-in session (NWP-20270105-03): it builds the four record base tables
// from the snapshot the `in` op took before the switch (docs/multi-device-convergence.md §5.3 B2). The RW lane, by
// laneFor's default: it carries the passphrase. A var so tests replace it.
var recBaseOp = func(dest, name, pass, uid, se string) string {
	return triggerRoamWorkerKind(dest, "recbase", name, pass, uid, se, "", "", "", nil)
}

// grantTailDelay: why 3 s is in the NWP-20260822-27 comment in handleGrantPerms. A var so tests set it to 0.
var grantTailDelay = 3 * time.Second

// grantTail is GRANT-PERMS' deferred tail: the seed-home op, THEN the bootwake op for every declaring package, THEN
// (NWP-20270105-03) the recbase op, only while the signed-in session is still user uid. Sequential in one goroutine on
// purpose: the ops never compete for the RW slot, the broadcasts go after the restore and the grant have landed, and
// the record base tables are built after home, off the sign-in chain. roamd answers OK, OK NOSNAP or OK OFF; the log
// line holds the uid and that reply, never the profile name.
func grantTail(dest, uid string) {
	rb := recBaseOp // read before any wait: a test restores the hooks once it has seen two calls
	time.Sleep(grantTailDelay)
	verdict := strings.TrimSpace(seedHomeOp(dest, uid))
	fmt.Fprintf(os.Stderr, "[logind] seed-home user %s -> %s\n", uid, verdict)
	r := strings.TrimSpace(bootWakeOp(dest, uid, ""))
	fmt.Fprintf(os.Stderr, "[logind] bootwake user %s -> %s\n", uid, r)
	if bootWakeSentSome(r) {
		convergeSettleSoon(dest, uid)
	}
	if name, pass, sUID := readRoamSession(dest); name != "" && sUID == uid {
		rr := strings.TrimSpace(rb(dest, name, pass, uid, readRoamSessionSE(dest)))
		fmt.Fprintf(os.Stderr, "[logind] recbase user %s -> %s (NWP-20270105-03)\n", uid, rr)
	} else {
		fmt.Fprintf(os.Stderr, "[logind] recbase: the signed-in session is not user %s -- not run (NWP-20270105-03)\n", uid)
	}
}

// bootWakeArm holds the uid whose sign-in has passed GRANT-PERMS. handleGrantPerms arms it; handleRoamIn (the start of
// every roamed login) clears it. Only while it is armed for the session's uid does a RESTORE-ODDATA send its package
// the boot broadcasts. It is in memory, so an agent restart clears it too.
type bootWakeArm struct {
	mu  sync.Mutex
	uid string
}

func (g *bootWakeArm) arm(uid string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.uid = uid
}

func (g *bootWakeArm) clear() {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.uid = ""
}

func (g *bootWakeArm) armed(uid string) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	return uid != "" && g.uid == uid
}

var bootWakeGate bootWakeArm

// bootWakeAfterRestore: RESTORE-ODDATA's trimmed reply says pkg's data landed, and the sign-in of uid has passed
// GRANT-PERMS. `OK NOSRC`, `OK LOCAL` and ERR-* do not match: no data landed.
func bootWakeAfterRestore(reply, pkg, uid string) bool {
	return reply == "OK "+pkg && bootWakeGate.armed(uid)
}

// bootWakePackage sends one restored package its boot broadcasts. The log line carries the uid only, never the
// package name.
func bootWakePackage(dest, uid, pkg string) {
	r := strings.TrimSpace(bootWakeOp(dest, uid, pkg))
	fmt.Fprintf(os.Stderr, "[logind] bootwake user %s one package -> %s\n", uid, r)
	if bootWakeSentSome(r) {
		convergeSettleSoon(dest, uid)
	}
}

// NWP-20270105-06: BOOTWAKE-UPDATED <pkg>, the wake after an app update (backlog row "An app that is updated or killed
// in the middle of a session is not woken again"). An update replaces the package and kills its process, and the
// sign-in's boot wake does not run again, so an app that starts at boot (a car key) stays down until it is opened. The
// decision (docs/product-decisions.md, 2026-10-24) sends the boot broadcasts to every app that asked to start at boot
// once its data has landed; this verb sends them again to a package another installer replaced during the session.
// Our own installs are not this verb's: a materialise's RESTORE-ODDATA already wakes its package (restoreOdOne).
// The wake is bootWakePackage, roamd's one-package bootwake op with its guards: it skips a package whose on-demand
// data is still parked and refuses a bad name, and it schedules the converge settle when it sent something.
// Replies: OK (the wake is queued) | OK UNARMED (no complete session, or the sign-in has not passed GRANT-PERMS, whose
// grantTail covers every package) | OK BUSY (a wake this verb queued for the package is still queued or running) |
// DENIED (the caller is not an app of the session's user) | ERR-ARG (a line cut short or a bad package name).

// bootWakeUpdatedBusy holds the packages whose wake this verb queued and that have not ended, under bootWakeUpdatedMu.
var (
	bootWakeUpdatedMu   sync.Mutex
	bootWakeUpdatedBusy = map[string]bool{}
)

// handleBootWakeUpdated answers BOOTWAKE-UPDATED. Its log line names the uid and the reply only, never the package or
// the profile.
func handleBootWakeUpdated(conn net.Conn, r *bufio.Reader, dest string) {
	uid := "-"
	reply := bootWakeUpdatedRun(conn, r, dest, &uid)
	fmt.Fprintf(conn, "%s\n", reply)
	fmt.Fprintf(os.Stderr, "[logind] bootwake after an update user %s: %s (NWP-20270105-06)\n", uid, reply)
}

// bootWakeUpdatedRun checks the request in the contract's order (name, session, caller, gate, in-flight), queues the
// wake when every check passes, and returns the reply. It sets *logUID once a complete marker names the uid.
func bootWakeUpdatedRun(conn net.Conn, r *bufio.Reader, dest string, logUID *string) string {
	l, err := r.ReadString('\n')
	if err != nil { // a request cut short is refused even when its name would pass
		return "ERR-ARG"
	}
	pkg := strings.TrimSuffix(l, "\n")
	if !validPkgName(pkg) {
		return "ERR-ARG"
	}
	name, _, uid := readRoamSession(dest)
	if name == "" || uid == "" {
		return "OK UNARMED"
	}
	*logUID = uid
	if !sessionCaller(conn, uid) {
		return "DENIED"
	}
	if !bootWakeGate.armed(uid) {
		return "OK UNARMED"
	}
	bootWakeUpdatedMu.Lock()
	if bootWakeUpdatedBusy[pkg] {
		bootWakeUpdatedMu.Unlock()
		return "OK BUSY"
	}
	bootWakeUpdatedBusy[pkg] = true
	bootWakeUpdatedMu.Unlock()
	goSafe("bootwake-updated", func() {
		defer func() {
			bootWakeUpdatedMu.Lock()
			delete(bootWakeUpdatedBusy, pkg)
			bootWakeUpdatedMu.Unlock()
		}()
		bootWakePackage(dest, uid, pkg)
	})
	return "OK"
}

// bootWakeVpnOnlyAfterRestore (NWP-20261211-11): RESTORE-ODDATA's trimmed reply is `OK NOSRC` (the app is installed but
// the store held no data for it), and the sign-in of uid has passed GRANT-PERMS. The app sends no broadcast (no data
// landed, decision 2026-10-24), but a deferred always-on VPN that names it can apply now: the daemon holds periodic seals
// for the whole Auto sweep, so the seal-time retry comes only at the sweep's end. pkg is not read: `OK NOSRC` does not
// name the package; the parameter keeps the call beside bootWakeAfterRestore's.
func bootWakeVpnOnlyAfterRestore(reply, pkg, uid string) bool {
	return reply == "OK NOSRC" && bootWakeGate.armed(uid)
}

// bootWakeVpnOnlyWorker is the worker call bootWakeVpnOnly makes. A var so tests read the request it sends.
var bootWakeVpnOnlyWorker = triggerRoamWorkerKind

// bootWakeVpnOnly runs roamd's bootwake op with kind `vpnonly` for one installed package with no stored data: the
// deferred always-on VPN apply only, no broadcast. uid rides the name slot, as in bootWakeOp. The log line carries the
// uid only, never the package name.
func bootWakeVpnOnly(dest, uid, pkg string) {
	r := strings.TrimSpace(bootWakeVpnOnlyWorker(dest, "bootwake", uid, "", uid, "", "vpnonly", pkg, "", nil))
	fmt.Fprintf(os.Stderr, "[logind] bootwake user %s one package, VPN only -> %s\n", uid, r)
}

// NWP-20261230-02 (CV1b, docs/multi-device-convergence.md §9.1): the boot broadcasts make the woken apps write their
// own files, and a save would count those writes as the user's change on both phones. roamd's bootwake op lists the
// packages it woke (restore-receipts/converge.woke, NOWHERE_CONVERGE measure or 1 only); the agent's converge-settle
// (CV1a) reads that list. The daemon runs roamd's convsettle op once, convergeSettleDelay after the LAST wake that sent
// something: the sign-in's all-package wake and each app's own one-package wake after its restore. A later wake inside
// the delay moves the deadline. With NOWHERE_CONVERGE off roamd answers `OK OFF` and runs nothing. The log lines carry
// the uid and the reply word only, never a package or a profile.

// convergeSettleDelay is the wait after the last wake before the settle op runs. A var so tests set it.
var convergeSettleDelay = 30 * time.Second

// convergeSettleOp runs roamd's convsettle op for the session. A var so tests replace it.
var convergeSettleOp = func(dest, name, pass, uid, se string) string {
	return triggerRoamWorkerKind(dest, "convsettle", name, pass, uid, se, "", "", "", nil)
}

// bootWakeSentSome reports whether a trimmed bootwake reply is `BOOTWAKE <sent> <declaring>` with sent > 0.
func bootWakeSentSome(r string) bool {
	f := strings.Fields(r)
	if len(f) != 3 || f[0] != "BOOTWAKE" {
		return false
	}
	n, err := strconv.Atoi(f[1])
	return err == nil && n > 0
}

// convergeSettleSched holds the one pending settle. gen counts the wakes; due is the last wake plus the delay;
// running is true while the one goroutine (convergeSettleWait) lives. The credentials are not held here: the
// goroutine reads the session marker when the deadline comes.
type convergeSettleSched struct {
	mu        sync.Mutex
	gen       uint64
	dest, uid string
	due       time.Time
	running   bool
}

// convergeSettlePending is the one pending settle (NWP-20261215-06: named apart from converge_settle.go's convergeSettle,
// the function the settle op runs; both landed in harvest 88 and main stopped compiling).
var convergeSettlePending convergeSettleSched

// convergeSettleHoldMax bounds convergeSettleHeld past the settle's deadline, so a stuck settle cannot hold a queued
// save for longer. A var so tests set it.
var convergeSettleHoldMax = 3 * time.Minute

// convergeSettleHeld is NWP-20270101-03 (the 2026-12-16 note of the boot-wake row): a queued Back up now must not save
// before the sign-in's settle has run, or the woken apps' own writes count as a change. It is true while the settle
// for user uid is pending or running, and now is before its deadline plus convergeSettleHoldMax. A settle pending for
// another user does not hold.
func convergeSettleHeld(uid string, now time.Time) bool {
	s := &convergeSettlePending
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.running && s.uid == uid && now.Before(s.due.Add(convergeSettleHoldMax))
}

// convergeSettleSoon records a wake that sent something for user uid and starts the one settle goroutine if none
// runs. A wake while it waits moves the deadline; a wake while its op runs makes it wait and run once more.
func convergeSettleSoon(dest, uid string) {
	s := &convergeSettlePending
	s.mu.Lock()
	s.gen++
	s.dest, s.uid = dest, uid
	s.due = time.Now().Add(convergeSettleDelay)
	start := !s.running
	s.running = true
	s.mu.Unlock()
	if start {
		goSafe("convsettle", convergeSettleWait)
	}
}

// convergeSettleWait sleeps until the deadline of the last wake, and runs the op only when no wake came during the
// sleep (the generation did not move). After the op it ends, unless a wake came during the op.
func convergeSettleWait() {
	s := &convergeSettlePending
	for {
		s.mu.Lock()
		g, wait := s.gen, time.Until(s.due)
		s.mu.Unlock()
		if wait > 0 {
			time.Sleep(wait)
		}
		s.mu.Lock()
		if s.gen != g {
			s.mu.Unlock()
			continue
		}
		dest, uid := s.dest, s.uid
		s.mu.Unlock()
		convergeSettleRun(dest, uid)
		s.mu.Lock()
		if s.gen == g {
			s.running = false
			s.mu.Unlock()
			return
		}
		s.mu.Unlock()
	}
}

// convergeSettleRun runs the op with the session's credentials, only while the signed-in session is still user uid.
func convergeSettleRun(dest, uid string) {
	name, pass, sUID := readRoamSession(dest)
	if name == "" || sUID != uid {
		fmt.Fprint(os.Stderr, "[logind] convsettle: the woken session is not the signed-in one -- not run (NWP-20261230-02)\n")
		return
	}
	r := strings.Fields(convergeSettleOp(dest, name, pass, uid, readRoamSessionSE(dest)))
	word := "(none)"
	if len(r) > 0 {
		word = r[0]
	}
	fmt.Fprintf(os.Stderr, "[logind] convsettle user %s -> %s (NWP-20261230-02)\n", uid, word)
}
