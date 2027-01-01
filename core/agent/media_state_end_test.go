package main

import (
	"bytes"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

// NWP-20261224-64: the state files of the media service end with their session, and no sign-in meets an earlier
// session's. Every case but M7 and M8 drives the real verb.

const mseText = "mse-secret-tail"

// mseGone are the names a session's end takes, each writer's staged copy included.
var mseGone = []string{
	"media.progress", "media.progress.tmp", "media.heldapps", "media.heldapps.tmp", "media.appprog", "media.appprog.tmp",
	"media.landed", "media.landed.tmp", "media.iostat", ".media.iostat.123", "media-unders",
	"media.holdfirst", "media.holdpending", "media.holdpending.tmp", "media.holdwait", "media.holdopen",
	"media.holdopen.tmp123", ".media.holdfirst.123", ".media.holdopen.123",
}

// mseStay are names it must leave. media.restore-ok is the arriving session's own: its `in` op wrote it.
var mseStay = []string{"media.restore-ok", "blobcache.x", "xmedia.progress", "media.progressx", "media.iostat.bak", "mediad.sweep"}

func msePlant(t *testing.T, dest string) {
	t.Helper()
	for _, n := range append(append([]string{}, mseGone...), mseStay...) {
		if err := os.WriteFile(filepath.Join(dest, n), []byte("LOADING 1 2 1 "+mseText+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(filepath.Join(dest, ".media.iostat.dir"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(dest, "blobcache.x"), filepath.Join(dest, ".media.iostat.link")); err != nil {
		t.Fatal(err)
	}
}

func mseCheck(t *testing.T, dest string, wantGone bool) {
	t.Helper()
	for _, n := range mseGone {
		if there := reapListsExists(filepath.Join(dest, n)); there == wantGone {
			t.Errorf("%s: there=%v, want gone=%v", n, there, wantGone)
		}
	}
	for _, n := range append([]string{".media.iostat.dir", ".media.iostat.link"}, mseStay...) {
		if !reapListsExists(filepath.Join(dest, n)) {
			t.Errorf("%s was removed", n)
		}
	}
}

// mseCheckLog wants the one count line of `when` (or none), and no content or file name in the log.
func mseCheckLog(t *testing.T, logged, when string, want bool) {
	t.Helper()
	line := "[logind] " + when + ": removed 19 media state file(s) of an ended session, 0 failed (NWP-20261224-64)\n"
	if got := strings.Count(logged, line); (got == 1) != want || got > 1 {
		t.Errorf("the count line is there %d time(s), want it=%v, in:\n%s", got, want, logged)
	}
	for _, s := range []string{mseText, "media.progress", "media.heldapps"} {
		if strings.Contains(logged, s) {
			t.Errorf("the log holds %q:\n%s", s, logged)
		}
	}
}

// mseMediadUntilTheOp makes every worker op find a mediad that wrote its files just now, as one that is still alive
// when the op begins does. The op stops it, so what is removed before the op is not enough.
func mseMediadUntilTheOp(t *testing.T, dest string) {
	t.Helper()
	start := workerStart // abFakeInit's cleanup restores the real one
	workerStart = func(svc string) {
		for _, n := range mseGone {
			os.WriteFile(filepath.Join(dest, n), []byte("DAMAGED 1 "+mseText+"\n"), 0o600)
		}
		start(svc)
	}
}

func mseRun(t *testing.T, verb, rest string, setup func(dest string)) (dest, logged string) {
	t.Helper()
	gatePeer(t, 10123)
	f, _, _ := gateOnlyFixture(t, verb, []abPlan{{lane: laneRW, text: "OK"}})
	ropReapReset(t)
	useTempIngest(t)
	useTempUsersDir(t)
	reapSecretsSealInFlight(t, false)
	msePlant(t, f.dest)
	mseMediadUntilTheOp(t, f.dest)
	if setup != nil {
		setup(f.dest)
	}
	stop := memoCapture(t)
	reply, _, answered := gateOnlyDrive(t, f.dest, verb, rest, 10*time.Second)
	waitGateOnly(t)
	logged = stop()
	if !answered || reply != "OK" {
		t.Fatalf("%s answered %q (answered=%v), want OK", verb, reply, answered)
	}
	return f.dest, logged
}

// M1: the clean-up of a removed user takes them, behind the worker op that stops mediad. The usual reap still finds the
// gone user's own marker.
func TestMediaStateEnd_M1_TheCleanUpTakesThem(t *testing.T) {
	dest, logged := mseRun(t, "CLEAN-STORAGE", "11\n", func(dest string) {
		writeMarker(t, dest, "mse-m1\npass\n11\n")
	})
	mseCheck(t, dest, true)
	mseCheckLog(t, logged, "reap", true)
}

// M2: a session that is live, parked or still saving keeps its files.
func TestMediaStateEnd_M2_AnotherSessionKeepsItsFiles(t *testing.T) {
	for _, c := range []struct {
		label string
		setup func(t *testing.T, dest string)
	}{
		{"live", func(t *testing.T, dest string) {
			usersWith(t, "11")
			writeMarker(t, dest, "mse-m2\npass\n11\n")
		}},
		{"parked", func(t *testing.T, dest string) { plantFile(t, dest, ".coldlock") }},
		{"saving", func(t *testing.T, dest string) { reapSecretsSealInFlight(t, true) }},
	} {
		for _, verb := range []string{"CLEAN-STORAGE", "BOOT-SWEEP"} {
			t.Run(c.label+" "+verb, func(t *testing.T) {
				rest := ""
				if verb == "CLEAN-STORAGE" {
					rest = "12\n"
				}
				dest, logged := mseRun(t, verb, rest, func(dest string) { c.setup(t, dest) })
				mseCheck(t, dest, false)
				mseCheckLog(t, logged, "reap", false)
			})
		}
	}
}

// M3: the boot sweep takes them when the user went with an Android restart and nobody asks for its clean-up.
func TestMediaStateEnd_M3_TheBootSweepTakesThem(t *testing.T) {
	dest, logged := mseRun(t, "BOOT-SWEEP", "", nil)
	mseCheck(t, dest, true)
	mseCheckLog(t, logged, "reap", true)
}

// M4: an online sign-in that lands meets none of them, and a stored profile, a wrong passphrase and an unknown name do
// and log the same. Its own media.restore-ok stays. Over a parked session too: a sign-in ends that one.
func TestMediaStateEnd_M4_AnOnlineSignInTakesThem(t *testing.T) {
	for _, c := range []struct {
		label, name, pass string
		parked            bool
	}{
		{"stored", walletFailName, walletFailPass, false},
		{"wrong passphrase", walletFailName, "mse not the passphrase", false},
		{"unknown name", "mse-nobody", "mse not a profile", false},
		{"over a parked session", "mse-nobody", "mse not a profile", true},
	} {
		t.Run(c.label, func(t *testing.T) {
			f := walletFailSetup(t)
			loginWindowState(t)
			resetAbandoned(t, nil)
			rwWorker(t, f.dest, map[string]string{"in": "OK 21"})
			lateWorkDrain(t)
			msePlant(t, f.dest)
			if c.parked {
				plantFile(t, f.dest, ".coldlock")
			}
			var reply string
			logged := captureStderr(t, func() {
				reply = ropReply(t, func(conn net.Conn) { handleRoamIn(conn, f.dest, c.name, c.pass, "21", "", "") })
			})
			if !strings.Contains("\n"+reply, "\nOK 21") {
				t.Fatalf("control failed: the sign-in replied %q, want OK 21", reply)
			}
			mseCheck(t, f.dest, true)
			mseCheckLog(t, logged, "sign-in", true)
		})
	}
}

// M5: a sign-in that does not land takes nothing: a parked or live session goes on.
func TestMediaStateEnd_M5_ARefusedSignInTakesNothing(t *testing.T) {
	f := walletFailSetup(t)
	loginWindowState(t)
	resetAbandoned(t, nil)
	rwWorker(t, f.dest, map[string]string{"in": "BLANK NET"})
	msePlant(t, f.dest)
	var reply string
	logged := captureStderr(t, func() {
		reply = ropReply(t, func(conn net.Conn) { handleRoamIn(conn, f.dest, "mse-net", "mse pass", "21", "", "") })
	})
	if reply != "BLANK NET" {
		t.Fatalf("control failed: the sign-in replied %q, want BLANK NET", reply)
	}
	mseCheck(t, f.dest, false)
	mseCheckLog(t, logged, "sign-in", false)
}

// M6: an offline sign-in, which runs no `in` op, takes them behind its first worker op.
func TestMediaStateEnd_M6_AnOfflineSignInTakesThem(t *testing.T) {
	f := abFakeInit(t, []abPlan{{lane: laneRW, text: "OK"}, {lane: laneRW, text: "OK"}})
	resetAbandoned(t, nil)
	tr := trackGoSafe(t)
	t.Cleanup(func() { tr.wait(t, 5*time.Second) })
	msePlant(t, f.dest)
	start, first := workerStart, true
	workerStart = func(svc string) {
		if first { // btwipe; the later claims op runs beside the new session
			first = false
			os.WriteFile(filepath.Join(f.dest, "media.progress"), []byte("DAMAGED 1 "+mseText+"\n"), 0o600)
		}
		start(svc)
	}
	var reply string
	logged := captureStderr(t, func() {
		reply = ropReply(t, func(conn net.Conn) { handleRoamInOffline(conn, f.dest, "mse-offline", "mse pass", "21") })
	})
	if reply != "OK 21" {
		t.Fatalf("offline sign-in replied %q, want OK 21", reply)
	}
	mseCheck(t, f.dest, true)
	mseCheckLog(t, logged, "sign-in", true)
}

// M7: the order a driven sign-in cannot show. Both take the files BEFORE they write the marker: with the marker there,
// kickMediad may start the session's own mediad, and the removal would take what that one has written. The offline one
// asks init to stop an earlier mediad before its first worker op.
func TestMediaStateEnd_M7_BeforeTheMarker(t *testing.T) {
	b, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	src := string(b)
	order := func(from, to string, calls ...string) {
		t.Helper()
		i := strings.Index(src, from)
		if i < 0 {
			t.Fatalf("%s not found", from)
		}
		body := src[i:]
		if j := strings.Index(body[1:], to); j < 0 {
			t.Fatalf("%s: its end %q not found", from, to)
		} else {
			body = body[:j+1]
		}
		at := -1
		for _, c := range calls {
			re := regexp.MustCompile(`(?m)^\t+(?:if err := )?` + regexp.QuoteMeta(c))
			m := re.FindAllStringIndex(body, -1)
			if len(m) != 1 {
				t.Fatalf("%s holds %q %d time(s), want once", from, c, len(m))
			}
			if m[0][0] < at {
				t.Errorf("%s: %q comes too early, want the order %q", from, c, calls)
			}
			at = m[0][0]
		}
	}
	order("\nfunc handleRoamIn(", "\nfunc ", "signInMediaState(dest)", "markRoamSession(dest")
	order("\nfunc handleRoamInOffline(", "\nfunc ", "stopMediad(dest)", `triggerRoamWorker(dest, "btwipe"`, "signInMediaState(dest)", "markRoamSession(dest")
	order("\nfunc kickMediad(", "\nfunc ", "name, pass, uid := readRoamSession(dest)", `exec.Command("/system/bin/setprop", "ctl.start", "nowhere_mediad")`)
	for _, verb := range []string{"CLEAN-STORAGE", "BOOT-SWEEP", "ROAM-IN", "ROAM-IN-OFFLINE"} {
		if concurrentSafeCmd(verb) {
			t.Errorf("%s no longer runs under sessionMu: a clean-up can meet a new session's files before its marker", verb)
		}
	}
}

// M8: a new media.* state name must be placed: taken here, or in the list below with its reason.
func TestMediaStateEnd_M8_EveryMediaNameIsPlaced(t *testing.T) {
	other := map[string]string{
		"media.restore-ok":      "the arriving session's own, written by its `in` op; the next `in` parks it",
		"media.default":         "a key of nowhere.conf, not a file",
		"media-bg.list":         "reapSessionLists",
		"media-bg.list.tmp":     "reapSessionLists",
		"media-bg.list.handoff": "reapSessionLists",
		"media-delete.":         "reapSessionLists",
		"media-delete.req":      "reapSessionLists",
		"media-delete.res":      "reapSessionLists",
		"media-prefetch":        "not a file",
		"media-restart":         "not a file",
	}
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	lit := regexp.MustCompile(`"(\.?media[.-][a-z.-]+)"`)
	seen := 0
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		for _, l := range bytes.Split(b, []byte("\n")) {
			if bytes.HasPrefix(bytes.TrimSpace(l), []byte("//")) {
				continue
			}
			for _, m := range lit.FindAllSubmatch(l, -1) {
				n := string(m[1])
				seen++
				if _, ok := other[n]; ok == isMediaState(n) {
					t.Errorf("%s: %q must be in exactly one of isMediaState and this test's list", f, n)
				}
			}
		}
	}
	if seen < 15 {
		t.Errorf("found only %d media names: this check reads nothing", seen)
	}
}
