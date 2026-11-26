package main

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

// NWP-20261216-03 (backlog row "Interactive work waits behind the Auto sweep on the one roam worker: Profile actions,
// the VPN step and app data restores queue behind fetches that hold it for up to 137 s", U2c): MATERIALIZE-APP
// downloads the SEALED chunks of the app's skipped data HERE, in the login daemon, after the APK set (U2b,
// app_prefetch.go) and BEFORE it queues for the RW slot. The worker's fetch-oddata then reads each chunk from that
// stage and goes to the store only for a chunk the stage lacks or holds damaged, so the slot is held for the decrypt
// and the placement, not for the download.
//
// The stage is /data/nowhere/matapp/<uid>/.oddata/<pkg>: one file per chunk, named by its content hash, as the chunk cache
// keeps them (cacheWrite). CIPHERTEXT ONLY: this step resolves no key and needs no passphrase, so no app data is ever
// plaintext outside the user's CE. The chunks are the package's span of each scope whose unfetched list names it, and
// that scope's footer, from the plans in $STATE/odfetch.<uid> (fetchOdScope's readOdPlan). A package on neither list
// stages nothing.
//
// Removed by: handleMaterializeApp on every reply (removeAppPrefetchStage), this prefetch when a sign-out (od-cancel),
// its time limit or a changed session stops it, the next fetch of another session (appPrefetchPrepare removes every
// <uid> but its own), roamd's reap (cleanstorage removes the departed uid's matapp/<uid>) and the boot sweep with
// the rest of matapp. Logs carry counts and milliseconds only.

// odDataStageDirName holds every package's sealed-data stage under <uid>: <uid>/.oddata/<pkg>. A package name never
// starts with a dot (validPkgName), so no package's APK set (<uid>/<pkg>) or its .part can be this directory, and no
// stage of one package can be the APK set of another: the stages of two packages never overlap, whatever their names.
const odDataStageDirName = ".oddata"

// odDataStageDir returns <base>/<uid>/.oddata/<pkg>.
func odDataStageDir(uid, pkg string) string {
	return filepath.Join(appPrefetchStageBase, uid, odDataStageDirName, pkg)
}

// odDataStageParentOK reports that <base>/<uid> and <base>/<uid>/.oddata are directories and not links, so a removal
// or a mkdir under them stays inside the stage root.
func odDataStageParentOK(uid string) bool {
	for _, p := range []string{filepath.Join(appPrefetchStageBase, uid), filepath.Join(appPrefetchStageBase, uid, odDataStageDirName)} {
		if fi, err := os.Lstat(p); err != nil || !fi.IsDir() {
			return false
		}
	}
	return true
}

// odFetchDirOf is the session's odfetch dir, roamd's $STATE/odfetch.<uid>.
func odFetchDirOf(dest, uid string) string { return filepath.Join(dest, "odfetch."+uid) }

// odDataPlanChunks lists the sealed chunks pkg's fetch-oddata would read: for each scope whose list names pkg, the
// package's span (pp.Chunks) and the scope's footer. Each hash is checked as the cache names a file (chunkCacheName) and
// listed once. A list or a plan that cannot be read, or a listed package with no plan entry, contributes nothing: the
// worker makes its own checks and refuses that state; the prefetch only stages less.
func odDataPlanChunks(dir, pkg string) []string {
	var out []string
	seen := map[string]bool{}
	add := func(h string) {
		if chunkCacheName(h) && !seen[h] {
			seen[h] = true
			out = append(out, h)
		}
	}
	for _, scope := range []string{"ce", "de"} {
		list, planPath := odScopeFiles(dir, scope)
		lb, err := os.ReadFile(list)
		if err != nil || !parseUnfetched(lb)[pkg] {
			continue
		}
		plan, err := readOdPlan(planPath)
		if err != nil {
			continue
		}
		pp, ok := plan.Pkgs[pkg]
		if !ok || len(pp.Chunks) == 0 || plan.Footer == "" {
			continue
		}
		for _, h := range pp.Chunks {
			add(h)
		}
		add(plan.Footer)
	}
	return out
}

// odDataPrepare makes uid's empty data stage for pkg, 0700, under appPrefetchMetaMu and after the same session check as
// appPrefetchPrepare: an older request never touches a newer session's stage. A link or a file at the stage root is an
// error; a link or a file at <uid> or at <uid>/.oddata is removed; an old .oddata/<pkg> is removed first. changed
// reports the session check failing.
func odDataPrepare(dest, name, uid, pkg string) (stage string, changed bool, err error) {
	appPrefetchMetaMu.Lock()
	defer appPrefetchMetaMu.Unlock()
	if n, _, u := readRoamSession(dest); n != name || u != uid {
		return "", true, nil
	}
	if fi, e := os.Lstat(appPrefetchStageBase); e == nil && !fi.IsDir() {
		return "", false, syscall.ENOTDIR
	}
	ud := filepath.Join(appPrefetchStageBase, uid)
	if fi, e := os.Lstat(ud); e == nil && !fi.IsDir() {
		_ = os.Remove(ud)
	}
	od := filepath.Join(ud, odDataStageDirName)
	if fi, e := os.Lstat(od); e == nil && !fi.IsDir() {
		_ = os.Remove(od)
	}
	if e := os.MkdirAll(od, 0o700); e != nil {
		return "", false, e
	}
	stage = odDataStageDir(uid, pkg)
	_ = os.RemoveAll(stage)
	if e := os.MkdirAll(stage, 0o700); e != nil {
		return "", false, e
	}
	return stage, false, nil
}

// odDataFetchChunk lands one sealed chunk in the stage: getChunkIn checks the store's bytes against the hash and writes
// them under it (cacheWrite). A seam for tests; a store failure is returned, never panicked.
var odDataFetchChunk = func(stage, base, h string) error {
	return recovered(func() { getChunkIn(stage, base, h) })
}

// prefetchOdData downloads the sealed chunks of pkg's skipped data into <base>/<uid>/.oddata/<pkg> before MATERIALIZE-APP
// queues for the RW slot. The caller holds pkg's lock (lockAppPkg). It returns the count of chunks staged and a reply:
// ERR-CANCELLED for a sign-out, the time limit or a changed session (the stage is removed), "" otherwise. A stage that
// could not be made, or a chunk the store did not give, is not an answer: the worker fetches what the stage lacks, as
// before this slice.
func prefetchOdData(dest, name, uid, pkg string) (staged int, reply string) {
	if !validPkgName(pkg) || !allDigits(uid) || name == "" {
		return 0, ""
	}
	chunks := odDataPlanChunks(odFetchDirOf(dest, uid), pkg)
	if len(chunks) == 0 {
		return 0, "" // not unfetched, or nothing the worker could read: no stage
	}
	start := time.Now()
	so := signOutWaiting() // read once: signOutLower installs a fresh channel
	cancelled := func() bool {
		select {
		case <-so:
			return true
		default:
		}
		if _, err := os.Lstat(filepath.Join(dest, odCancelFile)); err == nil {
			return true
		}
		return time.Since(start) > appPrefetchLimit
	}
	done := func(n int, r, code string) (int, string) {
		fmt.Fprintf(os.Stderr, "[matapp] oddata %s (%s) %dms (NWP-20261216-03)\n", r, code, time.Since(start).Milliseconds())
		return n, r
	}
	if cancelled() {
		return done(0, "ERR-CANCELLED", "cancelled")
	}
	stage, changed, err := odDataPrepare(dest, name, uid, pkg)
	if changed {
		return done(0, "ERR-CANCELLED", "session")
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "[matapp] oddata stage unavailable (%s), fetching in the worker (NWP-20261216-03)\n", appPrefetchErrCode(err))
		return 0, ""
	}
	keys := make([]string, len(chunks))
	for i, h := range chunks {
		keys[i] = "blob/" + h
	}
	appCodePrefetchCaps(keys) // best-effort, falls back per chunk, a no-op off cap mode
	var next, landed, failed atomic.Int64
	var stop atomic.Bool
	workers := downloadWorkers()
	if workers > len(chunks) {
		workers = len(chunks)
	}
	var wg sync.WaitGroup
	for w := 0; w < workers; w++ {
		wg.Add(1)
		goSafe("oddata-prefetch", func() {
			defer wg.Done()
			for !stop.Load() {
				i := int(next.Add(1)) - 1
				if i >= len(chunks) {
					return
				}
				if cancelled() {
					stop.Store(true)
					return
				}
				if odDataFetchChunk(stage, appPrefetchStore, chunks[i]) != nil {
					failed.Add(1)
					stop.Store(true) // the store is failing: the worker fetches the rest
					return
				}
				landed.Add(1)
			}
		})
	}
	wg.Wait()
	if cancelled() {
		_ = os.RemoveAll(stage)
		return done(0, "ERR-CANCELLED", "cancelled")
	}
	n := int(landed.Load())
	fmt.Fprintf(os.Stderr, "[matapp] oddata staged %d of %d chunk(s), %d failed, %dms (NWP-20261216-03)\n",
		n, len(chunks), failed.Load(), time.Since(start).Milliseconds())
	return n, ""
}

// odStageReader is fetch-oddata's chunk read through the daemon's stage (NWP-20261216-03): a chunk the stage holds
// whole, checked against its hash as the chunk cache checks it (cacheRead, which drops a damaged file), is read from
// there; any other goes to next, today's fetch from the store. dir "" reads every chunk through next. The counts feed
// runFetchOdData's one line.
type odStageReader struct {
	dir             string
	next            func(base, h string) []byte
	staged, fetched atomic.Int64
}

func (r *odStageReader) chunk(base, h string) []byte {
	if b, ok := cacheRead(r.dir, h); ok {
		r.staged.Add(1)
		return b
	}
	r.fetched.Add(1)
	return r.next(base, h)
}

// odDataStageEnv names the stage roamd's od_fetch_data hands fetch-oddata (materializeapp only).
const odDataStageEnv = "NOWHERE_ODDATA_STAGE"

// odStageCountsLine is fetch-oddata's one line of the stage's use: counts only, no package, profile, hash or path.
func odStageCountsLine(r *odStageReader) string {
	return fmt.Sprintf("fetch-oddata: chunks staged=%d fetched=%d (NWP-20261216-03)", r.staged.Load(), r.fetched.Load())
}
