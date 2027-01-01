package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// NWP-20261127-03 (docs/backlog.md, "The sign-out renewal's login.log line keeps the profile name in cleartext until
// the next reap or boot: it is written after the reap's log scrub"): handleLogout's "logout-wallet" goroutine runs
// beside reapOrReboot, so every line it writes lands after the reap's log scrub. Those lines name only the user.
// Every planted name below is multi-word with a double quote in it, so its %q, qn, path- and query-escaped
// spellings all differ from the raw one, and each test has its own (the caches are keyed by the profile's DK).

const signoutLogNamesUID = "10"

// signoutLogNamesNone fails when any spelling of name (nameSpellings) is in out.
func signoutLogNamesNone(t *testing.T, out, name string) {
	t.Helper()
	for _, sp := range nameSpellings(name) {
		if strings.Contains(out, sp) {
			t.Errorf("the log names the profile (spelling %q):\n%s", sp, out)
		}
	}
}

// signoutLogNamesLine fails unless one line of out starts at want's prefix and holds want whole.
func signoutLogNamesLine(t *testing.T, out, want string) {
	t.Helper()
	for _, l := range strings.Split(out, "\n") {
		if strings.Contains(l, want) {
			return
		}
	}
	t.Errorf("no line holds %q:\n%s", want, out)
}

// signoutLogNamesCapSetup is a cap-mode profile with a little data stored, and the wallet w at walletPathFor(dest),
// given tokens faucet tokens when tokens > 0 and its restore proof. The pushes print the raw name; they run before
// any capture.
func signoutLogNamesCapSetup(t *testing.T, name, pass string, w *Wallet, tokens int) (dest string) {
	t.Helper()
	srv, _, _ := mockCapStore(t)
	t.Setenv("GATEWAY_URL", srv.URL)
	t.Setenv("S3_ACCESS_KEY", "")
	capReadCache = map[string]capEntry{}
	blobCache = nil
	old := s3RetryBase
	s3RetryBase = time.Millisecond
	t.Cleanup(func() { s3RetryBase = old; capReadCache = map[string]capEntry{} })
	freeRenewedThrough = map[string]int64{}
	dest = t.TempDir()
	wp := walletPathFor(dest)
	t.Setenv("NOWHERE_STATE", dest)
	t.Setenv("NOWHERE_WALLET", wp)
	toks, err := newGatewayClient(srv.URL, gwDefault).buyFaucet(10)
	if err != nil {
		t.Fatal(err)
	}
	if err := saveWallet(wp, &Wallet{Tokens: toks}); err != nil {
		t.Fatal(err)
	}
	if createVault("s3", name, pass) == "" {
		t.Fatal("createVault returned no recovery code")
	}
	src := t.TempDir()
	if err := os.WriteFile(filepath.Join(src, "a.txt"), []byte("sign-out log names"), 0o600); err != nil {
		t.Fatal(err)
	}
	pushProfile("s3", name, pass, src)
	if tokens > 0 {
		w.Tokens = toks[:tokens]
	}
	if err := saveWallet(wp, w); err != nil {
		t.Fatal(err)
	}
	provenWallet(t, wp)
	return dest
}

// signoutLogNamesRun runs renewAtSignOut for the session at dest, as handleLogout's goroutine does, and returns what
// it logged.
func signoutLogNamesRun(t *testing.T, dest, name, pass string) string {
	t.Helper()
	return captureStderr(t, func() {
		renewAtSignOut(dest, name, pass, nil, walletGeneration(walletPathFor(dest)), signoutLogNamesUID)
	})
}

// N1 (the row's CLOSES WHEN): a free-tier profile over its allowance signs out. The gateway answers the free lease
// 402, billing's error names the profile, and neither the renewal's line nor the wallet step's names it.
func TestSignoutLogNames_TheFreeTier402LineNamesOnlyTheUser(t *testing.T) {
	name, pass := `Planted "Q1" Name`, "sign out log names one"
	dest := signoutLogNamesCapSetup(t, name, pass, &Wallet{}, 0)
	capStoreLeaseStatus = func(r leaseReq) (int, string) {
		if r.Free {
			return 402, `{"error":"free tier over quota"}`
		}
		return 0, ""
	}
	out := signoutLogNamesRun(t, dest, name, pass)
	signoutLogNamesLine(t, out, "[logind] signout-renewal user "+signoutLogNamesUID+
		`: error (pay-rent: free tier unavailable for "<name>" (HTTP 402`)
	signoutLogNamesNone(t, out, name)

	wp := walletPathFor(dest)
	var err error
	wout := captureStderr(t, func() {
		_, err = sealLogoutWalletAndDrop(dest, name, pass, nil, walletGeneration(wp), signoutLogNamesUID)
	})
	if !strings.Contains(wout, "[logind] logout wallet user "+signoutLogNamesUID+": ") {
		t.Errorf("the wallet step logged no line for user %s (err %v):\n%s", signoutLogNamesUID, err, wout)
	}
	signoutLogNamesNone(t, wout, name)
}

// N2: every other branch of renewAtSignOut, the recover's two splits included, names only the user.
func TestSignoutLogNames_EveryOtherBranchNamesOnlyTheUser(t *testing.T) {
	head := "[logind] signout-renewal user " + signoutLogNamesUID
	deadGW := func(t *testing.T) string {
		t.Setenv("GATEWAY_URL", "http://127.0.0.1:1")
		return t.TempDir()
	}
	engaged := func(t *testing.T, f func()) {
		signOutRenewalEngaged = f
		t.Cleanup(func() { signOutRenewalEngaged = nil })
	}
	for _, c := range []struct {
		sub, name, want string
		setup           func(t *testing.T, name, pass string) string
	}{
		{"skipped", `Planted "Q2" Name`, ": skipped -- an unsaved sign-out or restart is in progress",
			func(t *testing.T, _, _ string) string {
				dest := deadGW(t)
				if !holdRentForExit() {
					t.Fatal("holdRentForExit: the rent gate is already held")
				}
				t.Cleanup(releaseRent)
				return dest
			}},
		{"never-engaged", `Planted "Q3" Name`, ": skipped (never engaged the managed store)",
			func(t *testing.T, _, _ string) string {
				dest := deadGW(t)
				t.Setenv("S3_ACCESS_KEY", "x")
				if err := saveWallet(walletPathFor(dest), &Wallet{}); err != nil {
					t.Fatal(err)
				}
				return dest
			}},
		{"wallet-load-error", `Planted "Q4" Name`, ": error (",
			func(t *testing.T, _, _ string) string {
				dest := deadGW(t)
				if err := os.WriteFile(walletPathFor(dest), []byte("{not json"), 0o600); err != nil {
					t.Fatal(err)
				}
				return dest
			}},
		{"already-renewed", `Planted "Q5" Name`, ": skipped (already renewed this epoch, or nothing stored)",
			func(t *testing.T, name, pass string) string {
				return signoutLogNamesCapSetup(t, name, pass, &Wallet{PaidThrough: 92, RenewedEpoch: 42}, 5)
			}},
		{"paid", `Planted "Q6" Name`, ": paid through epoch 46 (1 token(s) spent)",
			func(t *testing.T, name, pass string) string {
				return signoutLogNamesCapSetup(t, name, pass, &Wallet{}, 5)
			}},
		{"renewed", `Planted "Q7" Name`, ": renewed",
			func(t *testing.T, name, pass string) string {
				dest := signoutLogNamesCapSetup(t, name, pass, &Wallet{}, 0)
				capStoreLeaseStatus = func(r leaseReq) (int, string) {
					if r.Free {
						return 200, ""
					}
					return 0, ""
				}
				return dest
			}},
		{"recover-store-unreachable", `Planted "Q8" Name`, ` -> skipped: store read FAILED after retries (` + errStoreUnreachable.Error() + `: GET for "<name>")`,
			func(t *testing.T, name, _ string) string {
				dest := deadGW(t)
				engaged(t, func() { panic(fmt.Errorf("%w: GET for %q", errStoreUnreachable, name)) })
				return dest
			}},
		{"recover-other", `Planted "Q9" Name`, " -> skipped: unexpected failure (details withheld)",
			func(t *testing.T, name, _ string) string {
				dest := deadGW(t)
				engaged(t, func() { panic("boom " + name) })
				return dest
			}},
	} {
		t.Run(c.sub, func(t *testing.T) {
			pass := "sign out log names " + c.sub
			dest := c.setup(t, c.name, pass)
			out := signoutLogNamesRun(t, dest, c.name, pass)
			signoutLogNamesLine(t, out, head+c.want)
			signoutLogNamesNone(t, out, c.name)
		})
	}
}

// N3: the wallet step's error line, with an error that names the profile, prints <name> in its place.
func TestSignoutLogNames_TheWalletStepErrorRedactsTheName(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	logoutHooks(t, func() { panic(errors.New("read of " + strconv.Quote(walletFailName) + " failed")) }, nil)
	_, err, log := f.logoutStep(t, f.gen())
	if err == nil {
		t.Fatalf("the wallet step returned no error from a panicking capture hook:\n%s", log)
	}
	signoutLogNamesLine(t, log, "[logind] logout wallet user "+logoutUID+`: NOT published, kept (panic: read of "<name>" failed)`)
	signoutLogNamesNone(t, log, walletFailName)
}

// N4: a sign-out renewal whose renewal batches do not all land prints payRentGenRule's short-batch line with no
// spelling of the name; the same branch under the periodic rule still prints logProfile(name).
func TestSignoutLogNames_PayRentLinesUnderTheSignOutRule(t *testing.T) {
	short := ": 1 of 3 renewal batches did not land"
	run := func(t *testing.T, name string, pay func(f *renewBatchFixture) (leaseInfo, bool, error)) (*renewBatchFixture, string) {
		f := renewBatchSetup(t, name, 2)
		n := len(renewBatchFootprint(t, f))
		leaseBatchRefs = (n + 2) / 3
		f.failAt[1] = true
		var paid bool
		var err error
		out := captureStderr(t, func() { _, paid, err = pay(f) })
		if err != nil || !paid {
			t.Fatalf("paid=%v err=%v, want a paid renewal despite the short batch:\n%s", paid, err, out)
		}
		return f, out
	}
	t.Run("sign-out", func(t *testing.T) {
		name := `Planted "Q4a" Name`
		_, out := run(t, name, func(f *renewBatchFixture) (leaseInfo, bool, error) {
			return payRentGenSignOut(f.gw, f.base, f.name, f.p2, f.wpath, nil, walletGeneration(f.wpath))
		})
		signoutLogNamesLine(t, out, "[agent] pay-rent (sign-out renewal)"+short)
		signoutLogNamesNone(t, out, name)
	})
	t.Run("periodic", func(t *testing.T) {
		name := `Planted "Q4b" Name`
		_, out := run(t, name, func(f *renewBatchFixture) (leaseInfo, bool, error) {
			return payRentGen(f.gw, f.base, f.name, f.p2, f.wpath, nil, walletGeneration(f.wpath))
		})
		signoutLogNamesLine(t, out, "[agent] pay-rent "+logProfile(name)+short)
	})
	t.Run("error-text", func(t *testing.T) {
		name := `Planted "Q4c" Name`
		s := "the wallet head of " + strconv.Quote(name) + " and " + name
		signoutLogNamesNone(t, payRentErrText(renewSignOut, name, s), name)
		if got := payRentErrText(renewPeriodic, name, s); got != s {
			t.Errorf("payRentErrText on the periodic rule = %q, want %q unchanged", got, s)
		}
	})
}

// NWP-20270107-39 (docs/backlog.md, "Five lines of the agent write the names of a person's apps into `roam.log` in a
// form that the scrub at the sign-out leaves in place"): the scrub takes out quoted names only, and the issue report
// drops a whole line that holds a word such as "password". So each of the five prints a count. Each test makes the
// agent print its line, then runs it through both scrubs. The planted names, one of them with that word:
const (
	signoutLogNamesVault = "com.example.password.manager"
	signoutLogNamesDiary = "com.example.diary"
	signoutLogNamesKept  = "com.example.keep"
)

// signoutLogNamesCount finds the one line of out that holds marker, and fails unless it is exactly want (which holds
// the count), names no planted app, and is still there after roamd's scrub and after the issue report's, with only
// the quoted profile name (profile without its scope, "" for none) and the report's date of a work id changed.
func signoutLogNamesCount(t *testing.T, out, marker, want, profile string) {
	t.Helper()
	var hits []string
	for _, l := range strings.Split(out, "\n") {
		if strings.Contains(l, marker) {
			hits = append(hits, l)
		}
	}
	if len(hits) != 1 {
		t.Fatalf("%d line(s) hold %q, want 1:\n%s", len(hits), marker, out)
	}
	line := hits[0]
	for _, n := range []string{signoutLogNamesVault, signoutLogNamesDiary, signoutLogNamesKept} {
		if strings.Contains(line, n) {
			t.Errorf("the line names the app %s:\n%s", n, line)
		}
	}
	if line != want {
		t.Errorf("the line is\n%s\nwant\n%s", line, want)
	}
	scrubbed := want
	if profile != "" {
		scrubbed = strings.Replace(want, strconv.Quote(profile), `"<name>"`, 1)
		if scrubbed == want {
			t.Fatalf("the expected line does not quote the profile: %s", want)
		}
	}
	sed, err := exec.LookPath("sed")
	if err != nil {
		t.Fatal("sed is not on PATH: this test runs log_scrub's own program and checks nothing without it")
	}
	if got := runSed(t, sed, roamdScrubProgram(t, "LOG_SCRUB_SED"), []string{line})[0]; got != scrubbed {
		t.Errorf("after the sign-out's scrub the line is\n%s\nwant\n%s", got, scrubbed)
	}
	report := regexp.MustCompile(`NWP-\d{8}-`).ReplaceAllString(scrubbed, "NWP-<num>-")
	if got := scrubIssueLines([]string{line}, nil); len(got) != 1 || got[0] != report {
		t.Errorf("in an issue report the line is\n%q\nwant\n%q", got, report)
	}
}

// L1: a carry seal whose stage still holds an app that the drop list names.
func TestSignoutLogNames_AppListDeleted(t *testing.T) {
	base := newHTTPStore(t)
	const name, pass = "applistdeleted", "correct horse battery staple"
	createVault(base, name, pass)
	t.Setenv("NOWHERE_DROP_LIST", kgFile(t, "drop.list", signoutLogNamesVault+"\n"))
	out := captureStdout(t, func() {
		carrySeal(t, base, name, pass, stageApps(t, signoutLogNamesKept, signoutLogNamesVault))
	})
	signoutLogNamesCount(t, out, "the account has deleted",
		"push: profile "+logProfile(name+"#apps")+" dropping 1 package(s) the account has deleted", name)
}

// L2: the second device's held list names the app that the first device holds.
func TestSignoutLogNames_AppListClaims(t *testing.T) {
	fenceTestEnv(t)
	t.Setenv("NOWHERE_SEAL_FORCE", "1")
	origUnit := unitIDPath
	defer func() { unitIDPath = origUnit }()
	const name, pass = "applistclaims", "correct horse battery staple"
	base := newHookStore(t, nil)
	createVault(base, name, pass)
	dir := t.TempDir()
	t.Setenv("NOWHERE_CLAIMS_OUT", filepath.Join(dir, "claims"))

	t.Setenv("NOWHERE_HELD_LIST", kgFile(t, "held", signoutLogNamesVault+"\n"))
	unitIDPath = filepath.Join(dir, "unit-one")
	sealDone()
	pushProfile(base, name, pass, seedDir(t, 2))

	t.Setenv("NOWHERE_HELD_LIST", kgFile(t, "held", signoutLogNamesVault+"\n"+signoutLogNamesDiary+"\n"))
	unitIDPath = filepath.Join(dir, "unit-two")
	sealDone()
	out := captureStdout(t, func() { pushProfile(base, name, pass, seedDir(t, 3)) })
	signoutLogNamesCount(t, out, "claim REFUSED",
		"push: profile "+logProfile(name)+" claim REFUSED for 1 package(s) -- another device holds them", name)
}

// L3: with the carry off, a seal without two apps that the stored head carries is refused.
func TestSignoutLogNames_AppListPresence(t *testing.T) {
	base := newHTTPStore(t)
	t.Setenv("NOWHERE_CARRY_ESSENTIAL", "")
	const name, pass = "applistpresence", "correct horse battery staple"
	createVault(base, name, pass)
	if sealApps(t, base, name, pass, stageApps(t, signoutLogNamesKept, signoutLogNamesVault, signoutLogNamesDiary)) {
		t.Fatal("fixture: the first #apps seal was refused")
	}
	out := captureStdout(t, func() {
		if !sealApps(t, base, name, pass, stageApps(t, signoutLogNamesKept)) {
			t.Error("fixture: a seal without two of the stored apps was accepted")
		}
	})
	signoutLogNamesCount(t, out, "nothing declared their removal",
		"push: profile "+logProfile(name+"#apps")+" SEAL REFUSED -- 2 package(s) the stored head carries are absent from "+
			"this seal and nothing declared their removal. This handset most likely never received them (another device "+
			"signed into this account installed them), and sealing would drop their code from the ACCOUNT, not just from "+
			"here. The stored head is intact and untouched; #apps is best-effort, so the sign-out itself still completes. "+
			"Uninstall them deliberately, or sign in here once so they restore, and this seal will carry them again.",
		name)
}

// L4: an inferred mark names one of the two apps that a refused shrink lost. Only this line is checked: the shortfall
// lines beside it name one package each on purpose (NWP-20261010-06).
func TestSignoutLogNames_AppListInferred(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir()) // the mark is kept there; handset.as puts the handset's own in its place
	t.Setenv("NOWHERE_ONDEMAND_MEDIA", "0")
	t.Setenv("NOWHERE_CARRY_ESSENTIAL", "")
	t.Setenv("NOWHERE_SEAL_FORCE", "")
	t.Setenv("NOWHERE_SEAL_FULL", "")
	const name, pass = "applistinferred", "correct horse battery staple"
	a, _ := twoWriters(t, name, pass)
	for _, n := range []string{"a", "b", "c", "d", "e", "f", "g", "h"} {
		a.put(signoutLogNamesDiary+"/files/"+n+".bin", detailBlob("diary"+n, 3<<20))
	}
	a.put(signoutLogNamesVault+"/files/vault.bin", detailBlob("vault", 2<<20))
	a.put(signoutLogNamesKept+"/files/keep.bin", detailBlob("keep", 1200<<10))
	if msg := a.seal("#de"); msg != "" {
		t.Fatalf("setup seal: %s", msg)
	}
	for _, p := range []string{signoutLogNamesDiary, signoutLogNamesVault} {
		if err := os.RemoveAll(filepath.Join(a.work, p)); err != nil {
			t.Fatal(err)
		}
	}
	a.as(func() {
		if err := markShrinkIntentInferred(profileRefV2(name+"#de", pass), []string{signoutLogNamesDiary}); err != nil {
			t.Fatal(err)
		}
	})
	var msg string
	out := captureStdout(t, func() { msg = a.seal("#de") })
	if msg == "" {
		t.Errorf("fixture: a shrink that the inferred mark does not explain was accepted")
	}
	signoutLogNamesCount(t, out, "shrink intent is INFERRED",
		"push: profile "+logProfile(name+"#de")+" shrink intent is INFERRED and does not explain this shrink "+
			"(1 package(s) unexplained) -- refusing as if unarmed (NWP-20260903-13)", name)
}

// L5: the blind-package line prints a count, and sealblind.pkgs, which the Session page reads, still names the apps.
func TestSignoutLogNames_AppListBlind(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	resetSealBlindPkgs()
	t.Cleanup(resetSealBlindPkgs)
	sealBlindPkgMu.Lock()
	sealBlindPkgSet[signoutLogNamesVault], sealBlindPkgSet[signoutLogNamesDiary] = true, true
	sealBlindPkgMu.Unlock()
	out := captureStderr(t, publishSealBlindPkgs)
	signoutLogNamesCount(t, out, "refusal blocked by", "[seal] refusal blocked by 2 package(s) (NWP-20260825-13)", "")
	b, err := os.ReadFile(sealBlindPkgPath())
	if want := signoutLogNamesDiary + "\n" + signoutLogNamesVault + "\n"; err != nil || string(b) != want {
		t.Errorf("sealblind.pkgs = %q (%v), want %q", b, err, want)
	}
}

// NWP-20270108-35 (docs/backlog.md, "Four log lines of the agent print one app's package name without quotes, a form
// the scrub leaves in place"): each of the four names no app. The app is signoutLogNamesVault in every test, so a name
// that comes back also costs the issue report the whole line.

// L7: a sign-out raised before the download.
func TestSignoutLogNames_OneAppFetchCancel(t *testing.T) {
	tr := trackGoSafe(t)
	t.Cleanup(func() { tr.wait(t, 5*time.Second) })
	const pkg = signoutLogNamesVault
	var s *fsoServer
	s = fsoServe(t, map[string]http.HandlerFunc{"/a.apk": func(w http.ResponseWriter, r *http.Request) { s.blocking(w, r) }})
	dest, stageBase, raiseDest := fsoFixture(t, "oneappcancel", pkg,
		[]catalogAPK{{Name: pkg + ".apk", URL: s.srv.URL + "/a.apk", Sha256: strings.Repeat("cd", 32), Size: 4 << 10}},
		3*time.Second)
	signOutRaise(raiseDest)
	var reply string
	out := captureStderr(t, func() {
		reply = fsoAwait(t, fsoStart(dest, pkg+" 3"), s, 1500*time.Millisecond)
		fsoJoin(t, tr)
	})
	if reply != "ERR-CANCELLED" {
		t.Errorf("reply = %q, want ERR-CANCELLED", reply)
	}
	if n := s.totalHits(); n != 0 {
		t.Errorf("the server got %d request(s), want 0", n)
	}
	fsoStageGone(t, stageBase, pkg)
	signoutLogNamesCount(t, out, "cancelled for a sign-out (Q116)", "[fetchapp] cancelled for a sign-out (Q116)", "")
}

// L8, L9 and L12: the second of two APKs fails; its file name and its URL both hold the package.
func TestSignoutLogNames_OneAppFetchFail(t *testing.T) {
	const pkg = signoutLogNamesVault
	body := []byte("an apk of the one app")
	run := func(t *testing.T, profile string, second http.HandlerFunc, wantReply string) string {
		tr := trackGoSafe(t)
		t.Cleanup(func() { tr.wait(t, 5*time.Second) })
		first, route := "/"+pkg+"_1.apk", "/"+pkg+"_2.apk"
		s := fsoServe(t, map[string]http.HandlerFunc{
			first: func(w http.ResponseWriter, r *http.Request) { w.Write(body) },
			route: second,
		})
		dest, stageBase, _ := fsoFixture(t, profile, pkg, []catalogAPK{
			{Name: pkg + "_1.apk", URL: s.srv.URL + first, Sha256: fabSha(body), Size: int64(len(body))},
			{Name: pkg + "_2.apk", URL: s.srv.URL + route, Sha256: strings.Repeat("ab", 32), Size: int64(len(body))},
		}, 3*time.Second)
		var reply string
		out := captureStderr(t, func() {
			reply = fsoAwait(t, fsoStart(dest, pkg+" 3"), s, 5*time.Second)
			fsoJoin(t, tr)
		})
		if reply != wantReply {
			t.Errorf("reply = %q, want %q", reply, wantReply)
		}
		if a, b := s.hits[first].Load(), s.hits[route].Load(); a != 1 || b != 1 {
			t.Errorf("the APKs were requested %d and %d time(s), want 1 and 1", a, b)
		}
		fsoStageGone(t, stageBase, pkg)
		return out
	}
	t.Run("HTTP 500", func(t *testing.T) {
		out := run(t, "oneappfail", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(500) }, "ERR-FETCH")
		signoutLogNamesCount(t, out, "HTTP 500", "[fetchapp] apk 2 of 2: HTTP 500", "")
	})
	// Compared by itself: the issue report turns the two checksums into <hex>.
	t.Run("wrong checksum", func(t *testing.T) {
		out := run(t, "oneappsha", func(w http.ResponseWriter, r *http.Request) { w.Write(body) }, "ERR-UNVERIFIED")
		want := "[fetchapp] apk 2 of 2: sha256 mismatch (want " + strings.Repeat("ab", 32) + " got " + fabSha(body) + ")"
		if !strings.Contains("\n"+out, "\n"+want+"\n") {
			t.Errorf("no line is\n%s\nin\n%s", want, out)
		}
		if strings.Contains(out, pkg) {
			t.Errorf("a line names the app:\n%s", out)
		}
	})
}

// L13: the error text of a failed download holds no package, path or URL, and keeps its reason and its wrapper.
func TestSignoutLogNames_OneAppFetchErrText(t *testing.T) {
	const pkg = signoutLogNamesVault
	stage := "/data/nowhere/fetchapp/" + pkg + "/" + pkg + "_2.apk"
	ue := func(inner error) *url.Error {
		return &url.Error{Op: "Get", URL: "https://f-droid.org/repo/" + pkg + "_2.apk?sig=1", Err: inner}
	}
	reset := errors.New("connection reset by peer")
	for _, c := range []struct {
		name string
		err  error
		want string
	}{
		{"a link error", ue(reset), "Get: connection reset by peer"},
		{"in the stall wrapper", fmt.Errorf("no data for %s: %w", 30*time.Second, ue(context.Canceled)),
			"no data for 30s: Get: context canceled"},
		{"in the budget wrapper", fmt.Errorf("download budget of %s spent: %w", 7*time.Minute, ue(context.DeadlineExceeded)),
			"download budget of 7m0s spent: Get: context deadline exceeded"},
		{"in the sign-out wrapper", fmt.Errorf("%w: %w", errSignOutCancel, ue(context.Canceled)),
			"cancelled for a sign-out: Get: context canceled"},
		{"one in another", ue(ue(reset)), "Get: Get: connection reset by peer"},
		{"around a file error", ue(&os.PathError{Op: "open", Path: stage, Err: syscall.EACCES}), "Get: open: permission denied"},
		{"a wrapper with its own text", oneAppOwnText{ue(reset)}, "Get: connection reset by peer"},
		{"a file error", &os.PathError{Op: "write", Path: stage + ".part", Err: syscall.ENOSPC}, "write: no space left on device"},
		{"a rename", &os.LinkError{Op: "rename", Old: stage + ".part", New: stage, Err: syscall.EIO}, "rename: input/output error"},
		{"a plain error", errors.New("size mismatch: more than 10 bytes"), "size mismatch: more than 10 bytes"},
	} {
		t.Run(c.name, func(t *testing.T) {
			got := fetchErrText(c.err)
			if got != c.want {
				t.Errorf("fetchErrText = %q, want %q", got, c.want)
			}
			for _, bad := range []string{pkg, "/data", "://", ".apk"} {
				if strings.Contains(got, bad) {
					t.Errorf("fetchErrText = %q, which holds %q", got, bad)
				}
			}
		})
	}
}

// oneAppOwnText wraps an error but prints its URL in a text of its own.
type oneAppOwnText struct{ ue *url.Error }

func (e oneAppOwnText) Error() string { return "fetching " + e.ue.URL + " failed" }
func (e oneAppOwnText) Unwrap() error { return e.ue }

// L10: a deferred file of the app whose chunk will not fetch.
func TestSignoutLogNames_OneAppHeal(t *testing.T) {
	healTestEnv(t)
	base := newHTTPStore(t)
	const name, pass = "oneappheal", "oneappheal horse battery staple"
	createVault(base, name, pass)
	m := preGateHead(t, base, name, pass, signoutLogNamesVault+"/files/vault.bin", bytes.Repeat([]byte("ONE!"), 20000),
		0o644, time.Unix(1700000000, 0))
	dk := resolveDK(base, name, pass, nil)
	old := healFetchChunk
	healFetchChunk = func(string, []byte, int, string) ([]byte, error) { return nil, errors.New("damaged chunk") }
	t.Cleanup(func() { healFetchChunk = old })
	var r healResult
	out := captureStderr(t, func() { r = healDeferred(base, dk, m, t.TempDir()) })
	if r.fetched != 0 || r.reasons["fetch"] != 1 {
		t.Errorf("result %+v, want one file left deferred for fetch", r)
	}
	signoutLogNamesCount(t, out, "stays deferred: ", "[heal] a file stays deferred: chunk 1/1: damaged chunk", "")
}

// L11: the gate's Dismiss at a cold lock, for an alarm that the app set.
func TestSignoutLogNames_OneAppGateAlarm(t *testing.T) {
	p := gateLogTestFile(t)
	dest := t.TempDir()
	gateAlarmSilenceStash(t, dest, "15\t"+signoutLogNamesVault+"\n")
	gateAlarmSilenceColdLock(t, dest, "oneappalarm", "15")
	cutoffWorker(t, dest, map[string]string{"silence-alarm": "OK"}, nil)
	out := captureStdout(t, func() {
		gateAlarmSilenceWant(t, dest, p, "OK", "silence-req", "silence-coldlock", "silence-ok")
	})
	signoutLogNamesCount(t, out, " in user 15 -> ", "gate alarm: silence in user 15 -> OK", "")
}
