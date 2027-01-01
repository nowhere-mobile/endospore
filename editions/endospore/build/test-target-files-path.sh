#!/usr/bin/env bash
# test-target-files-path.sh [--mutate] -- pins target-files-path.sh and that both build scripts use it (NWP-20261224-34).
# Pure files in a temp folder: no build, no tree.
set -u
cd "$(dirname "$0")" || exit 2
W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT
MAKE=target/product/lynx/obj/PACKAGING/target_files_intermediates/lynx-target_files.zip
GEN=soong/.intermediates/build/soong/fsgen/lynx_generated_device
suite() { # <helper>
  local bad=0 n=0 o
  is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2] want [$3]"; bad=$((bad+1)); fi; }
  new() { n=$((n+1)); o="$W/$n.$RANDOM/out-lynx"; mkdir -p "$o/$GEN" "$(dirname "$o/$MAKE")"; : > "$o/$MAKE"; }
  ask() { sh -c '. "$1"; nowhere_target_files "$2" lynx' x "$H" "$o" 2>"$W/err"; echo "rc$?"; }
  local H="$1"
  new; is "P1 no combined ninja (nothing built yet): the Make path" "$(ask)" "$o/$MAKE
rc0"
  new; echo 'subninja out-lynx/build-lynx.ninja' > "$o/combined-lynx.ninja"; mkdir -p "$o/$GEN/v1"; : > "$o/$GEN/v1/target_files.zip"
  is "P2 a build with Make: the Make path, whatever Soong left" "$(ask)" "$o/$MAKE
rc0"
  new; echo 'subninja out-lynx/soong/build.lynx.ninja' > "$o/combined-lynx.ninja"; mkdir -p "$o/$GEN/v1"; : > "$o/$GEN/v1/target_files.zip"
  is "P3 a Soong-only build: Soong's zip, not an older Make one" "$(ask)" "$o/$GEN/v1/target_files.zip
rc0"
  rm "$o/$GEN/v1/target_files.zip"; f=$(ask | head -1); [ ! -f "$f" ]; is "P4 Soong-only with no zip yet: a path that is not a file" "$?" 0
  mkdir -p "$o/$GEN/v2"; : > "$o/$GEN/v1/target_files.zip"; : > "$o/$GEN/v2/target_files.zip"
  is "P5 two zips: refused, no path" "$(ask)" "rc1"
  return "$bad"
}
# A build that removes Soong's ninja files must also turn off its incremental analysis, or the next build in that out dir
# has no build.<dev>.phony.ninja. The export stands at the left margin, between the PREP block and the one `m` line.
incr() { awk '/^export SOONG_INCREMENTAL_ANALYSIS=false$/ {e=NR} /^rm -f .*soong\/build\.\*\.ninja/ {d=NR} /^m .*\$TARGETS/ {b=NR} /SOONG_INCREMENTAL_ANALYSIS=/ && !/^#/ {k++}
  END {exit !(e && d && b && k==1 && e<b && d<b)}' "$1"; }
if [ "${1-}" = --mutate ]; then
  n=0
  for x in '/^export SOONG_INCREMENTAL_ANALYSIS/d' 's/^export SOONG_INCREMENTAL_ANALYSIS=false/export SOONG_INCREMENTAL_ANALYSIS=true/'; do
    sed "$x" build-device.sh > "$W/b.sh"; if cmp -s "$W/b.sh" build-device.sh || incr "$W/b.sh"; then echo "SURVIVED M5 $x"; n=$((n+1)); else echo "convicted M5 incremental analysis left on"; fi
  done
  m() { sed "$2" target-files-path.sh > "$W/m.sh"; cmp -s "$W/m.sh" target-files-path.sh && { echo "BROKEN $1"; n=$((n+1)); return; }
    if suite "$W/m.sh" > "$W/o" 2>&1; then echo "SURVIVED $1"; n=$((n+1)); else echo "convicted $1 by $(grep -m1 ^FAIL "$W/o" | cut -c1-60)"; fi; }
  m "M1 always the Make path" 's/|| grep -q/|| true || grep -q/'
  m "M2 the Make build not recognised" 's/|| grep -q .*; then/; then/'
  m "M3 no ninja file means Soong" 's/\[ ! -f "$_tf_ninja" \] ||/false ||/'
  m "M4 two zips: the first is taken" 's/^  if \[ $# -ne 1 \].*//'
  [ "$n" = 0 ] && echo "== all mutations convicted" || { echo "== $n not convicted"; exit 1; }
  exit 0
fi
suite ./target-files-path.sh; bad=$?
for f in build-device.sh sign-release.sh; do
  if grep -q '^\. .*target-files-path\.sh"' "$f" && grep -q 'TFI=$(nowhere_target_files ' "$f" && ! grep -q '^ *TFI=.*target_files_intermediates' "$f"; then echo "ok   W $f asks the helper"
  else echo "FAIL W $f does not ask the helper"; bad=$((bad+1)); fi
done
if incr build-device.sh; then echo "ok   I build-device.sh turns incremental analysis off before m"; else echo "FAIL I build-device.sh leaves incremental analysis on"; bad=$((bad+1)); fi
[ "$bad" = 0 ] && echo PASS || { echo "$bad failed"; exit 1; }
