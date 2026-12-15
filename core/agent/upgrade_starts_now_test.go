package main

import (
	"strings"
	"testing"
)

// NWP-20261214-09 (docs/product-decisions.md, 2026-12-14, "a bigger plan starts at once ..."): a purchase bigger than
// the running plan skips the activation hold and the once-per-epoch renewal rule, so it starts at the next save. Ticket
// NW-0e3f356b4351: a 100 GB code redeemed on a live 50 GB plan with about 2 GB free waited at 50 GB for its batch day.

const upNow = int64(1000)

// upWallet is a funded 100 GB x 3 purchase on hold until upNow+3, behind a live 50 GB term the account reported.
func upWallet() *Wallet {
	w := jitterWallet(100, 3, upNow+3)
	w.PaidThrough = upNow + 76
	w.AccountPlanGB = 50
	w.RenewedEpoch = upNow // a renewal already ran this epoch
	return w
}

func TestUpgradeStartsNow_ABiggerPlanSkipsTheHold(t *testing.T) {
	w := upWallet()
	gb, periods, plain, blind := w.planPurchase(upNow, false)
	if gb != 100 || periods != 3 || len(plain)+len(blind) != 300 {
		t.Fatalf("planPurchase = %d x %d with %d signatures, want 100 x 3 with 300: a bigger plan must start at once",
			gb, periods, len(plain)+len(blind))
	}
}

func TestUpgradeStartsNow_IsDueInAnEpochAlreadyRenewed(t *testing.T) {
	if w := upWallet(); !periodicRenewalDue(w, upNow) {
		t.Fatal("a waiting upgrade is not due in an epoch already renewed: it would wait for the next epoch at the old size")
	}
}

// A smaller or equal purchase, or one whose running size the phone has not learned, still waits out its hold and the
// once-per-epoch rule (Q134, h60 #13, "seventeen answers to harvest 59" #9).
func TestUpgradeStartsNow_OthersStillWait(t *testing.T) {
	for _, tc := range []struct {
		name    string
		account int
		gb      int
		through int64
	}{
		{"a smaller plan", 50, 10, upNow + 76},
		{"an equal plan", 50, 50, upNow + 76},
		{"an unknown running size", 0, 100, upNow + 76},
		{"no live term", 50, 100, upNow},
	} {
		w := jitterWallet(tc.gb, 3, upNow+3)
		w.PaidThrough, w.AccountPlanGB, w.RenewedEpoch = tc.through, tc.account, upNow
		if gb, _, plain, blind := w.planPurchase(upNow, false); gb != 0 || len(plain)+len(blind) != 0 {
			t.Errorf("%s: planPurchase bought %d GB during the hold, want nothing", tc.name, gb)
		}
		if w.upgradeWaiting(upNow) {
			t.Errorf("%s: counted as a waiting upgrade", tc.name)
		}
		if tc.through > upNow && periodicRenewalDue(w, upNow) {
			t.Errorf("%s: due twice in one epoch", tc.name)
		}
	}
}

// Once activation spends the signatures, the upgrade is no longer waiting: the bypass cannot re-lease every save.
func TestUpgradeStartsNow_SelfLimiting(t *testing.T) {
	w := upWallet()
	w.Tokens = nil
	if w.upgradeWaiting(upNow) || periodicRenewalDue(w, upNow) {
		t.Fatal("an activated upgrade still reads as waiting: every save would re-lease the whole footprint")
	}
}

// While a purchase waits behind a live term, the screen names the running plan, whose end is the through= beside it.
func TestUpgradeStartsNow_TheScreenNamesTheLivePlanWhileOneWaits(t *testing.T) {
	now := nowEpoch()
	w := jitterWallet(100, 3, now+3)
	w.PaidThrough, w.AccountPlanGB = now+76, 50
	if got := planSizeForDisplay(w); got != 50 {
		t.Fatalf("showed %d GB beside the 50 GB plan's 76 days, want 50 (ticket NW-0e3f356b4351)", got)
	}
	w.PaidThrough = 0 // nothing running: the waiting purchase is what there is to name
	if got := planSizeForDisplay(w); got != 100 {
		t.Fatalf("showed %d GB with no live term, want the waiting 100", got)
	}
}

// The billing line says upgrade=1 only while a bigger purchase waits: the redeem screen waits for its save on that
// key and says the plan is on, so a stacked purchase, or one already started, must never carry it.
func TestUpgradeStartsNow_TheBillingLineSaysSo(t *testing.T) {
	now := nowEpoch()
	for _, tc := range []struct {
		name    string
		gb      int
		spent   bool
		upgrade bool
	}{
		{"a bigger plan waiting", 100, false, true},
		{"a smaller plan waiting", 10, false, false},
		{"a bigger plan already started", 100, true, false},
	} {
		w := jitterWallet(tc.gb, 3, now+3)
		w.PaidThrough, w.AccountPlanGB = now+76, 50
		if tc.spent {
			w.Tokens = nil
		}
		wp := t.TempDir() + "/wallet.json"
		if err := saveWallet(wp, w); err != nil {
			t.Fatal(err)
		}
		line := billingLine(wp)
		if got := strings.Contains(line, " upgrade=1"); got != tc.upgrade {
			t.Errorf("%s: upgrade=1 present = %v, want %v (line %q)", tc.name, got, tc.upgrade, strings.TrimSpace(line))
		}
	}
}
