#!/usr/bin/env bash
# test-round-tag.sh [--mutate] -- runs the round-tag tests (NWP-20261217-06, slice 6 of docs/multi-device-convergence.md:
# every head a round publishes carries its round, and a sign-in whose vault, #de and #media heads come from different
# rounds adds <scope>=round to the last-save note; round_tag.go; an unchanged #media still publishes the round's tag,
# media_nochange.go), plus a source case: roamd's in arm removes a recycled uid's three tag files by name. --mutate
# re-runs the tests against copies of round_tag.go, main.go and media_nochange.go with each piece broken in turn,
# injected with `go test -overlay`, so the source tree is never edited. Each mutant must be CONVICTED by a `--- FAIL` of
# the test named for it; one that does not apply, does not compile, or fails another test only counts as a failure.
# S1 breaks the roamd line in a copy and must fail the source case.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='RoundTag'
ROAMD=../vendor-common/bin/nowhere_roamd.sh

# rmline <roamd>: the in arm's rm names lastsave.<uid> and its three tag files, by name, with no glob.
rmline() {
  local f="$1" want n
  want='    case "$uid" in '"''"'|*[!0-9]*) ;; *) rm -f "$STATE/lastsave.$uid" "$STATE/lastsave.$uid".rnd.vault "$STATE/lastsave.$uid".rnd.de "$STATE/lastsave.$uid".rnd.media "$STATE/mediazero.$uid" 2>/dev/null'
  n=$(grep -cxF -- "$want" "$f")
  if [ "$n" = 1 ]; then
    echo "  ok    the in arm removes lastsave.<uid> and its three round tags by name"
    return 0
  fi
  echo "  FAIL  the in arm's rm does not name lastsave.<uid> and .rnd.vault, .rnd.de, .rnd.media ($n match(es), want 1)"
  return 1
}

out=$(go test -count=1 -run "$RUN_RE" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
rmline "$ROAMD" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <want test> <file> <old> <new> [<old> <new>...]: replaces the FIRST exact match of each old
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
mut "T1 the tag written under measure" TestRoundTagOffAndMeasure round_tag.go \
  $'\tif convergeMode() != cvOn {\n\t\treturn nil\n\t}\n\tround :=' $'\tif convergeMode() == cvOff {\n\t\treturn nil\n\t}\n\tround :='
mut "T2 q not taken from the round file (each push computes its own)" TestRoundTagWritten main.go \
  $'\tmj, _ := json.Marshal(newM)\n' \
  $'\tif newM.Rnd != nil {\n\t\tnewM.Rnd.Q = 1\n\t\tif oldM.Rnd != nil {\n\t\t\tnewM.Rnd.Q = oldM.Rnd.Q + 1\n\t\t}\n\t}\n\tmj, _ := json.Marshal(newM)\n'
mut "T3 a missing round file writes an earlier round's q" TestRoundTagNoRound round_tag.go \
  $'\t\tif convergeRead(f, &r) && r.V == 1 && r.Round == round {\n\t\t\tq = r.Q\n\t\t}\n' \
  $'\t\tif convergeRead(f, &r) && r.V == 1 && r.Round == round {\n\t\t\tq = r.Q\n\t\t} else {\n\t\t\tents, _ := os.ReadDir(filepath.Dir(f))\n\t\t\tfor _, e := range ents {\n\t\t\t\tvar o convergeRound\n\t\t\t\tif convergeRead(filepath.Join(filepath.Dir(f), e.Name()), &o) && o.Q > q {\n\t\t\t\t\tq = o.Q\n\t\t\t\t}\n\t\t\t}\n\t\t}\n'
mut "T4 the compare ignores #media" TestRoundTagSkew round_tag.go \
  'var roundTagCompared = []string{"de", "media"}' 'var roundTagCompared = []string{"de"}'
mut "T5 an absent tag counted as different" TestRoundTagDoubt round_tag.go \
  'ok && t != v {' '!ok || t != v {'
mut "T6 #apps compared" TestRoundTagNotCompared round_tag.go \
  'var roundTagCompared = []string{"de", "media"}' 'var roundTagCompared = []string{"de", "media", "apps"}' \
  'var roundTagWords = map[string]string{"": "vault", "#de": "de", "#media": "media"}' 'var roundTagWords = map[string]string{"": "vault", "#de": "de", "#media": "media", "#apps": "apps"}'
mut "T7 the union drops an existing part" TestRoundTagSkew round_tag.go \
  'parts := roundPartsUnion(have, add)' 'parts := roundPartsUnion("", add)'
mut "T8 the tag files kept after the compare" TestRoundTagSame round_tag.go \
  $'\t\t\tos.Remove(roundTagFile(out, w))\n' $'\t\t\t_ = w\n'
mut "T9 the unit in the log line" TestRoundTagNoNames round_tag.go \
  '"[logind] sign-in: scopes from different saves: %s\n", strings.Join(words, " ")' '"[logind] sign-in: scopes from different saves: %s u=%s\n", strings.Join(words, " "), v.U'
mut "T10 the tag file written with the flag off" TestRoundTagOffReader round_tag.go \
  $'\tif convergeMode() != cvOn || restoreRnd == nil {' $'\tif restoreRnd == nil {'
mut "T11 the #media no-change exit ignores the round tag" TestRoundTagUnchanged media_nochange.go \
  $'\t\tcase in.rndStale:\n\t\t\treturn "round-tag"\n' ''

# S1: the roamd rm without the tag files must fail the source case.
s1=$(mktemp -p "$W" roamd.XXXX)
if python3 -I - "$ROAMD" "$s1" <<'PY'
import sys
s = open(sys.argv[1]).read()
old = ' "$STATE/lastsave.$uid".rnd.vault "$STATE/lastsave.$uid".rnd.de "$STATE/lastsave.$uid".rnd.media "$STATE/mediazero.$uid" 2>/dev/null'
if old not in s:
    sys.exit(1)
open(sys.argv[2], 'w').write(s.replace(old, ' 2>/dev/null', 1))
PY
then
  if s1out=$(rmline "$s1"); then
    echo "  SURVIVED  S1 the in arm's rm keeps the round tags"; fails=$((fails+1))
  else
    echo "  convicted S1 the in arm's rm keeps the round tags"
  fi
else
  echo "  INERT     S1 -- the mutation did not apply"; fails=$((fails+1))
fi
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
