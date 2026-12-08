package main

import (
	"bytes"
	"errors"
	"net"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

// NWP-20261017-02: a sign-out that landed publishes the wallet BY VALUE and then drops wallet.json while the file
// still holds those bytes at the captured generation. Every probe below runs on walletFailSetup's cap-mode store:
// the profile stores 10 tokens, a session signs in (restore proof), appends 2, and signs out.

const logoutUID = "11"

// NWP-20261220-10: no test waits out the production retry delays (10, 30, 60 s). Each retry test sets its own.
func init() {
	logoutWalletRetryDelays = []time.Duration{time.Millisecond, time.Millisecond, time.Millisecond}
}

// logoutStep runs the helper the way handleLogout's goroutine does and returns what it logged.
func (f *walletFailFixture) logoutStep(t *testing.T, gen string) (dropped bool, err error, log string) {
	t.Helper()
	log = captureStderr(t, func() {
		dropped, err = sealLogoutWalletAndDrop(f.dest, walletFailName, walletFailPass, nil, gen, logoutUID)
	})
	return
}

// session is a signed-in session with 12 tokens in its file.
func (f *walletFailFixture) session(t *testing.T) {
	t.Helper()
	f.signIn(t)
	f.appendTwo(t)
}

func logoutHooks(t *testing.T, captured, published func()) {
	t.Helper()
	logoutWalletCaptured, logoutWalletPublished = captured, published
	t.Cleanup(func() { logoutWalletCaptured, logoutWalletPublished = nil, nil })
}

func logoutRead(t *testing.T, p string) []byte {
	t.Helper()
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func assertGone(t *testing.T, paths ...string) {
	t.Helper()
	for _, p := range paths {
		if _, err := os.Stat(p); !os.IsNotExist(err) {
			t.Errorf("%s is still in the state dir (stat err %v)", p, err)
		}
	}
}

// (a) A landed sign-out publishes its 12 tokens and the file leaves the state dir; the old generation's proof stays.
func TestLogoutWallet_PublishesThenDrops(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	gen := f.gen()
	proof := walletRestoreLandedPath(f.wpath, gen)
	os.WriteFile(f.wpath+".tmp", []byte("stray"), 0o600)
	os.WriteFile(walletPrevPath(f.wpath), []byte("prev"), 0o600)
	dropped, err, log := f.logoutStep(t, gen)
	if err != nil || !dropped {
		t.Fatalf("dropped=%v err=%v; stderr:\n%s", dropped, err, log)
	}
	f.assertStored(t, 12, "after the sign-out")
	assertGone(t, f.wpath, f.wpath+".tmp", walletPrevPath(f.wpath))
	if f.gen() == gen {
		t.Error("the generation did not move on with the drop")
	}
	if _, serr := os.Stat(proof); serr != nil {
		t.Errorf("the departed generation's restore proof was removed: %v", serr)
	}
	if want := "[logind] logout wallet user " + logoutUID + ": published and dropped"; !strings.Contains(log, want) {
		t.Errorf("no %q line; stderr:\n%s", want, log)
	}
	for _, leak := range []string{walletFailName, walletFailPass} {
		if strings.Contains(log, leak) {
			t.Errorf("the log leaks %q:\n%s", leak, log)
		}
	}
}

// (b) A publish that fails keeps the file, byte for byte, at the same generation.
func TestLogoutWallet_APublishErrorKeepsTheFile(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	gen, before := f.gen(), logoutRead(t, f.wpath)
	var back func()
	logoutHooks(t, func() { back = walletFailBreak(t) }, nil)
	dropped, err, log := f.logoutStep(t, gen)
	if back != nil {
		back()
	}
	if err == nil || dropped {
		t.Fatalf("dropped=%v err=%v -- a failed publish must keep the file and say so", dropped, err)
	}
	if !bytes.Equal(logoutRead(t, f.wpath), before) {
		t.Error("the wallet file changed after a failed publish")
	}
	if f.gen() != gen {
		t.Error("the generation moved on a failed publish")
	}
	if !strings.Contains(log, "logout wallet user "+logoutUID+": NOT published, kept (") {
		t.Errorf("no NOT published line; stderr:\n%s", log)
	}
	f.assertStored(t, 10, "after the failed publish")
}

// (c) A generation with no restore proof keeps the file and publishes nothing.
func TestLogoutWallet_NoRestoreProofKeepsTheFile(t *testing.T) {
	f := walletFailSetup(t)
	f.failedRoamIn(t)
	f.appendTwo(t)
	gen, before := f.gen(), logoutRead(t, f.wpath)
	dropped, err, _ := f.logoutStep(t, gen)
	if err != errWalletNotRestored || dropped {
		t.Fatalf("dropped=%v err=%v, want errWalletNotRestored and no drop", dropped, err)
	}
	if !bytes.Equal(logoutRead(t, f.wpath), before) {
		t.Error("the wallet file changed")
	}
	f.assertStored(t, 10, "a sign-out whose restore never landed")
}

// (d) A sign-in of ANOTHER profile between the capture and the publish: the departed profile's head gets ITS tokens,
// and the arriving profile's file is neither published nor dropped.
func TestLogoutWallet_ASignInInTheGapDoesNotPublishTheArrivingWallet(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	gen := f.gen()
	var other []byte
	logoutHooks(t, func() {
		removeWallet(f.wpath)
		f.appendTwo(t)
		f.appendTwo(t) // another profile's 4 tokens
		provenWallet(t, f.wpath)
		other = logoutRead(t, f.wpath)
	}, nil)
	dropped, err, log := f.logoutStep(t, gen)
	if err != nil || dropped {
		t.Fatalf("dropped=%v err=%v; stderr:\n%s", dropped, err, log)
	}
	f.assertStored(t, 12, "the departed profile after another profile signed in")
	if !bytes.Equal(logoutRead(t, f.wpath), other) {
		t.Error("the arriving profile's wallet file was touched")
	}
}

// (e) The file gained a token after the publish, at the same generation: it holds more than was published.
func TestLogoutWallet_AChangedFileIsKept(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	gen := f.gen()
	logoutHooks(t, nil, func() { f.appendTwo(t) })
	dropped, err, log := f.logoutStep(t, gen)
	if err != nil || dropped {
		t.Fatalf("dropped=%v err=%v", dropped, err)
	}
	if _, serr := os.Stat(f.wpath); serr != nil {
		t.Errorf("the changed wallet was dropped: %v", serr)
	}
	if !strings.Contains(log, "published, kept (the wallet changed since it was published)") {
		t.Errorf("stderr:\n%s", log)
	}
}

// (f) The generation moved on and the identical bytes came back: another hand's file, kept.
func TestLogoutWallet_AMovedGenerationIsKept(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	gen, same := f.gen(), logoutRead(t, f.wpath)
	logoutHooks(t, nil, func() {
		if err := bumpWalletGeneration(f.wpath); err != nil {
			t.Error(err)
		}
		if err := os.WriteFile(f.wpath, same, 0o600); err != nil {
			t.Error(err)
		}
	})
	dropped, err, log := f.logoutStep(t, gen)
	if err != nil || dropped {
		t.Fatalf("dropped=%v err=%v", dropped, err)
	}
	if !bytes.Equal(logoutRead(t, f.wpath), same) {
		t.Error("the wallet file was removed or changed")
	}
	if !strings.Contains(log, "published, kept (the wallet changed hands)") {
		t.Errorf("stderr:\n%s", log)
	}
}

// A removal that fails leaves the bearer tokens in the tmpfs: never reported as dropped.
func TestLogoutWallet_AFailedRemovalIsNotDropped(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	gen := f.gen()
	walletRemoveFile = func(p string) error {
		if p == f.wpath {
			return os.ErrPermission
		}
		return os.Remove(p)
	}
	t.Cleanup(func() { walletRemoveFile = os.Remove })
	dropped, err, log := f.logoutStep(t, gen)
	if err != nil || dropped {
		t.Fatalf("dropped=%v err=%v; stderr:\n%s", dropped, err, log)
	}
	if _, serr := os.Stat(f.wpath); serr != nil {
		t.Errorf("the wallet is gone: %v", serr)
	}
	if !strings.Contains(log, "published, kept (could not remove wallet.json)") || strings.Contains(log, "published and dropped") {
		t.Errorf("stderr:\n%s", log)
	}
}

// (g) No wallet file: nothing to publish or drop.
func TestLogoutWallet_AbsentWalletIsANoOp(t *testing.T) {
	f := walletFailSetup(t)
	dropped, err, _ := f.logoutStep(t, f.gen())
	if dropped || err != nil {
		t.Fatalf("dropped=%v err=%v", dropped, err)
	}
	f.assertStored(t, 10, "no wallet file")
}

// logoutWiring drives LOGOUT through the cutoff harness with the step stubbed and returns what the stub saw.
type logoutCall struct {
	dest, name, uid, gen string
	reapQueued           string
}

func logoutWiring(t *testing.T, uid, out string) (calls []logoutCall, dest, wantGen string) {
	t.Helper()
	dest = cutoffSession(t, uid)
	if err := bumpWalletGeneration(walletPathFor(dest)); err != nil {
		t.Fatal(err)
	}
	wantGen = walletGeneration(walletPathFor(dest))
	var mu sync.Mutex
	old := logoutWalletStep
	logoutWalletStep = func(d, name, pass string, se []byte, gen, u string) (logoutWalletResult, error) {
		pendingReapMu.Lock()
		q := pendingReapUID
		pendingReapMu.Unlock()
		mu.Lock()
		calls = append(calls, logoutCall{d, name, u, gen, q})
		mu.Unlock()
		return logoutWalletResult{}, nil
	}
	t.Cleanup(func() { logoutWalletStep = old })
	cutoffWorker(t, dest, map[string]string{"cutoff": "OK 0", "sweepmedia": "OK", "out": out, "cutoffwake": "WAKE OK 0"}, nil)
	if got := ropReply(t, func(c net.Conn) { handleLogout(c, dest) }); got != "OK" {
		t.Fatalf("LOGOUT replied %q", got)
	}
	if out == "OK" {
		deadline := time.Now().Add(15 * time.Second)
		for {
			mu.Lock()
			n := len(calls)
			mu.Unlock()
			if n > 0 {
				break
			}
			if time.Now().After(deadline) {
				t.Fatal("the wallet step never ran after a landed sign-out")
			}
			time.Sleep(20 * time.Millisecond)
		}
		ackReapAction("SWITCH", uid)
		ackReapAction("REAP", uid)
	} else {
		logoffDone(t, uid, 20*time.Second)
	}
	time.Sleep(300 * time.Millisecond) // room for a call that must NOT come
	mu.Lock()
	defer mu.Unlock()
	return append([]logoutCall(nil), calls...), dest, wantGen
}

// (h) WIRING: a landed sign-out runs the step once, after the reap is queued, with the generation read at the top; a
// failed one never does (its session stays and its wallet is live).
func TestLogoutWallet_RunsOnceAfterALandedSignOut(t *testing.T) {
	calls, dest, gen := logoutWiring(t, "11", "OK")
	if len(calls) != 1 {
		t.Fatalf("the wallet step ran %d times, want 1", len(calls))
	}
	c := calls[0]
	if c.dest != dest || c.uid != "11" || c.name != "alice" || c.gen != gen {
		t.Errorf("the step got %+v, want dest %s uid 11 name alice gen %q", c, dest, gen)
	}
	if c.reapQueued != "11" {
		t.Errorf("the step ran with the reap queued for %q, want 11 -- it must come after the reap is queued", c.reapQueued)
	}
}

func TestLogoutWallet_NeverRunsWhenTheSealFailed(t *testing.T) {
	calls, _, _ := logoutWiring(t, "12", "ERR-PUSH 1")
	if len(calls) != 0 {
		t.Fatalf("the wallet step ran after a failed seal: %+v -- that session stays signed in", calls)
	}
}

// --- NWP-20261220-10: a landed sign-out's wallet publish that fails on the store is retried, and the forget line
// names the outcome. The W cases drive logoutWalletThenForget, the body of handleLogout's "logout-wallet" goroutine
// after its renewal.

const (
	retryForgetLine = "KDF cache forgotten ("
	retryStopLine   = "[logind] logout wallet user " + logoutUID + ": a new sign-in took the wallet, retry stopped; KDF cache left to that session (NWP-20261220-10)"
)

// retryDelays sets this test's retry delays.
func retryDelays(t *testing.T, d ...time.Duration) {
	t.Helper()
	old := logoutWalletRetryDelays
	logoutWalletRetryDelays = d
	t.Cleanup(func() { logoutWalletRetryDelays = old })
}

// retryFake replaces the step with fn, which gets the 1-based attempt number, and returns the attempt count.
func retryFake(t *testing.T, fn func(n int) (logoutWalletResult, error)) (attempts func() int) {
	t.Helper()
	var mu sync.Mutex
	n := 0
	old := logoutWalletStep
	logoutWalletStep = func(d, name, pass string, se []byte, gen, u string) (logoutWalletResult, error) {
		mu.Lock()
		n++
		k := n
		mu.Unlock()
		return fn(k)
	}
	t.Cleanup(func() { logoutWalletStep = old })
	return func() int { mu.Lock(); defer mu.Unlock(); return n }
}

// retryRun runs the goroutine's wallet body for dest at gen and returns what it logged.
func retryRun(t *testing.T, dest, gen string) string {
	t.Helper()
	return captureStderr(t, func() { logoutWalletThenForget(dest, walletFailName, walletFailPass, nil, gen, logoutUID) })
}

// retryForgets returns the reasons of every forget line in log.
func retryForgets(log string) []string {
	var whys []string
	for _, l := range strings.Split(log, "\n") {
		if i := strings.Index(l, retryForgetLine); i >= 0 {
			rest := l[i+len(retryForgetLine):]
			if j := strings.Index(rest, ") (dn-1106 #1)"); j >= 0 {
				whys = append(whys, rest[:j])
			} else {
				whys = append(whys, rest)
			}
		}
	}
	return whys
}

func retryWantForget(t *testing.T, log, want string) {
	t.Helper()
	if got := retryForgets(log); len(got) != 1 || got[0] != want {
		t.Errorf("the forget lines name %q, want exactly [%q]; stderr:\n%s", got, want, log)
	}
	if strings.Contains(log, "a new sign-in took the wallet") {
		t.Errorf("a stop line beside the forget; stderr:\n%s", log)
	}
}

func retryWantStop(t *testing.T, log string) {
	t.Helper()
	if got := retryForgets(log); len(got) != 0 {
		t.Errorf("a forget ran after the stop (%q): it wipes the new session's keys; stderr:\n%s", got, log)
	}
	if !strings.Contains(log, retryStopLine) {
		t.Errorf("no stop line %q; stderr:\n%s", retryStopLine, log)
	}
}

// W1: the publish is cut with a connection error twice, then the store comes back: the third attempt publishes and
// drops, and only then are the keys forgotten, as "published".
func TestLogoutWallet_W1AStoreFailureIsRetriedThenPublished(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	gen := f.gen()
	retryDelays(t, time.Millisecond, time.Millisecond, time.Millisecond)
	attempts := 0
	var back func()
	logoutHooks(t, func() {
		attempts++
		if back != nil {
			back()
			back = nil
		}
		if attempts <= 2 {
			back = walletFailBreak(t)
		}
	}, nil)
	log := retryRun(t, f.dest, gen)
	if back != nil {
		back()
	}
	if attempts != 3 {
		t.Fatalf("the step ran %d times, want 3 (two store failures, then the publish); stderr:\n%s", attempts, log)
	}
	if n := strings.Count(log, "logout wallet user "+logoutUID+": NOT published, kept ("); n != 2 {
		t.Errorf("%d NOT published lines, want 2; stderr:\n%s", n, log)
	}
	pub := strings.Index(log, "logout wallet user "+logoutUID+": published and dropped")
	fg := strings.Index(log, retryForgetLine)
	if pub < 0 || fg < pub {
		t.Errorf("the forget is not after the third attempt's publish (publish at %d, forget at %d); stderr:\n%s", pub, fg, log)
	}
	retryWantForget(t, log, "sign-out wallet published")
	f.assertStored(t, 12, "after the retried publish")
	assertGone(t, f.wpath)
	if f.gen() == gen {
		t.Error("the generation did not move on with the drop")
	}
}

// W2: a deterministic refusal (no restore proof) runs once and forgets as "(not restored)".
func TestLogoutWallet_W2ARefusalIsNotRetried(t *testing.T) {
	dest := t.TempDir()
	retryDelays(t, time.Millisecond, time.Millisecond, time.Millisecond)
	n := retryFake(t, func(int) (logoutWalletResult, error) { return logoutWalletResult{}, errWalletNotRestored })
	log := retryRun(t, dest, walletGeneration(walletPathFor(dest)))
	if n() != 1 {
		t.Errorf("the step ran %d times, want 1: a refusal is not retried", n())
	}
	retryWantForget(t, log, "sign-out wallet NOT published (not restored)")
}

// W3: a store failure every time stops after 1 + len(delays) attempts and forgets as "(store)".
func TestLogoutWallet_W3TheRetryIsBounded(t *testing.T) {
	dest := t.TempDir()
	retryDelays(t, time.Millisecond, time.Millisecond, time.Millisecond)
	n := retryFake(t, func(k int) (logoutWalletResult, error) {
		if k > 10 { // an unbounded retry ends here, so the count below convicts it instead of the test timeout
			return logoutWalletResult{}, errWalletNotRestored
		}
		return logoutWalletResult{}, logoutWalletStoreErr{"connection abort"}
	})
	log := retryRun(t, dest, walletGeneration(walletPathFor(dest)))
	if n() != 4 {
		t.Errorf("the step ran %d times, want 4 (one attempt and three retries)", n())
	}
	retryWantForget(t, log, "sign-out wallet NOT published (store)")
}

// W4: a new sign-in moves the generation before the first retry: no further attempt, no forget, the stop line.
func TestLogoutWallet_W4ASignInBeforeTheRetryStopsIt(t *testing.T) {
	dest := t.TempDir()
	wp := walletPathFor(dest)
	if err := bumpWalletGeneration(wp); err != nil {
		t.Fatal(err)
	}
	gen := walletGeneration(wp)
	retryDelays(t, time.Millisecond, time.Millisecond, time.Millisecond)
	n := retryFake(t, func(k int) (logoutWalletResult, error) {
		if k == 1 {
			removeWallet(wp) // the next sign-in
		}
		return logoutWalletResult{}, logoutWalletStoreErr{"connection abort"}
	})
	log := retryRun(t, dest, gen)
	if n() != 1 {
		t.Errorf("the step ran %d times, want 1: the retry must stop once a sign-in holds the wallet", n())
	}
	retryWantStop(t, log)
}

// W5: no wallet file: nothing to publish, and the forget says so.
func TestLogoutWallet_W5AnAbsentWalletForgetsAsNoneToPublish(t *testing.T) {
	f := walletFailSetup(t)
	log := retryRun(t, f.dest, f.gen())
	retryWantForget(t, log, "sign-out wallet: none to publish")
}

// W6: the reap's reboot backstop starts while the first retry still waits: the retry never delays it.
func TestLogoutWallet_W6TheReapIsNotBehindTheRetry(t *testing.T) {
	const uid = "13"
	dest := cutoffSession(t, uid)
	if err := bumpWalletGeneration(walletPathFor(dest)); err != nil {
		t.Fatal(err)
	}
	retryDelays(t, 2*time.Second)
	first := make(chan struct{}, 1)
	n := retryFake(t, func(k int) (logoutWalletResult, error) {
		if k == 1 {
			first <- struct{}{}
			return logoutWalletResult{}, logoutWalletStoreErr{"connection abort"}
		}
		return logoutWalletResult{published: true}, nil
	})
	backstop := make(chan int, 4) // the attempt count when reapOrReboot's switch wait starts
	oldHook := reapWaitHook
	reapWaitHook = func(phase string) { // chained: the goroutine tracker's hook parks the logoff in this wait
		if phase == "switch" {
			select {
			case backstop <- n():
			default:
			}
		}
		if oldHook != nil {
			oldHook(phase)
		}
	}
	t.Cleanup(func() { reapWaitHook = oldHook })
	cutoffWorker(t, dest, map[string]string{"cutoff": "OK 0", "sweepmedia": "OK", "out": "OK", "cutoffwake": "WAKE OK 0"}, nil)
	if got := ropReply(t, func(c net.Conn) { handleLogout(c, dest) }); got != "OK" {
		t.Fatalf("LOGOUT replied %q", got)
	}
	select {
	case <-first:
	case <-time.After(15 * time.Second):
		t.Fatal("the wallet step never ran after a landed sign-out")
	}
	select {
	case k := <-backstop:
		if k > 1 {
			t.Errorf("the reap's backstop started after %d attempts, want before the first retry", k)
		}
	case <-time.After(1500 * time.Millisecond):
		t.Error("the reap's backstop did not start within 1.5 s of the first attempt: it waits behind the retry")
	}
	ackReapAction("SWITCH", uid)
	ackReapAction("REAP", uid)
	for end := time.Now().Add(15 * time.Second); n() < 2; time.Sleep(20 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("the retry never ran")
		}
	}
}

// W7: a new sign-in moves the generation DURING a retried attempt that then publishes: the drop refuses (changed
// hands), and there is no forget, only the stop line.
func TestLogoutWallet_W7ASignInDuringARetriedAttemptStopsTheForget(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	gen := f.gen()
	retryDelays(t, time.Millisecond, time.Millisecond, time.Millisecond)
	attempts := 0
	var back func()
	logoutHooks(t, func() {
		attempts++
		if back != nil {
			back()
			back = nil
		}
		if attempts == 1 {
			back = walletFailBreak(t)
		}
	}, func() {
		if attempts == 2 {
			if err := bumpWalletGeneration(f.wpath); err != nil { // the next sign-in
				t.Error(err)
			}
		}
	})
	log := retryRun(t, f.dest, gen)
	if back != nil {
		back()
	}
	if attempts != 2 {
		t.Fatalf("the step ran %d times, want 2; stderr:\n%s", attempts, log)
	}
	if !strings.Contains(log, "published, kept (the wallet changed hands)") {
		t.Errorf("the drop did not refuse the moved generation; stderr:\n%s", log)
	}
	retryWantStop(t, log)
}

// W8: a retried attempt publishes and drops, then a new sign-in moves the generation past the one the drop wrote:
// no forget, and the new session's keys and billing latches stay.
func TestLogoutWallet_W8ASignInAfterTheRetriedDropStopsTheForget(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	gen := f.gen()
	billingLatchReset(t)
	retryDelays(t, time.Millisecond, time.Millisecond, time.Millisecond)
	attempts := 0
	var back func()
	logoutHooks(t, func() {
		attempts++
		if back != nil {
			back()
			back = nil
		}
		if attempts == 1 {
			back = walletFailBreak(t)
		}
	}, nil)
	k := ""
	logoutWalletBeforeFinalCheck = func() {
		removeWallet(f.wpath) // the next sign-in, after the drop
		k = kdfForgetSeed(t, "logoutretry-w8")
		billingLatchSeed(billingLatchKeyA)
	}
	t.Cleanup(func() { logoutWalletBeforeFinalCheck = nil })
	log := retryRun(t, f.dest, gen)
	if back != nil {
		back()
	}
	if attempts != 2 || !strings.Contains(log, "published and dropped") {
		t.Fatalf("attempts=%d, want 2 with a drop; stderr:\n%s", attempts, log)
	}
	retryWantStop(t, log)
	if !kdfForgetHas(k) {
		t.Error("the new session's KDF cache was forgotten")
	}
	if free, noWallet := billingLatchLens(); free != 1 || noWallet != 1 {
		t.Errorf("the new session's billing latches are free=%d noWallet=%d, want 1 and 1", free, noWallet)
	}
}

// W9 (RF-001): a retried attempt publishes, its drop moves the generation on, and then a removal fails: no sign-in
// came, so the keys are forgotten as "published", and the file is still reported kept.
func TestLogoutWallet_W9ARetriedPublishWithAFailedRemovalStillForgets(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	gen := f.gen()
	retryDelays(t, time.Millisecond, time.Millisecond, time.Millisecond)
	attempts := 0
	var back func()
	logoutHooks(t, func() {
		attempts++
		if back != nil {
			back()
			back = nil
		}
		if attempts == 1 {
			back = walletFailBreak(t)
		}
	}, nil)
	walletRemoveFile = func(p string) error {
		if p == f.wpath {
			return os.ErrPermission
		}
		return os.Remove(p)
	}
	t.Cleanup(func() { walletRemoveFile = os.Remove })
	k := kdfForgetSeed(t, "logoutretry-w9")
	log := retryRun(t, f.dest, gen)
	if back != nil {
		back()
	}
	if attempts != 2 || !strings.Contains(log, "published, kept (could not remove wallet.json)") {
		t.Fatalf("attempts=%d, want 2 with a failed removal; stderr:\n%s", attempts, log)
	}
	if f.gen() == gen {
		t.Fatal("the drop did not move the generation on before its removal")
	}
	retryWantForget(t, log, "sign-out wallet published")
	if kdfForgetHas(k) {
		t.Error("the departed session's KDF cache was not forgotten, and no sign-in came")
	}
}

// The step's store failures (the key read, the publish) answer errLogoutWalletStore with their text unchanged; a
// refusal does not.
func TestLogoutWallet_StoreFailuresAreClassified(t *testing.T) {
	f := walletFailSetup(t)
	f.session(t)
	var back func()
	logoutHooks(t, func() { back = walletFailBreak(t) }, nil)
	r, err := publishLogoutWallet(f.dest, walletFailName, walletFailPass, nil, f.gen(), logoutUID)
	if back != nil {
		back()
	}
	if !errors.Is(err, errLogoutWalletStore) || r.published {
		t.Errorf("a dead store: published=%v err=%v, want errLogoutWalletStore", r.published, err)
	}
	if err != nil && strings.HasPrefix(err.Error(), "store") {
		t.Errorf("the sentinel changed the logged text: %q", err)
	}
	if !errors.Is(logoutWalletStoreErr{"x"}, errLogoutWalletStore) {
		t.Error("logoutWalletStoreErr does not answer errLogoutWalletStore")
	}
	for _, e := range []error{errWalletNotRestored, errLogoutWalletUnreadable, errLogoutWalletChangedHands, errors.New("the wallet lock could not be taken")} {
		if errors.Is(e, errLogoutWalletStore) {
			t.Errorf("%v is classified as a store failure", e)
		}
	}
	for e, want := range map[error]string{
		errLogoutWalletUnreadable:   "sign-out wallet NOT published (unreadable)",
		errLogoutWalletChangedHands: "sign-out wallet NOT published (changed hands)",
		errors.New("x"):             "sign-out wallet NOT published (other)",
	} {
		if got := logoutWalletForgetWhy(logoutWalletResult{}, e); got != want {
			t.Errorf("logoutWalletForgetWhy(%v) = %q, want %q", e, got, want)
		}
	}
}
