#!/usr/bin/env bash
# test-landed-media-reseal.sh [--mutate] -- runs the landed-media reseal cases (landed_media_reseal_test.go;
# NWP-20261217-25): the first #media seal after a boot, over the files the after-gate lander landed, writes no chunk of
# file content, reuses and net-skips every file chunk, publishes the head it restored, and sends no more bytes than an
# unchanged warm seal; a span that fails its check records nothing. NWP-20261220-19: the same holds for a new agent
# process with the state dir kept, restarted after or during the landing; a binary that recorded nothing is measured.
# --mutate re-runs them against a COPY of the package with each part broken in turn; the tree is never touched. Each
# mutant must be CONVICTED by a real `--- FAIL`; one that fails to apply or to compile is a failure. The control mutant
# (a comment) must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
. ./suite-report.sh
RUN=(go test -count=1 -timeout 300s -run 'TestLandedMediaReseal' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
# apply <dir> <file> <python expression over s that returns the mutated text, or None when it does not apply>
apply() {
  local dir=$1 file=$2 expr=$3
  (cd "$dir" && python3 - "$file" "$expr" <<'PY'
import re, sys
p, expr = sys.argv[1:3]
s = open(p).read()
n = eval(expr)
if n is None or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
  )
}
# mut <label> <file> <expr> [<test>]: the mutant must be convicted; given <test> (a go test -v name, subtest spaces as
# underscores), by that test's own `--- FAIL` line, so an unrelated failure is never its conviction.
mut() {
  local label=$1 file=$2 expr=$3 want=${4:-} P res rc
  P=$(mktemp -d -p "$W") || { fails=$((fails+1)); return; }
  cp -a . "$P/agent" && rm -f "$P"/agent/*.orig
  if ! apply "$P/agent" "$file" "$expr"; then
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); rm -rf "$P"; return
  fi
  res=$(cd "$P/agent" && "${RUN[@]}" 2>&1); rc=$?
  if ! score_mutant "$label" "$rc" "$res"; then fails=$((fails+1))
  elif [ -n "$want" ] && [[ "$res" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG     $label -- convicted, but not by $want"; tail -n 15 <<<"$res"; fails=$((fails+1))
  fi
  rm -rf "$P"
}
# control <label> <file> <expr>: a mutant that changes no behaviour, which must SURVIVE.
control() {
  local label=$1 file=$2 expr=$3 P res rc nl=$'\n'
  P=$(mktemp -d -p "$W") || { fails=$((fails+1)); return; }
  cp -a . "$P/agent" && rm -f "$P"/agent/*.orig
  if ! apply "$P/agent" "$file" "$expr"; then
    echo "  INERT     $label -- the control did not apply"; fails=$((fails+1)); rm -rf "$P"; return
  fi
  res=$(cd "$P/agent" && "${RUN[@]}" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && [[ "$nl$res" == *"${nl}ok"* ]]; then echo "  survived  $label (control)"
  else echo "  CONTROL FAILED $label -- a no-op change failed the suite"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
  rm -rf "$P"
}
one() { echo "(lambda r: r[0] if r[1] == 1 else None)(re.subn($1, $2, s, count=1))"; }

# M1: _FirstSealAfterABootSendsNoLandedChunk/inline convicts it (the crypto-skipped count: the restore seeds nothing).
mut "M1 contentCachePut a no-op" main.go \
  "$(one "r'(func contentCachePut\(tag, plain, sealed string\) \{\n)'" "lambda m: m.group(1) + '\treturn\n'")"
# M2: _FirstSealAfterABootSendsNoLandedChunk convicts it (the crypto-skipped count: no chunk is reused sealed).
mut "M2 the seal's blobCacheKnown gate always false" main.go \
  "$(one "r'if sealed := contentCacheGet\(cct, phx\); sealed != \"\" && blobCacheKnown\(sealed\) \{'" "'if sealed := contentCacheGet(cct, phx); sealed != \"\" && false {'")"
# M3: _FirstSealAfterABootSendsNoLandedChunk/landed convicts it (background chunks written again; the byte bound).
mut "M3 the lander's cache record removed" media_lander.go \
  "$(one "r'\t\t\tlanderRecordCache\(in\.cacheDir, in\.dk, spanLines, spanSealed\)[^\n]*\n'" "'\t\t\t_, _ = spanLines, spanSealed\n'")"
# M4: _ASpanThatFailsItsCheckRecordsNothing convicts it (the failed span's chunks are in both caches). The gap is
# matched lazily: main's hold branch (NWP-20261217-02) sits between the span's check and the record (merge of 2026-11-25).
mut "M4 the lander's cache record moved before the span's check" media_lander.go \
  "$(one "r'(\t\t\thdr, data, err := oneTarEntry\(frag\)\n)((?:.*\n)*?)(\t\t\tlanderRecordCache\(in\.cacheDir, in\.dk, spanLines, spanSealed\)[^\n]*\n)'" "lambda m: m.group(3) + m.group(1) + m.group(2)")"
# M5: _FirstSealAfterABootSendsNoLandedChunk/landed convicts it (the content hit fails the blob gate: chunks re-sent).
mut "M5 the lander's blob-presence record removed" media_lander.go \
  "$(one "r'\trecordPresent\(blobCachePathIn\(dir\), present\)\n'" "''")"
# M6: _FirstSealAfterABootSendsNoLandedChunk/landed convicts it (the byte bound: the seal re-posts the head's manifest).
mut "M6 the lander's manifest record removed" media_lander.go \
  "$(one "r'\t\trecordPresent\(blobCachePathIn\(in\.cacheDir\), map\[string\]bool\{in\.manifest: true\}\)\n'" "''")"
# M7: _FirstSealAfterABootSendsNoLandedChunk/landed convicts it (a new head and the byte bound: the directory chunks).
mut "M7 the lander's parent mtime restore removed" media_lander.go \
  "$(one "r'\t\t\t\t\t_ = os\.Chtimes\(dir, parentMt, parentMt\)[^\n]*\n'" "''")"
# M8: _FirstSealAfterANewAgentWithNoReboot/restarted_after_the_landing convicts it (the new agent's run present-skips 7,
# not 0: the roster it ignores holds every landed rel). NWP-20261220-19.
mut "M8 the landed roster ignored in landBackground" media_lander.go \
  "$(one "r'held := loadLandedRoster\(in\.ref, in\.dk\)'" "'held := func(string) bool { return false }'")" \
  "TestLandedMediaReseal_FirstSealAfterANewAgentWithNoReboot/restarted_after_the_landing"
# M9: _FirstSealAfterANewAgentWithNoReboot/restarted_mid-landing convicts it (the stopped run reports 0 pending, not 4).
mut "M9 a stopped run's rest dropped" media_lander.go \
  "$(one "r'(if in\.stop\(\) \{\n\t+)next = append\(next, q\.rest\(\)\.\.\.\)'" "lambda m: m.group(1) + '_ = q.rest()'")" \
  "TestLandedMediaReseal_FirstSealAfterANewAgentWithNoReboot/restarted_mid-landing"
# C1: a comment changes no behaviour, so the suite must pass.
control "C1 a comment reworded" media_lander.go \
  "$(one "r'// The name is contentCachePath\'s, under dir instead of NOWHERE_BLOBCACHE\.'" "'// The file name is contentCachePath\'s, under dir instead of NOWHERE_BLOBCACHE.'")"
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
