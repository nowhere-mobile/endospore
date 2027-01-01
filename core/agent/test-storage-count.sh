#!/usr/bin/env bash
# test-storage-count.sh [--mutate] -- runs storage_count_test.go (NWP-20261118-06, h48 #6): the storage walk beats the
# RO lane's stall watchdog through $NOWHERE_PROGRESS, one count runs at a time, its result is kept in RAM and served
# with its age, a failed refresh keeps the old figure, a reset drops it (and a count begun before the reset publishes
# nothing), and GET-STORAGE-BREAKDOWN joins the running count. Since NWP-20270107-37 it also runs
# storage_count_verbs_test.go: GET-USAGE and GET-ENTITLEMENT read outside the session lock, one walk per session; a read
# that a sign-out, a deletion or a passphrase change overtakes gives no number and leaves no key. Since NWP-20270108-28
# the storage count itself (storageCountRunDefault) follows the same rule. --mutate re-runs the tests with each rule
# broken in turn and restores the files on exit. A mutant is CONVICTED only by a failing test (`--- FAIL`); one that does
# not apply, or that breaks the build, is a failure. A mutant that names a test must fail that very test.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES=(storage_breakdown.go storage_count.go main.go billing.go usage_walk.go)
restore() { local f; for f in "${FILES[@]}"; do [ -f "$W/$f.orig" ] && cp "$W/$f.orig" "$f"; done; rm -rf "$W"; }
trap restore EXIT
RUN=(go test -count=1 -run 'TestStorageCount' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

for f in "${FILES[@]}"; do cp "$f" "$W/$f.orig"; done
fails=0
mut() { # mut <label> <file> <python-regex pattern> <replacement> [the test that must fail]
  local res mrc
  python3 - "$2" "$3" "$4" <<'PY' || { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
  res=$("${RUN[@]}" 2>&1); mrc=$?
  if ! score_mutant "$1" "$mrc" "$res"; then fails=$((fails+1))
  elif [ -n "${5:-}" ] && [[ "$res" != *"--- FAIL: $5 "* ]]; then
    echo "  SURVIVED  $1 -- $5 passed, only another test failed"; fails=$((fails+1))
  fi
  cp "$W/$2.orig" "$2"
}
SB=storage_breakdown.go; SC=storage_count.go
mut "M1 the walk writes no progress beat" $SB \
  '\n\t\t\tstorageWalkBeat\(storageWalkFiles\)' ''
mut "M2 START ignores a running count (two counts)" $SC \
  'if storageCount\.running \{' 'if false {'
mut "M3 forgetSessionKeys keeps the storage count" main.go \
  '(func forgetSessionKeys\(why string\) \{\n\tderiveKeyForget\(\)\n\tfmt\.Fprintf[^\n]*\n)\tresetStorageCount\(\)[^\n]*\n' '\1'
mut "M4 a count publishes without the gen check" $SC \
  'if storageCount\.gen != gen \{' 'if false && storageCount.gen != gen {'
mut "M5 a failed refresh clears the old figure" $SC \
  '(storageCount\.lastErr = storageCountToken\(out\)\n)' '\1\t\t\t\tstorageCount.json = ""\n'
mut "M6 GET-STORAGE-BREAKDOWN makes its own worker call instead of joining" $SB \
  'j, started := startStorageCount\(dest\)' 'j, started := &storageCountJob{done: make(chan struct{}), out: storageCountRun(dest)}, true\n\tclose(j.done)'
UW=usage_walk.go
mut "V1 GET-USAGE back behind the session lock" main.go 'case "GET-USAGE", "GET-ENTITLEMENT":' 'case "GET-ENTITLEMENT":'
mut "V2 GET-ENTITLEMENT back behind the session lock" main.go 'case "GET-USAGE", "GET-ENTITLEMENT":' 'case "GET-USAGE":'
mut "V3 the marker is not read again after the walk" $UW \
  '\tn, p, _ := readRoamSession\(dest\)\n\treturn n != name \|\| p != pass\n' '\treturn false\n'
mut "V4 a running deletion or passphrase change is not asked for" $UW 'if changing \{' 'if false && changing {'
mut "V5 an overtaken GET-ENTITLEMENT answers NONE" main.go 'line = "UNKNOWN\\n" //' 'line = "NONE\\n" //'
mut "V6 the late keys are kept" $UW 'if keyForgets\.Load\(\) == seen \{' 'if true || keyForgets.Load() == seen {'
mut "V7 GET-USAGE drops the late keys outside a defer" main.go \
  '\tdefer (dropLateKeys\(dest, name, pass, forgets, proofs\))[^\n]*\n(\tfp, measured := sharedFootprint\([^\n]*\n)' '\2\t\1\n'
mut "V8 GET-ENTITLEMENT drops the late keys outside a defer" main.go \
  '\tdefer (dropLateKeys\(dest, name, pass, forgets, proofs\))[^\n]*\n(\tline := entitlementLine\([^\n]*\n)' '\2\t\1\n'
mut "V9 the whole key cache is dropped" $UW \
  'if !ofProfile\(scope, p, name, pass\) \{' 'if false && !ofProfile(scope, p, name, pass) {'
mut "V10 each ask runs its own walk" $UW 'if w := usageWalks\[k\]; w != nil \{' 'if w := usageWalks[k]; false && w != nil {'
mut "V11 GET-USAGE does not set the deadline again" main.go \
  '(fp, measured := sharedFootprint\([^\n]*\n)\tconn\.SetDeadline\([^\n]*\n' '\1'
mut "V12 GET-ENTITLEMENT does not set the deadline again" main.go \
  '(line := entitlementLine\([^\n]*\n)\tconn\.SetDeadline\([^\n]*\n' '\1'
mut "V13 a late write proof is found by its cached key only" $UW 'w\.heads\[head\] = true' '_ = head'
mut "V14 a read records every profile's write proofs" $UW 'if ofProfile\(scope, pass, w\.name, w\.pass\) \{' 'if true {'
DROP='\tdefer (dropLateKeys\(dest, name, pass, forgets, proofs\))[^\n]*\n'
OVER='\tif countOvertaken\(dest, name, pass\) \{\n\t\treturn "NONE"[^\n]*\n\t\}\n'
mut "V15 the storage count keeps the late keys" $SC \
  "$DROP" '\t_, _ = forgets, proofs\n' TestStorageCountLateKeysGoWithTheCount
mut "V16 the storage count drops the late keys outside a defer" $SC \
  "$DROP"'(.*?\t\tout = merged\n\t\}\n)' '\2\t\1\n' TestStorageCountLateKeysGoWhenTheReadFails
mut "V17 the storage count reads the counter only when it ends" $SC \
  "$DROP" '\t_ = forgets\n\tdefer func() { dropLateKeys(dest, name, pass, keyForgets.Load(), proofs) }()\n' \
  TestStorageCountLateKeysGoWithTheCount
mut "V18 the storage count is not checked after the store read" $SC \
  '(\t\tout = merged\n\t\}\n)'"$OVER" '\1' TestStorageCountLateGivesNoFigure
mut "V19 the storage count is not checked before the store read" $SC \
  '(triggerRoamWorker\([^\n]*\n)'"$OVER" '\1' TestStorageCountLateWalkReadsNoStore
mut "V20 the storage count keeps no record of its write proofs" $SC \
  'proofs := watchReadProofs\(name, pass\)' 'proofs := &readProofs{heads: map[string]bool{}}' \
  TestStorageCountLateProofsGoWhenTheKeyCacheWasEmptied
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
