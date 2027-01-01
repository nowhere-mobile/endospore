package main

// NWP-20261129-08: THE LANDER (Q106, slice S4a): the background restore that places a #media head's user files after
// the gate, one file at a time from its span.
//
// It builds docs/media-after-gate.md §3 (one file at a time from its region), §4 (a file the app created wins), §5
// items 2 and its fail-direction table (the landed roster), §6's retry rule and §10 O4's order. The split it works
// from is bgSplit (S1); the seal reads what it records through loadLandedRoster (S3).
//
// mediad starts landBackground (S4b, media_lander_run.go), behind NOWHERE_MEDIA_AFTER_GATE. S5 (NWP-20261202-18)
// hands the landed paths to the media scan; mediad and roamd export the flag off until S7.
//
// ⚠ NEVER THROUGH AN OVERLAY. A folder mediad overlays lands in that overlay's hidden real directory. That directory
// sits under mediad's cache dir (`<cacheDir>/.under/<leaf>`, mediafs.go), outside the media root, so its write is
// guarded FROM THE HIDDEN DIRECTORY DOWN: root = dest would be refused by noLinkBelow as outside the root, and
// root = "" would skip the link guard.
//
// Its temps are `.nwsync-*` (writeMaterializedVia), which S3's walks skip (isMediaTempName).
//
// NWP-20261217-02: A PARKED APP'S FILE LANDS IN ITS HOLD. The 2026-11-22 decision moves all of shared storage after the
// gate, Android/data and Android/obb included (MGa, NOWHERE-2078). hold_ondemand (nowhere_roamd.sh) moves every kept
// app's Android/{data,obb}/<pkg> into the chooser's hold at sign-in, before the gate, so such a rel finds no package dir.
// landerHoldTarget lands it in the hold beside the rest of that app's data, and odrestore's hand-back returns it with
// the hold. A held result is never recorded in the landed roster: see landBackground.
//
// NWP-20261223-24: THE HELD WRITE MAKES THE FOLDERS ITS HOLD LACKS, beneath the hold's package dir only, and writes
// nothing into a hold once the app's canonical package dir exists. Until then a held rel whose folder the hold lacked
// took the canonical path, had no package dir there to own it, and was fetched at every pass and never written, so
// media.holdpending never reached 0 and roamd's hand-back, which makes that package dir only after the count is 0,
// waited with no end (seen on a phone 2026-12-23: 85 files, 27.5 MB). A rel with no package dir is no longer fetched.

import (
	"archive/tar"
	"bytes"
	"cmp"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

const (
	landerBatch   = 32               // media-bg.list paths held back before a write (bgLander.onWritten)
	landerWaitMin = 30 * time.Second // §6: the first wait, and the wait after a pass that landed anything
	landerWaitMax = 10 * time.Minute // §6: the cap
)

// errLanderStopped is a commit seam's refusal: the lander was stopped, so nothing was written and the rel stays pending.
var errLanderStopped = errors.New("media lander stopped")

// errLanderDropped is the commit seam's other refusal (NWP-20261218-14): Delete from store took the rel before it landed,
// so nothing was written, and the landed roster already records it.
var errLanderDropped = errors.New("media lander: deleted from the store")

// errLanderHandBack is the held write's refusal (NWP-20261223-24): the app's canonical package dir is there, so its
// hand-back has begun or the app made its own folder. Nothing was written into the hold and the rel stays pending: the
// next pass takes the canonical path.
var errLanderHandBack = errors.New("media lander: the app's own folder is here")

// renameat2 is a seam: a test returns EINVAL through it to force renameNoReplace's fallback.
var renameat2 = unix.Renameat2

// renameNoReplace moves tmp to target and never replaces what is there: an existing target returns an error matching
// os.ErrExist. A kernel or filesystem without the flag takes the link fallback, whose EEXIST is the same refusal.
func renameNoReplace(tmp, target string) error {
	err := renameat2(unix.AT_FDCWD, tmp, unix.AT_FDCWD, target, unix.RENAME_NOREPLACE)
	if !errors.Is(err, unix.EINVAL) && !errors.Is(err, unix.ENOSYS) {
		return err
	}
	if err := os.Link(tmp, target); err != nil {
		return err
	}
	_ = os.Remove(tmp) // writeMaterializedVia's deferred Remove tries once more
	return nil
}

// landerOrder is §10 O4's order: rels whose first component is DCIM or Pictures first, then the rest; inside each group
// newest first by essRegion.MT, ties by rel ascending. Pure: it never aliases rels.
func landerOrder(m chunkManifest, rels []string) []string {
	group := func(rel string) int {
		first, _, _ := strings.Cut(rel, "/")
		if first == "DCIM" || first == "Pictures" {
			return 0
		}
		return 1
	}
	out := slices.Clone(rels)
	slices.SortFunc(out, func(a, b string) int {
		return cmp.Or(cmp.Compare(group(a), group(b)),
			cmp.Compare(m.Ess[b].MT, m.Ess[a].MT),
			cmp.Compare(a, b))
	})
	return out
}

// landerBgSplit is the lander's split, a seam: media_lander_hold_test.go selects Android/data and Android/obb rels through
// it (NWP-20261217-02). Production takes bgSplitRule, with the rule the marker recorded (NWP-20261217-01).
var landerBgSplit = bgSplitRule

// landerTarget resolves where rel lands and the root its link guard starts from. An unders mountpoint covers rel when
// it equals or contains rel's directory, and the longest one wins: the target is that mapping's hidden directory plus
// the remainder, with the hidden directory as root. With none, the target is dest/rel with dest as root. The root is
// never "".
func landerTarget(dest, rel string, unders map[string]string) (target, root string) {
	target = filepath.Join(dest, filepath.FromSlash(rel))
	dir := filepath.Dir(target)
	best := ""
	for mp := range unders {
		covers := dir == mp || strings.HasPrefix(dir, mp+string(filepath.Separator))
		if covers && len(mp) > len(best) {
			best = mp
		}
	}
	if best == "" {
		return target, dest
	}
	hidden := unders[best]
	rest := strings.TrimPrefix(target, best+string(filepath.Separator))
	return filepath.Join(hidden, rest), hidden
}

// landerHoldTarget is where rel lands while hold_ondemand has parked its app (NWP-20261217-02). For rel
// Android/<kind>/<pkg>/<rest>, kind data or obb, pkg not the chooser and rest not empty, it is
// Android/<kind>/<chooserPkg>/<odHoldDirName>/<pkg>/<rest>, and ok only when both hold:
//
//   - dest/Android/<kind>/<pkg> does not exist (Lstat, ENOENT only): an app that is here, or a path in any other
//     state, takes the canonical path as today;
//   - the hold's package dir is a real directory (Lstat: a link is refused).
//
// NWP-20261223-24: the held rel's parent directory need not exist; the held write makes the folders the hold lacks
// (landBackground, writeMaterializedDirs). Until then it had to, and a rel without one could never land.
//
// Every other rel is not ok. It uses chooserPkg and odHoldDirName, the hold's one spelling.
func landerHoldTarget(dest, rel string) (heldRel string, ok bool) {
	parts := strings.SplitN(rel, "/", 4)
	if len(parts) != 4 || parts[0] != "Android" || (parts[1] != "data" && parts[1] != "obb") {
		return "", false
	}
	kind, pkg, rest := parts[1], parts[2], parts[3]
	if pkg == "" || pkg == "." || pkg == ".." || pkg == chooserPkg || rest == "" {
		return "", false
	}
	for _, seg := range strings.Split(rest, "/") {
		if seg == "" || seg == "." || seg == ".." {
			return "", false
		}
	}
	kindDir := filepath.Join(dest, "Android", kind)
	if _, err := os.Lstat(filepath.Join(kindDir, pkg)); !errors.Is(err, fs.ErrNotExist) {
		return "", false
	}
	if st, err := os.Lstat(filepath.Join(kindDir, chooserPkg, odHoldDirName, pkg)); err != nil || !st.Mode().IsDir() {
		return "", false
	}
	heldRel = "Android/" + kind + "/" + chooserPkg + "/" + odHoldDirName + "/" + pkg + "/" + rest
	return heldRel, true
}

// landerHeldRel is true for a rel inside the chooser's hold, Android/{data,obb}/<chooserPkg>/<odHoldDirName>/...:
// bgLander.onWritten lists no such path (NWP-20261217-02). It is an app's private data, not a media file.
func landerHeldRel(rel string) bool {
	for _, kind := range []string{"data", "obb"} {
		if strings.HasPrefix(rel, "Android/"+kind+"/"+chooserPkg+"/"+odHoldDirName+"/") {
			return true
		}
	}
	return false
}

// landerHeldPkg is the package of a rel landerHoldTarget resolved, Android/<kind>/<pkg>/...: only counted, never logged.
func landerHeldPkg(rel string) string {
	parts := strings.SplitN(rel, "/", 4)
	if len(parts) < 3 {
		return ""
	}
	return parts[2]
}

// landerHoldDirs are, for a rel landerHoldTarget resolved, its app's canonical package dir and the hold's package dir.
func landerHoldDirs(dest, rel string) (canon, hold string) {
	parts := strings.SplitN(rel, "/", 4) // Android/<kind>/<pkg>/<rest>: landerHoldTarget checked the shape
	kindDir := filepath.Join(dest, "Android", parts[1])
	return filepath.Join(kindDir, parts[2]), filepath.Join(kindDir, chooserPkg, odHoldDirName, parts[2])
}

// landerRelOK refuses a rel that could leave dest. It tests components: a file named IMG..1.jpg is real.
func landerRelOK(rel string) bool {
	return rel != "" && !strings.HasPrefix(rel, "/") && !slices.Contains(strings.Split(rel, "/"), "..")
}

// spanIsOneEntry is true when a span holds its first tar entry and then only zero bytes: that entry's padding and the
// end-of-archive blocks. oneTarEntry reads only the first entry, and a span that is not one entry counts as damaged.
// ⚠ IT TESTS THE BYTES, NOT A SECOND tar Next: Next's io.EOF also covers a meta header with nothing after it and
// anything after the end-of-archive blocks, and its error covers only some of the rest.
func spanIsOneEntry(frag []byte) bool {
	rd := bytes.NewReader(frag)
	tr := tar.NewReader(rd)
	if _, err := tr.Next(); err != nil {
		return false
	}
	if _, err := io.Copy(io.Discard, tr); err != nil {
		return false
	}
	return len(bytes.Trim(frag[len(frag)-rd.Len():], "\x00")) == 0
}

// landerFetchSpan is fetchEssSpan one chunk at a time (NWP-20261217-25): the same fragment and the same errors, and
// for each chunk its content-cache line (`<contentKey(m.Version, plaintext sha256)> <sealed hash>`) and its sealed
// hash. getChunk checks each blob's hash, so every hash returned was read from the store. The caller records them
// only after the whole span passed its checks.
func landerFetchSpan(base string, key []byte, m chunkManifest, r essRegion) (frag []byte, lines, sealed []string, err error) {
	if r.S < 0 || r.E > len(m.Chunks) || r.E <= r.S {
		return nil, nil, nil, fmt.Errorf("span [%d,%d) is not backed by the head's %d chunk(s)", r.S, r.E, len(m.Chunks))
	}
	var buf bytes.Buffer
	buf.Grow(int(r.Size) + 1024)
	for i := r.S; i < r.E; i++ {
		b, err := fetchEssSpan(base, key, m, essRegion{S: i, E: i + 1}, nil)
		if err != nil {
			return nil, nil, nil, err
		}
		ph := sha256.Sum256(b)
		lines = append(lines, contentKey(m.Version, hex.EncodeToString(ph[:]))+" "+m.Chunks[i])
		sealed = append(sealed, m.Chunks[i])
		buf.Write(b)
	}
	return buf.Bytes(), lines, sealed, nil
}

// landerPieceGone is true when a fetch failed because the store does not hold a piece of the file: getBlob's words, the
// caps' and S3's "blob not found" and the test store's "-> status 404" (NWP-20270107-32). It decides one thing only,
// whether the list stored now is asked. Never print the error: it holds a hash.
func landerPieceGone(err error) bool {
	if err == nil {
		return false
	}
	msg := err.Error()
	return strings.Contains(msg, "blob not found") || strings.Contains(msg, "-> status 404")
}

// landerNewerPieces is true when the list stored now holds a file under other pieces than the restored list m does. It
// compares the pieces, not the span: the same pieces sit at another place once the lists differ. A span cm does not
// back is false.
func landerNewerPieces(m chunkManifest, old essRegion, cm chunkManifest, now essRegion) bool {
	if now.S < 0 || now.E > len(cm.Chunks) || now.E <= now.S || old.S < 0 || old.E > len(m.Chunks) || old.E <= old.S {
		return false
	}
	return !slices.Equal(m.Chunks[old.S:old.E], cm.Chunks[now.S:now.E])
}

// landerRecordCache gives the seal what a restore gives it for a chunk it decrypts (NWP-20261217-25): the content-cache
// lines under dk's tag, and the sealed hashes as present in the blob cache. Without them the first seal after a boot
// re-seals every landed file and, finding no blob-cache entry (the split restore seeds only the pre-gate chunks),
// uploads it again. mediad's script exports no NOWHERE_BLOBCACHE, so both files are written by the explicit path under
// dir, as recordPresent writes the file another process reads. Best effort: a failed write costs only that upload.
// It logs nothing: a line holds a content hash.
func landerRecordCache(dir string, dk []byte, lines, sealed []string) {
	if dir == "" || len(lines) == 0 {
		return
	}
	present := make(map[string]bool, len(sealed))
	for _, h := range sealed {
		present[h] = true
	}
	recordPresent(blobCachePathIn(dir), present)
	// The name is contentCachePath's, under dir instead of NOWHERE_BLOBCACHE.
	p := filepath.Join(dir, "contentcache."+contentCacheTagFor(dk))
	contentCacheMu.Lock()
	defer contentCacheMu.Unlock()
	f, err := os.OpenFile(p, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	defer f.Close()
	_, _ = f.WriteString(strings.Join(lines, "\n") + "\n")
}

// landerInput is what one landBackground run works on. A nil seam takes its production behaviour.
type landerInput struct {
	base      string
	key       []byte                                                                      // the scope key fetchEssSpan unseals with
	dk        []byte                                                                      // keys the landed roster's digests
	ref       string                                                                      // names the landed roster
	dest      string                                                                      // the media root
	unders    map[string]string                                                           // absolute mountpoint -> hidden real directory
	stop      func() bool                                                                 // asked between files only
	sleep     func(time.Duration) bool                                                    // false: stop
	onPark    func(parked bool)                                                           // once per pass that sleeps, before it: true when it parked (NWP-20261207-11)
	fetch     func(base string, key []byte, m chunkManifest, r essRegion) ([]byte, error) // default fetchEssSpan
	onDamaged func(rel string)                                                            // once per corrupt rel
	onStart   func(pending []string)                                                      // once, before any fetch, also with an empty set
	onSettled func(rel string, landedHere bool)                                           // once per rel landed (true), present-skipped, copy-dropped or given up (false)
	onWritten func(rel string)                                                            // inside commit, after a write that landed rel
	onAllHeld func(pkgs []string)                                                         // NWP-20261218-03: every pending rel is held, of these parked apps, sorted (NWP-20270101-11); empty when not
	commit    func(write func() error) error                                              // wraps each write; errLanderStopped ends the run as a stop does
	cacheDir  string                                                                      // the seal's cache dir (roamd's NOWHERE_BLOBCACHE); "" records nothing
	manifest  string                                                                      // the head's manifest blob, loaded from the store; recorded present under cacheDir
	all       bool                                                                        // the split rule, from the marker (aftergateAll), never the env (NWP-20261217-01)
	dropped   func(rel string) bool                                                       // NWP-20261218-14: Delete from store took rel; nil: none
	holdFirst func() []string                                                             // NWP-20261218-01: media.holdfirst's names, asked between files only; nil: none
	onHeld    func(body string)                                                           // NWP-20261218-01: media.holdpending's text at each file and pass; nil: none
	current   func() (chunkManifest, bool)                                                // NWP-20270107-32: the list stored now, asked at most once a pass and only for a gone piece; false: no answer; nil: never asked
}

// landerCounts is one run's result. skipped holds a rel found present, a copy dropped because a file appeared
// in the fetch window, and a rel given up because its pieces are gone and the list stored now does not hold it.
// pending is what is still unresolved at return.
// held counts writes into an app's hold (NWP-20261217-02): such a rel stays pending, so it is in pending too.
// unplaced is how many rels the last whole pass left pending for a reason that is neither a failed fetch nor a held
// file (NWP-20261223-24): a link or a non-directory on the path, no package dir to own it, a refused or failed write.
// They are in pending too.
type landerCounts struct {
	landed, skipped, damaged, pending, held int
	bytes                                   int64
	unplaced                                int
}

// landBackground lands bgSplit(m)'s rels minus those the landed roster holds, in landerOrder, and returns when none
// are pending or on a stop.
//
//   - A rel the roster holds is never fetched or written: a landed file the user deleted stays deleted (§5).
//   - A link on the path leaves the rel pending, with no fetch and no digest. It is checked BEFORE the present test,
//     because Lstat follows an intermediate link: a file behind a planted link would record the digest of a file the
//     lander never placed, and the next seal would read the rel as landed and deleted, and drop it.
//   - A present target is skipped with no fetch and its digest recorded: an app's file wins (§4), and this is also the
//     kill between a rename and its roster write (§5).
//   - renameNoReplace closes the fetch window: a file that appeared meanwhile keeps its bytes, the copy is dropped, and
//     the digest is recorded.
//   - A corrupt span leaves the set for this run: onDamaged once, never retried this session. The rel stays in the head
//     and is carried. Any other error leaves the rel pending (§6).
//   - A rel the corrupt roster holds is never fetched (NWP-20261130-17): a restart of mediad inside the session reports
//     it again through onDamaged and fetches nothing. Its digest is written before that first onDamaged, so a death
//     between the two costs no fetch.
//   - Passes repeat over the pending rels. After a pass that landed anything the wait is 30 s; otherwise it doubles, to
//     a 10 min cap. A skip is not a landing.
//   - A pass that sleeps calls onPark first (NWP-20261207-11, §6): true when it PARKED, that is it landed none and at
//     least one fetch failed transiently. A pass whose only failures are link refusals, corrupt spans or write errors
//     does not park: none of them is the network.
//   - HELD FIRST (NWP-20261218-01, media_hold_first.go): before each file it asks holdFirst for roamd's request, and
//     takes the rels under Android/data/<pkg>/ and Android/obb/<pkg>/ of each listed package first, in the order
//     listed; each pass starts again in landerOrder. onHeld gets each package's count of rels whose file is not
//     present, in the hold or at the canonical path, before the first fetch, between files and before each wait. With
//     no request, the order is landerOrder's exactly.
//   - NOWHERE TO LAND (NWP-20261223-24): a rel whose target has no package dir to own it (appExtOwner,
//     errAppExtNotHere) is not fetched; materializeCarried asks first too. It stays pending and is not transient.
//   - A PIECE THAT IS GONE (NWP-20270107-32, landerPieceGone): the other phone's release freed it. The list stored now
//     (current) is asked, at most once a pass. It holds the rel under other pieces: those bytes land under the same
//     name, by the same checks. It does not hold the rel: the rel settles with no file and NO DIGEST, because a digest
//     would make the next save read the file as landed and deleted here. The same pieces, or no usable answer:
//     transient, as before. Which files land is still m's.
//
// A rel's digest is recorded after its rename (or its skip) and before the next fetch (NWP-20261130-17): a kill between
// the rename and the digest is the present-skip above, and a landing the user deletes during a later fetch stays
// deleted after a kill. Batching the digests lost that deletion: the restart found neither file nor digest.
//
// A rel whose app hold_ondemand parked lands in the hold (NWP-20261217-02, landerHoldTarget), and a held result is
// NEVER RECORDED in the landed roster and never settled. The hand-back (odrestore, nowhere_roamd.sh) copies the hold to
// the canonical dir and then removes the hold, and nothing serialises it with mediad: a write into the hold after its
// cp passed that directory and before its rm -rf is lost, and a digest for it would make the next seal drop the rel as
// a user deletion. The held write makes the folders the hold lacks beneath the hold's package dir, and under commit,
// after the fetch, refuses when the canonical package dir exists (errLanderHandBack): the hand-back makes that dir
// before it copies the hold. So a held landing, and a file found present at the held path, write no digest, call no
// onSettled and leave the rel pending, fetching nothing more while the held file is there. The rel settles only at its
// canonical path, once the hand-back made it: present there (the copy carried it) is the present-skip, absent (the
// race) is a normal landing. Until then the seal reads it as unlanded and carries it by span, beside the walked hold
// copy. So a parked app's rels keep the set, and its RESTORING count, non-empty until its hand-back.
//
// It logs counts only: a rel names a user's file, and a fetch or write error can name a path, so no error is logged
// here. NWP-20261223-24 adds one line, when the number of rels a whole pass could not put in place changes.
func landBackground(in landerInput, m chunkManifest) landerCounts {
	var spanLines, spanSealed []string // the last default fetch's content-cache lines and chunk hashes (landerFetchSpan)
	if in.fetch == nil {
		in.fetch = func(base string, key []byte, m chunkManifest, r essRegion) ([]byte, error) {
			frag, lines, sealed, err := landerFetchSpan(base, key, m, r)
			spanLines, spanSealed = lines, sealed
			return frag, err
		}
	}
	if in.stop == nil {
		in.stop = func() bool { return false }
	}
	if in.sleep == nil {
		in.sleep = func(d time.Duration) bool { time.Sleep(d); return true }
	}
	if in.onPark == nil {
		in.onPark = func(bool) {}
	}
	if in.onDamaged == nil {
		in.onDamaged = func(string) {}
	}
	if in.onStart == nil {
		in.onStart = func([]string) {}
	}
	if in.onSettled == nil {
		in.onSettled = func(string, bool) {}
	}
	if in.onWritten == nil {
		in.onWritten = func(string) {}
	}
	if in.onAllHeld == nil {
		in.onAllHeld = func([]string) {}
	}
	if in.commit == nil {
		in.commit = func(write func() error) error { return write() }
	}
	if in.dropped == nil {
		in.dropped = func(string) bool { return false }
	}
	if in.holdFirst == nil {
		in.holdFirst = func() []string { return nil }
	}
	if in.onHeld == nil {
		in.onHeld = func(string) {}
	}
	held := loadLandedRoster(in.ref, in.dk)
	wasCorrupt := loadCorruptRoster(in.ref, in.dk)
	bg, _ := landerBgSplit(m, in.all) // the rule the restore split with (NWP-20261217-01)
	var pending []string
	rank := map[string]int{} // NWP-20261218-01: landerOrder's place, so a held-first pass leaves the next pass in it
	for _, rel := range landerOrder(m, bg) {
		if !held(rel) {
			rank[rel] = len(pending)
			pending = append(pending, rel)
		}
	}
	in.onStart(pending)
	// NWP-20261218-01: the counts are over this run's unsettled rels at the start and never over the shrinking set: a
	// rel the corrupt roster holds or a damaged span leaves the set, and still counts while its file is absent.
	hf := newHoldFirstCounts(pending, m, in.dest, in.unders)
	var req []string
	honoured := map[string]bool{}
	early := 0
	// Every call hands the body on, an unchanged one too: onHeld's writer skips a body it has already published and
	// tries again a body whose write failed, so one failed write never holds a count past the next file or pass.
	heldCounts := func() { in.onHeld(hf.body(req)) }
	readReq := func() {
		req = in.holdFirst()
		for _, p := range req {
			honoured[p] = true
		}
		heldCounts()
	}
	readReq() // before any fetch, so a listed name with no rels reads <pkg> 0 0 at once
	// NWP-20261217-25: the head's manifest blob is in the store (this run loaded it from there), but the restore seeds
	// only its chunks, so the first seal re-posts an unchanged manifest. Record it present as the restore does a chunk.
	if in.cacheDir != "" && in.manifest != "" {
		recordPresent(blobCachePathIn(in.cacheDir), map[string]bool{in.manifest: true})
	}

	var c landerCounts
	record := func(rel string) { appendLandedRoster(in.ref, in.dk, rel) }
	damaged := func(rel string) {
		c.damaged++
		if !wasCorrupt(rel) {
			recordCorruptRoster(in.ref, in.dk, []string{rel})
		}
		in.onDamaged(rel)
	}
	wait := landerWaitMin
	// NWP-20261218-03: heldShown is the set onAllHeld last reported. unheld takes it back the moment a pass meets a rel
	// that is not held, so the chooser never reads "only held files are left" while a file is still on its way.
	// NWP-20270101-11: a set, not a count: two apps can trade places with the count unchanged.
	var heldShown []string
	unheld := func() {
		if len(heldShown) != 0 {
			heldShown = nil
			in.onAllHeld(nil)
		}
	}
	for len(pending) > 0 {
		before := c.landed
		transient := 0 // NWP-20261207-11: fetches this pass that failed and may succeed later
		stopped := false
		var next []string
		heldRels := 0                 // NWP-20261218-03: rels this pass left pending because their file is in the hold
		heldPkgs := map[string]bool{} // ... and their apps: a data and an obb rel of one app count once
		q := newHoldFirstQueue(pending)
		// NWP-20270107-32: the list stored now, for this pass. No answer is kept too: a pass asks once.
		var now chunkManifest
		asked, haveNow := false, false
		current := func() (chunkManifest, bool) {
			if !asked && in.current != nil {
				asked = true
				cm, ok := in.current()
				// A list with no per-file index does not say which files it holds.
				now, haveNow = cm, ok && (len(cm.Ess) > 0 || cm.EssIdx)
			}
			return now, haveNow
		}
		for q.left() > 0 {
			if in.stop() {
				next = append(next, q.rest()...)
				stopped = true
				break
			}
			readReq() // between files: the request is never read while a file is fetched or written
			rel, byPkg := q.take(req)
			if in.dropped(rel) { // NWP-20261218-14: deleted from the store before it landed; never fetched or written
				c.skipped++
				in.onSettled(rel, false)
				continue
			}
			if !landerRelOK(rel) || wasCorrupt(rel) {
				damaged(rel)
				continue
			}
			// The hold first, then landerTarget, so an overlay's hidden directory still wins through unders.
			at := rel
			heldRel, inHold := landerHoldTarget(in.dest, rel)
			if inHold {
				at = heldRel
			}
			target, root := landerTarget(in.dest, at, in.unders)
			if err := noLinkBelow(root, filepath.Dir(target)); err != nil {
				unheld()
				next = append(next, rel)
				continue
			}
			if _, err := os.Lstat(target); inHold && err == nil {
				heldRels++
				heldPkgs[landerHeldPkg(rel)] = true
				next = append(next, rel) // held: no fetch, no digest, no onSettled; it settles at its canonical path
				continue
			}
			if _, err := os.Lstat(target); err == nil {
				c.skipped++
				record(rel)
				in.onSettled(rel, false)
				continue
			}
			unheld() // a file still to fetch is not a held one
			// NWP-20261223-24: no package dir to own it. It was fetched at every pass, its content-cache lines appended
			// again, and then refused by the write.
			if _, _, _, _, err := appExtOwner(root, target); errors.Is(err, errAppExtNotHere) {
				next = append(next, rel) // nowhere to land: no fetch, no digest, no onSettled
				continue
			}
			spanLines, spanSealed = nil, nil
			frag, err := in.fetch(in.base, in.key, m, m.Ess[rel])
			if landerPieceGone(err) { // NWP-20270107-32
				if cm, ok := current(); ok {
					reg, has := cm.Ess[rel]
					if !has { // deleted there, or a large file now: given up, with no digest
						c.skipped++
						hf.letGo(rel)
						in.onSettled(rel, false)
						continue
					}
					if landerNewerPieces(m, m.Ess[rel], cm, reg) {
						spanLines, spanSealed = nil, nil
						frag, err = in.fetch(in.base, in.key, cm, reg)
					}
				}
			}
			if err != nil {
				if isCorruptErr(err) {
					damaged(rel)
				} else {
					transient++
					next = append(next, rel)
				}
				continue
			}
			hdr, data, err := oneTarEntry(frag)
			if err != nil || filepath.ToSlash(hdr.Name) != rel || !spanIsOneEntry(frag) {
				damaged(rel)
				continue
			}
			if inHold {
				// NWP-20261223-24: the write makes the folders the hold lacks beneath the hold's package dir and nothing
				// at or above it: a hold the hand-back removed fails the first Mkdir. Folders and file take appExtOwner's
				// owner for a hold path, the chooser's external dir; the hand-back's reown_ext_appdata (nowhere_roamd.sh,
				// odrestore) then gives them the app's owner, as every held file.
				canon, below := landerHoldDirs(in.dest, rel)
				err = in.commit(func() error {
					// The hand-back makes the canonical package dir BEFORE it copies the hold. Once it is there the copy
					// may have passed this file's folder, so nothing more goes into the hold. Asked here, after the
					// fetch, and not only by landerHoldTarget before it.
					if _, e := os.Lstat(canon); !errors.Is(e, fs.ErrNotExist) {
						return errLanderHandBack
					}
					if err := writeMaterializedDirs(target, root, hdr, data, renameNoReplace, below); err != nil {
						return err
					}
					in.onWritten(heldRel) // bgLander.onWritten lists no hold path (landerHeldRel)
					return nil
				})
				if errors.Is(err, errLanderStopped) {
					next = append(append(next, rel), q.rest()...)
					stopped = true
					break
				}
				if err == nil {
					c.held++
					heldRels++
					heldPkgs[landerHeldPkg(rel)] = true
					if byPkg {
						early++
					}
				}
				next = append(next, rel) // held, refused or failed: no digest, no onSettled
				continue
			}
			landerRecordCache(in.cacheDir, in.dk, spanLines, spanSealed) // only now: the span passed every check
			err = in.commit(func() error {
				// NWP-20261218-14: under commit's lock, so a Delete from store that took rel during the fetch wins.
				if in.dropped(rel) {
					return errLanderDropped
				}
				// NWP-20261217-25: the rename moves the parent's mtime, and the seal writes directory mtimes into
				// the tar headers, so put it back as healFile does: the landed directory then matches the head.
				dir := filepath.Dir(target)
				var parentMt time.Time
				if fi, e := os.Stat(dir); e == nil {
					parentMt = fi.ModTime()
				}
				err := writeMaterializedVia(target, root, hdr, data, renameNoReplace)
				if err == nil && !parentMt.IsZero() {
					_ = os.Chtimes(dir, parentMt, parentMt) // best effort: a failure costs a re-upload, never data
				}
				if err == nil {
					in.onWritten(rel)
				}
				return err
			})
			if errors.Is(err, errLanderStopped) {
				next = append(append(next, rel), q.rest()...)
				stopped = true
				break
			}
			if errors.Is(err, errLanderDropped) {
				c.skipped++
				in.onSettled(rel, false)
				continue
			}
			if errors.Is(err, os.ErrExist) {
				c.skipped++
				record(rel)
				in.onSettled(rel, false)
				continue
			}
			if err != nil {
				next = append(next, rel)
				continue
			}
			c.landed++
			c.bytes += int64(len(data))
			if byPkg {
				early++
			}
			record(rel)
			in.onSettled(rel, true)
		}
		// A held-first pass took rels out of order: the next pass starts again in landerOrder. Without a request next
		// is already in that order.
		slices.SortStableFunc(next, func(a, b string) int { return cmp.Compare(rank[a], rank[b]) })
		pending = next
		// NWP-20261223-24: what a whole pass left is a fetch that failed and may succeed later, a file in its hold, or
		// a file it could not put in place. The last is logged as a count when it changes, never a rel or a package.
		if !stopped {
			if n := len(next) - transient - heldRels; n != c.unplaced {
				c.unplaced = n
				fmt.Printf("media lander: %d file(s) not put in place this pass (NWP-20261223-24)\n", n)
			}
		}
		if stopped || len(pending) == 0 {
			break
		}
		// NWP-20261218-03: only when every rel left is held is the user's own restore done; the count is of apps.
		// NWP-20270101-11: the apps go on as a sorted list. A segment validPkgName refuses stays in it, so the count is
		// as before; the server lists only valid names (writeHeldAppsLocked).
		var heldPackages []string
		if heldRels == len(pending) {
			heldPackages = slices.Sorted(maps.Keys(heldPkgs))
		}
		if !slices.Equal(heldPackages, heldShown) {
			heldShown = heldPackages
			in.onAllHeld(heldPackages)
		}
		heldCounts() // the last file of the pass may have landed one: publish before the wait
		if c.landed > before {
			wait = landerWaitMin
		}
		in.onPark(c.landed == before && transient > 0)
		if !in.sleep(wait) {
			break
		}
		wait = min(wait*2, landerWaitMax)
	}
	c.pending = len(pending)
	heldNote := ""
	if c.held > 0 { // NWP-20261217-02: a count, never a rel or a package
		heldNote = fmt.Sprintf(", held %d", c.held)
	}
	fmt.Printf("media lander: landed %d file(s), %d bytes; %d skipped, %d pending, %d damaged%s (NWP-20261129-08)\n",
		c.landed, c.bytes, c.skipped, c.pending, c.damaged, heldNote)
	if len(honoured) > 0 { // NWP-20261218-01: counts only, never a package or a rel
		fmt.Printf("media lander: held-first %d pkg(s), %d rel(s) landed early (NWP-20261218-01)\n", len(honoured), early)
	}
	return c
}
