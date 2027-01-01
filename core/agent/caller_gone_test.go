package main

import (
	"bufio"
	"io"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

// NWP-20261225-01 (docs/backlog.md §B, "A RESUME the gate gave up on still runs later: ..."): a request whose caller
// has hung up is dropped before it acts -- at accept, after the wait for sessionMu, and after the wait for a worker
// lane. The probe is exercised over a real unix socket pair (net.Pipe has no descriptor, so the probe is false there
// by design). The worker is faked through workerStart, as coldlock_drm_deadline_test.go does. None of these cases may
// run in parallel: the lanes, sessionMu and the seams are package state.

// cgPair returns the two ends of a real unix stream connection: the client a test writes to and closes, and the
// server end handleLogin reads. The socket lives in its own short temp dir (a unix socket path is limited to 108
// bytes, and t.TempDir() embeds the test's name), removed on cleanup with both ends.
func cgPair(t *testing.T) (*net.UnixConn, net.Conn) {
	t.Helper()
	dir, err := os.MkdirTemp("", "cg")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	ln, err := net.Listen("unix", filepath.Join(dir, "s"))
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	acc := make(chan net.Conn, 1)
	go func() {
		c, _ := ln.Accept()
		acc <- c
	}()
	cli, err := net.Dial("unix", filepath.Join(dir, "s"))
	if err != nil {
		t.Fatal(err)
	}
	var srv net.Conn
	select {
	case srv = <-acc:
	case <-time.After(5 * time.Second):
		t.Fatal("accept did not return")
	}
	if srv == nil {
		t.Fatal("accept failed")
	}
	t.Cleanup(func() { cli.Close(); srv.Close() })
	return cli.(*net.UnixConn), srv
}

// cgClosedRequest is a server end whose client wrote req and then closed.
func cgClosedRequest(t *testing.T, req string) net.Conn {
	t.Helper()
	cli, srv := cgPair(t)
	if _, err := cli.Write([]byte(req)); err != nil {
		t.Fatal(err)
	}
	cli.Close()
	cgWait(t, "the probe to see the closed client", func() bool { return callerGone(srv) })
	return srv
}

func cgWait(t *testing.T, what string, ok func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !ok() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

// cgWaitStack waits until one goroutine's stack holds every string in want: proof that a handler is blocked where the
// test says it is, rather than a sleep that hopes so.
func cgWaitStack(t *testing.T, what string, want ...string) {
	t.Helper()
	cgWait(t, what, func() bool {
		buf := make([]byte, 1<<22)
		buf = buf[:runtime.Stack(buf, true)]
		for _, g := range strings.Split(string(buf), "\n\n") {
			all := true
			for _, w := range want {
				if !strings.Contains(g, w) {
					all = false
					break
				}
			}
			if all {
				return true
			}
		}
		return false
	})
}

// cgWorker stands in for roamd on every lane: each start consumes the request and answers OK at once. It counts the
// starts by op, so a case can show that no op ran.
type cgWorker struct {
	mu   sync.Mutex
	dest string
	ops  []string
	// answer, when set, is asked for each op's reply in place of OK. It runs on the handler's goroutine while the op
	// "runs", so a case can act there (close the client) before the op answers.
	answer func(op string) string
}

func (w *cgWorker) started() []string {
	w.mu.Lock()
	defer w.mu.Unlock()
	return append([]string(nil), w.ops...)
}

func cgFakeWorker(t *testing.T, dest string) *cgWorker {
	t.Helper()
	resetAbandoned(t, nil)
	w := &cgWorker{dest: dest}
	prevTick, prevStart, prevState := workerTick, workerStart, workerState
	t.Cleanup(func() { workerTick, workerStart, workerState = prevTick, prevStart, prevState })
	workerTick = time.Millisecond
	workerState = func(string) string { return "stopped" }
	workerStart = func(svc string) {
		for _, l := range []workerLane{laneRW, laneRO, laneCred} {
			if l.svc != svc {
				continue
			}
			req := filepath.Join(w.dest, l.req)
			b, _ := os.ReadFile(req)
			os.Remove(req)
			op := strings.SplitN(string(b), "\n", 2)[0]
			w.mu.Lock()
			w.ops = append(w.ops, op)
			answer := w.answer
			w.mu.Unlock()
			out := "OK"
			if answer != nil {
				out = answer(op)
			}
			res := filepath.Join(w.dest, l.res)
			writeAtomic(res+".tmp", res, []byte(out+"\n"))
		}
	}
	return w
}

// cgRunLogin runs handleLogin on srv in the background; the channel closes when it returns.
func cgRunLogin(srv net.Conn, dest string) chan struct{} {
	done := make(chan struct{})
	go func() {
		defer close(done)
		handleLogin(srv, dest)
	}()
	return done
}

func cgJoin(t *testing.T, done chan struct{}, what string) {
	t.Helper()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		t.Fatalf("%s did not return within 10 s", what)
	}
}

// cgSaw waits (bounded) for want to reach the captured log: captureStderrLive copies the pipe in its own goroutine,
// so a line written just before a check may not be in the buffer yet.
func cgSaw(log *liveStderr, want string) bool {
	deadline := time.Now().Add(3 * time.Second)
	for !strings.Contains(log.String(), want) {
		if time.Now().After(deadline) {
			return false
		}
		time.Sleep(2 * time.Millisecond)
	}
	return true
}

func cgAcceptLine(verb string) string {
	return "[logind] " + verb + " dropped: its caller gave up before it ran -- nothing done (NWP-20261225-01)"
}

const cgLaneDrop = "dropped: its caller gave up while it waited for the lane -- request NOT written (NWP-20261225-01)"

// (a) an open client is not gone; (b) a client that wrote a request and closed is gone, and the whole request is still
// readable after the probe; (c) a conn with no unix descriptor is never gone.
func TestCallerGoneProbe(t *testing.T) {
	cli, srv := cgPair(t)
	if callerGone(srv) {
		t.Fatal("(a) an open client reads as gone")
	}
	req := "SET-TZ\nEurope/Paris\n"
	if _, err := cli.Write([]byte(req)); err != nil {
		t.Fatal(err)
	}
	if callerGone(srv) {
		t.Fatal("(a) an open client with a request in flight reads as gone")
	}
	// A client that shuts down only its write half to end its request (CloseWrite) still waits for the reply: it has
	// not given up. strictArgDrive and other handleLogin tests send this way.
	if err := cli.CloseWrite(); err != nil {
		t.Fatal(err)
	}
	time.Sleep(50 * time.Millisecond)
	if callerGone(srv) {
		t.Fatal("(a) a client that only shut down its write half reads as gone")
	}
	cli.Close()
	cgWait(t, "(b) the probe to see the closed client", func() bool { return callerGone(srv) })
	if !callerGone(srv) {
		t.Fatal("(b) a second probe of the closed client reads as not gone")
	}
	got, err := io.ReadAll(srv)
	if err != nil || string(got) != req {
		t.Fatalf("(b) after the probe the server read %q (err %v), want the whole request %q", got, err, req)
	}

	p1, p2 := net.Pipe()
	if callerGone(p1) {
		t.Fatal("(c) net.Pipe, open, reads as gone")
	}
	p2.Close()
	if callerGone(p1) {
		t.Fatal("(c) net.Pipe has no descriptor, so the probe must fail open, but it read as gone")
	}
	p1.Close()
}

// (d) SET-SYNC-INTERVAL from a closed client changes nothing and logs the accept line; from an open client it lands.
func TestCallerGoneSyncIntervalAtAccept(t *testing.T) {
	prev := syncIntervalPath
	t.Cleanup(func() { syncIntervalPath = prev })
	syncIntervalPath = filepath.Join(t.TempDir(), "sync-interval")
	dest := t.TempDir()
	log := captureStderrLive(t)

	cgJoin(t, cgRunLogin(cgClosedRequest(t, "SET-SYNC-INTERVAL\n600\n"), dest), "SET-SYNC-INTERVAL (closed)")
	if _, err := os.Stat(syncIntervalPath); !os.IsNotExist(err) {
		t.Fatalf("a SET-SYNC-INTERVAL whose caller had gone was written (stat err %v)", err)
	}
	if !cgSaw(log, cgAcceptLine("SET-SYNC-INTERVAL")) {
		t.Fatalf("no accept-time drop line; log:\n%s", log.String())
	}

	// The control: the same request from a client that waits for its reply lands.
	cli, srv := cgPair(t)
	if _, err := cli.Write([]byte("SET-SYNC-INTERVAL\n600\n")); err != nil {
		t.Fatal(err)
	}
	done := cgRunLogin(srv, dest)
	reply, _ := io.ReadAll(cli)
	cgJoin(t, done, "SET-SYNC-INTERVAL (open)")
	if strings.TrimSpace(string(reply)) != "OK" {
		t.Fatalf("control: an open client's SET-SYNC-INTERVAL replied %q", reply)
	}
	if got := syncIntervalGet(); got != 600 {
		t.Fatalf("control: an open client's SET-SYNC-INTERVAL did not land (interval %d)", got)
	}
}

// cgStageColdLock writes a resumable .coldlock and a sign-in failure record, and returns the marker's bytes.
func cgStageColdLock(t *testing.T, dest, name, uid string) []byte {
	t.Helper()
	marker := []byte(name + "\n" + uid + "\n\n\n\nY2dyZXN1bWV3cmFw\n")
	if err := os.WriteFile(filepath.Join(dest, ".coldlock"), marker, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dest, signinFailFile), []byte("cg\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	return marker
}

func cgColdLockUnchanged(t *testing.T, dest string, marker []byte) {
	t.Helper()
	if b, err := os.ReadFile(filepath.Join(dest, ".coldlock")); err != nil || string(b) != string(marker) {
		t.Fatalf(".coldlock changed: %q (err %v), want %q", b, err, marker)
	}
}

// (e) RESUME from a closed client against a staged .coldlock: dropped at accept -- no verify, .coldlock unchanged,
// the sign-in failure record untouched -- with the accept line exactly once and no lane drop.
func TestCallerGoneResumeAtAccept(t *testing.T) {
	rwLaneFree(t)
	dest := t.TempDir()
	w := cgFakeWorker(t, dest)
	marker := cgStageColdLock(t, dest, "cgresume", "41")
	log := captureStderrLive(t)

	cgJoin(t, cgRunLogin(cgClosedRequest(t, "RESUME\n1234\n"), dest), "RESUME (closed)")
	if ops := w.started(); len(ops) != 0 {
		t.Fatalf("a RESUME whose caller had gone started worker ops %v", ops)
	}
	cgColdLockUnchanged(t, dest, marker)
	if _, err := os.Stat(filepath.Join(dest, signinFailFile)); err != nil {
		t.Fatalf("the sign-in failure record was touched by a dropped RESUME (err %v)", err)
	}
	cgSaw(log, cgAcceptLine("RESUME"))
	if n := strings.Count(log.String(), cgAcceptLine("RESUME")); n != 1 {
		t.Fatalf("the RESUME accept-time drop line appears %d times, want 1; log:\n%s", n, log.String())
	}
	if strings.Contains(log.String(), cgLaneDrop) {
		t.Fatalf("the RESUME reached a worker lane; log:\n%s", log.String())
	}
}

// handleResume's own verify is gated: a caller gone by the time the verify holds its lane runs no verify, leaves the
// lock as it was and sends no WRONGPASS.
func TestCallerGoneResumeVerifyAtLane(t *testing.T) {
	rwLaneFree(t)
	dest := t.TempDir()
	w := cgFakeWorker(t, dest)
	marker := cgStageColdLock(t, dest, "cgverify", "42")
	log := captureStderrLive(t)

	srv := cgClosedRequest(t, "")
	done := make(chan struct{})
	go func() {
		defer close(done)
		handleResume(srv, dest, "1234")
	}()
	cgJoin(t, done, "handleResume")
	if ops := w.started(); len(ops) != 0 {
		t.Fatalf("a resume whose caller had gone started worker ops %v", ops)
	}
	cgColdLockUnchanged(t, dest, marker)
	if !cgSaw(log, "worker op=verify uid=42 "+cgLaneDrop) {
		t.Fatalf("no lane drop for the verify; log:\n%s", log.String())
	}
	if !cgSaw(log, "the gate gave up while the verify waited for the lane (NWP-20261225-01)") {
		t.Fatalf("no resume drop line; log:\n%s", log.String())
	}
	if strings.Contains(log.String(), "refused") {
		t.Fatalf("a dropped resume was logged as a refusal; log:\n%s", log.String())
	}
}

// (f) SET-TZ queued behind a held lane, client closed while it waits, lane released: settz never starts, the lane is
// free afterwards and the priority counter is back where it was.
func TestCallerGoneSetTzAtLane(t *testing.T) {
	lane := laneFor("settz")
	rwLaneFree(t)
	dest := t.TempDir()
	w := cgFakeWorker(t, dest)
	log := captureStderrLive(t)
	prio0, user0 := rwPrioWaiting.Load(), userOpWaiting.Load()

	lane.slot <- struct{}{} // another op holds the lane
	held := true
	t.Cleanup(func() {
		if held {
			<-lane.slot
		}
	})
	cli, srv := cgPair(t)
	if _, err := cli.Write([]byte("SET-TZ\nEurope/Paris\n")); err != nil {
		t.Fatal(err)
	}
	done := cgRunLogin(srv, dest)
	cgWaitStack(t, "SET-TZ to wait for the lane", "nowhereagent.triggerRoamWorkerGated(", "nowhereagent.handleSetTz(", "[chan send")
	cli.Close()
	cgWait(t, "the probe to see the closed client", func() bool { return callerGone(srv) })
	<-lane.slot // the holder finishes
	held = false
	cgJoin(t, done, "SET-TZ")

	if ops := w.started(); len(ops) != 0 {
		t.Fatalf("a SET-TZ whose caller gave up in the lane wait started worker ops %v", ops)
	}
	if _, err := os.Stat(filepath.Join(dest, lane.req)); !os.IsNotExist(err) {
		t.Fatalf("the dropped SET-TZ wrote its request (stat err %v)", err)
	}
	if !cgSaw(log, "worker op=settz uid= "+cgLaneDrop) {
		t.Fatalf("no lane drop line for settz; log:\n%s", log.String())
	}
	select {
	case lane.slot <- struct{}{}:
		<-lane.slot
	default:
		<-lane.slot // free it for the next test, then fail
		t.Fatal("the lane is still held after the dropped SET-TZ returned: the drop did not release the slot")
	}
	if p, u := rwPrioWaiting.Load(), userOpWaiting.Load(); p != prio0 || u != user0 {
		t.Fatalf("counters moved: rwPrioWaiting %d -> %d, userOpWaiting %d -> %d", prio0, p, user0, u)
	}
}

// The lane check on both acquisition arms -- the capped wait (playrestart) and the plain one (odrestore, which also
// counts userOpWaiting) -- returns errCallerGone, starts nothing, frees the slot and leaves the counters; a nil gone
// is triggerRoamWorkerKind and runs.
func TestCallerGoneLaneBothArms(t *testing.T) {
	rwLaneFree(t)
	for _, op := range []string{"playrestart", "odrestore"} {
		dest := t.TempDir()
		w := cgFakeWorker(t, dest)
		lane := laneFor(op)
		prio0, user0 := rwPrioWaiting.Load(), userOpWaiting.Load()
		if got := triggerRoamWorkerGated(func() bool { return true }, dest, op, "cglane", "", "43", "", "", "", "", nil); got != errCallerGone {
			t.Fatalf("%s: a gone caller got %q, want %s", op, got, errCallerGone)
		}
		if ops := w.started(); len(ops) != 0 {
			t.Fatalf("%s: a gone caller started worker ops %v", op, ops)
		}
		select {
		case lane.slot <- struct{}{}:
			<-lane.slot
		default:
			<-lane.slot
			t.Fatalf("%s: the drop did not release the slot", op)
		}
		if p, u := rwPrioWaiting.Load(), userOpWaiting.Load(); p != prio0 || u != user0 {
			t.Fatalf("%s: counters moved: rwPrioWaiting %d -> %d, userOpWaiting %d -> %d", op, prio0, p, user0, u)
		}
		if got := triggerRoamWorkerGated(func() bool { return false }, dest, op, "cglane", "", "43", "", "", "", "", nil); got != "OK" {
			t.Fatalf("%s: control: a caller still waiting got %q, want the worker's OK", op, got)
		}
		if ops := w.started(); len(ops) != 1 || ops[0] != op {
			t.Fatalf("%s: control: worker ops %v, want [%s]", op, ops, op)
		}
	}
}

// (g) an allow-listed verb waiting on sessionMu, client closed, lock released: dropped by the post-lock check.
func TestCallerGoneSessionLockWait(t *testing.T) {
	prev := deviceLabelPath
	t.Cleanup(func() { deviceLabelPath = prev })
	deviceLabelPath = filepath.Join(t.TempDir(), "device-label")
	dest := t.TempDir()
	log := captureStderrLive(t)

	sessionMu.Lock()
	locked := true
	t.Cleanup(func() {
		if locked {
			sessionMu.Unlock()
		}
	})
	cli, srv := cgPair(t)
	if _, err := cli.Write([]byte("SET-DEVICE-LABEL\nCg label\n")); err != nil {
		t.Fatal(err)
	}
	done := cgRunLogin(srv, dest)
	cgWaitStack(t, "SET-DEVICE-LABEL to wait for sessionMu", "nowhereagent.handleLogin(", "sync.(*Mutex).Lock")
	cli.Close()
	cgWait(t, "the probe to see the closed client", func() bool { return callerGone(srv) })
	locked = false
	sessionMu.Unlock()
	cgJoin(t, done, "SET-DEVICE-LABEL")

	if _, err := os.Stat(deviceLabelPath); !os.IsNotExist(err) {
		t.Fatalf("a SET-DEVICE-LABEL whose caller gave up in the sessionMu wait was written (stat err %v)", err)
	}
	want := "[logind] SET-DEVICE-LABEL dropped: its caller gave up while it waited for the session lock -- nothing done (NWP-20261225-01)"
	if !cgSaw(log, want) {
		t.Fatalf("no post-lock drop line; log:\n%s", log.String())
	}
}

// (h) the safety verbs are never on the list, and a closed client's COLD-LOCK still runs.
func TestCallerGoneSafetyVerbsStillRun(t *testing.T) {
	for _, v := range []string{"COLD-LOCK", "COLD-LOCK-IDLE", "COLD-LOCK-ABORT", "LOGOUT", "LOGOFF", "DROP-CACHES",
		"EVICT-RECHECK", "EVICT-RECHECK-SAVED", "CLEAN-STORAGE", "BACKUP", "END-UNSAVED", "RESTART-UNSAVED", "ROAM-IN",
		"CREATE", "STATUS", "GET-COLDLOCK", "SAVE-NET-METERED", "SAVE-NET-UNMETERED", "ARM-PIN", "EXPECT-SHRINK-ANDROID",
		"EXPECT-SHRINK-INFERRED", "CLAIM-LEFTOVER"} {
		if callerGoneVerb(v) {
			t.Errorf("%s is on the caller-gone list: a closed caller would cancel a request that must still run", v)
		}
	}
	for _, v := range []string{"RESUME", "SET-TZ", "APPLY-LOCATION", "APPLY-MOBILE-DATA", "SET-SYNC-INTERVAL",
		"SET-DEVICE-LABEL", "SET-PIN", "DELETE", "SET-BINDING", "RELAY-ENDPOINT", "ROLLBACK-GATE", "ADOPT-FIDO2",
		"FREE-MEDIA-CACHE", "MEDIA-RESTART", "EXPORT", "EXPORT-MEDIA", "REPORT-ISSUE"} {
		if !callerGoneVerb(v) {
			t.Errorf("control: %s is not on the caller-gone list", v)
		}
	}

	dest := t.TempDir()
	if err := markRoamSession(dest, "cgcoldlock", "pw", "78", ""); err != nil {
		t.Fatal(err)
	}
	coldLockMu.Lock()
	coldLockRunning, coldLockRevoking, coldLockBellAt = true, false, 0 // a teardown already running: the cheap path
	coldLockMu.Unlock()
	t.Cleanup(func() { coldLockMu.Lock(); coldLockRunning = false; coldLockMu.Unlock() })
	log := captureStderrLive(t)
	cgJoin(t, cgRunLogin(cgClosedRequest(t, "COLD-LOCK\n"), dest), "COLD-LOCK (closed)")
	if !cgSaw(log, "cold-lock already in flight for user 78 -- not starting a second") {
		t.Fatalf("a closed client's COLD-LOCK did not run; log:\n%s", log.String())
	}
	if strings.Contains(log.String(), "COLD-LOCK dropped") {
		t.Fatalf("a COLD-LOCK was dropped; log:\n%s", log.String())
	}
}

// RF-001: ROLLBACK-GATE is the gate's "Restore last good version" after a failed sign-in. Its sender reads the reply
// and reports an empty one as "Couldn't restore", so a closed caller cancels it at accept and after the wait for
// sessionMu: rollbackHead never runs and the stored head stays where it was.
func TestCallerGoneRollbackGate(t *testing.T) {
	if !callerGoneVerb("ROLLBACK-GATE") {
		t.Fatal("ROLLBACK-GATE is not on the caller-gone list: an abandoned gate rollback still moves the stored head")
	}
	dest := t.TempDir()
	log := captureStderrLive(t)
	req := "ROLLBACK-GATE\ncgrollback\npw\n\n"

	cgJoin(t, cgRunLogin(cgClosedRequest(t, req), dest), "ROLLBACK-GATE (closed, at accept)")
	if !cgSaw(log, cgAcceptLine("ROLLBACK-GATE")) {
		t.Fatalf("no accept-time drop line for ROLLBACK-GATE; log:\n%s", log.String())
	}

	sessionMu.Lock()
	locked := true
	t.Cleanup(func() {
		if locked {
			sessionMu.Unlock()
		}
	})
	cli, srv := cgPair(t)
	if _, err := cli.Write([]byte(req)); err != nil {
		t.Fatal(err)
	}
	done := cgRunLogin(srv, dest)
	cgWaitStack(t, "ROLLBACK-GATE to wait for sessionMu", "nowhereagent.handleLogin(", "sync.(*Mutex).Lock")
	cli.Close()
	cgWait(t, "the probe to see the closed client", func() bool { return callerGone(srv) })
	locked = false
	sessionMu.Unlock()
	cgJoin(t, done, "ROLLBACK-GATE (closed, after sessionMu)")
	want := "[logind] ROLLBACK-GATE dropped: its caller gave up while it waited for the session lock -- nothing done (NWP-20261225-01)"
	if !cgSaw(log, want) {
		t.Fatalf("no post-lock drop line for ROLLBACK-GATE; log:\n%s", log.String())
	}
	if strings.Contains(log.String(), "rollback-gate") {
		t.Fatalf("an abandoned ROLLBACK-GATE reached rollbackHead; log:\n%s", log.String())
	}
}

// NWP-20261226-01: the gate gave up while roamd's verify RAN, not while it waited for the lane. The verify has already
// answered, so the lane check cannot see it; the check after the verify must, before anything commits.

// cgVerifyGoneLine is the one line an abandoned resume logs, whatever the proof and the verify answered.
func cgVerifyGoneLine(uid string) string {
	return "[logind] resume user " + uid + ": the gate gave up while the verify ran (NWP-20261226-01) -- not resumed; " +
		"the lock is kept and the gate still offers the resume; the CE may stay readable until a retry resumes it or " +
		"the session is wiped"
}

// cgMidVerify is what a resume left behind: the worker ops it started, its reply (when the client stayed), its
// "[logind] resume " lines, and the lock it faced.
type cgMidVerify struct {
	l      crLocked
	ops    []string
	reply  string
	lines  []string
	log    string
	parked string // the stand-in for roamd's parked accounts_de.db directory
}

// cgResumeMidVerify cold-locks a PIN session (crLock: profile "alice", user 10, PIN 4821) and sends RESUME <entry> over a
// real unix socket. The fake roamd's verify closes the client when hangUp is set, waits (bounded) until callerGone sees
// it, and then answers verifyOut. Its deunpark removes the parked directory, as roamd's de_unpark does.
func cgResumeMidVerify(t *testing.T, entry, verifyOut string, hangUp bool) cgMidVerify {
	t.Helper()
	rwLaneFree(t)
	r := cgMidVerify{l: crLock(t, crKind{name: "pin", pin: "4821"})}
	r.parked = filepath.Join(r.l.dest, "cg-depark", "10")
	if err := os.MkdirAll(r.parked, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(r.parked, "accounts_de.db"), []byte("cg-parked-de"), 0o600); err != nil {
		t.Fatal(err)
	}
	w := cgFakeWorker(t, r.l.dest)
	cli, srv := cgPair(t)
	seen := make(chan bool, 1)
	w.answer = func(op string) string {
		switch op {
		case "verify":
			if hangUp {
				cli.Close()
				deadline := time.Now().Add(5 * time.Second)
				for !callerGone(srv) && time.Now().Before(deadline) {
					time.Sleep(2 * time.Millisecond)
				}
				seen <- callerGone(srv)
			}
			return verifyOut
		case "deunpark":
			os.RemoveAll(r.parked)
		}
		return "OK"
	}
	log := captureStderrLive(t)
	done := make(chan struct{})
	go func() {
		defer close(done)
		handleResume(srv, r.l.dest, entry)
	}()
	if !hangUp {
		cli.SetReadDeadline(time.Now().Add(10 * time.Second))
		line, _ := bufio.NewReader(cli).ReadString('\n')
		r.reply = strings.TrimRight(line, "\r\n")
	}
	cgJoin(t, done, "handleResume")
	if hangUp {
		select {
		case ok := <-seen:
			if !ok {
				t.Fatal("control failed: the probe never saw the client close during the verify")
			}
		default:
			t.Fatal("control failed: the verify never ran, so the hang-up was not inside it")
		}
	}
	r.ops = w.started()
	if hangUp {
		cgSaw(log, cgVerifyGoneLine("10"))
	} else {
		cgSaw(log, "CE unlocked, session re-armed")
	}
	r.log = log.String()
	for _, ln := range strings.Split(r.log, "\n") {
		if strings.Contains(ln, "[logind] resume ") {
			r.lines = append(r.lines, ln)
		}
	}
	return r
}

// cgAssertAbandoned: an abandoned resume ran the verify and nothing after it, and left the lock as it found it.
func cgAssertAbandoned(t *testing.T, r cgMidVerify) {
	t.Helper()
	if len(r.ops) != 1 || r.ops[0] != "verify" {
		t.Errorf("an abandoned resume started worker ops %v, want exactly [verify] (no deunpark, resumeclear, btresume)", r.ops)
	}
	crAssertUntouched(t, r.l) // .coldlock byte for byte, no .roamsession or .sessionpin, the queues, no key material
	ents, err := os.ReadDir(r.parked)
	if err != nil || len(ents) != 1 || ents[0].Name() != "accounts_de.db" {
		t.Errorf("the parked account directory was touched: entries %v (err %v)", ents, err)
	}
	if b, err := os.ReadFile(filepath.Join(r.parked, "accounts_de.db")); err != nil || string(b) != "cg-parked-de" {
		t.Errorf("the parked account file changed: %q (err %v)", b, err)
	}
	if n := strings.Count(r.log, cgVerifyGoneLine("10")); n != 1 {
		t.Errorf("the abandoned-resume line appears %d times, want 1; log:\n%s", n, r.log)
	}
	if strings.Contains(r.log, "refused") {
		t.Errorf("an abandoned resume was logged as a refusal; log:\n%s", r.log)
	}
	if strings.Contains(r.log, "CE unlocked, session re-armed") {
		t.Errorf("an abandoned resume was committed; log:\n%s", r.log)
	}
}

// (i) a PROVEN entry whose gate hangs up while the verify runs, and the verify then answers OK: not committed.
func TestCallerGoneResumeDuringVerify(t *testing.T) {
	cgAssertAbandoned(t, cgResumeMidVerify(t, "4821", "OK", true))
}

// (j) a WRONG entry (the decoy path, the verify answers FAIL) whose gate hangs up while the verify runs: the same one
// line, byte for byte equal to a proven entry's with the uid masked, and no refusal -- the line does not reveal the proof.
func TestCallerGoneResumeDuringVerifyWrongEntry(t *testing.T) {
	lines := map[string][]string{}
	for _, tc := range []struct{ name, entry, out string }{{"proven", "4821", "OK"}, {"wrong", "0000", "FAIL"}} {
		t.Run(tc.name, func(t *testing.T) {
			r := cgResumeMidVerify(t, tc.entry, tc.out, true)
			cgAssertAbandoned(t, r)
			for _, ln := range r.lines {
				lines[tc.name] = append(lines[tc.name], strings.Replace(ln, "resume user 10:", "resume user <uid>:", 1))
			}
		})
	}
	if len(lines["wrong"]) == 0 {
		t.Fatal("control failed: the wrong entry logged no resume line, so the comparison below proves nothing")
	}
	if strings.Join(lines["proven"], "\n") != strings.Join(lines["wrong"], "\n") {
		t.Errorf("an abandoned PROVEN resume and an abandoned WRONG one logged differently -- the log is an oracle:"+
			"\n proven: %q\n wrong:  %q", lines["proven"], lines["wrong"])
	}
}

// (k) the control: the same proven resume with the client left open completes, so the check bites only on a hang-up.
func TestCallerGoneResumeDuringVerifyControl(t *testing.T) {
	r := cgResumeMidVerify(t, "4821", "OK", false)
	if r.reply != "OK 10" {
		t.Fatalf("an open client's proven resume replied %q, want OK 10; log:\n%s", r.reply, r.log)
	}
	if clwExists(r.l.dest, ".coldlock") {
		t.Error("an open client's proven resume kept .coldlock")
	}
	if len(r.ops) < 2 || r.ops[0] != "verify" || r.ops[1] != "deunpark" {
		t.Errorf("an open client's proven resume started %v, want verify then deunpark", r.ops)
	}
	if strings.Contains(r.log, cgVerifyGoneLine("10")) {
		t.Errorf("an open client's resume logged the abandoned-resume line; log:\n%s", r.log)
	}
}
