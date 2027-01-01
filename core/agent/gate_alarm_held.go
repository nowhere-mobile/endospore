package main

import (
	"net"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

// The gate's alarm across an Android restart. GET-GATE-ALARM hands a session's next alarm time to the gate once, and the
// gate sets it in Android's AlarmManager. When system_server restarts without a power-off, AlarmManager has forgotten it,
// and this process lives on. So the time stays in this process's memory until the gate says the alarm is over (GATE-TRACE
// cancel-login or cancel-dismiss) or a relay says the session has none, and a gate process that did not take it gets it
// again when it asks. A cold-locked session that is resumed ends it too (gateAlarmEnd): its own clock rings from then on,
// and the next cold lock relays anew. A power-off ends this process and the alarm with it, as #151 decided. The time is never logged:
// gate.log holds one of four buckets (#33). What is given again carries no count of automatic snoozes, so an alarm nobody
// answers can start its three over when the gate's process ends between two of them.

const (
	// gateAlarmLate is how long after its time an alarm still rings when Android was down, or ringing, at that time. The
	// gate rings an unanswered alarm for 10 minutes (GateAlarmAuto.RING_MS).
	gateAlarmLate = 15 * time.Minute
	// gateAlarmSoon is how far ahead a late alarm is handed out: the gate sets no alarm for a time that has passed.
	gateAlarmSoon = 5 * time.Second
)

// gateAlarmTaken is the alarm a gate process has set: its time in epoch milliseconds (0: none) and that process.
type gateAlarmTaken struct {
	when int64
	pid  int
}

// gateAlarmHeld is the alarm the gate has set, under gateAlarmMu.
var gateAlarmHeld gateAlarmTaken

// gatePeerPID is a seam for tests: the process that asks.
var gatePeerPID = peerPID

// gateAlarmTake notes the time that the gate process pid takes. The caller holds gateAlarmMu.
func gateAlarmTake(when string, pid int) {
	n, err := strconv.ParseInt(strings.TrimSpace(when), 10, 64)
	if err != nil || n < 0 {
		n = 0
	}
	gateAlarmHeld = gateAlarmTaken{when: n, pid: pid}
}

// gateAlarmAgain answers the gate process pid when no relay waits: the time another gate process took, while it lies ahead;
// for one that came due in the last gateAlarmLate a time just ahead, once, so that a ring that ends the gate's process
// cannot repeat without end; "" for none. The caller holds gateAlarmMu.
func gateAlarmAgain(pid int, now time.Time) string {
	h := gateAlarmHeld
	if h.when == 0 || pid <= 0 || pid == h.pid {
		return ""
	}
	due := time.UnixMilli(h.when)
	if due.After(now.Add(gateAlarmSoon)) {
		gateAlarmHeld.pid = pid
		return strconv.FormatInt(h.when, 10)
	}
	gateAlarmHeld = gateAlarmTaken{}
	if now.Sub(due) > gateAlarmLate {
		return ""
	}
	return strconv.FormatInt(now.Add(gateAlarmSoon).UnixMilli(), 10)
}

// gateAlarmEnd drops the alarm.
func gateAlarmEnd() {
	gateAlarmMu.Lock()
	defer gateAlarmMu.Unlock()
	gateAlarmHeld = gateAlarmTaken{}
}

// gateAlarmTraced follows what the gate did with its alarm: a snooze moves it, a sign-in and a dismissal end it. The gate
// also reports the first setting of a relayed alarm, with whole seconds, and that of a late one; neither moves it.
func gateAlarmTraced(verb, key string, val, pid int, now time.Time) {
	gateAlarmMu.Lock()
	defer gateAlarmMu.Unlock()
	switch verb {
	case "cancel-login", "cancel-dismiss":
		gateAlarmHeld = gateAlarmTaken{}
	case "armed", "armed-inexact":
		at := now.Add(time.Duration(val) * time.Second).UnixMilli()
		if key != "in" || val <= 60 {
			return
		}
		if d := at - gateAlarmHeld.when; d < -5000 || d > 5000 {
			gateAlarmHeld = gateAlarmTaken{when: at, pid: pid}
		}
	}
}

// peerPID is the process at the other end of a connection, -1 when it is not known.
func peerPID(conn net.Conn) int {
	uc, ok := conn.(*net.UnixConn)
	if !ok {
		return -1
	}
	raw, err := uc.SyscallConn()
	if err != nil {
		return -1
	}
	pid := -1
	raw.Control(func(fd uintptr) {
		if cred, err := unix.GetsockoptUcred(int(fd), unix.SOL_SOCKET, unix.SO_PEERCRED); err == nil {
			pid = int(cred.Pid)
		}
	})
	return pid
}
