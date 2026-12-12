package main

import (
	"fmt"
	"os"
)

// NWP-20261227-07 (docs/keystore-dump-at-lock.md §3-§4, F2 of §8; docs/backlog.md §B, "A cold-locked session wiped at
// the 12h bound loses its app keys: ..."): the cold lock's push of the session's app keys as <name>#keys.
//
// A cold lock stops the user and does not remove it, so keystore2 never dumps its keys there, and the committed lock
// has already dropped the credentials a later push would need. This file sends roamd's kspark op, which asks keystore2
// for a dump of the uid now, pushes it once, and deletes it on every return path (F1, nowhere_roamd.sh). The agent
// side follows the rules of the DRM push beside it (coldlock_drm.go; moderator rulings R1, R2, R4, R5 of the
// 2026-11-26 decision in docs/product-decisions.md):
//   - AFTER coldLockDRMPush, so after the switch to the gate and the alarm relay: the user waits on nothing, and the
//     session's apps are in the background, so fewer keys are minted after the dump;
//   - BEFORE coldLockSweepMedia and pendingLockUID, inside the RW slot the teardown holds (rwHeld=true), so before the
//     user is stopped and its CE key evicted;
//   - with the cold-lock request's own name, passphrase and uid and an EMPTY chip input. No credential is written
//     anywhere: they ride the one request;
//   - bounded: runWorkerHeld gives up at ksParkGiveUp (12.5 s) and ends the stop of the instance by ksParkDeadline
//     (13.5 s) (worker_stop.go);
//   - never failing the lock: the function returns nothing, and every answer lets the teardown go on.
//
// TIED PROFILES (R5): the cold-lock path carries no chip input, so a tied profile, or one whose tie state the teardown
// could not read (drmTieUnknown), requests no dump and pushes nothing. Its previous #keys head is kept.
//
// THE REPLY CONTRACT (roamd's kspark arm, F1): "OK" (sealed) and "OK NODUMP" (keystore2 dumped nothing for the uid) are
// silent here. Every other answer is one log line, and the previous #keys head is kept: ERR-NOANSWER (keystore2 did
// not answer the request: an image without keystore-roam.sh's dump-now section), ERR-KS (keystore2 answered with a
// failure), ERR-PUSH (the one bounded push failed or was refused), ERR-UID (a uid that is not a number, or under 10),
// ERR-ARGS (no name or passphrase). The agent's own answers (ERR-TIMEOUT at the give-up, ERR-WORKER-BUSY behind an
// abandoned op, an empty reply) take the same line. An image whose roamd has no kspark arm answers "ERR-OP", the
// last arm of roamd's op case for an op it does not know, and takes the same line too: this half is inert until
// F1 and the operator's keystore2 section are on the image.

// coldLockKeysPush is how the teardown pushes the session's app keys. A seam, as coldLockDRMPush, so a test can record
// the state the push saw without adding an op to coldLockWorker's sequence, which the older cold-lock tests pin.
var coldLockKeysPush = ksParkAtLock

// ksParkAtLock sends kspark for an untied session and logs any other answer. It never fails the lock.
func ksParkAtLock(dest, name, pass, uid string, tie drmTieState) {
	if tie != drmTieUntied {
		fmt.Fprintf(os.Stderr, "[logind] cold-lock user %s: #keys not pushed at the lock (tie state %s) -- the previous #keys head is kept\n", uid, tie)
		return
	}
	if out := coldLockWorker(dest, "kspark", name, pass, uid, "", true); out != "OK" && out != "OK NODUMP" {
		fmt.Fprintf(os.Stderr, "[logind] cold-lock user %s: kspark returned [%s] -- the previous #keys head is kept\n", uid, out)
	}
}
