package main

import (
	"fmt"
	"net"
	"os"
)

// NWP-20261226-07: a BUSY reply is never silent. Before this slice several sites answered a caller BUSY and wrote no
// login.log line, so a refused user-facing read or write could not be told apart from a real answer afterwards (the
// relay row's RELAY-STATUS "answers BUSY and logs nothing"). answerBusy writes the same bare BUSY those sites wrote
// and one fixed line beside it.
//
// The line holds the verb and a reason class, nothing else: no profile name, no uid, no request data. That keeps it
// inside the blind-login rule -- a BUSY answer depends on no credential, so its log line must not depend on one.
// verb is a protocol word the caller passes as a constant, or a name the caller has already matched against a fixed
// list of verbs. class is one of the constants below; TestBusyReplyClassesClosed fails a call that passes anything
// else.
//
// NWP-20261228-10: a BUSY decided as a returned string and written by a caller (exportSealState, rerunReap) is written
// through answerBusy by that caller too; TestBusyReplyDecidersClassified fails a function that returns a BUSY literal
// until it says how its BUSY is logged.
const (
	busySessionLock    = "session-lock"     // another writer holds sessionMu (the dispatcher's #197 TryLock)
	busyDeleteInFlight = "delete-in-flight" // a DELETE is already running (beginDelete)
	busyOtaInFlight    = "ota-in-flight"    // an OTA download or apply is already in flight (ota.res)
	busyRestartPending = "restart-pending"  // RESTART-UNSAVED has marked the session local until the reboot
	busyWalletBusy     = "wallet-busy"      // the wallet lock stayed held past the wait
	busySealInFlight   = "seal-in-flight"   // a seal is writing or queued: the manifest would mix two generations
	busyTeardownQueued = "teardown-queued"  // another teardown's SWITCH, REAP or LOCK is queued
)

// answerBusy logs one line and then replies a bare BUSY. The line goes first, so a failed socket write cannot drop
// it. It takes no lock and starts no goroutine.
func answerBusy(conn net.Conn, verb, class string) {
	fmt.Fprintf(os.Stderr, "[logind] %s answered BUSY: %s (NWP-20261226-07)\n", verb, class)
	fmt.Fprint(conn, "BUSY\n")
}
