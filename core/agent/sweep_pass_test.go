package main

import (
	"testing"
	"time"
)

// NWP-20261216-05: SWEEP-PASS records when a sweep pass began, and GET-SWEEP-PASS answers "PASS <seconds>" or
// "NONE", so the gate's kick check can tell a start that never ran from a pass that found nothing to do.

// sweepPassState saves and clears the pass record and pins the clock to *at; the cleanup restores all of it.
func sweepPassState(t *testing.T) *time.Time {
	t.Helper()
	sweepState(t)
	at := new(time.Time)
	*at = time.Now()
	pendingReapMu.Lock()
	pa, pe, pw := sweepPassAt, sweepPassEpoch, odWindowEpoch
	sweepPassAt, sweepPassEpoch = time.Time{}, 0
	pendingReapMu.Unlock()
	pn := sweepPassNow
	sweepPassNow = func() time.Time { return *at }
	t.Cleanup(func() {
		sweepPassNow = pn
		pendingReapMu.Lock()
		sweepPassAt, sweepPassEpoch, odWindowEpoch = pa, pe, pw
		pendingReapMu.Unlock()
	})
	return at
}

func TestSweepPassNone(t *testing.T) {
	sweepPassState(t)
	if got := evictConn(t, t.TempDir(), "GET-SWEEP-PASS\n"); got != "NONE" {
		t.Errorf("GET-SWEEP-PASS before any pass replied %q, want NONE", got)
	}
}

func TestSweepPassRecorded(t *testing.T) {
	at := sweepPassState(t)
	d := t.TempDir()
	if got := evictConn(t, d, "SWEEP-PASS\n"); got != "OK" {
		t.Fatalf("SWEEP-PASS replied %q, want OK", got)
	}
	if got := evictConn(t, d, "GET-SWEEP-PASS\n"); got != "PASS 0" {
		t.Errorf("GET-SWEEP-PASS right after a pass began replied %q, want PASS 0", got)
	}
	*at = at.Add(42*time.Second + 900*time.Millisecond)
	if got := evictConn(t, d, "GET-SWEEP-PASS\n"); got != "PASS 42" {
		t.Errorf("GET-SWEEP-PASS 42.9 s after a pass began replied %q, want PASS 42 (whole seconds)", got)
	}
	// A later pass replaces the record.
	if got := evictConn(t, d, "SWEEP-PASS\n"); got != "OK" {
		t.Fatalf("the second SWEEP-PASS replied %q, want OK", got)
	}
	*at = at.Add(3 * time.Second)
	if got := evictConn(t, d, "GET-SWEEP-PASS\n"); got != "PASS 3" {
		t.Errorf("GET-SWEEP-PASS 3 s after the second pass replied %q, want PASS 3", got)
	}
	// GET-SWEEP is unchanged: a pass is not a lease.
	if got := evictConn(t, d, "GET-SWEEP\n"); got != "NONE" {
		t.Errorf("GET-SWEEP after SWEEP-PASS alone replied %q, want NONE (SWEEP-PASS takes no lease)", got)
	}
}

func TestSweepPassSessionReset(t *testing.T) {
	sweepPassState(t)
	d := t.TempDir()
	if got := evictConn(t, d, "SWEEP-PASS\n"); got != "OK" {
		t.Fatalf("SWEEP-PASS replied %q, want OK", got)
	}
	resetOdWindow() // the session boundary that clears autoSweepBegan
	if got := evictConn(t, d, "GET-SWEEP-PASS\n"); got != "NONE" {
		t.Errorf("GET-SWEEP-PASS after the session reset replied %q, want NONE (a pass of the old session "+
			"would tell the next session's kick check that its sweep ran)", got)
	}
	if got := evictConn(t, d, "SWEEP-PASS\n"); got != "OK" {
		t.Fatalf("SWEEP-PASS after the reset replied %q, want OK", got)
	}
	if got := evictConn(t, d, "GET-SWEEP-PASS\n"); got != "PASS 0" {
		t.Errorf("GET-SWEEP-PASS after a pass of the new session replied %q, want PASS 0", got)
	}
}

func TestSweepPassAgeClockBack(t *testing.T) {
	now := time.Now()
	if age, ok := sweepPassAge(now, now.Add(time.Second), 1, 1); !ok || age != 0 {
		t.Errorf("a pass 1 s in the future read (%d, %v), want (0, true)", age, ok)
	}
}

func TestSweepPassLockFree(t *testing.T) {
	sweepPassState(t)
	for _, verb := range []string{"SWEEP-PASS", "GET-SWEEP-PASS"} {
		if !concurrentSafeCmd(verb) {
			t.Errorf("%s is serialised on sessionMu", verb)
		}
	}
	d := t.TempDir()
	sessionMu.Lock() // a materialise in progress
	defer sessionMu.Unlock()
	for _, verb := range []string{"SWEEP-PASS", "GET-SWEEP-PASS"} {
		done := make(chan string, 1)
		go func(v string) { done <- evictConn(t, d, v+"\n") }(verb)
		select {
		case got := <-done:
			if got != "OK" && got != "PASS 0" {
				t.Errorf("%s replied %q", verb, got)
			}
		case <-time.After(3 * time.Second):
			t.Fatalf("%s waited on the session lock a materialise holds", verb)
		}
	}
}
