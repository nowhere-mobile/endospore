package main

// NWP-20270102-17: THE PROFILE'S OWN SIGN-IN TIMES, KEPT IN THE BARE VAULT, AND THE RANGE THEY GIVE.
//
// The backlog row "Show an estimated time left for the Auto sweep, sign-out and sign-in, from this profile's own past
// timings" and docs/product-decisions.md 2026-12-12: the sign-in estimate comes from this profile's last few
// sign-ins, is a range (never a ticking count), and the history lives inside the profile, encrypted, never on a
// server in the clear. The Auto sweep's history (the chooser's nowhere-timings) sits in the session's CE, so a
// sign-in cannot read it before the profile's files land. This history rides in the bare vault's sealed manifest
// (chunkManifest.SignIns, under the DK like Claims), so the vault restore has it in hand.
//
// The flow:
//
//  1. ROAM-IN removes $STATE/signin-home.last before its restore starts (main.go handleRoamIn), so one profile's
//     sample never reaches another profile's seal.
//  2. SIGNIN-HOME, after its summary append, writes "<uid> <unix seconds> <home ms>\n" there for an Unlock only
//     (signinHomeRecord): a Create is not a sign-in, and its home time would skew the range.
//  3. Each bare-vault seal (signinsForSeal) adds that sample, under this phone's unit id, only when the session
//     marker names THIS push's profile and the file's uid. A repeated seal adds nothing (Unit and At dedupe).
//  4. Each vault restore (signinSummaryAppend) records `v=1 est lo=<ms> hi=<ms> n=<k>` from signinRange, beside
//     the gate's home time, so a report shows the estimate against the actual.
//  5. NWP-20270103-09: the same vault restore, in the restore verb's CDC branch before any chunk is fetched, writes
//     the range to $STATE/signin-est (signinEstStage). ROAM-IN's progress callback relays it to the gate once, as
//     "SIGNINEST <lo> <hi>" before a PROGRESS line (signinEstRelay), and the gate's restore line shows the time left.
//     ROAM-IN removes the file at its start and at its return (signinEstForget).
//
// Counts and durations only: no profile name, no path. The state tmpfs file is wiped at power-off.

import (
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

// signinSample is one sign-in's tap-to-home time on one phone: Unit is deviceUnitID(), At the unix second the gate
// reported it, Ms the home time.
type signinSample struct {
	Unit string `json:"u"`
	At   int64  `json:"t"`
	Ms   int64  `json:"ms"`
}

const (
	signinHomeLastFile   = "signin-home.last" // in loginStateDir(): the last Unlock's home time, for the next seal
	signinEstFile        = "signin-est"       // in loginStateDir(): this sign-in's range, for ROAM-IN to relay to the gate
	signinSamplesPerUnit = 5                  // the newest kept per phone
	signinSamplesTotal   = 20                 // the newest kept in all
	signinSampleMaxMs    = 3_600_000          // an hour: a longer "sign-in" is not a sign-in time
)

// signinSampleValid: a non-empty unit and 1..signinSampleMaxMs.
func signinSampleValid(s signinSample) bool {
	return s.Unit != "" && s.Ms >= 1 && s.Ms <= signinSampleMaxMs
}

// signinsToPublish returns the samples a seal publishes: old's valid samples plus s (unless an entry with the same
// Unit and At is already there), the newest signinSamplesPerUnit per unit and signinSamplesTotal in all, oldest
// first. Nil when none is left, so the manifest field is omitted.
func signinsToPublish(old []signinSample, s *signinSample) []signinSample {
	all := make([]signinSample, 0, len(old)+1)
	for _, o := range old {
		if signinSampleValid(o) {
			all = append(all, o)
		}
	}
	if s != nil && signinSampleValid(*s) {
		dup := false
		for _, o := range all {
			if o.Unit == s.Unit && o.At == s.At {
				dup = true
				break
			}
		}
		if !dup {
			all = append(all, *s)
		}
	}
	sort.SliceStable(all, func(i, j int) bool { return all[i].At > all[j].At }) // newest first
	per := map[string]int{}
	kept := make([]signinSample, 0, len(all))
	for _, o := range all {
		if per[o.Unit] >= signinSamplesPerUnit || len(kept) >= signinSamplesTotal {
			continue
		}
		per[o.Unit]++
		kept = append(kept, o)
	}
	if len(kept) == 0 {
		return nil
	}
	for i, j := 0, len(kept)-1; i < j; i, j = i+1, j-1 { // oldest first, as written
		kept[i], kept[j] = kept[j], kept[i]
	}
	return kept
}

// signinRange is the sign-in estimate for unit: the 25th and the 75th percentile (nearest rank) of that unit's valid
// samples, hi raised to at least lo*5/4 and above lo -- SweepEstimate.range's rule, so the Auto sweep's range and
// this one read alike. n is the sample count; 0 means no range. Two readers: the restore's summary line, and
// signinEstStage (NWP-20270103-09), which hands the range to the gate during ROAM-IN so the gate's restore line shows
// the time left (and "Taking longer than usual" on overrun).
func signinRange(samples []signinSample, unit string) (lo, hi int64, n int) {
	var ms []int64
	for _, s := range samples {
		if s.Unit == unit && signinSampleValid(s) {
			ms = append(ms, s.Ms)
		}
	}
	if len(ms) == 0 {
		return 0, 0, 0
	}
	sort.Slice(ms, func(i, j int) bool { return ms[i] < ms[j] })
	pct := func(p int) int64 {
		rank := (len(ms)*p + 99) / 100 // ceil(p / 100 * n)
		if rank < 1 {
			rank = 1
		}
		return ms[rank-1]
	}
	lo, hi = pct(25), pct(75)
	if f := lo * 5 / 4; hi < f {
		hi = f
	}
	if hi <= lo {
		hi = lo + 1 // always a range, also for a few ms
	}
	return lo, hi, len(ms)
}

// signinHomeLastRe is the state file's one accepted shape: "<uid> <unix seconds> <home ms>".
var signinHomeLastRe = regexp.MustCompile(`^([0-9]{1,9}) ([0-9]{1,12}) ([0-9]{1,12})\n$`)

// signinHomeRecord writes the last Unlock's home time for the next bare-vault seal: tmp + rename, 0600.
func signinHomeRecord(uid string, at time.Time, homeMs int64) error {
	dir := loginStateDir()
	tmp, err := os.CreateTemp(dir, "."+signinHomeLastFile+".tmp-*")
	if err != nil {
		return err
	}
	body := fmt.Sprintf("%s %d %d\n", uid, at.Unix(), homeMs)
	_, werr := tmp.WriteString(body)
	if cerr := tmp.Close(); werr == nil {
		werr = cerr
	}
	if werr == nil {
		werr = os.Chmod(tmp.Name(), 0o600)
	}
	if werr == nil {
		werr = os.Rename(tmp.Name(), filepath.Join(dir, signinHomeLastFile))
	}
	if werr != nil {
		_ = os.Remove(tmp.Name())
	}
	return werr
}

// signinHomeForget removes the last Unlock's home time: ROAM-IN, before its restore starts.
func signinHomeForget(dest string) {
	if err := os.Remove(filepath.Join(dest, signinHomeLastFile)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		fmt.Fprintf(os.Stderr, "[logind] signin-home.last not removed (%v)\n", err)
	}
}

// signinSealSample is the sample a bare-vault seal of profile may add, or nil: the state file must read whole, and
// the session marker must name this profile and the file's uid. Unit is this phone's.
func signinSealSample(profile string) *signinSample {
	dir := loginStateDir()
	b, err := os.ReadFile(filepath.Join(dir, signinHomeLastFile))
	if err != nil || len(b) > 64 {
		return nil
	}
	m := signinHomeLastRe.FindStringSubmatch(string(b))
	if m == nil {
		return nil
	}
	name, _, uid := readRoamSession(dir)
	if name == "" || name != profile || uid != m[1] {
		return nil
	}
	at, _ := strconv.ParseInt(m[2], 10, 64) // at most 12 digits, so it cannot fail
	ms, _ := strconv.ParseInt(m[3], 10, 64)
	return &signinSample{Unit: deviceUnitID(), At: at, Ms: ms}
}

// signinsForSeal is the SignIns a seal of profile publishes. A scoped push, and a bare seal with no sample to add,
// carry old unchanged; otherwise signinsToPublish. added says whether this seal's sample is new in the result.
func signinsForSeal(profile string, old []signinSample) (out []signinSample, added bool) {
	if strings.IndexByte(profile, '#') >= 0 {
		return old, false
	}
	s := signinSealSample(profile)
	if s == nil {
		return old, false
	}
	for _, o := range old {
		if o.Unit == s.Unit && o.At == s.At {
			return signinsToPublish(old, s), false
		}
	}
	out = signinsToPublish(old, s)
	for _, o := range out {
		if o.Unit == s.Unit && o.At == s.At {
			return out, true
		}
	}
	return out, false
}

// signinsLogLine is the seal's counts-only line: no profile, no unit, no time.
func signinsLogLine(kept []signinSample, added bool) string {
	a := 0
	if added {
		a = 1
	}
	return fmt.Sprintf("signins: %d kept, added=%d", len(kept), a)
}

// signinEstStage writes this sign-in's range to $NOWHERE_STATE/signin-est (NWP-20270103-09), called in the restore
// verb's CDC branch right after convergeNoteHead, before any chunk is fetched. It writes only under the est line's
// own gate (signinSummaryAppend): NOWHERE_SIGNIN_SUMMARY an absolute path (roamd exports it in the `in` op only), the
// scope word vault, NOWHERE_UNIT_SRC empty (this profile's own head, not another phone's), and a range from this
// phone's samples. Two durations, tmp + rename, 0600. Every error is ignored: a diagnostic never fails a restore.
func signinEstStage(m chunkManifest) {
	if p := os.Getenv("NOWHERE_SIGNIN_SUMMARY"); p == "" || !filepath.IsAbs(p) {
		return
	}
	if signinSummaryScope[os.Getenv("NOWHERE_PHASE")] != "vault" || os.Getenv("NOWHERE_UNIT_SRC") != "" {
		return
	}
	lo, hi, n := signinRange(m.SignIns, deviceUnitID())
	if n <= 0 {
		return
	}
	dir := loginStateDir()
	tmp, err := os.CreateTemp(dir, "."+signinEstFile+".tmp-*")
	if err != nil {
		return
	}
	_, werr := fmt.Fprintf(tmp, "%d %d\n", lo, hi)
	if cerr := tmp.Close(); werr == nil {
		werr = cerr
	}
	if werr == nil {
		werr = os.Chmod(tmp.Name(), 0o600)
	}
	if werr == nil {
		werr = os.Rename(tmp.Name(), filepath.Join(dir, signinEstFile))
	}
	if werr != nil {
		_ = os.Remove(tmp.Name())
	}
}

// signinEstRe is signin-est's one accepted shape: "<lo ms> <hi ms>".
var signinEstRe = regexp.MustCompile(`^([0-9]{1,12}) ([0-9]{1,12})\n$`)

// signinEstRelay writes "SIGNINEST <lo> <hi>" to w once per ROAM-IN (NWP-20270103-09): unless *sent, it reads
// dest/signin-est (at most 64 bytes, the whole file in signinEstRe's shape, lo > 0, hi > lo) and, when that parses,
// writes the line and sets *sent. A missing or bad file sends nothing, so the next call tries again.
func signinEstRelay(dest string, sent *bool, w io.Writer) {
	if *sent {
		return
	}
	f, err := os.Open(filepath.Join(dest, signinEstFile))
	if err != nil {
		return
	}
	b, err := io.ReadAll(io.LimitReader(f, 64)) // the longest good file is 26 bytes, so a longer one fails signinEstRe
	_ = f.Close()
	if err != nil {
		return
	}
	m := signinEstRe.FindStringSubmatch(string(b))
	if m == nil {
		return
	}
	lo, _ := strconv.ParseInt(m[1], 10, 64) // at most 12 digits, so it cannot fail
	hi, _ := strconv.ParseInt(m[2], 10, 64)
	if lo <= 0 || hi <= lo {
		return
	}
	if _, err := fmt.Fprintf(w, "SIGNINEST %d %d\n", lo, hi); err == nil {
		*sent = true
	}
}

// signinEstForget removes this sign-in's range: ROAM-IN, at its start and at its return.
func signinEstForget(dest string) {
	if err := os.Remove(filepath.Join(dest, signinEstFile)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		fmt.Fprintf(os.Stderr, "[logind] signin-est not removed (%s)\n", errCode(err))
	}
}
