package main

import (
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"testing"
)

// NWP-20261006-14: a session's plaintext mailbox does not outlive the session. Every row in it keeps a sealed pending
// copy (NWP-20261006-05), so once the session's Android user is gone the file is only plaintext at rest.

func mailboxNames(t *testing.T, dir string) []string {
	t.Helper()
	ents, _ := os.ReadDir(dir)
	var n []string
	for _, e := range ents {
		n = append(n, e.Name())
	}
	sort.Strings(n)
	return n
}

func plant(t *testing.T, dir string, names ...string) {
	t.Helper()
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	for _, n := range names {
		if err := os.WriteFile(filepath.Join(dir, n), []byte("sms 1 0 0 - -\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
}

func TestSweepGoneMailboxesTakesOnlyEndedSessions(t *testing.T) {
	dir := useTempIngest(t)
	users := useTempUsersDir(t)
	if err := os.MkdirAll(filepath.Join(users, "11"), 0o700); err != nil { // user 11 is still live; 12 is gone
		t.Fatal(err)
	}
	tag := simTag(iccidX)
	plant(t, dir, "telingest.11", "telingest.11."+tag, "telingest.12", "telingest.12."+tag, "telingest.12."+tag+".tmp",
		"telingest.12.notatag", "seal-notice.12") // the last two are not mailboxes: never touched
	underTelMu(func() {
		if n := sweepGoneMailboxes(); n != 1 {
			t.Errorf("swept %d uids, want 1 (user 12)", n)
		}
	})
	got := strings.Join(mailboxNames(t, dir), " ")
	want := "seal-notice.12 telingest.11 telingest.11." + tag + " telingest.12.notatag"
	if got != want {
		t.Fatalf("after the sweep: %s\nwant: %s", got, want)
	}
}

// Off Android (no users dir to read) nothing is known to be gone, so nothing is deleted.
func TestSweepGoneMailboxesNeedsTheUsersDir(t *testing.T) {
	dir := useTempIngest(t)
	old := androidUsersDir
	androidUsersDir = filepath.Join(t.TempDir(), "absent")
	t.Cleanup(func() { androidUsersDir = old })
	plant(t, dir, "telingest.12")
	underTelMu(func() { sweepGoneMailboxes() })
	if len(mailboxNames(t, dir)) != 1 {
		t.Fatal("a mailbox was deleted with no users dir to decide from")
	}
}

// A sign-in's bring-up sweeps: whatever end a session took (a failed sign-in's user is removed without a
// CLEAN-STORAGE), its mailbox is gone by the next sign-in.
func TestBringUpSweepsEndedSessions(t *testing.T) {
	dir := useTempIngest(t)
	users := useTempUsersDir(t)
	os.MkdirAll(filepath.Join(users, "13"), 0o700)
	plant(t, dir, "telingest.12", "telingest.13")
	if err := beginTelStaging("13", false); err != nil {
		t.Fatal(err)
	}
	endTelStaging("13")
	if got := strings.Join(mailboxNames(t, dir), " "); got != "telingest.13" {
		t.Fatalf("after a bring-up: %q, want only the live session's mailbox", got)
	}
}

// CLEAN-STORAGE (the reap) removes the reaped uid's mailboxes and sweeps the rest, under telMu, before the worker.
func TestCleanStorageTakesTheMailbox(t *testing.T) {
	b, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	src := string(b)
	i := strings.Index(src, `if name == "CLEAN-STORAGE" {`)
	if i < 0 {
		t.Fatal("CLEAN-STORAGE handler not found")
	}
	h := src[i:]
	h = h[:strings.Index(h, "\n\t}\n")]
	sweep := strings.Index(h, "removeMailboxes(uid)\n\t\t\t\tsweepGoneMailboxes()")
	worker := strings.Index(h, `triggerRoamWorker(dest, "cleanstorage"`)
	if sweep < 0 || worker < 0 || sweep > worker || !strings.Contains(h, "underTelMu(func() {") {
		t.Errorf("CLEAN-STORAGE must remove the reaped uid's mailboxes and sweep, under telMu, before the worker (%d, %d)", sweep, worker)
	}
}

// NWP-20261229-14: a gate issue report says, as one fixed value with no count, whether a mailbox of an ENDED session
// is still on the state tmpfs (goneMailboxState), so the plaintext half's hardware close is read from a report.

func TestGoneMailboxStateNone(t *testing.T) {
	dir := useTempIngest(t)
	users := useTempUsersDir(t)
	if got := goneMailboxState(); got != mailboxStateNone {
		t.Fatalf("no mailbox dir: %q, want %q", got, mailboxStateNone)
	}
	if err := os.MkdirAll(filepath.Join(users, "11"), 0o700); err != nil { // user 11 is live
		t.Fatal(err)
	}
	tag := simTag(iccidX)
	plant(t, dir, "telingest.11", "telingest.11."+tag, "telingest.12.notatag", "seal-notice.12")
	if got := goneMailboxState(); got != mailboxStateNone {
		t.Fatalf("only a live user's mailboxes and non-mailboxes: %q, want %q", got, mailboxStateNone)
	}
}

func TestGoneMailboxStateLeft(t *testing.T) {
	tag := simTag(iccidX)
	for _, name := range []string{"telingest.12", "telingest.12." + tag, "telingest.12." + tag + ".tmp"} {
		t.Run(name, func(t *testing.T) {
			dir := useTempIngest(t)
			useTempUsersDir(t) // users/12 is absent: its session ended
			plant(t, dir, name)
			if got := goneMailboxState(); got != mailboxStateLeft {
				t.Fatalf("%s of an ended user: %q, want %q", name, got, mailboxStateLeft)
			}
			b, err := os.ReadFile(filepath.Join(dir, name))
			if err != nil || string(b) != "sms 1 0 0 - -\n" {
				t.Fatalf("goneMailboxState changed %s (read-only): %q, %v", name, b, err)
			}
		})
	}
}

func TestGoneMailboxStateUnknown(t *testing.T) {
	t.Run("users dir absent", func(t *testing.T) {
		dir := useTempIngest(t)
		useTempUsersDir(t)
		androidUsersDir = filepath.Join(t.TempDir(), "absent")
		plant(t, dir, "telingest.12")
		if got := goneMailboxState(); got != mailboxStateUnknown {
			t.Fatalf("no users dir: %q, want %q", got, mailboxStateUnknown)
		}
	})
	t.Run("users dir is a file", func(t *testing.T) {
		dir := useTempIngest(t)
		useTempUsersDir(t)
		f := filepath.Join(t.TempDir(), "users")
		if err := os.WriteFile(f, nil, 0o600); err != nil {
			t.Fatal(err)
		}
		androidUsersDir = f
		plant(t, dir, "telingest.12")
		if got := goneMailboxState(); got != mailboxStateUnknown {
			t.Fatalf("users path is a file: %q, want %q", got, mailboxStateUnknown)
		}
	})
	t.Run("mailbox dir unreadable", func(t *testing.T) {
		useTempIngest(t)
		useTempUsersDir(t)
		f := filepath.Join(t.TempDir(), "tel")
		if err := os.WriteFile(f, nil, 0o600); err != nil {
			t.Fatal(err)
		}
		telIngestBase = f // ReadDir fails with ENOTDIR, not ENOENT
		if got := goneMailboxState(); got != mailboxStateUnknown {
			t.Fatalf("mailbox path is a file: %q, want %q", got, mailboxStateUnknown)
		}
	})
}

func TestGateReportCarriesMailboxState(t *testing.T) {
	useArrivalState(t) // no class seen: telephony_classes is absent
	dir := useTempIngest(t)
	useTempUsersDir(t)
	plant(t, dir, "telingest.12")
	st := buildIssueReport("", true, "", nil, nil).Status
	got, ok := st["telephony_mailboxes"]
	if !ok || got != goneMailboxState() || got != mailboxStateLeft || regexp.MustCompile(`[0-9]`).MatchString(got) {
		t.Fatalf("the gate report's telephony_mailboxes = %q (present %v), want %q with no digit", got, ok, mailboxStateLeft)
	}
	if c, ok := st["telephony_classes"]; ok {
		t.Fatalf("telephony_classes = %q with no class seen", c)
	}
	if m := withTelClasses(map[string]string{"boot_id": "b"}, true); m["boot_id"] != "b" || m["telephony_mailboxes"] != mailboxStateLeft {
		t.Fatalf("withTelClasses lost a key or added no mailbox state: %v", m)
	}
	if m := withTelClasses(nil, true); m["telephony_mailboxes"] != mailboxStateLeft {
		t.Fatalf("withTelClasses(nil, gate) = %v", m)
	}
	if got, ok := buildIssueReport("alice", false, "", nil, nil).Status["telephony_mailboxes"]; ok {
		t.Fatalf("an in-session report carries telephony_mailboxes = %q", got)
	}
	if m := withTelClasses(nil, false); m != nil {
		t.Fatalf("withTelClasses(nil, in-session) = %v, want nil", m)
	}
}
