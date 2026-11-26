package main

// NWP-20261217-17: the wifirecovery verb (wifi_recovery_probe.go) over the SYNTHETIC fixtures in
// testdata/wifirecovery (see its README.md). test-wifi-recovery-probe.sh runs these, plain and with --mutate.

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// The window of every case: 2026-11-23 01:27:00.000 to 01:33:00.000 UTC. The fixtures' switch is at 01:27:58.120.
const (
	wrTestSince = "1795397220000"
	wrTestUntil = "1795397580000"
)

// wrRealRunner is the production runner, kept before any case replaces it.
var wrRealRunner = wifiRecoveryRunner

func wrFixture(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", "wifirecovery", name))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// wrEdit replaces old with repl in s and fails the case when old is not there: an edit that does not apply proves nothing.
func wrEdit(t *testing.T, s, old, repl string) string {
	t.Helper()
	if !strings.Contains(s, old) {
		t.Fatalf("fixture edit did not apply: %q not found", old)
	}
	return strings.Replace(s, old, repl, -1)
}

// wrFake answers the four reads and the ping from memory, and records every argv.
type wrFake struct {
	mu        sync.Mutex
	outs      map[string]wrRun
	block     map[string]bool // these reads wait for the deadline
	cancelled map[string]bool
	pingCode  int
	calls     []string
}

func (fk *wrFake) run(ctx context.Context, argv []string) wrRun {
	key := strings.Join(argv, " ")
	fk.mu.Lock()
	fk.calls = append(fk.calls, key)
	r, ok := fk.outs[key]
	block := fk.block[key]
	code := fk.pingCode
	fk.mu.Unlock()
	if block {
		<-ctx.Done()
		fk.mu.Lock()
		fk.cancelled[key] = true
		fk.mu.Unlock()
		return wrRun{ran: true, code: -1, cut: true}
	}
	if strings.HasPrefix(key, "timeout 3 ping ") {
		return wrRun{ran: true, code: code}
	}
	if !ok {
		return wrRun{}
	}
	return r
}

func (fk *wrFake) pings() []string {
	fk.mu.Lock()
	defer fk.mu.Unlock()
	var p []string
	for _, c := range fk.calls {
		if strings.Contains(" "+c+" ", " ping ") {
			p = append(p, c)
		}
	}
	return p
}

func wrOK(s string) wrRun { return wrRun{out: []byte(s), ran: true} }

// wrpSetup installs a fake runner that answers the four reads with these outputs (exit 0) and the ping with exit 1.
func wrpSetup(t *testing.T, wifi, conn, route, neigh string) *wrFake {
	t.Helper()
	fk := &wrFake{
		outs: map[string]wrRun{
			strings.Join(wrArgvWifi, " "):  wrOK(wifi),
			strings.Join(wrArgvConn, " "):  wrOK(conn),
			strings.Join(wrArgvRoute, " "): wrOK(route),
			strings.Join(wrArgvNeigh, " "): wrOK(neigh),
		},
		block: map[string]bool{}, cancelled: map[string]bool{}, pingCode: 1,
	}
	oldRun, oldDeadline := wifiRecoveryRunner, wifiRecoveryDeadline
	wifiRecoveryRunner = fk.run
	t.Cleanup(func() { wifiRecoveryRunner, wifiRecoveryDeadline = oldRun, oldDeadline })
	return fk
}

func wrBase(t *testing.T) (wifi, conn, route, neigh string) {
	return wrFixture(t, "wifi-failed.txt"), wrFixture(t, "connectivity-failed.txt"), wrFixture(t, "route.txt"), wrFixture(t, "neigh.txt")
}

func wrLine(args ...string) string {
	if len(args) == 0 {
		args = []string{wrTestSince, wrTestUntil, "+0000"}
	}
	return wifiRecoveryLine(args)
}

const (
	wrWantFailed    = "wifirecovery status=1 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=3 http=1 https=2"
	wrWantRecovered = "wifirecovery status=1 sw=58120 valid=5780 vr=1 ping=-1 arp=1 auto=0 dns=0 http=0 https=0"
	wrWantNone      = "wifirecovery status=-1 sw=-1 valid=-1 vr=-1 ping=-1 arp=-1 auto=-1 dns=-1 http=-1 https=-1"
)

func wrCheck(t *testing.T, what, got, want string) {
	t.Helper()
	if got != want {
		t.Errorf("%s:\n got  %s\n want %s", what, got, want)
	}
}

// TestWifiRecoveryValidationNotConnected: only a VALIDATED record makes the current Wi-Fi network validated. CONNECTED,
// captive portal and partial connectivity do not, and WIFI_ENABLED in the switch log is not a validation.
func TestWifiRecoveryValidationNotConnected(t *testing.T) {
	wifi, conn, route, neigh := wrBase(t)
	wrpSetup(t, wifi, conn, route, neigh)
	wrCheck(t, "the failed fixtures", wrLine(), wrWantFailed)

	connected := wrEdit(t, conn, "  2026-11-23 01:28:33.600 netId=105 transports=WIFI event=NETWORK_STATUS_UNWANTED_VALIDATION_FAILED\n", "")
	connected = wrEdit(t, connected, "  2026-11-23 01:28:33.700 netId=105 transports=WIFI event=NETWORK_STATUS_UNWANTED_DISABLE_AUTOJOIN\n", "")
	wrpSetup(t, wifi, connected, route, neigh)
	wrCheck(t, "Wi-Fi CONNECTED only", wrLine(), wrWantFailed)

	for _, ev := range []string{"CAPTIVE_PORTAL", "PARTIAL_CONNECTIVITY", "NOT_VALIDATED"} {
		c := wrEdit(t, conn, "event=NETWORK_STATUS_UNWANTED_VALIDATION_FAILED", "event="+ev)
		wrpSetup(t, wifi, c, route, neigh)
		wrCheck(t, ev+" instead of the validation failure", wrLine(), wrWantFailed)
	}

	rwifi, rconn := wrFixture(t, "wifi-recovered.txt"), wrFixture(t, "connectivity-recovered.txt")
	wrpSetup(t, rwifi, rconn, route, neigh)
	wrCheck(t, "the recovered fixtures", wrLine(), wrWantRecovered)
}

// TestWifiRecoveryWindowNetwork: valid counts the first Wi-Fi VALIDATED after the switch, inside the window and before
// a later switch. A VALIDATED before the switch, of a cellular network or of a VPN over Wi-Fi, after until_ms or after
// the next switch does not count.
func TestWifiRecoveryWindowNetwork(t *testing.T) {
	wifi, conn, route, neigh := wrBase(t)
	// conn holds a Wi-Fi VALIDATED before the switch (104), and cellular and VPN-over-Wi-Fi VALIDATEDs after it.
	for _, must := range []string{"netId=104 transports=WIFI event=VALIDATED", "netId=101 transports=VPN|WIFI event=VALIDATED", "01:28:05.000 netId=100 transports=CELLULAR event=VALIDATED"} {
		if !strings.Contains(conn, must) {
			t.Fatalf("control: connectivity-failed.txt holds no %q", must)
		}
	}
	wrpSetup(t, wifi, conn, route, neigh)
	wrCheck(t, "pre-switch, cellular and VPN VALIDATEDs", wrLine(), wrWantFailed)

	rwifi, rconn := wrFixture(t, "wifi-recovered.txt"), wrFixture(t, "connectivity-recovered.txt")
	const v = "  2026-11-23 01:28:03.900 netId=105 transports=WIFI event=VALIDATED\n"

	late := wrEdit(t, rconn, v, "  2026-11-23 01:33:00.001 netId=105 transports=WIFI event=VALIDATED\n")
	wrpSetup(t, rwifi, late, route, neigh)
	wrCheck(t, "VALIDATED after until", wrLine(), "wifirecovery status=1 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=0 dns=0 http=0 https=0")

	cell := wrEdit(t, rconn, v, "  2026-11-23 01:28:03.900 netId=106 transports=CELLULAR event=VALIDATED\n")
	wrpSetup(t, rwifi, cell, route, neigh)
	wrCheck(t, "a cellular VALIDATED after the switch", wrLine(), "wifirecovery status=1 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=0 dns=0 http=0 https=0")

	vpn := wrEdit(t, rconn, v, "  2026-11-23 01:28:03.900 netId=107 transports=VPN|WIFI event=VALIDATED\n")
	wrpSetup(t, rwifi, vpn, route, neigh)
	wrCheck(t, "a VPN-over-Wi-Fi VALIDATED after the switch", wrLine(), "wifirecovery status=1 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=0 dns=0 http=0 https=0")

	second := wrEdit(t, rwifi, "  2026-11-23 01:27:58.830 WIFI_ENABLED\n", "  2026-11-23 01:27:58.830 WIFI_ENABLED\n  2026-11-23 01:28:03.800 Handling user switch for 11\n")
	wrpSetup(t, second, rconn, route, neigh)
	wrCheck(t, "VALIDATED after the next switch", wrLine(), "wifirecovery status=1 sw=58120 valid=-1 vr=1 ping=-1 arp=1 auto=0 dns=0 http=0 https=0")

	// A switch before since is not the anchor: the window starts after it.
	wrpSetup(t, rwifi, rconn, route, neigh)
	wrCheck(t, "the window opens after the switch", wrLine("1795397280000", wrTestUntil, "+0000"),
		"wifirecovery status=1 sw=-1 valid=-1 vr=1 ping=-1 arp=1 auto=0 dns=0 http=0 https=0")
}

// TestWifiRecoveryProbeUnavailable: evidence that is not there is -1, never 0; a recognised absence in a covered window is 0.
func TestWifiRecoveryProbeUnavailable(t *testing.T) {
	wifi, conn, route, neigh := wrBase(t)
	wrpSetup(t, wifi, conn, route, neigh)
	for _, args := range [][]string{
		{}, {wrTestSince, wrTestUntil}, {"x", wrTestUntil, "+0000"}, {wrTestSince, "1e12", "+0000"},
		{wrTestUntil, wrTestSince, "+0000"}, {"-1", wrTestUntil, "+0000"}, {wrTestSince, wrTestUntil, "0000"},
		{wrTestSince, wrTestUntil, "+2500"}, {wrTestSince, wrTestUntil, "+0060"}, {"9999999999999999999", "9999999999999999999", "+0000"},
		{wrTestSince, wrTestUntil, "+0000", "extra"},
	} {
		wrCheck(t, "args "+strings.Join(args, ","), wifiRecoveryLine(args), wrWantNone)
	}

	fk := wrpSetup(t, wifi, conn, route, neigh)
	for k := range fk.outs {
		fk.outs[k] = wrRun{ran: true, code: 1}
	}
	wrCheck(t, "every read failed", wrLine(), wrWantNone)

	fk = wrpSetup(t, wifi, conn, route, neigh)
	fk.outs[strings.Join(wrArgvWifi, " ")] = wrRun{ran: true, code: 1}
	wrCheck(t, "dumpsys wifi failed", wrLine(), "wifirecovery status=2 sw=-1 valid=-1 vr=0 ping=0 arp=1 auto=-1 dns=3 http=1 https=2")

	noSwitch := wrEdit(t, wifi, "WifiSettingsConfigStore user switch log (Nowhere synthetic):", "Some other log:")
	wrpSetup(t, noSwitch, conn, route, neigh)
	wrCheck(t, "no switch log section", wrLine(), "wifirecovery status=2 sw=-1 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=3 http=1 https=2")

	// An unknown switch-log record may be a switch in a new format: the log is unread, never skipped past.
	// Both shapes: the record replaces the switch the window starts at, and it sits between that switch and the
	// validation, where it could be the next switch that bounds valid.
	for _, c := range []struct{ name, old, new string }{
		{"switch record in an unknown format", "  2026-11-23 01:27:58.120 Handling user switch for 0\n", "  2026-11-23 01:27:58.120 UNRECOGNISED_SWITCH_RECORD\n"},
		{"unknown record after the switch", "  2026-11-23 01:27:58.830 WIFI_ENABLED\n", "  2026-11-23 01:27:58.830 WIFI_ENABLED\n  2026-11-23 01:28:00.000 User 11 switching (new format)\n"},
	} {
		wrpSetup(t, wrEdit(t, wifi, c.old, c.new), conn, route, neigh)
		wrCheck(t, c.name, wrLine(), "wifirecovery status=2 sw=-1 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=3 http=1 https=2")
	}

	noProbes := wrEdit(t, conn, "Validation logs (Nowhere synthetic):", "Other logs:")
	wrpSetup(t, wifi, noProbes, route, neigh)
	wrCheck(t, "no validation log section", wrLine(), "wifirecovery status=2 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=-1 http=-1 https=-1")

	noNeigh := wrEdit(t, neigh, "192.168.1.1 dev wlan0 lladdr f0:9f:c2:5a:6b:01 router REACHABLE\n", "")
	wrpSetup(t, wifi, conn, route, noNeigh)
	wrCheck(t, "no neighbour entry for the router", wrLine(), "wifirecovery status=1 sw=58120 valid=-1 vr=0 ping=0 arp=-1 auto=1 dns=3 http=1 https=2")

	// A covered window with no switch and no failed probe: sw is -1 (no anchor), the counts are a real 0.
	wrpSetup(t, wifi, conn, route, neigh)
	wrCheck(t, "covered window, nothing in it", wrLine("1795397400000", wrTestUntil, "+0000"),
		"wifirecovery status=1 sw=-1 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=0 http=0 https=0")
}

// TestWifiRecoveryProbeCounts: DNS, HTTP and HTTPS failures are counted apart, on Wi-Fi only, inside the window.
func TestWifiRecoveryProbeCounts(t *testing.T) {
	wifi, conn, route, neigh := wrBase(t)
	wrpSetup(t, wifi, conn, route, neigh)
	wrCheck(t, "the failed fixtures", wrLine(), wrWantFailed)

	extra := wrEdit(t, conn, "end of validation logs\n",
		"  2026-11-23 01:29:00.000 netId=105 probe=HTTP result=FAIL\n"+
			"  2026-11-23 01:29:00.100 netId=105 probe=PRIVDNS result=FAIL\n"+
			"  2026-11-23 01:29:00.200 netId=105 probe=HTTPS result=PORTAL\n"+
			"  2026-11-23 01:33:00.500 netId=105 probe=DNS result=FAIL\n"+
			"end of validation logs\n")
	wrpSetup(t, wifi, extra, route, neigh)
	wrCheck(t, "one more HTTP failure; PRIVDNS, PORTAL and after-until do not count", wrLine(),
		"wifirecovery status=1 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=3 http=2 https=2")

	unknown := wrEdit(t, conn, "end of validation logs\n", "  2026-11-23 01:29:00.000 netId=999 probe=DNS result=FAIL\nend of validation logs\n")
	wrpSetup(t, wifi, unknown, route, neigh)
	wrCheck(t, "a failure on a network the event log does not know", wrLine(),
		"wifirecovery status=2 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=-1 http=-1 https=-1")

	odd := wrEdit(t, conn, "probe=HTTP result=FAIL", "probe=HTTP3 result=FAIL")
	wrpSetup(t, wifi, odd, route, neigh)
	wrCheck(t, "an unknown probe type", wrLine(),
		"wifirecovery status=2 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=-1 http=-1 https=-1")
}

// TestWifiRecoveryPrivacy: the fixtures hold an SSID, BSSIDs, MACs, IPs, a package and user ids; the reply and stderr
// hold none of them, only the closed line of integers.
func TestWifiRecoveryPrivacy(t *testing.T) {
	wifi, conn, route, neigh := wrBase(t)
	all := wifi + conn + route + neigh
	private := []string{"Kestrel-Home-5G", "Corner-Cafe-Guest", "f0:9f:c2:5a:6b:7c", "da:a1:19:3e:44:01",
		"f0:9f:c2:5a:6b:01", "192.168.1.37", "192.168.1.1", "10.20.30.40", "com.example.private.wifitool", "user=11", "netId=105"}
	for _, p := range private {
		if !strings.Contains(all, p) {
			t.Fatalf("control: the fixtures hold no %q", p)
		}
	}
	closed := regexp.MustCompile(`^wifirecovery status=(-1|1|2) sw=(-1|[0-9]+) valid=(-1|[0-9]+) vr=(-1|0|1) ping=(-1|0|1) arp=(-1|[0-3]) auto=(-1|0|1) dns=(-1|[0-9]+) http=(-1|[0-9]+) https=(-1|[0-9]+)$`)

	oldErr := os.Stderr
	pr, pw, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	os.Stderr = pw
	var lines []string
	for _, pingCode := range []int{0, 1} {
		fk := wrpSetup(t, wifi, conn, route, neigh)
		fk.pingCode = pingCode
		lines = append(lines, wrLine())
	}
	wrpSetup(t, wrFixture(t, "wifi-recovered.txt"), wrFixture(t, "connectivity-recovered.txt"), route, neigh)
	lines = append(lines, wrLine())
	os.Stderr = oldErr
	pw.Close()
	stderr, _ := io.ReadAll(pr)
	pr.Close()

	for _, l := range lines {
		if !closed.MatchString(l) {
			t.Errorf("reply %q is not the closed line of integers", l)
		}
		for _, p := range private {
			if strings.Contains(l, p) {
				t.Errorf("reply %q holds %q", l, p)
			}
		}
	}
	if len(stderr) != 0 {
		t.Errorf("the verb wrote %d bytes to stderr: %q", len(stderr), stderr)
	}
}

// TestWifiRecoveryHistoryCoverage: a history section whose oldest record is after since_ms does not cover the window,
// so every field derived from it is -1 and status is 2.
func TestWifiRecoveryHistoryCoverage(t *testing.T) {
	wifi, conn, route, neigh := wrBase(t)
	lateSwitch := wrEdit(t, wifi, "  2026-11-23 01:12:56.004 Handling user switch for 0\n  2026-11-23 01:20:04.511 Handling user switch for 11\n  2026-11-23 01:20:04.530 WIFI_DISABLED\n  2026-11-23 01:20:05.240 WIFI_ENABLED\n", "")
	wrpSetup(t, lateSwitch, conn, route, neigh)
	wrCheck(t, "the switch log starts after since", wrLine(), "wifirecovery status=2 sw=-1 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=3 http=1 https=2")

	var kept []string
	for _, l := range strings.Split(conn, "\n") {
		if !strings.HasPrefix(l, "  2026-11-23 01:12:") && !strings.HasPrefix(l, "  2026-11-23 01:20:") {
			kept = append(kept, l)
		}
	}
	lateEvents := strings.Join(kept, "\n")
	if lateEvents == conn {
		t.Fatal("fixture edit did not apply")
	}
	wrpSetup(t, wifi, lateEvents, route, neigh)
	wrCheck(t, "the event and validation logs start after since", wrLine(), "wifirecovery status=2 sw=58120 valid=-1 vr=-1 ping=-1 arp=1 auto=1 dns=-1 http=-1 https=-1")

	lateProbes := wrEdit(t, conn, "  2026-11-23 01:20:08.000 netId=104 probe=DNS result=SUCCESS\n", "")
	wrpSetup(t, wifi, lateProbes, route, neigh)
	wrCheck(t, "the validation log starts after since", wrLine(), "wifirecovery status=2 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=-1 http=-1 https=-1")

	// The same logs cover a window that opens after their oldest record.
	wrpSetup(t, lateSwitch, conn, route, neigh)
	wrCheck(t, "a window the switch log covers", wrLine("1795397278120", wrTestUntil, "+0000"),
		"wifirecovery status=1 sw=0 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=3 http=1 https=2")
}

// TestWifiRecoveryDedup: an identical (section, timestamp, event) record counts once, in either timestamp form.
func TestWifiRecoveryDedup(t *testing.T) {
	wifi, conn, route, neigh := wrBase(t)
	const dns = "  2026-11-23 01:28:14.100 netId=105 probe=DNS result=FAIL\n"
	dup := wrEdit(t, conn, dns, dns+dns+"  1795397294100 netId=105 probe=DNS result=FAIL\n")
	const sw = "  2026-11-23 01:27:58.120 Handling user switch for 0\n"
	dupw := wrEdit(t, wifi, sw, sw+sw)
	wrpSetup(t, dupw, dup, route, neigh)
	wrCheck(t, "duplicated records", wrLine(), wrWantFailed)
}

// TestWifiRecoveryTimestamps: a stamp with a year is read in the request's zone, epoch ms is read as it is, and a
// year-less or impossible stamp makes its section unread.
func TestWifiRecoveryTimestamps(t *testing.T) {
	wifi, conn, route, neigh := wrBase(t)

	yearless := wrEdit(t, conn, "  2026-11-23 01:28:03.500 netId=105", "  11-23 01:28:03.500 netId=105")
	wrpSetup(t, wifi, yearless, route, neigh)
	wrCheck(t, "a year-less event stamp", wrLine(), "wifirecovery status=2 sw=58120 valid=-1 vr=-1 ping=-1 arp=1 auto=1 dns=-1 http=-1 https=-1")

	yearlessW := wrEdit(t, wifi, "  2026-11-23 01:27:58.120 Handling", "  11-23 01:27:58.120 Handling")
	wrpSetup(t, yearlessW, conn, route, neigh)
	wrCheck(t, "a year-less switch stamp", wrLine(), "wifirecovery status=2 sw=-1 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=3 http=1 https=2")

	impossible := wrEdit(t, wifi, "lastConnected=2026-11-20 09:00:00.000", "lastConnected=2026-02-30 09:00:00.000")
	wrpSetup(t, impossible, conn, route, neigh)
	wrCheck(t, "an impossible configuration stamp", wrLine(), "wifirecovery status=2 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=-1 dns=3 http=1 https=2")

	cal := regexp.MustCompile(`(?m)^  ([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}) `)
	epoch := func(s string) string {
		return cal.ReplaceAllStringFunc(s, func(m string) string {
			tm, err := time.ParseInLocation("2006-01-02 15:04:05.000", strings.TrimSpace(m), time.UTC)
			if err != nil {
				t.Fatal(err)
			}
			return "  " + strconv.FormatInt(tm.UnixMilli(), 10) + " "
		})
	}
	ew, ec := epoch(wifi), epoch(conn)
	if ew == wifi || ec == conn || strings.Contains(ec, " 2026-11-23 ") {
		t.Fatal("fixture edit did not apply")
	}
	wrpSetup(t, ew, ec, route, neigh)
	wrCheck(t, "epoch-ms stamps", wrLine(), wrWantFailed)

	// The same wall-clock stamps in +0100 are one hour earlier.
	wrpSetup(t, wifi, conn, route, neigh)
	wrCheck(t, "stamps read in +0100", wrLine("1795393620000", "1795393980000", "+0100"), wrWantFailed)
	wrCheck(t, "stamps read in -0130", wrLine("1795402620000", "1795402980000", "-0130"), wrWantFailed)
}

// TestWifiRecoveryPingOnce: at most ONE ping, to the Wi-Fi router, and only when the current Wi-Fi network is
// observed not validated.
func TestWifiRecoveryPingOnce(t *testing.T) {
	wifi, conn, route, neigh := wrBase(t)
	for code, want := range map[int]string{0: "1", 1: "0", 2: "-1"} {
		fk := wrpSetup(t, wifi, conn, route, neigh)
		fk.pingCode = code
		got := wrLine()
		if p := fk.pings(); len(p) != 1 || p[0] != "timeout 3 ping -c 1 -W 2 192.168.1.1" {
			t.Errorf("vr=0, ping exit %d: pings %q, want exactly one `timeout 3 ping -c 1 -W 2 192.168.1.1`", code, p)
		}
		if !strings.Contains(got, " ping="+want+" ") {
			t.Errorf("ping exit %d: %s, want ping=%s", code, got, want)
		}
	}

	fk := wrpSetup(t, wrFixture(t, "wifi-recovered.txt"), wrFixture(t, "connectivity-recovered.txt"), route, neigh)
	wrLine()
	if p := fk.pings(); len(p) != 0 {
		t.Errorf("vr=1: pings %q, want none", p)
	}

	noRoute := wrEdit(t, route, "default via 192.168.1.1 dev wlan0 table wlan0 proto static\n", "")
	fk = wrpSetup(t, wifi, conn, noRoute, neigh)
	wrCheck(t, "no Wi-Fi default route", wrLine(), "wifirecovery status=1 sw=58120 valid=-1 vr=0 ping=-1 arp=-1 auto=1 dns=3 http=1 https=2")
	if p := fk.pings(); len(p) != 0 {
		t.Errorf("no router: pings %q, want none", p)
	}

	twoRoutes := route + "default via 192.168.7.1 dev wlan1 table wlan1 proto static\n"
	fk = wrpSetup(t, wifi, conn, twoRoutes, neigh)
	wrLine()
	if p := fk.pings(); len(p) != 0 {
		t.Errorf("two Wi-Fi routers: pings %q, want none", p)
	}

	fk = wrpSetup(t, wifi, conn, route, neigh)
	wifiRecoveryDeadline = 150 * time.Millisecond
	fk.block[strings.Join(wrArgvNeigh, " ")] = true
	got := wrLine()
	if p := fk.pings(); len(p) != 0 {
		t.Errorf("deadline gone: pings %q, want none (%s)", p, got)
	}
}

// TestWifiRecoveryWorkerTimeout: each read carries its own `timeout`, all of them run under one deadline, and a read
// still running at the deadline is cancelled and makes the reply partial, never complete.
func TestWifiRecoveryWorkerTimeout(t *testing.T) {
	wifi, conn, route, neigh := wrBase(t)
	fk := wrpSetup(t, wifi, conn, route, neigh)
	wrLine()
	want := map[string]bool{
		"timeout 5 dumpsys wifi": true, "timeout 5 dumpsys connectivity": true,
		"timeout 2 ip route show table all": true, "timeout 2 ip neigh show": true,
		"timeout 3 ping -c 1 -W 2 192.168.1.1": true,
	}
	if len(fk.calls) != len(want) {
		t.Errorf("argv run: %q, want exactly %d commands", fk.calls, len(want))
	}
	for _, c := range fk.calls {
		if !want[c] {
			t.Errorf("argv %q is not one of the bounded reads", c)
		}
	}
	if wifiRecoveryDeadline != 6*time.Second {
		t.Errorf("the verb's deadline is %v, want 6s", wifiRecoveryDeadline)
	}

	fk = wrpSetup(t, wifi, conn, route, neigh)
	wifiRecoveryDeadline = 200 * time.Millisecond
	key := strings.Join(wrArgvConn, " ")
	fk.block[key] = true
	start := time.Now()
	got := wrLine()
	if d := time.Since(start); d > 3*time.Second {
		t.Errorf("the verb took %v with a blocked read, want the deadline", d)
	}
	if !fk.cancelled[key] {
		t.Error("the blocked read never saw its context cancelled")
	}
	wrCheck(t, "a blocked dumpsys connectivity", got, "wifirecovery status=2 sw=58120 valid=-1 vr=-1 ping=-1 arp=1 auto=1 dns=-1 http=-1 https=-1")

	// Every read cut by the deadline: no field is measured, and the reply is still partial (2), never unread (-1).
	fk = wrpSetup(t, wifi, conn, route, neigh)
	wifiRecoveryDeadline = 20 * time.Millisecond
	for k := range fk.outs {
		fk.block[k] = true
	}
	got = wrLine()
	wrCheck(t, "every read blocked", got, "wifirecovery status=2 sw=-1 valid=-1 vr=-1 ping=-1 arp=-1 auto=-1 dns=-1 http=-1 https=-1")
	for _, c := range fk.calls {
		if strings.Contains(c, "ping") {
			t.Errorf("a ping ran with every read cut: %q", c)
		}
	}

	// Every read failed inside the deadline (none cut): unread (-1), not partial.
	fk = wrpSetup(t, wifi, conn, route, neigh)
	fk.outs = map[string]wrRun{} // each read answers as a command that never ran
	wrCheck(t, "every read failed", wrLine(), "wifirecovery status=-1 sw=-1 valid=-1 vr=-1 ping=-1 arp=-1 auto=-1 dns=-1 http=-1 https=-1")

	// The production runner kills the command and what it started when the deadline passes.
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer cancel()
	start = time.Now()
	r := wrRealRunner(ctx, []string{"sh", "-c", "sleep 30 & sleep 30"})
	if d := time.Since(start); d > 3*time.Second {
		t.Errorf("the runner returned after %v, want the 300ms deadline", d)
	}
	if !r.cut || wrUsable(r) {
		t.Errorf("a command killed at the deadline reads cut=%v usable=%v, want cut and unusable", r.cut, wrUsable(r))
	}
	r = wrRealRunner(context.Background(), []string{"sh", "-c", "printf 'a\\n'; echo noise >&2; exit 1"})
	if !r.ran || r.code != 1 || string(r.out) != "a\n" {
		t.Errorf("runner: ran=%v code=%d out=%q, want ran, 1, stdout only", r.ran, r.code, r.out)
	}
}
