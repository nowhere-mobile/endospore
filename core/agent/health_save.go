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
	landed     uint64    // NWP-20270103-06: landed saves since the daemon started; it never goes back
	base       uint64    // landed at this session's start (saveHealthReset)
}

// saveHealthRecheck is saveHealthLanded's signal to saveHealthRecheckLoop (NWP-20270103-06). Its one slot joins a
// second landing to a signal that is not read yet: the loop reads the latest counters.
var saveHealthRecheck = make(chan struct{}, 1)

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
	landed         uint64        // saveHealth.landed, read with the counters
	base           uint64        // saveHealth.base, read with the counters
}

// saveHealthReset starts a new session's counters (resetSealSignals: a new sign-in).
func saveHealthReset(now time.Time) {
	saveHealth.Lock()
	defer saveHealth.Unlock()
	saveHealth.failStreak, saveHealth.cycles, saveHealth.settledAt = 0, 0, now.Round(0)
	saveHealth.base = saveHealth.landed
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

// saveHealthLanded is recordSealLanded's OK arm: a periodic, manual or sign-out save landed. NWP-20270103-06: after
// the Unlock it signals saveHealthRecheckLoop with a send that never waits and takes no mutex, so recordSealLanded may
// still hold sealMu.
func saveHealthLanded(now time.Time) {
	saveHealth.Lock()
	saveHealth.failStreak = 0
	saveHealth.cycles = 0
	saveHealth.settledAt = now.Round(0)
	saveHealth.landed++
	saveHealth.Unlock()
	select {
	case saveHealthRecheck <- struct{}{}:
	default:
	}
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
// resume the rule waits a full 2*interval before the quiet clock can fire. NWP-20270103-06: the landed sequence and the
// session's base are read under the same Lock.
func saveHealthRead(now time.Time) (streak, cycles int, settledAt time.Time, landed, base uint64) {
	saveHealth.Lock()
	defer saveHealth.Unlock()
	if saveHealth.settledAt.IsZero() {
		saveHealth.settledAt = now.Round(0)
	}
	return saveHealth.failStreak, saveHealth.cycles, saveHealth.settledAt, saveHealth.landed, saveHealth.base
}

// saveHealthInputs is healthTick's whole read, taken after the probe returns. pendingReapMu is held only for the mode
// and in-flight fields and released before the counters are read: the mutexes never nest.
func saveHealthInputs(dest string, now time.Time) saveHealthIn {
	in := saveHealthIn{local: localOnlySession(dest), interval: time.Duration(syncIntervalGet()) * time.Second}
	pendingReapMu.Lock()
	in.modeDefers = saveModeDeferReason(saveModeValue, saveNetUnmetered, saveNetAt, now) != ""
	in.manualInFlight = sealInFlight && sealRunKind == "manual" && (sealRunAt.IsZero() || now.Sub(sealRunAt) <= sealRunExpiry)
	pendingReapMu.Unlock()
	in.streak, in.cycles, in.settledAt, in.landed, in.base = saveHealthRead(now)
	return in
}

// applySaveFailing is the condition of save-failing. PURE. A Back up now in flight is not a measured check: the result
// is left as it was, checkedAt included, so the next check after it reflects the Fix's outcome. A local-only session
// or a save mode that holds periodic saves is NOT-APPLICABLE. FIRING when the streak is 3 or more, or when the quiet
// time is strictly more than 2*interval AND at least two cycles really ran in it: a check that wakes from a suspend
// before syncLoop's catch-up cycle, or one during a long periodic seal (which blocks syncLoop), must not fire.
// NWP-20270103-06: input read before a landing the result already holds is stale, and changes nothing: a healthTick
// that read its counters before a save landed must not put back the FIRING that healthRecheckSave cleared.
func applySaveFailing(r *healthRuleResult, in saveHealthIn, now time.Time) {
	if in.manualInFlight {
		return
	}
	if in.landed < r.landed {
		return
	}
	r.landed = in.landed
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

// healthRecheckSave is the re-check of save-failing after a landed save (NWP-20270103-06, the backlog row "The
// saves-failing notice stays up after a save lands, until the next health check up to ten minutes later"). It only
// measures again (docs/product-decisions.md, 2026-11-08): no probe, no RO-lane request, healthState.checks and every
// other rule unchanged. It applies only to the stored results of the live session, and only after a landing in this
// session (landed > base), so a landing of an earlier session changes nothing. A Back up now that landed is the
// outcome applySaveFailing's manualInFlight return waits for: manualSaveDone records the landing before
// endManualSealRun clears sealInFlight, so manualInFlight is forced false here. It reports whether the verdict changed.
func healthRecheckSave(dest string) bool {
	if !healthEnabled {
		return false
	}
	name, _, uid := readRoamSession(dest)
	if name == "" || !healthSessionLive(uid) {
		return false
	}
	healthMu.Lock()
	owned := healthState != nil && healthState.uid == uid
	healthMu.Unlock()
	if !owned {
		return false
	}
	now := healthNow()
	in := saveHealthInputs(dest, now) // before healthMu, never under it, as healthTick does
	if in.landed <= in.base {
		return false
	}
	in.manualInFlight = false
	changed, line := false, ""
	healthMu.Lock()
	if healthState != nil && healthState.uid == uid {
		for i, rule := range healthRules {
			if rule.id != healthSaveRuleID {
				continue
			}
			r := &healthState.results[i]
			was := r.verdict
			rule.apply(r, healthInputs{save: in}, now)
			if r.verdict != was {
				changed = true
				line = fmt.Sprintf("[logind] health %s: %s -> %s%s", rule.id, was, r.verdict, healthLogFields(r))
			}
		}
	}
	healthMu.Unlock()
	if changed {
		healthLog(line)
	}
	return changed
}

// saveHealthRecheckLoop is started only through goSafeLoop in loginDaemon: one re-check per signal.
func saveHealthRecheckLoop(dest string) {
	for range saveHealthRecheck {
		healthRecheckSave(dest)
	}
}
