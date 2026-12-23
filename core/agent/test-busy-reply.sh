#!/usr/bin/env bash
# test-busy-reply.sh [--mutate] -- runs busy_reply_test.go (NWP-20261226-07): every BUSY the login daemon writes to a
# caller leaves one login.log line, the verb and a fixed reason class, never a profile name or a uid; BACKUP keeps its
# own pinned line (TestBackupBusyAtSessionLockIsLogged). NWP-20261228-10: a BUSY returned as a string and written by a
# caller (GET-EXPORT-MANIFEST, RERUN-REAP) leaves the same line, and every function that returns a BUSY literal is
# classified (TestBusyReplyDecidersClassified). --mutate re-runs it with each part broken in turn (B1-B12)
# (busy_reply.go, main.go, claim_notice.go, end_unsaved.go, export_seal_first.go, rerun_reap.go), restoring all six
# files on exit. Each mutant must be
# CONVICTED by the named test's `--- FAIL`; one that fails to apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
RUN=(go test -count=1 -run 'TestBusyReply|TestBackupBusyAtSessionLockIsLogged' .)
FILES=(busy_reply.go main.go claim_notice.go end_unsaved.go export_seal_first.go rerun_reap.go)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

# The backups are verified byte-for-byte BEFORE the restoring trap exists: a failed or partial copy must never be
# copied back over a source file. Until then the trap only removes the root.
for f in "${FILES[@]}"; do
  if ! cp "$f" "$W/$f.orig" || ! cmp -s "$f" "$W/$f.orig"; then
    echo "  BROKEN    could not back up $f -- nothing mutated" >&2
    exit 2
  fi
done
restore() {
  local f
  for f in "${FILES[@]}"; do cp -f "$W/$f.orig" "$f"; done
}
trap 'restore; rm -rf "$W"' EXIT
fails=0 total=0
# conv <label> <expected failing test>: run the suite against the mutated tree, then restore it.
conv() {
  local res
  res=$("${RUN[@]}" 2>&1)
  if [[ "$res" == *'[build failed]'* || "$res" == *'[setup failed]'* ]]; then echo "  BROKEN    $1 -- did not compile"; fails=$((fails+1))
  elif [[ "$res" == *"--- FAIL: $2 "* ]]; then echo "  convicted $1"
  else echo "  SURVIVED  $1"; fails=$((fails+1)); fi
  restore
}
inert() { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); restore; }
mut() { # mut <label> <expected failing test> <file> <python-regex pattern> <replacement>
  total=$((total+1))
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
mut "B1 the TryLock arm answers a bare BUSY" TestBusyReplyTryLockLogged main.go \
  'answerBusy\(conn, name, busySessionLock\)' 'fmt.Fprint(conn, "BUSY\\n")'
mut "B2 BACKUP also goes through answerBusy" TestBusyReplyTryLockLogged main.go \
  '(manual backup refused BUSY: session-lock\\n"\)\n\t+)fmt\.Fprint\(conn, "BUSY\\n"\)' '\1answerBusy(conn, name, busySessionLock)'
mut "B3 answerBusy drops its stderr line" TestBusyReplyTryLockLogged busy_reply.go \
  '\tfmt\.Fprintf\(os\.Stderr, "\[logind\] %s answered BUSY: %s \(NWP-20261226-07\)\\n", verb, class\)\n' '\t_ = os.Stderr\n'
mut "B4 the wallet-busy reply is a bare BUSY again" TestBusyReplyEverySiteLogs claim_notice.go \
  'answerBusy\(conn, "CLAIM-NOTICE-SHOWN", busyWalletBusy\)' 'fmt.Fprint(conn, "BUSY\\n")'
mut "B5 the session-lock line carries the session uid" TestBusyReplyLineIsFixed main.go \
  'answerBusy\(conn, name, busySessionLock\)' 'answerBusy(conn, name+" "+func() string { _, _, u := readRoamSession(dest); return u }(), busySessionLock)'
mut "B6 RESTART-UNSAVED's BUSY seal line removed" TestBusyReplyEverySiteLogs end_unsaved.go \
  '\t\tfmt\.Fprintf\(os\.Stderr, "\[logind\] restart-unsaved user %s: BUSY -- a seal is running or queued\\n", uid\)\n' ''
# B7 (RF-001): the TryLock block exactly as on main 96fed34d2 -- BACKUP's conditional line, then a bare BUSY for every
# verb. The source scan alone must convict it: a log under a condition the reply does not share does not count.
# NWP-20261230-25: the anchor spans BACKUP's queued/refused pair, which replaces the old single refusal line.
mut "B7 the TryLock block as it stood before this slice" TestBusyReplyEverySiteLogs main.go \
  '(\t+)if name == "BACKUP" \{\n\t+if queued, word, after, base := backupQueueAtSessionLock\(dest, time\.Now\(\)\); queued \{\n.*?\} else \{\n(\t+fmt\.Fprint\(os\.Stderr, "\[logind\] manual backup refused BUSY: session-lock\\n"\)\n)\t+fmt\.Fprint\(conn, "BUSY\\n"\)\n\t+\}\n\t+\} else \{\n(?:\t+//[^\n]*\n)*\t+answerBusy\(conn, name, busySessionLock\)\n\t+\}\n(\t+)return' \
  '\1if name == "BACKUP" {\n\2\1}\n\3fmt.Fprint(conn, "BUSY\\n")\n\3return'
# B8-B12 (NWP-20261228-10): the string-returned BUSY answers.
mut "B8 GET-EXPORT-MANIFEST writes why bare again" TestBusyReplyDecidersClassified export_seal_first.go \
  'why == "BUSY" \{\n\t+answerBusy\(conn, "GET-EXPORT-MANIFEST", busySealInFlight\)[^\n]*\n\t+return\n\t+\} else if why != "" \{' \
  'why != "" {'
mut "B9 RERUN-REAP writes BUSY through the generic Fprintf" TestBusyReplyDecidersClassified rerun_reap.go \
  'answerBusy\(conn, "RERUN-REAP", busyTeardownQueued\)' 'fmt.Fprintf(conn, "%s\\n", reply)'
mut "B10 an unclassified BUSY decider (oneLine)" TestBusyReplyDecidersClassified export_seal_first.go \
  '(func oneLine\(s string\) string \{\n)' '\1\tif s == "" {\n\t\treturn "BUSY"\n\t}\n'
mut "B11 busySealInFlight's value changed" TestBusyReplyClassesClosed busy_reply.go \
  'busySealInFlight   = "seal-in-flight"' 'busySealInFlight   = "seal-busy"'
mut "B12 RERUN-REAP's answered-BUSY line carries the uid" TestBusyReplyRerunReapTeardownQueued rerun_reap.go \
  'answerBusy\(conn, "RERUN-REAP", busyTeardownQueued\)' 'answerBusy(conn, "RERUN-REAP "+u, busyTeardownQueued)'
[ "$fails" -eq 0 ] && echo "== all $total mutations convicted" || { echo "== $fails of $total mutation(s) not convicted"; exit 1; }
