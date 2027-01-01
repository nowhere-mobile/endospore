package main

import (
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// NWP-20261019-16: legacy LOGOFF and the legacy-login fallthrough wipe the shared roam state (wipeSessionState), so
// both refuse while a roamed session is live or a cold lock is parked. The parked rule is refuseCreateOverColdLock's,
// gone-user exception included.

// usersWith redirects androidUsersDir to a temp dir holding the given user dirs.
func usersWith(t *testing.T, uids ...string) {
	t.Helper()
	d := t.TempDir()
	for _, u := range uids {
		if err := os.Mkdir(filepath.Join(d, u), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	old := androidUsersDir
	androidUsersDir = d
	t.Cleanup(func() { androidUsersDir = old })
}

func plantFile(t *testing.T, dest, rel string) string {
	t.Helper()
	p := filepath.Join(dest, rel)
	if err := os.WriteFile(p, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestLegacyLogoffRefusedWhileRoamedSessionLive(t *testing.T) {
	dest := t.TempDir()
	writeMarker(t, dest, "alice\npass\n12\n")
	wallet := plantFile(t, dest, "wallet.json")
	state := plantFile(t, dest, "somestate")
	if got := driveLogin(t, dest, "LOGOFF\n"); got != "BUSY" {
		t.Fatalf("LOGOFF reply %q, want BUSY", got)
	}
	mustExist(t, ".roamsession", filepath.Join(dest, ".roamsession"))
	mustExist(t, "wallet.json", wallet)
	mustExist(t, "the state file", state)
}

func TestLegacyLogoffRefusedWhileColdLockParked(t *testing.T) {
	usersWith(t, "12")
	dest := t.TempDir()
	check := parkColdLock(t, dest)
	if got := driveLogin(t, dest, "LOGOFF\n"); got != "BUSY" {
		t.Fatalf("LOGOFF reply %q, want BUSY", got)
	}
	check("a refused LOGOFF")
}

func TestLegacyLogoffProceedsWhenColdLockUserGone(t *testing.T) {
	usersWith(t, "7") // users dir exists, user 12 does not
	dest := t.TempDir()
	parkColdLock(t, dest)
	blob, mailbox := seedTelSubtree(t, dest)
	if got := driveLogin(t, dest, "LOGOFF\n"); got != "OK" {
		t.Fatalf("LOGOFF reply %q, want OK", got)
	}
	mustExist(t, "the sealed blob", blob)
	mustExist(t, "the mailbox", mailbox)
	if _, err := os.Stat(filepath.Join(dest, ".coldlock")); !os.IsNotExist(err) {
		t.Fatalf("LOGOFF left the gone user's .coldlock (err %v)", err)
	}
}

func TestLegacyLoginFallthroughRefusedWhileColdLockParked(t *testing.T) {
	t.Setenv("GATEWAY_URL", "")
	t.Setenv("S3_ACCESS_KEY", "")
	usersWith(t, "12")
	dest := t.TempDir()
	check := parkColdLock(t, dest)
	if got := driveLogin(t, dest, "someone-else\nsome passphrase\n"); got != "BLANK" {
		t.Fatalf("legacy login reply %q, want BLANK", got)
	}
	check("a refused legacy login")
	if _, err := os.Stat(filepath.Join(dest, ".session")); err == nil {
		t.Fatal("the refused legacy login restored a session")
	}
}

// NWP-20261230-12: a chooser newer than its agent sends a one-line verb this daemon has no arm for (GET-RELAY-OWNER
// before phone-RSa's arm), waits for a reply, reads none and hangs up. The legacy-login fallthrough must not read that
// as a login: the gate's state (no session, no cold lock) survives, and no restore runs.
func TestLegacyLoginIgnoresAOneLineUnknownVerb(t *testing.T) {
	for _, req := range []string{"GET-RELAY-OWNER\n", "NO-SUCH-VERB\n"} {
		dest := t.TempDir()
		state := plantFile(t, dest, "somestate")
		cli, srv := net.Pipe()
		done := make(chan struct{})
		go func() {
			defer close(done)
			handleLogin(srv, dest) // closes srv itself
		}()
		if _, err := cli.Write([]byte(req)); err != nil {
			t.Fatal(err)
		}
		cli.Close() // the chooser's read cap ran out: it hangs up without a second line
		select {
		case <-done:
		case <-time.After(30 * time.Second):
			t.Fatalf("%q: handleLogin did not return after the caller hung up", req)
		}
		mustExist(t, "the gate's state file after "+strings.TrimSpace(req), state)
	}
}

// NWP-20270107-26: the same with a second line. The gate asks CLAIM-LEFTOVER with a user id; a daemon without that arm
// must not take the pair for a name and a passphrase. It answers BLANK (the gate reads that as "does not know the
// question") and the state survives.
func TestLegacyLoginIgnoresATwoLineUnknownVerb(t *testing.T) {
	dest := t.TempDir()
	state := plantFile(t, dest, "somestate")
	if got := driveLogin(t, dest, "NO-SUCH-VERB\n11\n"); got != "BLANK" {
		t.Fatalf("an unknown two-line request got %q, want BLANK", got)
	}
	mustExist(t, "the state file", state)
}

// The guard is narrow: a legacy login that sends its passphrase line still reaches the login (and its wipe), so the
// fallthrough's behaviour for a real two-line request is unchanged.
func TestLegacyLoginWithAPassphraseLineStillWipes(t *testing.T) {
	dest := t.TempDir()
	state := plantFile(t, dest, "somestate")
	driveLogin(t, dest, "nobody-nwp2026123012\nwrong\n")
	if _, err := os.Stat(state); err == nil {
		t.Fatal("a two-line legacy login left the state file: the one-line guard caught a real login")
	}
}
