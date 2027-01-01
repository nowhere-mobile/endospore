#!/usr/bin/env bash
# test-wauth-twins.sh [--mutate] -- runs the W-twin cases (wauth_twins_test.go; NWP-20261218-08,
# docs/store-write-authorization.md §11.5, §11.9 A1): !wauth-prev, !wauth-retag and !wauth-mid are written beside
# their !bill twins slot for slot, removed with them, and read back so a later session's carry, re-tag and recovery
# present the prior W, and the /rebind body that names them (NWP-20270108-06): the two W alone when both are known,
# {old, new} otherwise, and {old, new} once after an older gateway's 400 "no profile". --mutate re-runs them against
# a COPY of the package with each part broken in turn; the tree is never touched. Each mutant must be CONVICTED by a
# real `--- FAIL` of the test named beside it; one that fails to apply or to compile is a failure. The control mutant
# (a comment) must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
. ./suite-report.sh
RUN=(go test -count=1 -timeout 300s -run 'TestWauthTwins' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
# apply <dir> <file> <python expression over s that returns the mutated text, or None when it does not apply>
apply() {
  local dir=$1 file=$2 expr=$3
  (cd "$dir" && python3 - "$file" "$expr" <<'PY'
import re, sys
p, expr = sys.argv[1:3]
s = open(p).read()
n = eval(expr)
if n is None or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
  )
}
# mut <label> <test> <file> <expr>: the mutant must be convicted, and <test> must be among the failures.
mut() {
  local label=$1 test=$2 file=$3 expr=$4 P res rc nl=$'\n'
  P=$(mktemp -d -p "$W") || { fails=$((fails+1)); return; }
  cp -a . "$P/agent" && rm -f "$P"/agent/*.orig
  if ! apply "$P/agent" "$file" "$expr"; then
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); rm -rf "$P"; return
  fi
  res=$(cd "$P/agent" && "${RUN[@]}" 2>&1); rc=$?
  if score_mutant "$label" "$rc" "$res"; then
    if [[ "$nl$res" == *"$nl--- FAIL: $test "* ]]; then echo "    by $test"
    else echo "    NOT BY $test -- the named assertion did not fail"; fails=$((fails+1)); fi
  else
    fails=$((fails+1))
  fi
  rm -rf "$P"
}
# control <label> <file> <expr>: a mutant that changes no behaviour, which must SURVIVE.
control() {
  local label=$1 file=$2 expr=$3 P res rc nl=$'\n'
  P=$(mktemp -d -p "$W") || { fails=$((fails+1)); return; }
  cp -a . "$P/agent" && rm -f "$P"/agent/*.orig
  if ! apply "$P/agent" "$file" "$expr"; then
    echo "  INERT     $label -- the control did not apply"; fails=$((fails+1)); rm -rf "$P"; return
  fi
  res=$(cd "$P/agent" && "${RUN[@]}" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && [[ "$nl$res" == *"${nl}ok"* ]]; then echo "  survived  $label (control)"
  else echo "  CONTROL FAILED $label -- a no-op change failed the suite"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
  rm -rf "$P"
}
one() { echo "(lambda r: r[0] if r[1] == 1 else None)(re.subn($1, $2, s, count=1))"; }

mut "M1 !wauth-prev not written by repointScopes" TestWauthTwinsRotationWritesPrev scope_repoint.go \
  "$(one "r'\[\]string\{scopeBillPrevKey, scopeBillMidKey, scopeBillRetagKey\}'" "'[]string{scopeBillMidKey, scopeBillRetagKey}'")"
mut "M2 !wauth-mid not written by repointScopes" TestWauthTwinsChainWritesMid scope_repoint.go \
  "$(one "r'\[\]string\{scopeBillPrevKey, scopeBillMidKey, scopeBillRetagKey\}'" "'[]string{scopeBillPrevKey, scopeBillRetagKey}'")"
mut "M3 !wauth-retag not written by billRetagPush" TestWauthTwinsRetagPushIsCappedAndPositional scope_index.go \
  "$(one "r'\tsetWauthTwin\(idx, scopeBillRetagKey\) // NWP-20261218-08[^\n]*\n'" "''")"
mut "M4 !wauth-prev not deleted with !bill-prev" TestWauthTwinsDropRemovesBoth main.go \
  "$(one "r'\t\tdelete\(cidx, scopeWauthPrevKey\)[^\n]*\n'" "''")"
mut "M5 !wauth-mid not deleted with !bill-mid" TestWauthTwinsDropRemovesBoth main.go \
  "$(one "r'\t\tdelete\(cidx, scopeWauthMidKey\)\n'" "''")"
mut "M6 !wauth-retag not settled with !bill-retag" TestWauthTwinsDropRemovesBoth main.go \
  "$(one "r'\t\tsetWauthTwin\(idx, scopeBillRetagKey\) // NWP-20261218-08[^\n]*\n'" "''")"
mut "M7 the carry retry ignores !wauth-prev" TestWauthTwinsCarryRetryPresentsPriorW scope_index.go \
  "$(one "r'\tpairWauthTwin\(idx, scopeBillPrevKey\)\n'" "''")"
mut "M8 W written raw in Ref" TestWauthTwinsRotationWritesPrev write_auth.go \
  "$(one "r'scopeRec\{Ref: billRefPrefix, Wrapped: strings.Join\(ws, \",\"\)\}'" "'scopeRec{Ref: billRefPrefix + strings.Join(ws, \",\"), Wrapped: strings.Join(ws, \",\")}'")"
mut "M9 empty W slots compacted" TestWauthTwinsRetagPushIsCappedAndPositional write_auth.go \
  "$(one "r'Wrapped: strings.Join\(ws, \",\"\)\}'" "'Wrapped: strings.Trim(strings.Replace(strings.Join(ws, \",\"), \",,\", \",\", -1), \",\")}'")"
mut "M10 a twin of the wrong slot count is paired anyway" TestWauthTwinsOldHeadAndBadTwins write_auth.go \
  "$(one "r'len\(keys\) == 0 \|\| len\(ws\) != len\(keys\)'" "'len(keys) == 0'")"
# NWP-20270108-06: the /rebind body names each side once, by W when both are known, with one narrow fallback.
mut "M11 old and new sent beside the W fields again" TestWauthTwinsRotationCarrySettles billing.go \
  "$(one "r'(map\[string\]string\{\"old_write_auth\": ow, \"new_write_auth\": nw)\}'" "lambda m: m.group(1) + ', \"old\": oldRef, \"new\": newRef}'")"
mut "M12 the fallback removed" TestWauthTwinsOldGatewayFallback billing.go \
  "$(one "r'if err == nil && byWriteAuth && code'" "'if false && err == nil && byWriteAuth && code'")"
mut "M13 the fallback taken on any 400" TestWauthTwinsOldGatewayFallback billing.go \
  "$(one "r'(byWriteAuth && code == http.StatusBadRequest) && reason == \"no profile\"'" "lambda m: m.group(1)")"
mut "M14 the write-authority form sent when only one W is known" TestWauthTwinsCarryRetryPresentsPriorW billing.go \
  "$(one "r'(writeAuthFor\(newRef\); ow != \"\") && (nw != \"\")'" "lambda m: m.group(1) + ' || ' + m.group(2)")"
control "C1 a comment reworded" write_auth.go \
  "$(one "r'// wauthTwinOf maps each !bill twin key to its W twin key\.'" "'// wauthTwinOf names the W twin key of each !bill twin key.'")"
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
