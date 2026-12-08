package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"sync"
	"time"
)

// NWP-20261017-02: A SIGN-OUT THAT LANDED TAKES THE WALLET OUT OF THE STATE TMPFS.
//
// wallet.json holds bearer blind tokens the gateway cannot re-issue. Before this, nothing removed it on a sign-out
// that did not reboot: it sat in /data/nowhere/state until the next sign-in or power-off. After the seal landed and
// the switch+reap was queued, sealLogoutWalletAndDrop publishes the departed session's wallet and then drops the file.
//
// ⚠ BY VALUE, NOT publishWalletBeforeDiscard. That one is safe for END-UNSAVED, which runs under sessionMu. A
// sign-out's goroutine holds no sessionMu and the reap is already queued, so a sign-in can replace the wallet while
// it runs; sealWalletDurable re-reads the file under the lock and judges the proof of WHATEVER generation it finds,
// publishing the ARRIVING profile's tokens to the DEPARTED profile's #wallet head. So the wallet is copied under the
// wallet lock at gen, together with gen's restore proof, and published with sealWalletValueDurable, which refuses a
// copy whose proof did not stand when it was taken and whose head write is the departed session's last word once the
// generation has moved on (putWalletHead).
//
// A generation with no restore proof KEEPS the file (errWalletNotRestored): the sign-out already went ahead without a
// wallet publish (logoffWalletRetry, whose notice is decided and unchanged), and the file is the only copy of what
// the session held. Every failure keeps it too. So does a generation whose stored wallet handleLogout could not read
// before its switch (NWP-20261201-22): nothing is published over a copy that could not be read.

// logoutWalletStep is what handleLogout runs once its seal has landed, once per attempt (logoutWalletThenForget).
// A seam for the tests.
var logoutWalletStep = publishLogoutWallet

// logoutWalletResult is what one attempt did. published is true only once the durable publish succeeded, so an
// absent wallet (nothing to publish) is told from a publish without a second read of the file. dropped is whether
// the file left the state dir; postGen is the generation the drop moved the wallet to, read under the drop's lock,
// also when a removal then failed ("" when the drop did not move it).
type logoutWalletResult struct {
	published, dropped bool
	postGen            string
}

// errLogoutWalletStore is a store failure of the step (NWP-20261220-10): the data key read (logoutWalletDK) or the
// publish (sealWalletValueDurable). It is the only failure logoutWalletThenForget retries. Every other refusal is
// deterministic -- no restore proof, an unreadable stored wallet, the lock not taken, the generation changed, the
// file not parsed -- and a retry would refuse again.
var errLogoutWalletStore = errors.New("store")

// logoutWalletStoreErr carries a store failure's log-safe text and answers errors.Is(err, errLogoutWalletStore). Its
// text is the failure's text only, so the NOT published line reads as it did before the sentinel.
type logoutWalletStoreErr struct{ msg string }

func (e logoutWalletStoreErr) Error() string        { return e.msg }
func (e logoutWalletStoreErr) Is(target error) bool { return target == errLogoutWalletStore }

// errLogoutWalletChangedHands refuses a capture whose generation is no longer the departed session's.
var errLogoutWalletChangedHands = errors.New("the wallet changed hands before it could be read")

// logoutWalletRetryDelays are the waits before each retry of a step that failed on the store (NWP-20261220-10): at
// most three retries, so at most four attempts. The whole run is bounded by the delays (100 s) plus four attempts,
// each bounded by the store paths it already uses (the wallet lock waits, resolveDK and sealWalletValueDurable).
// The reap is queued at once beside this goroutine and never waits for it; a reboot that lands first ends the
// retry with the process, and the file it kept goes with the tmpfs.
var logoutWalletRetryDelays = []time.Duration{10 * time.Second, 30 * time.Second, 60 * time.Second}

// logoutWalletBeforeFinalCheck, when set (tests only), runs after the last attempt of a run that retried and before
// its ownership check.
var logoutWalletBeforeFinalCheck func()

// logoutWalletThenForget runs the landed sign-out's wallet step, retries it on a store failure, and then forgets
// the session's keys with a fixed literal that names the outcome (dn-1106 #1, docs/product-decisions.md
// 2026-10-21). It holds no lock while it waits. Before each retry it checks that the wallet is still at lgen, the
// generation handleLogout read before the session: if not, a new sign-in has taken the wallet, and the retry stops
// WITHOUT a forget, because forgetSessionKeys would wipe that session's keys and billing latches. A run that
// retried checks again after its last attempt, because a sign-in can land during an attempt too. A run with no
// retry forgets as it always did.
func logoutWalletThenForget(dest, name, pass string, se []byte, lgen, uid string) {
	wp := walletPathFor(dest)
	r, err := logoutWalletStep(dest, name, pass, se, lgen, uid)
	retried := false
	for _, d := range logoutWalletRetryDelays {
		if !errors.Is(err, errLogoutWalletStore) {
			break
		}
		time.Sleep(d)
		if !walletAtGeneration(wp, lgen) {
			logoutWalletStopped(uid)
			return
		}
		retried = true
		r, err = logoutWalletStep(dest, name, pass, se, lgen, uid)
	}
	if retried {
		if logoutWalletBeforeFinalCheck != nil {
			logoutWalletBeforeFinalCheck()
		}
		if !logoutWalletStillOurs(wp, lgen, r) {
			logoutWalletStopped(uid)
			return
		}
	}
	forgetSessionKeys(logoutWalletForgetWhy(r, err))
}

// logoutWalletStillOurs reports whether no new sign-in has taken the wallet since the departed session: it is still
// at lgen, or this run's own drop moved it on and it is still at the generation that drop wrote (r.postGen). The
// drop's generation counts whether or not its removal then failed: the move is this attempt's, not a sign-in's. A
// drop alone is never enough: a sign-in after it moves the generation again.
func logoutWalletStillOurs(wp, lgen string, r logoutWalletResult) bool {
	return walletAtGeneration(wp, lgen) || (r.postGen != "" && walletAtGeneration(wp, r.postGen))
}

// logoutWalletStopped is the line a run logs instead of its forget when a new sign-in has taken the wallet.
func logoutWalletStopped(uid string) {
	fmt.Fprintf(os.Stderr, "[logind] logout wallet user %s: a new sign-in took the wallet, retry stopped; KDF cache left to that session (NWP-20261220-10)\n", uid)
}

// logoutWalletForgetWhy is the forget line's fixed literal for the last attempt's outcome: never a name, a uid or
// an error's text, so the line is the same for every profile.
func logoutWalletForgetWhy(r logoutWalletResult, err error) string {
	switch {
	case err == nil && r.published:
		return "sign-out wallet published"
	case err == nil:
		return "sign-out wallet: none to publish"
	case errors.Is(err, errLogoutWalletStore):
		return "sign-out wallet NOT published (store)"
	case errors.Is(err, errWalletNotRestored):
		return "sign-out wallet NOT published (not restored)"
	case errors.Is(err, errLogoutWalletUnreadable):
		return "sign-out wallet NOT published (unreadable)"
	case errors.Is(err, errLogoutWalletChangedHands):
		return "sign-out wallet NOT published (changed hands)"
	default:
		return "sign-out wallet NOT published (other)"
	}
}

// logoutWalletCaptured, when set (tests only), runs after the capture and before the publish.
var logoutWalletCaptured func()

// logoutWalletPublished, when set (tests only), runs after the publish and before the drop.
var logoutWalletPublished func()

// errLogoutWalletUnreadable refuses the publish of a generation whose stored wallet handleLogout could not read
// before its switch (NWP-20261201-22).
var errLogoutWalletUnreadable = errors.New("the stored wallet could not be read before the switch")

// logoutWalletUnreadableGens holds the generations whose stored wallet could not be read before the switch. Per
// generation, because the publish runs on a goroutine of its own and can outlast the next session's sign-out.
var (
	logoutWalletUnreadableMu   sync.Mutex
	logoutWalletUnreadableGens = map[string]bool{}
)

// setLogoutWalletUnreadable notes generation gen (v true) or clears its note.
func setLogoutWalletUnreadable(gen string, v bool) {
	logoutWalletUnreadableMu.Lock()
	defer logoutWalletUnreadableMu.Unlock()
	if v {
		logoutWalletUnreadableGens[gen] = true
	} else {
		delete(logoutWalletUnreadableGens, gen)
	}
}

// logoutWalletUnreadable reports whether generation gen carries the note.
func logoutWalletUnreadable(gen string) bool {
	logoutWalletUnreadableMu.Lock()
	defer logoutWalletUnreadableMu.Unlock()
	return logoutWalletUnreadableGens[gen]
}

// sealLogoutWalletAndDrop publishes the wallet of the session at dest that has just signed out, by value, and drops
// wallet.json while it still holds those bytes at gen. gen is the generation handleLogout read BEFORE the session;
// uid is for the log line only. dropped is false with a nil err when there was nothing to drop or the file was kept
// because it had changed (logged). It is publishLogoutWallet with the drop alone (END-UNSAVED's seam).
func sealLogoutWalletAndDrop(dest, name, pass string, se []byte, gen, uid string) (dropped bool, err error) {
	r, err := publishLogoutWallet(dest, name, pass, se, gen, uid)
	return r.dropped, err
}

// publishLogoutWallet is sealLogoutWalletAndDrop with the whole result (logoutWalletResult). A store failure is
// errLogoutWalletStore (errors.Is); every failure is logged once, here, and keeps the file.
func publishLogoutWallet(dest, name, pass string, se []byte, gen, uid string) (res logoutWalletResult, err error) {
	wp := walletPathFor(dest)
	defer func() {
		if r := recover(); r != nil {
			res, err = logoutWalletResult{}, fmt.Errorf("panic: %s", logSafeStoreErr("wallet", panicAsErr(r)))
		}
		if err != nil {
			fmt.Fprintf(os.Stderr, "[logind] logout wallet user %s: NOT published, kept (%s)\n", uid, redactNameIn(logSafeErrText(err), name))
		}
	}()
	if _, serr := os.Stat(wp); serr != nil {
		if errors.Is(serr, fs.ErrNotExist) {
			return logoutWalletResult{}, nil
		}
		return logoutWalletResult{}, serr
	}
	if logoutWalletUnreadable(gen) {
		return logoutWalletResult{}, errLogoutWalletUnreadable
	}
	basis, proven, err := captureLogoutWallet(wp, gen)
	if err != nil {
		return logoutWalletResult{}, err
	}
	if !proven {
		return logoutWalletResult{}, errWalletNotRestored
	}
	if logoutWalletCaptured != nil {
		logoutWalletCaptured()
	}
	var w Wallet
	if err := json.Unmarshal(basis, &w); err != nil {
		return logoutWalletResult{}, errors.New("the wallet file could not be parsed")
	}
	dk, err := logoutWalletDK(name, pass, se)
	if err != nil {
		return logoutWalletResult{}, logoutWalletStoreErr{err.Error()}
	}
	if _, err := sealWalletValueDurable("s3", name, pass, dk, wp, &w, basis, gen, proven); err != nil {
		return logoutWalletResult{}, logoutWalletStoreErr{logSafeStoreErr("wallet", err)}
	}
	if logoutWalletPublished != nil {
		logoutWalletPublished()
	}
	dropped, why, postGen := dropWalletIfUnchanged(wp, gen, basis)
	if dropped {
		fmt.Fprintf(os.Stderr, "[logind] logout wallet user %s: published and dropped\n", uid)
	} else {
		fmt.Fprintf(os.Stderr, "[logind] logout wallet user %s: published, kept (%s)\n", uid, redactNameIn(why, name))
	}
	return logoutWalletResult{published: true, dropped: dropped, postGen: postGen}, nil
}

// captureLogoutWallet copies the wallet file at gen under the wallet lock, with whether gen's restore proof stood
// when the copy was taken, and releases the lock before it returns: no holder of the wallet lock may call a durable
// seal. Anything but a held lock refuses (the lock fails open, and a copy taken without it can be half another
// writer's).
func captureLogoutWallet(wp, gen string) (basis []byte, proven bool, err error) {
	unlock, state := lockWalletWithin(wp, walletLogoffRetryWait)
	defer unlock()
	if state != walletLocked {
		return nil, false, errors.New("the wallet lock could not be taken")
	}
	if !walletAtGeneration(wp, gen) {
		return nil, false, errLogoutWalletChangedHands
	}
	basis, err = os.ReadFile(wp)
	if err != nil {
		return nil, false, err
	}
	return basis, walletRestoreLanded(wp, gen), nil
}

// logoutWalletDK resolves the profile's data key (a store read), turning a panic or a nil key into an error.
func logoutWalletDK(name, pass string, se []byte) (dk []byte, err error) {
	defer func() {
		if r := recover(); r != nil {
			dk, err = nil, fmt.Errorf("the key read failed: %s", logSafeStoreErr("wallet", panicAsErr(r)))
		}
	}()
	dk = resolveDK("s3", name, pass, se)
	if dk == nil {
		return nil, errors.New("no keyslot opens this profile's vault")
	}
	return dk, nil
}
