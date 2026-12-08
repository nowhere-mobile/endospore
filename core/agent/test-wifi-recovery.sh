#!/usr/bin/env bash
# test-wifi-recovery.sh [--mutate] -- runs wifi_recovery_test.go (NWP-20261217-18): the bounded Wi-Fi recovery observer
# after a user switch (at most three snapshots at 20/40/52 s, admission behind every worker op, coalescing, the 60 s
# deadline, early stop, passive store-read and resolver counters, the login.log and gate.log summaries) and the
# wifirecovery lane. --mutate re-runs it with each rule broken in turn. Each mutant must be CONVICTED by the `--- FAIL`
# of the test named in its label; a mutant that fails to apply or to compile is a failure, never a pass.
# The pristine sources live under one temp root; the EXIT trap restores them and removes the root.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES=(wifi_recovery.go main.go)
trap 'for f in "${FILES[@]}"; do [ -f "$W/$f" ] && cp -f "$W/$f" "$f"; done; rm -rf "$W"' EXIT
RUN=(go test -count=1 -run 'WifiRecovery|GateLog|LaneMembership' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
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
    res=$("${RUN[@]}" 2>&1); rrc=$?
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
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
