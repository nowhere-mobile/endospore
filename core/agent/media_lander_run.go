package main

// NWP-20261201-14: MEDIAD RUNS THE LANDER (Q106, slice S4b, docs/media-after-gate.md §3, §6 and §8).
//
// startBgLander starts landBackground on the #media head this session restored, behind NOWHERE_MEDIA_AFTER_GATE. mediad
// stays up while the lander's set is not empty, even with no mount (mediadServe). The lander publishes
// RESTORING <done B> <total B> <files left> (numbers only) and lists what it landed in $STATE/media-bg.list for S5's
// media scan. That list is a plaintext file-name list, so the reap removes it (isSessionFileList).
//
// ⚠ STOP BEFORE ANY UNMOUNT. A file landed into an overlay's hidden directory after its bind is gone lands in an orphan
// directory, its digest reads as landed, and the next seal drops it as a deletion. Each write therefore runs under mu,
// and Stop takes mu: when Stop returns, no write is in progress and none can start. runMediad calls Stop before its
// teardown. A landed path joins the list inside that same section (onWritten): a Stop right after a write still flushes
// it, because the file and its digest exist and S5's scan has no other way to learn the name.
//
// Lock order is mu, then the server's progMu. After Stop the lander publishes nothing and writes no list, so a late
// progress line cannot outlive the teardown that removed it. It logs fixed words and counts: a rel names a user's file.
//
// NWP-20261207-11 (S6b half 1, §6, §10 O3): a pass that parked on transient fetch errors publishes RESTORE-WAITING (the
// token alone, no number) after the RESTORING line, until the next file lands or the run ends. Stop clears the state
// with no publish, as above.
//
// NWP-20261218-03: a pass that ends with every pending rel held (its app parked, its file in the hold until the
// hand-back) publishes RESTORE-HELD <apps> after the RESTORING line, a count of distinct apps only, until a rel that is
// not held is met again or the set is empty.
// NWP-20261218-01 (HELD FIRST, media_hold_first.go): the lander reads roamd's $STATE/media.holdfirst between files and
// publishes $STATE/media.holdpending under mu, by rename. Stop and finish remove it, and after Stop nothing publishes
// it again. A back-off wait ends early when the request changes, so a name roamd adds during a 10-minute wait has its
// line within holdFirstPoll, not at the end of the wait.

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// mediaBgListFile is the landed-path list in the state tmpfs, one path per line.
const mediaBgListFile = "media-bg.list"

// mediaScopeServer is the #media scope's server when serveMediaScope made one: the lander publishes through it, so its
// line and that server's LOADING line share one writer.
var mediaScopeServer atomic.Pointer[mediaServer]

// bgResolveKey is a seam: a test panics through it. resolveKey's fail() panics, and startBgLander runs with mounts live.
var bgResolveKey = resolveKey

// bgLander is one mediad's run of landBackground.
type bgLander struct {
	mu       sync.Mutex    // held across each write, each publish and each list flush; Stop takes it
	stopped  atomic.Bool   // set under mu
	done     chan struct{} // closed when landBackground has returned
	wake     chan struct{} // closed by Stop: ends a back-off wait
	stateDir string
	dest     string
	unders   map[string]string
	m        chunkManifest
	prog     *mediaServer
	doneB    int64    // guarded by mu
	totalB   int64    // guarded by mu
	left     int      // guarded by mu
	list     []string // landed paths not flushed yet, guarded by mu
	wrote    int      // NWP-20261114-34: files this run landed, guarded by mu
	parked   bool     // NWP-20261207-11: the last pass parked on transient fetch errors, guarded by mu
	heldApps int      // NWP-20261218-03: every pending rel is held, of this many apps (0: not so), guarded by mu
	heldPkgs []string // NWP-20270101-11: those apps, sorted; heldApps is its length. Guarded by mu, never logged
	ref      string   // NWP-20261218-14: the landed roster's ref and key, for dropPending
	dk       []byte
	dropMu   sync.Mutex
	dropSet  map[string]bool        // rels Delete from store took before they landed, guarded by dropMu
	heldBody string                 // NWP-20261218-01: media.holdpending as last written, guarded by mu
	req      atomic.Pointer[string] // NWP-20261218-01: the request the run last read, its names joined
}

// mediaBgLander is this mediad's running lander, for Delete from store's not-landed files (NWP-20261218-14).
var mediaBgLander atomic.Pointer[bgLander]

// isDropped says Delete from store took rel. It takes dropMu only, so commit's write (under mu) can ask it.
func (l *bgLander) isDropped(rel string) bool {
	l.dropMu.Lock()
	defer l.dropMu.Unlock()
	return l.dropSet[rel]
}

func (l *bgLander) setDropped(rel string, on bool) {
	l.dropMu.Lock()
	defer l.dropMu.Unlock()
	if l.dropSet == nil {
		l.dropSet = map[string]bool{}
	}
	if on {
		l.dropSet[rel] = true
	} else {
		delete(l.dropSet, rel)
	}
}

// dropPending is Delete from store's deletion of one saved file that has not landed yet (NWP-20261218-14). Under mu, so
// no landing is in progress and none starts: when rel is still unlanded (not in the landed roster) and nothing is at its
// path, the lander is told never to land it, and its digest joins the landed roster. The next seal then reads it as
// landed and absent, and drops it as a deletion (the carry's roster arm), as it drops a landed file the user deleted.
// It never removes a file: a file an app writes at that path stays, and the next save keeps it (then skipped).
func (l *bgLander) dropPending(rel string) int {
	if l == nil {
		return deleteSkipped
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.stopped.Load() || l.ref == "" || loadLandedRoster(l.ref, l.dk)(rel) {
		return deleteSkipped
	}
	target, _ := landerTarget(l.dest, rel, l.unders)
	if _, err := os.Lstat(target); !errors.Is(err, fs.ErrNotExist) {
		return deleteSkipped
	}
	l.setDropped(rel, true)
	appendLandedRoster(l.ref, l.dk, rel)
	if !loadLandedRoster(l.ref, l.dk)(rel) {
		l.setDropped(rel, false) // no record: the lander lands it as before, and nothing was deleted
		return deleteFailed
	}
	if _, err := os.Lstat(target); !errors.Is(err, fs.ErrNotExist) {
		return deleteSkipped // an app wrote it meanwhile: the next save keeps that file
	}
	return deleteDone
}

// holdFirstPoll is how often a back-off wait looks at media.holdfirst (NWP-20261218-01). A seam for tests.
var holdFirstPoll = 2 * time.Second

func newBgLander(stateDir, dest string, unders map[string]string, m chunkManifest, prog *mediaServer) *bgLander {
	return &bgLander{done: make(chan struct{}), wake: make(chan struct{}), stateDir: stateDir, dest: dest, unders: unders, m: m, prog: prog}
}

// wire returns in with this lander's stop rule, progress and list on its seams.
func (l *bgLander) wire(in landerInput) landerInput {
	in.stop = l.stopped.Load
	in.sleep = l.sleep
	in.onPark = l.onPark
	in.commit = l.commit
	in.onStart = l.onStart
	in.onSettled = l.onSettled
	in.onWritten = l.onWritten
	in.onDamaged = l.onDamaged
	in.dropped = l.isDropped
	in.holdFirst = l.holdFirst
	in.onHeld = l.onHeld
	in.onAllHeld = l.onAllHeld
	return in
}

// commit runs one write under mu, and refuses it once Stop has run.
func (l *bgLander) commit(write func() error) error {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.stopped.Load() {
		return errLanderStopped
	}
	return write()
}

// sleep is the end of a pass that left rels pending: the list is flushed, then a back-off wait that Stop ends.
func (l *bgLander) sleep(d time.Duration) bool {
	l.unlessStopped(l.flushListLocked)
	t := time.NewTimer(d)
	defer t.Stop()
	poll := time.NewTicker(holdFirstPoll)
	defer poll.Stop()
	for {
		select {
		case <-l.wake:
			return false
		case <-t.C:
			return true
		case <-poll.C:
			if l.reqChanged() { // NWP-20261218-01: a new request starts the next pass now
				return true
			}
		}
	}
}

// holdFirst reads the request between files (landBackground) and keeps it for reqChanged.
func (l *bgLander) holdFirst() []string {
	req := readHoldFirst(l.stateDir)
	j := strings.Join(req, "\n")
	l.req.Store(&j)
	return req
}

// reqChanged is true when media.holdfirst names other packages than the run last read.
func (l *bgLander) reqChanged() bool {
	last := ""
	if p := l.req.Load(); p != nil {
		last = *p
	}
	return strings.Join(readHoldFirst(l.stateDir), "\n") != last
}

// onHeld publishes media.holdpending, or removes it for "" (NWP-20261218-01). A failed write keeps the old state, so
// the next call tries again; it never writes counts it did not compute.
func (l *bgLander) onHeld(body string) {
	l.unlessStopped(func() { l.writeHeldLocked(body) })
}

// writeHeldLocked writes body when it differs from what is there. Caller holds mu.
func (l *bgLander) writeHeldLocked(body string) {
	if body == l.heldBody || l.stateDir == "" {
		return
	}
	if writeHoldPending(l.stateDir, body) == nil {
		l.heldBody = body
	}
}

// Stop returns with no write in progress and none to come, and with the list flushed. A nil lander is a no-op.
func (l *bgLander) Stop() {
	if l == nil {
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.stopped.Swap(true) {
		return
	}
	close(l.wake)
	l.parked = false // no publish: after Stop the lander says nothing
	l.heldApps = 0
	l.heldPkgs = nil
	l.prog.dropHeldApps() // NWP-20270101-11: the names leave with the lander, not with the next publish
	l.flushListLocked()
	l.clearHeldLocked()
}

// clearHeldLocked removes media.holdpending (NWP-20261218-01): roamd reads no count from a lander that has ended.
// Caller holds mu.
func (l *bgLander) clearHeldLocked() {
	if l.stateDir != "" {
		_ = os.Remove(filepath.Join(l.stateDir, mediaHoldPendingFile))
	}
	l.heldBody = ""
}

// doneC is closed when the run has ended. A nil lander has none.
func (l *bgLander) doneC() <-chan struct{} {
	if l == nil {
		return nil
	}
	return l.done
}

// unlessStopped runs fn under mu, and not at all once Stop has run.
func (l *bgLander) unlessStopped(fn func()) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.stopped.Load() {
		return
	}
	fn()
}

func (l *bgLander) publishLocked() {
	l.prog.setRestoring(l.doneB, l.totalB, l.left, l.heldApps, l.heldPkgs)
}

// onAllHeld publishes the parked apps whose held files are all that is left, none when that is no longer so: their
// count on the RESTORE-HELD line, their names only in media.heldapps (NWP-20270101-11).
func (l *bgLander) onAllHeld(heldPackages []string) {
	l.unlessStopped(func() {
		l.heldPkgs = slices.Clone(heldPackages)
		l.heldApps = len(l.heldPkgs)
		l.publishLocked()
	})
}

func (l *bgLander) onStart(pending []string) {
	l.unlessStopped(func() {
		l.left = len(pending)
		for _, rel := range pending {
			l.totalB += l.m.Ess[rel].Size
		}
		l.publishLocked()
	})
}

// onPark is the end of a pass that sleeps: RESTORE-WAITING while it parked on transient fetch errors.
func (l *bgLander) onPark(parked bool) { l.unlessStopped(func() { l.setParkedLocked(parked) }) }

// setParkedLocked publishes a change of the parked state only. Caller holds mu.
func (l *bgLander) setParkedLocked(parked bool) {
	if l.parked == parked {
		return
	}
	l.parked = parked
	l.prog.setRestoreWaiting(parked)
}

func (l *bgLander) onSettled(rel string, landedHere bool) {
	l.unlessStopped(func() {
		if landedHere { // a landing is the next success: the lander is no longer parked
			l.setParkedLocked(false)
		}
		l.doneB += l.m.Ess[rel].Size
		l.left--
		l.publishLocked()
	})
}

// onWritten lists a landed path. commit calls it under mu, so it takes no lock. A rel in an app's hold is not listed
// (NWP-20261217-02): it is that app's private data, and the hand-back moves it, so no path to it is right for the scan.
func (l *bgLander) onWritten(rel string) {
	if strings.ContainsAny(rel, "\n\r") { // the list is one path per line
		return
	}
	if landerHeldRel(rel) {
		return
	}
	p := filepath.Join(l.dest, filepath.FromSlash(rel))
	l.wrote++
	l.list = append(l.list, p)
	if len(l.list) >= landerBatch {
		l.flushListLocked()
	}
}

func (l *bgLander) onDamaged(rel string) {
	l.unlessStopped(func() {
		l.left--
		l.prog.markBgDamaged(rel)
		l.publishLocked()
	})
}

// flushListLocked writes the held paths out. A failed write keeps them for the next flush.
func (l *bgLander) flushListLocked() {
	if appendMediaBgList(l.stateDir, l.list) == nil {
		l.list = nil
	}
}

// finish ends a run that was not stopped: the last pass's paths are flushed, and a run that a recovered panic ended
// leaves no RESTORING line behind.
func (l *bgLander) finish() {
	l.unlessStopped(func() {
		l.setParkedLocked(false)
		l.flushListLocked()
		l.clearHeldLocked()
		if l.left > 0 {
			l.left = 0
			l.heldApps = 0
			l.heldPkgs = nil
			l.publishLocked()
		}
		if l.wrote > 0 { // NWP-20261114-34: the Gallery learns of the landed files by a rescan
			bumpMediaLanded(l.stateDir, "background #media restore")
		}
	})
}

// appendMediaBgList adds paths to the list by temp file and rename in the same directory, 0600: a reader holds the old
// list or the new one, never a torn line. An absent list starts again from paths.
func appendMediaBgList(stateDir string, paths []string) error {
	if len(paths) == 0 {
		return nil
	}
	f := filepath.Join(stateDir, mediaBgListFile)
	old, err := os.ReadFile(f)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	tmp := f + ".tmp"
	if err := os.WriteFile(tmp, append(old, []byte(strings.Join(paths, "\n")+"\n")...), 0o600); err != nil {
		os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, f); err != nil {
		os.Remove(tmp)
		return err
	}
	return nil
}

// mediadServe is mediad's wait, and says whether a signal ended it. Mounts wait for a signal only: they serve after the
// lander is done. With no mounts mediad lives as long as the lander, and with neither there is nothing to wait for.
func mediadServe(sig <-chan os.Signal, haveMounts bool, landerDone <-chan struct{}) (signalled bool) {
	if haveMounts {
		<-sig
		return true
	}
	if landerDone == nil {
		return false
	}
	select {
	case <-sig:
		return true
	case <-landerDone:
		return false
	}
}

// startBgLander starts the lander on the head this session restored, or returns nil. It is that head, never the current
// one: S3's seal reads the landed roster against the restored head, and a lander on a newer head would record rels the
// seal does not expect. Which files land is still that head's; only a gone piece takes the current head's bytes of the
// same file, under the same name (in.current, NWP-20270107-32), so the seal's landed roster keeps its meaning. Each
// refusal logs one fixed word, so the log never says which profile had what.
func startBgLander(base, scope, pass, mediaDir, stateDir string, mounts []mediaMount) *bgLander {
	refuse := func(why string) *bgLander {
		dlog("mediad: background restore not started: %s (NWP-20261201-14)", why)
		return nil
	}
	if !mediaAfterGateOn() {
		return refuse("flag off")
	}
	if !isSharedMediaScope(scope) || stateDir == "" {
		return refuse("not eligible")
	}
	_ = os.Remove(filepath.Join(stateDir, mediaHoldPendingFile)) // NWP-20261218-01: an earlier mediad's, killed before its finish
	ref := profileRefV2(scope, pass)
	rh := loginRosterHead(ref)
	if rh == "" || rh == loginRosterNone {
		return refuse("no restored head")
	}
	if !aftergateActive(ref, rh) {
		return refuse("no split")
	}
	var key []byte
	var ok bool
	if err := recovered(func() { key, _, ok = bgResolveKey(base, scope, pass) }); err != nil || !ok {
		return refuse("store")
	}
	mh := rosterManifest(base, rh)
	m, load := classifyManifestLoad(base, key, mh) // NWP-20261119-33: a vault head names its manifest
	if load != mlOK {
		// NWP-20270107-20: the store has lost the list (another phone's release); the sign-in kept it. mh is cleared
		// because the lander records it present in the store, and a later save would then skip uploading that blob.
		if m, ok = loadRosterCopy(key, ref, rh); !ok {
			return refuse("manifest")
		}
		mh = ""
	}
	unders := make(map[string]string, len(mounts))
	for _, mt := range mounts {
		unders[mt.target] = mt.hidden
	}
	prog := mediaScopeServer.Load()
	if prog == nil {
		prog = &mediaServer{progPath: filepath.Join(stateDir, mediaProgressFile)}
	}
	l := newBgLander(stateDir, mediaDir, unders, m, prog)
	l.ref, l.dk = ref, key
	// all is the rule the restore recorded in the marker, never NOWHERE_MEDIA_AFTER_GATE_ALL (NWP-20261217-01).
	in := l.wire(landerInput{base: base, key: key, dk: key, ref: ref, dest: mediaDir, unders: unders,
		cacheDir: stateDir, manifest: mh, all: aftergateAll(ref)}) // NWP-20261217-25: roamd exports this same dir as the seal's NOWHERE_BLOBCACHE
	in.current = func() (chunkManifest, bool) {
		h, cm, ok := convergeRemoteHead(base, scope, pass)
		return cm, ok && h != ""
	}
	goSafe("media lander", func() {
		defer close(l.done)
		defer l.finish()
		bgT := mediaBgBegin() // NWP-20261205-08: a deferred end also runs after a recovered panic
		defer func() {
			l.mu.Lock()
			b := l.doneB
			l.mu.Unlock()
			mediaBgEnd(bgT, 0, b)
		}()
		landBackground(in, m)
	})
	mediaBgLander.Store(l)
	return l
}
