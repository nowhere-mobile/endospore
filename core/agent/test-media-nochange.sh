#!/usr/bin/env bash
# test-media-nochange.sh [--mutate] -- runs the no-change #media push tests (NWP-20261123-04, NWP-20261204-22, and
# NWP-20270107-40: an app's cache folder closes the exit neither by its bytes nor by its time). --mutate re-runs them
# with media_nochange.go, main.go or incremental_seal.go broken in turn (M1-M5, C1-C6), restoring all three files on
# exit. Each mutant must be CONVICTED by a `--- FAIL`; one that fails to apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run 'MediaNoChange' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

W=$(mktemp -d) || exit 2
cp media_nochange.go "$W/media_nochange.go.orig"
cp main.go "$W/main.go.orig"
cp incremental_seal.go "$W/incremental_seal.go.orig"
trap 'cp -f "$W/media_nochange.go.orig" media_nochange.go 2>/dev/null; cp -f "$W/main.go.orig" main.go 2>/dev/null; cp -f "$W/incremental_seal.go.orig" incremental_seal.go 2>/dev/null; rm -rf "$W"' EXIT
fails=0
restore() { cp "$W/media_nochange.go.orig" media_nochange.go; cp "$W/main.go.orig" main.go; cp "$W/incremental_seal.go.orig" incremental_seal.go; }
# conv <label>: run the suite against the mutated files, then restore them.
conv() {
  local res
  res=$("${RUN[@]}" 2>&1)
  if [[ "$res" == *'[build failed]'* ]]; then echo "  BROKEN    $1 -- did not compile"; fails=$((fails+1))
  elif [[ "$res" == *'--- FAIL: Test'* ]]; then echo "  convicted $1"
  else echo "  SURVIVED  $1"; fails=$((fails+1)); fi
  restore
}
inert() { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); restore; }
# mut <label> <file> <python-regex pattern> <replacement>: exactly one match, or INERT.
mut() {
  python3 - "$2" "$3" "$4" <<'PY' || { inert "$1"; return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or len(re.findall(pat,s,flags=re.S))!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  conv "$1"
}
mut "M1 the digest without mtime" media_nochange.go '\n\td\.i64\(info\.ModTime\(\)\.UnixNano\(\)\)\n' '\n'
mut "M2 the stored-head check dropped" media_nochange.go '\t\tcase in\.head == "" \|\| rh != in\.head:[^\n]*\n\t\t\treturn "head-moved"\n' ''
# NWP-20261204-22: the tombstones are in the record's digest (mediaTombstonesKey); the old empty-only arm is gone.
# M3 is convicted by TestMediaNoChange_ATombstoneTakesTheFullPath, M3b by TestMediaNoChange_TombstonesKeyFields,
# M3c by TestMediaNoChange_AnUninspectableTombstonePathTakesTheFullPath.
mut "M3 the tombstones key left out of the no-change digest" media_nochange.go '\td\.str\(walk\)\n\td\.str\(key\)\n' '\td.str(walk)\n'
mut "M3b the tombstones key ignores content" media_nochange.go '\n\t\td\.h\.Write\(b\)\n' '\n'
mut "M3c a tombstones path it cannot inspect read as empty" media_nochange.go '\t\tcase err != nil, !fi\.Mode\(\)\.IsRegular\(\):\n\t\t\treturn "", false\n' '\t\tcase err != nil, !fi.Mode().IsRegular():\n\t\t\tcontinue\n'
mut "M4 the record committed before the head PUT lands" main.go 'mnoFlushed := !capMode\(\)' 'mnoFlushed := true'
mut "M5 the record names the manifest, not a vault scope's committed head" main.go '\n\t\tcommittedHead = vh\n' '\n'
# NWP-20270107-40: an app's cache folder on shared storage.
# C1: TestMediaNoChange_CacheBytes.
mut "C1 the exit reads the sum of everything left out" main.go 'dropped: sealStats\.listDropped,' 'dropped: sealDropped,'
# C2: TestMediaNoChange_ListDropped.
mut "C2 a switched-off app's bytes not counted apart" incremental_seal.go '\n\t\t\t\tst\.listDropped \+= n[^\n]*\n' '\n'
# C3: TestMediaNoChange_CacheWrite (digest-changed).
mut "C3 the walk digest takes the cache folder's time" media_nochange.go '\tif isAppCacheDirInfo\(info\) \{\n\t\treturn\n\t\}\n' ''
# C4: TestMediaNoChange_CacheWrite (cap-bracket).
mut "C4 the group key takes the cache folder's time" incremental_seal.go '\t\tcase isAppCacheDirInfo\(e\.info\):[^\n]*\n' ''
# C5: TestMediaNoChange_RealChange (the times of files/cache and of Documents).
mut "C5 every folder is marked as a cache folder" incremental_seal.go '(_, ok := info\.\(appCacheDirInfo\)\n\treturn ok)\n' '\1 || info.IsDir()\n'
# C6: TestMediaNoChange_WalkCounts.
mut "C6 the sum loses a switched-off app's bytes" incremental_seal.go '\n\t\t\t\tdropped \+= n\n' '\n'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
