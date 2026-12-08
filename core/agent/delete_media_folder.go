package main

import (
	"archive/tar"
	"bufio"
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// DELETE-MEDIA-FOLDER (NWP-20261218-14, h51 #4, docs/product-decisions.md 2026-11-01): "Delete from store" on one
// folder row of the Storage screen. Two modes, one verb:
//
//	DELETE-MEDIA-FOLDER\nquery\n<folder>\n         -> OK <token> <count>\n then <count> lines "<path-hex> <bytes> <parked> <unsaved>"
//	DELETE-MEDIA-FOLDER\napply\n<folder>\n<token>\n -> OK <deleted> <skipped> <failed>
//
// The folder "" is the row of the files outside every folder (rels with no '/'); a named folder must pass
// validMediaFolder and matches the first component exactly, never as a prefix. Error replies are one fixed token:
// NONE, LOCAL, ERR-MODE, ERR-FOLDER, ERR-HEAD, ERR-LIMIT, ERR-PLAN, ERR-WORKER.
//
// WHAT IS DELETED. A candidate is a #media head file in the folder, never under Android/. Never eligible: parked app
// data (a .nowhere-odhold component) and anything changed since the last save. The two kinds of saved file:
//   - an on-demand stub (Deferred): unchanged exactly while it has no tombstone. mediad tombstones a stub the moment
//     anything replaces or removes it (an app's unlink, a write-back, a create over it, the late heal's landing).
//   - a restored file (Ess): unchanged only when its CONTENT is proven to be the saved content (RF-007). The local file
//     must be a regular file with the saved size and the saved modification time, and the bytes it seals to now must
//     be exactly the saved chunks of its region: the tar entry the seal writes for it (writeTarEntrySummed's header
//     rule), split by cdcSplit, each chunk packed and sealed with the #media key as the seal does, and its SHA-256 the
//     saved chunk hash (deleteSealsToSaved). Equal size and time alone prove nothing: an app can write same-length
//     bytes and set the time back. A saved time of 0, no key, or any mismatch counts as changed.
//   - a saved file the after-gate restore has not landed yet (pending): only in the store, and unchanged while nothing
//     is at its path. The session's evidence is the seal's own: unlandedBackground over the head this session restored
//     and its landed roster (deleteMediaPendingOf). A restored file that is not on the phone and is not pending was
//     removed since the save, so it counts as changed (the next save records that removal by itself).
//
// HOW IT IS DELETED. Not by this daemon: it runs in u:r:nowhere:s0, which may only read the media tree. apply checks
// the token, then hands the confirmed set to mediad (u:r:su:s0, endospore_mediad on Endospore, which may write the
// media tree and owns the overlay) through two files in $NOWHERE_STATE (nowhere_data_file, which both domains may
// create and write): it writes media-delete.req and waits for media-delete.res (deleteMediaWork, below). mediad takes
// its landing lock (landMu, which the late heal and an overlay stub Unlink also take) for each file and checks it again:
//   - a stub is TOMBSTONED in mediad's own server (markDeleted: the RAM map and .deleted, the record an app's or the
//     Files app's unlink makes), and only when no real file is at its name. A tombstone never removes a file, so a
//     write that lands at the same moment stays on disk and the next save keeps it; mediad then counts it skipped.
//   - a pending file is taken from the lander (bgLander.dropPending): under the lander's lock, while nothing is at its
//     path, the lander is told never to land it and its digest joins the landed roster. The next seal then reads it
//     as landed and absent, and drops it (the carry's roster arm). It never removes a file.
//   - the restored files of one request are all renamed aside (no replace) first, so no process can open one by its
//     name any more. Then each one is opened by mediad and unlinked only under a write lease on that descriptor. The
//     kernel refuses that lease while any other open of the file exists, in any process: a descriptor, a mapping, a
//     FUSE passthrough backing file, a writer that opened it before the delete. It breaks the lease the moment another
//     open starts, and mediad reads the lease again just before the unlink. Only a file still the same inode, with
//     the saved size and time, under an unbroken lease, whose content mediad proves again under that lease (deleteSealsToSaved,
//     read through the leased descriptor, so no writer can change it while it is read), is unlinked; every other file
//     goes back to its name and counts skipped. mediad resolves the #media key itself; without it nothing restored is
//     deleted. So no write can reach a file between the last check and its unlink. The lease needs no new sepolicy:
//     mediad takes it under the file owner's fsuid (capability setuid) with the lock permission it already holds. The
//     next #media seal records an unlinked file deleted ("N deleted-here").
//
// The token is a SHA-256 over the session user, the folder and every eligible file (kind, rel, sizes, saved time and a
// restored file's saved chunk hashes),
// so apply deletes exactly the set the user confirmed: a plan that changed in between (a new save, a file touched)
// answers ERR-PLAN and deletes nothing. mediad not running, or not answering in time, answers ERR-WORKER.
//
// THE REQUEST IS BOUND TO ITS SESSION (RF-008). The state directory outlives a session, and a daemon interrupted after
// it published a request can leave that request behind. Its header therefore carries the session tag
// (deleteMediaSessionTag: a digest of the profile's #media store ref and the session user), and mediad, which computes
// the tag of the session it serves when it starts, takes only a request with its own tag: any other request is
// removed unread and unanswered, so a later sign-in's files are never deleted by an earlier session's confirmation.
// mediad also removes every request and result file a previous mediad or daemon left when its worker starts, and the
// reap removes them with the session caches (isSessionCache).
//
// No log line holds a folder or file name: this daemon logs counts and the reply token, mediad one line of counts, and
// mediad's delete path calls none of the overlay's per-file dlog lines. The request file names the files; it lives in
// the RAM state directory and is removed as soon as it is read.

// deleteMediaManifestOf is the store-reading seam (the pattern of freeMediaManifestOf).
var deleteMediaManifestOf = func(base, profile, pass string, se []byte) (chunkManifest, bool) {
	return scopeManifest(base, profile+"#media", pass, se)
}

// deleteMediaKeyOf is the #media scope's data key, the key its chunks are sealed with (a seam). nil when it cannot be
// read: then no restored file is provably unchanged, so none is eligible.
var deleteMediaKeyOf = func(base, profile, pass string, se []byte) []byte {
	var key []byte
	var ok bool
	if recovered(func() { key, _, _, ok = resolveKeyHeadSE(base, profile+"#media", pass, se) }) != nil || !ok {
		return nil
	}
	return key
}

// deleteMediaRoot is the device root the verb resolves /data under; tests point it at a temp dir.
var deleteMediaRoot = "/"

// deleteMediaWait bounds how long apply waits for mediad, once for mediad to take the request and once more for its
// result after it took it.
var deleteMediaWait = 30 * time.Second

// deleteMediaBeforeFinal is a test seam: mediad calls it just before the final action on one file, with its path: the
// tombstone of a stub (its real path), the last lease check of a restored file (its aside path, under the lease).
// Never set in production.
var deleteMediaBeforeFinal func(kind byte, real string)

// deleteMediaMaxCandidates bounds one plan: a bigger folder answers ERR-LIMIT before anything is deleted.
const deleteMediaMaxCandidates = 4096

const (
	deleteMediaReqFile = "media-delete.req" // the login daemon -> mediad, in $NOWHERE_STATE
	deleteMediaResFile = "media-delete.res" // mediad -> the login daemon
	deleteMediaReqHead = "nowhere-delete-media-v3"
	deleteKindStub     = 's' // an on-demand stub (Deferred)
	deleteKindLocal    = 'l' // a restored file (Ess)
	deleteKindPending  = 'p' // a saved file the after-gate restore has not landed yet (Ess, only in the store)
)

// deleteMediaSessionTag binds a request to one session (RF-008): a digest of the profile's #media store ref (Argon2
// derived, never the passphrase itself) and the session user. The login daemon and mediad compute it alone from what
// each holds for the session, so a request another session published never carries the tag of the session mediad
// serves. Every sign-in mints a new user, so even the same profile's next session has another tag.
func deleteMediaSessionTag(profile, pass, uid string) string {
	h := sha256.New()
	fmt.Fprintf(h, "nowhere-delete-media-session\x00%s\x00%s", profileRefV2(profile+"#media", pass), uid)
	return hex.EncodeToString(h.Sum(nil))
}

// deleteMediaWorkerWanted says mediad runs Delete from store's worker: it serves the #media scope (args[5] is the media
// root) and has the state directory the request travels through.
func deleteMediaWorkerWanted(args []string, stateDir string) bool {
	return len(args) >= 7 && stateDir != ""
}

// deleteMediaPendingOf is the session's after-gate evidence (a seam): the saved #media files the restore left to the
// lander and the lander has not landed, as the seal computes them (unlandedBackground over the head this session
// restored, its landed roster and the marker's rule). nil when no split is active or the evidence cannot be read: every
// absent restored file then counts as changed, so nothing is deleted on a guess.
var deleteMediaPendingOf = func(base, profile, pass string, se []byte) map[string]bool {
	scope := profile + "#media"
	ref := profileRefV2(scope, pass)
	rh := loginRosterHead(ref)
	if rh == "" || rh == loginRosterNone || !aftergateActive(ref, rh) {
		return nil
	}
	var key []byte
	var ok bool
	if recovered(func() { key, _, _, ok = resolveKeyHeadSE(base, scope, pass, se) }) != nil || !ok {
		return nil
	}
	var m chunkManifest
	var load manifestLoad
	if recovered(func() { m, load = classifyManifestLoad(base, key, rosterManifest(base, rh)) }) != nil || load != mlOK {
		return nil
	}
	return unlandedBackground(m, loadLandedRoster(ref, key), aftergateAll(ref))
}

// deleteMediaMu serializes apply calls, so two taps cannot hand mediad one plan twice.
var deleteMediaMu sync.Mutex

// deleteCandidate is one #media head file of a folder, as the query lists it.
type deleteCandidate struct {
	Rel     string
	Kind    byte     // deleteKindStub, deleteKindLocal or deleteKindPending
	Bytes   int64    // the saved store bytes (the folder row's store figure counts the same)
	Size    int64    // the saved plaintext size, which the file must still have at apply
	MT      int64    // a restored file's saved modification time (essRegion.MT); 0 for a stub
	Chunks  []string // a restored file's saved chunk hashes (its Ess region), which its content must seal to
	Parked  bool
	Unsaved bool // changed since the last save, or not provably unchanged
}

func (c deleteCandidate) eligible() bool { return !c.Parked && !c.Unsaved }

// inDeleteFolder says rel belongs to the folder row: "" is the files outside every folder, else an exact first
// component. Android/ is the app rows' and never a folder's.
func inDeleteFolder(rel, folder string) bool {
	return isMediaFolderRel(rel) && mediaFolderOf(rel) == folder && !strings.HasSuffix(rel, "/")
}

// isParkedRel says rel is, or is under, an on-demand hold (data parked waiting for its app's install).
func isParkedRel(rel string) bool {
	for _, c := range strings.Split(rel, "/") {
		if c == odHoldDirName {
			return true
		}
	}
	return false
}

// safeDeleteRel refuses a rel that could leave the media root: absolute, empty components, "." or "..", a newline.
func safeDeleteRel(rel string) bool {
	if rel == "" || strings.HasPrefix(rel, "/") || strings.ContainsAny(rel, "\x00\n") {
		return false
	}
	for _, c := range strings.Split(rel, "/") {
		if c == "" || c == "." || c == ".." {
			return false
		}
	}
	return true
}

func deleteMediaExtCache(uid string) string {
	return filepath.Join(deleteMediaRoot, "data", "user", uid, chooserPkg, "files", ".nowhere-media-ext")
}

// essMTimeEqual says a local file's modification time is the saved one. The seal stamps UnixNano; a seconds value
// (below mtimeSecondsCeiling) compares in seconds. 0 is "unknown" and never equal.
func essMTimeEqual(saved int64, mt time.Time) bool {
	if saved <= 0 {
		return false
	}
	if saved < mtimeSecondsCeiling {
		return mt.Unix() == saved
	}
	return mt.UnixNano() == saved
}

// localUnchanged says the file at p is a regular file with the saved size and modification time.
func localUnchanged(fi os.FileInfo, size, mt int64) bool {
	return fi != nil && fi.Mode().IsRegular() && fi.Size() == size && essMTimeEqual(mt, fi.ModTime())
}

// deleteSealsToSaved says the content r yields is exactly the saved content of a restored file (RF-007): the tar entry
// the seal writes for it (writeTarEntrySummed: tar.FileInfoHeader of info, Name rel, normalized ownership, the size
// bytes of r, zero padding to the block), split by cdcSplit, and each chunk packed by the manifest version (zstd from
// version 2, the h54 #2 pad from version 3) and sealed with key as sealChunk does, hashes to want, in order and in
// number. info must describe the file r reads. Any error, a short read, no key or no want is false.
func deleteSealsToSaved(r io.Reader, info os.FileInfo, rel string, key []byte, version int, want []string) (same bool) {
	if len(key) == 0 || len(want) == 0 || info == nil || !info.Mode().IsRegular() {
		return false
	}
	hdr, err := tar.FileInfoHeader(info, "")
	if err != nil {
		return false
	}
	hdr.Name = rel
	normalizeTarOwnership(hdr)
	var hb bytes.Buffer
	if tar.NewWriter(&hb).WriteHeader(hdr) != nil {
		return false
	}
	// A short read makes the stream shorter than the saved entry, so its chunks cannot hash to want.
	pad := (512 - hdr.Size%512) % 512
	stream := io.MultiReader(&hb, io.LimitReader(r, hdr.Size), bytes.NewReader(make([]byte, pad)))
	i, match := 0, true
	if recovered(func() {
		cdcSplit(stream, func(c []byte) {
			if !match || i >= len(want) {
				match = false
				return
			}
			p := packChunk(c, version >= 2)
			if version >= chunkVersionPadded {
				p = padChunkPayload(p, chunkPadStep)
			}
			h := sha256.Sum256(seal(key, p))
			if hex.EncodeToString(h[:]) != want[i] {
				match = false
			}
			i++
		})
	}) != nil {
		return false
	}
	return match && i == len(want)
}

// deleteFdReader reads a descriptor mediad holds, without closing it.
type deleteFdReader int

func (d deleteFdReader) Read(p []byte) (int, error) {
	for {
		n, err := unix.Read(int(d), p)
		if err == unix.EINTR {
			continue
		}
		if err != nil {
			return 0, err
		}
		if n == 0 && len(p) > 0 {
			return 0, io.EOF
		}
		return n, nil
	}
}

// essChunksOf is the saved chunk hashes of region r, or nil when m does not back it.
func essChunksOf(m chunkManifest, r essRegion) []string {
	if r.S < 0 || r.E > len(m.Chunks) || r.E <= r.S {
		return nil
	}
	return append([]string(nil), m.Chunks[r.S:r.E]...)
}

// localContentSaved opens the restored file at p, which fi described, and proves its content is the saved content
// (deleteSealsToSaved). False when it is no longer that file or anything fails.
func localContentSaved(p string, fi os.FileInfo, rel string, key []byte, version int, want []string) bool {
	if len(key) == 0 || len(want) == 0 {
		return false
	}
	f, err := os.OpenFile(p, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return false
	}
	defer f.Close()
	now, err := f.Stat()
	if err != nil || !os.SameFile(now, fi) || !now.Mode().IsRegular() || now.Mode() != fi.Mode() || now.Size() != fi.Size() ||
		!now.ModTime().Equal(fi.ModTime()) {
		return false
	}
	return deleteSealsToSaved(f, now, rel, key, version, want)
}

// deleteFolderCandidates lists folder's files in m, sorted by rel, each marked parked and unsaved by the rules in the
// file comment; tomb is mediad's tombstone set, pending the saved files not landed yet (deleteMediaPendingOf) and
// mediaUser the session's media root (/data/media/<uid>), which a restored file is looked up under, and keyOf reads the
// #media key a restored file's content is proven with (nil: none is provable); it is called at most once, and only for
// a restored file on the phone. A rel that fails safeDeleteRel is never listed.
func deleteFolderCandidates(m chunkManifest, folder string, tomb, pending map[string]bool, mediaUser string, keyOf func() []byte) []deleteCandidate {
	var out []deleteCandidate
	var key []byte
	keyRead := false
	theKey := func() []byte {
		if !keyRead && keyOf != nil {
			key, keyRead = keyOf(), true
		}
		return key
	}
	for rel, d := range m.Deferred {
		if !inDeleteFolder(rel, folder) || !safeDeleteRel(rel) {
			continue
		}
		var b int64
		for _, z := range d.Sz {
			b += z
		}
		out = append(out, deleteCandidate{Rel: rel, Kind: deleteKindStub, Bytes: b, Size: d.Size,
			Parked: isParkedRel(rel), Unsaved: tomb[rel]})
	}
	for rel, r := range m.Ess {
		if _, dup := m.Deferred[rel]; dup || !inDeleteFolder(rel, folder) || !safeDeleteRel(rel) {
			continue
		}
		var b int64
		if r.S >= 0 && r.E <= len(m.Sizes) && r.S <= r.E {
			for _, z := range m.Sizes[r.S:r.E] {
				b += z
			}
		}
		lp := filepath.Join(mediaUser, filepath.FromSlash(rel))
		fi, err := os.Lstat(lp)
		if errors.Is(err, fs.ErrNotExist) && pending[rel] {
			// Only in the store, not landed yet: unchanged while nothing is at its path (the file comment).
			out = append(out, deleteCandidate{Rel: rel, Kind: deleteKindPending, Bytes: b, Size: r.Size, MT: r.MT,
				Parked: isParkedRel(rel)})
			continue
		}
		if err != nil {
			fi = nil // not on the phone and not pending: removed since the save (the file comment)
		}
		chunks := essChunksOf(m, r)
		saved := localUnchanged(fi, r.Size, r.MT) && localContentSaved(lp, fi, rel, theKey(), m.Version, chunks)
		out = append(out, deleteCandidate{Rel: rel, Kind: deleteKindLocal, Bytes: b, Size: r.Size, MT: r.MT,
			Chunks: chunks, Parked: isParkedRel(rel), Unsaved: !saved})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Rel < out[j].Rel })
	return out
}

// deletePlanToken binds uid, folder and the eligible set (kind, rel, sizes, saved time and chunks) into one hex digest.
func deletePlanToken(uid, folder string, cs []deleteCandidate) string {
	h := sha256.New()
	fmt.Fprintf(h, "nowhere-delete-media-folder\x00%s\x00%s\x00", uid, folder)
	for _, c := range cs {
		if c.eligible() {
			fmt.Fprintf(h, "%c\x00%s\x00%d\x00%d\x00%d\x00%s\x00", c.Kind, c.Rel, c.Bytes, c.Size, c.MT, strings.Join(c.Chunks, ","))
		}
	}
	return hex.EncodeToString(h.Sum(nil))
}

// handleDeleteMediaFolder backs DELETE-MEDIA-FOLDER (see the file comment).
func handleDeleteMediaFolder(conn net.Conn, r *bufio.Reader, dest string) {
	nm, ps, uid := readRoamSession(dest)
	if nm == "" || uid == "" {
		fmt.Fprint(conn, "NONE\n")
		return
	}
	if isLocalSession(dest) {
		fmt.Fprint(conn, "LOCAL\n")
		return
	}
	conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	readLine := func() string {
		l, _ := r.ReadString('\n')
		return strings.TrimRight(l, "\r\n")
	}
	mode := readLine()
	folder := readLine()
	token := ""
	if mode == "apply" {
		token = readLine()
	}
	n, del, skip, fail, tok := 0, 0, 0, 0, ""
	defer func() {
		fmt.Fprintf(os.Stderr, "[agent] delete-media-folder: %s, %d candidate(s), %d deleted, %d skipped, %d failed, reply %s\n",
			mode, n, del, skip, fail, tok)
	}()
	refuse := func(t string) { tok = t; fmt.Fprintf(conn, "%s\n", t) }
	if mode != "query" && mode != "apply" {
		mode = "bad-mode"
		refuse("ERR-MODE")
		return
	}
	if folder != "" && !validMediaFolder(folder) {
		refuse("ERR-FOLDER")
		return
	}
	loadFido2HmacEnv(dest) // a 2FA head opens via the enrolled key's cached hmac, as FREE-MEDIA-FOLDER
	m, ok := deleteMediaManifestOf("s3", nm, ps, seFromSession(dest))
	if !ok {
		refuse("ERR-HEAD")
		return
	}
	mediaUser := filepath.Join(deleteMediaRoot, "data", "media", uid)
	pending := deleteMediaPendingOf("s3", nm, ps, seFromSession(dest))
	keyOf := func() []byte { return deleteMediaKeyOf("s3", nm, ps, seFromSession(dest)) }
	cs := deleteFolderCandidates(m, folder, loadTombstones(deleteMediaExtCache(uid)), pending, mediaUser, keyOf)
	n = len(cs)
	if n > deleteMediaMaxCandidates {
		refuse("ERR-LIMIT")
		return
	}
	want := deletePlanToken(uid, folder, cs)
	if mode == "query" {
		tok = "OK"
		var sb strings.Builder
		fmt.Fprintf(&sb, "OK %s %d\n", want, n)
		for _, c := range cs {
			fmt.Fprintf(&sb, "%s %d %d %d\n", hex.EncodeToString([]byte(c.Rel)), c.Bytes, b01(c.Parked), b01(c.Unsaved))
		}
		fmt.Fprint(conn, sb.String())
		return
	}
	deleteMediaMu.Lock()
	defer deleteMediaMu.Unlock()
	if token != want {
		refuse("ERR-PLAN")
		return
	}
	eligible := 0
	for _, c := range cs {
		if c.eligible() {
			eligible++
		}
	}
	if eligible == 0 { // nothing to hand to mediad: an empty plan deletes nothing and needs no worker
		tok = "OK"
		fmt.Fprint(conn, "OK 0 0 0\n")
		return
	}
	var ok2 bool
	session := deleteMediaSessionTag(nm, ps, uid)
	del, skip, fail, ok2 = deleteMediaHandOff(os.Getenv("NOWHERE_STATE"), want, session, m.Version, cs)
	if !ok2 {
		refuse("ERR-WORKER")
		return
	}
	tok = "OK"
	fmt.Fprintf(conn, "OK %d %d %d\n", del, skip, fail)
}

// deleteMediaHandOff writes the eligible set of cs to mediad's request file and waits for its counts. ok is false when
// mediad did not answer: a request it never took is removed again, so it can never run later unconfirmed. session is
// the session tag (deleteMediaSessionTag), which mediad requires; version is the head's manifest version, which mediad
// seals by when it proves a restored file's content again.
func deleteMediaHandOff(stateDir, id, session string, version int, cs []deleteCandidate) (del, skip, fail int, ok bool) {
	if stateDir == "" {
		return 0, 0, 0, false
	}
	req, res := filepath.Join(stateDir, deleteMediaReqFile), filepath.Join(stateDir, deleteMediaResFile)
	os.Remove(res)
	var sb strings.Builder
	fmt.Fprintf(&sb, "%s %s %d %s\n", deleteMediaReqHead, id, version, session)
	for _, c := range cs {
		if !c.eligible() {
			continue
		}
		fmt.Fprintf(&sb, "%c %s %d %d", c.Kind, hex.EncodeToString([]byte(c.Rel)), c.Size, c.MT)
		if c.Kind == deleteKindLocal {
			fmt.Fprintf(&sb, " %s", strings.Join(c.Chunks, ","))
		}
		sb.WriteString("\n")
	}
	tmp := req + ".tmp"
	if err := os.WriteFile(tmp, []byte(sb.String()), 0o600); err != nil {
		os.Remove(tmp)
		return 0, 0, 0, false
	}
	if err := os.Rename(tmp, req); err != nil {
		os.Remove(tmp)
		return 0, 0, 0, false
	}
	wait := func() bool {
		for end := time.Now().Add(deleteMediaWait); time.Now().Before(end); time.Sleep(50 * time.Millisecond) {
			if b, err := os.ReadFile(res); err == nil {
				f := strings.Fields(string(b))
				if len(f) == 4 && f[0] == id {
					d, e1 := strconv.Atoi(f[1])
					s, e2 := strconv.Atoi(f[2])
					x, e3 := strconv.Atoi(f[3])
					if e1 == nil && e2 == nil && e3 == nil && d >= 0 && s >= 0 && x >= 0 {
						del, skip, fail, ok = d, s, x, true
						os.Remove(res)
						return true
					}
				}
			}
		}
		return false
	}
	if wait() {
		return
	}
	if err := os.Remove(req); err == nil || !os.IsNotExist(err) {
		return 0, 0, 0, false // mediad never took it (or it cannot be told): nothing was deleted
	}
	wait() // mediad took it: its result is on the way
	return
}

// deleteMediaPollEvery is how often mediad looks for a request.
const deleteMediaPollEvery = 500 * time.Millisecond

// deleteMediaStaleFiles are the request and result files of Delete from store in the state directory, their .tmp and
// .taken forms included. A mediad or a daemon that stopped mid-request leaves them; they name files (hex rels).
var deleteMediaStaleFiles = []string{deleteMediaReqFile, deleteMediaReqFile + ".tmp", deleteMediaReqFile + ".taken",
	deleteMediaResFile, deleteMediaResFile + ".tmp"}

// clearDeleteMediaFiles removes every request and result file of Delete from store from stateDir (RF-008).
func clearDeleteMediaFiles(stateDir string) {
	for _, n := range deleteMediaStaleFiles {
		os.Remove(filepath.Join(stateDir, n))
	}
}

// startDeleteMediaWorker runs mediad's half for the #media scope served over mediaDir (/data/media/<uid>). session is
// the tag of the session mediad serves (deleteMediaSessionTag): only a request with that tag is taken. It first removes
// every request and result file an earlier session left (RF-008). keyOf reads the #media key (nil when it cannot); it
// is called only when a request is taken.
func startDeleteMediaWorker(stateDir, mediaDir, session string, keyOf func() []byte) {
	if stateDir == "" || session == "" {
		return
	}
	clearDeleteMediaFiles(stateDir)
	goSafeLoop("delete-media loop", func() {
		for {
			deleteMediaWork(stateDir, mediaDir, session, mediaScopeServer.Load(), publishedMediaUnders(), keyOf)
			time.Sleep(deleteMediaPollEvery)
		}
	})
}

// deleteMediaNoServer serializes the restored-file deletes when mediad serves no #media overlay (no server, no landMu).
var deleteMediaNoServer sync.Mutex

// deleteMediaWork takes one request, if there is one, deletes what it names by the file comment's rules, and writes
// the counts. session is the tag of the session mediad serves: a request with any other tag is removed unread and
// unanswered, and nothing in it is touched (RF-008). srv is the #media scope's server (nil when none is served); unders maps an overlay's mountpoint to its
// hidden real directory; keyOf reads the #media key, which proves a restored file's content (nil: none is deleted). It
// reports whether it took a request. It logs one line of counts and never a name.
func deleteMediaWork(stateDir, mediaDir, session string, srv *mediaServer, unders map[string]string, keyOf func() []byte) bool {
	req := filepath.Join(stateDir, deleteMediaReqFile)
	taken := req + ".taken"
	if err := os.Rename(req, taken); err != nil {
		return false
	}
	b, err := os.ReadFile(taken)
	os.Remove(taken)
	if err != nil {
		return true
	}
	ls := strings.Split(strings.TrimRight(string(b), "\n"), "\n")
	h := strings.Fields(ls[0])
	if len(h) != 4 || h[0] != deleteMediaReqHead || len(h[1]) != 64 {
		return true // not ours: no answer, the daemon reports ERR-WORKER
	}
	if session == "" || h[3] != session {
		// Another session's request (RF-008): an interrupted hand-off left it. Removed, never answered, nothing touched.
		fmt.Fprintln(os.Stderr, "mediad: delete-media-folder: refused a request of another session")
		return true
	}
	version, verr := strconv.Atoi(h[2])
	if verr != nil || version < 0 {
		return true
	}
	del, skip, fail := 0, 0, 0
	count := func(r int) {
		switch r {
		case deleteDone:
			del++
		case deleteSkipped:
			skip++
		default:
			fail++
		}
	}
	var locals []deleteLocalItem
	for _, l := range ls[1:] {
		f := strings.Fields(l)
		if len(f) < 4 || len(f[0]) != 1 || len(f) != 4+b01(f[0][0] == deleteKindLocal) {
			fail++
			continue
		}
		rb, e1 := hex.DecodeString(f[1])
		size, e2 := strconv.ParseInt(f[2], 10, 64)
		mt, e3 := strconv.ParseInt(f[3], 10, 64)
		rel := string(rb)
		if e1 != nil || e2 != nil || e3 != nil || !safeDeleteRel(rel) || isParkedRel(rel) || !isMediaFolderRel(rel) {
			fail++
			continue
		}
		switch f[0][0] {
		case deleteKindStub:
			count(deleteMediaStub(srv, mediaDir, unders, rel, size))
		case deleteKindPending:
			count(mediaBgLander.Load().dropPending(rel))
		case deleteKindLocal:
			chunks := strings.Split(f[4], ",")
			okc := true
			for _, c := range chunks {
				okc = okc && len(c) == 64
			}
			if !okc {
				fail++
				continue
			}
			locals = append(locals, deleteLocalItem{p: deleteMediaRealPath(mediaDir, unders, rel), rel: rel, size: size,
				mt: mt, chunks: chunks})
		default:
			fail++
		}
	}
	var key []byte
	if len(locals) > 0 && keyOf != nil {
		key = keyOf()
	}
	for _, r := range deleteMediaLocals(srv, locals, key, version) {
		count(r)
	}
	fmt.Fprintf(os.Stderr, "mediad: delete-media-folder: %d deleted, %d skipped, %d failed\n", del, skip, fail)
	out := filepath.Join(stateDir, deleteMediaResFile)
	tmp := out + ".tmp"
	if os.WriteFile(tmp, []byte(fmt.Sprintf("%s %d %d %d\n", h[1], del, skip, fail)), 0o600) == nil {
		os.Rename(tmp, out)
	}
	os.Remove(tmp)
	return true
}

const (
	deleteDone = iota
	deleteSkipped
	deleteFailed
)

// deleteMediaOverlay finds the overlay that serves rel: its hidden real directory and rel's path below it. ok is false
// when no overlay covers rel. The longest mountpoint wins, though mediad mounts only maximal ones.
func deleteMediaOverlay(mediaDir string, unders map[string]string, rel string) (real string, ok bool) {
	p := filepath.Join(mediaDir, filepath.FromSlash(rel))
	best := ""
	for mp := range unders {
		if strings.HasPrefix(p, mp+"/") && len(mp) > len(best) {
			best = mp
		}
	}
	if best == "" {
		return "", false
	}
	return filepath.Join(unders[best], strings.TrimPrefix(p, best+"/")), true
}

// deleteMediaRealPath is where a restored file is on disk: below its overlay's hidden directory, or in the media root.
func deleteMediaRealPath(mediaDir string, unders map[string]string, rel string) string {
	if real, ok := deleteMediaOverlay(mediaDir, unders, rel); ok {
		return real
	}
	return filepath.Join(mediaDir, filepath.FromSlash(rel))
}

// deleteMediaStub tombstones one on-demand stub in mediad's server, under its landing lock, when it is still the saved
// stub: served (deferred, the saved size), not tombstoned, and no real file at its name. It never removes a file.
func deleteMediaStub(srv *mediaServer, mediaDir string, unders map[string]string, rel string, size int64) int {
	if srv == nil {
		return deleteSkipped
	}
	real, ok := deleteMediaOverlay(mediaDir, unders, rel)
	if !ok {
		return deleteSkipped
	}
	srv.landMu.Lock()
	defer srv.landMu.Unlock()
	if d, ok := srv.attr(rel); !ok || d.Size != size || srv.isDeleted(rel) {
		return deleteSkipped
	}
	if _, err := os.Lstat(real); !os.IsNotExist(err) {
		return deleteSkipped // a real file is at its name: a write-back the next save keeps
	}
	if deleteMediaBeforeFinal != nil {
		deleteMediaBeforeFinal(deleteKindStub, real)
	}
	if err := srv.markDeleted(rel); err != nil {
		srv.unmarkDeleted(rel)
		return deleteFailed
	}
	if _, err := os.Lstat(real); !os.IsNotExist(err) {
		// A write landed at the same moment. It stays on disk and the next save keeps it, so it was not deleted.
		return deleteSkipped
	}
	return deleteDone
}

// deleteLocalItem is one restored file of a request: its real path, its rel, its saved size and time and its saved
// chunk hashes.
type deleteLocalItem struct {
	p, rel   string
	size, mt int64
	chunks   []string
}

// deleteMediaLease takes a write lease on fd, a file owned by uid (a seam: a test refuses it). The kernel grants a write
// lease only while no other open file description of the file exists: no descriptor, no mapping, no FUSE passthrough
// backing file, in any process. mediad holds no CAP_LEASE, so it takes the lease under the owner's fsuid and puts its
// own fsuid back at once. setfsuid acts on the calling thread only: the caller runs on deleteMediaOnLockedThread.
var deleteMediaLease = func(fd int, uid uint32) error {
	prev, err := unix.SetfsuidRetUid(int(uid))
	if err != nil {
		return err
	}
	_, lerr := unix.FcntlInt(uintptr(fd), unix.F_SETLEASE, unix.F_WRLCK)
	unix.SetfsuidRetUid(prev)
	if cur, _ := unix.SetfsuidRetUid(prev); cur != prev {
		return errors.New("fsuid not restored")
	}
	return lerr
}

// deleteMediaOnLockedThread runs fn on a goroutine locked to its own OS thread and waits for it. The thread is never
// unlocked, so it ends with the goroutine, and any fsuid fn left on it ends with it.
func deleteMediaOnLockedThread(fn func()) {
	done := make(chan struct{})
	goSafe("delete-media final", func() {
		defer close(done)
		runtime.LockOSThread()
		fn()
	})
	<-done
}

// deleteMediaLocals deletes the restored files of one request (the file comment): all renamed aside first, then each
// one that is still the saved file, whose content is proven the saved content with key, and that no process holds
// open is unlinked under a write lease; every other file goes back to its name. With no key nothing is touched and
// every item is skipped. It returns one result per item, in order.
func deleteMediaLocals(srv *mediaServer, items []deleteLocalItem, key []byte, version int) []int {
	res := make([]int, len(items))
	if len(items) == 0 {
		return res
	}
	if len(key) == 0 {
		for i := range res {
			res[i] = deleteSkipped
		}
		return res
	}
	mu := &deleteMediaNoServer
	if srv != nil {
		mu = &srv.landMu
	}
	mu.Lock()
	defer mu.Unlock()
	type moved struct {
		fi    os.FileInfo
		aside string
	}
	mv := make([]*moved, len(items))
	for i, it := range items {
		res[i] = deleteSkipped
		fi, err := os.Lstat(it.p)
		if err != nil || !localUnchanged(fi, it.size, it.mt) {
			continue
		}
		var rb [8]byte
		if _, err := rand.Read(rb[:]); err != nil {
			res[i] = deleteFailed
			continue
		}
		aside := filepath.Join(filepath.Dir(it.p), ".nowhere-delete-"+hex.EncodeToString(rb[:]))
		if renameNoReplace(it.p, aside) != nil {
			continue
		}
		mv[i] = &moved{fi: fi, aside: aside}
	}
	deleteMediaOnLockedThread(func() {
		for i, it := range items {
			m := mv[i]
			if m == nil {
				continue
			}
			if deleteMediaUnlinkLeased(m.aside, m.fi, it, key, version) {
				res[i] = deleteDone
				continue
			}
			if renameNoReplace(m.aside, it.p) != nil {
				res[i] = deleteFailed // the file is kept, under the aside name, and the next save keeps it there
			}
		}
	})
	return res
}

// deleteMediaUnlinkLeased unlinks aside when it is still the file mediad renamed there (was), with the saved size and
// time, and no process holds it open. It opens aside itself and takes a write lease on that descriptor: the kernel
// refuses the lease while any other open of the file exists (a writer that opened it before the delete included), and
// breaks it the moment another open starts, which F_GETLEASE then shows. While the lease holds, no other process has
// the file open, so nothing can write to it; under it mediad reads the file through that descriptor and proves its
// content is the saved content (deleteSealsToSaved, RF-007). It reports whether it unlinked.
func deleteMediaUnlinkLeased(aside string, was os.FileInfo, it deleteLocalItem, key []byte, version int) bool {
	size, mt := it.size, it.mt
	fd, err := unix.Open(aside, unix.O_RDONLY|unix.O_NOFOLLOW|unix.O_NONBLOCK|unix.O_CLOEXEC, 0)
	if err != nil {
		return false
	}
	defer unix.Close(fd)
	var st unix.Stat_t
	if unix.Fstat(fd, &st) != nil || !deleteStatIs(&st, was, size, mt) {
		return false
	}
	if deleteMediaLease(fd, st.Uid) != nil {
		return false // another open of the file exists, or no lease: the file stays
	}
	if !deleteSealsToSaved(deleteFdReader(fd), was, it.rel, key, version, it.chunks) {
		return false // its content is not the saved content (RF-007): the file stays
	}
	if deleteMediaBeforeFinal != nil {
		deleteMediaBeforeFinal(deleteKindLocal, aside)
	}
	if l, err := unix.FcntlInt(uintptr(fd), unix.F_GETLEASE, 0); err != nil || l != unix.F_WRLCK {
		return false // an open started meanwhile: the lease is being broken, so the file stays
	}
	var cur unix.Stat_t
	if unix.Fstat(fd, &st) != nil || !deleteStatIs(&st, was, size, mt) || unix.Lstat(aside, &cur) != nil ||
		cur.Dev != st.Dev || cur.Ino != st.Ino {
		return false
	}
	return unix.Unlink(aside) == nil
}

// deleteStatIs says st is the file was described (the same inode and mode), still a regular file with the saved size
// and time. The mode is in the tar header the content proof seals, so it must not have moved since was.
func deleteStatIs(st *unix.Stat_t, was os.FileInfo, size, mt int64) bool {
	ws, ok := was.Sys().(*syscall.Stat_t)
	if !ok || uint64(st.Dev) != uint64(ws.Dev) || uint64(st.Ino) != uint64(ws.Ino) || uint32(st.Mode) != uint32(ws.Mode) {
		return false
	}
	return st.Mode&unix.S_IFMT == unix.S_IFREG && st.Size == size && essMTimeEqual(mt, time.Unix(st.Mtim.Unix()))
}
