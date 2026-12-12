#!/usr/bin/env bash
# test-landing-card.sh [--mutate] -- runs landing_card_test.go (NWP-20261227-30): LANDING-CARD writes one validated
# line of a landing-card decision to login.log (a code of the closed set, rows 0..9999, chooser up 0..86400 s),
# refuses anything else, and never waits on sessionMu. --mutate breaks landing_card.go / main.go on a copy of the
# package. Each mutant must be CONVICTED by the named test's `--- FAIL`; one that fails to apply, or to compile, is a
# failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" || exit 2
export TMPDIR="$W" GOTMPDIR="$W/gotmp"
RUN=(go test -count=1 -run 'TestLandingCard' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

CARD=landing_card.go
MAIN=main.go
cp -a . "$W/agent" || exit 2
cd "$W/agent" || exit 2
cp "$CARD" "$W/$CARD.orig" || exit 2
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
  cp -f "$W/$CARD.orig" "$CARD"; cp -f "$W/$MAIN.orig" "$MAIN"
}
mut "G1 a code dropped from the array" "$CARD" '"no-serial", "stamp-equal", ' '"no-serial", ' TestLandingCardLogsEveryCode
mut "G2 the rows bound widened to 99999" "$CARD" 'sweepAppNum\(f\[1\], 5, 0, 9999\)' 'sweepAppNum(f[1], 5, 0, 99999)' TestLandingCardRefusesBadLines
mut "G3 the verb out of concurrentSafeCmd" "$MAIN" '\t\t"LANDING-CARD",\n' '' TestLandingCardIsConcurrentSafe
mut "G4 the proc_s bound widened to 999999" "$CARD" 'sweepAppNum\(f\[2\], 6, 0, 86400\)' 'sweepAppNum(f[2], 6, 0, 999999)' TestLandingCardRefusesBadLines
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
