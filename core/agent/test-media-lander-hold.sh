#!/usr/bin/env bash
# test-media-lander-hold.sh [--mutate] -- runs media_lander_hold_test.go (NWP-20261217-02, backlog "All of shared storage
# restores after the gate, not only the six user-media folders ...", the 2026-11-22 decision): a parked app's background
# file lands in its hold, and a held result is never recorded in the landed roster. NWP-20261223-24 (backlog "An
# On-demand app's hand-back waits with no end when a file of the app cannot be put in its hold ..."): the held write
# makes the folders its hold lacks beneath the hold's package dir only and writes nothing into a hold whose hand-back
# has begun; a rel with no package dir to own it is not fetched; and the count of files a pass could not put in place
# is logged when it changes. --mutate re-runs the named test against a COPY of the package with one rule broken in
# turn. Each mutant must be CONVICTED by a `--- FAIL`; one that fails to apply, or fails to compile, counts as a
# failure.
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
# H4, H7: below[:0] is "". It keeps the variable used, so the mutant compiles.
mut "H4 the held write may make the hold's package dir again (D2: the hold's package dir exists again)" $L \
  TestMediaLanderHold_D2_AHoldGoneDuringTheFetchIsNotMadeAgain \
  'renameNoReplace, below\)' 'renameNoReplace, below[:0])'
mut "H5 the hold's link test is dropped (E: a link at the hold's package dir resolves)" $L \
  TestMediaLanderHold_E_ALinkAtTheHoldIsRefused \
  'os\.Lstat\(filepath\.Join\(kindDir, chooserPkg, odHoldDirName, pkg\)\)' 'os.Stat(filepath.Join(kindDir, chooserPkg, odHoldDirName, pkg))'
mut "H6 media-bg.list's hold arm is dropped (A: media-bg.list names a held file)" media_lander_run.go \
  TestMediaLanderHold_A_AParkedAppsFileLandsInItsHold \
  '\tif landerHeldRel\(rel\) \{\n\t\treturn\n\t\}\n' ''
mut "H7 the held write makes no folder (D: a held file)" $L \
  TestMediaLanderHold_D_AMissingHeldFolderIsMadeInTheHold \
  'renameNoReplace, below\)' 'renameNoReplace, filepath.Dir(target)+below[:0])'
mut "H8 the hand-back check before the held write is dropped (D3: the hold at the first wait)" $L \
  TestMediaLanderHold_D3_AHandBackBegunDuringTheFetchWritesNothingIntoTheHold \
  'os\.Lstat\(canon\); !errors\.Is\(e, fs\.ErrNotExist\) \{' 'os.Lstat(canon); false && !errors.Is(e, fs.ErrNotExist) {'
mut "H9 a rel with no package dir is fetched (C: fetched)" $L \
  TestMediaLanderHold_C_NoDirStaysPendingAndCreatesNothing \
  'appExtOwner\(root, target\); errors\.Is\(err, errAppExtNotHere\) \{' 'appExtOwner(root, target); false && errors.Is(err, errAppExtNotHere) {'
mut "H10 a held file is counted as not put in place (D: counts)" $L \
  TestMediaLanderHold_D_AMissingHeldFolderIsMadeInTheHold \
  'len\(next\) - transient - heldRels' 'len(next) - transient'
mut "H11 a failed fetch is counted as not put in place (I: counts)" $L \
  TestMediaLanderHold_I_AFailedFetchIsNotCountedAsUnplaced \
  'len\(next\) - transient - heldRels' 'len(next) - heldRels'
mut "H12 the count line is printed at every pass (C: the count line, once)" $L \
  TestMediaLanderHold_C_NoDirStaysPendingAndCreatesNothing \
  'n != c\.unplaced \{' 'n != 0 {'
mut "H13 the count line names the rels (C: the log names)" $L \
  TestMediaLanderHold_C_NoDirStaysPendingAndCreatesNothing \
  '(\t+)(fmt\.Printf\("media lander: %d file\(s\) not put in place[^\n]*\n)' '\1\2\1fmt.Println(next)\n'
mut "H14 a made folder keeps mediad's owner (D: the made folder's owner)" media_span.go \
  TestMediaLanderHold_D_AMissingHeldFolderIsMadeInTheHold \
  'if err := materializeChown\(p, uid, gid\); err != nil \{' 'if err := error(nil); err != nil {'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
