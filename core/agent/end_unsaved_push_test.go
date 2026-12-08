package main

// NWP-20261101-05 (Q070, docs/product-decisions.md, 2026-10-20): two sign-outs in a row that could not reach the store
// and saved nothing license END-UNSAVED, which then ends without a wallet publish.

import (
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const pushUnreachable = "ERR-PUSH"

// pushDown is roamd's verdict for an unreachable store: _push notes EVERY scope whose push failed, so none is saved.
const pushDown = "ERR-PUSH PARTIAL:vault=failed,de=failed,media=failed,sys=failed,apps=failed"

// pushSetup is euSetupAs for its own profile, with the push run cleared before and after.
func pushSetup(t *testing.T, name string) *euFixture {
	t.Helper()
	f := euSetupAs(t, t.TempDir(), name, "pw-"+name)
	resetPushStuck()
	t.Cleanup(resetPushStuck)
	return f
}

// signOutFails is handleLogout's failed-seal route for a verdict, its steps in the route's order (the source check
// below pins that order): logoffSealFailed's recordSeal first, then the push count, which the recorded cause gates
// through pushFailCounts (NWP-20261220-05).
func (f *euFixture) signOutFails(out string) {
	recordSeal(out)
	if sealVerb(out) == pushUnreachable {
		if cause, _ := sealCauseGet(); pushFailCounts(cause) {
			notePushFailed(f.name, euUID)
		}
	}
}

// signOutServerRefused is a failed sign-out whose seal process left a lease's 503 for the daemon: the stash through
// the production writer, then the same route.
func (f *euFixture) signOutServerRefused(out string) {
	stashServerStatus(http.StatusServiceUnavailable)
	f.signOutFails(out)
}

func TestEndUnsavedPush_OneUnreachableSignOutDoesNotLicense(t *testing.T) {
	f := pushSetup(t, "pushone")
	f.signOutFails(pushDown)
	if got := f.end(); got != "ERR-NOTREFUSED" {
		t.Fatalf("got %q, want ERR-NOTREFUSED after one failed sign-out", got)
	}
	f.untouched("one ERR-PUSH")
}

func TestEndUnsavedPush_TwoInARowLicenseAndPublishNoWallet(t *testing.T) {
	f := pushSetup(t, "pushtwo")
	f.signOutFails(pushDown)
	f.signOutFails(pushDown)
	if got := f.end(); got != "OK" {
		t.Fatalf("got %q, want OK", got)
	}
	if f.wallets != 0 {
		t.Errorf("endUnsavedWallet called %d times -- the push-licensed end publishes no wallet", f.wallets)
	}
	if f.sweeps != 1 || len(f.fallbacks) != 1 {
		t.Errorf("sweeps %d, fallbacks %v -- the rest of the end must run unchanged", f.sweeps, f.fallbacks)
	}
	if roamSessionExists(f.dest) {
		t.Error("the session marker survived the end")
	}
	if n := pushStuckCount(f.name, euUID); n != 0 {
		t.Errorf("the run is %d after the committed end, want 0", n)
	}
	if d := f.dropCalls(); len(d) != 0 {
		t.Errorf("a wallet drop ran with no wallet save: %v", d)
	}
}

func TestEndUnsavedPush_AnOKSealBetweenResetsTheRun(t *testing.T) {
	f := pushSetup(t, "pushok")
	f.signOutFails(pushDown)
	recordSeal("OK")
	f.signOutFails(pushDown)
	if got := f.end(); got != "ERR-NOTREFUSED" {
		t.Fatalf("got %q, want ERR-NOTREFUSED -- a save landed between the failures", got)
	}
	f.untouched("ERR-PUSH, OK, ERR-PUSH")
}

func TestEndUnsavedPush_APartlySavedVerdictNeverLicenses(t *testing.T) {
	f := pushSetup(t, "pushpart")
	f.signOutFails("ERR-PUSH PARTIAL:de=failed")
	f.signOutFails("ERR-PUSH PARTIAL:de=failed")
	if n := pushStuckCount(f.name, euUID); n != 1 {
		t.Errorf("run is %d, want 1: each partly saved verdict resets, then counts itself", n)
	}
	if got := f.end(); got != "ERR-NOTREFUSED" {
		t.Fatalf("got %q, want ERR-NOTREFUSED", got)
	}
	f.untouched("partly saved ERR-PUSH twice")
}

func TestEndUnsavedPush_AnotherSessionsFailuresDoNotCount(t *testing.T) {
	f := pushSetup(t, "pushmine")
	notePushFailed("pushtheirs", "11")
	notePushFailed("pushtheirs", "11")
	if n := pushStuckCount(f.name, euUID); n != 0 {
		t.Errorf("another session's run counts %d for this one", n)
	}
	if n := notePushFailed(f.name, euUID); n != 1 {
		t.Errorf("this session's first failure counts %d, want 1 -- another session's count starts over", n)
	}
	if got := f.end(); got != "ERR-NOTREFUSED" {
		t.Fatalf("got %q, want ERR-NOTREFUSED", got)
	}
	if pushStuckCount("", "") != 0 || pushStuckCount(f.name, "") != 0 {
		t.Error("an empty name or uid must count 0")
	}
}

func TestEndUnsavedPush_ParkedCreditAnswersCreditLost(t *testing.T) {
	f := pushSetup(t, "pushcredit")
	if err := appendTokens(walletPathFor(f.dest), newBlindTokens()); err != nil {
		t.Fatal(err)
	}
	f.signOutFails(pushDown)
	f.signOutFails(pushDown)
	if got := f.end(); got != endUnsavedCreditLost {
		t.Fatalf("got %q, want %s -- the session never read its stored wallet and holds credit", got, endUnsavedCreditLost)
	}
	if f.wallets != 0 {
		t.Errorf("endUnsavedWallet called %d times", f.wallets)
	}
}

func TestEndUnsavedPush_ASessionThatChangedUnderTheSlotKeepsItself(t *testing.T) {
	f := pushSetup(t, "pushrace")
	f.signOutFails(pushDown)
	f.signOutFails(pushDown)
	endUnsavedSweep = func(dest, name, pass, uid string) string {
		t.Error("the sweep ran although the licence was withdrawn")
		return "OK"
	}
	// A save landing before the handler's re-check withdraws the run; the handler reads it at the top and again under
	// the slot, so withdraw it from the slot wait's seam: hold the slot, release the run, then free the slot.
	laneRW.slot <- struct{}{}
	done := make(chan string, 1)
	goSafe("push-test-end", func() { done <- f.end() })
	resetPushStuck()
	<-laneRW.slot
	if got := <-done; got != "ERR-NOTREFUSED" && got != "BUSY slot" {
		t.Fatalf("got %q, want the end refused once the run was gone", got)
	}
	f.untouched("run withdrawn")
}

func TestEndUnsavedPush_AFinalRefusalStillPublishesTheWalletFirst(t *testing.T) {
	f := pushSetup(t, "pushfinal")
	f.refuse("ERR-REFUSED PARTIAL:de=refused", "de=shrink")
	if got := f.end(); got != "OK" {
		t.Fatalf("got %q, want OK", got)
	}
	if f.wallets != 1 {
		t.Errorf("endUnsavedWallet called %d times, want 1 for a FINAL refusal", f.wallets)
	}
}

func TestGetLogoffRefusal_PushLine(t *testing.T) {
	f := pushSetup(t, "pushwire")
	resetScopeSavedAt()
	noteScopesSaved("OK", 1728550000)
	disarmLogoffRefusal()
	if got := ropReply(t, func(c net.Conn) { handleGetLogoffRefusal(c, f.dest) }); got != "NONE" {
		t.Fatalf("nothing on record: %q, want NONE", got)
	}
	notePushFailed(f.name, euUID)
	notePushFailed(f.name, euUID)
	got := ropReply(t, func(c net.Conn) { handleGetLogoffRefusal(c, f.dest) })
	if got != "SAVED 1728550000\nPUSH 2" {
		t.Fatalf("got %q, want the SAVED line then PUSH 2", got)
	}
	if s := formatLogoffRefusal(nil, 3, 2, nil); !strings.HasSuffix(s, "MEDIA 3\nPUSH 2\n") {
		t.Errorf("PUSH must follow MEDIA: %q", s)
	}
	if s := formatLogoffRefusal(nil, 0, 0, nil); strings.Contains(s, "PUSH") {
		t.Errorf("PUSH written for a zero run: %q", s)
	}
}

func TestVerdictSavedAny(t *testing.T) {
	for out, want := range map[string]bool{
		"OK":                         true,
		"ERR-PUSH":                   true,
		"ERR-PUSH PARTIAL:de=failed": true,
		"ERR-PUSH PARTIAL:vault=failed,de=failed,media=failed,sys=failed,apps=failed": false,
		"ERR-TIMEOUT": false,
		"SKIP-BUSY":   false,
	} {
		if got := verdictSavedAny(out); got != want {
			t.Errorf("verdictSavedAny(%q) = %v, want %v", out, got, want)
		}
	}
}

// The route's order is the rule: logoffSealFailed (recordSeal inside, which resets the run on a save) comes BEFORE the
// count, so a partly saved ERR-PUSH counts 1 and never licenses.
func TestEndUnsavedPush_RouteCountsAfterLogoffSealFailed(t *testing.T) {
	b, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	body := strings.Join(stripComments(funcBody(t, string(b), "handleLogout")), "\n")
	sf, np := strings.Index(body, "logoffSealFailed(out)"), strings.Index(body, "notePushFailed(name, uid)")
	if sf < 0 || np < 0 || sf > np {
		t.Errorf("logoffSealFailed at %d, notePushFailed at %d -- the count must come AFTER logoffSealFailed", sf, np)
	}
	rs := strings.Join(stripComments(funcBody(t, string(b), "recordSealLanded")), "\n")
	if !strings.Contains(rs, "verdictSavedAny(out)") || !strings.Contains(rs, "resetPushStuck()") {
		t.Error("recordSealLanded no longer resets the push run on a save")
	}
	if !strings.Contains(strings.Join(stripComments(funcBody(t, string(b), "resetSealStatus")), "\n"), "resetPushStuck()") {
		t.Error("resetSealStatus no longer resets the push run")
	}
	// S7 (NWP-20261220-05): the count goes through pushFailCounts on the cause recordSeal recorded, and the server
	// branch logs the cause and neither counts nor resets the run.
	const guard = "if cause, code := sealCauseGet(); !pushFailCounts(cause) {"
	const line = `fmt.Fprintf(os.Stderr, "[logind] logout user %s: the server refused the save (HTTP %d), not counted toward ` +
		`END-UNSAVED (Q070 licenses it for no network only) (NWP-20261220-05)\n",`
	g := strings.Index(body, guard)
	if g < 0 || sf < 0 || g < sf {
		t.Fatalf("handleLogout's ERR-PUSH count is not gated by %q after logoffSealFailed (at %d, logoffSealFailed at %d)", guard, g, sf)
	}
	rest := body[g+len(guard):]
	el := strings.Index(rest, "} else {")
	if el < 0 {
		t.Fatal("the server branch has no else branch for the counted failure")
	}
	srvBr, cntBr := rest[:el], rest[el:]
	if end := strings.Index(cntBr, "rearmRoamSession("); end >= 0 {
		cntBr = cntBr[:end]
	}
	if strings.Count(srvBr, line) != 1 {
		t.Errorf("the server branch does not log %s exactly once:\n%s", line, srvBr)
	}
	if i := strings.Index(srvBr, line); i >= 0 && strings.TrimSpace(srvBr[i+len(line):]) != "uid, code)" {
		t.Errorf("the server line's arguments are not (uid, code):\n%s", srvBr[i+len(line):])
	}
	for _, bad := range []string{"notePushFailed", "resetPushStuck", "store unreachable"} {
		if strings.Contains(srvBr, bad) {
			t.Errorf("the server branch holds %s: a gateway 5xx must neither count nor reset the run", bad)
		}
	}
	if !strings.Contains(cntBr, "notePushFailed(name, uid)") || !strings.Contains(cntBr, "store unreachable, sign-out %d in a row") {
		t.Errorf("the counted branch lost its count or its line:\n%s", cntBr)
	}
	if strings.Count(body, "notePushFailed(") != 1 {
		t.Errorf("handleLogout calls notePushFailed %d times, want once (in the counted branch)", strings.Count(body, "notePushFailed("))
	}
	// The stash's lifetime is the credit reason's: cleared beside clearCreditReason at both boundaries.
	for _, fn := range []string{"runWorkerHeld", "resetSealStatus"} {
		fb := strings.Join(stripComments(funcBody(t, string(b), fn)), "\n")
		if !strings.Contains(fb, "clearCreditReason()") || !strings.Contains(fb, "clearServerStatus()") {
			t.Errorf("%s does not clear the server-status stash beside the credit reason", fn)
		}
	}
	if !strings.Contains(rs, "takeServerStatus()") {
		t.Error("recordSealLanded no longer consumes the server-status stash")
	}
}

// ---- NWP-20261220-05: a gateway 5xx at sign-out is the server's refusal, not "store unreachable" ----

// serverStash is the path of the server-status stash in this test's state dir.
func serverStash(t *testing.T) string {
	t.Helper()
	st := os.Getenv("NOWHERE_STATE")
	if st == "" {
		t.Fatal("NOWHERE_STATE is unset")
	}
	return filepath.Join(st, "seal.server-status")
}

// server5xxSetup is pushSetup with the seal verdict and its cause put back afterwards.
func server5xxSetup(t *testing.T, name string) *euFixture {
	t.Helper()
	f := pushSetup(t, name)
	resetSealStatus()
	t.Cleanup(resetSealStatus)
	return f
}

// sealDeltaJSON asks SEAL-DELTA for dest and returns its body as a map. The session is marked local for the ask only,
// so the verb answers without a store read and END-UNSAVED still sees a stored session afterwards.
func sealDeltaJSON(t *testing.T, dest string) map[string]any {
	t.Helper()
	ls := filepath.Join(dest, ".localsession")
	if err := os.WriteFile(ls, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	defer os.Remove(ls)
	reply := ropReply(t, func(c net.Conn) { handleSealDelta(c, dest) })
	nl := strings.IndexByte(reply, '\n')
	if nl < 0 || !strings.HasPrefix(reply, "OK ") {
		t.Fatalf("SEAL-DELTA reply %q", reply)
	}
	var m map[string]any
	if err := json.Unmarshal([]byte(reply[nl+1:]), &m); err != nil {
		t.Fatal(err)
	}
	return m
}

// flushExit runs one cap-flush against g whose lease answers code, and returns what exitStatus maps its panic to.
func flushExit(t *testing.T, name string, code int) int {
	t.Helper()
	g := newBatchGateway(t)
	g.free = func(int, leaseReq) (int, string) { return code, `{"error":"edge says no"}` }
	freeFixture(t, g, 0)
	t.Cleanup(func() { capLeaseRefused = 0 })
	rec := batchSeal(t, name, "pw-"+name, 2, nil, nil)
	if rec == nil {
		t.Fatalf("a lease answered %d did not fail the flush", code)
	}
	if capLeaseRefused != code {
		t.Fatalf("capLeaseRefused = %d, want %d", capLeaseRefused, code)
	}
	return exitStatus(rec)
}

// S1: a lease answered 503 fails the push with exit 1 (roamd's ERR-PUSH, unchanged) and stashes 503 for the daemon.
func TestEndUnsavedPush5xx_ALease503IsStashedForTheDaemon(t *testing.T) {
	if got := flushExit(t, "push5xxlease", http.StatusServiceUnavailable); got != 1 {
		t.Errorf("exitStatus = %d, want 1: the exit code roamd reads must not change", got)
	}
	b, err := os.ReadFile(serverStash(t))
	if err != nil {
		t.Fatalf("no server-status stash after a lease answered 503: %v", err)
	}
	if string(b) != "503\n" {
		t.Errorf("stash holds %q, want \"503\\n\"", b)
	}
}

// S5: a 403 or a 402 is not a server refusal of the save, so nothing is stashed.
func TestEndUnsavedPush5xx_A403Or402StashesNothing(t *testing.T) {
	for _, tc := range []struct {
		code, exit int
	}{{http.StatusForbidden, 1}, {http.StatusPaymentRequired, exitNoCredit}} {
		t.Run(fmt.Sprint(tc.code), func(t *testing.T) {
			if tc.code == http.StatusPaymentRequired {
				g := newBatchGateway(t)
				g.reply = func(i int, _ leaseReq) (int, string) {
					if i == 2 {
						return http.StatusPaymentRequired, `{"error":"storage quota exhausted"}`
					}
					return 0, ""
				}
				batchFixture(t, g, 1, 3, 0)
				t.Cleanup(func() { capLeaseRefused = 0 })
				rec := batchSeal(t, "push5xx402", "pw-push5xx402", 5, nil, nil)
				if got := exitStatus(rec); got != tc.exit {
					t.Errorf("exitStatus = %d, want %d", got, tc.exit)
				}
			} else if got := flushExit(t, "push5xx403", tc.code); got != tc.exit {
				t.Errorf("exitStatus = %d, want %d", got, tc.exit)
			}
			if _, err := os.Stat(serverStash(t)); err == nil {
				b, _ := os.ReadFile(serverStash(t))
				t.Errorf("a lease answered %d stashed %q as a server refusal", tc.code, b)
			}
		})
	}
}

// S2: the failed sign-out's recordSeal consumes the stash, records the server cause (the verdict stays "fail") and
// SEAL-DELTA carries it.
func TestEndUnsavedPush5xx_TheVerdictCarriesTheServerCause(t *testing.T) {
	f := server5xxSetup(t, "push5xxcause")
	if err := os.WriteFile(serverStash(t), []byte("503\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	f.signOutFails(pushDown)
	if _, err := os.Stat(serverStash(t)); err == nil {
		t.Error("the server-status stash survived the verdict that consumed it")
	}
	if c, code := sealCauseGet(); c != "server" || code != http.StatusServiceUnavailable {
		t.Errorf("cause %q HTTP %d, want server 503", c, code)
	}
	m := sealDeltaJSON(t, f.dest)
	if m["cause"] != "server" {
		t.Errorf("SEAL-DELTA cause = %v, want server", m["cause"])
	}
	if m["verdict"] != "fail" {
		t.Errorf("SEAL-DELTA verdict = %v, want fail (unchanged for every existing reader)", m["verdict"])
	}
}

// S3: two sign-outs the server refused do not count, so END-UNSAVED is not licensed.
func TestEndUnsavedPush5xx_TwoServerRefusalsDoNotLicense(t *testing.T) {
	f := server5xxSetup(t, "push5xxtwo")
	for i := 1; i <= 2; i++ {
		f.signOutServerRefused(pushDown)
		if n := pushStuckCount(f.name, euUID); n != 0 {
			t.Errorf("after server refusal %d the run is %d, want 0", i, n)
		}
	}
	if got := f.end(); got != "ERR-NOTREFUSED" {
		t.Fatalf("got %q, want ERR-NOTREFUSED: Q070 licenses END-UNSAVED for no network only", got)
	}
	f.untouched("two 5xx ERR-PUSH")
}

// S4: a server refusal between two network failures neither counts nor resets the run: 1, 1, then 2 and licensed.
func TestEndUnsavedPush5xx_AServerRefusalBetweenNetworkFailuresKeepsTheRun(t *testing.T) {
	f := server5xxSetup(t, "push5xxmid")
	f.signOutFails(pushDown)
	if n := pushStuckCount(f.name, euUID); n != 1 {
		t.Fatalf("after one network failure the run is %d, want 1", n)
	}
	f.signOutServerRefused(pushDown)
	if n := pushStuckCount(f.name, euUID); n != 1 {
		t.Fatalf("after the server refusal the run is %d, want 1 (neither counted nor reset)", n)
	}
	if got := f.end(); got != "ERR-NOTREFUSED" {
		t.Fatalf("got %q before the second network failure, want ERR-NOTREFUSED", got)
	}
	f.signOutFails(pushDown)
	if n := pushStuckCount(f.name, euUID); n != 2 {
		t.Fatalf("after the second network failure the run is %d, want 2", n)
	}
	if got := f.end(); got != "OK" {
		t.Fatalf("got %q, want OK: the second network failure licenses END-UNSAVED", got)
	}
}

// S6: an OK verdict consumes a pending stash and clears the cause the last failure left.
func TestEndUnsavedPush5xx_AnOKVerdictClearsTheCause(t *testing.T) {
	f := server5xxSetup(t, "push5xxok")
	f.signOutServerRefused(pushDown)
	if c, _ := sealCauseGet(); c != "server" {
		t.Fatalf("precondition: cause %q, want server", c)
	}
	stashServerStatus(http.StatusBadGateway)
	recordSeal("OK")
	if c, code := sealCauseGet(); c != "" || code != 0 {
		t.Errorf("cause %q HTTP %d after an OK verdict, want none", c, code)
	}
	if _, err := os.Stat(serverStash(t)); err == nil {
		t.Error("the OK verdict did not consume the stash")
	}
	if c, has := sealDeltaJSON(t, f.dest)["cause"]; has {
		t.Errorf("SEAL-DELTA carries cause %v after an OK verdict", c)
	}
	// And a plain network failure after it carries no cause.
	f.signOutFails(pushDown)
	if c, _ := sealCauseGet(); c != "" {
		t.Errorf("a network failure with no stash has cause %q", c)
	}
}

// The stash: one line per distinct 5xx, 0600, the first valid line wins, and a no-op with NOWHERE_STATE unset. A
// verdict whose scopes mixed a 5xx and a network failure is "server": the side that never offers END-UNSAVED.
func TestEndUnsavedPush5xx_TheStashAndAMixedVerdict(t *testing.T) {
	f := server5xxSetup(t, "push5xxmix")
	for _, c := range []int{503, 503, 502, 404, 600, 499} {
		stashServerStatus(c)
	}
	b, err := os.ReadFile(serverStash(t))
	if err != nil || string(b) != "503\n502\n" {
		t.Fatalf("stash %q (%v), want \"503\\n502\\n\"", b, err)
	}
	if fi, err := os.Stat(serverStash(t)); err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("stash mode %v (%v), want 0600", fi.Mode().Perm(), err)
	}
	f.signOutFails("ERR-PUSH PARTIAL:vault=failed,de=failed")
	if c, code := sealCauseGet(); c != "server" || code != 503 {
		t.Errorf("mixed verdict: cause %q HTTP %d, want server 503", c, code)
	}
	if n := pushStuckCount(f.name, euUID); n != 0 {
		t.Errorf("a mixed 5xx + network verdict counted %d", n)
	}
	os.WriteFile(serverStash(t), []byte("junk\n200\n504\n"), 0o600)
	if got := takeServerStatus(); got != 504 {
		t.Errorf("takeServerStatus over a foreign file = %d, want 504", got)
	}
	t.Setenv("NOWHERE_STATE", "")
	stashServerStatus(503)
	if got := takeServerStatus(); got != 0 {
		t.Errorf("takeServerStatus with NOWHERE_STATE unset = %d, want 0", got)
	}
	if pushFailCounts("server") || !pushFailCounts("") {
		t.Error(`pushFailCounts must refuse "server" and count every other cause`)
	}
}
