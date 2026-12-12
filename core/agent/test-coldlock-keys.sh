#!/usr/bin/env bash
# test-coldlock-keys.sh [--mutate] -- NWP-20261227-07 (docs/keystore-dump-at-lock.md §3-§4, F2): the cold-lock
# teardown sends roamd's kspark right after the DRM push and before the media sweep and the LOCK, for an untied session
# only, with the request's own name, passphrase and uid, given up at 12.5 s and stopped by 13.5 s, never failing the lock.
# Runs the TestColdLockKeys* Go tests; --mutate re-runs the named test against each mutant through `go test -overlay`
# (the package itself is never edited). Each mutant must be CONVICTED by a `--- FAIL: <its test>` line; one that does
# not apply exactly once, or does not compile, is a failure. The files it mutates: main.go (coldLockTeardown),
# coldlock_keys.go (ksParkAtLock) and worker_stop.go (stopOnGiveUp, workerDeadlineFor).
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

out=$(go test -count=1 -run '^TestColdLockKeys' -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

AGENTDIR=$(pwd)
fails=0
# mut <label> <file> <python-regex> <replacement> <test>: the regex must match exactly once in <file>; the replacement
# is a re template (\1, \t and \n are expanded). The mutant must compile and its test must print `--- FAIL: <test>`.
mut() {
  local label="$1" f="$2" pat="$3" rep="$4" tname="$5" m ov res
  m=$(mktemp -p "$W" mut.XXXXXX) || exit 2
  mv "$m" "$m.go" || exit 2
  m="$m.go"
  if ! python3 - "$AGENTDIR/$f" "$m" "$pat" "$rep" <<'PY'
import re, sys
src, dst, pat, rep = sys.argv[1:5]
s = open(src).read()
if len(re.findall(pat, s, flags=re.S)) != 1:
    sys.exit(1)
n = re.sub(pat, lambda mo: mo.expand(rep), s, count=1, flags=re.S)
if n == s:
    sys.exit(1)
open(dst, "w").write(n)
PY
  then
    echo "  INERT     $label -- the mutation did not match exactly once"; fails=$((fails+1)); return
  fi
  ov=$(mktemp -p "$W" overlay.XXXXXX) || exit 2
  printf '{"Replace":{"%s":"%s"}}\n' "$AGENTDIR/$f" "$m" > "$ov"
  if ! res=$(go vet -overlay "$ov" . 2>&1); then
    echo "  BROKEN    $label -- the mutant does not compile"; printf '%s\n' "$res" | head -5; fails=$((fails+1)); return
  fi
  res=$(go test -count=1 -overlay "$ov" -run "^$tname\$" . 2>&1)
  if [[ "$res" == *"--- FAIL: $tname"* ]]; then
    echo "  convicted $label (--- FAIL: $tname)"
  else
    echo "  SURVIVED  $label -- no '--- FAIL: $tname'"; printf '%s\n' "$res" | tail -3; fails=$((fails+1))
  fi
}

CALL='\tcoldLockKeysPush\(dest, name, pass, uid, drmTie\)\n'
DRM='\tcoldLockDRMPush\(dest, name, pass, uid, drmTie\)\n'
LOCK='\tpendingLockUID = uid // phase 2b[^\n]*\n\tpendingReapMu\.Unlock\(\)\n'
mut "C1 the call moved above coldLockDRMPush" main.go \
  "($DRM)((?:\\t//[^\\n]*\\n)*)$CALL" '\2\tcoldLockKeysPush(dest, name, pass, uid, drmTie)\n\1' TestColdLockKeysPushOrder
mut "C2 the call moved below pendingLockUID's publish" main.go \
  "$CALL(.*?$LOCK)" '\1\tcoldLockKeysPush(dest, name, pass, uid, drmTie)\n' TestColdLockKeysPushOrder
mut "C3 the tie check dropped, a tied profile pushed" coldlock_keys.go \
  '\tif tie != drmTieUntied \{' '\tif false && tie != drmTieUntied {' TestColdLockKeysTie
mut "C4 kspark dropped from stopOnGiveUp" worker_stop.go \
  'return op == "odrestore" \|\| op == "drmparkpush" \|\| op == "kspark"' 'return op == "odrestore" || op == "drmparkpush"' TestColdLockKeysDeadline
mut "C5 kspark given drmparkpush's 8.5/9.5 s" worker_stop.go \
  'start\.Add\(ksParkGiveUp\), endAt: start\.Add\(ksParkDeadline\)' 'start.Add(drmParkPushGiveUp), endAt: start.Add(drmParkPushDeadline)' TestColdLockKeysDeadline
mut "C6 the call sent with an empty pass" main.go \
  "$CALL" '\tcoldLockKeysPush(dest, name, "", uid, drmTie)\n' TestColdLockKeysTie
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
