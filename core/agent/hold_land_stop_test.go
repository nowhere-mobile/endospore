package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// NWP-20261218-02: an odrestore's hand-back wait killed by the give-up's ctl.stop cannot remove its own
// media.holdwait. These cases run the real give-up (runWorkerHeld -> stopAbandonedWorker, worker_stop_test.go's fake
// init) and check the state dir the HOLD-WAIT and HOLD-OPEN-NOW verbs read afterwards.

const hlsPkg = "com.example.holdland"
const hlsOther = "org.example.other"

func hlsPlant(t *testing.T, dest string) {
	t.Helper()
	files := map[string]string{
		"media.holdwait":  hlsPkg + " 3 3000 1700000000\n",
		"media.holdfirst": hlsOther + "\n" + hlsPkg + "\n",
		"media.holdopen":  hlsPkg + "\n" + hlsOther + "\n",
	}
	for n, c := range files {
		if err := os.WriteFile(filepath.Join(dest, n), []byte(c), 0o600); err != nil {
			t.Fatal(err)
		}
	}
}

func hlsRead(dest, name string) (string, bool) {
	b, err := os.ReadFile(filepath.Join(dest, name))
	return string(b), err == nil
}

// The stopped instance's wait record goes: HOLD-WAIT then answers NONE, and no open request is left for a waiter
// that is gone. The other package's lines stay.
func TestHoldLandStopClearsTheWaitRecord(t *testing.T) {
	resetAbandoned(t, nil)
	f := abFakeInit(t, wsPlan())
	s := wsInstallStop(t, f, 0)
	hlsPlant(t, f.dest)
	logs := wsGiveUp(t, f, s)
	if _, ok := hlsRead(f.dest, "media.holdwait"); ok {
		t.Errorf("media.holdwait survives the stop: HOLD-WAIT would answer WAITING for a wait that no longer exists")
	}
	if got, _ := hlsRead(f.dest, "media.holdfirst"); got != hlsOther+"\n" {
		t.Errorf("media.holdfirst after the stop = %q, want only the other package's line", got)
	}
	if got, _ := hlsRead(f.dest, "media.holdopen"); got != hlsOther+"\n" {
		t.Errorf("media.holdopen after the stop = %q, want only the other package's line", got)
	}
	const want = "od hold-land: stopped with the instance, wait record cleared, 2 request line(s) dropped"
	if !strings.Contains(logs, want) {
		t.Errorf("count line missing from log:\n%s", logs)
	}
	if strings.Contains(logs, "example") {
		t.Errorf("the log names a package:\n%s", logs)
	}
	ents, _ := os.ReadDir(f.dest)
	for _, e := range ents {
		if strings.HasPrefix(e.Name(), ".media.") {
			t.Errorf("a temp file is left in the state dir: %s", e.Name())
		}
	}
}

// While init has not stopped the instance, the waiter may still run and rewrite its record: nothing is cleared.
func TestHoldLandStopKeepsTheRecordWhileTheInstanceRuns(t *testing.T) {
	resetAbandoned(t, nil)
	f := abFakeInit(t, wsPlan())
	s := wsInstallStop(t, f, -1)
	hlsPlant(t, f.dest)
	logs := wsGiveUp(t, f, s)
	if _, ok := hlsRead(f.dest, "media.holdwait"); !ok {
		t.Errorf("media.holdwait was removed while the instance still ran")
	}
	if strings.Contains(logs, "od hold-land:") {
		t.Errorf("a hold-land line while the instance still ran:\n%s", logs)
	}
}

// No wait record: nothing changes and no line is logged.
func TestHoldLandStopWithoutARecord(t *testing.T) {
	dest := t.TempDir()
	if err := os.WriteFile(filepath.Join(dest, "media.holdopen"), []byte(hlsPkg+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	var n int
	logs := captureStderr(t, func() { n = clearHoldLandAfterStop(dest) })
	if n != -1 || logs != "" {
		t.Errorf("clearHoldLandAfterStop with no record = %d, log %q; want -1 and no line", n, logs)
	}
	if got, _ := hlsRead(dest, "media.holdopen"); got != hlsPkg+"\n" {
		t.Errorf("media.holdopen changed without a wait record: %q", got)
	}
}

// A file left with no line is removed, and a malformed record drops no line.
func TestHoldLandStopEdges(t *testing.T) {
	dest := t.TempDir()
	os.WriteFile(filepath.Join(dest, "media.holdwait"), []byte(hlsPkg+" 1 1 1\n"), 0o600)
	os.WriteFile(filepath.Join(dest, "media.holdfirst"), []byte(hlsPkg+"\n"), 0o600)
	captureStderr(t, func() { clearHoldLandAfterStop(dest) })
	if _, ok := hlsRead(dest, "media.holdfirst"); ok {
		t.Errorf("media.holdfirst with only the stopped package's line was not removed")
	}
	os.WriteFile(filepath.Join(dest, "media.holdwait"), []byte("../x 1 1 1\n"), 0o600)
	os.WriteFile(filepath.Join(dest, "media.holdopen"), []byte("../x\n"), 0o600)
	captureStderr(t, func() { clearHoldLandAfterStop(dest) })
	if _, ok := hlsRead(dest, "media.holdwait"); ok {
		t.Errorf("a malformed media.holdwait was not removed")
	}
	if got, _ := hlsRead(dest, "media.holdopen"); got != "../x\n" {
		t.Errorf("a malformed record dropped a line: %q", got)
	}
}
