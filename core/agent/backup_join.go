package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"strings"
	"time"
)

// NWP-20261201-07, the daemon half of the 2026-11-07 decision (docs/product-decisions.md, "each profile chooses when
// its periodic saves run"): a Back up now tap while a save is running joins that save and is never refused with "try
// again". The reply stays BUSY <why>, so a chooser of either age keeps working; only login.log says "joined". When the
// tap came from the back-online notice and the running save started before the reconnect, that save cannot clear the
// notice, so one more Back up now runs as soon as it ends.
//
// The notice's tap sends `BACKUP\nAFTER <unix seconds of the reconnect>\n` in one write, so the stamp is already in
// the dispatcher's reader and costs no wait. Every other caller sends a bare BACKUP and waits out backupAfterWait.

// backupAfterWait bounds the read of the optional AFTER line. A bare BACKUP holds sessionMu for this long.
var backupAfterWait = 250 * time.Millisecond

// queuedSavePoll is the waiter's tick; queuedSaveDeadline is how long it may wait: one announced seal's whole life.
var queuedSavePoll = 2 * time.Second
var queuedSaveDeadline = sealRunExpiry

// queuedSaveArmed: a waiter is running. Guarded by pendingReapMu, so six taps arm one waiter.
var queuedSaveArmed bool

// queuedSaveAfter is the running waiter's own after: the second from which it counts a save as the one it waits for.
// Guarded by pendingReapMu and set with queuedSaveArmed. NWP-20270102-22 (RF-006): BUSY session-lock-queued carries
// it on a second line, so the chooser follows the save the waiter counts, not one bounded by its own clock.
var queuedSaveAfter int64

// queuedSaveBase is lastSealStartedAt as read when the running waiter was armed, under the same pendingReapMu hold.
// NWP-20270102-22 (RF-008, RF-009): a save dispatched since then (lastSealStartedAt above it) and announced at or after
// the waiter's after is THE newer save, running or ended, and no other save is. BUSY session-lock-queued carries the
// base beside after, so the chooser (BackupNowReply.newSave) applies the same rule to the same two numbers and follows
// exactly the save the waiter drops for. A save that ran at the arm, or was dispatched in the base's own second, is
// counted by neither: the waiter waits for it to end and starts the queued save, which the chooser then follows.
var queuedSaveBase int64

// queuedSaveStart is the waiter's Back up now, a hook for the tests. It is assigned in init because a package-level
// initializer here is an initialization cycle: startQueuedBackup -> handleBackup -> runQueuedSave -> queuedSaveStart.
var queuedSaveStart func(dest string) string

func init() { queuedSaveStart = startQueuedBackup }

// queuedSaveStep's answers. Every DROP has its own value, so one switch decides both the arm and the log's class.
const (
	queuedStepWait = iota
	queuedStepStart
	queuedDropSessionEnded
	queuedDropSignOut
	queuedDropLanded
	queuedDropNewerSave
)

var queuedDropWord = map[int]string{
	queuedDropSessionEnded: "session-ended",
	queuedDropSignOut:      "sign-out",
	queuedDropLanded:       "landed",
	queuedDropNewerSave:    "newer-save",
}

// parseBackupAfter is the reconnect stamp in exactly `AFTER <1-18 digits>`, 0 for anything else.
func parseBackupAfter(line string) int64 {
	digits, ok := strings.CutPrefix(strings.TrimSpace(line), "AFTER ")
	if !ok || len(digits) < 1 || len(digits) > 18 {
		return 0
	}
	var v int64
	for _, c := range digits {
		if c < '0' || c > '9' {
			return 0
		}
		v = v*10 + int64(c-'0')
	}
	return v
}

// readBackupAfter reads the optional line after BACKUP, then gives the connection back handleLogin's deadline. A line
// cut by the deadline parses as a smaller stamp or as 0, and neither can queue a save the tap did not need.
func readBackupAfter(conn net.Conn, r *bufio.Reader) int64 {
	conn.SetReadDeadline(time.Now().Add(backupAfterWait))
	line, _ := r.ReadString('\n')
	conn.SetDeadline(time.Now().Add(loginConnDeadline))
	return parseBackupAfter(line)
}

// joinsRunningSave: a busy reason that IS a running save. Any other reason (login, user-op-waiting) stays a refusal.
func joinsRunningSave(why string) bool {
	return why == "seal-in-flight" || strings.HasPrefix(why, "seal-run:")
}

// queueFollowUp decides whether a joined tap needs one more save: it carries the reconnect stamp, the running save is
// not a sign-out (that saves everything), the running save was announced before the reconnect and no waiter is armed.
// An announce at the reconnect's own second counts as after it, the chooser's own boundary (BackNowCycle.onLanded).
func queueFollowUp(after int64, kind string, runAt time.Time, armed bool) bool {
	if after <= 0 || strings.HasPrefix(kind, "logoff") || armed {
		return false
	}
	return runAt.IsZero() || runAt.Unix() < after
}

// followUpWord is the login.log vocabulary for what a joined tap did about a follow-up.
func followUpWord(kind string, armed, queued bool) string {
	switch {
	case queued:
		return "queued"
	case strings.HasPrefix(kind, "logoff"):
		return "none for a sign-out"
	case armed:
		return "already queued"
	}
	return "not needed"
}

// backupJoinLocked is the join's decision, taken under pendingReapMu in the same hold as backupBusyReason so two taps
// cannot both arm a waiter. It returns the log word and whether the caller starts the waiter, after its unlock.
func backupJoinLocked(why string, after int64) (word string, queue bool) {
	if !joinsRunningSave(why) {
		return "", false
	}
	armed := queuedSaveArmed
	queue = queueFollowUp(after, sealRunKind, sealRunAt, armed)
	if queue {
		queuedSaveArmed = true
		queuedSaveAfter = after
		queuedSaveBase = lastSealStartedAt.Load()
	}
	return followUpWord(sealRunKind, armed, queue), queue
}

// queuedSaveStep is one waiter tick. Pure; the caller holds pendingReapMu and passes the globals in. landed is
// lastLandedSealStartedAt, the announce stamp of the last save that landed. lastStart is lastSealStartedAt and base
// its value when the waiter was armed (queuedSaveBase): a save dispatched since, announced at or after after, is the
// newer save whether it still runs or already ended, landed or not (NWP-20270102-22, RF-008). It is the ONLY newer-save
// rule: the waiter ticks every queuedSavePoll, so a rule on the live run (kind, runAt) dropped for a save it happened
// to see running and started a second save for the same save when it failed between two ticks, and the chooser could
// not tell which. kind and runAt still decide the sign-out drop and the busy wait.
func queuedSaveStep(now time.Time, armedUID, liveUID, kind string, runAt time.Time, sealBusy bool, loginWin time.Time, userWaiting int32, landed, after, lastStart, base int64) int {
	switch {
	case liveUID != armedUID:
		return queuedDropSessionEnded
	case strings.HasPrefix(kind, "logoff"):
		return queuedDropSignOut
	case landed >= after:
		return queuedDropLanded
	case lastStart > base && lastStart >= after:
		return queuedDropNewerSave
	}
	if backupBusyReason(now, sealBusy, loginWin, userWaiting, kind, runAt) != "" {
		return queuedStepWait
	}
	return queuedStepStart
}

// backupQueueAtSessionLock is NWP-20261230-25: a Back up now refused at the dispatcher's TryLock (the sign-in's own
// work holds sessionMu for minutes) queues one Back up now instead of a "try again". It reads the marker without
// sessionMu, as the waiter does. No live session, or a local-only one, queues nothing: the caller keeps its bare BUSY.
// after is the tap's own second, so a save announced at or after the tap that lands or runs is the save the user
// asked for, and the waiter drops (queuedSaveStep). startQueuedBackup's own TryLock keeps it waiting while the lock is
// held. The flag is the join's, so a join and a session-lock tap together arm one waiter. after and base are the
// running waiter's own (queuedSaveAfter, queuedSaveBase): this tap's when it armed the waiter, else the earlier tap's
// or join's that did (NWP-20270102-22, RF-006, RF-009), and the reply carries both.
func backupQueueAtSessionLock(dest string, now time.Time) (queued bool, word string, after, base int64) {
	name, _, uid := readRoamSession(dest)
	if name == "" || uid == "" || localOnlySession(dest) {
		return false, "", 0, 0
	}
	pendingReapMu.Lock()
	armed := queuedSaveArmed
	if !armed {
		queuedSaveArmed = true
		queuedSaveAfter = now.Unix()
		queuedSaveBase = lastSealStartedAt.Load()
	}
	after, base = queuedSaveAfter, queuedSaveBase
	pendingReapMu.Unlock()
	if armed {
		return true, "already queued", after, base
	}
	goSafe("queued-backup", func() { runQueuedSave(dest, uid, after, "session-lock") })
	return true, "queued", after, base
}

// runQueuedSave is the waiter: it holds no lock while it sleeps and no worker lane at all. The defer clears the flag
// on a panic too, or no follow-up could ever be queued again in this daemon's life. why names what queued it in the
// start line: "follow-up" (a join, from before the reconnect) or "session-lock" (backupQueueAtSessionLock).
func runQueuedSave(dest, armedUID string, after int64, why string) {
	defer func() {
		pendingReapMu.Lock()
		queuedSaveArmed = false
		pendingReapMu.Unlock()
	}()
	drop := func(why string) { fmt.Fprintf(os.Stderr, "[logind] queued save dropped: %s\n", why) }
	pendingReapMu.Lock()
	base := queuedSaveBase // set with the flag that armed this waiter; no other arm happens while it runs
	pendingReapMu.Unlock()
	deadline := time.Now().Add(queuedSaveDeadline)
	settleLogged := false
	for {
		time.Sleep(queuedSavePoll)
		now := time.Now()
		if !now.Before(deadline) {
			drop("expired")
			return
		}
		_, _, liveUID := readRoamSession(dest)
		pendingReapMu.Lock()
		step := queuedSaveStep(now, armedUID, liveUID, sealRunKind, sealRunAt, sealInFlight, loginSettleUntil, userOpWaiting.Load(), lastLandedSealStartedAt.Load(), after, lastSealStartedAt.Load(), base)
		pendingReapMu.Unlock()
		switch step {
		case queuedStepWait:
		case queuedStepStart:
			// NWP-20270101-03: the sign-in's settle for this user runs first, at most convergeSettleHoldMax past its
			// deadline; the queued deadline still applies.
			if convergeSettleHeld(armedUID, now) {
				if !settleLogged {
					settleLogged = true
					fmt.Fprint(os.Stderr, "[logind] queued save waits for the sign-in's settle (NWP-20270101-03)\n")
				}
				continue
			}
			switch reply := queuedSaveStart(dest); {
			case reply == "OK":
				fmt.Fprintf(os.Stderr, "[logind] queued save started (%s)\n", why)
				return
			case strings.HasPrefix(reply, "BUSY"):
				continue
			default:
				drop("session-ended")
				return
			}
		default:
			drop(queuedDropWord[step])
			return
		}
	}
}

// replyRecorder is the connection startQueuedBackup hands to handleBackup, which only writes to it.
type replyRecorder struct {
	net.Conn
	b strings.Builder
}

func (c *replyRecorder) Write(p []byte) (int, error) { return c.b.Write(p) }

// startQueuedBackup is a plain Back up now from the waiter: the dispatcher's TryLock, then handleBackup with no stamp,
// so its claim, its goroutine, its verdict and its landed stamp have one copy. It returns the reply's first line.
func startQueuedBackup(dest string) string {
	if !sessionMu.TryLock() {
		return "BUSY"
	}
	defer sessionMu.Unlock()
	c := &replyRecorder{}
	handleBackup(c, dest)
	line, _, _ := strings.Cut(c.b.String(), "\n")
	return line
}
