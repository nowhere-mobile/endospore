package main

import (
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// The fixtures use report_gms_exits_test.go's records: ApplicationExitInfo.dump and
// AppExitInfoTracker.dumpHistoryProcessExitInfo in AOSP main (frameworks/base). A handset report is the check on them.

func init() {
	// No older handleReportIssue test may wait on a lane.
	bootExitsWorker = func(dest, name, uid string) string { return "" }
}

const (
	bootExitsTestCar   = "com.example.carkey"
	bootExitsTestClock = "com.example.clock"
	bootExitsTestOther = "com.example.unlisted"
	// The session started 600 s before gmsExitsTestNow, at 00:25:00.
	bootExitsTestHead  = "nowhere-now=1614904500 " + gmsExitsTestNow + "\nnowhere-session=1614903900\n"
	bootExitsTestTitle = "ACTIVITY MANAGER PROCESS EXIT INFO (dumpsys activity exit-info)\n" +
		"Last Timestamp of Persistence Into Persistent Storage: 2021-03-05 00:31:00.000\n"
)

// bootExitsPkg renders one package's section of the dump.
func bootExitsPkg(pkg string, blocks ...string) string {
	return "  package: " + pkg + "\n    Historical Process Exit for uid=1010123\n" + strings.Join(blocks, "")
}

// bootExitsInput wraps sections in what roamd pipes to the agent: two woken apps, exit status 0.
func bootExitsInput(sections ...string) string {
	return bootExitsTestHead + "nowhere-pkg=" + bootExitsTestCar + "\nnowhere-pkg=" + bootExitsTestClock + "\n" +
		bootExitsTestTitle + strings.Join(sections, "") + "\nnowhere-dump-rc=0\n"
}

// bootExitsDevice stands in for packages.list and /proc: carkey is app 10123, clock app 10124, and one process runs per
// uid given.
func bootExitsDevice(t *testing.T, uids ...int) {
	t.Helper()
	oldList, oldProc := bootExitsPackagesList, bootExitsProcRoot
	t.Cleanup(func() { bootExitsPackagesList, bootExitsProcRoot = oldList, oldProc })
	root := t.TempDir()
	bootExitsPackagesList = filepath.Join(root, "packages.list")
	bootExitsProcRoot = filepath.Join(root, "proc")
	list := bootExitsTestCar + " 10123 0 /data/user/0/" + bootExitsTestCar + " default:targetSdkVersion=34 none 0 1 1 @null\n" +
		bootExitsTestClock + " 10124 0 /data/user/0/" + bootExitsTestClock + " default:targetSdkVersion=34 none 0 1 1 @null\n"
	if err := os.WriteFile(bootExitsPackagesList, []byte(list), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(bootExitsProcRoot, "sys"), 0o700); err != nil {
		t.Fatal(err)
	}
	for i, u := range append([]int{0, 1000}, uids...) {
		dir := filepath.Join(bootExitsProcRoot, strconv.Itoa(100+i))
		if err := os.Mkdir(dir, 0o700); err != nil {
			t.Fatal(err)
		}
		n := strconv.Itoa(u)
		if err := os.WriteFile(filepath.Join(dir, "status"), []byte("Name:\tx\nUid:\t"+n+"\t"+n+"\t"+n+"\t"+n+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
}

func bootExitsWant(t *testing.T, in, want string) {
	t.Helper()
	if got := parseBootExits(in, gmsExitsTestUser); got != want+"\n" {
		t.Errorf("reply = %q, want %q", got, want+"\n")
	}
}

const bootExitsNone = "OK apps=2 ended=0 down=0 low_memory=0 crash=0 anr=0 user=0 updated=0 other=0 last_s=-"

func TestBootExitsNothingEnded(t *testing.T) {
	bootExitsDevice(t, 1010124)
	bootExitsWant(t, bootExitsInput(), bootExitsNone)
	// A package named twice is one app, and an empty list is a wake that woke nothing.
	in := strings.Replace(bootExitsInput(), "nowhere-pkg=", "nowhere-pkg="+bootExitsTestClock+"\nnowhere-pkg=", 1)
	bootExitsWant(t, in, bootExitsNone)
	bootExitsWant(t, bootExitsTestHead+bootExitsTestTitle+"\nnowhere-dump-rc=0\n", strings.Replace(bootExitsNone, "apps=2", "apps=0", 1))
}

func TestBootExitsOtherUserDropped(t *testing.T) {
	bootExitsDevice(t, 1010124)
	bootExitsWant(t, bootExitsInput(bootExitsPkg(bootExitsTestCar,
		gmsExitRecord("2021-03-05 00:34:00", "11", bootExitsTestCar, "ANR", "UNKNOWN"),
		gmsExitRecord("2021-03-05 00:34:00", "0", bootExitsTestCar, "ANR", "UNKNOWN"))), bootExitsNone)
}

func TestBootExitsOlderThanSessionDropped(t *testing.T) {
	bootExitsDevice(t, 1010124)
	// 00:25:00 is exactly the session's start: not younger than the session.
	bootExitsWant(t, bootExitsInput(bootExitsPkg(bootExitsTestCar,
		gmsExitRecord("2021-03-05 00:25:00", "10", bootExitsTestCar, "ANR", "UNKNOWN"),
		gmsExitRecord("2021-03-04 23:00:00", "10", bootExitsTestCar, "ANR", "UNKNOWN"))), bootExitsNone)
	bootExitsWant(t, bootExitsInput(bootExitsPkg(bootExitsTestCar,
		gmsExitRecord("2021-03-05 00:25:01", "10", bootExitsTestCar, "ANR", "UNKNOWN"))),
		"OK apps=2 ended=1 down=1 low_memory=0 crash=0 anr=1 user=0 updated=0 other=0 last_s=599")
}

func TestBootExitsAfterTheClockDropped(t *testing.T) {
	bootExitsDevice(t, 1010124)
	bootExitsWant(t, bootExitsInput(bootExitsPkg(bootExitsTestCar,
		gmsExitRecord("2021-03-05 00:35:01", "10", bootExitsTestCar, "ANR", "UNKNOWN"))), bootExitsNone)
	bootExitsWant(t, bootExitsInput(bootExitsPkg(bootExitsTestCar,
		gmsExitRecord("2021-03-05 00:35:00", "10", bootExitsTestCar, "ANR", "UNKNOWN"))),
		"OK apps=2 ended=1 down=1 low_memory=0 crash=0 anr=1 user=0 updated=0 other=0 last_s=0")
}

func TestBootExitsUnlistedPackageDropped(t *testing.T) {
	bootExitsDevice(t, 1010124)
	bootExitsWant(t, bootExitsInput(
		bootExitsPkg(bootExitsTestOther, gmsExitRecord("2021-03-05 00:34:00", "10", bootExitsTestOther, "ANR", "UNKNOWN")),
		// A listed name inside the dump's own text lists nothing.
		"nowhere-pkg="+bootExitsTestOther+"\n"), bootExitsNone)
}

// The package line decides, not the process name: a part process and a process with a name of its own count, and an
// unlisted package's process that carries a listed name does not.
func TestBootExitsPackageLineNotProcessName(t *testing.T) {
	bootExitsDevice(t, 1010124)
	bootExitsWant(t, bootExitsInput(
		bootExitsPkg(bootExitsTestCar,
			gmsExitRecord("2021-03-05 00:34:00", "10", bootExitsTestCar+":remote", "LOW_MEMORY", "UNKNOWN"),
			gmsExitRecord("2021-03-05 00:33:00", "10", "a.name.of.its.own", "LOW_MEMORY", "UNKNOWN")),
		bootExitsPkg(bootExitsTestOther, gmsExitRecord("2021-03-05 00:34:30", "10", bootExitsTestClock, "ANR", "UNKNOWN"))),
		"OK apps=2 ended=1 down=1 low_memory=2 crash=0 anr=0 user=0 updated=0 other=0 last_s=60")
}

func TestBootExitsEachReasonWord(t *testing.T) {
	bootExitsDevice(t, 1010124)
	for reason, want := range map[string]string{
		"LOW_MEMORY":            "low_memory",
		"APP CRASH(EXCEPTION)":  "crash",
		"APP CRASH(NATIVE)":     "crash",
		"ANR":                   "anr",
		"USER REQUESTED":        "user",
		"PACKAGE UPDATED":       "updated",
		"USER STOPPED":          "other",
		"PACKAGE STATE CHANGE":  "other",
		"OTHER KILLS BY SYSTEM": "other",
		"a word of 2031":        "other",
	} {
		got := parseBootExits(bootExitsInput(bootExitsPkg(bootExitsTestCar,
			gmsExitRecord("2021-03-05 00:34:00", "10", bootExitsTestCar, reason, "UNKNOWN"))), gmsExitsTestUser)
		counts := "low_memory=0 crash=0 anr=0 user=0 updated=0 other=0"
		counts = strings.Replace(counts, want+"=0", want+"=1", 1)
		if w := "OK apps=2 ended=1 down=1 " + counts + " last_s=60\n"; got != w {
			t.Errorf("reason %q: reply = %q, want %q", reason, got, w)
		}
	}
}

// Two records of one app are one ended app and two reasons; the newest gives last_s, wherever it stands.
func TestBootExitsTwoRecordsOneApp(t *testing.T) {
	bootExitsDevice(t, 1010124)
	bootExitsWant(t, bootExitsInput(bootExitsPkg(bootExitsTestCar,
		gmsExitRecord("2021-03-05 00:30:00", "10", bootExitsTestCar, "APP CRASH(NATIVE)", "UNKNOWN"),
		gmsExitRecord("2021-03-05 00:34:50", "10", bootExitsTestCar, "LOW_MEMORY", "UNKNOWN"),
		gmsExitRecord("2021-03-05 00:32:00", "10", bootExitsTestCar, "PACKAGE UPDATED", "UNKNOWN"))),
		"OK apps=2 ended=1 down=1 low_memory=1 crash=1 anr=0 user=0 updated=1 other=0 last_s=10")
}

func bootExitsBothEnded() string {
	return bootExitsInput(
		bootExitsPkg(bootExitsTestCar, gmsExitRecord("2021-03-05 00:34:00", "10", bootExitsTestCar, "LOW_MEMORY", "UNKNOWN")),
		bootExitsPkg(bootExitsTestClock, gmsExitRecord("2021-03-05 00:33:00", "10", bootExitsTestClock, "LOW_MEMORY", "UNKNOWN")))
}

func bootExitsBothEndedWant(down string) string {
	return "OK apps=2 ended=2 down=" + down + " low_memory=2 crash=0 anr=0 user=0 updated=0 other=0 last_s=60"
}

func TestBootExitsDownCountsLiveAndDead(t *testing.T) {
	for _, c := range []struct {
		name string
		uids []int
		want string
	}{
		{"both dead, another app runs", []int{1010200}, "2"},
		{"one live", []int{1010123}, "1"},
		{"both live", []int{1010123, 1010124}, "0"},
		{"only another user's copies run", []int{10123, 1110124}, "2"},
	} {
		bootExitsDevice(t, c.uids...)
		t.Log(c.name)
		bootExitsWant(t, bootExitsBothEnded(), bootExitsBothEndedWant(c.want))
	}
	// A package that packages.list no longer holds has no process.
	bootExitsDevice(t, 1010123, 1010124)
	if err := os.WriteFile(bootExitsPackagesList, []byte(bootExitsTestClock+" 10124 0\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	bootExitsWant(t, bootExitsBothEnded(), bootExitsBothEndedWant("1"))
}

func TestBootExitsDownUnknown(t *testing.T) {
	bootExitsDevice(t) // only uids 0 and 1000 are visible: the scan was blind
	bootExitsWant(t, bootExitsBothEnded(), bootExitsBothEndedWant("?"))
	bootExitsDevice(t, 1010200)
	bootExitsProcRoot = filepath.Join(t.TempDir(), "gone")
	bootExitsWant(t, bootExitsBothEnded(), bootExitsBothEndedWant("?"))
	bootExitsDevice(t, 1010200)
	bootExitsPackagesList = filepath.Join(t.TempDir(), "gone")
	bootExitsWant(t, bootExitsBothEnded(), bootExitsBothEndedWant("?"))
	for _, list := range []string{"", bootExitsTestCar + "\n", bootExitsTestCar + " x 0\n"} {
		bootExitsDevice(t, 1010200)
		if err := os.WriteFile(bootExitsPackagesList, []byte(list), 0o600); err != nil {
			t.Fatal(err)
		}
		bootExitsWant(t, bootExitsBothEnded(), bootExitsBothEndedWant("?"))
	}
}

// Every failed read is ERR-DUMP with fixed text, never low counts.
func TestBootExitsFailedDump(t *testing.T) {
	bootExitsDevice(t, 1010124)
	good := bootExitsBothEnded()
	cut := func(old, repl string) string {
		if strings.Count(good, old) == 0 {
			t.Fatalf("the fixture holds no %q", old)
		}
		return strings.ReplaceAll(good, old, repl)
	}
	timeout := "*** SERVICE 'activity' DUMP TIMEOUT (10000ms) EXPIRED ***\n"
	for _, c := range []struct{ name, in, uid, want string }{
		{"no header", cut("ACTIVITY MANAGER PROCESS EXIT INFO", "SOMETHING ELSE"), "10", "no framework header"},
		{"an empty dump", bootExitsTestHead + "nowhere-pkg=" + bootExitsTestCar + "\n\nnowhere-dump-rc=0\n", "10", "no framework header"},
		{"no clock line", cut("nowhere-now=", "now="), "10", "no clock line"},
		{"an impossible clock", cut(gmsExitsTestNow, "2021-13-45 00:35:00"), "10", "no clock line"},
		{"no session line", cut("nowhere-session=1614903900\n", ""), "10", "no session line"},
		{"an unread session marker", cut("nowhere-session=1614903900", "nowhere-session="), "10", "no session line"},
		{"the clock line alone", "nowhere-now=1614904500 " + gmsExitsTestNow, "10", "no session line"},
		{"a session after the clock", cut("nowhere-session=1614903900", "nowhere-session=1614904501"), "10", "the session starts after the clock"},
		{"a failed dumpsys", cut("nowhere-dump-rc=0", "nowhere-dump-rc=20"), "10", "dumpsys exited non-zero"},
		{"no exit status", cut("nowhere-dump-rc=0", ""), "10", "no exit status line"},
		{"nothing after the names", bootExitsTestHead + "nowhere-pkg=a.b", "10", "no exit status line"},
		{"a cut woke list", bootExitsTestHead + "nowhere-pkg=" + bootExitsTestCar + "\n", "10", "no exit status line"},
		{"a cut dump with rc 0", cut("\nnowhere-dump-rc=0", timeout+"\nnowhere-dump-rc=0"), "10", "dumpsys timed out"},
		{"no block parses", cut("timestamp=", "when="), "10", "no exit-info block parsed"},
		{"no package line parses", cut("  package: ", "  pkg: "), "10", "no exit-info block parsed"},
		{"no user", good, "", "bad user id"},
		{"a signed user", good, "+10", "bad user id"},
	} {
		if got := parseBootExits(c.in, c.uid); got != "ERR-DUMP "+c.want {
			t.Errorf("%s: reply = %q, want %q", c.name, got, "ERR-DUMP "+c.want)
		}
	}
	bootExitsWant(t, good, bootExitsBothEndedWant("1")) // the control: the same dump, unbroken
}

func TestBootExitsInputLimit(t *testing.T) {
	bootExitsDevice(t, 1010124)
	good := bootExitsBothEnded()
	pad := func(total int) string {
		return strings.Replace(good, bootExitsTestTitle, bootExitsTestTitle+strings.Repeat("x", total-len(good)-1)+"\n", 1)
	}
	if got := bootExitsReply(strings.NewReader(pad(bootExitsMaxInput)), "10"); got != bootExitsBothEndedWant("1")+"\n" {
		t.Errorf("input at the limit: %q", got)
	}
	if got := bootExitsReply(strings.NewReader(pad(bootExitsMaxInput+1)), "10"); got != "ERR-DUMP the input is too long" {
		t.Errorf("input over the limit: %q", got)
	}
}

func TestBootExitsReplyNamesNoPackage(t *testing.T) {
	bootExitsDevice(t, 1010123)
	got := parseBootExits(bootExitsBothEnded(), "10")
	if strings.Contains(got, "com.") || strings.Contains(got, "example") {
		t.Errorf("the reply names a package: %q", got)
	}
	if !bootExitsReplyRe.MatchString(strings.TrimSuffix(got, "\n")) {
		t.Errorf("the daemon would not take the reply %q", got)
	}
}

func TestBootExitsMerge(t *testing.T) {
	const counts = "apps=9 ended=2 down=? low_memory=1 crash=0 anr=0 user=0 updated=1 other=0 last_s=12"
	for _, c := range []struct{ reply, want string }{
		{"OK " + counts + "\n", counts},
		{"OK " + strings.Replace(counts, "down=?", "down=1", 1), strings.Replace(counts, "down=?", "down=1", 1)},
		{strings.TrimSpace(bootExitsNone), strings.TrimPrefix(bootExitsNone, "OK ")},
		{"", "not-collected-empty"},
		{"ERR-LANE", "not-collected-lane"},
		{workerBusy + " x", "not-collected-lane"},
		{"ERR-TIMEOUT x", "not-collected-timeout"},
		{"ERR-DUMP no clock line", "not-collected-dump"},
		{"ERR-READ the agent printed nothing", "not-collected-dump"},
		{"ERR-NOLIST\n", "not-collected-nolist"},
		{"OK " + counts + " com.example.carkey", "not-collected-malformed"},
		{"OK " + counts + "\ncom.example.carkey", "not-collected-malformed"},
		{"x OK " + counts, "not-collected-malformed"},
		{"OK apps=1", "not-collected-malformed"},
		{"OK " + strings.Replace(counts, "apps=9", "apps=com.example.carkey", 1), "not-collected-malformed"},
	} {
		status := map[string]string{"keep": "this", "boot_app_exits": "forged"}
		mergeBootExits(status, func() string { return c.reply }, false)
		if status["boot_app_exits"] != c.want || status["keep"] != "this" || len(status) != 2 {
			t.Errorf("reply %q: status = %v, want boot_app_exits %q", c.reply, status, c.want)
		}
	}
}

func TestBootExitsGateScope(t *testing.T) {
	status := map[string]string{"keep": "this", "boot_app_exits": "forged"}
	asked := false
	fetch := func() string { asked = true; return bootExitsNone }
	mergeBootExits(status, fetch, true)
	if _, ok := status["boot_app_exits"]; ok || asked || status["keep"] != "this" {
		t.Errorf("a gate report: status = %v, worker asked = %v; want no boot_app_exits and no ask", status, asked)
	}
	mergeBootExits(nil, fetch, true) // a nil map is safe
	mergeBootExits(nil, fetch, false)
}

func TestBootExitsLaneAndCap(t *testing.T) {
	if got := laneFor("bootexits"); got.svc != laneRO.svc {
		t.Errorf("laneFor(bootexits).svc = %q, want the read-only lane %q", got.svc, laneRO.svc)
	}
	if c := workerWaitCap("bootexits"); c != 10*time.Second || c > bootExitsWait {
		t.Errorf("workerWaitCap(bootexits) = %s, want 10s and <= %s", c, bootExitsWait)
	}
}

func TestBootExitsFetch(t *testing.T) {
	old, oldWait := bootExitsWorker, bootExitsWait
	t.Cleanup(func() { bootExitsWorker, bootExitsWait = old, oldWait })
	var gotName, gotUID string
	bootExitsWorker = func(dest, name, uid string) string { gotName, gotUID = name, uid; return bootExitsNone }
	if got := fetchBootExits(t.TempDir(), "p", "12"); got != bootExitsNone || gotName != "p" || gotUID != "12" {
		t.Errorf("fetch answered %q and asked (%q, %q)", got, gotName, gotUID)
	}
	gotUID = "unset"
	for _, uid := range []string{"", "1x"} {
		if got := fetchBootExits(t.TempDir(), "p", uid); got != "" || gotUID != "unset" {
			t.Errorf("uid %q: fetch answered %q and asked uid %q, want no worker call", uid, got, gotUID)
		}
	}
	release := make(chan struct{})
	bootExitsWorker = func(dest, name, uid string) string { <-release; return "" }
	bootExitsWait = 10 * time.Millisecond
	got := fetchBootExits(t.TempDir(), "p", "12")
	close(release)
	if !strings.HasPrefix(got, "ERR-TIMEOUT") {
		t.Errorf("a wedged worker answered %q, want ERR-TIMEOUT", got)
	}
}

// The real handler asks the worker at session scope, and a gate preview of the same live session asks nothing.
func TestBootExitsReportHandlerIsWired(t *testing.T) {
	old, oldMedia, oldGms, oldUiderrors := bootExitsWorker, mediaExitsWorker, gmsExitsWorker, uiderrorsWorker
	t.Cleanup(func() {
		bootExitsWorker, mediaExitsWorker, gmsExitsWorker, uiderrorsWorker = old, oldMedia, oldGms, oldUiderrors
	})
	none := func(d, n, u string) string { return "" } // the report's other workers must not wait on a lane
	mediaExitsWorker, gmsExitsWorker, uiderrorsWorker = none, none, none
	dest := t.TempDir()
	if err := markRoamSession(dest, "bootexits-wired", "pw", "10", ""); err != nil {
		t.Fatal(err)
	}
	asked := 0
	bootExitsWorker = func(d, name, uid string) string {
		asked++
		if d != dest || name != "bootexits-wired" || uid != "10" {
			t.Errorf("the worker was asked with (%q, %q, %q)", d, name, uid)
		}
		return bootExitsNone + "\n"
	}
	preview := func(req string) issueReport {
		srv, cli := net.Pipe()
		defer cli.Close()
		go func() { handleReportIssue(srv, dest, req); srv.Close() }()
		cli.SetDeadline(time.Now().Add(60 * time.Second))
		var rep issueReport
		if err := json.NewDecoder(cli).Decode(&rep); err != nil {
			t.Fatalf("no preview came back: %v", err)
		}
		return rep
	}
	rep := preview(`{"preview":true,"status":{"boot_app_exits":"forged"}}`)
	if got, want := rep.Status["boot_app_exits"], strings.TrimPrefix(bootExitsNone, "OK "); got != want || asked != 1 {
		t.Errorf("a session report carries %q after %d ask(s), want %q after 1", got, asked, want)
	}
	rep = preview(`{"preview":true,"gate":true,"status":{"boot_app_exits":"forged"}}`)
	if got, ok := rep.Status["boot_app_exits"]; ok || asked != 1 {
		t.Errorf("a gate report carries %q (%d asks in all), want no value and no ask", got, asked)
	}
}
