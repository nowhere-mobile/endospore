#!/usr/bin/env bash
# test-heat-trace.sh [--mutate] -- runs heat_trace_test.go (NWP-20261227-21): HEAT-TRACE writes one validated line of
# the thermal status over an Auto sweep or an after-gate restore to login.log, refuses anything but
# "<sweep|lander> <start> <peak> <end> <secs> <hot>" with a status of -1..6 and a peak not below the start or the end,
# and never waits on sessionMu. --mutate breaks heat_trace.go / main.go on a copy of the package. Each mutant must be
# CONVICTED by the named test's `--- FAIL`; one that fails to apply, or to compile, is a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" || exit 2
export TMPDIR="$W" GOTMPDIR="$W/gotmp"
RUN=(go test -count=1 -run 'TestHeatTrace' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

HEAT=heat_trace.go
MAIN=main.go
cp -a . "$W/agent" || exit 2
cd "$W/agent" || exit 2
cp "$HEAT" "$W/$HEAT.orig" || exit 2
cp "$MAIN" "$W/$MAIN.orig" || exit 2
fails=0
# mut <label> <file> <python-regex> <replacement> <convicting test>
mut() {
  local label="$1" file="$2" pat="$3" rep="$4" want="$5" res
  if ! python3 - "$file" "$pat" "$rep" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
  then
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return
  fi
  res=$("${RUN[@]}" 2>&1)
  if [[ "$res" == *'[build failed]'* ]]; then echo "  BROKEN    $label -- did not compile"; fails=$((fails+1))
  elif [[ "$res" == *"--- FAIL: $want"* ]]; then echo "  convicted $label by $want"
  else echo "  SURVIVED  $label -- no --- FAIL: $want"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
  cp -f "$W/$HEAT.orig" "$HEAT"; cp -f "$W/$MAIN.orig" "$MAIN"
}
mut "G1 the peak check removed" "$HEAT" 'if h\.peak < h\.start \|\| h\.peak < h\.end \{' 'if false {' TestHeatTraceRefusesBadLines
mut "G2 the word array off by one" "$HEAT" '\[8\]string\{"unknown", "none", "light", "moderate", "severe", "critical", "emergency", "shutdown"\}' \
  '[8]string{"none", "light", "moderate", "severe", "critical", "emergency", "shutdown", "unknown"}' TestHeatTraceLogsEveryStatus
mut "G3 the verb out of concurrentSafeCmd" "$MAIN" '\t\t"HEAT-TRACE",\n' '' TestHeatTraceIsConcurrentSafe
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
