package main

import (
	"bufio"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

// NWP-20261220-15: GET-WIFI-OWNER and PUT-WIFI-OWNER, the owner network list of docs/wifi-retention-spec.md §2.4
// (wifi_owner.go). The path, the peer seam, confFileSync and os.Stderr are package-global, so nothing here is parallel.

const (
	wifiOwnerTestSalt = "salt=00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
	wifiOwnerTestH1   = "h=0123456789abcdef0123456789abcdef"
	wifiOwnerTestH2   = "h=fedcba9876543210fedcba9876543210"
)

// wifiOwnerTestHash is the i-th of a set of distinct, valid hash lines.
func wifiOwnerTestHash(i int) string {
	return "h=" + strings.Repeat(string("0123456789abcdef"[i%16]), 32)
}

// useTempWifiOwner points wifiOwnerPath into t.TempDir(), makes every conn the user-0 gate's, and restores both when
// the test ends. It returns the path.
func useTempWifiOwner(t *testing.T) string {
	t.Helper()
	gatePeer(t, 10123)
	old := wifiOwnerPath
	wifiOwnerPath = filepath.Join(t.TempDir(), "wifi-owner")
	t.Cleanup(func() { wifiOwnerPath = old })
	return wifiOwnerPath
}

// wifiOwnerAsk sends req to handleLogin over a unix socket pair, half-closes the sending side (so a short request
// reads EOF at once, not at the connection deadline), and returns the reply byte for byte.
func wifiOwnerAsk(t *testing.T, req string) string {
	t.Helper()
	fds, err := syscall.Socketpair(syscall.AF_UNIX, syscall.SOCK_STREAM, 0)
	if err != nil {
		t.Fatalf("socketpair: %v", err)
	}
	conns := make([]net.Conn, 2)
	for i, fd := range fds {
		f := os.NewFile(uintptr(fd), "wifi-owner-test")
		c, err := net.FileConn(f)
		f.Close()
		if err != nil {
			t.Fatalf("FileConn: %v", err)
		}
		conns[i] = c
	}
	cli, srv := conns[0].(*net.UnixConn), conns[1]
	defer cli.Close()
	go func() {
		cli.Write([]byte(req))
		cli.CloseWrite()
	}()
	reply := make(chan string, 1)
	go func() { b, _ := io.ReadAll(cli); reply <- string(b) }()
	handleLogin(srv, t.TempDir()) // closes srv itself
	return <-reply
}

// wifiOwnerPut is the PUT-WIFI-OWNER request for n, salt and hs.
func wifiOwnerPut(n, salt string, hs ...string) string {
	req := "PUT-WIFI-OWNER\n" + n + "\n" + salt + "\n"
	for _, h := range hs {
		req += h + "\n"
	}
	return req
}

func wifiOwnerFile(t *testing.T) string {
	t.Helper()
	b, err := os.ReadFile(wifiOwnerPath)
	if err != nil {
		t.Fatalf("read the owner list: %v", err)
	}
	return string(b)
}

// TestWifiOwnerAbsentIsNone: no file is NONE, the seed path's signal -- never OK with no lines.
func TestWifiOwnerAbsentIsNone(t *testing.T) {
	useTempWifiOwner(t)
	if got := wifiOwnerAsk(t, "GET-WIFI-OWNER\n"); got != "NONE\n" {
		t.Fatalf("GET-WIFI-OWNER with no file replied %q, want NONE", got)
	}
}

// TestWifiOwnerPutThenGet: a PUT of two hashes writes the exact §2.4 file, 0600, and GET serves the salt and both hashes
// in order.
func TestWifiOwnerPutThenGet(t *testing.T) {
	p := useTempWifiOwner(t)
	if got := wifiOwnerAsk(t, wifiOwnerPut("2", wifiOwnerTestSalt, wifiOwnerTestH1, wifiOwnerTestH2)); got != "OK\n" {
		t.Fatalf("PUT-WIFI-OWNER n=2 replied %q, want OK", got)
	}
	want := "v1\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1 + "\n" + wifiOwnerTestH2 + "\n"
	if got := wifiOwnerFile(t); got != want {
		t.Fatalf("the owner list reads %q, want %q", got, want)
	}
	if fi, err := os.Stat(p); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("the owner list's mode is %v (%v), want 0600", fi.Mode().Perm(), err)
	}
	atomicFileNoTmp(t, p)
	wantGet := "OK\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1 + "\n" + wifiOwnerTestH2 + "\n"
	if got := wifiOwnerAsk(t, "GET-WIFI-OWNER\n"); got != wantGet {
		t.Fatalf("GET-WIFI-OWNER replied %q, want %q", got, wantGet)
	}
}

// TestWifiOwnerPutEmptyIsNotNone: n=0 writes v1 and the salt, and GET is OK with the salt and no hash: the owner has no
// networks, which is not the never-initialised NONE.
func TestWifiOwnerPutEmptyIsNotNone(t *testing.T) {
	useTempWifiOwner(t)
	if got := wifiOwnerAsk(t, wifiOwnerPut("0", wifiOwnerTestSalt)); got != "OK\n" {
		t.Fatalf("PUT-WIFI-OWNER n=0 replied %q, want OK", got)
	}
	if got, want := wifiOwnerFile(t), "v1\n"+wifiOwnerTestSalt+"\n"; got != want {
		t.Fatalf("the owner list reads %q, want %q", got, want)
	}
	if got, want := wifiOwnerAsk(t, "GET-WIFI-OWNER\n"), "OK\n"+wifiOwnerTestSalt+"\n"; got != want {
		t.Fatalf("GET-WIFI-OWNER replied %q, want %q", got, want)
	}
}

// TestWifiOwnerPutFullListIsOK: the cap is 8, inclusive (the control for the n=9 refusal).
func TestWifiOwnerPutFullListIsOK(t *testing.T) {
	useTempWifiOwner(t)
	var hs []string
	for i := 0; i < wifiOwnerMax; i++ {
		hs = append(hs, wifiOwnerTestHash(i))
	}
	if got := wifiOwnerAsk(t, wifiOwnerPut("8", wifiOwnerTestSalt, hs...)); got != "OK\n" {
		t.Fatalf("PUT-WIFI-OWNER n=8 replied %q, want OK", got)
	}
	if got, want := wifiOwnerFile(t), string(wifiOwnerBody(wifiOwnerTestSalt, hs)); got != want {
		t.Fatalf("the owner list reads %q, want %q", got, want)
	}
}

// TestWifiOwnerPutRefusesABadRequest: each malformed request is ERR-ARGS and leaves the existing list as it was.
func TestWifiOwnerPutRefusesABadRequest(t *testing.T) {
	p := useTempWifiOwner(t)
	old := "v1\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1 + "\n"
	if err := os.WriteFile(p, []byte(old), 0o600); err != nil {
		t.Fatal(err)
	}
	var nine []string
	for i := 0; i < 9; i++ {
		nine = append(nine, wifiOwnerTestHash(i))
	}
	long := strings.Repeat("a", wifiOwnerLineMax)
	for _, c := range []struct{ what, req string }{
		{"n=9 with nine valid hashes", wifiOwnerPut("9", wifiOwnerTestSalt, nine...)},
		{"n=10", wifiOwnerPut("10", wifiOwnerTestSalt, nine...)},
		{"a 31-hex hash", wifiOwnerPut("1", wifiOwnerTestSalt, "h=0123456789abcdef0123456789abcde")},
		{"a 33-hex hash", wifiOwnerPut("1", wifiOwnerTestSalt, wifiOwnerTestH1+"0")},
		{"an uppercase hash", wifiOwnerPut("1", wifiOwnerTestSalt, "h=0123456789ABCDEF0123456789abcdef")},
		{"an uppercase salt", wifiOwnerPut("0", strings.ToUpper(wifiOwnerTestSalt[:5])+wifiOwnerTestSalt[5:])},
		{"a duplicate hash", wifiOwnerPut("2", wifiOwnerTestSalt, wifiOwnerTestH2, wifiOwnerTestH2)},
		{"a missing salt", wifiOwnerPut("1", wifiOwnerTestH1, wifiOwnerTestH2)},
		{"a 63-hex salt", wifiOwnerPut("0", wifiOwnerTestSalt[:len(wifiOwnerTestSalt)-1])},
		{"n=2 with one hash line", wifiOwnerPut("2", wifiOwnerTestSalt, wifiOwnerTestH1)},
		{"no count", "PUT-WIFI-OWNER\n"},
		{"a signed count", wifiOwnerPut("+1", wifiOwnerTestSalt, wifiOwnerTestH1)},
		{"a negative count", wifiOwnerPut("-1", wifiOwnerTestSalt)},
		{"a count with a space", wifiOwnerPut(" 1", wifiOwnerTestSalt, wifiOwnerTestH1)},
		{"an empty count", wifiOwnerPut("", wifiOwnerTestSalt)},
		{"a hash with a CR", wifiOwnerPut("1", wifiOwnerTestSalt, wifiOwnerTestH1+"\r")},
		{"an overlong count line", wifiOwnerPut(long, wifiOwnerTestSalt)},
		{"an overlong salt line", wifiOwnerPut("0", wifiOwnerTestSalt+long)},
		{"an overlong hash line", wifiOwnerPut("1", wifiOwnerTestSalt, wifiOwnerTestH1+long)},
		{"a last line with no LF", "PUT-WIFI-OWNER\n1\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1},
	} {
		if got := wifiOwnerAsk(t, c.req); got != "ERR-ARGS\n" {
			t.Errorf("PUT-WIFI-OWNER, %s: replied %q, want ERR-ARGS", c.what, got)
		}
		if got := wifiOwnerFile(t); got != old {
			t.Errorf("PUT-WIFI-OWNER, %s: the owner list changed to %q", c.what, got)
		}
		atomicFileNoTmp(t, p)
	}
}

// TestWifiOwnerGetRefusesAMalformedFile: a present file that is not the §2.4 shape is ERR with one fixed stderr line,
// never NONE (which would send the gate into the seed path over the owner's list), and the line names no salt, hash or
// count.
func TestWifiOwnerGetRefusesAMalformedFile(t *testing.T) {
	p := useTempWifiOwner(t)
	var nine []string
	for i := 0; i < 9; i++ {
		nine = append(nine, wifiOwnerTestHash(i))
	}
	for _, c := range []struct{ what, body string }{
		{"an empty file", ""},
		{"v1 only, no salt", "v1\n"},
		{"no v1 line", wifiOwnerTestSalt + "\n" + wifiOwnerTestH1 + "\n"},
		{"v2", "v2\n" + wifiOwnerTestSalt + "\n"},
		{"a bad salt", "v1\nsalt=00\n" + wifiOwnerTestH1 + "\n"},
		{"an uppercase hash", "v1\n" + wifiOwnerTestSalt + "\nh=0123456789ABCDEF0123456789abcdef\n"},
		{"a duplicate hash", "v1\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1 + "\n" + wifiOwnerTestH1 + "\n"},
		{"nine hashes", string(wifiOwnerBody(wifiOwnerTestSalt, nine))},
		{"an unknown line", "v1\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1 + "\nssid=home\n"},
		{"a blank line", "v1\n" + wifiOwnerTestSalt + "\n\n" + wifiOwnerTestH1 + "\n"},
		{"no final LF", "v1\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1},
		{"CRLF", "v1\r\n" + wifiOwnerTestSalt + "\r\n"},
		{"a large file", "v1\n" + wifiOwnerTestSalt + "\n" + strings.Repeat(wifiOwnerTestH1+"\n", 400)},
	} {
		if err := os.WriteFile(p, []byte(c.body), 0o600); err != nil {
			t.Fatal(err)
		}
		var got string
		logged := captureStderr(t, func() { got = wifiOwnerAsk(t, "GET-WIFI-OWNER\n") })
		if got != "ERR\n" {
			t.Errorf("GET-WIFI-OWNER, %s: replied %q, want ERR", c.what, got)
		}
		if want := "[logind] GET-WIFI-OWNER: the owner network list is unreadable (format)\n"; logged != want {
			t.Errorf("GET-WIFI-OWNER, %s: logged %q, want exactly %q", c.what, logged, want)
		}
		for _, secret := range []string{wifiOwnerTestSalt[5:], wifiOwnerTestH1[2:], "0123456789", "salt=", "h="} {
			if strings.Contains(logged, secret) {
				t.Errorf("GET-WIFI-OWNER, %s: the log line carries %q: %q", c.what, secret, logged)
			}
		}
		if b, _ := os.ReadFile(p); string(b) != c.body {
			t.Errorf("GET-WIFI-OWNER, %s: the file changed to %q", c.what, b)
		}
	}
}

// TestWifiOwnerGetUnreadableIsErr: a path that cannot be read (here a directory, which root cannot read as a file
// either) is ERR with the fixed (read) line, never NONE.
func TestWifiOwnerGetUnreadableIsErr(t *testing.T) {
	p := useTempWifiOwner(t)
	if err := os.Mkdir(p, 0o700); err != nil {
		t.Fatal(err)
	}
	var got string
	logged := captureStderr(t, func() { got = wifiOwnerAsk(t, "GET-WIFI-OWNER\n") })
	if got != "ERR\n" {
		t.Errorf("GET-WIFI-OWNER on an unreadable path replied %q, want ERR", got)
	}
	if want := "[logind] GET-WIFI-OWNER: the owner network list is unreadable (read)\n"; logged != want {
		t.Errorf("GET-WIFI-OWNER on an unreadable path logged %q, want exactly %q", logged, want)
	}
}

// TestWifiOwnerFailedWriteKeepsTheOldList: a write that fails after the temp file is written (confFileSync fails) is
// ERR, the old list is byte for byte as it was, and no .tmp is left. An in-place write would reply OK over it.
func TestWifiOwnerFailedWriteKeepsTheOldList(t *testing.T) {
	p := useTempWifiOwner(t)
	old := "v1\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1 + "\n"
	if err := os.WriteFile(p, []byte(old), 0o600); err != nil {
		t.Fatal(err)
	}
	calls := atomicFileFailSync(t)
	var got string
	logged := captureStderr(t, func() { got = wifiOwnerAsk(t, wifiOwnerPut("1", wifiOwnerTestSalt, wifiOwnerTestH2)) })
	if got != "ERR\n" {
		t.Fatalf("PUT-WIFI-OWNER with a failing write replied %q, want ERR", got)
	}
	if *calls != 1 {
		t.Errorf("confFileSync ran %d times, want 1: the publish did not go through the synced temp file", *calls)
	}
	if b, _ := os.ReadFile(p); string(b) != old {
		t.Errorf("a failed PUT-WIFI-OWNER changed the list to %q, want %q", b, old)
	}
	atomicFileNoTmp(t, p)
	if strings.Contains(logged, wifiOwnerTestH2[2:]) || strings.Contains(logged, wifiOwnerTestSalt[5:]) {
		t.Errorf("a failed PUT-WIFI-OWNER logged a hash or the salt: %q", logged)
	}
}

// wifiOwnerDenyWrites makes dir unwritable to this process until the returned func runs (t.Cleanup runs it too).
// A mode of 0500 does not stop root, so as root it also moves the effective uid of every thread to nobody (setresuid,
// the saved uid stays 0, so the restore can move it back). It fails the test when a file can still be made in dir.
func wifiOwnerDenyWrites(t *testing.T, dir string) func() {
	t.Helper()
	if err := os.Chmod(dir, 0o500); err != nil {
		t.Fatal(err)
	}
	asRoot := os.Geteuid() == 0
	if asRoot {
		if err := syscall.Setresuid(-1, 65534, -1); err != nil {
			os.Chmod(dir, 0o700)
			t.Fatalf("setresuid to nobody: %v", err)
		}
	}
	done := false
	restore := func() {
		if done {
			return
		}
		done = true
		if asRoot {
			if err := syscall.Setresuid(-1, 0, -1); err != nil {
				t.Errorf("setresuid back to root: %v", err)
			}
		}
		os.Chmod(dir, 0o700)
	}
	t.Cleanup(restore)
	probe := filepath.Join(dir, "probe")
	if f, err := os.OpenFile(probe, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600); err == nil {
		f.Close()
		restore()
		os.Remove(probe)
		t.Fatalf("%s is still writable: the test cannot make the write fail", dir)
	}
	return restore
}

// TestWifiOwnerUnwritableDirKeepsTheOldList: test (f). The directory refuses the temp file, so the write fails before
// any byte is written: ERR, the old list byte for byte as it was, no .tmp, and nothing of the list in the log.
func TestWifiOwnerUnwritableDirKeepsTheOldList(t *testing.T) {
	p := useTempWifiOwner(t)
	old := "v1\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1 + "\n"
	if err := os.WriteFile(p, []byte(old), 0o600); err != nil {
		t.Fatal(err)
	}
	restore := wifiOwnerDenyWrites(t, filepath.Dir(p))
	var got string
	logged := captureStderr(t, func() { got = wifiOwnerAsk(t, wifiOwnerPut("1", wifiOwnerTestSalt, wifiOwnerTestH2)) })
	restore()
	if got != "ERR\n" {
		t.Errorf("PUT-WIFI-OWNER into an unwritable directory replied %q, want ERR", got)
	}
	if b, _ := os.ReadFile(p); string(b) != old {
		t.Errorf("a PUT-WIFI-OWNER into an unwritable directory changed the list to %q, want %q", b, old)
	}
	atomicFileNoTmp(t, p)
	if strings.Contains(logged, wifiOwnerTestH2[2:]) || strings.Contains(logged, wifiOwnerTestSalt[5:]) {
		t.Errorf("a failed PUT-WIFI-OWNER logged a hash or the salt: %q", logged)
	}
}

// TestWifiOwnerVerbsAnswerWhileSessionMuIsHeld: both verbs answer while a logoff's seal holds sessionMu, the moment the
// teardown and boot readers ask (§2.4, §9).
func TestWifiOwnerVerbsAnswerWhileSessionMuIsHeld(t *testing.T) {
	useTempWifiOwner(t)
	sessionMu.Lock()
	defer sessionMu.Unlock()
	if got := replyWhileHeld(t, 5*time.Second, wifiOwnerPut("1", wifiOwnerTestSalt, wifiOwnerTestH1), "PUT-WIFI-OWNER"); got != "OK" {
		t.Errorf("PUT-WIFI-OWNER while sessionMu is held replied %q, want OK", got)
	}
	want := "OK\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1
	if got := replyWhileHeld(t, 5*time.Second, "GET-WIFI-OWNER\n", "GET-WIFI-OWNER"); got != want {
		t.Errorf("GET-WIFI-OWNER while sessionMu is held replied %q, want %q", got, want)
	}
}

// TestWifiOwnerPutReadsNoLinePastItsRequest: the request parse reads the count and exactly 1+n lines, so a line after
// them stays in the reader. Over the wire, the control: the handler does read the request it was sent.
func TestWifiOwnerPutReadsNoLinePastItsRequest(t *testing.T) {
	for _, c := range []struct {
		what, body string
		ok         bool
	}{
		{"n=0", "0\n" + wifiOwnerTestSalt + "\n", true},
		{"n=2", "2\n" + wifiOwnerTestSalt + "\n" + wifiOwnerTestH1 + "\n" + wifiOwnerTestH2 + "\n", true},
		{"n=9 (refused at the count)", "9\n", false},
	} {
		r := bufio.NewReader(strings.NewReader(c.body + "TRAILING\n"))
		if _, _, ok := readWifiOwnerPut(r); ok != c.ok {
			t.Errorf("%s: the parse reported %v, want %v", c.what, ok, c.ok)
		}
		if rest, _ := r.ReadString('\n'); rest != "TRAILING\n" {
			t.Errorf("%s: the line after the request reads %q, want TRAILING: the parse read past its request", c.what, rest)
		}
	}
	useTempWifiOwner(t)
	defer waitGateOnly(t)
	reply, unread, answered := gateOnlyDrive(t, t.TempDir(), "PUT-WIFI-OWNER", "1\n"+wifiOwnerTestSalt+"\n"+wifiOwnerTestH1+"\n", 5*time.Second)
	if !answered || reply != "OK" {
		t.Fatalf("PUT-WIFI-OWNER: answered=%v reply=%q, want OK", answered, reply)
	}
	if unread {
		t.Fatal("PUT-WIFI-OWNER did not read its own request")
	}
}
