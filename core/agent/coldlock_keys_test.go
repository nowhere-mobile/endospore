package main

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

// NWP-20261227-07 (docs/keystore-dump-at-lock.md §3-§4, F2): the cold lock pushes the session's app keys (kspark)
// right after the DRM push and before the media sweep and the LOCK, for an untied session only, with the request's own
// credentials, bounded by its own deadline pair, never failing the lock. test-coldlock-keys.sh runs these, plain and
// with --mutate.

// keysLockAndWait runs one explicit cold lock to its end and checks that it committed.
func keysLockAndWait(t *testing.T, dest string) {
	t.Helper()
	clwLock(t, dest, 0)
	if !clwWaitFor(5*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the teardown never finished")
	}
	if !clwExists(dest, ".coldlock") {
		t.Fatal("control failed: the lock did not commit")
	}
}

// keysWorker stands in for coldLockWorker in a teardown that runs the real ksParkAtLock: it records every kspark
// request line and answers it with reply; every other op goes on to the clwSetup recorder.
type keysWorker struct {
	mu    sync.Mutex
	lines []string
	reply string
	next  func(dest, op, name, pass, uid, seSecret string, rwHeld bool) string
}

func (k *keysWorker) worker(dest, op, name, pass, uid, seSecret string, rwHeld bool) string {
	if op != "kspark" {
		return k.next(dest, op, name, pass, uid, seSecret, rwHeld)
	}
	k.mu.Lock()
	defer k.mu.Unlock()
	k.lines = append(k.lines, strings.Join([]string{op, name, pass, uid, "se=" + seSecret, map[bool]string{true: "held", false: "free"}[rwHeld]}, "|"))
	return k.reply
}

func (k *keysWorker) snapshot() []string {
	k.mu.Lock()
	defer k.mu.Unlock()
	return append([]string(nil), k.lines...)
}

// keysRealPush sets up a cold lock for user 10 of profile name whose teardown runs the real ksParkAtLock against a
// keysWorker that answers reply. se is the marker's chip field ("" = untied).
func keysRealPush(t *testing.T, name, se, reply string) (string, *clwRecorder, *keysWorker) {
	t.Helper()
	dest, rec, _ := clwSetup(t)
	if err := markRoamSession(dest, name, "pw", "10", se); err != nil {
		t.Fatal(err)
	}
	k := &keysWorker{reply: reply, next: rec.worker}
	coldLockWorker = k.worker       // clwSetup's cleanup restores the original
	coldLockKeysPush = ksParkAtLock // and this one
	return dest, rec, k
}

// T1: the keys push runs after the DRM push and before the media sweep, after the switch, inside the held RW slot,
// before the LOCK is published, once, with the request's own passphrase and the tie state the teardown read.
func TestColdLockKeysPushOrder(t *testing.T) {
	dest, rec, _ := clwSetup(t)
	keysLockAndWait(t, dest)
	rec.mu.Lock()
	keys := append([]clwCall(nil), rec.keys...)
	ties := append([]drmTieState(nil), rec.keysTies...)
	order := append([]string(nil), rec.order...)
	rec.mu.Unlock()
	if len(keys) != 1 {
		t.Fatalf("the keys push ran %d times, want 1 (pre-stop order %v)", len(keys), order)
	}
	if want := []string{"alarmrelay", "drmparkpush", "kspark", "coldsweep"}; !slices.Equal(order, want) {
		t.Errorf("the pre-stop steps ran in the order %v, want %v: the keys push belongs after the DRM push and before the media sweep", order, want)
	}
	k := keys[0]
	if k.switchUID != "10" {
		t.Errorf("the keys push ran before the switch was published (pendingSwitchUID %q): it delays the gate", k.switchUID)
	}
	if k.lockUID != "" {
		t.Errorf("the keys push ran after the LOCK was published (pendingLockUID %q): the user may already be stopped", k.lockUID)
	}
	if !k.rwHeld || k.slotLen != 1 {
		t.Errorf("the keys push ran outside the held RW slot (held %v, slot %d)", k.rwHeld, k.slotLen)
	}
	if !k.coldlock || k.roamsession {
		t.Errorf("the keys push ran before the point of no return (.coldlock %v, .roamsession %v)", k.coldlock, k.roamsession)
	}
	if k.pass != "pw" {
		t.Errorf("the keys push did not get the cold-lock request's passphrase")
	}
	if len(ties) != 1 || ties[0] != drmTieUntied {
		t.Errorf("the teardown handed the keys push tie states %v, want [untied]", ties)
	}
	if _, lk := clwFlags(); lk != "10" {
		t.Errorf("control: the lock did not publish pendingLockUID (got %q)", lk)
	}
}

// T2: a lock revoked while it waits for the RW slot pushes nothing.
func TestColdLockKeysPushNotSentByARevokedLock(t *testing.T) {
	dest, rec, hold := clwSetup(t)
	hold.take()
	par := coldLockParks.Load()
	clwLock(t, dest, 1000)
	if !clwWaitFor(2*time.Second, func() bool { return len(rec.ops()) >= 1 }) {
		t.Fatal("the credential step never ran")
	}
	clwParked(t, par)
	lastPresentAt.Store(2000)
	hold.give()
	if !clwWaitFor(2*time.Second, func() bool { return !coldLockInFlight() }) {
		t.Fatal("the teardown never finished")
	}
	if clwExists(dest, ".coldlock") {
		t.Fatal("control failed: the lock committed")
	}
	rec.mu.Lock()
	n := len(rec.keys)
	rec.mu.Unlock()
	if n != 0 {
		t.Errorf("a revoked lock pushed the app keys %d time(s)", n)
	}
	for _, op := range rec.ops() {
		if op == "kspark" {
			t.Errorf("a revoked lock sent kspark to the worker")
		}
	}
}

// T3: only an untied session sends kspark, exactly once, with the request's own name, passphrase and uid, no chip
// input and the RW hold; a tied or unknown one sends nothing and says so in one line.
func TestColdLockKeysTie(t *testing.T) {
	prev := coldLockWorker
	t.Cleanup(func() { coldLockWorker = prev })
	for _, c := range []struct {
		tie  drmTieState
		want []string
	}{
		{drmTieUntied, []string{"kspark|kstie-p|kstie pass|10|se=|held"}},
		{drmTieTied, nil},
		{drmTieUnknown, nil},
	} {
		k := &keysWorker{reply: "OK"}
		coldLockWorker = k.worker
		log := captureStderr(t, func() { ksParkAtLock(t.TempDir(), "kstie-p", "kstie pass", "10", c.tie) })
		if got := k.snapshot(); !slices.Equal(got, c.want) {
			t.Errorf("tie %s: worker calls %q, want %q", c.tie, got, c.want)
		}
		want := 0
		if c.tie != drmTieUntied {
			want = 1
		}
		line := "[logind] cold-lock user 10: #keys not pushed at the lock (tie state " + c.tie.String() + ") -- the previous #keys head is kept"
		if n := strings.Count(log, line); n != want {
			t.Errorf("tie %s: logged the not-pushed line %d time(s), want %d; log %q", c.tie, n, want, log)
		}
	}
	coldLockWorker = prev

	// Through the real cold lock: the teardown's own credentials reach the request.
	t.Run("untied", func(t *testing.T) {
		dest, _, k := keysRealPush(t, "kstie-untied", "", "OK")
		keysLockAndWait(t, dest)
		if got, want := k.snapshot(), []string{"kspark|kstie-untied|pw|10|se=|held"}; !slices.Equal(got, want) {
			t.Errorf("the cold lock sent kspark requests %q, want %q", got, want)
		}
	})
	t.Run("tied", func(t *testing.T) {
		dest, _, k := keysRealPush(t, "kstie-tied", "a1b2c3d4", "OK")
		keysLockAndWait(t, dest)
		if got := k.snapshot(); len(got) != 0 {
			t.Errorf("a tied session's cold lock sent kspark requests %q, want none", got)
		}
	})
}

// T4: no answer of kspark fails the lock: each failure is one log line, OK and OK NODUMP are silent, and the LOCK is
// published either way.
func TestColdLockKeysReplyNeverFailsTheLock(t *testing.T) {
	for _, c := range []struct {
		reply string
		lines int
	}{
		{"OK", 0},
		{"OK NODUMP", 0},
		{"ERR-NOANSWER", 1},
		{"ERR-PUSH", 1},
		{"", 1},
		{"ERR-OP", 1}, // an image whose roamd has no kspark arm
	} {
		t.Run("reply="+c.reply, func(t *testing.T) {
			dest, _, k := keysRealPush(t, "ksreply-p", "", c.reply)
			log := captureStderr(t, func() { keysLockAndWait(t, dest) })
			if n := len(k.snapshot()); n != 1 {
				t.Fatalf("control: the cold lock sent %d kspark request(s), want 1", n)
			}
			line := "[logind] cold-lock user 10: kspark returned [" + c.reply + "] -- the previous #keys head is kept"
			if n := strings.Count(log, line); n != c.lines {
				t.Errorf("reply %q: logged the kspark line %d time(s), want %d", c.reply, n, c.lines)
			}
			if n := strings.Count(log, "kspark returned"); n != c.lines {
				t.Errorf("reply %q: %d kspark line(s) in all, want %d", c.reply, n, c.lines)
			}
			if _, lk := clwFlags(); lk != "10" {
				t.Errorf("reply %q: the lock did not publish pendingLockUID (got %q)", c.reply, lk)
			}
		})
	}
}

// T5: kspark's own deadline pair (12.5 s give-up, stop by 13.5 s), the stop at the give-up, drmparkpush's pair
// unchanged, and the give-up through the real dispatch: on the virtual clock at full scale, and once on the real
// clock at a small scale. Every give-up removes the request and the RW lane's staged pass files.
func TestColdLockKeysDeadline(t *testing.T) {
	now := time.Now()
	if d := workerDeadlineFor("kspark", now); d.giveUpAt.Sub(now) != 12500*time.Millisecond || d.endAt.Sub(now) != 13500*time.Millisecond {
		t.Errorf("kspark's deadline is give-up %v, stop by %v; want 12.5 s and 13.5 s", d.giveUpAt.Sub(now), d.endAt.Sub(now))
	}
	if d := workerDeadlineFor("drmparkpush", now); d.giveUpAt.Sub(now) != 8500*time.Millisecond || d.endAt.Sub(now) != 9500*time.Millisecond {
		t.Errorf("drmparkpush's deadline changed to give-up %v, stop by %v; want 8.5 s and 9.5 s", d.giveUpAt.Sub(now), d.endAt.Sub(now))
	}
	if !stopOnGiveUp("kspark") {
		t.Error("stopOnGiveUp(kspark) is false: a given-up kspark keeps the RW lane busy while the lock goes on")
	}
	if !stopOnGiveUp("drmparkpush") || !stopOnGiveUp("odrestore") || stopOnGiveUp("out") || stopOnGiveUp("in") {
		t.Error("control: stopOnGiveUp changed for an op other than kspark")
	}
	if laneFor("kspark").svc != laneRW.svc {
		t.Fatal("control: kspark does not run on the RW lane")
	}

	scrubbed := func(t *testing.T, f *drmDeadlineFake) {
		t.Helper()
		if _, err := os.Stat(filepath.Join(f.dest, laneRW.req)); !os.IsNotExist(err) {
			t.Errorf("the given-up kspark request (it holds the passphrase) is still in the state dir")
		}
		if _, err := os.Stat(filepath.Join(f.dest, ".pw.roamd.AbC123")); !os.IsNotExist(err) {
			t.Errorf("a staged pass file of the RW lane outlived the given-up kspark")
		}
		if _, err := os.Stat(filepath.Join(f.dest, ".pw.roamdcred.XyZ789")); err != nil {
			t.Errorf("the give-up removed the Cred lane's staged file: %v", err)
		}
	}
	dispatch := func(t *testing.T, f *drmDeadlineFake, name string, guard time.Duration) string {
		t.Helper()
		ch := make(chan string, 1)
		go func() { ch <- coldLockDispatch(f.dest, "kspark", name, "pw", "10", "", true) }()
		select {
		case out := <-ch:
			return out
		case <-time.After(guard):
			t.Fatalf("coldLockDispatch(kspark) did not return within %v of real time", guard)
			return ""
		}
	}

	// Virtual clock, full scale: an answer at 11 s is in time (drmparkpush's pair would have given up at 8.5 s).
	t.Run("answer-in-time", func(t *testing.T) {
		f := drmDeadlineSetup(t, 11*time.Second, "running", 0)
		if out := dispatch(t, f, "ksdeadline-ok", 10*time.Second); out != "OK" {
			t.Fatalf("kspark answered at 11 s returned %q, want the worker's OK", out)
		}
		if len(f.stops) != 0 {
			t.Errorf("an answered kspark sent stops %v", f.stops)
		}
	})
	// Virtual clock, full scale: an answer at 15 s comes too late; the dispatch gives up and stops by 13.5 s.
	t.Run("late-answer", func(t *testing.T) {
		f := drmDeadlineSetup(t, 15*time.Second, "running", 0)
		if out := dispatch(t, f, "ksdeadline-late", 10*time.Second); out != "ERR-TIMEOUT" {
			t.Fatalf("kspark returned %q after %v, want ERR-TIMEOUT", out, f.now)
		}
		if f.now > ksParkDeadline {
			t.Errorf("kspark ended %v after its request, stop included; its total deadline is %v", f.now, ksParkDeadline)
		}
		if len(f.stops) != 1 || f.stops[0] != laneRW.svc {
			t.Errorf("the give-up sent stops %v, want one ctl.stop for %s", f.stops, laneRW.svc)
		}
		if f.stopAt > ksParkGiveUp {
			t.Errorf("the stop was sent %v after the request, after the %v give-up", f.stopAt, ksParkGiveUp)
		}
		scrubbed(t, f)
	})
	// Real clock, small scale: the poll sleeps for real and the instance stops at the first sample after the stop.
	t.Run("real-clock", func(t *testing.T) {
		f := drmDeadlineSetup(t, time.Hour, "running", 0)
		prevGiveUp, prevEnd, prevTick := ksParkGiveUp, ksParkDeadline, workerTick
		t.Cleanup(func() { ksParkGiveUp, ksParkDeadline, workerTick = prevGiveUp, prevEnd, prevTick })
		ksParkGiveUp, ksParkDeadline, workerTick = 300*time.Millisecond, 500*time.Millisecond, 50*time.Millisecond
		t.Cleanup(func() { waitLaneCtlDrained(t) })
		workerNow, workerSleep = time.Now, time.Sleep
		began := time.Now()
		out := dispatch(t, f, "ksdeadline-rc", 3*time.Second)
		took := time.Since(began)
		if out != "ERR-TIMEOUT" {
			t.Fatalf("kspark returned %q after %v, want ERR-TIMEOUT", out, took)
		}
		// the scaled deadline is 500 ms; 150 ms is room for the scheduler
		if took > ksParkDeadline+150*time.Millisecond {
			t.Errorf("kspark took %v on the real clock; its scaled total deadline is %v", took, ksParkDeadline)
		}
		if len(f.stops) != 1 || f.stops[0] != laneRW.svc {
			t.Errorf("the give-up sent stops %v, want one ctl.stop for %s", f.stops, laneRW.svc)
		}
		scrubbed(t, f)
	})
}
