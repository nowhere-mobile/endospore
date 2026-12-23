#!/usr/bin/env bash
# test-claim-labels.sh [--mutate] -- runs claim_labels_test.go (NWP-20261125-06, h54 #1; backlog row "The unit label
# embeds the unit id, so the device-naming rule decided in `NWP-20260912-01` cannot ship") with the claim tests it must
# not break. --mutate re-runs them with each part of the holder-label rule broken in turn (app_claim.go, main.go
# or converge_retry.go), restoring each file on exit. Each mutant must be CONVICTED (a real `--- FAIL`); one that fails
# to apply, or fails to compile, counts as a failure; a mutant that names a test must fail THAT test. NWP-20270102-20
# adds the remote release request tests (release_request_test.go, TestReleaseReq) and mutants R1-R11 of that index (R7: the list
# parse; R8: the report after a landed retry; R9: the report's own clock; R10-R11: a converge retry rebuilds this
# unit's asks from the local list, converge_retry.go and main.go). The task's "the seed ignores labels" mutant has no
# target: the moderator ruling of 2026-11-03 keeps the sign-in seed two columns, and TestClaimLabels_SeedStaysTwoColumns
# pins that.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
export TMPDIR="$W" GOTMPDIR="$W"
cp main.go "$W/main.go.orig"
cp app_claim.go "$W/app_claim.go.orig"
cp converge_retry.go "$W/converge_retry.go.orig"
trap 'cp -f "$W/main.go.orig" main.go; cp -f "$W/app_claim.go.orig" app_claim.go; cp -f "$W/converge_retry.go.orig" converge_retry.go; rm -rf "$W"' EXIT
RUN=(go test -count=1 -run 'TestClaimLabels_|TestClaimsSeed|TestClaims_AScopedSeal|TestWriteClaimsOut|TestReleaseReq' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <file> <python-regex pattern> <replacement> [<test that must fail>]
  local label="$1" file="$2" want="${5:-}" mout mrc
  python3 - "$file" "$3" "$4" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
  mout=$("${RUN[@]}" 2>&1); mrc=$?
  if ! score_mutant "$label" "$mrc" "$mout"; then fails=$((fails+1))
  elif [ -n "$want" ] && [[ "$mout" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG     $label -- no --- FAIL: $want"; fails=$((fails+1))
  fi
  cp -f "$W/$file.orig" "$file"
}
mut "M1 another unit's label is carried after its claims lapse" app_claim.go \
  'if u != unit && holds\[u\] \{' \
  'if u != unit {'
mut "M2 this unit's label is kept while it holds nothing" app_claim.go \
  'if holds\[unit\] && validDeviceLabel\(label\) \{' \
  'if validDeviceLabel(label) {'
mut "M3 the != own compare dropped" app_claim.go \
  'if t := strings\.TrimSpace\(l\); t != own \{' \
  'if t := strings.TrimSpace(l); t != "" {'
mut "M4 a scoped seal writes the labels" main.go \
  '(\n\tnewM := chunkManifest\{)' \
  '\n\tif labelsIdx == nil {\n\t\tlabelsIdx = map[string]string{claimUnit: deviceLabel()}\n\t}\1'
mut "M5 the seal writes no names" main.go \
  'holderNames\(labelsIdx, ownLabel\)\)' \
  'nil)'
R=TestReleaseReq_
mut "R1 a lapsed request is kept" app_claim.go \
  '\t\tif !r\.live\(now\) \{\n\t\t\tcontinue // rule 1: lapsed, whoever made it\n\t\t\}\n' \
  '' "${R}ALapsedRequestIsDroppedWhoeverMadeIt"
mut "R2 another unit's request is dropped" app_claim.go \
  'out\[pkg\] = r // rule 2' \
  '_, _ = pkg, r // rule 2' "${R}AnotherUnitsLiveRequestIsCarriedVerbatim"
mut "R3a the seal refreshes the ask time (the time kept)" app_claim.go \
  'r := releaseReq\{Unit: unit, At: at\}' \
  'r := releaseReq{Unit: unit, At: now + 0*at}' "${R}AnAskIsPublishedWithItsOwnTimeAndKeepsIt"
mut "R3b the seal refreshes the ask time (a lapsed ask fires)" app_claim.go \
  'r := releaseReq\{Unit: unit, At: at\}' \
  'r := releaseReq{Unit: unit, At: now + 0*at}' "${R}AnAskOlderThanTheTTLIsNotPublished"
mut "R4 an ask needs no other holder" app_claim.go \
  'if c, held := claims\[pkg\]; !held \|\| c\.Unit == unit \|\| !c\.live\(now\) \{' \
  'if c, held := claims[pkg]; false && (!held || c.Unit == unit || !c.live(now)) {' "${R}AnAskNeedsALiveClaimByAnotherUnit"
mut "R5 the empty request file is not written" app_claim.go \
  '(\tasks := releaseAsksFor\(m, claims, unit, now\)\n)' \
  '\1\tif len(asks) == 0 {\n\t\treturn\n\t}\n' "${R}OutFileListsOnlyOtherUnitsAsksForOurClaims"
mut "R6 a scoped seal writes the request file" main.go \
  '\t\tif asksReport == nil \{\n\t\t\treturn\n\t\t\}\n' \
  '\t\tif asksReport == nil {\n\t\t\tasksReport = func(m chunkManifest) { writeReleaseAsksOut(m.Asks, m.Claims, deviceUnitID(), time.Now().Unix()) }\n\t\t}\n' "${R}AScopedSealPublishesNoAsksAndLeavesTheFileAlone"
mut "R7 the parse trims the whole line" app_claim.go \
  'ln = strings\.TrimSuffix\(ln, "\\r"\)' \
  'ln = strings.TrimSpace(ln)' "${R}FileAsksRejectsPaddedFields"
mut "R8 the report reads the walked manifest after a landed retry" main.go \
  'm = \*cvRun\.landed' \
  '_ = cvRun.landed' "${R}AWithdrawalThroughALandedRetryLeavesNoRequest"
mut "R9 the report reuses the clock read before publication" main.go \
  'now := releaseClock\(\)\n(\t+fmt\.Println\(asksLogLine)' \
  'now := relNow\n\1' "${R}ARequestThatLapsesDuringTheSealIsNotReported"
mut "R10 the retry rebuilds asks from the walked manifest" converge_retry.go \
  'convergeRetakeAsks\(c\.plan\.scope, rm, rt\.m\.Claims, unit, c\.asks, now\)' \
  'convergeRetakeAsks(c.plan.scope, rm, rt.m.Claims, unit, func() map[string]int64 { o := map[string]int64{}; for p, q := range rt.m.Asks { if q.Unit == unit { o[p] = q.At } }; return o }(), now)' "${R}RetryAfterFirstAskerWithdraws"
mut "R11 the vault seal hands the retry no local asks" main.go \
  'val: vh, vault: true, asks: relAsks\}' \
  'val: vh, vault: true}' "${R}ARetryPublishesAnAskTheFirstAttemptLost"
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
