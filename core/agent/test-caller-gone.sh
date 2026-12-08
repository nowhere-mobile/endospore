#!/usr/bin/env bash
# test-caller-gone.sh [--mutate] -- runs caller_gone_test.go (NWP-20261225-01): a request whose caller has hung up is
# dropped before it acts, at accept, after the wait for sessionMu and after the wait for a worker lane; a RESUME whose
# caller hung up while roamd's verify ran is not committed (NWP-20261226-01). --mutate
# re-runs it with each part broken in turn (caller_gone.go and main.go), restoring both files on exit. Each mutant
# must be CONVICTED by the named test's `--- FAIL`; one that fails to apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run 'TestCallerGone' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

W=$(mktemp -d) || exit 2
# The backups are verified byte-for-byte BEFORE the restoring trap exists: a failed or partial copy must never be
# copied back over a source file. Until then the trap only removes the root.
trap 'rm -rf "$W"' EXIT
for f in caller_gone.go main.go; do
  if ! cp "$f" "$W/$f.orig" || ! cmp -s "$f" "$W/$f.orig"; then
    echo "  BROKEN    could not back up $f -- nothing mutated" >&2
    exit 2
  fi
done
trap 'cp -f "$W/caller_gone.go.orig" caller_gone.go; cp -f "$W/main.go.orig" main.go; rm -rf "$W"' EXIT
fails=0
restore() { cp -f "$W/caller_gone.go.orig" caller_gone.go; cp -f "$W/main.go.orig" main.go; }
# conv <label> <expected failing test>: run the suite against the mutated tree, then restore it.
conv() {
  local res
  res=$("${RUN[@]}" 2>&1)
  if [[ "$res" == *'[build failed]'* || "$res" == *'[setup failed]'* ]]; then echo "  BROKEN    $1 -- did not compile"; fails=$((fails+1))
  elif [[ "$res" == *"--- FAIL: $2"* ]]; then echo "  convicted $1"
  else echo "  SURVIVED  $1"; fails=$((fails+1)); fi
  restore
}
inert() { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); restore; }
mut() { # mut <label> <expected failing test> <file> <python-regex pattern> <replacement>
  python3 - "$3" "$4" "$5" <<'PY' || { inert "$1"; return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or len(re.findall(pat,s,flags=re.S))!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  conv "$1" "$2"
}
mut "M1 callerGone always false" TestCallerGoneProbe caller_gone.go \
  'return cerr == nil && gone\n' 'return cerr == nil && gone && false\n'
mut "M2 RESUME removed from the list" TestCallerGoneResumeAtAccept caller_gone.go \
  'case "RESUME",\n\t\t"SET-TZ",' 'case "SET-TZ",'
mut "M3 the accept-time check removed" TestCallerGoneSyncIntervalAtAccept main.go \
  '\tif callerGoneVerb\(name\) && callerGone\(conn\) \{(\n\t\tlogCallerGoneDrop\(name, false\))' '\tif false {\1'
mut "M4 the post-sessionMu check removed" TestCallerGoneSessionLockWait main.go \
  '\t\tif callerGoneVerb\(name\) && callerGone\(conn\) \{(\n\t\t\tlogCallerGoneDrop\(name, true\))' '\t\tif false {\1'
mut "M5 the lane check removed" TestCallerGoneSetTzAtLane main.go \
  '\tif gone != nil && gone\(\) \{\n' '\tif false {\n'
mut "M6 the lane drop does not release the slot" TestCallerGoneSetTzAtLane main.go \
  '\t\t<-lane\.slot\n(\t\tfmt\.Fprintf\(os\.Stderr, "\[logind\] worker op=%s uid=%s dropped: )' '\1'
mut "M7 COLD-LOCK added to the list" TestCallerGoneSafetyVerbsStillRun caller_gone.go \
  'case "RESUME",\n' 'case "RESUME", "COLD-LOCK",\n'
mut "M8 ROLLBACK-GATE removed from the list" TestCallerGoneRollbackGate caller_gone.go \
  'case "ROLLBACK-GATE", ' 'case '
mut "M9 a write-half shutdown counts as a hang-up" TestCallerGoneProbe caller_gone.go \
  'Revents&unix\.POLLHUP != 0' 'Revents&(unix.POLLRDHUP|unix.POLLHUP) != 0'
# NWP-20261226-01: the check after the verify, on an abandoned resume.
mut "M10 the post-verify check removed" TestCallerGoneResumeDuringVerify main.go \
  '\tif callerGone\(conn\) \{\n\t\tdropKeyMaterial\(\)\n' '\tif false {\n\t\tdropKeyMaterial()\n'
mut "M11 the check moved after deunpark" TestCallerGoneResumeDuringVerify main.go \
  '(\tif callerGone\(conn\) \{\n\t\tdropKeyMaterial\(\)\n.*?\n\t\treturn\n\t\}\n)(.*?triggerRoamWorker\(dest, "deunpark".*?\n\t\treturn\n\t\}\n)' '\2\1'
mut "M12 the line names the verify's answer" TestCallerGoneResumeDuringVerifyWrongEntry main.go \
  '(the gate gave up while the verify ran \(NWP-20261226-01)\)(.*?\\n", uid)\)' '\1, %s)\2, out)'
mut "M13 the check answers WRONGPASS" TestCallerGoneResumeDuringVerify main.go \
  '\tif callerGone\(conn\) \{\n\t\tdropKeyMaterial\(\)\n' '\tif callerGone(conn) {\n\t\trefuse("refused (the gate gave up)")\n\t\treturn\n'
[ "$fails" -eq 0 ] && echo "== all 13 mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
