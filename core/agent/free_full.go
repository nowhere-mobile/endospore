package main

// NWP-20261218-10: "the free 1 GB is full" as a session state the chooser can read (Chester 2026-11-25: a notice at the
// refusal, and a line on Profile's Data tab). The gateway refuses a free profile's renewal or seal lease with 402 when
// the profile is over its free allowance; until now that reached login.log only, as "pay-rent: free tier unavailable".
//
// THE RULE. FULL is recorded only from a REAL free 402 that no paid lease covered:
//   - payRent's free arm (billing.go). That arm is reached only when the wallet holds no credit, no live term, and
//     GET /entitlement did not answer EntitledBytes > 0, so no paid lease is tried on that path: its 402 is uncovered.
//   - the seal (main.go). A free 402 there is followed by the ENTITLED lease. FULL only when that lease did not land
//     as bought coverage (leaseBoughtCoverage false, or not 200); when it did, the state is OK, because the profile
//     has a plan (or credit that just bought one) and must not be told to start one.
// Wallet.FreeFullEpoch alone is NOT the signal: the seal sets it on every 402 BEFORE the entitled lease, and the seal
// also reaches that arm with a 402 by INITIALISATION when it skipped the free probe (FreeFullEpoch already set, or a
// plan waiting) -- neither is a refusal the user has to act on.
//
// OK is recorded by any free lease that answers 200 and by any lease that lands bought coverage. Any other code, a
// transport error, or nothing at all records nothing: an unobserved session reads UNKNOWN, and an earlier FULL stays.
// A paid OK for epoch E outranks a FULL for the same epoch, so a renewal's late refusal cannot undo a seal's plan.
// A renewal in batches records ONE observation when every batch has answered: FULL when any batch answered 402
// (batch 0 or a later one), else OK when batch 0 landed. A later batch's other failure is not a refusal of the quota.
//
// THE SESSION BOUND. Every record carries the wallet generation its lease was started under and a tag of the
// profile it leased for (freeFullTag: a hash of the profile's metering key, never the name). The writer drops an
// observation whose generation is no longer the wallet's (the session it was for has departed), and the reader
// answers UNKNOWN for a record whose generation or tag is not the live session's. So a departed session's late
// reply can neither mark a new session FULL nor clear its FULL.
//
// THE FILE. One line in the session's state dir (the wallet's own directory, session tmpfs): never under
// /data/nowhere, never sealed, and gone with the session. Written under an flock and by rename, because the seal can
// run in a worker process beside the login daemon. It holds a word, an epoch, the wallet generation and the profile
// tag only: no name, no count (Q008, docs/product-decisions.md 2026-10-22 #22 -- the gateway's counts are internal
// and never rendered).
//
// THE VERB. "FREE-FULL\n" answers FULL, OK or UNKNOWN and nothing else. A pure local read: no gateway, no store,
// no write. It answers the pinned gate chooser (user 0) and the live session's own user; any other caller reads UNKNOWN, as does a
// local-only session or one with no marker.

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const freeFullName = "free-full"

const (
	freeFullUnknown = "UNKNOWN"
	freeFullFull    = "FULL"
	freeFullOK      = "OK"
)

// freeFullPath is the state file beside the wallet at wpath.
func freeFullPath(wpath string) string { return filepath.Join(filepath.Dir(wpath), freeFullName) }

// freeFullRec is the file's one line: "v=2 FULL <epoch> - g=<gen> p=<tag>" or "v=2 OK <epoch> free|paid g=<gen>
// p=<tag>". gen is the wallet generation (hex, or "" before the first removal of this boot); tag is freeFullTag.
type freeFullRec struct {
	state string
	epoch int64
	paid  bool
	gen   string
	tag   string
}

// freeFullTag is the profile's tag in the record: 16 hex digits of a hash of its metering key (profileRefV2), so
// the file names no profile and holds nothing the key can be read back from.
func freeFullTag(name, pass string) string {
	sum := sha256.Sum256([]byte("nowhere free-full v2\x00" + profileRefV2(name, pass)))
	return hex.EncodeToString(sum[:8])
}

func parseFreeFull(b []byte) (freeFullRec, bool) {
	line, ok := strings.CutSuffix(string(b), "\n")
	if !ok || strings.ContainsAny(line, "\r\n") {
		return freeFullRec{}, false
	}
	f := strings.Split(line, " ")
	if len(f) != 6 || f[0] != "v=2" {
		return freeFullRec{}, false
	}
	ep, err := strconv.ParseInt(f[2], 10, 64)
	if err != nil || ep < 0 {
		return freeFullRec{}, false
	}
	gen, gok := strings.CutPrefix(f[4], "g=")
	tag, tok := strings.CutPrefix(f[5], "p=")
	if !gok || !tok || tag == "" {
		return freeFullRec{}, false
	}
	switch {
	case f[1] == freeFullFull && f[3] == "-":
		return freeFullRec{state: freeFullFull, epoch: ep, gen: gen, tag: tag}, true
	case f[1] == freeFullOK && (f[3] == "free" || f[3] == "paid"):
		return freeFullRec{state: freeFullOK, epoch: ep, paid: f[3] == "paid", gen: gen, tag: tag}, true
	}
	return freeFullRec{}, false
}

func (r freeFullRec) line() string {
	kind := "-"
	if r.state == freeFullOK {
		kind = "free"
		if r.paid {
			kind = "paid"
		}
	}
	return fmt.Sprintf("v=2 %s %d %s g=%s p=%s\n", r.state, r.epoch, kind, r.gen, r.tag)
}

// readFreeFullRec reads the file at path, bounded; a missing, oversized or malformed file is (zero, false).
func readFreeFullRec(path string) (freeFullRec, bool) {
	f, err := os.Open(path)
	if err != nil {
		return freeFullRec{}, false
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, 65))
	if err != nil || len(b) > 64 {
		return freeFullRec{}, false
	}
	return parseFreeFull(b)
}

// noteFreeFull records one lease observation for the session whose wallet is at wpath: full (a real, uncovered free
// 402) or not (a free 200, or paid coverage when paid is set). gen is the wallet generation the lease was started
// under and tag the profile it leased for (freeFullTag): when the wallet's generation is no longer gen, the session
// has departed and nothing is written. A paid OK of the same epoch, generation and profile refuses a FULL. Best
// effort: an I/O error is dropped, and nothing here touches the lease, the wallet or a retry.
func noteFreeFull(wpath, gen, tag string, epoch int64, full, paid bool) {
	if wpath == "" || tag == "" || gen == walletGenUnreadable || strings.ContainsAny(gen+tag, " \r\n") {
		return
	}
	path := freeFullPath(wpath)
	_ = withPendingLock(path, func() error {
		if walletGeneration(wpath) != gen {
			return nil // departed: the session this lease was for is gone, and the file is another's
		}
		next := freeFullRec{state: freeFullOK, epoch: epoch, paid: paid, gen: gen, tag: tag}
		if full {
			next = freeFullRec{state: freeFullFull, epoch: epoch, gen: gen, tag: tag}
			if cur, ok := readFreeFullRec(path); ok && cur.gen == gen && cur.tag == tag &&
				cur.state == freeFullOK && cur.paid && cur.epoch >= epoch {
				return nil // a plan covered this epoch: a refusal of the free lease does not undo it
			}
		}
		return writeFileAtomic(path, next.line())
	})
}

// freeFullWire is the verb's whole reply for the session state dir dest, signed in as name: a record of another
// wallet generation or another profile is UNKNOWN.
func freeFullWire(dest, name, pass string) string {
	r, ok := readFreeFullRec(filepath.Join(dest, freeFullName))
	if !ok || r.gen != walletGeneration(walletPathFor(dest)) || r.tag != freeFullTag(name, pass) {
		return freeFullUnknown
	}
	return r.state
}

// freeFullReply is the verb's reply line for the session at dest. caller says whether the peer may read this
// session: the pinned gate chooser (ownerCallerOK) or the session's own user (sessionCaller).
func freeFullReply(dest string, caller func(uid string) bool) string {
	reply := freeFullUnknown
	name, pass, uid := readRoamSession(dest)
	switch {
	case uid == "":
	case localOnlySession(dest):
	case !caller(uid):
	default:
		reply = freeFullWire(dest, name, pass)
	}
	return reply + "\n"
}

// handleFreeFull answers "FREE-FULL\n": FULL, OK or UNKNOWN.
func handleFreeFull(conn net.Conn, dest string) {
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	reply := freeFullReply(dest, func(uid string) bool {
		return ownerCallerOK(ownerPeerUID(conn)) || sessionCaller(conn, uid)
	})
	fmt.Fprintf(os.Stderr, "[logind] free-full: %s\n", strings.ToLower(strings.TrimSpace(reply)))
	fmt.Fprint(conn, reply)
}

// freeFullNoPlan is the wallet's own evidence that the profile holds no plan and no credit: payRent's noCredit
// test, plus no plan size learned from the gateway. A seal's entitled lease that answers without bought coverage
// is a FULL only under this test, so a customer whose plan is merely full is never told to start one.
func freeFullNoPlan(w *Wallet, epoch int64) bool {
	return w.balance() == 0 && w.PaidThrough <= epoch && w.PlanGB == 0
}

// sealFreeFull decides what a seal's lease records once its entitled lease has answered (pcode, and bought =
// leaseBoughtCoverage on a 200). freeProbed is true only when the free lease really ran and answered 402: a
// probe the seal skipped is a 402 by initialisation and refuses nothing. note false records nothing.
func sealFreeFull(freeProbed bool, pcode int, bought bool, w *Wallet, epoch int64) (note, full, paid bool) {
	if pcode == 200 && bought {
		return true, false, true // a plan covered this flush
	}
	if !freeProbed || (pcode != 200 && pcode != 402) || !freeFullNoPlan(w, epoch) {
		return false, false, false
	}
	return true, true, false
}

// noteSealFreeFull applies sealFreeFull to the session state beside wpath, for the wallet generation gen and the
// profile tag (noteFreeFull).
func noteSealFreeFull(wpath, gen, tag string, freeProbed bool, pcode int, bought bool, w *Wallet, epoch int64) {
	if note, full, paid := sealFreeFull(freeProbed, pcode, bought, w, epoch); note {
		noteFreeFull(wpath, gen, tag, epoch, full, paid)
	}
}

// freeRenewalFull folds a free renewal's batch answers into its one observation: (note, full). Batch 0 answered
// code0; later holds the codes of the later batches that answered (a transport error is not a code). Any 402 is
// FULL; otherwise a landed batch 0 is OK; otherwise nothing is recorded.
func freeRenewalFull(code0 int, later []int) (note, full bool) {
	if code0 == 402 {
		return true, true
	}
	if code0 != 200 {
		return false, false
	}
	for _, c := range later {
		if c == 402 {
			return true, true
		}
	}
	return true, false
}

// noteFreeRenewal records payRent's free renewal once every batch has answered (freeRenewalFull), for the session
// at the wallet generation gen, signed in as name.
func noteFreeRenewal(wpath, gen, name, pass string, epoch int64, code0 int, later []int) {
	if note, full := freeRenewalFull(code0, later); note {
		noteFreeFull(wpath, gen, freeFullTag(name, pass), epoch, full, false)
	}
}
