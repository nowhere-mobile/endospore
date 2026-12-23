#!/usr/bin/env bash
# test-coldlock-abandoned.sh [--mutate] -- runs coldlock_abandoned_test.go (NWP-20261109-04); --mutate re-runs it
# against main.go with the cold lock's wait for an abandoned RW op broken in turn, restoring the file on exit. Each
# mutant must be CONVICTED (a real `--- FAIL`); one that fails to apply, or fails to compile, counts as a failure.
# NWP-20261225-10: the L mutants break the late re-run of btpark and dropcaches (main.go and coldlock_late_steps.go).
# NWP-20261226-05: it also runs coldlock_status_test.go; the G mutants break the seconds left that COLD-LOCK-STATUS
# reports during the bounded wait (main.go coldLockWaitAbandoned and coldLockStatusLine).
# NWP-20270101-02: the late waiter re-runs all six RW teardown steps that answered busy (btpark, locrelease,
# mdrelease, dtrelease, coldsweep, dropcaches, in that order). L8-L13 break that: the registration at the call sites
# in locglobals.go and coldlock_evict.go, the name slot, the order, the busy stop and the op filter in
# coldlock_late_steps.go. Every file a mutant edits (and mobiledata.go, devtoggles.go beside them) is backed up into
# $W and restored after each mutant and on exit.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
MAIN=main.go
LATE=coldlock_late_steps.go
LOC=locglobals.go
EVICT=coldlock_evict.go
SRCS=("$MAIN" "$LATE" "$LOC" mobiledata.go devtoggles.go "$EVICT")
W=$(mktemp -d) || exit 2
export TMPDIR="$W" GOTMPDIR="$W"
mkdir "$W/orig" || exit 2
cp "${SRCS[@]}" "$W/orig/" || exit 2
restore() { # restore -- every source a mutant may edit, back to its original
  local f
  for f in "${SRCS[@]}"; do cp -f "$W/orig/$f" "$f"; done
}
trap 'restore; rm -rf "$W"' EXIT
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
  python3 - "$file" "$3" "$4" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); restore; return; }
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
  restore
}
mut "M1 the wait not called by coldLockTeardown" '\tif held \{\n\t\tcoldLockWaitAbandoned\(bell, revokedNow, tWait\)\n\t\}\n' ''
mut "M2 the revoked() check removed" '\t\tif revoked\(\) \{\n\t\t\toutcome = "revoked"\n\t\t\treturn outcome\n\t\t\}\n' ''
mut "M3 coldLockWaitFor never published" '\tcoldLockWaitFor\.Store\(tok\)\n' ''
mut "M4 the raw op published" 'coldLockWaitFor\.Store\(tok\)' 'coldLockWaitFor.Store(op)'
mut "M5 a stopped instance does not end the wait" '(\t\tif )!running\(\)( \{\n\t\t\toutcome = "stopped")' '\1false\2'
mut "M6 the status precedence reversed" '(\t\top, _ := )coldLockWaitFor(\.Load\(\)\.\(string\)\n\t\tif op == "" \{\n\t\t\top, _ = )rwHolderOp(\.Load\(\)\.\(string\))' '\1rwHolderOp\2coldLockWaitFor\3'
mut "L1 the teardown's late-step call removed" '\t\tif out == workerBusy \{\n\t\t\tcoldLockLateStep\(dest, uid, "btpark"\)\n\t\t\}\n' ''
mutf "L2 the ended-lock check removed" "$LATE" 'return coldLockedUID\(dest\) == uid' 'return true'
mutf "L3 dropcaches before btpark" "$LATE" '(coldLockLateOrder = \[\]string\{)("btpark", "locrelease", "mdrelease", "dtrelease", "coldsweep"), "dropcaches"\}' '\1"dropcaches", \2}'
mut "L4 a waiter started when btpark answered OK" '(coldLockWorker\(dest, "btpark", name, pass, uid, "", true\); )out != "OK"( \{\n.*?)if out == workerBusy( \{\n\t\t\tcoldLockLateStep)' '\1true\2if true\3'
mutf "L5 the passphrase passed to the late btpark" "$LATE" 'coldLockLateWorker\(dest, op, coldLockLateName\(op\), "", uid' 'coldLockLateWorker(dest, op, coldLockLateName(op), "mutant-pw", uid'
mutf "L6 the bound ignored" "$LATE" '\t\tif time\.Since\(start\) >= coldLockLateBound \{' '\t\tif false {'
mutf "L7 the waiter runs without sessionMu" "$LATE" '!coldLockLateLaneRunning\(\) && sessionMu\.TryLock\(\) \{\n(.*?)\t\t\tsessionMu\.Unlock\(\)\n' '!coldLockLateLaneRunning() {\n\1'
mutf "L8 locrelease's busy answer not registered" "$LOC" '\t\t\tcoldLockLateStep\(dest, uid, "locrelease"\)' '\t\t\t_ = dest'
mutf "L9 coldsweep's busy answer not registered" "$EVICT" '\t\t\tcoldLockLateStep\(dest, uid, "coldsweep"\)' '\t\t\t_ = dest'
mutf "L10 the releases re-run with name x" "$LATE" '\t\treturn "coldlock"\n' '\t\treturn "x"\n'
mutf "L11 coldsweep after dropcaches" "$LATE" '"coldsweep", "dropcaches"\}' '"dropcaches", "coldsweep"}'
mutf "L12 a busy step does not end the pass" "$LATE" '\t\tif out == workerBusy \{\n\t\t\treturn false // still busy' '\t\tif out == workerBusy {\n\t\t\tcontinue // still busy'
mutf "L13 the op filter accepts any op" "$LATE" '!slices\.Contains\(coldLockLateOrder, op\) \|\| uid == ""' 'uid == "" && !slices.Contains(coldLockLateOrder, op)'
mut "G1 the bound never published" '\tcoldLockWaitUntil\.Store\(start\.Add\(coldLockAbandonedBound\)\.UnixMilli\(\)\)\n' ''
mut "G2 the seconds left rounded down" 'left := \(until - now\.UnixMilli\(\) \+ 999\) / 1000' 'left := (until - now.UnixMilli()) / 1000'
mut "G3 a passed bound answers a negative count" '\t\t\tif left < 0 \{\n\t\t\t\tleft = 0\n\t\t\t\}\n' ''
mut "G4 the bound not cleared after the wait" '(\t\tcoldLockWaitSince\.Store\(0\)\n)\t\tcoldLockWaitUntil\.Store\(0\)\n' '\1'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
