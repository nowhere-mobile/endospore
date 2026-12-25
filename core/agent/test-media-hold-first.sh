#!/usr/bin/env bash
# test-media-hold-first.sh [--mutate] -- runs media_hold_first_test.go (NWP-20261218-01, backlog "All of shared storage
# restores after the gate, not only the six user-media folders ...", the 2026-11-23 decision, option (a)): the lander
# lands the packages named in $STATE/media.holdfirst first, and publishes in $STATE/media.holdpending each one's count of
# rels whose file is not present, in the hold or at the canonical path. NWP-20261223-24 (backlog "An On-demand app's
# hand-back waits with no end when a file of the app cannot be put in its hold ..."): case L, a held rel whose folder
# the hold lacks still reaches 0, and case M, a rel on a volume with no hold stays counted and is not fetched.
# --mutate re-runs the named test against a COPY of the package with one rule broken in turn. Each mutant must be
# CONVICTED by a `--- FAIL`; one that fails to apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run 'TestMediaHoldFirst' .)

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

P="$W/pkg"; mkdir -p "$P" || exit 2
cp ./*.go go.mod go.sum "$P"/ && cp -r blindrsa third_party "$P"/ || exit 2
fails=0
# mut <label> <file> <test> <python-regex> <replacement>: apply to the copy, run <test> there, then restore the file.
mut() {
  local label="$1" f="$2" t="$3" res rc
  cp "$P/$f" "$W/orig.go" || exit 2
  if python3 - "$P/$f" "$4" "$5" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or len(re.findall(pat,s,flags=re.S))!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  then
    res=$(cd "$P" && go test -count=1 -run "^${t}\$" . 2>&1); rc=$?
    score_mutant "$label" "$rc" "$res" || fails=$((fails+1))
  else
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1))
  fi
  cp "$W/orig.go" "$P/$f"
}
L=media_lander.go
H=media_hold_first.go
mut "M1 the request is ignored (A: the landing order)" $L \
  TestMediaHoldFirst_A_ARequestedAppLandsFirst \
  'rel, byPkg := q\.take\(req\)' 'rel, byPkg := q.take(nil)'
mut "M2 a pending rel is reported as 0 (B: media.holdpending before the first fetch)" $H \
  TestMediaHoldFirst_B_HeldIsDoneWhileStillUnsettled \
  '\t+n\+\+\n\t+b \+= h\.m\.Ess\[rel\]\.Size\n' ''
mut "M3 pending is counted from the unsettled set (B: media.holdpending with both rels in the hold)" $L \
  TestMediaHoldFirst_B_HeldIsDoneWhileStillUnsettled \
  'in\.onHeld\(hf\.body\(req\)\)' 'in.onHeld(newHoldFirstCounts(pending, m, in.dest+"/none", hf.unders).body(req))'
mut "M4 no <pkg> 0 0 line for an unknown name (C: media.holdpending before the first fetch)" $H \
  TestMediaHoldFirst_C_AnUnknownNameReadsZeroAtOnce \
  '(\tfor _, p := range req \{\n)(\t\tn, b := 0, int64\(0\)\n)' '\1\t\tif len(h.byPkg[p]) == 0 {\n\t\t\tcontinue\n\t\t}\n\2'
mut "M5 the request is re-read inside a file (H: media.holdfirst was read inside a file)" $L \
  TestMediaHoldFirst_H_ReadOnlyBetweenFiles \
  '(\t+)(frag, err := in\.fetch\(in\.base, in\.key, m, m\.Ess\[rel\]\)\n)' '\1\2\1readReq()\n'
mut "M6 a package name is logged (G: the run's log names)" $L \
  TestMediaHoldFirst_G_TheLogHoldsCountsOnly \
  '(\t+)(fmt\.Printf\("media lander: held-first [^\n]*\n)' '\1\2\1fmt.Println(req)\n'
mut "M7 a wait does not end on a new request (I: the wait did not end)" media_lander_run.go \
  TestMediaHoldFirst_I_AWaitEndsOnANewRequest \
  'case <-poll\.C:' 'case <-make(chan time.Time):'
mut "M8 Stop leaves media.holdpending (J: the file exists after Stop)" media_lander_run.go \
  TestMediaHoldFirst_J_StopRemovesAndSilences \
  '(l\.flushListLocked\(\)\n)\tl\.clearHeldLocked\(\)\n\}' '\1}'
mut "M9 the lander skips an unchanged body, so a failed write is never tried again (K: the second wait)" $L \
  TestMediaHoldFirst_K_AFailedWriteIsTriedAgain \
  'heldCounts := func\(\) \{ in\.onHeld\(hf\.body\(req\)\) \}' 'lastBody := ""\n\theldCounts := func() {\n\t\tif body := hf.body(req); body != lastBody {\n\t\t\tlastBody = body\n\t\t\tin.onHeld(body)\n\t\t}\n\t}'
mut "M10 the writer records a body whose write failed (K: the second wait)" media_lander_run.go \
  TestMediaHoldFirst_K_AFailedWriteIsTriedAgain \
  'if writeHoldPending\(l\.stateDir, body\) == nil \{\n\t\tl\.heldBody = body\n\t\}' 'writeHoldPending(l.stateDir, body)\n\tl.heldBody = body'
# M11: below[:0] is "". It keeps the variable used, so the mutant compiles.
mut "M11 the held write makes no folder (L: media.holdpending at the first wait)" $L \
  TestMediaHoldFirst_L_AMissingFolderStillReachesZero \
  'renameNoReplace, below\)' 'renameNoReplace, filepath.Dir(target)+below[:0])'
mut "M12 a rel with no package dir is fetched (M: fetched)" $L \
  TestMediaHoldFirst_M_AVolumeWithNoHoldStaysCountedAndIsNotFetched \
  'appExtOwner\(root, target\); errors\.Is\(err, errAppExtNotHere\) \{' 'appExtOwner(root, target); false && errors.Is(err, errAppExtNotHere) {'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
