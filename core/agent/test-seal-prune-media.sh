#!/usr/bin/env bash
# test-seal-prune-media.sh [--mutate] -- runs seal_prune_media_test.go (NWP-20261208-14: a #media head that is a vault
# releases at its seal the chunks its retention dropped, keeps the media export's pinned manifest, and stops above
# sealPruneMediaMaxKeys keys compared) with seal_prune_scope_test.go; --mutate re-runs them against copies of
# seal_prune_release.go with each guard broken in turn, injected with `go test -overlay`, so the source tree is never
# edited. Each mutant must be CONVICTED by a real `--- FAIL`; one that does not apply, does not compile, or dies
# without a FAIL line counts as a failure.
#   M1 relGenScope without #media                -> SealPruneMediaFrees
#   M2 the pin not unioned into keep             -> SealPruneMediaPinKept
#   M3 the legacy pointer not read               -> SealPruneMediaLegacyPinKept
#   M4 a pin read error taken as no pin          -> SealPruneMediaPinUnreadable
#   M5 the bound check removed                   -> SealPruneMediaTooLarge (media)
#   M6 the bound applied to every head           -> SealPruneMediaTooLarge (bare)
#   M7 the restored head not unioned into keep   -> SealPruneMediaRestoredHeadKept (NWP-20261220-02)
# NWP-20261223-08 (media_live.go, media_live_test.go: another handset's live session keeps the #media head it
# restored) adds the vault-arm TestMediaLive cases and G1-G7. A G mutant sets WANT to the one test that must convict
# it, and only a `--- FAIL: <WANT> ` line convicts it (WRONG-TEST otherwise); the M mutants keep their verdict.
# G1->TestMediaLiveTwoHandsetsVault; G3->TestMediaLiveUnreadableVault; G4->TestMediaLiveExpiredVault; G5->TestMediaLiveNext; G6->TestMediaLiveSignOutFull; G7->TestMediaLiveLogVault
# G8 (media_nochange.go: a changed Live list refuses the no-change exit) -> TestMediaLiveSignOutNoChange
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
PAT='SealPruneMedia|SealPruneScope|^TestMediaLive(Next|Tag|TagFailure|IdleFull|TwoHandsetsVault|UnreadableVault|ExpiredVault|SignOutFull|SignOutNoChange|RefreshNoChange|LogVault)$'
RUN=(go test -count=1 -run "$PAT" -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <source file> <label> <python-regex pattern> <replacement>
  local src="$1" label="$2" want="${WANT:-}" m ov out
  m=$(mktemp -p "$W" mut.XXXXXX) || exit 2
  mv "$m" "$m.go"; m="$m.go"
  ov=$(mktemp -p "$W" overlay.XXXXXX) || exit 2
  python3 - "$src" "$m" "$3" "$4" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
src,dst,pat,rep=sys.argv[1:5]
s=open(src).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(dst,'w').write(n)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; fails=$((fails+1)); return
  fi
  out=$(go test -count=1 -overlay "$ov" -run "$PAT" -v . 2>&1)
  if [ -n "$want" ]; then
    if [[ "$out" == *"--- FAIL: $want "* ]]; then
      echo "  convicted $label by $want"
    else
      echo "  WRONG-TEST $label -- expected --- FAIL: $want"; fails=$((fails+1))
    fi
  elif grep -q -- '--- FAIL' <<<"$out"; then
    echo "  convicted $label by $(grep -o -- '--- FAIL: [A-Za-z/]*' <<<"$out" | sed 's/--- FAIL: //' | sort -u | tr '\n' ' ')"
  elif [ -n "$out" ] && ! grep -q '^ok' <<<"$out"; then
    echo "  NOFAIL-LINE $label -- failed without a --- FAIL line"; fails=$((fails+1))
  else
    echo "  SURVIVED  $label"; fails=$((fails+1))
  fi
}
S=seal_prune_release.go
mut $S "M1 relGenScope without #media (MediaFrees)" 'case "#de", "#sys", "#keys", "#apps", "#media", "#drm":' 'case "#de", "#sys", "#keys", "#apps", "#drm":'
mut $S "M2 the pin not unioned into keep (MediaPinKept)" 'for k := range pin \{\n\t\t\tkeep\[k\] = true' 'for k := range pin {\n\t\t\t_ = k'
mut $S "M3 the legacy pointer not read (MediaLegacyPinKept)" 'h = read\("export/" \+ name \+ "#media"\)' 'h = read("export/" + name + "#media-mutant")'
mut $S "M4 a pin read error taken as no pin (MediaPinUnreadable)" 'pin, err := sealPruneMediaPin\(base, name, pass\)\n\t\tif err != nil \{\n\t\t\treturn nil, err\n\t\t\}' 'pin, _ := sealPruneMediaPin(base, name, pass)'
mut $S "M5 the bound check removed (MediaTooLarge media)" 'return media && n > sealPruneMediaMaxKeys' 'return false'
mut $S "M6 the bound applied to every head (MediaTooLarge bare)" 'return media && n > sealPruneMediaMaxKeys' 'return n > sealPruneMediaMaxKeys'
mut $S "M7 the restored head not unioned into keep (MediaRestoredHeadKept)" '(restored, err := sealPruneMediaRestored\(base, dk, profile, pass\).*?)for k := range restored \{\n\t\t\tkeep\[k\] = true' '\1for k := range restored {\n\t\t\t_ = k'
L=media_live.go
WANT=TestMediaLiveTwoHandsetsVault mut $S "G1 the Live union removed from the vault arm" '(others, err := sealPruneMediaLive\(base, dk, .*?)for k := range others \{\n\t\t\tkeep\[k\] = true\n\t\t\}' '\1_ = others'
WANT=TestMediaLiveUnreadableVault mut $L "G3 an unreadable entry skipped, not an error" 'if err := manifestBlobsStrict\(base, dk, rosterManifest\(base, e\.H\), set\); err != nil \{\n\t\t\treturn nil, errMediaLiveUnreadable\n\t\t\}' '_ = manifestBlobsStrict(base, dk, rosterManifest(base, e.H), set)'
WANT=TestMediaLiveExpiredVault mut $L "G4 expiry ignored" 'return today-d <= mediaLiveDays' 'return true'
WANT=TestMediaLiveNext mut $L "G5 the daily refresh made per seal" 'if mine != nil && today-mine\.D < 1 \{' 'if false {'
WANT=TestMediaLiveSignOutFull mut $L "G6 signOut ignored" 'if ownOK && !signOut && \(mine' 'if ownOK && (mine'
WANT=TestMediaLiveLogVault mut $L "G7 the head printed" 'fmt\.Printf\("push: #media release kept %d other session head\(s\)\\n", len\(heads\)\)' 'fmt.Printf("push: #media release kept %d other session head(s) %v\\n", len(heads), heads)'
WANT=TestMediaLiveSignOutNoChange mut media_nochange.go "G8 a changed Live list keeps the no-change exit open" '\t\tcase in\.liveStale:\n\t\t\treturn "live-list"\n' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
