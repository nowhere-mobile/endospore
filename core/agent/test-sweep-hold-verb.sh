#!/usr/bin/env bash
# test-sweep-hold-verb.sh [--mutate] -- NWP-20261217-20: SET-SWEEP-HOLD and GET-SWEEP-HOLD (sweep_hold_verb.go), the
# login daemon's RAM copy of an Auto sweep's Pause or Stop. It is kept for the live session's own user only, survives a
# cold lock and its resume, and resetOdWindow clears it at every session end. Backlog row "An Auto sweep cannot be
# paused or stopped" (docs/product-decisions.md 2026-11-09, harvest 62 #5).
# --mutate applies each mutant to a pristine copy of its file (every copy restored on exit) and requires a real
# `--- FAIL`: a mutant that does not apply, or does not compile, is a failure, never a conviction.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES="sweep_hold_verb.go od_window.go main.go"
for f in $FILES; do cp "$f" "$W/$f.orig" || exit 2; done
trap 'for f in $FILES; do cp "$W/$f.orig" "$f"; done; rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"

# The new tests by name: TestSweepHoldOutlives* and the other older lease tests share the prefix and are not this slice's.
RUN='^(TestSweepHold(Parse|SetGet|SurvivesColdLock|Reset|RefusesBadInput|OtherCaller|LocalOnly|WritesNothing|Log|LockFree|HasLoginArms|Line|SessionBoundary)|TestConcurrentSafeCmd|TestNoLogPrintsAProfileNameOutsideQuotes)$'
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0

FAILS=0
# mutate <label> <file> <old> <new>: replace the one <old> in a pristine copy of <file>, require a real --- FAIL
mutate() {
  local lbl="$1" file="$2" old="$3" new="$4" res rc
  cp "$W/$file.orig" "$file"
  if ! F="$file" OLD="$old" NEW="$new" python3 -c "
import os
f = os.environ['F']
s = open(f).read()
n = s.count(os.environ['OLD'])
if n != 1: raise SystemExit('mutant anchor matched %d times, want 1' % n)
open(f, 'w').write(s.replace(os.environ['OLD'], os.environ['NEW'], 1))"; then
    echo "  INERT     $lbl -- the mutation did not apply"; FAILS=$((FAILS+1)); cp "$W/$file.orig" "$file"; return
  fi
  res=$(go test -count=1 -timeout 180s -run "$RUN" . 2>&1); rc=$?
  score_mutant "$lbl" "$rc" "$res" || FAILS=$((FAILS+1))
  cp "$W/$file.orig" "$file"
}
# H1: convicted by TestSweepHoldReset ("after resetOdWindow: kept ... in RAM").
mutate "H1 resetOdWindow's clear removed" od_window.go \
  '	sweepHoldState, sweepHoldCard, sweepHoldUID = "", 0, "" // NWP-20261217-20: the sweep'"'"'s Pause or Stop ends with the session
' ''
# H2: convicted by TestSweepHoldOtherCaller ("SET from user 11 ... want ERR").
mutate "H2 the SET caller check removed" sweep_hold_verb.go \
  'ok = uid != "" && sessionCaller(conn, uid)' 'ok = uid != ""'
# H3: convicted by TestSweepHoldRefusesBadInput ("request ... resume ... want ERR") and TestSweepHoldParse.
mutate "H3 parseSweepHold accepts any word" sweep_hold_verb.go \
  '	default:
		return "", 0, false
	}
	if card' '	default:
	}
	if card'
# H4: convicted by TestSweepHoldLocalOnly ("throwaway session: GET ... want NONE").
mutate "H4 GET answers a local-only session" sweep_hold_verb.go \
  'case localOnlySession(dest):' 'case false && localOnlySession(dest):'
# H5: convicted by TestSweepHoldLockFree and TestConcurrentSafeCmd.
mutate "H5 GET-SWEEP-HOLD off the concurrent-safe list" main.go \
  '		"GET-SWEEP-HOLD",
' ''
# H6: convicted by TestSweepHoldHasLoginArms (and every test that drives SET through handleLogin).
mutate "H6 the SET dispatch arm renamed" main.go \
  'if name == "SET-SWEEP-HOLD" {' 'if name == "SET-SWEEP-HOLD-X" {'
# H7: convicted by TestSweepHoldSessionBoundary/set-across-reset-same-user ("SET across a same-user reset ... want
# ERR"): with another user the marker re-check refuses too, so only a same-user sign-in isolates the epoch check.
mutate "H7 SET ignores a session boundary during the request" sweep_hold_verb.go \
  'if ok = odWindowEpoch == epoch; ok {' 'if ok = true; ok {'
# H8: convicted by TestSweepHoldSessionBoundary/set-before-new-marker ("the new session's GET ... want NONE").
mutate "H8 GET answers a hold another session set" sweep_hold_verb.go \
  '&& sweepHoldEpoch == epoch && sweepHoldUID == uid {' '{'
# H9: convicted by TestSweepHoldSessionBoundary/old-set-after-new-set ("the new session's GET after a late old SET ...
# want HOLD paused 9").
mutate "H9 SET skips the marker re-check under the lock" sweep_hold_verb.go \
  'ok = now == uid' 'ok = now == now'
[ "$FAILS" -eq 0 ] && echo "== all mutations convicted" || { echo "== $FAILS mutation(s) not convicted"; exit 1; }
