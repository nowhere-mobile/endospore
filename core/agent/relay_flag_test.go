package main

// NWP-20261217-16 -- call relay R7, NOWHERE_CALL_RELAY (relay_flag.go). F1..F5 below; test-relay-flag.sh mutates the
// code these pin and requires each mutant to be convicted here. Each test has its own profile name. The fixtures come
// from relay_pair_test.go: rpSetup turns the flag on, so a test that wants it off sets it after rpSetup.
// NWP-20261230-08 adds F6..F9: the owner switch (/data/nowhere/relay-owner) where the ring key
// NOWHERE_CALL_RELAY_OWNER allows it, and its two owner-mode verbs GET-RELAY-OWNER and SET-RELAY-OWNER.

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

// rfOwnerPath points relayOwnerPath at a temp file, absent at first, and returns it. It sets no ring key.
func rfOwnerPath(t *testing.T) string {
	t.Helper()
	old := relayOwnerPath
	relayOwnerPath = filepath.Join(t.TempDir(), "relay-owner")
	t.Cleanup(func() { relayOwnerPath = old })
	return relayOwnerPath
}

func rfWrite(t *testing.T, p, content string) {
	t.Helper()
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
}

// rfOwnerRaw drives GET-RELAY-OWNER or SET-RELAY-OWNER's handler over a reader that holds req's argument lines plus one
// more line, and returns the reply and what the handler left unread.
func rfOwnerRaw(t *testing.T, req string) (reply, rest string) {
	t.Helper()
	lines := strings.SplitN(req, "\n", 2)
	cli, srv := net.Pipe()
	got := make(chan string, 1)
	go func() {
		b, _ := io.ReadAll(cli)
		got <- string(b)
	}()
	r := bufio.NewReader(strings.NewReader(lines[1] + "rf-next-line\n"))
	switch lines[0] {
	case "GET-RELAY-OWNER":
		handleGetRelayOwner(srv)
	case "SET-RELAY-OWNER":
		handleSetRelayOwner(srv, r)
	default:
		t.Fatalf("unknown verb %q", lines[0])
	}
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

func rfOwner(t *testing.T, req string) string {
	t.Helper()
	reply, _ := rfOwnerRaw(t, req)
	return strings.TrimSpace(reply)
}

// F6: with NOWHERE_CALL_RELAY off, the owner switch turns the relay on only where the ring allows it and only when its
// file holds exactly 1; it is read at each call; NOWHERE_CALL_RELAY=1 stays on whatever the switch says.
func TestRelayFlagOwnerSwitch(t *testing.T) {
	useTempBindings(t)
	p := rfOwnerPath(t)
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	t.Setenv("NOWHERE_CALL_RELAY_OWNER", "1")
	rfWrite(t, p, "1\n")
	if !relayFlagOn() {
		t.Error("F6: the ring allows the owner switch and its file holds 1, but the relay reads as off")
	}
	asGate(t)
	if err := setBindingOwner(-1, rpICCID1, rpLabel, "open", rpOtherRef, rpPub(t)); err != nil {
		t.Fatal(err)
	}
	if got := driveLogin(t, t.TempDir(), "GET-BINDINGS\n"); !strings.HasPrefix(got, "OK") || strings.Contains(got, "RELAY-FLAG OFF") {
		t.Errorf("F6: GET-BINDINGS with the owner switch on = %q, want OK without RELAY-FLAG OFF", got)
	}
	t.Setenv("NOWHERE_CALL_RELAY_OWNER", "0")
	if got := driveLogin(t, t.TempDir(), "GET-BINDINGS\n"); !strings.HasSuffix(got, "RELAY-FLAG OFF") {
		t.Errorf("F6: GET-BINDINGS where the ring does not allow the switch = %q, want it to end RELAY-FLAG OFF", got)
	}
	t.Setenv("NOWHERE_CALL_RELAY_OWNER", "1")
	for _, c := range []string{"", "0", "0\n", "true", " 1x", "11", "yes"} {
		rfWrite(t, p, c)
		if relayFlagOn() {
			t.Errorf("F6: relay-owner file %q reads as on: only the exact value 1 turns it on", c)
		}
	}
	os.Remove(p)
	if relayFlagOn() {
		t.Error("F6: an absent relay-owner file reads as on")
	}
	rfWrite(t, p, "1\n")
	for _, v := range []string{"", "0", "true", " 1", "yes"} {
		t.Setenv("NOWHERE_CALL_RELAY_OWNER", v)
		if relayFlagOn() {
			t.Errorf("F6: NOWHERE_CALL_RELAY_OWNER=%q: the owner switch turned the relay on where the ring does not allow it", v)
		}
	}
	os.Unsetenv("NOWHERE_CALL_RELAY_OWNER")
	if relayFlagOn() {
		t.Error("F6: NOWHERE_CALL_RELAY_OWNER unset: the owner switch turned the relay on where the ring does not allow it")
	}
	// Read at each call, both ways: nothing is cached.
	t.Setenv("NOWHERE_CALL_RELAY_OWNER", "1")
	os.Remove(p)
	first := relayFlagOn()
	rfWrite(t, p, "1\n")
	second := relayFlagOn()
	os.Remove(p)
	third := relayFlagOn()
	if first || !second || third {
		t.Errorf("F6: the owner switch is cached: absent, 1, absent read as %v, %v, %v, want false, true, false", first, second, third)
	}
	// The baked flag stays on regardless.
	t.Setenv("NOWHERE_CALL_RELAY", "1")
	for _, allow := range []string{"0", "1"} {
		t.Setenv("NOWHERE_CALL_RELAY_OWNER", allow)
		for _, c := range []string{"", "0\n"} {
			rfWrite(t, p, c)
			if !relayFlagOn() {
				t.Errorf("F6: NOWHERE_CALL_RELAY=1 reads as off with ring key %q and relay-owner %q", allow, c)
			}
		}
	}
}

// F7: GET-RELAY-OWNER and SET-RELAY-OWNER as the gate sees them.
func TestRelayFlagOwnerVerbs(t *testing.T) {
	f := rpSetup(t, "rf-owner-verbs")
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	p := rfOwnerPath(t)
	// The ring does not allow it: GET answers NA, SET answers ERR-NA and writes and removes nothing.
	t.Setenv("NOWHERE_CALL_RELAY_OWNER", "0")
	if got := rfOwner(t, "GET-RELAY-OWNER\n"); got != "NA" {
		t.Errorf("F7: GET-RELAY-OWNER where the ring does not allow it = %q, want NA", got)
	}
	for _, arg := range []string{"1", "0"} {
		if got := rfOwner(t, "SET-RELAY-OWNER\n"+arg+"\n"); got != "ERR-NA" {
			t.Errorf("F7: SET-RELAY-OWNER %s where the ring does not allow it = %q, want ERR-NA", arg, got)
		}
		if _, err := os.Stat(p); !os.IsNotExist(err) {
			t.Errorf("F7: SET-RELAY-OWNER %s where the ring does not allow it created the file", arg)
		}
	}
	rfWrite(t, p, "1\n")
	for _, arg := range []string{"0", "1"} {
		if got := rfOwner(t, "SET-RELAY-OWNER\n"+arg+"\n"); got != "ERR-NA" {
			t.Errorf("F7: SET-RELAY-OWNER %s where the ring does not allow it = %q, want ERR-NA", arg, got)
		}
		if b, err := os.ReadFile(p); err != nil || string(b) != "1\n" {
			t.Errorf("F7: SET-RELAY-OWNER %s where the ring does not allow it changed the existing file (%q, %v)", arg, b, err)
		}
	}
	os.Remove(p)
	// The ring allows it.
	t.Setenv("NOWHERE_CALL_RELAY_OWNER", "1")
	if got := rfOwner(t, "GET-RELAY-OWNER\n"); got != "0" {
		t.Errorf("F7: GET-RELAY-OWNER with no file = %q, want 0", got)
	}
	if got := rpCall(t, f, "RELAY-STATUS\n"); got != "OFF\n" {
		t.Errorf("F7: RELAY-STATUS before SET-RELAY-OWNER 1 = %q, want OFF", got)
	}
	reply, rest := rfOwnerRaw(t, "SET-RELAY-OWNER\n1\n")
	if strings.TrimSpace(reply) != "OK" {
		t.Errorf("F7: SET-RELAY-OWNER 1 = %q, want OK", reply)
	}
	if rest != "rf-next-line\n" {
		t.Errorf("F7: SET-RELAY-OWNER left %q unread, want only the next line", rest)
	}
	if b, err := os.ReadFile(p); err != nil || string(b) != "1\n" {
		t.Errorf("F7: SET-RELAY-OWNER 1 wrote %q (%v), want 1", b, err)
	}
	if fi, err := os.Stat(p); err == nil && fi.Mode().Perm() != 0o600 {
		t.Errorf("F7: SET-RELAY-OWNER 1 wrote mode %v, want 0600", fi.Mode().Perm())
	}
	if got := rfOwner(t, "GET-RELAY-OWNER\n"); got != "1" {
		t.Errorf("F7: GET-RELAY-OWNER after SET 1 = %q, want 1", got)
	}
	if got := rpCall(t, f, "RELAY-STATUS\n"); got == "OFF\n" {
		t.Error("F7: RELAY-STATUS after SET-RELAY-OWNER 1 is still OFF")
	}
	// A bad argument changes nothing.
	for _, arg := range []string{"", "true", "2", "on"} {
		if got := rfOwner(t, "SET-RELAY-OWNER\n"+arg+"\n"); got != "ERR" {
			t.Errorf("F7: SET-RELAY-OWNER %q = %q, want ERR", arg, got)
		}
		if b, err := os.ReadFile(p); err != nil || string(b) != "1\n" {
			t.Errorf("F7: SET-RELAY-OWNER %q changed the file (%q, %v)", arg, b, err)
		}
	}
	reply, rest = rfOwnerRaw(t, "SET-RELAY-OWNER\n0\n")
	if strings.TrimSpace(reply) != "OK" || rest != "rf-next-line\n" {
		t.Errorf("F7: SET-RELAY-OWNER 0 = %q leaving %q unread, want OK and only the next line", reply, rest)
	}
	if _, err := os.Stat(p); !os.IsNotExist(err) {
		t.Error("F7: SET-RELAY-OWNER 0 did not remove the file")
	}
	if got := rfOwner(t, "GET-RELAY-OWNER\n"); got != "0" {
		t.Errorf("F7: GET-RELAY-OWNER after SET 0 = %q, want 0", got)
	}
	if got := rfOwner(t, "SET-RELAY-OWNER\n0\n"); got != "OK" {
		t.Errorf("F7: SET-RELAY-OWNER 0 with no file = %q, want OK", got)
	}
	// A blocked publish answers ERR: the parent is a regular file, which no uid can create a directory under.
	blocker := filepath.Join(t.TempDir(), "not-a-dir")
	rfWrite(t, blocker, "x")
	relayOwnerPath = filepath.Join(blocker, "relay-owner")
	if got := rfOwner(t, "SET-RELAY-OWNER\n1\n"); got != "ERR" {
		t.Errorf("F7: SET-RELAY-OWNER 1 with a blocked publish = %q, want ERR", got)
	}
}

// F8: a roamed session's chooser gets DENIED for both verbs, and the file is not written.
func TestRelayFlagOwnerVerbsRefuseARoamedCaller(t *testing.T) {
	p := rfOwnerPath(t)
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	t.Setenv("NOWHERE_CALL_RELAY_OWNER", "1")
	asCaller(t, 1010123, 10123)
	for _, req := range []string{"GET-RELAY-OWNER\n", "SET-RELAY-OWNER\n1\n"} {
		if got := driveLogin(t, t.TempDir(), req); got != "DENIED" {
			t.Errorf("F8: a roamed caller's %q answered %q, want DENIED", strings.SplitN(req, "\n", 2)[0], got)
		}
	}
	if _, err := os.Stat(p); !os.IsNotExist(err) {
		t.Error("F8: a roamed caller's SET-RELAY-OWNER wrote the relay-owner file")
	}
}

// F9: each SET logs exactly one fixed line, with no path and no error text.
func TestRelayFlagOwnerLogs(t *testing.T) {
	p := rfOwnerPath(t)
	blockDir := t.TempDir()
	blocker := filepath.Join(blockDir, "not-a-dir")
	rfWrite(t, blocker, "x")
	for _, c := range []struct{ allow, path, arg, want string }{
		{"1", p, "1", "on"},
		{"1", p, "0", "off"},
		{"0", p, "1", "not-allowed"},
		{"1", filepath.Join(blocker, "relay-owner"), "1", "not-saved"},
		{"1", p, "true", "not-saved"},
	} {
		t.Setenv("NOWHERE_CALL_RELAY_OWNER", c.allow)
		relayOwnerPath = c.path
		out := captureStderr(t, func() { rfOwner(t, "SET-RELAY-OWNER\n"+c.arg+"\n") })
		if want := "[logind] relay-owner: " + c.want + "\n"; out != want {
			t.Errorf("F9: SET-RELAY-OWNER %s (ring key %s) logged %q, want exactly %q", c.arg, c.allow, out, want)
		}
		for _, s := range []string{p, blockDir, "relay-owner/", "not a directory", "/data/nowhere"} {
			if strings.Contains(out, s) {
				t.Errorf("F9: the relay-owner log line holds %q: %q", s, out)
			}
		}
	}
}
