package main

// wifirecovery -- how the phone's Wi-Fi came back after a user switch, as one line of integers (NWP-20261217-17).
//
// WHY THIS EXISTS. docs/backlog.md section B, "After a user switch on husky 0.5.61, Wi-Fi rejoined its network with
// no internet for minutes ...": the platform switches Wi-Fi off and on at every user switch (NWP-20261122-30), and on
// husky the network then stayed without internet for minutes while the router still answered ARP. The evidence that
// names the failing side is in four reads only the worker's domain may run. roamd's read-only `wifirecovery` op runs
// this verb, which reads them under one deadline and prints ONE closed line:
//
//	wifirecovery status=S sw=N valid=N vr=V ping=P arp=A auto=U dns=N http=N https=N
//
// Every value is a decimal integer and -1 is "unavailable" in every field. status: 1 complete, 2 partial, -1 unread.
// sw: ms from since_ms to the first platform user-switch record in [since, until]. valid: ms from that switch to the
// next VALIDATED record of a Wi-Fi network (before the next switch, inside the window). vr: the Wi-Fi network current
// at until_ms, 0 observed not validated, 1 validated. ping: one ICMP echo to the Wi-Fi default route's gateway, sent
// ONLY when vr=0: 0 no reply, 1 reply. arp: that gateway's neighbour entry, 0 failed or incomplete, 1 reachable,
// 2 stale, 3 another recognised state. auto: the last connected Wi-Fi configuration, 0 autojoin enabled, 1 disabled.
// dns/http/https: the explicit failed validation probes of each type on Wi-Fi in [since, until]. A recognised absence
// inside a covered window is 0; evidence that was not read, not covered or not recognised is -1, never 0.
//
// ⚠ ONLY INTEGERS LEAVE THIS FILE. The dumps hold SSIDs, BSSIDs, MAC and IP addresses, packages and user ids. The
// parser keeps network ids and the router's address in memory, to join records and to address the one ping, and
// prints neither. Raw output stays in memory and is never written to a file; command stderr is discarded.
//
// THE FORMAT IS SYNTHETIC. No device capture exists: testdata/wifirecovery/README.md describes the sections this
// parser reads, built from the backlog rows' quoted lines, and the match against a real lynx and husky dump is device
// proof debt. Every section is closed (a header, records, an end line); a section that is missing, cut off, repeated
// or holds a line of another shape is unread, so a field derived from it is -1 and status is 2. Timestamps carry a
// year (read in the request's zone) or are epoch ms; a year-less stamp is unread. Validation probe results come from
// `dumpsys connectivity`'s validation log section only: `dumpsys network_stack` is NOT read (that would need another
// service find), so a dump without that section prints dns=-1 http=-1 https=-1.

import (
	"bytes"
	"context"
	"errors"
	"os/exec"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// wrNone is the value of every unavailable field.
const wrNone = -1

// wifiRecoveryDeadline bounds the whole verb: the four reads and the one optional ping. roamd's `timeout 8` is above it.
var wifiRecoveryDeadline = 6 * time.Second

// wifiRecoveryMaxBytes bounds one read's output. A longer output is unread: a cut dump must not read as an absence.
var wifiRecoveryMaxBytes = 16 << 20

// The four reads, argv exactly so. Each carries its own `timeout`, below the verb's deadline.
var (
	wrArgvWifi  = []string{"timeout", "5", "dumpsys", "wifi"}
	wrArgvConn  = []string{"timeout", "5", "dumpsys", "connectivity"}
	wrArgvRoute = []string{"timeout", "2", "ip", "route", "show", "table", "all"}
	wrArgvNeigh = []string{"timeout", "2", "ip", "neigh", "show"}
)

// wifiRecoveryPingArgv is the one ICMP echo to the router: one packet, two seconds for its reply.
func wifiRecoveryPingArgv(router string) []string {
	return []string{"timeout", "3", "ping", "-c", "1", "-W", "2", router}
}

// wrRun is one command's outcome. ran: the command started and exited; code: its exit status (-1 on a signal);
// over: its output passed wifiRecoveryMaxBytes; cut: the verb's deadline expired before it ended.
type wrRun struct {
	out  []byte
	code int
	ran  bool
	over bool
	cut  bool
}

// wrLimitBuf keeps at most max bytes and records an overflow.
type wrLimitBuf struct {
	buf  bytes.Buffer
	max  int
	over bool
}

func (b *wrLimitBuf) Write(p []byte) (int, error) {
	if b.buf.Len()+len(p) > b.max {
		b.over = true
		return len(p), nil
	}
	return b.buf.Write(p)
}

// wifiRecoveryRunner runs one argv under ctx; tests replace it. The command and every process it starts share one
// process group, which ctx's expiry kills; WaitDelay makes Wait return even when a descendant holds the pipe.
var wifiRecoveryRunner = func(ctx context.Context, argv []string) wrRun {
	cmd := exec.CommandContext(ctx, argv[0], argv[1:]...)
	out := &wrLimitBuf{max: wifiRecoveryMaxBytes}
	cmd.Stdout = out // stderr and stdin stay nil: /dev/null
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	cmd.WaitDelay = 500 * time.Millisecond
	err := cmd.Run()
	r := wrRun{out: out.buf.Bytes(), over: out.over, cut: ctx.Err() != nil}
	var ee *exec.ExitError
	switch {
	case err == nil:
		r.ran = true
	case errors.As(err, &ee):
		r.ran, r.code = true, ee.ExitCode()
	}
	return r
}

// wrUsable says whether a read can be parsed: it ran to exit 0 inside the deadline, under the size bound, and its
// output is empty or ends with a newline (a cut last line is unread).
func wrUsable(r wrRun) bool {
	return r.ran && r.code == 0 && !r.over && !r.cut && (len(r.out) == 0 || r.out[len(r.out)-1] == '\n')
}

func wrLines(out []byte) []string {
	s := strings.TrimSuffix(string(out), "\n")
	if s == "" {
		return nil
	}
	ls := strings.Split(s, "\n")
	for i := range ls {
		ls[i] = strings.TrimRight(ls[i], "\r")
	}
	return ls
}

// The synthetic section headers and end lines (testdata/wifirecovery/README.md).
const (
	wrSwitchHead = "WifiSettingsConfigStore user switch log (Nowhere synthetic):"
	wrSwitchEnd  = "end of user switch log"
	wrConfigHead = "WifiConfigManager configured networks (Nowhere synthetic):"
	wrConfigEnd  = "end of configured networks"
	wrEventHead  = "Network event log (Nowhere synthetic):"
	wrEventEnd   = "end of network event log"
	wrProbeHead  = "Validation logs (Nowhere synthetic):"
	wrProbeEnd   = "end of validation logs"
)

// wrSection returns the lines between head and end. ok is false when head is missing or repeated or end is missing.
func wrSection(lines []string, head, end string) ([]string, bool) {
	start := -1
	for i, l := range lines {
		if l == head {
			if start >= 0 {
				return nil, false
			}
			start = i
		}
	}
	if start < 0 {
		return nil, false
	}
	for j := start + 1; j < len(lines); j++ {
		if lines[j] == end {
			return lines[start+1 : j], true
		}
	}
	return nil, false
}

var (
	wrRecRE     = regexp.MustCompile(`^  ([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}|[0-9]{10,16}) (\S.*)$`)
	wrCalRE     = regexp.MustCompile(`^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}$`)
	wrEpochRE   = regexp.MustCompile(`^[0-9]{10,16}$`)
	wrSwitchRE  = regexp.MustCompile(`^Handling user switch for [0-9]+$`)
	wrSwOtherRE = regexp.MustCompile(`^(WIFI_DISABLED|WIFI_ENABLED|setting wifi state to: [0-9]+)$`)
	wrEventRE   = regexp.MustCompile(`^netId=([0-9]+) transports=([A-Z_|]+) event=([A-Z_]+)$`)
	wrProbeRE   = regexp.MustCompile(`^netId=([0-9]+) probe=([A-Z_]+) result=([A-Z_]+)$`)
	wrConfigRE  = regexp.MustCompile(`^  networkId=[0-9]+ (.*) lastConnected=([^=]+) allowAutojoin=(true|false)$`)
	wrZoneRE    = regexp.MustCompile(`^[+-][0-9]{4}$`)
	wrRouteRE   = regexp.MustCompile(`^default via ([0-9.]+) dev (wlan[0-9]+)( .*)?$`)
)

// The connectivity events the parser knows. Any other event name makes the event log unread.
var wrEvents = map[string]bool{
	"CONNECTED": true, "VALIDATED": true, "NOT_VALIDATED": true, "PARTIAL_CONNECTIVITY": true, "CAPTIVE_PORTAL": true,
	"DISCONNECTED": true, "NETWORK_STATUS_UNWANTED_VALIDATION_FAILED": true, "NETWORK_STATUS_UNWANTED_DISABLE_AUTOJOIN": true,
}

// The validation probes and results the parser knows. Only FAIL of DNS, HTTP and HTTPS is counted.
var (
	wrProbes  = map[string]int{"DNS": 0, "HTTP": 1, "HTTPS": 2, "FALLBACK": -1, "PRIVDNS": -1}
	wrResults = map[string]bool{"FAIL": true, "SUCCESS": true, "PORTAL": true, "PARTIAL": true}
)

// wrTime reads a record's timestamp: a calendar time with a year, in the request's zone, or epoch ms.
func wrTime(s string, zone *time.Location) (int64, bool) {
	if wrEpochRE.MatchString(s) {
		n, err := strconv.ParseInt(s, 10, 64)
		return n, err == nil
	}
	if !wrCalRE.MatchString(s) {
		return 0, false
	}
	t, err := time.ParseInLocation("2006-01-02 15:04:05.000", s, zone)
	if err != nil {
		return 0, false
	}
	return t.UnixMilli(), true
}

type wrRec struct {
	ts int64
	ev string
}

// wrHist is one history section: its records, deduplicated and in time order, and whether it was read.
type wrHist struct {
	recs   []wrRec
	ok     bool
	oldest int64
}

// wrHistory reads a history section. An identical (timestamp, event) record counts once: the section is the source.
func wrHistory(lines []string, head, end string, zone *time.Location) wrHist {
	body, ok := wrSection(lines, head, end)
	if !ok {
		return wrHist{}
	}
	h := wrHist{ok: true}
	seen := map[wrRec]bool{}
	for _, l := range body {
		m := wrRecRE.FindStringSubmatch(l)
		if m == nil {
			return wrHist{}
		}
		ts, ok := wrTime(m[1], zone)
		if !ok {
			return wrHist{}
		}
		r := wrRec{ts, m[2]}
		if seen[r] {
			continue
		}
		seen[r] = true
		h.recs = append(h.recs, r)
	}
	sort.SliceStable(h.recs, func(i, j int) bool { return h.recs[i].ts < h.recs[j].ts })
	if len(h.recs) > 0 {
		h.oldest = h.recs[0].ts
	}
	return h
}

// wrCovered says whether a history section reaches back to since: it was read and its oldest record is not after it.
func wrCovered(h wrHist, since int64) bool {
	return h.ok && len(h.recs) > 0 && h.oldest <= since
}

type wrpEvent struct {
	net, transports, event string
}

// wrEventsOf reads the event log's records; ok is false when one is not of the known shape.
func wrEventsOf(h wrHist) ([]int64, []wrpEvent, bool) {
	ts := make([]int64, 0, len(h.recs))
	evs := make([]wrpEvent, 0, len(h.recs))
	for _, r := range h.recs {
		m := wrEventRE.FindStringSubmatch(r.ev)
		if m == nil || !wrEvents[m[3]] {
			return nil, nil, false
		}
		ts = append(ts, r.ts)
		evs = append(evs, wrpEvent{m[1], m[2], m[3]})
	}
	return ts, evs, true
}

// wrSwitchesOf checks the switch log's records: false when one is neither a switch nor a known Wi-Fi state record.
// An unknown record could be a switch in a new format, so it makes the whole log unread, never skipped.
func wrSwitchesOf(h wrHist) bool {
	for _, r := range h.recs {
		if !wrSwitchRE.MatchString(r.ev) && !wrSwOtherRE.MatchString(r.ev) {
			return false
		}
	}
	return true
}

// wrFields is the reply.
type wrFields struct {
	status, sw, valid, vr, ping, arp, auto, dns, http, https int
}

func wrAllNone() wrFields {
	return wrFields{wrNone, wrNone, wrNone, wrNone, wrNone, wrNone, wrNone, wrNone, wrNone, wrNone}
}

func wifiRecoveryFormat(f wrFields) string {
	return "wifirecovery status=" + strconv.Itoa(f.status) + " sw=" + strconv.Itoa(f.sw) +
		" valid=" + strconv.Itoa(f.valid) + " vr=" + strconv.Itoa(f.vr) + " ping=" + strconv.Itoa(f.ping) +
		" arp=" + strconv.Itoa(f.arp) + " auto=" + strconv.Itoa(f.auto) + " dns=" + strconv.Itoa(f.dns) +
		" http=" + strconv.Itoa(f.http) + " https=" + strconv.Itoa(f.https)
}

// wrArgs reads the verb's arguments: two decimal epoch-ms bounds, since <= until, and a +hhmm zone.
func wrArgs(args []string) (since, until int64, zone *time.Location, ok bool) {
	if len(args) != 3 {
		return 0, 0, nil, false
	}
	for _, a := range args[:2] {
		if a == "" || len(a) > 18 || strings.Trim(a, "0123456789") != "" {
			return 0, 0, nil, false
		}
	}
	since, _ = strconv.ParseInt(args[0], 10, 64)
	until, _ = strconv.ParseInt(args[1], 10, 64)
	if since > until || !wrZoneRE.MatchString(args[2]) {
		return 0, 0, nil, false
	}
	hh, _ := strconv.Atoi(args[2][1:3])
	mm, _ := strconv.Atoi(args[2][3:5])
	if hh > 14 || mm > 59 {
		return 0, 0, nil, false
	}
	off := hh*3600 + mm*60
	if args[2][0] == '-' {
		off = -off
	}
	return since, until, time.FixedZone("", off), true
}

// wifiRecoveryLine is the `wifirecovery <since_ms> <until_ms> <zone>` verb.
func wifiRecoveryLine(args []string) string {
	since, until, zone, ok := wrArgs(args)
	if !ok {
		return wifiRecoveryFormat(wrAllNone())
	}
	ctx, cancel := context.WithTimeout(context.Background(), wifiRecoveryDeadline)
	defer cancel()
	argvs := [][]string{wrArgvWifi, wrArgvConn, wrArgvRoute, wrArgvNeigh}
	reads := make([]wrRun, len(argvs))
	var wg sync.WaitGroup
	for i := range argvs {
		wg.Add(1)
		goSafe("wifirecovery-read", func() {
			defer wg.Done()
			r := wifiRecoveryRunner(ctx, argvs[i])
			if ctx.Err() != nil {
				r.cut = true
			}
			reads[i] = r
		})
	}
	wg.Wait()
	f := wifiRecoveryReduce(ctx, reads, since, until, zone)
	return wifiRecoveryFormat(f) // the one measured reply
}

// wifiRecoveryReduce turns the four reads into the reply, and sends the one ping when the evidence calls for it.
func wifiRecoveryReduce(ctx context.Context, reads []wrRun, since, until int64, zone *time.Location) wrFields {
	f := wrAllNone()
	usable := make([]bool, len(reads))
	anyRead, anyCut, partial := false, false, false
	for i, r := range reads {
		usable[i] = wrUsable(r)
		anyRead = anyRead || usable[i]
		anyCut = anyCut || r.cut
		partial = partial || !usable[i]
	}
	if !anyRead {
		if anyCut {
			f.status = 2 // a read cut by the deadline makes the reply partial, never unread
		}
		return f
	}
	var wifi, conn []string
	if usable[0] {
		wifi = wrLines(reads[0].out)
	}
	if usable[1] {
		conn = wrLines(reads[1].out)
	}

	// sw: the first platform user switch in the window; the next one bounds valid.
	anchor, next := int64(-1), int64(-1)
	sw := wrHistory(wifi, wrSwitchHead, wrSwitchEnd, zone)
	if wrSwitchesOf(sw) && wrCovered(sw, since) {
		for _, r := range sw.recs {
			if r.ts < since || r.ts > until || !wrSwitchRE.MatchString(r.ev) {
				continue
			}
			if anchor < 0 {
				anchor = r.ts
			} else if r.ts > anchor {
				next = r.ts
				break
			}
		}
		if anchor >= 0 {
			f.sw = int(anchor - since)
		}
	} else if usable[0] {
		partial = true
	}

	// valid and vr: the network event log, Wi-Fi networks only (transports exactly WIFI: no cellular, no VPN).
	evh := wrHistory(conn, wrEventHead, wrEventEnd, zone)
	ets, evs, evOK := wrEventsOf(evh)
	evCovered := evOK && wrCovered(evh, since)
	if evCovered {
		if anchor >= 0 {
			for k, e := range evs {
				if e.event != "VALIDATED" || e.transports != "WIFI" || ets[k] < anchor || ets[k] > until || (next >= 0 && ets[k] >= next) {
					continue
				}
				f.valid = int(ets[k] - anchor)
				break
			}
		}
		type wrState struct{ validated bool }
		cur := map[string]*wrState{}
		for k, e := range evs {
			if ets[k] > until || e.transports != "WIFI" {
				continue
			}
			st := cur[e.net]
			switch e.event {
			case "CONNECTED":
				cur[e.net] = &wrState{validated: false}
			case "DISCONNECTED":
				delete(cur, e.net)
			case "VALIDATED":
				if st != nil {
					st.validated = true
				}
			case "NOT_VALIDATED", "PARTIAL_CONNECTIVITY", "CAPTIVE_PORTAL", "NETWORK_STATUS_UNWANTED_VALIDATION_FAILED":
				if st != nil {
					st.validated = false
				}
			}
		}
		if len(cur) == 1 {
			for _, st := range cur {
				f.vr = 0
				if st.validated {
					f.vr = 1
				}
			}
		}
	} else if usable[1] {
		partial = true
	}

	// dns/http/https: the validation log, joined to the event log by network id.
	ph := wrHistory(conn, wrProbeHead, wrProbeEnd, zone)
	if evCovered && wrCovered(ph, since) {
		trans := map[string]string{}
		for _, e := range evs {
			if t, seen := trans[e.net]; seen && t != e.transports {
				trans[e.net] = "" // one id, two transports: unknown
				continue
			}
			trans[e.net] = e.transports
		}
		var counts [3]int
		known := true
		for _, r := range ph.recs {
			m := wrProbeRE.FindStringSubmatch(r.ev)
			if m == nil {
				known = false
				break
			}
			kind, kok := wrProbes[m[2]]
			if !kok || !wrResults[m[3]] {
				known = false
				break
			}
			if r.ts < since || r.ts > until || m[3] != "FAIL" || kind < 0 {
				continue
			}
			t, seen := trans[m[1]]
			if !seen || t == "" {
				known = false
				break
			}
			if t == "WIFI" {
				counts[kind]++
			}
		}
		if known {
			f.dns, f.http, f.https = counts[0], counts[1], counts[2]
		} else {
			partial = true
		}
	} else if usable[1] {
		partial = true
	}

	// auto: the configuration connected last at or before until.
	if body, ok := wrSection(wifi, wrConfigHead, wrConfigEnd); ok {
		best, bestAuto, tie, bad := int64(-1), wrNone, false, false
		for _, l := range body {
			m := wrConfigRE.FindStringSubmatch(l)
			if m == nil {
				bad = true
				break
			}
			if m[2] == "never" {
				continue
			}
			ts, tok := wrTime(m[2], zone)
			if !tok {
				bad = true
				break
			}
			if ts > until {
				continue
			}
			a := 0
			if m[3] == "false" {
				a = 1
			}
			switch {
			case ts > best:
				best, bestAuto, tie = ts, a, false
			case ts == best:
				tie = true
			}
		}
		if bad {
			partial = true
		} else if best >= 0 && !tie {
			f.auto = bestAuto
		}
	} else if usable[0] {
		partial = true
	}

	// The router: the one Wi-Fi IPv4 default route's gateway, then its neighbour entry.
	router, dev := "", ""
	if usable[2] {
		gws := map[string]bool{}
		for _, l := range wrLines(reads[2].out) {
			if m := wrRouteRE.FindStringSubmatch(l); m != nil {
				gws[m[1]+" "+m[2]] = true
			}
		}
		if len(gws) == 1 {
			for k := range gws {
				gw, d, _ := strings.Cut(k, " ")
				if wrIPv4(gw) {
					router, dev = gw, d
				} else {
					partial = true // a gateway that is not a canonical IPv4 address: unrecognised
				}
			}
		}
	}
	if router != "" && usable[3] {
		hits := 0
		for _, l := range wrLines(reads[3].out) {
			fs := strings.Fields(l)
			if len(fs) < 4 || fs[0] != router || fs[1] != "dev" || fs[2] != dev {
				continue
			}
			hits++
			f.arp = wrArpState(fs[len(fs)-1])
		}
		if hits != 1 {
			f.arp = wrNone
		} else if f.arp == wrNone {
			partial = true // one entry, in a state this parser does not know
		}
	}

	// ping: ONE echo to the router, only when the current Wi-Fi network is observed not validated.
	if f.vr == 0 && router != "" && ctx.Err() == nil {
		pr := wifiRecoveryRunner(ctx, wifiRecoveryPingArgv(router))
		switch {
		case pr.ran && !pr.cut && pr.code == 0:
			f.ping = 1
		case pr.ran && !pr.cut && pr.code == 1:
			f.ping = 0
		default:
			partial = true
		}
	}

	f.status = 1
	if partial {
		f.status = 2
	}
	return f
}

// wrIPv4 says whether s is a dotted IPv4 address in its canonical form.
func wrIPv4(s string) bool {
	parts := strings.Split(s, ".")
	if len(parts) != 4 {
		return false
	}
	for _, p := range parts {
		n, err := strconv.Atoi(p)
		if err != nil || n < 0 || n > 255 || strconv.Itoa(n) != p {
			return false
		}
	}
	return true
}

// wrArpState maps a neighbour state to the reply's code.
func wrArpState(s string) int {
	switch s {
	case "FAILED", "INCOMPLETE":
		return 0
	case "REACHABLE":
		return 1
	case "STALE":
		return 2
	case "DELAY", "PROBE", "PERMANENT", "NOARP", "NONE":
		return 3
	}
	return wrNone
}
