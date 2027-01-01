package main

import (
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// The gate sets the alarm that GET-GATE-ALARM hands it in Android's AlarmManager, and an Android restart empties that. The
// daemon lives on, so it answers the gate's next process with the same alarm. These tests drive the real dispatcher;
// asGateProcess says which process asks.

// asGateProcess makes the user-0 gate's process pid the caller.
func asGateProcess(t *testing.T, pid int) {
	t.Helper()
	old := gatePeerPID
	gatePeerPID = func(net.Conn) int { return pid }
	t.Cleanup(func() { gatePeerPID = old })
}

// heldSetup relays an alarm an hour ahead and has gate process 100 take it.
func heldSetup(t *testing.T) (dest, when string) {
	t.Helper()
	gateLogTestFile(t)
	gatePeer(t, 0)
	gateAlarmHeld = gateAlarmTaken{}
	t.Cleanup(func() { gateAlarmHeld = gateAlarmTaken{} })
	dest, when = t.TempDir(), relayFutureMs()
	if got := evictConn(t, dest, "SET-GATE-ALARM\n"+when+"\n"); got != "OK" {
		t.Fatalf("SET-GATE-ALARM = %q", got)
	}
	asGateProcess(t, 100)
	if got := evictConn(t, dest, "GET-GATE-ALARM\n"); got != when {
		t.Fatalf("GET-GATE-ALARM = %q, want %q", got, when)
	}
	return dest, when
}

func heldGet(t *testing.T, dest string, pid int) string {
	t.Helper()
	asGateProcess(t, pid)
	return evictConn(t, dest, "GET-GATE-ALARM\n")
}

// heldAbout is whether an answer lies within a few seconds of now + in.
func heldAbout(answer string, in time.Duration) bool {
	n, err := strconv.ParseInt(answer, 10, 64)
	d := time.Until(time.UnixMilli(n)) - in
	return err == nil && d > -10*time.Second && d < 10*time.Second
}

func TestGateAlarmRelay_ANewGateProcessGetsItAgain(t *testing.T) {
	dest, when := heldSetup(t)
	if got := heldGet(t, dest, 100); got != "0" {
		t.Errorf("the process that has set it gets %q, want 0", got)
	}
	if got := heldGet(t, dest, 200); got != when { // the first after an Android restart
		t.Errorf("the next gate process gets %q, want %q", got, when)
	}
	if got := heldGet(t, dest, 200); got != "0" {
		t.Errorf("asked again it gets %q, want 0", got)
	}
	if got := heldGet(t, dest, 300); got != when { // a second restart
		t.Errorf("the one after that gets %q, want %q", got, when)
	}
	if got := heldGet(t, dest, -1); got != "0" {
		t.Errorf("a caller whose process is not known gets %q, want 0", got)
	}
}

func TestGateAlarmRelay_ASignInADismissalAndAClearEndIt(t *testing.T) {
	for _, req := range []string{"GATE-TRACE\ncancel-login\n", "GATE-TRACE\ncancel-dismiss\n", "SET-GATE-ALARM\n0\n"} {
		dest, _ := heldSetup(t)
		if got := evictConn(t, dest, req); got != "OK" {
			t.Fatalf("%q = %q", req, got)
		}
		if got := heldGet(t, dest, 200); got != "0" {
			t.Errorf("after %q the next gate process gets %q, want 0", req, got)
		}
	}
}

func TestGateAlarmRelay_ASnoozeMovesIt(t *testing.T) {
	dest, when := heldSetup(t)
	evictConn(t, dest, "GATE-TRACE\narmed in=3599\n") // the gate's report of the alarm it has just set
	evictConn(t, dest, "GATE-TRACE\nfired\n")
	if got := heldGet(t, dest, 200); got != when {
		t.Errorf("the gate's own report moved the alarm: %q, want %q", got, when)
	}
	evictConn(t, dest, "GATE-TRACE\narmed in=540\n")
	if got := heldGet(t, dest, 300); !heldAbout(got, 540*time.Second) {
		t.Errorf("after a snooze of nine minutes the next gate process gets %q", got)
	}
}

func TestGateAlarmRelay_DueWhileAndroidWasDownItRingsOnce(t *testing.T) {
	dest, _ := heldSetup(t)
	gateAlarmHeld.when = time.Now().Add(-40 * time.Second).UnixMilli()
	got := heldGet(t, dest, 200)
	if n, err := strconv.ParseInt(got, 10, 64); err != nil || !time.UnixMilli(n).After(time.Now()) || !heldAbout(got, gateAlarmSoon) {
		t.Fatalf("an alarm that came due during the restart: %q, want a time just ahead", got)
	}
	evictConn(t, dest, "GATE-TRACE\narmed in=4\n")
	if got := heldGet(t, dest, 300); got != "0" {
		t.Errorf("a ring that ends the gate's process rings again without end: %q", got)
	}
}

func TestGateAlarmRelay_LongPastItIsDropped(t *testing.T) {
	dest, _ := heldSetup(t)
	gateAlarmHeld.when = time.Now().Add(-gateAlarmLate - time.Minute).UnixMilli()
	if got := heldGet(t, dest, 200); got != "0" {
		t.Errorf("an alarm of %s ago: %q, want 0", gateAlarmLate+time.Minute, got)
	}
}

func TestGateAlarmRelay_AWaitingRelayComesFirst(t *testing.T) {
	dest, _ := heldSetup(t)
	next := strconv.FormatInt(time.Now().Add(2*time.Hour).UnixMilli(), 10)
	evictConn(t, dest, "SET-GATE-ALARM\n"+next+"\n")
	for _, pid := range []int{200, 300} {
		if got := heldGet(t, dest, pid); got != next {
			t.Errorf("gate process %d gets %q, want the newer relay %q", pid, got, next)
		}
	}
}

func TestGateAlarmRelay_TheAskingProcessIsKnown(t *testing.T) {
	d, err := os.MkdirTemp("", "ga")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(d)
	l, err := net.Listen("unix", filepath.Join(d, "s"))
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	c, err := net.Dial("unix", filepath.Join(d, "s"))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	s, err := l.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if got := peerPID(s); got != os.Getpid() {
		t.Errorf("peerPID = %d, want %d", got, os.Getpid())
	}
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	if got := peerPID(a); got != -1 {
		t.Errorf("peerPID of a pipe = %d, want -1", got)
	}
}

func TestGateAlarmRelay_TheLogHoldsNoTime(t *testing.T) {
	logPath := gateLogTestFile(t)
	dest, when := heldSetup(t)
	heldGet(t, dest, 200)
	if l := relayLog(t, logPath); strings.Contains(l, when) || strings.Contains(l, when[:10]) {
		t.Errorf("gate.log holds the alarm's time: %q", l)
	}
}

// A resumed session's own clock rings again, and its owner can change or dismiss the alarm there. A refused resume leaves the
// session cold and the gate's alarm with it.
func TestGateAlarmRelay_AResumeEndsIt(t *testing.T) {
	l := crLock(t, crKinds[0])
	crStartFake(t, l.dest, &crFake{mode: "openAny"})
	t.Cleanup(func() { gateAlarmHeld = gateAlarmTaken{} })
	held := gateAlarmTaken{when: time.Now().Add(time.Hour).UnixMilli(), pid: 100}
	gateAlarmHeld = held
	if got := crResume(t, l.dest, "not it"); got != "WRONGPASS" {
		t.Fatalf("a wrong entry: %q", got)
	}
	if gateAlarmHeld != held {
		t.Error("a refused resume ended the gate's alarm")
	}
	if got := crResume(t, l.dest, l.unlock); got != "OK 10" {
		t.Fatalf("the right entry: %q", got)
	}
	if gateAlarmHeld != (gateAlarmTaken{}) {
		t.Error("the gate's alarm is still held after the session was resumed")
	}
}
