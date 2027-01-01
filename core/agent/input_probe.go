package main

// inputprobe -- what InputDispatcher held for the gate window when the gate's input-stall trace fired
// (NWP-20261216-01, docs/backlog.md section C: "After a sign-out the gate can stop taking touches").
//
// WHY THIS EXISTS. GateInputProbe (core/chooser, NWP-20261208-08) reads the gate's own view of the stall: its window,
// its ViewRootImpl, its focus and the IME. It cannot read InputDispatcher's queues, because the chooser's domain may
// not run `dumpsys input`. The login daemon's domain may not either. So roamd's read-only `inputprobe` op runs one
// `dumpsys input` and pipes it into the agent verb `inputprobe`, which reduces the dump to ONE line of integers:
//
//	inputprobe focus=<0 none|1 gate|2 other> conn=<0 absent|1 ok|2 unresponsive> waitq=<n> outq=<n> oldest=<ms|-1> anr=<0|1>
//	inputprobe unread
//
// The GATE-TRACE handler starts one probe when the chooser's `input-stall` line arrives (at most once per
// inputProbeEvery) and writes the answer into gate.log as the closed verbs inputprobe-*. The handler replies OK
// before the probe starts, so a slow or failed probe never delays the chooser.
//
// ⚠ ONLY INTEGERS LEAVE THIS FILE. The dump holds every window title, package, channel name and queued event of the
// device, and a gate report renders on screen at the gate. The parser matches the gate by inputProbeGateWindow and
// never prints it, nor any other text of the dump.
//
// THE FORMAT (AOSP frameworks/native/services/inputflinger/dispatcher): InputDispatcher::dump writes
// "Input Dispatcher State:" and dumpDispatchStateLocked, and later, when an ANR happened since boot, "Input Dispatcher
// State at time of last ANR:" (updateLastAnrStateLocked: "  ANR:", "    Window: <label>", then a second
// dumpDispatchStateLocked). FocusResolver::dumpFocusedWindows writes "  FocusedWindows:" and one
// "    displayId=<n>, name='<window>'" per display, or "  FocusedWindows: <none>". The connection list is
// "  Connections:" with one "    <fd>: channelName='<window>', status=.., monitor=.., responsive=.." per connection
// (no windowName field: the channel of a window is named for the window), each followed by
// "      OutboundQueue: length=<n>" or "      OutboundQueue: <empty>" and the same for WaitQueue, dumpQueue's entries
// "        <event>, seq=<n>, targetFlags=.., age=<n>ms[, wait=<n>ms]" or "        <skipped <n> entries>", and, when the
// connection's InputState is not empty, one "      InputState: .." line. The source this parser follows is the
// LineageOS lineage-21.0 (Android 14) copy of InputDispatcher.cpp and FocusResolver.cpp.
//
// ANDROID 17 (GrapheneOS 2026110200 and 2026121600, ConnectionManager::dump; NWP-20261224-34) writes "isFocusMonitor="
// where Android 14 writes "monitor=", and writes a queue only when it holds something: no line means an empty queue.
// So that a dump cut off right behind the gate's connection cannot read as "both queues empty", this form counts only
// when a later line of the dispatcher state follows the connection list, as the real dump always has.
// The fixtures in testdata/inputprobe are synthetic.

import (
	"bufio"
	"io"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// inputProbeGateWindow is the gate's window tag: the second word of its input window name ("<hex> <tag>"). It is only
// ever compared, never printed.
const inputProbeGateWindow = "com.nowhere.chooser/com.nowhere.chooser.ChooserActivity"

// inputProbeMaxBytes bounds the dump the verb reads. A longer dump is unread: a cut-off dump must not read as "no gate".
const inputProbeMaxBytes = 8 << 20

// inputProbeMaxLine bounds one line of the dump. A longer line is unread.
const inputProbeMaxLine = 64 << 10

// The caps of the reply's numbers: a queue count at 99, an age at 10 minutes.
const (
	inputProbeCountCap = 99
	inputProbeAgeCap   = 600000
)

// inputProbeUnread is the reply for a dump the parser cannot read.
const inputProbeUnread = "inputprobe unread"

var (
	inputProbeConnRE  = regexp.MustCompile(`^    -?[0-9]+: channelName='(.*)', status=[A-Z_]+, (monitor|isFocusMonitor)=(true|false), responsive=(true|false)$`)
	inputProbeFocusRE = regexp.MustCompile(`^    displayId=(-?[0-9]+), name='(.*)'$`)
	inputProbeQueueRE = regexp.MustCompile(`^      (OutboundQueue|WaitQueue): (<empty>|length=([0-9]+))$`)
	inputProbeAgeRE   = regexp.MustCompile(`, age=([0-9]+)ms(,|$)`)
)

// inputProbeIsGate says whether an input window name is the gate's: "<hex> <inputProbeGateWindow>", nothing more.
func inputProbeIsGate(window string) bool {
	hash, tag, ok := strings.Cut(window, " ")
	if !ok || tag != inputProbeGateWindow || hash == "" {
		return false
	}
	for _, c := range hash {
		if !strings.ContainsRune("0123456789abcdef", c) {
			return false
		}
	}
	return true
}

// inputProbeCapped reads a run of digits, saturated at max, so a huge value can never overflow.
func inputProbeCapped(s string, max int) (int, bool) {
	if s == "" {
		return 0, false
	}
	n := 0
	for _, c := range s {
		if c < '0' || c > '9' {
			return 0, false
		}
		if n < max {
			n = n*10 + int(c-'0')
		}
	}
	if n > max {
		n = max
	}
	return n, true
}

// inputProbeConn is one gate connection of the dump.
type inputProbeConn struct {
	window              string
	responsive          bool
	outSeen, waitSeen   bool
	emptyUnsaid         bool // the Android 17 form: an empty queue has no line
	outq, waitq, oldest int
}

// parseInputDump reduces `dumpsys input` to the verb's one line. See the file comment for the format.
func parseInputDump(lines []string) string {
	start := -1
	for i, l := range lines {
		if l == "Input Dispatcher State:" {
			if start >= 0 {
				return inputProbeUnread // two dispatcher states: not a dump this parser knows
			}
			start = i
		}
	}
	if start < 0 {
		return inputProbeUnread
	}
	var (
		focusSeen, connsSeen bool
		connsEnded           bool // a later line of the dispatcher state follows the connection list
		focusWin             string
		focusAny             bool
		gates                []*inputProbeConn
		cur                  *inputProbeConn // the gate connection the queue lines belong to; nil for another
		queue                string          // "out" or "wait" while dumpQueue's entries of cur follow
		section              string
	)
	i := start + 1
	for ; i < len(lines); i++ {
		l := lines[i]
		if l == "" {
			continue
		}
		if l[0] != ' ' {
			break // the next top-level section: the dispatcher state ends here
		}
		if strings.HasPrefix(l, "  ") && !strings.HasPrefix(l, "   ") {
			if section == "conns" {
				connsEnded = true
			}
			section, cur, queue = "", nil, ""
			switch strings.TrimSpace(l) {
			case "FocusedWindows: <none>":
				focusSeen = true
			case "FocusedWindows:":
				focusSeen, section = true, "focus"
			case "Connections: <none>":
				connsSeen = true
			case "Connections:":
				connsSeen, section = true, "conns"
			}
			continue
		}
		switch section {
		case "focus":
			m := inputProbeFocusRE.FindStringSubmatch(l)
			if m == nil {
				return inputProbeUnread
			}
			if m[1] == "0" {
				if focusAny {
					return inputProbeUnread // two focused windows on display 0
				}
				focusAny, focusWin = true, m[2]
			}
		case "conns":
			if strings.HasPrefix(l, "    ") && !strings.HasPrefix(l, "     ") {
				m := inputProbeConnRE.FindStringSubmatch(l)
				if m == nil {
					return inputProbeUnread
				}
				cur, queue = nil, ""
				if inputProbeIsGate(m[1]) && m[3] == "false" {
					cur = &inputProbeConn{window: m[1], responsive: m[4] == "true", oldest: -1, emptyUnsaid: m[2] == "isFocusMonitor"}
					gates = append(gates, cur)
				}
				continue
			}
			if cur == nil {
				continue // another connection's queues
			}
			if strings.HasPrefix(l, "      InputState: ") {
				queue = "" // the connection's InputState: no queue entry follows it
				continue
			}
			if strings.HasPrefix(l, "      ") && !strings.HasPrefix(l, "       ") {
				m := inputProbeQueueRE.FindStringSubmatch(l)
				if m == nil {
					return inputProbeUnread
				}
				n := 0
				if m[3] != "" {
					n, _ = inputProbeCapped(m[3], inputProbeCountCap)
				}
				if m[1] == "WaitQueue" {
					cur.waitSeen, cur.waitq, queue = true, n, "wait"
				} else {
					cur.outSeen, cur.outq, queue = true, n, "out"
				}
				continue
			}
			if queue != "" && strings.HasPrefix(l, "        ") {
				if m := inputProbeAgeRE.FindStringSubmatch(l); m != nil {
					if age, ok := inputProbeCapped(m[1], inputProbeAgeCap); ok && age > cur.oldest {
						cur.oldest = age
					}
				}
			}
		}
	}
	if !focusSeen || !connsSeen || len(gates) > 1 {
		return inputProbeUnread
	}
	focus := 0
	if focusAny {
		focus = 2
		if inputProbeIsGate(focusWin) {
			focus = 1
		}
	}
	if len(gates) == 0 {
		return "inputprobe focus=" + strconv.Itoa(focus) + " conn=0 waitq=0 outq=0 oldest=-1 anr=0"
	}
	g := gates[0]
	if (!g.outSeen || !g.waitSeen) && !(g.emptyUnsaid && connsEnded) {
		return inputProbeUnread
	}
	conn := 1
	if !g.responsive {
		conn = 2
	}
	anr := 0
	if inputProbeLastAnrIsGate(lines[i:], g.window) {
		anr = 1
	}
	return "inputprobe focus=" + strconv.Itoa(focus) + " conn=" + strconv.Itoa(conn) +
		" waitq=" + strconv.Itoa(g.waitq) + " outq=" + strconv.Itoa(g.outq) +
		" oldest=" + strconv.Itoa(g.oldest) + " anr=" + strconv.Itoa(anr)
}

// inputProbeLastAnrIsGate says whether the dump's last ANR names THIS gate window. updateLastAnrStateLocked writes the
// label getApplicationWindowLabel gives: the window name, or "<application> - <window name>". The window name carries
// the window's own hash, so an ANR of an earlier gate window or of another app does not match.
func inputProbeLastAnrIsGate(rest []string, window string) bool {
	in := false
	for _, l := range rest {
		if l == "Input Dispatcher State at time of last ANR:" {
			in = true
			continue
		}
		if !in {
			continue
		}
		if l != "" && l[0] != ' ' {
			return false
		}
		if label, ok := strings.CutPrefix(l, "    Window: "); ok {
			return label == window || strings.HasSuffix(label, " - "+window)
		}
	}
	return false
}

// inputProbeLine is the `inputprobe` verb: at most inputProbeMaxBytes of the dump on r, one line back.
func inputProbeLine(r io.Reader) string {
	sc := bufio.NewScanner(io.LimitReader(r, inputProbeMaxBytes+1))
	sc.Buffer(make([]byte, 0, 64<<10), inputProbeMaxLine)
	var lines []string
	total := 0
	for sc.Scan() {
		total += len(sc.Bytes()) + 1
		if total > inputProbeMaxBytes {
			return inputProbeUnread
		}
		lines = append(lines, strings.TrimRight(sc.Text(), "\r"))
	}
	if sc.Err() != nil {
		return inputProbeUnread // a line over inputProbeMaxLine, or a read error
	}
	return parseInputDump(lines)
}

// inputProbeReplyRE is the whole measured reply.
var inputProbeReplyRE = regexp.MustCompile(`^inputprobe focus=([012]) conn=([012]) waitq=([0-9]{1,2}) outq=([0-9]{1,2}) oldest=(-1|[0-9]{1,6}) anr=([01])$`)

// inputProbeGateLine is one gate.log line of a probe's answer.
type inputProbeGateLine struct {
	verb, key string
	val       int
}

// inputProbeGateLines turns the worker's reply into gate.log lines. No byte of the reply reaches gate.log: a measured
// reply gives six verbs with an integer each, `inputprobe unread` and every other reply inputprobe-unread, and an ERR
// reply (ERR-READ, ERR-WORKER-BUSY, ERR-TIMEOUT, ERR-LANE) inputprobe-err.
func inputProbeGateLines(reply string) []inputProbeGateLine {
	reply = strings.TrimSpace(reply)
	if strings.HasPrefix(reply, "ERR") {
		return []inputProbeGateLine{{verb: "inputprobe-err"}}
	}
	m := inputProbeReplyRE.FindStringSubmatch(reply)
	if m == nil {
		return []inputProbeGateLine{{verb: "inputprobe-unread"}}
	}
	v := make([]int, 7)
	for k := 1; k <= 6; k++ {
		n, err := strconv.Atoi(m[k])
		if err != nil {
			return []inputProbeGateLine{{verb: "inputprobe-unread"}}
		}
		v[k] = n
	}
	if v[5] > inputProbeAgeCap {
		return []inputProbeGateLine{{verb: "inputprobe-unread"}}
	}
	return []inputProbeGateLine{
		{"inputprobe-focus", "fields", v[1]},
		{"inputprobe-conn", "fields", v[2]},
		{"inputprobe-waitq", "fields", v[3]},
		{"inputprobe-outq", "fields", v[4]},
		{"inputprobe-oldest", "ms", v[5]},
		{"inputprobe-anr", "fields", v[6]},
	}
}

// inputProbeEvery is the least time between two probe starts.
const inputProbeEvery = 60 * time.Second

// inputProbeEnabled lets the package's tests keep a stray input-stall trace off the RO lane (input_probe_test.go).
var inputProbeEnabled = true

// inputProbeNow is the bound's clock; tests replace it.
var inputProbeNow = time.Now

// inputProbeRunner is the RO-lane request; tests replace it. No profile, no passphrase and no uid: the gate is user 0.
// workerWaitCap bounds the wait for the lane, and roamd's `timeout 5` bounds the dump.
var inputProbeRunner = func(dest string) string {
	return triggerRoamWorker(dest, "inputprobe", "", "", "", "", nil)
}

var (
	inputProbeMu      sync.Mutex
	inputProbeLast    time.Time
	inputProbeStarted bool // a probe has started since the daemon did
	inputProbeBusy    bool // a probe runs now
)

// inputProbeOnTrace starts one probe for a GATE-TRACE line, through goSafe, and returns at once. Only the verb
// `input-stall` starts one, at most once per inputProbeEvery and never while one runs. A start that fails still
// uses the 60 s. It reports whether it started one.
func inputProbeOnTrace(dest, verb string) bool {
	if verb != "input-stall" || !inputProbeEnabled {
		return false
	}
	inputProbeMu.Lock()
	now := inputProbeNow()
	if d := now.Sub(inputProbeLast); inputProbeBusy || (inputProbeStarted && d >= 0 && d < inputProbeEvery) {
		inputProbeMu.Unlock()
		return false
	}
	inputProbeStarted, inputProbeBusy, inputProbeLast = true, true, now
	inputProbeMu.Unlock()
	goSafe("gate-inputprobe", func() {
		defer func() {
			inputProbeMu.Lock()
			inputProbeBusy = false
			inputProbeMu.Unlock()
		}()
		for _, l := range inputProbeGateLines(inputProbeRunner(dest)) {
			gateLog(l.verb, l.key, l.val)
		}
	})
	return true
}
