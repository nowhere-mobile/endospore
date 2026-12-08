#!/usr/bin/env bash
# test-fence-seq.sh [--mutate] -- NWP-20261112-09: the publish fence's sequence fails closed (seal_fence.go). An
# unreadable or garbled `.seq` reads -1 and blocks a sampled publish, a bump is temp + rename and reports its failure,
# a lift bumps before it removes and removes nothing when it cannot bump, and an arm whose bump fails returns false.
# --mutate applies each mutant to a pristine copy of seal_fence.go (restored on exit) and requires a real `--- FAIL`:
# a mutant that does not apply, or does not compile, is a failure, never a conviction.
# NWP-20261225-09 adds the cold lock's publish fence (decided 2026-12-03): the cold lock's point of no return in
# main.go's coldLockTeardown bumps seal-fence/.coldlock-seq, pushProfile samples it (roamd's NOWHERE_COLDLOCK_SEQ, set
# once per op in nowhere_roamd.sh, wins), and a sampled publish refuses once it moved. Mutants C1-C8 run against
# pristine copies of seal_fence.go, main.go and ../vendor-common/bin/nowhere_roamd.sh, all restored by the EXIT trap.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
ROAMD=../vendor-common/bin/nowhere_roamd.sh
cp seal_fence.go "$W/sf.orig" || exit 2
cp main.go "$W/main.orig" || exit 2
cp "$ROAMD" "$W/roamd.orig" || exit 2
trap 'cp "$W/sf.orig" seal_fence.go; cp "$W/main.orig" main.go; cp "$W/roamd.orig" "$ROAMD"; rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"

RUN="TestFenceSeq|TestSealFence|TestInFlightSeal|TestSealCannot|TestDeleteArms|TestLoginLift|TestLoginLeaves|TestScopedLogin|TestColdLockPublishFence|TestColdLockStage"
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0

FAILS=0
# mutate <label> <old> <new>: replace the first <old> in a pristine copy of seal_fence.go, require a real --- FAIL
mutate() {
  local lbl="$1" old="$2" new="$3" res rc
  cp "$W/sf.orig" seal_fence.go
  if ! OLD="$old" NEW="$new" python3 -c "
import os
s = open('seal_fence.go').read()
t = s.replace(os.environ['OLD'], os.environ['NEW'], 1)
if t == s: raise SystemExit('mutant did not apply')
open('seal_fence.go','w').write(t)"; then
    echo "  INERT     $lbl -- the mutation did not apply"; FAILS=$((FAILS+1)); return
  fi
  res=$(go test -count=1 -run "TestFenceSeq" . 2>&1); rc=$?
  score_mutant "$lbl" "$rc" "$res" || FAILS=$((FAILS+1))
}
mutate "M1 an unreadable .seq reads 0" \
  'return -1 // unreadable: FAIL CLOSED' 'return 0 // unreadable: FAIL CLOSED'
mutate "M2 a .seq that does not parse reads 0" \
  'return -1 // not a decimal integer: FAIL CLOSED' 'return 0 // not a decimal integer: FAIL CLOSED'
mutate "M3 the publish check drops the -1 test" \
  'if cur < 0 || pushFenceSeq < 0 {' 'if false {'
mutate "M4 the bump writes .seq in place" \
  'return writeAtomic(filepath.Join(d, sealFenceSeqTmpName), filepath.Join(d, sealFenceSeqName), []byte(strconv.FormatInt(cur+1, 10)+"\n"))' \
  'return os.WriteFile(filepath.Join(d, sealFenceSeqName), []byte(strconv.FormatInt(cur+1, 10)+"\n"), 0o600)'
mutate "M5 the lift removes the markers before the bump" \
  $'\tif bumpSealFenceSeqLocked(d) != nil {\n\t\treturn false\n\t}\n\tremoveSealFenceMarkersLocked(d, present)\n' \
  $'\tremoveSealFenceMarkersLocked(d, present)\n\tif bumpSealFenceSeqLocked(d) != nil {\n\t\treturn false\n\t}\n'
mutate "M6 the arm ignores the bump's error" \
  $'if bumpSealFenceSeqLocked(d) != nil {\n\t\tok = false' $'if _ = bumpSealFenceSeqLocked(d); false {\n\t\tok = false'

# cmutate <label> <file> <test regex> <old> <new> [<old2> <new2>]: restore all three pristine copies, replace the
# first <old> (then <old2>) in <file>, run <test regex>, and require a real --- FAIL.
cmutate() {
  local lbl="$1" file="$2" run="$3" res rc
  shift 3
  cp "$W/sf.orig" seal_fence.go; cp "$W/main.orig" main.go; cp "$W/roamd.orig" "$ROAMD"
  if ! F="$file" python3 -c "
import os, sys
f = os.environ['F']
s = open(f).read()
a = sys.argv[1:]
for i in range(0, len(a), 2):
    t = s.replace(a[i], a[i+1], 1)
    if t == s: raise SystemExit('mutant did not apply')
    s = t
open(f, 'w').write(s)" "$@"; then
    echo "  INERT     $lbl -- the mutation did not apply"; FAILS=$((FAILS+1)); return
  fi
  res=$(go test -count=1 -run "$run" . 2>&1); rc=$?
  score_mutant "$lbl" "$rc" "$res" || FAILS=$((FAILS+1))
}
BUMP=$'\t// NWP-20261225-09: every arm that reaches here COMMITTED the lock, so move the cold-lock publish fence: a save the\n\t// daemon gave up on and that still runs publishes nothing after this (decided 2026-12-03). The RW slot is held, so\n\t// the only op that can span this point is the abandoned one; an op started later samples the new value. A failed\n\t// bump never stops the lock.\n\tif err := bumpColdLockSeq(); err != nil {\n\t\tfmt.Fprintf(os.Stderr, "[logind] cold-lock user %s: the publish fence could not be moved (%v) -- an abandoned save may still publish (NWP-20261225-09)\\n", uid, err)\n\t}\n'
CHECKB=$'\tcoldLockMu.Lock()\n\tdecidedAt = coldLockBellAt\n'
cmutate "C1 the teardown's bump removed" main.go "TestColdLockStage" "$BUMP" ''
cmutate "C2 the bump moved above Check B (a revoke bumps)" main.go "TestColdLockStage" "$BUMP" '' "$CHECKB" "$BUMP$CHECKB"
cmutate "C3 the publish check ignores the cold-lock counter" seal_fence.go "TestColdLockPublishFence" \
  'return deleteFenceMoved() || coldLockFenceMoved()' 'return deleteFenceMoved()'
cmutate "C4 pushProfile does not sample the cold-lock counter" main.go "TestColdLockPublishFence" \
  $'\tpushColdLockSeq = sampleColdLockSeq()\n' ''
cmutate "C5 an unreadable cold-lock counter reads 0 (fails open)" seal_fence.go "TestColdLockPublishFence" \
  'return fenceCounterLocked(filepath.Join(d, coldLockSeqName))' 'if n := fenceCounterLocked(filepath.Join(d, coldLockSeqName)); n >= 0 { return n }; return 0'
cmutate "C6 a cold-lock refusal says DELETED" seal_fence.go "TestColdLockPublishFence" \
  'if !sealFenceBlocks(ref) && !deleteFenceMoved() && coldLockFenceMoved() {' 'if false {'
cmutate "C7 pushProfile ignores NOWHERE_COLDLOCK_SEQ" seal_fence.go "TestColdLockPublishFence" \
  'if v, ok := os.LookupEnv("NOWHERE_COLDLOCK_SEQ"); ok {' 'if v, ok := "", false; ok {'
cmutate "C8 roamd's per-op export removed" "$ROAMD" "TestColdLockPublishFenceRoamdSamplesOncePerOp" \
  'export NOWHERE_COLDLOCK_SEQ="$_cls"' ': "$_cls"'
cp "$W/sf.orig" seal_fence.go; cp "$W/main.orig" main.go; cp "$W/roamd.orig" "$ROAMD"
[ "$FAILS" -eq 0 ] && echo "== all mutations convicted" || { echo "== $FAILS mutation(s) not convicted"; exit 1; }
