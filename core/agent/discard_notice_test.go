package main

// NWP-20261211-02: the agent half of slice 2 (discard_notice.go) on slice 1b's handset model (converge_test.go). Each
// test has its own profile name; each phone has its own NOWHERE_STATE and its own device label.

import (
	"bufio"
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// dnClock is the tests' discard clock: a fixed minute a test can move.
var dnClock = time.Date(2026, 12, 11, 9, 30, 0, 0, time.UTC)

// dnSetup pins the discard clock and gives the test a device-label setter (deviceModelFn stubbed to "").
func dnSetup(t *testing.T) (setLabel func(string), advance func(time.Duration)) {
	t.Helper()
	oldPath, oldModel, oldNow, oldHook := deviceLabelPath, deviceModelFn, discardNoticeNow, discardNoticeBeforeWrite
	t.Cleanup(func() {
		deviceLabelPath, deviceModelFn, discardNoticeNow, discardNoticeBeforeWrite = oldPath, oldModel, oldNow, oldHook
	})
	deviceLabelPath = filepath.Join(t.TempDir(), "device-label")
	deviceModelFn = func() string { return "" }
	now := dnClock
	discardNoticeNow = func() time.Time { return now }
	setLabel = func(l string) {
		t.Helper()
		if l == "" {
			os.Remove(deviceLabelPath)
			return
		}
		if err := os.WriteFile(deviceLabelPath, []byte(l+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	advance = func(d time.Duration) { now = now.Add(d) }
	return setLabel, advance
}

func dnMinute(d time.Duration) int64 { return dnClock.Add(d).Unix() / 60 }

// dnRefWant computes the record's address INSIDE the test, never through discardNoticeRef.
func dnRefWant(dk []byte, info string) string {
	m := hmac.New(sha256.New, dk)
	m.Write([]byte(info))
	return hex.EncodeToString(m.Sum(nil))
}

func dnDK(t *testing.T, p *cvPhone) []byte {
	t.Helper()
	dk, _, ok := resolveKey(p.base, p.name, p.pass)
	if !ok {
		t.Fatal("the profile's DK does not open")
	}
	return dk
}

// dnRecord opens the stored record; present=false when there is none.
func dnRecord(t *testing.T, p *cvPhone) (rec discardNoticeRecord, raw string, present bool) {
	t.Helper()
	dk := dnDK(t, p)
	b, ok := getRefBytes(p.base, dnRefWant(dk, "nowhere-discard-notice-v1"))
	if !ok {
		return rec, "", false
	}
	pt, ok := unwrap(dk, strings.TrimSpace(string(b)))
	if !ok {
		t.Fatal("the record does not open under the profile's DK")
	}
	if err := json.Unmarshal(pt, &rec); err != nil {
		t.Fatal(err)
	}
	return rec, string(b), true
}

// dnHead is a scope's stored head manifest.
func dnHead(t *testing.T, p *cvPhone, scope string) (m chunkManifest) {
	t.Helper()
	p.do(func() {
		key, mb, _, ok := resolveKeyHead(p.base, p.name+scope, p.pass)
		if !ok {
			t.Fatalf("scope %q: no head", scope)
		}
		pt := unseal(key, mb)
		if json.Unmarshal(pt[len(cdcMagic):], &m) != nil {
			t.Fatalf("scope %q: the head does not parse", scope)
		}
	})
	return m
}

// dnHeadRaw is a scope's stored head manifest as JSON keys, to see whether "pby" is there at all.
func dnHeadHasPby(t *testing.T, p *cvPhone, scope string) bool {
	t.Helper()
	var has bool
	p.do(func() {
		key, mb, _, ok := resolveKeyHead(p.base, p.name+scope, p.pass)
		if !ok {
			t.Fatalf("scope %q: no head", scope)
		}
		var m map[string]json.RawMessage
		if json.Unmarshal(unseal(key, mb)[len(cdcMagic):], &m) != nil {
			t.Fatalf("scope %q: the head does not parse", scope)
		}
		_, has = m["pby"]
	})
	return has
}

// dnSession is a live session of p's profile for Android user 10, and the caller set to that user.
func dnSession(t *testing.T, p *cvPhone) string {
	t.Helper()
	dest := t.TempDir()
	if err := writeRoamSession(dest, p.name, p.pass, "10", "", true); err != nil {
		t.Fatal(err)
	}
	old := sessionPeerUID
	t.Cleanup(func() { sessionPeerUID = old })
	sessionPeerUID = func(net.Conn) int { return 10*100000 + 10123 }
	return dest
}

func dnGet(t *testing.T, p *cvPhone, dest string) (got string) {
	t.Helper()
	p.do(func() {
		got = skipNoticeVerbDrive(t, "", func(c net.Conn, _ *bufio.Reader) { handleGetDiscardNotice(c, dest, p.base) })
	})
	return got
}

func dnShown(t *testing.T, p *cvPhone, dest, req string) (got string) {
	t.Helper()
	p.do(func() {
		got = skipNoticeVerbDrive(t, req, func(c net.Conn, r *bufio.Reader) { handleDiscardNoticeShown(c, r, dest, p.base) })
	})
	return got
}

func dnNow(t *testing.T, p *cvPhone, dest, req string) (got string) {
	t.Helper()
	p.do(func() {
		got = skipNoticeVerbDrive(t, req, func(c net.Conn, r *bufio.Reader) { handleGetDiscardNow(c, r, dest) })
	})
	return got
}

// dnWinnerWorld: A and B change one package; A seals first; B's round discards it. It returns B's save log.
func dnWinnerWorld(t *testing.T, name, mode string, setLabel func(string)) (a, b *cvPhone, log string) {
	t.Helper()
	setLabel("Seed Phone")
	ps := cvWorld(t, name, mode, 2, "com.a.x")
	a, b = ps[0], ps[1]
	setLabel("Phone A")
	a.change("com.a.x", "A", cvAllScopes...)
	a.save("w1")
	setLabel("Phone B")
	b.change("com.a.x", "B", cvAllScopes...)
	log = b.save("w2")
	return a, b, log
}

func TestDiscardNoticeWinner(t *testing.T) {
	setLabel, _ := dnSetup(t)
	a, b, _ := dnWinnerWorld(t, "dnwinner", "1", setLabel)
	for _, sc := range cvAllScopes {
		cvWant(t, b, sc, "com.a.x", "A "+sc)
		if got := dnHead(t, b, sc).PkgBy["com.a.x"]; got != "Phone A" {
			t.Fatalf("scope %q: B's head names %q as the winner of the package, want A's label", sc, got)
		}
	}
	_ = a
	rec, _, ok := dnRecord(t, b)
	if !ok {
		t.Fatal("B's discarding round wrote no record")
	}
	want := discardNoticeEntry{U: "com.a.x", W: "Phone A", L: "Phone B", T: dnMinute(0)}
	if len(rec.E) != 1 || rec.E[0] != want {
		t.Fatalf("the record holds %+v, want exactly [%+v]", rec.E, want)
	}
}

func TestDiscardNoticeOffMeasure(t *testing.T) {
	for _, mode := range []string{"0", "measure"} {
		t.Run(mode, func(t *testing.T) {
			setLabel, _ := dnSetup(t)
			_, b, _ := dnWinnerWorld(t, "dnoff"+mode, mode, setLabel)
			for _, sc := range cvAllScopes {
				if dnHeadHasPby(t, b, sc) {
					t.Fatalf("NOWHERE_CONVERGE=%s: scope %q's head carries a pby key", mode, sc)
				}
			}
			if _, _, ok := dnRecord(t, b); ok {
				t.Fatalf("NOWHERE_CONVERGE=%s wrote a discard record", mode)
			}
		})
	}
}

func TestDiscardNoticeCarried(t *testing.T) {
	setLabel, _ := dnSetup(t)
	setLabel("Seed Phone")
	ps := cvWorld(t, "dncarried", "1", 2, "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	setLabel("Phone A")
	a.change("com.a.x", "A", cvAllScopes...)
	a.save("c1")
	setLabel("Phone B")
	b.change("com.b.y", "B", cvAllScopes...)
	b.save("c2") // x is taken remote: it keeps A's label; y is B's
	for _, sc := range cvAllScopes {
		by := dnHead(t, b, sc).PkgBy
		if by["com.a.x"] != "Phone A" || by["com.b.y"] != "Phone B" {
			t.Fatalf("scope %q: B's head pby %v, want x=A (taken remote), y=B", sc, by)
		}
	}
	// A seals again under a new label: y is taken remote (B's label stays), x is unchanged here (A's label stays,
	// never the new one).
	setLabel("Phone A2")
	a.save("c3")
	for _, sc := range cvAllScopes {
		by := dnHead(t, a, sc).PkgBy
		if by["com.a.x"] != "Phone A" || by["com.b.y"] != "Phone B" {
			t.Fatalf("scope %q: A's later head pby %v, want x=A (unchanged), y=B (taken remote)", sc, by)
		}
	}
}

func TestDiscardNoticeNaming(t *testing.T) {
	setLabel, _ := dnSetup(t)
	setLabel("Phone A")
	es := []discardNoticeEntry{
		{U: "com.p.one", W: "Phone A", L: "Phone B", T: 10},
		{U: "com.p.two", W: "Phone C", L: "Phone A", T: 11},
		{U: "com.p.three", W: "", L: "", T: 12},
		{U: "com.p.four", W: "Tab\tbed\nphone", L: "Phone A", T: 13},
	}
	got := discardNoticeLines(es, 0, true)
	want := "com.p.one\t\tPhone B\t10\n" + "com.p.two\tPhone C\t\t11\n" + "com.p.three\t\t\t12\n" + "com.p.four\tTabbedphone\t\t13\n"
	if got != want {
		t.Fatalf("naming against this phone's label:\n%q\nwant\n%q", got, want)
	}
	setLabel("")
	if got := discardNoticeLines(es[:1], 0, true); got != "com.p.one\tPhone A\tPhone B\t10\n" {
		t.Fatalf("with no label here, both labels differ: %q", got)
	}
}

func TestDiscardNoticeShown(t *testing.T) {
	setLabel, advance := dnSetup(t)
	a, b, _ := dnWinnerWorld(t, "dnshown", "1", setLabel)
	dest := dnSession(t, b)
	m0 := dnMinute(0)
	if got, want := dnGet(t, b, dest), fmt.Sprintf("com.a.x\tPhone A\t\t%d\nEND", m0); got != want {
		t.Fatalf("B's GET-DISCARD-NOTICE: %q, want %q", got, want)
	}
	if got := dnShown(t, b, dest, strconv.FormatInt(m0, 10)+"\n"); got != "OK" {
		t.Fatalf("DISCARD-NOTICE-SHOWN: %q, want OK", got)
	}
	if got := dnGet(t, b, dest); got != "NONE" {
		t.Fatalf("B's GET-DISCARD-NOTICE after the mark: %q, want NONE", got)
	}
	setLabel("Phone A")
	destA := dnSession(t, a)
	if got := dnGet(t, a, destA); got != "NONE" {
		t.Fatalf("A's GET-DISCARD-NOTICE after the mark: %q, want NONE", got)
	}
	// A lower mark never lowers the record.
	if got := dnShown(t, a, destA, "1\n"); got != "OK" {
		t.Fatalf("a lower DISCARD-NOTICE-SHOWN: %q, want OK", got)
	}
	// A later discard shows again.
	advance(3 * time.Minute)
	a.change("com.a.x", "A3", cvAllScopes...)
	a.save("w3")
	setLabel("Phone B")
	b.change("com.a.x", "B3", cvAllScopes...)
	b.save("w4")
	if got, want := dnGet(t, b, dest), fmt.Sprintf("com.a.x\tPhone A\t\t%d\nEND", dnMinute(3*time.Minute)); got != want {
		t.Fatalf("a later discard: %q, want %q", got, want)
	}
}

func TestDiscardNoticeNow(t *testing.T) {
	setLabel, _ := dnSetup(t)
	_, b, _ := dnWinnerWorld(t, "dnnow", "1", setLabel)
	if d := cvDiscards(b); strings.Count(d, "\n") != 3 {
		t.Fatalf("setup: B's discard list should name the package in three scopes: %q", d)
	}
	dest := dnSession(t, b)
	m0 := dnMinute(0)
	if got, want := dnNow(t, b, dest, "0\n"), fmt.Sprintf("com.a.x\tPhone A\t\t%d\nEND", m0); got != want {
		t.Fatalf("GET-DISCARD-NOW 0: %q, want %q (one line however many scopes)", got, want)
	}
	if got := dnNow(t, b, dest, strconv.FormatInt(m0, 10)+"\n"); got != "NONE" {
		t.Fatalf("GET-DISCARD-NOW at the latest minute: %q, want NONE", got)
	}
	for _, req := range []string{"0", "x\n", "-1\n"} {
		if got := dnNow(t, b, dest, req); got != "ERR" {
			t.Fatalf("GET-DISCARD-NOW %q: %q, want ERR", req, got)
		}
	}
}

// TestDiscardNoticeLosers: B and C both lose one package to A in one minute. The record holds both losses, and
// GET-DISCARD-NOTICE lists both before the shown mark, so the mark never hides a loss the reply did not show.
func TestDiscardNoticeLosers(t *testing.T) {
	setLabel, _ := dnSetup(t)
	setLabel("Seed Phone")
	ps := cvWorld(t, "dnlosers", "1", 3, "com.a.x")
	a, b, c := ps[0], ps[1], ps[2]
	setLabel("Phone A")
	a.change("com.a.x", "A", cvAllScopes...)
	a.save("l1")
	setLabel("Phone B")
	b.change("com.a.x", "B", cvAllScopes...)
	b.save("l2")
	setLabel("Phone C")
	c.change("com.a.x", "C", cvAllScopes...)
	c.save("l3")
	dest := dnSession(t, c)
	m0 := dnMinute(0)
	want := fmt.Sprintf("com.a.x\tPhone A\tPhone B\t%d\ncom.a.x\tPhone A\t\t%d\nEND", m0, m0)
	if got := dnGet(t, c, dest); got != want {
		t.Fatalf("C's GET-DISCARD-NOTICE with two losing phones: %q, want %q", got, want)
	}
	if got := dnShown(t, c, dest, strconv.FormatInt(m0, 10)+"\n"); got != "OK" {
		t.Fatalf("DISCARD-NOTICE-SHOWN: %q, want OK", got)
	}
	if got := dnGet(t, c, dest); got != "NONE" {
		t.Fatalf("after the mark: %q, want NONE", got)
	}
}

// TestDiscardNoticeNowAll: a local list of 70 discarded packages answers all 70 at cursor 0. The stored record's
// cap of 64 is not the local reply's: a capped reply would let the chooser's cursor pass six losses unseen.
func TestDiscardNoticeNowAll(t *testing.T) {
	setLabel, _ := dnSetup(t)
	setLabel("Phone A")
	p := cvWorld(t, "dnnowall", "1", 1, "com.a.x")[0]
	dest := dnSession(t, p)
	units, won := map[string]bool{}, map[string]string{}
	for i := 1; i <= 70; i++ {
		u := fmt.Sprintf("com.now.p%02d", i)
		units[u], won[u] = true, "Phone B"
	}
	p.do(func() {
		for _, sc := range cvAllScopes {
			convergeAppendDiscards(p.name, p.pass, sc, units, won)
		}
	})
	got := dnNow(t, p, dest, "0\n")
	if n := strings.Count(got, "\n"); n != 70 || !strings.HasSuffix(got, "\nEND") {
		t.Fatalf("GET-DISCARD-NOW 0 over 70 local packages in three scopes: %d lines, want 70 then END\n%s", n, got)
	}
	for i := 1; i <= 70; i++ {
		if !strings.Contains(got, fmt.Sprintf("com.now.p%02d\tPhone B\t\t", i)) {
			t.Fatalf("GET-DISCARD-NOW 0 omits package %d:\n%s", i, got)
		}
	}
}

// The chooser asks this phone's login daemon which apps to put in place: every behind app, one with no lost change too. An
// app is marked as having Keystore keys (the stored data do not say, and the other phone may have signed in to it since);
// Android's own storages have none. A storage whose rows merge one by one on this phone is left out. No NOWHERE_CONVERGE
// there: the session's record of the behind apps names those storages.
func TestS18AppsBehindList(t *testing.T) {
	const sms, later = "com.android.providers.telephony", "com.n.later"
	ps := cvWorld(t, "s18abehind", "1", 2, s18aX, s18aY, sms)
	a, b := ps[0], ps[1]
	if got := s18aBehind(b); got != "" {
		t.Fatalf("a fresh session lists %q", got)
	}
	a.change(s18aX, "A1", s18aData...)
	a.change(later, "A1", s18aData...)
	a.change(sms, "A1", s18aData...)
	a.save("a1", s18aData...)
	b.save("b1", s18aData...)
	for _, c := range []struct {
		merge []string
		want  string
	}{
		{nil, "com.a.x keys=true com.android.providers.telephony keys=false com.n.later keys=true "},
		{[]string{sms}, "com.a.x keys=true com.n.later keys=true "},
	} {
		b.do(func() {
			p := convergeReadPins(b.name, b.pass)
			p.R = c.merge
			if err := convergeWrite(convergePinFile(b.name, b.pass), p); err != nil {
				t.Fatal(err)
			}
		})
		if got := s18aBehind(b); got != c.want {
			t.Errorf("the rows of %v merge here: the apps to put in place are %q, want %q", c.merge, got, c.want)
		}
	}
}

// s18aBehind is what the login daemon's list says, read without NOWHERE_CONVERGE as the daemon does.
func s18aBehind(p *cvPhone) (l string) {
	p.t.Helper()
	p.do(func() {
		p.t.Setenv("NOWHERE_CONVERGE", "")
		apps, keys := convergeBehind(p.name, p.pass)
		for _, u := range apps {
			l += fmt.Sprintf("%s keys=%v ", u, keys[u])
		}
		p.t.Setenv("NOWHERE_CONVERGE", "1")
	})
	return l
}

// The list of the lost edits on a full state disk: the part of a line that still fits is taken back, so the next save's
// first line stands on a line of its own.
//
// The file size limit counts for the whole process, and the go command's own testlog.txt and a coverage file are files of
// this process too, so the part with the limit runs in a process of its own.
func TestS18DiscardListOnAFullDisk(t *testing.T) {
	const child = "NOWHERE_TEST_FULL_DISK_CHILD"
	if os.Getenv(child) != "1" {
		cmd := exec.Command(os.Args[0], "-test.run=^TestS18DiscardListOnAFullDisk$", "-test.v", "-test.count=1")
		cmd.Env = append(os.Environ(), child+"=1")
		out, err := cmd.CombinedOutput()
		if err != nil || !bytes.Contains(out, []byte("--- PASS: TestS18DiscardListOnAFullDisk ")) {
			t.Fatalf("the part with the file size limit failed (%v):\n%s", err, out)
		}
		return
	}
	p := cvWorld(t, "s18discfull", "1", 1, s18aX)[0]
	p.do(func() {
		f := convergeDiscardFile(p.name, p.pass)
		lose := func() string {
			return captureStdout(t, func() { convergeAppendDiscards(p.name, p.pass, "", map[string]bool{s18aX: true}, nil) })
		}
		lose()
		one, err := os.ReadFile(f)
		if err != nil || bytes.Count(one, []byte("\n")) != 1 {
			t.Fatalf("fixture: %q (%v)", one, err)
		}
		var old syscall.Rlimit
		if err := syscall.Getrlimit(syscall.RLIMIT_FSIZE, &old); err != nil {
			t.Fatal(err)
		}
		if err := syscall.Setrlimit(syscall.RLIMIT_FSIZE, &syscall.Rlimit{Cur: uint64(len(one) + 10), Max: old.Max}); err != nil {
			t.Fatal(err)
		}
		l := lose()
		if err := syscall.Setrlimit(syscall.RLIMIT_FSIZE, &old); err != nil {
			t.Fatal(err)
		}
		if got, _ := os.ReadFile(f); !bytes.Equal(got, one) || !strings.Contains(l, "the discard list was not written") {
			t.Fatalf("after a write that did not fit the list holds %q, want %q; the log: %q", got, one, l)
		}
		lose()
		if got, _ := os.ReadFile(f); !bytes.Equal(got, append(append([]byte{}, one...), one...)) {
			t.Fatalf("the next line does not stand alone: %q", got)
		}
	})
}

// This session's list of the apps that are behind here. A file that does not read refuses the save: without the list such an
// app would read as this phone's own, and its older copy would go over the stored one. A file that reads and holds no list
// would refuse every save of the session, so the save goes on, and its own part replaces the file. In both cases the
// daemon's reply says that it does not know, never "none".
func TestS18BehindListThatDoesNotRead(t *testing.T) {
	ps := cvWorld(t, "s18pins", "1", 2, s18aX, s18aY)
	a, b := ps[0], ps[1]
	dest := dnSession(t, b)
	ask := func() (got string) {
		b.do(func() {
			t.Setenv("NOWHERE_CONVERGE", "") // the login daemon has none
			got = skipNoticeVerbDrive(t, "", func(c net.Conn, _ *bufio.Reader) { handleGetBehind(c, dest) })
			t.Setenv("NOWHERE_CONVERGE", "1")
		})
		return got
	}
	if got := ask(); got != "NONE" {
		t.Fatalf("a fresh session: %q, want NONE", got)
	}
	var list string
	b.do(func() { list = convergePinFile(b.name, b.pass) })
	a.change(s18aX, "A1", "")
	a.save("a1", "")
	if err := os.MkdirAll(list, 0o700); err != nil { // a folder in the file's place: every read of it fails
		t.Fatal(err)
	}
	b.change(s18aY, "B1", "")
	head := b.headOf("")
	rf, l := b.sealIn("b1", "")
	if rf == "" || sealRefusedWhy != "converge-head-moved" || !strings.Contains(l, "SEAL REFUSED -- the list of the apps that are behind here could not be read") {
		t.Fatalf("a save without the list: refused %q, why %q\n%s", rf, sealRefusedWhy, l)
	}
	if got := b.headOf(""); got != head {
		t.Fatalf("the refused save moved the stored head")
	}
	if got := ask(); got != "ERR" {
		t.Fatalf("a list that does not read: %q, want ERR", got)
	}
	if err := os.Remove(list); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(list, []byte("{not a list"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := ask(); got != "ERR" {
		t.Fatalf("a file that holds no list: %q, want ERR", got)
	}
	b.save("b2", "")
	cvWant(t, b, "", s18aX, "A1 ")
	cvWant(t, b, "", s18aY, "B1 ")
	if got := ask(); got != s18aX+"\tkeys\nEND" {
		t.Fatalf("after the save that replaced it: %q", got)
	}
}

// A save finds that an edit made here lost, and is stopped before its push lands. The next save lands. The person has one
// notice of that edit, in this session's list and in the record of the next sign-in. That sign-in shows it, also when a
// card has shown later losses in between.
func TestS18LostEditOfAStoppedSaveIsOneNotice(t *testing.T) {
	setLabel, advance := dnSetup(t)
	r := s18aRace(t, "s18stopped", s18aX, s18aY)
	a, b := r.a, r.b
	setLabel("Phone A")
	a.change(s18aX, "A1", "")
	a.save("a1", "")
	stands := r.get()
	setLabel("Phone B")
	b.change(s18aX, "B1", "")
	b.s18aCut("b1", "")
	r.set(stands) // stopped just before the store took it, so nothing after that was written either
	record := dnRefWant(b.critDK(""), "nowhere-discard-notice-v1")
	r.st.mu.Lock()
	delete(r.st.refs, record)
	r.st.mu.Unlock()
	if n := b.s18aNotices(s18aX); n != 1 {
		t.Fatalf("fixture: the stopped save lists the lost edit %d times, want 1: %q", n, cvDiscards(b))
	}
	if rec, _, ok := dnRecord(t, b); ok && len(rec.E) != 0 {
		t.Fatalf("fixture: the stopped save already sealed %d entries", len(rec.E))
	}
	dest, shown := dnSession(t, b), dnMinute(3*time.Minute)
	if got := dnShown(t, b, dest, strconv.FormatInt(shown, 10)+"\n"); got != "OK" { // a card on either phone, for a later loss
		t.Fatalf("DISCARD-NOTICE-SHOWN: %q, want OK", got)
	}
	advance(5 * time.Minute)
	b.save("b2", "")
	cvWant(t, b, "", s18aX, "A1 ")
	if n := b.s18aNotices(s18aX); n != 1 {
		t.Fatalf("one lost edit is listed %d times: %q", n, cvDiscards(b))
	}
	rec, _, ok := dnRecord(t, b)
	if !ok || len(rec.E) != 1 || rec.E[0].U != s18aX {
		t.Fatalf("the record of the next sign-in holds %+v, want the one lost edit", rec.E)
	}
	if got, want := dnGet(t, b, dest), fmt.Sprintf("%s\tPhone A\t\t%d\nEND", s18aX, shown+1); got != want {
		t.Fatalf("the card of the next sign-in: %q, want %q", got, want)
	}
}

// An entry that the record holds keeps its minute, and so does one that a card can still show.
func TestS18NoticeMinuteMovesOnlyWhenItWouldNotShow(t *testing.T) {
	e := func(u, l string, m int64) discardNoticeEntry { return discardNoticeEntry{U: u, W: "W", L: l, T: m} }
	cur := []discardNoticeEntry{e("held", "L", 5)}
	add := []discardNoticeEntry{e("held", "L", 5), e("held", "other", 5), e("old", "L", 9), e("new", "L", 10)}
	want := []discardNoticeEntry{e("held", "L", 5), e("held", "other", 10), e("old", "L", 10), e("new", "L", 10)}
	if got := discardNoticeUnshown(cur, add, 9); !discardNoticeSame(got, want) || add[1].T != 5 {
		t.Fatalf("got %+v (from %+v), want %+v", got, add, want)
	}
}

// The managed store. A sign-out asks the running save to stop after the save's head landed and before the notice is
// written: the store never gets the notice, so it does not count as written, and the sign-out's own save writes it.
func TestS18NoticeThatASignOutStoppedIsWrittenLater(t *testing.T) {
	setLabel, _ := dnSetup(t)
	setLabel("Seed Phone")
	ps := s18ManagedWorld(t, "s18stopnotice", 2, s18aX, s18aY)
	a, b := ps[0], ps[1]
	setLabel("Phone A")
	a.change(s18aX, "A1", "")
	a.save("a1", "")
	setLabel("Phone B")
	b.change(s18aX, "B1", "")
	sealStopSetup(t, true)
	var stop string
	discardNoticeBeforeWrite = func() {
		stop = filepath.Join(os.Getenv("NOWHERE_STATE"), sealStopFile)
		raiseSealStop(t, os.Getenv("NOWHERE_STATE"))
	}
	l := b.save("b1", "")
	discardNoticeBeforeWrite = nil
	if stop == "" || !strings.Contains(l, "push: discard notice not written (could not store)") {
		t.Fatalf("the staging did not hold, or a notice that the store never got counts as written:\n%s", l)
	}
	if rec, _, ok := dnRecord(t, b); ok && len(rec.E) != 0 {
		t.Fatalf("fixture: the stopped write stored %d entries", len(rec.E))
	}
	if err := os.Remove(stop); err != nil {
		t.Fatal(err)
	}
	b.change(s18aY, "B2", "")
	b.save("b2", "")
	if rec, _, ok := dnRecord(t, b); !ok || len(rec.E) != 1 || rec.E[0].U != s18aX {
		t.Fatalf("after the sign-out's own save the record holds %+v, want the one lost edit", rec.E)
	}
}

func TestDiscardNoticeUnionRace(t *testing.T) {
	setLabel, _ := dnSetup(t)
	setLabel("Seed Phone")
	ps := cvWorld(t, "dnunion", "1", 3, "com.a.x")
	a, b, c := ps[0], ps[1], ps[2]
	setLabel("Phone A")
	a.change("com.a.x", "A", cvAllScopes...)
	a.save("u1")
	setLabel("Phone B")
	b.change("com.a.x", "B", cvAllScopes...)
	b.save("u2")
	setLabel("Phone C")
	c.change("com.a.x", "C", cvAllScopes...)
	c.save("u3")
	rec, _, _ := dnRecord(t, c)
	if len(rec.E) != 2 || rec.E[0].L != "Phone B" || rec.E[1].L != "Phone C" {
		t.Fatalf("two handsets' discards: the record holds %+v, want B's and C's", rec.E)
	}

	// A race: another handset moves the record between this write's read and its write.
	moved := discardNoticeEntry{U: "com.r.one", W: "X", L: "Y", T: 5}
	mine := discardNoticeEntry{U: "com.r.two", W: "X", L: "Z", T: 6}
	discardNoticeBeforeWrite = func() {
		discardNoticeBeforeWrite = nil
		c.do(func() { writeDiscardNotice(c.base, c.name, c.pass, []discardNoticeEntry{moved}) })
	}
	var out string
	c.do(func() {
		out = captureStdout(t, func() { writeDiscardNotice(c.base, c.name, c.pass, []discardNoticeEntry{mine}) })
	})
	rec, _, _ = dnRecord(t, c)
	have := map[string]bool{}
	for _, e := range rec.E {
		have[e.U] = true
	}
	if !have["com.r.one"] || !have["com.r.two"] || len(rec.E) != 4 {
		t.Fatalf("after a race the record holds %+v, want both racers' entries and the two earlier ones\n%s", rec.E, out)
	}
	if !strings.Contains(out, "push: discard notice written n=1") {
		t.Fatalf("the retry did not write: %q", out)
	}

	// A record that keeps moving: one retry, then the fixed line.
	n := 0
	discardNoticeBeforeWrite = func() {
		n++
		hook := discardNoticeBeforeWrite
		discardNoticeBeforeWrite = nil
		c.do(func() {
			writeDiscardNotice(c.base, c.name, c.pass, []discardNoticeEntry{{U: "com.r.more", L: strconv.Itoa(n), T: 7}})
		})
		discardNoticeBeforeWrite = hook
	}
	c.do(func() {
		out = captureStdout(t, func() {
			writeDiscardNotice(c.base, c.name, c.pass, []discardNoticeEntry{{U: "com.r.lost", T: 8}})
		})
	})
	discardNoticeBeforeWrite = nil
	if !strings.Contains(out, "push: discard notice lost a race n=1") {
		t.Fatalf("two refusals: %q, want the lost-a-race line", out)
	}
}

func TestDiscardNoticeGate(t *testing.T) {
	setLabel, _ := dnSetup(t)
	_, b, _ := dnWinnerWorld(t, "dngate", "1", setLabel)
	m := strconv.FormatInt(dnMinute(0), 10) + "\n"
	behind := func(dest string) (got string) { // in B's own state: its list of behind apps names the one that lost
		b.do(func() {
			got = skipNoticeVerbDrive(t, "", func(c net.Conn, _ *bufio.Reader) { handleGetBehind(c, dest) })
		})
		return got
	}
	check := func(what, dest string) {
		t.Helper()
		rec0, raw0, _ := dnRecord(t, b)
		_ = rec0
		if got := dnGet(t, b, dest); got != "NONE" {
			t.Fatalf("%s: GET-DISCARD-NOTICE %q, want NONE", what, got)
		}
		if got := dnNow(t, b, dest, "0\n"); got != "NONE" {
			t.Fatalf("%s: GET-DISCARD-NOW %q, want NONE", what, got)
		}
		if got := behind(dest); got != "NONE" {
			t.Fatalf("%s: GET-BEHIND %q, want NONE", what, got)
		}
		if got := dnShown(t, b, dest, m); got != "NONE" {
			t.Fatalf("%s: DISCARD-NOTICE-SHOWN %q, want NONE", what, got)
		}
		if _, ok := getRefBytes(b.base, dnRefWant(dnDK(t, b), "nowhere-discard-notice-shown-v1")); ok {
			t.Fatalf("%s: a refused verb wrote the shown record", what)
		}
		if _, raw1, _ := dnRecord(t, b); raw1 != raw0 {
			t.Fatalf("%s: a refused verb wrote the record", what)
		}
	}
	check("no session", t.TempDir())
	dest := dnSession(t, b)
	sessionPeerUID = func(net.Conn) int { return 11*100000 + 10123 }
	check("another user", dest)
	sessionPeerUID = func(net.Conn) int { return 10*100000 + 10123 }
	lp := filepath.Join(dest, ".localsession")
	if err := os.WriteFile(lp, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	check("offline", dest)
	os.Remove(lp)
	if got := dnGet(t, b, dest); !strings.HasSuffix(got, "END") {
		t.Fatalf("the session's own user: %q, want the notice", got)
	}
	if got := behind(dest); !strings.HasSuffix(got, "END") {
		t.Fatalf("the session's own user: GET-BEHIND %q, want the app that lost here", got)
	}
	// The dispatch arms, with no session.
	for _, req := range []string{"GET-DISCARD-NOTICE\n", "GET-DISCARD-NOW\n0\n", "DISCARD-NOTICE-SHOWN\n60\n", "GET-BEHIND\n"} {
		if got := driveLogin(t, t.TempDir(), req); got != "NONE" {
			t.Fatalf("handleLogin %q with no session: %q, want NONE", req, got)
		}
	}
}

func TestDiscardNoticeDeleted(t *testing.T) {
	setLabel, _ := dnSetup(t)
	setLabel("Phone A")
	ps := cvWorld(t, "dndeleted", "1", 1, "com.a.x")
	p := ps[0]
	var v *vault
	p.do(func() { _, v, _ = readVaultHead(p.base, p.name, p.pass) })
	if v == nil || v.RecoveryRef == "" {
		t.Fatal("setup: the vault names no recovery entry point")
	}
	putRef(p.base, v.RecoveryRef, "") // the tombstone a delete leaves
	var out string
	p.do(func() {
		out = captureStdout(t, func() {
			writeDiscardNotice(p.base, p.name, p.pass, []discardNoticeEntry{{U: "com.a.x", W: "X", L: "Phone A", T: 9}})
		})
	})
	if _, _, ok := dnRecord(t, p); ok {
		t.Fatal("a tombstoned recovery entry point: the record was written")
	}
	if !strings.Contains(out, "push: discard notice not written (deleted)") {
		t.Fatalf("want the deleted line: %q", out)
	}
}

func TestDiscardNoticeCap(t *testing.T) {
	setLabel, _ := dnSetup(t)
	setLabel("Phone A")
	ps := cvWorld(t, "dncap", "1", 1, "com.a.x")
	p := ps[0]
	var add []discardNoticeEntry
	for i := 1; i <= 70; i++ {
		add = append(add, discardNoticeEntry{U: fmt.Sprintf("com.cap.p%02d", i), W: "X", L: "Phone A", T: int64(i)})
	}
	p.do(func() { writeDiscardNotice(p.base, p.name, p.pass, add) })
	rec, _, _ := dnRecord(t, p)
	if len(rec.E) != 64 || rec.E[0].T != 7 || rec.E[63].T != 70 {
		t.Fatalf("70 entries: the record keeps %d, from %d to %d; want the newest 64 (7..70)", len(rec.E), rec.E[0].T, rec.E[len(rec.E)-1].T)
	}
}

// One edit that is lost in two parts of one save, minutes apart (a save took 3 to 5 minutes on husky), is one notice.
func TestS18AppsOneLostEditIsOneNotice(t *testing.T) {
	ps := cvWorld(t, "s18aonce", "1", 2, s18aX, s18aY)
	a, b := ps[0], ps[1]
	now := time.Date(2026, 12, 25, 3, 0, 0, 0, time.UTC)
	old := discardNoticeNow
	discardNoticeNow = func() time.Time { return now }
	t.Cleanup(func() { discardNoticeNow = old })
	a.change(s18aX, "A1", s18aData...)
	a.save("a1", s18aData...)
	b.change(s18aX, "B1", s18aData...)
	b.save("b1", "")
	now = now.Add(3 * time.Minute)
	b.save("b1", "#de")
	lines := func(cursor int64) string {
		var s string
		b.do(func() {
			var err error
			if s, err = readDiscardNow(b.name, b.pass, cursor); err != nil {
				t.Fatal(err)
			}
		})
		return s
	}
	if n := strings.Count(lines(0), s18aX+"\t"); n != 1 {
		t.Fatalf("one lost edit gives %d notices: %q", n, lines(0))
	}
	if s := lines(now.Add(-3*time.Minute).Unix() / 60); strings.Contains(s, s18aX) {
		t.Fatalf("the edit told after the vault part is told again after the #de part: %q", s)
	}
	rec, _, _ := dnRecord(t, b)
	n := 0
	for _, e := range rec.E {
		if e.U == s18aX {
			n++
		}
	}
	if n != 1 {
		t.Fatalf("the notice of the next sign-in holds the one lost edit %d times: %+v", n, rec.E)
	}
}

func TestDiscardNoticeNoNames(t *testing.T) {
	setLabel, _ := dnSetup(t)
	_, _, log := dnWinnerWorld(t, "dnnonames", "1", setLabel)
	if !strings.Contains(log, "push: discard notice written n=1") {
		t.Fatalf("setup: no record was written:\n%s", log)
	}
	for _, ln := range strings.Split(log, "\n") {
		if !strings.Contains(ln, "discard") {
			continue
		}
		for _, bad := range []string{"com.a.x", "Phone A", "Phone B", "dnnonames"} {
			if strings.Contains(ln, bad) {
				t.Fatalf("a log line names %q: %q", bad, ln)
			}
		}
	}
}

// TestDiscardNoticeRecordEntry (NWP-20261227-04): a record-kind entry is "#<kind>:<n>" for contact and event, n
// 1-99999, and travels through the merge and the reply as one line holding the count and no other text.
func TestDiscardNoticeRecordEntry(t *testing.T) {
	setLabel, _ := dnSetup(t)
	setLabel("Device C")
	e, ok := discardNoticeRecordEntry("contact", 3, "Device A", "Device B", 42)
	if !ok || e != (discardNoticeEntry{U: "#contact:3", W: "Device A", L: "Device B", T: 42}) {
		t.Fatalf("contact 3: %+v %v, want U #contact:3 with the labels and minute", e, ok)
	}
	for _, c := range []struct {
		kind string
		n    int
		u    string
	}{{"contact", 1, "#contact:1"}, {"event", 1, "#event:1"}, {"event", 99999, "#event:99999"}} {
		if e, ok := discardNoticeRecordEntry(c.kind, c.n, "", "", 7); !ok || e.U != c.u {
			t.Fatalf("%s %d: %+v %v, want %s", c.kind, c.n, e, ok, c.u)
		}
	}
	for _, c := range []struct {
		kind string
		n    int
	}{{"sms", 2}, {"", 2}, {"Contact", 2}, {"contact", 0}, {"event", 0}, {"contact", -1}, {"contact", 100000}} {
		if e, ok := discardNoticeRecordEntry(c.kind, c.n, "Device A", "Device B", 42); ok || e != (discardNoticeEntry{}) {
			t.Fatalf("%q %d: %+v %v, want the zero entry and false", c.kind, c.n, e, ok)
		}
	}
	merged := discardNoticeUnion(nil, []discardNoticeEntry{e})
	if len(merged) != 1 || merged[0] != e {
		t.Fatalf("merged: %+v, want the one entry", merged)
	}
	if got, want := discardNoticeLines(merged, 0, true), "#contact:3\tDevice A\tDevice B\t42\n"; got != want {
		t.Fatalf("notice line %q, want %q", got, want)
	}
	if got, want := discardNoticeLines(merged, 0, false), "#contact:3\tDevice A\tDevice B\t42\n"; got != want {
		t.Fatalf("now line %q, want %q", got, want)
	}
}

// dnRecWorld (NWP-20261230-03) is one phone signed in to a seeded profile, with a `#rec` tree to push, its label
// "Phone B", and one earlier discard-list line (a vault loss from before this push). It returns the phone and the
// earlier line.
func dnRecWorld(t *testing.T, name string) (p *cvPhone, earlier string) {
	t.Helper()
	setLabel, _ := dnSetup(t)
	setLabel("Seed Phone")
	p = cvWorld(t, name, "1", 1, "com.a.x")[0]
	setLabel("Phone B")
	p.dirs["#rec"] = t.TempDir()
	p.write("#rec", "contact.set", "rec set one")
	earlier = fmt.Sprintf("com.a.x\tvault\t%d\t\"Phone A\"\t\"Phone B\"\n", dnMinute(0))
	p.do(func() {
		f := discardListFile(p.name, p.pass)
		if err := os.MkdirAll(filepath.Dir(f), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(f, []byte(earlier), 0o600); err != nil {
			t.Fatal(err)
		}
		sealed := discardNoticeSealedFile(p.name, p.pass) // the save that listed the earlier line sealed it
		if err := os.MkdirAll(filepath.Dir(sealed), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(sealed, []byte(fmt.Sprintf("%d\n", len(earlier))), 0o600); err != nil {
			t.Fatal(err)
		}
	})
	return p, earlier
}

// dnRecPend writes kind's pending count as rec-save writes it (TestRecRecordSaveDiscardPending pins that line), and
// returns the pending file and its bytes.
func dnRecPend(t *testing.T, p *cvPhone, kind string, n int) (f, b string) {
	t.Helper()
	b = fmt.Sprintf("#%s:%d\trec\t%d\t\"\"\t\"Phone B\"\n", kind, n, dnMinute(0))
	p.do(func() {
		f = discardListFile(p.name, p.pass) + ".rec-" + kind
		if err := os.WriteFile(f, []byte(b), 0o600); err != nil {
			t.Fatal(err)
		}
	})
	return f, b
}

// dnList is p's session discard list.
func dnList(t *testing.T, p *cvPhone) (s string) {
	t.Helper()
	p.do(func() { s = rwRead(discardListFile(p.name, p.pass)) })
	return s
}

// TestDiscardNoticeRecPendingSealed (NWP-20261230-03): a `#rec` push that lands moves rec-save's pending counts into
// the session's discard list before it reads the list, so GET-DISCARD-NOW tells them and this push seals them into
// the record. The earlier line stays in the list and is not this push's to seal.
func TestDiscardNoticeRecPendingSealed(t *testing.T) {
	p, earlier := dnRecWorld(t, "dnrecseal")
	cf, cb := dnRecPend(t, p, "contact", 2)
	ef, eb := dnRecPend(t, p, "event", 1)
	m := dnMinute(0)
	if refused, log := p.sealIn("w1", "#rec"); refused != "" {
		t.Fatalf("the #rec push did not publish: %s\n%s", refused, log)
	}
	if rwExists(cf) || rwExists(ef) {
		t.Fatalf("a landed #rec push left a pending file")
	}
	if got, want := dnList(t, p), earlier+cb+eb; got != want {
		t.Fatalf("discard list %q, want %q", got, want)
	}
	rec, _, ok := dnRecord(t, p)
	want := []discardNoticeEntry{{U: "#contact:2", L: "Phone B", T: m}, {U: "#event:1", L: "Phone B", T: m}}
	if !ok || !discardNoticeSame(rec.E, want) {
		t.Fatalf("stored record %+v (present %v), want %+v", rec.E, ok, want)
	}
	dest := dnSession(t, p)
	got := dnNow(t, p, dest, "0\n")
	for _, l := range []string{fmt.Sprintf("#contact:2\t\t\t%d\n", m), fmt.Sprintf("#event:1\t\t\t%d\n", m)} {
		if !strings.Contains(got, l) {
			t.Errorf("GET-DISCARD-NOW %q lacks %q", got, l)
		}
	}
}

// TestDiscardNoticeRecPendingKeptOnRefusal (NWP-20261230-03): a refused `#rec` push, and one whose head did not land,
// leave the pending counts where they are and seal nothing: a discard is told only once the remote copy that beat
// this phone is the published one.
func TestDiscardNoticeRecPendingKeptOnRefusal(t *testing.T) {
	p, earlier := dnRecWorld(t, "dnrecrefused")
	cf, cb := dnRecPend(t, p, "contact", 3)
	for _, c := range []struct {
		what            string
		landed, refused bool
	}{{"refused", true, true}, {"unlanded", false, false}} {
		p.do(func() {
			dn := discardNoticeBegin(p.base, p.name+"#rec", p.pass)
			if dn == nil {
				t.Fatal("no discard notice state with the flag on")
			}
			if c.landed {
				dn.headLanded()
			}
			dn.recordAfterPush(c.refused)
		})
		if got := rwRead(cf); got != cb {
			t.Fatalf("%s: pending %q, want %q kept", c.what, got, cb)
		}
		if got := dnList(t, p); got != earlier {
			t.Fatalf("%s: discard list %q, want the earlier line only", c.what, got)
		}
		if _, _, ok := dnRecord(t, p); ok {
			t.Fatalf("%s: a record was written", c.what)
		}
	}
}

// TestDiscardNoticeRecPendingOtherScopes (NWP-20261230-03): a landed push of any other scope leaves the pending counts
// alone: only the `#rec` push publishes the records they count.
func TestDiscardNoticeRecPendingOtherScopes(t *testing.T) {
	p, earlier := dnRecWorld(t, "dnrecscopes")
	cf, cb := dnRecPend(t, p, "contact", 1)
	ef, eb := dnRecPend(t, p, "event", 4)
	p.change("com.a.x", "B", cvAllScopes...)
	p.save("w1")
	if rwRead(cf) != cb || rwRead(ef) != eb {
		t.Fatalf("a landed push of another scope moved a pending file")
	}
	if got := dnList(t, p); got != earlier {
		t.Fatalf("discard list %q, want the earlier line only", got)
	}
	if _, _, ok := dnRecord(t, p); ok {
		t.Fatalf("a record was written")
	}
}

// dnSysWorld (NWP-20261231-01) is staleSeal's arrangement (TestConvergeGuardArmedOnlyWhenOn) for `#sys`: A ("Phone A",
// or winner) seals a change, then B ("Phone B"), signed in before it and its convergence base gone, seals its own
// change over A's head. It returns both phones and B's refusal and log.
func dnSysWorld(t *testing.T, name, mode, guard, winner string, setLabel func(string)) (a, b *cvPhone, refused, log string) {
	t.Helper()
	setLabel("Seed Phone")
	ps := cvWorld(t, name, mode, 2, "com.a.x")
	t.Setenv("NOWHERE_SEQ_GUARD", guard)
	a, b = ps[0], ps[1]
	for _, p := range ps {
		p.dirs["#sys"] = t.TempDir()
	}
	a.write("#sys", "sys.xml", "seed sys")
	if r, l := a.sealIn("q0", "#sys"); r != "" {
		t.Fatalf("setup #sys seal: %s\n%s", r, l)
	}
	b.login("#sys")
	a.write("#sys", "sys.xml", "A sys")
	b.write("#sys", "sys.xml", "B sys")
	setLabel(winner)
	if r, l := a.sealIn("q1", "#sys"); r != "" {
		t.Fatalf("A's seal: %s\n%s", r, l)
	}
	b.do(func() { os.RemoveAll(filepath.Dir(convergeBaseFile(profileRefV2(b.name, b.pass)))) })
	setLabel("Phone B")
	sealRefusedWhy = ""
	refused, log = b.sealIn("q2", "#sys")
	return a, b, refused, log
}

// TestDiscardNoticeSysRefused (NWP-20261231-01, docs/multi-device-convergence.md section 9.5 "`#sys` in the notice"):
// with NOWHERE_CONVERGE=1 a stale `#sys` base is refused (NWP-20261230-10) and B's copy is discarded. The refusal lists
// one `#sys` entry naming A, whose `#sys` head was kept, GET-DISCARD-NOW tells it and the same push seals it into the
// record. A second refusal in the session adds no line and no entry. Both NOWHERE_SEQ_GUARD settings.
func TestDiscardNoticeSysRefused(t *testing.T) {
	for _, guard := range []string{"0", "1"} {
		t.Run("guard"+guard, func(t *testing.T) {
			setLabel, advance := dnSetup(t)
			a, b, r, l := dnSysWorld(t, "dnsysrefused"+guard, "1", guard, "Phone A", setLabel)
			if r == "" || sealRefusedWhy != "stale-base" {
				t.Fatalf("setup: B's stale #sys seal was %s (why %q)\n%s", outcome(r), sealRefusedWhy, l)
			}
			if got := a.stored("#sys", "sys.xml"); got != "A sys" {
				t.Fatalf("the refused #sys seal left the stored sys.xml %q; A's copy must stay", got)
			}
			if by := dnHead(t, a, "#sys").PkgBy; len(by) != 1 || by["#sys"] != "Phone A" {
				t.Fatalf("A's #sys head pby %v, want exactly {#sys: Phone A}", by)
			}
			m := dnMinute(0)
			line := fmt.Sprintf("#sys\tsys\t%d\t\"Phone A\"\t\"Phone B\"\n", m)
			if got := dnList(t, b); got != line {
				t.Fatalf("B's discard list %q, want exactly %q\n%s", got, line, l)
			}
			want := []discardNoticeEntry{{U: "#sys", W: "Phone A", L: "Phone B", T: m}}
			rec, _, ok := dnRecord(t, b)
			if !ok || !discardNoticeSame(rec.E, want) {
				t.Fatalf("stored record %+v (present %v), want %+v\n%s", rec.E, ok, want, l)
			}
			if !strings.Contains(l, "push: discard notice written n=1") {
				t.Fatalf("the refused push logged no record write\n%s", l)
			}
			dest := dnSession(t, b)
			if got, w := dnNow(t, b, dest, "0\n"), fmt.Sprintf("#sys\tPhone A\t\t%d\nEND", m); got != w {
				t.Fatalf("GET-DISCARD-NOW 0: %q, want %q", got, w)
			}
			if got, w := dnGet(t, b, dest), fmt.Sprintf("#sys\tPhone A\t\t%d\nEND", m); got != w {
				t.Fatalf("GET-DISCARD-NOTICE: %q, want %q", got, w)
			}
			// The next save of the session: refused again (its base never advanced), told once.
			advance(2 * time.Minute)
			b.write("#sys", "sys.xml", "B sys 2")
			sealRefusedWhy = ""
			r, l = b.sealIn("q3", "#sys")
			if r == "" || sealRefusedWhy != "stale-base" {
				t.Fatalf("setup: B's second #sys seal was %s (why %q)\n%s", outcome(r), sealRefusedWhy, l)
			}
			if got := dnList(t, b); got != line {
				t.Fatalf("a second refusal changed B's discard list to %q, want %q", got, line)
			}
			if rec, _, _ := dnRecord(t, b); !discardNoticeSame(rec.E, want) {
				t.Fatalf("a second refusal changed the record to %+v, want %+v", rec.E, want)
			}
		})
	}
}

// TestDiscardNoticeSysNoWinner (NWP-20261231-01): a stored `#sys` head with no pby (sealed before this slice, or by a
// phone with no label) names no winner: the entry's won is "", which the chooser words "your other device".
func TestDiscardNoticeSysNoWinner(t *testing.T) {
	setLabel, _ := dnSetup(t)
	a, b, r, l := dnSysWorld(t, "dnsysnowinner", "1", "0", "", setLabel)
	if r == "" || sealRefusedWhy != "stale-base" {
		t.Fatalf("setup: B's stale #sys seal was %s (why %q)\n%s", outcome(r), sealRefusedWhy, l)
	}
	if dnHeadHasPby(t, a, "#sys") {
		t.Fatal("A sealed #sys with no label, yet its head carries a pby key")
	}
	m := dnMinute(0)
	if got, w := dnList(t, b), fmt.Sprintf("#sys\tsys\t%d\t\"\"\t\"Phone B\"\n", m); got != w {
		t.Fatalf("B's discard list %q, want %q", got, w)
	}
	want := []discardNoticeEntry{{U: "#sys", L: "Phone B", T: m}}
	if rec, _, ok := dnRecord(t, b); !ok || !discardNoticeSame(rec.E, want) {
		t.Fatalf("stored record %+v (present %v), want %+v", rec.E, ok, want)
	}
}

// TestDiscardNoticeSysOnlyThatRefusal (NWP-20261231-01): only a stale `#sys` base refused with NOWHERE_CONVERGE=1 lists
// the entry. Under measure and off a stale #sys seal publishes, or (NOWHERE_SEQ_GUARD=1) is refused, and lists
// nothing; their heads carry no pby key. A stale vault refusal and a `#sys` no-receipt refusal list no `#sys` line and
// seal nothing.
func TestDiscardNoticeSysOnlyThatRefusal(t *testing.T) {
	for _, mode := range []string{"measure", "0"} {
		t.Run("publish"+mode, func(t *testing.T) {
			setLabel, _ := dnSetup(t)
			a, b, r, l := dnSysWorld(t, "dnsysonlypub"+mode, mode, "0", "Phone A", setLabel)
			if r != "" {
				t.Fatalf("setup: under %s a stale #sys seal was %s\n%s", mode, outcome(r), l)
			}
			if got := dnList(t, b); got != "<none>" {
				t.Fatalf("under %s B's discard list is %q, want none", mode, got)
			}
			for _, p := range []*cvPhone{a, b} {
				if dnHeadHasPby(t, p, "#sys") {
					t.Fatalf("under %s the #sys head carries a pby key", mode)
				}
			}
		})
		t.Run("guard"+mode, func(t *testing.T) {
			setLabel, _ := dnSetup(t)
			_, b, r, l := dnSysWorld(t, "dnsysonlyguard"+mode, mode, "1", "Phone A", setLabel)
			if r == "" || sealRefusedWhy != "stale-base" {
				t.Fatalf("setup: under %s, NOWHERE_SEQ_GUARD=1, a stale #sys seal was %s (why %q)\n%s", mode, outcome(r), sealRefusedWhy, l)
			}
			if got := dnList(t, b); got != "<none>" {
				t.Fatalf("under %s, NOWHERE_SEQ_GUARD=1, B's discard list is %q, want none", mode, got)
			}
		})
	}
	t.Run("vault", func(t *testing.T) {
		setLabel, _ := dnSetup(t)
		setLabel("Seed Phone")
		ps := cvWorld(t, "dnsysonlyvault", "1", 2, "com.a.x")
		a, b := ps[0], ps[1]
		setLabel("Phone A")
		a.change("com.a.x", "A", "")
		if r, l := a.sealIn("v1", ""); r != "" {
			t.Fatalf("A's seal: %s\n%s", r, l)
		}
		b.do(func() { os.RemoveAll(filepath.Dir(convergeBaseFile(profileRefV2(b.name, b.pass)))) })
		setLabel("Phone B")
		sealRefusedWhy = ""
		r, l := b.sealIn("v2", "")
		if r == "" || sealRefusedWhy != "stale-base" {
			t.Fatalf("setup: B's stale vault seal was %s (why %q)\n%s", outcome(r), sealRefusedWhy, l)
		}
		if got := dnList(t, b); strings.Contains(got, "#sys") {
			t.Fatalf("a stale vault refusal listed a #sys line: %q", got)
		}
		if rec, _, ok := dnRecord(t, b); ok {
			t.Fatalf("a stale vault refusal wrote a record %+v", rec.E)
		}
	})
	t.Run("noreceipt", func(t *testing.T) {
		setLabel, _ := dnSetup(t)
		setLabel("Seed Phone")
		ps := cvWorld(t, "dnsysonlyrcpt", "1", 2, "com.a.x")
		a, b := ps[0], ps[1]
		for _, p := range ps {
			p.dirs["#sys"] = t.TempDir()
		}
		setLabel("Phone A")
		a.write("#sys", "sys.xml", "A sys")
		if r, l := a.sealIn("n1", "#sys"); r != "" {
			t.Fatalf("A's seal: %s\n%s", r, l)
		}
		setLabel("Phone B")
		b.write("#sys", "sys.xml", "B sys")
		sealRefusedWhy = ""
		r, l := b.sealIn("n2", "#sys") // B never restored #sys: no receipt
		if r == "" || sealRefusedWhy != "no-receipt" {
			t.Fatalf("setup: B's #sys seal with no receipt was %s (why %q)\n%s", outcome(r), sealRefusedWhy, l)
		}
		if got := dnList(t, b); got != "<none>" {
			t.Fatalf("a #sys no-receipt refusal listed %q", got)
		}
		if rec, _, ok := dnRecord(t, b); ok {
			t.Fatalf("a #sys no-receipt refusal wrote a record %+v", rec.E)
		}
	})
	t.Run("landed", func(t *testing.T) {
		setLabel, _ := dnSetup(t)
		a, _, _, _ := dnSysWorld(t, "dnsysonlylanded", "1", "0", "Phone A", setLabel)
		if by := dnHead(t, a, "#sys").PkgBy; len(by) != 1 || by["#sys"] != "Phone A" {
			t.Fatalf("with the flag on A's landed #sys head pby %v, want exactly {#sys: Phone A}", by)
		}
	})
}
