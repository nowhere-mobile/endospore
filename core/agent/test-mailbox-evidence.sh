#!/usr/bin/env bash
# test-mailbox-evidence.sh [--mutate] -- runs the mailbox evidence tests in mailbox_sweep_test.go (NWP-20261229-14):
# goneMailboxState answers "none", "an ended session's mailbox is still here" or "unknown", reads and never removes,
# and a gate issue report carries it as telephony_mailboxes (with no class seen too), an in-session report never. Also
# runs the sweepGoneMailboxes tests, whose matching it shares. --mutate re-runs it against a COPY of core/agent under a
# temp root, telephony_ingest.go and telephony_arrival.go broken in turn; the checked-out tree is never touched. Each
# mutant must be CONVICTED by a `--- FAIL`; one that fails to apply, or fails to compile, counts as a failure. A
# comment-only control must PASS.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" "$W/tmp"
export GOTMPDIR="$W/gotmp" TMPDIR="$W/tmp"
RUN=(go test -count=1 -run '^TestGoneMailboxState|^TestGateReportCarriesMailboxState|^TestSweepGoneMailboxes' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

cp -a . "$W/agent"
fails=0
apply() { # apply <file in the copy> <python-regex pattern> <replacement>; restores both files first
  local f
  for f in telephony_ingest.go telephony_arrival.go; do cp -f "$f" "$W/agent/$f"; done
  python3 - "$W/agent/$1" "$2" "$3" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
}
mut() { # mut <label> <file in the copy> <python-regex pattern> <replacement>
  local res rc
  apply "$2" "$3" "$4" || { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); return; }
  res=$(cd "$W/agent" && "${RUN[@]}" 2>&1); rc=$?
  score_mutant "$1" "$rc" "$res" || fails=$((fails+1))
}
mut "M1 the in-session report carries telephony_mailboxes" telephony_arrival.go \
  '(func withTelClasses.*?)if !deviceScope \{\n\t\treturn m\n\t\}\n' '\1'
mut "M2 androidUserGone's answer ignored" telephony_ingest.go \
  '(func goneMailboxState.*?)m != nil && androidUserGone\(m\[1\]\)' '\1m != nil'
mut "M3 the users-dir guard removed" telephony_ingest.go \
  '(func goneMailboxState\(\) string \{\n)\tif fi, err := os\.Stat\(androidUsersDir\); err != nil \|\| !fi\.IsDir\(\) \{\n\t\treturn mailboxStateUnknown\n\t\}\n' '\1'
mut "M4 a ReadDir error other than ENOENT answers none" telephony_ingest.go \
  '(func goneMailboxState.*?if err != nil \{\n\t\treturn )mailboxStateUnknown' '\1mailboxStateNone'
mut "M5 the key set only when a class was seen" telephony_arrival.go \
  '(func withTelClasses.*?)if !deviceScope \{' '\1if s := telClassSummary(); !deviceScope || s == "" {'
mut "M6 goneMailboxState removes the file it finds" telephony_ingest.go \
  '(func goneMailboxState.*?androidUserGone\(m\[1\]\) \{\n)(\t\t\treturn mailboxStateLeft)' '\1\t\t\tos.Remove(filepath.Join(telIngestBase, e.Name()))\n\2'

# The control: a comment-only change to the same function must PASS, so a mutant is convicted by its behaviour and not
# by the harness breaking every run.
if apply telephony_ingest.go '(func goneMailboxState\(\) string \{\n)' '\1\t// a comment-only control\n'; then
  res=$(cd "$W/agent" && "${RUN[@]}" 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then echo "  passed    C0 comment-only control"; else
    echo "  FAILED    C0 comment-only control -- the harness fails an unchanged behaviour"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
else
  echo "  INERT     C0 comment-only control -- it did not apply"; fails=$((fails+1))
fi
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
