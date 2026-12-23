package main

// NWP-20261218-03: mediad publishes RESTORE-HELD <apps> beside the RESTORING line when every rel left is a held one (its
// app parked until its hand-back), <apps> the count of distinct parked apps, never a package name. The backlog row is
// "All of shared storage restores after the gate, not only the six user-media folders": on lynx 2026-11-25 the notice
// read "6 MB / 6 MB" with a full bar for six minutes because the last rel was a parked app's held file.
// TestMediaRestoreHeld, the cases test-media-restore-held.sh runs and mutates. No test sleeps: the sleep seam ends it.
// NWP-20270101-11: the same apps' names go to media.heldapps only, beside RESTORE-HELD (a count still), and the gate
// alone reads them back (GET-MEDIA-HELD-APPS). Backlog row: "The finished media notice, "Photos and files restored /
// Files for 1 app arrive when it is installed", names no app and does nothing when tapped, so after the Auto sweep
// ends it reads as stuck".

import (
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

const mrhPkg2 = "org.example.parkedtoo"

// mrhRels: two rels (data and obb) of one parked app, and one of a second parked app: three rels, two apps.
var (
	mrhData2 = "Android/data/" + mrhPkg2 + "/files/save.bin"
	mrhRels  = []string{mlhData, mlhObb, mrhData2}
)

// mrhHolds makes the hold directories every mrhRels rel lands in.
func mrhHolds(t *testing.T, dest string) {
	t.Helper()
	mlhMkdir(t, filepath.Join(mlhHoldPkg(dest, "data"), "files"))
	mlhMkdir(t, mlhHoldPkg(dest, "obb"))
	mlhMkdir(t, filepath.Join(dest, "Android", "data", chooserPkg, odHoldDirName, mrhPkg2, "files"))
}

// mrhWired runs r through a bgLander on a progress-writing server, records the length of each onHeld list, the
// progress file and media.heldapps ("" when absent) at each sleep, and returns them with the server.
func mrhWired(t *testing.T, r *mlRun) (held *[]int, snaps, names *[]string, s *mediaServer, l *bgLander) {
	t.Helper()
	held, snaps, names = &[]int{}, &[]string{}, &[]string{}
	s, state := mbrProg(t)
	l = newBgLander(state, r.in.dest, nil, r.m, s)
	sleep := r.in.sleep
	r.in = l.wire(r.in)
	r.in.sleep = func(d time.Duration) bool {
		b, _ := os.ReadFile(s.progPath)
		*snaps = append(*snaps, string(b))
		*names = append(*names, mrhNames(t, s))
		return sleep(d)
	}
	wired := r.in.onAllHeld
	r.in.onAllHeld = func(pkgs []string) {
		*held = append(*held, len(pkgs))
		if wired != nil { // a mutant that does not wire it must fail an assertion, not panic the binary
			wired(pkgs)
		}
	}
	return held, snaps, names, s, l
}

// mrhNamesPath is s's media.heldapps, beside its progress file.
func mrhNamesPath(s *mediaServer) string {
	return filepath.Join(filepath.Dir(s.progPath), "media.heldapps")
}

// mrhNames reads s's media.heldapps, "" when it is absent. A file that is there is 0600 and leaves no temp file.
func mrhNames(t *testing.T, s *mediaServer) string {
	t.Helper()
	p := mrhNamesPath(s)
	if _, err := os.Stat(p + ".tmp"); err == nil {
		t.Errorf("media.heldapps.tmp is left behind")
	}
	st, err := os.Stat(p)
	if err != nil {
		return ""
	}
	if st.Mode().Perm() != 0o600 {
		t.Errorf("media.heldapps mode %v, want 0600", st.Mode().Perm())
	}
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func mrhTotal(m chunkManifest, rels ...string) int64 {
	var n int64
	for _, rel := range rels {
		n += m.Ess[rel].Size
	}
	return n
}

// Line: the server writes RESTORE-HELD <apps> after RESTORING (and after RESTORE-WAITING), only while files are left
// and the count is positive; left 0 drops it with the RESTORING line.
func TestMediaRestoreHeldLine(t *testing.T) {
	s, _ := mbrProg(t)
	s.setRestoring(10, 100, 3, 2, nil)
	if got := mbrReadProg(t, s); got != "RESTORING 10 100 3\nRESTORE-HELD 2\n" {
		t.Fatalf("held: %q", got)
	}
	s.setRestoreWaiting(true)
	if got := mbrReadProg(t, s); got != "RESTORING 10 100 3\nRESTORE-WAITING\nRESTORE-HELD 2\n" {
		t.Fatalf("held and waiting: %q", got)
	}
	s.setRestoreWaiting(false)
	s.setRestoring(10, 100, 3, 0, nil)
	if got := mbrReadProg(t, s); got != "RESTORING 10 100 3\n" {
		t.Fatalf("not held: %q", got)
	}

	s.setRestoring(10, 100, 3, 1, nil)
	s.progMu.Lock()
	s.dmg = map[string]string{"j": "bad.jpg"}
	s.progMu.Unlock()
	s.setRestoring(100, 100, 0, 1, nil)
	if got := mbrReadProg(t, s); got != "DAMAGED 1 bad.jpg\n" {
		t.Fatalf("left 0 must drop RESTORING and RESTORE-HELD: %q", got)
	}
	if s.restoring.heldApps != 0 {
		t.Fatalf("left 0 must clear the held count, it holds %d", s.restoring.heldApps)
	}
	s.progMu.Lock()
	s.dmg = nil
	s.progMu.Unlock()
	s.setRestoring(100, 100, 0, 1, nil)
	if _, err := os.Stat(s.progPath); !os.IsNotExist(err) {
		t.Fatalf("held with nothing left must not keep the file: %v", err)
	}
}

// OnlyHeld: every rel lands in its app's hold. The pass ends with all three rels held, of two apps, so onHeld says 2
// once (the second pass finds the same), the line carries the count of apps and no package name, and finish drops it.
func TestMediaRestoreHeldOnlyHeld(t *testing.T) {
	r := mlhNew(t, mrhRels...)
	r.in.ref = "mrhonlyheld"
	mrhHolds(t, r.in.dest)
	held, snaps, names, s, l := mrhWired(t, r)
	c := r.land()
	if c.held != 3 || c.pending != 3 {
		t.Fatalf("counts %+v, want 3 held and 3 pending", c)
	}
	if !slices.Equal(*held, []int{2}) {
		t.Fatalf("onHeld %v, want [2]: three rels of two apps", *held)
	}
	want := fmt.Sprintf("RESTORING 0 %d 3\nRESTORE-HELD 2\n", mrhTotal(r.m, mrhRels...))
	if !slices.Equal(*snaps, []string{want, want}) {
		t.Fatalf("progress at each sleep %q, want %q twice", *snaps, want)
	}
	for _, p := range []string{mlhPkg, mrhPkg2, "parked"} {
		if strings.Contains((*snaps)[0], p) {
			t.Fatalf("the progress line names a package (%q): %q", p, (*snaps)[0])
		}
	}
	wantNames := mlhPkg + "\n" + mrhPkg2 + "\n" // sorted, one per line, each app once
	if !slices.Equal(*names, []string{wantNames, wantNames}) {
		t.Fatalf("media.heldapps at each sleep %q, want %q twice", *names, wantNames)
	}
	l.finish()
	if _, err := os.Stat(s.progPath); !os.IsNotExist(err) {
		t.Fatalf("finish must drop RESTORING and RESTORE-HELD: %v", err)
	}
	if got := mrhNames(t, s); got != "" {
		t.Fatalf("finish must remove media.heldapps, it reads %q", got)
	}
}

// Mixed: one rel is held and one ordinary rel is still to fetch (pass 1's fetch fails on the network). The user's own
// file is not here yet, so pass 1 writes no RESTORE-HELD. Pass 2 lands it, and only then is every rel left held.
func TestMediaRestoreHeldMixed(t *testing.T) {
	plain := "DCIM/later.jpg"
	r := mlhNew(t, mlhData, plain)
	r.in.ref = "mrhmixed"
	mlhMkdir(t, filepath.Join(mlhHoldPkg(r.in.dest, "data"), "files"))
	r.hook = func(rel string) ([]byte, error, bool) {
		if rel == plain && len(r.sleeps) == 0 {
			return nil, errors.New("dial tcp: connection refused"), true
		}
		return nil, nil, false
	}
	held, snaps, names, _, _ := mrhWired(t, r)
	c := r.land()
	if c.held != 1 || c.landed != 1 || c.pending != 1 {
		t.Fatalf("counts %+v, want 1 held, 1 landed and 1 pending", c)
	}
	total := mrhTotal(r.m, mlhData, plain)
	want := []string{
		fmt.Sprintf("RESTORING 0 %d 2\nRESTORE-WAITING\n", total), // pass 1: an ordinary rel is pending, so no RESTORE-HELD
		fmt.Sprintf("RESTORING %d %d 1\nRESTORE-HELD 1\n", r.m.Ess[plain].Size, total),
	}
	if !slices.Equal(*snaps, want) {
		t.Fatalf("progress at each sleep %q, want %q", *snaps, want)
	}
	if !slices.Equal(*held, []int{1}) {
		t.Fatalf("onHeld %v, want [1] (after pass 2 only)", *held)
	}
	if !slices.Equal(*names, []string{"", mlhPkg + "\n"}) {
		t.Fatalf("media.heldapps at each sleep %q, want none while an ordinary rel is pending, then the held app", *names)
	}
}

// Returns: pass 1 ends with the only rel held. The app's hand-back then moves its dir to the canonical path and
// removes the hold, so pass 2 must fetch the rel: onHeld says 0 before that fetch, and the line is gone at the sleep.
func TestMediaRestoreHeldReturns(t *testing.T) {
	r := mlhNew(t, mlhData)
	r.in.ref = "mrhreturns"
	dest := r.in.dest
	mlhMkdir(t, filepath.Join(mlhHoldPkg(dest, "data"), "files"))
	var atFetch []int
	held, snaps, names, _, _ := mrhWired(t, r)
	sleep := r.in.sleep
	r.in.sleep = func(d time.Duration) bool {
		ok := sleep(d)
		if len(r.sleeps) == 1 { // the hand-back: the app is installed, its files are canonical, the hold is gone
			if err := os.RemoveAll(filepath.Join(dest, "Android", "data", chooserPkg)); err != nil {
				t.Fatal(err)
			}
			mlhMkdir(t, filepath.Join(dest, "Android", "data", mlhPkg))
		}
		return ok
	}
	r.hook = func(rel string) ([]byte, error, bool) {
		if len(r.sleeps) >= 1 {
			atFetch = append(atFetch, len(*held))
			return nil, errors.New("dial tcp: i/o timeout"), true
		}
		return nil, nil, false
	}
	r.land()
	if !slices.Equal(*held, []int{1, 0}) {
		t.Fatalf("onHeld %v, want [1 0]: held after pass 1, not held once the rel is to fetch again", *held)
	}
	if !slices.Equal(atFetch, []int{2}) {
		t.Fatalf("onHeld calls before pass 2's fetch: %v, want [2] (the 0 comes before the fetch)", atFetch)
	}
	total := mrhTotal(r.m, mlhData)
	want := []string{fmt.Sprintf("RESTORING 0 %d 1\nRESTORE-HELD 1\n", total), fmt.Sprintf("RESTORING 0 %d 1\nRESTORE-WAITING\n", total)}
	if !slices.Equal(*snaps, want) {
		t.Fatalf("progress at each sleep %q, want %q", *snaps, want)
	}
	if !slices.Equal(*names, []string{mlhPkg + "\n", ""}) {
		t.Fatalf("media.heldapps at each sleep %q, want the held app, then removed once it is not held", *names)
	}
}

// BgLander: the runner wires onHeld, a Stop forgets the count without a publish, and onHeld after Stop says nothing.
func TestMediaRestoreHeldBgLander(t *testing.T) {
	r := mlhNew(t, mlhData)
	s, state := mbrProg(t)
	l := newBgLander(state, r.in.dest, nil, r.m, s)
	if in := l.wire(landerInput{}); in.onAllHeld == nil {
		t.Fatal("wire does not set onAllHeld")
	}
	l.onStart([]string{mlhData})
	// An invalid package segment is counted, as before, and not listed.
	l.onAllHeld([]string{"bad..pkg", mlhPkg})
	want := fmt.Sprintf("RESTORING 0 %d 1\nRESTORE-HELD 2\n", mrhTotal(r.m, mlhData))
	if got := mbrReadProg(t, s); got != want {
		t.Fatalf("held: %q, want %q", got, want)
	}
	if got := mrhNames(t, s); got != mlhPkg+"\n" {
		t.Fatalf("media.heldapps %q, want only the valid name", got)
	}
	l.Stop()
	if got := mrhNames(t, s); got != "" {
		t.Fatalf("Stop must remove media.heldapps, it reads %q", got)
	}
	l.onAllHeld([]string{mrhPkg2})
	if got := mbrReadProg(t, s); got != want {
		t.Fatalf("onHeld after Stop published: %q", got)
	}
	if got := mrhNames(t, s); got != "" {
		t.Fatalf("onHeld after Stop wrote media.heldapps: %q", got)
	}
	if l.heldApps != 0 || l.heldPkgs != nil {
		t.Fatalf("Stop kept the held count %d or names %d", l.heldApps, len(l.heldPkgs))
	}
	// A later publish of the server (an on-access fetch) brings no name back.
	s.progMu.Lock()
	s.writeProg()
	s.progMu.Unlock()
	if got := mrhNames(t, s); got != "" {
		t.Fatalf("a publish after Stop wrote media.heldapps: %q", got)
	}
}

// Names: media.heldapps is there exactly while RESTORE-HELD is written, sorted and valid names only; a change of names
// with the count unchanged rewrites it; a failed write is tried again at the next publish.
func TestMediaRestoreHeldNames(t *testing.T) {
	s, _ := mbrProg(t)
	s.setRestoring(10, 100, 3, 3, []string{mrhPkg2, "not a pkg", mlhPkg})
	if got := mbrReadProg(t, s); got != "RESTORING 10 100 3\nRESTORE-HELD 3\n" {
		t.Fatalf("held: %q, the count includes the invalid segment", got)
	}
	if got := mrhNames(t, s); got != mlhPkg+"\n"+mrhPkg2+"\n" {
		t.Fatalf("media.heldapps %q, want the two valid names sorted", got)
	}
	s.setRestoring(10, 100, 3, 2, []string{mlhPkg, "org.example.third"})
	if got := mrhNames(t, s); got != mlhPkg+"\norg.example.third\n" {
		t.Fatalf("a changed set of names must be rewritten: %q", got)
	}
	s.setRestoring(10, 100, 3, 1, []string{"1bad"})
	if got := mbrReadProg(t, s); got != "RESTORING 10 100 3\nRESTORE-HELD 1\n" {
		t.Fatalf("held with no valid name: %q", got)
	}
	if got := mrhNames(t, s); got != "" {
		t.Fatalf("no valid name must leave no file: %q", got)
	}
	s.setRestoring(10, 100, 3, 0, nil)
	if got := mrhNames(t, s); got != "" {
		t.Fatalf("not held must leave no file: %q", got)
	}
	// A failed write: a non-empty directory where the temp file goes. The next publish, once it is gone, writes it.
	tmp := mrhNamesPath(s) + ".tmp"
	mlhMkdir(t, filepath.Join(tmp, "x"))
	s.setRestoring(10, 100, 3, 1, []string{mlhPkg})
	if _, err := os.Stat(mrhNamesPath(s)); err == nil {
		t.Fatal("a failed write left media.heldapps")
	}
	if err := os.RemoveAll(tmp); err != nil {
		t.Fatal(err)
	}
	s.setRestoring(11, 100, 3, 1, []string{mlhPkg})
	if got := mrhNames(t, s); got != mlhPkg+"\n" {
		t.Fatalf("the next publish must try the write again: %q", got)
	}
	s.setRestoring(100, 100, 0, 1, []string{mlhPkg})
	if got := mrhNames(t, s); got != "" {
		t.Fatalf("left 0 must remove media.heldapps: %q", got)
	}
}

// mrhAsk sends GET-MEDIA-HELD-APPS from a peer of uid to handleLogin(dest) and returns the whole reply.
func mrhAsk(t *testing.T, dest string, uid int) string {
	t.Helper()
	gatePeer(t, uid)
	cli, srv := net.Pipe()
	go func() { cli.Write([]byte("GET-MEDIA-HELD-APPS\n")) }()
	got := make(chan string, 1)
	go func() { b, _ := io.ReadAll(cli); got <- string(b) }()
	go func() { handleLogin(srv, dest); cli.Close() }()
	select {
	case s := <-got:
		return s
	case <-time.After(5 * time.Second):
		t.Fatal("GET-MEDIA-HELD-APPS: no reply within 5 s")
		return ""
	}
}

// Relay: the gate reads the valid lines whole, IDLE when there are none; a session caller is refused; the verb is a
// free read.
func TestMediaRestoreHeldRelay(t *testing.T) {
	dest := t.TempDir()
	p := filepath.Join(dest, "media.heldapps")
	if got := mrhAsk(t, dest, 10123); got != "IDLE\n" {
		t.Fatalf("no file: %q, want IDLE", got)
	}
	if err := os.WriteFile(p, []byte(mlhPkg+"\n../etc\n"+mrhPkg2+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, uid := range []int{10123, 0} {
		if got := mrhAsk(t, dest, uid); got != mlhPkg+"\n"+mrhPkg2+"\n" {
			t.Fatalf("peer %d: %q, want the two valid names", uid, got)
		}
	}
	for _, uid := range []int{gateRoamedA, -1} {
		if got := mrhAsk(t, dest, uid); got != "DENIED\n" {
			t.Fatalf("session peer %d: %q, want DENIED", uid, got)
		}
	}
	if err := os.WriteFile(p, []byte("not a pkg\n\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := mrhAsk(t, dest, 10123); got != "IDLE\n" {
		t.Fatalf("no valid line: %q, want IDLE", got)
	}
	if !gateOnlyCmd("GET-MEDIA-HELD-APPS") || !concurrentSafeCmd("GET-MEDIA-HELD-APPS") {
		t.Fatal("GET-MEDIA-HELD-APPS must be gate-only and a free read")
	}
}
