package main

// NWP-20261228-09: the mint gate (rec_mint.go). The markers recContactRun and recEventRun write with NOWHERE_CONVERGE=1
// only, and the login daemon's GET-REC-MINT. Every test has its own profile name and its own NOWHERE_STATE
// (recBaseEnv).

import (
	"bufio"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func rmExists(f string) bool { _, err := os.Stat(f); return f != "" && err == nil }

// rmSignin runs both base reads of profile on the fixtures; each must write its table.
func rmSignin(t *testing.T, prof, pass string) {
	t.Helper()
	if rc, out := recContactDo(t, prof, pass, recContactFixture); rc != 0 {
		t.Fatalf("contact: rc %d %q", rc, out)
	}
	if rc, out := recEventDo(t, prof, pass, recEventFixture); rc != 0 {
		t.Fatalf("event: rc %d %q", rc, out)
	}
}

// TestRecMintMarker: NOWHERE_CONVERGE=1 writes both markers after the tables; measure and off write none; a failed
// read, an empty stdin and a failed table write each leave no marker.
func TestRecMintMarker(t *testing.T) {
	const prof, pass = "rmMarkerProf", "pw-mint-marker"
	recBaseEnv(t, "1", prof, recBaseDK1)
	rmSignin(t, prof, pass)
	mc, me := recBaseFile(prof, pass, "mintc"), recBaseFile(prof, pass, "minte")
	if !rmExists(mc) || !rmExists(me) {
		t.Fatalf("=1: contact marker %v, event marker %v, want both", rmExists(mc), rmExists(me))
	}
	if !rmExists(recBaseFile(prof, pass, "contact")) || !rmExists(recBaseFile(prof, pass, "event")) {
		t.Fatal("=1: a marker without its table")
	}
	if mc == recBaseFile(prof, pass, "contact") || mc == me || filepath.Dir(mc) != filepath.Join(convergeDir(), "rec") {
		t.Error("the markers are not their own files under convergeDir()/rec")
	}

	// a failed contact read removes the contact marker, and leaves the event's alone
	if rc, _ := recContactDo(t, prof, pass, "c\tzz\n"); rc != 1 {
		t.Fatalf("a bad contact read: rc %d, want 1", rc)
	}
	if rmExists(mc) || !rmExists(me) {
		t.Errorf("a failed contact read: contact marker %v (want none), event marker %v (want kept)", rmExists(mc), rmExists(me))
	}
	if rc, _ := recEventDo(t, prof, pass, ""); rc != 1 {
		t.Fatalf("an empty event read: rc %d, want 1", rc)
	}
	if rmExists(me) {
		t.Error("an empty event read kept the event marker")
	}

	// a failed table write leaves no marker
	rmSignin(t, prof, pass)
	os.Remove(recBaseFile(prof, pass, "contact"))
	if err := os.MkdirAll(filepath.Join(recBaseFile(prof, pass, "contact"), "block"), 0o700); err != nil {
		t.Fatal(err)
	}
	if rc, out := recContactDo(t, prof, pass, recContactFixture); rc != 1 || out != "rec base contact: unread write\n" {
		t.Fatalf("a failed write: rc %d %q", rc, out)
	}
	if rmExists(mc) || !rmExists(me) {
		t.Errorf("a failed table write: contact marker %v (want none), event marker %v (want kept)", rmExists(mc), rmExists(me))
	}

	for _, mode := range []string{"measure", "", "0", "1"} {
		const p2 = "rmMarkerOther"
		if mode == "1" {
			t.Setenv("NOWHERE_CONVERGE_REC", "0") // the records are held back
		}
		recBaseEnv(t, mode, p2, recBaseDK1)
		if mode == "" {
			os.Unsetenv("NOWHERE_CONVERGE")
		}
		recContactDo(t, p2, pass, recContactFixture)
		recEventDo(t, p2, pass, recEventFixture)
		os.Unsetenv("NOWHERE_CONVERGE") // recWireFile is the path whatever the flag says
		if rmExists(recWireFile(p2, pass, "mintc")) || rmExists(recWireFile(p2, pass, "minte")) {
			t.Errorf("mode %q wrote a mint marker", mode)
		}
		if mode == "measure" && !rmExists(recWireFile(p2, pass, "contact")) {
			t.Error("measure: no contact table (the case did not run)")
		}
	}
}

// rmSession is a live session of prof for Android user 10, the caller that user unless refused.
func rmSession(t *testing.T, prof, pass string, refused bool) string {
	t.Helper()
	dest := t.TempDir()
	if err := writeRoamSession(dest, prof, pass, "10", "", true); err != nil {
		t.Fatal(err)
	}
	old := sessionPeerUID
	t.Cleanup(func() { sessionPeerUID = old })
	uid := 10*100000 + 10123
	if refused {
		uid = 11*100000 + 10123
	}
	sessionPeerUID = func(net.Conn) int { return uid }
	return dest
}

// rmGet drives GET-REC-MINT; it returns the reply line and the stderr the handler wrote.
func rmGet(t *testing.T, dest string) (string, string) {
	t.Helper()
	ef, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stderr
	os.Stderr = ef
	got := skipNoticeVerbDrive(t, "", func(c net.Conn, _ *bufio.Reader) { handleGetRecMint(c, dest) })
	os.Stderr = saved
	ef.Close()
	eb, _ := os.ReadFile(ef.Name())
	return got, string(eb)
}

// TestRecMintVerb: GET-REC-MINT names the kinds whose marker the sign-in wrote, contact before event, read with the
// daemon's NOWHERE_CONVERGE unset; NONE for no marker, no session or a refused caller. One count line on stderr.
func TestRecMintVerb(t *testing.T) {
	const prof, pass = "rmVerbProf", "pw-mint-verb"
	recBaseEnv(t, "1", prof, recBaseDK1)
	rmSignin(t, prof, pass)
	os.Unsetenv("NOWHERE_CONVERGE") // the login daemon has no flag (t.Setenv restores it)
	mc, me := recWireFile(prof, pass, "mintc"), recWireFile(prof, pass, "minte")
	dest := rmSession(t, prof, pass, false)

	got, errl := rmGet(t, dest)
	if got != "OK contact event" {
		t.Fatalf("both markers: %q, want OK contact event", got)
	}
	if errl != "[logind] get-rec-mint: kinds=2\n" || strings.Contains(errl, prof) {
		t.Errorf("the stderr line %q, want the count alone", errl)
	}
	eb, _ := os.ReadFile(me)
	os.Remove(me)
	if got, _ := rmGet(t, dest); got != "OK contact" {
		t.Errorf("the contact marker alone: %q, want OK contact", got)
	}
	os.Remove(mc)
	if err := os.WriteFile(me, eb, 0o600); err != nil {
		t.Fatal(err)
	}
	if got, _ := rmGet(t, dest); got != "OK event" {
		t.Errorf("the event marker alone: %q, want OK event", got)
	}
	os.Remove(me)
	if got, errl := rmGet(t, dest); got != "NONE" || errl != "[logind] get-rec-mint: none\n" {
		t.Errorf("no marker: %q %q, want NONE", got, errl)
	}

	// a refused caller and no session are NONE, both markers present
	t.Setenv("NOWHERE_CONVERGE", "1")
	rmSignin(t, prof, pass)
	os.Unsetenv("NOWHERE_CONVERGE")
	if !rmExists(mc) || !rmExists(me) {
		t.Fatal("the second sign-in wrote no markers")
	}
	if got, _ := rmGet(t, rmSession(t, prof, pass, true)); got != "NONE" {
		t.Errorf("a refused caller: %q, want NONE", got)
	}
	if got, _ := rmGet(t, t.TempDir()); got != "NONE" {
		t.Errorf("no session: %q, want NONE", got)
	}
}
