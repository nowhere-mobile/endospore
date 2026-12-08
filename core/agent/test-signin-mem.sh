#!/usr/bin/env bash
# test-signin-mem.sh [--mutate] -- runs signin_mem_test.go and the sign-in summary's widest-file pin (NWP-20261218-11:
# a sign-in's MemAvailable and swap at the gate, 15 s later and at home, and the login daemon's VmHWM); --mutate re-runs
# them against a COPY of the package with the memory evidence broken in turn (the work tree is never edited). Each
# mutant must be CONVICTED by a `--- FAIL`; one that fails to apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
SRC=$PWD
PAT='^TestSigninMem|^TestSigninSummaryWidestFits$|^TestSigninHomeVerb$|^TestEveryGoroutineGoesThroughGoSafe$'

out=$(go test -count=1 -run "$PAT" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
# mut <label> <file> <python regex> <replacement>: exactly one match in a fresh copy of the package, or INERT.
mut() {
  local label="$1" file="$2" pat="$3" rep="$4" d res
  d=$(mktemp -d -p "$W") || exit 2
  cp -r "$SRC/." "$d/"
  if ! python3 - "$d/$file" "$pat" "$rep" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  then echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); rm -rf "$d"; return; fi
  res=$(cd "$d" && go test -count=1 -run "$PAT" . 2>&1)
  if [[ "$res" == *'[build failed]'* || "$res" == *'setup failed'* ]]; then echo "  BROKEN    $label -- did not compile"; fails=$((fails+1))
  elif [[ "$res" == *'--- FAIL'* ]]; then echo "  convicted $label"
  else echo "  SURVIVED  $label"; fails=$((fails+1)); fi
  rm -rf "$d"
}

# M1: TestSigninMemParseMeminfo's swap_used assertion.
mut "M1 swap_used computed as SwapFree" signin_mem.go 'swapUsedKiB: v\["SwapTotal:"\] - v\["SwapFree:"\]' 'swapUsedKiB: v["SwapFree:"]'
# M2: TestSigninMemSessionEndCancelsBeforeDeadline (the timer still waits after the marker went; no deadline fires).
mut "M2 start timer not cancelled on session end" signin_mem.go '(func signinMemWatchEnded\(a \*signinMemAttempt\) bool \{\n).*?\n\}\n' '\1\t_ = a\n\treturn false\n}\n'
# M12: TestSigninMemStartCancelledOnSessionEnd and ...BeforeDeadline (the start line written after the marker went).
mut "M12 the start written after session end" signin_mem.go '(func signinMemOwns\(a \*signinMemAttempt\) bool \{\n).*?\n\}\n' '\1\treturn true\n}\n'
# M3: TestSigninMemSummaryKeys's unreadable cases (35a0000, 1k).
mut "M3 a non-digit value accepted as a key" signin_summary.go 'avail_kib=\(\[0-9\]\{1,12\}\) swap_used_kib=\(\[0-9\]\{1,12\}\)' 'avail_kib=([0-9a-z]{1,12}) swap_used_kib=([0-9a-z]{1,12})'
# M4: TestSigninMemSlowSignin and TestSigninMemFastHome (no home line) and TestSigninMemHooksWired.
mut "M4 the home sample missing" signin_home.go '\tsigninMemHome\(filepath\.Join\(loginStateDir\(\), signinSummaryPrefix\+uid\)\)[^\n]*\n' ''
# M5: TestSigninMemReplacement (a replaced attempt bound).
mut "M5 SSAID-PREP keeps the earlier attempt" signin_mem.go '(defer signinMemMu\.Unlock\(\)\n)\tsigninMemCancelLocked\(signinMemCur\)\n\tif !ok \{' '\1\tif !ok {'
# M6: TestSigninMemReplacement (another identity's attempt bound).
mut "M6 any identity binds" signin_mem.go '\|\| !hmac\.Equal\(id\[:\], a\.id\[:\]\)' ''
# M7: TestSigninMemReplacement (a failed sign-in's attempt published).
mut "M7 a failed sign-in is not settled" signin_mem.go '(func signinMemSettle\(a \*signinMemAttempt\) \{\n).*?\n\}\n' '\1\t_ = a\n}\n'
# M8: TestSigninMemSlowSignin (start buffered before publication is lost).
mut "M8 the buffered start not published" signin_mem.go '\tif a\.hasStart \{\n\t\tbody \+= signinMemLine\("start", a\.start\)\n\t\}\n' ''
# M9: TestSigninMemParseMeminfo's truncated case.
mut "M9 a truncated line accepted" signin_mem.go 'dup \|\| !complete \|\|' 'dup ||'
# M10: TestSigninMemParseHWM (VmRSS for VmHWM).
mut "M10 VmRSS read for VmHWM" signin_mem.go 'v, ok := memFields\(b, "VmHWM:"\)\n\treturn v\["VmHWM:"\], ok' 'v, ok := memFields(b, "VmRSS:")\n\treturn v["VmRSS:"], ok'
# M11: TestSigninMemHooksWired (ROAM-IN publishes before the marker).
mut "M11 the publish before the worker run" main.go '(\tdefer signinMemSettle\(memAttempt\)\n)' '\1\tsigninMemPublish(memAttempt)\n'

[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
