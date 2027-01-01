#!/usr/bin/env bash
# test-signin-mem.sh [--mutate] -- runs signin_mem_test.go and the sign-in summary's widest-file pin (NWP-20261218-11:
# a sign-in's MemAvailable and swap at the gate, 15 s later and at home, and the login daemon's VmHWM), and the reap of a departed
# session's sign-in records with the writers it can overtake (NWP-20270108-21, TestSigninMemReap_*); --mutate re-runs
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
mut "M4 the home sample missing" signin_home.go '\tsigninMemHome\(dest, uid\)[^\n]*\n' ''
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
# NWP-20270108-21: the reap of a departed session's sign-in records.
# M13, M14, M19, M20: TestSigninMemReap_Names.
mut "M13 the round tags not removed" clean_storage.go ' \|\| strings\.HasPrefix\(n, roundTagFile\(last, ""\)\)' ''
mut "M14 the dot after the uid dropped from the match" clean_storage.go 'strings\.HasPrefix\(n, roundTagFile\(last, ""\)\)' 'strings.HasPrefix(n, last)'
# M15, M16, M21: TestSigninMemReap_LateAppend.
mut "M15 the marker not read again before the timing lines" signin_mem.go '(func signinAppendLive\([^\n]*\n(?:\t[^\n]*\n){3})\tif !signinMarkerNames\(dest, uid\) \{\n\t\treturn false, nil\n\t\}\n' '\1'
mut "M16 the marker not read again before the home sample" signin_mem.go '(\tsigninWriterAt\("home"\)\n(?:\t[^\n]*\n){2})\tif !signinMarkerNames\(dest, uid\) \{\n\t\treturn\n\t\}\n' '\1'
# M17: TestSigninMemReap_LateRecord.
mut "M17 the marker not read again before the record" signin_estimate.go '(\tdefer signinHomeLastMu\.Unlock\(\)\n)\tif !signinMarkerNames\(dest, uid\) \{\n\t\treturn nil\n\t\}\n' '\1'
# M18: TestSigninMemReap_NewOwner.
mut "M18 the uid in signin-home.last not compared" clean_storage.go ' && string\(m\[1\]\) == uid \{' ' {'
mut "M19 the call removed from cleanStorage" clean_storage.go '\t\treapSigninRecords\(dest, uid\)[^\n]*\n' ''
mut "M20 mediazero not removed" clean_storage.go ' \|\| n == "mediazero\."\+uid' ''
mut "M21 the marker not read in the publish" signin_mem.go '\tif !signinMemOwns\(a\) \{\n\t\tsigninMemCancelLocked\(a\)\n\t\tsigninMemMu\.Unlock\(\)\n\t\treturn\n\t\}\n' ''
# M22: TestSigninMemReap_NewOwner (its 257 bytes case).
mut "M22 the size of signin-home.last not checked" clean_storage.go 'if len\(b\) <= signinHomeLastMaxBytes \{' 'if len(b) >= 0 {'

[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
