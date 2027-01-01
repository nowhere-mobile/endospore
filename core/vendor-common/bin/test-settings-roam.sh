#!/usr/bin/env bash
# test-settings-roam.sh [--mutate] -- NWP-20261130-12 (Q012, #70): the curated settings allowlist, with eighteen rows:
# Secure sysui_qs_tiles, System screen_off_timeout (NWP-20261207-13, Q073) and sixteen public Secure rows with plain values
# (NWP-20261210-23). Roamd captures them at seal into the sibling file nowhere-settings-roam, and the chooser replays them
# through the live provider at sign-in.
#
# Three halves. The shell cases (S) run roamd's functions, extracted by anchor, under each shell found, with `settings`
# stubbed: the capture is shell, because only roamd runs at every seal. The Java cases (J) run SettingsRoam.java as is
# under javac (core/chooser/tests/settings-roam/). The chain cases (E, P) cross both halves. Source pins hold the wiring
# that neither half can run: ChooserActivity and SettingsRoamLive do not compile off the build host.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS.
#
#   bash test-settings-roam.sh            # the cases and the pins
#   bash test-settings-roam.sh --mutate   # ... plus broken copies that must each be CONVICTED by the case they name
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SRC="$ROOT/core/chooser/src/com/nowhere/chooser"
ROAMD="$ROOT/core/vendor-common/bin/nowhere_roamd.sh"
JSUT="$SRC/SettingsRoam.java"
CASES="$ROOT/core/chooser/tests/settings-roam/SettingsRoamCases.java"
LIST="$ROOT/core/vendor-common/etc/settings-roam.list"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
INNER='a,custom(com.x/.Outer$Tile),b'
# The architecture's set, 70 characters. P1 builds the expected table from it.
SET='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_./(),-$'
# The eighteen rows of the real list, in order, written out here (S4, S11, pin-list). Then the value S11 and E4 set for each.
ROWS18='secure sysui_qs_tiles tiles
system screen_off_timeout
secure accessibility_display_inversion_enabled
secure accessibility_display_daltonizer_enabled
secure accessibility_display_daltonizer
secure high_text_contrast_enabled
secure accessibility_captioning_enabled
secure accessibility_captioning_preset
secure accessibility_captioning_font_scale
secure night_display_auto_mode
secure night_display_custom_start_time
secure night_display_custom_end_time
secure long_press_timeout
secure show_ime_with_hard_keyboard
secure spell_checker_enabled
secure tts_default_rate
secure tts_default_pitch
secure camera_double_tap_power_gesture_disabled'
VALS18='wifi,cast 300000 1 1 12 0 1 -1 1.5 2 79200000 25200000 600 1 0 150 110 1'
# pin-deny: keys that never go on the list (identifiers, setup state, package-keyed values, the panel's own range, keys
# with their own path), then the patterns of the same classes and of the lock, biometric, doze and emergency rows.
DENY_KEYS='android_id user_setup_complete selected_spell_checker tts_default_synth tts_default_locale
accessibility_shortcut_target_service accessibility_button_targets night_display_color_temperature ui_night_mode
doze_always_on accessibility_enabled navigation_mode'
DENY_PATTERNS='enabled_* *_component *_components location_* always_on_vpn_* *lock* *biometric* *fingerprint* *face_unlock*
*doze* *emergency*'

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip." >&2
  exit 2
fi
# The cases run under every shell found (the device's /system/bin/sh is mksh); ROAM_SHELLS overrides.
SHELLS=""
if [ -n "${ROAM_SHELLS:-}" ]; then SHELLS="$ROAM_SHELLS"
else for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done; fi
[ -n "$SHELLS" ] || { echo "no shell found" >&2; exit 2; }
echo "shells:$SHELLS"

# --- the expected verdict table ------------------------------------------------------------------------------------
expected_table() {
  local i c v
  for ((i = 32; i <= 126; i++)); do
    printf -v c "\\$(printf '%03o' "$i")"
    v=0; case "$SET" in *"$c"*) v=1 ;; esac
    printf '%02x %s\n' "$i" "$v"
  done
  printf 'len8192 1\nlen8193 0\nempty 0\n'
}

# --- the shell half ------------------------------------------------------------------------------------------------
FNS="sroam_list_path sroam_row_ok sroam_tiles_valid sroam_record_line sroam_merge_tiles sroam_seal_capture sroam_surface"

# make_lib <roamd> <dest>: the functions by anchor, and the settings stub. Its directory holds <scope>.<key> files, an
# absent file reads as `null`, as `settings get` prints for a row never set, and each read is recorded. A marker file
# fail.<scope>.<key> makes that key's read fail: nothing printed, status 1 (NWP-20270107-28).
make_lib() {
  local f="$1" dest="$2" fn body
  : > "$dest"
  for fn in $FNS; do
    body=$(sed -n "/^$fn() {\$/,/^}\$/p" "$f")
    [ -n "$body" ] || { echo "FAIL EXTRACTION $fn is not in $f"; return 1; }
    printf '%s\n' "$body" >> "$dest"
  done
  cat >> "$dest" <<'EOS'
settings() {
  [ "$1" = get ] || return 1
  printf '%s %s %s\n' "$3" "$4" "$5" >> "$SETDIR/reads"
  [ ! -e "$SETDIR/fail.$4.$5" ] || return 1
  if [ -f "$SETDIR/$4.$5" ]; then cat "$SETDIR/$4.$5"; else echo null; fi
}
EOS
}

# shell_cases <lib> <shell>: prints `ok <id> [<shell>] ...` or `FAIL <id> [<shell>] ...`. Own temp dir under $W.
shell_cases() {
  local lib="$1" sh="$2" t ud rec sd lg pf got want x big
  t=$(mktemp -d -p "$W") || return 2
  ud="$t/user"; rec="$ud/com.nowhere.chooser/files/nowhere-settings-roam"; sd="$t/set"; lg="$t/roam.log"; pf="$t/prefs.out"

  fresh() { rm -rf "$ud" "$sd"; mkdir -p "$ud/com.nowhere.chooser/files" "$sd"; : > "$lg"; : > "$pf"; }
  setv() { printf '%s' "$2" > "$sd/$1"; }
  marked() { setv secure.nowhere_sroam_applied 1; }
  # sc [SROAM_LIST=<file>] fn args: one function call under the shell under test.
  sc() {
    local l="$LIST"
    case "$1" in SROAM_LIST=*) l=${1#SROAM_LIST=}; shift ;; esac
    LOG="$lg" SETDIR="$sd" SROAM_LIST="$l" "$sh" -c '. "$1"; shift; "$@"' x "$lib" "$@"
  }
  res() {  # res <id> <cond rc> <text>
    if [ "$2" = 0 ]; then printf 'ok %s [%s] %s\n' "$1" "$sh" "$3"; else printf 'FAIL %s [%s] %s\n' "$1" "$sh" "$3"; fi
  }
  eq() {  # eq <id> <got> <want> <text>
    if [ "$2" = "$3" ]; then res "$1" 0 "$4"; else res "$1" 1 "$4 (got '$2')"; fi
  }

  # S1: the capture writes the row.
  fresh; marked; setv secure.sysui_qs_tiles 'wifi,bt'
  sc sroam_seal_capture "$ud" 10
  eq S1 "$(cat "$rec" 2>/dev/null)" 'secure sysui_qs_tiles wifi,bt' "the capture writes the row"
  case "$(cat "$sd/reads" 2>/dev/null)" in *'10 secure sysui_qs_tiles'*) res S1 0 "the read is for the session's user" ;; *) res S1 1 "the read is not for the user" ;; esac
  [ ! -e "$rec.tmp" ]; res S1 $? "no .tmp stays"
  # S1d: the same with a $ in the class, over an old row.
  fresh; marked; setv secure.sysui_qs_tiles "$INNER"; printf 'secure sysui_qs_tiles old\n' > "$rec"
  sc sroam_seal_capture "$ud" 10
  eq S1d "$(cat "$rec")" "secure sysui_qs_tiles $INNER" "a \$ in the class is captured byte for byte"
  # S1m: a tile that still waits stays in the record (a custom tile is not dropped from storage).
  fresh; marked; setv secure.sysui_qs_tiles 'a,b'; setv secure.nowhere_sroam_tiles 'a,?custom(x/y),b'
  sc sroam_seal_capture "$ud" 10
  eq S1m "$(cat "$rec")" 'secure sysui_qs_tiles a,custom(x/y),b' "a waiting tile stays in the record, at its position"

  # S2: no marker, the record stays byte for byte.
  fresh; setv secure.sysui_qs_tiles 'default,list'; printf 'secure sysui_qs_tiles kept\nodd bytes\n' > "$rec"
  sc sroam_seal_capture "$ud" 10
  eq S2 "$(cat "$rec")" "$(printf 'secure sysui_qs_tiles kept\nodd bytes')" "no marker: the record stays byte for byte"
  x=$(cat "$lg"); case "$x" in *'not applied this session'*) res S2 0 "the keep is logged" ;; *) res S2 1 "the keep is not logged" ;; esac
  x=$(cat "$sd/reads"); case "$x" in *sysui_qs_tiles*) res S2 1 "the row was read before the apply" ;; *) res S2 0 "the row is not read" ;; esac

  # S3: null, empty and multi-line reads carry the old row.
  fresh; marked; printf 'secure sysui_qs_tiles old\n' > "$rec"
  sc sroam_seal_capture "$ud" 10
  eq S3 "$(cat "$rec")" 'secure sysui_qs_tiles old' "a null read carries the old row"
  fresh; marked; setv secure.sysui_qs_tiles ''; printf 'secure sysui_qs_tiles old\n' > "$rec"
  sc sroam_seal_capture "$ud" 10
  eq S3 "$(cat "$rec")" 'secure sysui_qs_tiles old' "an empty read carries the old row"
  fresh; marked; setv secure.sysui_qs_tiles "$(printf 'a\nb')"; printf 'secure sysui_qs_tiles old\n' > "$rec"
  sc sroam_seal_capture "$ud" 10
  eq S3 "$(cat "$rec")" 'secure sysui_qs_tiles old' "a multi-line read carries the old row"
  fresh; marked
  sc sroam_seal_capture "$ud" 10
  [ ! -e "$rec" ]; res S3 $? "no value and no record: no file"

  # S3f (NWP-20270107-28): a failed read of the waiting tiles carries the old row and is not counted as refused. An EMPTY
  # answer is what the chooser writes when no tile waits, so then the live row is stored.
  fresh; marked; setv secure.sysui_qs_tiles 'a,b'; setv secure.nowhere_sroam_tiles 'a,?custom(x/y),b'
  : > "$sd/fail.secure.nowhere_sroam_tiles"; printf 'secure sysui_qs_tiles a,custom(x/y),b\n' > "$rec"
  sc sroam_seal_capture "$ud" 10
  eq S3f "$(cat "$rec")" 'secure sysui_qs_tiles a,custom(x/y),b' "a failed read of the waiting tiles carries the old row"
  x=$(cat "$lg"); case "$x" in *'carried=1 refused=0'*) res S3f 0 "it counts as carried, not as refused" ;; *) res S3f 1 "the log lacks carried=1 refused=0" ;; esac
  fresh; marked; setv secure.sysui_qs_tiles 'a,b'; setv secure.nowhere_sroam_tiles ''
  printf 'secure sysui_qs_tiles a,custom(x/y),b\n' > "$rec"
  sc sroam_seal_capture "$ud" 10
  eq S3f "$(cat "$rec")" 'secure sysui_qs_tiles a,b' "an empty answer means that no tile waits"

  # S3r: a value outside the set or over the cap carries the old row and counts as refused.
  big=$(printf '%8193s' '' | tr ' ' a)
  for x in 'a b' 'a?b' "$big"; do
    fresh; marked; setv secure.sysui_qs_tiles "$x"; printf 'secure sysui_qs_tiles old\n' > "$rec"
    sc sroam_seal_capture "$ud" 10
    eq S3r "$(cat "$rec")" 'secure sysui_qs_tiles old' "a value outside the set carries the old row (length ${#x})"
    got=$(cat "$lg"); case "$got" in *'refused=1'*) res S3r 0 "refused is counted" ;; *) res S3r 1 "refused is not counted" ;; esac
  done

  # S4: the list gates which keys are read.
  local tl="$t/list" ofs
  { printf '# comment\nsecure on_list\nsecure bad-key\nglobal glob_key\nsecure odd_kind weird\nsystem also_on\n\nsecure extra tiles field\n'
    printf 'system last_row'; } > "$tl"
  fresh; marked; setv secure.on_list 'one two'; setv secure.off_list v; setv global.glob_key v; setv system.also_on 3; setv system.last_row 4
  printf 'secure off_list stale\n' > "$rec"
  sc SROAM_LIST="$tl" sroam_seal_capture "$ud" 10
  got=$(sed 's/^10 //' "$sd/reads" | tr '\n' ';')
  eq S4 "$got" 'secure nowhere_sroam_applied;secure on_list;system also_on;system last_row;' "only listed keys are read"
  eq S4 "$(cat "$rec")" "$(printf 'secure on_list one two\nsystem also_on 3\nsystem last_row 4')" "only listed rows reach the record"
  fresh; marked; setv secure.sysui_qs_tiles a; setv secure.other b
  sc sroam_seal_capture "$ud" 10
  got=$(sed 's/^10 //' "$sd/reads" | sort | tr '\n' ';')
  want=$({ printf '%s\n' "$ROWS18" | cut -d' ' -f1,2; printf 'secure nowhere_sroam_applied\nsecure nowhere_sroam_tiles\n'; } | sort | tr '\n' ';')
  eq S4 "$got" "$want" "the real list reads its eighteen rows"
  # S4z: a list with no usable row, or no list, keeps the record.
  printf '# nothing\nglobal x\n' > "$tl"
  fresh; marked; printf 'secure sysui_qs_tiles kept\n' > "$rec"
  sc SROAM_LIST="$tl" sroam_seal_capture "$ud" 10
  eq S4z "$(cat "$rec")" 'secure sysui_qs_tiles kept' "a list with no usable row keeps the record"
  fresh; marked; printf 'secure sysui_qs_tiles kept\n' > "$rec"
  sc SROAM_LIST="$t/no-such-list" sroam_seal_capture "$ud" 10
  eq S4z "$(cat "$rec")" 'secure sysui_qs_tiles kept' "no list keeps the record"
  rm -rf "$ud"; mkdir -p "$ud"; sc sroam_seal_capture "$ud" 10; res S4z $? "no chooser dir returns 0"

  # S5: the merge.
  fresh
  eq S5 "$(sc sroam_merge_tiles 'a,b,c' 'a,?custom(x/y),b')" 'a,custom(x/y),b,c' "a waiting tile goes back after its predecessor"
  eq S5 "$(sc sroam_merge_tiles 'a,b' '?custom(x/y),a,b')" 'custom(x/y),a,b' "a first-position tile stays first"
  eq S5 "$(sc sroam_merge_tiles 'a,custom(x/y),b' 'a,?custom(x/y),b')" 'a,custom(x/y),b' "a tile already live is not doubled"
  eq S5 "$(sc sroam_merge_tiles 'b,c' 'gone,b,?custom(x/y),?custom(z/y),c')" 'b,custom(x/y),custom(z/y),c' "two waiting tiles keep their order"
  eq S5 "$(sc sroam_merge_tiles 'c' 'gone,?custom(x/y),c')" 'custom(x/y),c' "a predecessor the user removed: first"
  eq S5 "$(sc sroam_merge_tiles 'a' 'a,gone,b')" 'a' "a stored tile with no mark is not put back"
  # S5d: the merge with a $.
  x=$(sc sroam_merge_tiles 'a,b' 'a,?custom(com.x/.Outer$Tile),b'); res S5d $? "the merge with \$ exits 0"
  eq S5d "$x" "$INNER" "the merge keeps \$ byte for byte"
  x=$(sc sroam_merge_tiles "$INNER" ''); res S5d $? "an empty annotated row exits 0"
  eq S5d "$x" "$INNER" "an empty annotated row returns the live value"
  # S5r: the merge refuses a value outside the set.
  for x in 'a b|' 'a?b|' 'a|a b' 'a|x?y' 'a|??a'; do
    got=$(sc sroam_merge_tiles "${x%%|*}" "${x#*|}"); want=$?
    if [ "$want" != 0 ] && [ -z "$got" ]; then res S5r 0 "refused"; else res S5r 1 "accepted '$x' (rc $want, '$got')"; fi
  done
  fresh; marked; setv secure.sysui_qs_tiles 'a,b'; setv secure.nowhere_sroam_tiles 'a,?bad tile'; printf 'secure sysui_qs_tiles old\n' > "$rec"
  sc sroam_seal_capture "$ud" 10
  eq S5r "$(cat "$rec")" 'secure sysui_qs_tiles old' "a refused merge carries the old row"

  # S6: the surface.
  fresh; printf 'idle=5' > "$pf"; printf 'secure sysui_qs_tiles a,b\nsecure off_list v\nglobal sysui_qs_tiles v\n' > "$rec"
  sc sroam_surface "$ud" "$pf"
  eq S6 "$(cat "$pf")" "$(printf 'idle=5\nsroam=secure sysui_qs_tiles a,b')" "only listed rows become sroam= lines, on a line of their own"
  fresh; printf 'idle=5\n' > "$pf"; sc sroam_surface "$ud" "$pf"
  eq S6 "$(cat "$pf")" 'idle=5' "an absent record adds nothing"
  fresh; : > "$rec"; sc sroam_surface "$ud" "$pf"
  eq S6 "$(cat "$pf")" '' "an empty record adds nothing"
  fresh; printf 'secure sysui_qs_tiles a b?\n' > "$rec"; sc sroam_surface "$ud" "$pf"
  eq S6 "$(cat "$pf")" 'sroam=secure sysui_qs_tiles a b?' "a malformed listed row is still surfaced"
  fresh; printf 'secure sysui_qs_tiles a,b\n' > "$rec"; sc SROAM_LIST="$t/no-such-list" sroam_surface "$ud" "$pf"
  eq S6 "$(cat "$pf")" '' "no list surfaces nothing"

  # S7: logs carry counts only.
  fresh; marked; setv secure.sysui_qs_tiles "secretwifi,$INNER"; setv secure.nowhere_sroam_tiles 'a,?custom(secretpkg/y)'
  sc sroam_seal_capture "$ud" 10; sc sroam_surface "$ud" "$pf"
  x=$(cat "$lg")
  case "$x" in *secret*|*custom*|*com.x*|*Outer*) res S7 1 "a tile reached the log" ;; *) res S7 0 "no tile text in the log" ;; esac
  case "$x" in *'rows=18 captured=1 '*) res S7 0 "the seal logs counts" ;; *) res S7 1 "the seal logs no counts" ;; esac
  fresh; marked; setv secure.sysui_qs_tiles 'secret tile'
  sc sroam_seal_capture "$ud" 10
  x=$(cat "$lg"); case "$x" in *secret*) res S7 1 "a refused value reached the log" ;; *) res S7 0 "a refused value stays out of the log" ;; esac

  # S10: the screen-off timeout row (NWP-20261207-13, Q073), on the real list.
  fresh; marked; setv secure.sysui_qs_tiles 'wifi,bt'; setv system.screen_off_timeout 300000
  sc sroam_seal_capture "$ud" 10
  eq S10 "$(cat "$rec" 2>/dev/null)" "$(printf 'secure sysui_qs_tiles wifi,bt\nsystem screen_off_timeout 300000')" \
    "the record holds both rows, tiles first"
  case "$(cat "$sd/reads" 2>/dev/null)" in *'10 system screen_off_timeout'*) res S10 0 "the timeout read is for the session's user" ;; *) res S10 1 "the timeout is not read for the user" ;; esac
  x=$(cat "$lg"); case "$x" in *'rows=18 captured=2 '*) res S10 0 "the seal logs eighteen rows, two captured" ;; *) res S10 1 "the seal does not log rows=18 captured=2" ;; esac
  fresh; marked; printf 'secure sysui_qs_tiles old\nsystem screen_off_timeout 120000\n' > "$rec"
  sc sroam_seal_capture "$ud" 10
  eq S10 "$(cat "$rec")" "$(printf 'secure sysui_qs_tiles old\nsystem screen_off_timeout 120000')" \
    "a null timeout read carries its old line"

  # S11: the eighteen rows of the real list (NWP-20261210-23), each set in the stub.
  local ln i v rd
  fresh; marked
  set -- $VALS18; i=0; want=""
  while IFS= read -r ln; do
    eval "v=\${$((i+1))}"; i=$((i+1))
    ln=${ln% tiles}; setv "$(printf '%s' "$ln" | tr ' ' .)" "$v"
    want="$want${want:+$'\n'}$ln $v"
  done <<EOF_ROWS
$ROWS18
EOF_ROWS
  sc sroam_seal_capture "$ud" 10
  eq S11 "$(cat "$rec" 2>/dev/null)" "$want" "every row reaches the record, one line each, in list order"
  rd=$(grep -v '^10 ' "$sd/reads" || true)
  [ -z "$rd" ] && [ -s "$sd/reads" ]; res S11 $? "every read is for the session's user"
  x=$(cat "$lg")
  case "$x" in *'rows=18 captured=18 carried=0 '*) res S11 0 "the seal logs rows=18 captured=18" ;; *) res S11 1 "the seal does not log rows=18 captured=18" ;; esac
  case "$x" in *wifi*|*cast*|*300000*|*79200000*|*25200000*|*1.5*) res S11 1 "a value reached the log" ;; *) res S11 0 "no value text in the log" ;; esac
  # S11n: a null row carries its old line, at its position.
  printf '%s\n' "$want" > "$t/old"; rm -f "$sd/secure.long_press_timeout"; : > "$lg"
  sed 's/^secure long_press_timeout 600$/secure long_press_timeout 900/' "$t/old" > "$rec"
  sc sroam_seal_capture "$ud" 10
  eq S11 "$(cat "$rec")" "$(sed 's/^secure long_press_timeout 600$/secure long_press_timeout 900/' "$t/old")" "a null row carries its old line"
  x=$(cat "$lg"); case "$x" in *'rows=18 captured=17 carried=1 '*) res S11 0 "the null row counts as carried" ;; *) res S11 1 "the null row is not counted as carried" ;; esac

  # S12 (NWP-20270103-07): the surface's bytes. prefs.out and the log equal frozen expected bytes for each input and,
  # when origin/main's roamd is readable, equal what origin/main's sroam_surface writes for the same input. date is
  # fixed so the log lines compare byte for byte.
  local r18="" w18="" i=0 sk vv off cr=$'\r' vals12
  vals12=('wifi,custom(com.x/.Outer$Tile)' '3\0$HOME `id`' 'a b  c ' '' "1$cr" '\\' '-1' '1.5' '$(x)' '"q"' "'s'" \
          '%s%n' '600' '1' '0' '150' '110' '1')
  while IFS= read -r sk; do
    set -- $sk
    vv=${vals12[$i]}; i=$((i+1))
    r18="$1 $2 $vv"$'\n'"$r18"
    w18="${w18}sroam=$1 $2 $vv"$'\n'
  done <<< "$ROWS18"
  r18="secure off_list v"$'\n'"$r18"
  s12run() {  # s12run <lib> <prefs.out> <log>: sroam_surface under the shell under test, date fixed.
    LOG="$3" SROAM_LIST="$LIST" "$sh" -c '. "$1"; date() { echo D; }; sroam_surface "$2" "$3"' x "$1" "$ud" "$2"
  }
  s12() {  # s12 <label> <record|-> <prefs.out|-> <expected prefs.out|-> <expected n>; - is an absent file.
    local lab="$1" r="$2" p="$3" wp="$4" n="$5"
    fresh; rm -f "$pf"
    [ "$r" = - ] || printf '%s' "$r" > "$rec"
    [ "$p" = - ] || printf '%s' "$p" > "$pf"
    s12run "$lib" "$pf" "$lg"
    if [ "$wp" = - ]; then [ ! -e "$pf" ]; res S12 $? "$lab: prefs.out stays absent"
    else printf '%s' "$wp" > "$t/s12.want"; cmp -s "$pf" "$t/s12.want"; res S12 $? "$lab: prefs.out equals the expected bytes"; fi
    printf '[roamd] settings-roam: surfaced %s row(s) D\n' "$n" > "$t/s12.wantlog"
    cmp -s "$lg" "$t/s12.wantlog"; res S12 $? "$lab: the log equals the expected line"
    [ -n "$REFLIB" ] || return 0
    rm -f "$t/s12.ref" "$t/s12.reflog"; : > "$t/s12.reflog"
    [ "$p" = - ] || printf '%s' "$p" > "$t/s12.ref"
    s12run "$REFLIB" "$t/s12.ref" "$t/s12.reflog"
    if [ ! -e "$pf" ] && [ ! -e "$t/s12.ref" ]; then res S12 0 "$lab: absent, as origin/main leaves it"
    else cmp -s "$pf" "$t/s12.ref"; res S12 $? "$lab: prefs.out equals origin/main's bytes"; fi
    cmp -s "$lg" "$t/s12.reflog"; res S12 $? "$lab: the log equals origin/main's"
  }
  s12 "all eighteen rows, in list order" "$r18" $'idle=5\n' $'idle=5\n'"$w18" 18
  s12 "a subset" $'secure long_press_timeout 600\nsystem screen_off_timeout 300000\nsecure sysui_qs_tiles a,b\n' \
    $'idle=5\n' $'idle=5\nsroam=secure sysui_qs_tiles a,b\nsroam=system screen_off_timeout 300000\nsroam=secure long_press_timeout 600\n' 3
  s12 "a duplicated row: the first wins" $'secure long_press_timeout first\nsecure tts_default_rate 1\nsecure long_press_timeout second\n' \
    $'idle=5\n' $'idle=5\nsroam=secure long_press_timeout first\nsroam=secure tts_default_rate 1\n' 2
  s12 "a row not on the list" $'secure off_list v\nglobal sysui_qs_tiles g\nsecure tts_default_pitch 110\n' \
    $'idle=5\n' $'idle=5\nsroam=secure tts_default_pitch 110\n' 1
  s12 "malformed rows" $'secure sysui_qs_tiles\nsecure  long_press_timeout 1\n secure long_press_timeout 2\nsecure long_press_timeoutX 3\n\nsystem screen_off_timeout a b?\nsecure tts_default_rate \n' \
    $'idle=5\n' $'idle=5\nsroam=system screen_off_timeout a b?\nsroam=secure tts_default_rate \n' 2
  s12 "a record with no trailing newline" $'secure off_list v\nsecure tts_default_pitch 110' \
    $'idle=5\n' $'idle=5\nsroam=secure tts_default_pitch 110\n' 1
  s12 "an empty prefs.out" $'secure sysui_qs_tiles a,b\nsecure tts_default_pitch 110\n' \
    '' $'sroam=secure sysui_qs_tiles a,b\nsroam=secure tts_default_pitch 110\n' 2
  s12 "an absent prefs.out" $'secure sysui_qs_tiles a,b\nsecure tts_default_pitch 110\n' \
    - $'sroam=secure sysui_qs_tiles a,b\nsroam=secure tts_default_pitch 110\n' 2
  s12 "a prefs.out with no trailing newline" $'secure sysui_qs_tiles a,b\nsecure tts_default_pitch 110\n' \
    'idle=5' $'idle=5\nsroam=secure sysui_qs_tiles a,b\nsroam=secure tts_default_pitch 110\n' 2
  s12 "no listed row, prefs.out absent" $'secure off_list v\nglobal tts_default_pitch 1\n' - - 0
  s12 "no listed row, prefs.out with no trailing newline" $'secure off_list v\n' 'idle=5' 'idle=5' 0

  # S13 (NWP-20270103-07): the surface's process starts do not grow with the rows. tail, cat, head, printf, sed, grep and
  # cut become functions that count each call (a function wins over bash's and dash's printf builtin). With prefs.out
  # non-empty the count is the same for 18 found rows as for 1, and at most 3: the list path's printf, one tail, one
  # cat. A record with no listed row runs no tail and no cat.
  local cl="$t/count-lib.sh" cnt="$t/count" c18 c1 c0 w
  { cat "$lib"
    for w in tail cat head printf sed grep cut; do printf '%s() { echo %s >> "$CNT"; command %s "$@"; }\n' "$w" "$w" "$w"; done
  } > "$cl"
  s13() {  # s13 <record>: prints the count file after one sroam_surface on prefs.out idle=5
    fresh; printf '%s' "$1" > "$rec"; printf 'idle=5\n' > "$pf"; : > "$cnt"
    CNT="$cnt" LOG="$lg" SROAM_LIST="$LIST" "$sh" -c '. "$1"; sroam_surface "$2" "$3"' x "$cl" "$ud" "$pf"
    cat "$cnt"
  }
  c18=$(s13 "$r18"); c1=$(s13 $'secure tts_default_pitch 110\n'); c0=$(s13 $'secure off_list v\n')
  eq S13 "$(printf '%s\n' "$c18" | grep -c .)" "$(printf '%s\n' "$c1" | grep -c .)" "18 found rows start as many tools as 1 found row"
  [ "$(printf '%s\n' "$c18" | grep -c .)" -le 3 ]; res S13 $? "18 found rows start at most 3 tools (got $(printf '%s' "$c18" | tr '\n' ' '))"
  eq S13 "$(printf '%s\n' "$c18" | grep -c '^tail$')" 1 "one tail for 18 found rows"
  eq S13 "$(printf '%s\n' "$c18" | grep -c '^cat$')" 1 "one cat for 18 found rows"
  eq S13 "$(printf '%s\n' "$c0" | grep -c '^tail$\|^cat$')" 0 "no listed row: no tail and no cat"

  # S12 and S14 (NWP-20270103-07, reviewer finding RF-002): long values and many malformed lines. The bytes equal the
  # frozen ones (and origin/main's), and one surface over an 8192-byte tile value and 10000 malformed lines ends within
  # 2 s. Here it takes about 0.1 s under each shell; a scan that cut the record apart again for each list row took 2 s
  # under mksh for the tile value alone and 23 s with the malformed lines.
  local long junk s14 t0 t1
  long=$(printf '%8192s' '' | tr ' ' a)
  junk=$(printf 'x\n%.0s' $(seq 10000))
  s12 "an 8192-byte tile value" "secure sysui_qs_tiles $long"$'\nsecure long_press_timeout 600\n' \
    $'idle=5\n' $'idle=5\nsroam=secure sysui_qs_tiles '"$long"$'\nsroam=secure long_press_timeout 600\n' 2
  s12 "10000 malformed lines before a listed row" "secure sysui_qs_tiles $long"$'\n'"$junk"$'\nsecure long_press_timeout 600\n' \
    $'idle=5\n' $'idle=5\nsroam=secure sysui_qs_tiles '"$long"$'\nsroam=secure long_press_timeout 600\n' 2
  fresh; printf '%s\n%s\n%s\n' "secure sysui_qs_tiles $long" "$junk" 'secure long_press_timeout 600' > "$rec"; printf 'idle=5\n' > "$pf"
  t0=$(date +%s%N); s12run "$lib" "$pf" "$lg"; t1=$(date +%s%N); s14=$(( (t1 - t0) / 1000000 ))
  [ "$s14" -le 2000 ]; res S14 $? "an 8192-byte tile value and 10000 malformed lines: ${s14} ms, at most 2000 ms"

  # S9: the set table.
  got=$(LONG=$(printf '%8192s' '' | tr ' ' a) "$sh" -c '. "$1"
    i=32
    while [ "$i" -le 126 ]; do
      c=$(printf "%b" "\\0$(printf %o "$i")")
      if sroam_tiles_valid "$c"; then v=1; else v=0; fi
      printf "%02x %s\n" "$i" "$v"
      i=$((i+1))
    done
    if sroam_tiles_valid "$LONG"; then echo "len8192 1"; else echo "len8192 0"; fi
    if sroam_tiles_valid "${LONG}a"; then echo "len8193 1"; else echo "len8193 0"; fi
    if sroam_tiles_valid ""; then echo "empty 1"; else echo "empty 0"; fi' x "$lib")
  eq S9 "$got" "$(expected_table)" "the shell set is exactly the 70 characters and the 8192 cap"
  printf '%s\n' "$got" > "$W/table.$(basename "$sh")"

  rm -rf "$t"
}

# chain_cases <lib> <shell> <class dir>: E, a value with a $ in its class crosses the capture, the surface and the apply;
# E3 the screen-off timeout; E4 a plain Secure row.
chain_cases() {
  local lib="$1" sh="$2" cls="$3" t ud rec sd lg pf
  t=$(mktemp -d -p "$W") || return 2
  ud="$t/user"; rec="$ud/com.nowhere.chooser/files/nowhere-settings-roam"; sd="$t/set"; lg="$t/roam.log"; pf="$t/prefs.out"
  mkdir -p "$ud/com.nowhere.chooser/files" "$sd"; : > "$lg"; : > "$pf"
  sc() { LOG="$lg" SETDIR="$sd" SROAM_LIST="$LIST" "$sh" -c '. "$1"; shift; "$@"' x "$lib" "$@"; }
  jr() { "$JAVA" -Djava.io.tmpdir="$W" -cp "$cls" com.nowhere.chooser.SettingsRoamCases "$@"; }
  eq() { if [ "$2" = "$3" ]; then printf 'ok %s [%s] %s\n' "$1" "$sh" "$4"; else printf "FAIL %s [%s] %s (got '%s')\n" "$1" "$sh" "$4" "$2"; fi; }

  # E1: seal, surface, apply. A next seal of the live value leaves the record unchanged.
  printf 1 > "$sd/secure.nowhere_sroam_applied"; printf '%s' "$INNER" > "$sd/secure.sysui_qs_tiles"
  sc sroam_seal_capture "$ud" 10; sc sroam_surface "$ud" "$pf"
  eq E1 "$(cat "$pf")" "sroam=secure sysui_qs_tiles $INNER" "the record surfaces byte for byte"
  rm -f "$sd"/secure.*
  jr --apply "$pf" "$LIST" com.x "$sd"
  eq E1 "$(cat "$sd/secure.sysui_qs_tiles" 2>/dev/null)" "$INNER" "the put value is the captured value"
  eq E1 "$(cat "$sd/secure.nowhere_sroam_applied" 2>/dev/null)" 1 "the marker is set"
  sc sroam_seal_capture "$ud" 10
  eq E1 "$(cat "$rec")" "secure sysui_qs_tiles $INNER" "a next seal leaves the record unchanged"

  # E2: the same with the package missing: dropped from live, kept stored, back in live when it lands.
  rm -f "$sd"/secure.*
  jr --apply "$pf" "$LIST" - "$sd"
  eq E2 "$(cat "$sd/secure.sysui_qs_tiles" 2>/dev/null)" 'a,b' "the live value lacks the missing package's tile"
  sc sroam_seal_capture "$ud" 10
  eq E2 "$(cat "$rec")" "secure sysui_qs_tiles $INNER" "the seal keeps it stored, at its position"
  jr --reconcile "$LIST" com.x "$sd"
  eq E2 "$(cat "$sd/secure.sysui_qs_tiles" 2>/dev/null)" "$INNER" "the landing puts it back in the live value"
  eq E2 "$(cat "$sd/secure.nowhere_sroam_tiles" 2>/dev/null)" '' "nothing waits after the landing"
  sc sroam_seal_capture "$ud" 10
  eq E2 "$(cat "$rec")" "secure sysui_qs_tiles $INNER" "a seal after the landing leaves the record unchanged"

  # E3: the screen-off timeout (NWP-20261207-13, Q073) crosses the seal, the surface and the apply, over the 1 min that
  # ensureSessionScreenTimeout writes before the apply.
  rm -rf "$ud" "$sd"; mkdir -p "$ud/com.nowhere.chooser/files" "$sd"; : > "$pf"
  printf 1 > "$sd/secure.nowhere_sroam_applied"; printf 'wifi,bt' > "$sd/secure.sysui_qs_tiles"
  printf 300000 > "$sd/system.screen_off_timeout"
  sc sroam_seal_capture "$ud" 10; sc sroam_surface "$ud" "$pf"
  rm -rf "$sd"; mkdir -p "$sd"; printf 60000 > "$sd/system.screen_off_timeout"
  jr --apply "$pf" "$LIST" - "$sd"
  eq E3 "$(cat "$sd/system.screen_off_timeout" 2>/dev/null)" 300000 "the captured value replaces the session's 1 min"
  eq E3 "$(cat "$sd/secure.nowhere_sroam_applied" 2>/dev/null)" 1 "the marker is set"
  printf 'secure sysui_qs_tiles wifi,bt\n' > "$rec"; : > "$pf"; sc sroam_surface "$ud" "$pf"
  rm -rf "$sd"; mkdir -p "$sd"; printf 60000 > "$sd/system.screen_off_timeout"
  jr --apply "$pf" "$LIST" - "$sd"
  eq E3 "$(cat "$sd/system.screen_off_timeout" 2>/dev/null)" 60000 "a record with no timeout line keeps the 1 min"
  eq E3 "$(cat "$sd/secure.nowhere_sroam_applied" 2>/dev/null)" 1 "the marker is still set"

  # E4: a plain Secure row (NWP-20261210-23) crosses the seal, the surface and the apply byte for byte.
  rm -rf "$ud" "$sd"; mkdir -p "$ud/com.nowhere.chooser/files" "$sd"; : > "$pf"
  printf 1 > "$sd/secure.nowhere_sroam_applied"; printf 79200000 > "$sd/secure.night_display_custom_start_time"
  sc sroam_seal_capture "$ud" 10; sc sroam_surface "$ud" "$pf"
  eq E4 "$(cat "$pf")" 'sroam=secure night_display_custom_start_time 79200000' "the record surfaces byte for byte"
  rm -rf "$sd"; mkdir -p "$sd"
  jr --apply "$pf" "$LIST" - "$sd"
  eq E4 "$(cat "$sd/secure.night_display_custom_start_time" 2>/dev/null)" 79200000 "the put value is the captured value"
  eq E4 "$(cat "$sd/secure.nowhere_sroam_applied" 2>/dev/null)" 1 "the marker is set"
  rm -rf "$t"
}

# roamd_pins <roamd>: S8.
roamd_pins() {
  local f="$1" n prev fn body
  n=$(grep -c '^ *sroam_seal_capture "\$USERDIR" "\$uid"' "$f")
  [ "$n" = 1 ] && echo "ok S8 one capture call" || echo "FAIL S8 capture call count $n"
  prev=$(grep -B1 '^ *sroam_seal_capture "\$USERDIR" "\$uid"' "$f" | head -1)
  case "$prev" in *'sync_seal_capture "$USERDIR" "$uid"'*) echo "ok S8 the capture follows sync_seal_capture" ;; *) echo "FAIL S8 the capture does not follow sync_seal_capture" ;; esac
  n=$(sed -n '/^  out)$/,$p' "$f" | grep -c '^ *sroam_seal_capture "\$USERDIR" "\$uid"')
  [ "$n" = 1 ] && echo "ok S8 the capture call is in out" || echo "FAIL S8 the capture call is not in out"
  n=$(grep -c '^ *sroam_surface "\$USERDIR" "\$STATE/prefs.out"' "$f")
  [ "$n" = 1 ] && echo "ok S8 one surface call" || echo "FAIL S8 surface call count $n"
  n=$(sed -n '/^  in)$/,/^  out)$/p' "$f" | grep -c '^ *sroam_surface "\$USERDIR" "\$STATE/prefs.out"')
  [ "$n" = 1 ] && echo "ok S8 the surface call is in in" || echo "FAIL S8 the surface call is not in in"
  prev=$(grep -B1 '^ *sroam_surface "\$USERDIR" "\$STATE/prefs.out"' "$f" | head -1)
  case "$prev" in *'tz_surface "$USERDIR" "$STATE/prefs.out"'*) echo "ok S8 the surface follows tz_surface" ;; *) echo "FAIL S8 the surface does not follow tz_surface" ;; esac
  n=$(grep -cF '_./(),$-]*' "$f")
  [ "$n" = 1 ] && echo "ok S8 one function holds the set" || echo "FAIL S8 the set pattern occurs $n times"
  for fn in sroam_seal_capture sroam_merge_tiles; do
    body=$(sed -n "/^$fn() {\$/,/^}\$/p" "$f")
    case "$body" in
      *sroam_tiles_valid*|*sroam_merge_tiles*) echo "ok S8 $fn reaches sroam_tiles_valid" ;;
      *) echo "FAIL S8 $fn does not reach sroam_tiles_valid" ;;
    esac
  done
}

# --- the Java half -------------------------------------------------------------------------------------------------
# compile_java <SettingsRoam.java> <out dir>: rc 0 or prints why.
compile_java() {
  local src="$1" out="$2" d cm
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/com/nowhere/chooser" "$out"
  cp "$src" "$d/com/nowhere/chooser/SettingsRoam.java" || { rm -rf "$d"; return 3; }
  cp "$CASES" "$d/com/nowhere/chooser/SettingsRoamCases.java"
  if ! cm=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$out" "$d"/com/nowhere/chooser/*.java 2>&1); then
    printf '%s\n' "$cm"; rm -rf "$d"; return 3
  fi
  rm -rf "$d"
}

# --- source pins ---------------------------------------------------------------------------------------------------
# pins <dir of copies>: ChooserActivity.java AppInstallReceiver.java NowhereApp.java SettingsRoamLive.java SettingsRoam.java
# settings-roam.list endospore.mk diaspore.mk. Prints `ok <id> ...` or `FAIL <id> ...`.
pin() { if [ "$2" = 0 ]; then echo "ok $1 $3"; else echo "FAIL $1 $3"; fi; }
# deny_rows <list>: 0 when no row is Global, names a denied key or pattern, or has kind tiles on a key but sysui_qs_tiles.
deny_rows() {
  local s k kd p bad=0
  while read -r s k kd || [ -n "${s:-}" ]; do
    case "$s" in ''|'#'*) continue ;; global) bad=1 ;; esac
    case " $(printf '%s' "$DENY_KEYS" | tr '\n' ' ') " in *" $k "*) bad=1 ;; esac
    set -f
    for p in $DENY_PATTERNS; do
      case "$k" in $p) bad=1 ;; esac
    done
    set +f
    [ "$kd" != tiles ] || [ "$k" = sysui_qs_tiles ] || bad=1
  done < "$1"
  printf '%s' "$bad"
}
pins() {
  local d="$1" x n arp a b
  x=$(grep -A1 '^ *applyRoamedPrefs();' "$d/ChooserActivity.java" | tail -1)
  case "$x" in *'applyRoamedSettings(uid);'*) pin pin-call 0 "applyRoamedSettings(uid) follows applyRoamedPrefs()" ;; *) pin pin-call 1 "applyRoamedSettings(uid) does not follow applyRoamedPrefs()" ;; esac
  n=$(grep -cF 'SettingsRoamLive.applyAtSignIn(this, uid, roamedPrefLines);' "$d/ChooserActivity.java")
  [ "$n" = 1 ]; pin pin-call $? "applyRoamedSettings calls applyAtSignIn with the read's lines"
  arp=$(awk '/private void applyRoamedPrefs\(\)/ { on = 1 } on { print } on && /^    }$/ { exit }' "$d/ChooserActivity.java")
  x=$(printf '%s\n' "$arp" | grep -F 'shown.add(l)' || true)
  case "$x" in *'!l.startsWith(SettingsRoam.PREF_PREFIX)'*) pin pin-shown 0 "the logged raw drops sroam= lines" ;; *) pin pin-shown 1 "a sroam= line reaches the logged raw" ;; esac
  # The field takes the read's result BEFORE the null arm turns a failed read into an empty list.
  x=$(printf '%s\n' "$arp" | grep -nE 'roamedPrefLines = lines;|if \(lines == null\) \{' | cut -d: -f2- | tr -d ' ' | tr '\n' ';')
  [ "$x" = 'roamedPrefLines=lines;;if(lines==null){;' ]; pin pin-lines $? "a failed read stays null for the apply"
  x=$(awk '/ACTION_PACKAGE_REPLACED\.equals\(intent\.getAction\(\)\)/ { on = 1 } on { print } on && /return;$/ && !/getContext|isEmpty/ { exit }' "$d/AppInstallReceiver.java")
  case "$x" in *'SettingsRoamLive.reconcile(context);'*) pin pin-replaced 0 "the REPLACED arm reconciles" ;; *) pin pin-replaced 1 "the REPLACED arm does not reconcile" ;; esac
  x=$(grep -A1 'if (!replacing) recaptureCode(context, pkg, "new");' "$d/AppInstallReceiver.java" | tail -1)
  case "$x" in *'SettingsRoamLive.reconcile(context);'*) pin pin-added 0 "the ADDED arm reconciles" ;; *) pin pin-added 1 "the ADDED arm does not reconcile" ;; esac
  grep -qF 'new Thread(() -> SettingsRoamLive.reconcile(this), "nowhere-settings-roam").start();' "$d/NowhereApp.java"
  pin pin-birth $? "process birth reconciles, off the main thread"
  grep -qF 'vendor/endospore/etc/settings-roam.list:$(TARGET_COPY_OUT_SYSTEM)/etc/nowhere/settings-roam.list' "$d/endospore.mk"
  pin pin-mk $? "endospore bakes the list"
  grep -qF 'vendor/diaspore/etc/settings-roam.list:$(TARGET_COPY_OUT_SYSTEM)/etc/nowhere/settings-roam.list' "$d/diaspore.mk"
  pin pin-mk $? "diaspore bakes the list"
  x=$(grep -vE '^[[:space:]]*(#|$)' "$d/settings-roam.list")
  [ "$x" = "$ROWS18" ]
  pin pin-list $? "the list holds exactly its eighteen rows, tiles first, the timeout second"
  pin pin-deny "$(deny_rows "$d/settings-roam.list")" "no Global row, no denied key, and kind tiles only on sysui_qs_tiles"
  # The 1 min default goes in before the apply, so a captured screen-off timeout replaces it (NWP-20261207-13).
  a=$(grep -n '^ *ensureSessionScreenTimeout(uid);' "$d/ChooserActivity.java" | cut -d: -f1)
  b=$(grep -n '^ *applyRoamedSettings(uid);' "$d/ChooserActivity.java" | cut -d: -f1)
  case "$a$b" in
    *[!0-9]*|'') pin pin-order 1 "each call appears exactly once (got '$a' '$b')" ;;
    *) [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; pin pin-order $? "ensureSessionScreenTimeout(uid) runs before applyRoamedSettings(uid)" ;;
  esac
  x=$(grep -F 'Log.' "$d/SettingsRoamLive.java" | grep -E '\+ *(waiting|value|lines|st|key)\b' || true)
  [ -z "$x" ]; pin pin-nolog $? "no Log line in SettingsRoamLive carries a value"
  x=$(grep -E 'replaceAll|replaceFirst|appendReplacement' "$d/SettingsRoam.java" || true)
  [ -z "$x" ]; pin pin-noreplace $? "SettingsRoam.java has no regex replacement, where \$ is a group reference"
  grep -qF 'static final String LIST_PATH = "/system/etc/nowhere/settings-roam.list";' "$d/SettingsRoam.java"
  pin pin-path $? "the chooser reads the path the images bake"
  grep -qF '${SROAM_LIST:-/system/etc/nowhere/settings-roam.list}' "$ROAMD"
  pin pin-path $? "roamd reads the path the images bake"
}

copy_pin_tree() {  # copy_pin_tree <dest>
  local d="$1"
  mkdir -p "$d" || return 1
  cp "$SRC/ChooserActivity.java" "$SRC/AppInstallReceiver.java" "$SRC/NowhereApp.java" "$SRC/SettingsRoamLive.java" "$SRC/SettingsRoam.java" \
     "$LIST" "$ROOT/editions/endospore/endospore.mk" "$ROOT/editions/diaspore/diaspore.mk" "$d/"
}

# --- the plain run -------------------------------------------------------------------------------------------------
RC=0
report() {  # report <title> <output>: prints it and counts its FAILs.
  local n
  printf '== %s\n' "$1"
  printf '%s\n' "$2" | grep -E '^FAIL ' || true
  n=$(printf '%s\n' "$2" | grep -c '^ok ' || true)
  printf '   %s ok\n' "$n"
  case "$2" in *'FAIL '*) RC=1 ;; '') echo "FAIL $1 printed nothing"; RC=1 ;; esac
}

LIB="$W/roamd-lib.sh"
if ! make_lib "$ROAMD" "$LIB"; then echo "FAIL EXTRACTION: the settings-roam functions are not in $ROAMD"; exit 1; fi
# S12's reference: origin/main's functions, when its roamd is readable. Without it S12 checks the frozen bytes only.
REFLIB=""
if git -C "$ROOT" show origin/main:core/vendor-common/bin/nowhere_roamd.sh > "$W/ref-roamd.sh" 2>/dev/null && [ -s "$W/ref-roamd.sh" ] \
   && make_lib "$W/ref-roamd.sh" "$W/ref-lib.sh" >/dev/null; then
  REFLIB="$W/ref-lib.sh"; echo "S12 reference: origin/main's sroam_surface"
else
  echo "S12 reference: origin/main is not readable -- S12 checks the frozen bytes only"
fi

OUT="$W/classes"
if ! cj=$(compile_java "$JSUT" "$OUT"); then printf '%s\n' "$cj"; echo "FAIL J0 SettingsRoam does not compile"; exit 1; fi

report "Java cases" "$("$JAVA" -Djava.io.tmpdir="$W" -cp "$OUT" com.nowhere.chooser.SettingsRoamCases "$LIST" 2>&1)"
for sh in $SHELLS; do
  report "shell cases under $sh" "$(shell_cases "$LIB" "$sh" 2>&1)"
  report "chain cases under $sh" "$(chain_cases "$LIB" "$sh" "$OUT" 2>&1)"
done
report "roamd pins" "$(roamd_pins "$ROAMD")"
PT="$W/pins"; copy_pin_tree "$PT" || { echo "FAIL pins: a pinned file is missing"; exit 1; }
report "source pins" "$(pins "$PT")"

# P1: every shell's table, the Java table and the expected table are byte-identical.
JT=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$OUT" com.nowhere.chooser.SettingsRoamCases --table)
ET=$(expected_table)
if [ "$JT" = "$ET" ]; then echo "ok P1 the Java table equals the set"; else echo "FAIL P1 the Java table differs from the set"; RC=1; fi
for sh in $SHELLS; do
  if [ "$(cat "$W/table.$(basename "$sh")" 2>/dev/null)" = "$ET" ]; then echo "ok P1 [$sh] the shell table equals the set"; else echo "FAIL P1 [$sh] the shell table differs"; RC=1; fi
done

if [ "$MUTATE" = no ]; then
  [ "$RC" = 0 ] && echo "suite passed" || echo "suite FAILED"
  exit "$RC"
fi
[ "$RC" = 0 ] || { echo "the suite fails on the real code: no mutant run"; exit 1; }

# --- mutants -------------------------------------------------------------------------------------------------------
MRC=0; KILLED=0
applied() {  # applied <orig> <mutant> <label>: 0 when the edit changed the file.
  if [ ! -s "$2" ] || cmp -s "$1" "$2"; then echo "  ⚠ NOT APPLIED  $3 -- the edit changed nothing; NOT a conviction"; MRC=1; return 1; fi
}
verdict() {  # verdict <label> <named case> <output> [<shell>...]: with shells, the case must fail under each one.
  local label="$1" id="$2" out="$3" sh miss=""
  shift 3
  if [ "$#" = 0 ]; then
    case "$out" in *"FAIL $id "*) ;; *) miss=" (no FAIL $id)" ;; esac
  else
    for sh in "$@"; do
      case "$out" in *"FAIL $id [$sh]"*) ;; *) miss="$miss (no FAIL $id under $sh)" ;; esac
    done
  fi
  if [ -z "$miss" ]; then echo "  CONVICTED  $label -- FAIL $id"; KILLED=$((KILLED+1)); else echo "  SURVIVED   $label$miss"; MRC=1; fi
}
# shmut <label> <named case> <sed args...>: a broken roamd, the shell cases under each shell.
shmut() {
  local label="$1" id="$2" m lib sh out=""
  shift 2
  m=$(mktemp -p "$W"); lib=$(mktemp -p "$W")
  sed "$@" "$ROAMD" > "$m"
  applied "$ROAMD" "$m" "$label" || { rm -f "$m" "$lib"; return; }
  if ! make_lib "$m" "$lib"; then echo "  ⚠ NOT APPLIED  $label -- extraction failed; NOT a conviction"; MRC=1; rm -f "$m" "$lib"; return; fi
  for sh in $SHELLS; do out="$out
$(shell_cases "$lib" "$sh" 2>&1)"; done
  verdict "$label" "$id" "$out" $SHELLS
  rm -f "$m" "$lib"
}
# pinmut_roamd <label> <named case> <sed args...>: a broken roamd against S8.
pinmut_roamd() {
  local label="$1" id="$2" m
  shift 2
  m=$(mktemp -p "$W")
  sed "$@" "$ROAMD" > "$m"
  applied "$ROAMD" "$m" "$label" || { rm -f "$m"; return; }
  verdict "$label" "$id" "$(roamd_pins "$m")"
  rm -f "$m"
}
# jmut <label> <named case> <sed args...>: a broken SettingsRoam.java. A mutant that does not compile is a failure.
jmut() {
  local label="$1" id="$2" m cls out
  shift 2
  m=$(mktemp -p "$W"); cls=$(mktemp -d -p "$W")
  sed "$@" "$JSUT" > "$m"
  applied "$JSUT" "$m" "$label" || { rm -rf "$m" "$cls"; return; }
  if ! compile_java "$m" "$cls" >/dev/null; then echo "  ⚠ NO COMPILE  $label -- NOT a conviction"; MRC=1; rm -rf "$m" "$cls"; return; fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$cls" com.nowhere.chooser.SettingsRoamCases "$LIST" 2>&1)
  verdict "$label" "$id" "$out"
  rm -rf "$m" "$cls"
}
# pinmut <label> <named case> <file in the pin tree> <sed args...>
pinmut() {
  local label="$1" id="$2" file="$3" d
  shift 3
  d=$(mktemp -d -p "$W"); copy_pin_tree "$d"
  sed -i "$@" "$d/$file"
  applied "$PT/$file" "$d/$file" "$label" || { rm -rf "$d"; return; }
  verdict "$label" "$id" "$(pins "$d")"
  rm -rf "$d"
}
# listmut <label> <named case> <shell|chain> <sed args...>: a broken settings-roam.list under each shell's cases.
listmut() {
  local label="$1" id="$2" half="$3" m sh out=""
  shift 3
  m=$(mktemp -p "$W"); sed "$@" "$LIST" > "$m"
  applied "$LIST" "$m" "$label" || { rm -f "$m"; return; }
  for sh in $SHELLS; do
    if [ "$half" = chain ]; then out="$out
$(LIST="$m" chain_cases "$LIB" "$sh" "$OUT" 2>&1)"
    else out="$out
$(LIST="$m" shell_cases "$LIB" "$sh" 2>&1)"; fi
  done
  verdict "$label" "$id" "$out" $SHELLS
  rm -f "$m"
}
# jlistmut <label> <named case> <sed args...>: a broken settings-roam.list under the Java cases.
jlistmut() {
  local label="$1" id="$2" m
  shift 2
  m=$(mktemp -p "$W"); sed "$@" "$LIST" > "$m"
  applied "$LIST" "$m" "$label" || { rm -f "$m"; return; }
  verdict "$label" "$id" "$("$JAVA" -Djava.io.tmpdir="$W" -cp "$OUT" com.nowhere.chooser.SettingsRoamCases "$m" 2>&1)"
  rm -f "$m"
}
sf() { printf '/^%s() {$/,/^}$/{%s}' "$1" "$2"; }

echo "== mutants"
shmut "M1 drop \$ from the shell set" S1d -e 's/0123456789_\.\/(),\$-\]\*/0123456789_.\/(),-]*/'
shmut "M1b the same, the merge case" S5d -e 's/0123456789_\.\/(),\$-\]\*/0123456789_.\/(),-]*/'
shmut "M2 no cap in the shell set" S9 -e 's/^  \[ "\${#1}" -le 8192 \]$/  :/'
shmut "M3 ? in the shell set" S3r -e 's/0123456789_\.\/(),\$-\]\*/0123456789_.\/(),?$-]*/'
shmut "M4 allowlist bypassed in the capture" S4 -e "$(sf sroam_seal_capture 's/^    sroam_row_ok .*$/    :/')"
shmut "M5 allowlist bypassed in the surface" S6 -e "$(sf sroam_surface 's/^    sroam_row_ok .*$/    :/; s/^  done < "\$_list"$/  done < "$_f"/')"
shmut "M6 the merge loses a waiting tile (custom tile dropped from storage)" S5 -e "$(sf sroam_merge_tiles 's/^          \[ "\$_w" != "\$_t" \] || continue$/          continue/')"
shmut "M7 the capture skips the merge (custom tile dropped from storage)" S1m -e "$(sf sroam_seal_capture 's/_m=\$(sroam_merge_tiles "\$_v" "\$_ann")/_m=$_v/')"
shmut "M8 the capture ignores the marker" S2 -e "$(sf sroam_seal_capture 's/^  if \[ "\$_v" != 1 \]; then$/  if false; then/')"
shmut "M9 the capture logs the record" S7 -e "$(sf sroam_seal_capture 's/rows=\$_rows captured/rows=$_rows $_new captured/')"
shmut "M10 a null read is captured" S3 -e "$(sf sroam_seal_capture "s/''|null|\*/''|*/")"
shmut "M10f a failed read of the waiting tiles counts as none" S3f -e "$(sf sroam_seal_capture 's/^          if _ann=\(\$(settings get .*)\); then$/          _ann=\1; if :; then/')"
shmut "M11 the surface drops a malformed row" S6 -e "$(sf sroam_surface 's/^    if \[ -n "\$_l" \]; then$/    if [ -n "$_l" ] \&\& sroam_tiles_valid "${_l##* }"; then/')"
shmut "M12 a list with no row empties the record" S4z -e "$(sf sroam_seal_capture 's/^  if \[ "\$_rows" -eq 0 \]; then$/  if false; then/')"
# NWP-20270103-07: the surface reads the record once and appends once.
shmut "P1 the surface takes the LAST matching line" S12 -e "$(sf sroam_surface '/^      case "\$_nl\$_done" in \*"\$_nl\$_s \$_k\$_nl"\*) continue ;; esac$/d')"
shmut "P2 the surface drops the newline check" S12 -e "$(sf sroam_surface '/^    \[ -s "\$_p" \] && \[ -n "\$(tail -c 1 "\$_p" 2>\/dev\/null)" \] && _out="\$_nl\$_out"$/d')"
shmut "P3 the tail check back per row" S13 -e "$(sf sroam_surface 's/^    if \[ -n "\$_l" \]; then$/&\n      [ -s "$_p" ] \&\& [ -n "$(tail -c 1 "$_p" 2>\/dev\/null)" ] \&\& :/')"
shmut "P4 a subshell lookup per row again" S13 -e "$(sf sroam_surface 's/^    sroam_row_ok "\$_s" "\$_k" "\$_kd" "\$_x" || continue$/&\n    _l=$(sroam_record_line "$_f" "$_s" "$_k")/')"
shmut "M13 a refused merge writes the live value" S5r -e "$(sf sroam_seal_capture 's/then _v=\$_m; else _v=""; _ref=\$((_ref+1)); fi/then _v=$_m; else _ref=$((_ref+1)); fi/')"
pinmut_roamd "R1 the capture call removed from out" S8 -e '/^ *sroam_seal_capture "\$USERDIR" "\$uid"/d'
pinmut_roamd "R2 the surface call removed from in" S8 -e '/^ *sroam_surface "\$USERDIR" "\$STATE\/prefs.out"/d'
jmut "J-M1 drop \$ from the Java set" J1 -e 's/0-9_\.\/(),\$-\]+/0-9_.\/(),-]+/'
jmut "J-M2 no cap in tilesValid" J10 -e 's/value\.length() <= TILE_VALUE_MAX && //'
jmut "J-M3 A-z in the Java set" J10 -e 's/\[A-Za-z0-9_\.\/(),\$-\]+/[A-z0-9_.\/(),$-]+/'
jmut "J-M4 marker set after a malformed value" J9 -e 's/if (res\.failed == 0 && res\.malformed == 0)/if (res.failed == 0)/'
jmut "J-M5 allowlist bypassed in the apply" J6 -e 's/^            if (row == null) continue;$/            if (row == null) row = new Row(f[0], f[1], null);/'
jmut "J-M6 the apply is skipped" J1 -e 's/^        Result res = new Result();$/        Result res = new Result(); if (res != null) return res;/'
jmut "J-M7 a custom tile dropped from the waiting row" J2 -e 's/out\.add(pkg != null \&\& !installed\.test(pkg) ? "?" + t : t);/if (pkg == null || installed.test(pkg)) out.add(t);/'
jmut "J-M8 marker set after a failed put" J7 -e 's/if (res\.failed == 0 && res\.malformed == 0)/if (res.malformed == 0)/'
jmut "J-M9 marker set on a null read" J5 -e 's/^        if (lines == null || rows == null || rows\.isEmpty()) return res;$/        if (lines == null) { store.put(SECURE, APPLIED_KEY, "1"); return res; }/'
jmut "J-M10 reconcile does not rewrite the row" J3 -e '/^        store\.put(SECURE, TILES_KEY, waiting == 0/d'
jmut "J-M11 an all-waiting list reaches the live row" J8 -e '/^            if (live\.isEmpty()) continue;$/d'
jmut "J-M12 a Global row passes the list" J6 -e '/^            if (!SECURE\.equals(f\[0\]) && !SYSTEM\.equals(f\[0\])) continue;$/d'
pinmut "C1 the apply call removed" pin-call ChooserActivity.java -e '/^ *applyRoamedSettings(uid);/d'
pinmut "C2 the shown filter dropped (tile text logged)" pin-shown ChooserActivity.java -e 's/ \&\& !l\.startsWith(SettingsRoam\.PREF_PREFIX)//'
pinmut "C3 a failed read reaches the apply as empty" pin-lines ChooserActivity.java -e '/^            roamedPrefLines = lines;$/d'
pinmut "C4 the REPLACED-arm call removed" pin-replaced AppInstallReceiver.java -e '/recaptureCode(context, up, "update");/{n;d}'
pinmut "C5 the ADDED-arm call removed" pin-added AppInstallReceiver.java -e '/if (!replacing) recaptureCode(context, pkg, "new");/{n;d}'
pinmut "C6 the process-birth call removed" pin-birth NowhereApp.java -e '/SettingsRoamLive\.reconcile(this)/d'
pinmut "C7 endospore does not bake the list" pin-mk endospore.mk -e '/settings-roam\.list/d'
pinmut "C8 diaspore does not bake the list" pin-mk diaspore.mk -e '/settings-roam\.list/d'
pinmut "C9 a 19th row on the list" pin-list settings-roam.list -e '$a secure other_row'
pinmut "C10 a value in a Log line" pin-nolog SettingsRoamLive.java -e 's/"settings roam: " + landed/"settings roam: " + waiting/'
DROP='/^system screen_off_timeout$/d'
TOSEC='s/^system screen_off_timeout$/secure screen_off_timeout/'
pinmut "C11 the timeout row removed" pin-list settings-roam.list -e "$DROP"
listmut "C11b the timeout row removed (shell)" S10 shell -e "$DROP"
listmut "C11c the timeout row removed (chain)" E3 chain -e "$DROP"
jlistmut "C11d the timeout row removed (Java)" J11 -e "$DROP"
pinmut "C12 the timeout row's scope secure" pin-list settings-roam.list -e "$TOSEC"
listmut "C12b the timeout row's scope secure (shell)" S10 shell -e "$TOSEC"
pinmut "C13 the timeout row gets kind tiles" pin-list settings-roam.list -e 's/^system screen_off_timeout$/system screen_off_timeout tiles/'
pinmut "C14 the apply moved before the session's 1 min" pin-order ChooserActivity.java \
  -e '/^ *applyRoamedSettings(uid);/d' -e 's/^\( *\)\(ensureSessionScreenTimeout(uid);.*\)$/\1applyRoamedSettings(uid);\n\1\2/'
pinmut "C15 the rows swapped" pin-list settings-roam.list -e '/^secure sysui_qs_tiles tiles$/{h;d}' -e '/^system screen_off_timeout$/G'
# NWP-20261210-23: the deny set, and the sixteen Secure rows.
pinmut "D1 a Global row appended" pin-deny settings-roam.list -e '$a global window_animation_scale'
pinmut "D2 a package-keyed row appended" pin-deny settings-roam.list -e '$a secure selected_spell_checker'
pinmut "D3 an identifier appended" pin-deny settings-roam.list -e '$a secure android_id'
pinmut "D4 the panel's colour temperature appended" pin-deny settings-roam.list -e '$a secure night_display_color_temperature'
pinmut "D5 a key with its own path appended" pin-deny settings-roam.list -e '$a secure navigation_mode'
pinmut "D6 a second tiles row" pin-deny settings-roam.list -e 's/^secure tts_default_rate$/secure tts_default_rate tiles/'
LPDROP='/^secure long_press_timeout$/d'
pinmut "D7 the touch-and-hold row removed" pin-list settings-roam.list -e "$LPDROP"
listmut "D7b the touch-and-hold row removed (shell)" S11 shell -e "$LPDROP"
jlistmut "D7c the touch-and-hold row removed (Java)" J12 -e "$LPDROP"
listmut "D8 the night start row removed (chain)" E4 chain -e '/^secure night_display_custom_start_time$/d'
# J-M13 also drops the `else res.failed++;` arm after the put, or the mutant does not compile.
jmut "J-M13 the plain-row put skipped" J12 \
  -e '/^                else if (store\.put(row\.scope, row\.key, value)) res\.applied++;$/{s/.*/                else res.applied++;/;n;/^                else res\.failed++;$/d}'

# A control that must SURVIVE: a spacing edit no case can see (S12 reads the surface's log line, so the control no longer
# edits its wording). A convicted control means the suite fails on anything.
ctl=$(mktemp -p "$W"); ctllib=$(mktemp -p "$W")
sed -e "$(sf sroam_surface 's/^      _n=\$((_n+1))$/      _n=$((_n + 1))/')" "$ROAMD" > "$ctl"
if applied "$ROAMD" "$ctl" "CONTROL" && make_lib "$ctl" "$ctllib"; then
  out=""
  for sh in $SHELLS; do out="$out
$(shell_cases "$ctllib" "$sh" 2>&1)"; done
  case "$out" in
    *'FAIL '*) echo "  CONTROL CONVICTED -- the suite fails on a harmless edit"; MRC=1 ;;
    *) echo "  control survived" ;;
  esac
fi

if [ "$MRC" = 0 ]; then echo "mutants: all $KILLED convicted"; else echo "mutants: FAILED"; fi
exit "$MRC"
