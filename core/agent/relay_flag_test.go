package main

// NWP-20261217-16 -- call relay R7, NOWHERE_CALL_RELAY (relay_flag.go). F1..F5 below; test-relay-flag.sh mutates the
// code these pin and requires each mutant to be convicted here. Each test has its own profile name. The fixtures come
// from relay_pair_test.go: rpSetup turns the flag on, so a test that wants it off sets it after rpSetup.

import (
	"bufio"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// F1: only the exact value "1" is on, and the value is read at each call.
func TestRelayFlagValues(t *testing.T) {
	t.Setenv("NOWHERE_CALL_RELAY", "")
	os.Unsetenv("NOWHERE_CALL_RELAY")
	if relayFlagOn() {
		t.Error("F1: unset NOWHERE_CALL_RELAY reads as on: the relay must be off by default")
	}
	for _, v := range []string{"", "0", "true", "yes", "on", " 1", "1 ", "01", "2"} {
		t.Setenv("NOWHERE_CALL_RELAY", v)
		if relayFlagOn() {
			t.Errorf("F1: NOWHERE_CALL_RELAY=%q reads as on: only the exact value 1 turns it on", v)
		}
	}
	t.Setenv("NOWHERE_CALL_RELAY", "1")
	if !relayFlagOn() {
		t.Error("F1: NOWHERE_CALL_RELAY=1 reads as off")
	}
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	if relayFlagOn() {
		t.Error("F1: the flag is cached: a change to 0 after 1 is not read")
	}
}

// rfPairRaw drives RELAY-PAIR over a reader that holds args plus one more line, and returns the reply and what the
// handler left unread.
func rfPairRaw(t *testing.T, f *rpFix, args string) (reply, rest string) {
	t.Helper()
	cli, srv := net.Pipe()
	got := make(chan string, 1)
	go func() {
		b, _ := io.ReadAll(cli)
		got <- string(b)
	}()
	r := bufio.NewReader(strings.NewReader(args + "rf-next-line\n"))
	handleRelayPair(srv, r, f.dest, f.base)
	srv.Close()
	select {
	case reply = <-got:
	case <-time.After(10 * time.Second):
		t.Fatal("no reply")
	}
	cli.Close()
	b, _ := io.ReadAll(r)
	return reply, string(b)
}

// F2: with the flag off RELAY-PAIR answers ERR-OFF and writes no record and no vault field.
func TestRelayFlagOffPairWritesNothing(t *testing.T) {
	f := rpSetup(t, "rf-off-pair")
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+rpICCID1+"\n"+rpEndpoint+"\n")); got != "ERR-OFF" {
		t.Errorf("F2: RELAY-PAIR with the flag off = %q, want ERR-OFF", got)
	}
	if _, ok := rpFileRecord(t, simTag(rpICCID1), f.ref); ok {
		t.Error("F2: RELAY-PAIR with the flag off wrote this phone's record")
	}
	if _, err := os.Stat(relayPairsPath); err == nil {
		t.Error("F2: RELAY-PAIR with the flag off created relay-pairs")
	}
	if v, _ := rpVault(t, f); v.Relay != "" {
		t.Error("F2: RELAY-PAIR with the flag off wrote the vault's relay field")
	}
	// Both argument lines are read, and no more.
	reply, rest := rfPairRaw(t, f, rpICCID1+"\n"+rpEndpoint+"\n")
	if strings.TrimSpace(reply) != "ERR-OFF" {
		t.Errorf("F2: RELAY-PAIR (raw) with the flag off = %q, want ERR-OFF", reply)
	}
	if rest != "rf-next-line\n" {
		t.Errorf("F2: RELAY-PAIR with the flag off left %q unread, want only the next line", rest)
	}
	// Before the session check: no session still answers ERR-OFF.
	os.Remove(filepath.Join(f.dest, roamSessionFile))
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+rpICCID1+"\n"+rpEndpoint+"\n")); got != "ERR-OFF" {
		t.Errorf("F2: RELAY-PAIR with the flag off and no session = %q, want ERR-OFF before the session check", got)
	}
}

// F3: with the flag off RELAY-PAIR leaves an existing pairing and its vault field exactly as they were.
func TestRelayFlagOffPairKeepsExisting(t *testing.T) {
	f := rpSetup(t, "rf-off-existing")
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR with the flag on = %q, want OK", got)
	}
	v0, _ := rpVault(t, f)
	pairs0, err := os.ReadFile(relayPairsPath)
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	for _, iccid := range []string{rpICCID1, rpICCID2} {
		if got := rpPair(t, f, iccid); got != "ERR-OFF" {
			t.Errorf("F3: RELAY-PAIR with the flag off = %q, want ERR-OFF", got)
		}
	}
	if v, _ := rpVault(t, f); v.Relay != v0.Relay {
		t.Error("F3: RELAY-PAIR with the flag off changed the vault's relay field")
	}
	if pairs, err := os.ReadFile(relayPairsPath); err != nil || string(pairs) != string(pairs0) {
		t.Errorf("F3: RELAY-PAIR with the flag off changed relay-pairs (%v)", err)
	}
}

// F4: with the flag off RELAY-STATUS answers the single line OFF, with or without a session; RELAY-OFF still removes
// a pairing.
func TestRelayFlagOffStatusAndOff(t *testing.T) {
	f := rpSetup(t, "rf-off-status")
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR with the flag on = %q, want OK", got)
	}
	if got := rpCall(t, f, "RELAY-STATUS\n"); !strings.HasPrefix(got, "OK\n") {
		t.Fatalf("RELAY-STATUS with the flag on = %q, want OK and its lines", got)
	}
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	if got := rpCall(t, f, "RELAY-STATUS\n"); got != "OFF\n" {
		t.Errorf("F4: RELAY-STATUS with the flag off = %q, want exactly OFF", got)
	}
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-OFF\n"+rpICCID1+"\n")); got != "OK" {
		t.Errorf("F4: RELAY-OFF with the flag off = %q, want OK: a pairing can always be removed", got)
	}
	if _, ok := rpFileRecord(t, simTag(rpICCID1), f.ref); ok {
		t.Error("F4: RELAY-OFF with the flag off kept this phone's record")
	}
	if v, _ := rpVault(t, f); v.Relay != "" {
		t.Error("F4: RELAY-OFF with the flag off kept the vault's relay field")
	}
	os.Remove(filepath.Join(f.dest, roamSessionFile))
	if got := rpCall(t, f, "RELAY-STATUS\n"); got != "OFF\n" {
		t.Errorf("F4: RELAY-STATUS with the flag off and no session = %q, want OFF before the session check", got)
	}
}

// F5: the off refusals log one fixed line each, and no argument.
func TestRelayFlagOffLogs(t *testing.T) {
	f := rpSetup(t, "rf-off-logs")
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	out := captureStderr(t, func() {
		rpPair(t, f, rpICCID1)
		rpCall(t, f, "RELAY-STATUS\n")
	})
	for _, want := range []string{"[logind] relay-pair: off\n", "[logind] relay-status: off\n"} {
		if !strings.Contains(out, want) {
			t.Errorf("F5: the log lacks %q:\n%s", want, out)
		}
	}
	for _, s := range []string{f.name, f.ref, rpICCID1, simTag(rpICCID1), rpEndpoint, "relay.example.test"} {
		if strings.Contains(out, s) {
			t.Errorf("F5: an off log line holds %q:\n%s", s, out)
		}
	}
}
