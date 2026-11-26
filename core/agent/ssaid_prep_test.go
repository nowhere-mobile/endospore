package main

import (
	"bufio"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// NWP-20261211-07: SSAID-PREP starts SEED-SSAID's Argon2, vault read and head prefetch while the gate creates the user,
// and SEED-SSAID takes that result (ssaid_prep.go). Backlog row: "A nearly empty profile takes about 85 s from submit
// to home; target under 60 s", cause (9). Each test has its own profile name (the blob and content caches are keyed
// by DK). The hooks and the slot are package-global, so nothing here is parallel.

// ssprepSetup stands up a fresh store (ssidxStore), counts every seedSsaidRead, stubs the prep's head prefetch and
// empties the slot. Hooks are restored after every slot ssprepStart started has finished.
func ssprepSetup(t *testing.T) (base string, reads *int32) {
	t.Helper()
	base = ssidxStore(t)
	var n int32
	wasRead, wasKey, wasPf, wasTTL := seedSsaidRead, ssaidPrepKey, ssaidPrepPrefetch, ssaidPrepTTL
	t.Cleanup(func() {
		seedSsaidRead, ssaidPrepKey, ssaidPrepPrefetch, ssaidPrepTTL = wasRead, wasKey, wasPf, wasTTL
		ssprepClear()
	})
	seedSsaidRead = func(b, nm, pw string) string {
		atomic.AddInt32(&n, 1)
		return readSsaidRecord(b, nm, pw)
	}
	ssaidPrepPrefetch = func(string, string, string) {}
	ssprepClear()
	return base, &n
}

// ssprepClear empties the slot as a take does, so the cleared slot's expiry job ends at once.
func ssprepClear() {
	ssaidPrepMu.Lock()
	if s := ssaidPrepCur; s != nil {
		ssaidPrepCur = nil
		close(s.taken)
	}
	ssaidPrepMu.Unlock()
}

// ssprepCurrent is the slot SEED-SSAID would find now.
func ssprepCurrent() *ssaidPrepSlot {
	ssaidPrepMu.Lock()
	defer ssaidPrepMu.Unlock()
	return ssaidPrepCur
}

// ssprepStart sends the prep and returns its slot; the test waits (up to 5 s) for the slot's job before it ends.
func ssprepStart(t *testing.T, nm, pw string) *ssaidPrepSlot {
	t.Helper()
	startSsaidPrep(nm, pw)
	ssaidPrepMu.Lock()
	s := ssaidPrepCur
	ssaidPrepMu.Unlock()
	if s == nil {
		t.Fatal("startSsaidPrep left no slot")
	}
	t.Cleanup(func() {
		select {
		case <-s.done:
		case <-time.After(5 * time.Second):
			t.Error("a prep job was still running 5 s after the test")
		}
	})
	return s
}

// ssprepDone waits up to 3 s for s's job.
func ssprepDone(t *testing.T, s *ssaidPrepSlot) {
	t.Helper()
	select {
	case <-s.done:
	case <-time.After(3 * time.Second):
		t.Fatal("the prep job did not close done within 3 s")
	}
}

// ssprepResolve runs resolveSeedSsaid with a 3 s bound.
func ssprepResolve(t *testing.T, nm, pw string) (string, bool) {
	t.Helper()
	type res struct {
		uk  string
		hit bool
	}
	ch := make(chan res, 1)
	go func() { uk, hit := resolveSeedSsaid(nm, pw); ch <- res{uk, hit} }()
	select {
	case r := <-ch:
		return r.uk, r.hit
	case <-time.After(3 * time.Second):
		t.Fatal("resolveSeedSsaid did not return within 3 s")
	}
	return "", false
}

// ssprepRotated makes a profile whose recorded userkey (p1's) differs from the key derived from its passphrase (p2).
func ssprepRotated(t *testing.T, base, name, p1, p2 string) {
	t.Helper()
	ssidxCreate(t, base, name, p1)
	ssidxSeal(t, base, name, p1)
	if _, err := rotateVault(base, name, p1, p2, nil, false); err != nil {
		t.Fatalf("rotateVault: %v", err)
	}
}

func TestSsaidPrepHit(t *testing.T) {
	base, reads := ssprepSetup(t)
	const name, p1, p2 = "ssprephit", "first passphrase one", "second passphrase two"
	ssprepRotated(t, base, name, p1, p2)
	want := ssidxDerived(name, p1)
	atomic.StoreInt32(reads, 0)

	ssprepStart(t, name, p2)
	uk, hit := ssprepResolve(t, name, p2)
	if !hit || uk != want {
		t.Fatalf("the resolver after a prep: hit=%v recorded=%v, want the vault's !ssaid record from the prep", hit, uk == want)
	}
	if n := atomic.LoadInt32(reads); n != 1 {
		t.Fatalf("prep then seed read the vault %d times, want once", n)
	}

	// The handler takes the prep too: one more prep, one more read, none of its own.
	f := abFakeInit(t, []abPlan{{lane: laneRW, text: "OK"}})
	s := ssprepStart(t, name, p2)
	var reply string
	log := captureStderr(t, func() {
		cli, srv := net.Pipe()
		go func() {
			handleSeedSsaid(srv, f.dest, bufio.NewReader(strings.NewReader(name+"\n"+p2+"\n10\n")))
			srv.Close()
		}()
		b, _ := io.ReadAll(cli)
		reply = strings.TrimSpace(string(b))
	})
	ssprepDone(t, s)
	if reply != "OK" {
		t.Errorf("SEED-SSAID replied %q, want OK", reply)
	}
	if n := atomic.LoadInt32(reads); n != 2 {
		t.Fatalf("SEED-SSAID after a prep: %d vault reads in all, want 2 (one per prep, none in the handler)", n)
	}
	if !strings.Contains(log, "[logind] seed-ssaid prep=hit\n") {
		t.Fatalf("SEED-SSAID after a prep did not log prep=hit:\n%s", log)
	}
	if strings.Contains(log, name) {
		t.Fatal("the seed-ssaid lines name the profile")
	}
}

func TestSsaidPrepMismatch(t *testing.T) {
	base, reads := ssprepSetup(t)
	const name, p1, p2 = "ssprepmis", "first passphrase one", "second passphrase two"
	ssidxCreate(t, base, name, p1)
	ssidxSeal(t, base, name, p1)
	atomic.StoreInt32(reads, 0)

	s := ssprepStart(t, name, p1)
	uk, hit := ssprepResolve(t, name, p2)
	ssprepDone(t, s)
	if hit {
		t.Fatal("a prep for one passphrase was taken by a seed for another")
	}
	if uk != ssidxDerived(name, p2) {
		t.Fatalf("the seed for p2 is p1's key=%v, want the key derived from p2", uk == ssidxDerived(name, p1))
	}
	if n := atomic.LoadInt32(reads); n != 2 {
		t.Fatalf("a mismatched prep then seed read the vault %d times, want 2 (today's path)", n)
	}
}

func TestSsaidPrepTTL(t *testing.T) {
	base, reads := ssprepSetup(t)
	const name, pass = "ssprepttl", "first passphrase one"
	ssidxCreate(t, base, name, pass)
	ssidxSeal(t, base, name, pass)
	atomic.StoreInt32(reads, 0)

	s := ssprepStart(t, name, pass)
	ssprepDone(t, s)
	ssaidPrepMu.Lock()
	s.started = time.Now().Add(-ssaidPrepTTL - time.Second)
	ssaidPrepMu.Unlock()
	uk, hit := ssprepResolve(t, name, pass)
	if hit {
		t.Fatal("a prep older than ssaidPrepTTL seeded the user")
	}
	if uk != ssidxDerived(name, pass) {
		t.Fatal("the seed after an expired prep is not the profile's key")
	}
	if n := atomic.LoadInt32(reads); n != 2 {
		t.Fatalf("an expired prep then seed read the vault %d times, want 2", n)
	}
}

// TestSsaidPrepExpires: a prep nobody takes (the user creation failed before SEED-SSAID) leaves the slot when the TTL
// runs out, with no further command; a slot that replaced it stays until its own TTL.
func TestSsaidPrepExpires(t *testing.T) {
	ssprepSetup(t)
	const name, p1, p2 = "ssprepexpire", "first passphrase one", "second passphrase two"
	ssaidPrepKey = func(string, string) string { return "prepared-key" }

	// An abandoned prep: its slot holds the digest and the key until the TTL, then nothing does.
	ssaidPrepTTL = 50 * time.Millisecond
	s := ssprepStart(t, name, p1)
	ssprepDone(t, s)
	if ssprepCurrent() != s {
		t.Fatal("the prep left the slot before its TTL ran out")
	}
	deadline := time.Now().Add(2 * time.Second)
	for ssprepCurrent() != nil && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if ssprepCurrent() != nil {
		t.Fatal("an untaken prep is still in the slot 2 s after a 50 ms TTL: the digest and the seed stay in RAM")
	}

	// A replacement: the first slot's expiry runs out while the second is current, and must leave the second alone.
	ssaidPrepTTL = 100 * time.Millisecond
	a := ssprepStart(t, name, p1)
	ssaidPrepTTL = 10 * time.Second
	b := ssprepStart(t, name, p2)
	ssprepDone(t, a)
	ssprepDone(t, b)
	time.Sleep(300 * time.Millisecond)
	if ssprepCurrent() != b {
		t.Fatal("the replaced slot's expiry cleared the newer slot")
	}
	if uk, hit := ssprepResolve(t, name, p2); !hit || uk != "prepared-key" {
		t.Fatalf("the newer slot after the old expiry: hit=%v key=%v, want its prepared key", hit, uk == "prepared-key")
	}
}

func TestSsaidPrepOverlap(t *testing.T) {
	base, reads := ssprepSetup(t)
	const name, p1, p2 = "ssprepover", "first passphrase one", "second passphrase two"
	ssprepRotated(t, base, name, p1, p2)
	rec := readSsaidRecord(base, name, p2)
	if rec == "" {
		t.Fatal("setup: the profile carries no !ssaid record")
	}
	deriveKey(name, p2) // the prep's Argon2 is warm, so the job is the 400 ms read alone
	seedSsaidRead = func(string, string, string) string {
		atomic.AddInt32(reads, 1)
		time.Sleep(400 * time.Millisecond)
		return rec
	}

	// createAndManageUser takes the read's 400 ms: the seed finds the result ready.
	ssprepStart(t, name, p2)
	time.Sleep(400 * time.Millisecond)
	t0 := time.Now()
	uk, hit := ssprepResolve(t, name, p2)
	if d := time.Since(t0); d >= 100*time.Millisecond {
		t.Errorf("the seed after the overlap took %v, want under 100 ms", d)
	}
	if !hit || uk != rec {
		t.Errorf("the seed after the overlap: hit=%v record=%v, want the prepared record", hit, uk == rec)
	}
	if n := atomic.LoadInt32(reads); n != 1 {
		t.Errorf("the overlapped seed read the vault %d times, want once", n)
	}

	// The seed arrives while the read still runs: it waits for that read, never starts a second.
	atomic.StoreInt32(reads, 0)
	ssprepStart(t, name, p2)
	uk, hit = ssprepResolve(t, name, p2)
	if !hit || uk != rec {
		t.Errorf("a seed during the prep's read: hit=%v record=%v, want it to wait for the prepared record", hit, uk == rec)
	}
	if n := atomic.LoadInt32(reads); n != 1 {
		t.Errorf("a seed during the prep's read read the vault %d times, want once", n)
	}
}

func TestSsaidPrepPanic(t *testing.T) {
	base, reads := ssprepSetup(t)
	const name, pass = "sspreppanic", "first passphrase one"
	ssidxCreate(t, base, name, pass)
	ssidxSeal(t, base, name, pass)
	want := ssidxDerived(name, pass)
	atomic.StoreInt32(reads, 0)

	// The prep job itself panics: done still closes, and the seed takes today's path.
	ssaidPrepKey = func(string, string) string { panic("ssaid-prep test panic") }
	s := ssprepStart(t, name, pass)
	ssprepDone(t, s)
	uk, hit := ssprepResolve(t, name, pass)
	if hit || uk != want {
		t.Fatalf("after a panicked prep: hit=%v key=%v, want today's path and the profile's key", hit, uk == want)
	}
	if n := atomic.LoadInt32(reads); n != 1 {
		t.Fatalf("after a panicked prep the seed read the vault %d times, want once", n)
	}

	// The read panics inside seedSsaidKey: its own recovery answers the derived key, which the prep then carries.
	ssaidPrepKey = seedSsaidKey
	atomic.StoreInt32(reads, 0)
	seedSsaidRead = func(string, string, string) string {
		atomic.AddInt32(reads, 1)
		panic("seed-ssaid-read test panic")
	}
	s = ssprepStart(t, name, pass)
	uk, hit = ssprepResolve(t, name, pass)
	ssprepDone(t, s)
	if !hit || uk != want {
		t.Fatalf("after a panicked read: hit=%v key=%v, want the prep's derived key", hit, uk == want)
	}
	if n := atomic.LoadInt32(reads); n != 1 {
		t.Fatalf("after a panicked read: %d reads, want once", n)
	}
}

// TestSsaidPrepGateOnly: SSAID-PREP is gate-only, concurrent-safe, and a roamed caller starts nothing.
func TestSsaidPrepGateOnly(t *testing.T) {
	if !gateOnlyCmd("SSAID-PREP") {
		t.Fatal("SSAID-PREP is not gate-only: a roamed session could replace the gate's prepared seed")
	}
	if !concurrentSafeCmd("SSAID-PREP") {
		t.Fatal("SSAID-PREP waits on sessionMu: it is sent while the gate creates the user")
	}
	ssprepSetup(t)
	for _, peer := range []int{gateRoamedA, -1} {
		gatePeer(t, peer)
		f, rest, check := gateOnlyFixture(t, "SSAID-PREP", nil)
		reply, _, answered := gateOnlyDrive(t, f.dest, "SSAID-PREP", rest, 5*time.Second)
		waitGateOnly(t)
		if !answered || reply != "DENIED" {
			t.Errorf("SSAID-PREP from peer %d: answered=%v reply=%q, want DENIED", peer, answered, reply)
		}
		check(t, "SSAID-PREP")
	}
}

// TestSsaidPrepChooserSendsBeforeCreate: createRoamUser sends SSAID-PREP from its own thread before it creates the
// user, and still sends SEED-SSAID before it starts the user.
func TestSsaidPrepChooserSendsBeforeCreate(t *testing.T) {
	b, err := os.ReadFile(filepath.Join("..", "chooser", "src", "com", "nowhere", "chooser", "ChooserActivity.java"))
	if err != nil {
		t.Fatalf("ChooserActivity.java must be readable from core/agent: %v", err)
	}
	src := string(b)
	i := strings.Index(src, "private int createRoamUser(String name, String pass) {")
	if i < 0 {
		t.Fatal("createRoamUser not found")
	}
	body := src[i:]
	if j := strings.Index(body, "\n    }\n"); j >= 0 {
		body = body[:j]
	}
	at := func(s string) int {
		t.Helper()
		if strings.Count(body, s) != 1 {
			t.Fatalf("createRoamUser holds %q %d times, want once", s, strings.Count(body, s))
		}
		return strings.Index(body, s)
	}
	thread, send, start := at("new Thread("), at(`sendDaemon("SSAID-PREP\n" + name + "\n" + pass + "\n");`), at(`}, "ssaid-prep").start();`)
	create := at("dpm.createAndManageUser(")
	if !(thread < send && send < start && start < create) {
		t.Fatalf("the SSAID-PREP send is not inside its own thread started before createAndManageUser (thread %d, send %d, start %d, create %d)",
			thread, send, start, create)
	}
	if seed, user := at(`sendDaemon("SEED-SSAID\n"`), at("dpm.startUserInBackground("); !(create < seed && seed < user) {
		t.Fatalf("the SEED-SSAID send is not between createAndManageUser and startUserInBackground (seed %d, start %d)", seed, user)
	}
}
