package main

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

// NWP-20261218-04: HOLD-WAIT and HOLD-OPEN-NOW (hold_open_verb.go). The tests drive handleLogin over a pipe, so the
// dispatch arms and the sessionMu bypass are under test as well as the handlers.

// holdTestNow is the fixed clock the tests measure a wait with (Unix seconds).
const holdTestNow = 1_800_000_000

func holdFixedClock(t *testing.T) {
	t.Helper()
	old := holdWaitNow
	holdWaitNow = func() time.Time { return time.Unix(holdTestNow, 0) }
	t.Cleanup(func() { holdWaitNow = old })
}

// holdDrive sends req through handleLogin with dest as the state dir and returns the reply.
func holdDrive(t *testing.T, dest, req string) string {
	t.Helper()
	cli, srv := net.Pipe()
	go handleLogin(srv, dest)
	reply := make(chan string, 1)
	go func() {
		cli.Write([]byte(req))
		b, _ := io.ReadAll(cli)
		reply <- string(b)
	}()
	select {
	case got := <-reply:
		cli.Close()
		return got
	case <-time.After(20 * time.Second):
		cli.Close()
		t.Fatalf("no reply to %q", req)
		return ""
	}
}

func holdWriteWait(t *testing.T, dest, body string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dest, holdWaitFile), []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}

func holdReadOpen(t *testing.T, dest string) (string, bool) {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dest, holdOpenFile))
	if os.IsNotExist(err) {
		return "", false
	}
	if err != nil {
		t.Fatal(err)
	}
	return string(b), true
}

// holdDirNames lists dest's entries, so a test can see that a refused request left no temp file behind.
func holdDirNames(t *testing.T, dest string) string {
	t.Helper()
	ents, err := os.ReadDir(dest)
	if err != nil {
		t.Fatal(err)
	}
	var n []string
	for _, e := range ents {
		n = append(n, e.Name())
	}
	return strings.Join(n, ",")
}

// G1, G2, G3: WAITING with the right numbers for the named package; NONE for an absent file, another package, a
// malformed line and a bad request.
func TestHoldWaitReplies(t *testing.T) {
	holdFixedClock(t)
	const pkg = "org.example.holdwait"
	since := "1799999988" // 12 s before holdTestNow
	cases := []struct {
		name, body, req, want string
	}{
		{"named", pkg + " 3 52428800 " + since + "\n", "HOLD-WAIT\n" + pkg + "\n", "WAITING 12 52428800\n"},
		{"named, no LF", pkg + " 3 7 " + since, "HOLD-WAIT\n" + pkg + "\n", "WAITING 12 7\n"},
		{"since in the future", pkg + " 1 9 1800000100\n", "HOLD-WAIT\n" + pkg + "\n", "WAITING 0 9\n"},
		{"just started", pkg + " 1 9 1800000000\n", "HOLD-WAIT\n" + pkg + "\n", "WAITING 0 9\n"},
		{"absent", "", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"other package", "org.example.other 3 7 " + since + "\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"prefix of package", pkg + "x 3 7 " + since + "\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"three fields", pkg + " 3 7\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"five fields", pkg + " 3 7 " + since + " 1\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"two lines", pkg + " 3 7 " + since + "\n" + pkg + " 3 7 " + since + "\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"negative bytes", pkg + " 3 -7 " + since + "\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"overflow", pkg + " 3 9223372036854775808 " + since + "\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"bad rels", pkg + " x 7 " + since + "\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"bad since", pkg + " 3 7 soon\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"double space", pkg + "  3 7 " + since + "\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"CRLF", pkg + " 3 7 " + since + "\r\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"empty file", "\n", "HOLD-WAIT\n" + pkg + "\n", "NONE\n"},
		{"request not a package", "../x 3 7 " + since + "\n", "HOLD-WAIT\n../x\n", "NONE\n"},
	}
	for _, c := range cases {
		dest := t.TempDir()
		if c.body != "" {
			holdWriteWait(t, dest, c.body)
		}
		if got := holdDrive(t, dest, c.req); got != c.want {
			t.Errorf("G1/G2 %s: HOLD-WAIT = %q, want %q", c.name, got, c.want)
		}
		if _, ok := holdReadOpen(t, dest); ok {
			t.Errorf("G2 %s: HOLD-WAIT wrote %s", c.name, holdOpenFile)
		}
	}
}

// G3: a package line counts only with its LF and only as a valid package name (a pipe cannot half-close, so the
// missing-LF case is driven here, through the reader both handlers use).
func TestHoldPkgLine(t *testing.T) {
	cases := []struct {
		in, pkg string
		ok      bool
	}{
		{"org.example.a\n", "org.example.a", true},
		{"org.example.a", "", false},
		{"org.example.a\r\n", "org.example.a\r", false},
		{"../x\n", "../x", false},
		{"\n", "", false},
		{"single\n", "single", false},
	}
	for _, c := range cases {
		pkg, ok := holdPkgLine(bufio.NewReader(strings.NewReader(c.in)))
		if ok != c.ok || (ok && pkg != c.pkg) {
			t.Errorf("G3: holdPkgLine(%q) = (%q, %v), want ok %v", c.in, pkg, ok, c.ok)
		}
	}
}

// G4, G5: HOLD-OPEN-NOW writes only while a wait names the package, and answers NONE otherwise.
func TestHoldOpenNowWritesOnlyWhileWaiting(t *testing.T) {
	holdFixedClock(t)
	const pkg = "org.example.holdopen"
	wait := pkg + " 2 1000 1799999990\n"

	dest := t.TempDir()
	holdWriteWait(t, dest, wait)
	if got := holdDrive(t, dest, "HOLD-OPEN-NOW\n"+pkg+"\n"); got != "OK\n" {
		t.Fatalf("G4: HOLD-OPEN-NOW while waiting = %q, want OK", got)
	}
	got, ok := holdReadOpen(t, dest)
	if !ok || got != pkg+"\n" {
		t.Errorf("G4: %s = %q (present %v), want %q", holdOpenFile, got, ok, pkg+"\n")
	}
	if fi, err := os.Stat(filepath.Join(dest, holdOpenFile)); err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("G4: %s mode = %v (%v), want 0600", holdOpenFile, fi.Mode().Perm(), err)
	}
	if names := holdDirNames(t, dest); names != holdOpenFile+","+holdWaitFile {
		t.Errorf("G4: state dir holds %q after the write, want only the two files (no temp file left)", names)
	}

	refused := []struct{ name, wait, req string }{
		{"no wait file", "", "HOLD-OPEN-NOW\n" + pkg + "\n"},
		{"another package waits", "org.example.other 2 1000 1799999990\n", "HOLD-OPEN-NOW\n" + pkg + "\n"},
		{"malformed wait", pkg + " 2 1000\n", "HOLD-OPEN-NOW\n" + pkg + "\n"},
		{"not a package", "../x 2 1000 1799999990\n", "HOLD-OPEN-NOW\n../x\n"},
	}
	for _, c := range refused {
		dest := t.TempDir()
		if c.wait != "" {
			holdWriteWait(t, dest, c.wait)
		}
		before := holdDirNames(t, dest)
		if got := holdDrive(t, dest, c.req); got != "NONE\n" {
			t.Errorf("G5 %s: HOLD-OPEN-NOW = %q, want NONE", c.name, got)
		}
		if _, ok := holdReadOpen(t, dest); ok {
			t.Errorf("G5 %s: HOLD-OPEN-NOW wrote %s while no wait named the package", c.name, holdOpenFile)
		}
		if after := holdDirNames(t, dest); after != before {
			t.Errorf("G5 %s: state dir %q -> %q, want unchanged", c.name, before, after)
		}
	}

	// NONE leaves an existing list exactly as it was.
	dest = t.TempDir()
	holdWriteWait(t, dest, "org.example.other 2 1000 1799999990\n")
	if err := os.WriteFile(filepath.Join(dest, holdOpenFile), []byte("org.example.keep\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := holdDrive(t, dest, "HOLD-OPEN-NOW\n"+pkg+"\n"); got != "NONE\n" {
		t.Errorf("G5 kept list: HOLD-OPEN-NOW = %q, want NONE", got)
	}
	if got, _ := holdReadOpen(t, dest); got != "org.example.keep\n" {
		t.Errorf("G5 kept list: %s = %q, want it unchanged", holdOpenFile, got)
	}
}

// G6: other lines are kept, and a second request for the same package adds no second line.
func TestHoldOpenNowKeepsOtherLinesNoDuplicate(t *testing.T) {
	holdFixedClock(t)
	const pkg = "org.example.holdkeep"
	dest := t.TempDir()
	holdWriteWait(t, dest, pkg+" 1 5 1799999990\n")
	if err := os.WriteFile(filepath.Join(dest, holdOpenFile), []byte("org.example.first\norg.example.second\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 3; i++ {
		if got := holdDrive(t, dest, "HOLD-OPEN-NOW\n"+pkg+"\n"); got != "OK\n" {
			t.Fatalf("G6 request %d: HOLD-OPEN-NOW = %q, want OK", i+1, got)
		}
	}
	want := "org.example.first\norg.example.second\n" + pkg + "\n"
	if got, _ := holdReadOpen(t, dest); got != want {
		t.Errorf("G6: %s = %q, want %q (other lines kept, one line for the package)", holdOpenFile, got, want)
	}

	// The pure merge, with a list that has no final LF.
	out, n, added := holdOpenAdd([]byte("a.b\nc.d"), "e.f")
	if string(out) != "a.b\nc.d\ne.f\n" || n != 3 || !added {
		t.Errorf("G6: holdOpenAdd(no final LF) = (%q, %d, %v)", out, n, added)
	}
	out, n, added = holdOpenAdd([]byte("a.b\ne.f\n"), "e.f")
	if string(out) != "a.b\ne.f\n" || n != 2 || added {
		t.Errorf("G6: holdOpenAdd(listed) = (%q, %d, %v), want unchanged", out, n, added)
	}
}

// G7: no log line names the package, on any path of either verb.
func TestHoldVerbsLogNoPackage(t *testing.T) {
	holdFixedClock(t)
	const pkg = "org.example.holdsecretpkg"
	dest := t.TempDir()
	var replies []string
	logs := captureStderr(t, func() {
		replies = append(replies, holdDrive(t, dest, "HOLD-WAIT\n"+pkg+"\n"))     // NONE
		replies = append(replies, holdDrive(t, dest, "HOLD-OPEN-NOW\n"+pkg+"\n")) // NONE
		holdWriteWait(t, dest, pkg+" 4 99 1799999990\n")
		replies = append(replies, holdDrive(t, dest, "HOLD-WAIT\n"+pkg+"\n"))     // WAITING
		replies = append(replies, holdDrive(t, dest, "HOLD-OPEN-NOW\n"+pkg+"\n")) // OK, written
		replies = append(replies, holdDrive(t, dest, "HOLD-OPEN-NOW\n"+pkg+"\n")) // OK, already listed
	})
	want := []string{"NONE\n", "NONE\n", "WAITING 10 99\n", "OK\n", "OK\n"}
	for i := range want {
		if replies[i] != want[i] {
			t.Errorf("G7 reply %d = %q, want %q", i, replies[i], want[i])
		}
	}
	if strings.Contains(logs, "holdsecretpkg") {
		t.Errorf("G7: a log line names the package:\n%s", logs)
	}
	if n := strings.Count(logs, "[logind] hold open-now: "); n != 3 {
		t.Errorf("G7: %d HOLD-OPEN-NOW log lines for 3 requests, want one each:\n%s", n, logs)
	}
	if strings.Contains(logs, "hold wait") {
		t.Errorf("G7: HOLD-WAIT logged a line:\n%s", logs)
	}
}

// Both verbs answer while another request holds sessionMu: the chooser asks them while RESTORE-ODDATA holds it for
// the very hand-back that waits.
func TestHoldVerbsRunFreeOfSessionMu(t *testing.T) {
	holdFixedClock(t)
	for _, v := range []string{"HOLD-WAIT", "HOLD-OPEN-NOW"} {
		if !concurrentSafeCmd(v) {
			t.Errorf("%s must run outside sessionMu", v)
		}
	}
	const pkg = "org.example.holdfree"
	dest := t.TempDir()
	holdWriteWait(t, dest, pkg+" 1 5 1799999990\n")
	sessionMu.Lock()
	defer sessionMu.Unlock()
	if got := holdDrive(t, dest, "HOLD-WAIT\n"+pkg+"\n"); got != "WAITING 10 5\n" {
		t.Errorf("HOLD-WAIT under a held sessionMu = %q", got)
	}
	if got := holdDrive(t, dest, "HOLD-OPEN-NOW\n"+pkg+"\n"); got != "OK\n" {
		t.Errorf("HOLD-OPEN-NOW under a held sessionMu = %q", got)
	}
}
