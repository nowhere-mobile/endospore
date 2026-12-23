#!/usr/bin/env bash
# test-media-restore-held.sh [--mutate] -- runs media_restore_held_test.go (NWP-20261218-03, backlog "All of shared
# storage restores after the gate, not only the six user-media folders"): mediad writes RESTORE-HELD <apps> beside the
# RESTORING line when every rel left is a parked app's held file, <apps> the count of distinct apps, never a name.
# NWP-20270101-11 (backlog "The finished media notice, ... names no app and does nothing when tapped, ..."): the same
# apps' names go to media.heldapps only, and the gate alone reads them (GET-MEDIA-HELD-APPS). The source pins below
# hold what a Go test cannot reach: runMediad removes media.heldapps where it removes media.progress (at its start, so
# a SIGKILL'd mediad's names never reach the next session, and after lander.Stop() at unmount), RESTORE-HELD stays
# `RESTORE-HELD %d`, and no log call in media_lander*.go or media_server.go takes the held names (heldPackages,
# heldPkgs, heldAppsBody).
# --mutate re-runs it against a COPY of the package with one rule broken in turn. Each mutant must be CONVICTED by a
# `--- FAIL` of the test its label names; one that fails to apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run 'TestMediaRestoreHeld' -v .)

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

# pins <dir>: the source pins over the comment-stripped files in <dir>. Prints each broken pin; non-zero when any is.
pins() {
  python3 - "$1" <<'PY'
import glob, os, re, sys
d = sys.argv[1]
def code(name):
    s = open(os.path.join(d, name)).read()
    s = re.sub(r'(?m)(^|[ \t])//.*$', r'\1', s)  # a // comment after a blank or at the line start; URLs stay
    return s
bad = []
mf = code('mediafs.go')
prog = 'os.Remove(filepath.Join(stateDir, mediaProgressFile))'
held = 'os.Remove(filepath.Join(stateDir, mediaHeldAppsFile))'
heldtmp = 'os.Remove(filepath.Join(stateDir, mediaHeldAppsFile+".tmp"))'
i = mf.find('func runMediad(')
j = mf.find('scopeOwnerLocked(', i)
start = mf[i:j] if i >= 0 and j > i else ''
if prog not in start or held not in start:
    bad.append("P-start: runMediad's start block does not remove mediaHeldAppsFile beside mediaProgressFile")
if heldtmp not in start:
    bad.append("P-start-tmp: runMediad's start block does not remove a stale media.heldapps.tmp (a SIGKILL'd write leaves names in it)")
k = mf.find('lander.Stop()', i)
e = mf.find('for _, mt := range allMounts {', k)
unmount = mf[k:e] if k >= 0 and e > k else ''
if prog not in unmount or held not in unmount:
    bad.append('P-unmount: the unmount path does not remove mediaHeldAppsFile beside mediaProgressFile after lander.Stop()')
if heldtmp not in unmount:
    bad.append('P-unmount-tmp: the unmount path does not remove media.heldapps.tmp after lander.Stop()')
ms = code('media_server.go')
lines = re.findall(r'.*"RESTORE-HELD.*', ms)
if len(lines) != 1 or 'fmt.Sprintf("RESTORE-HELD %d\\n", s.restoring.heldApps)' not in lines[0]:
    bad.append('P-count: the RESTORE-HELD line is not `fmt.Sprintf("RESTORE-HELD %d\\n", s.restoring.heldApps)`: ' + repr(lines))
logcall = re.compile(r'\b(dlog|logf|log\.[A-Za-z]+|fmt\.(Fprint[a-z]*|Print[a-z]*|Errorf)|t\.Log[a-z]*)\(')
names = re.compile(r'\b(heldPackages|heldPkgs|heldAppsBody)\b')
for f in sorted(set(glob.glob(os.path.join(d, 'media_lander*.go')) + [os.path.join(d, 'media_server.go')])):
    if f.endswith('_test.go'):
        continue
    for n, ln in enumerate(code(os.path.basename(f)).splitlines(), 1):
        if logcall.search(ln) and names.search(ln):
            bad.append('P-log: %s:%d logs the held names: %s' % (os.path.basename(f), n, ln.strip()))
for b in bad:
    print('  PIN ' + b)
sys.exit(1 if bad else 0)
PY
}

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
pout=$(pins .); prc=$?
if [ "$prc" -ne 0 ]; then printf '%s\n' "$pout"; echo "== source pins FAILED"; exit 1; fi
echo "== source pins hold"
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
# pmut <label> <file> <python-regex> <replacement>: a mutant of the source pins. It must apply, build, and break a pin
# (a PIN line and exit 1; a crash of the check is BROKEN, never a conviction).
pmut() {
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
    if ! res=$(cd "$P" && go build -o /dev/null . 2>&1); then
      echo "  BROKEN    $label -- the mutant did not compile"; printf '%s\n' "$res" | tail -5; fails=$((fails+1))
    else
      res=$(pins "$P"); rc=$?
      if [ "$rc" -eq 1 ] && [[ "$res" == *"  PIN P-"* ]]; then
        echo "  convicted $label"
      elif [ "$rc" -eq 0 ]; then
        echo "  SURVIVED  $label"; fails=$((fails+1))
      else
        echo "  BROKEN    $label -- the pin check itself failed (rc=$rc)"; printf '%s\n' "$res" | tail -5; fails=$((fails+1))
      fi
    fi
  else
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1))
  fi
  cp "$W/orig.go" "$P/$f"
}
mut "G1 the line and the names are written while an ordinary rel is pending (Mixed)" TestMediaRestoreHeldMixed $L \
  'if heldRels == len\(pending\) \{' 'if heldRels > 0 {'
mut "G2 the count is of rels, not of apps (OnlyHeld)" TestMediaRestoreHeldOnlyHeld $L \
  '(\t\t\theldPackages = slices\.Sorted\(maps\.Keys\(heldPkgs\)\)\n)' \
  '\1\t\t\tfor len(heldPackages) < heldRels {\n\t\t\t\theldPackages = append(heldPackages, heldPackages[0])\n\t\t\t}\n'
mut "G3 a rel to fetch again does not take the count back first (Returns)" TestMediaRestoreHeldReturns $L \
  '\t\t\tunheld\(\) // a file still to fetch is not a held one\n' ''
mut "G4 left 0 keeps the held count (Line)" TestMediaRestoreHeldLine $S \
  'if left <= 0 \|\| heldApps <= 0 \{' 'if heldApps <= 0 {'
mut "G5 writeProg drops the RESTORE-HELD line (Line)" TestMediaRestoreHeldLine $S \
  'lines \+= fmt\.Sprintf\("RESTORE-HELD %d\\n", s\.restoring\.heldApps\)' '_ = 0'
mut "G6 the runner does not wire onAllHeld (BgLander)" TestMediaRestoreHeldBgLander $R \
  '\tin\.onAllHeld = l\.onAllHeld\n' ''
mut "G7 Stop keeps the held count (BgLander)" TestMediaRestoreHeldBgLander $R \
  '\tl\.heldApps = 0\n\tl\.heldPkgs = nil\n(\tl\.prog\.dropHeldApps\(\))' '\1'
mut "G8 Stop leaves media.heldapps (BgLander)" TestMediaRestoreHeldBgLander $R \
  '\tl\.prog\.dropHeldApps\(\)[^\n]*\n' ''
mut "G9 RESTORE-HELD prints the names (Line)" TestMediaRestoreHeldLine $S \
  'fmt\.Sprintf\("RESTORE-HELD %d\\n", s\.restoring\.heldApps\)' 'fmt.Sprintf("RESTORE-HELD %s\\n", strings.Join(s.restoring.heldPkgs, " "))'
mut "G10 the file lists a name validPkgName refuses (Names)" TestMediaRestoreHeldNames $S \
  'if validPkgName\(p\) \{\n(\t+names = append)' 'if p != "" {\n\1'
mut "G11 the relay drops validPkgName (Relay)" TestMediaRestoreHeldRelay main.go \
  '(if ln = strings\.TrimSuffix\(ln, "\\r"\); )validPkgName\(ln\) \{' '\1ln != "" {'
mut "G12 GET-MEDIA-HELD-APPS is not gate-only (Relay)" TestMediaRestoreHeldRelay owner_key.go \
  '\tcase "GET-MEDIA-HELD-APPS":[^\n]*\n\t\treturn true\n' ''
pmut "P1 runMediad's start no longer removes media.heldapps" mediafs.go \
  '(os\.Remove\(filepath\.Join\(stateDir, mediaProgressFile\)\)\n)\t\tos\.Remove\(filepath\.Join\(stateDir, mediaHeldAppsFile\)\)[^\n]*\n(\t\t// NWP-20270101-11: nor its temp file)' '\1\2'
pmut "P2 the unmount path no longer removes media.heldapps" mediafs.go \
  '(lander\.Stop\(\)\n.*?)\t\tos\.Remove\(filepath\.Join\(stateDir, mediaHeldAppsFile\)\)[^\n]*\n' '\1'
pmut "P5 runMediad's start leaves a stale media.heldapps.tmp" mediafs.go \
  '(// NWP-20270101-11: nor its temp file[^\n]*\n)\t\tos\.Remove\(filepath\.Join\(stateDir, mediaHeldAppsFile\+"\.tmp"\)\)\n' '\1'
pmut "P6 the unmount path leaves media.heldapps.tmp" mediafs.go \
  '(the held app names die with it\n)\t\tos\.Remove\(filepath\.Join\(stateDir, mediaHeldAppsFile\+"\.tmp"\)\)\n' '\1'
pmut "P3 RESTORE-HELD prints the names" $S \
  'fmt\.Sprintf\("RESTORE-HELD %d\\n", s\.restoring\.heldApps\)' 'fmt.Sprintf("RESTORE-HELD %s\\n", strings.Join(s.restoring.heldPkgs, " "))'
pmut "P4 a log line takes the held names" $L \
  '(\t\t\tin\.onAllHeld\(heldPackages\)\n)' '\1\t\t\tdlog("mediad: held %v", heldPackages)\n'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
