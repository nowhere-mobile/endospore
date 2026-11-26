#!/usr/bin/env bash
# test-sweep-pass.sh [--mutate] -- runs the SWEEP-PASS / GET-SWEEP-PASS tests (NWP-20261216-05: the gate's kick
# check asks how long ago the last sweep pass began, because GET-SWEEP cannot tell a start that never ran from a
# pass that found nothing to do); --mutate re-runs them against copies of auto_sweep.go and main.go with each piece
# broken in turn, injected with `go test -overlay`, so the source tree is never edited. Each mutant must be CONVICTED
# by a `--- FAIL` of the test named for it; one that does not apply, does not compile, or fails another test only
# counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='SweepPass|TestConcurrentSafeCmd'

out=$(go test -count=1 -run "$RUN_RE" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <want test> <file> <old> <new>: replaces the FIRST exact match of old in file
  local label="$1" want="$2" src="$3" m ov out rc
  shift 3
  m=$(mktemp -p "$W" mut.XXXX.go) && ov=$(mktemp -p "$W" ov.XXXX.json) || { echo "  INERT     $label -- no temp file"; fails=$((fails+1)); return; }
  python3 -I - "$src" "$m" "$@" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src).read()
if old not in s:
    sys.exit(1)
open(dst, 'w').write(s.replace(old, new, 1))
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; fails=$((fails+1)); return
  fi
  out=$(go test -count=1 -overlay "$ov" -run "$RUN_RE" . 2>&1); rc=$?
  if ! score_mutant "$label" "$rc" "$out"; then fails=$((fails+1)); return; fi
  if [[ "$out" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG-TEST $label -- $want did not fail"; fails=$((fails+1))
  fi
}
mut "G1 SWEEP-PASS dropped from the lock-free allowlist" TestSweepPassLockFree main.go \
  '"SWEEP-PASS", "GET-SWEEP-PASS",' '"GET-SWEEP-PASS",'
mut "G2 the session reset not clearing the pass" TestSweepPassSessionReset auto_sweep.go \
  'if at.IsZero() || atEpoch != epoch {' 'if at.IsZero() {'
mut "G3 SWEEP-PASS records nothing" TestSweepPassRecorded auto_sweep.go \
  'sweepPassAt, sweepPassEpoch = now, odWindowEpoch' '_ = now'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
