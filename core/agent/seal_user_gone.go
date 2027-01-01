package main

// NWP-20270107-29: A SAVE THAT RUNS WHILE ANDROID REMOVES ITS USER IS REFUSED, AND THE STORED COPY STAYS.
//
// To a save, a path that no longer resolves and a file it cannot open are both something the app removed. When Android
// removes a user it destroys the user's file keys first and deletes the files after that, so everything goes away at
// once under a running save, and a short copy replaced the good one: of 30 files, gone at piece 12, 12 were left in the
// store. The shrink guard refuses only a loss of more than four fifths, and it does not judge a stored copy of fewer
// than four pieces. So pushProfile lists the top folders of its tree right before each of its two walks
// (sealTopFolders), looks for them again right behind it (sealTopsGone), and refuses with the retry reason "user-gone".
//
//  1. EVERY SCOPE IS ASKED. The vault, #de and #media are the user's own folders. #apps, #sys and #drm are roamd's
//     stages: nothing removes their folders during a push, and one that did vanish would make a short copy too. #keys
//     and #rec hold files only, and 0 of 0 is not more than half.
//  2. MORE THAN HALF. Not "any": one app uninstalled during the save, or one folder the person deleted, must not stop
//     it. Not "all": a removal may have got to two of three folders. With one or two top folders, all of them must be
//     gone. A tree that was empty when the save began is never refused for that; a tree that is itself gone always is
//     (roamd pushes the vault without looking whether its folder is there, and the shrink guard does not judge a small
//     stored copy).
//  3. TWO SIGNS. Once the keys are gone a plain name in the user's folders no longer resolves: the look behind the walk
//     sees that, and it is the guard that counts. While something still holds a file there open the folders stay
//     resolvable, and a listing made after the keys went gives encoded names that do resolve: there only an open tells,
//     with ENOKEY (noteSealOpenErr). One such open is enough, because no file of a live user answers that.
//  4. THE LOOK STANDS RIGHT BEHIND THE WALK. A copy that was read whole just before the removal began is refused as
//     well: nothing tells the two apart, the gap is short, and the stored copy stays. A look after the uploads would
//     refuse many more whole copies, and a removed user has no later save.
//
// NWP-20270108-23: A FILE THAT IS THERE AND CANNOT BE OPENED IS COUNTED. The save still stores the rest (one bad file
// must not stop a sign-out), and once its head is published it prints one line with the count and the errors, never a
// name (sealOpenMissLine). A file whose stored bytes go forward into the new copy is a second figure, and one for which
// nobody could tell is a third.

import (
	"archive/tar"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/sys/unix"
)

// sealKeyGone is this push's verdict that an open answered ENOKEY; reset at the top of pushProfile, as sealStopped is.
// It is read after the walk: an error put into the walk's pipe would make cdcSplit panic instead of refusing the save.
var sealKeyGone atomic.Bool

// sealOpenMiss holds, by rel, the error code of each file this push could not open (NWP-20270108-23); reset at the top of
// pushProfile. The rels stay in RAM: no log line and no error may hold one.
var (
	sealOpenMissMu sync.Mutex
	sealOpenMiss   map[string]string
)

func sealOpenMissReset() {
	sealOpenMissMu.Lock()
	defer sealOpenMissMu.Unlock()
	sealOpenMiss = nil
}

// noteSealOpenErr records a failed sealOpenFile of rel, whose writer skips the file. ENOKEY says that the user's file
// key is gone and refuses the save. A file that no longer exists is an ordinary removal and is not noted. Any other
// error is the file's own and is counted, once per rel.
func noteSealOpenErr(rel string, err error) {
	if errors.Is(err, unix.ENOKEY) {
		sealKeyGone.Store(true)
		return
	}
	if errors.Is(err, fs.ErrNotExist) {
		return
	}
	sealOpenMissMu.Lock()
	defer sealOpenMissMu.Unlock()
	if sealOpenMiss == nil {
		sealOpenMiss = map[string]string{}
	}
	sealOpenMiss[rel] = appPrefetchErrCode(err)
}

// sealOpenMissLine is the save's line about the files it could not open, "" when there is none. kept reports whether
// the new manifest names rel all the same, with the bytes of the last save. unchecked holds the files for which the look
// into the published copy did not finish (sealOpenMissLanded; nil for every other save): neither kept nor missing is
// known of them, and the line says that. The words "are not in this save" stand only for a file that is missing from the
// new copy: the backlog row is closed by looking for them.
func sealOpenMissLine(kept func(rel string) bool, unchecked map[string]bool) string {
	sealOpenMissMu.Lock()
	defer sealOpenMissMu.Unlock()
	missing, carried, unknown := map[string]int{}, map[string]int{}, map[string]int{}
	nMissing, nCarried, nUnknown := 0, 0, 0
	for rel, code := range sealOpenMiss {
		switch {
		case kept(rel):
			carried[code]++
			nCarried++
		case unchecked[rel]:
			unknown[code]++
			nUnknown++
		default:
			missing[code]++
			nMissing++
		}
	}
	line := ""
	add := func(n int, codes map[string]int, first, more string) {
		if n == 0 {
			return
		}
		if line == "" {
			line = fmt.Sprintf("[seal] %d file(s) could not be opened%s (%s)", n, first, sealCodeCounts(codes))
			return
		}
		line += fmt.Sprintf("; %d more %s (%s)", n, more, sealCodeCounts(codes))
	}
	add(nMissing, missing, " and are not in this save", "")
	add(nCarried, carried, "; kept from the last save", "kept from the last save")
	add(nUnknown, unknown, "; the check of the stored copy did not finish", "with an unfinished check of the stored copy")
	if line == "" {
		return ""
	}
	return line + "\n"
}

// sealOpenMissWait limits when one save may start a chunk read of the published copy for its line (sealOpenMissHeld): no
// read starts after it. A read that is in progress then is not cut, so the look can end later, by that one read. A
// limit in bytes would leave a file behind a large one unchecked on a fast link too.
var sealOpenMissWait = 20 * time.Second

// sealOpenMissLanded is that line for a push whose converge retry landed: the head of this push is then c.landed, not
// the walked manifest, and each unit the retry flipped has the copy of the re-read head. #apps names its files, so the
// file itself is looked up. The other converge scopes name packages only, and a package's digest does not say which
// files its copy holds: this phone may have a new file that the other phone's copy lacks. So the entries of that copy
// are read (sealOpenMissHeld). A file counts as kept only when it is one of them, and as missing only when the whole
// copy was read without it.
func sealOpenMissLanded(c *convergeRun) string {
	held, unchecked := map[string]bool{}, map[string]bool{}
	if c.landed.Ess == nil {
		byUnit := map[string]map[string]bool{}
		sealOpenMissMu.Lock()
		for rel := range sealOpenMiss {
			u := pkgSumUnit(pkgSumKindOf(c.profile), rel, false)
			if c.landed.PkgSum[u] == c.walked.PkgSum[u] {
				continue // this phone's own copy went out, and its walk skipped the file
			}
			if _, stored := c.landed.PkgSum[u]; !stored && len(c.landed.PkgSpan[u]) == 0 {
				continue // the head that landed has no copy of this unit
			}
			if byUnit[u] == nil {
				byUnit[u] = map[string]bool{}
			}
			byUnit[u][rel] = true
		}
		sealOpenMissMu.Unlock()
		deadline := time.Now().Add(sealOpenMissWait)
		for u, want := range byUnit {
			if sealOpenMissHeld(c.base, c.dk, *c.landed, u, want, held, deadline) {
				continue
			}
			for rel := range want {
				unchecked[rel] = true // sealOpenMissLine asks held first
			}
		}
	}
	return sealOpenMissLine(func(rel string) bool {
		_, ess := c.landed.Ess[rel]
		_, def := c.landed.Deferred[rel]
		return ess || def || held[rel]
	}, unchecked)
}

// sealOpenMissHeld puts into held each file of want that m's stored copy of unit holds, by the names of its tar entries.
// It reads the unit's chunks one at a time and ends once every file is found. done reports that every file was found or
// the copy was read to its end: only then is a file that is not in held missing from it. The head has landed, so nothing
// here may change the save: a failed read, a stop request or the deadline ends the look, with done false.
func sealOpenMissHeld(base string, dk []byte, m chunkManifest, unit string, want, held map[string]bool, deadline time.Time) (done bool) {
	chunks, _, ok := pkgSpanChunks(m, unit)
	if !ok {
		return false
	}
	_ = recovered(func() { // getChunk and unseal panic on a failed read
		tr := tar.NewReader(&sealSpanReader{next: func() ([]byte, error) {
			if len(chunks) == 0 {
				return nil, io.EOF
			}
			if !time.Now().Before(deadline) || sealStopAsked() {
				return nil, io.ErrUnexpectedEOF
			}
			b, err := unpackChunk(unseal(dk, getChunk(base, chunks[0])), m.Version)
			if err != nil {
				return nil, fmt.Errorf("unpack: %v", err) // never io.EOF, which stands for the end of the copy
			}
			chunks = chunks[1:]
			return b, nil
		}})
		for n := 0; n < len(want); {
			hdr, err := tr.Next()
			if err != nil {
				done = err == io.EOF && len(chunks) == 0
				return
			}
			if hdr.Typeflag == tar.TypeReg && want[hdr.Name] && !held[hdr.Name] {
				held[hdr.Name] = true
				n++
			}
		}
		done = true
	})
	return done
}

// sealSpanReader reads the pieces next returns as one stream.
type sealSpanReader struct {
	next func() ([]byte, error)
	buf  []byte
}

func (r *sealSpanReader) Read(p []byte) (int, error) {
	for len(r.buf) == 0 {
		b, err := r.next()
		if err != nil {
			return 0, err
		}
		r.buf = b
	}
	n := copy(p, r.buf)
	r.buf = r.buf[n:]
	return n, nil
}

// sealCodeCounts renders "EACCES 2, EIO 1", sorted by code.
func sealCodeCounts(n map[string]int) string {
	out := make([]string, 0, len(n))
	for code, c := range n {
		out = append(out, fmt.Sprintf("%s %d", code, c))
	}
	sort.Strings(out)
	return strings.Join(out, ", ")
}

// sealTopFolders returns the names of the folders at the top of the tree src, none when src cannot be listed.
func sealTopFolders(src string) []string {
	ents, err := os.ReadDir(src)
	if err != nil {
		return nil
	}
	var tops []string
	for _, e := range ents {
		if e.IsDir() {
			tops = append(tops, e.Name())
		}
	}
	return tops
}

// sealTopsGone counts the folders of tops that no longer exist under src. Only "does not exist" counts: a denied
// path, an I/O error or a dead mount says nothing about a removal. userGone is the refusal: more than half of them
// are gone, or src itself is.
func sealTopsGone(src string, tops []string) (gone int, userGone bool) {
	for _, name := range tops {
		if _, err := os.Lstat(filepath.Join(src, name)); errors.Is(err, fs.ErrNotExist) {
			gone++
		}
	}
	_, err := os.Lstat(src)
	return gone, gone*2 > len(tops) || errors.Is(err, fs.ErrNotExist)
}
