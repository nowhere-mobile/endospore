package main

import (
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// NWP-20261227-09: rule save-failing (health_save.go). The seams are package vars, so none of these tests may run in
// parallel. Each test that marks a session has its own profile name and uid.

// saveHealthFixture clears the save counters and the save-mode and in-flight fields the check reads, and points the
// save interval at its default (900 s); all of them are restored when the test ends.
func saveHealthFixture(t *testing.T) {
	t.Helper()
	saveHealth.Lock()
	ps, pc, pa := saveHealth.failStreak, saveHealth.cycles, saveHealth.settledAt
	pl, pb := saveHealth.landed, saveHealth.base
	saveHealth.failStreak, saveHealth.cycles, saveHealth.settledAt = 0, 0, time.Time{}
	saveHealth.Unlock()
	shDrain()
	pendingReapMu.Lock()
	pm, pu, pn := saveModeValue, saveNetUnmetered, saveNetAt
	pf, pk, pr := sealInFlight, sealRunKind, sealRunAt
	saveModeValue, saveNetUnmetered, saveNetAt = "", false, time.Time{}
	sealInFlight, sealRunKind, sealRunAt = false, "", time.Time{}
	pendingReapMu.Unlock()
	prevPath := syncIntervalPath
	syncIntervalPath = filepath.Join(t.TempDir(), "sync-interval")
	t.Setenv("NOWHERE_SYNC_INTERVAL", "")
	t.Cleanup(func() {
		saveHealth.Lock()
		saveHealth.failStreak, saveHealth.cycles, saveHealth.settledAt = ps, pc, pa
		saveHealth.landed, saveHealth.base = pl, pb
		saveHealth.Unlock()
		shDrain()
		pendingReapMu.Lock()
		saveModeValue, saveNetUnmetered, saveNetAt = pm, pu, pn
		sealInFlight, sealRunKind, sealRunAt = pf, pk, pr
		pendingReapMu.Unlock()
		syncIntervalPath = prevPath
	})
}

// shDrain empties saveHealthRecheck: another test's landed save may have left its signal there.
func shDrain() {
	for {
		select {
		case <-saveHealthRecheck:
		default:
			return
		}
	}
}

func shSet(streak, cycles int, settledAt time.Time) {
	saveHealth.Lock()
	saveHealth.failStreak, saveHealth.cycles, saveHealth.settledAt = streak, cycles, settledAt
	saveHealth.Unlock()
}

func shGet() (int, int, time.Time) {
	saveHealth.Lock()
	defer saveHealth.Unlock()
	return saveHealth.failStreak, saveHealth.cycles, saveHealth.settledAt
}

const shInterval = 900 * time.Second

// shIn is a measured input with the default interval, settled at ppfT0.
func shIn(streak, cycles int) saveHealthIn {
	return saveHealthIn{streak: streak, cycles: cycles, settledAt: ppfT0, interval: shInterval}
}

func shApply(in saveHealthIn, now time.Time) *healthRuleResult {
	r := ppfFresh()
	applySaveFailing(r, in, now)
	return r
}

func TestHealthSaveStreak(t *testing.T) {
	if r := shApply(shIn(2, 0), ppfT0); r.verdict != healthClear {
		t.Errorf("streak 2: %s, want CLEAR", r.verdict)
	}
	if r := shApply(shIn(3, 0), ppfT0); r.verdict != healthFiring {
		t.Errorf("streak 3: %s, want FIRING", r.verdict)
	}
}

func TestHealthSaveQuietBoundary(t *testing.T) {
	if r := shApply(shIn(0, 2), ppfT0.Add(2*shInterval)); r.verdict != healthClear {
		t.Errorf("quiet exactly 2*interval: %s, want CLEAR", r.verdict)
	}
	if r := shApply(shIn(0, 2), ppfT0.Add(2*shInterval+time.Second)); r.verdict != healthFiring {
		t.Errorf("quiet 2*interval + 1 s with 2 cycles: %s, want FIRING", r.verdict)
	}
	if r := shApply(shIn(0, 1), ppfT0.Add(3*shInterval)); r.verdict != healthClear {
		t.Errorf("quiet 3*interval with 1 cycle: %s, want CLEAR (a check that wakes before the catch-up cycle)", r.verdict)
	}
	r := shApply(shIn(1, 2), ppfT0.Add(2*shInterval+time.Second))
	if r.detail != "streak=1 quiet_s=1801 interval_s=900" || !r.checkedAt.Equal(ppfT0.Add(2*shInterval+time.Second)) {
		t.Errorf("detail %q checkedAt %v", r.detail, r.checkedAt)
	}
	if got := healthStatusValue(r, r.checkedAt); got != "FIRING age=0 streak=1 quiet_s=1801 interval_s=900" {
		t.Errorf("healthStatusValue = %q", got)
	}
}

func TestHealthSaveManualInFlightKeepsResult(t *testing.T) {
	r := shApply(shIn(3, 0), ppfT0)
	before := *r
	in := shIn(0, 0)
	in.manualInFlight = true
	applySaveFailing(r, in, ppfT0.Add(5*time.Minute))
	if *r != before {
		t.Fatalf("a check during a Back up now changed the result:\n got %+v\nwant %+v", *r, before)
	}
}

func TestHealthSaveNotApplicable(t *testing.T) {
	for name, in := range map[string]saveHealthIn{
		"local-only":  {local: true, streak: 3, cycles: 2, settledAt: ppfT0, interval: shInterval},
		"mode defers": {modeDefers: true, streak: 3, cycles: 2, settledAt: ppfT0, interval: shInterval},
	} {
		if r := shApply(in, ppfT0.Add(time.Hour)); r.verdict != healthNotApplicable {
			t.Errorf("%s: %s, want NOT-APPLICABLE", name, r.verdict)
		}
	}
}

// shTick runs one real healthTick for a fresh session and returns the save-failing result.
func shTick(t *testing.T, name, uid string, local bool) healthRuleResult {
	t.Helper()
	dest := t.TempDir()
	healthSession(t, dest, name, uid)
	if local {
		if err := os.WriteFile(filepath.Join(dest, ".localsession"), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	healthTick(dest)
	return healthState.results[1]
}

func TestHealthSaveTickSeedsZeroSettledAt(t *testing.T) {
	clock, _, _ := healthFixture(t)
	shSet(0, 5, time.Time{})
	r := shTick(t, "hstest01", "71", false)
	if r.verdict != healthClear {
		t.Fatalf("a zero settledAt: %s (%s), want CLEAR: a restart or a resume waits a full 2*interval", r.verdict, r.detail)
	}
	if _, _, at := shGet(); !at.Equal(*clock) {
		t.Fatalf("settledAt %v, want it seeded to the check's clock %v", at, *clock)
	}
}

func TestHealthSaveTickModeNotApplicable(t *testing.T) {
	clock, _, _ := healthFixture(t)
	for i, c := range []struct {
		name, mode string
		unmetered  bool
	}{{"mode off", saveModeOff, true}, {"wifi on a metered network", saveModeWifi, false}} {
		pendingReapMu.Lock()
		saveModeValue, saveNetUnmetered, saveNetAt = c.mode, c.unmetered, *clock
		pendingReapMu.Unlock()
		shSet(3, 2, *clock)
		if r := shTick(t, "hstest0"+string(rune('2'+i)), "7"+string(rune('2'+i)), false); r.verdict != healthNotApplicable {
			t.Errorf("%s: %s, want NOT-APPLICABLE", c.name, r.verdict)
		}
	}
	pendingReapMu.Lock()
	saveModeValue, saveNetUnmetered, saveNetAt = saveModeWifi, true, *clock
	pendingReapMu.Unlock()
	shSet(3, 2, *clock)
	if r := shTick(t, "hstest04", "74", false); r.verdict != healthFiring {
		t.Errorf("wifi on an unmetered network with streak 3: %s, want FIRING", r.verdict)
	}
}

func TestHealthSaveTickLocalOnlyNotApplicable(t *testing.T) {
	clock, _, _ := healthFixture(t)
	shSet(3, 2, *clock)
	if r := shTick(t, "hstest05", "75", true); r.verdict != healthNotApplicable {
		t.Errorf("a local-only session: %s, want NOT-APPLICABLE", r.verdict)
	}
}

func TestHealthSaveTickManualInFlight(t *testing.T) {
	clock, _, _ := healthFixture(t)
	pendingReapMu.Lock()
	sealInFlight, sealRunKind, sealRunAt = true, "manual", *clock
	pendingReapMu.Unlock()
	shSet(3, 2, *clock)
	if r := shTick(t, "hstest06", "76", false); r.verdict != healthUnmeasured || !r.checkedAt.IsZero() {
		t.Errorf("a check during a Back up now: %+v, want UNMEASURED and no checkedAt", r)
	}
	pendingReapMu.Lock()
	sealRunAt = clock.Add(-sealRunExpiry - time.Second)
	pendingReapMu.Unlock()
	if r := shTick(t, "hstest07", "77", false); r.verdict != healthFiring {
		t.Errorf("a manual announce past sealRunExpiry: %s, want a measured FIRING", r.verdict)
	}
}

func TestHealthSaveLandedResets(t *testing.T) {
	saveHealthFixture(t)
	shSet(4, 3, ppfT0)
	at := ppfT0.Add(time.Hour)
	saveHealthLanded(at)
	if s, c, a := shGet(); s != 0 || c != 0 || !a.Equal(at) {
		t.Fatalf("after a landed save: streak %d cycles %d settledAt %v, want 0 0 %v", s, c, a, at)
	}
	shSet(4, 3, ppfT0)
	saveHealthReset(at)
	if s, c, a := shGet(); s != 0 || c != 0 || !a.Equal(at) {
		t.Fatalf("after a new session: streak %d cycles %d settledAt %v", s, c, a)
	}
	saveHealthIdle()
	if _, c, a := shGet(); c != 0 || !a.IsZero() {
		t.Fatalf("no session: cycles %d settledAt %v, want 0 and zero", c, a)
	}
	saveHealthCycle()
	saveHealthCycle()
	if _, c, _ := shGet(); c != 2 {
		t.Fatalf("two cycles counted %d", c)
	}
}

func TestHealthSavePeriodicVerdicts(t *testing.T) {
	saveHealthFixture(t)
	for _, out := range []string{"SKIP-SUPERSEDED", "SKIP-STOPPED", "SKIP-REAPING", "OK", "OK PARTIAL:sys=pending-placement"} {
		shSet(1, 0, ppfT0)
		saveHealthPeriodicVerdict(out)
		if s, _, _ := shGet(); s != 1 {
			t.Errorf("%q: streak %d, want it left at 1", out, s)
		}
	}
	for _, out := range []string{"ERR-NOCREDIT", "ERR-REFUSED", "ERR-REFUSED PARTIAL:apps=guard", "ERR-TIMEOUT", "ERR-WORKER-BUSY", ""} {
		shSet(1, 0, ppfT0)
		saveHealthPeriodicVerdict(out)
		if s, _, _ := shGet(); s != 2 {
			t.Errorf("%q: streak %d, want 2", out, s)
		}
	}
}

func TestHealthSaveDeferralsThatSettle(t *testing.T) {
	saveHealthFixture(t)
	at := ppfT0.Add(time.Hour)
	for _, reason := range []string{"login", "materialise", "auto-sweep", saveHoldOff, saveHoldWifi} {
		shSet(1, 3, ppfT0)
		saveHealthDeferred(reason, at)
		if s, c, a := shGet(); s != 1 || c != 0 || !a.Equal(at) {
			t.Errorf("%s: streak %d cycles %d settledAt %v, want 1 0 %v", reason, s, c, a, at)
		}
	}
	for _, reason := range []string{"seal-in-flight", "user-op-waiting", "delete-in-flight", "rotate-in-flight"} {
		shSet(1, 3, ppfT0)
		saveHealthDeferred(reason, at)
		if s, c, a := shGet(); s != 1 || c != 3 || !a.Equal(ppfT0) {
			t.Errorf("%s settled the clock: streak %d cycles %d settledAt %v", reason, s, c, a)
		}
	}
	shSet(1, 3, ppfT0)
	saveHealthSettled(at)
	if _, c, a := shGet(); c != 0 || !a.Equal(at) {
		t.Errorf("an unchanged cycle: cycles %d settledAt %v", c, a)
	}
}

func TestHealthSaveGetHealthListsBothRules(t *testing.T) {
	clock, _, _ := healthFixture(t)
	dest := dsSetup(t, "hstest08", "78", 10123)
	healthState = newHealthResults("78")
	healthState.results[1].verdict, healthState.results[1].checkedAt = healthFiring, clock.Add(-7*time.Second)
	if got := healthVerb(t, dest); got != "play-push-frozen UNMEASURED -1\nsave-failing FIRING 7\n" {
		t.Fatalf("GET-HEALTH = %q", got)
	}
}

// shFiring stores a FIRING save-failing result for uid.
func shFiring(clock time.Time, uid, verdict string) {
	healthState = newHealthResults(uid)
	healthState.results[1] = healthRuleResult{verdict: verdict, checkedAt: clock.Add(-30 * time.Second),
		detail: "streak=3 quiet_s=0 interval_s=900"}
}

// shFixClock makes healthFixNow read the checks' clock.
func shFixClock(t *testing.T, clock *time.Time) {
	t.Helper()
	prev := healthFixNow
	t.Cleanup(func() { healthFixNow = prev })
	healthFixNow = func() time.Time { return *clock }
}

// shJoinBackup sends BACKUP while a periodic save runs, so the tap joins it (the BUSY join arm); no worker runs.
func shJoinBackup(t *testing.T, dest string) string {
	t.Helper()
	pendingReapMu.Lock()
	prevLogin := loginSettleUntil
	loginSettleUntil = time.Time{}
	sealInFlight, sealRunKind, sealRunAt = false, "periodic", time.Now()
	pendingReapMu.Unlock()
	t.Cleanup(func() {
		pendingReapMu.Lock()
		loginSettleUntil = prevLogin
		pendingReapMu.Unlock()
	})
	return ropReply(t, func(c net.Conn) { handleBackup(c, dest) })
}

func TestHealthSaveReportFixNoneThenFixAge(t *testing.T) {
	clock, _, _ := healthFixture(t)
	shFixClock(t, clock)
	dest := dsSetup(t, "hstest09", "79", 10123)
	shFiring(*clock, "79", healthFiring)
	st := map[string]string{}
	mergeHealth(st, "79", false)
	if got := st["health_save_failing"]; got != "FIRING age=30 streak=3 quiet_s=0 interval_s=900 fix=none" {
		t.Fatalf("health_save_failing = %q", got)
	}
	if got := shJoinBackup(t, dest); got != "BUSY seal-run:periodic" {
		t.Fatalf("BACKUP during a periodic save answered %q", got)
	}
	*clock = clock.Add(40 * time.Second)
	st = map[string]string{}
	mergeHealth(st, "79", false)
	if got := st["health_save_failing"]; got != "FIRING age=70 streak=3 quiet_s=0 interval_s=900 fix_age=40" {
		t.Fatalf("after a BACKUP joined while FIRING: health_save_failing = %q", got)
	}
	if got := dsVerb(t, dest, "GET-HEALTH-FIX", healthSaveRuleID); got != "40\n" {
		t.Fatalf("GET-HEALTH-FIX save-failing = %q, want 40", got)
	}
}

func TestHealthSaveAcceptedBackupIsTheFix(t *testing.T) {
	clock, _, _ := healthFixture(t)
	shFixClock(t, clock)
	ropReapReset(t)
	dest := dsSetup(t, "hstest10", "80", 10123)
	shFiring(*clock, "80", healthFiring)
	pendingReapMu.Lock()
	prevLogin := loginSettleUntil
	loginSettleUntil = time.Time{}
	pendingReapMu.Unlock()
	t.Cleanup(func() {
		pendingReapMu.Lock()
		loginSettleUntil = prevLogin
		pendingReapMu.Unlock()
	})
	stop := ropWorker(t, dest)
	got := ropReply(t, func(c net.Conn) { handleBackup(c, dest) })
	for i := 0; i < 300; i++ { // let the manual seal goroutine finish before the globals are restored
		pendingReapMu.Lock()
		f := sealInFlight
		pendingReapMu.Unlock()
		if !f {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	stop()
	if !strings.HasPrefix(got, "OK") {
		t.Fatalf("BACKUP answered %q, want OK", got)
	}
	if at, ok := healthFixLast("80", healthSaveRuleID); !ok || !at.Equal(*clock) {
		t.Fatalf("an accepted BACKUP while FIRING recorded %v %v, want the Fix at %v", at, ok, *clock)
	}
}

func TestHealthSaveBackupWhileClearRecordsNothing(t *testing.T) {
	clock, _, _ := healthFixture(t)
	shFixClock(t, clock)
	dest := dsSetup(t, "hstest11", "81", 10123)
	for _, v := range []string{healthClear, healthNotApplicable, healthUnmeasured} {
		shFiring(*clock, "81", v)
		shJoinBackup(t, dest)
		if _, ok := healthFixLast("81", healthSaveRuleID); ok {
			t.Fatalf("a BACKUP while %s recorded the Fix", v)
		}
	}
	shFiring(*clock, "82", healthFiring) // another uid's results
	shJoinBackup(t, dest)
	if _, ok := healthFixLast("81", healthSaveRuleID); ok {
		t.Fatal("a BACKUP recorded the Fix from another uid's FIRING result")
	}
}

func TestHealthSaveHealthFixIsUnknown(t *testing.T) {
	dest, runs, _ := hfSetup(t, "hstest12", "83", 83*100000+10123, "OK")
	if got := dsVerb(t, dest, "HEALTH-FIX", healthSaveRuleID); got != "ERR-UNKNOWN-RULE\n" {
		t.Fatalf("HEALTH-FIX save-failing answered %q, want ERR-UNKNOWN-RULE: no roamd op runs a save", got)
	}
	if len(*runs) != 0 {
		t.Fatalf("HEALTH-FIX save-failing ran the worker: %+v", *runs)
	}
	if !healthRuleHasFix(healthSaveRuleID) || !healthRuleHasFix("play-push-frozen") || healthRuleHasFix("no-such-rule") {
		t.Fatal("healthRuleHasFix: want save-failing and play-push-frozen only")
	}
}

// shFunc returns main.go's top-level function name.
func shFunc(t *testing.T, f *ast.File, name string) *ast.FuncDecl {
	t.Helper()
	for _, d := range f.Decls {
		if fd, ok := d.(*ast.FuncDecl); ok && fd.Recv == nil && fd.Name.Name == name {
			return fd
		}
	}
	t.Fatalf("main.go has no func %s", name)
	return nil
}

// shCalls counts the calls of fn inside n.
func shCalls(n ast.Node, fn string) int {
	c := 0
	ast.Inspect(n, func(x ast.Node) bool {
		if ce, ok := x.(*ast.CallExpr); ok {
			if id, ok := ce.Fun.(*ast.Ident); ok && id.Name == fn {
				c++
			}
		}
		return true
	})
	return c
}

// shIf returns every if statement inside n whose condition prints as cond.
func shIf(n ast.Node, cond string) []*ast.IfStmt {
	var out []*ast.IfStmt
	ast.Inspect(n, func(x ast.Node) bool {
		if is, ok := x.(*ast.IfStmt); ok && types.ExprString(is.Cond) == cond {
			out = append(out, is)
		}
		return true
	})
	return out
}

// shStmtCall is the name of the function a statement calls, "" when it is not a bare call.
func shStmtCall(s ast.Stmt) string {
	if es, ok := s.(*ast.ExprStmt); ok {
		if ce, ok := es.X.(*ast.CallExpr); ok {
			if id, ok := ce.Fun.(*ast.Ident); ok {
				return id.Name
			}
		}
	}
	return ""
}

// TestHealthSaveWiredInMain reads main.go: each writer calls its helper in the arm the rule depends on.
func TestHealthSaveWiredInMain(t *testing.T) {
	f, err := parser.ParseFile(token.NewFileSet(), "main.go", nil, 0)
	if err != nil {
		t.Fatal(err)
	}
	sl := shFunc(t, f, "syncLoop")
	for _, c := range []struct{ cond, fn, why string }{
		{`name == "" || uid == ""`, "saveHealthIdle", "the no-session cycle clears the clock"},
		{`reason == saveHoldOff || reason == saveHoldWifi`, "saveHealthDeferred", "the save-mode hold settles"},
		{`reason != ""`, "saveHealthDeferred", "a deferral by design settles"},
		{`!due`, "saveHealthSettled", "the no-change skip settles"},
	} {
		ifs := shIf(sl, c.cond)
		if len(ifs) != 1 || shCalls(ifs[0].Body, c.fn) != 1 {
			t.Errorf("syncLoop: `if %s` must call %s once (%s)", c.cond, c.fn, c.why)
		}
	}
	var loop *ast.ForStmt
	ast.Inspect(sl.Body, func(x ast.Node) bool {
		if fs, ok := x.(*ast.ForStmt); ok && loop == nil {
			loop = fs
		}
		return true
	})
	if loop == nil {
		t.Fatal("syncLoop has no for loop")
	}
	next := map[string]string{}
	for i, s := range loop.Body.List[:len(loop.Body.List)-1] {
		if is, ok := s.(*ast.IfStmt); ok && types.ExprString(is.Cond) == "localOnlySession(dest)" {
			next["localOnlySession"] = shStmtCall(loop.Body.List[i+1])
		}
		if shStmtCall(s) == "noteSealLanded" {
			next["noteSealLanded"] = shStmtCall(loop.Body.List[i+1])
		}
	}
	if next["localOnlySession"] != "saveHealthCycle" {
		t.Errorf("syncLoop: the statement after the local-only check is %q, want saveHealthCycle", next["localOnlySession"])
	}
	// The statement after recordSeal stays noteSealLanded (TestSealDeltaBaselineEachSealPathPassesItsOwnStamp).
	if next["noteSealLanded"] != "saveHealthPeriodicVerdict" {
		t.Errorf("syncLoop: the statement after noteSealLanded is %q, want saveHealthPeriodicVerdict", next["noteSealLanded"])
	}
	if n := shCalls(sl, "saveHealthCycle") + shCalls(sl, "saveHealthPeriodicVerdict"); n != 2 {
		t.Errorf("syncLoop calls saveHealthCycle and saveHealthPeriodicVerdict %d times, want once each", n)
	}

	okArm := 0
	ast.Inspect(shFunc(t, f, "recordSealLanded"), func(x ast.Node) bool {
		if cc, ok := x.(*ast.CaseClause); ok && len(cc.List) == 1 && types.ExprString(cc.List[0]) == `strings.HasPrefix(v, "OK")` {
			for _, s := range cc.Body {
				okArm += shCalls(s, "saveHealthLanded")
			}
		}
		return true
	})
	if okArm != 1 {
		t.Errorf("recordSealLanded's OK arm calls saveHealthLanded %d times, want 1", okArm)
	}
	if n := shCalls(shFunc(t, f, "resetSealSignals"), "saveHealthReset"); n != 1 {
		t.Errorf("resetSealSignals calls saveHealthReset %d times, want 1", n)
	}

	hb := shFunc(t, f, "handleBackup")
	join := shIf(hb, "joinsRunningSave(why)")
	if len(join) != 1 || shCalls(join[0].Body, "saveHealthFixIfFiring") != 1 {
		t.Error("handleBackup: the BUSY join arm must call saveHealthFixIfFiring once")
	}
	accept := 0
	for _, s := range hb.Body.List {
		if shStmtCall(s) == "saveHealthFixIfFiring" {
			accept++
		}
	}
	if accept != 1 {
		t.Errorf("handleBackup's accept arm calls saveHealthFixIfFiring %d times, want 1", accept)
	}
}

// NWP-20270103-06: a landed save measures save-failing again at once (healthRecheckSave), so GET-HEALTH answers CLEAR
// and the chooser withdraws the notice on its next slow tick, not at the next healthTick.

// shRecheckSetup marks a session for uid with a stored FIRING save-failing result after checks checks, a streak of 3,
// and a probe that fails the test if anything calls it.
func shRecheckSetup(t *testing.T, name, uid string, checks int) (clock *time.Time, dest string, logged *[]string) {
	t.Helper()
	clock, _, logged = healthFixture(t)
	healthProbeWorker = func(dest, name, uid string) string {
		t.Errorf("the re-check sent a probe for uid %s", uid)
		return "ERR-TIMEOUT"
	}
	dest = dsSetup(t, name, uid, 10123)
	saveHealthReset(*clock)
	shFiring(*clock, uid, healthFiring)
	healthState.checks = checks
	shSet(3, 2, clock.Add(-time.Hour))
	return clock, dest, logged
}

// shLines counts the logged lines equal to want.
func shLines(logged []string, want string) int {
	n := 0
	for _, l := range logged {
		if l == want {
			n++
		}
	}
	return n
}

const shClearLine = "[logind] health save-failing: FIRING -> CLEAR (streak=0 quiet_s=0 interval_s=900)"

func TestHealthSaveLandedRecheckClears(t *testing.T) {
	clock, dest, logged := shRecheckSetup(t, "hstest13", "84", 4)
	playBefore := healthState.results[0]
	saveHealthLanded(*clock)
	if !healthRecheckSave(dest) {
		t.Fatal("healthRecheckSave after a landed save reported no change")
	}
	r := healthState.results[1]
	if r.verdict != healthClear || !r.checkedAt.Equal(*clock) {
		t.Fatalf("after a landed save: %s checkedAt %v, want CLEAR at %v", r.verdict, r.checkedAt, *clock)
	}
	if healthState.checks != 4 {
		t.Errorf("health_checks %d, want 4: a re-check is not a health check", healthState.checks)
	}
	if healthState.results[0] != playBefore {
		t.Errorf("play-push-frozen changed: %+v, want %+v", healthState.results[0], playBefore)
	}
	if got := healthVerb(t, dest); got != "play-push-frozen UNMEASURED -1\nsave-failing CLEAR 0\n" {
		t.Errorf("GET-HEALTH = %q", got)
	}
	if healthRecheckSave(dest) {
		t.Error("a second re-check with no change reported a change")
	}
	if n := shLines(*logged, shClearLine); n != 1 || len(*logged) != 1 {
		t.Errorf("logged %q, want %q once", *logged, shClearLine)
	}
}

func TestHealthSaveLandedRecheckDuringBackupNow(t *testing.T) {
	clock, dest, _ := shRecheckSetup(t, "hstest14", "85", 1)
	pendingReapMu.Lock()
	sealInFlight, sealRunKind, sealRunAt = true, "manual", *clock
	pendingReapMu.Unlock()
	saveHealthLanded(*clock) // manualSaveDone: recordSealLanded runs before endManualSealRun
	healthRecheckSave(dest)
	if r := healthState.results[1]; r.verdict != healthClear {
		t.Fatalf("a landed Back up now still in flight: %s, want CLEAR", r.verdict)
	}
}

func TestHealthSaveLandedSignalNeverBlocks(t *testing.T) {
	saveHealthFixture(t)
	done := make(chan struct{})
	go func() {
		saveHealthLanded(ppfT0)
		saveHealthLanded(ppfT0)
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("saveHealthLanded blocked with nobody reading the signal")
	}
	if n := len(saveHealthRecheck); n != 1 {
		t.Fatalf("%d signals pending after two landings, want 1", n)
	}
}

func TestHealthSaveLandedStaleTickKeepsClear(t *testing.T) {
	clock, dest, _ := shRecheckSetup(t, "hstest15", "86", 2)
	stale := saveHealthInputs(dest, *clock) // healthTick's read before the landing
	saveHealthLanded(*clock)
	healthRecheckSave(dest)
	*clock = clock.Add(time.Second)
	healthMu.Lock()
	healthRules[1].apply(&healthState.results[1], healthInputs{save: stale}, *clock)
	r := healthState.results[1]
	healthMu.Unlock()
	if r.verdict != healthClear {
		t.Fatalf("a tick that read its inputs before the landing put back %s, want CLEAR", r.verdict)
	}
	shSet(3, 0, *clock)
	fresh := saveHealthInputs(dest, *clock) // a tick that read after the landing still measures
	healthMu.Lock()
	healthRules[1].apply(&healthState.results[1], healthInputs{save: fresh}, *clock)
	r = healthState.results[1]
	healthMu.Unlock()
	if r.verdict != healthFiring {
		t.Fatalf("a tick read after the landing: %s, want FIRING", r.verdict)
	}
}

func TestHealthSaveLandedModeOffNotApplicable(t *testing.T) {
	clock, dest, _ := shRecheckSetup(t, "hstest16", "87", 1)
	pendingReapMu.Lock()
	saveModeValue, saveNetUnmetered, saveNetAt = saveModeOff, true, *clock
	pendingReapMu.Unlock()
	saveHealthLanded(*clock)
	healthRecheckSave(dest)
	if got := healthVerb(t, dest); got != "play-push-frozen UNMEASURED -1\nsave-failing NOT-APPLICABLE 0\n" {
		t.Fatalf("GET-HEALTH = %q, want save-failing NOT-APPLICABLE", got)
	}
}

func TestHealthSaveLandedOtherSessionUnchanged(t *testing.T) {
	clock, dest, logged := shRecheckSetup(t, "hstest17", "88", 1)
	saveHealthLanded(*clock) // the session before
	saveHealthReset(*clock)  // a new sign-in before the re-check runs
	if healthRecheckSave(dest) || healthState.results[1].verdict != healthFiring {
		t.Fatalf("a landing of the session before changed this session's results: %+v", healthState.results[1])
	}
	shFiring(*clock, "89", healthFiring) // results stored for another uid
	saveHealthLanded(*clock)
	if healthRecheckSave(dest) || healthState.uid != "89" || healthState.results[1].verdict != healthFiring {
		t.Fatalf("the re-check changed another uid's results: %+v", healthState)
	}
	healthState = nil // no results yet: the re-check creates none
	if healthRecheckSave(dest) || healthState != nil {
		t.Fatal("the re-check created results")
	}
	shFiring(*clock, "88", healthFiring)
	healthEnabled = false
	if healthRecheckSave(dest) || healthState.results[1].verdict != healthFiring {
		t.Fatal("the re-check ran with the health checks off")
	}
	if len(*logged) != 0 {
		t.Fatalf("logged %q, want nothing", *logged)
	}
}
