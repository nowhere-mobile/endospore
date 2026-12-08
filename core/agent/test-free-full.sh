#!/usr/bin/env bash
# test-free-full.sh [--mutate] -- NWP-20261218-10: "the free 1 GB is full" (free_full.go). A free renewal or seal lease
# refused 402 that no paid lease covered records FULL (batch 0 or a later batch of a renewal), a free lease that lands
# or paid coverage records OK, any other answer records nothing (UNKNOWN), a record is bound to its session's wallet
# generation and profile, and FREE-FULL answers FULL, OK or UNKNOWN with no number in it (Q008).
# Backlog row "The gateway refuses a free profile's renewal as "free quota exceeded" while the phone shows it well
# under its 1 GB ..." (Chester 2026-11-25: a notice and a Data tab line).
# --mutate applies each mutant to a pristine copy of its file (every copy restored on exit) and requires a real
# `--- FAIL`: a mutant that does not apply, or does not compile, is a failure, never a conviction.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES="free_full.go billing.go main.go"
for f in $FILES; do cp "$f" "$W/$f.orig" || exit 2; done
trap 'for f in $FILES; do cp "$W/$f.orig" "$f"; done; rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"

RUN="TestFreeFull|TestNoLogPrintsAProfileNameOutsideQuotes"
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0

FAILS=0
# edit1 <file> <old> <new>: replace the one <old> in <file> (already a pristine copy); non-zero when it is not one.
edit1() {
  F="$1" OLD="$2" NEW="$3" python3 -c "
import os
f = os.environ['F']
s = open(f).read()
n = s.count(os.environ['OLD'])
if n != 1: raise SystemExit('mutant anchor matched %d times, want 1' % n)
open(f, 'w').write(s.replace(os.environ['OLD'], os.environ['NEW'], 1))"
}
# mutate <label> <file> <old> <new> [<file2> <old2> <new2>]: replace the one <old> in a pristine copy of <file> (and
# the one <old2> in <file2>), require a real --- FAIL
mutate() {
  local lbl="$1" file="$2" old="$3" new="$4" file2="${5:-}" old2="${6:-}" new2="${7:-}" res rc f
  for f in $FILES; do cp "$W/$f.orig" "$f"; done
  if ! edit1 "$file" "$old" "$new" || { [ -n "$file2" ] && ! edit1 "$file2" "$old2" "$new2"; }; then
    echo "  INERT     $lbl -- the mutation did not apply"; FAILS=$((FAILS+1))
    for f in $FILES; do cp "$W/$f.orig" "$f"; done
    return
  fi
  res=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
  score_mutant "$lbl" "$rc" "$res" || FAILS=$((FAILS+1))
  for f in $FILES; do cp "$W/$f.orig" "$f"; done
}
# F1: convicted by TestFreeFullVerbNoNumbers ("reply carries a number") and TestFreeFullParse.
mutate "F1 the epoch rides in the reply" free_full.go \
  '	return r.state
}' '	return r.state + " " + strconv.FormatInt(r.epoch, 10)
}'
# F2: convicted by TestFreeFullRenewal200ClearsFull ("a success clears FULL").
mutate "F2 a landed free renewal does not clear FULL" billing.go \
  '		noteFreeRenewal(walletPath, gen, name, pass, q.CurrentEpoch, code, laterCodes) // NWP-20261218-10: FULL or OK' \
  '		_ = laterCodes'
# F3: convicted by TestFreeFullSealRule ("paid lease covered the epoch", "paid covered, probe skipped").
mutate "F3 FULL set when the paid lease covered the epoch" free_full.go \
  'if pcode == 200 && bought {' 'if false && pcode == 200 && bought {'
# F4: convicted by TestFreeFullPaidCoverageWins ("a free 402 after paid coverage of the same epoch").
mutate "F4 a free 402 overwrites paid coverage of its epoch" free_full.go \
  'cur.state == freeFullOK && cur.paid && cur.epoch >= epoch' 'false && cur.state == freeFullOK'
# F5: convicted by TestFreeFullSealRule ("synthetic 402 (probe skipped)").
mutate "F5 a skipped free probe counts as a refusal" free_full.go \
  'if !freeProbed || (pcode' 'if (pcode'
# F6: convicted by TestFreeFullSealRule ("entitled 402, a plan held", "grace answer, a live term").
mutate "F6 a held plan does not stop FULL" free_full.go \
  '|| !freeFullNoPlan(w, epoch) {' '{'
# F7: convicted by TestFreeFullRenewal402SetsFull.
mutate "F7 a 402 free renewal records nothing" billing.go \
  '			noteFreeRenewal(walletPath, gen, name, pass, q.CurrentEpoch, code, nil)' '			_ = 0'
# F8: convicted by TestFreeFullRenewalOtherCodesLeaveUnknown ("after a 403 free renewal").
mutate "F8 every refused free renewal records FULL" free_full.go \
  '	if code0 == 402 {' '	if code0 != 200 {'
# F9: convicted by TestFreeFullVerbNoNumbers ("a refused caller").
mutate "F9 the caller check removed" free_full.go \
  'case !caller(uid):' 'case false && !caller(uid):'
# F10: convicted by TestFreeFullVerbNoNumbers ("a local-only session").
mutate "F10 the localOnlySession check removed" free_full.go \
  'case localOnlySession(dest):' 'case false && localOnlySession(dest):'
# F11: convicted by TestFreeFullVerbNoNumbers ("handleLogin has no FREE-FULL arm").
mutate "F11 the dispatch arm removed" main.go \
  'if name == "FREE-FULL" {' 'if name == "FREE-FULL-X" {'
# F12: convicted by TestFreeFullVerbNoNumbers ("not in concurrentSafeCmd").
mutate "F12 the concurrentSafeCmd entry removed" main.go \
  '		"FREE-FULL",
' ''
# F13: convicted by TestFreeFullLaterBatchRefusal ("[200 200 402]", "[200 402 200]") (RF-001).
mutate "F13 a later batch's 402 is not observed" billing.go \
  '				laterCodes = append(laterCodes, bcode)' '				_ = bcode'
# F14: convicted by TestFreeFullDepartedObservation ("late paid reply cleared the live FULL") (RF-002).
mutate "F14 the writer's generation check removed" free_full.go \
  '		if walletGeneration(wpath) != gen {' '		if false {'
# F15: convicted by TestFreeFullDepartedObservation ("a record of the departed generation") and TestFreeFullParse.
mutate "F15 the reader's generation check removed" free_full.go \
  '!ok || r.gen != walletGeneration(walletPathFor(dest)) ||' '!ok ||'
# F16: convicted by TestFreeFullDepartedObservation ("another profile reads") and TestFreeFullParse ("another profile").
mutate "F16 the reader's profile check removed" free_full.go \
  '|| r.tag != freeFullTag(name, pass) {' '{'
# F17: convicted by TestFreeFullPaidDepartedKeepsFull. payRent's departed guard and the writer's generation check are
# two layers over one rule, so the mutant removes both (either alone is held by the other).
mutate "F17 a departed paid reply is published" billing.go \
  '		if !departed {
			// NWP-20261218-10: a plan covers' '		if true {
			// NWP-20261218-10: a plan covers' \
  free_full.go '		if walletGeneration(wpath) != gen {' '		if false {'
[ "$FAILS" -eq 0 ] && echo "== all mutations convicted" || { echo "== $FAILS mutation(s) not convicted"; exit 1; }
