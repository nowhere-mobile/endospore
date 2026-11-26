package main

// NWP-20261122-21: OWNED AT RESTORE. The sign-in's vault and #de restores run while the user is already started, and
// they write as root. roamd re-owns the restored trees afterwards (remap_per_pkg), but until it does, every restored
// file is 0:0 and an app process that the system starts in that window cannot open its own data. Measured on lynx
// 2026-11-22: the user's BOOT_COMPLETED fan-out started android.process.media while the vault was still landing, and
// MtpDocumentsProvider died twice on SQLITE_CANTOPEN (Permission denied) for com.android.mtp/databases/database, in 2 of
// 3 sign-ins once the vault ran at full speed.
//
// So when roamd sets NOWHERE_RESTORE_OWNER=pkgdirs, the untar gives each entry the owner remap_per_pkg would give it,
// as it creates it (a file before its first byte). The rules are remap_per_pkg's, read off the same input, the owner of
// each package dir directly under the restore root, taken before this restore touches that dir:
//
//   - a package dir owned by an app uid (>= 100000, so Android made it for this user): every entry below it goes to
//     uid:uid, except cache/ and code_cache/ themselves (installd's, uid:<cache gid>); an entry below one of those two
//     goes to that dir's own uid:gid. The package dir itself is never touched.
//   - a package dir that is root's or does not exist yet (the restore creates it: a package this user does not have):
//     nothing here. roamd's reown_restored resolves those from packages.list, as before.
//   - an entry that is not below a package dir (a file at the root): nothing.
//
// A parent dir that MkdirAll makes for an entry (one with no tar entry of its own) is owned by the same rules
// (mkdirAll). A failed chown is counted and reported once; it never fails the restore, and it removes the scope's
// owned marker (NOWHERE_RESTORE_OWNED, report), so roamd's remap_per_pkg re-owns the whole tree as it always did. With
// the marker present, roamd re-owns only the package dirs this left alone, the root-owned ones (reown_restored).
// Nothing else changes: unset, the untar never chowns, as before.

import (
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"

	"golang.org/x/sys/unix"
)

var appUIDMin = 100000 // the first uid of user 1; remap_per_pkg's `-lt 100000` split (a var only so tests can lower it)

type ownerPair struct{ uid, gid int }

// The two chown calls, as variables only so a test can record them (unprivileged tests cannot chown for real).
var (
	restoreLchown = unix.Lchown
	restoreFchown = func(f *os.File, uid, gid int) error { return f.Chown(uid, gid) }
)

type restoreOwner struct {
	root  string
	on    bool
	pkg   map[string]ownerPair // package dir -> its owner before this restore; uid -1: nothing to do
	cache map[string]ownerPair // "<pkg>/cache" or "<pkg>/code_cache" -> its owner; uid -1: nothing to do
	fails int
	done  int
}

func newRestoreOwner(root string) *restoreOwner {
	return &restoreOwner{root: root, on: os.Getenv("NOWHERE_RESTORE_OWNER") == "pkgdirs",
		pkg: map[string]ownerPair{}, cache: map[string]ownerPair{}}
}

// statOwner is the owner of path, or uid -1 when it does not exist, cannot be read, or is not a directory.
func statOwner(path string) ownerPair {
	var st unix.Stat_t
	if err := unix.Lstat(path, &st); err != nil || st.Mode&unix.S_IFMT != unix.S_IFDIR {
		return ownerPair{-1, -1}
	}
	return ownerPair{int(st.Uid), int(st.Gid)}
}

// split is a tar name's package dir, the first component below it, and whether anything lies below that component.
func ownerSplit(name string) (pkg, first string, deeper bool) {
	rel := strings.TrimPrefix(filepath.ToSlash(filepath.Clean(name)), "./")
	pkg, rest, _ := strings.Cut(rel, "/")
	if pkg == "" || pkg == "." || pkg == ".." {
		return "", "", false
	}
	// The package dir's own entry ("com.a/", cleaned to "com.a") has no slash: it names the package with nothing below
	// it, and prime must still see it, before the untar creates the dir.
	first, _, deeper = strings.Cut(rest, "/")
	return pkg, first, deeper
}

// prime records, the first time a package dir (and its cache dirs) is seen, who owned it before this restore. The
// untar calls it for every entry before it creates anything, so a dir the restore itself creates reads as not there.
func (o *restoreOwner) prime(name string) {
	if !o.on {
		return
	}
	pkg, first, _ := ownerSplit(name)
	if pkg == "" {
		return
	}
	if _, seen := o.pkg[pkg]; !seen {
		p := statOwner(filepath.Join(o.root, pkg))
		if p.uid < appUIDMin {
			p = ownerPair{-1, -1}
		}
		o.pkg[pkg] = p
	}
	if first == "cache" || first == "code_cache" {
		k := pkg + "/" + first
		if _, seen := o.cache[k]; !seen {
			c := statOwner(filepath.Join(o.root, k))
			if c.uid < appUIDMin {
				c = ownerPair{-1, -1}
			}
			o.cache[k] = c
		}
	}
}

// want is the owner an entry gets, by the rules in the header; ok false means leave it as created.
func (o *restoreOwner) want(name string) (ownerPair, bool) {
	if !o.on {
		return ownerPair{}, false
	}
	pkg, first, deeper := ownerSplit(name)
	if pkg == "" || first == "" {
		return ownerPair{}, false // the root's own files, or the package dir itself
	}
	p, seen := o.pkg[pkg]
	if !seen || p.uid < 0 {
		return ownerPair{}, false
	}
	if first == "cache" || first == "code_cache" {
		if !deeper {
			return ownerPair{}, false // installd's dir: never re-owned
		}
		c, seen := o.cache[pkg+"/"+first]
		if !seen || c.uid < 0 {
			return ownerPair{}, false
		}
		return c, true
	}
	return ownerPair{p.uid, p.uid}, true // remap_per_pkg's `$own:$own`
}

// apply owns a directory the untar just made (never following a link).
func (o *restoreOwner) apply(name, target string) {
	if w, ok := o.want(name); ok {
		if err := restoreLchown(target, w.uid, w.gid); err != nil {
			o.fails++
		} else {
			o.done++
		}
	}
}

// applyFile owns a file the untar just opened, by its descriptor, before anything is written to it.
func (o *restoreOwner) applyFile(name string, f *os.File) {
	if w, ok := o.want(name); ok {
		if err := restoreFchown(f, w.uid, w.gid); err != nil {
			o.fails++
		} else {
			o.done++
		}
	}
}

// mkdirAll is os.MkdirAll(dirPath) that also owns, by the same rules, every directory it creates: a parent that has no
// tar entry of its own (a parked package's later span, say) would otherwise stay root's. relDir is dirPath's tar name.
// Off, it is os.MkdirAll.
func (o *restoreOwner) mkdirAll(dirPath, relDir string) error {
	if !o.on {
		return os.MkdirAll(dirPath, 0o700)
	}
	type made struct{ path, rel string }
	var missing []made
	p, rel := dirPath, path.Clean(strings.TrimPrefix(filepath.ToSlash(relDir), "./")) // "a/b/" -> "a/b": Dir must move
	for rel != "" && rel != "." && rel != "/" {
		if _, err := os.Lstat(p); err == nil {
			break
		}
		missing = append(missing, made{p, rel})
		p, rel = filepath.Dir(p), path.Dir(rel)
	}
	if err := os.MkdirAll(dirPath, 0o700); err != nil {
		return err
	}
	for i := len(missing) - 1; i >= 0; i-- {
		o.apply(missing[i].rel, missing[i].path)
	}
	return nil
}

// restoreOwnFailed is sticky for the process: one restore verb runs untarFrom once per pass, and the scope is owned only
// if every pass owned everything it should.
var restoreOwnFailed bool

// restoreOwnInvalidate is for a writer in the restore process that does not own what it writes (healFile, media_heal.go,
// whose files wait for roamd's reown): the scope is no longer known to be owned, so the marker goes for good and roamd
// re-owns everything, as before.
func restoreOwnInvalidate() {
	restoreOwnFailed = true
	if m := os.Getenv("NOWHERE_RESTORE_OWNED"); m != "" {
		os.Remove(m)
	}
}

// report logs a failed chown once and keeps the scope's owned marker honest. NOWHERE_RESTORE_OWNED names a file that
// exists only while every pass of this restore owned every entry it should (created after a clean pass, removed for
// good after a pass with a failure). roamd reads it to skip re-owning what the restore already owned; absent, roamd
// re-owns everything, as before.
func (o *restoreOwner) report() {
	if !o.on {
		return
	}
	if o.fails > 0 {
		restoreOwnFailed = true
		fmt.Fprintf(os.Stderr, "[restore] %d entr(ies) not owned at restore (chown failed); roamd's reown still covers them (NWP-20261122-21)\n", o.fails)
	}
	m := os.Getenv("NOWHERE_RESTORE_OWNED")
	if m == "" {
		return
	}
	if restoreOwnFailed {
		os.Remove(m)
		return
	}
	if f, err := os.OpenFile(m, os.O_CREATE|os.O_WRONLY, 0o600); err == nil {
		f.Close()
	}
}
