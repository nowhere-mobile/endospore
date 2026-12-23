#!/usr/bin/env bash
# test-lasttz-roam.sh [<nowhere_roamd.sh>] [--mutate] -- the profile's last time zone (Q148, NWP-20261102-06).
#
# Q148 (docs/product-decisions.md, 2026-10-20) drops the ipinfo.io tier: the zone is saved at sign-out and applied
# at the next sign-in as a SEED, with auto-detection on. This is the capture-and-surface half. Its failure modes are
# all silent: a bad read that keeps the old file pins a stale zone on the next handset; a loose pattern lets a
# path-shaped string reach the gate; a lasttz= written into nowhere-prefs breaks the 2026-10-10 account-sync rule
# (setPref rewrites that file whole, #159); a capture that is no longer called at `out` ships nothing.
#
# The three functions are extracted from nowhere_roamd.sh BY ANCHOR, each exactly once, never copied. getprop is
# stubbed. Every case runs under every shell found (bash, sh, dash, mksh).
#
#   bash test-lasttz-roam.sh            # the truth table + the source checks
#   bash test-lasttz-roam.sh --mutate   # ... plus mutants that must each CONVICT, under every shell
set -uo pipefail

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }

SHELLS=""
for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
[ -n "$SHELLS" ] || { echo "no shell to run under" >&2; exit 2; }
echo "shells:$SHELLS"

extract() {  # $1 = script, $2 = dest lib -> 0 iff each function is found exactly once
  local f="$1" dest="$2" fn n
  : > "$dest"
  for fn in tz_zone_ok tz_seal_capture tz_surface; do
    n=$(grep -c "^${fn}() {\$" "$f")
    if [ "$n" != 1 ]; then echo "EXTRACTION FAILED: ${fn}() found $n times" >&2; return 1; fi
    sed -n "/^${fn}() {\$/,/^}\$/p" "$f" >> "$dest"
  done
  cat >> "$dest" <<'STUB'
getprop() { [ "$1" = persist.sys.timezone ] && printf '%s\n' "$TZVAL"; }
STUB
}

# suite <roamd> <shell> [quiet] -> 0 iff every check holds under that shell
suite() {
  local sut="$1" sh="$2" quiet="${3:-}" p=0 x=0
  local lib="$W/lib.$$.sh" logf="$W/log.$$" ud="$W/ud.$$" files pre src
  ok() { p=$((p+1)); [ -n "$quiet" ] || printf '  ok   [%s] %s\n' "$sh" "$1"; }
  no() { x=$((x+1)); printf '  FAIL [%s] %s\n' "$sh" "$1"; }
  rm -rf "$ud"; files="$ud/com.nowhere.chooser/files"; mkdir -p "$files"
  : > "$logf"
  if ! extract "$sut" "$lib"; then no "extraction"; return 1; fi

  cap() { TZVAL="$1" LOG="$logf" "$sh" -c '. "$1"; tz_seal_capture "$2"' x "$lib" "$ud"; }
  surf() { LOG="$logf" "$sh" -c '. "$1"; tz_surface "$2" "$3"' x "$lib" "$ud" "$files/prefs.out"; }

  # capture: written
  local z
  for z in Europe/Berlin America/Argentina/Buenos_Aires Etc/GMT+5 Etc/GMT-5 UTC \
           "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"; do
    printf 'Asia/Tokyo\n' > "$files/nowhere-lasttz"
    cap "$z"
    if [ "$(cat "$files/nowhere-lasttz" 2>/dev/null)" = "$z" ]; then ok "captured ${#z}-char zone"; else no "valid zone (${#z} chars) not written"; fi
  done
  # capture: a bad read REMOVES a stale file
  local bad
  for bad in "" "../x" "Europe/../x" "Europe/Ber lin" "Europe//x" "Europe/" "/Europe/Berlin" \
             "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"; do
    printf 'Asia/Tokyo\n' > "$files/nowhere-lasttz"
    cap "$bad"
    if [ ! -e "$files/nowhere-lasttz" ]; then ok "bad read (${#bad} chars) removed the file"; else no "bad read (${#bad} chars) kept: $(cat "$files/nowhere-lasttz")"; fi
  done
  # no chooser dir: nothing created
  local nod="$W/nod.$$"; rm -rf "$nod"; mkdir -p "$nod"
  TZVAL=Europe/Berlin LOG="$logf" "$sh" -c '. "$1"; tz_seal_capture "$2"' x "$lib" "$nod"
  if [ -z "$(ls -A "$nod")" ]; then ok "no chooser dir -> nothing created"; else no "created files without a chooser dir"; fi
  rm -rf "$nod"
  # the log never names a zone (coarse location)
cap Europe/Berlin; cap "Europe/Ber lin"
  src=$(grep -c 'Berlin\|Ber lin' "$logf")
  if [ "$src" = 0 ]; then ok "log names no zone"; else no "log names a zone"; fi

  # surface
  printf 'tz=\nlocale=en-US\n' > "$files/prefs.out"; printf 'netloc=1\n' > "$files/nowhere-prefs"
  cp "$files/nowhere-prefs" "$W/prefs.ref.$$"
  printf 'Europe/Berlin\n' > "$files/nowhere-lasttz"
  surf
  if [ "$(cat "$files/prefs.out")" = "$(printf 'tz=\nlocale=en-US\nlasttz=Europe/Berlin')" ]; then ok "valid file -> lasttz= appended, old lines kept"; else no "surface: $(cat "$files/prefs.out")"; fi
  printf 'locale=en-US' > "$files/prefs.out"; surf
  if [ "$(cat "$files/prefs.out")" = "$(printf 'locale=en-US\nlasttz=Europe/Berlin')" ]; then ok "no trailing newline -> own line"; else no "no-newline surface: $(cat "$files/prefs.out")"; fi
  : > "$files/prefs.out"; surf
  if [ "$(cat "$files/prefs.out")" = "lasttz=Europe/Berlin" ]; then ok "empty prefs.out -> exactly lasttz="; else no "empty surface: $(cat "$files/prefs.out")"; fi
  local junk
  for junk in "../x" "Europe/Ber lin" "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"; do
    printf 'tz=\nlocale=en-US\n' > "$files/prefs.out"; printf '%s\n' "$junk" > "$files/nowhere-lasttz"
    surf
    if [ "$(cat "$files/prefs.out")" = "$(printf 'tz=\nlocale=en-US')" ]; then ok "malformed file (${#junk} chars) not surfaced"; else no "malformed surfaced: $(cat "$files/prefs.out")"; fi
  done
  printf 'tz=\n' > "$files/prefs.out"; rm -f "$files/nowhere-lasttz"; surf
  if [ "$(cat "$files/prefs.out")" = "tz=" ]; then ok "no file -> prefs.out unchanged"; else no "no-file surface changed prefs.out"; fi
  if cmp -s "$files/nowhere-prefs" "$W/prefs.ref.$$"; then ok "nowhere-prefs never touched"; else no "nowhere-prefs changed"; fi
  src=$(grep -c 'lasttz' "$files/nowhere-prefs")
  if [ "$src" = 0 ]; then ok "nowhere-prefs holds no lasttz"; else no "nowhere-prefs holds lasttz"; fi

  # T1 (NWP-20270103-07): the surface's outcome table. Each first line, crossed with prefs.out ending with and without a
  # newline: the bytes of prefs.out and the log line, date fixed. The 81- and 65-byte lines are refused whole now; head
  # cut the 81-byte one to 80 before, and tz_zone_ok's 64-character limit refused both then too. The NUL cases are
  # written straight to disk (a shell variable drops NUL bytes). head counted a NUL toward its 80 bytes and $(...) then
  # dropped it, so 80 NULs and "UTC" were refused and 78 NULs and "UTC" surfaced "UT": dd's 80 bytes keep that boundary.
  # When origin/main's roamd is readable, each case also equals what origin/main's tz_surface writes and logs.
  local a64 l81 l65 tf tp twant tlog tl bf="$W/t1.body.$$"
  a64=$(printf '%64s' '' | tr ' ' A); l81="Europe/$(printf '%74s' '' | tr ' ' B)"; l65="${a64}A"
  surfd() { LOG="$logf" "$sh" -c '. "$1"; date() { echo D; }; tz_surface "$2" "$3"' x "${2:-$lib}" "$ud" "$files/prefs.out" 2>/dev/null; }
  nuls() { printf "%0${1}d" 0 | tr 0 '\000'; }
  t1f() {  # t1f <label> <appended line or -> : the lasttz bytes are already in $bf
    local lab="$1" add="$2" pre
    for pre in 'tz=\nlocale=en-US\n' 'tz=\nlocale=en-US'; do
      printf "$pre" > "$files/prefs.out"; cp "$bf" "$files/nowhere-lasttz"; : > "$logf"
      surfd
      if [ "$add" = - ]; then printf "$pre" > "$W/t1.want.$$"; tl='[roamd] lasttz: capture is malformed -- not surfaced D'
      else printf 'tz=\nlocale=en-US\n%s\n' "$add" > "$W/t1.want.$$"; tl=""; fi
      if cmp -s "$files/prefs.out" "$W/t1.want.$$"; then ok "T1 $lab, prefs.out '$pre': bytes"; else no "T1 $lab, prefs.out '$pre': got $(od -c "$files/prefs.out" | head -3)"; fi
      if [ "$(cat "$logf")" = "$tl" ]; then ok "T1 $lab, prefs.out '$pre': log"; else no "T1 $lab, prefs.out '$pre': log '$(cat "$logf")'"; fi
      [ -n "$REFLIB" ] || continue
      cp "$files/prefs.out" "$W/t1.got.$$"; cp "$logf" "$W/t1.gotlog.$$"
      printf "$pre" > "$files/prefs.out"; cp "$bf" "$files/nowhere-lasttz"; : > "$logf"
      surfd x "$REFLIB"
      if cmp -s "$files/prefs.out" "$W/t1.got.$$" && cmp -s "$logf" "$W/t1.gotlog.$$"; then ok "T1 $lab, prefs.out '$pre': equals origin/main"
      else no "T1 $lab, prefs.out '$pre': differs from origin/main's tz_surface"; fi
    done
  }
  t1() { printf '%s' "$2" > "$bf"; t1f "$1" "$3"; }
  t1 "a valid zone" $'Europe/Berlin\n' lasttz=Europe/Berlin
  t1 "a 64-byte zone" "$a64"$'\n' "lasttz=$a64"
  t1 "an 81-byte first line" "$l81"$'\n' -
  t1 "a 65-byte first line" "$l65"$'\n' -
  t1 "an empty file" '' -
  t1 "a file with no newline" 'Europe/Berlin' lasttz=Europe/Berlin
  t1 "a two-line file" $'Europe/Berlin\nAsia/Tokyo\n' lasttz=Europe/Berlin
  t1 "a two-line file, a bad first line" $'../x\nAsia/Tokyo\n' -
  { nuls 80; printf 'UTC\n'; } > "$bf"; t1f "80 NULs, then UTC" -
  { nuls 78; printf 'UTC\n'; } > "$bf"; t1f "78 NULs, then UTC" lasttz=UT
  { nuls 20; printf 'Europe/Paris%s\n' "$(printf '%60s' '' | tr ' ' A)"; } > "$bf"
  t1f "20 NULs, then a 72-byte zone" "lasttz=Europe/Paris$(printf '%48s' '' | tr ' ' A)"
  { printf 'U'; nuls 1; printf 'TC\n'; } > "$bf"; t1f "a NUL inside UTC" lasttz=UTC
  { printf 'UTC'; nuls 1; } > "$bf"; t1f "UTC, a NUL, no newline" lasttz=UTC
  { printf 'Europe/Berlin\n'; nuls 90; printf 'Asia/Tokyo\n'; } > "$bf"; t1f "NULs after the first line" lasttz=Europe/Berlin
  # A large second line (reviewer finding RF-003): the read stops at 80 bytes. 32 MiB after "UTC" and a newline, read
  # with the shell's memory held to 24 MiB: head wrote lasttz=UTC there, and a read that holds more than the first 80
  # bytes cannot.
  { printf 'UTC\n'; head -c 33554432 /dev/zero | tr '\0' A; } > "$bf"
  printf 'tz=\n' > "$files/prefs.out"; cp "$bf" "$files/nowhere-lasttz"; : > "$logf"
  ( ulimit -v 24576; surfd )
  printf 'tz=\nlasttz=UTC\n' > "$W/t1.want.$$"
  if cmp -s "$files/prefs.out" "$W/t1.want.$$"; then ok "T1 32 MiB after the first line, memory held to 24 MiB: lasttz=UTC"
  else no "T1 32 MiB after the first line, memory held to 24 MiB: got $(head -c 200 "$files/prefs.out" | od -c | head -3)"; fi
  rm -f "$files/nowhere-lasttz"
  rm -f "$W/t1.want.$$" "$W/t1.got.$$" "$W/t1.gotlog.$$"

  # T2 (NWP-20270103-07): tz_surface starts no head, at most one tail and one dd. head, tail, cat, printf and dd count
  # each call. Under mksh (the device's shell) a zone and a newline, and an over-long first line, start no reader at
  # all: no head and no dd (reviewer finding RF-004).
  local cl="$W/count-lib.$$.sh" cnt="$W/count.$$" w c body
  { cat "$lib"
    for w in head tail cat printf dd; do printf '%s() { echo %s >> "$CNT"; command %s "$@"; }\n' "$w" "$w" "$w"; done
  } > "$cl"
  for body in $'Europe/Berlin\n' "$l81"$'\n' 'Europe/Berlin' NUL; do
    printf 'tz=\n' > "$files/prefs.out"; : > "$cnt"
    if [ "$body" = NUL ]; then { nuls 78; printf 'UTC\n'; } > "$files/nowhere-lasttz"; else printf '%s' "$body" > "$files/nowhere-lasttz"; fi
    CNT="$cnt" LOG="$logf" "$sh" -c '. "$1"; tz_surface "$2" "$3"' x "$cl" "$ud" "$files/prefs.out" 2>/dev/null
    c=$(grep -c '^head$' "$cnt"); if [ "$c" = 0 ]; then ok "T2 ${#body}-byte file: no head"; else no "T2 ${#body}-byte file: $c head"; fi
    c=$(grep -c '^tail$' "$cnt"); if [ "$c" -le 1 ]; then ok "T2 ${#body}-byte file: at most one tail"; else no "T2 ${#body}-byte file: $c tail"; fi
    c=$(grep -c '^dd$' "$cnt"); if [ "$c" -le 1 ]; then ok "T2 ${#body}-byte file: at most one dd"; else no "T2 ${#body}-byte file: $c dd"; fi
    case "$sh:$body" in
      *mksh:*$'\n')
        if [ "$c" = 0 ]; then ok "T2 ${#body}-byte file, mksh: no dd"; else no "T2 ${#body}-byte file, mksh: $c dd"; fi ;;
    esac
  done
  rm -f "$cl" "$cnt" "$bf"

  # source checks
  local outarm tzl al sf cpl btl
  outarm=$(awk '/^  out\)$/{f=1} f{print} f&&/^    ;;$/{exit}' "$sut")
  tzl=$(printf '%s\n' "$outarm" | grep -n 'tz_seal_capture "\$USERDIR"' | head -1 | cut -d: -f1)
  al=$(printf '%s\n' "$outarm" | grep -n 'aod_seal_capture "\$USERDIR"' | head -1 | cut -d: -f1)
  if [ -n "$tzl" ] && [ -n "$al" ] && [ "$tzl" -gt "$al" ]; then ok "out calls tz_seal_capture after aod_seal_capture"; else no "out does not call tz_seal_capture after aod_seal_capture"; fi
  sf=$(grep -n '^ *tz_surface "\$USERDIR" "\$STATE/prefs.out"' "$sut" | cut -d: -f1)
  cpl=$(grep -n '&& cp "\$USERDIR/com.nowhere.chooser/files/nowhere-prefs" "\$STATE/prefs.out"' "$sut" | head -1 | cut -d: -f1)
  # NWP-20261211-05: bt_reset runs as a background job of the sign-in tail; its join (the wait on its pid) is the anchor.
  btl=$(grep -n 'wait "\$_btpid"' "$sut" | head -1 | cut -d: -f1)
  if [ -n "$sf" ] && [ -n "$cpl" ] && [ -n "$btl" ] && [ "$sf" -gt "$cpl" ] && [ "$sf" -lt "$btl" ] && [ "$(printf '%s\n' "$sf" | wc -l)" = 1 ]; then
    ok "roam-in calls tz_surface once, after the prefs.out copy"; else no "tz_surface call missing, repeated or misplaced (call '$sf', copy '$cpl', bt join '$btl')"; fi
  src=$(sed -n '/^tz_seal_capture() {$/,/^}$/p; /^tz_surface() {$/,/^}$/p' "$sut" | grep -c '>>* *"[^"]*nowhere-prefs')
  if [ "$src" = 0 ]; then ok "no function writes nowhere-prefs"; else no "a function writes nowhere-prefs"; fi

  rm -rf "$ud" "$lib" "$logf" "$W/prefs.ref.$$"
  [ -n "$quiet" ] || printf '  [%s] (%d ok, %d failed)\n' "$sh" "$p" "$x"
  [ "$x" = 0 ]
}

# T1's reference: origin/main's tz_surface, when its roamd is readable. Without it T1 checks the frozen bytes only.
REFLIB=""
if git -C "$(dirname "$0")" show origin/main:core/vendor-common/bin/nowhere_roamd.sh > "$W/ref-roamd.sh" 2>/dev/null \
   && [ -s "$W/ref-roamd.sh" ] && extract "$W/ref-roamd.sh" "$W/ref-lib.sh" 2>/dev/null; then
  REFLIB="$W/ref-lib.sh"; echo "T1 reference: origin/main's tz_surface"
else
  echo "T1 reference: origin/main is not readable -- T1 checks the frozen bytes only"
fi

RC=0
for s in $SHELLS; do
  echo "== as committed [$s] =="
  suite "$SUT" "$s" || RC=1
done
if [ "$MUTATE" = no ]; then echo; [ "$RC" = 0 ] && echo "suite passed" || echo "suite FAILED"; exit $RC; fi
[ "$RC" = 0 ] || { echo; echo "suite already failing -- fix that before mutating"; exit $RC; }

echo; echo "== mutations (each MUST be convicted under every shell) =="
MRC=0
# A mutant that did not apply is not evidence: it must exist, be non-empty and differ from the source.
apply_mut() {  # $1 dest, $2 sed expr
  sed "$2" "$SUT" > "$1" 2>/dev/null || return 1
  [ -s "$1" ] || return 1
  ! cmp -s "$1" "$SUT"
}
mutant() {  # $1 label, $2 sed expr
  local m sh; m=$(mktemp -p "$W")
  if ! apply_mut "$m" "$2"; then
    printf '  ⚠ NOT APPLIED  %s -- sed failed or changed nothing; NOT a conviction\n' "$1"; MRC=1; rm -f "$m"; return
  fi
  for sh in $SHELLS; do
    if suite "$m" "$sh" quiet >/dev/null; then printf '  ⚠ SURVIVED  %s [%s]\n' "$1" "$sh"; MRC=1; else printf '  convicted   %s [%s]\n' "$1" "$sh"; fi
  done
  rm -f "$m"
}
mutant "Z1 a bad read keeps the old file" \
  's#rm -f "\$_out" "\$_out.tmp" 2>/dev/null#:#'
mutant "Z2 the pattern accepts '..'" \
  's#\*\[!A-Za-z0-9_+/-\]\*#*[!A-Za-z0-9_+/.-]*#'
mutant "Z3 lasttz= written into nowhere-prefs" \
  's#>> "\$_p" 2>>#>> "$1/com.nowhere.chooser/files/nowhere-prefs" 2>>#'
mutant "Z4 the call in out removed" \
  '/^    tz_seal_capture "\$USERDIR"/d'
mutant "Z5 tz_surface skips the check" \
  's#tz_zone_ok "\$_z" || {#true || {#'
# NWP-20270103-07
mutant "P5 tz_surface accepts an over-long first line" \
  's|^  _z=${_z%%"\$_nl"\*}$|&; _z=${_z%"${_z#????????????????????????????????????????????????????????????????}"}|'
mutant "P6 head back in tz_surface" \
  's#^    \*) _z=$(dd if="\$_f" bs=80 count=1 2>/dev/null) ;;$#    *) _z=$(head -n 1 "$_f" 2>/dev/null | head -c 80) ;;#'
mutant "P7 the read is not bounded" \
  's#^    \*) _z=$(dd if="\$_f" bs=80 count=1 2>/dev/null) ;;$#    *) _z=$(cat "$_f" 2>/dev/null) ;;#'
mutant "P8 the 80-byte bound widened" \
  's#dd if="\$_f" bs=80 count=1#dd if="$_f" bs=81 count=1#'
# RF-004: the builtin read runs on mksh only, so these new passes run under mksh only (AGENTS.md: mutate under the
# device shell). Under another shell the mutant is the same program.
mutant_mksh() {  # $1 label, $2 sed expr
  local m sh; m=$(mktemp -p "$W")
  if ! apply_mut "$m" "$2"; then
    printf '  ⚠ NOT APPLIED  %s -- sed failed or changed nothing; NOT a conviction\n' "$1"; MRC=1; rm -f "$m"; return
  fi
  for sh in $SHELLS; do
    case "$sh" in *mksh) ;; *) continue ;; esac
    if suite "$m" "$sh" quiet >/dev/null; then printf '  ⚠ SURVIVED  %s [%s]\n' "$1" "$sh"; MRC=1; else printf '  convicted   %s [%s]\n' "$1" "$sh"; fi
  done
  rm -f "$m"
}
case " $SHELLS " in *mksh*) ;; *) echo "  ⚠ no mksh -- P9 to P11 cannot run"; MRC=1 ;; esac
mutant_mksh "P9 mksh reads with dd again" \
  's#^  case "\${KSH_VERSION-}" in \*MIRBSD\*) IFS= read -r -N 80 _z < "\$_f" 2>/dev/null ;; esac$#  :#'
mutant_mksh "P10 an 80-byte builtin text goes to dd" \
  '/^    ?\{80\}) ;;$/d'
mutant_mksh "P11 the builtin text is used with no newline" \
  's#^    \*) _z=$(dd if="\$_f" bs=80 count=1 2>/dev/null) ;;$#    *) [ -n "$_z" ] || _z=$(dd if="$_f" bs=80 count=1 2>/dev/null) ;;#'
echo; [ "$MRC" = 0 ] && echo "all mutations convicted" || echo "⚠ a mutation survived or did not apply"
exit $MRC
