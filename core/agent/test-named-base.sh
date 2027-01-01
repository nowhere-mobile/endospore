#!/usr/bin/env bash
# test-named-base.sh [--mutate] -- NWP-20270107-15: a base can name one of a move's stores (named_base.go), and the seven
# leaf readers under the export manifest, the restore preflight and the verify (main.go, wallet_restore.go,
# export_manifest.go) then ask that store and no other; a name that is not open fails as a failed store read. Runs the
# focused Go tests (named_base_test.go, on the fakes of gateway_store_test.go; the stores are gateway_store.go's).
# --mutate copies the package into the temp root for every mutant, applies the mutant to THAT copy and requires a
# `--- FAIL` of the test named for it. The working tree is never edited. A mutant that does not apply or does not compile
# is a failure.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"
SRC=$PWD

out=$(go test -count=1 -run '^TestNamedBase_' . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

FAILS=0
# mutate <label> <file> <test that convicts it, or "survives"> <python body: t is made from s>
# In a body, drop(sig) is s without the named-store branch of the function whose signature line starts with sig.
mutate() {
  local lbl="$1" f="$2" want="$3" body="$4" d o r nl=$'\n'
  d=$(mktemp -d -p "$W") || { FAILS=$((FAILS+1)); return; }
  cp -R "$SRC/." "$d/"
  if ! python3 -c "
import sys
f = sys.argv[1]
s = open(f, encoding='utf-8').read(); t = s
def once(old, new):
    if s.count(old) != 1: raise SystemExit('the anchor is there %d times' % s.count(old))
    return s.replace(old, new)
def drop(sig):
    i = s.index('\nfunc ' + sig); i = s.index('\n', i + 1) + 1
    if not s.startswith('\tif r, ok := namedStore(base); ok {', i): raise SystemExit('no branch first in ' + sig)
    return s[:i] + s[s.index('\n\t}\n', i) + 4:]
$body
if t == s: raise SystemExit('the mutant changed nothing')
open(f, 'w', encoding='utf-8').write(t)" "$d/$f"; then
    echo "  BROKEN    $lbl -- the mutant did not apply"; FAILS=$((FAILS+1)); rm -rf "$d"; return
  fi
  o=$(cd "$d" && go test -count=1 -run '^TestNamedBase_' . 2>&1); r=$?
  rm -rf "$d"
  if [ "$want" = survives ]; then
    if [ "$r" -eq 0 ] && [[ "$nl$o" == *"${nl}ok"[[:space:]]* ]]; then echo "  survived  $lbl"; return; fi
    echo "  BROKEN    $lbl -- the control did not survive"; tail -n 15 <<<"$o"; FAILS=$((FAILS+1)); return
  fi
  score_mutant "$lbl" "$r" "$o" || { FAILS=$((FAILS+1)); return; }
  # A panic ends the run at the first bad check, so the checks after it never judge the mutant.
  if [[ "$nl$o" == *"${nl}panic: "* ]]; then
    echo "  BROKEN    $lbl -- a test panicked"; tail -n 15 <<<"$o"; FAILS=$((FAILS+1)); return
  fi
  if [[ "$nl$o" != *"${nl}--- FAIL: $want "* ]]; then
    echo "  BROKEN    $lbl -- convicted, but not by $want"; FAILS=$((FAILS+1))
  fi
}

EACH=TestNamedBase_EachReaderAsksItsOwnStore
FORGOTTEN=TestNamedBase_ForgottenNameFails
echo "== mutations =="
mutate "N1: getRefBytes asks the process's gateway" main.go $EACH "
t = once('\t\treturn r.get(\"ref/\" + ref)\n', '\t\tr = storeReader{src: processCaps{}}\n\t\treturn r.get(\"ref/\" + ref)\n')"
mutate "N2: getRefBytesStrict uses get" wallet_restore.go TestNamedBase_PreflightAndVerifyReadTheDestination "
t = once('return r.getStrict(', 'return r.get(')"
mutate "N3: getBlob's branch removed" main.go $EACH "t = drop('getBlob(')"
mutate "N4: blobSize's branch removed" main.go $EACH "t = drop('blobSize(')"
mutate "N5: blobPresent's branch removed" export_manifest.go $EACH "t = drop('blobPresent(')"
mutate "N6: getBlobSoft's branch removed" export_manifest.go $EACH "t = drop('getBlobSoft(')"
mutate "N7: refExists's branch removed" main.go $EACH "t = drop('refExists(')"
mutate "N8: forget does nothing" named_base.go $FORGOTTEN "
t = once('\t\tdelete(namedStores, base)\n', '')"
mutate "N9: an unknown name falls through" named_base.go $FORGOTTEN "
t = once('checkRead(errNamedStoreNotOpen)', 'return storeReader{}, false')"
mutate "N10: a plain fail() for a name that is not open" named_base.go $FORGOTTEN "
t = once('checkRead(errNamedStoreNotOpen)', 'fail(errNamedStoreNotOpen.Error())')"
mutate "N11: getHeadBlob drops the process's cap" main.go TestNamedBase_DamagedHeadBlobDropsItsOwnCap "
t = once('r.src.invalidate(\"blob/\" + head)', '_ = r\n\t\t\tcapInvalidate(\"blob/\" + head)')"
mutate "control: a comment changed" named_base.go survives "
t = once('// nameStore opens a name for r.', '// nameStore opens one name for r.')"
[ "$FAILS" = 0 ] || { echo "$FAILS mutant(s) not scored as listed"; exit 1; }
echo "11 mutants convicted, the control survived"
