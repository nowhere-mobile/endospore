#!/usr/bin/env bash
# test-coldlock-abandoned.sh [--mutate] -- runs coldlock_abandoned_test.go (NWP-20261109-04); --mutate re-runs it
# against main.go with the cold lock's wait for an abandoned RW op broken in turn, restoring the file on exit. Each
# mutant must be CONVICTED (a real `--- FAIL`); one that fails to apply, or fails to compile, counts as a failure.
# NWP-20261225-10: the L mutants break the late re-run of btpark and dropcaches (main.go and coldlock_late_steps.go).
# NWP-20261226-05: it also runs coldlock_status_test.go; the G mutants break the seconds left that COLD-LOCK-STATUS
# reports during the bounded wait (main.go coldLockWaitAbandoned and coldLockStatusLine).
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
MAIN=main.go
LATE=coldlock_late_steps.go
W=$(mktemp -d) || exit 2
export TMPDIR="$W" GOTMPDIR="$W"
cp "$MAIN" "$W/main.go.orig"
cp "$LATE" "$W/late.go.orig"
trap 'cp -f "$W/main.go.orig" "$MAIN"; cp -f "$W/late.go.orig" "$LATE"; rm -rf "$W"' EXIT
RUN=(go test -count=1 -run 'TestColdLockAbandoned|TestColdLockStatus' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <python-regex pattern> <replacement> -- a main.go mutant
  mutf "$1" "$MAIN" "$2" "$3"
}
mutf() { # mutf <label> <file> <python-regex pattern> <replacement>
  local label=$1 file=$2
  python3 - "$file" "$3" "$4" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
  local mout mrc
  mout=$("${RUN[@]}" 2>&1); mrc=$?
  if [[ "$mout" == *'[build failed]'* || "$mout" == *'[setup failed]'* ]]; then
    echo "  BROKEN    $label -- the mutant did not compile"; fails=$((fails+1))
  elif [[ "$mout" == *'panic: test timed out'* ]]; then
    echo "  TIMEOUT   $label -- a timeout is not a conviction"; fails=$((fails+1))
  elif [ $mrc -ne 0 ] && [[ "$mout" == *'--- FAIL'* ]]; then echo "  convicted $label"
  else echo "  SURVIVED  $label (rc=$mrc, no --- FAIL)"; fails=$((fails+1)); fi
  cp "$W/main.go.orig" "$MAIN"
  cp "$W/late.go.orig" "$LATE"
}
mut "M1 the wait not called by coldLockTeardown" '\tif held \{\n\t\tcoldLockWaitAbandoned\(bell, revokedNow, tWait\)\n\t\}\n' ''
mut "M2 the revoked() check removed" '\t\tif revoked\(\) \{\n\t\t\toutcome = "revoked"\n\t\t\treturn outcome\n\t\t\}\n' ''
mut "M3 coldLockWaitFor never published" '\tcoldLockWaitFor\.Store\(tok\)\n' ''
mut "M4 the raw op published" 'coldLockWaitFor\.Store\(tok\)' 'coldLockWaitFor.Store(op)'
mut "M5 a stopped instance does not end the wait" '(\t\tif )!running\(\)( \{\n\t\t\toutcome = "stopped")' '\1false\2'
mut "M6 the status precedence reversed" '(\t\top, _ := )coldLockWaitFor(\.Load\(\)\.\(string\)\n\t\tif op == "" \{\n\t\t\top, _ = )rwHolderOp(\.Load\(\)\.\(string\))' '\1rwHolderOp\2coldLockWaitFor\3'
mut "L1 the teardown's late-step call removed" '\t\tif out == workerBusy \{\n\t\t\tcoldLockLateStep\(dest, uid, "btpark"\)\n\t\t\}\n' ''
mutf "L2 the ended-lock check removed" "$LATE" 'return coldLockedUID\(dest\) == uid' 'return true'
mutf "L3 dropcaches before btpark" "$LATE" '\[\]string\{"btpark", "dropcaches"\}' '[]string{"dropcaches", "btpark"}'
mut "L4 a waiter started when btpark answered OK" '(coldLockWorker\(dest, "btpark", name, pass, uid, "", true\); )out != "OK"( \{\n.*?)if out == workerBusy( \{\n\t\t\tcoldLockLateStep)' '\1true\2if true\3'
mutf "L5 the passphrase passed to the late btpark" "$LATE" 'coldLockLateWorker\(dest, op, "x", "", uid' 'coldLockLateWorker(dest, op, "x", "mutant-pw", uid'
mutf "L6 the bound ignored" "$LATE" '\t\tif time\.Since\(start\) >= coldLockLateBound \{' '\t\tif false {'
mutf "L7 the waiter runs without sessionMu" "$LATE" '!coldLockLateLaneRunning\(\) && sessionMu\.TryLock\(\) \{\n(.*?)\t\t\tsessionMu\.Unlock\(\)\n' '!coldLockLateLaneRunning() {\n\1'
mut "G1 the bound never published" '\tcoldLockWaitUntil\.Store\(start\.Add\(coldLockAbandonedBound\)\.UnixMilli\(\)\)\n' ''
mut "G2 the seconds left rounded down" 'left := \(until - now\.UnixMilli\(\) \+ 999\) / 1000' 'left := (until - now.UnixMilli()) / 1000'
mut "G3 a passed bound answers a negative count" '\t\t\tif left < 0 \{\n\t\t\t\tleft = 0\n\t\t\t\}\n' ''
mut "G4 the bound not cleared after the wait" '(\t\tcoldLockWaitSince\.Store\(0\)\n)\t\tcoldLockWaitUntil\.Store\(0\)\n' '\1'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
