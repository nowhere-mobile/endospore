package main

import (
	"testing"
	"time"
)

// NWP-20270102-22 (RF-003, RF-004), backlog row "Back up now in Profile › Data shows its start, its progress and its
// refusals off-screen": the daemon facts the chooser's BackupNowReply.startedVerdict and endedUnlanded read. A manual
// save that fails never sets SEAL-STATUS's FAILED, so SEAL-STATUS answers a bare DONE; SEAL-DELTA carries the cause as
// its verdict and the save's announce second as lastStart; and the landed stamp (GET-SEAL-LANDED) stays below that
// second. A manual save that lands moves the stamp to its announce second. Each test signs in its own local profile.

// qbvManual runs a manual save's claim, its bookkeeping with out as the worker's verdict, and its release, as
// handleBackup's goroutine does. It returns the save's announce second.
func qbvManual(t *testing.T, out string) int64 {
	t.Helper()
	pendingReapMu.Lock()
	sealInFlight = true
	sealRunKind, sealRunAt = "manual", time.Now()
	start := markSealStarted()
	sealProg, sealPartial = "", ""
	pendingReapMu.Unlock()
	manualSaveDone(out, map[string]int64{"vault": 100}, start)
	endManualSealRun()
	return start
}

func TestQueuedManualSaveFailureReadsDone(t *testing.T) {
	dest := sdrunSetup(t, "qbv-nocredit")
	landed := lastLandedSealStartedAt.Load()
	t.Cleanup(func() { lastLandedSealStartedAt.Store(landed) })
	lastLandedSealStartedAt.Store(900)
	for _, c := range []struct{ out, verdict string }{
		{"ERR-NOCREDIT", "nocredit"},
		{"ERR-REFUSED", "refused"},
		{"ERR-PUSH", "fail"},
	} {
		start := qbvManual(t, c.out)
		if got := composeSealStatus(dest); len(got) != 1 || got[0] != "DONE" {
			t.Errorf("%s: SEAL-STATUS = %q, want a bare DONE (a manual save's failure never sets FAILED)", c.out, got)
		}
		m := sdrunReply(t, dest)
		if m["verdict"] != c.verdict {
			t.Errorf("%s: SEAL-DELTA verdict = %v, want %q", c.out, m["verdict"], c.verdict)
		}
		if ls, _ := m["lastStart"].(float64); int64(ls) != start {
			t.Errorf("%s: SEAL-DELTA lastStart = %v, want the save's announce second %d", c.out, m["lastStart"], start)
		}
		sdrunAbsent(t, m, "run", "runStart")
		if got := lastLandedSealStartedAt.Load(); got != 900 {
			t.Errorf("%s: landed stamp = %d, want 900 (a failed save never moves it)", c.out, got)
		}
	}
}

func TestQueuedManualSaveLandingMovesStamp(t *testing.T) {
	dest := sdrunSetup(t, "qbv-landed")
	landed := lastLandedSealStartedAt.Load()
	t.Cleanup(func() { lastLandedSealStartedAt.Store(landed) })
	lastLandedSealStartedAt.Store(900)
	start := qbvManual(t, "OK")
	if got := composeSealStatus(dest); len(got) != 1 || got[0] != "DONE" {
		t.Errorf("SEAL-STATUS = %q, want DONE", got)
	}
	if got := lastLandedSealStartedAt.Load(); got != start {
		t.Errorf("landed stamp = %d, want the save's announce second %d", got, start)
	}
	if m := sdrunReply(t, dest); m["verdict"] != "ok" {
		t.Errorf("SEAL-DELTA verdict = %v, want ok", m["verdict"])
	}
}
