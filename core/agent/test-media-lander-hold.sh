#!/usr/bin/env bash
# test-media-lander-hold.sh [--mutate] -- runs media_lander_hold_test.go (NWP-20261217-02, backlog "All of shared storage
# restores after the gate, not only the six user-media folders ...", the 2026-11-22 decision): a parked app's background
# file lands in its hold, and a held result is never recorded in the landed roster. --mutate re-runs the named test
# against a COPY of the package with one rule broken in turn. Each mutant must be CONVICTED by a `--- FAIL`; one that
# fails to apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run 'TestMediaLanderHold' .)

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
mut "H1 the canonical dir's ENOENT test is dropped (B: the canonical file)" $L \
  TestMediaLanderHold_B_AnAppThatIsHereLandsCanonically \
  'os\.Lstat\(filepath\.Join\(kindDir, pkg\)\); !errors\.Is\(err, fs\.ErrNotExist\) \{' 'os.Lstat(filepath.Join(kindDir, pkg)); false && !errors.Is(err, fs.ErrNotExist) {'
mut "H2 a held landing is recorded in the landed roster (A: the landed roster after a held landing)" $L \
  TestMediaLanderHold_A_AParkedAppsFileLandsInItsHold \
  '(\t+)c\.held\+\+\n' '\1c.held++\n\1record(rel)\n'
mut "H3 a file present at the held path is recorded (F: the landed roster with a file in the hold)" $L \
  TestMediaLanderHold_F_AFileInTheHoldIsLeftAndNotRecorded \
  '(\t+)next = append\(next, rel\) // held: no fetch' '\1record(rel)\n\1next = append(next, rel) // held: no fetch'
mut "H4 the held write creates directories (D2: the parent dir exists again)" $L \
  TestMediaLanderHold_D2_AParentGoneDuringTheFetchIsNotMadeAgain \
  'renameNoReplace, false\)' 'renameNoReplace, true)'
mut "H5 the hold's link test is dropped (E: a link at the hold's package dir resolves)" $L \
  TestMediaLanderHold_E_ALinkAtTheHoldIsRefused \
  'os\.Lstat\(filepath\.Join\(kindDir, chooserPkg, odHoldDirName, pkg\)\)' 'os.Stat(filepath.Join(kindDir, chooserPkg, odHoldDirName, pkg))'
mut "H6 media-bg.list's hold arm is dropped (A: media-bg.list names a held file)" media_lander_run.go \
  TestMediaLanderHold_A_AParkedAppsFileLandsInItsHold \
  '\tif landerHeldRel\(rel\) \{\n\t\treturn\n\t\}\n' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
