#!/usr/bin/env bash
# test-move-order.sh [--mutate] (NWP-20270106-11): the order of a move's copy, moveOrder in move_order.go. The bare
# head is the last step, and a move cut after any step and asked again gets exactly the rest. --mutate plants nine
# faults in move_order.go; each must be convicted by a --- FAIL of the test it names. A changed comment survives.
set -euo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
cp move_order.go "$W/move_order.go" || { rm -rf "$W"; exit 2; }
trap 'cp "$W/move_order.go" move_order.go; rm -rf "$W"' EXIT
. ./suite-report.sh

rc=0
out=$(go test -count=1 -run 'TestMoveOrder_' . 2>&1) || rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

bad=0
# run_mutant <label> <test that must fail, or "survives"> <old> <new>: old must be in the file exactly once.
run_mutant() {
  local label="$1" want="$2" old="$3" new="$4" rc=0 out nl=$'\n'
  if ! python3 - move_order.go "$old" "$new" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1]); s = p.read_text(encoding="utf-8")
old, new = (a.replace("\\n", "\n").replace("\\t", "\t") for a in sys.argv[2:4])
if s.count(old) != 1: raise SystemExit("the text to change is in the file %d times" % s.count(old))
p.write_text(s.replace(old, new), encoding="utf-8")
PY
  then
    echo "  BROKEN    $label -- the mutant did not apply"
    bad=1
    return 0
  fi
  out=$(go test -count=1 -run 'TestMoveOrder_' . 2>&1) || rc=$?
  cp "$W/move_order.go" move_order.go
  if [ "$want" = survives ]; then
    if [ "$rc" -eq 0 ]; then echo "  survived  $label"; return 0; fi
    echo "  BROKEN    $label -- the control failed"
    tail -n 15 <<<"$out"
    bad=1
    return 0
  fi
  if [ "$rc" -ne 0 ] && [[ "$out" != *'build failed'* ]] && [[ "$nl$out" != *"$nl--- FAIL: TestMoveOrder_$want "* ]]; then
    echo "  BROKEN    $label -- TestMoveOrder_$want did not fail"
    tail -n 15 <<<"$out"
    bad=1
    return 0
  fi
  score_mutant "$label ($want)" "$rc" "$out" || bad=1
}

run_mutant 'P1 the head goes out in manifest order' HeadIsLastForEveryHeadPosition \
  'head = append(head, ' 'refs = append(refs, '
run_mutant 'P2 the refs come before the blobs' EmptyDestination \
  'append(append(blobs, refs...), head...)' 'append(append(refs, blobs...), head...)'
run_mutant 'P3 a present blob is copied again' SkipsAndCounts \
  'w.BlobsPresent++\n\t\t\tcontinue\n' 'w.BlobsPresent++\n'
run_mutant 'P4 a "same" ref is written again' SkipsAndCounts \
  '|| r.Key == headKey\n\t\t\tcontinue\n' '|| r.Key == headKey\n'
run_mutant 'P5 a "differs" verdict is accepted' Refusals \
  'case "differs", "unreadable":' 'case "differs":\n\t\tcase "unreadable":'
run_mutant 'P6 a ref with no verdict is read as absent' Refusals \
  'if !answered {' 'if false && !answered {'
run_mutant 'P7 a blob at another size is skipped' Refusals \
  'if size != b.Size {' 'if false && size != b.Size {'
run_mutant 'P8 Done whenever the head is present' HeadPresentWithWorkLeft \
  'w.HeadPresent && len(w.Steps) == 0' 'w.HeadPresent'
run_mutant 'P9 a tombstone is skipped' TombstoneIsWrittenAndCounted \
  'w.Tombstoned++\n' 'w.Tombstoned++\n\t\t\tcontinue\n'
run_mutant 'control: a changed comment' survives \
  '// never read as absent' '// not read as absent'
[ "$bad" -eq 0 ] || { echo FAILED; exit 1; }
