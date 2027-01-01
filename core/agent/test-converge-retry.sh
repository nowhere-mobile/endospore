#!/usr/bin/env bash
# test-converge-retry.sh [--mutate] -- runs the converge retry tests under -race (NWP-20261211-01, slice 1c of
# docs/multi-device-convergence.md: a converge round refused at the PUT re-reads the head and re-runs only the verdict
# and the manifest, at most three retries with a randomised backoff, and the base advances only on a read-back);
# --mutate re-runs them against copies of converge_retry.go with each piece broken in turn, injected with
# `go test -overlay`, so the source tree is never edited. Each mutant must be CONVICTED by a `--- FAIL` of the test
# named for it; one that does not apply, does not compile, or fails another test only counts as a failure.
#
# --baseline [<rev>] (default origin/main) runs the same tests against the base revision's code instead: its
# converge.go and main.go, with testdata/converge-retry-baseline.go.txt overlaid as converge_retry.go (the names the
# tests call, with the base's behaviour: no retry). It must compile, and every listed test must give an ASSERTION
# `--- FAIL`; the two controls (Off, ReadBack/kept) pin behaviour the base already has and must pass.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='ConvergeRetry'

if [ "${1:-}" = --baseline ]; then
  rev="${2:-origin/main}"
  git cat-file -e "$rev^{commit}" 2>/dev/null || { echo "== baseline: no revision $rev"; exit 2; }
  ov=$(mktemp -p "$W" base.XXXX.json) || exit 2
  repl='' f='' local_copy=''
  for f in $(git diff --name-only "$rev" -- . | sed -n 's|^core/agent/||p' | grep '\.go$' | grep -v '_test\.go$'); do
    local_copy=$(mktemp -p "$W" base.XXXX.go) || exit 2
    if git cat-file -e "$rev:core/agent/$f" 2>/dev/null; then
      git show "$rev:core/agent/$f" >"$local_copy" || exit 2
    elif [ "$f" = converge_retry.go ]; then
      cp testdata/converge-retry-baseline.go.txt "$local_copy" || exit 2
    else
      echo "== baseline: $f is new and has no adapter"; exit 2
    fi
    repl="$repl${repl:+,}\"$PWD/$f\":\"$local_copy\""
  done
  printf '{"Replace":{%s}}\n' "$repl" >"$ov"
  out=$(go test -count=1 -overlay "$ov" -run "$RUN_RE" -v . 2>&1)
  if [[ "$out" == *"[build failed]"* || "$out" == *"[setup failed]"* ]]; then
    echo "== baseline: the tests do not compile against $rev"; head -20 <<<"$out"; exit 1
  fi
  bad=0
  for t in TestConvergeRetryNWriters/N=4 TestConvergeRetryNWriters/N=6 TestConvergeRetryBackoff TestConvergeRetryLands \
           TestConvergeRetryPinned TestConvergeRetryGivesUp TestConvergeRetryNotStale TestConvergeRetryVaultFields \
           TestConvergeRetryReadBack/overwritten TestConvergeRetryCapMode TestConvergeRetryTerminal \
           TestConvergeRetryDeleted TestConvergeRetryClaims TestConvergeRetryAppsMerge TestConvergeRetryApps \
           TestConvergeRetryAppsAbsent TestConvergeRetryAppsIndex TestConvergeRetryUploadsOnlyIndexChunks \
           TestConvergeRetrySkewed/published TestConvergeRetrySkewRecord/confirmed TestConvergeRetryWinner \
           TestConvergeRetryWinnerNoWalkedLabels; do
    if [[ "$out" == *"--- FAIL: $t "* ]]; then echo "  FAILS ON BASE  $t"; else echo "  PASSES ON BASE $t"; bad=$((bad+1)); fi
  done
  for t in TestConvergeRetryOff/mode= TestConvergeRetryOff/mode=measure TestConvergeRetryReadBack/kept; do
    if [[ "$out" == *"--- PASS: $t "* ]]; then echo "  CONTROL PASSES $t"; else echo "  CONTROL FAILS  $t"; bad=$((bad+1)); fi
  done
  [ "$bad" -eq 0 ] && { echo "== baseline: every new assertion fails against $rev"; exit 0; }
  echo "== baseline: $bad test(s) not as expected against $rev"; exit 1
fi

out=$(go test -count=1 -race -run "$RUN_RE" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
# NWP-20261220-22: MUTJOBS=<n> (default 1, the serial run) judges n mutants at once through ci/mutjobs.sh. Each mutant
# has its own overlay, so the judges share nothing; the parent builds them in order and the verdicts print in that order.
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
judge() { # judge <label> <want test> <overlay>: one mutant's verdict, run as a job by mj_run; 0 only for a conviction
  local label="$1" want="$2" ov="$3" out rc
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; return 1
  fi
  out=$(go test -count=1 -race -overlay "$ov" -run "$RUN_RE" -v . 2>&1); rc=$?
  score_mutant "$label" "$rc" "$out" || return 1
  if [[ "$out" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG-TEST $label -- $want did not fail"; return 1
  fi
}
mut() { # mut <label> <want test> <old> <new>: replaces the FIRST exact match in converge_retry.go
  local label="$1" want="$2" src=converge_retry.go m ov
  shift 2
  m=$(mktemp -p "$W" mut.XXXX.go) && ov=$(mktemp -p "$W" ov.XXXX.json) || { mj_now "  INERT     $label -- no temp file" 1; return; }
  python3 -I - "$src" "$m" "$@" <<'PY' || { mj_now "  INERT     $label -- the mutation did not apply" 1; return; }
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
  mj_run "$label" judge "$label" "$want" "$ov"
}
mut "R1 no retry" TestConvergeRetryLands \
  'for k := 1; k <= convergeRetries; k++ {' 'for k := 1; k <= 0; k++ {'
mut "R1 no retry (the model)" TestConvergeRetryNWriters/N=4 \
  'for k := 1; k <= convergeRetries; k++ {' 'for k := 1; k <= 0; k++ {'
mut "R2 retries 3 -> 1" TestConvergeRetryNWriters/N=4 \
  'const convergeRetries = 3' 'const convergeRetries = 1'
mut "R3 a fence refusal retried" TestConvergeRetryNotStale \
  'if !stale || fence {' 'if !stale || (fence && false) {'
mut "R4 base advanced without the read-back" TestConvergeRetryReadBack/overwritten \
  'err != nil || !ok || string(got) != val {' 'err != nil || !ok || (string(got) != val && false) {'
mut "R5 the retry re-uploads walked chunks" TestConvergeRetryCapMode \
  'mj, _ := json.Marshal(rt.m)' 'for _, ch := range c.walked.Chunks { capBufferPut("blob/"+ch, getBlob(c.base, ch)) }; mj, _ := json.Marshal(rt.m)'
mut "R6 expectRef not re-armed on a retry" TestConvergeRetryGivesUp \
  'expectRef(headKey(c.base, c.profile, c.pass), h)' 'disarmExpect(headKey(c.base, c.profile, c.pass))'
mut "R7 backoff not randomised" TestConvergeRetryBackoff \
  'ms := (250 + 750*convergeRand()) * float64(k)' 'ms := (250 + 375) * float64(k)'
mut "R8 a flip not pinned" TestConvergeRetryPinned \
  'c.plan.pin(rt.pin, judged)' '_, _ = rt.pin, judged'
mut "R9 off retries" TestConvergeRetryOff \
  'convergeMode() != cvOn || c.plan == nil || !c.plan.apply' 'c.plan == nil'
mut "R10 the retry signs the walked v" TestConvergeRetryVaultFields \
  'getHeadBlob(c.base, h)' 'getHeadBlob(c.base, c.val)'
mut "R11 a deleted head retried" TestConvergeRetryDeleted \
  'if !ok || h == "" || profileDeleted(c.base, c.profile, c.pass) {' 'if !ok {'
mut "R12 the walked claims kept" TestConvergeRetryClaims \
  'm.Claims, _ = claimsToPublish(rm.Claims, unit, held, now)' '_ = held'
mut "R13 a moved app refused" TestConvergeRetryApps \
  'case inW == inO && wd == od: // only the re-read head moved it' 'case inW == inO && wd == od && false:'
mut "R14 a terminal refusal retried" TestConvergeRetryTerminal \
  'return cpTerminal // a fence, a guard or a stop: the refusal stands as it is' 'return cpStale'
mut "R15 an app's absence read as a deletion" TestConvergeRetryAppsAbsent \
  'case !inR && !gone:' 'case !inR && !gone && false:'
mut "R16 a merged index refused" TestConvergeRetryAppsIndex \
  'idxNew = true // each side' 'return out, false // each side'
mut "R17 the retry re-uploads one walked data chunk" TestConvergeRetryUploadsOnlyIndexChunks \
  'mj, _ := json.Marshal(rt.m)' 'for i, ch := range c.walked.Chunks { if r := c.walked.Ess[appManifestRel]; i < r.S || i >= r.E { capBufferPut("blob/"+ch, getBlob(c.base, ch)); break } }; mj, _ := json.Marshal(rt.m)'
mut "R18 a skew counted without a confirmed publish" TestConvergeRetrySkewed/unpublished \
  'if pub[u] {' 'if scope != "" && pub != nil {'
mut "R19 a confirmed publish not recorded" TestConvergeRetrySkewRecord/confirmed \
  'convergeNotePublished(c.plan.bare, c.pass, c.plan.scope, c.local, m)' '_ = m'
mut "R20 a held base recorded as published" TestConvergeRetrySkewRecord/held \
  'if confirmed && c.plan != nil {' 'if (confirmed || true) && c.plan != nil {'
mut "R21 a flipped unit keeps the walked winner" TestConvergeRetryWinner \
  'delete(by, u)
		if w, has := remote.PkgBy[u]; has {' 'if w, has := remote.PkgBy[u]; has && false {'
mut "R22 a flipped unit's winner dropped when the walk has no labels" TestConvergeRetryWinnerNoWalkedLabels \
  'if w, has := remote.PkgBy[u]; has {' 'if w, has := remote.PkgBy[u]; has && walked.PkgBy != nil {'
mut "RR1 the retry publishes the head alone (the recovery ref keeps B's head)" TestConvergeRetryRecoveryRef \
  'putRef(c.base, pv.RecoveryRef, v)' ''
mut "RR2 the retry publishes the re-read head at the recovery ref" TestConvergeRetryRecoveryRef \
  'putRef(c.base, pv.RecoveryRef, v)' 'putRef(c.base, pv.RecoveryRef, h)'
mj_drain; fails=$((fails + MJ_FAILS))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
