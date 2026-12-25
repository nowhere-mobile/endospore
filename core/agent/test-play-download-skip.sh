#!/usr/bin/env bash
# test-play-download-skip.sh [--mutate] -- NWP-20261102-01 (Q076): Play's download cache
# (com.android.vending/files/phonesky-download-service) is skipped by every seal walker and priced for the shrink guard,
# while an old head's deferred records there follow the existing fetched-then-gone carry rule (carried until the sign-in
# heal handled them, never dropped unfetched). NWP-20270104-05 (docs/product-decisions.md, 2026-12-20, saves stop
# carrying app caches): an app's cache/ and code_cache/ keep only their directory entries in walkChunks, tarDirTo and
# converge's local digest walk, priced for the shrink guard; unlike Play's cache, an old head's deferred record inside
# one is DROPPED by the carry (a deliberate exclusion); the exception list appCacheKeepPkgs ships empty.
# NWP-20270105-05: the save-change estimate (sealDeltaWalk, plain and change mode) and the legacy NOWHERE_SEAL_FULL=1
# progress pre-walk skip the same contents, so cache writes alone count as no change and the bar's total is the sealed
# bytes. Runs the focused Go tests; --mutate applies each of the 19 mutants (P1-P6, P3b, A1-A12) to a pristine copy of the source
# (restored on exit) and requires a real `--- FAIL`: a mutant that does not apply, or that does not compile, is a
# failure, never a conviction.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES="media_server.go incremental_seal.go main.go seal_app_cache.go converge.go seal_delta_walk.go"
restore() {
  local f
  for f in $FILES; do [ -f "$W/$f.orig" ] && cp "$W/$f.orig" "$f"; done
  return 0
}
for f in $FILES; do cp "$f" "$W/$f.orig" || exit 2; done
trap 'restore; rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"

RUN='PlayDownload|AppCache'
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0

FAILS=0
N=0
# mutate <label> <file> <test that must fail> <python body acting on s/t>
mutate() {
  local lbl="$1" file="$2" want="$3" body="$4" o
  N=$((N+1))
  restore
  if ! python3 -c "
import re
s = open('$file').read(); t = s
$body
if t == s: raise SystemExit('mutant did not apply')
open('$file','w').write(t)"; then
    echo "  FAIL  MUTATION BROKEN: $lbl"; FAILS=$((FAILS+1)); restore; return
  fi
  o=$(go test -count=1 -run "$RUN" . 2>&1)
  case "$o" in
    *"--- FAIL: $want"*) echo "  ok    convicted: $lbl" ;;
    *) echo "  FAIL  NOT CONVICTED (no --- FAIL: $want; a compile error is not a conviction): $lbl"; FAILS=$((FAILS+1)) ;;
  esac
  restore
}
echo "== mutations =="
mutate "P1: walkChunks' skip is removed" incremental_seal.go TestPlayDownloadSkippedByWalkChunks "
t = t.replace('if isPlayDownloadPath(rel) {', 'if false && isPlayDownloadPath(rel) {', 1)"
mutate "P2: walkChunks' dropped-bytes count is removed" incremental_seal.go TestPlayDownloadSkippedByWalkChunks "
t = re.sub(r'(isPlayDownloadPath\(rel\) \{.*?)dropped \+= subtreeBytes\(p\)\n', r'\1', t, count=1, flags=re.S)"
mutate "P3: tarDirTo's skip is removed" main.go TestPlayDownloadSkippedByTarDirTo "
t = t.replace('info.IsDir() && isPlayDownloadPath(rel)', 'false && isPlayDownloadPath(rel)', 1)"
mutate "P3b: tarDirTo's dropped-bytes count is removed" main.go TestPlayDownloadSkippedByTarDirTo "
t = t.replace('\t\t\tdropped += subtreeBytes(p) // priced for the shrink guard, same as walkChunks\n', '', 1)"
mutate "P4: the predicate also matches a longer sibling name" media_server.go TestIsPlayDownloadPath "
t = t.replace('strings.HasPrefix(rel, playDownloadRel+\"/\")', 'strings.HasPrefix(rel, playDownloadRel)', 1)"
mutate "P5: the carry's healHandled arm is removed (a fetched record is still carried)" main.go TestPlayDownloadDeferredCarriedUntilHealed "
t = t.replace('if healHandled[rel] {', 'if false && healHandled[rel] {', 1)"
mutate "P6: an unconditional isPlayDownloadPath drop is added to the carry (an unfetched record is dropped)" main.go TestPlayDownloadDeferredCarriedUntilHealed "
t = t.replace('if healHandled[rel] {', 'if isPlayDownloadPath(rel) {\n\t\t\t\tcontinue\n\t\t\t}\n\t\t\tif healHandled[rel] {', 1)"
mutate "A1: walkChunks' app cache skip is removed" incremental_seal.go TestAppCacheWalk "
t = t.replace('if cacheDir, _ := isAppCacheRel(rel); cacheDir {', 'if cacheDir, _ := isAppCacheRel(rel); false \x26\x26 cacheDir {', 1)"
mutate "A2: walkChunks does not visit the app cache folder's own entry" incremental_seal.go TestAppCacheRestore "
t = t.replace('\t\t\t\tvisit(p, rel, info)\n\t\t\t\tdropped += subtreeBytes(p)\n', '\t\t\t\tdropped += subtreeBytes(p)\n', 1)"
mutate "A3: walkChunks does not price the app cache folder's contents" incremental_seal.go TestAppCacheWalk "
t = t.replace('\t\t\t\tvisit(p, rel, info)\n\t\t\t\tdropped += subtreeBytes(p)\n', '\t\t\t\tvisit(p, rel, info)\n', 1)"
mutate "A4: tarDirTo's app cache skip is removed" main.go TestAppCacheWalk "
t = t.replace('if cacheDir, _ := isAppCacheRel(rel); info.IsDir() \x26\x26 cacheDir {', 'if cacheDir, _ := isAppCacheRel(rel); false \x26\x26 cacheDir {', 1)"
mutate "A5: the predicate matches any cache component" seal_app_cache.go TestAppCacheRel "
t = t.replace('\tpkg, held, next := sealWriterParts(rel)\n', '\tfor i, c := range strings.Split(rel, \x22/\x22) {\n\t\tif n := len(strings.Split(rel, \x22/\x22)); c == \x22cache\x22 || c == \x22code_cache\x22 {\n\t\t\treturn i == n-1, i < n-1\n\t\t}\n\t}\n\tpkg, held, next := sealWriterParts(rel)\n', 1)"
mutate "A6: the predicate ignores the keep list" seal_app_cache.go TestAppCacheKeepListShipsEmpty "
t = t.replace('|| appCacheKeepPkgs[pkg] {', '|| false \x26\x26 appCacheKeepPkgs[pkg] {', 1)"
mutate "A7: the carry's app cache drop is removed (an old head's cache record is carried)" main.go TestAppCacheCarry "
t = t.replace('if _, inCache := isAppCacheRel(rel); inCache {', 'if _, inCache := isAppCacheRel(rel); false \x26\x26 inCache {', 1)"
mutate "A8: converge's local digest walk reads app cache contents" converge.go TestAppCacheConvergeDigest "
t = t.replace('if cacheDir, _ := isAppCacheRel(rel); info.IsDir() \x26\x26 cacheDir {', 'if cacheDir, _ := isAppCacheRel(rel); false \x26\x26 cacheDir {', 1)"
mutate "A9: the exception list ships a package" seal_app_cache.go TestAppCacheKeepListShipsEmpty "
t = t.replace('var appCacheKeepPkgs = map[string]bool{}', 'var appCacheKeepPkgs = map[string]bool{\x22com.example.shipped\x22: true}', 1)"
mutate "A10: the delta walk's app cache skip is removed" seal_delta_walk.go TestAppCacheDeltaWalkPlain "
t = t.replace('if cacheDir, _ := isAppCacheRel(rel); cacheDir {', 'if cacheDir, _ := isAppCacheRel(rel); false \x26\x26 cacheDir {', 1)"
mutate "A11: the delta walk's app cache skip has no skipPre entry (a listed key below it counts as deleted)" seal_delta_walk.go TestAppCacheDeltaWalkDeleted "
t = t.replace('isAppCacheRel(rel); cacheDir {\n\t\t\t\t\tskipPre = append(skipPre, sealDeltaIdxKey(scope, rel))\n', 'isAppCacheRel(rel); cacheDir {\n', 1)"
mutate "A12: the legacy full-seal progress pre-walk's app cache skip is removed" main.go TestAppCacheFullSealTotal "
t = t.replace('if cacheDir, _ := isAppCacheRel(filepath.ToSlash(rel)); cacheDir {', 'if cacheDir, _ := isAppCacheRel(filepath.ToSlash(rel)); false \x26\x26 cacheDir {', 1)"
[ "$FAILS" = 0 ] || { echo "$FAILS mutant(s) not convicted"; exit 1; }
echo "$N mutants convicted"
