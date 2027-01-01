package main

// NWP-20270102-17: THE PROFILE'S OWN SIGN-IN TIMES, KEPT IN THE BARE VAULT, AND THE RANGE THEY GIVE.
//
// The backlog row "Show an estimated time left for the Auto sweep, sign-out and sign-in, from this profile's own past
// timings" and docs/product-decisions.md 2026-12-12: the sign-in estimate comes from this profile's last few
// sign-ins, is a range (never a ticking count), and the history lives inside the profile, encrypted, never on a
// server in the clear. The Auto sweep's history (the chooser's nowhere-app-times) sits in the session's CE, so a
// sign-in cannot read it before the profile's files land. This history rides in the bare vault's sealed manifest
// (chunkManifest.SignIns, under the DK like Claims), so the vault restore has it in hand.
//
// The flow:
//
//  1. ROAM-IN removes $STATE/signin-home.last before its restore starts (main.go handleRoamIn), so one profile's
//     sample never reaches another profile's seal.
//  2. SIGNIN-HOME, after its summary append, writes "<uid> <unix seconds> <home ms>[ <ver> <ph>]\n" there for an
//     Unlock only (signinHomeRecord): a Create is not a sign-in, and its home time would skew the range.
//     NWP-20270106-06: ver is the release the sign-in ran on, ph its nine phase values (signinHistPhases).
//  3. Each bare-vault seal (signinsForSeal) adds that sample, under this phone's unit id, only when the session
//     marker names THIS push's profile and the file's uid. A repeated seal adds nothing (Unit and At dedupe).
//  4. Each vault restore (signinSummaryAppend) records `v=1 est lo=<ms> hi=<ms> n=<k>` from signinRange, beside
//     the gate's home time, so a report shows the estimate against the actual.
//  5. NWP-20270103-09: the same vault restore, in the restore verb's CDC branch before any chunk is fetched, writes
//     the range to $STATE/signin-est (signinEstStage). ROAM-IN's progress callback relays it to the gate once, as
//     "SIGNINEST <lo> <hi>" before a PROGRESS line (signinEstRelay), and the gate's restore line shows the time left.
//     ROAM-IN removes the file at its start and at its return (signinEstForget).
//  6. NWP-20270106-06 (backlog: A small profile's sign-in on husky has grown from about 95 s to 124 s over five
//     releases, ...; docs/product-decisions.md 2026-12-23): beside the est line, the vault restore writes one
//     `v=1 hist` line per sample of this phone that holds both fields (signinHistLines), so one session report
//     carries the profile's last five sign-ins here, each with its release and phase times. No line holds the unix
//     second or the unit id.
//
// An older release ignores the two fields, so its next bare seal republishes every sample without them; Unit, At and
// Ms stay, and the estimate is unchanged.
//
// Counts and durations only: no profile name, no path. The state tmpfs file is wiped at power-off.

import (
	"encoding/json"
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
	"sync"
	"time"
)

// signinSample is one sign-in's tap-to-home time on one phone: Unit is deviceUnitID(), At the unix second the gate
// reported it, Ms the home time. Ver and Ph (NWP-20270106-06) are the release the sign-in ran on and its phase times,
// both or neither: signinHistChecked judges the pair. Strings, so the struct stays comparable.
type signinSample struct {
	Unit string `json:"u"`
	At   int64  `json:"t"`
	Ms   int64  `json:"ms"`
	Ver  string `json:"v,omitempty"`
	Ph   string `json:"p,omitempty"`
}

// signinHistPhases is the closed, ordered list of the values Ph holds: seven signin_<word>_ms keys, the grant op's
// total and the chunks the vault and #de restores fetched from the store (the tell of a cold cache).
var signinHistPhases = [...]string{"create", "switch", "in", "in_vault", "in_lanes", "in_tail", "reown", "grant", "fetched"}

// signinHistNumRe, signinHistVerRe and signinHistPhRe are the shapes of one phase value, of Ver and of Ph.
var (
	signinHistNumRe = regexp.MustCompile(`^[0-9]{1,12}$`)
	signinHistVerRe = regexp.MustCompile(`^[0-9]{1,4}(\.[0-9]{1,4}){2}$`)
	signinHistPhRe  = regexp.MustCompile(fmt.Sprintf(`^(?:-|[0-9]{1,12})(?:,(?:-|[0-9]{1,12})){%d}$`, len(signinHistPhases)-1))
)

// signinHistChecked is the ONE judge of a sample's Ver and Ph, for the state file's sample and for every sample read
// from a manifest: unless both have their shape, both are cleared. The sample itself is never dropped for them.
func signinHistChecked(s signinSample) signinSample {
	if !signinHistVerRe.MatchString(s.Ver) || !signinHistPhRe.MatchString(s.Ph) {
		s.Ver, s.Ph = "", ""
	}
	return s
}

// UnmarshalJSON reads one sample of a manifest's list and judges its Ver and Ph with signinHistChecked, so every reader
// and every push, a scoped one included, holds a valid pair or none. A v or p that is not a string counts as a bad
// shape: it never makes the manifest unreadable. A bad Unit, At or Ms is an error, as it was before the two fields.
func (s *signinSample) UnmarshalJSON(b []byte) error {
	var d struct {
		Unit string          `json:"u"`
		At   int64           `json:"t"`
		Ms   int64           `json:"ms"`
		Ver  json.RawMessage `json:"v"`
		Ph   json.RawMessage `json:"p"`
	}
	if err := json.Unmarshal(b, &d); err != nil {
		return err
	}
	text := func(raw json.RawMessage) string {
		var t string
		if json.Unmarshal(raw, &t) != nil {
			return ""
		}
		return t
	}
	*s = signinHistChecked(signinSample{Unit: d.Unit, At: d.At, Ms: d.Ms, Ver: text(d.Ver), Ph: text(d.Ph)})
	return nil
}

// signinHistPhasesOf builds Ph from the sign-in's own status keys: sum is signinSummaryStatus of its summary file, grant
// is grantTimingStatus. A value that is absent or over 12 digits is `-`; fetched is `-` when an addend is. An
// unreadable summary or grant-timing file gives "", so the sample is recorded without the two fields.
func signinHistPhasesOf(sum, grant map[string]string) string {
	if _, bad := sum["signin_summary"]; bad {
		return ""
	}
	if _, bad := grant["grant_timing"]; bad { // unreadable; a missing file has no keys, and gives `-`
		return ""
	}
	num := func(v string) string {
		if !signinHistNumRe.MatchString(v) {
			return "-"
		}
		return v
	}
	vals := make([]string, 0, len(signinHistPhases))
	for _, w := range signinHistPhases {
		switch w {
		case "grant":
			vals = append(vals, num(grant["grant_total_ms"]))
		case "fetched":
			v, d := num(sum["signin_vault_fetched"]), num(sum["signin_de_fetched"])
			if v == "-" || d == "-" {
				vals = append(vals, "-")
				continue
			}
			vn, _ := strconv.ParseInt(v, 10, 64) // at most 12 digits, so it cannot fail
			dn, _ := strconv.ParseInt(d, 10, 64)
			vals = append(vals, num(strconv.FormatInt(vn+dn, 10)))
		default:
			vals = append(vals, num(sum["signin_"+w+"_ms"]))
		}
	}
	return strings.Join(vals, ",")
}

// signinHistLines is the summary's `v=1 hist` lines for unit: one per valid sample of that unit that holds both fields,
// newest first, at most signinSamplesPerUnit. Durations, a chunk count and a release only.
func signinHistLines(samples []signinSample, unit string) string {
	var mine []signinSample
	for _, s := range samples {
		if s = signinHistChecked(s); s.Unit == unit && signinSampleValid(s) && s.Ver != "" {
			mine = append(mine, s)
		}
	}
	sort.SliceStable(mine, func(i, j int) bool { return mine[i].At > mine[j].At }) // newest first
	if len(mine) > signinSamplesPerUnit {
		mine = mine[:signinSamplesPerUnit]
	}
	var b strings.Builder
	for i, s := range mine {
		fmt.Fprintf(&b, "v=1 hist i=%d ver=%s home=%d", i, s.Ver, s.Ms)
		for j, v := range strings.Split(s.Ph, ",") {
			fmt.Fprintf(&b, " %s=%s", signinHistPhases[j], v)
		}
		b.WriteByte('\n')
	}
	return b.String()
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
			all = append(all, signinHistChecked(*s))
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
// samples, hi raised to at least lo*5/4 and above lo. The Auto sweep's range had this rule too until NWP-20270107-08; it
// now adds up each app's own time, and the two share only their words. n is the sample count; 0 means no range. Two
// readers: the restore's summary line, and signinEstStage (NWP-20270103-09), which hands the range to the gate during
// ROAM-IN so the gate's restore line shows the time left (and "Taking longer than usual" on overrun).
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

// signinHomeLastRe is the state file's two accepted shapes: "<uid> <unix seconds> <home ms>", and the same with
// " <ver> <ph>", two tokens signinHistChecked then judges.
var signinHomeLastRe = regexp.MustCompile(`^([0-9]{1,9}) ([0-9]{1,12}) ([0-9]{1,12})(?: (\S+) (\S+))?\n$`)

// signinHomeLastMaxBytes bounds the state file; its long shape is 168 bytes at its widest.
const signinHomeLastMaxBytes = 256

// signinHomeLastMu covers every write and removal of signin-home.last (NWP-20270108-21), so that a late record cannot
// bring a departed session's line back and the reap cannot remove a new session's. Not signinMemWriteMu: SIGNIN-HOME
// takes that one between its append and its record.
var signinHomeLastMu sync.Mutex

// signinHomeRecord writes the last Unlock's home time for the next bare-vault seal: tmp + rename, 0600. ver and ph are
// written only when signinHistChecked accepts the pair. When the session marker in dest no longer names uid it writes
// nothing and returns nil.
func signinHomeRecord(dest, uid string, at time.Time, homeMs int64, ver, ph string) error {
	signinWriterAt("record")
	signinHomeLastMu.Lock()
	defer signinHomeLastMu.Unlock()
	if !signinMarkerNames(dest, uid) {
		return nil
	}
	dir := loginStateDir()
	tmp, err := os.CreateTemp(dir, "."+signinHomeLastFile+".tmp-*")
	if err != nil {
		return err
	}
	body := fmt.Sprintf("%s %d %d", uid, at.Unix(), homeMs)
	if s := signinHistChecked(signinSample{Ver: ver, Ph: ph}); s.Ver != "" {
		body += " " + s.Ver + " " + s.Ph
	}
	body += "\n"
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
	signinHomeLastMu.Lock()
	defer signinHomeLastMu.Unlock()
	if err := os.Remove(filepath.Join(dest, signinHomeLastFile)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		fmt.Fprintf(os.Stderr, "[logind] signin-home.last not removed (%v)\n", err)
	}
}

// signinSealSample is the sample a bare-vault seal of profile may add, or nil: the state file must read whole, and
// the session marker must name this profile and the file's uid. Unit is this phone's.
func signinSealSample(profile string) *signinSample {
	dir := loginStateDir()
	b, err := os.ReadFile(filepath.Join(dir, signinHomeLastFile))
	if err != nil || len(b) > signinHomeLastMaxBytes {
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
	s := signinHistChecked(signinSample{Unit: deviceUnitID(), At: at, Ms: ms, Ver: m[4], Ph: m[5]})
	return &s
}

// signinsForSeal is the SignIns a seal of profile publishes. A scoped push, and a bare seal with no sample to add,
// carry old unchanged (UnmarshalJSON judged its Ver and Ph when the head was read); otherwise signinsToPublish. added
// says whether this seal's sample is new in the result.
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
