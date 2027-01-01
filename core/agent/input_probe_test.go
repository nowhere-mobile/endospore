package main

// NWP-20261216-01: the inputprobe verb (input_probe.go) over the synthetic fixtures in testdata/inputprobe, the reply's
// way into gate.log, and the GATE-TRACE trigger. test-input-probe.sh runs these, plain and with --mutate.

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"
)

// The package's tests run with the trigger off: an input-stall line in another test must not reach the real RO lane.
// inputProbeTestReset turns it on for the cases here.
func init() { inputProbeEnabled = false }

func inputProbeFixture(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", "inputprobe", name))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestInputProbeFixtures(t *testing.T) {
	cases := []struct{ file, want string }{
		{"held-waitq.txt", "inputprobe focus=1 conn=1 waitq=3 outq=1 oldest=12480 anr=0"},
		{"unresponsive.txt", "inputprobe focus=1 conn=2 waitq=1 outq=2 oldest=8211 anr=1"},
		{"healthy.txt", "inputprobe focus=1 conn=1 waitq=0 outq=0 oldest=-1 anr=0"},
		{"other-focus.txt", "inputprobe focus=2 conn=1 waitq=0 outq=0 oldest=-1 anr=0"},
		{"no-gate.txt", "inputprobe focus=0 conn=0 waitq=0 outq=0 oldest=-1 anr=0"},
		{"caps.txt", "inputprobe focus=1 conn=2 waitq=99 outq=99 oldest=600000 anr=0"},
		{"unparseable.txt", "inputprobe unread"},
		{"truncated.txt", "inputprobe unread"},
		{"two-gates.txt", "inputprobe unread"},
	}
	for _, c := range cases {
		t.Run(strings.TrimSuffix(c.file, ".txt"), func(t *testing.T) {
			if got := inputProbeLine(strings.NewReader(inputProbeFixture(t, c.file))); got != c.want {
				t.Errorf("inputprobe over %s = %q, want %q", c.file, got, c.want)
			}
		})
	}
}

// TestInputProbeSourceFormat: the parser reads the connection records dumpDispatchStateLocked writes (LineageOS
// lineage-21.0 InputDispatcher.cpp): `<fd>: channelName='..', status=.., monitor=.., responsive=..` with no windowName
// field, an optional `InputState: ..` line after the queues, and dumpQueue's `<skipped <n> entries>` line. Each record
// leaves the measured result of held-waitq.txt as it is. The fixtures themselves follow that shape (RF-001: fixtures
// that carried a windowName field hid a parser that read no real dump).
func TestInputProbeSourceFormat(t *testing.T) {
	const want = "inputprobe focus=1 conn=1 waitq=3 outq=1 oldest=12480 anr=0"
	connShape := regexp.MustCompile(`^    -?[0-9]+: channelName='.*', status=(NORMAL|BROKEN|ZOMBIE), monitor=(true|false), responsive=(true|false)$`)
	files, _ := filepath.Glob(filepath.Join("testdata", "inputprobe", "*.txt"))
	conns := 0
	for _, f := range files {
		b, _ := os.ReadFile(f)
		for _, l := range strings.Split(string(b), "\n") {
			if strings.Contains(l, ": channelName='") {
				conns++
				if !connShape.MatchString(l) {
					t.Errorf("%s: connection line %.60q is not the shape dumpDispatchStateLocked prints", filepath.Base(f), l)
				}
			}
		}
	}
	if conns == 0 {
		t.Fatal("control: no fixture holds a connection line")
	}
	base := inputProbeFixture(t, "held-waitq.txt")
	const state = "      InputState: mMotionMementos: {deviceId= 3, hovering=0},\n" // the source prints a trailing space; git diff --check refuses it in a fixture, and the variants below keep it
	if !strings.Contains(base, state) {
		t.Fatal("control: held-waitq.txt holds no InputState line after the gate's queues")
	}
	other := "    188: channelName='PointerEventDispatcher0 (server)', status=NORMAL, monitor=true, responsive=true\n" +
		"      OutboundQueue: <empty>\n      WaitQueue: <empty>\n"
	if !strings.Contains(base, other) {
		t.Fatal("control: held-waitq.txt lost the monitor connection the variants edit")
	}
	held := "      WaitQueue: length=3\n"
	variants := map[string]string{
		"no InputState":             strings.Replace(base, state, "", 1),
		"InputState on another":     strings.Replace(base, other, other+"      InputState: mMotionMementos: {deviceId= 3, hovering=1}, \n", 1),
		"a skipped-entries line":    strings.Replace(base, held, held+"        <skipped 4 entries>\n", 1),
		"a negative connection fd":  strings.Replace(base, "    188: channelName=", "    -1: channelName=", 1),
		"InputState before a queue": strings.Replace(strings.Replace(base, state, "", 1), held, "      InputState: mMotionMementos: {deviceId= 3, hovering=0}, \n"+held, 1),
	}
	for name, in := range variants {
		if in == base {
			t.Fatalf("control: variant %q did not change the fixture", name)
		}
		if got := inputProbeLine(strings.NewReader(in)); got != want {
			t.Errorf("%s: inputprobe = %q, want %q", name, got, want)
		}
	}
	// A record shape the source does not print still reads as unread, never as a guess.
	odd := strings.Replace(base, state, "      PendingThing: 3\n", 1)
	if got := inputProbeLine(strings.NewReader(odd)); got != inputProbeUnread {
		t.Errorf("an unknown record on the gate's connection: inputprobe = %q, want %q", got, inputProbeUnread)
	}
}

// TestInputProbeAndroid17Format: the same dumps in the form ConnectionManager::dump writes on Android 17
// (`isFocusMonitor=`, no line for an empty queue) give the same answers, and a dump cut off behind the gate's connection
// stays unread. The old form without its queue lines stays unread too: there a missing line is a missing line.
func TestInputProbeAndroid17Format(t *testing.T) {
	empty := regexp.MustCompile(`(?m)^      (OutboundQueue|WaitQueue): <empty>\n`)
	for file, want := range map[string]string{
		"held-waitq.txt":   "inputprobe focus=1 conn=1 waitq=3 outq=1 oldest=12480 anr=0",
		"unresponsive.txt": "inputprobe focus=1 conn=2 waitq=1 outq=2 oldest=8211 anr=1",
		"healthy.txt":      "inputprobe focus=1 conn=1 waitq=0 outq=0 oldest=-1 anr=0",
		"no-gate.txt":      "inputprobe focus=0 conn=0 waitq=0 outq=0 oldest=-1 anr=0",
		"two-gates.txt":    inputProbeUnread,
	} {
		in := inputProbeFixture(t, file)
		if !strings.Contains(in, ", monitor=") || !empty.MatchString(in) {
			t.Fatalf("control: %s holds nothing to rewrite", file)
		}
		in = empty.ReplaceAllString(strings.ReplaceAll(in, ", monitor=", ", isFocusMonitor="), "")
		if got := inputProbeLine(strings.NewReader(in)); got != want {
			t.Errorf("Android 17 form of %s: inputprobe = %q, want %q", file, got, want)
		}
		if file != "healthy.txt" {
			continue
		}
		gate := strings.Index(in, ": channelName='9d3f0e1 ")
		if gate < 0 {
			t.Fatal("control: healthy.txt holds no gate connection")
		}
		cut := in[:gate+strings.Index(in[gate:], "\n")+1]
		if got := inputProbeLine(strings.NewReader(cut)); got != inputProbeUnread {
			t.Errorf("a dump cut off behind the gate's connection: inputprobe = %q, want %q", got, inputProbeUnread)
		}
		old := empty.ReplaceAllString(inputProbeFixture(t, file), "")
		if got := inputProbeLine(strings.NewReader(old)); got != inputProbeUnread {
			t.Errorf("the Android 14 form without queue lines: inputprobe = %q, want %q", got, inputProbeUnread)
		}
	}
}

// TestInputProbeUnreadIsExact: a dump the parser cannot read is exactly `inputprobe unread`, never a guess at the
// gate's state, and it reaches gate.log as inputprobe-unread alone.
func TestInputProbeUnreadIsExact(t *testing.T) {
	for _, in := range []string{"", "Can't find service: input\n", "Input Dispatcher State:\n", strings.Repeat("x", inputProbeMaxLine+1)} {
		if got := inputProbeLine(strings.NewReader(in)); got != "inputprobe unread" {
			t.Errorf("inputprobe over %.40q = %q, want %q", in, got, "inputprobe unread")
		}
	}
	got := inputProbeGateLines(inputProbeLine(strings.NewReader(inputProbeFixture(t, "unparseable.txt"))))
	if len(got) != 1 || got[0].verb != "inputprobe-unread" || got[0].key != "" {
		t.Errorf("an unread dump gives gate.log lines %+v, want inputprobe-unread alone", got)
	}
}

// TestInputProbeOutputHoldsNoDumpText: no window title, package, channel name or event text of a fixture reaches the
// verb's line. The control proves the fixtures hold each word.
func TestInputProbeOutputHoldsNoDumpText(t *testing.T) {
	words := []string{"com.nowhere.chooser", "ChooserActivity", "com.example.mailbox", "InboxActivity", "9d3f0e1",
		"3c2b1a0", "MotionEvent", "KeyEvent", "channelName", "PointerEventDispatcher", "ActivityRecord"}
	files, _ := filepath.Glob(filepath.Join("testdata", "inputprobe", "*.txt"))
	if len(files) == 0 {
		t.Fatal("no fixtures")
	}
	all := ""
	digitsOnly := regexp.MustCompile(`^inputprobe (unread|focus=[0-9] conn=[0-9] waitq=[0-9]+ outq=[0-9]+ oldest=-?[0-9]+ anr=[0-9])$`)
	for _, f := range files {
		b, _ := os.ReadFile(f)
		all += string(b)
		got := inputProbeLine(strings.NewReader(string(b)))
		for _, w := range words {
			if strings.Contains(got, w) {
				t.Errorf("inputprobe over %s printed %q: %q", filepath.Base(f), w, got)
			}
		}
		if !digitsOnly.MatchString(got) {
			t.Errorf("inputprobe over %s = %q, want integers only", filepath.Base(f), got)
		}
	}
	for _, w := range words {
		if !strings.Contains(all, w) {
			t.Errorf("control: no fixture holds %q, so the check above proves nothing for it", w)
		}
	}
}

// inputProbeGrammar is gate.log's closed line grammar, with any key in gateLogKeys.
func inputProbeGrammar() *regexp.Regexp {
	const gap = `(none|lt10s|lt1m|lt10m|lt1h|ge1h)`
	return regexp.MustCompile(`^d=` + gap + ` m=` + gap + ` s=` + gap + ` [a-z-]+( (in=(past|under1h|1to12h|over12h)|(ms|fields|n|sec)=-?\d+))?$`)
}

func TestInputProbeReplyToGateLog(t *testing.T) {
	cases := []struct{ reply, want string }{
		{"inputprobe focus=1 conn=2 waitq=3 outq=1 oldest=12480 anr=1",
			"inputprobe-focus fields=1|inputprobe-conn fields=2|inputprobe-waitq fields=3|inputprobe-outq fields=1|inputprobe-oldest ms=12480|inputprobe-anr fields=1"},
		{"inputprobe focus=0 conn=0 waitq=0 outq=0 oldest=-1 anr=0\n",
			"inputprobe-focus fields=0|inputprobe-conn fields=0|inputprobe-waitq fields=0|inputprobe-outq fields=0|inputprobe-oldest ms=-1|inputprobe-anr fields=0"},
		{"inputprobe unread", "inputprobe-unread"},
		{"ERR-READ the agent printed nothing", "inputprobe-err"},
		{workerBusy, "inputprobe-err"},
		{"ERR-TIMEOUT", "inputprobe-err"},
		{"ERR-LANE", "inputprobe-err"},
		{"", "inputprobe-unread"},
		{"inputprobe focus=3 conn=1 waitq=0 outq=0 oldest=-1 anr=0", "inputprobe-unread"},
		{"inputprobe focus=1 conn=1 waitq=100 outq=0 oldest=-1 anr=0", "inputprobe-unread"},
		{"inputprobe focus=1 conn=1 waitq=0 outq=0 oldest=600001 anr=0", "inputprobe-unread"},
		{"inputprobe focus=1 conn=1 waitq=0 outq=0 oldest=-1 anr=0 name=alice", "inputprobe-unread"},
		{"inputprobe focus=1 focus=1 conn=1 waitq=0 outq=0 oldest=-1 anr=0", "inputprobe-unread"},
	}
	grammar := inputProbeGrammar()
	for _, c := range cases {
		p := gateLogTestFile(t)
		for _, l := range inputProbeGateLines(c.reply) {
			gateLog(l.verb, l.key, l.val)
		}
		lines := gateLogTestLines(t, p)
		var got []string
		for _, l := range lines {
			if !grammar.MatchString(l) || strings.Contains(l, "trace-unknown") {
				t.Errorf("reply %q wrote %q, which is not a closed-grammar line of a known verb", c.reply, l)
			}
			f := strings.Fields(l)
			got = append(got, strings.Join(f[3:], " "))
		}
		if strings.Join(got, "|") != c.want {
			t.Errorf("reply %q wrote %q, want %q", c.reply, strings.Join(got, "|"), c.want)
		}
	}
}

// inputProbeTestReset gives a case a fresh trigger with a fake clock and runner, and restores both after it.
func inputProbeTestReset(t *testing.T, now *time.Time, runner func(string) string) {
	t.Helper()
	oldEn, oldNow, oldRun := inputProbeEnabled, inputProbeNow, inputProbeRunner
	inputProbeMu.Lock()
	inputProbeLast, inputProbeStarted, inputProbeBusy = time.Time{}, false, false
	inputProbeMu.Unlock()
	inputProbeEnabled = true
	var mu sync.Mutex
	inputProbeNow = func() time.Time { mu.Lock(); defer mu.Unlock(); return *now }
	inputProbeRunner = runner
	t.Cleanup(func() {
		inputProbeWaitIdle(t)
		inputProbeEnabled, inputProbeNow, inputProbeRunner = oldEn, oldNow, oldRun
		inputProbeMu.Lock()
		inputProbeLast, inputProbeStarted, inputProbeBusy = time.Time{}, false, false
		inputProbeMu.Unlock()
	})
}

// inputProbeWaitIdle waits until no probe runs, so the gate.log lines of the last one are written.
func inputProbeWaitIdle(t *testing.T) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		inputProbeMu.Lock()
		busy := inputProbeBusy
		inputProbeMu.Unlock()
		if !busy {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatal("the probe goroutine never finished")
}

func inputProbeSendStall(t *testing.T, verb string) {
	t.Helper()
	if got := strings.TrimSpace(driveLoginRaw(t, "GATE-TRACE\n"+verb+" ms=5000\n")); got != "OK" {
		t.Fatalf("GATE-TRACE %s answered %q, want OK", verb, got)
	}
}

// TestInputProbeTriggerRateLimit: the first input-stall runs one probe and writes its six lines; a second within 60 s
// runs nothing; one after 60 s runs again; another verb never runs one.
func TestInputProbeTriggerRateLimit(t *testing.T) {
	p := gateLogTestFile(t)
	now := time.Unix(1_000_000, 0)
	var mu sync.Mutex
	runs := 0
	inputProbeTestReset(t, &now, func(string) string {
		mu.Lock()
		runs++
		mu.Unlock()
		return "inputprobe focus=1 conn=2 waitq=4 outq=0 oldest=9000 anr=1"
	})
	count := func() int { inputProbeWaitIdle(t); mu.Lock(); defer mu.Unlock(); return runs }

	inputProbeSendStall(t, "input-stall")
	if n := count(); n != 1 {
		t.Fatalf("the first input-stall ran %d probes, want 1", n)
	}
	now = now.Add(30 * time.Second)
	inputProbeSendStall(t, "input-stall")
	if n := count(); n != 1 {
		t.Errorf("a second input-stall 30 s later ran a probe (%d runs), want none within 60 s", n)
	}
	inputProbeSendStall(t, "input-stall-why")
	inputProbeSendStall(t, "input-stall-clear")
	now = now.Add(31 * time.Second)
	inputProbeSendStall(t, "input-stall-clear")
	if n := count(); n != 1 {
		t.Errorf("another verb ran a probe (%d runs), want only input-stall to start one", n)
	}
	inputProbeSendStall(t, "input-stall")
	if n := count(); n != 2 {
		t.Errorf("an input-stall 61 s after the first ran %d probes in all, want 2", n)
	}
	var probe []string
	grammar := inputProbeGrammar()
	for _, l := range gateLogTestLines(t, p) {
		if !grammar.MatchString(l) {
			t.Errorf("gate.log line %q does not match the closed grammar", l)
		}
		if strings.Contains(l, " inputprobe-") {
			f := strings.Fields(l)
			probe = append(probe, strings.Join(f[3:], " "))
		}
	}
	one := "inputprobe-focus fields=1|inputprobe-conn fields=2|inputprobe-waitq fields=4|inputprobe-outq fields=0|inputprobe-oldest ms=9000|inputprobe-anr fields=1"
	if got := strings.Join(probe, "|"); got != one+"|"+one {
		t.Errorf("gate.log's inputprobe lines = %q, want one probe's six lines twice", got)
	}
}

// TestInputProbeTriggerSlowRunnerDoesNotDelayOK: a runner that never returns does not delay the OK reply, and no second
// probe starts while it runs, even after 60 s.
func TestInputProbeTriggerSlowRunnerDoesNotDelayOK(t *testing.T) {
	gateLogTestFile(t)
	now := time.Unix(2_000_000, 0)
	release := make(chan struct{})
	var mu sync.Mutex
	runs := 0
	inputProbeTestReset(t, &now, func(string) string {
		mu.Lock()
		runs++
		mu.Unlock()
		<-release
		return "ERR-TIMEOUT"
	})
	t.Cleanup(func() { close(release) }) // runs before inputProbeTestReset's cleanup, which waits for the goroutine
	start := time.Now()
	inputProbeSendStall(t, "input-stall")
	if d := time.Since(start); d > 2*time.Second {
		t.Errorf("the GATE-TRACE reply took %s behind a probe that never returns", d)
	}
	now = now.Add(5 * time.Minute)
	inputProbeSendStall(t, "input-stall")
	time.Sleep(50 * time.Millisecond)
	mu.Lock()
	defer mu.Unlock()
	if runs != 1 {
		t.Errorf("%d probes started while the first still ran, want 1", runs)
	}
}

// TestInputProbeTriggerErr: an ERR answer writes inputprobe-err and nothing of the answer.
func TestInputProbeTriggerErr(t *testing.T) {
	p := gateLogTestFile(t)
	now := time.Unix(3_000_000, 0)
	inputProbeTestReset(t, &now, func(string) string { return "ERR-READ the agent printed nothing" })
	inputProbeSendStall(t, "input-stall")
	inputProbeWaitIdle(t)
	lines := gateLogTestLines(t, p)
	last := lines[len(lines)-1]
	if !strings.HasSuffix(last, " inputprobe-err") || !inputProbeGrammar().MatchString(last) {
		t.Errorf("an ERR answer wrote %q, want a closed-grammar inputprobe-err line", last)
	}
	if b, _ := os.ReadFile(p); strings.Contains(string(b), "agent") || strings.Contains(string(b), "ERR") {
		t.Errorf("the ERR answer's text reached gate.log:\n%s", b)
	}
}

// TestInputProbeLane: inputprobe rides the RO lane and gives up on a busy one after 10 s.
func TestInputProbeLane(t *testing.T) {
	if got := laneFor("inputprobe"); got.svc != laneRO.svc {
		t.Errorf("laneFor(inputprobe).svc = %q, want the RO lane", got.svc)
	}
	if got := workerWaitCap("inputprobe"); got != 10*time.Second {
		t.Errorf("workerWaitCap(inputprobe) = %s, want 10s", got)
	}
}

// TestInputProbeWorkerTimeout: roamd's arm bounds the dump with `timeout 5`, closes its stdin, drops its stderr, turns
// an empty answer into ERR-READ and renames into $RES.
func TestInputProbeWorkerTimeout(t *testing.T) {
	b, err := os.ReadFile(filepath.Join("..", "vendor-common", "bin", "nowhere_roamd.sh"))
	if err != nil {
		t.Fatal(err)
	}
	s := string(b)
	i := strings.Index(s, "\n  inputprobe)\n")
	if i < 0 {
		t.Fatal("nowhere_roamd.sh has no inputprobe arm")
	}
	arm := s[i:]
	arm = arm[:strings.Index(arm, "\n    ;;\n")]
	for _, want := range []string{
		`timeout 5 dumpsys input </dev/null 2>/dev/null | "$AGENT" inputprobe > "$RES.part"`,
		`[ -s "$RES.part" ] || echo "ERR-READ the agent printed nothing" > "$RES.part"`,
		`mv -f "$RES.part" "$RES"`,
	} {
		if !strings.Contains(arm, want) {
			t.Errorf("the inputprobe arm lacks %q:\n%s", want, arm)
		}
	}
}

// The probe's `dumpsys input` runs in roamd's endospore_priv domain, which is enforcing on a user build: without
// input_service:find there, dumpsys returns nothing and every report reads unread (NWP-20261216-01).
func TestInputProbeSepolicyGrant(t *testing.T) {
	b, err := os.ReadFile(filepath.Join("..", "..", "editions", "endospore", "vendor", "sepolicy", "endospore.te"))
	if err != nil {
		t.Fatal(err)
	}
	re := regexp.MustCompile(`(?s)allow endospore_priv \{([^}]*)\}:service_manager find;`)
	m := re.FindSubmatch(b)
	if m == nil {
		t.Fatal("endospore.te has no endospore_priv service_manager find set")
	}
	for _, f := range strings.Fields(string(m[1])) {
		if f == "input_service" {
			return
		}
	}
	t.Fatalf("endospore_priv may not find input_service, so `dumpsys input` reads empty on a user build: %q", m[1])
}
