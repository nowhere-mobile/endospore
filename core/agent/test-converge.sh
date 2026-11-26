#!/usr/bin/env bash
# test-converge.sh [--mutate] -- runs the convergence tests (NWP-20261209-03, slice 1b of docs/multi-device-convergence.md:
# first-wins carry behind NOWHERE_CONVERGE, converge.go); --mutate re-runs them against copies of converge.go and main.go
# with each piece broken in turn, injected with `go test -overlay`, so the source tree is never edited. Each mutant must be
# CONVICTED by a `--- FAIL` of the test named for it; one that does not apply, does not compile, or fails another test only
# counts as a failure. M17 restores RF-007's defect. M16 changes only manifest metadata (no restored file, no chunk count): Off and Measure compare
# every published byte, so it must still be convicted (RF-006).
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='Converge'

out=$(go test -count=1 -run "$RUN_RE" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <want test> <file> <old> <new>: replaces the FIRST exact match of old in file
  local label="$1" want="$2" src="$3" m ov out rc
  shift 3
  m=$(mktemp -p "$W" mut.XXXX.go) && ov=$(mktemp -p "$W" ov.XXXX.json) || { echo "  INERT     $label -- no temp file"; fails=$((fails+1)); return; }
  python3 -I - "$src" "$m" "$@" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import sys
src, dst, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
s = open(src).read()
for k in range(0, len(pairs), 2):
    old, new = pairs[k], pairs[k + 1]
    if old not in s:
        sys.exit(1)
    s = s.replace(old, new, 1)
open(dst, 'w').write(s)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; fails=$((fails+1)); return
  fi
  out=$(go test -count=1 -overlay "$ov" -run "$RUN_RE" . 2>&1); rc=$?
  if ! score_mutant "$label" "$rc" "$out"; then fails=$((fails+1)); return; fi
  if [[ "$out" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG-TEST $label -- $want did not fail"; fails=$((fails+1))
  fi
}
mut "M1 measure applies the verdicts" TestConvergeMeasure converge.go \
  $'\tp.apply = p.mode == cvOn\n\treturn p\n}\n\n// convergeKeySet' $'\tp.apply = p.mode != cvOff\n\treturn p\n}\n\n// convergeKeySet'
mut "M2 off writes the base" TestConvergeOff converge.go \
  $'func convergeBaseFile(ref string) string {\n\td := convergeDir()' \
  $'func convergeBaseFile(ref string) string {\n\td := filepath.Join(os.Getenv("NOWHERE_STATE"), "converge")'
mut "M3 the side read from the vault alone" TestConvergeAcrossScopesFromDE converge.go \
  $'\t\tfor u := range convergeMoved(b.Sum, rs) {\n' $'\t\tfor u := range convergeMoved(b.Sum, rs) {\n\t\t\tif sc != "" {\n\t\t\t\tbreak\n\t\t\t}\n'
mut "M4 the pin ignored" TestConvergeSamePackage converge.go \
  $'\tfor u := range convergeLoadPins(profile, pass) {\n\t\tremote[u] = true\n\t}\n' ''
mut "M5 absence deletes without Gone" TestConvergeDeletion converge.go \
  '!has && gone[u] && !p.remote[u]' '!has && !p.remote[u]'
mut "M6 same bytes counted as a discard" TestConvergeSameBytes converge.go \
  $'\t\tcase inL && ld == rd:\n\t\t\tc.same++' $'\t\tcase false:\n\t\t\tc.same++'
mut "M7 the stale-base exemption without a fold" TestConvergeStaleBase converge.go \
  $'\treturn p != nil && p.apply && p.why == ""\n}' $'\treturn p != nil\n}'
mut "M8 per-bundle #keys grouping under measure" TestConvergeKeysSpan main.go \
  'strings.HasSuffix(profile, "#keys") && convergeMode() == cvOn {' 'strings.HasSuffix(profile, "#keys") && convergeMode() != cvOff {'
mut "M9 the session state outside the receipts" TestConvergePinsEndWithSession converge.go \
  $'\td := restoreReceiptDir()\n\tif d == "" {\n\t\treturn ""\n\t}\n\treturn filepath.Join(d, "converge")' \
  $'\td := os.Getenv("NOWHERE_STATE")\n\tif d == "" {\n\t\treturn ""\n\t}\n\treturn filepath.Join(d, "converge")'
mut "M10 the session deletion record ignored" TestConvergeDeletion converge.go \
  'dels := convergeLoadDels(bare, pass)' 'dels := map[string]bool{}'
mut "M11 a moved head takes today's path" TestConvergeMovedHead converge.go \
  'p.refuse = p.mode == cvOn' 'p.refuse = false'
mut "M12 the convergence carry ignores the unfetched carry" TestConvergeCarryOverlap converge.go \
  '		if _, ok := already[u]; ok {' '		if false {'
mut "M13 an app moved outside the verdicts is exempt" TestConvergeAppsMovedOutsideVerdict converge.go \
  $'\t\t\t\treturn doubt("apps-moved")' $'\t\t\t\tcontinue'
mut "M14 the #apps push is never exempt from STALE BASE" TestConvergeAppsStaleBase converge.go \
  $'\treturn p != nil && p.apply && p.why == ""\n}' $'\treturn p != nil && p.apply && p.why == "" && p.scope != "#apps"\n}'
mut "M15 the #apps carry is not checked" TestConvergeAppsCarryCheck converge.go \
  $'\tp.carried = false\n\tidx := appManifestLines(src)' $'\tif true {\n\t\tp.carried = true\n\t\treturn\n\t}\n\tidx := appManifestLines(src)'
mut "M16 measure changes the published metadata, not the files" TestConvergeMeasure main.go \
  $'\tpkgBytes = mergeCarried(pkgBytes, cvPkg)' $'\tif cvPlan != nil {\n\t\tpkgBytes = mergeCarried(pkgBytes, map[string]int64{"cv.measure": 1})\n\t}\n\tpkgBytes = mergeCarried(pkgBytes, cvPkg)'
mut "M17 a local removal is not a discard (RF-007)" TestConvergeRemovedLocalDiscard converge.go \
  $'\t\tcase localMoved && local != nil:' $'\t\tcase localMoved && inL:'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
