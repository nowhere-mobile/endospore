#!/usr/bin/env bash
# test-head-sums.sh [--mutate] -- runs the TestHeadSums tests in head_sums_test.go (NWP-20261215-03,
# docs/store-write-authorization.md §11.7): every lease that PUTs a head declares ref_sums, the SHA-256 of the exact
# bytes it will PUT, computed at that call after any re-fold; a POST /cap re-mint of a head declares the sum of the
# bytes its PUT sends, a tombstone the empty body's sum, and a blob key never declares one.
# --mutate re-runs them against main.go with each rule broken in turn, restoring the file after each mutant and on
# exit (the pristine copy lives in one scratch root, never beside the source). Each mutant names the test that must
# CONVICT it with a real `--- FAIL`; one that fails to apply or to compile is a failure. The control mutant (a comment)
# must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
. ./suite-report.sh
F=main.go
trap '[ -f "$W/$F.orig" ] && cp -f "$W/$F.orig" "$F"; rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN=(go test -count=1 -run 'TestHeadSums' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

cp "$F" "$W/$F.orig"
fails=0
# mut <label> <test that must convict it, or SURVIVE> <regex> <repl> [<count>] [<regex> <repl> <count> ...]
# count 0 replaces every match (at least one); otherwise exactly that many from the front, each required.
mut() {
  local label="$1" want="$2" res rc
  shift 2
  python3 - "$F" "$@" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); cp "$W/$F.orig" "$F"; return; }
import re,sys
p=sys.argv[1]
a=sys.argv[2:]
s=open(p).read()
while a:
    pat,rep=a[0],a[1]
    n=int(a[2]) if len(a)>2 and a[2].isdigit() else 1
    a=a[3:] if len(a)>2 and a[2].isdigit() else a[2:]
    s,c=re.subn(pat,lambda m: m.expand(rep),s,count=n,flags=re.S)
    if c<1 or (n and c!=n): sys.exit(1)
open(p,'w').write(s)
PY
  res=$("${RUN[@]}" 2>&1); rc=$?
  cp "$W/$F.orig" "$F"
  if [[ "$res" == *'build failed'* || "$res" == *'[setup failed]'* ]]; then
    echo "  BROKEN    $label -- the mutant did not compile"; grep -m3 -E '^#|\.go:[0-9]+' <<<"$res" | sed 's/^/            /'
    fails=$((fails+1)); return
  fi
  if [ "$want" = SURVIVE ]; then
    if [ "$rc" -eq 0 ] && [[ $'\n'"$res" == *$'\nok'* ]]; then echo "  survived  $label (control)"
    else echo "  CONVICTED $label -- the control must survive"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
    return
  fi
  if [ "$rc" -ne 0 ] && [[ "$res" == *"--- FAIL: $want "* ]]; then echo "  convicted $label (by $want)"
  elif [ "$rc" -ne 0 ] && [[ "$res" == *'--- FAIL'* ]]; then
    echo "  WRONG     $label -- failed, but not by $want"; grep -- '--- FAIL' <<<"$res" | sed 's/^/            /'; fails=$((fails+1))
  elif [ "$rc" -eq 0 ]; then echo "  SURVIVED  $label"; fails=$((fails+1))
  else echo "  BROKEN    $label -- no ok line and no --- FAIL line, rc=$rc"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
}
mut "S1 the entitled arm's sums are computed once before the first fold and reused" TestHeadSums_H2EachLeaseDeclaresTheBytesAtItsCall \
  '(\n)(\t\tdoFold\(w\)\n\t\tlprog := newLeaseProg\(refs\))' '\1\t\tfrozenSums := headSums(st, refs)\n\2' 1 \
  'headSums\(st, batches\[0\]\)' 'frozenSums' 0
mut "S2 the same, judged on the 409 path" TestHeadSums_H3The409RetryDeclaresTheReFoldedBytes \
  '(\n)(\t\tdoFold\(w\)\n\t\tlprog := newLeaseProg\(refs\))' '\1\t\tfrozenSums := headSums(st, refs)\n\2' 1 \
  'headSums\(st, batches\[0\]\)' 'frozenSums' 0
mut "S3 the 409 retry reuses the sums computed before its re-fold" TestHeadSums_H3The409RetryDeclaresTheReFoldedBytes \
  '(\t+)(doFold\(w\)\n\t+batches = leaseBatches\(refs, leaseBatchRefs\) // the re-fold re-keyed the fold blob\n\t+fmt\.Fprintf\(os\.Stderr, "  cap-flush: gateway refused the purchase)' '\1staleSums := headSums(st, batches[0])\n\1\2' 1 \
  '(gateway refused the purchase.*?)headSums\(st, batches\[0\]\)' '\1staleSums' 1
mut "S4 ref_sums dropped from the entitled arm" TestHeadSums_H2EachLeaseDeclaresTheBytesAtItsCall \
  'releaseCommits\(sess\.dk, batches\[0\]\), headSums\(st, batches\[0\]\)\)' 'releaseCommits(sess.dk, batches[0]), nil)' 1
mut "S5 ref_sums dropped from the free arm" TestHeadSums_H1APlainFlushDeclaresItsHeads \
  'releaseCommits\(sess\.dk, b\), headSums\(st, b\)\)' 'releaseCommits(sess.dk, b), nil)' 1
mut "S6 ref_sums dropped from the throwaway lease" TestHeadSums_H7AThrowawayLeaseDeclaresItsHeads \
  'gw\.lease\(plain, blind, refs, headSums\(st, refs\)\)' 'gw.lease(plain, blind, refs, nil)' 1
mut "S7 sum dropped from the POST /cap refresh" TestHeadSums_H5AReMintDeclaresTheSameBytes \
  '(err := capPutErrGuarded\(key, u, hdrs, data, func\(\) \(string, map\[string\]string, error\) \{\n\t+return gw\.writeCapBound\(key, profile, prior, )putSum\)' '\1"")' 1
mut "S8 the tombstone declares no sum" TestHeadSums_H4ATombstoneDeclaresTheEmptySum \
  'gwc\.writeCapBound\("ref/"\+ref, profile, prior, bodySum\(nil\)\)' 'gwc.writeCapBound("ref/"+ref, profile, prior, "")' 1
mut "S9 blob keys included" TestHeadSums_H1APlainFlushDeclaresItsHeads \
  '(\t\tif !strings\.HasPrefix\(k, "ref/"\) \{\n)(\t\t\tcontinue\n\t\t\}\n\t\tv, ok := st\.refs\[k\])' '\1\t\t\tif out == nil {\n\t\t\t\tout = map[string]string{}\n\t\t\t}\n\t\t\tout[k] = strings.TrimPrefix(k, "blob/")\n\2' 1
mut "C0 control: a comment in headSums" SURVIVE \
  '(func headSums\(st \*capState, b map\[string\]int64\) map\[string\]string \{\n)' '\1\t// a control mutant: a comment changes nothing\n' 1
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not scored as expected"; exit 1; }
