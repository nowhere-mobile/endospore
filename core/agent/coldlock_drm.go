package main

import (
	"fmt"
	"os"
	"strings"
)

// NWP-20261219-01 (docs/product-decisions.md 2026-11-26, "the per-sign-out DRM wipe keeps its privacy rule, but the
// profile's DRM licenses and per-origin certificates roam with it"): the cold lock's push of the session's DRM park.
//
// roamd's btpark captures the session's DRM licenses and per-origin certificates into a root-only park keyed by uid
// and wipes the device-wide store, with no network call (nowhere_roamd.sh, DRM ROAMING). This file sends the
// drmparkpush op that pushes the park as <name>#drm. The order is settled (moderator rulings R1, R2, R4):
//   - AFTER pendingSwitchUID is published and the alarm relay ends, so the push adds no time before the gate is in
//     front and none to the alarm wait (gateAlarmReadWait stays 60 s);
//   - BEFORE coldLockSweepMedia and pendingLockUID, inside the RW slot the teardown holds (rwHeld=true);
//   - with the cold-lock request's own name, passphrase and uid and an EMPTY chip input. No credential is written
//     anywhere: they ride the one request, and KS_CREDS stays removed;
//   - bounded: roamd runs the agent push under `timeout -k 1 7`, so the key derivation (the teardown has already
//     dropped the KDF cache, deriveKeyForget), the store requests and the forced kill end 8 s after roamd starts it.
//     runWorkerHeld bounds the whole op by wall time from its request: it gives up at 8.5 s and ends the stop by
//     9.5 s, and every ctl.start, ctl.stop and getprop on the way is bounded too (worker_stop.go). A timeout or a
//     refusal keeps the previous head and the park, which still serves the resume; the lock completes either way.
//
// TIED PROFILES (R5): a tie re-keys #drm to the chip, and this request carries no chip input, so a tied session is
// never pushed here; its park still serves the resume, and its next ordinary sign-out seals under the tie. The tie
// state is read from the authenticated .roamsession marker BEFORE the teardown removes it. A marker that is not
// complete, or a chip field that does not decode, is UNKNOWN, and unknown is never treated as untied: no push.

// drmTieState is what the cold lock knows about the session's chip tie when it is about to remove .roamsession.
type drmTieState int

const (
	drmTieUnknown drmTieState = iota // no complete marker, or a chip field that does not decode
	drmTieUntied                     // a complete marker with an empty chip field
	drmTieTied                       // a complete marker with a chip secret
)

func (s drmTieState) String() string {
	switch s {
	case drmTieUntied:
		return "untied"
	case drmTieTied:
		return "tied"
	}
	return "unknown"
}

// coldLockDRMTie reads the tie state from the live session's marker. Only a complete marker answers; only an empty
// chip field is untied. It returns the state alone: no chip secret leaves this function.
func coldLockDRMTie(dest string) drmTieState {
	f, st := readRoamSessionFields(dest)
	if st != roamSessionComplete {
		return drmTieUnknown
	}
	se := strings.TrimSpace(f[3])
	if se == "" {
		return drmTieUntied
	}
	if seFromHex(se) == nil {
		return drmTieUnknown
	}
	return drmTieTied
}

// coldLockDRMPush is how the teardown pushes the DRM park. A seam, like coldLockSweepMedia, so a test can record the
// state the push saw without adding an op to coldLockWorker's sequence, which the older cold-lock tests pin.
var coldLockDRMPush = drmPushAtLock

// drmPushAtLock sends drmparkpush for an untied session and logs any other answer. It never fails the lock.
func drmPushAtLock(dest, name, pass, uid string, tie drmTieState) {
	if tie != drmTieUntied {
		fmt.Fprintf(os.Stderr, "[logind] cold-lock user %s: the DRM park is not pushed (tie state %s) -- it serves the resume, the previous #drm head is kept\n", uid, tie)
		return
	}
	if out := coldLockWorker(dest, "drmparkpush", name, pass, uid, "", true); out != "OK" && out != "OK NOPARK" {
		fmt.Fprintf(os.Stderr, "[logind] cold-lock user %s: drmparkpush returned [%s] -- the park and the previous #drm head are kept\n", uid, out)
	}
}
