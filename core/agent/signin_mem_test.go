package main

// NWP-20261218-11: a sign-in's memory at the gate, 15 s later and at home, and the daemon's VmHWM, as sign-in summary
// lines and status keys (signin_mem.go).

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"
)

// The test binary never samples the host's own /proc: suites that pin a summary file byte for byte (signin_home_test.go,
// gate_only_verbs_test.go) would read its numbers. smFixtures points a test at its fixtures.
func init() {
	signinMemMeminfoPath = "/nonexistent/nowhere-test/meminfo"
	signinMemStatusPath = "/nonexistent/nowhere-test/status"
}

// smMeminfo is a /proc/meminfo body in the kernel's format, with distinct SwapTotal and SwapFree.
const smMeminfo = `MemTotal:        7654320 kB
MemFree:          212340 kB
MemAvailable:    1398760 kB
Buffers:            4096 kB
Cached:          1543210 kB
SwapCached:        81234 kB
Active:          2345678 kB
Inactive:        1234567 kB
SwapTotal:       4194300 kB
SwapFree:        3277100 kB
Zswap:                 0 kB
Dirty:               512 kB
AnonPages:       2468024 kB
HugePages_Total:       0
Hugepagesize:       2048 kB
`

// smStatus is a /proc/self/status body: VmHWM differs from VmRSS, so a reader of the wrong field is seen.
const smStatus = `Name:	nowhere_agent
Umask:	0077
State:	S (sleeping)
Pid:	1234
VmPeak:	 1876540 kB
VmSize:	 1765432 kB
VmHWM:	  354112 kB
VmRSS:	  201348 kB
Threads:	17
`

// smFixtures points the two /proc reads at fixture files and the start job's wait at a channel the test fires. It
// returns the fire func and a wait func that returns once every start job started since has ended.
func smFixtures(t *testing.T, meminfo, status string) (fire func(), wait func()) {
	t.Helper()
	dir := t.TempDir()
	mi, st := filepath.Join(dir, "meminfo"), filepath.Join(dir, "status")
	if err := os.WriteFile(mi, []byte(meminfo), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(st, []byte(status), 0o600); err != nil {
		t.Fatal(err)
	}
	ch := make(chan time.Time, 1)
	var wg sync.WaitGroup
	track := func(job string) func() {
		if job != "signin-mem-start" {
			return nil
		}
		wg.Add(1)
		return wg.Done
	}
	prevMi, prevSt, prevAfter, prevTrack := signinMemMeminfoPath, signinMemStatusPath, signinMemAfter, goSafeTrack.Load()
	prevEvery := signinMemWatchEvery
	signinMemMeminfoPath, signinMemStatusPath = mi, st
	signinMemWatchEvery = 20 * time.Millisecond
	signinMemAfter = func(time.Duration) (<-chan time.Time, func()) { return ch, func() {} }
	goSafeTrack.Store(&track)
	signinMemMu.Lock()
	signinMemCancelLocked(signinMemCur)
	signinMemMu.Unlock()
	// wait is bounded: a start job that never ends (its attempt not cancelled) fails the test instead of hanging it.
	wait = func() {
		t.Helper()
		done := make(chan struct{})
		goSafe("signin-mem-test-wait", func() { wg.Wait(); close(done) })
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Error("a signin-mem-start job is still running 5 s on: its attempt was never cancelled")
		}
	}
	t.Cleanup(func() {
		signinMemMu.Lock()
		signinMemCancelLocked(signinMemCur)
		signinMemMu.Unlock()
		wait()
		signinMemMeminfoPath, signinMemStatusPath, signinMemAfter = prevMi, prevSt, prevAfter
		signinMemWatchEvery = prevEvery
		goSafeTrack.Store(prevTrack)
	})
	return func() { ch <- time.Now() }, wait
}

// smSetMeminfo rewrites the meminfo fixture, so a later sample reads other numbers.
func smSetMeminfo(t *testing.T, body string) {
	t.Helper()
	if err := os.WriteFile(signinMemMeminfoPath, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}

// smAvail is smMeminfo with another MemAvailable.
func smAvail(n string) string {
	return strings.Replace(smMeminfo, "MemAvailable:    1398760 kB", "MemAvailable:    "+n+" kB", 1)
}

// smMemLines are the file's mem lines, in order.
func smMemLines(t *testing.T, path string) []string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	var out []string
	for _, l := range strings.Split(string(b), "\n") {
		if strings.HasPrefix(l, "v=1 mem ") {
			out = append(out, l)
		}
	}
	return out
}

func TestSigninMemParseMeminfo(t *testing.T) {
	s, ok := parseMemInfo([]byte(smMeminfo))
	if !ok || s.availKiB != 1398760 || s.swapUsedKiB != 4194300-3277100 {
		t.Fatalf("parseMemInfo: %+v ok=%v, want avail 1398760 swap_used %d", s, ok, 4194300-3277100)
	}
	zero := strings.Replace(strings.Replace(smMeminfo, "4194300", "0", 1), "3277100", "0", 1)
	if s, ok := parseMemInfo([]byte(zero)); !ok || s.swapUsedKiB != 0 {
		t.Errorf("no swap: %+v ok=%v, want swap_used 0", s, ok)
	}
	cut := strings.Index(smMeminfo, "SwapFree:") + len("SwapFree:       32")
	for label, body := range map[string]string{
		"truncated in SwapFree":     smMeminfo[:cut],
		"truncated before SwapFree": smMeminfo[:strings.Index(smMeminfo, "SwapFree:")],
		"no newline after SwapFree": strings.TrimSuffix(smMeminfo[:strings.Index(smMeminfo, "Zswap:")], "\n"),
		"empty":                     "",
		"MemAvailable twice":        smMeminfo + "MemAvailable:    1 kB\n",
		"bad unit":                  strings.Replace(smMeminfo, "3277100 kB", "3277100 MB", 1),
		"no unit":                   strings.Replace(smMeminfo, "3277100 kB", "3277100", 1),
		"negative":                  strings.Replace(smMeminfo, "1398760 kB", "-1398760 kB", 1),
		"13 digits":                 strings.Replace(smMeminfo, "1398760 kB", "1398760000000 kB", 1),
		"a letter":                  strings.Replace(smMeminfo, "1398760 kB", "13987a0 kB", 1),
		"SwapFree over SwapTotal":   strings.Replace(smMeminfo, "3277100 kB", "4194301 kB", 1),
	} {
		if s, ok := parseMemInfo([]byte(body)); ok {
			t.Errorf("%s: parsed %+v, want no sample", label, s)
		}
	}
}

func TestSigninMemParseHWM(t *testing.T) {
	smFixtures(t, smMeminfo, smStatus)
	if n, ok := readDaemonHWM(); !ok || n != 354112 {
		t.Fatalf("readDaemonHWM: %d ok=%v, want VmHWM 354112 (not VmRSS 201348)", n, ok)
	}
	if err := os.WriteFile(signinMemStatusPath, []byte(smStatus[:strings.Index(smStatus, "VmHWM:")+10]), 0o600); err != nil {
		t.Fatal(err)
	}
	if n, ok := readDaemonHWM(); ok {
		t.Errorf("a truncated status: %d, want no sample", n)
	}
	signinMemMeminfoPath = filepath.Join(t.TempDir(), "absent")
	if s, ok := readMemSample(); ok {
		t.Errorf("an absent meminfo: %+v, want no sample", s)
	}
}

// smAllKeys are the seven keys.
var smAllKeys = []string{"signin_mem_gate_avail_kib", "signin_mem_gate_swap_used_kib", "signin_mem_start_avail_kib",
	"signin_mem_start_swap_used_kib", "signin_mem_home_avail_kib", "signin_mem_home_swap_used_kib", "signin_mem_daemon_hwm_kib"}

func TestSigninMemSummaryKeys(t *testing.T) {
	dir := t.TempDir()
	got := signinSummaryStatus(signinSummaryPlant(t, dir, "s", "v=1 phase=in ms=5\n"+
		"v=1 mem phase=gate avail_kib=3500000 swap_used_kib=1000\nv=1 mem phase=start avail_kib=1400000 swap_used_kib=900000\n"+
		"v=1 mem phase=home avail_kib=9 swap_used_kib=9\nv=1 mem daemon_hwm_kib=1\n"+
		"v=1 mem phase=home avail_kib=1600000 swap_used_kib=920000\nv=1 mem daemon_hwm_kib=354112\n"))
	want := map[string]string{"signin_in_ms": "5",
		"signin_mem_gate_avail_kib": "3500000", "signin_mem_gate_swap_used_kib": "1000",
		"signin_mem_start_avail_kib": "1400000", "signin_mem_start_swap_used_kib": "900000",
		"signin_mem_home_avail_kib": "1600000", "signin_mem_home_swap_used_kib": "920000", "signin_mem_daemon_hwm_kib": "354112"}
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %v", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	good := "v=1 mem phase=gate avail_kib=3500000 swap_used_kib=1000"
	for i, bad := range []string{
		strings.Replace(good, "3500000", "35a0000", 1),
		strings.Replace(good, "3500000", "-3500000", 1),
		strings.Replace(good, "3500000", "3500.5", 1),
		strings.Replace(good, "3500000", "1234567890123", 1),
		strings.Replace(good, "3500000", "", 1),
		strings.Replace(good, "swap_used_kib=1000", "swap_used_kib=1k", 1),
		strings.Replace(good, "phase=gate", "phase=boot", 1),
		strings.Replace(good, "phase=gate", "phase=com.example.app", 1),
		good + " name=x",
		"v=1 mem daemon_hwm_kib=354112kB",
		"v=1 mem daemon_hwm_kib=",
	} {
		got := signinSummaryStatus(signinSummaryPlant(t, dir, "bad", good+"\n"+bad+"\n"))
		if len(got) != 1 || got["signin_summary"] != "unreadable" {
			t.Errorf("case %d %q gave %v, want signin_summary=unreadable alone", i, bad, got)
		}
	}
}

// A slow sign-in: the start deadline passes during the restore, so start is buffered and published with gate; home
// and hwm follow. Then the seven keys reach a report built from the file, and only at session scope.
func TestSigninMemSlowSignin(t *testing.T) {
	dest, sum := signinHomeSetup(t, "smtest01", "31")
	fire, wait := smFixtures(t, smAvail("3500000"), smStatus)
	signinMemGate("smtest01", "pw-smtest01")
	a := signinMemBind("smtest01", "pw-smtest01", "31", dest)
	if a == nil {
		t.Fatal("signinMemBind: no attempt for the identity SSAID-PREP named")
	}
	smSetMeminfo(t, smAvail("1400000"))
	fire()
	deadline := time.Now().Add(5 * time.Second)
	for {
		signinMemMu.Lock()
		has := a.hasStart
		signinMemMu.Unlock()
		if has || time.Now().After(deadline) {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	if l := smMemLines(t, sum); len(l) != 0 {
		t.Fatalf("lines before publication: %q", l)
	}
	if err := os.WriteFile(sum, []byte("v=1 phase=in ms=5\n"), 0o600); err != nil { // the `in` op's own file
		t.Fatal(err)
	}
	signinMemPublish(a)
	signinMemSettle(a)
	smSetMeminfo(t, smAvail("1600000"))
	if got := signinHomeVerb(t, dest, "31\n90000\n4000\n2000\n0\n"); got != "OK" {
		t.Fatalf("SIGNIN-HOME: %q", got)
	}
	wait()
	want := []string{
		"v=1 mem phase=gate avail_kib=3500000 swap_used_kib=917200",
		"v=1 mem phase=start avail_kib=1400000 swap_used_kib=917200",
		"v=1 mem phase=home avail_kib=1600000 swap_used_kib=917200",
		"v=1 mem daemon_hwm_kib=354112",
	}
	if got := smMemLines(t, sum); strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Fatalf("mem lines\n%q\nwant\n%q", got, want)
	}
	digits := regexp.MustCompile(`^[0-9]{1,12}$`)
	rep := buildIssueReportWith("smtest01", false, "", nil, nil, nil)
	mergeSigninSummary(rep.Status, "31", false)
	for _, k := range smAllKeys {
		if !digits.MatchString(rep.Status[k]) {
			t.Errorf("report %s = %q, want digits", k, rep.Status[k])
		}
	}
	if rep.Status["signin_mem_start_avail_kib"] != "1400000" || rep.Status["signin_mem_daemon_hwm_kib"] != "354112" {
		t.Errorf("report start %q hwm %q", rep.Status["signin_mem_start_avail_kib"], rep.Status["signin_mem_daemon_hwm_kib"])
	}
	dev := buildIssueReportWith("", true, "", nil, nil, nil)
	mergeSigninSummary(dev.Status, "31", true)
	other := map[string]string{}
	mergeSigninSummary(other, "32", false)
	for _, k := range smAllKeys {
		if v, ok := dev.Status[k]; ok {
			t.Errorf("a device-scope report has %s = %q", k, v)
		}
		if v, ok := other[k]; ok {
			t.Errorf("another uid's report has %s = %q", k, v)
		}
	}
}

// A fast sign-in: home lands before 15 s, so the start line follows home and hwm; nothing waits for it.
func TestSigninMemFastHome(t *testing.T) {
	dest, sum := signinHomeSetup(t, "smtest02", "33")
	fire, wait := smFixtures(t, smAvail("3500000"), smStatus)
	signinMemGate("smtest02", "pw-smtest02")
	a := signinMemBind("smtest02", "pw-smtest02", "33", dest)
	signinMemPublish(a)
	signinMemSettle(a)
	smSetMeminfo(t, smAvail("1600000"))
	if got := signinHomeVerb(t, dest, "33\n9000\n4000\n2000\n0\n"); got != "OK" {
		t.Fatalf("SIGNIN-HOME: %q", got)
	}
	smSetMeminfo(t, smAvail("1400000"))
	fire()
	wait()
	want := []string{
		"v=1 mem phase=gate avail_kib=3500000 swap_used_kib=917200",
		"v=1 mem phase=home avail_kib=1600000 swap_used_kib=917200",
		"v=1 mem daemon_hwm_kib=354112",
		"v=1 mem phase=start avail_kib=1400000 swap_used_kib=917200",
	}
	if got := smMemLines(t, sum); strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Fatalf("mem lines\n%q\nwant\n%q", got, want)
	}
}

// The session ends before 15 s: the start job writes nothing.
func TestSigninMemStartCancelledOnSessionEnd(t *testing.T) {
	dest, sum := signinHomeSetup(t, "smtest03", "35")
	fire, wait := smFixtures(t, smMeminfo, smStatus)
	signinMemGate("smtest03", "pw-smtest03")
	a := signinMemBind("smtest03", "pw-smtest03", "35", dest)
	signinMemPublish(a)
	signinMemSettle(a)
	if err := os.Remove(filepath.Join(dest, roamSessionFile)); err != nil {
		t.Fatal(err)
	}
	fire()
	wait()
	got := smMemLines(t, sum)
	if len(got) != 1 || !strings.HasPrefix(got[0], "v=1 mem phase=gate ") {
		t.Fatalf("after a sign-out before 15 s: %q, want the gate line alone", got)
	}
}

// The session ends before 15 s and the deadline never fires: the start job's watch cancels the attempt and the job ends.
func TestSigninMemSessionEndCancelsBeforeDeadline(t *testing.T) {
	dest, sum := signinHomeSetup(t, "smtest07", "43")
	_, wait := smFixtures(t, smMeminfo, smStatus)
	signinMemGate("smtest07", "pw-smtest07")
	a := signinMemBind("smtest07", "pw-smtest07", "43", dest)
	signinMemPublish(a)
	signinMemSettle(a)
	select {
	case <-a.cancel:
		t.Fatal("a live session's attempt was cancelled")
	case <-time.After(100 * time.Millisecond): // five watch periods with the marker present
	}
	if err := os.Remove(filepath.Join(dest, roamSessionFile)); err != nil {
		t.Fatal(err)
	}
	select {
	case <-a.cancel:
	case <-time.After(2 * time.Second):
		t.Error("session ended but the start timer was not cancelled before its deadline")
	}
	wait()
	if got := smMemLines(t, sum); len(got) != 1 || !strings.HasPrefix(got[0], "v=1 mem phase=gate ") {
		t.Fatalf("after a sign-out before 15 s: %q, want the gate line alone", got)
	}
}

// A new attempt replaces the old one; another identity binds nothing; a failed sign-in publishes nothing.
func TestSigninMemReplacement(t *testing.T) {
	dest, sum := signinHomeSetup(t, "smtest04", "37")
	fire, wait := smFixtures(t, smMeminfo, smStatus)
	signinMemGate("smtest04", "pw-smtest04")
	signinMemMu.Lock()
	first := signinMemCur
	signinMemMu.Unlock()
	signinMemGate("smtest05", "pw-smtest05")
	select {
	case <-first.cancel:
	default:
		t.Fatal("a replaced attempt was not cancelled: its start job still waits")
	}
	if a := signinMemBind("smtest04", "pw-smtest04", "37", dest); a != nil {
		t.Fatal("a replaced attempt was bound")
	}
	if a := signinMemBind("smtest05", "pw-smtest05", "37", dest); a != nil {
		t.Fatal("an attempt survived a ROAM-IN of another identity")
	}
	signinMemGate("smtest04", "wrong")
	if a := signinMemBind("smtest04", "pw-smtest04", "37", dest); a != nil {
		t.Fatal("an attempt of another passphrase was bound")
	}
	signinMemGate("smtest04", "pw-smtest04")
	a := signinMemBind("smtest04", "pw-smtest04", "37", dest)
	if a == nil {
		t.Fatal("no attempt for the identity SSAID-PREP named")
	}
	signinMemSettle(a) // the sign-in failed before its marker
	signinMemPublish(a)
	fire()
	wait()
	if got := smMemLines(t, sum); len(got) != 0 {
		t.Fatalf("lines from replaced, mismatched or failed attempts: %q", got)
	}
}

// A truncated meminfo: no gate attempt, no home line; SIGNIN-HOME still records its timing and answers OK.
func TestSigninMemParseFailureProceeds(t *testing.T) {
	dest, sum := signinHomeSetup(t, "smtest06", "39")
	smFixtures(t, smMeminfo[:strings.Index(smMeminfo, "SwapTotal:")], smStatus)
	signinMemGate("smtest06", "pw-smtest06")
	if a := signinMemBind("smtest06", "pw-smtest06", "39", dest); a != nil {
		t.Fatal("an attempt without a gate sample")
	}
	if got := signinHomeVerb(t, dest, "39\n9000\n4000\n2000\n0\n"); got != "OK" {
		t.Fatalf("SIGNIN-HOME with a truncated meminfo: %q, want OK", got)
	}
	if got := smMemLines(t, sum); len(got) != 1 || got[0] != "v=1 mem daemon_hwm_kib=354112" {
		t.Fatalf("mem lines %q, want the hwm line alone", got)
	}
	st := signinSummaryStatus(sum)
	if st["signin_home_ms"] != "9000" || st["signin_summary"] != "" {
		t.Errorf("the timing keys: %v", st)
	}
	signinMemStatusPath = filepath.Join(t.TempDir(), "absent")
	if err := os.Remove(sum); err != nil {
		t.Fatal(err)
	}
	if got := signinHomeVerb(t, dest, "39\n9000\n4000\n2000\n0\n"); got != "OK" {
		t.Fatalf("SIGNIN-HOME with no sample at all: %q, want OK", got)
	}
	if got := smMemLines(t, sum); len(got) != 0 {
		t.Fatalf("mem lines %q, want none", got)
	}
}

// The hooks sit where the header says: SSAID-PREP before the prep starts, ROAM-IN's bind before the worker and its
// publish after the marker, SIGNIN-HOME's after its timing append.
func TestSigninMemHooksWired(t *testing.T) {
	src, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	s := string(src)
	for label, re := range map[string]string{
		"SSAID-PREP":      `\tif name == "SSAID-PREP" \{[^}]*?\n(?:[^\n]*\n)*?\t\tsigninMemGate\(nm, pw\)[^\n]*\n\t\tstartSsaidPrep\(nm, pw\)\n`,
		"ROAM-IN bind":    `func handleRoamIn\(conn[^\n]*\n(?:[^\n]*\n)*?\tmemAttempt := signinMemBind\(name, pass, uid, dest\)\n\tdefer signinMemSettle\(memAttempt\)\n(?:[^\n]*\n)*?[^\n]*triggerRoamWorkerKind\(dest, "in"`,
		"ROAM-IN publish": `if err := markRoamSession\(dest, name, pass, uid, seSecret\); err != nil \{(?:[^\n]*\n)*?\t\t\}\n(?:\t\t[^\n]*\n){0,8}?\t\trecordAnrSeen\(dest\)[^\n]*\n(?:\t\t//[^\n]*\n)?\t\tsigninMemPublish\(memAttempt\)\n`,
	} {
		if !regexp.MustCompile(re).MatchString(s) {
			t.Errorf("main.go: the %s hook is not where signin_mem.go's header says", label)
		}
	}
	for _, call := range []string{"signinMemGate(", "signinMemBind(", "signinMemPublish(", "signinMemSettle("} {
		if n := strings.Count(s, call); n != 1 {
			t.Errorf("main.go calls %s %d times, want once", call, n)
		}
	}
	home, err := os.ReadFile("signin_home.go")
	if err != nil {
		t.Fatal(err)
	}
	if !regexp.MustCompile(`signinHomeAppend\(filepath\.Join\(loginStateDir\(\), signinSummaryPrefix\+uid\), body\)(?:[^\n]*\n)+?\t\}\n\tsigninMemHome\(`).Match(home) {
		t.Error("signin_home.go: signinMemHome does not follow the timing append")
	}
}
