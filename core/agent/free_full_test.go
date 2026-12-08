package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// NWP-20261218-10: "the free 1 GB is full" (free_full.go). Each payRent test has its own profile name, because the
// free-renewal latch and the blob caches are keyed by the profile.

func freeFullAt(t *testing.T, wpath, name, pass string) string {
	t.Helper()
	return freeFullWire(filepath.Dir(wpath), name, pass)
}

// freeFullNote is noteFreeFull for the wallet's current generation and the profile name.
func freeFullNote(wpath, name, pass string, epoch int64, full, paid bool) {
	noteFreeFull(wpath, walletGeneration(wpath), freeFullTag(name, pass), epoch, full, paid)
}

// ffGateway is frcGateway with one /lease status per request index (the last repeats). *leases counts them.
func ffGateway(t *testing.T, codes []int, leases *int) *gatewayClient {
	t.Helper()
	var mu sync.Mutex
	mux := http.NewServeMux()
	mux.HandleFunc("GET /quote", func(w http.ResponseWriter, _ *http.Request) {
		json.NewEncoder(w).Encode(quoteInfo{Denom: "1GBmo", GBPerToken: 1, EpochSeconds: 86400, EpochsPerLease: 30,
			PriceCents: 200, CurrentEpoch: 42, FreeGB: 1})
	})
	mux.HandleFunc("POST /entitlement", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNotFound) })
	mux.HandleFunc("POST /lease", func(w http.ResponseWriter, _ *http.Request) {
		mu.Lock()
		i := *leases
		*leases++
		mu.Unlock()
		if i >= len(codes) {
			i = len(codes) - 1
		}
		w.WriteHeader(codes[i])
		if codes[i] == http.StatusOK {
			fmt.Fprint(w, `{"through_epoch":132}`)
		} else {
			fmt.Fprint(w, `{"error":"free quota exceeded"}`)
		}
	})
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	return newGatewayClient(srv.URL, gwDefault)
}

// TestFreeFullRenewal402SetsFull: payRent's free arm answered 402 records FULL.
func TestFreeFullRenewal402SetsFull(t *testing.T) {
	f := renewBatchSetup(t, "ffull1", 0)
	leases := 0
	if got := freeFullAt(t, f.wpath, f.name, f.p2); got != "UNKNOWN" {
		t.Fatalf("before any lease: %q, want UNKNOWN", got)
	}
	f.gw = frcGateway(t, http.StatusOK, http.StatusPaymentRequired, `{"error":"free quota exceeded"}`, &leases)
	if _, _, err := payRent(f.gw, f.base, f.name, f.p2, f.wpath, nil); err == nil {
		t.Fatal("payRent: a 402 free renewal returned no error")
	}
	if got := freeFullAt(t, f.wpath, f.name, f.p2); got != "FULL" {
		t.Fatalf("after a 402 free renewal: %q, want FULL", got)
	}
}

// TestFreeFullRenewal200ClearsFull: a later free renewal that lands clears FULL to OK.
func TestFreeFullRenewal200ClearsFull(t *testing.T) {
	f := renewBatchSetup(t, "ffull2", 0)
	leases := 0
	f.gw = frcGateway(t, http.StatusOK, http.StatusPaymentRequired, `{"error":"free quota exceeded"}`, &leases)
	payRent(f.gw, f.base, f.name, f.p2, f.wpath, nil)
	if got := freeFullAt(t, f.wpath, f.name, f.p2); got != "FULL" {
		t.Fatalf("after a 402 free renewal: %q, want FULL", got)
	}
	f.gw = frcGateway(t, http.StatusOK, http.StatusOK, `{"through_epoch":132}`, &leases)
	if _, _, err := payRent(f.gw, f.base, f.name, f.p2, f.wpath, nil); err != nil {
		t.Fatalf("payRent: a 200 free renewal: %v", err)
	}
	if got := freeFullAt(t, f.wpath, f.name, f.p2); got != "OK" {
		t.Fatalf("after a 200 free renewal: %q, want OK (a success clears FULL)", got)
	}
}

// TestFreeFullRenewalOtherCodesLeaveUnknown: a 403 or a 503 records nothing, and does not erase a FULL.
func TestFreeFullRenewalOtherCodesLeaveUnknown(t *testing.T) {
	for i, code := range []int{http.StatusForbidden, http.StatusServiceUnavailable} {
		f := renewBatchSetup(t, "ffull3"+string(rune('a'+i)), 0)
		leases := 0
		f.gw = frcGateway(t, http.StatusOK, code, `{"error":"no"}`, &leases)
		payRent(f.gw, f.base, f.name, f.p2, f.wpath, nil)
		if got := freeFullAt(t, f.wpath, f.name, f.p2); got != "UNKNOWN" {
			t.Fatalf("after a %d free renewal: %q, want UNKNOWN", code, got)
		}
		freeFullNote(f.wpath, f.name, f.p2, 42, true, false)
		payRent(f.gw, f.base, f.name, f.p2, f.wpath, nil)
		if got := freeFullAt(t, f.wpath, f.name, f.p2); got != "FULL" {
			t.Fatalf("a %d free renewal erased FULL: %q", code, got)
		}
	}
}

// TestFreeFullPaidCoverageWins: a plan that covered epoch E reads OK, and a free refusal of the same epoch does not
// undo it; a refusal of a later epoch does.
func TestFreeFullPaidCoverageWins(t *testing.T) {
	wpath := filepath.Join(t.TempDir(), "wallet.json")
	freeFullNote(wpath, "ffpaid", "pw", 42, false, true)
	freeFullNote(wpath, "ffpaid", "pw", 42, true, false)
	if got := freeFullAt(t, wpath, "ffpaid", "pw"); got != "OK" {
		t.Fatalf("a free 402 after paid coverage of the same epoch: %q, want OK", got)
	}
	freeFullNote(wpath, "ffpaid", "pw", 43, true, false)
	if got := freeFullAt(t, wpath, "ffpaid", "pw"); got != "FULL" {
		t.Fatalf("a free 402 of a later epoch: %q, want FULL", got)
	}
}

// TestFreeFullSealRule: the seal's decision once its entitled lease has answered.
func TestFreeFullSealRule(t *testing.T) {
	free := &Wallet{}
	planned := &Wallet{PlanGB: 10}
	credit := &Wallet{PaidThrough: 90}
	cases := []struct {
		name             string
		probed, bought   bool
		pcode            int
		w                *Wallet
		note, full, paid bool
	}{
		{"paid lease covered the epoch", true, true, 200, free, true, false, true},
		{"paid covered, probe skipped", false, true, 200, free, true, false, true},
		{"grace answer, no plan", true, false, 200, free, true, true, false},
		{"entitled 402, no plan", true, false, 402, free, true, true, false},
		{"entitled 402, a plan held", true, false, 402, planned, false, false, false},
		{"grace answer, a live term", true, false, 200, credit, false, false, false},
		{"synthetic 402 (probe skipped)", false, false, 402, free, false, false, false},
		{"entitled 503", true, false, 503, free, false, false, false},
	}
	for _, c := range cases {
		note, full, paid := sealFreeFull(c.probed, c.pcode, c.bought, c.w, 42)
		if note != c.note || full != c.full || paid != c.paid {
			t.Errorf("%s: sealFreeFull = (%v, %v, %v), want (%v, %v, %v)", c.name, note, full, paid, c.note, c.full, c.paid)
		}
	}
}

// TestFreeFullParse: only the two well-formed lines of the live session read; anything else is UNKNOWN.
func TestFreeFullParse(t *testing.T) {
	p := " g= p=" + freeFullTag("ffparse", "pw") + "\n"
	for body, want := range map[string]string{
		"v=2 FULL 42 -" + p:                              "FULL",
		"v=2 OK 42 free" + p:                             "OK",
		"v=2 OK 42 paid" + p:                             "OK",
		"v=2 FULL 42 -" + strings.TrimSuffix(p, "\n"):    "UNKNOWN",
		"v=1 FULL 42\n":                                  "UNKNOWN",
		"v=2 FULL x -" + p:                               "UNKNOWN",
		"v=2 OK 42 -" + p:                                "UNKNOWN",
		"v=2 FULL 42 1200" + p:                           "UNKNOWN",
		"v=2 FULL 42 -" + p + "v=2 OK 43 free" + p:       "UNKNOWN",
		"v=2 FULL " + strings.Repeat("9", 80) + " -" + p: "UNKNOWN",
		"v=2 FULL 42 - g=0123abcd p=" + freeFullTag("ffparse", "pw") + "\n": "UNKNOWN", // another wallet generation
		"v=2 FULL 42 - g= p=" + freeFullTag("ffother", "pw") + "\n":         "UNKNOWN", // another profile
	} {
		dir := t.TempDir()
		os.WriteFile(filepath.Join(dir, freeFullName), []byte(body), 0o600)
		if got := freeFullWire(dir, "ffparse", "pw"); got != want {
			t.Errorf("%q: %q, want %q", body, got, want)
		}
	}
}

// freeFullDrive runs handleFreeFull over a pipe and returns the raw reply.
func freeFullDrive(t *testing.T, dest string) string {
	t.Helper()
	cli, srv := net.Pipe()
	go func() { handleFreeFull(srv, dest); srv.Close() }()
	reply := make(chan string, 1)
	go func() { b, _ := io.ReadAll(cli); reply <- string(b) }()
	select {
	case got := <-reply:
		cli.Close()
		return got
	case <-time.After(20 * time.Second):
		cli.Close()
		t.Fatal("no reply to FREE-FULL")
	}
	return ""
}

// TestFreeFullVerbNoNumbers: the verb answers one word, FULL, OK or UNKNOWN, with no digit in it (Q008), and a
// caller that is neither the gate nor the session user reads UNKNOWN (a net.Pipe has no peer credentials).
func TestFreeFullVerbNoNumbers(t *testing.T) {
	dest := t.TempDir()
	if got := freeFullDrive(t, dest); got != "UNKNOWN\n" {
		t.Fatalf("no session: %q, want UNKNOWN", got)
	}
	if err := writeRoamSession(dest, "ffullv", "pw", "10", "", true); err != nil {
		t.Fatal(err)
	}
	tail := " g= p=" + freeFullTag("ffullv", "pw") + "\n"
	os.WriteFile(filepath.Join(dest, freeFullName), []byte("v=2 FULL 42 -"+tail), 0o600)
	if got := freeFullDrive(t, dest); got != "UNKNOWN\n" {
		t.Fatalf("an unidentified caller: %q, want UNKNOWN", got)
	}
	for body, want := range map[string]string{"v=2 FULL 42 -" + tail: "FULL", "v=2 OK 42 paid" + tail: "OK", "junk\n": "UNKNOWN"} {
		os.WriteFile(filepath.Join(dest, freeFullName), []byte(body), 0o600)
		got := freeFullReply(dest, func(uid string) bool { return uid == "10" })
		if got != want+"\n" {
			t.Fatalf("%q: reply %q, want %q", body, got, want+"\n")
		}
		if strings.ContainsAny(got, "0123456789") {
			t.Fatalf("FREE-FULL reply carries a number: %q (Q008)", got)
		}
	}
	if got := freeFullReply(dest, func(string) bool { return false }); got != "UNKNOWN\n" {
		t.Fatalf("a refused caller: %q, want UNKNOWN", got)
	}
	os.WriteFile(filepath.Join(dest, freeFullName), []byte("v=2 FULL 42 -"+tail), 0o600)
	if got := freeFullReply(dest, func(string) bool { return true }); got != "FULL\n" {
		t.Fatalf("an allowed caller before the offline mark: %q, want FULL", got)
	}
	markOfflineSession(dest)
	if got := freeFullReply(dest, func(string) bool { return true }); got != "UNKNOWN\n" {
		t.Fatalf("a local-only session: %q, want UNKNOWN", got)
	}
	if !concurrentSafeCmd("FREE-FULL") {
		t.Error("FREE-FULL is not in concurrentSafeCmd: a seal holding sessionMu would stall the gate's watcher")
	}
	if !parseLoginArms(t).has("FREE-FULL") {
		t.Error("handleLogin has no FREE-FULL arm: the verb falls through to the legacy login")
	}
}

// TestFreeFullLaterBatchRefusal (RF-001): a free renewal in batches records one observation when every batch has
// answered. Batch 0 landing and a LATER batch answered 402 is FULL; a later batch's 500 is not a refusal of the quota.
func TestFreeFullLaterBatchRefusal(t *testing.T) {
	old := leaseBatchRefs
	t.Cleanup(func() { leaseBatchRefs = old })
	for i, c := range []struct {
		codes []int
		want  string
	}{
		{[]int{200, 200, 402}, "FULL"}, // the last batch refused
		{[]int{200, 402, 200}, "FULL"}, // a middle batch refused
		{[]int{200, 500}, "OK"},        // a later server failure is no refusal of the quota
		{[]int{200}, "OK"},
	} {
		f := renewBatchSetup(t, "ffbatch"+string(rune('a'+i)), 0)
		leaseBatchRefs = 3
		if n := len(renewBatchFootprint(t, f)); n <= 2*leaseBatchRefs {
			t.Fatalf("fixture gives %d refs, need more than two batches of %d", n, leaseBatchRefs)
		}
		leases := 0
		f.gw = ffGateway(t, c.codes, &leases)
		payRent(f.gw, f.base, f.name, f.p2, f.wpath, nil)
		if leases < 3 {
			t.Fatalf("%v: %d /lease requests, want every batch", c.codes, leases)
		}
		if got := freeFullAt(t, f.wpath, f.name, f.p2); got != c.want {
			t.Errorf("%v: %q, want %s", c.codes, got, c.want)
		}
	}
	for _, c := range []struct {
		code0 int
		later []int
		note  bool
		full  bool
	}{
		{402, nil, true, true}, {200, nil, true, false}, {200, []int{200, 402}, true, true},
		{200, []int{500, 200}, true, false}, {503, nil, false, false}, {403, []int{402}, false, false},
	} {
		if note, full := freeRenewalFull(c.code0, c.later); note != c.note || full != c.full {
			t.Errorf("freeRenewalFull(%d, %v) = (%v, %v), want (%v, %v)", c.code0, c.later, note, full, c.note, c.full)
		}
	}
}

// TestFreeFullDepartedObservation (RF-002): an observation is bound to its wallet generation and profile. A departed
// session's late refusal does not mark the next session FULL, and its late paid reply does not clear that session's
// FULL; the reader refuses a record of another generation or another profile.
func TestFreeFullDepartedObservation(t *testing.T) {
	wpath := filepath.Join(t.TempDir(), "wallet.json")
	if err := saveWallet(wpath, &Wallet{}); err != nil {
		t.Fatal(err)
	}
	if err := bumpWalletGeneration(wpath); err != nil {
		t.Fatal(err)
	}
	oldGen := walletGeneration(wpath)
	oldTag := freeFullTag("ffdepa", "pw")
	freeFullNote(wpath, "ffdepa", "pw", 42, true, false)
	if got := freeFullAt(t, wpath, "ffdepa", "pw"); got != "FULL" {
		t.Fatalf("control: %q, want FULL", got)
	}
	removeWallet(wpath) // sign-out, then the next session signs in
	if got := freeFullAt(t, wpath, "ffdepa", "pw"); got != "UNKNOWN" {
		t.Fatalf("a record of the departed generation: %q, want UNKNOWN", got)
	}
	noteFreeFull(wpath, oldGen, freeFullTag("ffdepb", "pw"), 42, true, false) // a late refusal from before the bump
	if got := freeFullAt(t, wpath, "ffdepb", "pw"); got != "UNKNOWN" {
		t.Fatalf("a departed session's late refusal: the next session reads %q, want UNKNOWN", got)
	}
	freeFullNote(wpath, "ffdepb", "pw", 42, true, false) // the next session's own refusal
	noteFreeFull(wpath, oldGen, oldTag, 42, false, true) // the departed session's late paid reply
	if got := freeFullAt(t, wpath, "ffdepb", "pw"); got != "FULL" {
		t.Fatalf("a departed session's late paid reply cleared the live FULL: %q", got)
	}
	if got := freeFullAt(t, wpath, "ffdepa", "pw"); got != "UNKNOWN" {
		t.Fatalf("another profile reads this session's record: %q, want UNKNOWN", got)
	}
}

// TestFreeFullPaidDepartedKeepsFull (RF-002): payRent's paid lease outlives its session (payRentLeaseDone stands in
// for a sign-in between the lease and the record). The arriving session's own FULL stays.
func TestFreeFullPaidDepartedKeepsFull(t *testing.T) {
	wpath := walletRaceEnv(t)
	const nameA, passA = "ffpaidgone", "the departing profile's passphrase"
	if createVault("s3", nameA, passA) == "" {
		t.Fatal("createVault returned no recovery code")
	}
	src := t.TempDir()
	if err := os.WriteFile(filepath.Join(src, "f.txt"), []byte("departing data"), 0o600); err != nil {
		t.Fatal(err)
	}
	pushProfile("s3", nameA, passA, src)
	fundWallet(t, wpath, 4)
	gen := walletGeneration(wpath)
	payRentLeaseDone = func() {
		removeWallet(wpath)
		if err := saveWallet(wpath, &Wallet{}); err != nil {
			t.Error(err)
		}
		freeFullNote(wpath, "ffpaidnew", "pw", 1<<40, true, false) // the arriving session is refused
	}
	t.Cleanup(func() { payRentLeaseDone = nil })
	if _, paid, err := payRentGen(newGatewayClient(os.Getenv("GATEWAY_URL"), gwDefault), "s3", nameA, passA, wpath, nil, gen); err != nil || !paid {
		t.Fatalf("payRent: paid=%v err=%v", paid, err)
	}
	if got := freeFullAt(t, wpath, "ffpaidnew", "pw"); got != "FULL" {
		t.Fatalf("the departed profile's paid reply reached the arriving session: %q, want FULL", got)
	}
}
