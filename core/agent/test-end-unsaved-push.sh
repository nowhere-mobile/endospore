#!/usr/bin/env bash
# test-end-unsaved-push.sh [--mutate] -- runs the push-licence cases (end_unsaved_push_test.go; NWP-20261101-05, Q070):
# two sign-outs in a row that could not reach the store license END-UNSAVED with no wallet publish, and
# GET-LOGOFF-REFUSAL gains a PUSH line. NWP-20261220-05: a lease the gateway answered 5xx is stashed by the push,
# recorded as the "server" cause, carried by SEAL-DELTA and NOT counted toward END-UNSAVED. --mutate re-runs them
# against end_unsaved.go / main.go / seal_delta.go with each guard broken in turn, restoring all three files on exit. Each mutant must be CONVICTED by a real `--- FAIL`; one that fails to apply or
# to compile is a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
EU=end_unsaved.go
MN=main.go
SD=seal_delta.go
trap 'for f in "$EU" "$MN" "$SD"; do if [ -f "$W/$f.orig" ]; then cp -f "$W/$f.orig" "$f"; fi; done; rm -rf "$W"' EXIT
RUN=(go test -count=1 -run 'EndUnsavedPush|GetLogoffRefusal_PushLine|VerdictSavedAny' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

cp "$EU" "$W/$EU.orig"
cp "$MN" "$W/$MN.orig"
cp "$SD" "$W/$SD.orig"
fails=0
mut() { # mut <label> <file> <python expression over s that returns the mutated text, or None when it does not apply>
  local label=$1 file=$2 res
  python3 - "$file" "$3" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); cp -f "$W/$file.orig" "$file"; return; }
import re, sys
p, expr = sys.argv[1:3]
s = open(p).read()
n = eval(expr)
if n is None or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
  res=$("${RUN[@]}" 2>&1)
  if grep -qE '^\s*--- FAIL' <<<"$res"; then echo "  convicted $label"
  elif grep -qE 'build failed|\[setup failed\]' <<<"$res"; then echo "  BROKEN    $label -- the mutant did not compile"; fails=$((fails+1))
  else echo "  SURVIVED  $label"; fails=$((fails+1)); fi
  cp -f "$W/$file.orig" "$file"
}
one() { echo "(lambda r: r[0] if r[1] == 1 else None)(re.subn($1, $2, s, count=1))"; }
lit() { echo "(lambda a, b: s.replace(a, b) if s.count(a) == 1 else None)($1, $2)"; } # one literal, met exactly once
mut "U1 the licence at 1" "$EU" "$(one "r'const endUnsavedPushAfter = 2'" "'const endUnsavedPushAfter = 1'")"
mut "U2 recordSeal never resets the run" "$MN" "$(one "r'\tif verdictSavedAny\(out\) \{\n\t\tresetPushStuck\(\)[^\n]*\n\t\}\n'" "''")"
mut "U3 the push-licensed end calls endUnsavedWallet" "$EU" "$(one "r'\t\} else if !profileGoneNow\(r, name, pass\) \{'" "'\t}\n\tif !profileGoneNow(r, name, pass) {'")"
mut "U4 the PUSH line never written" "$EU" "$(one "r'\tif push > 0 \{'" "'\tif false && push > 0 {'")"
mut "U5 NONE when only push > 0" "$EU" "$(one "r'r == nil && media == 0 && push == 0'" "'r == nil && media == 0'")"
# NWP-20261220-05: the gateway-5xx cause and its counting rule.
PFC="'func pushFailCounts(cause string) bool { return cause != \"server\" }'"
SRV="'\t\t\tsealCause, sealHTTP = \"server\", srv\n'"
GUARD="'if cause, code := sealCauseGet(); !pushFailCounts(cause) {'"
SLINE="'\"[logind] logout user %s: the server refused the save (HTTP %d), not counted toward END-UNSAVED (Q070 licenses it for no network only) (NWP-20261220-05)\\\\n\",\n\t\t\t\t\t\tuid, code)\n'"
mut "G1 every status stashed" "$MN" "$(lit "'if st == \"\" || code < 500 || code > 599 {'" "'if st == \"\" {'")"
mut "G2 a 5xx counted" "$MN" "$(lit "$PFC" "'func pushFailCounts(cause string) bool { return true }'")"
mut "G3 the stash never consumed" "$MN" "$(one "r'\tos\.Remove\(p\)\n\tif err != nil \{\n\t\treturn 0\n'" "'\tif err != nil {\n\t\treturn 0\n'")"
mut "G4 the cause set on an OK verdict" "$MN" "$(lit "'\t\tseq = sealLandedSeq.Add(1)'" "'\t\tif srv != 0 {\n\t\t\tsealCause, sealHTTP = \"server\", srv\n\t\t}\n\t\tseq = sealLandedSeq.Add(1)'")"
mut "G5 SEAL-DELTA drops the cause" "$SD" "$(one "r'\tr\.Cause = sealCause[^\n]*\n'" "''")"
mut "G6 recordSeal resets the run on a 5xx" "$MN" "$(lit "$SRV" "$SRV + '\t\t\tresetPushStuck()\n'")"
mut "G7 the helper resets the run on a 5xx" "$MN" "$(lit "$PFC" "'func pushFailCounts(cause string) bool {\n\tif cause == \"server\" {\n\t\tresetPushStuck()\n\t}\n\treturn cause != \"server\"\n}'")"
mut "G8 handleLogout bypasses the helper" "$MN" "$(lit "$GUARD" "'if cause, code := sealCauseGet(); cause == \"never\" {'")"
mut "G9 handleLogout resets the run on a 5xx" "$MN" "$(lit "$SLINE" "$SLINE + '\t\t\t\t\tresetPushStuck()\n'")"
mut "G10 the server branch counts as unreachable" "$MN" "$(lit "$SLINE" "'\"[logind] logout user %s: store unreachable, sign-out %d in a row (END-UNSAVED licensed at %d)\\\\n\",\n\t\t\t\t\t\tuid, notePushFailed(name, uid)+code*0, endUnsavedPushAfter)\n'")"
mut "G11 the seal start keeps the stash" "$MN" "$(one "r'\t\tclearServerStatus\(\)   // NWP-20261220-05[^\n]*\n'" "''")"
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
