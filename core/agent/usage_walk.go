package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strings"
	"sync"
	"sync/atomic"
)

// The storage reads behind GET-USAGE and GET-ENTITLEMENT, outside sessionMu (NWP-20270107-37). Both read the size of
// every stored part of the profile, which takes a minute or more on a full one. While they held sessionMu, a tapped
// "Back up" and a "Log off" waited for them: 56 to 118 s in the two-phone run of 2026-12-25. Outside the lock, a
// sign-out, a deletion or a passphrase change can overtake a read, so this file holds the three rules that keep one
// honest: one walk at a time for one session (sharedFootprint), no number for a read that was overtaken
// (countOvertaken), and no key of the ended session left behind (dropLateKeys).

// usageWalkKey is one session as the walk sees it. It holds the passphrase, so an entry lives only as long as its walk.
type usageWalkKey struct{ base, name, pass, se string }

// usageWalk is one running walk. The fields under done are written before done closes and only read after it.
type usageWalk struct {
	done     chan struct{}
	refs     map[string]int64
	measured bool
	failed   bool
	failure  any // the walk's own panic value; every waiter raises the very same one
}

var usageWalkMu sync.Mutex // guards usageWalks, never a walk or a wait
var usageWalks = map[usageWalkKey]*usageWalk{}

// usageWalkJoinedHook is test-only, nil in production: an ask calls it when it joins a running walk.
var usageWalkJoinedHook func()

// errUsageWalkEnded is what waiters get when the walk's goroutine ended with neither a result nor a panic.
var errUsageWalkEnded = errors.New("the footprint walk ended without a result")

// sharedFootprint is footprintOf with one walk at a time per session: an ask for the same base, name, passphrase and
// secret waits for the running walk and gets its result, so a screen that asks again after its 90 s timeout starts no
// second walk. The caller reads the map and never writes to it. The first ask walks on its own goroutine. A walk that
// panics fails every waiter with the same value.
func sharedFootprint(base, name, pass string, se []byte) (map[string]int64, bool) {
	k := usageWalkKey{base, name, pass, string(se)}
	usageWalkMu.Lock()
	if w := usageWalks[k]; w != nil {
		usageWalkMu.Unlock()
		if usageWalkJoinedHook != nil {
			usageWalkJoinedHook()
		}
		<-w.done
		if w.failed {
			panic(w.failure)
		}
		return w.refs, w.measured
	}
	w := &usageWalk{done: make(chan struct{}), failed: true, failure: errUsageWalkEnded}
	usageWalks[k] = w
	usageWalkMu.Unlock()
	defer func() {
		r := recover()
		if r != nil {
			w.failure = r
		}
		usageWalkMu.Lock()
		delete(usageWalks, k)
		usageWalkMu.Unlock()
		close(w.done)
		if r != nil {
			panic(r)
		}
	}()
	w.refs, w.measured = footprintOf(base, name, pass, se)
	w.failed = false
	return w.refs, w.measured
}

// countOvertaken reports whether a count for (name, pass) may no longer be shown: a deletion or a passphrase change is
// running, or the session is not this one any more. Such a walk can read heads that are already gone, which count as 0
// bytes, measured. ⚠ THE ORDER MATTERS: a change lowers its flag after it has written the marker, so asking the flag
// first and the marker second sees a change that ends between the two. The other order lets it through.
func countOvertaken(dest, name, pass string) bool {
	pendingReapMu.Lock()
	changing := deleteDeferLocked("") != ""
	pendingReapMu.Unlock()
	if changing {
		return true
	}
	n, p, _ := readRoamSession(dest)
	return n != name || p != pass
}

// keyForgets counts deriveKeyForget calls. A reader takes it BEFORE it reads the marker; dropLateKeys compares.
var keyForgets atomic.Uint64

// readProofs is the head keys of one profile whose write proofs were registered while one storage read ran. The proof
// registry outlives the key cache on purpose (write_auth.go), and any other sign-in can empty that 16-entry cache before
// the read ends, so the cached keys alone do not find every late proof. It holds the passphrase, so it lives only as
// long as its read.
type readProofs struct {
	name, pass string
	heads      map[string]bool
}

var readProofsMu sync.Mutex // guards readProofsLive and every heads map in it
var readProofsLive = map[*readProofs]bool{}

// watchReadProofs starts the record for one read. dropLateKeys ends it.
func watchReadProofs(name, pass string) *readProofs {
	w := &readProofs{name: name, pass: pass, heads: map[string]bool{}}
	readProofsMu.Lock()
	readProofsLive[w] = true
	readProofsMu.Unlock()
	return w
}

// noteReadProof is profileRefV2's call: the write proof of head was just registered for (scope, pass).
func noteReadProof(scope, pass, head string) {
	readProofsMu.Lock()
	defer readProofsMu.Unlock()
	for w := range readProofsLive {
		if ofProfile(scope, pass, w.name, w.pass) {
			w.heads[head] = true
		}
	}
}

// ofProfile reports whether (scope, scopePass) is the profile (name, pass) itself or one of its `#` scopes.
func ofProfile(scope, scopePass, name, pass string) bool {
	return scopePass == pass && (scope == name || strings.HasPrefix(scope, name+"#"))
}

// dropLateKeys removes what a storage read put back into the key tables after its session's keys were forgotten
// (docs/product-decisions.md, 2026-10-21, dn-1106 #1: a phone at the gate keeps no name, passphrase or key of the last
// session). Run it from a defer, so a read that fails drops them too. seen is keyForgets from before the marker read;
// proofs is this read's record, which ends here on every path.
// With the counter unmoved nothing goes: the session's own end still forgets, and the sign-out's last renewal needs
// the keys until then. With the marker still naming this session (a cold lock since resumed) the keys are in use.
//
// Only this name, its `#` scopes and this passphrase go, with their write proofs: another profile may be signed in or
// signing in. A proof is found by the read's own record, or by its key when that is still cached. ⚠ The head key of a
// cached key comes from profileRefV2's own HMAC. Calling profileRefV2 or deriveKey here would put the key back.
func dropLateKeys(dest, name, pass string, seen uint64, proofs *readProofs) {
	readProofsMu.Lock()
	delete(readProofsLive, proofs) // no writer reaches proofs.heads after this
	readProofsMu.Unlock()
	if keyForgets.Load() == seen {
		return
	}
	if n, p, _ := readRoamSession(dest); n == name && p == pass {
		return
	}
	heads := proofs.heads
	deriveKeyMu.Lock()
	for ck, k := range deriveKeyCache {
		scope, p, _ := strings.Cut(ck, "\x00")
		if !ofProfile(scope, p, name, pass) {
			continue
		}
		mac := hmac.New(sha256.New, k)
		mac.Write([]byte("nowhere-ref-v2"))
		heads[hex.EncodeToString(mac.Sum(nil))] = true
		delete(deriveKeyCache, ck)
	}
	deriveKeyMu.Unlock()
	writeAuthMu.Lock()
	for h := range heads {
		delete(writeAuthReg, h)
	}
	writeAuthMu.Unlock()
}
