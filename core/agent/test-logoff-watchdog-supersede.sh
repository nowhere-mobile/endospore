#!/usr/bin/env bash
# test-logoff-watchdog-supersede.sh [--mutate] -- runs the TestLogoffWatchdog_* cases of logoff_cutoff_test.go
# (NWP-20261017-12) and the TestCutoffTimeline_* cases of cutoff_timeline_test.go (NWP-20261229-18: the timeline the
# TestLogoffCutoff_AVerdictAfterARetryClaimedIsNotActedOn prints on failure; that test itself is NOT run here, so a
# failure of it never counts as a main.go mutant convicted). --mutate re-runs them with each guard or mark broken in turn:
# M1-M4 in main.go, T1-T4 in the recorder and the stand-in roamd. Every file a mutant touches is copied first and
# restored after each mutant and on exit. Each mutant must be CONVICTED (a --- FAIL); one that fails to apply or to
# compile is a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run 'TestLogoffWatchdog_|TestCutoffTimeline_' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

W=$(mktemp -d) || exit 2
saved=() # every file a mutant touched; its pristine copy is "$W/<file>"
trap 'for f in "${saved[@]}"; do cp -f "$W/$f" "$f"; done; rm -rf "$W"' EXIT
fails=0
mut() { # mut <label> <file> <python-regex pattern> <replacement>: the pattern must match exactly once
  local label="$1" file="$2" res mrc
  if [ ! -e "$W/$file" ]; then
    cp "$file" "$W/$file" || { echo "  INERT     $label -- could not copy $file"; fails=$((fails+1)); return; }
    saved+=("$file")
  fi
  if ! python3 - "$file" "$3" "$4" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
if len(re.findall(pat,s,flags=re.S))!=1: sys.exit(1)
open(p,'w').write(re.sub(pat,rep,s,count=1,flags=re.S))
PY
  then
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1))
    cp -f "$W/$file" "$file"
    return
  fi
  res=$("${RUN[@]}" 2>&1); mrc=$?
  score_mutant "$label" "$mrc" "$res" || fails=$((fails+1))
  cp -f "$W/$file" "$file"
}
mut "M1 the unstick re-check removed" main.go '(pendingReapMu\.Lock\(\)\n\t\t\tif )logoffSuperseded\(uid, logoffClaim\)( \{ // NWP-20261017-12)' '\1false\2'
mut "M2 return becomes continue on the tick check" main.go '(if superseded \{\n\t\t\t\tfmt\.Fprintf\(os\.Stderr, "\[logind\] logoff stall watchdog: superseded by a retry, exiting\\n"\)\n\t\t\t\t)return' '\1continue'
mut "M3 the tick supersede check removed" main.go 'superseded := logoffSuperseded\(uid, logoffClaim\)' 'superseded := false'
mut "M4 the tick check asks with the wrong claim" main.go 'superseded := logoffSuperseded\(uid, logoffClaim\)' 'superseded := logoffSuperseded(uid, logoffClaim+1)'
mut "T1 the timeline dump ignores Failed()" cutoff_timeline_test.go 'if !tb\.Failed\(\) \{' 'if false {'
mut "T2 String() drops the last event" cutoff_timeline_test.go 'range tl\.events \{' 'range tl.events[:max(len(tl.events)-1, 0)] {'
mut "T3 the hand-over mark removed" logoff_cutoff_test.go '\n\t+tl\.mark\("handed %s#%d", op, n\)' ''
mut "T4 the beat-stop mark removed" logoff_cutoff_test.go '\n\t+tl\.mark\("beat stops at %s", beatUntil\)' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
