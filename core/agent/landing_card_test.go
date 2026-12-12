package main

import (
	"bufio"
	"io"
	"net"
	"strings"
	"testing"
	"time"
)

// NWP-20261227-30: LANDING-CARD, one landing-card decision -- one strictly-typed login.log line.

const landingCardMark = "landing card:"

// landingCardWant is the closed set written out here, independent of landingCardCodes, so a code dropped from the
// array fails TestLandingCardLogsEveryCode.
var landingCardWant = []string{
	"started", "adopted", "failed", "not-landing", "resumed", "held", "no-apps", "wifi-wait",
	"no-serial", "stamp-equal", "drawn", "not-drawn", "waiting-started", "waiting-refused", "waiting-gone",
}

// landingCard sends one LANDING-CARD through the real dispatcher. body must end in "\n": evictConn never closes the
// client's write side, so a short body waits out the connection deadline.
func landingCard(t *testing.T, body string) (reply, logged string) {
	t.Helper()
	d := t.TempDir()
	logged = captureStderr(t, func() {
		reply = evictConn(t, d, "LANDING-CARD\n"+body)
	})
	return strings.TrimRight(reply, "\r\n"), logged
}

// landingCardLines returns the marked lines of logged.
func landingCardLines(logged string) []string {
	var lines []string
	for _, l := range strings.Split(logged, "\n") {
		if strings.Contains(l, landingCardMark) {
			lines = append(lines, l)
		}
	}
	return lines
}

// landingCardOne sends body and wants OK and exactly the one marked line want.
func landingCardOne(t *testing.T, body, want string) {
	t.Helper()
	reply, logged := landingCard(t, body)
	if reply != "OK" {
		t.Errorf("%q: reply %q, want OK", body, reply)
	}
	if lines := landingCardLines(logged); len(lines) != 1 || lines[0] != want {
		t.Errorf("%q: logged %q, want exactly %q", body, lines, want)
	}
}

func TestLandingCardLogsEveryCode(t *testing.T) {
	if len(landingCardCodes) != len(landingCardWant) {
		t.Errorf("landingCardCodes has %d codes, want %d", len(landingCardCodes), len(landingCardWant))
	}
	for i, c := range landingCardWant {
		landingCardOne(t, c+" 3 42\n", "[logind] landing card: "+c+", 3 row(s), chooser up 42s (NWP-20261227-30)")
		if i < len(landingCardCodes) && landingCardCodes[i] != c {
			t.Errorf("landingCardCodes[%d] = %q, want %q", i, landingCardCodes[i], c)
		}
	}
}

func TestLandingCardLogsBounds(t *testing.T) {
	for _, c := range []struct{ body, want string }{
		{"started 0 0\n", "[logind] landing card: started, 0 row(s), chooser up 0s (NWP-20261227-30)"},
		{"not-drawn 9999 86400\n", "[logind] landing card: not-drawn, 9999 row(s), chooser up 86400s (NWP-20261227-30)"},
		{"held 007 0060\n", "[logind] landing card: held, 7 row(s), chooser up 60s (NWP-20261227-30)"},
	} {
		landingCardOne(t, c.body, c.want)
	}
}

func TestLandingCardRefusesBadLines(t *testing.T) {
	for _, body := range []string{
		"com.example.app 1 2\n", // not a code: a package name never reaches the log
		"Started 1 2\n",         // case matters
		"started 1\n",           // two fields
		"started 1 2 3\n",       // four fields
		"started  1 2\n",        // a double space
		" started 1 2\n",        // a leading space
		"started 1 2 \n",        // a trailing space
		"started\t1 2\n",        // a tab
		"started x 2\n",         // a non-number
		"started 1 y\n",         // a non-number
		"started -1 2\n",        // a sign
		"started +1 2\n",        // a sign
		"started 10000 2\n",     // rows above 9999
		"started 1 86401\n",     // proc_s above 86400
		"started 1 1000000\n",   // seven digits
		"\n",                    // the empty line
		"started 1 2\x00evil\n", // trailing bytes in the last field
	} {
		reply, logged := landingCard(t, body)
		if reply != "ERR-ARG" {
			t.Errorf("%q: reply %q, want ERR-ARG", body, reply)
		}
		if strings.Contains(logged, landingCardMark) {
			t.Errorf("%q: a refused request logged %q", body, logged)
		}
		if strings.Contains(logged, "com.example.app") || strings.Contains(logged, "evil") {
			t.Errorf("%q: wire text reached the log: %q", body, logged)
		}
	}
}

// The line carries the three validated values and nothing else from the wire: leading zeros are normalised and the
// code is the array's string.
func TestLandingCardLogsOnlyValidatedValues(t *testing.T) {
	_, logged := landingCard(t, "drawn 00012 000300\n")
	lines := landingCardLines(logged)
	want := "[logind] landing card: drawn, 12 row(s), chooser up 300s (NWP-20261227-30)"
	if len(lines) != 1 || lines[0] != want {
		t.Fatalf("logged %q, want exactly %q", lines, want)
	}
	if strings.Contains(lines[0], "00012") || strings.Contains(lines[0], "000300") {
		t.Errorf("the raw wire numbers reached the log: %q", lines[0])
	}
}

// A request cut short answers at once (the reader's EOF), never with a line, even when its text would parse.
// Direct call: through evictConn a short body waits out the connection deadline.
func TestLandingCardRefusesATruncatedRequest(t *testing.T) {
	for _, body := range []string{"", "started 1 2", "drawn"} {
		cli, srv := net.Pipe()
		got := make(chan string, 1)
		logged := captureStderr(t, func() {
			go func() { b, _ := io.ReadAll(cli); got <- string(b) }()
			handleLandingCard(srv, bufio.NewReader(strings.NewReader(body)))
			srv.Close()
		})
		select {
		case reply := <-got:
			if strings.TrimRight(reply, "\r\n") != "ERR-ARG" {
				t.Errorf("%q: reply %q, want ERR-ARG", body, reply)
			}
		case <-time.After(3 * time.Second):
			t.Fatalf("%q: no reply within 3s", body)
		}
		cli.Close()
		if strings.Contains(logged, landingCardMark) {
			t.Errorf("%q: a truncated request logged %q", body, logged)
		}
	}
}

func TestLandingCardIsConcurrentSafe(t *testing.T) {
	if !concurrentSafeCmd("LANDING-CARD") {
		t.Fatal("LANDING-CARD is serialised on sessionMu, which a sweep's materialise holds for minutes")
	}
}

func TestLandingCardParse(t *testing.T) {
	if k, r, p, ok := parseLandingCard("waiting-gone 5 6"); !ok || k != 14 || r != 5 || p != 6 {
		t.Errorf("parse = %d %d %d %v", k, r, p, ok)
	}
	for _, l := range []string{"", "started", "started 1", "started 1 2 3", "nope 1 2", "started 10000 1",
		"started 1 86401", "started 123456 1"} {
		if _, _, _, ok := parseLandingCard(l); ok {
			t.Errorf("parse(%q) accepted", l)
		}
	}
}
