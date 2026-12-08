package main

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// NWP-20261218-02 (RF-004): odrestore's hand-back wait has no time bound (Chester 2026-11-25, option 2), so
// runWorkerHeld's absolute cap (7200 polls, 60 min) must not end it while the waiter is live. These cases run the real
// runWorkerHeld on a virtual clock: each poll's sleep is one tick, and the fake waiter rewrites media.holdwait and the
// progress line as od_hold_land_first does. The controls prove the cap and the stall check still bound everything else.

const hlcCap = 7200 // runWorkerHeld's hardCap

type hlcFake struct {
	dest      string
	lane      workerLane
	polls     int  // workerSleep calls = polls on this virtual clock
	answerAt  int  // the poll at which the fake roamd answers OK
	refresh   bool // the waiter rewrites media.holdwait at every poll
	beat      bool // the progress line changes at every poll
	waitStart int  // the poll at which the wait begins (0: at once)
	waitEnd   int  // the poll at which the wait ends and its record goes (0: at answerAt, in the same poll)
	open      bool // the wait ends on open-anyway: a media.holdopen line is there, and the waiter takes it
	started   bool
	answered  bool
	stops     int
}

func hlcSetup(t *testing.T, op string, answerAt int, refresh, beat bool) *hlcFake {
	t.Helper()
	resetLostStarts(t)
	resetAbandoned(t, nil)
	f := &hlcFake{dest: t.TempDir(), lane: laneFor(op), answerAt: answerAt, refresh: refresh, beat: beat}
	if f.lane.svc != laneRW.svc {
		t.Fatalf("control: op %q does not route to the RW lane", op)
	}
	prevTick, prevFast, prevWindow := workerTick, workerFastTick, workerFastWindow
	prevSleep, prevStart, prevState, prevStop := workerSleep, workerStart, workerState, workerStop
	t.Cleanup(func() {
		workerTick, workerFastTick, workerFastWindow = prevTick, prevFast, prevWindow
		workerSleep, workerStart, workerState, workerStop = prevSleep, prevStart, prevState, prevStop
	})
	workerTick, workerFastTick, workerFastWindow = time.Nanosecond, 0, 0
	res := filepath.Join(f.dest, f.lane.res)
	prog := filepath.Join(f.dest, f.lane.prog)
	hw := filepath.Join(f.dest, holdLandWaitFile)
	ho := filepath.Join(f.dest, "media.holdopen")
	workerSleep = func(time.Duration) {
		if f.stops > 0 { // the stop's own samples (NWP-20261219-01) are not the op's polls
			return
		}
		f.polls++
		if !f.started || f.answered {
			return
		}
		waitEnd := f.waitEnd
		if waitEnd == 0 {
			waitEnd = f.answerAt
		}
		if f.refresh && f.polls >= f.waitStart && f.polls < waitEnd {
			if err := writeAtomic(hw+".tmp", hw, []byte(fmt.Sprintf("com.example.hlc 3 3000 %d\n", 1700000000))); err != nil {
				t.Errorf("fake waiter: write holdwait: %v", err)
			}
			if f.open && f.polls == waitEnd-1 {
				if err := writeAtomic(ho+".tmp", ho, []byte("com.example.hlc\n")); err != nil { // HOLD-OPEN-NOW
					t.Errorf("fake verb: write holdopen: %v", err)
				}
			}
		}
		if f.polls == waitEnd {
			// the wait ended: the waiter removes its record (and the open-anyway line it acted on), then the
			// hand-back copy runs until answerAt
			os.Remove(hw)
			if f.open {
				if _, err := os.Stat(ho); err != nil {
					t.Errorf("fake waiter: no open-anyway line to act on: %v", err)
				}
				os.Remove(ho)
			}
		}
		if f.beat {
			if err := writeAtomic(prog+".tmp", prog, []byte(fmt.Sprintf("cutoff od %d\n", f.polls))); err != nil {
				t.Errorf("fake waiter: write prog: %v", err)
			}
		}
		if f.polls >= f.answerAt {
			os.Remove(hw)
			if err := writeAtomic(res+".tmp", res, []byte("OK\n")); err != nil {
				t.Errorf("fake roamd: write res: %v", err)
			}
			f.answered = true
		}
	}
	workerStart = func(string) {
		f.started = true
		os.Remove(filepath.Join(f.dest, f.lane.req)) // roamd's first act
		if err := os.WriteFile(prog, []byte("cutoff od 0\n"), 0o600); err != nil {
			t.Errorf("fake roamd: write prog: %v", err)
		}
	}
	workerState = func(string) string {
		if f.stops > 0 {
			return "stopped"
		}
		return "running"
	}
	workerStop = func(string) { f.stops++ }
	return f
}

func hlcRun(t *testing.T, f *hlcFake, op string) string {
	t.Helper()
	ch := make(chan string, 1)
	go func() {
		ch <- runWorkerHeld(f.lane, f.dest, op, "hlc-profile", "", "10", "", "", "", "", nil)
	}()
	select {
	case out := <-ch:
		return out
	case <-time.After(60 * time.Second):
		t.Fatal("runWorkerHeld did not return within 60s")
		return ""
	}
}

// A live hand-back wait outlasts the 7200-poll cap: the lander answers at poll 9000 and the op returns OK, not stopped.
func TestHoldLandWaitOutlastsTheCap(t *testing.T) {
	f := hlcSetup(t, "odrestore", 9000, true, true)
	out := hlcRun(t, f, "odrestore")
	if out != "OK" || f.stops != 0 {
		t.Fatalf("live hold wait past the cap: result=%q polls=%d stops=%d; want OK at poll 9000 with no stop", out, f.polls, f.stops)
	}
	if f.polls < 9000 {
		t.Fatalf("control: answered at poll %d, before the cap was crossed", f.polls)
	}
}

// RF-004: the wait ends (lands) at poll 8998 and its record goes; the hand-back copy then runs 2000 more polls and
// answers at poll 10998. The wait's polls are not counted against the cap, so the copy has its budget and the op
// returns OK with no stop. The reviewer's case (record gone two polls before the answer) is the 2-poll edge of this.
func TestHoldLandHandBackAfterALongWaitLands(t *testing.T) {
	for _, tc := range []struct {
		name             string
		waitEnd, answer  int
		wantOK           bool
		wantPolls, stops int
	}{
		{"record gone two polls before the answer", 8998, 9000, true, 9000, 0},
		{"a 2000-poll copy after the wait", 8998, 10998, true, 10998, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := hlcSetup(t, "odrestore", tc.answer, true, true)
			f.waitEnd = tc.waitEnd
			out := hlcRun(t, f, "odrestore")
			if out != "OK" || f.stops != 0 || f.polls != tc.wantPolls {
				t.Fatalf("hand-back after a landed wait: result=%q polls=%d stops=%d; want OK at poll %d with no stop", out, f.polls, f.stops, tc.wantPolls)
			}
		})
	}
}

// RF-004, open-anyway: the user opens the app early at poll 8998 (a media.holdopen line, taken by the waiter), the
// record goes, and the hand-back copy answers at poll 10998: OK, no stop.
func TestHoldLandHandBackAfterALongWaitOpenAnyway(t *testing.T) {
	f := hlcSetup(t, "odrestore", 10998, true, true)
	f.waitEnd, f.open = 8998, true
	out := hlcRun(t, f, "odrestore")
	if out != "OK" || f.stops != 0 || f.polls != 10998 {
		t.Fatalf("hand-back after open-anyway: result=%q polls=%d stops=%d; want OK at poll 10998 with no stop", out, f.polls, f.stops)
	}
	if _, ok := hlsRead(f.dest, "media.holdopen"); ok {
		t.Fatal("control: the open-anyway line was not taken")
	}
}

// RF-004 control: the wait's polls are excluded, not the cap lifted. The op runs 1000 polls before its wait begins,
// waits 8000 polls, and its copy never answers: the cap ends it after 7200 non-wait polls, at poll 15200 (1000 + 8000 +
// 6200), with one stop. The copy after a wait stays bounded by what was left of the 60 min.
func TestHoldLandCapStillBoundsTheCopyAfterAWait(t *testing.T) {
	f := hlcSetup(t, "odrestore", 1<<30, true, true)
	f.waitStart, f.waitEnd = 1000, 9000
	out := hlcRun(t, f, "odrestore")
	// holdLandWaiting reads the record one poll after the waiter wrote it, so the counted wait is waitEnd-waitStart
	// polls, shifted by one: allow one poll either side.
	want := 1000 + 8000 + (hlcCap - 1000)
	if out != "ERR-TIMEOUT" || f.stops != 1 || f.polls < want-1 || f.polls > want+1 {
		t.Fatalf("copy after a wait never answers: result=%q polls=%d stops=%d; want ERR-TIMEOUT at poll %d (+-1) with one stop", out, f.polls, f.stops, want)
	}
}

// Without a wait record the cap still ends a progressing odrestore at poll 7200.
func TestHoldLandCapStandsWithoutAWait(t *testing.T) {
	f := hlcSetup(t, "odrestore", 9000, false, true)
	out := hlcRun(t, f, "odrestore")
	if out != "ERR-TIMEOUT" || f.polls != hlcCap || f.stops != 1 {
		t.Fatalf("no hold wait: result=%q polls=%d stops=%d; want ERR-TIMEOUT at poll %d with one stop", out, f.polls, f.stops, hlcCap)
	}
}

// A stale record (a killed waiter's, not rewritten) does not lift the cap.
func TestHoldLandCapStandsOnAStaleRecord(t *testing.T) {
	f := hlcSetup(t, "odrestore", 9000, false, true)
	hw := filepath.Join(f.dest, holdLandWaitFile)
	if err := os.WriteFile(hw, []byte("com.example.hlc 3 3000 1700000000\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-time.Minute)
	if err := os.Chtimes(hw, old, old); err != nil {
		t.Fatal(err)
	}
	if holdLandWaiting(f.dest) {
		t.Fatal("control: a record one minute old reads as a live wait")
	}
	out := hlcRun(t, f, "odrestore")
	if out != "ERR-TIMEOUT" || f.polls != hlcCap {
		t.Fatalf("stale hold record: result=%q polls=%d; want ERR-TIMEOUT at poll %d", out, f.polls, hlcCap)
	}
}

// A live record lifts the cap for odrestore ONLY: another op on the same lane is still cut at poll 7200.
func TestHoldLandCapStandsForOtherOps(t *testing.T) {
	f := hlcSetup(t, "materializeapp", 9000, true, true)
	out := hlcRun(t, f, "materializeapp")
	if out != "ERR-TIMEOUT" || f.polls != hlcCap {
		t.Fatalf("materializeapp with a live hold record: result=%q polls=%d; want ERR-TIMEOUT at poll %d", out, f.polls, hlcCap)
	}
}

// The stall check still ends a live wait whose progress stops changing: roamStallTicks polls, then the give-up stops
// the instance and clears its record.
func TestHoldLandStallStillEndsAWait(t *testing.T) {
	f := hlcSetup(t, "odrestore", 9000, true, false)
	out := hlcRun(t, f, "odrestore")
	if out != "ERR-TIMEOUT" || f.stops != 1 || f.polls > roamStallTicks+1 {
		t.Fatalf("stalled hold wait: result=%q polls=%d stops=%d; want ERR-TIMEOUT within %d polls and one stop", out, f.polls, f.stops, roamStallTicks+1)
	}
	if _, ok := hlsRead(f.dest, holdLandWaitFile); ok {
		t.Fatal("stalled hold wait: media.holdwait left after the stop")
	}
}

// holdLandWaiting reads only a fresh regular file.
func TestHoldLandWaitingEdges(t *testing.T) {
	d := t.TempDir()
	if holdLandWaiting(d) {
		t.Fatal("no record reads as a live wait")
	}
	hw := filepath.Join(d, holdLandWaitFile)
	if err := os.Mkdir(hw, 0o700); err != nil {
		t.Fatal(err)
	}
	if holdLandWaiting(d) {
		t.Fatal("a directory named media.holdwait reads as a live wait")
	}
	os.Remove(hw)
	if err := os.Symlink(filepath.Join(d, "elsewhere"), hw); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(d, "elsewhere"), []byte("x 1 1 1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if holdLandWaiting(d) {
		t.Fatal("a symlink named media.holdwait reads as a live wait")
	}
	os.Remove(hw)
	if err := os.WriteFile(hw, []byte("x 1 1 1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if !holdLandWaiting(d) {
		t.Fatal("a fresh record does not read as a live wait")
	}
}
