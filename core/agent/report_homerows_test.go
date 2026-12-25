package main

import (
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const (
	homeRowsTestDate = "Wed Jan  6 10:00:00 UTC 2027"
	homeRowsTestID   = " (NWP-20270105-04) "
)

// homeRowsTestLine is one roam.log line of home_rows_check, newline included: fields is all between the uid and the
// class word.
func homeRowsTestLine(uid, fields, cls string) string {
	return "[roamd] shortcuts: home rows check for user " + uid + ": " + fields + " (" + cls + ")" + homeRowsTestID + homeRowsTestDate + "\n"
}

// homeRowsTestDir makes a folder with roam.log holding log, and a snapshot for uid 10 that no reader may open.
func homeRowsTestDir(t *testing.T, log string) (dir, logPath, snapPath string) {
	t.Helper()
	dir = t.TempDir()
	logPath, snapPath = filepath.Join(dir, "roam.log"), filepath.Join(dir, ".homesnap.10")
	if err := os.WriteFile(logPath, []byte(log), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(snapPath, []byte("pins\tcom.example.planted\t1\ntotal\t777\n"), 0o000); err != nil {
		t.Fatal(err)
	}
	return dir, logPath, snapPath
}

func homeRowsTestWant(t *testing.T, what, got, want string) {
	t.Helper()
	if got != want {
		t.Errorf("%s: got %q, want %q", what, got, want)
	}
}

const (
	homeRowsFive     = "owners=2 rows=3 dropped=1 dropowners=1 session=4"
	homeRowsFour     = " pending=5 putback=6 occupied=7 putfail=8"
	homeRowsFiveWant = homeRowsFive + " class=ok"
)

func TestHomeRowsReport_LastLineWins(t *testing.T) {
	log := homeRowsTestLine("10", "owners=1 rows=1 dropped=0 dropowners=0 session=0", "first") +
		homeRowsTestLine("10", homeRowsFive, "ok") +
		"[roamd] shortcuts: home rows for user 10: put=0 saved=1 kept=0 dropped=9 infolder=0 nofolder=0 (ok)" + homeRowsTestID + homeRowsTestDate + "\n" +
		homeRowsTestLine("11", "owners=9 rows=9 dropped=9 dropowners=9 session=9", "ok")
	_, lp, sp := homeRowsTestDir(t, log)
	homeRowsTestWant(t, "two lines for uid 10", homeRowsStatus(lp, sp, "10"), homeRowsFiveWant)
}

func TestHomeRowsReport_UidExact(t *testing.T) {
	_, lp, sp := homeRowsTestDir(t, homeRowsTestLine("10", homeRowsFive, "ok"))
	homeRowsTestWant(t, "uid 1 with only user 10 lines", homeRowsStatus(lp, sp, "1"), "none")
}

func TestHomeRowsReport_NoSnapshotNone(t *testing.T) {
	dir, lp, sp := homeRowsTestDir(t, homeRowsTestLine("10", homeRowsFive, "ok"))
	// The 0000-mode snapshot is there: its bytes are not needed, and nothing of it is in the value.
	homeRowsTestWant(t, "a 0000-mode snapshot", homeRowsStatus(lp, sp, "10"), homeRowsFiveWant)
	homeRowsTestWant(t, "no snapshot", homeRowsStatus(lp, filepath.Join(dir, "absent"), "10"), "none (no snapshot)")
	homeRowsTestWant(t, "a directory", homeRowsStatus(lp, dir, "10"), "none (no snapshot)")
	link := filepath.Join(dir, "link")
	if err := os.Symlink(sp, link); err != nil {
		t.Fatal(err)
	}
	homeRowsTestWant(t, "a symlink to a snapshot", homeRowsStatus(lp, link, "10"), "none (no snapshot)")
	homeRowsTestWant(t, "a path that cannot be looked up", homeRowsStatus(lp, filepath.Join(lp, "x"), "10"), "unreadable")
}

func TestHomeRowsReport_Grammar(t *testing.T) {
	status := func(log string) string {
		t.Helper()
		_, lp, sp := homeRowsTestDir(t, log)
		got := homeRowsStatus(lp, sp, "10")
		for _, bad := range []string{"com.example", "Jan", "UTC", "2027", "10:00:00", "NWP"} {
			if strings.Contains(got, bad) {
				t.Errorf("the value %q carries %q", got, bad)
			}
		}
		return got
	}
	for _, cls := range []string{"ok", "first", "noowners", "notool", "nodb", "nomode", "dbfail", "writefail"} {
		homeRowsTestWant(t, "class "+cls, status(homeRowsTestLine("10", homeRowsFive, cls)), homeRowsFive+" class="+cls)
	}
	homeRowsTestWant(t, "nine fields", status(homeRowsTestLine("10", homeRowsFive+homeRowsFour, "ok")), homeRowsFiveWant+homeRowsFour)
	nine := strings.Replace(homeRowsFive, "rows=3", "rows=999999999", 1)
	homeRowsTestWant(t, "a nine-digit count", status(homeRowsTestLine("10", nine, "ok")), nine+" class=ok")
	good := homeRowsTestLine("10", homeRowsFive, "ok")
	homeRowsTestWant(t, "a package name after the date",
		status(strings.TrimSuffix(good, "\n")+" com.example.planted\n"), homeRowsFiveWant)

	for what, bad := range map[string]string{
		"a tenth field":           homeRowsTestLine("10", homeRowsFive+homeRowsFour+" extra=1", "ok"),
		"a sixth field":           homeRowsTestLine("10", homeRowsFive+" extra=1", "ok"),
		"a ten-digit count":       homeRowsTestLine("10", strings.Replace(homeRowsFive, "rows=3", "rows=1234567890", 1), "ok"),
		"an empty count":          homeRowsTestLine("10", strings.Replace(homeRowsFive, "rows=3", "rows=", 1), "ok"),
		"a ninth class word":      homeRowsTestLine("10", homeRowsFive, "planted"),
		"a package as the class":  homeRowsTestLine("10", homeRowsFive, "com.example.planted"),
		"two of the four fields":  homeRowsTestLine("10", homeRowsFive+" pending=5 putback=6", "ok"),
		"the fields out of order": homeRowsTestLine("10", "rows=3 owners=2 dropped=1 dropowners=1 session=4", "ok"),
		"text before the fields":  homeRowsTestLine("10", "com.example.planted "+homeRowsFive, "ok"),
		"no work ID":              strings.Replace(good, homeRowsTestID, " ", 1),
	} {
		homeRowsTestWant(t, what, status(bad), "unreadable")
		homeRowsTestWant(t, what+", after a good line", status(good+bad), "unreadable")
	}
}

func TestHomeRowsReport_FilesAbsentOrBad(t *testing.T) {
	dir, _, sp := homeRowsTestDir(t, "")
	homeRowsTestWant(t, "no roam.log", homeRowsStatus(filepath.Join(dir, "absent.log"), sp, "10"), "none (no roam.log)")
	homeRowsTestWant(t, "a directory at roam.log", homeRowsStatus(dir, sp, "10"), "unreadable")
}

func TestHomeRowsReport_TailBound(t *testing.T) {
	good := homeRowsTestLine("10", homeRowsFive, "ok")
	filler := strings.Repeat("[roamd] filler "+strings.Repeat("x", 64)+"\n", 1+bootsweepSiblingsTailBytes/80)
	_, lp, sp := homeRowsTestDir(t, good+filler)
	homeRowsTestWant(t, "a line pushed out of the tail", homeRowsStatus(lp, sp, "10"), "none")
	_, lp, sp = homeRowsTestDir(t, filler+good)
	homeRowsTestWant(t, "a line inside the tail of the same log", homeRowsStatus(lp, sp, "10"), homeRowsFiveWant)
}

func TestHomeRowsReport_Merge(t *testing.T) {
	dir, _, _ := homeRowsTestDir(t, homeRowsTestLine("10", homeRowsFive, "ok")+homeRowsTestLine("1a", homeRowsFive, "ok"))
	t.Setenv("NOWHERE_DIR", dir)
	if err := os.WriteFile(filepath.Join(dir, ".homesnap.1a"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	run := func(uid string, device bool) (string, bool) {
		st := map[string]string{"home_rows": "caller sent", "other": "kept"}
		mergeHomeRows(st, dir, uid, device)
		if st["other"] != "kept" {
			t.Errorf("uid %q: another key was changed", uid)
		}
		v, ok := st["home_rows"]
		return v, ok
	}
	if v, ok := run("10", false); !ok || v != homeRowsFiveWant {
		t.Errorf("session scope: %q %v, want %q", v, ok, homeRowsFiveWant)
	}
	if v, ok := run("12", false); !ok || v != "none (no snapshot)" {
		t.Errorf("a session with no snapshot: %q %v", v, ok)
	}
	if v, ok := run("10", true); ok {
		t.Errorf("device scope carried %q", v)
	}
	for _, uid := range []string{"", "1a", "-1", "../10", "10/../10"} {
		if v, ok := run(uid, false); ok {
			t.Errorf("uid %q carried %q", uid, v)
		}
	}
	mergeHomeRows(nil, dir, "10", false) // a nil map is safe
	mergeHomeRows(nil, dir, "10", true)
}

// The real handler: a session preview carries the session's counts, a gate preview of the same live session carries
// no key, and a caller-sent value survives neither.
func TestHomeRowsReport_Wired(t *testing.T) {
	oldMedia, oldGms, oldUiderrors := mediaExitsWorker, gmsExitsWorker, uiderrorsWorker
	t.Cleanup(func() { mediaExitsWorker, gmsExitsWorker, uiderrorsWorker = oldMedia, oldGms, oldUiderrors })
	none := func(d, n, u string) string { return "" } // the report's workers must not wait on a lane
	mediaExitsWorker, gmsExitsWorker, uiderrorsWorker = none, none, none
	dir, _, _ := homeRowsTestDir(t, homeRowsTestLine("10", homeRowsFive+homeRowsFour, "ok"))
	t.Setenv("NOWHERE_DIR", dir)
	if err := markRoamSession(dir, "homerows-wired", "pw", "10", ""); err != nil {
		t.Fatal(err)
	}
	preview := func(req string) map[string]string {
		t.Helper()
		srv, cli := net.Pipe()
		defer cli.Close()
		go func() { handleReportIssue(srv, dir, req); srv.Close() }()
		cli.SetDeadline(time.Now().Add(60 * time.Second))
		var rep issueReport
		if err := json.NewDecoder(cli).Decode(&rep); err != nil {
			t.Fatalf("no preview came back: %v", err)
		}
		return rep.Status
	}
	homeRowsTestWant(t, "an in-session report", preview(`{"preview":true,"status":{"home_rows":"forged"}}`)["home_rows"], homeRowsFiveWant+homeRowsFour)
	if v, ok := preview(`{"preview":true,"gate":true,"status":{"home_rows":"forged"}}`)["home_rows"]; ok {
		t.Errorf("a gate report carries home_rows=%q", v)
	}
}
