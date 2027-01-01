#!/usr/bin/env bash
# test-gateway-store.sh [--mutate] -- NWP-20270106-10: gateway_store.go gives a move two cap-mode stores in one process,
# a read-only source and a written destination, each behind its own gateway, and main.go's capGetMaxOpt and capSizeFrom
# take their presigned URL from the capSource they are given. NWP-20270107-14: each store keeps its own read caps, asked
# in batches (G7-G11). Runs the focused Go tests (gateway_store_test.go and the source scans of capGetMaxOpt); --mutate
# applies each mutant to a pristine copy (both files restored on exit) and requires a `--- FAIL` of the test named for
# it: a mutant that does not apply or does not compile is a failure.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
cp main.go "$W/main.go.orig" || exit 2
cp gateway_store.go "$W/gateway_store.go.orig" || exit 2
trap 'cp "$W/main.go.orig" main.go; cp "$W/gateway_store.go.orig" gateway_store.go; rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"

RUN='TestTwoStores_|TestStoreReaderHasNoWritePath|TestMoveStores_|TestCapSizeRanged|TestStoreReadErrorPathsDropOnTimeout|TestCapGetFitsTheStallBudget'
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0

FAILS=0
# mutate <label> <file> <test that convicts it, or "survives"> <python body: t is made from s>
mutate() {
  local lbl="$1" f="$2" want="$3" body="$4" o r nl=$'\n'
  cp "$W/$f.orig" "$f"
  if ! python3 -c "
import sys
f = sys.argv[1]
s = open(f).read(); t = s
$body
if t == s: raise SystemExit('mutant did not apply')
open(f, 'w').write(t)" "$f"; then
    echo "  BROKEN    $lbl -- the mutant did not apply"; FAILS=$((FAILS+1)); cp "$W/$f.orig" "$f"; return
  fi
  o=$(go test -count=1 -run "$RUN" . 2>&1); r=$?
  cp "$W/$f.orig" "$f"
  if [ "$want" = survives ]; then
    if [ "$r" -eq 0 ] && [[ "$nl$o" == *"${nl}ok"[[:space:]]* ]]; then echo "  survived  $lbl"; return; fi
    echo "  BROKEN    $lbl -- the control did not survive"; tail -n 15 <<<"$o"; FAILS=$((FAILS+1)); return
  fi
  score_mutant "$lbl" "$r" "$o" || { FAILS=$((FAILS+1)); return; }
  # A panic ends the run at the first bad check, so the checks after it never judge the mutant.
  if [[ "$nl$o" == *"${nl}panic: "* ]]; then
    echo "  BROKEN    $lbl -- a test panicked"; tail -n 15 <<<"$o"; FAILS=$((FAILS+1)); return
  fi
  if [[ "$nl$o" != *"${nl}--- FAIL: $want "* ]]; then
    echo "  BROKEN    $lbl -- convicted, but not by $want"; FAILS=$((FAILS+1))
  fi
}

echo "== mutations =="
mutate "G1: a named store's readURL asks the process gateway" gateway_store.go TestTwoStores_ReadsGoOnlyToTheSource "
t = s.replace('u, err := s.gw.readCap(key)', 'u, err := capReadURL(key)', 1)"
mutate "G2: capGetMaxOpt ignores src" main.go TestTwoStores_ReadsGoOnlyToTheSource "
t = s.replace('u, uerr := src.readURL(key)', 'u, uerr := capReadURL(key)', 1)"
mutate "G3: capSizeFrom ignores src" main.go TestTwoStores_ReadsGoOnlyToTheSource "
t = s.replace('u, err := src.readURL(key)', 'u, err := capReadURL(key)', 1)"
mutate "G4: put's refresh mints at the process gateway" gateway_store.go TestTwoStores_RemintGoesToTheDestination "
t = s.replace('return w.mint(key, profile, prior, bodySum(data))', 'return newGatewayClient(os.Getenv(\"GATEWAY_URL\"), gwDefault).writeCapBound(key, profile, prior, bodySum(data))', 1)
if t != s: t = t.replace('\t\"errors\"\n', '\t\"errors\"\n\t\"os\"\n', 1)"
mutate "G5: moveStores accepts one gateway twice" gateway_store.go TestMoveStores_RefusesOneGatewayTwice "
t = s.replace('if srcURL == dstURL {', 'if false {', 1)"
mutate "G6: mint is declared on storeReader" gateway_store.go TestStoreReaderHasNoWritePath "
t = s.replace('func (w storeWriter) mint(', 'func (w storeReader) mint(', 1)
if t != s: t = t.replace('return w.gw.writeCapBound(', 'return w.src.(*gatewayStore).gw.writeCapBound(', 1)"
mutate "G7: every named store shares one map" gateway_store.go TestTwoStores_EachStoreKeepsItsOwnCaps "
t = s.replace('caps: map[string]capEntry{}}', 'caps: sharedCaps}', 1)
if t != s: t += '\nvar sharedCaps = map[string]capEntry{}\n'"
mutate "G8: invalidate does nothing" gateway_store.go TestTwoStores_StaleCapAfterAPrefetchIsAskedAgain "
t = s.replace('\tdelete(s.caps, key)\n', '', 1)"
mutate "G9: a cap's expiry is not looked at" gateway_store.go TestTwoStores_ExpiredCapIsAskedAgain "
t = s.replace('if ok && time.Now().Before(e.exp) {', 'if ok {', 1)"
mutate "G10: a failed batch is passed over and the prefetch reports true" gateway_store.go TestTwoStores_FailedBatchFallsBack "
t = s.replace('len(caps) == 0 {\n\t\t\treturn false\n', 'len(caps) == 0 {\n\t\t\tcontinue\n', 1)"
mutate "G11: a prefetched cap is kept for its whole life" gateway_store.go TestTwoStores_ExpiredCapIsAskedAgain "
t = s.replace('now.Add(life * 3 / 4)', 'now.Add(life)', 1)"
mutate "control: a comment changed" gateway_store.go survives "
t = s.replace('// storeReader reads one store.', '// storeReader reads a single store.', 1)"
[ "$FAILS" = 0 ] || { echo "$FAILS mutant(s) not scored as listed"; exit 1; }
echo "11 mutants convicted, the control survived"
