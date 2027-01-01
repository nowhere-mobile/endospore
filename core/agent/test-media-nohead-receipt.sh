#!/usr/bin/env bash
# test-media-nohead-receipt.sh [--mutate] -- a #media session whose sign-in proved there was no head passes the
# no-receipt gate when the carry folds the stored head in, and is refused without the carry (NWP-20261201-11). The same
# for a #apps session (NWP-20270107-33, apps_nohead_receipt_test.go). Plain: the no-receipt, no-head and early-guard tests. --mutate applies each mutant in place (pristine copies live in one temp
# root, restored after every mutant and on exit) and runs the no-receipt tests; each must be CONVICTED by the named
# `--- FAIL`. A mutant that fails to apply or to compile counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES=(main.go restore_receipt.go converge.go)
restore() { local f; for f in "${FILES[@]}"; do [ -f "$W/$f" ] && cp -f "$W/$f" "$f"; done; return 0; }
trap 'restore; rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

out=$(go test -count=1 -run 'TestAppsNoHeadReceipt|TestNoHeadReceipt|TestMediaCarryNoHead|TestSealEarlyGuard' . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

for f in "${FILES[@]}"; do cp "$f" "$W/$f"; done
fails=0
# mut <label> <file> <old-literal> <new-literal> <convicting test>...
mut() {
  local label="$1" file="$2" old="$3" new="$4" res want
  shift 4
  python3 - "$file" "$old" "$new" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); restore; return; }
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, 'w').write(s.replace(old, new))
PY
  res=$(go test -count=1 -run 'TestAppsNoHeadReceipt|TestNoHeadReceipt' . 2>&1)
  if [[ "$res" == *'[build failed]'* ]]; then echo "  BROKEN    $label -- did not compile"; fails=$((fails+1))
  else
    for want in "$@"; do
      if [[ "$res" == *"--- FAIL: $want"* ]]; then echo "  convicted $label by $want"
      else echo "  SURVIVED  $label -- no --- FAIL: $want"; fails=$((fails+1)); fi
    done
  fi
  restore
}
P=TestNoHeadReceipt_
A=${P}TheSecondPhoneSealsWhenTheCarryFoldsTheHeadIn
B=${P}WithoutTheCarryTheSecondPhoneIsStillRefused
C=${P}ARealRosterWithoutAReceiptIsRefusedBeforeTheWalk
D=${P}CarryOffRefusesBeforeTheWalk
HELP='return mediaEssentialCarryOn(profile) && loginRosterHead(ref) == loginRosterNone'
mut "R1 the helper returns false" restore_receipt.go "$HELP" 'return false' "$A"
# `false` alone would leave noReceiptDeferred assigned and never read, which Go refuses to compile.
mut "R2 the post-walk refusal is removed" main.go 'if noReceiptDeferred && !mediaCarryRan {' 'if noReceiptDeferred && false {' "$B"
mut "R3 the sentinel test accepts any roster" restore_receipt.go "$HELP" 'return mediaEssentialCarryOn(profile) && loginRosterHead(ref) != ""' "$C"
mut "R4 the helper ignores the carry switch" restore_receipt.go "$HELP" 'return loginRosterHead(ref) == loginRosterNone' "$D"
mut "R5 the post-walk check ignores the carry" main.go 'if noReceiptDeferred && !mediaCarryRan {' 'if noReceiptDeferred {' "$A"
# NWP-20270107-33: the #apps half.
Q=TestAppsNoHeadReceipt_
T1=${Q}BothPhonesFirstAppsAreStored
T2=${Q}AnUndecidedAppIsRefusedBeforeTheWalk
T3=${Q}AFailedHeadReadRecordsNothing
T4=${Q}ARosterThatNamesAHeadIsRefusedBeforeTheWalk
T5=${Q}WithoutTheCarryItIsRefusedBeforeTheWalk
T6=${Q}AHeadTheCarryCannotTakeIsRefused
T7=${Q}AFailedUnionIsRefusedAsNoReceipt
T9=${Q}ALostBaseAfterTheFirstPushIsADoubt
APPS='return strings.HasSuffix(profile, "#apps") && carryEssential() && incrementalSeal() && loginRosterHead(ref) == loginRosterNone'
mut "A1 the #apps note writes nothing" restore_receipt.go $'\twriteLoginRosterNone(ref)\n' $'\t_ = ref\n' "$T1"
mut "A2 the strict read of the #apps head is skipped" restore_receipt.go '!appsHeadAbsent(base, strings.TrimSuffix(profile, "#apps"), pass) {' 'false {' "$T3"
mut "A3 the #apps predicate accepts any roster" restore_receipt.go "$APPS" 'return strings.HasSuffix(profile, "#apps") && carryEssential() && incrementalSeal() && loginRosterHead(ref) != ""' "$T4"
mut "A4 the #apps predicate ignores the carry and the full seal" restore_receipt.go "$APPS" 'return strings.HasSuffix(profile, "#apps") && loginRosterHead(ref) == loginRosterNone' "$T5"
mut "A5 every #apps head passes as indexed" restore_receipt.go 'if oldM.Apps[pkg] == "" || !files[pkg] {' 'if false && !files[pkg] {' "$T6"
mut "A6 the #apps refusal is lifted before the union answered" main.go $'noReceiptDeferred = true\n\t\t\t\tfmt.Printf("push: #apps no restore receipt' $'noReceiptDeferred = false\n\t\t\t\tfmt.Printf("push: #apps no restore receipt' "$T7"
mut "A7 a proved absence stays a no-base doubt" converge.go 'b, hasB = convergeBase{AppsOK: true}, true' 'hasB = false' "$T1/on"
mut "A8 the plan is not asked" main.go 'appsHeadIndexed(oldM) && (cvPlan.exempt() || !seqGuardArmed(profile)) {' 'appsHeadIndexed(oldM) {' "$T2"
mut "A9 a base lost after a landed push reads as empty" converge.go '!hasB && !haveRestoreReceipt(ref) && appsNoHeadAtLogin(profile, ref)' '!hasB && appsNoHeadAtLogin(profile, ref)' "$T9"
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
