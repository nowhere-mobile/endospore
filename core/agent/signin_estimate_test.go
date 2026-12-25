package main

// NWP-20270102-17: the profile's own sign-in history in the bare vault and the range it gives (signin_estimate.go).

import (
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// signinEstUnit points deviceUnitID at a fresh file holding unit and returns unit.
func signinEstUnit(t *testing.T, unit string) string {
	t.Helper()
	orig := unitIDPath
	t.Cleanup(func() { unitIDPath = orig })
	unitIDPath = filepath.Join(t.TempDir(), "unit-id")
	if err := os.WriteFile(unitIDPath, []byte(unit+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := deviceUnitID(); got != unit {
		t.Fatalf("deviceUnitID = %q, want %q", got, unit)
	}
	return unit
}

// E1: the same Unit and At twice is one sample.
func TestSigninEstAddedOnce(t *testing.T) {
	s := signinSample{Unit: "ua", At: 1800000000, Ms: 9000}
	got := signinsToPublish(nil, &s)
	got = signinsToPublish(got, &s)
	if len(got) != 1 || got[0] != s {
		t.Fatalf("the same sample twice: %v, want one %v", got, s)
	}
	// Another At on the same unit is a second sample.
	s2 := signinSample{Unit: "ua", At: 1800000100, Ms: 8000}
	if got = signinsToPublish(got, &s2); len(got) != 2 || got[0] != s || got[1] != s2 {
		t.Fatalf("a second sign-in: %v, want %v then %v", got, s, s2)
	}
	if got := signinsToPublish(nil, nil); got != nil {
		t.Errorf("nothing to publish: %v, want nil", got)
	}
}

// E2: the newest 5 per unit and 20 in all, oldest dropped.
func TestSigninEstCaps(t *testing.T) {
	var ua7 []signinSample
	for k := 0; k < 7; k++ {
		ua7 = append(ua7, signinSample{Unit: "ua", At: int64(100 + k), Ms: int64(1000 + k)})
	}
	got := signinsToPublish(ua7, nil)
	if len(got) != 5 || got[0].At != 102 || got[4].At != 106 {
		t.Fatalf("7 samples of one unit: %v, want the newest 5 (At 102..106), oldest first", got)
	}
	var old []signinSample
	for k := 0; k < 25; k++ {
		old = append(old, signinSample{Unit: "u" + string(rune('a'+k%5)), At: int64(1000 + k), Ms: 5000})
	}
	got = signinsToPublish(old, nil)
	if len(got) != 20 {
		t.Fatalf("25 samples of five units: %d kept, want 20", len(got))
	}
	per := map[string]int{}
	for i, s := range got {
		per[s.Unit]++
		if s.At != int64(1005+i) {
			t.Errorf("kept[%d].At = %d, want %d (the five oldest dropped, oldest first)", i, s.At, 1005+i)
		}
	}
	for u, n := range per {
		if n != 4 {
			t.Errorf("unit %s keeps %d, want 4", u, n)
		}
	}
	// A new sample is the newest: it stays and the oldest of its unit goes.
	add := signinSample{Unit: "ua", At: 2000, Ms: 7000}
	got = signinsToPublish(signinsToPublish(ua7, nil), &add)
	if len(got) != 5 || got[0].At != 103 || got[4] != add {
		t.Errorf("a new sample over a full unit: %v", got)
	}
}

// E3: an invalid ms or an empty unit is dropped.
func TestSigninEstInvalidDropped(t *testing.T) {
	old := []signinSample{
		{Unit: "ua", At: 1, Ms: 0},
		{Unit: "ua", At: 2, Ms: -5},
		{Unit: "ua", At: 3, Ms: 3_600_001},
		{Unit: "", At: 4, Ms: 9000},
		{Unit: "ua", At: 5, Ms: 1},
		{Unit: "ua", At: 6, Ms: 3_600_000},
	}
	got := signinsToPublish(old, &signinSample{Unit: "", At: 7, Ms: 9000})
	if len(got) != 2 || got[0].At != 5 || got[1].At != 6 {
		t.Fatalf("got %v, want only At 5 and 6", got)
	}
	if got := signinsToPublish(old[:4], &signinSample{Unit: "ua", At: 8, Ms: 0}); got != nil {
		t.Errorf("only invalid samples: %v, want nil", got)
	}
	if lo, hi, n := signinRange(old[:4], "ua"); n != 0 || lo != 0 || hi != 0 {
		t.Errorf("a range of invalid samples: %d %d %d, want none", lo, hi, n)
	}
}

// E4: the 25th and 75th percentile, nearest rank, and the lo*5/4 floor.
func TestSigninEstRange(t *testing.T) {
	ss := func(ms ...int64) []signinSample {
		var out []signinSample
		for i, m := range ms {
			out = append(out, signinSample{Unit: "ua", At: int64(i + 1), Ms: m})
		}
		return out
	}
	for label, c := range map[string]struct {
		in     []signinSample
		lo, hi int64
		n      int
	}{
		"none":                       {nil, 0, 0, 0},
		"five, nearest rank":         {ss(50000, 40000, 30000, 20000, 10000), 20000, 40000, 5},
		"one, hi raised to lo*5/4":   {ss(60000), 60000, 75000, 1},
		"close, hi raised to lo*5/4": {ss(100000, 101000, 102000, 103000), 100000, 125000, 4},
		"a few ms is still a range":  {ss(1), 1, 2, 1},
		"two":                        {ss(30000, 90000), 30000, 90000, 2},
	} {
		lo, hi, n := signinRange(c.in, "ua")
		if lo != c.lo || hi != c.hi || n != c.n {
			t.Errorf("%s: %d %d %d, want %d %d %d", label, lo, hi, n, c.lo, c.hi, c.n)
		}
	}
}

// E5: another unit's samples do not count.
func TestSigninEstOtherUnit(t *testing.T) {
	in := []signinSample{
		{Unit: "ub", At: 1, Ms: 500000},
		{Unit: "ua", At: 2, Ms: 20000},
		{Unit: "ub", At: 3, Ms: 600000},
		{Unit: "ua", At: 4, Ms: 40000},
		{Unit: "ub", At: 5, Ms: 700000},
	}
	if lo, hi, n := signinRange(in, "ua"); lo != 20000 || hi != 40000 || n != 2 {
		t.Errorf("unit ua: %d %d %d, want 20000 40000 2", lo, hi, n)
	}
	if _, _, n := signinRange(in, "uc"); n != 0 {
		t.Errorf("a unit with no samples: n=%d, want 0", n)
	}
}

// E6: the seal adds the sample only when the marker names this profile and the file's uid.
func TestSigninEstSeal(t *testing.T) {
	unit := signinEstUnit(t, "unit-est-06")
	dir := t.TempDir()
	t.Setenv("NOWHERE_STATE", dir)
	old := []signinSample{{Unit: unit, At: 1700000000, Ms: 30000}}
	last := filepath.Join(dir, signinHomeLastFile)
	plant := func(body string) {
		t.Helper()
		if err := os.WriteFile(last, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	same := func(label string, got, want []signinSample, added bool) {
		t.Helper()
		if added || len(got) != len(want) || (len(want) > 0 && &got[0] != &want[0]) {
			t.Errorf("%s: %v added=%v, want old carried unchanged", label, got, added)
		}
	}
	plant("41 1800000000 9000\n")
	got, added := signinsForSeal("estprof06", old)
	same("no marker", got, old, added)
	if err := markRoamSession(dir, "estprof06", "pw-estprof06", "41", ""); err != nil {
		t.Fatal(err)
	}
	got, added = signinsForSeal("estprof06", old)
	want := signinSample{Unit: unit, At: 1800000000, Ms: 9000}
	if !added || len(got) != 2 || got[0] != old[0] || got[1] != want {
		t.Fatalf("the marker names this profile and uid: %v added=%v, want old plus %v", got, added, want)
	}
	if line := signinsLogLine(got, added); line != "signins: 2 kept, added=1" {
		t.Errorf("the log line %q", line)
	}
	again, added := signinsForSeal("estprof06", got)
	if added || len(again) != 2 {
		t.Errorf("a second seal of the session: %v added=%v, want the same two and added=0", again, added)
	}
	if line := signinsLogLine(again, added); line != "signins: 2 kept, added=0" {
		t.Errorf("the log line %q", line)
	}
	got, added = signinsForSeal("estprof06other", old)
	same("another profile", got, old, added)
	got, added = signinsForSeal("estprof06#media", old)
	same("a scoped push", got, old, added)
	plant("42 1800000000 9000\n")
	got, added = signinsForSeal("estprof06", old)
	same("another uid", got, old, added)
	for _, bad := range []string{"41 1800000000\n", "41 1800000000 9000", "41 x 9000\n", "41 1800000000 9000\nextra\n"} {
		plant(bad)
		got, added = signinsForSeal("estprof06", old)
		same("a malformed file "+bad, got, old, added)
	}
	if err := os.Remove(last); err != nil {
		t.Fatal(err)
	}
	got, added = signinsForSeal("estprof06", old)
	same("no file", got, old, added)
}

// E6, through pushProfile: a bare seal adds the marked sample; a scoped push adds none to its head and carries the list
// its head already holds (an empty one stays empty), and the bare head keeps its own.
func TestSigninEstSealPush(t *testing.T) {
	fenceTestEnv(t)
	t.Setenv("NOWHERE_SEAL_FORCE", "1")
	unit := signinEstUnit(t, "unit-est-06p")
	dir := t.TempDir()
	t.Setenv("NOWHERE_STATE", dir)
	name, pass := "estprof06p", "pw-estprof06p"
	base := newHookStore(t, nil)
	createVault(base, name, pass)
	if err := markRoamSession(dir, name, pass, "61", ""); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, signinHomeLastFile), []byte("61 1800000000 9000\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	want := signinSample{Unit: unit, At: 1800000000, Ms: 9000}
	sealDone()
	pushProfile(base, name, pass, seedDir(t, 2))
	if got := headManifestOf(t, base, name, pass).SignIns; len(got) != 1 || got[0] != want {
		t.Fatalf("the bare seal: %v, want [%v]", got, want)
	}
	sealDone()
	pushProfile(base, name+"#de", pass, seedDir(t, 2))
	if got := headManifestOf(t, base, name+"#de", pass).SignIns; len(got) != 0 {
		t.Errorf("a scoped push added %v to an empty list", got)
	}
	// A #de head that already holds a list (written by hand: no seal writes one): the next scoped push keeps it.
	held := []signinSample{{Unit: "unit-other", At: 1700000000, Ms: 30000}}
	key, mb, ok := resolveKey(base, name+"#de", pass)
	if !ok {
		t.Fatal("no #de head")
	}
	var m chunkManifest
	if err := json.Unmarshal(unseal(key, mb)[len(cdcMagic):], &m); err != nil {
		t.Fatal(err)
	}
	m.SignIns = held
	body, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	mh := postBlob(base, seal(key, append(append([]byte{}, cdcMagic...), body...)))
	if v, ok := openVaultHead(base, name+"#de", pass); ok {
		v.Manifest = mh
		signVault(v, key)
		putHead(base, name+"#de", pass, postBlob(base, serializeVault(v)))
	} else {
		putRef(base, profileRefV2(name+"#de", pass), mh)
	}
	if got := headManifestOf(t, base, name+"#de", pass).SignIns; len(got) != 1 || got[0] != held[0] {
		t.Fatalf("the plant did not take: %v", got)
	}
	sealDone()
	pushProfile(base, name+"#de", pass, seedDir(t, 3))
	if got := headManifestOf(t, base, name+"#de", pass).SignIns; len(got) != 1 || got[0] != held[0] {
		t.Errorf("a scoped push dropped or changed its head's list: %v, want %v", got, held)
	}
	if got := headManifestOf(t, base, name, pass).SignIns; len(got) != 1 || got[0] != want {
		t.Errorf("the bare head after the scoped pushes: %v, want [%v]", got, want)
	}
}

// E7: the summary's est line becomes the three keys; a malformed one is skipped, never the whole file. The vault
// restore writes it from the restored manifest, only for this unit and not under NOWHERE_UNIT_SRC.
func TestSigninEstSummary(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 phase=in ms=50000\nv=1 est lo=20000 hi=40000 n=3\nv=1 phase=home ms=31000\n"))
	for k, v := range map[string]string{"signin_est_lo_ms": "20000", "signin_est_hi_ms": "40000", "signin_est_n": "3",
		"signin_home_ms": "31000", "signin_in_ms": "50000"} {
		if got[k] != v {
			t.Errorf("%s = %q, want %q (%v)", k, got[k], v, got)
		}
	}
	for _, bad := range []string{"v=1 est lo=20000 hi=40000", "v=1 est lo=x hi=40000 n=3", "v=1 est lo=20000 hi=40000 n=3 more", "v=1 est"} {
		got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase=in ms=50000\n"+bad+"\n"))
		if got["signin_summary"] != "" || got["signin_in_ms"] != "50000" {
			t.Errorf("%q: the file reads %v, want the other lines kept", bad, got)
		}
		for _, k := range []string{"signin_est_lo_ms", "signin_est_hi_ms", "signin_est_n"} {
			if v, ok := got[k]; ok {
				t.Errorf("%q: %s = %q, want no key", bad, k, v)
			}
		}
	}

	unit := signinEstUnit(t, "unit-est-07")
	m := chunkManifest{SignIns: []signinSample{
		{Unit: unit, At: 1, Ms: 20000}, {Unit: unit, At: 2, Ms: 40000}, {Unit: "other-unit", At: 3, Ms: 900000},
	}}
	write := func(label, phase, src string, m chunkManifest) map[string]string {
		t.Helper()
		signinSummaryCounters(t, 1, 2)
		p := filepath.Join(t.TempDir(), "sum")
		t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
		t.Setenv("NOWHERE_PHASE", phase)
		t.Setenv("NOWHERE_UNIT_SRC", src)
		signinSummaryAppend(m, 100, 0)
		got := signinSummaryStatus(p)
		if got["signin_summary"] != "" {
			t.Errorf("%s: unreadable", label)
		}
		return got
	}
	got = write("the vault", "apps", "", m)
	if got["signin_est_lo_ms"] != "20000" || got["signin_est_hi_ms"] != "40000" || got["signin_est_n"] != "2" {
		t.Errorf("the vault restore: est %q %q %q, want 20000 40000 2", got["signin_est_lo_ms"], got["signin_est_hi_ms"], got["signin_est_n"])
	}
	for label, g := range map[string]map[string]string{
		"#de":              write("#de", "secure", "", m),
		"NOWHERE_UNIT_SRC": write("NOWHERE_UNIT_SRC", "apps", "unit-src", m),
		"no samples":       write("no samples", "apps", "", chunkManifest{SignIns: m.SignIns[2:]}),
	} {
		if v, ok := g["signin_est_n"]; ok {
			t.Errorf("%s: signin_est_n = %q, want no est line", label, v)
		}
	}
}

// E8: SIGNIN-HOME writes signin-home.last only for a recorded Unlock; a Create, a bad kind or a failed summary write
// writes none. ROAM-IN removes it before its restore starts.
func TestSigninEstHomeRecord(t *testing.T) {
	dest, sum := signinHomeSetup(t, "estprof08", "51")
	last := filepath.Join(loginStateDir(), signinHomeLastFile)
	for label, req := range map[string]string{
		"no kind":   "51\n9000\n3000\n2000\n",
		"kind 2":    "51\n9000\n3000\n2000\n2\n",
		"kind 01":   "51\n9000\n3000\n2000\n01\n",
		"empty":     "51\n9000\n3000\n2000\n\n",
		"no ending": "51\n9000\n3000\n2000\n0",
	} {
		if got := signinHomeVerb(t, dest, req); got != "ERR-ARGS" {
			t.Errorf("%s: %q, want ERR-ARGS", label, got)
		}
		if dsExists(last) || dsExists(sum) {
			t.Errorf("%s: a file was written", label)
		}
	}
	if got := signinHomeVerb(t, dest, "51\n9000\n3000\n2000\n1\n"); got != "OK" {
		t.Fatalf("a Create: %q, want OK", got)
	}
	if dsExists(last) {
		t.Error("a Create wrote signin-home.last")
	}
	if b, err := os.ReadFile(sum); err != nil || !strings.Contains(string(b), "v=1 phase=home ms=9000\n") {
		t.Errorf("a Create's summary reads %q (%v), want its home line", b, err)
	}
	if got := signinHomeVerb(t, dest, "51\n8000\n3000\n2000\n0\n"); got != "OK" {
		t.Fatalf("an Unlock: %q, want OK", got)
	}
	b, err := os.ReadFile(last)
	// NWP-20270106-06: the long shape; only create and switch are measured here (no `in` op, no grant op ran).
	if err != nil || !regexp.MustCompile(`^51 [0-9]{10} 8000 [0-9.]+ 3000,2000,-,-,-,-,-,-,-\n$`).Match(b) {
		t.Fatalf("signin-home.last reads %q (%v), want \"51 <unix seconds> 8000 <ver> 3000,2000,-,-,-,-,-,-,-\"", b, err)
	}
	if fi, err := os.Stat(last); err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("signin-home.last's mode: %v %v", fi, err)
	}
	if ents, _ := os.ReadDir(loginStateDir()); len(ents) != 2 {
		t.Errorf("the state dir holds %d entries, want the summary and signin-home.last (no temp left)", len(ents))
	}
	signinHomeForget(loginStateDir())
	if dsExists(last) {
		t.Error("signinHomeForget left the file")
	}

	// The summary append fails (its path is a directory): ERR-STATE and no sample.
	dest2, sum2 := signinHomeSetup(t, "estprof08b", "52")
	if err := os.Mkdir(sum2, 0o700); err != nil {
		t.Fatal(err)
	}
	if got := signinHomeVerb(t, dest2, "52\n9000\n3000\n2000\n0\n"); got != "ERR-STATE" {
		t.Errorf("a failed summary write: %q, want ERR-STATE", got)
	}
	if dsExists(filepath.Join(loginStateDir(), signinHomeLastFile)) {
		t.Error("a failed summary write wrote signin-home.last")
	}

	// ROAM-IN forgets it before the restore starts.
	src, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	re := `func handleRoamIn\(conn[^\n]*\n(?:[^\n]*\n){0,4}?\tsigninHomeForget\(dest\)\n(?:[^\n]*\n)*?[^\n]*triggerRoamWorkerKind\(dest, "in"`
	if !regexp.MustCompile(re).Match(src) {
		t.Error("main.go: handleRoamIn does not remove signin-home.last before its restore")
	}
	if n := strings.Count(string(src), "signinHomeForget("); n != 1 {
		t.Errorf("main.go calls signinHomeForget %d times, want once", n)
	}
}

// signinEstEnv sets the `in` op's restore env for one vault restore: a fresh state dir, an absolute summary path, the
// apps phase (scope word vault) and no source unit. It returns the state dir.
func signinEstEnv(t *testing.T) string {
	t.Helper()
	st := t.TempDir()
	t.Setenv("NOWHERE_STATE", st)
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", filepath.Join(st, "signin-summary.61"))
	t.Setenv("NOWHERE_PHASE", "apps")
	t.Setenv("NOWHERE_UNIT_SRC", "")
	return st
}

// E9 (NWP-20270103-09): signinEstStage writes the range for a vault restore under the `in` op's env, and nothing for
// another scope word, another phone's head, no summary path, or no samples for this unit.
func TestSigninEstStage(t *testing.T) {
	unit := signinEstUnit(t, "unit-est-09")
	m := chunkManifest{SignIns: []signinSample{
		{Unit: unit, At: 1, Ms: 20000}, {Unit: unit, At: 2, Ms: 40000}, {Unit: "other-unit", At: 3, Ms: 900000},
	}}
	st := signinEstEnv(t)
	signinEstStage(m)
	p := filepath.Join(st, signinEstFile)
	b, err := os.ReadFile(p)
	if err != nil || string(b) != "20000 40000\n" {
		t.Fatalf("a vault restore: signin-est reads %q (%v), want \"20000 40000\\n\"", b, err)
	}
	if fi, err := os.Stat(p); err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("signin-est's mode: %v %v", fi, err)
	}
	if ents, _ := os.ReadDir(st); len(ents) != 1 {
		t.Errorf("the state dir holds %d entries, want signin-est alone (no temp left)", len(ents))
	}

	for label, set := range map[string]func(){
		"#de":             func() { t.Setenv("NOWHERE_PHASE", "secure") },
		"#media":          func() { t.Setenv("NOWHERE_PHASE", "media") },
		"no phase":        func() { t.Setenv("NOWHERE_PHASE", "") },
		"a source unit":   func() { t.Setenv("NOWHERE_UNIT_SRC", "unit-src") },
		"no summary":      func() { t.Setenv("NOWHERE_SIGNIN_SUMMARY", "") },
		"a relative path": func() { t.Setenv("NOWHERE_SIGNIN_SUMMARY", "signin-summary.61") },
	} {
		st := signinEstEnv(t)
		set()
		signinEstStage(m)
		if ents, _ := os.ReadDir(st); len(ents) != 0 {
			t.Errorf("%s: the state dir holds %d entries, want none", label, len(ents))
		}
	}
	st = signinEstEnv(t)
	signinEstStage(chunkManifest{SignIns: m.SignIns[2:]})
	if ents, _ := os.ReadDir(st); len(ents) != 0 {
		t.Errorf("no samples for this unit: the state dir holds %d entries, want none", len(ents))
	}
}

// E10 (NWP-20270103-09): signinEstRelay sends one SIGNINEST line across many calls, and nothing for an absent,
// malformed or empty-range file. signinEstForget removes the file; a missing one is not an error.
func TestSigninEstRelay(t *testing.T) {
	dest := t.TempDir()
	p := filepath.Join(dest, signinEstFile)
	var out strings.Builder
	sent := false
	signinEstRelay(dest, &sent, &out)
	if sent || out.Len() != 0 {
		t.Fatalf("an absent file: sent=%v %q, want nothing", sent, out.String())
	}
	if err := os.WriteFile(p, []byte("20000 40000\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	for k := 0; k < 5; k++ {
		signinEstRelay(dest, &sent, &out)
	}
	if !sent || out.String() != "SIGNINEST 20000 40000\n" {
		t.Errorf("five calls: sent=%v %q, want one \"SIGNINEST 20000 40000\\n\"", sent, out.String())
	}
	for label, body := range map[string]string{
		"lo zero":         "0 40000\n",
		"hi equals lo":    "20000 20000\n",
		"hi below lo":     "40000 20000\n",
		"no newline":      "20000 40000",
		"trailing bytes":  "20000 40000\nx",
		"a third field":   "20000 40000 3\n",
		"13 digits":       "1000000000000 2000000000000\n",
		"not a number":    "x 40000\n",
		"a negative":      "-1 40000\n",
		"empty":           "",
		"oversized":       "20000 40000\n" + strings.Repeat(" ", 60),
		"a leading space": " 20000 40000\n",
	} {
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		var o strings.Builder
		s := false
		signinEstRelay(dest, &s, &o)
		if s || o.Len() != 0 {
			t.Errorf("%s: sent=%v %q, want nothing", label, s, o.String())
		}
	}
	// The read itself stops at 64 bytes (requirement 2): no file the relay meets makes it read more.
	es, err := os.ReadFile("signin_estimate.go")
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(string(es), "io.LimitReader("); n != 1 || !strings.Contains(string(es), "io.ReadAll(io.LimitReader(f, 64))") {
		t.Errorf("signinEstRelay does not read through one io.LimitReader(f, 64) (%d LimitReader calls)", n)
	}
	signinEstForget(dest)
	if dsExists(p) {
		t.Error("signinEstForget left the file")
	}
	signinEstForget(dest) // a missing file is not an error
}

// E11 (NWP-20270103-09): the wiring. handleRoamIn removes signin-est before its worker runs and defers its removal, its
// progress callback relays the range before the PROGRESS line, and the restore verb stages it before any chunk.
func TestSigninEstWiring(t *testing.T) {
	b, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	src := string(b)
	i := strings.Index(src, "\nfunc handleRoamIn(conn ")
	if i < 0 {
		t.Fatal("main.go: no handleRoamIn")
	}
	body := src[i:]
	body = body[:strings.Index(body, "\n}\n")+3]
	trig := strings.Index(body, `triggerRoamWorkerKind(dest, "in"`)
	if trig < 0 {
		t.Fatal("handleRoamIn: no triggerRoamWorkerKind call")
	}
	if k := strings.Index(body, "\n\tsigninEstForget(dest)\n"); k < 0 || k > trig {
		t.Error("handleRoamIn does not remove signin-est before its worker runs")
	}
	if k := strings.Index(body, "\n\tdefer signinEstForget(dest)\n"); k < 0 || k > trig {
		t.Error("handleRoamIn does not defer the removal of signin-est")
	}
	if !regexp.MustCompile(`\n\t\tsigninEstRelay\(dest, &estSent, conn\)[^\n]*\n\t\tfmt\.Fprintf\(conn, "PROGRESS %s\\n", p\)\n`).MatchString(body) {
		t.Error("handleRoamIn's progress callback does not relay the range right before its PROGRESS line")
	}
	if n := strings.Count(src, "signinEstForget("); n != 2 {
		t.Errorf("main.go calls signinEstForget %d times, want twice (handleRoamIn's start and its defer)", n)
	}
	if n := strings.Count(src, "signinEstStage("); n != 1 {
		t.Fatalf("main.go calls signinEstStage %d times, want once", n)
	}
	st := strings.Index(src, "\tsigninEstStage(m)")
	conv := strings.Index(src, "\tconvergeNoteHead(restoredHead, m)")
	rest := strings.Index(src, "skipped = restoreSkippingParked(base, key, profile, mediaRestorePlan(")
	if conv < 0 || rest < 0 || st < conv || st > rest {
		t.Errorf("the restore verb does not stage the range after convergeNoteHead and before restoreSkippingParked (%d %d %d)", conv, st, rest)
	}
}

// signinHistPh is a whole, valid Ph; signinHistText is the hist line's text for it.
const signinHistPh = "3000,2000,50000,11000,45000,29000,12000,22000,123"
const signinHistText = " create=3000 switch=2000 in=50000 in_vault=11000 in_lanes=45000 in_tail=29000 reown=12000 grant=22000 fetched=123"

// H1 (NWP-20270106-06): an Unlock's signin-home.last holds the release and the nine phase values, in signinHistPhases'
// order; a Create writes no file; no grant-timing file gives `-`; an unreadable summary gives the short shape and OK.
func TestSigninEstHistRecord(t *testing.T) {
	scope := func(word, fetched string) string {
		return "v=1 scope=" + word + " ms=1 chunks=9 cached=1 fetched=" + fetched + " heal_ms=0 store_reads=1 cap_calls=1 fetched_bytes=1" +
			" wait_ms=1 write_ms=1 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"
	}
	base := scope("vault", "100") + scope("de", "23") + "v=1 phase=in ms=50000\nv=1 phase=in_vault ms=11000\n" +
		"v=1 phase=in_lanes ms=45000\nv=1 phase=in_tail ms=29000\nv=1 phase=reown ms=5000\nv=1 phase=reown ms=7000\n"
	grant := "v=1 bundles=1 keystore_ms=2 perms_ms=3 total_ms=22000\n"
	ver := regexp.QuoteMeta(runningOtaVersion())
	for label, c := range map[string]struct{ summary, grant, kind, want string }{
		"an Unlock":             {base, grant, "0", " " + ver + " " + signinHistPh},
		"no grant-timing":       {base, "", "0", " " + ver + " 3000,2000,50000,11000,45000,29000,12000,-,123"},
		"no #de restore":        {scope("vault", "100"), grant, "0", " " + ver + " 3000,2000,-,-,-,-,-,22000,-"},
		"an unreadable summary": {base + "garbage\n", grant, "0", ""},
		"an unreadable grant":   {base, "garbage\n", "0", ""},
		"a Create":              {base, grant, "1", "none"},
	} {
		dest, sum := signinHomeSetup(t, "histprof01", "71")
		if err := os.WriteFile(sum, []byte(c.summary), 0o600); err != nil {
			t.Fatal(err)
		}
		if c.grant != "" {
			if err := os.WriteFile(filepath.Join(loginStateDir(), grantTimingFile), []byte(c.grant), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		if got := signinHomeVerb(t, dest, "71\n90000\n3000\n2000\n"+c.kind+"\n"); got != "OK" {
			t.Errorf("%s: %q, want OK", label, got)
		}
		b, err := os.ReadFile(filepath.Join(loginStateDir(), signinHomeLastFile))
		if c.want == "none" {
			if err == nil {
				t.Errorf("%s wrote signin-home.last: %q", label, b)
			}
			continue
		}
		if err != nil || !regexp.MustCompile(`^71 [0-9]{10} 90000`+c.want+`\n$`).Match(b) {
			t.Errorf("%s: signin-home.last reads %q (%v), want the tail %q", label, b, err, c.want)
		}
	}
	// The helper alone: a value over 12 digits, and a fetched sum over 12 digits, are not measured.
	if got := signinHistPhasesOf(map[string]string{"signin_reown_ms": "2999999999997", "signin_in_ms": "5",
		"signin_vault_fetched": "999999999999", "signin_de_fetched": "1"}, nil); got != "-,-,5,-,-,-,-,-,-" {
		t.Errorf("over 12 digits: %q", got)
	}
}

// H2 (NWP-20270106-06): the seal's sample carries Ver and Ph from the long shape only. A file over 256 bytes gives no
// sample; a bad Ver or Ph loses both fields and nothing else; the marker rule holds for the long shape too.
func TestSigninEstHistSeal(t *testing.T) {
	unit := signinEstUnit(t, "unit-hist-02")
	dir := t.TempDir()
	t.Setenv("NOWHERE_STATE", dir)
	if err := markRoamSession(dir, "histprof02", "pw-histprof02", "72", ""); err != nil {
		t.Fatal(err)
	}
	short := signinSample{Unit: unit, At: 1800000000, Ms: 9000}
	long := short
	long.Ver, long.Ph = "0.5.66", signinHistPh
	head := "72 1800000000 9000"
	pad := func(n int) string { // a long shape of n bytes; its ver token is a run of digits, so no valid Ver
		s := head + "  " + signinHistPh + "\n"
		return head + " " + strings.Repeat("9", n-len(s)) + " " + signinHistPh + "\n"
	}
	for label, c := range map[string]struct {
		body string
		want *signinSample
	}{
		"the long shape":     {head + " 0.5.66 " + signinHistPh + "\n", &long},
		"the short shape":    {head + "\n", &short},
		"256 bytes":          {pad(256), &short},
		"257 bytes":          {pad(257), nil},
		"a two-part ver":     {head + " 0.5 " + signinHistPh + "\n", &short},
		"a ver with a word":  {head + " 0.5.66-x " + signinHistPh + "\n", &short},
		"a ten-value ph":     {head + " 0.5.66 " + signinHistPh + ",1\n", &short},
		"an eight-value ph":  {head + " 0.5.66 1,2,3,4,5,6,7,8\n", &short},
		"a 13-digit value":   {head + " 0.5.66 1000000000000,2,3,4,5,6,7,8,9\n", &short},
		"ver without ph":     {head + " 0.5.66\n", nil},
		"a sixth token":      {head + " 0.5.66 " + signinHistPh + " x\n", nil},
		"another uid's file": {"73 1800000000 9000 0.5.66 " + signinHistPh + "\n", nil},
	} {
		if err := os.WriteFile(filepath.Join(dir, signinHomeLastFile), []byte(c.body), 0o600); err != nil {
			t.Fatal(err)
		}
		got, added := signinsForSeal("histprof02", nil)
		if c.want == nil {
			if added || len(got) != 0 {
				t.Errorf("%s: %v added=%v, want no sample", label, got, added)
			}
		} else if !added || len(got) != 1 || got[0] != *c.want {
			t.Errorf("%s: %v added=%v, want %v", label, got, added, *c.want)
		}
		if got, added := signinsForSeal("histprof02other", nil); added || len(got) != 0 {
			t.Errorf("%s: another profile's seal took %v", label, got)
		}
	}
}

// signinHistOdd is each JSON tail of a manifest sample whose Ver or Ph has a wrong type or shape.
var signinHistOdd = map[string]string{
	"a p array":        `,"v":"1.2.3","p":[1,2]`,
	"a p object":       `,"v":"1.2.3","p":{"a":1}`,
	"a v number":       `,"v":7,"p":"` + signinHistPh + `"`,
	"a null v":         `,"v":null,"p":"` + signinHistPh + `"`,
	"a two-value p":    `,"v":"1.2.3","p":"1,2"`,
	"a v with no p":    `,"v":"1.2.3"`,
	"a p with newline": `,"v":"1.2.3","p":"` + signinHistPh + `\n"`,
}

// H2, the manifest side (NWP-20270106-06): a head whose sample holds a bad v or p reads as a good manifest, the sample
// keeps Unit, At and Ms, and a scoped push and a bare seal both publish it without the two fields.
func TestSigninEstHistPush(t *testing.T) {
	fenceTestEnv(t)
	t.Setenv("NOWHERE_SEAL_FORCE", "1")
	signinEstUnit(t, "unit-hist-06")
	t.Setenv("NOWHERE_STATE", t.TempDir()) // no session marker: a seal adds no sample
	name, pass := "histprof06", "pw-histprof06"
	base := newHookStore(t, nil)
	createVault(base, name, pass)
	good := signinSample{Unit: "ua", At: 200, Ms: 40000, Ver: "0.5.66", Ph: signinHistPh}
	clean := signinSample{Unit: "ua", At: 100, Ms: 20000}
	goodJSON, err := json.Marshal(good)
	if err != nil {
		t.Fatal(err)
	}
	seed := 2
	for _, p := range []string{name, name + "#de"} {
		sealDone()
		pushProfile(base, p, pass, seedDir(t, seed))
		for label, tail := range signinHistOdd {
			key, mb, ok := resolveKey(base, p, pass)
			if !ok {
				t.Fatalf("%s: no head", p)
			}
			var m map[string]json.RawMessage
			if err := json.Unmarshal(unseal(key, mb)[len(cdcMagic):], &m); err != nil {
				t.Fatal(err)
			}
			m["signins"] = json.RawMessage(`[{"u":"ua","t":100,"ms":20000` + tail + `},` + string(goodJSON) + `]`)
			body, err := json.Marshal(m)
			if err != nil {
				t.Fatal(err)
			}
			mh := postBlob(base, seal(key, append(append([]byte{}, cdcMagic...), body...)))
			if v, ok := openVaultHead(base, p, pass); ok {
				v.Manifest = mh
				signVault(v, key)
				putHead(base, p, pass, postBlob(base, serializeVault(v)))
			} else {
				putRef(base, profileRefV2(p, pass), mh)
			}
			got, how := classifyManifestLoad(base, key, mh)
			if how != mlOK || len(got.SignIns) != 2 || got.SignIns[0] != clean || got.SignIns[1] != good {
				t.Errorf("%s, %s: the head reads %v (%v), want [%v %v]", p, label, got.SignIns, how, clean, good)
			}
			seed++
			sealDone()
			pushProfile(base, p, pass, seedDir(t, seed))
			_, mb, ok = resolveKey(base, p, pass)
			if !ok {
				t.Fatalf("%s, %s: no head after the push", p, label)
			}
			var out struct {
				SignIns json.RawMessage `json:"signins"`
			}
			if err := json.Unmarshal(unseal(key, mb)[len(cdcMagic):], &out); err != nil {
				t.Fatal(err)
			}
			if want := `[{"u":"ua","t":100,"ms":20000},` + string(goodJSON) + `]`; string(out.SignIns) != want {
				t.Errorf("%s, %s: the push published %s, want %s", p, label, out.SignIns, want)
			}
		}
	}
	// A bad Unit, At or Ms is still an error, as before the two fields.
	var s signinSample
	if err := json.Unmarshal([]byte(`{"u":"ua","t":"x","ms":1}`), &s); err == nil {
		t.Error("a sample whose t is a string decoded")
	}
}

// H3 (NWP-20270106-06): a manifest an older release wrote (no v, no p) reads, gives the same range and republishes
// byte for byte.
func TestSigninEstHistOldManifest(t *testing.T) {
	old := `[{"u":"ua","t":100,"ms":20000},{"u":"ub","t":150,"ms":70000},{"u":"ua","t":200,"ms":40000}]`
	var ss []signinSample
	if err := json.Unmarshal([]byte(old), &ss); err != nil {
		t.Fatal(err)
	}
	if lo, hi, n := signinRange(ss, "ua"); lo != 20000 || hi != 40000 || n != 2 {
		t.Errorf("the range: %d %d %d, want 20000 40000 2", lo, hi, n)
	}
	with := append([]signinSample(nil), ss...)
	for i := range with {
		with[i].Ver, with[i].Ph = "0.5.66", signinHistPh
	}
	if lo, hi, n := signinRange(with, "ua"); lo != 20000 || hi != 40000 || n != 2 {
		t.Errorf("the range with the two fields: %d %d %d, want the same", lo, hi, n)
	}
	if b, err := json.Marshal(signinsToPublish(ss, nil)); err != nil || string(b) != old {
		t.Errorf("republished as %s (%v), want %s", b, err, old)
	}
}

// H4 (NWP-20270106-06): the vault restore writes one hist line per sample of this phone that holds both fields, newest
// first, at most five, under the est line's two conditions. Nothing unjudged is printed.
func TestSigninEstHistSummary(t *testing.T) {
	unit := signinEstUnit(t, "unit-hist-04")
	write := func(phase, src string, ss []signinSample) (string, map[string]string) {
		t.Helper()
		signinSummaryCounters(t, 1, 2)
		p := filepath.Join(t.TempDir(), "sum")
		t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
		t.Setenv("NOWHERE_PHASE", phase)
		t.Setenv("NOWHERE_UNIT_SRC", src)
		signinSummaryAppend(chunkManifest{SignIns: ss}, 100, 0)
		b, err := os.ReadFile(p)
		if err != nil {
			t.Fatal(err)
		}
		st := signinSummaryStatus(p)
		if st["signin_summary"] != "" {
			t.Errorf("the file is unreadable: %q", b)
		}
		return string(b), st
	}
	var ss []signinSample
	for k := 1; k <= 6; k++ {
		ss = append(ss, signinSample{Unit: unit, At: int64(1700000000 + k), Ms: int64(90000 + k), Ver: "0.5." + string(rune('0'+k)), Ph: signinHistPh})
	}
	ss = append(ss, signinSample{Unit: "other-unit", At: 1700000009, Ms: 77777, Ver: "0.5.9", Ph: signinHistPh},
		signinSample{Unit: "other-unit", At: 1600000000, Ms: 77778, Ver: "0.5.8", Ph: signinHistPh})
	want := ""
	for i := 0; i < 5; i++ {
		d := string(rune('6' - i))
		want += "v=1 hist i=" + string(rune('0'+i)) + " ver=0.5." + d + " home=9000" + d + signinHistText + "\n"
	}
	body, _ := write("apps", "", ss)
	if k := strings.Index(body, "v=1 hist"); k < 0 || body[k:] != want {
		t.Errorf("the summary reads\n%swant its hist lines\n%s", body, want)
	}
	for _, no := range []string{unit, "other-unit", "17000000", "16000000", "7777"} {
		if strings.Contains(body, no) {
			t.Errorf("the summary holds %q:\n%s", no, body)
		}
	}
	for label, s := range map[string]signinSample{
		"no fields":     {Unit: unit, At: 9, Ms: 5000},
		"a newline":     {Unit: unit, At: 9, Ms: 5000, Ver: "0.5.6", Ph: signinHistPh + "\n"},
		"a tenth value": {Unit: unit, At: 9, Ms: 5000, Ver: "0.5.6", Ph: signinHistPh + ",1"},
		"a bad ver":     {Unit: unit, At: 9, Ms: 5000, Ver: "0.5.6\nx", Ph: signinHistPh},
	} {
		if body, st := write("apps", "", []signinSample{s}); strings.Contains(body, "hist") || st["signin_est_n"] != "1" {
			t.Errorf("%s: %q, want the est line and no hist line", label, body)
		}
	}
	for _, c := range [][2]string{{"apps", "unit-src"}, {"secure", ""}, {"media", ""}, {"accounts", ""}} {
		if body, _ := write(c[0], c[1], ss); strings.Contains(body, "hist") {
			t.Errorf("phase %q with source unit %q wrote %q", c[0], c[1], body)
		}
	}
}

// H5 (NWP-20270106-06): each hist line is one signin_hist_<i> key; a line of another shape is skipped and the rest
// reads; a caller cannot set the key, and a gate report has none.
func TestSigninEstHistStatus(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("NOWHERE_STATE", dir)
	text := "ver=0.5.66 home=94200" + signinHistText
	dash := "ver=0.5.65 home=94201 create=- switch=- in=- in_vault=- in_lanes=- in_tail=- reown=- grant=- fetched=-"
	body := "v=1 phase=in ms=50000\n"
	for _, i := range []string{"0", "1", "2", "3"} {
		body += "v=1 hist i=" + i + " " + text + "\n"
	}
	p := signinSummaryPlant(t, dir, signinSummaryPrefix+"75", body+"v=1 hist i=4 "+dash+"\n")
	got := signinSummaryStatus(p)
	if len(got) != 6 || got["signin_in_ms"] != "50000" || got["signin_hist_4"] != dash {
		t.Errorf("the file reads %v", got)
	}
	for _, i := range []string{"0", "1", "2", "3"} {
		if got["signin_hist_"+i] != text {
			t.Errorf("signin_hist_%s = %q, want %q", i, got["signin_hist_"+i], text)
		}
	}
	for _, bad := range []string{
		"v=1 hist i=0 " + strings.TrimSuffix(text, " fetched=123"),
		"v=1 hist i=0 " + text + " more=1",
		"v=1 hist i=5 " + text,
		"v=1 hist i=0 " + strings.Replace(text, "home=94200", "home=-", 1),
		"v=1 hist i=0 ver=0.5",
		"v=1 hist ",
		"v=1 hist",
	} {
		got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase=in ms=50000\n"+bad+"\nv=1 phase=home ms=31000\n"))
		if len(got) != 2 || got["signin_in_ms"] != "50000" || got["signin_home_ms"] != "31000" {
			t.Errorf("%q: the file reads %v, want the other two keys alone", bad, got)
		}
	}
	st := map[string]string{"signin_hist_0": "sent", "other": "x"}
	mergeSigninSummary(st, "75", false)
	if st["signin_hist_0"] != text || st["signin_hist_4"] != dash || st["other"] != "x" {
		t.Errorf("a session report: %v", st)
	}
	st = map[string]string{"signin_hist_0": "sent"}
	mergeSigninSummary(st, "76", false) // no file for this uid
	if v, ok := st["signin_hist_0"]; ok {
		t.Errorf("a caller-sent signin_hist_0 stays: %q", v)
	}
	for _, uid := range []string{"75", ""} {
		st = map[string]string{"signin_hist_0": "sent", "signin_hist_4": "sent", "other": "x"}
		mergeSigninSummary(st, uid, true)
		if len(st) != 1 || st["other"] != "x" {
			t.Errorf("a gate report (uid %q) holds %v, want only other=x", uid, st)
		}
	}
}
