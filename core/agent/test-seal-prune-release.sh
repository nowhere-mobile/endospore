#!/usr/bin/env bash
# test-seal-prune-release.sh [--mutate] -- runs seal_prune_release_test.go (NWP-20261204-06: a bare-vault seal releases
# the chunks of the snapshots its retention dropped); --mutate re-runs it against copies of seal_prune_release.go (and
# of main.go for P5) with each guard broken in turn, injected with `go test -overlay`, so the source tree is never
# edited. Each mutant must be CONVICTED by a real `--- FAIL`; one that does not apply, does not compile, or dies
# without a FAIL line counts as a failure.
# NWP-20261218-12 (seal_prune_media_scope_test.go, the bare-shaped #media release) adds M1-M5; a mutant may break a
# second file too (M5: main.go and seal_prune_release.go), and every pattern must apply:
#   M1 #media missing from scopeDropScopes               -> SealPruneReleaseMediaScopeFrees
#   M2 the export pin dropped from the keep set          -> SealPruneReleaseMediaScopePinKept, ...LatePinKept
#   M3 the #media compare bound lifted                   -> SealPruneReleaseMediaScopeTooLarge
#   M4 an unreadable pin read as an empty one            -> SealPruneReleaseMediaScopePinUnreadable
#   M5 the pin read at record time, not at release time  -> SealPruneReleaseMediaScopeLatePinKept
#   M6 the record bound removed from scopeDropRecord     -> SealPruneReleaseMediaScopeRecordBound, ...RecordCapWhole
# NWP-20261220-02 (the head this session restored, sealPruneMediaRestored) adds R1-R4:
#   R1 the restored union removed from scopeDropSetOf    -> SealPruneReleaseMediaScopeRestoredHeadKept
#   R2 an unreadable restored head read as an empty one  -> SealPruneReleaseMediaScopeRestoredHeadUnreadable
#   R3 the restore receipt read for the login roster     -> SealPruneReleaseMediaScopeRestoredHeadKept
#   R4 the loginRosterNone sentinel treated as a head    -> SealPruneReleaseMediaScopeRestoredHeadEnded (roster none)
# NWP-20261223-08 (media_live.go, media_live_test.go: another handset's live session keeps the #media head it
# restored) adds the bare-shaped TestMediaLive cases and G2, G3, G4, G7. A G mutant sets WANT to the one test that must
# convict it, and only a `--- FAIL: <WANT> ` line convicts it (WRONG-TEST otherwise); the other mutants keep their verdict.
# G2->TestMediaLiveTwoHandsetsBare; G3->TestMediaLiveUnreadableBare; G4->TestMediaLiveExpiredBare; G7->TestMediaLiveLogBare
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
PAT='SealPruneRelease|^TestMediaLive(TwoHandsetsBare|UnreadableBare|ExpiredBare|LogBare)$'
RUN=(go test -count=1 -run "$PAT" .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
# NWP-20261221-04: MUTJOBS=<n> (default 1, the serial run) judges n mutants at once through ci/mutjobs.sh. The parent
# writes each mutant's files and overlay in declaration order; the judge reads them through `go vet/test -overlay`, so
# the judges share nothing and print their verdicts in declaration order.
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
judge() { # judge <label> <overlay> [<want>]: one mutant's verdict, run as a job by mj_run
  local label="$1" ov="$2" want="${3:-}" out
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; return 1
  fi
  out=$(go test -count=1 -overlay "$ov" -run "$PAT" . 2>&1)
  if [ -n "$want" ]; then
    if [[ "$out" == *"--- FAIL: $want "* ]]; then
      echo "  convicted $label by $want"
    else
      echo "  WRONG-TEST $label -- expected --- FAIL: $want"; return 1
    fi
  elif grep -q -- '--- FAIL' <<<"$out"; then
    echo "  convicted $label by $(grep -o -- '--- FAIL: [A-Za-z]*' <<<"$out" | sed 's/--- FAIL: //' | sort -u | tr '\n' ' ')"
  elif [ -n "$out" ] && ! grep -q '^ok' <<<"$out"; then
    echo "  NOFAIL-LINE $label -- failed without a --- FAIL line"; return 1
  else
    echo "  SURVIVED  $label"; return 1
  fi
}
mut() { # mut <source file> <label> <python-regex pattern> <replacement> [<source file 2> <pattern 2> <replacement 2>]
  local src="$1" label="$2" want="${WANT:-}" m ov entries="" i
  ov=$(mktemp -p "$W" overlay.XXXXXX) || { mj_now "  INERT     $label -- no temp file" 1; return; }
  set -- "$src" "$3" "$4" "${@:5}"
  for i in 1 2; do
    [ "$#" -ge 3 ] || break
    m=$(mktemp -p "$W" mut.XXXXXX) && mv "$m" "$m.go" || { mj_now "  INERT     $label -- no temp file" 1; return; }
    m="$m.go"
    python3 - "$1" "$m" "$2" "$3" <<'PY' || { mj_now "  INERT     $label -- the mutation of $1 did not apply" 1; return; }
import re,sys
src,dst,pat,rep=sys.argv[1:5]
s=open(src).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(dst,'w').write(n)
PY
    entries="$entries${entries:+,}\"$PWD/$1\":\"$m\""
    shift 3
  done
  printf '{"Replace":{%s}}\n' "$entries" >"$ov"
  mj_run "$label" judge "$label" "$ov" "$want"
}
S=seal_prune_release.go
mut $S "P1 Dropped ignores newHist (Dropped)" 'range newHist \{' 'range []headSnap{} {'
mut $S "P2 eligibility ignores multiDeviceEnabled (Eligible)" '!multiDeviceEnabled\(\) && ' ''
mut $S "P3 the keep set skips kept.History (Frees)" 'keep, err := manifestKeepSetEach\(base, dk, kept, over\)' 'keep, err := manifestKeepSetEach(base, dk, &vault{Manifest: kept.Manifest}, over)'
mut $S "P4 an unreadable manifest skipped, not an error (Unreadable)" 'keep, err := manifestKeepSetEach\(base, dk, kept, over\)\n\tif err != nil \{\n\t\treturn nil, err\n\t\}' 'keep, _ := manifestKeepSetEach(base, dk, kept, over)\n\tif keep == nil {\n\t\tkeep = map[string]bool{}\n\t}'
mut main.go "P5 the ReleaseGen bump removed (Frees)" 'v\.ReleaseGen\+\+\n\t\t\tspr = &sealPrunePending' 'spr = &sealPrunePending'
mut $S "P6 the gate ignores landed (Gate)" 'return landed && !refused && !stopped' 'return !refused && !stopped'
mut $S "P7 the eviction skipped (Frees)" 'evicted, eerr := blobCacheEvict\(cache, set\)' 'evicted, eerr := 0, error(nil)'
mut $S "P8 the commitment sent in place of the preimage (Frees)" 'hex\.EncodeToString\(blobReleaseProof\(p\.dk, k\)\)' 'func() string { _ = hex.EncodeToString; return blobReleaseCommit(p.dk, k) }()'
mut $S "P9 the skip record removed (Unreadable)" 'skip\(why\)\n\t\trelGenRecord\(cache, rk, p\.kept\.ReleaseGen\)' 'skip(why)'
mut $S "P10 the set computed with no wait (SlowStore)" 'goSafe\("seal-prune-set", func\(\) \{(.*?)\n\t\}\)\n' 'func() {\1\n\t}()\n'
mut $S "P11 the RecoveryRef read-back removed (RecoveryRefLags)" 'if p\.kept\.RecoveryRef != "" && read\(p\.kept\.RecoveryRef\) != p\.vh \{' 'if false {'
mut $S "M1 #media missing from scopeDropScopes (MediaScopeFrees)" 'var scopeDropScopes = \[\]string\{"#de", "#sys", "#keys", "#apps", "#media", "#drm"\}' 'var scopeDropScopes = []string{"#de", "#sys", "#keys", "#apps", "#drm"}'
mut $S "M2 the export pin dropped from the keep set (MediaScopePinKept)" 'pin, err := sealPruneMediaPin\(base, s\.name, s\.pass\)(.*?)for k := range pin \{\n\t\t\tkeep\[k\] = true\n\t\t\}' 'pin, err := sealPruneMediaPin(base, s.name, s.pass)\1_ = pin'
mut $S "M3 the #media compare bound lifted (MediaScopeTooLarge)" 'if !sealPruneOverBound\(true, recorded\+keep\) \{' 'if true {'
mut $S "M4 an unreadable pin read as an empty one (MediaScopePinUnreadable)" 'if err != nil \{ // the error is dropped: it can name a blob\n\t\t\treturn scopeDropResult\{why: [^\n]*\}\n\t\t\}' 'if err != nil {\n\t\t\tpin = nil\n\t\t}'
mut main.go "M5 the pin read at record time, not at release time (MediaScopeLatePinKept)" '(\t\t\t\tcache, rk := blobCachePath\(\), ref\n)' '\1\t\t\t\tif i := strings.IndexByte(profile, 35); i > 0 && profile[i:] == "#media" {\n\t\t\t\t\tif pin, err := sealPruneMediaPin(base, profile[:i], pass); err == nil {\n\t\t\t\t\t\tfor k := range pin {\n\t\t\t\t\t\t\tdelete(freed, k)\n\t\t\t\t\t\t}\n\t\t\t\t\t}\n\t\t\t\t}\n' \
  $S 'pin, err := sealPruneMediaPin\(base, s\.name, s\.pass\)' 'pin, err := map[string]bool{}, error(nil)'
mut $S "M6 the record bound removed (MediaScopeRecordCapWhole)" '\t\tif len\(have\) >= scopeDropMaxKeys \{\n\t\t\tbreak\n\t\t\}\n' ''
mut $S "R1 the restored union removed from scopeDropSetOf (MediaScopeRestoredHeadKept)" '(restored, err := sealPruneMediaRestored\(base, s\.key, s\.profile, s\.pass\).*?)for k := range restored \{\n\t\t\tkeep\[k\] = true\n\t\t\}' '\1_ = restored'
mut $S "R2 an unreadable restored head read as an empty one (MediaScopeRestoredHeadUnreadable)" '(restored, err := sealPruneMediaRestored\(base, s\.key, s\.profile, s\.pass\)\n\t\tif err != nil \{)[^\n]*\n\t\t\treturn scopeDropResult\{why: [^\n]*\}\n' '\1\n\t\t\trestored = nil\n'
mut $S "R3 the restore receipt read for the login roster (MediaScopeRestoredHeadKept)" 'rh := loginRosterHead\(profileRefV2\(scoped, pass\)\)' 'rh := restoreReceiptHead(profileRefV2(scoped, pass))'
mut $S "R4 the loginRosterNone sentinel treated as a head (MediaScopeRestoredHeadEnded roster none)" 'if rh == "" \|\| rh == loginRosterNone \{\n\t\treturn map\[string\]bool\{\}, nil' 'if rh == "" {\n\t\treturn map[string]bool{}, nil'
L=media_live.go
WANT=TestMediaLiveTwoHandsetsBare mut $S "G2 the Live union removed from the bare-shaped arm" '(others, err := sealPruneMediaLive\(base, s\.key, .*?)for k := range others \{\n\t\t\tkeep\[k\] = true\n\t\t\}' '\1_ = others'
WANT=TestMediaLiveUnreadableBare mut $L "G3 an unreadable entry skipped, not an error" 'if err := manifestBlobsStrict\(base, dk, rosterManifest\(base, e\.H\), set\); err != nil \{\n\t\t\treturn nil, errMediaLiveUnreadable\n\t\t\}' '_ = manifestBlobsStrict(base, dk, rosterManifest(base, e.H), set)'
WANT=TestMediaLiveExpiredBare mut $L "G4 expiry ignored" 'return today-d <= mediaLiveDays' 'return true'
WANT=TestMediaLiveLogBare mut $L "G7 the head printed" 'fmt\.Printf\("push: #media release kept %d other session head\(s\)\\n", len\(heads\)\)' 'fmt.Printf("push: #media release kept %d other session head(s) %v\\n", len(heads), heads)'
mj_drain; fails=$((fails + MJ_FAILS))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
