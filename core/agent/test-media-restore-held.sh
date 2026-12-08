#!/usr/bin/env bash
# test-media-restore-held.sh [--mutate] -- runs media_restore_held_test.go (NWP-20261218-03, backlog "All of shared
# storage restores after the gate, not only the six user-media folders"): mediad writes RESTORE-HELD <apps> beside the
# RESTORING line when every rel left is a parked app's held file, <apps> the count of distinct apps, never a name.
# --mutate re-runs it against a COPY of the package with one rule broken in turn. Each mutant must be CONVICTED by a
# `--- FAIL` of the test its label names; one that fails to apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run 'TestMediaRestoreHeld' -v .)

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

P="$W/pkg"; mkdir -p "$P" || exit 2
cp ./*.go go.mod go.sum "$P"/ && cp -r blindrsa third_party "$P"/ || exit 2
fails=0
# mut <label> <test> <file> <python-regex> <replacement>: apply to the copy, run the suite there, then restore the file.
# The mutant is convicted only when <test> itself fails.
mut() {
  local label="$1" want="$2" f="$3" res rc nl=$'\n'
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
    res=$(cd "$P" && "${RUN[@]}" 2>&1); rc=$?
    if ! score_mutant "$label" "$rc" "$res"; then
      fails=$((fails+1))
    elif [[ "$nl$res" != *"$nl--- FAIL: $want "* ]]; then
      echo "  WRONG     $label -- convicted, but not by $want"; fails=$((fails+1))
    fi
  else
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1))
  fi
  cp "$W/orig.go" "$P/$f"
}
L=media_lander.go
R=media_lander_run.go
S=media_server.go
mut "G1 the line is written while an ordinary rel is pending (Mixed)" TestMediaRestoreHeldMixed $L \
  'if heldRels == len\(pending\) \{' 'if heldRels > 0 {'
mut "G2 the count is of rels, not of apps (OnlyHeld)" TestMediaRestoreHeldOnlyHeld $L \
  'apps = len\(heldPkgs\)' 'apps = heldRels'
mut "G3 a rel to fetch again does not take the count back first (Returns)" TestMediaRestoreHeldReturns $L \
  '\t\t\tunheld\(\) // a file still to fetch is not a held one\n' ''
mut "G4 left 0 keeps the held count (Line)" TestMediaRestoreHeldLine $S \
  'if left <= 0 \|\| heldApps < 0 \{' 'if heldApps < 0 {'
mut "G5 writeProg drops the RESTORE-HELD line (Line)" TestMediaRestoreHeldLine $S \
  'lines \+= fmt\.Sprintf\("RESTORE-HELD %d\\n", s\.restoring\.heldApps\)' '_ = 0'
mut "G6 the runner does not wire onAllHeld (BgLander)" TestMediaRestoreHeldBgLander $R \
  '\tin\.onAllHeld = l\.onAllHeld\n' ''
mut "G7 Stop keeps the held count (BgLander)" TestMediaRestoreHeldBgLander $R \
  '\tl\.heldApps = 0\n\tl\.flushListLocked\(\)\n\tl\.clearHeldLocked\(\)\n\}' '\tl.flushListLocked()\n\tl.clearHeldLocked()\n}'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
