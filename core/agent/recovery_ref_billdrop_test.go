package main

import (
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

// NWP-20261020-07: dropBillPrev and dropBillRetag moved the vault head ALONE, leaving ref/<RecoveryRef> on the
// blob the head had before (or on another bracket's). They now publish the pair, as every other writer of the
// bare vault head does. Sequential, behind another bracket, and the control that a clear with nothing to clear
// writes nothing. test-recovery-ref-arm.sh M5-M7 remove the new putRef from each closure.

// billDropPrevProfile publishes a profile whose index holds a !bill-prev record.
func billDropPrevProfile(t *testing.T, name, pass string) []byte {
	t.Helper()
	v, dk := sessionVaultForTest(t, name, pass)
	idx, ok := openScopeIndex(dk, v.Scopes)
	if !ok {
		t.Fatal("the new vault has no scope index")
	}
	idx[scopeBillPrevKey] = scopeRec{Ref: billRefPrefix + profileRefV2(name, "the passphrase before")}
	v.Scopes = sealScopeIndex(dk, idx)
	if err := publishSessionVault("s3", name, pass, v, dk); err != nil {
		t.Fatal(err)
	}
	return dk
}

// billDropRetagProfile publishes a profile whose index holds a !bill-retag record naming old.
func billDropRetagProfile(t *testing.T, name, pass, old string) []byte {
	t.Helper()
	v, dk := sessionVaultForTest(t, name, pass)
	idx, ok := openScopeIndex(dk, v.Scopes)
	if !ok {
		t.Fatal("the new vault has no scope index")
	}
	v.Scopes = sealScopeIndex(dk, billRetagPush(idx, old, profileRefV2(name, pass)))
	if err := publishSessionVault("s3", name, pass, v, dk); err != nil {
		t.Fatal(err)
	}
	return dk
}

func requireRecoveryOnHead(t *testing.T, what, name, pass string) *vault {
	t.Helper()
	v, head, rec := headAndRecovery(t, name, pass)
	if rec != head {
		t.Errorf("%s: the recovery ref names %s while the head names %s", what, short(rec), short(head))
	}
	return v
}

func TestRecoveryRefArm_BillDropPrevMovesBoth(t *testing.T) {
	capLockEnv(t)
	t.Cleanup(clearStaleHit)
	const name, pass = "bdprev", "a carry clear moves both pointers"
	dk := billDropPrevProfile(t, name, pass)
	if !dropBillPrev("s3", name, pass, dk) {
		t.Fatal("the carry clear did not clear")
	}
	v := requireRecoveryOnHead(t, "plan-carry clear", name, pass)
	if idx, _ := openScopeIndex(dk, v.Scopes); billPrevOf(idx) != "" {
		t.Error("the record is still in the head's index")
	}
}

func TestRecoveryRefArm_BillDropRetagMovesBoth(t *testing.T) {
	capLockEnv(t)
	t.Cleanup(clearStaleHit)
	const name, pass = "bdrtg", "a re-tag clear moves both pointers"
	old := profileRefV2(name, "the passphrase before")
	dk := billDropRetagProfile(t, name, pass, old)
	if !dropBillRetag("s3", name, pass, dk, []string{old}) {
		t.Fatal("the re-tag clear did not clear")
	}
	v := requireRecoveryOnHead(t, "re-tag clear", name, pass)
	if idx, _ := openScopeIndex(dk, v.Scopes); len(billRetagOf(idx)) != 0 {
		t.Errorf("the record still holds %v", shortAll(billRetagOf(idx)))
	}
}

func TestRecoveryRefArm_BillDropPrevBehindAnotherBracket(t *testing.T) {
	capLockEnv(t)
	t.Cleanup(clearStaleHit)
	const name, pass = "bdprevb", "a carry clear behind a bracket"
	dk := billDropPrevProfile(t, name, pass)
	var cleared bool
	publishBehindAnotherBracket(t, name, pass, dk, func() { cleared = dropBillPrev("s3", name, pass, dk) })
	if !cleared {
		t.Fatal("the carry clear, arriving while another bracket held the lock, did not clear")
	}
	v := requireRecoveryOnHead(t, "plan-carry clear behind another bracket", name, pass)
	idx, _ := openScopeIndex(dk, v.Scopes)
	if v.TelPub != otherBracketMark || billPrevOf(idx) != "" {
		t.Errorf("the head is marked: %v, record %q; want the other bracket's mark and no record",
			v.TelPub == otherBracketMark, short(billPrevOf(idx)))
	}
}

func TestRecoveryRefArm_BillDropRetagBehindAnotherBracket(t *testing.T) {
	capLockEnv(t)
	t.Cleanup(clearStaleHit)
	const name, pass = "bdrtgb", "a re-tag clear behind a bracket"
	old := profileRefV2(name, "the passphrase before")
	dk := billDropRetagProfile(t, name, pass, old)
	var cleared bool
	publishBehindAnotherBracket(t, name, pass, dk, func() {
		cleared = dropBillRetag("s3", name, pass, dk, []string{old})
	})
	if !cleared {
		t.Fatal("the re-tag clear, arriving while another bracket held the lock, did not clear")
	}
	v := requireRecoveryOnHead(t, "re-tag clear behind another bracket", name, pass)
	idx, _ := openScopeIndex(dk, v.Scopes)
	if v.TelPub != otherBracketMark || len(billRetagOf(idx)) != 0 {
		t.Errorf("the head is marked: %v, record %v; want the other bracket's mark and no record",
			v.TelPub == otherBracketMark, shortAll(billRetagOf(idx)))
	}
}

// Control: with no record outstanding a clear writes nothing and reports success.
func billDropNothingOutstanding(t *testing.T, name string, drop func(dk []byte, name, pass string) bool) {
	t.Helper()
	capLockEnv(t)
	t.Cleanup(clearStaleHit)
	const pass = "a clear with nothing to clear"
	_, dk := sessionVaultForTest(t, name, pass)
	_, head, rec := headAndRecovery(t, name, pass)
	if !drop(dk, name, pass) {
		t.Error("a clear with no record returned false")
	}
	_, head2, rec2 := headAndRecovery(t, name, pass)
	if head2 != head || rec2 != rec {
		t.Errorf("a clear with no record moved a pointer (head %s -> %s, recovery %s -> %s)", short(head),
			short(head2), short(rec), short(rec2))
	}
}

func TestRecoveryRefArm_BillDropPrevNothingOutstanding(t *testing.T) {
	billDropNothingOutstanding(t, "bdctlprev", func(dk []byte, n, p string) bool { return dropBillPrev("s3", n, p, dk) })
}

func TestRecoveryRefArm_BillDropRetagNothingOutstanding(t *testing.T) {
	billDropNothingOutstanding(t, "bdctlrtg", func(dk []byte, n, p string) bool {
		return dropBillRetag("s3", n, p, dk, []string{"gone"})
	})
}

// NWP-20270108-11: the three first looks (retryPlanCarry, dropBillPrev, dropBillRetag) read the scope index only
// from a vault that verifies under the key the caller holds. An older index of the same profile still opens under
// that key, so put back into the head it said that no record was waiting: the clears answered "already gone" and
// the retry cleared the plan-moving marker. test-recovery-ref-arm.sh B1-B4 undo the check, whole and per caller.

// billPutHead publishes v at the head and the recovery ref exactly as it stands: it does not sign it.
func billPutHead(t *testing.T, name, pass string, dk []byte, v *vault) {
	t.Helper()
	if capWrite(name, pass, dk, func() {
		vh := postBlob("s3", serializeVault(v))
		putHead("s3", name, pass, vh)
		putRef("s3", v.RecoveryRef, vh)
	}).Refused() {
		t.Fatal("fixture bug: the store refused the edited head")
	}
}

// billAlterIndex puts an index without record into the current head and keeps the signature of the old one.
func billAlterIndex(t *testing.T, name, pass string, dk []byte, record string) {
	t.Helper()
	v, _, _ := headAndRecovery(t, name, pass)
	idx, ok := openScopeIndex(dk, v.Scopes)
	if _, has := idx[record]; !ok || !has {
		t.Fatalf("fixture bug: the signed head carries no %s record", record)
	}
	delete(idx, record)
	v.Scopes = sealScopeIndex(dk, idx)
	billPutHead(t, name, pass, dk, v)
	if v, _, _ = headAndRecovery(t, name, pass); v.Sig == "" || verifyVault(v, dk) {
		t.Fatal("fixture bug: the altered head must carry a signature that does not verify")
	}
}

// billUnsign publishes the current vault with no signature, as a build from before signing left it.
func billUnsign(t *testing.T, name, pass string, dk []byte) {
	t.Helper()
	v, _, _ := headAndRecovery(t, name, pass)
	v.Sig = ""
	billPutHead(t, name, pass, dk, v)
	if v, _, _ = headAndRecovery(t, name, pass); v.Sig != "" {
		t.Fatal("fixture bug: the head is still signed")
	}
}

// billRefusesAltered runs call over an altered head: the store takes no write, both pointers keep their values,
// and stderr holds the one fixed line and not the profile's name.
func billRefusesAltered(t *testing.T, name, pass string, call func()) {
	t.Helper()
	_, head, rec := headAndRecovery(t, name, pass)
	var puts atomic.Int32
	capStorePutHook = func(string, []byte) error { puts.Add(1); return nil }
	log := captureStderr(t, call)
	capStorePutHook = nil
	if n := puts.Load(); n != 0 {
		t.Errorf("the call wrote %d object(s) over a head that does not verify", n)
	}
	if _, head2, rec2 := headAndRecovery(t, name, pass); head2 != head || rec2 != rec {
		t.Errorf("a pointer moved (head %s -> %s, recovery %s -> %s)", short(head), short(head2), short(rec), short(rec2))
	}
	if n := strings.Count(log, "[agent] vault head: verification failed\n"); n != 1 {
		t.Errorf("stderr holds the fixed line %d time(s), want 1", n)
	}
	if strings.Contains(log, name) {
		t.Error("stderr names the profile")
	}
}

// billRetryFixture gives the retry a wallet with a plan, a plan-moving marker beside it and a gateway that answers
// /rebind; everything else reaches the mock store.
func billRetryFixture(t *testing.T) (wpath string, front *retireFailFront) {
	t.Helper()
	front = newRetireFailFront(t, os.Getenv("GATEWAY_URL"))
	t.Setenv("GATEWAY_URL", front.srv.URL)
	wpath = filepath.Join(t.TempDir(), "paid-wallet.json")
	if err := saveWallet(wpath, &Wallet{PaidThrough: 1 << 40, PlanGB: 10}); err != nil {
		t.Fatal(err)
	}
	notePlanMoving(wpath, 1_800_000_000)
	if _, err := os.Stat(planMovingPath(wpath)); err != nil {
		t.Fatalf("fixture bug: no plan-moving marker: %v", err)
	}
	return wpath, front
}

func TestRecoveryRefArm_BillAlteredIndexPrev(t *testing.T) {
	capLockEnv(t)
	t.Cleanup(clearStaleHit)
	const name, pass = "bdaltprev", "a carry clear over an altered index"
	dk := billDropPrevProfile(t, name, pass)
	billAlterIndex(t, name, pass, dk, scopeBillPrevKey)
	billRefusesAltered(t, name, pass, func() {
		if dropBillPrev("s3", name, pass, dk) {
			t.Error("the carry clear says the record is gone, from a vault that does not verify")
		}
	})
}

func TestRecoveryRefArm_BillAlteredIndexRetag(t *testing.T) {
	capLockEnv(t)
	t.Cleanup(clearStaleHit)
	const name, pass = "bdaltrtg", "a re-tag clear over an altered index"
	old := profileRefV2(name, "the passphrase before")
	dk := billDropRetagProfile(t, name, pass, old)
	billAlterIndex(t, name, pass, dk, scopeBillRetagKey)
	billRefusesAltered(t, name, pass, func() {
		if dropBillRetag("s3", name, pass, dk, []string{old}) {
			t.Error("the re-tag clear says the record is gone, from a vault that does not verify")
		}
	})
}

func TestRecoveryRefArm_BillAlteredIndexRetry(t *testing.T) {
	capLockEnv(t)
	t.Cleanup(clearStaleHit)
	const name, pass = "bdaltretry", "a carry retry over an altered index"
	dk := billDropPrevProfile(t, name, pass)
	billAlterIndex(t, name, pass, dk, scopeBillPrevKey)
	wpath, front := billRetryFixture(t)
	billRefusesAltered(t, name, pass, func() { retryPlanCarry("s3", name, pass, dk, wpath) })
	if b, err := os.ReadFile(planMovingPath(wpath)); err != nil || string(b) != "1800000000" {
		t.Errorf("the retry changed the plan-moving marker (%q, %v) from a vault that does not verify", b, err)
	}
	if olds, _ := front.calls(); len(olds) != 0 {
		t.Errorf("the retry sent %d /rebind request(s), want 0", len(olds))
	}
}

// Control: a vault from before signing carries no signature to check, and all three calls settle its record.
func TestRecoveryRefArm_BillUnsignedVault(t *testing.T) {
	const pass = "an unsigned vault with a record"
	t.Run("prev", func(t *testing.T) {
		capLockEnv(t)
		t.Cleanup(clearStaleHit)
		const name = "bdunsprev"
		dk := billDropPrevProfile(t, name, pass)
		billUnsign(t, name, pass, dk)
		if !dropBillPrev("s3", name, pass, dk) {
			t.Fatal("the carry clear did not clear")
		}
		v := requireRecoveryOnHead(t, "plan-carry clear, unsigned", name, pass)
		if idx, ok := openScopeIndex(dk, v.Scopes); !ok || billPrevOf(idx) != "" {
			t.Error("the record is still in the head's index")
		}
	})
	t.Run("retag", func(t *testing.T) {
		capLockEnv(t)
		t.Cleanup(clearStaleHit)
		const name = "bdunsrtg"
		old := profileRefV2(name, "the passphrase before")
		dk := billDropRetagProfile(t, name, pass, old)
		billUnsign(t, name, pass, dk)
		if !dropBillRetag("s3", name, pass, dk, []string{old}) {
			t.Fatal("the re-tag clear did not clear")
		}
		v := requireRecoveryOnHead(t, "re-tag clear, unsigned", name, pass)
		if idx, ok := openScopeIndex(dk, v.Scopes); !ok || len(billRetagOf(idx)) != 0 {
			t.Error("the record is still in the head's index")
		}
	})
	t.Run("retry", func(t *testing.T) {
		capLockEnv(t)
		t.Cleanup(clearStaleHit)
		const name = "bdunsretry"
		dk := billDropPrevProfile(t, name, pass)
		billUnsign(t, name, pass, dk)
		wpath, front := billRetryFixture(t)
		retryPlanCarry("s3", name, pass, dk, wpath)
		if olds, _ := front.calls(); len(olds) != 1 || olds[0] != profileRefV2(name, "the passphrase before") {
			t.Errorf("the retry sent %d /rebind request(s), want 1 for the recorded key", len(olds))
		}
		if _, err := os.Stat(planMovingPath(wpath)); !os.IsNotExist(err) {
			t.Errorf("a settled retry left the plan-moving marker (%v)", err)
		}
		v := requireRecoveryOnHead(t, "carry retry, unsigned", name, pass)
		if idx, ok := openScopeIndex(dk, v.Scopes); !ok || billPrevOf(idx) != "" {
			t.Error("the record is still in the head's index")
		}
	})
	t.Run("no key", func(t *testing.T) {
		capLockEnv(t)
		t.Cleanup(clearStaleHit)
		const name = "bdunsnokey"
		dk := billDropPrevProfile(t, name, pass)
		billUnsign(t, name, pass, dk)
		if v, ok := openVaultHeadVerified("s3", name, pass, dk); !ok || v == nil {
			t.Error("an unsigned vault was refused with the profile's key")
		}
		if v, ok := openVaultHeadVerified("s3", name, pass, nil); ok || v != nil {
			t.Error("a vault was returned as verified with no key")
		}
	})
}
