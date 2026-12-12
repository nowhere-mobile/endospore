package main

// NWP-20261227-22: where an on-demand app's cost goes, as evidence for the heat row (the Auto sweep and the
// after-gate restore run at full priority). Every app MATERIALIZE-APP fetches logs one `[matapp] stage cost:` line
// when its worker op returns, and RESTORE-ODDATA, the chooser's follow-up after its install, logs one
// `[matapp] install stage:` line. Counts and times only: the package name is a map key here and is never printed.
// It reuses walk_cost.go's snapshot (walkCostNow, NWP-20261202-15); an unknown value prints n/a, never 0.

import (
	"fmt"
	"sync"
	"time"
)

// matappStageLine renders the stage line of one MATERIALIZE-APP. t0 is taken before the daemon downloads and
// decrypts the APK set, t1 after the app's sealed data chunks are downloaded, t2 when the worker op returns; fetchD
// and placeD are the wall times of t0..t1 and t1..t2.
//
// The agent CPU is RUSAGE_SELF, the whole agent: a seal that runs at the same time counts too. It is printed for the
// fetch only. The placing runs in the su:s0 worker, another process, so the agent's CPU over t1..t2 says nothing
// about it. The place wall time includes the wait for the worker's RW slot. The stall is the system-wide cpu PSI
// "some" delta.
func matappStageLine(t0, t1, t2 walkCostSnap, fetchD, placeD time.Duration) string {
	cpu := walkCostVal{}
	if u, s := walkCostSub(t0.user, t1.user), walkCostSub(t0.sys, t1.sys); u.ok && s.ok {
		cpu = walkCostVal{u.d + s.d, true}
	}
	return fmt.Sprintf("[matapp] stage cost: fetch %s agent cpu %s stall cpu %s; place %s stall cpu %s (NWP-20261227-22)",
		walkCostVal{fetchD, true}, cpu, matappPSI(t0, t1, "cpu"),
		walkCostVal{placeD, true}, matappPSI(t1, t2, "cpu"))
}

// matappPSI is the "some" stall delta of one PSI resource (walkCostPSIRes) over before..after.
func matappPSI(before, after walkCostSnap, res string) walkCostVal {
	for i, r := range walkCostPSIRes {
		if r == res {
			return walkCostSub(before.psi[i][0], after.psi[i][0])
		}
	}
	return walkCostVal{}
}

const (
	matappInstallCap = 64               // packages marked at one time; the oldest is dropped
	matappInstallTTL = 30 * time.Minute // a follow-up later than this is not the install of the mark
)

type matappInstallEntry struct {
	s   walkCostSnap
	at  time.Time
	seq uint64 // the mark order; it breaks a tie of equal times when the oldest is dropped
}

var matappInstall = struct {
	sync.Mutex
	m   map[string]matappInstallEntry
	seq uint64
}{m: map[string]matappInstallEntry{}}

// matappInstallMark records the start of pkg's install: MATERIALIZE-APP replied OK and the chooser installs next.
// A second mark of pkg replaces the first.
func matappInstallMark(pkg string, s walkCostSnap, at time.Time) {
	matappInstall.Lock()
	defer matappInstall.Unlock()
	matappInstall.seq++
	matappInstall.m[pkg] = matappInstallEntry{s, at, matappInstall.seq}
	for len(matappInstall.m) > matappInstallCap {
		oldest, first := "", true
		for k, e := range matappInstall.m {
			if first || e.seq < matappInstall.m[oldest].seq {
				oldest, first = k, false
			}
		}
		delete(matappInstall.m, oldest)
	}
}

// matappInstallTake removes pkg's mark and returns its install line: the wall time from the mark to s, and the
// system-wide cpu, memory and io PSI "some" stall over it. The install commit runs the dexopt inside installd, so the
// daemon cannot split the two: the line carries both and says so. No mark, or a mark older than 30 minutes, returns
// false (the expired mark is removed too).
func matappInstallTake(pkg string, s walkCostSnap, at time.Time) (string, bool) {
	matappInstall.Lock()
	e, ok := matappInstall.m[pkg]
	delete(matappInstall.m, pkg)
	matappInstall.Unlock()
	if !ok || at.Sub(e.at) > matappInstallTTL {
		return "", false
	}
	return fmt.Sprintf("[matapp] install stage: %s stall cpu %s memory %s io %s (install and dexopt, system-wide) (NWP-20261227-22)",
		walkCostVal{at.Sub(e.at), true}, matappPSI(e.s, s, "cpu"), matappPSI(e.s, s, "memory"), matappPSI(e.s, s, "io")), true
}
