#!/usr/bin/env bash
# test-rw-priority.sh [--mutate] -- runs rw_priority_test.go (NWP-20261211-12): on the RW lane a queued priority op
# takes the slot before a queued materializeapp, which yields to it for at most rwYieldMax; a periodic seal keeps its
# FIFO place. --mutate re-runs the cases against a COPY of the package with each part broken in turn; the checked-out
# files are never edited. Each mutant must be CONVICTED by its named test's `--- FAIL`; one that fails to apply, or
# fails to compile, counts as a failure. A comment edit (the control) must pass.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
. ./suite-report.sh
RUN=(go test -count=1 -timeout 180s -run '^TestRWPriority' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

P="$W/agent"
mkdir "$P" && cp -a . "$P" || exit 2
FILES=(rw_priority.go main.go)
fails=0
apply() { # apply <file> <python-regex> <replacement>: exactly one substitution, or exit 1
  local f
  for f in "${FILES[@]}"; do cp -f "$f" "$P/$f" || return 1; done
  python3 - "$P/$1" "$2" "$3" <<'PY'
import re, sys
p, pat, repl = sys.argv[1:4]
s = open(p).read()
if len(re.findall(pat, s, flags=re.S)) != 1: sys.exit(1)
n, k = re.subn(pat, lambda m: m.expand(repl), s, count=1, flags=re.S)
if k != 1 or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
}
mut() { # mut <label> <expected failing test> <file> <python-regex> <replacement>
  local label=$1 want=$2 res rc
  apply "$3" "$4" "$5" || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
  res=$(cd "$P" && "${RUN[@]}" 2>&1); rc=$?
  if [[ "$res" == *'build failed'* ]]; then echo "  BROKEN    $label -- the mutant did not compile"; fails=$((fails+1))
  elif [ "$rc" -ne 0 ] && [[ "$res" == *"--- FAIL: $want "* ]]; then echo "  convicted $label ($want)"
  else echo "  SURVIVED  $label -- no --- FAIL: $want"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
}
ctl() { # ctl <label> <file> <python-regex> <replacement>: an edit that changes no behaviour must PASS
  local label=$1 res rc
  apply "$2" "$3" "$4" || { echo "  INERT     $label -- the control edit did not apply"; fails=$((fails+1)); return; }
  res=$(cd "$P" && "${RUN[@]}" 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then echo "  passed    $label (control)"
  else echo "  FAILED    $label -- the control must pass"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
}

mut "M1 rwBulkOp always false" TestRWPriorityP1Order rw_priority.go \
  'return op == "materializeapp"\n' 'return false\n'
mut "M2 the rwYield call removed" TestRWPriorityP1Order main.go \
  '\t\t\trwYield\(lane, op, uid\)\n' ''
mut "M3 the yield bound ignored" TestRWPriorityP3Bounded rw_priority.go \
  'rwPrioWaiting\.Load\(\) > 0 && time\.Since\(t0\) < rwYieldMax' 'rwPrioWaiting.Load() > 0 && time.Since(t0) >= 0'
mut "M4 the Add(-1) after the acquire removed" TestRWPriorityP5Counter main.go \
  '\t\tif prio \{\n\t\t\tif rwPrioWaiting\.Add\(-1\) < 0 \{\n[^\n]*\n\t\t\t\}\n\t\t\}\n' ''
mut "M5 rwBulkOp true for odrestore" TestRWPriorityP4Classes rw_priority.go \
  'return op == "materializeapp"\n' 'return op == "materializeapp" || op == "odrestore"\n'
mut "M6 rwPriorityOp true for a periodic seal" TestRWPriorityP6PeriodicSeal rw_priority.go \
  '\tif op == "out" && kind == "" \{\n\t\treturn false\n\t\}\n' ''
ctl "C0 a comment edit" rw_priority.go \
  '// rwYieldPause is how long' '// rwYieldPause says how long'
[ "$fails" -eq 0 ] && echo "== all 6 mutations convicted, control survived" || { echo "== $fails mutation(s) or control(s) failed"; exit 1; }
