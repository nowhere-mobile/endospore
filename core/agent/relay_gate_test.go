package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// NWP-20261214-03: the call relay's gate switch (docs/call-relay.md 6.2a), one per SIM in bindings.conf. It is on unless
// the SIM's line has a sixth field "norelay", so every line written before the field existed reads on; SET-SIM-RELAY sets
// it from owner mode, and GET-BINDINGS lists a "RELAY-OFF <iccid>" line for each SIM whose switch is off. Every test uses
// a temporary bindings.conf and profile refs no other test file uses.

const iccidRelayW = "89440000000000000044"

// relayGateLine is a five-field SIM line, written by hand and not by serializeLine, so a fixture does not follow a
// mutated serializer. Each owner is "<ref>:<pub>".
func relayGateLine(iccid string, owners ...string) string {
	return "2|" + iccid + "|" + b64s("L") + "|open|" + strings.Join(owners, ",")
}

const (
	relayGateOwnerA = "refRelayGateA:pubRelayGateA"
	relayGateOwnerB = "refRelayGateB:pubRelayGateB"
)

// relayGateState reads bindings.conf and fails unless it is clean, with no damaged line.
func relayGateState(t *testing.T) bindingsState {
	t.Helper()
	st := readBindingsState()
	if st.unreadable || st.flawed {
		t.Fatalf("bindings.conf reads flawed: %+v", st)
	}
	return st
}

// relayGateOff reports the switch of the good line for iccid, and fails when no good line names it.
func relayGateOff(t *testing.T, iccid string) bool {
	t.Helper()
	for _, b := range relayGateState(t).lines {
		if normICCID(b.ICCID) == normICCID(iccid) {
			return b.RelayOff
		}
	}
	t.Fatalf("no good line names %s", iccid)
	return false
}

// relayGateUnchanged fails when bindings.conf is not the same file, with the same bytes and mtime, as before.
func relayGateUnchanged(t *testing.T, what string, body []byte, before os.FileInfo) {
	t.Helper()
	after := statBindings(t)
	if b := readBindingsFile(t); !bytes.Equal(b, body) {
		t.Fatalf("%s changed bindings.conf to %q", what, b)
	}
	if !os.SameFile(before, after) || !before.ModTime().Equal(after.ModTime()) {
		t.Fatalf("%s rewrote bindings.conf", what)
	}
}

// relayGateAgeFile sets the mtime of bindings.conf to a fixed old time, so a rewrite shows without a sleep.
func relayGateAgeFile(t *testing.T) os.FileInfo {
	t.Helper()
	old := time.Date(2001, 1, 1, 0, 0, 0, 0, time.UTC)
	if err := os.Chtimes(bindingsPath, old, old); err != nil {
		t.Fatal(err)
	}
	return statBindings(t)
}

// G1: TestRelayGateAnOldLineReadsOn: a line written before the field existed reads on, and a bind of another SIM, or
// turning another SIM's switch off, writes that line back byte for byte, with no sixth field.
func TestRelayGateAnOldLineReadsOn(t *testing.T) {
	old := relayGateLine(iccidX, relayGateOwnerA)
	repairFixture(t, "v1\n"+old+"\n")
	if relayGateOff(t, iccidX) {
		t.Fatal("a line without the field reads off")
	}
	if err := setBindingOwner(3, iccidY, "M", "private", "refRelayGateA", "pubRelayGateA"); err != nil {
		t.Fatal(err)
	}
	want := "v1\n" + old + "\n3|" + iccidY + "|" + b64s("M") + "|private|" + relayGateOwnerA + "\n"
	if b := readBindingsFile(t); string(b) != want {
		t.Fatalf("a bind of another SIM wrote\n%q\nwant\n%q", b, want)
	}
	if relayGateOff(t, iccidX) || relayGateOff(t, iccidY) {
		t.Fatal("a SIM whose switch was never turned off reads off")
	}
	if got := driveLogin(t, t.TempDir(), "SET-SIM-RELAY\n"+iccidY+"\n0\n"); got != "OK" {
		t.Fatalf("SET-SIM-RELAY 0 of the other SIM answered %q, want OK", got)
	}
	want = "v1\n" + old + "\n3|" + iccidY + "|" + b64s("M") + "|private|" + relayGateOwnerA + "|norelay\n"
	if b := readBindingsFile(t); string(b) != want {
		t.Fatalf("turning the other SIM off wrote\n%q\nwant\n%q", b, want)
	}
}

// G2: TestRelayGateOffAndOnRoundTrip: off writes "|norelay" and reads back off, on removes the field, and a request that
// changes nothing answers OK UNCHANGED and writes nothing, in either spelling of the ICCID.
func TestRelayGateOffAndOnRoundTrip(t *testing.T) {
	old := relayGateLine(iccidX, relayGateOwnerA)
	repairFixture(t, "v1\n"+old+"\n")
	before := relayGateAgeFile(t)
	if got := driveLogin(t, t.TempDir(), "SET-SIM-RELAY\n"+iccidX+"\n1\n"); got != "OK UNCHANGED" {
		t.Fatalf("SET-SIM-RELAY 1 of a SIM that is on answered %q, want OK UNCHANGED", got)
	}
	relayGateUnchanged(t, "an UNCHANGED SET-SIM-RELAY 1", []byte("v1\n"+old+"\n"), before)
	if got := driveLogin(t, t.TempDir(), "SET-SIM-RELAY\n"+iccidX+"\n0\n"); got != "OK" {
		t.Fatalf("SET-SIM-RELAY 0 answered %q, want OK", got)
	}
	off := "v1\n" + old + "|norelay\n"
	if b := readBindingsFile(t); string(b) != off {
		t.Fatalf("SET-SIM-RELAY 0 wrote %q, want %q", b, off)
	}
	if !relayGateOff(t, iccidX) {
		t.Fatal("the switch turned off reads on")
	}
	noBindingsTemp(t)
	before = relayGateAgeFile(t)
	for _, ic := range []string{iccidX, iccidX + "F"} {
		if got := driveLogin(t, t.TempDir(), "SET-SIM-RELAY\n"+ic+"\n0\n"); got != "OK UNCHANGED" {
			t.Fatalf("SET-SIM-RELAY 0 of %q again answered %q, want OK UNCHANGED", ic, got)
		}
	}
	relayGateUnchanged(t, "an UNCHANGED SET-SIM-RELAY 0", []byte(off), before)
	if got := driveLogin(t, t.TempDir(), "SET-SIM-RELAY\n"+iccidX+"F\n1\n"); got != "OK" {
		t.Fatalf("SET-SIM-RELAY 1 answered %q, want OK", got)
	}
	if b := readBindingsFile(t); string(b) != "v1\n"+old+"\n" {
		t.Fatalf("SET-SIM-RELAY 1 wrote %q, want the five-field line back", b)
	}
	if relayGateOff(t, iccidX) {
		t.Fatal("the switch turned on reads off")
	}
}

// G3: TestRelayGateAnyOtherSixthFieldIsDamaged: only "norelay" is a sixth field; any other, an empty seventh or a
// seventh field is a damaged line, never read as unbound (the NWP-20260930-04 rule).
func TestRelayGateAnyOtherSixthFieldIsDamaged(t *testing.T) {
	old := relayGateLine(iccidX, relayGateOwnerA)
	for _, tail := range []string{"|norelayx", "|on", "|norelay|", "|norelay|norelay", "|", "|NORELAY", "|norelay\r"} {
		repairFixture(t, "v1\n"+old+tail+"\n")
		st := readBindingsState()
		if len(st.lines) != 0 || !st.flawed || len(st.damaged) != 1 || damagedLineICCID(st.damaged[0]) != normICCID(iccidX) {
			t.Fatalf("a line ending %q reads %+v, want one damaged line", tail, st)
		}
		if simUnboundNow(simTag(iccidX)) {
			t.Fatalf("a line ending %q reads as an unbound SIM", tail)
		}
		if got := driveLogin(t, t.TempDir(), "GET-BINDINGS\n"); got != "OK\nDAMAGED" {
			t.Fatalf("GET-BINDINGS of a line ending %q answered %q, want OK and DAMAGED", tail, got)
		}
	}
	repairFixture(t, "v1\n"+old+"|norelay\n")
	if !relayGateOff(t, iccidX) {
		t.Fatal("a line ending |norelay reads on")
	}
}

// G4: TestRelayGateTheWritersKeepTheSwitch: a re-bind, a new co-owner, the removal of one owner, a profile delete, a
// rename and the repair all keep a SIM's switch off; a SIM bound for the first time is on; the last owner's removal
// takes the switch with the line.
func TestRelayGateTheWritersKeepTheSwitch(t *testing.T) {
	repairFixture(t, "v1\n"+relayGateLine(iccidX, relayGateOwnerA)+"|norelay\n")
	steps := []struct {
		what string
		do   func() error
	}{
		{"a re-bind", func() error {
			return setBindingOwner(4, iccidX+"F", "L2", "notify", "refRelayGateA", "pubRelayGateA2")
		}},
		{"a new co-owner", func() error {
			return setBindingOwner(4, iccidX, "L2", "notify", "refRelayGateB", "pubRelayGateB")
		}},
		{"a removal of one owner", func() error {
			if err := setBindingOwner(4, iccidX, "L2", "notify", "refRelayGateC", "pubRelayGateC"); err != nil {
				return err
			}
			_, err := removeBindingOwner(iccidX, "refRelayGateC")
			return err
		}},
		{"a profile delete of one owner", func() error {
			_, err := removeBindingOwnerEverywhere("refRelayGateA")
			return err
		}},
		{"a rename", func() error {
			_, err := renameBindingOwnerEverywhere("refRelayGateB", "refRelayGateD")
			return err
		}},
	}
	for _, s := range steps {
		if err := s.do(); err != nil {
			t.Fatalf("%s: %v", s.what, err)
		}
		if !relayGateOff(t, iccidX) {
			t.Fatalf("%s turned the switch on", s.what)
		}
		if b := readBindingsFile(t); !strings.Contains(string(b), "|norelay\n") {
			t.Fatalf("%s wrote %q, with no norelay field", s.what, b)
		}
	}
	if b := relayGateState(t).lines[0]; len(b.Owners) != 1 || b.Owners[0].ProfileRef != "refRelayGateD" {
		t.Fatalf("the steps left the owners %+v, want refRelayGateD alone", b.Owners)
	}
	if err := setBindingOwner(5, iccidY, "N", "open", "refRelayGateD", "pubRelayGateB"); err != nil {
		t.Fatal(err)
	}
	if relayGateOff(t, iccidY) {
		t.Fatal("a SIM bound for the first time reads off")
	}
	if _, err := removeBindingOwner(iccidX, "refRelayGateD"); err != nil {
		t.Fatal(err)
	}
	if b := readBindingsFile(t); strings.Contains(string(b), "norelay") || strings.Contains(string(b), iccidX) {
		t.Fatalf("the last owner's removal left %q", b)
	}
	if err := setBindingOwner(4, iccidX, "L", "open", "refRelayGateD", "pubRelayGateB"); err != nil {
		t.Fatal(err)
	}
	if relayGateOff(t, iccidX) {
		t.Fatal("a SIM bound again after its line was removed reads off")
	}

	repairFixture(t, "v1\n"+relayGateLine(iccidX, relayGateOwnerA)+"|norelay\n2|garbage\n")
	if got := driveLogin(t, t.TempDir(), "REPAIR-BINDINGS\n"); got != "OK REPAIRED 1" {
		t.Fatalf("REPAIR-BINDINGS answered %q, want OK REPAIRED 1", got)
	}
	if !relayGateOff(t, iccidX) {
		t.Fatal("the repair turned the switch on")
	}
}

// G5: TestRelayGateVerbReplies: NOTFOUND for a SIM no line names, ERR damaged for an unreadable file or a SIM only a
// damaged line names, ERR for a malformed request before the file is read, and ERR io for a failed write; none of
// those writes. A good line beside a damaged one is set, and the damaged line is carried.
func TestRelayGateVerbReplies(t *testing.T) {
	good := "v1\n" + relayGateLine(iccidY, relayGateOwnerA) + "\n"
	for _, c := range []struct{ body, req, want string }{
		{good, "SET-SIM-RELAY\n" + iccidX + "\n0\n", "NOTFOUND"},
		{"v1\n#2|" + iccidX + "|\n", "SET-SIM-RELAY\n" + iccidX + "\n0\n", "ERR damaged"},
		{good + "2|" + iccidX + "|garbage\n", "SET-SIM-RELAY\n" + iccidX + "F\n0\n", "ERR damaged"},
		{good, "SET-SIM-RELAY\n" + iccidY + "\n2\n", "ERR"},
		{good, "SET-SIM-RELAY\n" + iccidY + "\n\n", "ERR"},
		{good, "SET-SIM-RELAY\n" + iccidY + "\noff\n", "ERR"},
		{good, "SET-SIM-RELAY\n" + iccidY + "\n0\r\n", "ERR"},
		{good, "SET-SIM-RELAY\n" + iccidY + "\r\n0\n", "ERR"},
		{good, "SET-SIM-RELAY\n\n0\n", "ERR"},
		{good, "SET-SIM-RELAY\nF\n0\n", "ERR"},
		{good, "SET-SIM-RELAY\n89|1\n0\n", "ERR"},
	} {
		repairFixture(t, c.body)
		before := relayGateAgeFile(t)
		if got := driveLogin(t, t.TempDir(), c.req); got != c.want {
			t.Fatalf("%q on %q answered %q, want %q", c.req, c.body, got, c.want)
		}
		relayGateUnchanged(t, c.req, []byte(c.body), before)
	}

	repairFixture(t, "")
	if got := driveLogin(t, t.TempDir(), "SET-SIM-RELAY\n"+iccidX+"\n0\n"); got != "NOTFOUND" {
		t.Fatalf("SET-SIM-RELAY with no bindings.conf answered %q, want NOTFOUND", got)
	}
	if _, err := os.Stat(bindingsPath); !os.IsNotExist(err) {
		t.Fatal("SET-SIM-RELAY with no bindings.conf minted one")
	}
	if err := os.Mkdir(bindingsPath, 0o700); err != nil {
		t.Fatal(err)
	}
	if got := driveLogin(t, t.TempDir(), "SET-SIM-RELAY\n"+iccidX+"\n0\n"); got != "ERR damaged" {
		t.Fatalf("SET-SIM-RELAY with a directory at the path answered %q, want ERR damaged", got)
	}
	if got := driveLogin(t, t.TempDir(), "SET-SIM-RELAY\n"+iccidX+"\n9\n"); got != "ERR" {
		t.Fatalf("a malformed SET-SIM-RELAY with a directory at the path answered %q, want ERR before any read", got)
	}

	withDamage := good + "2|" + iccidX + "|garbage\n"
	repairFixture(t, withDamage)
	if got := driveLogin(t, t.TempDir(), "SET-SIM-RELAY\n"+iccidY+"\n0\n"); got != "OK" {
		t.Fatalf("SET-SIM-RELAY of a good line beside a damaged one answered %q, want OK", got)
	}
	want := "v1\n" + relayGateLine(iccidY, relayGateOwnerA) + "|norelay\n#rebuilt\n#2|" + iccidX + "|garbage\n"
	if b := readBindingsFile(t); string(b) != want {
		t.Fatalf("SET-SIM-RELAY beside a damaged line wrote\n%q\nwant\n%q", b, want)
	}

	if os.Geteuid() != 0 {
		repairFixture(t, good)
		dir := filepath.Dir(bindingsPath)
		t.Cleanup(func() { os.Chmod(dir, 0o700) })
		if err := os.Chmod(dir, 0o500); err != nil {
			t.Fatal(err)
		}
		if got := driveLogin(t, t.TempDir(), "SET-SIM-RELAY\n"+iccidY+"\n0\n"); got != "ERR io" {
			t.Fatalf("SET-SIM-RELAY with a read-only directory answered %q, want ERR io", got)
		}
		if b := readBindingsFile(t); string(b) != good {
			t.Fatalf("a failed SET-SIM-RELAY changed the file to %q", b)
		}
		os.Chmod(dir, 0o700)
	}
}

// G5: TestRelayGateVerbIsGateOnlyAndAnswersBusy: a roamed caller gets DENIED and writes nothing; a held sessionMu answers
// BUSY at once and writes nothing; the same request sets the switch once the lock is free.
func TestRelayGateVerbIsGateOnlyAndAnswersBusy(t *testing.T) {
	body := "v1\n" + relayGateLine(iccidY, relayGateOwnerA) + "\n"
	req := "SET-SIM-RELAY\n" + iccidY + "\n0\n"
	repairFixture(t, body)
	asCaller(t, 1010123, 10123)
	if got := replyWithin(t, 5*time.Second, req, "a roamed caller's SET-SIM-RELAY"); got != "DENIED" {
		t.Fatalf("SET-SIM-RELAY from a roamed caller answered %q, want DENIED", got)
	}
	if b := readBindingsFile(t); string(b) != body {
		t.Fatalf("a refused SET-SIM-RELAY changed bindings.conf to %q", b)
	}
	asGate(t)
	func() {
		sessionMu.Lock()
		defer sessionMu.Unlock()
		if got := replyWhileHeld(t, 5*time.Second, req, req); got != "BUSY" {
			t.Fatalf("SET-SIM-RELAY while sessionMu is held replied %q, want BUSY", got)
		}
	}()
	if b := readBindingsFile(t); string(b) != body {
		t.Fatalf("a BUSY SET-SIM-RELAY changed bindings.conf to %q", b)
	}
	if got := driveLogin(t, t.TempDir(), req); got != "OK" {
		t.Fatalf("SET-SIM-RELAY with sessionMu free answered %q, want OK", got)
	}
}

// G6: TestRelayGateGetBindingsListsRelayOff: GET-BINDINGS lists RELAY-OFF for the SIM whose switch is off and for no
// other, after the marks and before DAMAGED, and every SIM line stays five fields. NWP-20261220-21: the flag is off
// here, so RELAY-FLAG OFF follows the RELAY-OFF lines (TestRelayGateGetBindingsSaysTheFlagIsOff).
func TestRelayGateGetBindingsListsRelayOff(t *testing.T) {
	t.Setenv("NOWHERE_CALL_RELAY", "")
	sim := func(iccid string) string { return "2|" + iccid + "|" + b64s("L") + "|open|1\n" }
	for _, c := range []struct{ body, want string }{
		{"v1\n" + relayGateLine(iccidX, relayGateOwnerA) + "|norelay\n" + relayGateLine(iccidY, relayGateOwnerA, relayGateOwnerB) + "\n" +
			"#rebuilt\n#mine|" + iccidZ + "|\n#3|" + iccidRelayW + "|\n",
			"OK\n" + sim(iccidX) + "2|" + iccidY + "|" + b64s("L") + "|open|2\nREBUILT\nMINE " + iccidZ + "\nRELAY-OFF " + iccidX + "\nRELAY-FLAG OFF\nDAMAGED"},
		{"v1\n" + relayGateLine(iccidX, relayGateOwnerA) + "|norelay\n#3|" + iccidRelayW + "|\n",
			"OK\n" + sim(iccidX) + "RELAY-OFF " + iccidX + "\nRELAY-FLAG OFF\nDAMAGED"},
		{"v1\n" + relayGateLine(iccidX, relayGateOwnerA) + "|norelay\n",
			"OK\n" + sim(iccidX) + "RELAY-OFF " + iccidX + "\nRELAY-FLAG OFF"},
		{"v1\n" + relayGateLine(iccidX, relayGateOwnerA) + "\n", "OK\n" + sim(iccidX) + "RELAY-FLAG OFF"},
	} {
		repairFixture(t, c.body)
		got := driveLogin(t, t.TempDir(), "GET-BINDINGS\n")
		if got != c.want {
			t.Errorf("GET-BINDINGS of %q answered\n%q\nwant\n%q", c.body, got, c.want)
		}
		for _, l := range strings.Split(got, "\n") {
			if strings.Contains(l, "|") && len(strings.Split(l, "|")) != 5 {
				t.Errorf("GET-BINDINGS listed the SIM line %q, not five fields", l)
			}
		}
	}
}

// G7: TestRelayGateGetBindingsSaysTheFlagIsOff (NWP-20261220-21, call relay R7): while NOWHERE_CALL_RELAY is not
// exactly "1", GET-BINDINGS holds one "RELAY-FLAG OFF" line after the RELAY-OFF lines and before DAMAGED, so owner
// mode's SIM form shows no gate switch (docs/call-relay.md 6.2a); with "1" the line is absent. NONE and ERR damaged
// stay as they are, and the line holds no '|' and does not start with "RELAY-OFF ", so the SIM-line readers skip it.
func TestRelayGateGetBindingsSaysTheFlagIsOff(t *testing.T) {
	sim := "2|" + iccidX + "|" + b64s("L") + "|open|1\n"
	damaged := "v1\n" + relayGateLine(iccidX, relayGateOwnerA) + "|norelay\n#3|" + iccidRelayW + "|\n"
	clean := "v1\n" + relayGateLine(iccidX, relayGateOwnerA) + "\n"
	for _, c := range []struct {
		flag, set bool
		value     string
	}{{set: false}, {set: true, value: ""}, {set: true, value: "0"}, {set: true, value: "true"}, {set: true, value: " 1"}, {flag: true, set: true, value: "1"}} {
		if c.set {
			t.Setenv("NOWHERE_CALL_RELAY", c.value)
		} else {
			old, had := os.LookupEnv("NOWHERE_CALL_RELAY")
			os.Unsetenv("NOWHERE_CALL_RELAY")
			if had {
				t.Cleanup(func() { os.Setenv("NOWHERE_CALL_RELAY", old) })
			}
		}
		marker := "RELAY-FLAG OFF\n"
		if c.flag {
			marker = ""
		}
		for _, f := range []struct{ body, want string }{
			{damaged, "OK\n" + sim + "RELAY-OFF " + iccidX + "\n" + marker + "DAMAGED"},
			{clean, strings.TrimSuffix("OK\n"+sim+marker, "\n")},
			{"v1\n", "NONE"},
			{"v1\n#3|" + iccidRelayW + "|\n", "OK\nDAMAGED"},
		} {
			repairFixture(t, f.body)
			if got := driveLogin(t, t.TempDir(), "GET-BINDINGS\n"); got != f.want {
				t.Errorf("NOWHERE_CALL_RELAY=%q (set %v): GET-BINDINGS of %q answered\n%q\nwant\n%q", c.value, c.set, f.body, got, f.want)
			}
		}
	}
	if l := strings.TrimSuffix(relayFlagReplyOff(t), "\n"); strings.Contains(l, "|") || strings.HasPrefix(l, "RELAY-OFF ") {
		t.Errorf("the flag line %q holds a '|' or starts with RELAY-OFF", l)
	}
}

// relayFlagReplyOff is relayFlagReply's line with the flag off.
func relayFlagReplyOff(t *testing.T) string {
	t.Setenv("NOWHERE_CALL_RELAY", "")
	return relayFlagReply()
}
