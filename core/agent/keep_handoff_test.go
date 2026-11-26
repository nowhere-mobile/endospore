package main

// NWP-20261122-21: THE KEEP-LIST HANDOFF (unfetched_fetch.go). The vault restore signals once its keep list is final;
// a #de restore started beside it waits for that signal before it reads the list.

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// The vault creates the ready file, and the keep list is already complete on disk when the file appears: a reader that
// sees the signal never reads a partial keep list. Both the skip-on restore (after pass 1) and the skip-off restore
// (after the whole restore) signal.
func TestKeepHandoff_VaultSignalsWithTheKeepListFinal(t *testing.T) {
	cases := []struct {
		name string
		set  func(t *testing.T, dir string)
	}{
		{"skipon", func(t *testing.T, dir string) {}},
		{"skipoff", func(t *testing.T, dir string) { t.Setenv("NOWHERE_PARK_SHIPPED", "") }},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			ready := filepath.Join(t.TempDir(), "keep-ready")
			files := ufFiles()
			var sawReady, keepWhole atomic.Bool
			stop := make(chan struct{})
			done := make(chan struct{})
			var keepPath atomic.Value
			go func() {
				defer close(done)
				for {
					// Look for the file before looking at stop, so a restore that ends between two polls is still seen.
					if _, err := os.Stat(ready); err == nil {
						sawReady.Store(true)
						if p, ok := keepPath.Load().(string); ok {
							b, err := os.ReadFile(p)
							keepWhole.Store(err == nil && bytes.Equal(b, ufKeep()))
						}
						return
					}
					select {
					case <-stop:
						return
					default:
					}
					time.Sleep(time.Millisecond)
				}
			}()
			_, _ = ufRestoreWith(t, "ufkhsig"+c.name, files, func(t *testing.T, dir string) {
				keepPath.Store(os.Getenv("NOWHERE_PARK_KEEP"))
				t.Setenv("NOWHERE_KEEP_READY", ready)
				c.set(t, dir)
			})
			close(stop)
			<-done
			if _, err := os.Stat(ready); err != nil {
				t.Fatalf("the vault restore did not create the ready file: %v", err)
			}
			if !sawReady.Load() || !keepWhole.Load() {
				t.Errorf("the ready file appeared before the keep list was complete (seen %v, whole %v)", sawReady.Load(), keepWhole.Load())
			}
		})
	}
}

// A restore with NOWHERE_KEEP_WAIT set does not read the keep list until the ready file exists. The keep list here
// appears only just before the signal, so a restore that read it early would find no keep file and skip nothing.
func TestKeepHandoff_DEWaitsForTheVaultsKeepList(t *testing.T) {
	ext := t.TempDir()
	keep := filepath.Join(ext, "nowhere-appkeep")
	ready := filepath.Join(ext, "keep-ready")
	files := ufFiles()
	delete(files, chooserPkg+"/files/nowhere-appkeep") // #de never holds the keep list: the vault does
	const delay = 300 * time.Millisecond
	go func() {
		time.Sleep(delay)
		os.WriteFile(keep, ufKeep(), 0o600)
		os.WriteFile(ready, nil, 0o600)
	}()
	t0 := time.Now()
	e, out := ufRestoreWith(t, "ufkhwait#de", files, func(t *testing.T, dir string) {
		t.Setenv("NOWHERE_PARK_KEEP", keep)
		t.Setenv("NOWHERE_UNFETCHED_LIST", filepath.Join(dir, odUnfetchedDE))
		t.Setenv("NOWHERE_KEEP_WAIT", ready)
	})
	if took := time.Since(t0); took < delay {
		t.Errorf("the restore returned after %s, before the keep list was ready (%s)", took, delay)
	}
	de := ufReadList(t, filepath.Join(e.dir, odUnfetchedDE))
	if len(de) != 3 || !de[ufOD] || !de[ufAuto] || !de[ufBoth] {
		t.Errorf("unfetched.de = %v, want the three parked packages the vault's keep list names", de)
	}
	if !strings.Contains(out, "for the vault's keep list (NWP-20261122-21)") {
		t.Errorf("no wait line:\n%s", out)
	}
	for _, p := range []string{ufOD, ufAuto, ufBoth} {
		if strings.Contains(out, p) {
			t.Errorf("the restore output names package %s", p)
		}
	}
}

// A wait that runs out skips nothing, even with a readable keep list on disk: every package is fetched.
func TestKeepHandoff_WaitThatRunsOutSkipsNothing(t *testing.T) {
	oldMax, oldPoll := keepWaitMax, keepWaitPoll
	keepWaitMax, keepWaitPoll = 200*time.Millisecond, 10*time.Millisecond
	t.Cleanup(func() { keepWaitMax, keepWaitPoll = oldMax, oldPoll })
	ext := t.TempDir()
	keep := filepath.Join(ext, "nowhere-appkeep")
	if err := os.WriteFile(keep, ufKeep(), 0o600); err != nil {
		t.Fatal(err)
	}
	files := ufFiles()
	delete(files, chooserPkg+"/files/nowhere-appkeep")
	e, out := ufRestoreWith(t, "ufkhtimeout#de", files, func(t *testing.T, dir string) {
		t.Setenv("NOWHERE_PARK_KEEP", keep)
		t.Setenv("NOWHERE_UNFETCHED_LIST", filepath.Join(dir, odUnfetchedDE))
		t.Setenv("NOWHERE_KEEP_WAIT", filepath.Join(ext, "never"))
	})
	ufAssertNothingSkipped(t, e, files)
	if !strings.Contains(out, "keep list was not ready after") || !strings.Contains(out, "nothing skipped") {
		t.Errorf("no ran-out line:\n%s", out)
	}
}

// Neither variable set: no ready file is made anywhere and nothing waits (the restore's behaviour before this slice).
func TestKeepHandoff_UnsetIsANoOp(t *testing.T) {
	t.Setenv("NOWHERE_KEEP_READY", "")
	t.Setenv("NOWHERE_KEEP_WAIT", "")
	if !keepReadyWait("p") {
		t.Errorf("an unset wait did not return at once")
	}
	keepReadySignal("p") // must not create anything or fail
}
