#!/usr/bin/env bash
# test-wifi-recovery.sh [--mutate] -- runs wifi_recovery_test.go (NWP-20261217-18): the bounded Wi-Fi recovery observer
# after a user switch (at most three snapshots at 20/40/52 s, admission behind every worker op, coalescing, the 60 s
# deadline, early stop, passive store-read and resolver counters, the login.log and gate.log summaries) and the
# wifirecovery lane. --mutate re-runs it with each rule broken in turn. Each mutant must be CONVICTED by the `--- FAIL`
# of the test named in its label; a mutant that fails to apply or to compile is a failure, never a pass.
# The pristine sources live under one temp root; the EXIT trap restores them and removes the root.
# NWP-20261228-23: the plain run and every mutant run get their own TMPDIR inside that root ($T). An entry left there
# after a run is a failure (`LEFT <label>: <names>`), so a test that leaves its t.TempDir() behind fails here and not
# only in the box's per-step leak check. A planted entry is the check's control, once per invocation.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES=(wifi_recovery.go main.go)
trap 'for f in "${FILES[@]}"; do [ -f "$W/$f" ] && cp -f "$W/$f" "$f"; done; rm -rf "$W"' EXIT
T="$W/tmp"
mkdir "$T" || exit 2
RUN=(go test -count=1 -timeout 300s -run 'WifiRecovery|GateLog|LaneMembership' .)

left() { # left <label>: fails, naming every entry, when the run left anything in $T; then empties $T for the next run
  local label="$1" names
  names=$(ls -A "$T")
  [ -z "$names" ] && return 0
  echo "  LEFT $label: $(tr '\n' ' ' <<<"$names")"
  rm -rf "$T" && mkdir "$T"
  return 1
}

# The control: the check must report an entry planted where a run would leave one, and empty $T after.
mkdir "$T/wifi-recovery-control"
ctl=$(left control); crc=$?
if [ "$crc" -eq 0 ] || [[ "$ctl" != *'LEFT control: wifi-recovery-control'* ]] || [ -n "$(ls -A "$T")" ]; then
  echo "FAILED: the leftover check did not report a planted entry (rc=$crc): $ctl"; exit 1
fi

out=$(TMPDIR="$T" "${RUN[@]}" 2>&1); rc=$?
lrc=0; left "plain run" || lrc=1
report_plain_run "$rc" "$out" || exit 1
[ "$lrc" -eq 0 ] || { echo FAILED; exit 1; }
[ "${1:-}" = --mutate ] || exit 0

for f in "${FILES[@]}"; do cp "$f" "$W/$f"; done
fails=0
mut() { # mut <label> <test that must fail> <file> <python-regex pattern> <replacement>
  local label="$1" want="$2" file="$3" res rrc f nl=$'\n'
  if ! python3 - "$file" "$4" "$5" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,lambda m:m.expand(rep),s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
  then
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1))
  else
    res=$(TMPDIR="$T" "${RUN[@]}" 2>&1); rrc=$?
    left "$label" || fails=$((fails+1))
    if [[ "$res" == *'build failed'* || "$res" == *'[setup failed]'* ]]; then
      echo "  BROKEN    $label -- the mutant did not compile"; tail -n 15 <<<"$res"; fails=$((fails+1))
    elif [ "$rrc" -ne 0 ] && [[ "$nl$res" == *"$nl--- FAIL: $want "* ]]; then
      echo "  convicted $label"
    else
      echo "  SURVIVED  $label -- no '--- FAIL: $want' (rc=$rrc)"; tail -n 15 <<<"$res"; fails=$((fails+1))
    fi
  fi
  for f in "${FILES[@]}"; do cp -f "$W/$f" "$f"; done
}
mut "M1 2 s polling restored -> TestWifiRecoverySnapshotBudget" TestWifiRecoverySnapshotBudget wifi_recovery.go \
  'var wifiRecTargets = \[\]time\.Duration\{20 \* time\.Second, 40 \* time\.Second, 52 \* time\.Second\}' \
  'var wifiRecTargets = func() (t []time.Duration) { for d := 2 * time.Second; d < wifiRecWindow; d += 2 * time.Second { t = append(t, d) }; return }()'
mut "M2 admission removed -> TestWifiRecoveryWorkerDeferral" TestWifiRecoveryWorkerDeferral wifi_recovery.go \
  ' \|\| wifiRecOps != 0 \|\| wifiRecHeld != 0 \|\| wifiRecInFlight \{' ' || wifiRecInFlight {'
mut "M3 triggerRoamWorkerGated's registration dropped -> TestWifiRecoveryWorkerDeferral" TestWifiRecoveryWorkerDeferral main.go \
  '\tdefer wifiRecoveryEnter\(op, false\)\(\)[^\n]*\n' ''
mut "M4 runWorkerHeld's registration dropped -> TestWifiRecoveryWorkerDeferral (direct holder)" TestWifiRecoveryWorkerDeferral main.go \
  '\tdefer wifiRecoveryEnter\(op, true\)\(\)[^\n]*\n' ''
mut "M5 deadline ignored -> TestWifiRecoveryDeadline" TestWifiRecoveryDeadline wifi_recovery.go \
  'if now\.Add\(wifiRecBudget\)\.After\(o\.deadline\) \{' 'if false {'
mut "M6 deferred targets each submitted -> TestWifiRecoveryCoalesce" TestWifiRecoveryCoalesce wifi_recovery.go \
  'next \+= due // every elapsed target' 'next++ // every elapsed target'
mut "M7 stop-early check dropped -> TestWifiRecoveryStopEarly" TestWifiRecoveryStopEarly wifi_recovery.go \
  'if !now\.Before\(o\.deadline\) \|\| o\.recovered\(\) \{' 'if !now.Before(o.deadline) {'
mut "M8 a blob-cache hit notifies -> TestWifiRecoveryStoreNetworkOnly" TestWifiRecoveryStoreNetworkOnly main.go \
  '(\tif blobCache\[key\] \{\n\t\tatomic\.AddInt64\(&blobCacheHits, 1\)\n)' '\1\t\twifiRecoveryStoreRead()\n'
mut "M9 a miss notifies -> TestWifiRecoveryStoreNetworkOnly" TestWifiRecoveryStoreNetworkOnly main.go \
  '(\tif miss \{\n\t\treturn nil, false\n\t\}\n)(\twifiRecoveryFullBody)' '\tif miss {\n\t\twifiRecoveryStoreRead()\n\t\treturn nil, false\n\t}\n\2'
mut "M10 a failed body notifies -> TestWifiRecoveryStoreBodyComplete" TestWifiRecoveryStoreBodyComplete main.go \
  '(\t\tif rerr != nil \{\n)(\t\t\treturn rerr // a read that fails mid-body)' '\1\t\t\twifiRecoveryStoreRead()\n\2'
mut "M11 a body cut at its bound notifies -> TestWifiRecoveryStoreBodyComplete" TestWifiRecoveryStoreBodyComplete wifi_recovery.go \
  'if max > 0 && n >= max \{' 'if false {'
mut "M12 missing becomes 0 -> TestWifiRecoveryUnavailable" TestWifiRecoveryUnavailable wifi_recovery.go \
  'return wifiRecSnap\{-1, -1, -1, -1, -1, -1, -1, -1, -1, -1\}' 'return wifiRecSnap{}'
mut "M13 observer on the reply path -> TestWifiRecoveryReplyIndependent" TestWifiRecoveryReplyIndependent wifi_recovery.go \
  'goSafe\("wifi-recovery", o\.run\)' 'o.run()'
mut "M14 laneFor arm dropped -> TestWifiRecoveryLane" TestWifiRecoveryLane main.go \
  '\tcase "wifirecovery":\n\t\t// NWP-20261217-18: the Wi-Fi recovery observer.s snapshot[^\n]*\n[^\n]*\n\t\treturn laneRO\n' ''
mut "M15 workerWaitCap arm dropped -> TestWifiRecoveryLane" TestWifiRecoveryLane main.go \
  '\tcase "wifirecovery":\n\t\t// NWP-20261217-18: a snapshot nobody waits for[^\n]*\n\t\treturn 2 \* time\.Second\n' ''
mut "M16 the togate origin taken after POLL-REAP's reply -> TestWifiRecoveryReapOrigin" TestWifiRecoveryReapOrigin main.go \
  '(\t\twifiRecoveryReapOffered\(dest, act, gen\)\n)(\t\tfmt\.Fprintf\(conn, "%s\\n", act\)\n)' '\2\1'
mut "M17 the old bool: a SWITCH after an ACKed SWITCH reads as a redelivery -> TestWifiRecoveryNextQueuedSwitch" TestWifiRecoveryNextQueuedSwitch wifi_recovery.go \
  'first = gen != wifiRecSwitchOfferedGen\n\t\twifiRecSwitchOfferedGen = gen\n\t\}' \
  'first = wifiRecSwitchOfferedGen == 0\n\t\twifiRecSwitchOfferedGen = 1\n\t} else {\n\t\twifiRecSwitchOfferedGen = 0\n\t}'
mut "M18 the ACK retires the SWITCH without a new generation -> TestWifiRecoverySwitchGenAtEveryWrite" TestWifiRecoverySwitchGenAtEveryWrite main.go \
  '(\t\tif pendingSwitchUID == uid \{\n)\t\t\tpendingSwitchGen\+\+[^\n]*\n(\t\t\tpendingSwitchUID = ""\n\t\t\tremovalSwitched)' '\1\2'
mut "M19 a superseded observation's gate.log status line dropped -> TestWifiRecoveryNextQueuedSwitch" TestWifiRecoveryNextQueuedSwitch wifi_recovery.go \
  '\tgateLog\("wifi-recovery-status", "n", int\(status\)\)' '\tif !o.superseded {\n\t\tgateLog("wifi-recovery-status", "n", int(status))\n\t}'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
