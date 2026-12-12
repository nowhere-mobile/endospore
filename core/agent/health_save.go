package main

import (
	"fmt"
	"strings"
	"sync"
	"time"
)

// NWP-20261227-09, the agent half of the backlog row "The phone does not tell its user when its saves keep failing".
// The decision is docs/product-decisions.md, 2026-11-08, "no LLM in the OS; known faults are found by fixed, reviewable
// health-check rules, and the user decides what is done about one". Rule save-failing (report key health_save_failing)
// fires when the last 3 periodic saves failed or were refused, or when no save has completed for more than twice the
// session's save interval. Its Fix is the chooser's Back up now: a BACKUP the daemon accepts while the rule fires
// records the Fix (saveHealthFixIfFiring). The notice is HRSAVEb's (the chooser); a chooser without it ignores this
// rule's GET-HEALTH line.
//
// INPUTS. Only the daemon's own save state, plus the RAM counters below: never a new store call. The counters are
// written by syncLoop, recordSealLanded, resetSealSignals and handleBackup (main.go), one call each.
//
// WHAT IS NOT A FAILED SAVE. A cycle that the change test skips as unchanged, and a cycle that a by-design hold defers
// (saveHealthSettlingDefers), restart the no-save clock: an idle session saves only every 60 minutes (the change
// floor) on a 15-minute interval, and must not fire. A seal in flight, a waiting user op and a delete or rotation in
// flight do not restart it: each one ends, and the next cycle measures again.

// healthSaveRuleID is the rule's id in healthRules, GET-HEALTH and the Fix record.
const healthSaveRuleID = "save-failing"

// healthSaveFailStreak is how many periodic saves in a row must fail or be refused before the rule fires.
const healthSaveFailStreak = 3

// saveHealth is RAM only. Its mutex is a leaf: no helper below takes another mutex while it holds this one, so a
// writer may call a helper while it holds any other mutex (recordSealLanded holds sealMu). settledAt is a WALL time
// (Round(0)): zero means "not known", and healthTick seeds it.
var saveHealth struct {
	sync.Mutex
	failStreak int       // periodic saves in a row that failed or were refused
	cycles     int       // periodic cycles that ran since settledAt without a landed or settled save
	settledAt  time.Time // the last landed save, settled cycle or session start
}

// saveHealthSettlingDefers are the syncLoop deferrals that are holds by design, not a failed save: each one restarts
// the no-save clock. seal-in-flight, user-op-waiting, delete-in-flight and rotate-in-flight are not here.
var saveHealthSettlingDefers = map[string]bool{
	"login":       true,
	"materialise": true,
	"auto-sweep":  true,
	saveHoldOff:   true,
	saveHoldWifi:  true,
}

// saveHealthIn is one check's input to applySaveFailing.
type saveHealthIn struct {
	local          bool          // the session is local-only: it is never sealed to the store
	modeDefers     bool          // the save mode does not let a periodic save run now
	manualInFlight bool          // a Back up now runs: this check is not a measured one
	streak         int           // saveHealth.failStreak
	cycles         int           // saveHealth.cycles
	settledAt      time.Time     // saveHealth.settledAt, seeded when zero
	interval       time.Duration // the session's save interval (syncIntervalGet)
}

// saveHealthReset starts a new session's counters (resetSealSignals: a new sign-in).
func saveHealthReset(now time.Time) {
	saveHealth.Lock()
	defer saveHealth.Unlock()
	saveHealth.failStreak, saveHealth.cycles, saveHealth.settledAt = 0, 0, now.Round(0)
}

// saveHealthIdle is syncLoop's cycle with no session: the clock is not known until the next session's first check.
func saveHealthIdle() {
	saveHealth.Lock()
	defer saveHealth.Unlock()
	saveHealth.cycles, saveHealth.settledAt = 0, time.Time{}
}

// saveHealthCycle counts one periodic cycle of a session that is sealed to the store.
func saveHealthCycle() {
	saveHealth.Lock()
	defer saveHealth.Unlock()
	saveHealth.cycles++
}

// saveHealthLanded is recordSealLanded's OK arm: a periodic, manual or sign-out save landed.
func saveHealthLanded(now time.Time) {
	saveHealth.Lock()
	defer saveHealth.Unlock()
	saveHealth.failStreak = 0
	saveHealth.cycles = 0
	saveHealth.settledAt = now.Round(0)
}

// saveHealthSettled is a cycle that saved nothing by design: the change test found no change, or a hold deferred it.
func saveHealthSettled(now time.Time) {
	saveHealth.Lock()
	defer saveHealth.Unlock()
	saveHealth.cycles, saveHealth.settledAt = 0, now.Round(0)
}

// saveHealthDeferred is syncLoop's deferral: it settles only for a reason in saveHealthSettlingDefers.
func saveHealthDeferred(reason string, now time.Time) {
	if saveHealthSettlingDefers[reason] {
		saveHealthSettled(now)
	}
}

// saveHealthPeriodicVerdict counts a periodic save's verdict. A landed OK is counted by saveHealthLanded (from
// recordSealLanded); the three SKIP verbs ran no whole seal; every other verdict (ERR-NOCREDIT, ERR-REFUSED, a
// failure) is one more in the streak.
func saveHealthPeriodicVerdict(out string) {
	switch v := sealVerb(out); {
	case strings.HasPrefix(v, "OK"), v == "SKIP-REAPING", v == "SKIP-STOPPED", v == "SKIP-SUPERSEDED":
		return
	}
	saveHealth.Lock()
	defer saveHealth.Unlock()
	saveHealth.failStreak++
}

// saveHealthRead is healthTick's read of the counters. A zero settledAt is seeded to now: after a daemon restart or a
// resume the rule waits a full 2*interval before the quiet clock can fire.
func saveHealthRead(now time.Time) (streak, cycles int, settledAt time.Time) {
	saveHealth.Lock()
	defer saveHealth.Unlock()
	if saveHealth.settledAt.IsZero() {
		saveHealth.settledAt = now.Round(0)
	}
	return saveHealth.failStreak, saveHealth.cycles, saveHealth.settledAt
}

// saveHealthInputs is healthTick's whole read, taken after the probe returns. pendingReapMu is held only for the mode
// and in-flight fields and released before the counters are read: the mutexes never nest.
func saveHealthInputs(dest string, now time.Time) saveHealthIn {
	in := saveHealthIn{local: localOnlySession(dest), interval: time.Duration(syncIntervalGet()) * time.Second}
	pendingReapMu.Lock()
	in.modeDefers = saveModeDeferReason(saveModeValue, saveNetUnmetered, saveNetAt, now) != ""
	in.manualInFlight = sealInFlight && sealRunKind == "manual" && (sealRunAt.IsZero() || now.Sub(sealRunAt) <= sealRunExpiry)
	pendingReapMu.Unlock()
	in.streak, in.cycles, in.settledAt = saveHealthRead(now)
	return in
}

// applySaveFailing is the condition of save-failing. PURE. A Back up now in flight is not a measured check: the result
// is left as it was, checkedAt included, so the next check after it reflects the Fix's outcome. A local-only session
// or a save mode that holds periodic saves is NOT-APPLICABLE. FIRING when the streak is 3 or more, or when the quiet
// time is strictly more than 2*interval AND at least two cycles really ran in it: a check that wakes from a suspend
// before syncLoop's catch-up cycle, or one during a long periodic seal (which blocks syncLoop), must not fire.
func applySaveFailing(r *healthRuleResult, in saveHealthIn, now time.Time) {
	if in.manualInFlight {
		return
	}
	r.checkedAt = now
	quiet := now.Sub(in.settledAt)
	r.detail = fmt.Sprintf("streak=%d quiet_s=%d interval_s=%d", in.streak, healthClampS(quiet), healthClampS(in.interval))
	switch {
	case in.local || in.modeDefers:
		r.verdict = healthNotApplicable
	case in.streak >= healthSaveFailStreak:
		r.verdict = healthFiring
	case quiet > 2*in.interval && in.cycles >= 2:
		r.verdict = healthFiring
	default:
		r.verdict = healthClear
	}
}

// saveHealthFixIfFiring is handleBackup's record of the Fix: Back up now, accepted or joined to a running save. It
// records only while the stored save-failing verdict for uid is FIRING, so a Back up now from before the bad run never
// opens the first notice at its second stage. healthMu is released before healthFixRecord: the mutexes never nest.
func saveHealthFixIfFiring(uid string) bool {
	firing := false
	healthMu.Lock()
	if healthState != nil && healthSessionLive(uid) && healthState.uid == uid {
		for i, rule := range healthRules {
			if rule.id == healthSaveRuleID && i < len(healthState.results) && healthState.results[i].verdict == healthFiring {
				firing = true
			}
		}
	}
	healthMu.Unlock()
	if !firing {
		return false
	}
	healthFixRecord(uid, healthSaveRuleID, healthFixNow())
	return true
}
