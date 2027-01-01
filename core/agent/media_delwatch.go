package main

// NWP-20270101-01: the MEASURING INSTRUMENT for Q013 (docs/product-decisions.md, "twenty-eight recommendations
// accepted ...", bullet Q013 [BA]). Q013 keeps delayed deletion as the interim #media behaviour and makes a #media
// tombstone wait on a device measurement of a kernel delete watch on the session's media tree: does inotify see a
// deletion through FUSE passthrough, within the watch limits, under SELinux, without overflow, and can it tell
// Nowhere's own deletions apart. This file builds only that measurement.
//
// ⚠ IT RECORDS NOTHING. It is off unless NOWHERE_MEDIA_DELWATCH=measure. With it on, mediad keeps one inotify
// instance on the #media tree and prints COUNTS to mediad.log (its stderr): no path, no file name, no package, no
// profile. Nothing goes to disk, to the state dir or into a seal; no tombstone, no list, no file is minted. Whether a
// tombstone is ever built from such a watch is the decision the measurement feeds, not this code.

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/sys/unix"
)

// delWatchFlag is the conf flag (nowhere_mediad.sh exports it); only this exact value turns the watch on.
const delWatchFlag, delWatchOn = "NOWHERE_MEDIA_DELWATCH", "measure"

// delWatchMask is what each directory watch asks for: deletions, both halves of a move, creations (a new directory
// gets its own watch), IN_ONLYDIR so a path that became a file between the walk and the add is refused, and
// IN_DONT_FOLLOW so a directory swapped for a link in that gap is never followed.
const delWatchMask = unix.IN_DELETE | unix.IN_MOVED_FROM | unix.IN_MOVED_TO | unix.IN_CREATE | unix.IN_ONLYDIR | unix.IN_DONT_FOLLOW

// Nowhere's own temporary names inside the #media tree while mediad runs. An IN_DELETE or an unpaired IN_MOVED_FROM of
// one of them is counted in own, never in del or mvout.
const (
	// media_span.go writeMaterializedDirs: os.CreateTemp(dir, ".nwsync-*"), renamed into place or removed (the lander
	// shares it; media_lander.go renameNoReplace's link fallback removes the temp too).
	delWatchOwnSync = ".nwsync-"
	// delete_media_folder.go Delete from store: the file is renamed to ".nowhere-delete-<hex>" in its own directory,
	// then unlinked under a lease or renamed back.
	delWatchOwnDelete = ".nowhere-delete-"
	// media_heal_late.go healLateLand and mediafs.go copyFile: os.CreateTemp(..., ".nwseed-*").
	delWatchOwnSeed = ".nwseed-"
	// media_heal.go healFile: "."+<name>+".nowhere-heal", renamed over the target or removed.
	delWatchOwnHealSuffix = ".nowhere-heal"
)

// delWatchOwn says a name is one of Nowhere's own temporaries above.
func delWatchOwn(name string) bool {
	return strings.HasPrefix(name, delWatchOwnSync) || strings.HasPrefix(name, delWatchOwnDelete) ||
		strings.HasPrefix(name, delWatchOwnSeed) || strings.HasSuffix(name, delWatchOwnHealSuffix)
}

// Seams and bounds. Variables so a test can inject an add error, shrink the cap, shorten the period and read the
// lines.
var (
	delWatchAdd     = unix.InotifyAddWatch
	delWatchMaxDirs = 8192
	delWatchEvery   = time.Minute
	delWatchPair    = 50 * time.Millisecond
	delWatchPrint   = func(line string) { fmt.Fprint(os.Stderr, line) }
)

// delWatchCounts are the only things the watch keeps besides its watch table. addfail is eacces+enospc+other.
type delWatchCounts struct {
	dirs, capped, eacces, enospc, other     int
	del, deldir, mvout, mvin, own, overflow int
}

// mediaDelWatch is one inotify instance on one tree. wds maps a watch descriptor to its directory's path, in memory
// only, so a new subdirectory can be watched; no path is ever printed.
type mediaDelWatch struct {
	fd       int
	mu       sync.Mutex
	wds      map[int32]string
	c        delWatchCounts
	logged   delWatchCounts
	lastLog  time.Time
	stopping atomic.Bool
	done     chan struct{}
	doneOnce sync.Once
	stopOnce sync.Once
}

// startMediaDelWatch starts the watch on root when NOWHERE_MEDIA_DELWATCH=measure and returns nil otherwise (or when
// the kernel gives no inotify instance). It walks root once, directories only, never following a link and never
// opening a file, prints the start line, and reads events under goSafeLoop until Stop.
func startMediaDelWatch(root string) *mediaDelWatch {
	if os.Getenv(delWatchFlag) != delWatchOn {
		return nil
	}
	fd, err := unix.InotifyInit1(unix.IN_CLOEXEC | unix.IN_NONBLOCK)
	if err != nil {
		delWatchPrint(fmt.Sprintf("mediad: delwatch measure: no inotify instance (%v) (NWP-20270101-01)\n", errCode(err)))
		return nil
	}
	w := newMediaDelWatch(fd)
	w.mu.Lock()
	w.walk(root)
	w.logged, w.lastLog = w.c, time.Now()
	c := w.c
	w.mu.Unlock()
	delWatchPrint(fmt.Sprintf("mediad: delwatch measure: dirs=%d capped=%d addfail=%d (eacces=%d enospc=%d other=%d) (NWP-20270101-01)\n",
		c.dirs, c.capped, c.eacces+c.enospc+c.other, c.eacces, c.enospc, c.other))
	goSafeLoop("media delwatch", w.read)
	return w
}

func newMediaDelWatch(fd int) *mediaDelWatch {
	return &mediaDelWatch{fd: fd, wds: map[int32]string{}, done: make(chan struct{})}
}

// walk adds a watch to every directory under dir, dir included, until the cap. Caller holds mu.
func (w *mediaDelWatch) walk(dir string) {
	filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d == nil || !d.IsDir() {
			return nil // a link is not a directory here (WalkDir never follows one), and a file is never opened
		}
		if !w.add(p) {
			return filepath.SkipAll
		}
		return nil
	})
}

// add watches one directory and reports whether the walk may go on (false once the cap is reached). Caller holds mu.
func (w *mediaDelWatch) add(dir string) bool {
	if w.c.capped == 1 {
		return false
	}
	if len(w.wds) >= delWatchMaxDirs {
		w.c.capped = 1
		return false
	}
	wd, err := delWatchAdd(w.fd, dir, delWatchMask)
	switch {
	case err == nil:
		if _, dup := w.wds[int32(wd)]; !dup {
			w.c.dirs++
		}
		w.wds[int32(wd)] = dir
	case errors.Is(err, unix.EACCES):
		w.c.eacces++
	case errors.Is(err, unix.ENOSPC):
		w.c.enospc++
	default:
		w.c.other++
	}
	return true
}

// delWatchEvent is one decoded inotify record.
type delWatchEvent struct {
	wd     int32
	mask   uint32
	cookie uint32
	name   string
}

// decodeDelWatch splits a read buffer into its records. A truncated record ends the decode; nothing is invented.
func decodeDelWatch(buf []byte) []delWatchEvent {
	var evs []delWatchEvent
	for off := 0; off+unix.SizeofInotifyEvent <= len(buf); {
		wd := int32(binary.NativeEndian.Uint32(buf[off:]))
		mask := binary.NativeEndian.Uint32(buf[off+4:])
		cookie := binary.NativeEndian.Uint32(buf[off+8:])
		n := int(binary.NativeEndian.Uint32(buf[off+12:]))
		end := off + unix.SizeofInotifyEvent + n
		if n < 0 || end > len(buf) || end < off {
			break
		}
		name := string(buf[off+unix.SizeofInotifyEvent : end])
		if i := strings.IndexByte(name, 0); i >= 0 {
			name = name[:i]
		}
		evs = append(evs, delWatchEvent{wd: wd, mask: mask, cookie: cookie, name: name})
		off = end
	}
	return evs
}

// fill reads what is queued into buf. The kernel queues the two halves of a move one after the other, so a read can end
// between them: while buf holds an IN_MOVED_FROM without its IN_MOVED_TO, fill waits up to delWatchPair for the rest and
// reads on into the same buffer. A move out of the tree has no second half and costs that wait once.
func (w *mediaDelWatch) fill(buf []byte) (int, error) {
	n, err := unix.Read(w.fd, buf)
	if n <= 0 {
		return n, err
	}
	for end := time.Now().Add(delWatchPair); halfMove(buf[:n]) && len(buf)-n >= 4096; {
		left := time.Until(end).Milliseconds()
		if left <= 0 {
			break
		}
		pfd := []unix.PollFd{{Fd: int32(w.fd), Events: unix.POLLIN}}
		if p, err := unix.Poll(pfd, int(left)); errors.Is(err, unix.EINTR) {
			continue
		} else if err != nil || p <= 0 {
			break
		}
		r, err := unix.Read(w.fd, buf[n:])
		if errors.Is(err, unix.EINTR) || errors.Is(err, unix.EAGAIN) {
			continue
		}
		if r <= 0 {
			break // what was read already still counts; the next read meets the error again
		}
		n += r
	}
	return n, nil
}

// halfMove says buf holds an IN_MOVED_FROM whose IN_MOVED_TO is not in it.
func halfMove(buf []byte) bool {
	half := map[uint32]bool{}
	for _, e := range decodeDelWatch(buf) {
		if e.cookie == 0 {
			continue
		}
		if e.mask&unix.IN_MOVED_FROM != 0 {
			half[e.cookie] = true
		} else if e.mask&unix.IN_MOVED_TO != 0 {
			delete(half, e.cookie)
		}
	}
	return len(half) > 0
}

// onEvents counts one read buffer. A move whose two halves are both in the buffer is a rename inside the tree and
// counts nothing; an unpaired IN_MOVED_FROM left the tree (mvout), an unpaired IN_MOVED_TO came in (mvin).
//
// Only a record from a watch still in the table counts (an overflow excepted: it has no watch). A directory moved out
// of the tree loses its watches in unwatchBelow, but the kernel has already queued what happened in it after the move,
// possibly in this very buffer: those records are outside the tree and must not reach del or mvout (RF-001). The
// table is read per record, so a retirement earlier in the buffer already silences the records after it.
func (w *mediaDelWatch) onEvents(buf []byte) {
	evs := decodeDelWatch(buf)
	w.mu.Lock()
	defer w.mu.Unlock()
	// to: the cookies whose IN_MOVED_TO lands under a watch held at the start of the buffer. A move into a directory
	// retired later in this buffer is then read as a rename and counts nothing: the doubt goes to the side that records
	// less. from: the cookies whose IN_MOVED_FROM was counted from a held watch, filled in buffer order (the kernel
	// queues a move's FROM before its TO).
	to, from := map[uint32]bool{}, map[uint32]bool{}
	for _, e := range evs {
		if _, held := w.wds[e.wd]; held && e.cookie != 0 && e.mask&unix.IN_MOVED_TO != 0 {
			to[e.cookie] = true
		}
	}
	moved := map[uint32]string{} // cookie -> the old path of a directory renamed inside the tree
	for _, e := range evs {
		if e.mask&unix.IN_Q_OVERFLOW != 0 {
			w.c.overflow++
			continue
		}
		parent, known := w.wds[e.wd]
		if !known {
			continue // a retired watch (the directory left the tree, or its IN_IGNORED came): not this tree's
		}
		isDir := e.mask&unix.IN_ISDIR != 0
		path := filepath.Join(parent, e.name)
		switch {
		case e.mask&unix.IN_IGNORED != 0:
			delete(w.wds, e.wd) // the directory is gone or unmounted; its watch ended
		case e.mask&unix.IN_DELETE != 0:
			switch {
			case delWatchOwn(e.name):
				w.c.own++
			case isDir:
				w.c.deldir++
			default:
				w.c.del++
			}
		case e.mask&unix.IN_MOVED_FROM != 0:
			if e.cookie != 0 {
				from[e.cookie] = true
			}
			if to[e.cookie] {
				if isDir {
					moved[e.cookie] = path
				}
				continue
			}
			if isDir {
				// It left the tree: what happens to it now is not this tree's. Retired before the own check, so an
				// own-named directory that left stops counting too (RF-002).
				w.unwatchBelow(path)
			}
			if delWatchOwn(e.name) {
				w.c.own++
				continue
			}
			w.c.mvout++
		case e.mask&unix.IN_MOVED_TO != 0:
			if from[e.cookie] {
				if old, ok := moved[e.cookie]; ok {
					w.repath(old, path)
				}
				continue
			}
			w.c.mvin++
			if isDir {
				w.walk(path)
			}
		case e.mask&unix.IN_CREATE != 0:
			if isDir {
				w.walk(path) // its own watch, and one for anything made in it before that watch landed
			}
		}
	}
}

// repath moves the in-memory paths of a directory renamed inside the tree, so a later subdirectory is added at its
// real path. Caller holds mu.
func (w *mediaDelWatch) repath(old, now string) {
	for wd, p := range w.wds {
		if p == old {
			w.wds[wd] = now
		} else if strings.HasPrefix(p, old+"/") {
			w.wds[wd] = now + p[len(old):]
		}
	}
}

// unwatchBelow drops the watches of a directory that left the tree, and of everything under it. Caller holds mu.
func (w *mediaDelWatch) unwatchBelow(dir string) {
	for wd, p := range w.wds {
		if p == dir || strings.HasPrefix(p, dir+"/") {
			unix.InotifyRmWatch(w.fd, uint32(wd))
			delete(w.wds, wd)
		}
	}
}

// read is the reader loop (under goSafeLoop). It polls with a short timeout so Stop can end it without closing a
// descriptor a read is still using.
func (w *mediaDelWatch) read() {
	buf := make([]byte, 64<<10)
	pfd := []unix.PollFd{{Fd: int32(w.fd), Events: unix.POLLIN}}
	for !w.stopping.Load() {
		n, err := unix.Poll(pfd, 250)
		if err != nil && !errors.Is(err, unix.EINTR) {
			break
		}
		if n > 0 {
			r, err := w.fill(buf)
			if r > 0 {
				w.onEvents(buf[:r])
			} else if err != nil && !errors.Is(err, unix.EAGAIN) && !errors.Is(err, unix.EINTR) {
				break
			}
		}
		w.maybeLog(false)
	}
	w.doneOnce.Do(func() { close(w.done) })
}

// counts returns a copy of the counts.
func (w *mediaDelWatch) counts() delWatchCounts {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.c
}

// line renders the counts line: numbers only.
func (c delWatchCounts) line() string {
	return fmt.Sprintf("mediad: delwatch dirs=%d capped=%d addfail=%d (eacces=%d enospc=%d other=%d) del=%d deldir=%d mvout=%d mvin=%d own=%d overflow=%d (NWP-20270101-01)\n",
		c.dirs, c.capped, c.eacces+c.enospc+c.other, c.eacces, c.enospc, c.other, c.del, c.deldir, c.mvout, c.mvin, c.own, c.overflow)
}

// maybeLog prints the counts line when a count changed and the last one is at least delWatchEvery old, or always when
// final. ctl.stop is a SIGKILL, so the periodic line is the one that survives a session's end.
func (w *mediaDelWatch) maybeLog(final bool) {
	w.mu.Lock()
	c := w.c
	if !final && (c == w.logged || time.Since(w.lastLog) < delWatchEvery) {
		w.mu.Unlock()
		return
	}
	w.logged, w.lastLog = c, time.Now()
	w.mu.Unlock()
	delWatchPrint(c.line())
}

// Stop ends the watch: the reader stops, the descriptor closes, and the final counts line prints once. Safe on nil.
func (w *mediaDelWatch) Stop() {
	if w == nil {
		return
	}
	w.stopOnce.Do(func() {
		w.stopping.Store(true)
		select {
		case <-w.done:
		case <-time.After(2 * time.Second): // a reader in goSafeLoop's restart backoff sees stopping when it wakes
		}
		unix.Close(w.fd)
		w.maybeLog(true)
	})
}
