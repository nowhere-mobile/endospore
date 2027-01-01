package main

// NWP-20270107-06: THE SIGN-OUT'S TIME LEFT, FROM HOW LONG THE PROFILE'S LAST WHOLE SAVE TOOK ON THIS PHONE.
//
// The backlog row "The sign-out shows no time left for almost all of its length: the estimate exists only while the
// last part of the save uploads" and docs/product-decisions.md, 2026-12-24: a sign-out shows a range from the start of
// its own work. This is the agent's half; the chooser draws the line.
//
// The flow:
//
//  1. S. When a periodic or manual save releases the worker slot, signoutSaveRecord writes the time it held the slot to
//     $STATE/signout-save, only when the save was whole (signoutSaveWhole). Any other op leaves the file as it was.
//  2. Each bare-vault seal of that profile, the sign-out's own included, puts S under this phone's unit id in the
//     sealed manifest (chunkManifest.SignOuts, signoutsToPublish). The profile is matched by a hash of its name in the
//     file, not by .roamsession: LOGOUT removes that marker before its save.
//  3. The vault restore of the next sign-in writes this phone's value to $STATE/signout-est (signoutEstStage).
//  4. A sign-out reads this session's S, else the value the profile carried in, else none (signoutEstPick). SEAL-STATUS
//     then ends with `EST <low ms> <high ms> <elapsed ms>` (signoutEstLine). The clock starts when the sign-out's own
//     app cutoff takes the slot (signoutEstBegin), so the range stands still while a running save is being stopped.
//  5. ROAM-IN's start and the reap remove both files (signoutEstForget, isSignoutEstFile).
//
// A carried time is the profile's history, so no log line holds one. An older release drops the manifest field at its
// next save; the line is then absent until this phone's next whole save.

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

// signoutSample is one phone's newest whole save of a profile: Unit is deviceUnitID(), At the unix second it ended, Ms
// how long it held the worker slot.
type signoutSample struct {
	Unit string `json:"u"`
	At   int64  `json:"t"`
	Ms   int64  `json:"ms"`
}

const (
	signoutSaveFile = "signout-save" // in the state dir: this session's newest whole save, for the next seal and the sign-out
	signoutEstFile  = "signout-est"  // in the state dir: the time the profile carried in, for the sign-out

	signoutSaveMaxHold = 1000 * time.Second // a longer hold of the slot is not a save time
	signoutSampleMaxMs = int64(signoutSaveMaxHold / time.Millisecond)
	signoutUnitsMax    = 20 // the phones a manifest keeps, newest first

	// The high end of the range is S * 25/16.
	signoutHighNum = 25
	signoutHighDen = 16

	signoutFileMaxBytes = 128 // the widest good line of the two files is 97 bytes
)

// signoutSaveRe and signoutEstRe are the one accepted shape of each file: "<uid> <hash> <unix second> <ms>" and
// "<uid> <ms>".
var (
	signoutSaveRe = regexp.MustCompile(`^([0-9]{1,9}) ([0-9a-f]{64}) ([0-9]{1,12}) ([0-9]{1,7})\n$`)
	signoutEstRe  = regexp.MustCompile(`^([0-9]{1,9}) ([0-9]{1,7})\n$`)
	signoutUIDRe  = regexp.MustCompile(`^[0-9]{1,9}$`)
)

// signoutUID and signoutStart are the sign-out LOGOUT last announced and the wall instant its cutoff took the slot
// (zero until then). Both are guarded by pendingReapMu.
var (
	signoutUID   string
	signoutStart time.Time
)

func signoutMsValid(ms int64) bool { return ms >= 1 && ms <= signoutSampleMaxMs }

// signoutProfileID names a profile in signout-save without holding its name: restartMarkerID's shape, its own prefix.
func signoutProfileID(name string) string {
	sum := sha256.Sum256([]byte("nowhere-signout-save\x00" + name))
	return hex.EncodeToString(sum[:])
}

// signoutSaveWhole says a finished op was a whole save that a sign-out can be measured by: a periodic or manual `out`
// that answered OK with nothing left unstored, held the slot for at most signoutSaveMaxHold, and pushed the apps part.
// The split must be this op's own (not older than tHold). A save whose apps did not change skips that part and writes
// `+push 0ms/0KiB`; a sign-out never skips it. An unknown size (`?KiB`) is still a push.
func signoutSaveWhole(dest, op, intent, out string, tHold time.Time, hold time.Duration) bool {
	if op != "out" || (intent != "periodic" && intent != "manual") {
		return false
	}
	if sealVerb(out) != "OK" || sealPartsOf(out) != "" || hold > signoutSaveMaxHold {
		return false
	}
	st, err := os.Stat(filepath.Join(dest, sealSplitFile))
	if err != nil || st.ModTime().Before(tHold) {
		return false
	}
	for _, e := range strings.Split(readSealSplit(dest), ",") {
		if strings.HasPrefix(e, "apps=") {
			return !strings.HasSuffix(e, "+push 0ms/0KiB")
		}
	}
	return false
}

// signoutSaveRecord writes S for a whole save (signoutSaveWhole). The caller still holds the worker slot, so the split
// it reads is this op's. A failed write is ignored: the last value stays.
func signoutSaveRecord(dest, op, intent, name, uid, out string, tHold time.Time, hold time.Duration) {
	ms := hold.Milliseconds()
	if name == "" || !signoutUIDRe.MatchString(uid) || !signoutMsValid(ms) || !signoutSaveWhole(dest, op, intent, out, tHold, hold) {
		return
	}
	signoutWrite(dest, signoutSaveFile, fmt.Sprintf("%s %s %d %d\n", uid, signoutProfileID(name), time.Now().Unix(), ms))
}

// signoutWrite publishes one of the two files: tmp + rename, 0600. Every error is ignored: an estimate never fails a
// save or a restore.
func signoutWrite(dir, file, body string) {
	tmp, err := os.CreateTemp(dir, "."+file+".tmp-*")
	if err != nil {
		return
	}
	_, werr := tmp.WriteString(body)
	if cerr := tmp.Close(); werr == nil {
		werr = cerr
	}
	if werr == nil {
		werr = os.Chmod(tmp.Name(), 0o600)
	}
	if werr == nil {
		werr = os.Rename(tmp.Name(), filepath.Join(dir, file))
	}
	if werr != nil {
		_ = os.Remove(tmp.Name())
	}
}

// signoutRead returns re's groups for the whole file, or nil when it is absent, too long or of another shape.
func signoutRead(dir, file string, re *regexp.Regexp) []string {
	f, err := os.Open(filepath.Join(dir, file))
	if err != nil {
		return nil
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, signoutFileMaxBytes+1))
	if err != nil || len(b) > signoutFileMaxBytes {
		return nil
	}
	return re.FindStringSubmatch(string(b))
}

// signoutSealSample is the sample a bare-vault seal of profile adds, or nil: signout-save must read whole and hold
// profile's hash.
func signoutSealSample(profile string) *signoutSample {
	m := signoutRead(loginStateDir(), signoutSaveFile, signoutSaveRe)
	if m == nil || m[2] != signoutProfileID(profile) {
		return nil
	}
	at, _ := strconv.ParseInt(m[3], 10, 64) // at most 12 digits, so it cannot fail
	ms, _ := strconv.ParseInt(m[4], 10, 64)
	s := signoutSample{Unit: deviceUnitID(), At: at, Ms: ms}
	if s.Unit == "" || !signoutMsValid(s.Ms) {
		return nil
	}
	return &s
}

// signoutsToPublish is the SignOuts a bare-vault seal publishes over old, the list of the head it read, or of the newer
// head a converge retry re-read (convergeRetakeSignouts). It drops the invalid entries, puts s, this phone's sample or
// nil, in place of this phone's entry, and keeps the newest entry per phone and the newest signoutUnitsMax phones.
// added says s is new in the result. A scoped push never calls it: it carries its head's list unchanged.
func signoutsToPublish(old []signoutSample, s *signoutSample) (out []signoutSample, added bool) {
	all := make([]signoutSample, 0, len(old)+1)
	known := false
	for _, o := range old {
		if o.Unit == "" || !signoutMsValid(o.Ms) {
			continue
		}
		if s != nil && o.Unit == s.Unit {
			known = known || o == *s
			continue
		}
		all = append(all, o)
	}
	if s != nil {
		all = append(all, *s)
	}
	sort.SliceStable(all, func(i, j int) bool { // newest first; the unit decides a tie, so the list is the same each time
		if all[i].At != all[j].At {
			return all[i].At > all[j].At
		}
		return all[i].Unit < all[j].Unit
	})
	seen := map[string]bool{}
	for _, o := range all {
		if seen[o.Unit] || len(out) >= signoutUnitsMax {
			continue
		}
		seen[o.Unit] = true
		out = append(out, o)
		added = added || (s != nil && o == *s && !known)
	}
	return out, added
}

// signoutsLogLine is the seal's counts-only line: no profile, no unit, no time.
func signoutsLogLine(kept []signoutSample, added bool) string {
	return fmt.Sprintf("signouts: %d kept, added=%d", len(kept), b2i(added))
}

// signoutEstStage hands this phone's carried time to the session, in signout-est, under signinEstStage's gate: the `in`
// op's summary path, the vault scope, and no source unit (another phone's head). The uid is the one the summary file is
// named for.
func signoutEstStage(m chunkManifest) {
	p := os.Getenv("NOWHERE_SIGNIN_SUMMARY")
	if p == "" || !filepath.IsAbs(p) {
		return
	}
	if signinSummaryScope[os.Getenv("NOWHERE_PHASE")] != "vault" || os.Getenv("NOWHERE_UNIT_SRC") != "" {
		return
	}
	uid, ok := strings.CutPrefix(filepath.Base(p), signinSummaryPrefix)
	if !ok || !signoutUIDRe.MatchString(uid) {
		return
	}
	unit := deviceUnitID()
	var best signoutSample
	for _, o := range m.SignOuts {
		if o.Unit != "" && o.Unit == unit && signoutMsValid(o.Ms) && (best.Unit == "" || o.At > best.At) {
			best = o
		}
	}
	if best.Unit == "" {
		return
	}
	signoutWrite(loginStateDir(), signoutEstFile, fmt.Sprintf("%s %d\n", uid, best.Ms))
}

// isSignoutEstFile says name is one of the two files or a temp copy signoutWrite makes of one.
func isSignoutEstFile(name string) bool {
	for _, f := range []string{signoutSaveFile, signoutEstFile} {
		if name == f || strings.HasPrefix(name, "."+f+".tmp-") {
			return true
		}
	}
	return false
}

// signoutEstForget removes both files and their temp copies: ROAM-IN, at its start only. The restore it then starts
// writes signout-est for the session, so nothing removes them at its return. It matches the four names alone and never
// lists the state dir: a sweep of that dir is a wallet writer (TestEveryWalletWriterTakesTheWalletLock).
func signoutEstForget(dest string) {
	for _, f := range []string{signoutSaveFile, signoutEstFile} {
		tmps, _ := filepath.Glob(filepath.Join(dest, "."+f+".tmp-*")) // the pattern is fixed, so it cannot fail
		for _, p := range append(tmps, filepath.Join(dest, f)) {
			if err := os.Remove(p); err != nil && !errors.Is(err, fs.ErrNotExist) {
				fmt.Fprintf(os.Stderr, "[logind] a sign-out estimate file was not removed (%s)\n", errCode(err))
			}
		}
	}
}

// signoutEstPick is S for the sign-out of uid and where it came from: "session" (signout-save), "carried" (signout-est)
// or "none". A file that names another uid does not count.
func signoutEstPick(dest, uid string) (ms int64, from string) {
	if uid == "" {
		return 0, "none"
	}
	if m := signoutRead(dest, signoutSaveFile, signoutSaveRe); m != nil && m[1] == uid {
		if ms, _ = strconv.ParseInt(m[4], 10, 64); signoutMsValid(ms) {
			return ms, "session"
		}
	}
	if m := signoutRead(dest, signoutEstFile, signoutEstRe); m != nil && m[1] == uid {
		if ms, _ = strconv.ParseInt(m[2], 10, 64); signoutMsValid(ms) {
			return ms, "carried"
		}
	}
	return 0, "none"
}

// signoutEstBegin starts the announced sign-out's clock at tHold, the instant its cutoff took the slot, and logs where
// its time left comes from. Never the time itself: a carried one is the profile's history.
func signoutEstBegin(dest, uid string, tHold time.Time) {
	pendingReapMu.Lock()
	if signoutUID == uid {
		signoutStart = tHold
	}
	pendingReapMu.Unlock()
	_, from := signoutEstPick(dest, uid)
	fmt.Fprintf(os.Stderr, "[logind] logout user %s: time left from=%s\n", uid, from)
}

// signoutEstLine is SEAL-STATUS's `EST <low ms> <high ms> <elapsed ms>` for the sign-out of uid, or "" with no S.
// Elapsed is wall time (start has no monotonic reading), 0 while start is unset, and never below 0.
func signoutEstLine(dest, uid string, start time.Time) string {
	ms, from := signoutEstPick(dest, uid)
	if from == "none" {
		return ""
	}
	var elapsed int64
	if !start.IsZero() {
		if elapsed = time.Since(start).Milliseconds(); elapsed < 0 {
			elapsed = 0 // the wall clock was set back
		}
	}
	return fmt.Sprintf("EST %d %d %d", ms, ms*signoutHighNum/signoutHighDen, elapsed)
}
