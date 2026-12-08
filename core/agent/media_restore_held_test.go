package main

// NWP-20261218-03: mediad publishes RESTORE-HELD <apps> beside the RESTORING line when every rel left is a held one (its
// app parked until its hand-back), <apps> the count of distinct parked apps, never a package name. The backlog row is
// "All of shared storage restores after the gate, not only the six user-media folders": on lynx 2026-11-25 the notice
// read "6 MB / 6 MB" with a full bar for six minutes because the last rel was a parked app's held file.
// TestMediaRestoreHeld, the cases test-media-restore-held.sh runs and mutates. No test sleeps: the sleep seam ends it.

import (
	"errors"
	"fmt"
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

// mrhWired runs r through a bgLander on a progress-writing server, records each onHeld value and the progress file
// at each sleep, and returns them with the server.
func mrhWired(t *testing.T, r *mlRun) (held *[]int, snaps *[]string, s *mediaServer, l *bgLander) {
	t.Helper()
	held, snaps = &[]int{}, &[]string{}
	s, state := mbrProg(t)
	l = newBgLander(state, r.in.dest, nil, r.m, s)
	sleep := r.in.sleep
	r.in = l.wire(r.in)
	r.in.sleep = func(d time.Duration) bool {
		b, _ := os.ReadFile(s.progPath)
		*snaps = append(*snaps, string(b))
		return sleep(d)
	}
	wired := r.in.onAllHeld
	r.in.onAllHeld = func(n int) {
		*held = append(*held, n)
		if wired != nil { // a mutant that does not wire it must fail an assertion, not panic the binary
			wired(n)
		}
	}
	return held, snaps, s, l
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
	s.setRestoring(10, 100, 3, 2)
	if got := mbrReadProg(t, s); got != "RESTORING 10 100 3\nRESTORE-HELD 2\n" {
		t.Fatalf("held: %q", got)
	}
	s.setRestoreWaiting(true)
	if got := mbrReadProg(t, s); got != "RESTORING 10 100 3\nRESTORE-WAITING\nRESTORE-HELD 2\n" {
		t.Fatalf("held and waiting: %q", got)
	}
	s.setRestoreWaiting(false)
	s.setRestoring(10, 100, 3, 0)
	if got := mbrReadProg(t, s); got != "RESTORING 10 100 3\n" {
		t.Fatalf("not held: %q", got)
	}

	s.setRestoring(10, 100, 3, 1)
	s.progMu.Lock()
	s.dmg = map[string]string{"j": "bad.jpg"}
	s.progMu.Unlock()
	s.setRestoring(100, 100, 0, 1)
	if got := mbrReadProg(t, s); got != "DAMAGED 1 bad.jpg\n" {
		t.Fatalf("left 0 must drop RESTORING and RESTORE-HELD: %q", got)
	}
	if s.restoring.heldApps != 0 {
		t.Fatalf("left 0 must clear the held count, it holds %d", s.restoring.heldApps)
	}
	s.progMu.Lock()
	s.dmg = nil
	s.progMu.Unlock()
	s.setRestoring(100, 100, 0, 1)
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
	held, snaps, s, l := mrhWired(t, r)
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
	l.finish()
	if _, err := os.Stat(s.progPath); !os.IsNotExist(err) {
		t.Fatalf("finish must drop RESTORING and RESTORE-HELD: %v", err)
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
	held, snaps, _, _ := mrhWired(t, r)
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
}

// Returns: pass 1 ends with the only rel held. The app's hand-back then moves its dir to the canonical path and
// removes the hold, so pass 2 must fetch the rel: onHeld says 0 before that fetch, and the line is gone at the sleep.
func TestMediaRestoreHeldReturns(t *testing.T) {
	r := mlhNew(t, mlhData)
	r.in.ref = "mrhreturns"
	dest := r.in.dest
	mlhMkdir(t, filepath.Join(mlhHoldPkg(dest, "data"), "files"))
	var atFetch []int
	held, snaps, _, _ := mrhWired(t, r)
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
	l.onAllHeld(1)
	want := fmt.Sprintf("RESTORING 0 %d 1\nRESTORE-HELD 1\n", mrhTotal(r.m, mlhData))
	if got := mbrReadProg(t, s); got != want {
		t.Fatalf("held: %q, want %q", got, want)
	}
	l.Stop()
	l.onAllHeld(3)
	if got := mbrReadProg(t, s); got != want {
		t.Fatalf("onHeld after Stop published: %q", got)
	}
	if l.heldApps != 0 {
		t.Fatalf("Stop kept the held count %d", l.heldApps)
	}
}
