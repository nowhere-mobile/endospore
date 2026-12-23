package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// NWP-20261201-07: a Back up now tap during a running save joins it, and a stamped tap during a save from before the
// reconnect queues exactly one more.

// bjLimit is every liveness bound in this file. A healthy run needs milliseconds.
const bjLimit = 30 * time.Second

type bjFix struct {
	tr    *goSafeTracker
	dest  string
	after int64
	hook  *bjHook
}

// bjHook stands in for queuedSaveStart. It answers from replies in order, then OK for ever, and counts its calls.
type bjHook struct {
	mu      sync.Mutex
	calls   int
	replies []string
}

func (h *bjHook) start(string) string {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.calls++
	if len(h.replies) > 0 {
		r := h.replies[0]
		h.replies = h.replies[1:]
		return r
	}
	return "OK"
}

func (h *bjHook) count() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.calls
}

// bjFixture gives a test its own session and a fast waiter. The cleanups run last-in first-out: the waiter is joined
// before any global it reads is restored.
func bjFixture(t *testing.T, profile string) *bjFix {
	t.Helper()
	tr := trackGoSafe(t)
	_, _, _ = ropStore(t)
	ropReapReset(t)

	pendingReapMu.Lock()
	oldKind, oldAt, oldFlight, oldLogin, oldArmed := sealRunKind, sealRunAt, sealInFlight, loginSettleUntil, queuedSaveArmed
	sealRunKind, sealRunAt, sealInFlight, loginSettleUntil, queuedSaveArmed = "", time.Time{}, false, time.Time{}, false
	oldQueuedAfter, oldQueuedBase := queuedSaveAfter, queuedSaveBase
	queuedSaveAfter, queuedSaveBase = 0, 0
	pendingReapMu.Unlock()
	oldPoll, oldDeadline, oldStart, oldWait := queuedSavePoll, queuedSaveDeadline, queuedSaveStart, backupAfterWait
	oldLanded, oldWaiting, oldStarted := lastLandedSealStartedAt.Load(), userOpWaiting.Load(), lastSealStartedAt.Load()
	t.Cleanup(func() {
		pendingReapMu.Lock()
		sealRunKind, sealRunAt, sealInFlight, loginSettleUntil, queuedSaveArmed = oldKind, oldAt, oldFlight, oldLogin, oldArmed
		queuedSaveAfter, queuedSaveBase = oldQueuedAfter, oldQueuedBase
		pendingReapMu.Unlock()
		queuedSavePoll, queuedSaveDeadline, queuedSaveStart, backupAfterWait = oldPoll, oldDeadline, oldStart, oldWait
		lastLandedSealStartedAt.Store(oldLanded)
		userOpWaiting.Store(oldWaiting)
		lastSealStartedAt.Store(oldStarted)
	})
	t.Cleanup(func() { tr.wait(t, bjLimit) })

	f := &bjFix{tr: tr, dest: t.TempDir(), after: time.Now().Unix(), hook: &bjHook{}}
	queuedSavePoll, queuedSaveDeadline, queuedSaveStart = 5*time.Millisecond, 10*time.Second, f.hook.start
	lastLandedSealStartedAt.Store(0)
	userOpWaiting.Store(0)
	lastSealStartedAt.Store(0)
	if err := markRoamSession(f.dest, profile, ropPass, "12", ""); err != nil {
		t.Fatal(err)
	}
	return f
}

func bjSetRun(kind string, at time.Time) {
	pendingReapMu.Lock()
	sealRunKind, sealRunAt = kind, at
	pendingReapMu.Unlock()
}

func bjArmed() bool {
	pendingReapMu.Lock()
	defer pendingReapMu.Unlock()
	return queuedSaveArmed
}

// bjTap is one stamped tap, as the notice sends it.
func (f *bjFix) bjTap(t *testing.T) string {
	t.Helper()
	return ropReply(t, func(c net.Conn) { handleBackup(c, f.dest, f.after) })
}

// bjWaiterEnds fails the test if the armed waiter is still running after the liveness bound.
func (f *bjFix) bjWaiterEnds(t *testing.T) {
	t.Helper()
	for end := time.Now().Add(bjLimit); f.tr.count("queued-backup") != 0; time.Sleep(time.Millisecond) {
		if time.Now().After(end) {
			t.Fatalf("the waiter was still running after %s", bjLimit)
		}
	}
}

// bjSessionFree returns once no other job holds sessionMu, so a leftover of an earlier test cannot read as a BUSY here.
func bjSessionFree(t *testing.T) {
	t.Helper()
	for end := time.Now().Add(bjLimit); !sessionMu.TryLock(); time.Sleep(time.Millisecond) {
		if time.Now().After(end) {
			t.Fatalf("sessionMu stayed held for %s", bjLimit)
		}
	}
	sessionMu.Unlock()
}

func TestParseBackupAfter(t *testing.T) {
	cases := []struct {
		line string
		want int64
	}{
		{"AFTER 1700000000", 1700000000},
		{"AFTER 1700000000\r\n", 1700000000},
		{"  AFTER 7\n", 7},
		{"AFTER " + strings.Repeat("9", 18), 999999999999999999},
		{"", 0},
		{"AFTER", 0},
		{"AFTER ", 0},
		{"AFTER -5", 0},
		{"AFTER 12x", 0},
		{"AFTER " + strings.Repeat("9", 19), 0},
		{"XAFTER 5", 0},
		{"1700000000", 0},
	}
	for _, c := range cases {
		if got := parseBackupAfter(c.line); got != c.want {
			t.Errorf("parseBackupAfter(%q) = %d, want %d", c.line, got, c.want)
		}
	}
}

func TestReadBackupAfter(t *testing.T) {
	old := backupAfterWait
	backupAfterWait = 20 * time.Millisecond
	t.Cleanup(func() { backupAfterWait = old })

	read := func(t *testing.T, srv net.Conn, r *bufio.Reader) int64 {
		t.Helper()
		got := make(chan int64, 1)
		go func() { got <- readBackupAfter(srv, r) }()
		select {
		case v := <-got:
			return v
		case <-time.After(10 * time.Second):
			t.Fatal("readBackupAfter did not return in 10 s: nothing bounds the read")
		}
		return 0
	}

	t.Run("bare BACKUP", func(t *testing.T) {
		cli, srv := net.Pipe()
		t.Cleanup(func() { cli.Close(); srv.Close() })
		if got := read(t, srv, bufio.NewReader(srv)); got != 0 {
			t.Fatalf("a bare BACKUP read %d, want 0", got)
		}
		// The connection still carries the reply and a later read: the read deadline must not outlive the wait.
		time.Sleep(40 * time.Millisecond)
		go srv.Write([]byte("OK\n"))
		line, err := bufio.NewReader(cli).ReadString('\n')
		if err != nil || line != "OK\n" {
			t.Fatalf("the reply after the wait: %q, %v", line, err)
		}
		go cli.Write([]byte("x\n"))
		if line, err := bufio.NewReader(srv).ReadString('\n'); err != nil || line != "x\n" {
			t.Fatalf("a read after the wait: %q, %v", line, err)
		}
	})

	t.Run("the stamp in one write with the verb", func(t *testing.T) {
		cli, srv := net.Pipe()
		t.Cleanup(func() { cli.Close(); srv.Close() })
		go cli.Write([]byte("BACKUP\nAFTER 42\n"))
		r := bufio.NewReader(srv)
		if verb, err := r.ReadString('\n'); err != nil || verb != "BACKUP\n" {
			t.Fatalf("the verb: %q, %v", verb, err)
		}
		if got := read(t, srv, r); got != 42 {
			t.Fatalf("the stamp read %d, want 42", got)
		}
	})
}

func TestQueueFollowUp(t *testing.T) {
	const after = int64(1_700_000_000)
	before, at, later := time.Unix(after-60, 0), time.Unix(after, 0), time.Unix(after+60, 0)
	cases := []struct {
		name  string
		after int64
		kind  string
		runAt time.Time
		armed bool
		want  bool
	}{
		{"started before the reconnect", after, "periodic", before, false, true},
		{"manual before the reconnect", after, "manual", before, false, true},
		{"unstamped run", after, "periodic", time.Time{}, false, true},
		{"started at the reconnect", after, "periodic", at, false, false},
		{"started after the reconnect", after, "periodic", later, false, false},
		{"no stamp on the tap", 0, "periodic", before, false, false},
		{"a sign-out", after, "logoff", before, false, false},
		{"a sign-out's suffixed kind", after, "logoff-cold", before, false, false},
		{"already armed", after, "periodic", before, true, false},
	}
	for _, c := range cases {
		if got := queueFollowUp(c.after, c.kind, c.runAt, c.armed); got != c.want {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
}

func TestQueuedSaveStep(t *testing.T) {
	now := time.Now()
	after := now.Add(-time.Minute).Unix()
	older := time.Unix(after-300, 0)
	newer := time.Unix(after+10, 0)
	expired := now.Add(-sealRunExpiry - time.Minute)
	type in struct {
		live    string
		kind    string
		runAt   time.Time
		busy    bool
		login   time.Time
		waiting int32
		landed  int64
		started int64 // lastSealStartedAt
		base    int64 // lastSealStartedAt when the waiter was armed
	}
	cases := []struct {
		name string
		in   in
		want int
	}{
		{"the session ended", in{live: "", kind: "periodic", runAt: older}, queuedDropSessionEnded},
		{"another session is live", in{live: "13"}, queuedDropSessionEnded},
		{"a sign-out runs", in{live: "12", kind: "logoff", runAt: older}, queuedDropSignOut},
		{"a sign-out from after the reconnect", in{live: "12", kind: "logoff", runAt: newer}, queuedDropSignOut},
		{"landed at the reconnect", in{live: "12", landed: after}, queuedDropLanded},
		{"landed after the reconnect", in{live: "12", landed: after + 5}, queuedDropLanded},
		{"a newer periodic, announced at the reconnect", in{live: "12", kind: "periodic", runAt: time.Unix(after, 0), started: after, base: after - 300}, queuedDropNewerSave},
		{"a newer periodic", in{live: "12", kind: "periodic", runAt: newer, started: after + 10, base: after - 300}, queuedDropNewerSave},
		{"a newer manual", in{live: "12", kind: "manual", runAt: newer, started: after + 10, base: after - 300}, queuedDropNewerSave},
		// RF-008: a periodic save dispatched before the arm in after's own second (lastStart == base) is not the newer
		// save, also while it runs: the waiter waits for it, as the chooser does (BackupNowReply.newSave).
		{"the save running at the arm, announced in after's second", in{live: "12", kind: "periodic", runAt: time.Unix(after, 0), started: after, base: after}, queuedStepWait},
		{"the older run is still live", in{live: "12", kind: "periodic", runAt: older}, queuedStepWait},
		{"an unstamped run", in{live: "12", kind: "periodic"}, queuedStepWait},
		{"seal in flight with no kind", in{live: "12", busy: true}, queuedStepWait},
		{"a sign-in in progress", in{live: "12", login: now.Add(time.Minute)}, queuedStepWait},
		{"a user op waiting", in{live: "12", waiting: 1}, queuedStepWait},
		{"landed before the reconnect, run still live", in{live: "12", kind: "periodic", runAt: older, landed: after - 1}, queuedStepWait},
		{"the older run expired", in{live: "12", kind: "periodic", runAt: expired}, queuedStepStart},
		{"idle", in{live: "12"}, queuedStepStart},
		{"idle, landed before the reconnect", in{live: "12", landed: after - 1}, queuedStepStart},
		// NWP-20270102-22 (RF-008): a save dispatched since the arm that ended between two ticks.
		{"a newer save dispatched since the arm, ended unlanded", in{live: "12", started: after + 1, base: after - 300}, queuedDropNewerSave},
		{"a newer save dispatched since the arm, in after's own second", in{live: "12", started: after, base: after - 300}, queuedDropNewerSave},
		{"the save dispatched before the arm, in after's own second", in{live: "12", started: after, base: after}, queuedStepStart},
		{"dispatched since the arm, announced before after", in{live: "12", started: after - 1, base: after - 300}, queuedStepStart},
		{"nothing dispatched this daemon lifetime", in{live: "12"}, queuedStepStart},
	}
	for _, c := range cases {
		if got := queuedSaveStep(now, "12", c.in.live, c.in.kind, c.in.runAt, c.in.busy, c.in.login, c.in.waiting, c.in.landed, after, c.in.started, c.in.base); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}
}

// TestStartQueuedBackup drives the real start, which every waiter test replaces with its hook.
func TestStartQueuedBackup(t *testing.T) {
	f := bjFixture(t, "bj-start")
	queuedSaveStart = startQueuedBackup
	bjSessionFree(t)

	sessionMu.Lock()
	got := startQueuedBackup(f.dest)
	sessionMu.Unlock()
	if got != "BUSY" {
		t.Errorf("with sessionMu held: %q, want BUSY", got)
	}

	bjSetRun("periodic", time.Now())
	if got := startQueuedBackup(f.dest); got != "BUSY seal-run:periodic" {
		t.Errorf("with a live periodic: %q, want BUSY seal-run:periodic", got)
	}
	if !sessionMu.TryLock() {
		t.Fatal("startQueuedBackup left sessionMu held")
	}
	sessionMu.Unlock()

	bjSetRun("", time.Time{})
	if got := startQueuedBackup(t.TempDir()); got != "NONE" {
		t.Errorf("with no session: %q, want NONE", got)
	}
	if !sessionMu.TryLock() {
		t.Fatal("startQueuedBackup left sessionMu held")
	}
	sessionMu.Unlock()
}

// TestBackupJoinDispatcherPassesTheStamp sends the notice's bytes through handleLogin: the stamp queues one save.
func TestBackupJoinDispatcherPassesTheStamp(t *testing.T) {
	f := bjFixture(t, "bj-wire")
	bjSessionFree(t)
	bjSetRun("periodic", time.Unix(f.after-60, 0))
	req := "BACKUP\nAFTER " + strconv.FormatInt(f.after, 10) + "\n"
	var got string
	logged := captureStderr(t, func() {
		got = driveLogin(t, f.dest, req)
		bjSetRun("", time.Time{})
		f.bjWaiterEnds(t)
	})
	if got != "BUSY seal-run:periodic" {
		t.Fatalf("reply %q, want exactly BUSY seal-run:periodic", got)
	}
	if !strings.Contains(logged, "follow-up queued") || f.hook.count() != 1 {
		t.Errorf("the stamp did not reach the join: %d starts; stderr was %q", f.hook.count(), logged)
	}
}

func TestBackupJoinSixTapsOneFollowUp(t *testing.T) {
	f := bjFixture(t, "bj-six")
	bjSetRun("periodic", time.Unix(f.after-60, 0))
	logged := captureStderr(t, func() {
		for i := 0; i < 6; i++ {
			if got := f.bjTap(t); got != "BUSY seal-run:periodic" {
				t.Errorf("tap %d: reply %q, want exactly BUSY seal-run:periodic", i, got)
			}
		}
		time.Sleep(20 * time.Millisecond) // the waiter must not start the save while the running one is live
		if n := f.hook.count(); n != 0 {
			t.Errorf("the queued save started %d time(s) while the running save was live", n)
		}
		bjSetRun("", time.Time{})
		f.bjWaiterEnds(t)
	})
	if n := strings.Count(logged, "manual backup joined the running save: seal-run:periodic"); n != 6 {
		t.Errorf("%d joined lines, want 6; stderr was %q", n, logged)
	}
	if n := strings.Count(logged, "follow-up queued"); n != 1 {
		t.Errorf("%d queued lines, want 1; stderr was %q", n, logged)
	}
	if n := strings.Count(logged, "follow-up already queued"); n != 5 {
		t.Errorf("%d already-queued lines, want 5; stderr was %q", n, logged)
	}
	if strings.Contains(logged, "refused BUSY") {
		t.Errorf("a tap was refused; stderr was %q", logged)
	}
	if n := f.hook.count(); n != 1 {
		t.Errorf("queuedSaveStart called %d time(s), want exactly 1", n)
	}
	if n := strings.Count(logged, "[logind] queued save started (follow-up)\n"); n != 1 {
		t.Errorf("%d started lines, want 1; stderr was %q", n, logged)
	}
	if bjArmed() {
		t.Error("queuedSaveArmed stayed set after the waiter ended")
	}
}

// TestBackupJoinLogsTheFollowUp: the reasons that join, with what each says about a follow-up.
func TestBackupJoinLogsTheFollowUp(t *testing.T) {
	f := bjFixture(t, "bj-words")
	t.Run("seal in flight, no stamp", func(t *testing.T) {
		pendingReapMu.Lock()
		sealInFlight = true
		pendingReapMu.Unlock()
		t.Cleanup(func() {
			pendingReapMu.Lock()
			sealInFlight = false
			pendingReapMu.Unlock()
		})
		var got string
		logged := captureStderr(t, func() {
			got = ropReply(t, func(c net.Conn) { handleBackup(c, f.dest) })
		})
		if got != "BUSY seal-in-flight" {
			t.Fatalf("reply %q, want exactly BUSY seal-in-flight", got)
		}
		if !strings.Contains(logged, "joined the running save: seal-in-flight, follow-up not needed") {
			t.Errorf("stderr was %q", logged)
		}
	})
	t.Run("a sign-out, stamped", func(t *testing.T) {
		bjSetRun("logoff", time.Unix(f.after-60, 0))
		t.Cleanup(func() { bjSetRun("", time.Time{}) })
		var got string
		logged := captureStderr(t, func() { got = f.bjTap(t) })
		if got != "BUSY seal-run:logoff" {
			t.Fatalf("reply %q, want exactly BUSY seal-run:logoff", got)
		}
		if !strings.Contains(logged, "joined the running save: seal-run:logoff, follow-up none for a sign-out") {
			t.Errorf("stderr was %q", logged)
		}
		if n := f.tr.count("queued-backup"); n != 0 || bjArmed() {
			t.Errorf("a sign-out armed a waiter: %d live, armed %v", n, bjArmed())
		}
	})
}

func TestBackupJoinNewerRunQueuesNothing(t *testing.T) {
	f := bjFixture(t, "bj-newer")
	bjSetRun("periodic", time.Unix(f.after, 0))
	var got string
	logged := captureStderr(t, func() { got = f.bjTap(t) })
	if got != "BUSY seal-run:periodic" {
		t.Fatalf("reply %q, want exactly BUSY seal-run:periodic", got)
	}
	if !strings.Contains(logged, "follow-up not needed") {
		t.Errorf("stderr was %q", logged)
	}
	if n := f.tr.count("queued-backup"); n != 0 || bjArmed() {
		t.Errorf("a save from after the reconnect armed a waiter: %d live, armed %v", n, bjArmed())
	}
}

func TestQueuedSaveDropsOnSignOut(t *testing.T) {
	f := bjFixture(t, "bj-signout")
	bjSetRun("periodic", time.Unix(f.after-60, 0))
	logged := captureStderr(t, func() {
		f.bjTap(t)
		bjSetRun("logoff", time.Now())
		f.bjWaiterEnds(t)
	})
	if !strings.Contains(logged, "queued save dropped: sign-out") {
		t.Errorf("stderr was %q", logged)
	}
	bjSetRun("", time.Time{})
	time.Sleep(10 * queuedSavePoll)
	if n := f.hook.count(); n != 0 {
		t.Errorf("queuedSaveStart called %d time(s) after a sign-out", n)
	}
}

func TestQueuedSaveDropsWhenSessionEnds(t *testing.T) {
	f := bjFixture(t, "bj-ended")
	bjSetRun("periodic", time.Unix(f.after-60, 0))
	logged := captureStderr(t, func() {
		f.bjTap(t)
		if err := os.Remove(filepath.Join(f.dest, ".roamsession")); err != nil {
			t.Error(err)
		}
		f.bjWaiterEnds(t)
	})
	if !strings.Contains(logged, "queued save dropped: session-ended") {
		t.Errorf("stderr was %q", logged)
	}
	if n := f.hook.count(); n != 0 {
		t.Errorf("queuedSaveStart called %d time(s) for an ended session", n)
	}
}

func TestQueuedSaveDropsWhenTheStartFindsNoSession(t *testing.T) {
	f := bjFixture(t, "bj-none")
	f.hook.replies = []string{"NONE"}
	bjSetRun("periodic", time.Unix(f.after-60, 0))
	logged := captureStderr(t, func() {
		f.bjTap(t)
		bjSetRun("", time.Time{})
		f.bjWaiterEnds(t)
	})
	if !strings.Contains(logged, "queued save dropped: session-ended") || f.hook.count() != 1 {
		t.Errorf("%d starts; stderr was %q", f.hook.count(), logged)
	}
}

func TestQueuedSaveWaitsOnBusyStart(t *testing.T) {
	f := bjFixture(t, "bj-busy")
	f.hook.replies = []string{"BUSY seal-run:periodic"}
	bjSetRun("periodic", time.Unix(f.after-60, 0))
	logged := captureStderr(t, func() {
		f.bjTap(t)
		bjSetRun("", time.Time{})
		f.bjWaiterEnds(t)
	})
	if n := f.hook.count(); n != 2 {
		t.Errorf("queuedSaveStart called %d time(s), want 2", n)
	}
	if n := strings.Count(logged, "queued save started"); n != 1 {
		t.Errorf("%d started lines, want 1; stderr was %q", n, logged)
	}
}

func TestQueuedSaveExpires(t *testing.T) {
	f := bjFixture(t, "bj-expire")
	queuedSaveDeadline = 30 * time.Millisecond
	bjSetRun("periodic", time.Unix(f.after-60, 0))
	logged := captureStderr(t, func() {
		f.bjTap(t)
		f.bjWaiterEnds(t)
	})
	if !strings.Contains(logged, "queued save dropped: expired") || f.hook.count() != 0 {
		t.Errorf("%d starts; stderr was %q", f.hook.count(), logged)
	}
	if bjArmed() {
		t.Error("queuedSaveArmed stayed set after the waiter ended")
	}
}

// NWP-20261230-25: a Back up now refused at the dispatcher's TryLock during a live roaming session queues one Back up
// now that starts once the lock is free, and replies BUSY session-lock-queued.

// bjLockHook stands in for queuedSaveStart and keeps the real start's lock rule: BUSY while sessionMu is held, else
// one accepted start. It counts both.
type bjLockHook struct {
	mu            sync.Mutex
	asks, started int
}

func (h *bjLockHook) start(string) string {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.asks++
	if !sessionMu.TryLock() {
		return "BUSY"
	}
	sessionMu.Unlock()
	h.started++
	return "OK"
}

func (h *bjLockHook) count() (asks, started int) {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.asks, h.started
}

// bjHeldTaps sends each request through handleLogin while sessionMu is held, and returns the replies. The lock is
// released on every path, a failed reply included.
func bjHeldTaps(t *testing.T, dest string, reqs ...string) []string {
	t.Helper()
	var got []string
	sessionMu.Lock()
	defer sessionMu.Unlock()
	for _, req := range reqs {
		got = append(got, busyReplyHeldAt(t, 5*time.Second, dest, req))
	}
	return got
}

func TestBackupQueueAtSessionLockQueuesOne(t *testing.T) {
	const profile = "bj-lockqueue"
	f := bjFixture(t, profile)
	h := &bjLockHook{}
	queuedSaveStart = h.start
	// A save that landed a minute before the tap: it is not the save the tap asks for, so the waiter must not drop.
	lastLandedSealStartedAt.Store(f.after - 60)
	lastSealStartedAt.Store(f.after - 90) // RF-009: the base both replies carry

	bjSessionFree(t)
	var replies []string
	var heldAsks, heldStarts, heldWaiters int
	t0 := time.Now().Unix()
	logged := captureStderr(t, func() {
		func() {
			sessionMu.Lock()
			defer sessionMu.Unlock()
			for i := 0; i < 2; i++ {
				replies = append(replies, busyReplyHeldAt(t, 5*time.Second, f.dest, "BACKUP\n"))
			}
			time.Sleep(20 * queuedSavePoll) // the waiter ticks while the lock is held and must not start a save
			heldAsks, heldStarts = h.count()
			heldWaiters = f.tr.count("queued-backup")
		}()
		f.bjWaiterEnds(t)
	})
	t1 := time.Now().Unix()
	// NWP-20270102-22 (RF-006): both replies carry the waiter's own second, the one the first tap armed it with.
	var afters []string
	for i, got := range replies {
		first, second, _ := strings.Cut(got, "\n")
		if first != "BUSY session-lock-queued" {
			t.Errorf("tap %d while sessionMu is held replied %q, want BUSY session-lock-queued first", i, got)
		}
		var n int64
		var b int64
		if _, err := fmt.Sscanf(second, "after %d base %d", &n, &b); err != nil || second != fmt.Sprintf("after %d base %d", n, b) || n < t0 || n > t1 || b != f.after-90 {
			t.Errorf("tap %d's second line is %q, want exactly after <the waiter's second, %d..%d> base %d", i, second, t0, t1, f.after-90)
		}
		afters = append(afters, second)
	}
	if len(afters) == 2 && afters[0] != afters[1] {
		t.Errorf("the two taps carried %q and %q, want the one waiter's second twice", afters[0], afters[1])
	}
	if heldWaiters != 1 {
		t.Errorf("two taps left %d queued-backup waiter(s) running, want exactly 1", heldWaiters)
	}
	if heldStarts != 0 {
		t.Errorf("the queued save started %d time(s) while sessionMu was held", heldStarts)
	}
	if heldAsks == 0 {
		t.Errorf("the waiter never asked to start while sessionMu was held: it did not wait at the lock")
	}
	if _, started := h.count(); started != 1 {
		t.Errorf("the queued save started %d time(s) after sessionMu was free, want exactly 1; stderr was %q", started, logged)
	}
	for _, line := range []string{
		"[logind] manual backup queued behind the session lock: queued\n",
		"[logind] manual backup queued behind the session lock: already queued\n",
		"[logind] queued save started (session-lock)\n",
	} {
		if n := strings.Count(logged, line); n != 1 {
			t.Errorf("%q logged %d time(s), want once; stderr was %q", line, n, logged)
		}
	}
	if strings.Contains(logged, "refused BUSY") || strings.Contains(logged, "queued save dropped") {
		t.Errorf("a queued tap was refused or dropped; stderr was %q", logged)
	}
	if strings.Contains(logged, profile) {
		t.Errorf("a line named the session's profile; stderr was %q", logged)
	}
	if bjArmed() {
		t.Error("queuedSaveArmed stayed set after the waiter ended")
	}
}

// TestBackupQueueAtSessionLockCarriesTheWaitersSecond: NWP-20270102-22 (RF-006). A tap that finds a waiter armed
// answers with that waiter's own second, not its own, and a join that arms the waiter records the join's second. The
// chooser counts a save as the tap's from this second on, as the waiter does.
func TestBackupQueueAtSessionLockCarriesTheWaitersSecond(t *testing.T) {
	f := bjFixture(t, "bj-lockafter")
	pendingReapMu.Lock()
	queuedSaveArmed, queuedSaveAfter, queuedSaveBase = true, f.after-30, f.after-40
	pendingReapMu.Unlock()
	// RF-009: a save dispatched since the arm moved lastStart; the tap still answers the waiter's own base.
	lastSealStartedAt.Store(f.after - 20)
	queued, word, after, base := backupQueueAtSessionLock(f.dest, time.Unix(f.after, 0))
	if !queued || word != "already queued" || after != f.after-30 || base != f.after-40 {
		t.Errorf("a tap with a waiter armed at %d base %d returned (%v, %q, %d, %d), want (true, \"already queued\", %d, %d)",
			f.after-30, f.after-40, queued, word, after, base, f.after-30, f.after-40)
	}
	if n := f.tr.count("queued-backup"); n != 0 {
		t.Errorf("a tap with a waiter armed started %d more waiter(s)", n)
	}

	pendingReapMu.Lock()
	queuedSaveArmed, queuedSaveAfter = false, 0
	sealRunKind, sealRunAt = "periodic", time.Unix(f.after-60, 0)
	_, queue := backupJoinLocked("seal-run:periodic", f.after)
	got := queuedSaveAfter
	queuedSaveArmed, sealRunKind, sealRunAt = false, "", time.Time{}
	pendingReapMu.Unlock()
	if !queue || got != f.after {
		t.Errorf("a join that queued (%v) recorded the waiter's second %d, want %d", queue, got, f.after)
	}
}

// TestQueuedSaveDropsForASaveThatEndedBetweenTicks: NWP-20270102-22 (RF-008). A save dispatched after the waiter
// was armed, announced at or after its second, can start and fail between two ticks. The waiter never sees it run, and
// the chooser has followed it to its end as the tap's save (BackupNowReply.Q_JOINED or Q_FAILED). The waiter drops,
// and starts no second save that nobody follows.
func TestQueuedSaveDropsForASaveThatEndedBetweenTicks(t *testing.T) {
	f := bjFixture(t, "bj-between-ticks")
	lastSealStartedAt.Store(f.after - 60) // the last save before the tap
	userOpWaiting.Store(1)                // a user op holds the waiter at queuedStepWait
	var queued bool
	logged := captureStderr(t, func() {
		queued, _, _, _ = backupQueueAtSessionLock(f.dest, time.Unix(f.after, 0))
		time.Sleep(4 * queuedSavePoll)
		// One step between two ticks: a periodic save announced in the tap's second ran and failed (no landed stamp),
		// and the user op ended.
		lastSealStartedAt.Store(f.after)
		userOpWaiting.Store(0)
		f.bjWaiterEnds(t)
	})
	if !queued {
		t.Fatal("the tap did not queue")
	}
	if n := f.hook.count(); n != 0 {
		t.Errorf("queuedSaveStart called %d time(s) after a newer save ended between ticks; stderr was %q", n, logged)
	}
	if !strings.Contains(logged, "queued save dropped: newer-save") {
		t.Errorf("stderr was %q", logged)
	}
}

// TestQueuedSaveStartsAfterAnOlderFailureInItsSecond: NWP-20270102-22 (RF-008). A save dispatched before the arm in
// the tap's own second, and failed, is not the tap's: the waiter still starts the queued save.
func TestQueuedSaveStartsAfterAnOlderFailureInItsSecond(t *testing.T) {
	f := bjFixture(t, "bj-older-same-second")
	lastSealStartedAt.Store(f.after)
	logged := captureStderr(t, func() {
		backupQueueAtSessionLock(f.dest, time.Unix(f.after, 0))
		f.bjWaiterEnds(t)
	})
	if n := f.hook.count(); n != 1 || !strings.Contains(logged, "queued save started (session-lock)") {
		t.Errorf("%d starts; stderr was %q", n, logged)
	}
}

// TestQueuedSaveStartsAfterARunningSameSecondSaveFails: NWP-20270102-22 (RF-008). A periodic save started earlier in
// the tap's own second, so lastStart equals the waiter's base. The waiter sees it run for several ticks, then it fails
// (no landed stamp). It is not the newer save for the waiter, as for the chooser (BackupNowReply.newSave): the waiter
// must not drop while it runs, and starts the queued save once it ended.
func TestQueuedSaveStartsAfterARunningSameSecondSaveFails(t *testing.T) {
	f := bjFixture(t, "bj-running-same-second")
	pendingReapMu.Lock()
	sealRunKind, sealRunAt, sealInFlight = "periodic", time.Unix(f.after, 0), true
	pendingReapMu.Unlock()
	lastSealStartedAt.Store(f.after)
	var base int64
	logged := captureStderr(t, func() {
		_, _, _, base = backupQueueAtSessionLock(f.dest, time.Unix(f.after, 0))
		time.Sleep(6 * queuedSavePoll) // the waiter ticks while the periodic save runs
		pendingReapMu.Lock()
		sealRunKind, sealInFlight = "", false // the periodic save failed: the landed stamp stays
		pendingReapMu.Unlock()
		f.bjWaiterEnds(t)
	})
	if base != f.after {
		t.Errorf("the reply's base is %d, want lastStart at the arm %d", base, f.after)
	}
	if n := f.hook.count(); n != 1 || strings.Contains(logged, "queued save dropped") {
		t.Errorf("%d starts after a same-second save that ran at the arm failed, want 1 and no drop; stderr was %q", n, logged)
	}
}

// TestBackupQueueAtSessionLockNeedsARoamingSession: with no session, a throwaway or an offline session there is
// nothing to queue, and the reply stays the bare BUSY with its NWP-20261225-19 line.
func TestBackupQueueAtSessionLockNeedsARoamingSession(t *testing.T) {
	cases := []struct {
		name  string
		stage func(dest string)
	}{
		{"no session", func(dest string) { os.Remove(filepath.Join(dest, ".roamsession")) }},
		{"a local session", markLocalSession},
		{"an offline session", markOfflineSession},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			f := bjFixture(t, "bj-lockbare")
			c.stage(f.dest)
			bjSessionFree(t)
			var got []string
			logged := captureStderr(t, func() { got = bjHeldTaps(t, f.dest, "BACKUP\n") })
			if got[0] != "BUSY" {
				t.Errorf("BACKUP while sessionMu is held replied %q, want exactly BUSY", got[0])
			}
			if n := strings.Count(logged, "[logind] manual backup refused BUSY: session-lock\n"); n != 1 {
				t.Errorf("the refusal logged %d time(s), want once; stderr was %q", n, logged)
			}
			if strings.Contains(logged, "queued behind the session lock") {
				t.Errorf("a tap with nothing to save was queued; stderr was %q", logged)
			}
			if n := f.tr.count("queued-backup"); n != 0 || bjArmed() {
				t.Errorf("a waiter was armed: %d live, armed %v", n, bjArmed())
			}
		})
	}
}

// TestBackupQueueAtSessionLockDeleteControl: DELETE at the same lock with the same live session is not queued.
func TestBackupQueueAtSessionLockDeleteControl(t *testing.T) {
	f := bjFixture(t, "bj-lockdelete")
	bjSessionFree(t)
	var got []string
	logged := captureStderr(t, func() { got = bjHeldTaps(t, f.dest, "DELETE\n") })
	if got[0] != "BUSY" {
		t.Errorf("DELETE while sessionMu is held replied %q, want exactly BUSY", got[0])
	}
	if strings.Contains(logged, "manual backup") || f.tr.count("queued-backup") != 0 || bjArmed() {
		t.Errorf("a DELETE at the session lock touched the backup queue; stderr was %q", logged)
	}
}

// NWP-20270101-03: a queued Back up now waits while the sign-in's settle is pending for the same user, at most
// convergeSettleHoldMax past the settle's deadline.

// bjSettle sets convergeSettlePending field by field. Its cleanup is registered after bjFixture's, so it runs first:
// a waiter the test left held is released before the fixture joins it.
func bjSettle(t *testing.T, uid string, due time.Time) {
	t.Helper()
	s := &convergeSettlePending
	s.mu.Lock()
	oldGen, oldDest, oldUID, oldDue, oldRunning := s.gen, s.dest, s.uid, s.due, s.running
	s.uid, s.due, s.running = uid, due, true
	s.mu.Unlock()
	t.Cleanup(func() {
		s.mu.Lock()
		s.gen, s.dest, s.uid, s.due, s.running = oldGen, oldDest, oldUID, oldDue, oldRunning
		s.mu.Unlock()
	})
}

func bjSettleDone() {
	convergeSettlePending.mu.Lock()
	convergeSettlePending.running = false
	convergeSettlePending.mu.Unlock()
}

// bjStartWaiter starts the waiter for the fixture's session (uid 12), as the session-lock queue does.
func (f *bjFix) bjStartWaiter() {
	goSafe("queued-backup", func() { runQueuedSave(f.dest, "12", f.after, "test") })
}

const bjSettleWaits = "queued save waits for the sign-in's settle (NWP-20270101-03)"

func TestQueuedSaveWaitsForTheSettle(t *testing.T) {
	f := bjFixture(t, "bj-settle-waits")
	bjSettle(t, "12", time.Now())
	var held int
	logged := captureStderr(t, func() {
		f.bjStartWaiter()
		time.Sleep(20 * queuedSavePoll)
		held = f.hook.count()
		bjSettleDone()
		f.bjWaiterEnds(t)
	})
	if held != 0 {
		t.Errorf("queuedSaveStart called %d time(s) while the settle was pending", held)
	}
	if n := f.hook.count(); n != 1 {
		t.Errorf("queuedSaveStart called %d time(s) after the settle, want 1", n)
	}
	if n := strings.Count(logged, bjSettleWaits); n != 1 {
		t.Errorf("%d waits lines, want 1; stderr was %q", n, logged)
	}
	if n := strings.Count(logged, "queued save started (test)"); n != 1 {
		t.Errorf("%d started lines, want 1; stderr was %q", n, logged)
	}
}

func TestQueuedSaveSettleOfAnotherUserDoesNotHold(t *testing.T) {
	f := bjFixture(t, "bj-settle-other")
	queuedSaveDeadline = 2 * time.Second
	bjSettle(t, "13", time.Now().Add(time.Minute))
	logged := captureStderr(t, func() {
		f.bjStartWaiter()
		f.bjWaiterEnds(t)
	})
	if n := f.hook.count(); n != 1 || strings.Contains(logged, bjSettleWaits) {
		t.Errorf("queuedSaveStart called %d time(s), want 1; stderr was %q", n, logged)
	}
}

func TestQueuedSaveSettleHoldIsBounded(t *testing.T) {
	f := bjFixture(t, "bj-settle-bound")
	queuedSaveDeadline = 2 * time.Second
	bjSettle(t, "12", time.Now().Add(-convergeSettleHoldMax-time.Second))
	logged := captureStderr(t, func() {
		f.bjStartWaiter()
		f.bjWaiterEnds(t)
	})
	if n := f.hook.count(); n != 1 || strings.Contains(logged, bjSettleWaits) {
		t.Errorf("queuedSaveStart called %d time(s), want 1; stderr was %q", n, logged)
	}
	if !convergeSettleHeld("12", time.Now().Add(-convergeSettleHoldMax-2*time.Second)) {
		t.Error("convergeSettleHeld is false before the bound")
	}
}
