#!/usr/bin/env bash
# test-head-envelope-read.sh [--mutate] -- NWP-20270108-09: a scope restore (resolveKeyHeadSEWith, main.go) and both reads
# of the stored wallet (readStoredWalletStrict in wallet_restore.go, readStoredWalletSoft in billing.go) open a raw-head
# envelope (sealed_heads.go), a refused one stops the read, and no publisher replaces a refused #wallet envelope. Runs
# head_envelope_read_test.go. --mutate copies the package into the temp root and breaks that copy in turn, E1 to E11; the
# working tree is never edited. A mutant is convicted only when the test named with it prints `--- FAIL`; one that does not
# apply exactly once, or does not compile, counts as a failure. The mutants are built without optimisation, which is faster.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN='^TestHeadEnvelopeRead_'

out=$(go test -count=1 -timeout 300s -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

PKG="$W/pkg"
mkdir "$PKG" || exit 2
cp -R ./* "$PKG"/ || exit 2
fails=0
# mut <label> <test that must FAIL> <file> <old> <new>: <old> must occur exactly once in <file>
mut() {
  local label="$1 [$2]" want="$2" file="$3" res rc
  cp -f "$file" "$PKG/$file" || exit 2
  if ! python3 -I - "$PKG/$file" "$4" "$5" <<'PY'
import sys
p, old, new = sys.argv[1:]
s = open(p, encoding='utf-8').read()
if s.count(old) != 1:
    raise SystemExit('mutant anchor matches %d times: %s' % (s.count(old), old[:60]))
open(p, 'w', encoding='utf-8').write(s.replace(old, new))
PY
  then echo "  INERT     $label -- the mutation did not apply exactly once"; fails=$((fails+1)); cp -f "$file" "$PKG/$file"; return; fi
  res=$(cd "$PKG" && go test -vet=off -gcflags='-N -l' -count=1 -timeout 300s -run "$RUN" . 2>&1); rc=$?
  cp -f "$file" "$PKG/$file" || exit 2
  if [ "$rc" -ne 0 ] && [[ "$res" == *'--- FAIL'* ]] && [[ "$res" != *"--- FAIL: $want ("* ]]; then
    echo "  MISSED    $label -- it did not fail; these did:"
    grep -- '--- FAIL' <<<"$res"
    fails=$((fails+1))
    return
  fi
  score_mutant "$label" "$rc" "$res" || fails=$((fails+1))
}
T=TestHeadEnvelopeRead
REFUSED='fail("head envelope refused -- the store served a damaged head")'
mut "E1 a refused envelope falls through to the raw-head return" "${T}_MediaRefused" main.go \
  "$REFUSED" 'return k, blob, head, true'
mut "E2 the envelope's own bytes returned as the manifest" "${T}_Media" main.go \
  'return k, headBlobGet(base, manifest), head, true' 'return k, blob, head, true || manifest == ""'
mut "E3 the inner hash returned as the head" "${T}_Media" main.go \
  'return k, headBlobGet(base, manifest), head, true' 'return k, headBlobGet(base, manifest), manifest, true'
mut "E4 the bare check removed" "${T}_BareRefused" main.go \
  $'if receiptBaseName(name) == name {\n\t\t\tfail("head envelope at' $'if false {\n\t\t\tfail("head envelope at'
mut "E5 a refused envelope returned as ok=false" "${T}_MediaRefused" main.go \
  "$REFUSED" 'return nil, nil, "", false'
mut "E6 a refused envelope is walletDamage" "${T}_WalletRefused" wallet_restore.go \
  'return errors.Is(err, errWalletBlobDamaged) ||' \
  'return errors.Is(err, errWalletEnvelopeRefused) || errors.Is(err, errWalletBlobDamaged) ||'
mut "E7 a refused wallet read as no wallet" "${T}_WalletRefused" wallet_restore.go \
  'return nil, nil, errWalletEnvelopeRefused' 'return nil, nil, nil'
mut "E8 the inner wallet blob read without its hash check" "${T}_WalletInner" wallet_restore.go \
  'if blob, err = walletBlobVerified(base, inner); err != nil {' 'if blob = getBlob(base, inner); err != nil {'
mut "E9 sealWallet ignores refused" "${T}_DirectPublish" billing.go \
  $'if refused {\n\t\t\tfmt.Fprintf' $'if false && refused {\n\t\t\tfmt.Fprintf'
mut "E10 storedWalletForDurable ignores refused" "${T}_DurableSoft" billing.go \
  $'if refused {\n\t\t\treturn nil, errStoredWalletUnreadable' $'if false && refused {\n\t\t\treturn nil, errStoredWalletUnreadable'
mut "E11 refused for a raw blob that does not open too" "${T}_DirectPublish" billing.go \
  'w, refused = nil, false' 'w, refused = nil, true'

[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
