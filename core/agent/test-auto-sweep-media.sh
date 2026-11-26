#!/usr/bin/env bash
# test-auto-sweep-media.sh [--mutate] -- runs the Auto sweep tests (NWP-20261211-13: the lease start and the last end
# log mediad's landed counter as `auto sweep media: before=<n>[ during=<m>[ restarted]]`, so a report answers whether a
# Gallery landing came before the sweep's lease and was scanned at once); --mutate re-runs them against copies of
# auto_sweep.go / auto_sweep_test.go with each piece broken in turn, injected with `go test -overlay`, so the source
# tree is never edited. Each mutant must be CONVICTED by a `--- FAIL` of the test named for it; one that does not
# apply, does not compile, or fails another test only counts as a failure. The control mutant C1 must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='AutoSweep|Sweep(Defer|Live)|GetSweep'

out=$(go test -count=1 -run "$RUN_RE" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
# mkov <src> <overlay json> <old> <new> [<old2> <new2>]: writes a mutant of src (the FIRST exact match of each pair
# replaced) and the overlay that injects it. Fails when an old string is absent.
mkov() {
  local src="$1" ov="$2" m
  shift 2
  m=$(mktemp -p "$W" mut.XXXX.go) || return 1
  python3 -I - "$src" "$m" "$@" <<'PY' || return 1
import sys
src, dst, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
s = open(src).read()
for k in range(0, len(pairs), 2):
    old, new = pairs[k], pairs[k + 1]
    if old not in s:
        sys.exit(1)
    s = s.replace(old, new, 1)
open(dst, 'w').write(s)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
}
# mut <label> <want test> <src> <old> <new> [...]: the mutant must compile and be convicted by <want test>.
mut() {
  local label="$1" want="$2" src="$3" ov out rc
  shift 3
  ov=$(mktemp -p "$W" ov.XXXX.json) || { echo "  INERT     $label -- no temp file"; fails=$((fails+1)); return; }
  mkov "$src" "$ov" "$@" || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; fails=$((fails+1)); return
  fi
  out=$(go test -count=1 -overlay "$ov" -run "$RUN_RE" . 2>&1); rc=$?
  if ! score_mutant "$label" "$rc" "$out"; then fails=$((fails+1)); return; fi
  if [[ "$out" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG-TEST $label -- $want did not fail"; fails=$((fails+1))
  fi
}
# control <label> <src> <old> <new>: a harmless mutant that must compile and pass.
control() {
  local label="$1" src="$2" ov out rc
  shift 2
  ov=$(mktemp -p "$W" ov.XXXX.json) || { echo "  INERT     $label -- no temp file"; fails=$((fails+1)); return; }
  mkov "$src" "$ov" "$@" || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
  out=$(go test -count=1 -overlay "$ov" -run "$RUN_RE" . 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then echo "  survived  $label (control)"; else
    echo "  KILLED    $label -- the control mutant failed:"; tail -n 15 <<<"$out"; fails=$((fails+1))
  fi
}
S=auto_sweep.go
mut "M1 the start count always 0 (A1)" TestAutoSweepMediaStartLogsTheCount $S \
  'landed := mediaLandedCount(dest) // read outside the lock' 'landed := 0 // read outside the lock'
mut "M2 the start count re-read on a joining start (A5)" TestAutoSweepMediaOverlappingSweepsLogOnce $S \
  $'\t\tautoSweepRuns++\n' $'\t\tautoSweepLandedAtStart = landed\n\t\tautoSweepRuns++\n'
mut "M3 during not subtracted (A3)" TestAutoSweepMediaEndLogsTheLandingsDuringIt $S \
  'during := end - mediaStart' 'during := end'
mut "M4 the restarted branch dropped (A4)" TestAutoSweepMediaARestartedCounterIsMarked $S \
  'if end < mediaStart {' 'if false {'
mut "M5 the end line logged while sweeps still run (A5)" TestAutoSweepMediaOverlappingSweepsLogOnce $S \
  'mediaEnd, mediaStart := runs == 0 && !autoSweepBegan.IsZero(),' 'mediaEnd, mediaStart := !autoSweepBegan.IsZero(),'
mut "M6 the autoSweepBegan guard dropped at the end (A6)" TestAutoSweepMediaLateEndAfterASessionResetLogsNone $S \
  'mediaEnd, mediaStart := runs == 0 && !autoSweepBegan.IsZero(),' 'mediaEnd, mediaStart := runs == 0,'
mut "M7 sweepLines keeps the media line (A8, sweepEnd)" TestAutoSweepAppCountsAndTheEndSummarises auto_sweep_test.go \
  '&& !strings.Contains(l, "auto sweep media:")' ''
control "C1 a comment's wording" $S \
  '// mediad began counting again' '// mediad started its count over'
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as expected"; exit 1; }
