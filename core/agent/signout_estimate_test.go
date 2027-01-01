package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"
)

// NWP-20270107-06: the sign-out's time left (signout_estimate.go). test-signout-estimate.sh runs these and breaks the
// code one part at a time.

// soHash is signout-save's name for a profile, built here from the shape the file is specified to have.
func soHash(name string) string {
	return fmt.Sprintf("%x", sha256.Sum256([]byte("nowhere-signout-save\x00"+name)))
}

func soWrite(t *testing.T, dir, file, body string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, file), []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}

func soRead(t *testing.T, dir, file string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dir, file))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return string(b)
}

// soWaitOp waits until roamd's stand-in was handed op for the n-th time.
func soWaitOp(t *testing.T, ops func() []string, op string, n int) {
	t.Helper()
	deadline := time.Now().Add(20 * time.Second)
	for {
		k := 0
		for _, o := range ops() {
			if o == op {
				k++
			}
		}
		if k >= n {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("roamd was never handed %s #%d: %v", op, n, ops())
		}
		time.Sleep(10 * time.Millisecond)
	}
}

const soApps = "vault=100ms/5KiB,de=10ms/1KiB,apps=stage 900ms+push 300ms/64KiB"

// soSave runs one `out` through triggerRoamWorkerKind in a state dir whose signout-save holds before. While the op
// holds the slot its split is written ("" writes none) with an mtime age from now. It returns signout-save after it.
func soSave(t *testing.T, intent, answer, split string, age time.Duration, before string) string {
	t.Helper()
	rwLaneFree(t)
	resetSealState(t)
	dest := t.TempDir()
	t.Setenv("NOWHERE_STATE", dest)
	if before != "" {
		soWrite(t, dest, "signout-save", before)
	}
	if intent != "" {
		setSealRun(intent)
	}
	gate := make(chan struct{})
	ops := cutoffWorkerGated(t, dest, map[string]string{"out": answer}, nil, map[string]chan struct{}{"out#1": gate}, "")
	got := make(chan string, 1)
	go func() {
		got <- triggerRoamWorkerKind(dest, "out", "soprof01", "pw", "61", "", "", "", intent, nil)
	}()
	soWaitOp(t, ops, "out", 1)
	if split != "" {
		dsSplit(t, dest, split, time.Now().Add(age))
	}
	close(gate)
	if r := <-got; r != answer {
		t.Fatalf("the save answered %q, want %q", r, answer)
	}
	ents, _ := os.ReadDir(dest)
	for _, e := range ents {
		if strings.HasPrefix(e.Name(), ".signout-") {
			t.Errorf("a temp copy was left: %s", e.Name())
		}
	}
	if fi, err := os.Stat(filepath.Join(dest, "signout-save")); err == nil && fi.Mode().Perm() != 0o600 {
		t.Errorf("signout-save's mode is %v, want 0600", fi.Mode())
	}
	return soRead(t, dest, "signout-save")
}

// O1: a whole periodic or manual save stores its hold of the slot.
func TestSignoutEstWholeSaveStores(t *testing.T) {
	for _, c := range []struct{ label, intent, answer, split string }{
		{"periodic", "periodic", "OK", soApps},
		{"manual", "manual", "OK", soApps},
		{"an unknown size", "periodic", "OK", "apps=stage 900ms+push 300ms/?KiB"},
		{"a benign part", "periodic", "OK PARTIAL:sys=pending-placement", soApps},
	} {
		t.Run(c.label, func(t *testing.T) {
			t0 := time.Now()
			got := soSave(t, c.intent, c.answer, c.split, time.Second, "61 "+soHash("soprof01")+" 1700000000 5\n")
			wall := time.Since(t0).Milliseconds()
			m := regexp.MustCompile(`^61 ` + soHash("soprof01") + ` ([0-9]+) ([0-9]+)\n$`).FindStringSubmatch(got)
			if m == nil {
				t.Fatalf("signout-save reads %q", got)
			}
			at, _ := strconv.ParseInt(m[1], 10, 64)
			ms, _ := strconv.ParseInt(m[2], 10, 64)
			if at < t0.Unix() || at > time.Now().Unix() || ms < 1 || ms > wall {
				t.Errorf("signout-save holds second %d and %d ms, want this run's (%d ms at most)", at, ms, wall)
			}
		})
	}
}

// O2: every other `out` leaves the file as it was.
func TestSignoutEstOtherSavesLeaveIt(t *testing.T) {
	before := "61 " + soHash("soprof01") + " 1700000000 96000\n"
	for _, c := range []struct {
		label, intent, answer, split string
		age                          time.Duration
	}{
		{"skipped apps", "periodic", "OK", "vault=100ms/5KiB,apps=stage 900ms+push 0ms/0KiB", time.Second},
		{"refused apps", "periodic", "OK PARTIAL:apps=refused", soApps, time.Second},
		{"a failed push", "periodic", "ERR-PUSH", soApps, time.Second},
		{"a stopped save", "manual", "SKIP-STOPPED", soApps, time.Second},
		{"no apps entry", "periodic", "OK", "vault=100ms/5KiB", time.Second},
		{"no split", "periodic", "OK", "", 0},
		{"an older split", "periodic", "OK", soApps, -time.Hour},
		{"a promote", "promote", "OK", soApps, time.Second},
		{"the sign-out's own", "", "OK", soApps, time.Second},
	} {
		t.Run(c.label, func(t *testing.T) {
			if got := soSave(t, c.intent, c.answer, c.split, c.age, before); got != before {
				t.Errorf("signout-save reads %q, want it left as %q", got, before)
			}
		})
	}
}

// O3: a hold of 1000 s counts, one millisecond more does not.
func TestSignoutEstBound(t *testing.T) {
	dest := t.TempDir()
	t0 := time.Now().Round(0)
	dsSplit(t, dest, soApps, t0.Add(time.Second))
	for ms, want := range map[int64]bool{1: true, 1_000_000: true, 1_000_001: false} {
		if got := signoutSaveWhole(dest, "out", "periodic", "OK", t0, time.Duration(ms)*time.Millisecond); got != want {
			t.Errorf("a hold of %d ms: %v, want %v", ms, got, want)
		}
	}
	if signoutSaveWhole(dest, "sweepmedia", "periodic", "OK", t0, time.Second) {
		t.Error("an op that is not `out` counted")
	}
}

// O4: only a whole line of the one shape is read.
func TestSignoutEstFileShape(t *testing.T) {
	h := soHash("soprof04")
	good := "61 " + h + " 1700000000 96000\n"
	for body, want := range map[string]string{
		good:                                    "session",
		good[:len(good)-1]:                      "none",
		good + "\n":                             "none",
		good + good:                             "none",
		" " + good:                              "none",
		strings.ToUpper(good):                   "none",
		"61 " + h + " 1700000000 0\n":           "none",
		"61 " + h + " 1700000000 1000001\n":     "none",
		"61 " + h + " 1700000000 -5\n":          "none",
		"61 " + h[:63] + " 1700000000 96000\n":  "none",
		good + strings.Repeat("x", 4096) + "\n": "none",
	} {
		dir := t.TempDir()
		soWrite(t, dir, "signout-save", body)
		if _, from := signoutEstPick(dir, "61"); from != want {
			t.Errorf("signout-save %.120q reads as %s, want %s", body, from, want)
		}
	}
}

// soPlant writes list into the SignOuts of scope's sealed head by hand.
func soPlant(t *testing.T, base, scope, pass string, list []signoutSample) {
	t.Helper()
	key, mb, ok := resolveKey(base, scope, pass)
	if !ok {
		t.Fatalf("no %s head", scope)
	}
	var m chunkManifest
	if err := json.Unmarshal(unseal(key, mb)[len(cdcMagic):], &m); err != nil {
		t.Fatal(err)
	}
	m.SignOuts = list
	body, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	mh := postBlob(base, seal(key, append(append([]byte{}, cdcMagic...), body...)))
	if v, ok := openVaultHead(base, scope, pass); ok {
		v.Manifest = mh
		signVault(v, key)
		putHead(base, scope, pass, postBlob(base, serializeVault(v)))
	} else {
		putRef(base, profileRefV2(scope, pass), mh)
	}
}

func soList(t *testing.T, label string, got, want []signoutSample) {
	t.Helper()
	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Errorf("%s: %v, want %v", label, got, want)
	}
}

// O5, through pushProfile, with no session marker, as in a sign-out's own save.
func TestSignoutEstSealPush(t *testing.T) {
	fenceTestEnv(t)
	t.Setenv("NOWHERE_SEAL_FORCE", "1")
	unit := signinEstUnit(t, "unit-so-05")
	dir := t.TempDir()
	t.Setenv("NOWHERE_STATE", dir)
	name, pass := "soprof05", "pw-soprof05"
	base := newHookStore(t, nil)
	createVault(base, name, pass)
	n := 1
	push := func(scope string) []signoutSample {
		t.Helper()
		n++
		sealDone()
		pushProfile(base, scope, pass, seedDir(t, n))
		return headManifestOf(t, base, scope, pass).SignOuts
	}
	save := func(profile string, at, ms int64) {
		t.Helper()
		soWrite(t, dir, "signout-save", fmt.Sprintf("61 %s %d %d\n", soHash(profile), at, ms))
	}

	save("soprof05-other", 1800000000, 70000)
	soList(t, "another profile's hash", push(name), nil)

	save(name, 1800000001, 96000)
	own := signoutSample{Unit: unit, At: 1800000001, Ms: 96000}
	soList(t, "the first whole save", push(name), []signoutSample{own})

	other := signoutSample{Unit: "unit-other", At: 1800000500, Ms: 41000}
	soPlant(t, base, name, pass, []signoutSample{own, other, {At: 5, Ms: 9}, {Unit: "zero", At: 5}, {Unit: "long", At: 5, Ms: 1_000_001}})
	save(name, 1800000002, 88000)
	own = signoutSample{Unit: unit, At: 1800000002, Ms: 88000}
	soList(t, "a second save, beside another phone's entry and three bad ones", push(name), []signoutSample{other, own})

	os.Remove(filepath.Join(dir, "signout-save"))
	soList(t, "no save this session", push(name), []signoutSample{other, own})

	save(name, 1800000003, 77000)
	soList(t, "a scoped push onto an empty list", push(name+"#de"), nil)
	held := []signoutSample{{Unit: "unit-held", At: 1700000000, Ms: 30000}}
	soPlant(t, base, name+"#de", pass, held)
	soList(t, "a scoped push keeps its head's list", push(name+"#de"), held)

	var many []signoutSample
	for i := 0; i < 20; i++ {
		many = append(many, signoutSample{Unit: fmt.Sprintf("unit-%02d", i), At: 1800000100 + int64(i), Ms: 1000})
	}
	soPlant(t, base, name, pass, many)
	save(name, 1800009999, 66000)
	got := push(name)
	if len(got) != 20 || got[0] != (signoutSample{Unit: unit, At: 1800009999, Ms: 66000}) || got[19] != many[1] {
		t.Errorf("21 phones: %d kept (%v), want the newest 20, unit-00 dropped", len(got), got)
	}
}

// O5b: phone B's save lands between A's read of the head and A's PUT. A's converge retry publishes B's new time beside
// its own. With no save of its own, A's retry still keeps B's time and A's carried one. The bare head is a vault, or the
// legacy manifest a sign-in leaves when the vault upgrade fails: pushProfile builds its retry apart for each.
func TestSignoutEstRetryKeepsOtherPhones(t *testing.T) {
	for _, c := range []struct{ vault, own bool }{{true, true}, {true, false}, {false, true}, {false, false}} {
		name := fmt.Sprintf("soprof05retry-%v-%v", c.vault, c.own)
		label := fmt.Sprintf("vault head %v, own save %v", c.vault, c.own)
		var seed *cvStore
		if c.vault {
			seed = cvSeed(t, name)
		} else {
			var base string
			base, seed = newCvStore(t, nil)
			seedLegacyProfile(t, base, name, cvPass)
			seed.dk = deriveKey(name, cvPass)
		}
		r := crSetupFrom(t, name, "1", false, seed)
		save := func(p *cvPhone, at, ms int64) (s signoutSample) {
			soWrite(t, p.state, "signout-save", fmt.Sprintf("61 %s %d %d\n", soHash(p.name), at, ms))
			p.do(func() { s = signoutSample{Unit: deviceUnitID(), At: at, Ms: ms} })
			return s
		}
		list := func() []signoutSample { return headManifestOf(t, r.a.base, r.a.name, r.a.pass).SignOuts }

		// B seals over its own newer head, with its first time and a time A left there earlier.
		carried := signoutSample{At: 1800000000, Ms: 55000}
		r.a.do(func() { carried.Unit = deviceUnitID() })
		r.set(r.hb)
		soPlant(t, r.a.base, r.a.name, r.a.pass, []signoutSample{carried})
		r.b.login("")
		wantB := save(r.b, 1800000002, 96000)
		r.b.change("com.b.y", "B2", "")
		if rf, l := r.b.sealIn("r3", ""); rf != "" {
			t.Fatalf("B's vault: %s\n%s", rf, l)
		}
		soList(t, label+": B's head", list(), []signoutSample{wantB, carried})
		r.hb = r.b.headOf("")
		r.set(r.h0)

		wantA := carried
		if c.own {
			wantA = save(r.a, 1800000001, 82000)
		}
		rf, l := r.sealLosing(t, "r2")
		if rf != "" || !strings.Contains(l, "retry scope vault attempts=1 landed") {
			t.Fatalf("%s: A's retry did not land: %q\n%s", label, rf, l)
		}
		soList(t, label+": A's landed retry", list(), []signoutSample{wantB, wantA})
		if _, ok := openVaultHead(r.a.base, r.a.name, r.a.pass); ok != c.vault {
			t.Errorf("%s: the published head is a vault: %v", label, ok)
		}
	}
	// A scoped retry carries the re-read head's list as it is, and adds nothing.
	held := []signoutSample{{Unit: "unit-held", At: 1700000000, Ms: 30000}}
	soList(t, "a scoped retry", convergeRetakeSignouts("#de", chunkManifest{SignOuts: held}, &signoutSample{Unit: "u", At: 1, Ms: 1}), held)
}

// O6: the seal's line holds counts only, and a repeated seal adds nothing.
func TestSignoutEstSealLine(t *testing.T) {
	signinEstUnit(t, "unit-so-06")
	dir := t.TempDir()
	t.Setenv("NOWHERE_STATE", dir)
	soWrite(t, dir, "signout-save", "61 "+soHash("soprof06")+" 1800000000 96000\n")
	one, added := signoutsToPublish(nil, signoutSealSample("soprof06"))
	if l := signoutsLogLine(one, added); l != "signouts: 1 kept, added=1" {
		t.Errorf("the first seal logs %q", l)
	}
	again, added := signoutsToPublish(one, signoutSealSample("soprof06"))
	if l := signoutsLogLine(again, added); l != "signouts: 1 kept, added=0" {
		t.Errorf("a repeated seal logs %q", l)
	}
}

// O7: the vault restore under the `in` op's env hands this phone's value over, and nothing does otherwise.
func TestSignoutEstStage(t *testing.T) {
	unit := signinEstUnit(t, "unit-so-07")
	m := chunkManifest{SignOuts: []signoutSample{{Unit: "other-unit", At: 9, Ms: 900000}, {Unit: unit, At: 2, Ms: 96000}}}
	st := signinEstEnv(t)
	signoutEstStage(m)
	if got := soRead(t, st, "signout-est"); got != "61 96000\n" {
		t.Fatalf("a vault restore: signout-est reads %q, want \"61 96000\\n\"", got)
	}
	if fi, err := os.Stat(filepath.Join(st, "signout-est")); err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("signout-est's mode: %v %v", fi, err)
	}
	if ents, _ := os.ReadDir(st); len(ents) != 1 {
		t.Errorf("the state dir holds %d entries, want signout-est alone", len(ents))
	}
	for label, set := range map[string]func(st string){
		"#de":               func(string) { t.Setenv("NOWHERE_PHASE", "secure") },
		"#media":            func(string) { t.Setenv("NOWHERE_PHASE", "media") },
		"no phase":          func(string) { t.Setenv("NOWHERE_PHASE", "") },
		"a source unit":     func(string) { t.Setenv("NOWHERE_UNIT_SRC", "unit-src") },
		"no summary":        func(string) { t.Setenv("NOWHERE_SIGNIN_SUMMARY", "") },
		"a relative path":   func(string) { t.Setenv("NOWHERE_SIGNIN_SUMMARY", "signin-summary.61") },
		"another file name": func(st string) { t.Setenv("NOWHERE_SIGNIN_SUMMARY", filepath.Join(st, "summary.61")) },
		"no uid":            func(st string) { t.Setenv("NOWHERE_SIGNIN_SUMMARY", filepath.Join(st, "signin-summary.x")) },
	} {
		st := signinEstEnv(t)
		set(st)
		signoutEstStage(m)
		if ents, _ := os.ReadDir(st); len(ents) != 0 {
			t.Errorf("%s: the state dir holds %d entries, want none", label, len(ents))
		}
	}
	for label, l := range map[string][]signoutSample{
		"another phone's value only": m.SignOuts[:1], "a value out of range": {{Unit: unit, At: 1, Ms: 1_000_001}},
	} {
		st = signinEstEnv(t)
		signoutEstStage(chunkManifest{SignOuts: l})
		if ents, _ := os.ReadDir(st); len(ents) != 0 {
			t.Errorf("%s: the state dir holds %d entries, want none", label, len(ents))
		}
	}
	signinEstEnv(t)
	t.Setenv("NOWHERE_STATE", filepath.Join(t.TempDir(), "gone")) // an unwritable state dir is ignored
	signoutEstStage(m)
}

// O8: the restore verb stages the value right after the sign-in's range, before any chunk is fetched.
func TestSignoutEstStageWiring(t *testing.T) {
	src := string(mustRead(t, "main.go"))
	if !regexp.MustCompile(`\n\t\t\tsigninEstStage\(m\)[^\n]*\n\t\t\tsignoutEstStage\(m\)[^\n]*\n`).MatchString(src) {
		t.Error("the restore verb does not call signoutEstStage(m) right after signinEstStage(m)")
	}
	if n := strings.Count(src, "signoutEstStage("); n != 1 {
		t.Errorf("main.go calls signoutEstStage %d times, want once", n)
	}
}

var soFiles = []string{"signout-save", "signout-est", ".signout-save.tmp-123", ".signout-est.tmp-456"}

// O9: ROAM-IN removes both files and their temp copies before its worker runs, and leaves what the restore writes.
func TestSignoutEstRoamInRemoval(t *testing.T) {
	f := walletFailSetup(t)
	loginWindowState(t)
	resetAbandoned(t, nil)
	lateWorkFresh(t)
	lateWorkSeams(t, func() {})
	for _, n := range soFiles {
		soWrite(t, f.dest, n, "x")
	}
	var atStart []string
	done, finished := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(finished)
		for {
			if b, err := os.ReadFile(filepath.Join(f.dest, laneRW.req)); err == nil && strings.Count(string(b), "\n") >= 7 {
				os.Remove(filepath.Join(f.dest, laneRW.req))
				ans := "ERR-UNEXPECTED"
				if strings.HasPrefix(string(b), "in\n") {
					for _, n := range soFiles {
						if _, err := os.Lstat(filepath.Join(f.dest, n)); err == nil {
							atStart = append(atStart, n)
						}
					}
					os.WriteFile(filepath.Join(f.dest, "signout-est"), []byte("21 96000\n"), 0o600)
					ans = "OK 21"
				}
				os.WriteFile(filepath.Join(f.dest, laneRW.res), []byte(ans+"\n"), 0o600)
			}
			select {
			case <-done:
				return
			case <-time.After(20 * time.Millisecond):
			}
		}
	}()
	reply, _ := lateWorkReply(t, func(c net.Conn) {
		handleRoamIn(c, f.dest, walletFailName, walletFailPass, "21", "", "")
	})
	close(done)
	<-finished
	if !strings.Contains("\n"+reply, "\nOK 21") {
		t.Fatalf("control failed: the sign-in replied %q, want OK 21", reply)
	}
	if len(atStart) != 0 {
		t.Errorf("the last session's files were still there when the restore started: %v", atStart)
	}
	if got := soRead(t, f.dest, "signout-est"); got != "21 96000\n" {
		t.Errorf("after ROAM-IN's return signout-est reads %q, want what the restore wrote", got)
	}
}

// O10: a reap with no session live removes the four; one with a session live keeps them.
func TestSignoutEstReapRemoval(t *testing.T) {
	near := []string{"xsignout-save", "signout-savex", ".signout-x.tmp-1"}
	plant := func(dest string) {
		for _, n := range append(append([]string{}, soFiles...), near...) {
			soWrite(t, dest, n, "x")
		}
	}
	dest, _, _ := reapListsDrive(t, "11", plant)
	for _, n := range soFiles {
		if reapListsExists(filepath.Join(dest, n)) {
			t.Errorf("%s is still there after a reap with no session live", n)
		}
	}
	for _, n := range near {
		if !reapListsExists(filepath.Join(dest, n)) {
			t.Errorf("the reap removed %s", n)
		}
	}
	dest, _, _ = reapListsDrive(t, "12", func(dest string) {
		usersWith(t, "11")
		writeMarker(t, dest, "soprof10\npass\n11\n")
		plant(dest)
	})
	for _, n := range soFiles {
		if !reapListsExists(filepath.Join(dest, n)) {
			t.Errorf("a reap with a session live removed %s", n)
		}
	}
}

// soEst returns SEAL-STATUS's three values for a running sign-out, failing on any other reply.
func soEst(t *testing.T, dest string) (low, high, elapsed int64) {
	t.Helper()
	got := composeSealStatus(dest)
	if len(got) != 3 || got[0] != "SEALING " || got[1] != "KIND logoff" {
		t.Fatalf("SEAL-STATUS = %q, want SEALING, KIND logoff and EST", got)
	}
	if _, err := fmt.Sscanf(got[2], "EST %d %d %d", &low, &high, &elapsed); err != nil {
		t.Fatalf("the third line is %q: %v", got[2], err)
	}
	return low, high, elapsed
}

// O11, through handleLogout: the range stands from LOGOUT's OK with the clock at 0 while another op holds the slot, the
// clock runs once the cutoff holds it, a failed sign-out shows none, and a second try starts at 0 again.
func TestSignoutEstLogout(t *testing.T) {
	const uid = "81"
	dest := cutoffSession(t, uid)
	t.Setenv("NOWHERE_STATE", dest)
	logged := captureStderrLive(t)
	soWrite(t, dest, "signout-save", uid+" "+soHash("alice")+" 1800000000 96000\n")
	hold := func() func() {
		laneRW.slot <- struct{}{}
		held := true
		release := func() {
			if held {
				held = false
				<-laneRW.slot
			}
		}
		t.Cleanup(release)
		return release
	}
	queued := func(try string) {
		t.Helper()
		if r := ropReply(t, func(c net.Conn) { handleLogout(c, dest) }); r != "OK" {
			t.Fatalf("%s: LOGOUT replied %q", try, r)
		}
		want := "SEALING |KIND logoff|EST 96000 150000 0"
		if got := strings.Join(composeSealStatus(dest), "|"); got != want {
			t.Errorf("%s: SEAL-STATUS right after LOGOUT = %q, want %q", try, got, want)
		}
		time.Sleep(300 * time.Millisecond) // past the onStop window: the cutoff now waits for the slot
		if got := strings.Join(composeSealStatus(dest), "|"); got != want {
			t.Errorf("%s: SEAL-STATUS while another op holds the slot = %q, want %q", try, got, want)
		}
	}
	cut1, cut2 := make(chan struct{}), make(chan struct{})
	ops := cutoffWorkerGated(t, dest, map[string]string{"cutoff": "OK 3", "sweepmedia": "OK", "out": "ERR-PUSH||OK", "cutoffwake": "WAKE OK 3"},
		nil, map[string]chan struct{}{"cutoff#1": cut1, "cutoff#2": cut2}, "")

	release := hold()
	queued("the first try")
	release()
	soWaitOp(t, ops, "cutoff", 1)
	time.Sleep(20 * time.Millisecond)
	_, _, e1 := soEst(t, dest)
	time.Sleep(100 * time.Millisecond)
	low, high, e2 := soEst(t, dest)
	if low != 96000 || high != 150000 || e1 < 1 || e2 < e1+90 || e2 > 60000 {
		t.Errorf("with the cutoff in the slot: %d %d, elapsed %d then %d, want 96000 150000 and a clock that runs", low, high, e1, e2)
	}
	close(cut1)
	logoffDone(t, uid, 30*time.Second)
	if got := composeSealStatus(dest); len(got) != 1 || !strings.HasPrefix(got[0], "FAILED") {
		t.Fatalf("after the failed sign-out SEAL-STATUS = %q, want FAILED alone", got)
	}

	release = hold()
	queued("the second try")
	release()
	soWaitOp(t, ops, "cutoff", 2)
	close(cut2)
	deadline := time.Now().Add(20 * time.Second)
	for reap := ""; reap != uid; {
		if time.Now().After(deadline) {
			t.Fatalf("the second sign-out never queued its reap: %v", ops())
		}
		time.Sleep(20 * time.Millisecond)
		pendingReapMu.Lock()
		reap = pendingReapUID
		pendingReapMu.Unlock()
	}
	ackReapAction("SWITCH", uid)
	ackReapAction("REAP", uid)
	if got := composeSealStatus(dest); len(got) != 1 || got[0] != "DONE" {
		t.Errorf("after the landed sign-out SEAL-STATUS = %q, want DONE alone", got)
	}

	var lines []string
	for _, l := range strings.Split(logged.String(), "\n") {
		if strings.Contains(l, "time left") {
			lines = append(lines, l)
		}
	}
	want := "[logind] logout user 81: time left from=session"
	if len(lines) != 2 || lines[0] != want || lines[1] != want {
		t.Errorf("login.log's lines are %q, want %q for each try", lines, want)
	}
	if strings.Contains(logged.String(), "96000") {
		t.Error("login.log holds the save's time")
	}
}

// O12: which file the range comes from, and the source login.log names.
func TestSignoutEstSource(t *testing.T) {
	save := func(uid string) string { return uid + " " + soHash("soprof12") + " 1800000000 96000\n" }
	for _, c := range []struct{ label, save, est, from, line string }{
		{"both", save("82"), "82 32000\n", "session", "EST 96000 150000 0"},
		{"signout-save of another uid", save("83"), "82 32000\n", "carried", "EST 32000 50000 0"},
		{"signout-est alone", "", "82 32000\n", "carried", "EST 32000 50000 0"},
		{"both of another uid", save("83"), "83 32000\n", "none", ""},
		{"neither", "", "", "none", ""},
		{"a carried value out of range", "", "82 1000001\n", "none", ""},
	} {
		resetSealState(t)
		dest := t.TempDir()
		if c.save != "" {
			soWrite(t, dest, "signout-save", c.save)
		}
		if c.est != "" {
			soWrite(t, dest, "signout-est", c.est)
		}
		pendingReapMu.Lock()
		sealInFlight, sealRunKind, signoutUID, signoutStart = true, "logoff", "82", time.Time{}
		pendingReapMu.Unlock()
		want := "SEALING |KIND logoff"
		if c.line != "" {
			want += "|" + c.line
		}
		if got := strings.Join(composeSealStatus(dest), "|"); got != want {
			t.Errorf("%s: SEAL-STATUS = %q, want %q", c.label, got, want)
		}
		if got := captureStderr(t, func() { signoutEstBegin(dest, "82", time.Now().Round(0)) }); got != "[logind] logout user 82: time left from="+c.from+"\n" {
			t.Errorf("%s: login.log gets %q, want from=%s and no time", c.label, got, c.from)
		}
	}
}

// O13: no other run and no verdict carries the line, and the clock never reads below 0.
func TestSignoutEstOtherReplies(t *testing.T) {
	resetSealState(t)
	dest := t.TempDir()
	soWrite(t, dest, "signout-save", "84 "+soHash("soprof13")+" 1800000000 96000\n")
	set := func(inFlight bool, kind string, failed bool) {
		pendingReapMu.Lock()
		sealInFlight, sealRunKind, sealFail, signoutUID, signoutStart = inFlight, kind, failed, "84", time.Time{}
		pendingReapMu.Unlock()
	}
	for _, c := range []struct {
		inFlight bool
		kind     string
		failed   bool
		want     string
	}{
		{true, "logoff", false, "SEALING |KIND logoff|EST 96000 150000 0"}, // the control
		{false, "periodic", false, "SEALING |KIND periodic"},
		{true, "manual", false, "SEALING |KIND manual"},
		{false, "promote", false, "SEALING |KIND promote"},
		{true, "", false, "SEALING "},
		{false, "", false, "DONE"},
		{false, "", true, "FAILED"},
	} {
		set(c.inFlight, c.kind, c.failed)
		if got := strings.Join(composeSealStatus(dest), "|"); got != c.want {
			t.Errorf("kind %q, failed %v: SEAL-STATUS = %q, want %q", c.kind, c.failed, got, c.want)
		}
	}
	if got := signoutEstLine(dest, "84", time.Now().Round(0).Add(time.Hour)); got != "EST 96000 150000 0" {
		t.Errorf("a wall clock set back gives %q, want an elapsed of 0", got)
	}
}
