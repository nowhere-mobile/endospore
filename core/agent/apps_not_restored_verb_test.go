package main

import (
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// NWP-20261217-23: GET-APPS-NOT-RESTORED (apps_not_restored_verb.go). The fixtures are written by the real writer,
// writeAppsNotRestored, under the real name, appsNotRestoredFile(<profile>#apps, pass).

// anrPkgs is n distinct valid package names.
func anrPkgs(n int) []string {
	p := make([]string, n)
	for i := range p {
		p[i] = fmt.Sprintf("org.example.app%d", i)
	}
	return p
}

func TestAppsNotRestoredVerbWire(t *testing.T) {
	cases := []struct {
		name, body, want string
		write            bool
	}{
		{"two packages", "org.example.one\norg.example.two\n", "NOTRESTORED 2\norg.example.one\norg.example.two", true},
		{"no final LF", "org.example.one\norg.example.two", "NOTRESTORED 2\norg.example.one\norg.example.two", true},
		{"256 lines", strings.Join(anrPkgs(256), "\n") + "\n", "NOTRESTORED 256\n" + strings.Join(anrPkgs(256), "\n"), true},
		{"missing file", "", "NONE", false},
		{"empty file", "", "NONE", true},
		{"257 lines", strings.Join(anrPkgs(257), "\n") + "\n", "NONE", true},
		{"over 64 KiB", "org.example.one\n" + strings.Repeat("a", appsNotRestoredMaxBytes) + "\n", "NONE", true},
		{"a ../x line", "org.example.one\n../x\n", "NONE", true},
		{"a line with a space", "org.example.one\norg.example two\n", "NONE", true},
		{"a CR", "org.example.one\r\norg.example.two\n", "NONE", true},
		{"a blank line", "org.example.one\n\norg.example.two\n", "NONE", true},
		{"a bad last line", "org.example.one\norg.example.two\nx\n", "NONE", true},
	}
	for _, c := range cases {
		dir := t.TempDir()
		if c.write {
			if err := os.WriteFile(filepath.Join(dir, "apps-not-restored-x"), []byte(c.body), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		if got := appsNotRestoredWire(dir, "apps-not-restored-x"); got != c.want {
			t.Errorf("%s: appsNotRestoredWire = %.80q, want %.80q", c.name, got, c.want)
		}
	}
	// Unreadable: the name is a directory, so the read fails for any account.
	dir := t.TempDir()
	if err := os.Mkdir(filepath.Join(dir, "apps-not-restored-x"), 0o700); err != nil {
		t.Fatal(err)
	}
	if got := appsNotRestoredWire(dir, "apps-not-restored-x"); got != "NONE" {
		t.Errorf("unreadable: appsNotRestoredWire = %q, want NONE", got)
	}
}

// anrDrive runs handleGetAppsNotRestored over a pipe and returns the raw reply and what it logged.
func anrDrive(t *testing.T, dest string) (reply, logged string) {
	t.Helper()
	logged = captureStderr(t, func() {
		cli, srv := net.Pipe()
		go func() { handleGetAppsNotRestored(srv, dest); srv.Close() }()
		ch := make(chan string, 1)
		go func() { b, _ := io.ReadAll(cli); ch <- string(b) }()
		select {
		case reply = <-ch:
		case <-time.After(20 * time.Second):
			t.Error("no reply to GET-APPS-NOT-RESTORED")
		}
		cli.Close()
	})
	return reply, logged
}

// anrSession writes a live session for profile/pass in user 10 and, when pkgs is not nil, that profile's list.
func anrSession(t *testing.T, profile, pass string, pkgs []string) string {
	t.Helper()
	dest := t.TempDir()
	if profile != "" {
		if err := writeRoamSession(dest, profile, pass, "10", "", true); err != nil {
			t.Fatal(err)
		}
	}
	if pkgs != nil {
		if err := writeAppsNotRestored(dest, appsNotRestoredFile(profile+"#apps", pass), pkgs); err != nil {
			t.Fatal(err)
		}
	}
	return dest
}

func anrAsUser(t *testing.T, u int) {
	t.Helper()
	old := sessionPeerUID
	t.Cleanup(func() { sessionPeerUID = old })
	sessionPeerUID = func(net.Conn) int { return u*100000 + 10123 }
}

const anrTwo = "NOTRESTORED 2\norg.example.one\norg.example.two\n"

func TestAppsNotRestoredVerbScoped(t *testing.T) {
	two := []string{"org.example.one", "org.example.two"}

	anrAsUser(t, 10)
	dest := anrSession(t, "anr-s1", "pw", two)
	if got, _ := anrDrive(t, dest); got != anrTwo {
		t.Errorf("own user: reply %q, want %q", got, anrTwo)
	}

	dest = anrSession(t, "anr-s2", "pw", two)
	anrAsUser(t, 11)
	if got, _ := anrDrive(t, dest); got != "NONE\n" {
		t.Errorf("caller in user 11: reply %q, want NONE", got)
	}
	anrAsUser(t, 10)

	dest = anrSession(t, "anr-s3", "pw", nil)
	if got, _ := anrDrive(t, dest); got != "NONE\n" {
		t.Errorf("no file: reply %q, want NONE", got)
	}

	dest = anrSession(t, "anr-s4", "pw", two)
	markLocalSession(dest)
	if got, _ := anrDrive(t, dest); got != "NONE\n" {
		t.Errorf("throwaway session: reply %q, want NONE", got)
	}

	dest = anrSession(t, "anr-s5", "pw", two)
	markOfflineSession(dest)
	if got, _ := anrDrive(t, dest); got != "NONE\n" {
		t.Errorf("offline session: reply %q, want NONE", got)
	}

	// No session marker, with a list on disk.
	dest = anrSession(t, "anr-s6", "pw", two)
	os.Remove(filepath.Join(dest, roamSessionFile))
	if got, _ := anrDrive(t, dest); got != "NONE\n" {
		t.Errorf("no session marker: reply %q, want NONE", got)
	}

	dest = anrSession(t, "anr-s7", "pw", []string{"org.example.one", "../x"})
	if got, _ := anrDrive(t, dest); got != "NONE\n" {
		t.Errorf("a ../x line: reply %q, want NONE", got)
	}
}

// TestAppsNotRestoredVerbOwnProfileOnly: the lists of another profile, of the same profile under another pass, and
// of the profile's unscoped name sit in the same state dir; none of them is ever served.
func TestAppsNotRestoredVerbOwnProfileOnly(t *testing.T) {
	anrAsUser(t, 10)
	dest := anrSession(t, "anr-o1", "pw", nil)
	others := map[string]string{
		"another profile": appsNotRestoredFile("anr-o2#apps", "pw"),
		"another pass":    appsNotRestoredFile("anr-o1#apps", "pw2"),
		"no #apps scope":  appsNotRestoredFile("anr-o1", "pw"),
	}
	for what, f := range others {
		if err := writeAppsNotRestored(dest, f, []string{"org.example.other"}); err != nil {
			t.Fatal(err)
		}
		if _, err := os.Stat(filepath.Join(dest, f)); err != nil {
			t.Fatalf("control: the %s list does not exist: %v", what, err)
		}
	}
	if got, _ := anrDrive(t, dest); got != "NONE\n" {
		t.Errorf("only other lists: reply %q, want NONE", got)
	}
	if err := writeAppsNotRestored(dest, appsNotRestoredFile("anr-o1#apps", "pw"), []string{"org.example.one", "org.example.two"}); err != nil {
		t.Fatal(err)
	}
	if got, _ := anrDrive(t, dest); got != anrTwo {
		t.Errorf("own list beside the others: reply %q, want %q", got, anrTwo)
	}
}

func TestAppsNotRestoredVerbLogsACount(t *testing.T) {
	anrAsUser(t, 10)
	dest := anrSession(t, "anr-l1", "pw", []string{"org.example.one", "org.example.two"})
	got, logged := anrDrive(t, dest)
	if got != anrTwo || logged != "[logind] get-apps-not-restored: 2\n" {
		t.Errorf("list: reply %q, log %q; want the list and one count line", got, logged)
	}
	dest = anrSession(t, "anr-l2", "pw", nil)
	if _, logged = anrDrive(t, dest); logged != "[logind] get-apps-not-restored: none\n" {
		t.Errorf("no list: log %q, want one none line", logged)
	}
}

func TestAppsNotRestoredVerbLockFree(t *testing.T) {
	if !concurrentSafeCmd("GET-APPS-NOT-RESTORED") {
		t.Error("GET-APPS-NOT-RESTORED is not in concurrentSafeCmd: a seal holding sessionMu would delay the Your apps read")
	}
}

func TestAppsNotRestoredVerbHasALoginArm(t *testing.T) {
	if !parseLoginArms(t).has("GET-APPS-NOT-RESTORED") {
		t.Error("handleLogin has no GET-APPS-NOT-RESTORED arm: the verb falls through to the legacy login, which wipes the state dir")
	}
}
