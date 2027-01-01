#!/usr/bin/env bash
# test-keyless-read.sh [--mutate] -- NWP-20270108-10: the readers that hold a name and a passphrase but no data key read a
# sealed vault (vault_keyless.go): GET-TELPUB (main.go), SE-STATUS (se_tie.go, scope_tie.go), the sign-in's head prefetch
# (head_prefetch.go), the reason of a stranded save (main.go) and a restore's version compares (restore_preflight.go,
# copy_export.go). Vectors: testdata/sealed-heads-v1.json; codec: sealed_heads.go. Plain: the focused tests. --mutate
# copies the package into the temp root for every mutant, applies the mutant to THAT copy and runs the test named with it
# there: only a `--- FAIL` of that test convicts. A mutant that does not apply exactly once or does not compile is a
# failure. The working tree is never edited. MUTJOBS=<n> (default 1) judges n of them at once through ci/mutjobs.sh.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

out=$(go test -count=1 -run '^TestKeylessRead_' . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
# judge <label> <test> <dir>: run the one test in the copy <dir>/pkg and print the verdict; a job of mj_run. The temp
# directory stands beside the copy: go ignores a go.mod that lies in the temp root itself.
judge() {
  local lbl="$1 [$2]" want="$2" d="$3" res rc
  res=$(cd "$d/pkg" && TMPDIR="$d/tmp" GOTMPDIR="$d/tmp" go test -vet=off -gcflags='-N -l' -count=1 -run "^$want\$" . 2>&1); rc=$?
  rm -rf "$d"
  if [ "$rc" -ne 0 ] && [[ "$res" != *'build failed'* ]] && [[ "$res" != *"--- FAIL: $want ("* ]]; then
    echo "  BROKEN    $lbl -- the run ended without --- FAIL: $want"
    tail -n 15 <<<"$res"
    return 1
  fi
  score_mutant "$lbl" "$rc" "$res"
}
# mutate <label> <test> <file> <old> <new>: <old> must occur exactly once in <file>
mutate() {
  local lbl="$1" want="TestKeylessRead_$2" file="$3" old="$4" new="$5" d
  d=$(mktemp -d -p "$W" mut.XXXX) || { mj_now "  INERT     $lbl -- no temp directory" 1; return; }
  if ! mkdir "$d/pkg" "$d/tmp" || ! cp -R ./. "$d/pkg/" || ! python3 -I - "$d/pkg/$file" "$old" "$new" <<'PY'
import sys
p, old, new = sys.argv[1:]
s = open(p, encoding='utf-8').read()
if s.count(old) != 1: raise SystemExit('mutant anchor matches %d times: %s' % (s.count(old), old[:60]))
open(p, 'w', encoding='utf-8').write(s.replace(old, new))
PY
  then mj_now "  INERT     $lbl -- the mutation did not apply exactly once" 1; rm -rf "$d"; return; fi
  mj_run "$lbl" judge "$lbl" "$want" "$d"
}

mutate "K1 a k_box that does not open answers NOKEY" TelPubRefused vault_keyless.go \
  $'if !ok {\n\t\treturn nil, errKeylessClosed' $'if !ok && false {\n\t\treturn nil, errKeylessClosed'
mutate "K2 the slots that do not open are ignored" TelPubRefused vault_keyless.go \
  $'if closed != 0 {\n\t\treturn nil, errKeylessClosed' $'if closed < 0 {\n\t\treturn nil, errKeylessClosed'
mutate "K3 the header beside an open pass slot is not checked" TelPubRefused vault_keyless.go \
  $'if err != nil {\n\t\t\treturn nil, errKeylessDamaged' $'if err != nil {\n\t\t\treturn view, nil'
mutate "K4 a damaged form is sent to parseVault" TelPubRefused vault_keyless.go \
  $'\tcase vaultFormDamaged:\n\t\treturn nil, errKeylessDamaged\n' ''
mutate "K5 a scope is tied without its header" SEStatus scope_tie.go 'tied = err == nil' 'tied = true'
mutate "K6 the prefetch passes over a sealed manifest" Prefetch head_prefetch.go \
  $'\treturn v.Manifest\n' $'\tif v.V == sealedVaultV {\n\t\treturn ""\n\t}\n\treturn v.Manifest\n'
mutate "K7 an envelope at a bare head is opened" Prefetch head_prefetch.go 'if bare {' 'if bare && false {'
mutate "K8 K is derived in phase 2" Prefetch head_prefetch.go 'b, cands[i].k); m' 'b, deriveKey(cands[i].scope, pass)); m'
mutate "K9 the recovery slots are compared" Stranded vault_keyless.go 'if s.Kind != "recovery" {' 'if s.Kind != "" {'
mutate "K10 a known vault that cannot be read gives a verdict" Stranded vault_keyless.go \
  $'if stored == nil || known == nil {\n\t\treturn nil, nil\n\t}' $'if stored == nil {\n\t\treturn nil, nil\n\t}\n\tif known == nil {\n\t\tknown = stored\n\t}'
mutate "K11 a scope head that mixes the two forms is read as today's" SEStatus scope_tie.go \
  $'\t\tcase vaultFormDamaged:\n\t\t\treturn // damage is never "tied"\n' ''
mutate "K12 phase 1 derives the refs again" Prefetch head_prefetch.go \
  'ref, val, have := cands[i].home, "", false' 'ref, val, have := headKey(base, cands[i].scope, pass), "", false'

mj_drain
echo "== $((MJ_N - MJ_FAILS)) convicted, $MJ_FAILS not"
[ "$MJ_FAILS" -eq 0 ] && echo "== all mutations convicted" || { echo "== $MJ_FAILS mutation(s) not convicted"; exit 1; }
