package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// NWP-20261214-01 (backlog row "Interactive work waits behind the Auto sweep on the one roam worker: Profile actions,
// the VPN step and app data restores queue behind fetches that hold it for up to 137 s"): MATERIALIZE-APP downloads
// the app's APK set HERE, in the login daemon, BEFORE it queues for the RW slot -- as FETCH-APP does
// (catalog.go, fetchAppStageBase). The worker's materializeapp op (kind "staged") then holds the slot only for the
// app's skipped-data fetch (fetch-oddata) and for copying the set into the roamed user's .appcode/<pkg>.
//
// The stage is /data/nowhere/matapp/<uid>:
//   - <pkg>.part  the set while it downloads (plaintext APKs, as appcode-reuse/ holds them);
//   - <pkg>       the whole set, renamed from <pkg>.part only after every file landed and was size-checked;
//   - .odchunks   SEALED chunks a cut fetch landed, so the next try fetches only the missing ones (NWP-20261210-10).
//   - .oddata/<pkg> SEALED chunks of the app's skipped data, for the worker's fetch-oddata (NWP-20261216-03,
//     oddata_prefetch.go). A package name never starts with a dot, so no package's set is this directory.
// Removed by: roamd's materializeapp op (the set it copied), handleMaterializeApp on every reply (<pkg>, <pkg>.part,
// .oddata/<pkg>),
// the next fetch of another session (every <uid> but its own), and staging_boot (the boot sweep).
//
// Logs carry counts, milliseconds and an error code only: no package, profile or path.

// appPrefetchStageBase is the stage root; a var so tests can use a temp dir.
var appPrefetchStageBase = "/data/nowhere/matapp"

// appPrefetchStore is the store the prefetch reads; a var so tests can use a fake store.
var appPrefetchStore = "s3"

// appPrefetchLimit bounds one prefetch, the ceiling waitWorker gives the worker's own fetch. A var for tests.
var appPrefetchLimit = 20 * time.Minute

// appPrefetchProgEvery is the shortest gap between two progress lines after the first.
var appPrefetchProgEvery = time.Second

// materializeWorker runs MATERIALIZE-APP's worker op. Tests replace it.
var materializeWorker = triggerRoamWorkerKind

// materializeAppSet is MATERIALIZE-APP's APK prefetch (prefetchAppSet). Tests replace it (NWP-20261216-03).
var materializeAppSet = prefetchAppSet

// appPrefetchMetaMu serializes the stage preparation (the removal of ended sessions' stages and the mkdir) and the
// session check before it. It is never held over a store read or a worker wait.
var appPrefetchMetaMu sync.Mutex

// appPkgLocks holds one lock per package with a request in flight. handleMaterializeApp holds its package's lock from
// before the prefetch to after the worker's reply and the stage removal, so two requests for one package never share
// a stage. Different packages never wait for each other.
var appPkgLocks = struct {
	mu sync.Mutex
	m  map[string]*appPkgLock
}{m: map[string]*appPkgLock{}}

type appPkgLock struct {
	mu   sync.Mutex
	refs int
}

// lockAppPkg takes pkg's lock and returns its release. An entry is dropped when its last holder or waiter releases.
func lockAppPkg(pkg string) func() {
	appPkgLocks.mu.Lock()
	l := appPkgLocks.m[pkg]
	if l == nil {
		l = &appPkgLock{}
		appPkgLocks.m[pkg] = l
	}
	l.refs++
	appPkgLocks.mu.Unlock()
	l.mu.Lock()
	return sync.OnceFunc(func() {
		l.mu.Unlock()
		appPkgLocks.mu.Lock()
		l.refs--
		if l.refs == 0 {
			delete(appPkgLocks.m, pkg)
		}
		appPkgLocks.mu.Unlock()
	})
}

// allDigits reports whether s is a non-empty run of ASCII digits (an Android user id).
func allDigits(s string) bool {
	if s == "" {
		return false
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

// appPrefetchErrCode names a stage error for a log line: the errno name, never the path the error carries.
func appPrefetchErrCode(err error) string {
	var en syscall.Errno
	if errors.As(err, &en) {
		if n := unix.ErrnoName(en); n != "" {
			return n
		}
	}
	return "error"
}

// appPrefetchStageDirs returns <base>/<uid>/<pkg> and <base>/<uid>/<pkg>.part.
func appPrefetchStageDirs(uid, pkg string) (final, part string) {
	d := filepath.Join(appPrefetchStageBase, uid)
	return filepath.Join(d, pkg), filepath.Join(d, pkg+".part")
}

// removeAppPrefetchStage removes uid's stage of pkg (the set, its .part and, since NWP-20261216-03, its sealed-data
// stage .oddata/<pkg>). handleMaterializeApp defers it on every reply. It refuses a uid or package it could not have
// staged, and a <uid> that is a link.
func removeAppPrefetchStage(uid, pkg string) {
	if !allDigits(uid) || !validPkgName(pkg) {
		return
	}
	if fi, err := os.Lstat(filepath.Join(appPrefetchStageBase, uid)); err != nil || !fi.IsDir() {
		return
	}
	final, part := appPrefetchStageDirs(uid, pkg)
	_ = os.RemoveAll(final)
	_ = os.RemoveAll(part)
	if odDataStageParentOK(uid) {
		_ = os.RemoveAll(odDataStageDir(uid, pkg))
	}
}

// appPrefetchPrepare makes uid's stage for pkg: it removes every other <uid> (ended sessions) and this package's
// leftover set and .part, then creates <pkg>.part and .odchunks (0700). Nothing here follows a link: a link at
// <base> is an error, a link at <uid> is removed, and RemoveAll removes a link, not its target. It runs under
// appPrefetchMetaMu, after a check that dest's session is still (name, uid): an older request must never remove a
// newer session's stage. changed reports that check failing.
func appPrefetchPrepare(dest, name, uid, pkg string) (part, cache string, changed bool, err error) {
	appPrefetchMetaMu.Lock()
	defer appPrefetchMetaMu.Unlock()
	if n, _, u := readRoamSession(dest); n != name || u != uid {
		return "", "", true, nil
	}
	base := appPrefetchStageBase
	if fi, e := os.Lstat(base); e == nil && !fi.IsDir() {
		return "", "", false, syscall.ENOTDIR // a link or a file sits at the stage root
	}
	if ents, e := os.ReadDir(base); e == nil {
		for _, ent := range ents {
			if ent.Name() != uid {
				_ = os.RemoveAll(filepath.Join(base, ent.Name()))
			}
		}
	}
	ud := filepath.Join(base, uid)
	if fi, e := os.Lstat(ud); e == nil && !fi.IsDir() {
		_ = os.Remove(ud)
	}
	final, part := appPrefetchStageDirs(uid, pkg)
	_ = os.RemoveAll(final)
	_ = os.RemoveAll(part)
	cache = filepath.Join(ud, appFetchResumeDirName)
	if e := os.MkdirAll(part, 0o700); e != nil {
		return "", "", false, e
	}
	if e := os.MkdirAll(cache, 0o700); e != nil {
		_ = os.RemoveAll(part)
		return "", "", false, e
	}
	return part, cache, false, nil
}

// appPrefetchVaultLocked is restore-app's profile check in the daemon's terms: the bare head, read strictly, and
// opened with the session's secure-element secret. NOT scopeOwnerLocked: that opens the vault through
// NOWHERE_SE_SECRET, which the login daemon never carries, so it would refuse every hardened profile.
func appPrefetchVaultLocked(base, name, pass string, se []byte) (locked, unreadable bool) {
	var head string
	if err := recovered(func() { _, head, _ = headRefWith(base, name, pass, refProbeStrict) }); err != nil {
		return false, true
	}
	return vaultHeadLocked(base, head, func(v *vault) []byte { return openVaultDKSE(v, name, pass, se) })
}

// prefetchAppSet downloads pkg's on-demand APK set from name#apps into <base>/<uid>/<pkg> before MATERIALIZE-APP
// queues for the RW slot. The caller holds pkg's lock (lockAppPkg). staged=true is a whole set at <base>/<uid>/<pkg>.
// staged=false with a reply is the answer: ERR-CANCELLED (a sign-out, or the session changed) or ERR-FETCH. staged=false
// with no reply is a stage that could not be made: the caller asks the worker to fetch, as before this slice.
// onProg receives "apps <done> <total>" lines (bytes), the first at once and then at most one per appPrefetchProgEvery.
func prefetchAppSet(dest, name, pass, uid, pkg string, onProg func(string)) (staged bool, reply string) {
	if !validPkgName(pkg) || !allDigits(uid) || name == "" {
		return false, "ERR-FETCH"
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
	done := func(r, code string) (bool, string) {
		fmt.Fprintf(os.Stderr, "[matapp] %s (%s) %dms (NWP-20261214-01)\n", r, code, time.Since(start).Milliseconds())
		return false, r
	}
	if cancelled() { // a sign-out already asked: no stage, no store read
		return done("ERR-CANCELLED", "cancelled")
	}
	part, cache, changed, err := appPrefetchPrepare(dest, name, uid, pkg)
	if changed {
		return done("ERR-CANCELLED", "session")
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "[matapp] stage unavailable (%s), fetching in the worker (NWP-20261214-01)\n", appPrefetchErrCode(err))
		return false, ""
	}
	fail := func(r, code string) (bool, string) {
		os.RemoveAll(part)
		return done(r, code)
	}
	base := appPrefetchStore
	se := seFromSession(dest)
	loadFido2HmacEnv(dest) // a 2FA head opens via the enrolled key's cached hmac, as APP-FETCH-SIZE
	locked, unreadable := appPrefetchVaultLocked(base, name, pass, se)
	if unreadable { // NWP-20261124-07: a bare head that could not be read is a store failure
		return fail("ERR-FETCH", "unreadable")
	}
	if locked { // NWP-20261006-10: never into a session the profile does not open in
		return fail("ERR-FETCH", "locked")
	}
	var key, mb []byte
	var ok bool
	if recovered(func() { key, mb, ok = resolveKeySession(base, name+"#apps", pass, se) }) != nil || !ok {
		return fail("ERR-FETCH", "noscope")
	}
	var last time.Time
	prog := func(d, total int) {
		if onProg == nil {
			return
		}
		if now := time.Now(); last.IsZero() || now.Sub(last) >= appPrefetchProgEvery {
			last = now
			onProg(fmt.Sprintf("apps %d %d", d, total))
		}
	}
	var n int
	ferr := recovered(func() {
		n, err = restoreAppSet(base, key, mb, name+"#apps", pkg, part, appFetchOpts{
			cacheDir:  cache,
			resumeDir: true,
			cancelled: cancelled,
			onProg:    prog,
		})
	})
	if ferr != nil {
		err = ferr
	}
	if err == nil && cancelled() { // a sign-out during the last chunk: the set is not handed on
		err = errMaterializeCancelled
	}
	if err != nil {
		if errors.Is(err, errMaterializeCancelled) || cancelled() {
			return fail("ERR-CANCELLED", "cancelled")
		}
		return fail("ERR-FETCH", "fetch")
	}
	final, _ := appPrefetchStageDirs(uid, pkg)
	if err := os.Rename(part, final); err != nil {
		return fail("ERR-FETCH", appPrefetchErrCode(err))
	}
	fmt.Fprintf(os.Stderr, "[matapp] staged %d apk(s) %dms (NWP-20261214-01)\n", n, time.Since(start).Milliseconds())
	return true, ""
}
