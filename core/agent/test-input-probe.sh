#!/usr/bin/env bash
# test-input-probe.sh [--mutate] -- NWP-20261216-01: the inputprobe verb (input_probe.go), its gate.log verbs, the
# GATE-TRACE trigger and roamd's inputprobe arm. Runs the TestInputProbe* cases of input_probe_test.go; --mutate re-runs
# them with one guard broken at a time, and each mutant must be CONVICTED by the case named beside it (a mutant that
# does not apply, does not compile, or fails some other case only, is a failure).
#
# The fixtures in testdata/inputprobe are SYNTHETIC: no device capture exists. They are written from AOSP
# frameworks/native/services/inputflinger/dispatcher (the LineageOS lineage-21.0 copy): InputDispatcher::dump,
# InputDispatcher::dumpDispatchStateLocked, FocusResolver::dumpFocusedWindows, InputDispatcher::dumpQueue and
# InputDispatcher::updateLastAnrStateLocked. A connection line there carries channelName and no windowName, and an
# optional InputState line follows its queues. TestInputProbeAndroid17Format rewrites them to the form Android 17 prints
# (NWP-20261224-34).
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
ROAMD=../vendor-common/bin/nowhere_roamd.sh
TE=../../editions/endospore/vendor/sepolicy/endospore.te
cp input_probe.go "$W/input_probe.go.orig" && cp "$ROAMD" "$W/roamd.orig" && cp "$TE" "$W/te.orig" || exit 2
trap 'cp -f "$W/input_probe.go.orig" input_probe.go; cp -f "$W/roamd.orig" "$ROAMD"; cp -f "$W/te.orig" "$TE"; rm -rf "$W"' EXIT
export TMPDIR="$W"
RUN=(go test -count=1 -run 'TestInputProbe' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <convicting test> <file> <python-regex pattern> <replacement>
  local label="$1" want="$2" file="$3" res mrc nl=$'\n'
  python3 - "$file" "$4" "$5" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.M)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
  res=$("${RUN[@]}" 2>&1); mrc=$?
  if score_mutant "$label" "$mrc" "$res"; then
    if [[ "$nl$res" != *"$nl"*"--- FAIL: $want"* ]]; then
      echo "  WRONG     $label -- convicted, but not by $want"; fails=$((fails+1))
    fi
  else
    fails=$((fails+1))
  fi
  cp -f "$W/input_probe.go.orig" input_probe.go; cp -f "$W/roamd.orig" "$ROAMD"; cp -f "$W/te.orig" "$TE"
}
mut "M1 the parser ignores the wait queue's count" 'TestInputProbeFixtures' input_probe.go \
  'cur\.waitSeen, cur\.waitq, queue = true, n, "wait"' 'cur.waitSeen, cur.waitq, queue = true, 0, "wait"'
mut "M2 the line prints the gate's window title" 'TestInputProbeOutputHoldsNoDumpText' input_probe.go \
  '" anr=" \+ strconv\.Itoa\(anr\)$' '" anr=" + strconv.Itoa(anr) + " " + g.window'
mut "M3 the 60 s bound dropped" 'TestInputProbeTriggerRateLimit' input_probe.go \
  'inputProbeBusy \|\| \(inputProbeStarted && d >= 0 && d < inputProbeEvery\)' 'inputProbeBusy || d < 0'
mut "M4 the unread path prints focus=1" 'TestInputProbeUnreadIsExact' input_probe.go \
  'const inputProbeUnread = "inputprobe unread"' 'const inputProbeUnread = "inputprobe focus=1"'
mut "M5 roamd's arm loses timeout 5" 'TestInputProbeWorkerTimeout' "$ROAMD" \
  'timeout 5 dumpsys input ' 'dumpsys input '
mut "M6 the connection line must carry a windowName field" 'TestInputProbeSourceFormat' input_probe.go \
  "channelName='\(\.\*\)', status=" "channelName='.*', windowName='(.*)', status="
mut "M7 an InputState line reads as unread" 'TestInputProbeSourceFormat' input_probe.go \
  'strings\.HasPrefix\(l, "      InputState: "\)' 'false'
mut "M8 endospore_priv loses input_service:find" 'TestInputProbeSepolicyGrant' "$TE" \
  '^    input_service\n' ''
mut "M9 Android 17's isFocusMonitor= is not read" 'TestInputProbeAndroid17Format' input_probe.go \
  '\(monitor\|isFocusMonitor\)=' '(monitor|isGone)='
mut "M10 a missing queue line is unread in the Android 17 form" 'TestInputProbeAndroid17Format' input_probe.go \
  'g\.emptyUnsaid && connsEnded' 'connsEnded && false'
mut "M11 a dump cut off behind the gate's connection reads as empty queues" 'TestInputProbeAndroid17Format' input_probe.go \
  'g\.emptyUnsaid && connsEnded' 'g.emptyUnsaid && (connsEnded || true)'
mut "M12 a missing queue line reads as empty in the Android 14 form" 'TestInputProbeAndroid17Format' input_probe.go \
  'emptyUnsaid: m\[2\] == "isFocusMonitor"' 'emptyUnsaid: true'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
