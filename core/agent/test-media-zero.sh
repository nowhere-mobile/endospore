#!/usr/bin/env bash
# test-media-zero.sh [--mutate] -- runs media_zero_test.go (NWP-20270102-05: each #media restore counts the empty
# files its head holds, by type class and folder, never a name; roam.log and the session's issue report carry the
# counts as `media_zero`; nothing is deleted). --mutate re-runs it against a COPY of the package and of
# nowhere_roamd.sh with each part broken in turn. Each mutant must be CONVICTED by its test's `--- FAIL`; one that
# fails to apply, or fails to compile, counts as a failure.
# Files the mutants plant into: media_zero.go, main.go, report_issue.go, nowhere_roamd.sh.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run 'MediaZero' .)

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

# A repo-shaped copy: the roamd pins read ../vendor-common/bin/nowhere_roamd.sh from the package.
P="$W/core/agent"; mkdir -p "$P" "$W/core/vendor-common/bin" || exit 2
cp ./*.go go.mod go.sum "$P"/ && cp -r blindrsa third_party "$P"/ || exit 2
cp ../vendor-common/bin/nowhere_roamd.sh "$W/core/vendor-common/bin/" || exit 2
fails=0
# mut <label> <file, relative to the copy's core/agent> <python-regex> <replacement> <the test that must convict it>:
# apply to the copy, run the suite there, require that test's own `--- FAIL`, then restore the file.
mut() {
  local label="$1" f="$2" conv="$5" res orig
  orig=$(mktemp -p "$W" orig.XXXX) || exit 2
  cp "$P/$f" "$orig"
  if python3 -I - "$P/$f" "$3" "$4" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p,encoding='utf-8').read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or len(re.findall(pat,s,flags=re.S))!=1 or n==s: sys.exit(1)
open(p,'w',encoding='utf-8').write(n)
PY
  then
    res=$(cd "$P" && "${RUN[@]}" 2>&1)
    if [[ "$res" == *'[build failed]'* || "$res" == *'[setup failed]'* ]]; then echo "  BROKEN    $label -- did not compile"; fails=$((fails+1))
    elif [[ "$res" == *"--- FAIL: $conv "* ]]; then echo "  convicted $label (by $conv)"
    else echo "  SURVIVED  $label (wanted --- FAIL: $conv)"; fails=$((fails+1)); fi
  else
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1))
  fi
  cp "$orig" "$P/$f"
  rm -f "$orig"
}
mut "M1 the size test is inverted" media_zero.go \
  'if r\.Size != 0 \{' 'if r.Size == 0 {' TestMediaZeroCensusCounts
mut "M2 the .nomedia skip is dropped" media_zero.go \
  ' \|\| path\.Base\(rel\) == "\.nomedia"' '' TestMediaZeroCensusCounts
mut "M3 the class map loses vid" media_zero.go \
  '\t"mp4": "vid", "3gp": "vid", "mkv": "vid", "webm": "vid", "mov": "vid",\n' '' TestMediaZeroCensusCounts
mut "M4 the scope test is widened to every profile" main.go \
  'if strings\.HasSuffix\(profile, "#media"\) \{\n(\t+noteMediaZero)' 'if true {\n\1' TestMediaZeroRestoreWiring
mut "M5 the uid check in mergeMediaZero is dropped" media_zero.go \
  ' \|\| uid == "" \|\| strings\.Trim\(uid, "0123456789"\) != ""' '' TestMediaZeroMerge
mut "M6 the #media restore line does not export NOWHERE_MEDIAZERO_OUT" ../vendor-common/bin/nowhere_roamd.sh \
  'NOWHERE_MEDIAZERO_OUT="\$STATE/mediazero\.\$uid" ' '' TestMediaZeroRoamdExport
mut "M7 the in arm does not remove mediazero.<uid>" ../vendor-common/bin/nowhere_roamd.sh \
  ' "\$STATE/mediazero\.\$uid" 2>/dev/null' ' 2>/dev/null' TestMediaZeroRoamdInClears
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
