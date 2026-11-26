#!/usr/bin/env bash
# test-media-after-gate-all.sh [--mutate] -- runs media_after_gate_all_test.go (NWP-20261217-01, backlog "All of shared
# storage restores after the gate, not only the six user-media folders ...", docs/product-decisions.md 2026-11-22,
# docs/media-after-gate.md §2): the widened split behind NOWHERE_MEDIA_AFTER_GATE_ALL, the rule recorded in the
# after-gate marker and read from it by the seal and the lander. --mutate re-runs the tests against a COPY of the
# package with one piece of the rule broken in turn. Each mutant must be CONVICTED by a `--- FAIL`; one that fails to
# apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run 'TestMediaAfterGateAll' .)

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

P="$W/pkg"; mkdir -p "$P" || exit 2
cp ./*.go go.mod go.sum "$P"/ && cp -r blindrsa third_party "$P"/ || exit 2
fails=0
# mut <label> <file> <python-regex> <replacement>: apply to the copy, run the suite there, then restore the file.
mut() {
  local label="$1" f="$2" res rc
  cp "$P/$f" "$W/orig.go" || exit 2
  if python3 - "$P/$f" "$3" "$4" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or len(re.findall(pat,s,flags=re.S))!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  then
    res=$(cd "$P" && "${RUN[@]}" 2>&1); rc=$?
    score_mutant "$label" "$rc" "$res" || fails=$((fails+1))
  else
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1))
  fi
  cp "$W/orig.go" "$P/$f"
}
# Convicted by (a) TestMediaAfterGateAll_A_WideSplitMovesSharedStorage.
mut "W1 the !all && term is dropped: the widened rule is Q106's (convicted by A)" media_after_gate.go \
  '\(!all && !isUserMediaRel\(rel\)\)' '(!isUserMediaRel(rel))'
# Convicted by (d) TestMediaAfterGateAll_D_MarkerRecordsTheRule.
mut "W2 the marker suffix is not written (convicted by D)" media_after_gate.go \
  'marker, rule = restoredHead\+" "\+aftergateRuleAll, aftergateRuleAll' 'marker, rule = restoredHead, aftergateRuleAll'
# Convicted by (e) TestMediaAfterGateAll_E_MarkerReaders.
mut "W3 aftergateAll reads an unreadable marker as narrow (convicted by E)" media_after_gate.go \
  'drops nothing\.\n\t\treturn !errors\.Is\(err, fs\.ErrNotExist\)' 'drops nothing.\n\t\treturn false'
# Convicted by (f) TestMediaAfterGateAll_F_SealCarriesByTheMarkersRule/all.
mut "W4 the seal passes the narrow rule (convicted by F)" main.go \
  'unlandedBackground\(restoredM, landedPre, aftergateAll\(rcptRef\)\)' 'unlandedBackground(restoredM, landedPre, false)'
# Convicted by (h) TestMediaAfterGateAll_H_StartReadsTheMarker.
mut "W5 startBgLander does not set in.all (convicted by H)" media_lander_run.go \
  ', all: aftergateAll\(ref\)\}\)' '})'
# Convicted by (b) TestMediaAfterGateAll_B_ForbiddenStaysPreGate (and (a)).
mut "W6 mediaDeferForbidden is dropped from bgSplitRule (convicted by B)" media_after_gate.go \
  ' \|\| mediaDeferForbidden\(rel\)' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
