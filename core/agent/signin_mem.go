package main

// NWP-20261218-11: A SIGN-IN'S MEMORY AS SIGN-IN SUMMARY LINES.
//
// The backlog row "A sign-in on an 8 GB phone runs out of memory: every local step takes about twice as long as on a
// 12 GB phone": adb sampling on stallion showed MemAvailable fall from 3.5 GB to 1.3-1.6 GB, about 900 MB go to zram
// and the login daemon grow from 168 to 354 MB RSS, but no report carried any of it. This file writes four lines to
// $STATE/signin-summary.<uid>, which signinSummaryStatus reads into the signin_mem_* keys:
//
//	v=1 mem phase=gate avail_kib=<n> swap_used_kib=<n>    SSAID-PREP received (signinMemGate), before the user exists
//	v=1 mem phase=start avail_kib=<n> swap_used_kib=<n>   15 s after the gate sample (the goSafe "signin-mem-start" job)
//	v=1 mem phase=home avail_kib=<n> swap_used_kib=<n>    SIGNIN-HOME (signinMemHome)
//	v=1 mem daemon_hwm_kib=<n>                            SIGNIN-HOME: this daemon's VmHWM, its peak RSS since it started
//
// avail_kib is /proc/meminfo's MemAvailable, swap_used_kib its SwapTotal less SwapFree (zram on these phones). The
// kernel's "kB" is 1024 bytes, so the lines say kib.
//
// The gate sample comes first, but no uid exists yet: SSAID-PREP is sent while the gate creates the user, and the `in`
// op removes the uid's summary file before its restore. So the gate and start samples wait in this daemon's RAM, in
// one pending attempt, and ROAM-IN publishes them only after its worker run and its session marker:
//
//   - SSAID-PREP takes the gate sample and replaces (cancels) any earlier attempt. It keeps an HMAC of the name and
//     passphrase under a key made at the first attempt of this boot, never the name or passphrase themselves.
//   - ROAM-IN binds the attempt to its uid when that HMAC matches (signinMemBind), before the worker runs. A ROAM-IN of
//     another identity cancels it: an attempt never publishes into another sign-in's file.
//   - After markRoamSession, ROAM-IN publishes the buffered lines (signinMemPublish). Any other exit cancels the
//     attempt (signinMemSettle, deferred).
//   - The start job waits 15 s from the gate sample. Before publication it only buffers; after it, it appends only
//     while the live session marker still names the bound uid, so a sign-out before 15 s writes no start line.
//   - NWP-20270108-21: every append to the file, SIGNIN-HOME's too, reads the marker under signinMemWriteMu and writes
//     nothing for a uid it does not name. The reap removes the file under the same mutex (reapSigninRecords), so a
//     late append cannot bring a departed user's file back.
//   - While it waits, the start job reads the session marker once every signinMemWatchEvery (1 s). When a published
//     attempt's marker no longer names its uid, the job cancels the attempt and ends before its deadline.
//
// Coverage: a key-only sign-in, an offline sign-in (ROAM-IN-OFFLINE) and a recovery sign-in send no SSAID-PREP that
// a ROAM-IN binds, so they carry no gate or start line. A ROAM-IN retried after NEEDKEY has none either: the first
// ROAM-IN's settle cancelled the attempt. None of them gets a later sample labelled gate.
// The home and hwm lines come only from a valid SIGNIN-HOME request whose /proc reads succeed. The chooser sends
// SIGNIN-HOME only when roamLogin armed SigninHomeClock and the switch landed within its limit. A Resume does not arm
// the clock, so a Resume makes no memory sample at all. A report after a Resume can still hold the lines of an
// earlier sign-in of that uid; those lines do not measure the Resume. A home that lands before 15 s puts the start
// line after the home lines: each line is written when it is measured.
//
// Off the critical path: each sample is one read of one /proc file, bounded at signinMemReadMax bytes; a failed read
// or parse writes no line and fails nothing. Content-free: it reads no process name and no app name, and writes digits.

import (
	"bytes"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"
)

// signinMemMeminfoPath and signinMemStatusPath are the two files read; tests point them at fixtures.
var signinMemMeminfoPath = "/proc/meminfo"
var signinMemStatusPath = "/proc/self/status"

// signinMemReadMax bounds one /proc read. Both files are about 1.5 KiB.
const signinMemReadMax = 64 << 10

// signinMemValueMax is the widest value the summary reader takes: twelve digits.
const signinMemValueMax = 999999999999

// signinMemStartAfter is the start sample's delay from the gate sample.
var signinMemStartAfter = 15 * time.Second

// signinMemAfter starts the start job's wait; tests replace it with a channel they fire.
var signinMemAfter = func(d time.Duration) (<-chan time.Time, func()) {
	t := time.NewTimer(d)
	return t.C, func() { t.Stop() }
}

// memSample is one /proc/meminfo reading, in KiB.
type memSample struct {
	availKiB, swapUsedKiB uint64
}

// signinMemAttempt is the one pending sign-in's memory evidence.
type signinMemAttempt struct {
	id        [32]byte // HMAC of name and passphrase under signinMemKey
	gate      memSample
	start     memSample
	hasStart  bool
	uid       string // set by signinMemBind
	dest      string
	published bool
	done      bool          // cancelled: nothing more is written
	cancel    chan struct{} // closed when done is set
}

var (
	signinMemMu      sync.Mutex // guards signinMemCur, every attempt's fields and signinMemKey
	signinMemWriteMu sync.Mutex // serializes the appends; taken BEFORE signinMemMu, never after
	signinMemCur     *signinMemAttempt
	signinMemKey     []byte
)

// signinWriterHook is test-only, nil in production: each writer of the two sign-in records calls it just before it takes
// its lock, with its own word (append, home, start, publish, record), so a test can stop one writer after its first
// marker check. The clean-up (reapSigninRecords) and signinHomeForget never call it.
var signinWriterHook func(where string)

func signinWriterAt(where string) {
	if signinWriterHook != nil {
		signinWriterHook(where)
	}
}

// readMemSample reads /proc/meminfo once. ok is false when the read or the parse fails.
func readMemSample() (memSample, bool) {
	b, ok := signinMemRead(signinMemMeminfoPath)
	if !ok {
		return memSample{}, false
	}
	return parseMemInfo(b)
}

// readDaemonHWM reads this process's VmHWM (KiB) from /proc/self/status once.
func readDaemonHWM() (uint64, bool) {
	b, ok := signinMemRead(signinMemStatusPath)
	if !ok {
		return 0, false
	}
	v, ok := memFields(b, "VmHWM:")
	return v["VmHWM:"], ok
}

// signinMemRead reads at most signinMemReadMax bytes of path.
func signinMemRead(path string) ([]byte, bool) {
	f, err := os.Open(path)
	if err != nil {
		return nil, false
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, signinMemReadMax))
	return b, err == nil
}

// parseMemInfo takes MemAvailable, SwapTotal and SwapFree from a /proc/meminfo body. Every one must be present once,
// as "<Key>: <digits> kB", and SwapFree must not exceed SwapTotal.
func parseMemInfo(b []byte) (memSample, bool) {
	v, ok := memFields(b, "MemAvailable:", "SwapTotal:", "SwapFree:")
	if !ok || v["SwapFree:"] > v["SwapTotal:"] {
		return memSample{}, false
	}
	return memSample{availKiB: v["MemAvailable:"], swapUsedKiB: v["SwapTotal:"] - v["SwapFree:"]}, true
}

// memFields reads each wanted "<Key>: <n> kB" line of a /proc body. A wanted key that is missing, present twice, not
// in kB, not 1-12 decimal digits, or on a line without its newline (a truncated read) fails the whole read. Other
// lines are ignored and never kept.
func memFields(b []byte, keys ...string) (map[string]uint64, bool) {
	want := map[string]bool{}
	for _, k := range keys {
		want[k] = true
	}
	got := map[string]uint64{}
	for len(b) > 0 {
		i := bytes.IndexByte(b, '\n')
		var line []byte
		complete := i >= 0
		if complete {
			line, b = b[:i], b[i+1:]
		} else {
			line, b = b, nil
		}
		f := bytes.Fields(line)
		if len(f) == 0 || !want[string(f[0])] {
			continue
		}
		k := string(f[0])
		if _, dup := got[k]; dup || !complete || len(f) != 3 || string(f[2]) != "kB" || !memDigits(f[1]) {
			return nil, false
		}
		n, err := strconv.ParseUint(string(f[1]), 10, 64)
		if err != nil || n > signinMemValueMax {
			return nil, false
		}
		got[k] = n
	}
	if len(got) != len(want) {
		return nil, false
	}
	return got, true
}

// memDigits: 1-12 ASCII digits.
func memDigits(s []byte) bool {
	if len(s) == 0 || len(s) > 12 {
		return false
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

// signinMemLine is one phase line.
func signinMemLine(phase string, s memSample) string {
	return fmt.Sprintf("v=1 mem phase=%s avail_kib=%d swap_used_kib=%d\n", phase, s.availKiB, s.swapUsedKiB)
}

// signinMemID is the attempt's identity: an HMAC of name and passphrase under this boot's key. Caller holds signinMemMu.
func signinMemID(name, pass string) [32]byte {
	if signinMemKey == nil {
		k := make([]byte, 32)
		if _, err := rand.Read(k); err != nil {
			return [32]byte{} // never a match: signinMemBind refuses the zero id
		}
		signinMemKey = k
	}
	m := hmac.New(sha256.New, signinMemKey)
	m.Write([]byte(name))
	m.Write([]byte{0})
	m.Write([]byte(pass))
	var id [32]byte
	copy(id[:], m.Sum(nil))
	return id
}

// signinMemCancelLocked ends a. Caller holds signinMemMu.
func signinMemCancelLocked(a *signinMemAttempt) {
	if a == nil || a.done {
		return
	}
	a.done = true
	close(a.cancel)
	if signinMemCur == a {
		signinMemCur = nil
	}
}

// signinMemGate is SSAID-PREP's hook: the gate sample, a new attempt replacing any earlier one, and the start job. A
// failed sample starts no attempt (and no start job), but still cancels the earlier one.
func signinMemGate(name, pass string) {
	s, ok := readMemSample()
	signinMemMu.Lock()
	defer signinMemMu.Unlock()
	signinMemCancelLocked(signinMemCur)
	if !ok {
		return
	}
	a := &signinMemAttempt{id: signinMemID(name, pass), gate: s, cancel: make(chan struct{})}
	signinMemCur = a
	ch, stop := signinMemAfter(signinMemStartAfter) // armed here, so the 15 s run from the gate sample
	every := signinMemWatchEvery
	goSafe("signin-mem-start", func() {
		watch := time.NewTicker(every)
		defer watch.Stop()
		for {
			select {
			case <-a.cancel:
				stop()
				return
			case <-watch.C:
				if signinMemWatchEnded(a) {
					stop()
					return
				}
				continue
			case <-ch:
			}
			signinMemStartFire(a)
			return
		}
	})
}

// signinMemWatchEvery is how often a waiting start job looks at the session marker; tests make it short.
var signinMemWatchEvery = time.Second

// signinMemWatchEnded is the start job's session-end watch: a published attempt whose session marker no longer names
// its uid is cancelled now, before its deadline. Before publication there is no marker to watch: ROAM-IN's deferred
// signinMemSettle cancels a sign-in that never published. One small file read, under no lock and no worker lane.
func signinMemWatchEnded(a *signinMemAttempt) bool {
	signinMemMu.Lock()
	done, pub := a.done, a.published
	signinMemMu.Unlock()
	if done {
		return true
	}
	if !pub || signinMemOwns(a) {
		return false
	}
	signinMemSettleEnded(a)
	return true
}

// signinMemStartFire takes the start sample for a: buffered before publication, appended after it while a's session
// is still live.
func signinMemStartFire(a *signinMemAttempt) {
	signinMemMu.Lock()
	live, pub := !a.done, a.published
	signinMemMu.Unlock()
	if !live || (pub && !signinMemOwns(a)) {
		signinMemSettleEnded(a)
		return
	}
	s, ok := readMemSample()
	if !ok {
		return
	}
	signinWriterAt("start")
	signinMemWriteMu.Lock()
	defer signinMemWriteMu.Unlock()
	signinMemMu.Lock()
	if a.done {
		signinMemMu.Unlock()
		return
	}
	if !a.published {
		a.start, a.hasStart = s, true
		signinMemMu.Unlock()
		return
	}
	signinMemMu.Unlock()
	if !signinMemOwns(a) { // checked again just before the write
		signinMemSettleEnded(a)
		return
	}
	_ = signinHomeAppend(signinMemPath(a.uid), signinMemLine("start", s))
}

// signinMemSettleEnded cancels a whose session has ended (or was never live).
func signinMemSettleEnded(a *signinMemAttempt) {
	signinMemMu.Lock()
	signinMemCancelLocked(a)
	signinMemMu.Unlock()
}

// signinMemOwns: the live session marker still names a's uid.
func signinMemOwns(a *signinMemAttempt) bool {
	return signinMarkerNames(a.dest, a.uid)
}

// signinMemPath is uid's summary file.
func signinMemPath(uid string) string {
	return filepath.Join(loginStateDir(), signinSummaryPrefix+uid)
}

// signinMarkerNames: the live session marker names uid.
func signinMarkerNames(dest, uid string) bool {
	_, _, live := readRoamSession(dest)
	return live != "" && live == uid
}

// signinAppendLive appends body to uid's summary file while the session marker names uid, checked under
// signinMemWriteMu. live is false, and nothing is written, when it does not.
func signinAppendLive(dest, uid, body string) (live bool, err error) {
	signinWriterAt("append")
	signinMemWriteMu.Lock()
	defer signinMemWriteMu.Unlock()
	if !signinMarkerNames(dest, uid) {
		return false, nil
	}
	return true, signinHomeAppend(signinMemPath(uid), body)
}

// signinMemBind is ROAM-IN's hook before its worker run: the pending attempt of this name and passphrase, now bound to
// uid, or nil. An attempt of another identity, or one already bound, is cancelled.
func signinMemBind(name, pass, uid, dest string) *signinMemAttempt {
	signinMemMu.Lock()
	defer signinMemMu.Unlock()
	a := signinMemCur
	if a == nil || a.done {
		return nil
	}
	id := signinMemID(name, pass)
	if a.uid != "" || id == ([32]byte{}) || !hmac.Equal(id[:], a.id[:]) {
		signinMemCancelLocked(a)
		return nil
	}
	a.uid, a.dest = uid, dest
	return a
}

// signinMemPublish is ROAM-IN's hook after markRoamSession: the buffered lines go to the uid's summary file, which the
// worker's `in` op has already replaced. A nil or cancelled attempt writes nothing, and an attempt whose uid the marker
// does not name is cancelled.
func signinMemPublish(a *signinMemAttempt) {
	if a == nil {
		return
	}
	signinWriterAt("publish")
	signinMemWriteMu.Lock()
	defer signinMemWriteMu.Unlock()
	signinMemMu.Lock()
	if a.done || a.published || signinMemCur != a {
		signinMemMu.Unlock()
		return
	}
	if !signinMemOwns(a) {
		signinMemCancelLocked(a)
		signinMemMu.Unlock()
		return
	}
	a.published = true
	body := signinMemLine("gate", a.gate)
	if a.hasStart {
		body += signinMemLine("start", a.start)
	}
	signinMemMu.Unlock()
	_ = signinHomeAppend(signinMemPath(a.uid), body)
}

// signinMemSettle is ROAM-IN's deferred hook: an attempt its sign-in did not publish is cancelled.
func signinMemSettle(a *signinMemAttempt) {
	if a == nil {
		return
	}
	signinMemMu.Lock()
	if !a.published {
		signinMemCancelLocked(a)
	}
	signinMemMu.Unlock()
}

// signinMemHome is SIGNIN-HOME's hook, after its timing lines: the home sample and the daemon's VmHWM, appended to uid's
// summary file in one write while the session marker names uid. Each is written only when its read succeeded; nothing
// here changes the verb's reply.
func signinMemHome(dest, uid string) {
	body := ""
	if s, ok := readMemSample(); ok {
		body += signinMemLine("home", s)
	}
	if hwm, ok := readDaemonHWM(); ok {
		body += fmt.Sprintf("v=1 mem daemon_hwm_kib=%d\n", hwm)
	}
	if body == "" {
		return
	}
	signinWriterAt("home")
	signinMemWriteMu.Lock()
	defer signinMemWriteMu.Unlock()
	if !signinMarkerNames(dest, uid) {
		return
	}
	_ = signinHomeAppend(signinMemPath(uid), body)
}
