package main

import (
	"bufio"
	"bytes"
	"fmt"
	"math/rand"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// NWP-20270107-25: CLAIM-LEFTOVER (claim_leftover.go), the gate's question before it removes a user outside the sign-out's
// queue. An OK means that no save of the user runs and none starts, so a removal cannot shorten the stored copy. The
// claims, the lane, the queue and the announce are package-global, so nothing here is parallel.

// clReset clears everything CLAIM-LEFTOVER reads or writes in RAM, and clears it again at cleanup. Every request waits
// at most wait for the slot.
func clReset(t *testing.T, wait time.Duration) {
	t.Helper()
	rwLaneFree(t)
	ropReapReset(t)
	resetAbandoned(t, nil)
	oldWait := leftoverClaimWait
	leftoverClaimWait = wait
	reset := func() {
		pendingReapMu.Lock()
		pendingLockUID = ""
		sealInFlight, sealRunKind = false, ""
		leftoverClaims = map[string]*leftoverClaim{}
		pendingReapMu.Unlock()
		logoffMu.Lock()
		logoffUID = ""
		logoffMu.Unlock()
		coldLockMu.Lock()
		coldLockRunning, coldLockUID = false, ""
		coldLockMu.Unlock()
	}
	reset()
	t.Cleanup(func() { reset(); leftoverClaimWait = oldWait })
}

// clHold takes the RW slot as op, as a running op does, and returns the release. The release may be called twice.
func clHold(t *testing.T, op string) (release func()) {
	t.Helper()
	laneRW.slot <- struct{}{}
	setRWHolder(op)
	held := true
	release = func() {
		if held {
			held = false
			setRWHolder("")
			<-laneRW.slot
		}
	}
	t.Cleanup(release)
	return release
}

func clAnnounce(kind string) {
	pendingReapMu.Lock()
	sealRunKind, sealRunAt = kind, time.Now()
	pendingReapMu.Unlock()
}

// clAsk starts one request beside the test and returns the channel its answer comes on.
func clAsk(dest, uid string) chan string {
	got := make(chan string, 1)
	go func() { got <- claimLeftover(dest, uid, true) }()
	return got
}

// clAnswer waits for an answer, with a hang guard.
func clAnswer(t *testing.T, got chan string, what string) string {
	t.Helper()
	select {
	case s := <-got:
		return s
	case <-time.After(20 * time.Second):
		t.Fatalf("%s: no answer within 20 s (hang guard)", what)
		return ""
	}
}

// clWaiting waits until n requests for uid wait for a save.
func clWaiting(t *testing.T, uid string, n int) {
	t.Helper()
	smWait(t, "a request for user "+uid+" to wait", func() bool {
		pendingReapMu.Lock()
		defer pendingReapMu.Unlock()
		c := leftoverClaims[uid]
		return c != nil && c.waiting == n
	})
}

// clSilent fails when an answer comes within 150 ms.
func clSilent(t *testing.T, got chan string, why string) {
	t.Helper()
	select {
	case s := <-got:
		t.Fatalf("answered %q %s", s, why)
	case <-time.After(150 * time.Millisecond):
	}
}

func clWantClaim(t *testing.T, uid string, want bool, when string) {
	t.Helper()
	if got := leftoverClaimed(uid); got != want {
		t.Errorf("%s: user %s claimed = %v, want %v", when, uid, got, want)
	}
}

// TestClaimLeftover_TheStoredCopyStaysWhole: a real push of 30 files. The claim comes at one piece of the walk, and as
// soon as its stop request stands every file is deleted, as Android's removal deletes them. The stored copy is never a
// short one: a stopped push leaves the copy before it, and a push that had read its last piece stores all 30.
func TestClaimLeftover_TheStoredCopyStaysWhole(t *testing.T) {
	const files, size, name, pass = 30, 300 * 1024, "claimleftoverwhole", "claim leftover whole horse battery"
	const trialName = "claimleftovertrial"
	clReset(t, 20*time.Second)
	sealStopSetup(t, true)
	t.Setenv("GATEWAY_URL", "")
	t.Setenv("S3_ACCESS_KEY", "")
	t.Setenv("NOWHERE_CARRY_ESSENTIAL", "1") // as on the phone: a piece never holds two files
	blobCache, contentCache = nil, nil
	base := newHTTPStore(t)
	createVault(base, name, pass)
	createVault(base, trialName, pass)
	h := newHandset(t, base, name, pass)
	t.Setenv("NOWHERE_STATE", h.state)

	rel := func(i int) string {
		return filepath.Join("data", "org.example.claimleftover", "files", fmt.Sprintf("kept-%02d.bin", i))
	}
	gens := make([][files][]byte, 0, 6)
	write := func(gen int64) {
		rng := rand.New(rand.NewSource(gen))
		var g [files][]byte
		for i := range g {
			g[i] = make([]byte, size)
			rng.Read(g[i])
			h.put(rel(i), string(g[i]))
		}
		gens = append(gens, g)
	}
	// stored returns how many files the stored copy holds and which generation all of them are, -1 when they are mixed.
	stored := func() (n, gen int) {
		_, dst := restoreManifest(t, base, name, pass)
		gen = -2
		for i := 0; i < files; i++ {
			b, err := os.ReadFile(filepath.Join(dst, rel(i)))
			if err != nil {
				continue
			}
			n++
			of := -1
			for g := range gens {
				if bytes.Equal(b, gens[g][i]) {
					of = g
				}
			}
			if gen == -2 {
				gen = of
			} else if gen != of {
				gen = -1
			}
		}
		return n, gen
	}

	// trial returns how many pieces the files that stand now make: a whole save of them to a profile of its own, on a
	// handset of its own. The content decides where a file is cut, so the number differs between generations.
	trial := newHandset(t, base, trialName, pass)
	trial.work = h.work
	count := func() (n int) {
		os.Remove(filepath.Join(h.state, sealStopFile))
		sealChunkDispatchHook = func() { n++ }
		if why := trial.seal(""); why != "" {
			t.Fatalf("fixture: the trial save did not land: %s", why)
		}
		if n < files {
			t.Fatalf("fixture: the save has %d pieces, want one a file at least", n)
		}
		return n
	}

	write(1)
	sealChunkDispatchHook = nil
	if why := h.seal(""); why != "" {
		t.Fatalf("the first save did not land: %s", why)
	}
	if n, gen := stored(); n != files || gen != 0 {
		t.Fatalf("the first save stored %d files of generation %d, want %d of 0", n, gen, files)
	}

	last := 0 // the generation the store holds
	for round, piece := range []func(total int) int{
		func(int) int { return 1 }, func(int) int { return 12 }, func(int) int { return 24 },
		func(total int) int { return total - 1 }, func(total int) int { return total },
	} {
		write(int64(round + 2))
		total := count()
		at := piece(total)
		dropLeftoverClaim("15")
		release := clHold(t, "out")
		clAnnounce("periodic")
		sealStopped.Store(false)
		var got chan string
		n := 0
		sealChunkDispatchHook = func() {
			if n++; n != at {
				return
			}
			got = clAsk(h.state, "15")
			for deadline := time.Now().Add(2 * time.Second); !ssdPresent(h.state); time.Sleep(time.Millisecond) {
				if time.Now().After(deadline) {
					t.Errorf("piece %d: the claim raised no stop request within 2 s", at)
					break
				}
			}
			for i := 0; i < files; i++ {
				h.rm(rel(i))
			}
		}
		why := h.seal("")
		stopped := sealStopped.Load()
		clearSealRunIf("periodic")
		release()
		if got == nil {
			t.Fatalf("piece %d: the save ended after %d pieces, before the claim", at, n)
		}
		if a := clAnswer(t, got, "the claim"); a != "OK" {
			t.Errorf("piece %d: the claim answered %q once the save had ended, want OK", at, a)
		}
		if at < total && !stopped {
			t.Errorf("piece %d of %d: the save was not stopped", at, total)
		}
		if at == total {
			last = len(gens) - 1 // nothing was left to read: it lands whole
		}
		if n, gen := stored(); n != files || gen != last {
			t.Errorf("piece %d of %d (save: %q, stopped=%v): the store holds %d files of generation %d, want %d of %d",
				at, total, why, stopped, n, gen, files, last)
		}
	}
}

// TestClaimLeftover_FreeLane: with no save running the answer is OK at once, also while sessionMu is held, and for the
// claim's time no save of that user starts. Another user's save runs, and the claim ends by itself.
func TestClaimLeftover_FreeLane(t *testing.T) {
	gatePeer(t, 10123)
	clReset(t, 300*time.Millisecond)
	f := abFakeInit(t, []abPlan{{lane: laneRW, text: "OK"}, {lane: laneRW, text: "OK"}})
	defer waitGateOnly(t)
	log := captureStderr(t, func() {
		sessionMu.Lock() // a CLEAN-STORAGE that runs
		defer sessionMu.Unlock()
		for _, c := range []struct{ uid, want string }{{"15", "OK"}, {"015", "ERR"}} {
			reply, _, answered := gateOnlyDrive(t, f.dest, "CLAIM-LEFTOVER", c.uid+"\n", 5*time.Second)
			if !answered || reply != c.want {
				t.Errorf("CLAIM-LEFTOVER %s with sessionMu held: answered=%v reply=%q, want %s", c.uid, answered, reply, c.want)
			}
		}
	})
	for _, want := range []string{"[logind] claim-leftover user 15: OK\n", "[logind] claim-leftover user ?: ERR\n"} {
		if strings.Count(log, want) != 1 {
			t.Errorf("the log does not hold %q once:\n%s", want, log)
		}
	}
	if ssdPresent(f.dest) {
		t.Error("a claim with no save announced raised a stop request")
	}
	clWantClaim(t, "15", true, "after OK")
	pendingReapMu.Lock()
	left := time.Until(leftoverClaims["15"].until)
	pendingReapMu.Unlock()
	if left < 170*time.Second || left > 3*time.Minute {
		t.Errorf("the claim stands for %s more, want 3 minutes", left)
	}
	save := func(uid string) string {
		return triggerRoamWorkerKind(f.dest, "out", "clfree", "clfree pass", uid, "", "", "", "", nil)
	}
	if out := save("15"); out != "SKIP-REAPING" {
		t.Errorf("a save of the claimed user answered %q, want SKIP-REAPING", out)
	}
	if n := len(f.snapshot()); n != 0 {
		t.Errorf("a save of the claimed user started roamd %d time(s)", n)
	}
	if out := save("16"); out != "OK" {
		t.Errorf("another user's save answered %q, want OK", out)
	}
	pendingReapMu.Lock()
	leftoverClaims["15"].until = time.Now().Add(-time.Millisecond)
	pendingReapMu.Unlock()
	if out := save("15"); out != "OK" {
		t.Errorf("a save after the claim's time answered %q, want OK: the user is still there and its data unsaved", out)
	}
}

// TestClaimLeftover_StopsARunningSave: a running periodic, Back up now or promote save is asked to stop, no answer comes
// before it has ended, and a save that already waits for the slot never starts.
func TestClaimLeftover_StopsARunningSave(t *testing.T) {
	for _, kind := range []string{"periodic", "manual", "promote"} {
		t.Run(kind, func(t *testing.T) {
			clReset(t, 10*time.Second)
			f := abFakeInit(t, []abPlan{{lane: laneRW, text: "OK"}})
			clAnnounce(kind)
			release := clHold(t, "out")
			waiting := make(chan string, 1)
			go func() {
				waiting <- triggerRoamWorkerKind(f.dest, "out", "clstop", "clstop pass", "15", "", "", "", kind, nil)
			}()
			time.Sleep(100 * time.Millisecond) // it queues for the slot before the claim does
			got := clAsk(f.dest, "15")
			smWait(t, "the stop request", func() bool { return ssdPresent(f.dest) })
			clSilent(t, got, "while the save still held the slot")
			release()
			if a := clAnswer(t, got, "the claim"); a != "OK" {
				t.Errorf("answered %q once the save had ended, want OK", a)
			}
			if out := clAnswer(t, waiting, "the waiting save"); out != "SKIP-REAPING" {
				t.Errorf("the save that waited for the slot answered %q, want SKIP-REAPING", out)
			}
			if n := len(f.snapshot()); n != 0 {
				t.Errorf("the save that waited for the slot started roamd %d time(s)", n)
			}
		})
	}
}

// TestClaimLeftover_LeavesASignOutAlone: a sign-out's save is never stopped. Its own user is QUEUED, with no claim; for
// another user the answer is OK at once, because that save reads nothing of it.
func TestClaimLeftover_LeavesASignOutAlone(t *testing.T) {
	clReset(t, 300*time.Millisecond)
	dest := t.TempDir()
	setLogoffInFlight("15")
	clAnnounce("logoff")
	clHold(t, "out")
	if got := claimLeftover(dest, "15", true); got != "QUEUED" {
		t.Errorf("the user of the running sign-out: %q, want QUEUED", got)
	}
	clWantClaim(t, "15", false, "after QUEUED")
	if got := claimLeftover(dest, "16", true); got != "OK" {
		t.Errorf("another user, beside the running sign-out: %q, want OK at once", got)
	}
	clWantClaim(t, "16", true, "after OK")
	if ssdPresent(dest) {
		t.Error("the sign-out's save was asked to stop")
	}
}

// TestClaimLeftover_ASignOutTakesTheAnnounce: user 16 signs out just as a claim for user 15 has read 16's announce. The
// sign-out takes the announce only after the stop request stands, so its own save drops the request and runs unasked.
func TestClaimLeftover_ASignOutTakesTheAnnounce(t *testing.T) {
	for _, kind := range []string{"periodic", "manual", "promote"} {
		t.Run(kind, func(t *testing.T) {
			clReset(t, 10*time.Second)
			end := make(chan struct{}) // the sign-out's save runs until the claim is past its stop request
			f := abFakeInit(t, []abPlan{{lane: laneRW, text: "OK", release: end}})
			workerTick = 10 * time.Millisecond // 300 ticks without progress are a stall, and the save is held below
			clAnnounce(kind)
			release := clHold(t, "out") // the save the announce names
			signOut := make(chan string, 1)
			leftoverStopHook = func() {
				started := make(chan struct{})
				go func() {
					clAnnounce("logoff")
					release()
					go func() {
						signOut <- triggerRoamWorkerKind(f.dest, "out", "cltake", "cltake pass", "16", "", "", "", "", nil)
					}()
					for deadline := time.Now().Add(5 * time.Second); len(f.snapshot()) == 0 && time.Now().Before(deadline); {
						time.Sleep(time.Millisecond)
					}
					close(started)
				}()
				select {
				case <-started: // the sign-out's save runs, and the request is not raised yet
				case <-time.After(300 * time.Millisecond): // the sign-out waits for the lock
				}
			}
			t.Cleanup(func() { leftoverStopHook = nil })
			got := clAsk(f.dest, "15")
			smWait(t, "the sign-out's save to start", func() bool { return len(f.snapshot()) == 1 })
			time.Sleep(200 * time.Millisecond) // a claim that raises its request late does so right behind the hook
			if ssdPresent(f.dest) {
				t.Error("a stop request stands beside the sign-out's save")
			}
			close(end)
			if out := clAnswer(t, signOut, "the sign-out's save"); out != "OK" {
				t.Errorf("the sign-out's save answered %q, want OK", out)
			}
			if a := clAnswer(t, got, "the claim"); a != "OK" {
				t.Errorf("the claim answered %q once the saves had ended, want OK", a)
			}
		})
	}
}

// TestClaimLeftover_QueuedTeardowns: a user whose teardown is queued or runs is QUEUED, a cold-locked one is PARKED, and
// neither is claimed; a teardown that lands while the request waits counts too. An id that is no secondary user's is ERR.
func TestClaimLeftover_QueuedTeardowns(t *testing.T) {
	setLanding := func() {
		coldLockMu.Lock()
		coldLockRunning, coldLockUID = true, "15"
		coldLockMu.Unlock()
	}
	for _, c := range []struct {
		name  string
		setup func()
	}{
		{"switch", func() { rrQueue(t, "15", "", "") }},
		{"reap", func() { rrQueue(t, "", "15", "") }},
		{"lock", func() { rrQueue(t, "", "", "15") }},
		{"cold lock landing", setLanding},
	} {
		t.Run(c.name, func(t *testing.T) {
			clReset(t, 300*time.Millisecond)
			dest := t.TempDir()
			clAnnounce("periodic")
			c.setup()
			if got := claimLeftover(dest, "15", true); got != "QUEUED" {
				t.Errorf("answered %q, want QUEUED", got)
			}
			clWantClaim(t, "15", false, "after QUEUED")
			if ssdPresent(dest) {
				t.Error("a QUEUED answer raised a stop request")
			}
			if got := claimLeftover(dest, "16", true); got != "OK" {
				t.Errorf("control: another user answered %q, want OK", got)
			}
		})
	}
	t.Run("parked", func(t *testing.T) {
		clReset(t, 300*time.Millisecond)
		dest := t.TempDir()
		check := parkColdLock(t, dest) // user 12
		clAnnounce("periodic")
		if got := claimLeftover(dest, "12", true); got != "PARKED" {
			t.Errorf("the cold-locked user: %q, want PARKED", got)
		}
		clWantClaim(t, "12", false, "after PARKED")
		if ssdPresent(dest) {
			t.Error("a PARKED answer raised a stop request")
		}
		if got := claimLeftover(dest, "15", true); got != "OK" {
			t.Errorf("control: another user answered %q, want OK", got)
		}
		check("CLAIM-LEFTOVER")
	})
	t.Run("parked during the wait", func(t *testing.T) {
		clReset(t, 10*time.Second)
		dest := t.TempDir()
		release := clHold(t, "out")
		clAnnounce("periodic")
		got := clAsk(dest, "12")
		clWaiting(t, "12", 1)
		parkColdLock(t, dest)
		release()
		if a := clAnswer(t, got, "the claim"); a != "PARKED" {
			t.Errorf("a cold lock landed during the wait: %q, want PARKED", a)
		}
		clWantClaim(t, "12", false, "after PARKED")
	})
	t.Run("ERR", func(t *testing.T) {
		clReset(t, 300*time.Millisecond)
		dest := t.TempDir()
		clAnnounce("periodic")
		for _, uid := range []string{"", "0", "9", "011", "-11", "abc"} {
			if got := claimLeftover(dest, uid, true); got != "ERR" {
				t.Errorf("uid %q answered %q, want ERR", uid, got)
			}
		}
		if got := claimLeftover(dest, "15", false); got != "ERR" {
			t.Errorf("a line cut short answered %q, want ERR", got)
		}
		if ssdPresent(dest) || len(leftoverClaims) != 0 {
			t.Errorf("a refused id changed something: stop=%v claims=%d", ssdPresent(dest), len(leftoverClaims))
		}
	})
}

// TestClaimLeftover_TwoRequests: the parked sweep and the boot wipe ask at the same time. A BUSY ends only its own wait:
// whoever is told OK, before it or after it, keeps the claim.
func TestClaimLeftover_TwoRequests(t *testing.T) {
	// ask starts a request that waits at most wait, and returns once it waits as the n-th.
	ask := func(t *testing.T, dest string, wait time.Duration, n int) chan string {
		t.Helper()
		leftoverClaimWait = wait
		got := clAsk(dest, "15")
		clWaiting(t, "15", n) // it read leftoverClaimWait before it began to wait
		return got
	}
	for _, c := range []struct {
		name  string
		first bool // the request that gives up asked first
	}{{"the first gives up", true}, {"the second gives up", false}} {
		t.Run(c.name, func(t *testing.T) {
			clReset(t, 10*time.Second)
			dest := t.TempDir()
			clAnnounce("periodic")
			release := clHold(t, "out")
			var short, long chan string
			if c.first {
				short = ask(t, dest, 300*time.Millisecond, 1)
				long = ask(t, dest, 10*time.Second, 2)
			} else {
				long = ask(t, dest, 10*time.Second, 1)
				short = ask(t, dest, 300*time.Millisecond, 2)
			}
			if a := clAnswer(t, short, "the short request"); a != "BUSY" {
				t.Fatalf("the short request answered %q, want BUSY", a)
			}
			clWantClaim(t, "15", true, "while the other request waits")
			release()
			if a := clAnswer(t, long, "the long request"); a != "OK" {
				t.Errorf("the long request answered %q, want OK", a)
			}
			clWantClaim(t, "15", true, "after the other request's OK")
		})
	}
	t.Run("BUSY after an OK", func(t *testing.T) {
		clReset(t, 100*time.Millisecond)
		dest := t.TempDir()
		if got := claimLeftover(dest, "15", true); got != "OK" {
			t.Fatalf("the first request answered %q, want OK", got)
		}
		clHold(t, "out")
		if got := claimLeftover(dest, "15", true); got != "BUSY" {
			t.Fatalf("the second request answered %q, want BUSY", got)
		}
		clWantClaim(t, "15", true, "after OK and then BUSY")
	})
	t.Run("BUSY alone", func(t *testing.T) {
		clReset(t, 100*time.Millisecond)
		dest := t.TempDir()
		clHold(t, "out")
		wire, logged := busyReplyWire(t, func(c net.Conn) {
			handleClaimLeftover(c, bufio.NewReader(strings.NewReader("15\n")), dest)
		})
		if wire != "BUSY\n" {
			t.Errorf("answered %q, want exactly BUSY", wire)
		}
		if want := busyReplyLine("CLAIM-LEFTOVER", busySealInFlight); strings.Count(logged, want) != 1 {
			t.Errorf("the log does not hold %q once: %q", want, logged)
		}
		clWantClaim(t, "15", false, "after a lone BUSY")
	})
}

// TestClaimLeftover_AnotherOpInTheLane: only a save publishes what it reads, so another op does not hold the answer up.
func TestClaimLeftover_AnotherOpInTheLane(t *testing.T) {
	clReset(t, 300*time.Millisecond)
	dest := t.TempDir()
	clHold(t, "btwipe")
	clAnnounce("periodic") // it waits behind the btwipe, and the claim refuses it there
	if got := claimLeftover(dest, "15", true); got != "OK" {
		t.Errorf("answered %q beside a btwipe, want OK at once", got)
	}
	clWantClaim(t, "15", true, "after OK")
	if ssdPresent(dest) {
		t.Error("a stop request was raised although no save runs")
	}
}

// TestClaimLeftover_AbandonedOpStillRuns: a save this daemon gave up on still reads the user's folders until its instance
// ends, whoever holds the lane meanwhile.
func TestClaimLeftover_AbandonedOpStillRuns(t *testing.T) {
	for _, c := range []struct{ op, holder, want string }{
		{"in", "", "OK"},
		{"out", "", "BUSY"},
		{"(daemon start)", "", "BUSY"},
		{"out", "btwipe", "BUSY"},
	} {
		t.Run(c.op+" "+c.holder, func(t *testing.T) {
			clReset(t, 300*time.Millisecond)
			f := abFakeInit(t, nil)
			resetAbandoned(t, map[string]string{laneRW.svc: c.op})
			f.setRunning(laneRW.svc, true)
			if c.holder != "" {
				clHold(t, c.holder)
			}
			if got := claimLeftover(f.dest, "15", true); got != c.want {
				t.Errorf("answered %q while it runs, want %q", got, c.want)
			}
			clWantClaim(t, "15", c.want == "OK", "after "+c.want)
			f.setRunning(laneRW.svc, false)
			if got := claimLeftover(f.dest, "15", true); got != "OK" {
				t.Errorf("answered %q once it has ended, want OK", got)
			}
		})
	}
	t.Run("at once, with no stop request", func(t *testing.T) {
		clReset(t, 10*time.Second)
		f := abFakeInit(t, nil)
		resetAbandoned(t, map[string]string{laneRW.svc: "out"})
		f.setRunning(laneRW.svc, true)
		clAnnounce("periodic")
		clHold(t, "out") // the next save, which is about to be told that the lane is busy
		start := time.Now()
		if got := claimLeftover(f.dest, "15", true); got != "BUSY" {
			t.Errorf("answered %q, want BUSY", got)
		}
		if d := time.Since(start); d > 5*time.Second {
			t.Errorf("answered after %s, want at once", d)
		}
		if ssdPresent(f.dest) {
			t.Error("a stop request was raised although the answer was known")
		}
	})
	t.Run("given up on before a btwipe takes the lane", func(t *testing.T) {
		clReset(t, 300*time.Millisecond)
		f := abFakeInit(t, nil)
		resetAbandoned(t, map[string]string{laneRW.svc: "(daemon start)"})
		clAnnounce("periodic")
		release := clHold(t, "out")
		// The first look reads "stopped". Right behind it the running save is given up on and a btwipe takes its slot.
		first, state := true, workerState
		workerState = func(svc string) string {
			s := state(svc)
			if first {
				first = false
				f.setRunning(laneRW.svc, true)
				markLaneAbandoned(laneRW, "out")
				release()
				clHold(t, "btwipe")
			}
			return s
		}
		if got := claimLeftover(f.dest, "15", true); got != "BUSY" {
			t.Errorf("answered %q beside the save that was given up on, want BUSY", got)
		}
		if first {
			t.Error("fixture: the state was never read, so nothing was given up on")
		}
		clWantClaim(t, "15", false, "after BUSY")
		f.setRunning(laneRW.svc, false)
		if got := claimLeftover(f.dest, "15", true); got != "OK" {
			t.Errorf("answered %q once it has ended, want OK", got)
		}
	})
	t.Run("given up on during the wait", func(t *testing.T) {
		clReset(t, 10*time.Second)
		f := abFakeInit(t, nil)
		clAnnounce("periodic")
		release := clHold(t, "out")
		got := clAsk(f.dest, "15")
		smWait(t, "the stop request", func() bool { return ssdPresent(f.dest) })
		f.setRunning(laneRW.svc, true)
		markLaneAbandoned(laneRW, "out") // what timedOut does before the slot is given back
		release()
		if a := clAnswer(t, got, "the claim"); a != "BUSY" {
			t.Errorf("answered %q beside the save that was given up on, want BUSY", a)
		}
		clWantClaim(t, "15", false, "after BUSY")
	})
}

// TestClaimLeftover_NewSessionOfTheSameId: Android gives out ids from 10 again after a restart. A session with the claimed
// id ends the claim, so its saves run; one that begins while the request waits makes the answer BUSY.
func TestClaimLeftover_NewSessionOfTheSameId(t *testing.T) {
	mark := func(t *testing.T, dest, pass, uid string) error {
		t.Helper()
		return markRoamSession(dest, "clnew", pass, uid, "")
	}
	t.Run("after the OK", func(t *testing.T) {
		clReset(t, 300*time.Millisecond)
		f := abFakeInit(t, []abPlan{{lane: laneRW, text: "OK"}})
		if got := claimLeftover(f.dest, "15", true); got != "OK" {
			t.Fatalf("answered %q, want OK", got)
		}
		if err := mark(t, f.dest, "clnew pass", "16"); err != nil {
			t.Fatal(err)
		}
		clWantClaim(t, "15", true, "after a session of user 16 began")
		if err := mark(t, f.dest, "", "15"); err == nil {
			t.Fatal("control: a marker with no passphrase was written")
		}
		clWantClaim(t, "15", true, "after a marker write that failed")
		if err := mark(t, f.dest, "clnew pass", "15"); err != nil {
			t.Fatal(err)
		}
		clWantClaim(t, "15", false, "after a session of user 15 began")
		if out := triggerRoamWorkerKind(f.dest, "out", "clnew", "clnew pass", "15", "", "", "", "", nil); out != "OK" {
			t.Errorf("the new session's save answered %q, want OK", out)
		}
	})
	t.Run("during the wait", func(t *testing.T) {
		clReset(t, 10*time.Second)
		dest := t.TempDir()
		clAnnounce("periodic")
		release := clHold(t, "out")
		got := clAsk(dest, "15")
		clWaiting(t, "15", 1)
		if err := mark(t, dest, "clnew pass", "15"); err != nil {
			t.Fatal(err)
		}
		release()
		if a := clAnswer(t, got, "the claim"); a != "BUSY" {
			t.Errorf("a session of user 15 began during the wait: %q, want BUSY", a)
		}
		clWantClaim(t, "15", false, "after BUSY")
	})
	// The new marker can be read before markRoamSession returns: its status reset waits for sealMu. No OK comes then.
	t.Run("the status reset still waits", func(t *testing.T) {
		clReset(t, 10*time.Second)
		dest := t.TempDir()
		clAnnounce("periodic")
		release := clHold(t, "out")
		got := clAsk(dest, "15")
		clWaiting(t, "15", 1)
		marked := make(chan error, 1)
		var a string
		func() {
			sealMu.Lock()
			defer sealMu.Unlock()
			go func() { marked <- markRoamSession(dest, "clnew", "clnew pass", "15", "") }()
			smWait(t, "the new marker", func() bool { _, _, u := readRoamSession(dest); return u == "15" })
			release()
			a = clAnswer(t, got, "the claim")
		}()
		if err := <-marked; err != nil {
			t.Fatal(err)
		}
		if a != "BUSY" {
			t.Errorf("the marker of a new session of user 15 stood: %q, want BUSY", a)
		}
	})
	// The save ends while the marker is being written: the answer waits for the write, and follows it.
	for _, c := range []struct {
		name, want string
		fail       bool
	}{{"the marker is being written", "BUSY", false}, {"the marker write fails", "OK", true}} {
		t.Run(c.name, func(t *testing.T) {
			clReset(t, 10*time.Second)
			dest := t.TempDir()
			clAnnounce("periodic")
			release := clHold(t, "out")
			got := clAsk(dest, "15")
			clWaiting(t, "15", 1)
			writing, goOn := make(chan struct{}, 2), make(chan struct{})
			oldWrite := roamSessionWriteFile
			roamSessionWriteFile = func(p string, b []byte, m os.FileMode) error {
				writing <- struct{}{} // the second attempt of a failing write finds room too
				<-goOn
				if c.fail {
					return fmt.Errorf("no space")
				}
				return oldWrite(p, b, m)
			}
			marked := make(chan error, 1)
			go func() { marked <- markRoamSession(dest, "clnew", "clnew pass", "15", "") }()
			<-writing
			release()
			var early string
			select {
			case early = <-got:
			case <-time.After(150 * time.Millisecond):
			}
			close(goOn)
			err := <-marked
			roamSessionWriteFile = oldWrite
			if (err != nil) != c.fail {
				t.Fatalf("control: markRoamSession = %v, want a failure: %v", err, c.fail)
			}
			if early != "" {
				t.Fatalf("answered %q while the marker was being written", early)
			}
			if a := clAnswer(t, got, "the claim"); a != c.want {
				t.Errorf("answered %q, want %s", a, c.want)
			}
			clWantClaim(t, "15", c.fail, "after the answer")
		})
	}
}

// TestClaimLeftover_NoMediaStart: no media daemon starts for a claimed user, whose marker still stands.
func TestClaimLeftover_NoMediaStart(t *testing.T) {
	clReset(t, 300*time.Millisecond)
	dest := t.TempDir()
	if err := markRoamSession(dest, "clmedia", "clmedia pass", "15", ""); err != nil {
		t.Fatal(err)
	}
	req := filepath.Join(dest, "mediad.req")
	kickMediad(dest)
	if err := os.Remove(req); err != nil {
		t.Fatalf("control: no request for an unclaimed user: %v", err)
	}
	if got := claimLeftover(dest, "15", true); got != "OK" {
		t.Fatalf("answered %q, want OK", got)
	}
	kickMediad(dest)
	if _, err := os.Stat(req); err == nil {
		t.Error("kickMediad wrote a request for a claimed user")
	}
}

// TestClaimLeftover_ARefusedCycle: a periodic save that is refused under the slot never ran. Its announce ends, and the
// change mark it took at the announce is back for the next cycle.
func TestClaimLeftover_ARefusedCycle(t *testing.T) {
	clReset(t, 300*time.Millisecond)
	resetPeriodicChange()
	t.Cleanup(resetPeriodicChange)
	f := walletFailSetup(t)
	f.failedRoamIn(t)
	out := f.periodicCycle(t, "87")
	if strings.Contains(out, "periodic seal deferred") || strings.Contains(out, "periodic seal skipped") {
		t.Fatalf("fixture: the cycle reached no save, so it proves nothing; stderr:\n%s", out)
	}
	pendingReapMu.Lock()
	kind := sealRunKind
	pendingReapMu.Unlock()
	if kind != "" {
		t.Errorf("the announce is still %q after the refused save", kind)
	}
	if !periodicDirty.Load() {
		t.Error("the change mark is lost with the refused save")
	}
}

// TestClaimLeftover_CleanStorageEndsTheSession: CLEAN-STORAGE 15 comes once Android has accepted the removal, while the
// directory of user 15 is still there. It clears the marker only for the user it names, and only while that is claimed.
func TestClaimLeftover_CleanStorageEndsTheSession(t *testing.T) {
	gatePeer(t, 10123)
	for _, c := range []struct {
		name, marker, claim string
		kept                bool
	}{
		{"marker and claim of 15", "15", "15", false},
		{"no claim", "15", "", true},
		{"a claim on 16", "15", "16", true},
		{"a marker of 16", "16", "15", true},
		{"marker and claim of 16", "16", "16", true},
	} {
		t.Run(c.name, func(t *testing.T) {
			clReset(t, 300*time.Millisecond)
			tr := trackGoSafe(t)
			f, rest, _ := gateOnlyFixture(t, "CLEAN-STORAGE", []abPlan{{lane: laneRW, text: "OK"}})
			t.Cleanup(func() { tr.wait(t, 10*time.Second) }) // before the fake init is taken away
			usersWith(t, "0", "15", "16")
			if err := markRoamSession(f.dest, "clclean", "clclean pass", c.marker, ""); err != nil {
				t.Fatal(err)
			}
			if c.claim != "" {
				if got := claimLeftover(f.dest, c.claim, true); got != "OK" {
					t.Fatalf("the claim answered %q, want OK", got)
				}
			}
			reply, _, answered := gateOnlyDrive(t, f.dest, "CLEAN-STORAGE", rest, 10*time.Second)
			waitGateOnly(t)
			if !answered || reply != "OK" {
				t.Fatalf("CLEAN-STORAGE answered=%v %q, want OK", answered, reply)
			}
			_, err := os.Stat(filepath.Join(f.dest, roamSessionFile))
			if kept := err == nil; kept != c.kept {
				t.Errorf("the marker of user %s is kept = %v, want %v", c.marker, kept, c.kept)
			}
		})
	}
}
