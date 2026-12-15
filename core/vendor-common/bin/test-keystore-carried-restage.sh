#!/usr/bin/env bash
# test-keystore-carried-restage.sh [<nowhere_roamd.sh>] [--mutate] -- the carried copy of a restored Keystore bundle and its
# re-stage after an on-demand app's data lands (NWP-20261215-05).
#
# WHY THIS IS COMMITTED. keystore2 reads a staged bundle once. An on-demand app that gmscompat starts at install reads it
# on empty data, mints fresh keys over the carried ones, and the data copied in afterwards no longer opens (frankel
# 0.5.64, 2026-12-12: VERIFICATION_FAILED, the apps signed out). keystore_register and keystore_register_all now keep a
# copy in keystore-in/<uid>/.carried (ks_carry_copy), and odrestore stages it again once this run copied the data in
# (ks_restage). This lifts keystore_unit, keystore_register_all, keystore_register, ks_in_dir, ks_carry_copy and
# ks_restage out of roamd BY NAME and runs the real bodies against a temp root with pm, chown, restorecon and chmod
# stubbed, under every shell found (mksh is the device's /system/bin/sh). It also pins odrestore's call: once, after
# keystore_register, only when odn > 0, and before the reply's unblock.
#
#   bash test-keystore-carried-restage.sh               # the cases, under every shell found
#   bash test-keystore-carried-restage.sh --mutate      # ... plus mutations that must each CONVICT, per shell
set -uo pipefail

MUTATE=no; SUT=""; ONLY=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; --shell=*) ONLY="${a#--shell=}" ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

if [ -n "$ONLY" ]; then
  command -v "$ONLY" >/dev/null 2>&1 || { echo "no such shell: $ONLY" >&2; exit 2; }
  SHELLS="$ONLY"
else
  SHELLS="bash sh"
  for s in mksh dash; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
fi

PASS=0; FAIL=0; SH=""
ok(){ PASS=$((PASS+1)); printf '  ok    [%s] %s\n' "$SH" "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  [%s] %s\n' "$SH" "$1"; }
is(){ [ "$2" = "$3" ] && ok "$1" || no "$1 -- got [$2], want [$3]"; }

FUNCS=""
for fn in keystore_unit keystore_register_all keystore_register ks_in_dir ks_carry_copy ks_restage; do
  body=$(sed -n "/^$fn() {\$/,/^}\$/p" "$SUT")
  case "$body" in
    "$fn() {"*) FUNCS="$FUNCS$body"$'\n' ;;
    *) echo "EXTRACTION FAILED -- $fn not found in $SUT" >&2; exit 2 ;;
  esac
done
REWRITTEN=$(printf "%s\n" "$FUNCS" \
  | sed -e 's#/data/nowhere/unit-id#$T/nowhere/unit-id#g' -e 's#/data/misc/keystore#$T/keystore#g')
changed=$(diff <(printf '%s\n' "$FUNCS") <(printf '%s\n' "$REWRITTEN") | grep -c '^>')
[ "$changed" = 4 ] || { echo "EXTRACTION FAILED -- path rewrite changed $changed lines, want 4 ($SUT)" >&2; exit 2; }

# run <pm fixture> <body> -> the body's stdout; $T is the temp root, user 10, KS_IN=$T/in.
run(){
  local T; T=$(mktemp -d -p "$W")
  mkdir -p "$T/nowhere" "$T/keystore/nowhere-import" "$T/in/10"
  printf '%b' "$1" > "$T/fixture"
  {
    echo "T='$T'; LOG=\"\$T/log\"; uid=10; : > \"\$LOG\""
    echo 'KS_MAP=$T/nowhere/keystore-map; KS_IN=$T/in; KS_IMPORT=$T/keystore/nowhere-import'
    echo 'KS_UNIT=$T/keystore/nowhere-unit-id'
    echo 'pm(){ cat "$T/fixture"; }; chown(){ :; }; restorecon(){ :; }; chmod(){ :; }'
    printf '%s\n' "$REWRITTEN"
    echo "$2"
  } > "$T/run.sh"
  "$SH" "$T/run.sh" 2>/dev/null
  rm -rf "$T"
}
FIX='package:com.ex.a uid:1010001\npackage:com.ex.b uid:1010002\n'
NL='
'

cases(){
echo "== keystore_register keeps a carried copy, then stages =="
OUT=$(run "$FIX" 'printf "v1\nunit\tU\nkey\t1\tAA\n" > $KS_IN/10/com.ex.a.keys
  keystore_register com.ex.a; echo "rc=$?"
  echo "imp=$(cat $KS_IMPORT/1010001.keys | tr "\n" "|")"; echo "car=$(cat $KS_IN/10/.carried/com.ex.a.keys 2>&1 | tr "\n" "|")"
  echo "in=$(ls $KS_IN/10 | tr "\n" " ")"; echo "glob=$(for f in $KS_IN/10/*.keys; do [ -e "$f" ] && echo "$f"; done | wc -l | tr -d " ")"')
case "$OUT" in *"rc=0"*) ok "C1 registers (rc 0)" ;; *) no "C1 registers -- $OUT" ;; esac
case "$OUT" in *"imp=v1|unit	U|key	1	AA|"*) ok "C1 the bundle is staged at its namespace" ;; *) no "C1 the bundle is staged -- $OUT" ;; esac
case "$OUT" in *"car=v1|unit	U|key	1	AA|"*) ok "C1 an identical copy waits in keystore-in/10/.carried" ;; *) no "C1 the carried copy -- $OUT" ;; esac
case "$OUT" in *"in=${NL}"*|*"in= "*|*"in=") ok "C1 no bundle is left in keystore-in/10's listing" ;; *) no "C1 keystore-in/10's listing -- $OUT" ;; esac
case "$OUT" in *"glob=0"*) ok "C1 a *.keys glob over keystore-in/10 does not see the carried copy" ;; *) no "C1 the glob -- $OUT" ;; esac

echo "== the grant sweep keeps a copy of every bundle it stages =="
OUT=$(run "$FIX" 'echo A > $KS_IN/10/com.ex.a.keys; echo B > $KS_IN/10/com.ex.b.keys
  keystore_register_all grant
  echo "imp=$(ls $KS_IMPORT | tr "\n" " ")"; echo "car=$(ls $KS_IN/10/.carried | tr "\n" " ")"
  echo "a=$(cat $KS_IN/10/.carried/com.ex.a.keys) b=$(cat $KS_IN/10/.carried/com.ex.b.keys)"')
case "$OUT" in *"imp=1010001.keys 1010002.keys "*) ok "C2 both bundles staged" ;; *) no "C2 both staged -- $OUT" ;; esac
case "$OUT" in *"car=com.ex.a.keys com.ex.b.keys "*) ok "C2 both copies kept" ;; *) no "C2 both copies kept -- $OUT" ;; esac
case "$OUT" in *"a=A b=B"*) ok "C2 each copy holds its own bundle" ;; *) no "C2 each copy -- $OUT" ;; esac
OUT=$(run "$FIX" 'keystore_register_all grant; echo "car=$([ -e $KS_IN/10/.carried ] && echo yes || echo no)"')
is "C2b no bundle: no carried dir is made" "$OUT" "car=no"

echo "== ks_restage: the early start consumed the bundle =="
OUT=$(run "$FIX" 'mkdir -p $KS_IN/10/.carried; echo FULL > $KS_IN/10/.carried/com.ex.a.keys
  ks_restage com.ex.a 1010001; echo "rc=$?"
  echo "imp=$(cat $KS_IMPORT/1010001.keys 2>&1)"; echo "car=$([ -e $KS_IN/10/.carried/com.ex.a.keys ] && echo kept || echo gone)"
  grep -c "re-staged the carried bundle after the app.s data landed (it was consumed) (NWP-20261215-05)" $LOG; grep -c "com.ex.a\|1010001" $LOG')
is "C3 consumed: re-staged, copy gone, one line naming no package or ns" "$OUT" $'rc=0\nimp=FULL\ncar=gone\n1\n0'

echo "== ks_restage: the bundle is still pending (or partly consumed) =="
OUT=$(run "$FIX" 'mkdir -p $KS_IN/10/.carried; echo FULL > $KS_IN/10/.carried/com.ex.a.keys; echo PART > $KS_IMPORT/1010001.keys
  ks_restage com.ex.a 1010001; echo "imp=$(cat $KS_IMPORT/1010001.keys)"; grep -c "(it was pending)" $LOG')
is "C4 pending: the staged file is the whole carried bundle again" "$OUT" $'imp=FULL\n1'

echo "== ks_restage: once per package per session =="
OUT=$(run "$FIX" 'mkdir -p $KS_IN/10/.carried; echo FULL > $KS_IN/10/.carried/com.ex.a.keys
  ks_restage com.ex.a 1010001; rm -f $KS_IMPORT/1010001.keys; ks_restage com.ex.a 1010001
  echo "imp=$([ -e $KS_IMPORT/1010001.keys ] && echo staged || echo none)"; grep -c "re-staged" $LOG')
is "C5 a second call (an update's RESTORE-ODDATA) stages nothing" "$OUT" $'imp=none\n1'

echo "== ks_restage: no copy, another package's copy, another user's copy =="
OUT=$(run "$FIX" 'ks_restage com.ex.a 1010001; echo "rc=$? n=$(ls $KS_IMPORT | wc -l | tr -d " ") log=$(wc -l < $LOG | tr -d " ")"')
is "C6 no carried copy: nothing staged, nothing logged" "$OUT" "rc=0 n=0 log=0"
OUT=$(run "$FIX" 'mkdir -p $KS_IN/10/.carried; echo B > $KS_IN/10/.carried/com.ex.b.keys
  ks_restage com.ex.a 1010001; echo "n=$(ls $KS_IMPORT | wc -l | tr -d " ") b=$(cat $KS_IN/10/.carried/com.ex.b.keys)"')
is "C6b another package's copy is not used" "$OUT" "n=0 b=B"
OUT=$(run "$FIX" 'mkdir -p $KS_IN/11/.carried; echo X > $KS_IN/11/.carried/com.ex.a.keys
  ks_restage com.ex.a 1010001; echo "n=$(ls $KS_IMPORT | wc -l | tr -d " ") x=$(cat $KS_IN/11/.carried/com.ex.a.keys)"')
is "C6c user 11's copy is never staged for user 10" "$OUT" "n=0 x=X"

echo "== ks_restage: a namespace that is not all digits =="
OUT=$(run "$FIX" 'mkdir -p $KS_IN/10/.carried; echo FULL > $KS_IN/10/.carried/com.ex.a.keys
  ks_restage com.ex.a ""; ks_restage com.ex.a "10100x1"
  echo "n=$(ls $KS_IMPORT | wc -l | tr -d " ") car=$(cat $KS_IN/10/.carried/com.ex.a.keys)"; grep -c "re-stage skipped: no namespace" $LOG')
is "C7 a bad namespace: nothing staged, the copy kept, skipped logged" "$OUT" $'n=0 car=FULL\n2'

echo "== ks_restage: a symbolic link is not followed =="
OUT=$(run "$FIX" 'mkdir -p $KS_IN/10/.carried; echo SECRET > $T/elsewhere; ln -s $T/elsewhere $KS_IN/10/.carried/com.ex.a.keys
  ks_restage com.ex.a 1010001; echo "n=$(ls $KS_IMPORT | wc -l | tr -d " ")"')
is "C8 a linked copy: nothing staged" "$OUT" "n=0"

echo "== ks_restage: a failed copy keeps the carried copy =="
OUT=$(run "$FIX" 'mkdir -p $KS_IN/10/.carried; echo FULL > $KS_IN/10/.carried/com.ex.a.keys; cp(){ return 1; }
  ks_restage com.ex.a 1010001; echo "car=$(cat $KS_IN/10/.carried/com.ex.a.keys)"; grep -c "re-stage FAILED (it was consumed)" $LOG')
is "C9 cp fails: the copy is kept, FAILED logged" "$OUT" $'car=FULL\n1'

echo "== ks_carry_copy: a failed copy still stages, and says so =="
OUT=$(run "$FIX" 'cp(){ return 1; }; echo A > $KS_IN/10/com.ex.a.keys
  keystore_register com.ex.a; echo "imp=$(cat $KS_IMPORT/1010001.keys)"; grep -c "keystore carried copy FAILED for 1 bundle(s)" $LOG; grep -c "com.ex.a.*carried\|carried.*com.ex.a" $LOG')
is "C10 the carry still lands; the failure is counted, unnamed" "$OUT" $'imp=A\n1\n0'
}

# odrestore's call, read from the source: once, right after keystore_register, guarded by odn > 0, before od_unblock_app.
pins(){
  SH=pin
  local arm call n
  arm=$(sed -n '/^  odrestore)$/,/^    ;;$/p' "$SUT")
  [ -n "$arm" ] || { no "P0 the odrestore arm is not found"; return; }
  call='      [ "$odn" -gt 0 ] && ks_restage "$pkg" "$_odns"   # NWP-20261215-05: the carried keys again, now that the data is in'
  n=$(printf '%s\n' "$arm" | grep -cxF -- "$call")
  is "P1 odrestore calls ks_restage once, guarded by odn > 0" "$n" 1
  n=$(printf '%s\n' "$arm" | grep -n -xF -- "$call" | cut -d: -f1)
  local kr; kr=$(printf '%s\n' "$arm" | grep -n -xF -- '      keystore_register "$pkg" "$_odns"' | cut -d: -f1)
  [ -n "$n" ] && [ -n "$kr" ] && [ "$n" = $((kr + 1)) ] && ok "P2 it is the line right after keystore_register" || no "P2 not right after keystore_register ($kr, $n)"
  local ub; ub=$(printf '%s\n' "$arm" | grep -n 'od_unblock_app "\$pkg"' | head -1 | cut -d: -f1)
  [ -n "$n" ] && [ -n "$ub" ] && [ "$n" -lt "$ub" ] && ok "P3 it runs before the first od_unblock_app" || no "P3 not before od_unblock_app ($n, $ub)"
  n=$(grep -c 'ks_restage "' "$SUT"); is "P4 nothing else calls ks_restage" "$n" 1
}

echo "shells: $SHELLS"
for SH in $SHELLS; do echo "#### shell: $SH"; cases; done
pins
SH=mutate

if [ "$MUTATE" = yes ]; then
  echo
  echo "== mutations (each MUST be convicted) =="
  M=$(mktemp -d -p "$W")
  mutate(){
    if ! sed "$2" "$SUT" > "$M/m.sh" 2>"$M/err"; then no "MUTATION BROKEN (sed): $1"; return; fi
    if cmp -s "$SUT" "$M/m.sh"; then no "MUTATION INERT: $1"; return; fi
    local s1 out rc
    for s1 in $SHELLS; do
      out=$(bash "$0" "$M/m.sh" --shell="$s1" 2>&1); rc=$?
      case "$rc:$out" in
        0:*) no "NOT CONVICTED [$s1]: $1 -- suite passes on broken code" ;;
        1:*"  FAIL  ["*) ok "convicted [$s1]: $1" ;;
        *) no "HARNESS ERROR (rc=$rc) [$s1], not a conviction: $1" ;;
      esac
    done
  }
  mutate "M1 the carried copy is not removed (an update re-stages over rotated keys)" \
         's#^    rm -f "\$_rc" 2>>"\$LOG"$#    :#'
  mutate "M2 a consumed bundle is not re-staged (only a pending one)" \
         's#^  \[ -f "\$KS_IMPORT/\$_rn\.keys" \] || _rs=consumed$#  [ -f "$KS_IMPORT/$_rn.keys" ] || return 0#'
  mutate "M3 the single register keeps no copy" \
         's#^    \[ "\$_kb" = batch \] || ks_carry_copy "\$_krd" "\$_krd/\$_p\.keys"#    :#'
  mutate "M4 the sweep keeps no copy" \
         's#^    \[ -e "\$_kaf" \] && ks_carry_copy "\$_kad" "\$_kad"/\*\.keys$#    :#'
  mutate "M5 the copy is a mv (the bundle leaves keystore-in before it is staged)" \
         's#cp -f "\$@" "\$_cd/\.carried/"#mv -f "$@" "$_cd/.carried/"#'
  mutate "M6 the re-stage reads every user's carried dir" \
         's#^  _rc="\$_rd/\.carried/\$_rp\.keys"$#  _rc=$(ls "$KS_IN"/*/.carried/"$_rp".keys 2>/dev/null | head -1)#'
  mutate "M7 a bad namespace is staged anyway" \
         "s#^    ''|\*\[!0-9\]\*)\$#    'NEVER')#"
  mutate "M8 the odn guard is dropped" \
         's#^      \[ "\$odn" -gt 0 \] && ks_restage#      ks_restage#'
  mutate "M9 the link guard is dropped" \
         's#^  \[ -f "\$_rc" \] && \[ ! -L "\$_rc" \] || return 0$#  [ -f "$_rc" ] || return 0#'
  mutate "M10 the re-stage line names the package" \
         's#(it was \$_rs) (NWP-20261215-05) \$(date)" >> "\$LOG"$#(it was $_rs) $_rp (NWP-20261215-05) $(date)" >> "$LOG"#'
  rm -rf "$M"
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
