#!/usr/bin/env bash
# test-storage-breakdown-under.sh [--mutate] -- runs storage_breakdown_under_test.go and the breakdown's other tests
# (NWP-20261016-49): a media fetch cache's `.under` binds hold the user's REAL files, so the breakdown counts them on
# the app row or in MediaBytes, never in CacheBytes, and TotalBytes is unchanged; a sparse `.part` counts by the disk
# it holds; a cache dir or `.under` that cannot be listed counts as Blind. --mutate re-runs the tests against
# storage_breakdown.go / media_seal.go / storage_breakdown_under_test.go with each rule broken in turn, restoring
# every file on exit. A mutant is CONVICTED only by a failing test (`--- FAIL`), except S1 (below); one that does not
# apply, or that breaks the build, is a failure.
# Run it as a user other than root: two of the Blind cases need directory permissions to bite, and skip as root.
# NWP-20261218-23: TestStorageBreakdownPartCountsTheDiskItHolds needs a filesystem that keeps a file sparse and reports
# its blocks at write time. Its sparseFixtureDir tries TMPDIR, then /dev/shm, and skips where neither does. This
# suite probes both itself first. Where one qualifies, every run must print that test's `--- PASS` line; a SKIP is a
# failure. Where neither qualifies, the plain run says so, and --mutate fails with U20 and S1 NOT APPLICABLE.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES=(storage_breakdown.go media_seal.go storage_breakdown_under_test.go)
restore() { local f; for f in "${FILES[@]}"; do if [ -f "$W/$f.orig" ]; then cp -f "$W/$f.orig" "$f"; fi; done; }
trap 'restore; rm -rf "$W"' EXIT
RUN=(go test -count=1 -v -run 'TestUnderRel|TestUnderOwner|TestStorageBreakdown|TestUnderLeaf|TestDirBytes|TestAddPkgDirs|TestCollectStorageBreakdown' .)
TARGET=TestStorageBreakdownPartCountsTheDiskItHolds

# sparse_ok <dir>: the test's two fixture checks, made with truncate, dd and stat. A 64 MiB file with 64 KiB written
# at 8 MiB holds at least 64 KiB and under 1 MiB; a fully written 5000-byte file is allocated more than 5000 bytes.
sparse_ok() {
  local d s f sb fb
  d=$(mktemp -d -p "$1" sparse-probe.XXXXXX 2>/dev/null) || return 1
  s="$d/sparse"; f="$d/full"
  if ! { truncate -s 64M "$s" && dd if=/dev/urandom of="$s" bs=65536 count=1 seek=128 conv=notrunc,fsync 2>/dev/null &&
    dd if=/dev/urandom of="$f" bs=5000 count=1 conv=fsync 2>/dev/null; }; then rm -rf "$d"; return 1; fi
  sb=$(stat -c '%b' "$s"); fb=$(stat -c '%b' "$f")
  rm -rf "$d"
  [ "$((sb * 512))" -ge 65536 ] && [ "$((sb * 512))" -lt 1048576 ] && [ "$((fb * 512))" -gt 5000 ]
}
CAPABLE=""
if sparse_ok "$W"; then CAPABLE="TMPDIR"
elif [ -d /dev/shm ] && sparse_ok /dev/shm; then CAPABLE=/dev/shm
fi

# target_passed <output>: the target test ran in full and passed -- its `--- PASS` line, not a `--- SKIP` one.
target_passed() { local nl=$'\n'; [[ "$nl$1" == *"$nl--- PASS: $TARGET "* ]]; }

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
if [ -n "$CAPABLE" ]; then
  if ! target_passed "$out"; then
    printf '%s\n' "$out"
    echo "== $CAPABLE keeps a file sparse, but $TARGET printed no --- PASS line (it skipped)"; echo FAILED; exit 1
  fi
  echo "== $TARGET ran in full and passed ($CAPABLE qualifies)"
else
  echo "== NOTE: neither TMPDIR nor /dev/shm keeps a file sparse and reports its blocks at write time: $TARGET skipped"
fi
[ "${1:-}" = --mutate ] || exit 0

for f in "${FILES[@]}"; do cp "$f" "$W/$f.orig"; done
fails=0
apply() { # apply <file> <python-regex pattern> <replacement>: exactly one match, or a non-zero exit
  python3 - "$1" "$2" "$3" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
}
mut() { # mut <label> <file> <python-regex pattern> <replacement>: convicted by any `--- FAIL`
  apply "$2" "$3" "$4" || { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); return; }
  local res mrc
  res=$("${RUN[@]}" 2>&1); mrc=$?
  score_mutant "$1" "$mrc" "$res" || fails=$((fails+1))
  restore
}
# mut_target <label> <file> <pattern> <replacement>: as mut, but only a `--- FAIL: $TARGET` line convicts.
mut_target() {
  apply "$2" "$3" "$4" || { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); return; }
  local res mrc nl=$'\n'
  res=$("${RUN[@]}" 2>&1); mrc=$?
  if [ "$mrc" -ne 0 ] && [[ "$nl$res" == *"$nl--- FAIL: $TARGET "* ]]; then
    echo "  convicted $1"
  else
    echo "  NOT CONVICTED by $TARGET: $1 (rc=$mrc)"; tail -n 15 <<<"$res"; fails=$((fails+1))
  fi
  restore
}
SB=storage_breakdown.go; MS=media_seal.go
mut "U1 the old loop: the whole cache dir, .under included, in CacheBytes" $SB \
  'out\.CacheBytes \+= cacheBytesExceptUnder\(c\.dir, mst\)\n\t\taddUnderBytes\(perPkg, folders, &out\.MediaBytes, filepath\.Join\(c\.dir, "\.under"\), c\.external, mst\)' \
  'out.CacheBytes += dirBytes(c.dir, mst)'
mut "U2 .under excluded from the cache but counted nowhere" $SB \
  '\n\t\taddUnderBytes\(perPkg, folders, &out\.MediaBytes, filepath\.Join\(c\.dir, "\.under"\), c\.external, mst\)' ''
mut "U3 cacheBytesExceptUnder no longer skips .under" $SB \
  'if e\.Name\(\) == "\.under" \{\n\t\t\tcontinue' 'if false {\n\t\t\tcontinue'
mut "U4 underOwner never names an app" $SB \
  'if external && !strings\.HasPrefix\(rel, "Android/"\) \{' 'if true {'
mut "U5 a dotted media-root folder read as a package" $SB \
  'if external && !strings\.HasPrefix\(rel, "Android/"\) \{' 'if false && !strings.HasPrefix(rel, "Android/") {'
mut "U6 a hashed leaf's bytes dropped" $SB \
  'owner := ""\n' 'owner := ""\n\t\t\tif !ok {\n\t\t\t\treturn\n\t\t\t}\n'
mut "U7 underRel decodes _s as _" $MS \
  "case 's':\n\t\t\tb\.WriteByte\('/'\)" "case 's':\n\t\t\tb.WriteByte('_')"
mut "U8 underRel accepts the hashed form" $MS \
  "b\.WriteByte\('/'\)\n\t\tdefault:\n\t\t\treturn \"\", false" "b.WriteByte('/')\n\t\tdefault:\n\t\t\tb.WriteByte(leaf[i])"
mut "U9 a file owned by its leaf's rel, not its own path" $SB \
  'path\.Join\(rel, filepath\.ToSlash\(in\)\)' 'path.Join(rel, path.Base(filepath.ToSlash(in)))'
mut "U10 the CE cache's rels read as media-root rels" $SB \
  '\{filepath\.Join\(userRoot, chooserPkg, "files", "\.nowhere-media"\), false\}' '{filepath.Join(userRoot, chooserPkg, "files", ".nowhere-media"), true}'
mut "U11 the -ext cache dropped from the walk" $SB \
  '\n\t\t\{filepath\.Join\(userRoot, chooserPkg, "files", "\.nowhere-media-ext"\), true\},' ''
mut "U12 a hashed leaf's inner path read as if the leaf were readable" $SB \
  'ok && err == nil' '(ok || true) && err == nil'
mut "U13 an unlistable cache dir is not counted as blind" $SB \
  '(func cacheBytesExceptUnder.*?)st\.raiseBlind\(err\)' '\1_ = st'
mut "U14 an unlistable .under is not counted as blind" $SB \
  '(func addUnderBytes.*?)st\.raiseBlind\(err\)' '\1_ = st'
mut "U15 a .part counted at its apparent size" $SB \
  'if !strings\.HasSuffix\(fi\.Name\(\), "\.part"\) \{' 'if true {'
mut "U16 a .part counted at its blocks, uncapped by its size" $SB \
  'if a := int64\(sys\.Blocks\) \* 512; a < n \{' 'if a := int64(sys.Blocks) * 512; true {'
mut "U17 the cache summed by apparent size again (cacheFileBytes bypassed)" $SB \
  'total \+= cacheFileBytes\(fi\)' 'total += fi.Size()'
mut "U18 the chooser's own external data/obb billed to a chooser row" $SB \
  '\tif pkg == chooserPkg && \(strings\.HasPrefix\(rel, "Android/data/"\) \|\| strings\.HasPrefix\(rel, "Android/obb/"\)\) \{\n\t\treturn ""\n\t\}\n' ''
mut "U19 the chooser's Android/media dropped too, unlike the real-path walk" $SB \
  '\(strings\.HasPrefix\(rel, "Android/data/"\) \|\| strings\.HasPrefix\(rel, "Android/obb/"\)\)' 'strings.HasPrefix(rel, "Android/")'
# U20: $TARGET's CacheBytes check convicts it. The sparse .part then counts at its 64 MiB apparent size.
if [ -n "$CAPABLE" ]; then
  mut_target "U20 a .part's stat_t never read, so the sparse .part counts at its apparent size" $SB \
    'if sys, ok := fi\.Sys\(\)\.\(\*syscall\.Stat_t\); ok \{' 'if sys, ok := fi.Sys().(*syscall.Stat_t); !ok {'
else
  echo "  NOT APPLICABLE  U20 a .part's stat_t never read -- no filesystem here can host $TARGET"; fails=$((fails+1))
fi
# S1 makes sparseFixtureDir always skip. A skip is an `ok` run, so no `--- FAIL` can convict it: target_passed does,
# the same `--- PASS: $TARGET` check the plain run makes. S1 needs a runner where the test can run at all.
TF=storage_breakdown_under_test.go
if [ -z "$CAPABLE" ]; then
  echo "  NOT APPLICABLE  S1 sparseFixtureDir always skips -- neither TMPDIR nor /dev/shm keeps a file sparse here"
  fails=$((fails+1))
elif ! apply $TF '(func sparseFixtureDir\(t \*testing\.T\) string \{\n\tt\.Helper\(\)\n)' '\1\tt.Skip("mutant S1")\n'; then
  echo "  INERT     S1 sparseFixtureDir always skips -- the mutation did not apply"; fails=$((fails+1))
else
  res=$("${RUN[@]}" 2>&1); mrc=$?
  if [ "$mrc" -eq 0 ] && ! target_passed "$res" && [[ "$res" == *"--- SKIP: $TARGET "* ]]; then
    echo "  convicted S1 sparseFixtureDir always skips (no --- PASS: $TARGET line)"
  else
    echo "  NOT CONVICTED  S1 sparseFixtureDir always skips (rc=$mrc; a run that did not build or ran red is not a skip)"
    tail -n 15 <<<"$res"; fails=$((fails+1))
  fi
  restore
fi
# F1 is not a mutant. It rejects TMPDIR's filesystem in sparseFixtureDir, as ZFS fails the probe, and $TARGET must
# still pass, on /dev/shm. It needs /dev/shm to qualify; where it does not, the suite says the fallback is unchecked.
if [ -d /dev/shm ] && sparse_ok /dev/shm; then
  if ! apply $TF '(dir := t\.TempDir\(\)\n\terr := sparseFixtureProbe\(dir\)\n)' '\1\tif err == nil {\n\t\terr = fmt.Errorf("F1: rejected")\n\t}\n'; then
    echo "  INERT     F1 TMPDIR rejected -- the edit did not apply"; fails=$((fails+1))
  else
    res=$("${RUN[@]}" 2>&1); mrc=$?
    if [ "$mrc" -eq 0 ] && target_passed "$res"; then
      echo "  passed    F1 TMPDIR rejected: $TARGET still runs in full, on /dev/shm"
    else
      echo "  FAILED    F1 TMPDIR rejected: $TARGET did not pass on /dev/shm (rc=$mrc)"; tail -n 15 <<<"$res"; fails=$((fails+1))
    fi
    restore
  fi
else
  echo "  NOTE      F1 not checked: /dev/shm does not keep a file sparse on this runner"
fi
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
