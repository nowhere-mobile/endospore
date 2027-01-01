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
# bytes. NWP-20270107-12: on shared storage (#media) a person's own top folder with a dot in its name is no app, so its
# cache/ and code_cache/ are saved; the predicate and its six callers are told the scope. NWP-20270108-05: the
# #media essential carry (carryMediaEssentialRels) leaves out a rel inside an app's cache folder, and the shrink guard judges
# the stored head without those files (headWithoutAppCache), the walk's credit for the ones on this phone taken back. Runs the focused Go tests; --mutate applies each
# of the 40 mutants (P1-P6, P3b, A1-A33) to a pristine copy of the source (restored on exit) and requires a real
# `--- FAIL`: a mutant that does not apply, or that does not compile, is a failure, never a conviction.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES="media_server.go incremental_seal.go main.go seal_app_cache.go converge.go seal_delta_walk.go media_carry.go"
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
  o=$(go test -count=1 -run "^${want%%/*}\$" . 2>&1) # only the test that must fail: the plain run above ran them all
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
t = t.replace('if cacheDir, _ := isAppCacheRel(rel, shared); cacheDir {', 'if cacheDir, _ := isAppCacheRel(rel, shared); false \x26\x26 cacheDir {', 1)"
mutate "A2: walkChunks does not visit the app cache folder's own entry" incremental_seal.go TestAppCacheRestore "
t = t.replace('\t\t\t\tvisit(p, rel, info)\n\t\t\t\tcacheBytes := subtreeBytes(p)\n', '\t\t\t\tcacheBytes := subtreeBytes(p)\n', 1)"
mutate "A3: walkChunks does not price the app cache folder's contents" incremental_seal.go TestAppCacheWalk "
t = t.replace('dropped += cacheBytes\n\t\t\t\tst.cacheDropped', 'st.cacheDropped', 1)"
mutate "A4: tarDirTo's app cache skip is removed" main.go TestAppCacheWalk "
t = t.replace('if cacheDir, _ := isAppCacheRel(rel, shared); info.IsDir() \x26\x26 cacheDir {', 'if cacheDir, _ := isAppCacheRel(rel, shared); false \x26\x26 cacheDir {', 1)"
mutate "A5: the predicate matches any cache component" seal_app_cache.go TestAppCacheRel "
t = t.replace('\tpkg, held, next := sealWriterParts(rel)\n', '\tfor i, c := range strings.Split(rel, \x22/\x22) {\n\t\tif n := len(strings.Split(rel, \x22/\x22)); c == \x22cache\x22 || c == \x22code_cache\x22 {\n\t\t\treturn i == n-1, i < n-1\n\t\t}\n\t}\n\tpkg, held, next := sealWriterParts(rel)\n', 1)"
mutate "A6: the predicate ignores the keep list" seal_app_cache.go TestAppCacheKeepListShipsEmpty "
t = t.replace('|| appCacheKeepPkgs[pkg] {', '|| false \x26\x26 appCacheKeepPkgs[pkg] {', 1)"
mutate "A7: the carry's app cache drop is removed (an old head's cache record is carried)" main.go TestAppCacheCarry "
t = t.replace('if _, inCache := isAppCacheRel(rel, isSharedMediaScope(profile)); inCache {', 'if _, inCache := isAppCacheRel(rel, isSharedMediaScope(profile)); false \x26\x26 inCache {', 1)"
mutate "A8: converge's local digest walk reads app cache contents" converge.go TestAppCacheConvergeDigest "
t = t.replace('if cacheDir, _ := isAppCacheRel(rel, isSharedMediaScope(profile)); info.IsDir() \x26\x26 cacheDir {', 'if cacheDir, _ := isAppCacheRel(rel, isSharedMediaScope(profile)); false \x26\x26 cacheDir {', 1)"
mutate "A9: the exception list ships a package" seal_app_cache.go TestAppCacheKeepListShipsEmpty "
t = t.replace('var appCacheKeepPkgs = map[string]bool{}', 'var appCacheKeepPkgs = map[string]bool{\x22com.example.shipped\x22: true}', 1)"
mutate "A10: the delta walk's app cache skip is removed" seal_delta_walk.go TestAppCacheDeltaWalkPlain "
t = t.replace('if cacheDir, _ := isAppCacheRel(rel, scope == \x22media\x22); cacheDir {', 'if cacheDir, _ := isAppCacheRel(rel, scope == \x22media\x22); false \x26\x26 cacheDir {', 1)"
mutate "A11: the delta walk's app cache skip has no skipPre entry (a listed key below it counts as deleted)" seal_delta_walk.go TestAppCacheDeltaWalkDeleted "
t = t.replace('isAppCacheRel(rel, scope == \x22media\x22); cacheDir {\n\t\t\t\t\tskipPre = append(skipPre, sealDeltaIdxKey(scope, rel))\n', 'isAppCacheRel(rel, scope == \x22media\x22); cacheDir {\n', 1)"
mutate "A12: the legacy full-seal progress pre-walk's app cache skip is removed" main.go TestAppCacheFullSealTotal "
t = t.replace('if cacheDir, _ := isAppCacheRel(filepath.ToSlash(rel), isSharedMediaScope(profile)); cacheDir {', 'if cacheDir, _ := isAppCacheRel(filepath.ToSlash(rel), isSharedMediaScope(profile)); false \x26\x26 cacheDir {', 1)"
mutate "A13: the predicate ignores shared (a dotted folder of the person's is an app's)" seal_app_cache.go TestAppCacheSharedRel "
t = t.replace('if shared \x26\x26 !strings.HasPrefix(', 'if false \x26\x26 shared \x26\x26 !strings.HasPrefix(', 1)"
mutate "A14: with shared nothing is an app cache folder" seal_app_cache.go TestAppCacheSharedRel "
t = t.replace('if shared \x26\x26 !strings.HasPrefix(', 'if shared || false \x26\x26 !strings.HasPrefix(', 1)"
mutate "A15: walkChunksExcl passes false" incremental_seal.go TestAppCacheSharedWalk "
t = t.replace('isAppCacheRel(rel, shared)', 'isAppCacheRel(rel, false)', 1)"
mutate "A16: tarDirToExcl passes false" main.go TestAppCacheSharedWalk "
t = t.replace('isAppCacheRel(rel, shared)', 'isAppCacheRel(rel, false)', 1)"
mutate "A17: the full-seal progress pre-walk passes false" main.go TestAppCacheSharedFullSealTotal "
t = t.replace('isAppCacheRel(filepath.ToSlash(rel), isSharedMediaScope(profile))', 'isAppCacheRel(filepath.ToSlash(rel), false)', 1)"
mutate "A18: the deferred carry passes false" main.go TestAppCacheSharedCarry "
t = t.replace('isAppCacheRel(rel, isSharedMediaScope(profile)); inCache', 'isAppCacheRel(rel, false); inCache', 1)"
mutate "A19: converge's local digest walk passes false" converge.go TestAppCacheSharedConvergeDigest "
t = t.replace('isAppCacheRel(rel, isSharedMediaScope(profile))', 'isAppCacheRel(rel, false)', 1)"
mutate "A20: the delta walk passes false" seal_delta_walk.go TestAppCacheSharedDeltaWalk "
t = t.replace('isAppCacheRel(rel, scope == \x22media\x22)', 'isAppCacheRel(rel, false)', 1)"
mutate "A21: pushProfile passes false to walkChunksExcl" main.go TestAppCacheSharedPush "
t = t.replace('acct, walkExcl, isSharedMediaScope(profile))', 'acct, walkExcl, false)', 1)"
mutate "A22: pushProfile passes false to tarDirToExcl" main.go TestAppCacheSharedPush "
t = t.replace('tarDirToExcl(src, pw, walkExcl, isSharedMediaScope(profile))', 'tarDirToExcl(src, pw, walkExcl, false)', 1)"
ARM='
arm = re.search(r"\t\tcase insideAppCache\(rel\):\n.*?st\.AppCache = append\(st\.AppCache, rel\)\n", t, re.S).group(0)'
mutate "A23: the essential carry's app cache arm is removed" media_carry.go TestAppCacheEssentialCarryHead "$ARM
t = t.replace(arm, '', 1)"
mutate "A24: the essential carry's app cache arm comes after the roster" media_carry.go TestAppCacheEssentialCarryArm "$ARM
t = t.replace(arm, '', 1).replace('\t\t\tst.Deleted++\n\t\tdefault:\n', '\t\t\tst.Deleted++\n' + arm + '\t\tdefault:\n', 1)
if arm not in t: raise SystemExit('the arm was not put back')"
mutate "A25: the essential carry's app cache arm comes after unreadHere" media_carry.go TestAppCacheEssentialCarryArm "$ARM
t = t.replace(arm, '', 1).replace('\t\t\tst.Unread++\n\t\tcase (len(', '\t\t\tst.Unread++\n' + arm + '\t\tcase (len(', 1)
if arm not in t: raise SystemExit('the arm was not put back')"
mutate "A26: the essential carry leaves out the cache folder's own entry too" media_carry.go TestAppCacheEssentialCarryArm "
t = t.replace('{ _, inside := isAppCacheRel(rel, true); return inside }', '{ dir, inside := isAppCacheRel(rel, true); return dir || inside }', 1)"
mutate "A27: the essential carry ignores the keep list" media_carry.go TestAppCacheEssentialCarryArm "
t = t.replace('{ _, inside := isAppCacheRel(rel, true); return inside }', '{ clear(appCacheKeepPkgs); _, inside := isAppCacheRel(rel, true); return inside }', 1)"
mutate "A28: pushProfile's shrink guard judges the stored head with its cache files" main.go TestAppCacheEssentialCarryShrink "
t = t.replace('if mediaCarryRan {\n\t\t\tg := headWithoutAppCache(', 'if false \x26\x26 mediaCarryRan {\n\t\t\tg := headWithoutAppCache(', 1)"
mutate "A29: the walk's credit for a cache folder on this phone stays" main.go TestAppCacheEssentialCarryUnexplainedLoss/present "
t = t.replace('\t\t\tsealDropped -= sealStats.cacheDropped\n', '', 1)"
mutate "A30: the folder chunks between two cache files still count" seal_app_cache.go TestAppCacheHeadTable "
t = t.replace('for k := i; k < j; k++ {', 'for k := i; false \x26\x26 k < j; k++ {', 1)"
mutate "A31: the per-package bytes keep the cache files" seal_app_cache.go TestAppCacheHeadTable "
t = t.replace('ok \x26\x26 measured {', 'false \x26\x26 ok \x26\x26 measured {', 1)"
mutate "A32: the deferred records keep the cache files" seal_app_cache.go TestAppCacheHeadTable "
t = t.replace('if !insideAppCache(k) {', 'if true || !insideAppCache(k) {', 1)"
mutate "A33: the folder groups around the cache files count as two" seal_app_cache.go TestAppCacheHeadTable "
t = t.replace('if lead \x26\x26 next', 'if false \x26\x26 lead \x26\x26 next', 1)"
[ "$FAILS" = 0 ] || { echo "$FAILS mutant(s) not convicted"; exit 1; }
echo "$N mutants convicted"
