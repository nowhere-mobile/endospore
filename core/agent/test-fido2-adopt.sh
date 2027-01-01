#!/usr/bin/env bash
# test-fido2-adopt.sh [--mutate] -- runs fido2_adopt_test.go (NWP-20261111-03, Q016: the stranded phone's "Use your
# security key") and fido2_is_enrolled_exit_test.go (NWP-20261020-01, the exit status of the sign-in key check;
# NWP-20270108-07, no reader of an unopened vault's key slots says "no key" when it could not read them); --mutate
# re-runs them against a COPY of the package with one file broken in turn (the work tree is never edited). Each mutant
# must be CONVICTED by a `--- FAIL`, M5-M13 by that of the test they name; one that fails to apply, or fails to
# compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
SRC=$PWD
PAT='Fido2Adopt|Fido2IsEnrolled|Fido2SlotsRead'

out=$(go test -count=1 -run "$PAT" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
# mut <label> <file> <python regex> <replacement> [<test>]: exactly one match in a fresh copy of the package, or INERT.
# With <test>, only that test's (or subtest's) `--- FAIL` line convicts.
mut() {
  local label="$1" file="$2" pat="$3" rep="$4" want="--- FAIL: ${5:-}" d res
  d=$(mktemp -d -p "$W") || exit 2
  cp -r "$SRC/." "$d/"
  if ! python3 - "$d/$file" "$pat" "$rep" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  then echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); rm -rf "$d"; return; fi
  res=$(cd "$d" && go test -count=1 -run "$PAT" . 2>&1)
  if [[ "$res" == *'[build failed]'* || "$res" == *'setup failed'* ]]; then echo "  BROKEN    $label -- did not compile"; fails=$((fails+1))
  elif [[ "$res" == *"$want"* ]]; then echo "  convicted $label"
  else echo "  SURVIVED  $label"; fails=$((fails+1)); fi
  rm -rf "$d"
}

mut "M1 no verification after the assert" fido2_adopt.go 'fido2DKWith\(v, deriveKey\(name, pass\), h\) == nil' 'false'
mut "M2 verification accepts the pass rung" fido2_adopt.go 'fido2DKWith\(v, deriveKey\(name, pass\), h\) == nil' 'openVaultDK(v, name, pass) == nil'
mut "M3 spec staged before verification" fido2_adopt.go '(\tif fido2DKWith\(v, deriveKey\(name, pass\), h\) == nil \{\n\t\treturn nil, errors\.New\("the key did not unlock this profile"\)\n\t\}\n)(\tif err := stashFido2SlotsPre\(stateDir, slots\); err != nil \{\n\t\treturn nil, err\n\t\}\n)' '\2\1'
mut "M4 spec written to .fido2slots, not .pre" fido2_adopt.go 'stashFido2SlotsPre\(stateDir, slots\)' 'func() error { stashFido2Slots(stateDir, slots); return nil }()'
mut "M5 the sign-in key check exits 1 when the slots are unread" main.go 'os\.Exit\(2\) // never fail\(\)' 'os.Exit(1) // never fail()' 'TestFido2SlotsRead_IsEnrolled '
mut "M6 LIST-FIDO2 answers OK 0 when the slots are unread" main.go '(if slots, err = fido2SlotsOf\(v, nm, ps\); err != nil \{\n\t+return )false' '\1true' 'TestFido2SlotsRead_List '
mut "M7 reissueOpenDK goes on as keyless" recovery_reissue.go 'if err != nil (\{\n\t\treturn nil, err\n\t\}\n\tif len\(slots\) > 0)' 'if false \1' 'TestFido2SlotsRead_Reissue/second '
mut "M8 the reissue answers ERR-TAP for unread slots" recovery_reissue.go 'if errors\.Is\(err, errFido2SlotsUnread\) \{' 'if false {' 'TestFido2SlotsRead_Reissue/second '
mut "M9 strandedReason ignores the error" stranded_push.go 'if err != nil \{\n\t\treturn ""' 'if false {\n\t\treturn ""' 'TestFido2SlotsRead_Stranded '
mut "M10 the NFC assertion back on listFido2Slots" fido2_nfc_verb.go 'slots, _ = fido2SlotsOf\(v, nm, ps\)' 'slots = listFido2Slots(v)' 'TestFido2SlotsRead_SourceCheck '
mut "M11 removeFido2KeyOpen ignores the error" fido2.go '(slots, err := fido2SlotsOf\(v, name, pass\)\n\tif )err != nil' '\1false' 'TestFido2SlotsRead_Remove '
mut "M12 the handler's refusal names the profile" recovery_reissue.go '(slots, err := fido2SlotsOf\(v, nm, ps\)\n\tif err != nil \{[^\n]*\n\t\tfmt\.Fprintf\(os\.Stderr, "\[logind\] reissue-recovery): refused -- %v\\n", err\)' '\1 %q: refused -- %v\\n", nm, err)' 'TestFido2SlotsRead_Reissue/first '
mut "M13 the refusal after reissueOpenDK names the profile" recovery_reissue.go '(if errors\.Is\(err, errFido2SlotsUnread\) \{\n\t\tfmt\.Fprintf\(os\.Stderr, "\[logind\] reissue-recovery): refused -- %v\\n", err\)' '\1 %q: refused -- %v\\n", nm, err)' 'TestFido2SlotsRead_Reissue/second '

[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
