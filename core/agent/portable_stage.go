package main

// NWP-20261227-24: portable Keystore keys -- the sign-in step that stages a switched-on profile's key-root through
// roamd's stageroot (docs/portable-keys.md §7.2; slice 2's op, NWP-20261223-11). handleRoamIn calls
// stagePortRootAtSignIn once the stored profile's head is in hand and opened, before its reply lets the gate switch
// in, so the key-root is on the tmpfs before the session's keystore import asks for it.
//
// Answers that bind here (docs/product-decisions.md, 2026-12-02): 12 (b) -- a failed install signs in anyway; 14 (a)
// -- with no security key output this session has no portable keys, and nothing here asks for the key. A sign-in
// never asserts over USB from this step: a record opens only with the hmac this sign-in already holds.
//
// The log carries the uid and a fixed code only: never the profile name, the generation, the key-root, a CredID,
// an underlying error or the worker's reply.

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"os"
	"strings"
)

// portRootStage asks the roamd worker to stage line 5 (`<16 hex generation>:<64 hex key-root>`) for uid. Lines 2
// and 3 (name and passphrase) are not used by stageroot: "x" and "". Tests replace it.
var portRootStage = func(dest, uid, line5 string) string {
	return triggerRoamWorker(dest, "stageroot", "x", "", uid, line5, nil)
}

// portRootSignInRand is the session generation's source. Tests replace it to force the failure path.
var portRootSignInRand = rand.Read

// stagePortRootAtSignIn stages the key-root of a profile whose port_root is On for this session's uid. It never
// fails the sign-in and makes at most one worker call.
//
// It verifies the vault before it reads the switch (NWP-20270108-12): a signed head whose switch was altered says
// "unverified", never nothing. dk is the key the sign-in already opened v with, so this step adds no derivation; nil
// (no slot opened) is "unverified" too. A head that is not a vault (v nil), and a verified or an unsigned vault whose
// switch is off or absent, log nothing. An unsigned vault with the switch on is refused by portRootSignInCode.
func stagePortRootAtSignIn(dest, uid string, v *vault, dk []byte) {
	if v == nil {
		return
	}
	code := "unverified"
	if dk != nil && (v.Sig == "" || verifyVault(v, dk)) {
		if v.PortRoot == nil || !v.PortRoot.On {
			return
		}
		code = portRootSignInCode(dest, uid, v, dk)
	}
	fmt.Fprintf(os.Stderr, "[logind] portable keys user %s: %s\n", uid, code)
}

// portRootSignInCode opens the key-root of a vault whose switch is on with dk, stages it, and returns the log's word.
func portRootSignInCode(dest, uid string, v *vault, dk []byte) string {
	if dk == nil || !verifyVault(v, dk) {
		return "unverified"
	}
	var root []byte
	if len(v.PortRoot.Keys) == 0 {
		r, _, err := portRootOpen(v, dk, nil)
		if err != nil {
			return "refused"
		}
		root = r
	} else {
		// NEVER a nil login here: portRootOpen would then assert each record over USB. Each record is tried with a
		// login built from its own CredID and Salt, so portRootOpen takes its no-assertion path for every one.
		h := fido2HMAC()
		if len(h) != fido2HMACLen {
			return "nokey"
		}
		for _, k := range v.PortRoot.Keys {
			r, _, err := portRootOpen(v, dk, &portRootLogin{CredID: k.CredID, Salt: k.Salt, HMAC: h})
			if err == nil {
				root = r
				break
			}
		}
		if root == nil {
			return "nokey"
		}
	}
	defer clear(root)
	gen := make([]byte, 8)
	if _, err := portRootSignInRand(gen); err != nil {
		return "refused"
	}
	line5 := hex.EncodeToString(gen) + ":" + hex.EncodeToString(root)
	reply := strings.TrimSpace(portRootStage(dest, uid, line5))
	line5 = "" // a Go string cannot be wiped; this drops the last reference
	_ = line5
	switch reply {
	case "OK":
		return "staged"
	case "ERR-NOTMPFS":
		return "notmpfs"
	default:
		return "refused"
	}
}
