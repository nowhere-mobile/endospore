package main

import (
	"crypto/sha256"
	"encoding/hex"
	"sync"
	"time"
)

// SSAID-PREP (NWP-20261211-07): cause (9) of the backlog row "A nearly empty profile takes about 85 s from submit to
// home; target under 60 s", in the form the code allows.
//
// The cause asked to run the SSAID seed beside the vault download. That cannot be built:
//   - the seed must be STAGED before the user is STARTED. The patched SettingsProvider mints the userkey on the first
//     app's request after startUserInBackground, and a random key then loses the carry for every app
//     (ChooserActivity.createRoamUser);
//   - the vault restore needs the started user's CE unlocked (roamd's in arm).
//
// What can overlap is the seed's own cost -- the Argon2, the vault read in seedSsaidKey and the head prefetch -- with
// createAndManageUser. So the gate sends SSAID-PREP as it begins creating the user, this file starts that work, and
// SEED-SSAID (handleSeedSsaid) takes the result instead of starting its own. What stays on the critical path is the
// part of the read that outlasts createAndManageUser.
//
// ⚠ BLIND, as seedSsaidKey is: the gate sends SSAID-PREP for every sign-in with a passphrase, before anything could
// tell a real profile from a blank, and the read it starts is the read SEED-SSAID makes today.
//
// What the slot holds: a sha256 of name+NUL+pass (never the plaintext) and the userkey seedSsaidKey picked. That is
// no more than deriveKeyCache already holds, in RAM only, for at most ssaidPrepTTL. A take clears the slot; a slot
// nobody takes (the user creation failed before SEED-SSAID) is cleared by its own expiry job when the TTL runs out,
// with no further command, and that job never clears a newer slot. The two jobs hold their arguments while they run,
// as SEED-SSAID's own jobs do.

// ssaidPrepTTL is how long a prepared result may seed a user. createAndManageUser takes seconds; a slot this old
// belongs to a sign-in that never reached SEED-SSAID.
var ssaidPrepTTL = 60 * time.Second

// ssaidPrepKey and ssaidPrepPrefetch are the two jobs SSAID-PREP starts, variables so a test can count or replace
// them. ssaidPrepKey is seedSsaidKey unchanged: its own 5 s read window and derived fallback apply.
var (
	ssaidPrepKey      = seedSsaidKey
	ssaidPrepPrefetch = prefetchHeadBlobs
)

// ssaidPrepSlot is one prepared seed. uk is written once, before done closes; a reader reads it only after done.
// taken closes when a take removes the slot, so its expiry job ends at once.
type ssaidPrepSlot struct {
	key     string
	started time.Time
	done    chan struct{}
	taken   chan struct{}
	uk      string
}

var (
	ssaidPrepMu  sync.Mutex
	ssaidPrepCur *ssaidPrepSlot
)

// ssaidPrepID is the slot key of (nm, pw): hex sha256 of name+NUL+pass, never the plaintext.
func ssaidPrepID(nm, pw string) string {
	sum := sha256.Sum256([]byte(nm + "\x00" + pw))
	return hex.EncodeToString(sum[:])
}

// startSsaidPrep replaces the slot with a new one for (nm, pw) and starts its two jobs and its expiry. Each job holds
// its own slot, so a replaced job never writes into a newer one. The mutex is never held while a job runs.
func startSsaidPrep(nm, pw string) {
	ttl := ssaidPrepTTL
	s := &ssaidPrepSlot{key: ssaidPrepID(nm, pw), started: time.Now(), done: make(chan struct{}), taken: make(chan struct{})}
	ssaidPrepMu.Lock()
	ssaidPrepCur = s
	ssaidPrepMu.Unlock()
	goSafe("ssaid-prep", func() {
		defer close(s.done) // a panic leaves uk "" and still closes done
		s.uk = ssaidPrepKey(nm, pw)
	})
	goSafe("head-prefetch", func() { ssaidPrepPrefetch("s3", nm, pw) })
	goSafe("ssaid-prep-expire", func() { expireSsaidPrep(s, ttl) })
}

// expireSsaidPrep clears s from the slot when ttl runs out, so an untaken result leaves RAM with no further command.
// It ends at once when a take removes s, and it clears only s: a newer slot that replaced s stays.
func expireSsaidPrep(s *ssaidPrepSlot, ttl time.Duration) {
	t := time.NewTimer(ttl)
	defer t.Stop()
	select {
	case <-t.C:
	case <-s.taken:
		return
	}
	ssaidPrepMu.Lock()
	if ssaidPrepCur == s {
		ssaidPrepCur = nil
	}
	ssaidPrepMu.Unlock()
}

// takeSsaidPrep returns the prepared userkey of (nm, pw). Only a slot with the same key and younger than ssaidPrepTTL
// matches; a take clears the slot whatever it finds, since one sign-in at a time reaches SEED-SSAID. On a match it
// waits for the job, and reports ok=false when the job left no key.
func takeSsaidPrep(nm, pw string) (uk string, ok bool) {
	id := ssaidPrepID(nm, pw)
	ssaidPrepMu.Lock()
	s := ssaidPrepCur
	ssaidPrepCur = nil
	if s != nil {
		close(s.taken) // only a take closes taken, and only for the slot it removed
	}
	ssaidPrepMu.Unlock()
	if s == nil || s.key != id || time.Since(s.started) >= ssaidPrepTTL {
		return "", false
	}
	<-s.done
	if s.uk == "" {
		return "", false
	}
	return s.uk, true
}

// resolveSeedSsaid is the seed's userkey for (nm, pw): the prepared one on a match, else seedSsaidKey as today.
// handleSeedSsaid makes the same choice inline, around its own prefetch and deriveKey.
func resolveSeedSsaid(nm, pw string) (uk string, hit bool) {
	if uk, ok := takeSsaidPrep(nm, pw); ok {
		return uk, true
	}
	return seedSsaidKey(nm, pw), false
}
