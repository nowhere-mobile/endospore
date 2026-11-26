package main

import (
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

// NWP-20261217-21: every issue report carries gate_bars_now, the status bar's live disable flags for display 0 and the
// disable-record count, from roamd's read-only barsprobe. test-bars-probe.sh runs these and convicts each mutant by
// the test that names it. The fixtures in testdata/barsprobe are synthetic (see its README).

// So that no other handleReportIssue test takes a real lane for gateBarsWait.
func init() { gateBarsWorker = func(string) string { return "" } }

func bpFixture(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", "barsprobe", name))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func bpLine(dump string) string { return barsProbeLine(strings.NewReader(dump)) }

// The row's own values: husky and lynx both read mDisabled1=0x7670000 mDisabled2=0x15 by hand.
func TestBarsProbeRowValues(t *testing.T) {
	if got, want := bpLine(bpFixture(t, "row.txt")), "BARSPROBE d1=124190720 d2=21 recs=2"; got != want {
		t.Fatalf("row.txt: %q, want %q (0x7670000 and 0x15 read as hex)", got, want)
	}
}

// With two displays only display 0's block counts, whether it comes first or last.
func TestBarsProbeTwoDisplays(t *testing.T) {
	for file, want := range map[string]string{
		"two-displays-d1-first.txt": "BARSPROBE d1=124190720 d2=21 recs=1",
		"two-displays-d0-first.txt": "BARSPROBE d1=124190720 d2=21 recs=3",
		"display1-only.txt":         barsProbeUnread,
	} {
		if got := bpLine(bpFixture(t, file)); got != want {
			t.Errorf("%s: %q, want %q", file, got, want)
		}
	}
}

func TestBarsProbeFixtures(t *testing.T) {
	for file, want := range map[string]string{
		"clock-sysinfo.txt": "BARSPROBE d1=133627904 d2=21 recs=1", // CLOCK 0x800000 and SYSTEM_INFO 0x100000 set
		"no-header.txt":     "BARSPROBE d1=124190720 d2=21 recs=0", // no displayId line: the first pair
		"caps.txt":          "BARSPROBE d1=0 d2=0 recs=99",
		"truncated.txt":     barsProbeUnread,
		"bad-hex.txt":       barsProbeUnread,
		"garbage.txt":       barsProbeUnread,
	} {
		if got := bpLine(bpFixture(t, file)); got != want {
			t.Errorf("%s: %q, want %q", file, got, want)
		}
	}
	if got := bpLine(bpFixture(t, "clock-sysinfo.txt")); !strings.Contains(got, "d1=133627904") ||
		133627904&0x800000 == 0 || 133627904&0x100000 == 0 {
		t.Errorf("clock-sysinfo.txt: %q does not carry the CLOCK and SYSTEM_INFO bits", got)
	}
}

func TestBarsProbeEdgeInputs(t *testing.T) {
	ok := "  displayId=0\n    mDisabled1=0x7670000\n    mDisabled2=0x15\n  mDisableRecords.size=0\n  mCurrentUserId=0\n"
	if got := bpLine(ok); got != "BARSPROBE d1=124190720 d2=21 recs=0" {
		t.Fatalf("control: %q", got)
	}
	for label, dump := range map[string]string{
		"empty":            "",
		"no d2":            "  displayId=0\n    mDisabled1=0x7670000\n  mDisableRecords.size=0\n  mCurrentUserId=0\n",
		"no record count":  "  displayId=0\n    mDisabled1=0x7670000\n    mDisabled2=0x15\n  mCurrentUserId=0\n",
		"empty hex":        "  displayId=0\n    mDisabled1=0x\n    mDisabled2=0x15\n  mDisableRecords.size=0\n  mCurrentUserId=0\n",
		"hex over 32 bits": "  displayId=0\n    mDisabled1=0x100000000\n    mDisabled2=0x15\n  mDisableRecords.size=0\n  mCurrentUserId=0\n",
		"signed hex":       "  displayId=0\n    mDisabled1=0x-1\n    mDisabled2=0x15\n  mDisableRecords.size=0\n  mCurrentUserId=0\n",
		"bad count":        "  displayId=0\n    mDisabled1=0x1\n    mDisabled2=0x15\n  mDisableRecords.size=-1\n  mCurrentUserId=0\n",
		"display 0 twice":  "  displayId=0\n    mDisabled1=0x1\n    mDisabled2=0x1\n  displayId=0\n    mDisabled1=0x2\n    mDisabled2=0x2\n  mDisableRecords.size=0\n  mCurrentUserId=0\n",
		"two record lists": ok + "  mDisableRecords.size=0\n",
		"line over limit":  ok + strings.Repeat("x", barsProbeMaxLine+1) + "\n",
		"bytes over limit": ok + strings.Repeat(strings.Repeat("y", 1000)+"\n", barsProbeMaxBytes/1000+1),
	} {
		if got := bpLine(dump); got != barsProbeUnread {
			t.Errorf("%s: %q, want %q", label, got, barsProbeUnread)
		}
	}
	r := &bpErrReader{data: ok}
	if got := barsProbeLine(r); got != barsProbeUnread {
		t.Errorf("a read error after a whole dump: %q, want unread", got)
	}
}

type bpErrReader struct {
	data string
	done bool
}

func (r *bpErrReader) Read(b []byte) (int, error) {
	if !r.done {
		r.done = true
		return copy(b, r.data), nil
	}
	return 0, errors.New("fixture read error")
}

// The unread reply is exactly "BARSPROBE unread": never a zero that reads as "nothing disabled".
func TestBarsProbeUnreadIsExact(t *testing.T) {
	if got := bpLine("garbage\n"); got != "BARSPROBE unread" {
		t.Fatalf("garbage: %q, want exactly %q", got, "BARSPROBE unread")
	}
	if gateBarsValue("BARSPROBE unread\n") != "unread" {
		t.Errorf("the exact unread reply did not give unread")
	}
}

// Only numbers leave the parser: no package, token, user id, icon slot or description of the dump.
func TestBarsProbeOutputHoldsNoDumpText(t *testing.T) {
	re := regexp.MustCompile(`^BARSPROBE (unread|d1=[0-9]+ d2=[0-9]+ recs=[0-9]+)$`)
	secrets := []string{"com.example", "fixturepkg", "otherfixture", "fixturetok", "BinderProxy", "fixtureicons",
		"Fixture Wi-Fi", "userId", "clock", "wifi"}
	files, err := filepath.Glob(filepath.Join("testdata", "barsprobe", "*.txt"))
	if err != nil || len(files) == 0 {
		t.Fatalf("no fixtures: %v", err)
	}
	control := false
	for _, f := range files {
		dump := bpFixture(t, filepath.Base(f))
		got := bpLine(dump)
		if !re.MatchString(got) {
			t.Errorf("%s: %q is not one of the two output shapes", f, got)
		}
		for _, s := range secrets {
			if strings.Contains(dump, s) {
				control = true // the fixture does hold it, so its absence below means something
			}
			if strings.Contains(got, s) {
				t.Errorf("%s: the output %q holds dump text %q", f, got, s)
			}
		}
	}
	if !strings.Contains(bpFixture(t, "row.txt"), "pkg=com.example.fixturepkg token=android.os.BinderProxy@fixturetok1") || !control {
		t.Fatal("control: row.txt no longer holds a record's package and token")
	}
}

func TestBarsProbeReplyValue(t *testing.T) {
	for reply, want := range map[string]string{
		"BARSPROBE d1=124190720 d2=21 recs=2\n":            "d1=124190720 d2=21 recs=2",
		"BARSPROBE d1=4294967295 d2=0 recs=99":             "d1=4294967295 d2=0 recs=99",
		"BARSPROBE unread\n":                               "unread",
		"BARSPROBE d1=4294967296 d2=0 recs=0":              "unavailable", // over 32 bits
		"BARSPROBE d1=1 d2=2 recs=100":                     "unavailable",
		"BARSPROBE d1=01 d2=2 recs=1":                      "unavailable",
		"BARSPROBE d1=-1 d2=2 recs=1":                      "unavailable",
		"BARSPROBE d1=1 d2=2 recs=1 pkg=com.example.x":     "unavailable",
		"BARSPROBE d1=1 d2=2 recs=1\nBARSPROBE unread":     "unavailable",
		"BARSPROBE unread\nBARSPROBE d1=1 d2=2 recs=1":     "unavailable",
		"ERR-WORKER-BUSY the RO lane is held":              "unavailable",
		"ERR-TIMEOUT the worker did not answer within 10s": "unavailable",
		"ERR-LANE": "unavailable",
		"":         "unavailable",
	} {
		if got := gateBarsValue(reply); got != want {
			t.Errorf("reply %q: %q, want %q", reply, got, want)
		}
	}
}

// The merge drops a caller-sent key BEFORE it asks the worker, and the value it sets is rebuilt from the reply.
func TestBarsProbeMergeCallerKey(t *testing.T) {
	rep := issueReport{Status: map[string]string{gateBarsKey: "d1=0 d2=0 recs=0", "keepme": "k"}}
	mergeGateBars(&rep, func() string {
		if v, ok := rep.Status[gateBarsKey]; ok {
			t.Errorf("the caller's gate_bars_now %q still stood when the worker was asked", v)
		}
		return "BARSPROBE d1=124190720 d2=21 recs=2\n"
	})
	if rep.Status[gateBarsKey] != "d1=124190720 d2=21 recs=2" || rep.Status["keepme"] != "k" {
		t.Errorf("status after the merge: %v", rep.Status)
	}
	rep = issueReport{Status: map[string]string{gateBarsKey: "d1=1 d2=1 recs=1"}}
	mergeGateBars(&rep, func() string { return "BARSPROBE unread\n" })
	if rep.Status[gateBarsKey] != "unread" {
		t.Errorf("unread reply: %v", rep.Status)
	}
	rep = issueReport{}
	mergeGateBars(&rep, func() string { return "ERR-WORKER-BUSY" })
	if rep.Status[gateBarsKey] != "unavailable" {
		t.Errorf("a nil status map with a busy lane: %v", rep.Status)
	}
	mergeGateBars(nil, func() string { t.Error("a nil report asked the worker"); return "" })
}

// A worker that never answers costs the report one "unavailable", within gateBarsWait.
func TestBarsProbeFetchTimeout(t *testing.T) {
	prevW, prevWait := gateBarsWorker, gateBarsWait
	release := make(chan struct{})
	t.Cleanup(func() { close(release); gateBarsWorker, gateBarsWait = prevW, prevWait })
	gateBarsWait = 20 * time.Millisecond
	gateBarsWorker = func(string) string { <-release; return "BARSPROBE d1=1 d2=1 recs=1" }
	rep := issueReport{Status: map[string]string{gateBarsKey: "d1=7 d2=7 recs=7"}}
	t0 := time.Now()
	mergeGateBars(&rep, func() string { return fetchGateBars("unused") })
	if rep.Status[gateBarsKey] != "unavailable" {
		t.Errorf("a worker that never answers: %v, want unavailable", rep.Status)
	}
	if d := time.Since(t0); d > 5*time.Second {
		t.Errorf("the fetch waited %s, past gateBarsWait", d)
	}
}

// handleReportIssue asks at every scope (gate, no session, session) and the preview carries the rebuilt value.
func TestBarsProbeReportEveryScope(t *testing.T) {
	prevU, prevG, prevV, prevB := uiderrorsWorker, gmsStateWorker, vpnstateWorker, gateBarsWorker
	t.Cleanup(func() { uiderrorsWorker, gmsStateWorker, vpnstateWorker, gateBarsWorker = prevU, prevG, prevV, prevB })
	uiderrorsWorker = func(string, string, string) string { return "" }
	gmsStateWorker = func(string, string, string) string { return "" }
	vpnstateWorker = func(string, string, string) string { return "" }
	for _, c := range []struct{ label, name, uid, req string }{
		{"gate", "bptest01", "81", `{"preview":true,"gate":true,"status":{"gate_bars_now":"d1=9 d2=9 recs=9"}}`},
		{"no session", "bptest02", "", `{"preview":true,"status":{"gate_bars_now":"d1=9 d2=9 recs=9"}}`},
		{"session", "bptest03", "83", `{"preview":true,"status":{"gate_bars_now":"d1=9 d2=9 recs=9"}}`},
	} {
		dest := dsSetup(t, c.name, c.uid, 81*100000+10123)
		asked := 0
		gateBarsWorker = func(string) string { asked++; return "BARSPROBE d1=124190720 d2=21 recs=2\n" }
		conn := &dsConn{r: strings.NewReader("")}
		handleReportIssue(conn, dest, c.req)
		out := conn.out.String()
		if asked != 1 || !strings.Contains(out, `"gate_bars_now": "d1=124190720 d2=21 recs=2"`) || strings.Contains(out, "d1=9") {
			t.Errorf("%s: asked %d times, preview %s", c.label, asked, out)
		}
	}
}

// The verb, the lane and the wait cap: barsprobe rides the RO lane with a 10 s cap, and the worker sends no
// credential and no uid.
func TestBarsProbeLane(t *testing.T) {
	if laneFor("barsprobe").svc != laneRO.svc {
		t.Errorf("laneFor(barsprobe) is not the RO lane")
	}
	if workerWaitCap("barsprobe") != 10*time.Second {
		t.Errorf("workerWaitCap(barsprobe) = %s, want 10s", workerWaitCap("barsprobe"))
	}
	b, err := os.ReadFile("bars_probe.go")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(b), "var gateBarsWorker = func(dest string) string {\n\treturn triggerRoamWorker(dest, \"barsprobe\", \"\", \"\", \"\", \"\", nil)\n}") {
		t.Error("gateBarsWorker is not the credential-free RO request triggerRoamWorker(dest, \"barsprobe\", \"\", \"\", \"\", \"\", nil)")
	}
	m, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(m), "\tcase \"barsprobe\": // barsprobe -- NWP-20261217-21, run by the roamd RO worker on `dumpsys statusbar`; one line of numbers, exit 0 always\n\t\tfmt.Println(barsProbeLine(os.Stdin))\n\t\treturn\n") {
		t.Error("main() has no barsprobe verb printing barsProbeLine(os.Stdin)")
	}
	r, err := os.ReadFile("report_issue.go")
	if err != nil {
		t.Fatal(err)
	}
	i := strings.Index(string(r), "\nfunc handleReportIssue(")
	if i < 0 || !strings.Contains(string(r)[i:], "\n\tmergeGateBars(&rep, func() string { return fetchGateBars(dest) })\n") {
		t.Error("handleReportIssue does not call mergeGateBars at its top level (every scope)")
	}
}

// roamd's arm: `timeout 5` on the dump, its stderr to /dev/null, the reply renamed into $RES, one first-word log line.
func TestBarsProbeWorkerArm(t *testing.T) {
	b, err := os.ReadFile(filepath.Join("..", "vendor-common", "bin", "nowhere_roamd.sh"))
	if err != nil {
		t.Fatal(err)
	}
	s := string(b)
	i := strings.Index(s, "\n  barsprobe)\n")
	if i < 0 {
		t.Fatal("nowhere_roamd.sh has no barsprobe arm")
	}
	arm := s[i:]
	arm = arm[:strings.Index(arm, "\n    ;;\n")]
	for _, want := range []string{
		`timeout 5 dumpsys statusbar </dev/null 2>/dev/null | "$AGENT" barsprobe > "$RES.part"`,
		`[ -s "$RES.part" ] || echo "ERR-READ the agent printed nothing" > "$RES.part"`,
		`chmod 600 "$RES.part"`,
		`_bpw=$(head -n 1 "$RES.part" 2>/dev/null | cut -d' ' -f1 | cut -c1-40)`,
		`mv -f "$RES.part" "$RES"`,
		`echo "[roamd] barsprobe -> $_bpw $(date)" >> "$LOG"`,
	} {
		if !strings.Contains(arm, want) {
			t.Errorf("the barsprobe arm lacks %q:\n%s", want, arm)
		}
	}
	if strings.Index(arm, "_bpw=$(head") > strings.Index(arm, `mv -f "$RES.part" "$RES"`) {
		t.Error("the barsprobe arm reads its log word after the mv")
	}
}
