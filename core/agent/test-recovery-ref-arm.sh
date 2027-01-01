#!/usr/bin/env bash
# test-recovery-ref-arm.sh [--mutate] -- runs recovery_ref_armed_test.go (NWP-20261017-31, NWP-20270108-02) and recovery_ref_sealpush_test.go (NWP-20261019-10) and recovery_ref_billdrop_test.go (NWP-20261020-07, NWP-20270108-11) and billprev_wallet_test.go (NWP-20261114-07); --mutate re-runs it with
# each arm broken in turn, in main.go, scope_rekey_job.go or se_tie.go, restoring the files on exit. Each mutant must be CONVICTED (a `--- FAIL`); one
# that fails to apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
MAIN=main.go REKEY=scope_rekey_job.go TIE=se_tie.go
RUN=(go test -count=1 -run 'TestRecoveryRefArm_' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

W=$(mktemp -d) || exit 2
cp "$MAIN" "$REKEY" "$TIE" "$W/" || { rm -rf "$W"; exit 2; }
trap 'cp "$W/$MAIN" "$MAIN"; cp "$W/$REKEY" "$REKEY"; cp "$W/$TIE" "$TIE"; rm -rf "$W"' EXIT
fails=0
mut() { # mut <file> <label> <python-regex pattern> <replacement> [<FAIL tests> [<PASS tests>]]
  local file=$1 res; shift
  python3 - "$file" "$2" "$3" <<'PY' || { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
  local names="${4:-} ${5:-}" run=("${RUN[@]}")
  if [ $# -ge 4 ]; then # the tests named are the whole verdict, so run those alone (NWP-20270108-02)
    names=$(xargs <<<"$names"); run=(go test -vet=off -count=1 -run "^(${names// /|})\$" -v .)
  fi
  res=$("${run[@]}" 2>&1)
  if [ $# -ge 4 ]; then # exact verdicts: every test in $4 (it may list none) must FAIL, every test in $5 must PASS
    local t bad=""
    for t in $4; do grep -q -- "^--- FAIL: $t " <<<"$res" || bad="$bad $t(not FAIL)"; done
    for t in ${5:-}; do grep -q -- "^--- PASS: $t " <<<"$res" || bad="$bad $t(not PASS)"; done
    if [ -z "$bad" ]; then echo "  convicted $1"; else echo "  SURVIVED  $1 --$bad"; fails=$((fails+1)); fi
  elif grep -q -- '--- FAIL' <<<"$res"; then echo "  convicted $1"; else echo "  SURVIVED  $1 (no --- FAIL: survived or did not compile)"; fails=$((fails+1)); fi
  cp "$W/$file" "$file"
}
mut "$MAIN" "M1 the recovery-ref arm removed" 'if h\.rref != "" \{\n\t\tcapExpect\(op, h\.rref, h\.rold\)\n\t\}' ''
mut "$MAIN" "M2 armed at the NEW value, not the one read" 'capExpect\(op, h\.rref, h\.rold\)' 'capExpect(op, h.rref, getRef("s3", h.rref))'
mut "$MAIN" "M3 armed at the head value, not the recovery ref's own value" 'h\.rold = getRef\(base, h\.rref\)' 'h.rold = h.val'
mut "$MAIN" "M4 the seal's recovery-ref arm removed" 'expectRef\(v\.RecoveryRef, getRef\(base, v\.RecoveryRef\)\)\n' '' \
  "TestRecoveryRefArm_SealBothMoved TestRecoveryRefArm_SealRecoveryOnlyMoved" "TestRecoveryRefArm_SealNothingMovedLandsBoth"

PASS_PREV=TestRecoveryRefArm_BillDropPrevNothingOutstanding; PASS_RTG=TestRecoveryRefArm_BillDropRetagNothingOutstanding
mut "$MAIN" "M5 dropBillPrev's recovery-ref publish removed" '("plan carry clear".*?)\n\t\tif cur\.RecoveryRef != "" && !putRefBytesGuarded\(base, cur\.RecoveryRef, \[\]byte\(vh\), mayWrite\) \{\n\t\t\tperr = errLateWriteDenied\n\t\t\}\n' '\1\n' \
  "TestRecoveryRefArm_BillDropPrevMovesBoth TestRecoveryRefArm_BillDropPrevBehindAnotherBracket" \
  "TestRecoveryRefArm_BillDropRetagMovesBoth TestRecoveryRefArm_BillDropRetagBehindAnotherBracket $PASS_PREV $PASS_RTG"
mut "$MAIN" "M6 dropBillRetag's recovery-ref publish removed" '("re-tag clear".*?)\n\t\tif cur\.RecoveryRef != "" \{\n\t\t\tputRef\(base, cur\.RecoveryRef, vh\)\n\t\t\}\n' '\1\n' \
  "TestRecoveryRefArm_BillDropRetagMovesBoth TestRecoveryRefArm_BillDropRetagBehindAnotherBracket" \
  "TestRecoveryRefArm_BillDropPrevMovesBoth TestRecoveryRefArm_BillDropPrevBehindAnotherBracket $PASS_PREV $PASS_RTG"
mut "$MAIN" "M7 dropBillPrev republishes the recovery ref's current value" '("plan carry clear".*?putRefBytesGuarded\(base, cur\.RecoveryRef, )\[\]byte\(vh\)' '\1[]byte(getRef(base, cur.RecoveryRef))' \
  "TestRecoveryRefArm_BillDropPrevMovesBoth TestRecoveryRefArm_BillDropPrevBehindAnotherBracket" \
  "TestRecoveryRefArm_BillDropRetagMovesBoth TestRecoveryRefArm_BillDropRetagBehindAnotherBracket $PASS_PREV $PASS_RTG"
mut "$MAIN" "M8 the plan-carry clear counts the wallet as ours" \
  'vd := capWriteAttr\(name, pass, dk, true, func\(\) \{(\n\t\tcapSetSessionMayWrite\(mayWrite\)[^\n]*\n\t\tcur, err := capReadVaultForEdit\(base, "plan carry clear")' \
  'vd := capWrite(name, pass, dk, func() {\1' \
  "TestRecoveryRefArm_BillDropPrevNeverFoldsAStrangersWallet" \
  "TestRecoveryRefArm_BillDropPrevMovesBoth TestRecoveryRefArm_BillDropRetagMovesBoth"
# M9 is the control that M8's anchor is specific: the same edit on dropBillRetag's bracket leaves the new test green.
mut "$MAIN" "M9 control: the same mutation on dropBillRetag's bracket" \
  'vd := capWriteAttr\(name, pass, dk, true, func\(\) \{(\n\t\tcur, err := capReadVaultForEdit\(base, "re-tag clear")' \
  'vd := capWrite(name, pass, dk, func() {\1' \
  "" \
  "TestRecoveryRefArm_BillDropPrevNeverFoldsAStrangersWallet TestRecoveryRefArm_BillDropRetagMovesBoth"
# NWP-20270108-02: the recovery address read after the open, in each publisher, and refused when it never was.
EACH=TestRecoveryRefArm_EachPublisherArmsIt; UNREAD=TestRecoveryRefArm_NotReadIsRefused; EARLY=TestRecoveryRefArm_NotReadBeforeTheOpen
CALL='\thd\.readRecoveryRef\(base, v\)[^\n]*\n'
mut "$MAIN" "M10 the rotation's read dropped" '(slot won.t unwrap"\)\n\t\}\n)'"$CALL" '\1' "$EACH" "$UNREAD"
mut "$REKEY" "M11 the re-key step's read dropped" '(panic\(errNotTiedHere\)\n\t\t\}\n)\t'"$CALL" '\1' "$EACH" "$UNREAD"
mut "$TIE" "M12 the tie's read dropped" '(alreadyTied = true[^\n]*\n\t\}\n)'"$CALL" '\1' "$EACH" "$UNREAD"
mut "$TIE" "M13 the untie's read dropped" '(return errNotTiedHere\n\t\}\n)'"$CALL" '\1' "$EACH" "$UNREAD"
mut "$MAIN" "M14 the in-bracket edit's read dropped" "$CALL"'(\tcapExpect\(op, hd\.wref, hd\.wold\)\n)' '\1' "$EACH" "$UNREAD"
mut "$MAIN" "M15 capHoldHead accepts an address never read" 'if !h\.rread \{' 'if false && !h.rread {' "$UNREAD" "$EACH $EARLY"
mut "$TIE" "M16 the untie reads before its unwrap" \
  '(\tdk := unwrapDK\(v, "se", kekSE\(name, pass, se\)\)\n\tif dk == nil \{\n\t\treturn errNotTiedHere\n\t\}\n)('"$CALL"')' '\2\1' "$EARLY" "$EACH $UNREAD"
# B1-B4 (NWP-20270108-11): the verify before the first read of the scope index, removed whole and per caller.
ALT=TestRecoveryRefArm_BillAlteredIndex; UNS=TestRecoveryRefArm_BillUnsignedVault
B_CTL="TestRecoveryRefArm_BillDropPrevMovesBoth TestRecoveryRefArm_BillDropRetagMovesBoth $PASS_PREV $PASS_RTG $UNS"
mut "$MAIN" "B1 openVaultHeadVerified skips the verify" \
  'if v\.Sig != "" && !verifyVault\(v, dk\) \{(\n\t\tfmt\.Fprintln\(os\.Stderr, "\[agent\] vault head: verification failed"\))' \
  'if false && !verifyVault(v, dk) {\1' \
  "${ALT}Prev ${ALT}Retag ${ALT}Retry" "$B_CTL"
mut "$MAIN" "B2 the retry reads through openVaultHead" \
  '(func retryPlanCarryGuarded\(.*?v, isV := )openVaultHeadVerified\(base, name, pass, dk\)' '\1openVaultHead(base, name, pass)' \
  "${ALT}Retry" "${ALT}Prev ${ALT}Retag $B_CTL"
mut "$MAIN" "B3 dropBillPrevGuarded reads through openVaultHead" \
  '(func dropBillPrevGuarded\(.*?v, isV := )openVaultHeadVerified\(base, name, pass, dk\)' '\1openVaultHead(base, name, pass)' \
  "${ALT}Prev" "${ALT}Retag ${ALT}Retry $B_CTL"
mut "$MAIN" "B4 dropBillRetag reads through openVaultHead" \
  '(func dropBillRetag\(.*?v, isV := )openVaultHeadVerified\(base, name, pass, dk\)' '\1openVaultHead(base, name, pass)' \
  "${ALT}Retag" "${ALT}Prev ${ALT}Retry $B_CTL"
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
