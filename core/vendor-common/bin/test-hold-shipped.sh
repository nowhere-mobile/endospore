#!/usr/bin/env bash
# test-hold-shipped.sh [<nowhere_roamd.sh>] [--mutate] -- hold_ondemand leaves the data of an app the image ships in
# place, and parks everything else as before (NWP-20261129-27).
#
# WHY THIS IS COMMITTED. A release can bundle an app a profile already keeps. hold_ondemand parked that app's restored
# data by its keep line, and nothing handed it back: Endospore lets no store install land over a system app, so no
# RESTORE-ODDATA came; AppInstallReceiver.heal skips a bundled app; captureAppCode then pruned the keep line with no
# drop record, so the hold sealed into every later head and the app ran empty, with no log line saying why.
#
# This suite EXECUTES the real extracted hold_ondemand and pkgname_ok, re-rooted to a temp tree, under every shell
# found (the device's is mksh), with pm, timeout and restorecon stubbed:
#   S1  an installed row -s names and -3 does not: in place on all four volumes, no hold dir, the counts line says 1
#   S1e the same with an empty -3 listing, which is usable
#   S2  a third-party row: parked on all four volumes
#   S3a the -s call exits 1 after printing a listing   S3b the -s call exits 0 with no output: both rows parked
#   S4  pm ignores -s (both listings name every package): nothing skipped
#   S5  -s names com.example.app.extra, the row is com.example.app: parked
#   S5b -3 names com.example.app.extra, -s names the row: in place (the -3 match is exact too)
#   S6  an ondemand row and an auto row of shipped packages: neither parked, one read for both
#   S7  the -3 call exits 1: everything parked
#   S8  a shipped row with an existing hold: its canonical is neither merged nor removed
#   S9  no keep-set: no pm call, no log line
#
# NWP-20270102-19 (backlog row "A sign-in starts a process for nearly every step, and on a phone where a process start
# is expensive that roughly doubles the sign-in"): hold_ondemand runs `mkdir -p` and `restorecon -R` once per hold dir
# it used, not once per parked app per volume. The restorecon stub and a mkdir wrapper append to call logs in the case:
#   H1  three parked apps with CE and DE data: one restorecon per hold dir (2), the data moved as before
#   H2  the same with ext data and obb: four restorecon calls in all, one per hold dir, never one per app
#   H3  a run that parks nothing (the canonical dirs are absent): no restorecon, no mkdir
#   H4  a merge into an existing hold on all four volumes: merged as before, each hold relabelled once, no mkdir
#   H5  (H2's run) mkdir -p of a hold dir at most once per run: four calls, no repeat
#   H6  a failed move (the hold entry is a file) still relabels that hold dir, once
#
# NWP-20261228-02 (CONVFIX, roamd half): it also EXECUTES the extracted converge_own_prep and cutoff_pkgok, and the out
# op's convergence round block, under every shell found, with pm and timeout stubbed. converge_own_prep writes
# restore-receipts/converge.own, the convergence plan's own list: -s minus -3 minus every package with a launcher
# activity in this user (docs/multi-device-convergence.md §9.1):
#   C1  -s names com.example.sysui, com.example.cal, com.example.calendar, org.example.user and org.example.keyboard
#       (a third-party app with no launcher activity, as when pm ignores -s), -3 names org.example.user and
#       org.example.keyboard, the launcher answer names com.example.calendar/.Main and " org.example.user/.Main": the
#       file holds exactly com.example.cal and com.example.sysui, one count line, no name in the log, no scratch left
#   C1e an empty -3 listing is usable: the file holds com.example.cal, com.example.sysui and org.example.keyboard
#   C2a/C2b/C2c the -s, -3 and launcher calls each exit 1 after printing a usable answer: no file, one fixed line
#   C2s the -s call exits 0 with no output: no file, one fixed line
#   C3a the launcher answer is "No activities found"   C3b it is empty: no file, one fixed line
#   C4  an earlier file (and its temp) is removed before a failed read
#   C5  no restore-receipts dir: no pm call, no file, no log line
#   C6  the out op's round block: converge_own_prep runs in the measure|1) arm only, and only when the file is absent
#       or empty; it is the op's one call
#
#   bash test-hold-shipped.sh                # the cases, under every shell found
#   bash test-hold-shipped.sh --mutate       # ... plus mutants that must each CONVICT their case under EACH shell
#                                            #     (M1-M8 and P1-P4 hold_ondemand, N1-N5 converge_own_prep,
#                                            #     N6 the out op)
#
# Pure logic -- no device. Every temp is made inside W, so a pass, a failed check or --mutate leaves nothing.
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

SHELLS=()
for s in bash sh dash mksh; do
  if command -v "$s" >/dev/null 2>&1; then SHELLS+=("$s"); else echo "  skip  shell $s not installed"; fi
done
[ "${#SHELLS[@]}" -gt 0 ] || { echo "no shell to run under" >&2; exit 2; }
echo "shells: ${SHELLS[*]}"

U=12
SHIPPED=com.example.app
USERAPP=org.example.user
UNREADABLE='[roamd] hold: the system package list could not be read -- every kept app parked as before (NWP-20261129-27) DATE'

anchor_of() { awk -v a="$2" 'index($0, a) == 1 {f=1} f{print} f&&/^\}$/{exit}' "$1"; }

FN=$(anchor_of "$SUT" 'hold_ondemand() {')
PKGOK=$(anchor_of "$SUT" 'pkgname_ok() {')
ODH=$(grep -m1 -E '^ODHOLD=' "$SUT")
case "$FN" in *'nowhere-appkeep'*'$ODHOLD'*) ;; *) echo "EXTRACTION FAILED: hold_ondemand in $SUT" >&2; exit 2 ;; esac
case "$PKGOK" in *'return 1'*'return 0'*) ;; *) echo "EXTRACTION FAILED: pkgname_ok in $SUT" >&2; exit 2 ;; esac
[ -n "$ODH" ] || { echo "EXTRACTION FAILED: ODHOLD= in $SUT" >&2; exit 2; }
HOLD=${ODH#ODHOLD=}; HOLD=${HOLD//\"/}
OWN=$(anchor_of "$SUT" 'converge_own_prep() {')
CPK=$(anchor_of "$SUT" 'cutoff_pkgok() {')
# the out op: from its label to the next op label of the dispatch case.
OUTOP=$(awk '/^  out\)$/ {f=1; print; next} f && /^  [a-z][a-z0-9_|-]*\)$/ {exit} f {print}' "$SUT")
case "$OWN" in *'converge.own'*'query-activities'*) ;; *) echo "EXTRACTION FAILED: converge_own_prep in $SUT" >&2; exit 2 ;; esac
case "$CPK" in *'return 1'*'return 0'*) ;; *) echo "EXTRACTION FAILED: cutoff_pkgok in $SUT" >&2; exit 2 ;; esac
case "$OUTOP" in *'out start user'*'NOWHERE_CONVERGE'*) ;; *) echo "EXTRACTION FAILED: the out op in $SUT" >&2; exit 2 ;; esac

# reroot <text> -> the text with each quoted /data path under $ROOT; refuses an absolute /data path left in live code.
reroot() {
  local t n
  t=$(printf '%s\n' "$1" | sed 's#"/data/#"$ROOT/data/#g')
  n=$(printf '%s\n' "$t" | sed -E 's/(^|[[:space:]])#.*$//' | sed 's#\$ROOT/data/##g' | grep -cE '(^|[^[:alnum:]_/])/data/')
  [ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: $n absolute /data path(s) in live code" >&2; return 2; }
  printf '%s\n' "$t"
}

# suite <hold_ondemand text> <converge_own_prep text> <out op text> [quiet] -> 0 all ok, 1 a case failed, 2 the harness
# could not run
suite() {
  local fn="$1" own="$2" outop="$3" quiet="${4:-}" p=0 x=0 FNR sh HARN="" R C L v t h k RB
  FNR=$(reroot "$fn") || return 2
  say() { [ -n "$quiet" ] || printf '%s\n' "$1"; }
  chk() {
    local l="$1"; shift
    if "$@"; then p=$((p+1)); say "  ok    $l"; else x=$((x+1)); say "  FAIL  $l"; fi
  }
  eqv() { [ "$1" = "$2" ]; }
  absent() { [ ! -e "$1" ]; }
  nlines() { local n; n=$(grep -cxF -- "$2" "$1" 2>/dev/null); printf '%s' "${n:-0}"; }
  val() { if [ -f "$1" ]; then cat "$1"; else printf '%s' -; fi; }

  vols() { printf '%s\n' "data/user/$U CE" "data/user_de/$U DE" "data/media/$U/Android/data DATA" "data/media/$U/Android/obb OBB"; }

  # newcase: a fresh tree and an empty keep-set. listing <s|t> <rc> <text>: one scripted pm listing.
  newcase() {
    R=$(mktemp -d -p "$W") || exit 2
    C="$R/sim"
    mkdir -p "$C" "$R/data/user/$U/com.nowhere.chooser/files"
    printf '%s' "$1" > "$R/data/user/$U/com.nowhere.chooser/files/nowhere-appkeep"
    : > "$C/pm.calls"; : > "$C/timeout.calls"; : > "$C/restorecon.calls"; : > "$C/mkdir.calls"; : > "$R/roam.log"
  }
  listing() { printf '%s' "$3" > "$C/$1.out"; printf '%s' "$2" > "$C/$1.rc"; }
  # plant <pkg> [<tags>]: distinct readable bytes in the canonical dir on each volume (or only those whose tag is in
  # the space-separated <tags>, e.g. "CE DE").
  plant() {
    local v d t
    while read -r v t; do
      case " ${2:-$t} " in *" $t "*) ;; *) continue ;; esac
      d="$R/$v/$1"; mkdir -p "$d"; printf '%s' "$t:$1" > "$d/f.bin"
    done < <(vols)
  }
  run() {
    local d="$R/driver.sh" e
    {
      printf "ROOT='%s'\nLOG='%s'\nC='%s'\nuid=%s\n" "$R" "$R/roam.log" "$C" "$U"
      cat <<'EOF'
set -u
date() { echo DATE; }
restorecon() { echo "$*" >> "$C/restorecon.calls"; }
mkdir() { echo "$*" >> "$C/mkdir.calls"; command mkdir "$@"; }
timeout() { echo "$*" >> "$C/timeout.calls"; while [ "${1:-}" = -k ]; do shift 2; done; shift; "$@"; }
pm() {
  echo "$*" >> "$C/pm.calls"
  case "$*" in
    "list packages -s -u") cat "$C/s.out"; return "$(cat "$C/s.rc")" ;;
    "list packages -3 -u") cat "$C/t.out"; return "$(cat "$C/t.rc")" ;;
  esac
  return 99
}
EOF
      printf '%s\n%s\n%s\n' "$ODH" "$PKGOK" "$FNR"
      printf 'hold_ondemand "$uid"\necho "$?" > "$C/rc"\n'
    } > "$d"
    "$sh" -n "$d" 2>"$C/stderr" || { HARN="$HARN [$sh: the driver does not parse]"; return; }
    "$sh" "$d" >/dev/null 2>"$C/stderr"
    e=$(grep -m1 -E 'command not found|unbound variable|syntax error|bad substitution|not found|parameter not set' "$C/stderr")
    [ -z "$e" ] || HARN="$HARN [$sh: $e]"
  }
  rc0() { chk "$L rc 0" eqv "$(cat "$C/rc" 2>/dev/null)" 0; }
  # inplace <tag> <pkg>: each canonical file holds its exact bytes, and no hold of the package exists on any volume.
  inplace() {
    local v t
    while read -r v t; do
      chk "$L $1 $2 $t: canonical bytes in place" eqv "$(val "$R/$v/$2/f.bin")" "$t:$2"
      chk "$L $1 $2 $t: no hold dir" absent "$R/$v/com.nowhere.chooser/$HOLD/$2"
    done < <(vols)
  }
  # parked <tag> <pkg>: each hold file holds its exact bytes, and each canonical dir is gone.
  parked() {
    local v t
    while read -r v t; do
      chk "$L $1 $2 $t: parked with its bytes" eqv "$(val "$R/$v/com.nowhere.chooser/$HOLD/$2/f.bin")" "$t:$2"
      chk "$L $1 $2 $t: canonical gone" absent "$R/$v/$2"
    done < <(vols)
  }
  # rclines: the restorecon calls, sorted. hdirs <tags>: the expected `-R <hold dir>` lines of those volumes, sorted.
  rclines() { sort "$C/restorecon.calls"; }
  hdirs() {
    local v t
    while read -r v t; do
      case " $1 " in *" $t "*) printf -- '-R %s\n' "$R/$v/com.nowhere.chooser/$HOLD" ;; esac
    done < <(vols) | sort
  }
  ncalls() { wc -l < "$C/$1.calls" | tr -d ' '; }
  counts() { printf '[roamd] hold: %s kept app(s) the image ships left in place, not parked (NWP-20261129-27) DATE' "$1"; }
  nocounts() { local n; n=$(grep -c 'the image ships left in place' "$R/roam.log"); chk "$L $1 no counts line" eqv "$n" 0; }
  once_unreadable() { chk "$L $1 the unreadable line, once" eqv "$(nlines "$R/roam.log" "$UNREADABLE")" 1; }
  no_unreadable() { chk "$L $1 no unreadable line" eqv "$(nlines "$R/roam.log" "$UNREADABLE")" 0; }

  TWO="$SHIPPED	installed
$USERAPP	installed
"
  THREE_P="org.example.one org.example.two org.example.three"
  THREE="org.example.one	installed
org.example.two	ondemand
org.example.three	auto
"
  THREE_T="package:org.example.one
package:org.example.two
package:org.example.three
"
  for sh in "${SHELLS[@]}"; do
    L="[$sh]"
    say "== $sh S1: a shipped installed row stays in place on all four volumes =="
    newcase "$SHIPPED	installed
"
    listing s 0 "package:android
package:$SHIPPED
"
    listing t 0 "package:$USERAPP
"
    plant "$SHIPPED"; run; rc0
    inplace S1 "$SHIPPED"
    chk "$L S1 no hold dir at all" eqv "$(find "$R/data" -name "$HOLD" | wc -l | tr -d ' ')" 0
    chk "$L S1 the counts line says 1" eqv "$(nlines "$R/roam.log" "$(counts 1)")" 1
    chk "$L S1 the log is that line alone (counts only, no name)" eqv "$(cat "$R/roam.log")" "$(counts 1)"
    chk "$L S1 pm read the two listings, once each" eqv "$(cat "$C/pm.calls")" "list packages -s -u
list packages -3 -u"
    chk "$L S1 both reads are bounded" eqv "$(cat "$C/timeout.calls")" "-k 2 20 pm list packages -s -u
-k 2 20 pm list packages -3 -u"
    chk "$L S1 no restorecon" eqv "$(wc -l < "$C/restorecon.calls" | tr -d ' ')" 0

    say "== $sh S1e: an empty -3 listing is usable =="
    newcase "$SHIPPED	installed
"
    listing s 0 "package:$SHIPPED
"
    listing t 0 ""
    plant "$SHIPPED"; run; rc0
    inplace S1e "$SHIPPED"
    chk "$L S1e the counts line says 1" eqv "$(nlines "$R/roam.log" "$(counts 1)")" 1
    no_unreadable S1e

    say "== $sh S2: a third-party row is parked as today =="
    newcase "$USERAPP	installed
"
    listing s 0 "package:$SHIPPED
"
    listing t 0 "package:$USERAPP
"
    plant "$USERAPP"; run; rc0
    parked S2 "$USERAPP"
    nocounts S2; no_unreadable S2

    say "== $sh S3: an unreadable -s listing parks everything =="
    newcase "$TWO"
    listing s 1 "package:$SHIPPED
"
    listing t 0 "package:$USERAPP
"
    plant "$SHIPPED"; plant "$USERAPP"; run; rc0
    parked S3a "$SHIPPED"; parked S3a "$USERAPP"
    once_unreadable S3a; nocounts S3a
    newcase "$TWO"
    listing s 0 ""
    listing t 0 "package:$USERAPP
"
    plant "$SHIPPED"; plant "$USERAPP"; run; rc0
    parked S3b "$SHIPPED"; parked S3b "$USERAPP"
    once_unreadable S3b; nocounts S3b

    say "== $sh S4: pm ignores -s: nothing is skipped =="
    newcase "$TWO"
    listing s 0 "package:$SHIPPED
package:$USERAPP
"
    listing t 0 "package:$SHIPPED
package:$USERAPP
"
    plant "$SHIPPED"; plant "$USERAPP"; run; rc0
    parked S4 "$SHIPPED"; parked S4 "$USERAPP"
    nocounts S4; no_unreadable S4

    say "== $sh S5: the match is the exact line =="
    newcase "$SHIPPED	installed
"
    listing s 0 "package:$SHIPPED.extra
"
    listing t 0 ""
    plant "$SHIPPED"; run; rc0
    parked S5 "$SHIPPED"
    nocounts S5
    newcase "$SHIPPED	installed
"
    listing s 0 "package:$SHIPPED
"
    listing t 0 "package:$SHIPPED.extra
"
    plant "$SHIPPED"; run; rc0
    inplace S5b "$SHIPPED"
    chk "$L S5b the counts line says 1" eqv "$(nlines "$R/roam.log" "$(counts 1)")" 1

    say "== $sh S6: ondemand and auto rows of shipped packages are not parked =="
    newcase "$SHIPPED	ondemand
$SHIPPED.two	auto
"
    listing s 0 "package:$SHIPPED
package:$SHIPPED.two
package:android
"
    listing t 0 ""
    plant "$SHIPPED"; plant "$SHIPPED.two"; run; rc0
    inplace S6 "$SHIPPED"; inplace S6 "$SHIPPED.two"
    chk "$L S6 the counts line says 2" eqv "$(nlines "$R/roam.log" "$(counts 2)")" 1
    chk "$L S6 one read for both rows" eqv "$(wc -l < "$C/pm.calls" | tr -d ' ')" 2

    say "== $sh S7: an unreadable -3 listing parks everything =="
    newcase "$TWO"
    listing s 0 "package:$SHIPPED
"
    listing t 1 ""
    plant "$SHIPPED"; plant "$USERAPP"; run; rc0
    parked S7 "$SHIPPED"; parked S7 "$USERAPP"
    once_unreadable S7; nocounts S7

    say "== $sh S8: a shipped row with an existing hold: no merge, no removal =="
    newcase "$SHIPPED	installed
"
    listing s 0 "package:$SHIPPED
"
    listing t 0 ""
    plant "$SHIPPED"
    while read -r v t; do
      h="$R/$v/com.nowhere.chooser/$HOLD/$SHIPPED"; mkdir -p "$h"
      printf '%s' "HOLD:$t" > "$h/hold-only.bin"
    done < <(vols)
    run; rc0
    while read -r v t; do
      h="$R/$v/com.nowhere.chooser/$HOLD/$SHIPPED"
      chk "$L S8 $t: canonical bytes in place" eqv "$(val "$R/$v/$SHIPPED/f.bin")" "$t:$SHIPPED"
      chk "$L S8 $t: the hold keeps its own file" eqv "$(val "$h/hold-only.bin")" "HOLD:$t"
      chk "$L S8 $t: the canonical is not merged into the hold" absent "$h/f.bin"
    done < <(vols)
    chk "$L S8 the counts line says 1" eqv "$(nlines "$R/roam.log" "$(counts 1)")" 1

    say "== $sh S9: no keep-set: no pm call, no log line =="
    newcase ""
    rm -f "$R/data/user/$U/com.nowhere.chooser/files/nowhere-appkeep"
    run; rc0
    chk "$L S9 no pm call" eqv "$(wc -l < "$C/pm.calls" | tr -d ' ')" 0
    chk "$L S9 no log line" eqv "$(wc -c < "$R/roam.log" | tr -d ' ')" 0

    # ---- NWP-20270102-19: one mkdir and one restorecon per hold dir, not per parked app ----
    say "== $sh H1: three parked apps with CE and DE data: one restorecon per hold dir =="
    newcase "$THREE"; listing s 0 "package:android
"; listing t 0 "$THREE_T"
    for k in $THREE_P; do plant "$k" "CE DE"; done
    run; rc0
    for k in $THREE_P; do
      for t in CE DE; do
        v=$(vols | awk -v t="$t" '$2 == t {print $1}')
        chk "$L H1 $k $t: parked with its bytes" eqv "$(val "$R/$v/com.nowhere.chooser/$HOLD/$k/f.bin")" "$t:$k"
        chk "$L H1 $k $t: canonical gone" absent "$R/$v/$k"
      done
    done
    chk "$L H1 restorecon once per hold dir used (CE, DE)" eqv "$(rclines)" "$(hdirs "CE DE")"
    chk "$L H1 the held lines, one per app per volume" eqv "$(grep -c '^\[roamd\] held on-demand data ' "$R/roam.log")" 6

    say "== $sh H2: the same with ext data: four restorecon calls in all =="
    newcase "$THREE"; listing s 0 "package:android
"; listing t 0 "$THREE_T"
    for k in $THREE_P; do plant "$k"; done
    run; rc0
    for k in $THREE_P; do parked H2 "$k"; done
    chk "$L H2 restorecon once per hold dir used (CE, DE, DATA, OBB)" eqv "$(rclines)" "$(hdirs "CE DE DATA OBB")"
    chk "$L H2 four restorecon calls in all" eqv "$(ncalls restorecon)" 4
    chk "$L H5 mkdir -p of a hold dir at most once per run (no repeat)" eqv "$(sort "$C/mkdir.calls" | uniq -d)" ""
    chk "$L H5 four mkdir calls, one per hold dir" eqv "$(ncalls mkdir)" 4

    say "== $sh H3: a run that parks nothing: no restorecon, no mkdir =="
    newcase "$THREE"; listing s 0 "package:android
"; listing t 0 "$THREE_T"
    run; rc0
    chk "$L H3 no restorecon" eqv "$(ncalls restorecon)" 0
    chk "$L H3 no mkdir" eqv "$(ncalls mkdir)" 0
    chk "$L H3 no hold dir" eqv "$(find "$R/data" -name "$HOLD" | wc -l | tr -d ' ')" 0

    say "== $sh H4: a merge into an existing hold relabels that hold once =="
    newcase "$THREE"; listing s 0 "package:android
"; listing t 0 "$THREE_T"
    for k in $THREE_P; do
      plant "$k"
      while read -r v t; do
        h="$R/$v/com.nowhere.chooser/$HOLD/$k"; command mkdir -p "$h"; printf '%s' "HOLD:$t" > "$h/hold-only.bin"
      done < <(vols)
    done
    run; rc0
    for k in $THREE_P; do
      while read -r v t; do
        h="$R/$v/com.nowhere.chooser/$HOLD/$k"
        chk "$L H4 $k $t: the canonical merged in" eqv "$(val "$h/f.bin")" "$t:$k"
        chk "$L H4 $k $t: the hold keeps its own file" eqv "$(val "$h/hold-only.bin")" "HOLD:$t"
        chk "$L H4 $k $t: canonical gone" absent "$R/$v/$k"
      done < <(vols)
    done
    chk "$L H4 restorecon once per hold dir (CE, DE, DATA, OBB)" eqv "$(rclines)" "$(hdirs "CE DE DATA OBB")"
    chk "$L H4 no mkdir (every hold dir exists)" eqv "$(ncalls mkdir)" 0

    say "== $sh H6: a failed move still relabels its hold dir, once =="
    newcase "$USERAPP	installed
"; listing s 0 "package:android
"; listing t 0 "package:$USERAPP
"
    plant "$USERAPP" "CE"
    command mkdir -p "$R/data/user/$U/com.nowhere.chooser/$HOLD"
    printf 'x' > "$R/data/user/$U/com.nowhere.chooser/$HOLD/$USERAPP"
    run; rc0
    chk "$L H6 the canonical stays (the move failed)" eqv "$(val "$R/data/user/$U/$USERAPP/f.bin")" "CE:$USERAPP"
    chk "$L H6 restorecon once, on the CE hold dir" eqv "$(rclines)" "$(hdirs CE)"
  done

  # ---- NWP-20261228-02: converge_own_prep and the out op's round block ----
  # The round block: from the out op's `case "$NOWHERE_CONVERGE" in` to its `esac`.
  RB=$(printf '%s\n' "$outop" | awk '/^    case "\$NOWHERE_CONVERGE" in$/ {f=1} f {print} f && /^    esac$/ {exit}')
  [ -n "$RB" ] || { echo "HARNESS ERROR: no round block in the out op" >&2; return 2; }
  OWNLIST="restore-receipts/converge.own"
  OWNFAIL='[roamd] converge: the own list could not be read -- every scope doubts no-own (NWP-20261228-02) DATE'
  owncount() { printf '[roamd] converge: own list %s package(s) (NWP-20261228-02) DATE' "$1"; }
  # owncase: a fresh tree with a restore-receipts dir. llisting <rc> <text>: the scripted launcher answer.
  owncase() {
    R=$(mktemp -d -p "$W") || exit 2
    C="$R/sim"
    mkdir -p "$C" "$R/state/restore-receipts"
    : > "$C/pm.calls"; : > "$C/timeout.calls"; : > "$R/roam.log"
  }
  llisting() { printf '%s' "$2" > "$C/l.out"; printf '%s' "$1" > "$C/l.rc"; }
  runown() {
    local d="$R/owndriver.sh" e
    {
      printf "STATE='%s'\nLOG='%s'\nC='%s'\nuid=%s\n" "$R/state" "$R/roam.log" "$C" "$U"
      cat <<'EOF'
set -u
date() { echo DATE; }
timeout() { echo "$*" >> "$C/timeout.calls"; while [ "${1:-}" = -k ]; do shift 2; done; shift; "$@"; }
pm() {
  echo "$*" >> "$C/pm.calls"
  case "$*" in
    "list packages -s -u") cat "$C/s.out"; return "$(cat "$C/s.rc")" ;;
    "list packages -3 -u") cat "$C/t.out"; return "$(cat "$C/t.rc")" ;;
    "query-activities --user $uid --components -a android.intent.action.MAIN -c android.intent.category.LAUNCHER")
      cat "$C/l.out"; return "$(cat "$C/l.rc")" ;;
  esac
  return 99
}
EOF
      printf '%s\n%s\n' "$CPK" "$own"
      printf 'converge_own_prep\necho "$?" > "$C/rc"\n'
    } > "$d"
    "$sh" -n "$d" 2>"$C/stderr" || { HARN="$HARN [$sh: the own driver does not parse]"; return; }
    "$sh" "$d" >/dev/null 2>"$C/stderr"
    e=$(grep -m1 -E 'command not found|unbound variable|syntax error|bad substitution|not found|parameter not set' "$C/stderr")
    [ -z "$e" ] || HARN="$HARN [$sh: $e]"
  }
  # runround <mode> <list: none|empty|full>: the extracted round block with converge_own_prep stubbed to count calls.
  runround() {
    local d e
    R=$(mktemp -d -p "$W") || exit 2
    C="$R/sim"; d="$R/rounddriver.sh"
    mkdir -p "$C" "$R/state/restore-receipts"; : > "$C/own.calls"; : > "$R/roam.log"
    case "$2" in empty) : > "$R/state/$OWNLIST" ;; full) printf 'com.example.sysui\n' > "$R/state/$OWNLIST" ;; esac
    {
      printf "STATE='%s'\nLOG='%s'\nC='%s'\nuid=%s\nNOWHERE_ROUND=r1\nNOWHERE_CONVERGE='%s'\n" \
        "$R/state" "$R/roam.log" "$C" "$U" "$1"
      printf '%s\n' 'set -u' 'converge_own_prep() { echo call >> "$C/own.calls"; }'
      printf '%s\n' "$RB"
    } > "$d"
    "$sh" -n "$d" 2>"$C/stderr" || { HARN="$HARN [$sh: the round driver does not parse]"; return; }
    "$sh" "$d" >/dev/null 2>"$C/stderr"
    e=$(grep -m1 -E 'command not found|unbound variable|syntax error|bad substitution|not found|parameter not set' "$C/stderr")
    [ -z "$e" ] || HARN="$HARN [$sh: $e]"
  }
  owncalls() { wc -l < "$C/own.calls" | tr -d ' '; }
  # ownfailed <tag>: no list, no scratch, the log is the fixed line alone.
  ownfailed() {
    chk "$L $1 no list" absent "$R/state/$OWNLIST"
    chk "$L $1 no scratch" eqv "$(ls -A "$R/state/restore-receipts" | wc -l | tr -d ' ')" 0
    chk "$L $1 the log is the fixed line alone" eqv "$(cat "$R/roam.log")" "$OWNFAIL"
  }
  C1S="package:com.example.sysui
package:com.example.cal
package:com.example.calendar
package:org.example.user
package:org.example.keyboard
"
  C1L="com.example.calendar/.Main
 org.example.user/.Main
"
  for sh in "${SHELLS[@]}"; do
    L="[$sh]"
    say "== $sh C1: own = -s minus -3 minus the launcher packages, exact lines =="
    owncase
    listing s 0 "$C1S"; listing t 0 "package:org.example.user
package:org.example.keyboard
"; llisting 0 "$C1L"
    runown; rc0
    chk "$L C1 the list is exactly com.example.cal and com.example.sysui" eqv "$(val "$R/state/$OWNLIST")" "com.example.cal
com.example.sysui"
    chk "$L C1 the log is the count line alone (no name)" eqv "$(cat "$R/roam.log")" "$(owncount 2)"
    chk "$L C1 no scratch beside the list" eqv "$(ls -A "$R/state/restore-receipts")" "converge.own"
    chk "$L C1 pm read the three listings, once each" eqv "$(cat "$C/pm.calls")" "list packages -s -u
list packages -3 -u
query-activities --user $U --components -a android.intent.action.MAIN -c android.intent.category.LAUNCHER"
    chk "$L C1 every read is bounded" eqv "$(cat "$C/timeout.calls")" "-k 2 20 pm list packages -s -u
-k 2 20 pm list packages -3 -u
-k 2 20 pm query-activities --user $U --components -a android.intent.action.MAIN -c android.intent.category.LAUNCHER"

    say "== $sh C1e: an empty -3 listing is usable =="
    owncase
    listing s 0 "$C1S"; listing t 0 ""; llisting 0 "$C1L"
    runown; rc0
    chk "$L C1e the list is com.example.cal, com.example.sysui and org.example.keyboard" eqv \
      "$(val "$R/state/$OWNLIST")" "com.example.cal
com.example.sysui
org.example.keyboard"
    chk "$L C1e the count line says 3" eqv "$(cat "$R/roam.log")" "$(owncount 3)"

    say "== $sh C2: a listing that exits non-zero writes nothing =="
    owncase
    listing s 1 "$C1S"; listing t 0 ""; llisting 0 "$C1L"
    runown; rc0; ownfailed C2a
    owncase
    listing s 0 "$C1S"; listing t 1 ""; llisting 0 "$C1L"
    runown; rc0; ownfailed C2b
    owncase
    listing s 0 "$C1S"; listing t 0 ""; llisting 1 "$C1L"
    runown; rc0; ownfailed C2c
    owncase
    listing s 0 ""; listing t 0 ""; llisting 0 "$C1L"
    runown; rc0; ownfailed C2s

    say "== $sh C3: a launcher answer with no component line writes nothing =="
    owncase
    listing s 0 "$C1S"; listing t 0 ""; llisting 0 "No activities found
"
    runown; rc0; ownfailed C3a
    owncase
    listing s 0 "$C1S"; listing t 0 ""; llisting 0 ""
    runown; rc0; ownfailed C3b

    say "== $sh C4: an earlier list is removed before a failed read =="
    owncase
    printf 'com.example.stale\n' > "$R/state/$OWNLIST"; printf 'x\n' > "$R/state/$OWNLIST.tmp"
    listing s 0 "$C1S"; listing t 0 ""; llisting 1 "$C1L"
    runown; rc0; ownfailed C4

    say "== $sh C5: no restore-receipts dir: nothing runs =="
    owncase
    rmdir "$R/state/restore-receipts"
    listing s 0 "$C1S"; listing t 0 ""; llisting 0 "$C1L"
    runown; rc0
    chk "$L C5 no pm call" eqv "$(wc -l < "$C/pm.calls" | tr -d ' ')" 0
    chk "$L C5 no list" absent "$R/state/$OWNLIST"
    chk "$L C5 no log line" eqv "$(wc -c < "$R/roam.log" | tr -d ' ')" 0

    say "== $sh C6: the out op runs converge_own_prep in the measure|1) arm only, when the list is absent or empty =="
    runround measure none
    chk "$L C6 measure, no list: called once" eqv "$(owncalls)" 1
    chk "$L C6 measure: the round id written" eqv "$(val "$R/state/converge.round")" r1
    runround 1 none;      chk "$L C6 1, no list: called once" eqv "$(owncalls)" 1
    runround 1 empty;     chk "$L C6 1, an empty list: called once" eqv "$(owncalls)" 1
    runround measure full; chk "$L C6 measure, a list: not called" eqv "$(owncalls)" 0
    runround 1 full;      chk "$L C6 1, a list: not called" eqv "$(owncalls)" 0
    runround 0 none;      chk "$L C6 0: not called" eqv "$(owncalls)" 0
    chk "$L C6 0: no round id" absent "$R/state/converge.round"
    runround other empty; chk "$L C6 another word: not called" eqv "$(owncalls)" 0
    chk "$L C6 the out op names converge_own_prep once" eqv \
      "$(printf '%s\n' "$outop" | sed -E 's/(^|[[:space:]])#.*$//' | grep -c 'converge_own_prep')" 1
  done

  [ -z "$HARN" ] || { echo "HARNESS ERROR:$HARN" >&2; return 2; }
  say "$p passed, $x failed"
  [ "$x" = 0 ]
}

suite "$FN" "$OWN" "$OUTOP"; rc=$?
[ "$rc" = 2 ] && exit 2
[ "$MUTATE" = yes ] || exit "$rc"

echo
echo "== mutations (each MUST convict its named case under EACH shell) =="
MF=0
# mutant <id> <label> <named case> <mutated text> [fn|own|out]: fails the run when the text did not change, the harness
# could not run, or the named case did not fail under some shell. The fifth argument names the text mutated (fn, the
# default, is hold_ondemand; own is converge_own_prep; out is the out op).
mutant() {
  local id="$1" label="$2" named="$3" text="$4" which="${5:-fn}" out mrc s miss="" orig
  case "$which" in fn) orig="$FN" ;; own) orig="$OWN" ;; out) orig="$OUTOP" ;; *) echo "bad mutant target: $which" >&2; exit 2 ;; esac
  if [ "$text" = "$orig" ]; then echo "  FAIL  MUTATION INERT (anchor never matched): $id $label"; MF=$((MF+1)); return; fi
  case "$which" in
    fn) out=$(suite "$text" "$OWN" "$OUTOP" 2>&1); mrc=$? ;;
    own) out=$(suite "$FN" "$text" "$OUTOP" 2>&1); mrc=$? ;;
    out) out=$(suite "$FN" "$OWN" "$text" 2>&1); mrc=$? ;;
  esac
  if [ "$mrc" = 2 ]; then echo "  FAIL  INCONCLUSIVE (the harness could not run): $id $label: $out"; MF=$((MF+1)); return; fi
  for s in "${SHELLS[@]}"; do
    case "$out" in *"FAIL  [$s] $named "*) echo "  ok    convicted under $s: $id $label" ;; *) miss="$miss $s" ;; esac
  done
  if [ -n "$miss" ]; then echo "  FAIL  NOT CONVICTED under:$miss: $id $label"; MF=$((MF+1)); fi
}
SKIP_ARM='*) _nk=$((_nk + 1)); continue ;; esac ;;'
EXCL='case "$_tl" in *"${_nl}package:$pkg$_nl"*) ;; *) _nk=$((_nk + 1)); continue ;; esac ;;'
S_PAT='case "$_sl" in
        *"${_nl}package:$pkg$_nl"*)'
T_PAT='case "$_tl" in *"${_nl}package:$pkg$_nl"*)'
BLOCK='    # NWP-20261129-27: the image ships it, so its data stays where the restore put it (no move, no hold dir).
    if [ "$_use" = 1 ]; then
      case "$_sl" in
        *"${_nl}package:$pkg$_nl"*)
          case "$_tl" in *"${_nl}package:$pkg$_nl"*) ;; *) _nk=$((_nk + 1)); continue ;; esac ;;
      esac
    fi
'
EXT='    # DIA-20260816-19: the EXTERNAL app-data volumes'
M5=${FN/"$BLOCK"/}
[ "$M5" = "$FN" ] || M5=${M5/"$EXT"/"$BLOCK$EXT"}
mutant M1 "the skip is removed" S1 "${FN/"$SKIP_ARM"/*) ;; esac ;;}"
mutant M2 "the -3 exclusion is dropped" S4 "${FN/"$EXCL"/_nk=\$((_nk + 1)); continue ;;}"
mutant M3 "the -s status is ignored" S3a "${FN/'[ "$_src" = 0 ] && '/}"
mutant M4 "the -s match is a substring" S5 "${FN/"$S_PAT"/case \"\$_sl\" in
        *\"package:\$pkg\"*)}"
mutant M5 "the skip moves below the CE/DE loop" S1 "$M5"
mutant M6 "the -3 status is ignored" S7 "${FN/' && [ "$_trc" = 0 ]'/}"
mutant M7 "an empty -s listing is usable" S3b "${FN/' && [ -n "$_sl" ]'/}"
mutant M8 "the -3 match is a substring" S5b "${FN/"$T_PAT"/case \"\$_tl\" in *\"package:\$pkg\"*)}"

# NWP-20270102-19: one mkdir and one restorecon per hold dir.
CEHELD='        echo "[roamd] held on-demand data $pkg ($vol) $(date)" >> "$LOG"
      fi
'
HLADD='*) _hl="$_hl$holddir$_nl" ;;'
HDSKIP='    [ -n "$_hd" ] || continue
'
mutant P1 "restorecon back inside the CE/DE loop" H1 "${FN/"$CEHELD"/"$CEHELD      restorecon -R \"\$holddir\" 2>>\"\$LOG\"
"}"
mutant P2 "the hold dir list is never filled" H1 "${FN//"$HLADD"/*) ;;}"
mutant P3 "the final relabel skips the ext hold dirs" H2 "${FN/"$HDSKIP"/"$HDSKIP    case \"\$_hd\" in */Android/*) continue ;; esac
"}"
mutant P4 "the mkdir guard is removed" H5 "${FN//'[ -d "$holddir" ] || mkdir -p'/mkdir -p}"

# NWP-20261228-02: converge_own_prep and the out op's call.
SUB='LC_ALL=C comm -23 "$_f.s" "$_f.t" 2>/dev/null | LC_ALL=C comm -23 - "$_f.l" > "$_f.tmp" 2>/dev/null'
N5SUB='LC_ALL=C comm -23 "$_f.s" "$_f.t" 2>/dev/null | while read -r _p; do grep -qF -- "$_p" "$_f.l" || echo "$_p"; done > "$_f.tmp" 2>/dev/null'
CALL='
        [ -s "$STATE/restore-receipts/converge.own" ] || converge_own_prep'
CASE='    case "$NOWHERE_CONVERGE" in'
N6=${OUTOP/"$CALL"/}
[ "$N6" = "$OUTOP" ] || N6=${N6/"$CASE"/"    [ -s \"\$STATE/restore-receipts/converge.own\" ] || converge_own_prep
$CASE"}
mutant N1 "the launcher subtraction is dropped" C1 \
  "${OWN/' | LC_ALL=C comm -23 - "$_f.l" > "$_f.tmp"'/ > \"\$_f.tmp\"}" own
mutant N2 "the -3 subtraction is dropped" C1 "${OWN/'LC_ALL=C comm -23 "$_f.s" "$_f.t"'/cat \"\$_f.s\"}" own
mutant N3 "a failed launcher call leaves a list" C2c "${OWN/' || [ "$_lrc" != 0 ]'/}" own
mutant N4 "an answer with no component line is usable" C3a "${OWN/' || [ "$_k" != yes ]'/}" own
mutant N5 "a launcher package matches as a substring" C1 "${OWN/"$SUB"/$N5SUB}" own
mutant N6 "the call moves out of the measure|1) arm" C6 "$N6" out

echo
echo "mutants failed: $MF"
[ "$rc" = 0 ] && [ "$MF" = 0 ]
