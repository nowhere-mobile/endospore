package main

// NWP-20270105-03: the cold lock removes the session's record base snapshot, $STATE/recsnap.<uid>, before the STOP and
// with no worker (dropRecSnapAtLock, coldlock_evict.go), so a coldsweep that answers busy cannot keep it past the CE
// eviction (RF-001 of NOWHERE-2462).

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The call sits in coldLockTeardown after the media sweep and before the STOP (LOCK) flag is published.
func TestRecSnapAtLock_RemovedBeforeTheStop(t *testing.T) {
	body := bootWakeFuncBody(t, "main.go", "coldLockTeardown")
	sweep := "\tcoldLockSweepMedia(dest, name, pass, uid)\n"
	call := "\tdropRecSnapAtLock(dest, uid)\n"
	lock := "\tpendingLockUID = uid"
	// The control: both anchors are in the teardown, so the order check below reads the right function.
	if !strings.Contains(body, sweep) || !strings.Contains(body, lock) {
		t.Fatalf("coldLockTeardown lacks an anchor (the media sweep %v, the LOCK flag %v)",
			strings.Contains(body, sweep), strings.Contains(body, lock))
	}
	if n := strings.Count(body, call); n != 1 {
		t.Fatalf("coldLockTeardown calls dropRecSnapAtLock %d time(s), want once", n)
	}
	if !bootWakeInOrder(body, sweep, call, lock) {
		t.Error("coldLockTeardown does not remove the record base snapshot after the media sweep and before the STOP")
	}
}

// Only $STATE/recsnap.<uid> of a numeric uid goes; a link there goes, never its target.
func TestRecSnapAtLock_RemovesOnlyItsUID(t *testing.T) {
	dest := t.TempDir()
	plant := func(rel string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Join(dest, rel), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dest, rel, "f"), []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	plant("recsnap.10/call")
	plant("recsnap.11/sms")
	plant("recsnap.1a")
	plant("11")
	if err := os.WriteFile(filepath.Join(dest, "beside"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	gone := func(rel string) bool {
		_, err := os.Lstat(filepath.Join(dest, rel))
		return os.IsNotExist(err)
	}
	logged := captureStderr(t, func() {
		for _, bad := range []string{"", "1a", "../x", "10/../11"} {
			dropRecSnapAtLock(dest, bad)
		}
	})
	for _, rel := range []string{"recsnap.10/call/f", "recsnap.11/sms/f", "recsnap.1a/f", "11/f", "beside"} {
		if gone(rel) {
			t.Fatalf("a non-numeric uid removed %s", rel)
		}
	}
	if logged != "" {
		t.Errorf("a non-numeric uid logged %q", logged)
	}
	dropRecSnapAtLock("", "10")
	if gone("recsnap.10/call/f") {
		t.Fatal("an empty dest removed something")
	}
	logged = captureStderr(t, func() { dropRecSnapAtLock(dest, "10") })
	if !gone("recsnap.10") {
		t.Error("recsnap.10 is still there")
	}
	for _, rel := range []string{"recsnap.11/sms/f", "recsnap.1a/f", "11/f", "beside"} {
		if gone(rel) {
			t.Errorf("the removal of user 10's snapshot removed %s", rel)
		}
	}
	if !strings.Contains(logged, "user 10: removed") || strings.Contains(logged, dest) {
		t.Errorf("the log %q lacks the uid and `removed`, or names a path", logged)
	}
	// Nothing there: no line.
	if logged = captureStderr(t, func() { dropRecSnapAtLock(dest, "10") }); logged != "" {
		t.Errorf("an absent snapshot logged %q", logged)
	}
	// A link: the link goes, the target and its file stay.
	outside := t.TempDir()
	if err := os.WriteFile(filepath.Join(outside, "keep"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(dest, "recsnap.10")); err != nil {
		t.Fatal(err)
	}
	dropRecSnapAtLock(dest, "10")
	if !gone("recsnap.10") {
		t.Error("the recsnap.10 link is still there")
	}
	if _, err := os.Stat(filepath.Join(outside, "keep")); err != nil {
		t.Errorf("the link's target lost its file: %v", err)
	}
}
