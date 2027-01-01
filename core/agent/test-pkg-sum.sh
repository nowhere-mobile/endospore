#!/usr/bin/env bash
# test-pkg-sum.sh [--mutate] -- runs pkg_sum_test.go (NWP-20261209-02: a vault, #de or #keys head carries `psum`, a
# keyed per-unit content digest with mtime excluded, and `pidx`; the scan and group caches store content hashes so a
# hit reads no file; an old head reads as unindexed; #media, #sys, #apps, #wallet and a full-tar seal write none).
# NWP-20261225-12: a unit carried unread with no known digest is unknown: the head carries psum for every other unit and
# `punk`, never pidx (TestPkgSumUnindexed, U1-U5).
# --mutate re-runs them against copies of pkg_sum.go / incremental_seal.go / main.go with each guard broken in turn, injected
# with `go test -overlay`, so the source tree is never edited. Each mutant must be CONVICTED by a `--- FAIL` line of
# the test named for it; one that does not apply, does not compile, or fails without that line counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
PAT='PkgSum'

out=$(go test -count=1 -run "$PAT" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <file> <required --- FAIL test> <python-regex pattern> <replacement> [<pattern> <replacement>]...
  local label="$1" src="$2" want="$3" m="$W/mut.go" ov="$W/overlay.json" out nl=$'\n'
  python3 - "$src" "$m" "${@:4}" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
src,dst=sys.argv[1:3]
rest=sys.argv[3:]
s=open(src).read()
for pat,rep in zip(rest[0::2],rest[1::2]):
    s,c=re.subn(pat,lambda _m:rep,s,count=1,flags=re.S)
    if c!=1: sys.exit(1)
open(dst,'w').write(s)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; fails=$((fails+1)); return
  fi
  out=$(go test -count=1 -overlay "$ov" -run "$PAT" . 2>&1)
  if [[ "$nl$out" == *"$nl"*"--- FAIL: $want "* ]]; then
    echo "  convicted $label: --- FAIL: $want"
  elif [[ "$nl$out" == *"$nl"*'--- FAIL'* ]]; then
    echo "  WRONG-FAIL $label -- failed, but not in $want:"; grep -- '--- FAIL' <<<"$out"; fails=$((fails+1))
  elif [[ "$nl$out" != *"${nl}ok"* ]]; then
    echo "  NOFAIL-LINE $label -- failed without a --- FAIL line"; tail -15 <<<"$out"; fails=$((fails+1))
  else
    echo "  SURVIVED  $label"; fails=$((fails+1))
  fi
}
mut "M1 mtime fed into the digest" incremental_seal.go TestPkgSumMtimeOnly \
  'es = entrySum\{rel: filepath\.ToSlash\(rel\), typ: hdr\.Typeflag, mode: hdr\.Mode\}' \
  'es = entrySum{rel: filepath.ToSlash(rel), typ: hdr.Typeflag, mode: hdr.Mode + hdr.ModTime.UnixNano()}'
mut "M2 the content hash left out of the digest" pkg_sum.go TestPkgSumOneByte \
  'm\.Write\(raw\) // the content hash' '_ = raw // the content hash'
mut "M3 a group cache hit takes empty hashes" incremental_seal.go TestPkgSumCacheHit \
  'acct\.sum\.addHit\(e\.rel, e\.info, hs\[i\]\)' 'acct.sum.addHit(e.rel, e.info, hs[i][:0])'
mut "M4 pidx set though a unit lacks a digest" pkg_sum.go TestPkgSumUnindexed \
  'return nil, false, missing' 'return nil, true, missing'
mut "M5 pkgSumOf ignores pidx" pkg_sum.go TestPkgSumUnindexed \
  'if !m\.PkgIdx \{' 'if false {'
mut "M6 <pkg>.keys mapped to the unit \"\"" pkg_sum.go TestPkgSumKeys \
  "return p // a <pkg>\\.keys file is its package's unit" 'return ""'
mut "M7 a mixed-group package keeps its own unit" incremental_seal.go TestPkgSumCoverage \
  'acct\.sum\.foldMixed\(unit, g\)' '_ = g'
mut "M8 psum written for #media" pkg_sum.go TestPkgSumOtherScopes \
  'strings\.HasSuffix\(profile, "#keys"\)\n' $'strings.HasSuffix(profile, "#keys") || strings.HasSuffix(profile, "#media")\n'
mut "M9 a folder's mode is part of the digest" pkg_sum.go TestPkgSumOneByte \
  'if r\.typ == tar\.TypeDir \{' 'if false {'
mut "U1 a carried unit with no digest counted missing again" pkg_sum.go TestPkgSumUnindexed \
  'unk\[p\] = true // carried unread' 'miss[p] = true // carried unread'
mut "U2 punk not written" main.go TestPkgSumUnindexed \
  'PkgUnk: pkgUnk, ' ''
mut "U3 pidx written beside punk" main.go TestPkgSumUnindexed \
  'PkgIdx: pkgIdx, PkgUnk: pkgUnk,' 'PkgIdx: pkgIdx || len(pkgUnk) > 0, PkgUnk: pkgUnk,'
mut "U4 the partial reader accepts a head with neither pidx nor punk" pkg_sum.go TestPkgSumUnindexed \
  'if len\(m\.PkgUnk\) == 0 \{' 'if false {'
mut "U5 a unit read this seal kept unknown" pkg_sum.go TestPkgSumUnindexed \
  'unk := map\[string\]bool\{\}\n' $'unk := map[string]bool{}\n\tfor p := range oldUnk {\n\t\tunk[p] = true\n\t}\n'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
