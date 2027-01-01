#!/usr/bin/env bash
# test-shortcut-late.sh [<nowhere_roamd.sh>] [--mutate] -- a pinned shortcut whose owner is installed later in the
# session comes back (NWP-20261217-10).
#
# docs/product-decisions.md 2026-11-22 chose option (a): the return puts the owner's saved home-screen row back. The
# odrestore op calls `shortcut_late <uid> <pkg>`. For an owner in the record's .waiting it stages the owner's
# ShortcutService files, unloads the user, puts the saved launcher.db rows back (nowhere_seed_home put-shortcuts),
# unloads again, compares the launcher files' checksums, places by rename, and verifies after a third unload. Every
# failure here is silent on a device: a pin placed before a failed put loses the row for good (the seal then drops
# the owner and its lines); a placement after a launcher write, or one a stale reload saved over, leaves a row
# without its pin; a row inserted under a running Launcher3 without its restart collides with the next new item; an
# owner taken off .waiting after a failed attempt never gets another; a log line that names a package outlives the
# session in roam.log.
#
# shortcut_xml, shortcut_pins and shortcut_late are extracted from nowhere_roamd.sh BY ANCHOR, each exactly once,
# never copied. pm, cmd (it counts the unloads, can rewrite the live launcher file at unload 2 and can drop the
# owner's block or delete the live launcher file at unload 3), abx2xml/xml2abx (a text copy), chown, chcon,
# restorecon, am, cksum, stat and the nowhere_seed_home tool are stubbed. Every case runs under every shell found (bash, sh, dash, mksh).
#
#   L1  a waiting owner with lines: put first, then placed, three unloads, launcher restarted, record updated
#   L1b no lines recorded: placed, no tool call, no restart        L2  a package not waiting: nothing at all
#   L3  no applied marker: nothing at all                          L4  the live file changes at unload 2: raced
#   L5  the first unload fails: nothing placed                     L6  tool exit 2 and exit 6: nothing placed
#   L7  the live file already lists the owner: no second block     L8  no log line names a package, label or id
#   L9  the owner's block gone after unload 3: raced               L10 the stage dir is gone after every case
#   L11 the live launcher file is an empty document: built from the record, its cksum recorded (L11b: RACE2 races)
#   L12 shortcut_pins insert with no anchor fails, with </launcher-pins> succeeds
#   L13 the tool's malformed count and the saved line count are logged
#   L14 the live launcher file absent after unload 3: raced, verifyabsent=1
#   P1  the odrestore op calls shortcut_late in the has-code branch only, after keystore_register
#   P2  shortcut_late runs exactly three unloads and shortcut_apply one (the open unload hazard: none added)
#   G1  another live owner's two rows wiped at unload 3: both put back, guardput=2, one restart, the owner placed
#   G2  rows wiped at unload 1 and raced at unload 2: still put back    G3  no wipe: guardput=0, no restart
#   G4  no other live owner (the other one is waiting): today's tool calls    G5 the guard save exits 6: nosave, placed
#   G6  one guard put exits 6: guardfail=1, the next guard owner still put   G7 no package on roam.log or stderr
#   G8  P2 again: the guard adds no unload (NWP-20270105-07). G4 also holds a record file whose name has a newline;
#   L8 and G7 check every fixture intent, the guard owners' included
#
#   bash test-shortcut-late.sh            # the cases + the source pin
#   bash test-shortcut-late.sh --mutate   # ... plus mutants that must each CONVICT, under every shell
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

# The tool stub: an executable, because roamd runs it by path. It logs its call, notes whether the owner's package
# file was already placed (rows first), makes a -wal beside the db on success, and prints a name on stderr (as the real
# tool can: G7). With no fake db ($FX/db.rows, one "<owner> ... <intent>" line per itemType=6 row) a put prints TOOLOUT
# and exits TOOLRC. With one, save-shortcuts writes the rows of the listed owners (exit SAVERC), and put-shortcuts
# appends each of the owner's lines whose intent (the last field) is not in the db, the rest dup (exit 6 for PUTFAIL).
TOOL="$W/nowhere_seed_home"
cat > "$TOOL" <<'EOF'
#!/bin/sh
echo "tool $*" >> "$CALLS"
[ -e "$LIVE/packages/com.x.browser.xml" ] && echo "tool-after-placement" >> "$CALLS"
echo "seed_home: com.x.tool-stderr MyBankLabel" >&2
case "$1" in
  save-shortcuts)
    [ "${SAVERC:-0}" = 0 ] || exit "$SAVERC"
    [ -f "$FX/db.rows" ] || : > "$FX/db.rows"
    awk 'FILENAME == ARGV[1] { o[$0] = 1; next } ($1 in o)' "$3" "$FX/db.rows" > "$4" || exit 4
    : > "$2-wal"
    echo "saved $(grep -c '' "$4") infolder 0 badowner 0 nofolder 0"; exit 0 ;;
  put-shortcuts) ;;
  *) exit 2 ;;
esac
if [ ! -f "$FX/db.rows" ]; then
  rc="${TOOLRC:-0}"
  [ "$rc" = 0 ] && : > "$2-wal"
  printf '%s\n' "${TOOLOUT:-put 1 dup 0 occupied 0 malformed 0}"
  exit "$rc"
fi
[ "$3" = "${PUTFAIL:-}" ] && exit 6
awk -v p="$3" -v db="$FX/db.rows" 'BEGIN { while ((getline l < db) > 0) { n = split(l, f, " "); have[f[n]] = 1 } }
  $1 == p { if ($NF in have) d++; else { print >> db; have[$NF] = 1; u++ } }
  END { printf "put %d dup %d occupied 0 malformed 0\n", u, d }' "$4"
: > "$2-wal"
exit 0
EOF
chmod 755 "$TOOL"

extract() {  # $1 = script, $2 = dest lib -> 0 iff each function is found exactly once
  local f="$1" dest="$2" fn n
  : > "$dest"
  for fn in shortcut_xml shortcut_pins shortcut_late; do
    n=$(grep -c "^${fn}() {\$" "$f")
    if [ "$n" != 1 ]; then echo "EXTRACTION FAILED: ${fn}() found $n times" >&2; return 1; fi
    sed -n "/^${fn}() {\$/,/^}\$/p" "$f" >> "$dest"
  done
  cat >> "$dest" <<'STUB'
pm() { echo "pm $*" >> "$CALLS"; return 0; }
# cmd: counts the unloads in $FX/unloads; UNLOADFAIL=<n> fails the n-th; RACE2 rewrites the live launcher file at
# unload 2 (a launcher write between unload 1 and the placement); DROP3 drops the owner's block at unload 3 (a stale
# reload saved over the placement); DEL3 deletes the live launcher file at unload 3 (the asynchronous save of lynx
# 2026121101: the pin file absent while the verify reads it).
cmd() {
  local n w
  echo "cmd $*" >> "$CALLS"
  case "$*" in "shortcut unload-user --user "*) ;; *) return 0 ;; esac
  n=$(cat "$FX/unloads" 2>/dev/null); n=$(( ${n:-0} + 1 )); echo "$n" > "$FX/unloads"
  # WIPE<n>: unload n makes Launcher3 remove every pinned row (lynx 2026121101: the pin file absent 40-90 ms).
  case "$n" in 1) w="${WIPE1:-}" ;; 2) w="${WIPE2:-}" ;; 3) w="${WIPE3:-}" ;; *) w="" ;; esac
  if [ -n "$w" ] && [ -f "$FX/db.rows" ]; then : > "$FX/db.rows"; fi
  [ "$n" = "${UNLOADFAIL:-0}" ] && return 1
  if [ "$n" = 2 ] && [ -n "${RACE2:-}" ]; then echo '<!-- launcher write -->' >> "$LIVE/launchers/com.android.launcher310.xml"; fi
  if [ "$n" = 3 ] && [ -n "${DROP3:-}" ]; then
    awk '/package-name="com.x.browser"/ {d=1} !d {print} d && /^<\/package>/ {d=0}' "$LIVE/launchers/com.android.launcher310.xml" > "$FX/drop" \
      && command mv -f "$FX/drop" "$LIVE/launchers/com.android.launcher310.xml"
  fi
  if [ "$n" = 3 ] && [ -n "${DEL3:-}" ]; then command rm -f "$LIVE/launchers/com.android.launcher310.xml"; fi
  return 0
}
# abx2xml indents as Android's Abx does (setFeature indent-output): two spaces per nesting level, so a parser that
# matches tags at column zero sees none in its raw output (RF-001: L7 and L1k convict a read without shortcut_xml).
abx2xml() {
  echo "abx2xml" >> "$CALLS"
  awk '/^<\// { d-- } { s = ""; for (i = 0; i < d; i++) s = s "  "; print s $0 }
    /^<[A-Za-z]/ && !/\/>[ \t\r]*$/ && !/<\/[A-Za-z][^>]*>[ \t\r]*$/ { d++ }' "$1" > "$2"
}
xml2abx() { echo "xml2abx" >> "$CALLS"; command cp "$1" "$2"; }
# Each failure path prints an error that NAMES a package path, as the real tool does, so a helper that sends the stream
# to $LOG leaks it (L8).
chown() { echo "chown $*" >> "$CALLS"; echo "chown: $LIVE/packages/com.x.browser.xml: note" >&2; return 0; }
chcon() { echo "chcon $*" >> "$CALLS"; return 0; }
restorecon() { echo "restorecon $*" >> "$CALLS"; echo "restorecon: $LIVE/packages/com.x.browser.xml: note" >&2; return 0; }
am() { echo "am $*" >> "$CALLS"; return 0; }
cksum() { echo "cksum" >> "$CALLS"; command cksum "$@"; }
stat() { case "$2" in %u:%g) echo 10057:10057 ;; %C) echo u:object_r:app_data_file:s0:c512,c768 ;; *) return 1 ;; esac; }
_ms() { echo 1000; }
STUB
}

HDR="<?xml version='1.0' encoding='utf-8' standalone='yes' ?>"
# browserxml <uid-or-@U@>: the owner's package file (its id, label, URL and bitmap path are the L8 probes)
browserxml() {
  printf '%s\n' "$HDR" '<package name="com.x.browser" call-count="0" last-reset="0">' \
    "<shortcut id=\"s10bank\" title=\"MyBankLabel\" intent-base=\"https://bank.example/\" bitmap-path=\"/data/system_ce/$1/shortcut_service/bitmaps/com.x.browser/1010.png\" />" \
    '</package>'
}
# block <pkg> <user> <pin>: one launcher-file <package> block
block() { printf '%s\n' "<package package-name=\"$1\" package-user=\"$2\">" "<pin value=\"$3\" />" '</package>'; }

# suite <roamd> <shell> [quiet] -> 0 iff every check holds under that shell
suite() {
  local sut="$1" sh="$2" quiet="${3:-}" p=0 x=0
  local d; d=$(mktemp -d -p "$W") || exit 2
  local lib="$d/lib.sh" root="$d/root" st="$d/state" fx="$d/fx" clog="$d/clog" all="$d/all" calls="$d/calls" err="$d/err"
  local live="$d/root/ce/10/shortcut_service" rec="$d/root/user/10/com.nowhere.chooser/files/nowhere-shortcuts"
  local stg="$d/root/ce/10/.nowhere-shortcuts-late-stage" ldb="$d/root/user/10/com.android.launcher3/databases/launcher.db"
  local LL="$d/root/ce/10/shortcut_service/launchers/com.android.launcher310.xml"
  ok() { p=$((p+1)); [ -n "$quiet" ] || printf '  ok   [%s] %s\n' "$sh" "$1"; }
  no() { x=$((x+1)); printf '  FAIL [%s] %s\n' "$sh" "$1"; }
  # chk <id> <text> <cmd...>: the id is what a mutant names
  chk() { local id="$1" t="$2"; shift 2; if "$@"; then ok "$id $t"; else no "$id $t"; fi; }
  : > "$all"; : > "$err"
  local have=yes f
  if ! extract "$sut" "$lib"; then
    have=no
    for f in L1 L1b L2 L3 L4 L5 L6 L7 L8 L9 L10 L11 L12 L13 L14 G1 G2 G3 G4 G5 G6 G7; do no "$f not run: shortcut_late is not in the script"; done
  fi

  # run "<VAR=val ...>" [<pkg>]: one shortcut_late call for user 10 under $sh, with the logs fresh
  run() {
    local e="$1" pk="${2:-com.x.browser}"
    : > "$clog"; : > "$calls"; rm -f "$fx/unloads"
    # shellcheck disable=SC2086
    env $e FX="$fx" STATE="$st" LOG="$clog" CALLS="$calls" LIVE="$live" SHORTCUT_CE_ROOT="$root/ce" \
      SHORTCUT_USER_ROOT="$root/user" SEEDHOME_TOOL="$TOOL" "$sh" -c '. "$1"; shift; "$@"' x "$lib" shortcut_late 10 "$pk" \
      </dev/null >/dev/null 2>>"$err"
    cat "$clog" >> "$all"
  }
  # reset: user 10 signed in, its apply ran; the record holds com.x.keep (placed at sign-in) and com.x.browser
  # (waiting, with a bitmap and a saved row); the live launcher file holds com.x.keep's block and another user's.
  reset() {
    rm -rf "$root" "$st" "$fx"
    mkdir -p "$live/packages" "$live/launchers" "$live/bitmaps" "$rec/packages" "$rec/launchers" "$rec/bitmaps/com.x.browser" \
      "$st" "$fx" "${ldb%/*}"
    : > "$st/.shortcutsapplied.10"
    printf '%s\n' "$HDR" '<user locales="en-US" />' > "$rec/user.xml"
    printf '%s\n' "$HDR" '<user locales="en-US" />' > "$live/shortcuts.xml"
    browserxml @U@ > "$rec/packages/com.x.browser.xml"
    printf 'PNG1010' > "$rec/bitmaps/com.x.browser/1010.png"
    { printf '%s\n' "$HDR" '<launcher-pins package-name="com.android.launcher3" launcher-user="@U@">'
      block com.x.keep @U@ k1; block com.x.browser @U@ s10bank; printf '%s\n' '</launcher-pins>'; } > "$rec/launchers/com.android.launcher3.xml"
    { printf '%s\n' "$HDR" '<launcher-pins package-name="com.android.launcher3" launcher-user="10">'
      block com.x.keep 10 k1; block com.x.foreign 100 f1; printf '%s\n' '</launcher-pins>'; } > "$LL"
    printf '%s\n' com.x.browser com.x.later > "$rec/.waiting"
    printf '%s\n' 'com.x.browser 1 6 0 0 2 1 1 68747470733a2f2f62616e6b' 'com.x.later 1 6 0 0 3 1 1 6c61746572' > "$rec/homerows"
    : > "$ldb"
  }
  logs() { [ "$(grep -c 'shortcuts: late return for user 10: ' "$clog")" = 1 ] && grep -qF -- "$1" "$clog"; }
  nolog() { [ ! -s "$clog" ]; }
  n() { local c; c=$(grep -c -- "$1" "$calls" 2>/dev/null); echo "${c:-0}"; }
  waiting() { grep -qxF com.x.browser "$rec/.waiting" 2>/dev/null; }
  notwaiting() { [ -f "$rec/.waiting" ] && ! grep -qxF com.x.browser "$rec/.waiting" && grep -qxF com.x.later "$rec/.waiting"; }
  lines() { [ "$(grep -c '^com.x.browser ' "$rec/homerows" 2>/dev/null)" = 1 ]; }
  nolines() { [ -f "$rec/homerows" ] && ! grep -q '^com.x.browser ' "$rec/homerows" && grep -q '^com.x.later ' "$rec/homerows"; }
  nblk() { local c; c=$(grep -c 'package-name="com.x.browser" package-user="10"' "$LL" 2>/dev/null); echo "${c:-0}"; }
  placed() { [ "$(cat "$live/packages/com.x.browser.xml" 2>/dev/null)" = "$(browserxml 10)" ]; }
  nothing() { [ ! -e "$live/packages/com.x.browser.xml" ] && [ ! -e "$live/bitmaps/com.x.browser" ] && [ "$(nblk)" = 0 ]; }
  stopped() { [ "$(n '^am force-stop --user 10 com.android.launcher3$')" = 1 ]; }
  nostop() { [ "$(n '^am ')" = 0 ]; }
  nostage() { [ ! -e "$stg" ]; }
  eqv() { [ "$1" = "$2" ]; }
  # The guard fixtures: a record package file for each live owner, and the fake launcher.db rows.
  live_owner() { local o; for o in "$@"; do printf '%s\n' "$HDR" "<package name=\"$o\" />" > "$rec/packages/$o.xml"; done; }
  dbrow() { printf '%s 1 6 0 0 %s 1 1 %s\n' "$1" "$2" "$3" >> "$fx/db.rows"; }
  ndb() { local c; c=$(grep -c "^$1 " "$fx/db.rows" 2>/dev/null); echo "${c:-0}"; }

  if [ "$have" = yes ]; then
    # L1 a waiting owner with lines
    reset; run ""
    chk L1a "the put ran once: put-shortcuts <launcher.db> <owner> <homerows>" eqv "$(n "^tool put-shortcuts $ldb com.x.browser $rec/homerows\$")$(n '^tool ')" 11
    chk L1b1 "the put ran before any file was placed (rows first)" eqv "$(n '^tool-after-placement')" 0
    chk L1c "the package file placed, converted to user 10" placed
    chk L1d "the bitmap placed" cmp -s "$live/bitmaps/com.x.browser/1010.png" "$rec/bitmaps/com.x.browser/1010.png"
    chk L1e "the owner's block inserted once, the other owners' blocks intact" \
      eqv "$(nblk) $(grep -c 'com.x.keep" package-user="10"' "$LL") $(grep -c 'com.x.foreign" package-user="100"' "$LL") $(grep -c '^</launcher-pins>' "$LL")" "1 1 1 1"
    chk L1f "three unloads" eqv "$(n '^cmd shortcut unload-user --user 10$')" 3
    chk L1g "the launcher force-stopped once (the put inserted a row)" stopped
    chk L1h "the owner is off .waiting, the other waiting owner kept" notwaiting
    chk L1i "the owner's homerows line dropped, the other owner's kept" nolines
    chk L1j "the -wal took launcher.db's owner and label" \
      eqv "$(n "^chown 10057:10057 $ldb-wal\$")$(n "^chcon -h u:object_r:app_data_file:s0:c512,c768 $ldb-wal\$")" 11
    chk L1k "placed: one log line with the counts" logs ': placed rows put=1 dup=0 occupied=0 malformed=0 lines=1 emptypin=0 verifyabsent=0 guard=0 guardput=0 guardfail=0 0 ms (NWP-20261217-10)'
    chk L1l "the record files stay 0600" eqv "$(find "$rec/.waiting" "$rec/homerows" -perm 600 | wc -l | tr -d ' ')" 2
    chk L10 "L1: the stage dir is gone" nostage

    # L1b no lines recorded for the owner
    reset; printf '%s\n' 'com.x.later 1 6 0 0 3 1 1 6c61746572' > "$rec/homerows"; run ""
    chk L1b "no lines: placed, no tool call, no force-stop" eqv "$(placed && echo y)$(n '^tool ')$(nostop && echo y)" y0y
    chk L1b2 "no lines: the owner is off .waiting" notwaiting
    chk L1b3 "no lines: placed, with zero counts" logs ': placed rows put=0 dup=0 occupied=0 malformed=0 lines=0 emptypin=0 verifyabsent=0 '
    chk L10 "L1b: the stage dir is gone" nostage

    # L2 a package not waiting (its package file is in the record)
    reset; printf '%s\n' com.x.later > "$rec/.waiting"; run ""
    chk L2 "a package not waiting: no unload, no tool, no log line, nothing placed" \
      eqv "$(n '^cmd ')$(n '^tool ')$(nolog && echo y)$(nothing && echo y)" 00yy
    chk L10 "L2: the stage dir is gone" nostage

    # L3 no applied marker (and a stale stage from an earlier attempt)
    reset; rm -f "$st/.shortcutsapplied.10"; mkdir -p "$stg/.w"; run ""
    chk L3 "no applied marker: no unload, no tool, no log line, nothing placed" \
      eqv "$(n '^cmd ')$(n '^tool ')$(nolog && echo y)$(nothing && echo y)" 00yy
    chk L10 "L3: the stage dir is gone" nostage

    # L4 the live launcher file changes at unload 2
    reset; run "RACE2=1"
    chk L4 "the live file changed at unload 2: nothing placed" nothing
    chk L4b "raced: the owner stays waiting with its lines" eqv "$(waiting && echo y)$(lines && echo y)" yy
    chk L4c "raced: the launcher force-stopped (the put inserted)" stopped
    chk L4d "raced: logged, two unloads" eqv "$(logs ': raced rows put=1 dup=0 occupied=0 malformed=0 lines=1 emptypin=0 verifyabsent=0 ' && echo y)$(n '^cmd shortcut unload-user')" y2
    chk L10 "L4: the stage dir is gone" nostage

    # L5 the first unload fails
    reset; run "UNLOADFAIL=1"
    chk L5 "unload 1 fails: nothing placed, no tool call, the owner waiting with its lines" \
      eqv "$(nothing && echo y)$(n '^tool ')$(waiting && echo y)$(lines && echo y)" y0yy
    chk L5b "unload-failed is logged" logs ': unload-failed rows put=0 dup=0 occupied=0 malformed=0 lines=0 emptypin=0 verifyabsent=0 '
    chk L10 "L5: the stage dir is gone" nostage
    # L5c the second unload fails after a put
    reset; run "UNLOADFAIL=2"
    chk L5c "unload 2 fails: nothing placed, waiting with its lines, launcher restarted" \
      eqv "$(nothing && echo y)$(waiting && echo y)$(lines && echo y)$(stopped && echo y)" yyyy
    chk L10 "L5c: the stage dir is gone" nostage

    # L6 tool exit 2 (a tool that predates the mode), then exit 6 (a db error)
    for f in 2:nomode 6:dbfail; do
      reset; run "TOOLRC=${f%%:*}"
      chk "L6" "tool exit ${f%%:*}: nothing placed" nothing
      chk "L6b" "tool exit ${f%%:*}: no unload 2" eqv "$(n '^cmd shortcut unload-user')" 1
      chk "L6c" "tool exit ${f%%:*}: the owner waiting, its lines kept" eqv "$(waiting && echo y)$(lines && echo y)" yy
      chk "L6d" "tool exit ${f%%:*}: no force-stop" nostop
      chk "L6e" "tool exit ${f%%:*}: logged ${f#*:}" logs ": ${f#*:} rows put=0 dup=0 occupied=0 malformed=0 lines=1 emptypin=0 verifyabsent=0 "
      chk L10 "L6 exit ${f%%:*}: the stage dir is gone" nostage
    done

    # L7 the live launcher file already lists the owner
    reset
    { printf '%s\n' "$HDR" '<launcher-pins package-name="com.android.launcher3" launcher-user="10">'
      block com.x.keep 10 k1; block com.x.browser 10 s10bank; printf '%s\n' '</launcher-pins>'; } > "$LL"
    run ""
    chk L7 "the live file lists the owner: one block, not two" eqv "$(nblk)" 1
    chk L7b "the live file lists the owner: placed, off .waiting" eqv "$(placed && echo y)$(notwaiting && echo y)" yy
    chk L10 "L7: the stage dir is gone" nostage

    # L9 a stale reload drops the owner's block between unload 2 and unload 3
    reset; run "DROP3=1"
    chk L9 "the block gone after unload 3: raced" logs ': raced rows put=1 dup=0 occupied=0 malformed=0 lines=1 emptypin=0 verifyabsent=0 '
    chk L9b "raced after placement: the owner waiting with its lines" eqv "$(waiting && echo y)$(lines && echo y)" yy
    chk L9c "raced after placement: the launcher force-stopped" stopped
    chk L10 "L9: the stage dir is gone" nostage

    # L11 the live launcher file is an empty document (the HDR line only: the launcher has no other pin)
    reset; printf '%s\n' "$HDR" > "$LL"; run ""
    chk L11 "an empty live document: placed, three unloads, emptypin=1" \
      eqv "$(placed && echo y)$(n '^cmd shortcut unload-user --user 10$')$(logs ': placed rows put=1 dup=0 occupied=0 malformed=0 lines=1 emptypin=1 verifyabsent=0 ' && echo y)" y3y
    chk L11a "an empty live document: the placed file lists the owner for user 10" \
      eqv "$(env "$sh" -c '. "$1"; shortcut_pins list "$2"' x "$lib" "$LL" 2>/dev/null)" "com.x.browser 10"
    chk L11c "an empty live document: off .waiting, its lines dropped" eqv "$(notwaiting && echo y)$(nolines && echo y)" yy
    chk L10 "L11: the stage dir is gone" nostage
    # L11b the same, with a launcher write at unload 2: the recorded cksum (not "absent") catches it
    reset; printf '%s\n' "$HDR" > "$LL"; run "RACE2=1"
    chk L11b "an empty live document written at unload 2: raced, nothing placed, waiting with its lines" \
      eqv "$(logs ': raced rows put=1 ' && echo y)$(nothing && echo y)$(waiting && echo y)$(lines && echo y)" yyyy
    chk L10 "L11b: the stage dir is gone" nostage

    # L12 shortcut_pins insert: no anchor inserts nothing and fails; the end tag succeeds
    local ins="$d/ins" blk="$d/blk" rc1 rc2
    block com.x.browser 10 s10bank > "$blk"
    printf '%s\n' "$HDR" > "$ins"
    env "$sh" -c '. "$1"; shortcut_pins insert "$2" "$3"' x "$lib" "$blk" "$ins" >/dev/null 2>&1; rc1=$?
    printf '%s\n' "$HDR" '<launcher-pins package-name="com.android.launcher3" launcher-user="10">' '</launcher-pins>' > "$ins"
    env "$sh" -c '. "$1"; shortcut_pins insert "$2" "$3"' x "$lib" "$blk" "$ins" >/dev/null 2>&1; rc2=$?
    chk L12 "insert with no anchor exits non-zero, with </launcher-pins> exits 0" eqv "$([ "$rc1" != 0 ] && echo y)$rc2" y0

    # L13 the tool reports two malformed lines: logged with the owner's saved line count
    # (exported: run's `env $e` splits a value at its spaces)
    reset; export TOOLOUT='put 1 dup 3 occupied 0 malformed 2'; run ""; unset TOOLOUT
    chk L13 "malformed=2 lines=1 logged (the tool's 8th field, the saved line count)" \
      logs ': placed rows put=1 dup=3 occupied=0 malformed=2 lines=1 emptypin=0 verifyabsent=0 '
    chk L10 "L13: the stage dir is gone" nostage

    # L14 the live launcher file deleted at unload 3 (an asynchronous save): raced, counted
    reset; run "DEL3=1"
    chk L14 "the launcher file absent after unload 3: raced, verifyabsent=1" \
      logs ': raced rows put=1 dup=0 occupied=0 malformed=0 lines=1 emptypin=0 verifyabsent=1 '
    chk L14b "absent after unload 3: the owner waiting with its lines" eqv "$(waiting && echo y)$(lines && echo y)" yy
    chk L10 "L14: the stage dir is gone" nostage

    # G1 a live other owner (two rows) wiped at unload 3; the waiting owner's own row is a dup, so only the guard
    # put inserts and only it can ask for the restart
    reset; live_owner com.x.keep; dbrow com.x.keep 0 6b31; dbrow com.x.keep 1 6b32
    dbrow com.x.browser 2 68747470733a2f2f62616e6b; run "WIPE3=1"
    chk G1 "rows wiped at unload 3: both put back, the waiting owner placed" eqv "$(ndb com.x.keep)$(placed && echo y)" 2y
    chk G1b "one save before UNLOAD 1, one guard put" \
      eqv "$(n "^tool save-shortcuts $ldb $stg/.w/gown $stg/.w/guard\$")$(n "^tool put-shortcuts $ldb com.x.keep $stg/.w/guard\$")" 11
    chk G1c "the launcher restarted once (the guard put inserted)" stopped
    chk G1d "logged guard=1 guardput=2 guardfail=0" \
      logs ': placed rows put=0 dup=1 occupied=0 malformed=0 lines=1 emptypin=0 verifyabsent=0 guard=1 guardput=2 guardfail=0 '
    chk G1e "the owner off .waiting, three unloads" eqv "$(notwaiting && echo y)$(n '^cmd shortcut unload-user --user 10$')" y3
    chk L10 "G1: the stage dir is gone" nostage

    # G2 rows wiped at unload 1, then raced at unload 2: the put-back still runs
    reset; live_owner com.x.keep; dbrow com.x.keep 0 6b31; dbrow com.x.keep 1 6b32; run "WIPE1=1 RACE2=1"
    chk G2 "wiped at unload 1, raced: both rows put back" \
      eqv "$(ndb com.x.keep)$(logs ': raced rows put=1 dup=0 occupied=0 malformed=0 lines=1 emptypin=0 verifyabsent=0 guard=1 guardput=2 guardfail=0 ' && echo y)" 2y
    chk G2b "raced: nothing placed, the owner waiting, the launcher restarted" \
      eqv "$(nothing && echo y)$(waiting && echo y)$(stopped && echo y)" yyy
    chk L10 "G2: the stage dir is gone" nostage

    # G3 no wipe: every saved row is still there, so the put-back inserts nothing and nothing restarts
    reset; live_owner com.x.keep; dbrow com.x.keep 0 6b31; dbrow com.x.keep 1 6b32
    dbrow com.x.browser 2 68747470733a2f2f62616e6b; run ""
    chk G3 "no wipe: guardput=0, the line otherwise as today" \
      logs ': placed rows put=0 dup=1 occupied=0 malformed=0 lines=1 emptypin=0 verifyabsent=0 guard=1 guardput=0 guardfail=0 '
    chk G3b "no wipe: no restart, two rows, three tool calls" eqv "$(nostop && echo y)$(ndb com.x.keep)$(n '^tool ')" y23
    chk L10 "G3: the stage dir is gone" nostage

    # G4 the record's other owner is waiting: no guard owner, exactly today's calls. A record file whose name holds a
    # newline ("com.x.keep" on its first line) is no guard owner either: com.x.keep has no record file of its own.
    reset; live_owner com.x.later; printf '%s\n' "$HDR" '<package name="com.x.keep" />' > "$rec/packages/com.x.keep
bad.xml"
    dbrow com.x.keep 0 6b31; run ""
    chk G4 "no guard owner: one tool call (L1a's), guard=0" \
      eqv "$(n '^tool ')$(n "^tool put-shortcuts $ldb com.x.browser $rec/homerows\$")$(logs ' verifyabsent=0 guard=0 guardput=0 guardfail=0 ' && echo y)" 11y
    chk G4b "no guard owner: placed, three unloads, one restart" \
      eqv "$(placed && echo y)$(n '^cmd shortcut unload-user --user 10$')$(stopped && echo y)" y3y
    chk L10 "G4: the stage dir is gone" nostage

    # G5 the guard save exits 6: nosave, no guard put, the waiting owner still placed
    reset; live_owner com.x.keep; dbrow com.x.keep 0 6b31; run "SAVERC=6 WIPE3=1"
    chk G5 "save exit 6: guard=nosave, the owner placed and off .waiting" \
      eqv "$(logs ': placed rows put=1 dup=0 occupied=0 malformed=0 lines=1 emptypin=0 verifyabsent=0 guard=nosave guardput=0 guardfail=0 ' && echo y)$(placed && echo y)$(notwaiting && echo y)" yyy
    chk G5b "save exit 6: no guard put" eqv "$(n '^tool put-shortcuts .* com.x.keep ')" 0
    chk L10 "G5: the stage dir is gone" nostage

    # G6 the first guard owner's put exits 6: counted, the next guard owner is still put
    # (com.x.keep sorts before com.x.other in every collation, so the failed put is the first one)
    reset; live_owner com.x.keep com.x.other; dbrow com.x.keep 0 6b31; dbrow com.x.keep 1 6b32; dbrow com.x.other 3 6b33
    run "PUTFAIL=com.x.keep WIPE3=1"
    chk G6 "one guard put exits 6: guardfail=1, the next owner's row put back" \
      eqv "$(ndb com.x.keep)$(ndb com.x.other)$(logs ' guard=2 guardput=1 guardfail=1 ' && echo y)" 01y
    chk G6b "one guard put exits 6: placed, restarted once" eqv "$(placed && echo y)$(stopped && echo y)" yy
    chk L10 "G6: the stage dir is gone" nostage

    # L8 no log line, in any case above, names a package, a label, an id or a URL
    # (every fixture intent: the waiting owners' and each guard owner's, so a log of the saved guard rows convicts)
    chk L8 "no log line names a package, label, id, URL or intent" \
      eqv "$( [ -s "$all" ] && echo y)$(grep -cF -e 'com.x.' -e 'MyBankLabel' -e 's10bank' -e 'bank.example' -e '6c61746572' \
        -e '68747470733a2f2f62616e6b' -e '6b31' -e '6b32' -e '6b33' "$all")" y0
    # G7 the same over stderr, the guard's calls included (the stubs print names there)
    chk G7 "no stderr line names a package, label, id, URL or intent" \
      eqv "$(grep -cF -e 'com.x.' -e 'MyBankLabel' -e 's10bank' -e 'bank.example' -e '6c61746572' \
        -e '68747470733a2f2f62616e6b' -e '6b31' -e '6b32' -e '6b33' "$err")" 0
  fi

  # P1 the odrestore op: one call in the has-code branch, after keystore_register; none in the no-code branch
  local arm nocode hascode a b
  arm=$(awk '/^  odrestore\)$/{f=1;print;next} f&&/^  [a-z-]+\)$/{exit} f{print}' "$sut")
  nocode=$(printf '%s\n' "$arm" | awk '/^    if \[ "\$_odcode" = no \]; then$/{f=1;next} f&&/^    else$/{exit} f{print}')
  hascode=$(printf '%s\n' "$arm" | awk '/^    if \[ "\$_odcode" = no \]; then$/{f=1;next} f&&/^    else$/{g=1;next} g&&/^    fi$/{exit} g{print}')
  a=$(printf '%s\n' "$hascode" | grep -n '^      keystore_register "\$pkg" "\$_odns"$' | head -n 1 | cut -d: -f1)
  b=$(printf '%s\n' "$hascode" | grep -n '^      shortcut_late "\$uid" "\$pkg"' | head -n 1 | cut -d: -f1)
  if [ -n "$nocode" ] && [ -n "$hascode" ] && [ "$(printf '%s\n' "$hascode" | grep -c 'shortcut_late ')" = 1 ] \
    && [ "$(printf '%s\n' "$nocode" | grep -c 'shortcut_late')" = 0 ] && [ -n "$a" ] && [ -n "$b" ] && [ "$b" -gt "$a" ]; then
    ok "P1 odrestore calls shortcut_late \"\$uid\" \"\$pkg\" once in the has-code branch, after keystore_register, never in the no-code branch"
  else
    no "P1 odrestore's shortcut_late call missing, repeated, misplaced or in the no-code branch"
  fi

  # P2 the unloads: three in shortcut_late, one in shortcut_apply. The live unload can drop pins (lynx 2026121101); this
  # slice adds none and removes none.
  local u1 u2
  u1=$(sed -n '/^shortcut_late() {$/,/^}$/p' "$sut" | grep -c '^[^#]*cmd shortcut unload-user')
  u2=$(sed -n '/^shortcut_apply() {$/,/^}$/p' "$sut" | grep -c '^[^#]*cmd shortcut unload-user')
  chk P2 "shortcut_late runs exactly three unloads and shortcut_apply one" eqv "$u1 $u2" "3 1"
  chk G8 "the guard adds no unload: still three in shortcut_late, one in shortcut_apply" eqv "$u1 $u2" "3 1"

  rm -rf "$d"
  [ -n "$quiet" ] || printf '  [%s] (%d ok, %d failed)\n' "$sh" "$p" "$x"
  [ "$x" = 0 ]
}

RC=0
for s in $SHELLS; do
  echo "== as committed [$s] =="
  suite "$SUT" "$s" || RC=1
done
if [ "$MUTATE" = no ]; then echo; [ "$RC" = 0 ] && echo "suite passed" || echo "suite FAILED"; exit $RC; fi
[ "$RC" = 0 ] || { echo; echo "suite already failing -- fix that before mutating"; exit $RC; }

echo; echo "== mutations (each MUST be convicted under every shell, by the assertion its label names) =="
MRC=0
# mutant <label> <assertion id> <awk program>: the program rewrites roamd's text, with the anchors in ENVIRON. A
# mutant that changes nothing is not evidence. Convicted only when the suite fails AND the named assertion is among
# its failures, under each shell's own tag.
mutant() {
  local m sh out; m=$(mktemp -p "$W")
  awk "$3" "$SUT" > "$m" 2>/dev/null
  if [ ! -s "$m" ] || cmp -s "$m" "$SUT"; then
    printf '  ⚠ NOT APPLIED  %s -- the transform changed nothing; NOT a conviction\n' "$1"; MRC=1; rm -f "$m"; return
  fi
  for sh in $SHELLS; do
    out=$(suite "$m" "$sh" quiet 2>&1)
    if [ $? = 0 ]; then printf '  ⚠ SURVIVED  %s [%s]\n' "$1" "$sh"; MRC=1
    elif [ -z "$(printf '%s\n' "$out" | grep -F "FAIL [$sh] $2 ")" ]; then printf '  ⚠ NOT BY %s  %s [%s]\n' "$2" "$1" "$sh"; printf '%s\n' "$out" | sed 's/^/        /'; MRC=1
    else printf '  convicted by %-4s %s [%s]\n' "$2" "$1" "$sh"; fi
  done
  rm -f "$m"
}
# Each anchor is an exact line of shortcut_late (or the odrestore op) and must be there exactly once.
export A_WAIT='  grep -qxF -- "$_pkg" "$_rec/.waiting" 2>/dev/null || return 0'
export A_RACED='    [ "$_bad" = 0 ] || { _cls=raced; break; }'
export A_V3='    # VERIFY: UNLOAD 3 saves what the service holds; a good placement survives it.'
export A_VSTART='    _cls=raced'
export A_ROWS='    # ROWS FIRST: the owner'"'"'s saved home-screen rows, before any ShortcutService file is placed.'
export A_U2='    # UNLOAD 2, then the checksums: a launcher file written since unload 1 places nothing.'
export A_WNEW='    { awk -v p="$_pkg" '"'"'$0 != p'"'"' "$_rec/.waiting" > "$_rec/.waiting.new" && chmod 600 "$_rec/.waiting.new" \'
export A_NOMODE='        2) _cls=nomode; break ;;'
export A_STOP='  [ "$_stop" = yes ] && am force-stop --user "$_uid" com.android.launcher3 </dev/null >/dev/null 2>&1'
export A_DECL='  local _rows=0; local _put=0; local _dup=0; local _occ=0; local _mal=0; local _emp=0; local _vab=0; local _stop=no'
export A_LOG='  echo "[roamd] shortcuts: late return for user $_uid: $_cls rows put=$_put dup=$_dup occupied=$_occ malformed=$_mal lines=$_rows emptypin=$_emp verifyabsent=$_vab guard=$_gw guardput=$_gput guardfail=$_gfail $(( $(_ms 2>/dev/null) - ${_t0:-0} )) ms (NWP-20261217-10)" >> "$LOG"'
export A_INSEND='    END { if (mode == "insert" && nb > 0 && !ins) exit 3 }'
export A_EMPTY="        if ! grep -q '^<launcher-pins' \"\$_stg/.w/l\" 2>/dev/null; then"
export A_CK='        printf '"'"'%s %s\n'"'"' "$_n" "$_c" >> "$_stg/.w/ck" 2>/dev/null || _bad=1'
export A_VAB='      [ -e "$_f" ] || _vab=$((_vab+1))'
export A_NORM1='          && shortcut_xml "$_uid" "$_uid" "$_stg/.w/r" "$_stg/.w/l"; } 2>/dev/null || { _bad=1; continue; }'
export A_NORM3='      shortcut_xml "$_uid" "$_uid" "$_stg/.w/r" "$_stg/.w/v" 2>/dev/null || continue'
export A_NOCODE='      _odt5=$_odt4; _odt6=$_odt4; _odt7=$_odt4; _odt8=$_odt4; _odt11=$_odt4; _odt12=$_odt4'
export A_GUARD='    # GUARD: the other live owners'"'"' home-screen rows, saved before UNLOAD 1. A guard owner has a record package file'
export A_U1C='    # UNLOAD 1: the live launcher files are read only after it.'
export A_U1SET='    _u1=yes'
export A_GWAIT='      grep -qxF -- "$_n" "$_rec/.waiting" 2>/dev/null && continue'
export A_GSAVE='        _out=$("$_tool" save-shortcuts "$_ldb" "$_stg/.w/gown" "$_stg/.w/guard" </dev/null 2>/dev/null) || _gw=nosave'
export A_GBACK='  if [ "$_u1" = yes ] && [ "$_gw" != nosave ] && [ -s "$_stg/.w/guard" ]; then'
export A_GSTOP='      _gput=$((_gput+_cnt)); [ "$_cnt" = 0 ] || _stop=yes'
export A_GFAIL='      if [ "$_rc" != 0 ]; then _gfail=$((_gfail+1)); continue; fi'
export A_GNL='      case "$_n" in *"$_nl"*) continue ;; esac'
for l in "$A_WAIT" "$A_RACED" "$A_V3" "$A_VSTART" "$A_ROWS" "$A_U2" "$A_WNEW" "$A_NOMODE" "$A_STOP" "$A_DECL" "$A_LOG" "$A_NORM1" \
  "$A_NORM3" "$A_NOCODE" "$A_INSEND" "$A_EMPTY" "$A_CK" "$A_VAB" "$A_GUARD" "$A_U1C" "$A_U1SET" "$A_GWAIT" "$A_GSAVE" "$A_GBACK" \
  "$A_GSTOP" "$A_GFAIL" "$A_GNL"; do
  [ "$(grep -cxF -- "$l" "$SUT")" = 1 ] || { echo "EXTRACTION FAILED: anchor line not unique in $SUT: $l" >&2; exit 2; }
done
mutant "M1 a package not waiting is placed (the .waiting guard removed)" L2 \
  '$0 == ENVIRON["A_WAIT"] {next} {print}'
mutant "M2 no checksum compare after unload 2" L4 \
  '$0 == ENVIRON["A_RACED"] {print "    _bad=0"; next} {print}'
mutant "M3 no third unload" L9 \
  '$0 == ENVIRON["A_V3"] {print; getline; print "    if false; then _cls=unload-failed; break; fi"; next} {print}'
mutant "M4 no verify after the third unload" L9 \
  '$0 == ENVIRON["A_VSTART"] {print "    _cls=placed"; next} {print}'
mutant "M5 placed before the put (the rows block moved after the placement)" L6 \
  '$0 == ENVIRON["A_ROWS"] {h=1} $0 == ENVIRON["A_U2"] {h=0} h {b = b $0 "\n"; next} $0 == ENVIRON["A_V3"] {printf "%s", b} {print}'
mutant "M6 the owner kept on .waiting after success" L1h \
  '$0 == ENVIRON["A_WNEW"] {sub(/\$0 != p/, "1")} {print}'
mutant "M7 the owner's lines dropped after a failed put" L6c \
  '$0 == ENVIRON["A_NOMODE"] {print "        2) awk -v p=\"$_pkg\" '"'"'$1 != p'"'"' \"$_rec/homerows\" > \"$_rec/homerows.new\"; mv -f \"$_rec/homerows.new\" \"$_rec/homerows\"; _cls=nomode; break ;;"; next} {print}'
mutant "M8 no force-stop after a put" L1g \
  '$0 == ENVIRON["A_STOP"] {next} {print}'
mutant "M9 no force-stop when a put was followed by a race" L4c \
  '$0 == ENVIRON["A_RACED"] {print "    [ \"$_bad\" = 0 ] || { _cls=raced; _stop=no; break; }"; next} {print}'
mutant "M10 force-stop with no rows" L1b \
  '$0 == ENVIRON["A_DECL"] {print "  local _rows=0; local _put=0; local _dup=0; local _occ=0; local _stop=yes"; next} {print}'
mutant "M11 the log line names the package" L8 \
  '$0 == ENVIRON["A_LOG"] {sub(/late return for user \$_uid:/, "late return for user $_uid $_pkg:")} {print}'
mutant "M12 the call in the no-code branch" P1 \
  '$0 == ENVIRON["A_NOCODE"] {print; print "      shortcut_late \"$uid\" \"$pkg\""; next} {print}'
mutant "M13 the live launcher file read raw, not normalized, before the duplicate check (RF-001)" L7 \
  '$0 == ENVIRON["A_NORM1"] {print "          && cp \"$_stg/.w/r\" \"$_stg/.w/l\"; } 2>/dev/null || { _bad=1; continue; }"; next} {print}'
mutant "M14 the placed launcher file read raw, not normalized, at the verify (RF-001)" L1k \
  '$0 == ENVIRON["A_NORM3"] {print "      cp \"$_stg/.w/r\" \"$_stg/.w/v\" 2>/dev/null || continue"; next} {print}'
mutant "M15 insert exits 0 when it inserted nothing" L12 \
  '$0 == ENVIRON["A_INSEND"] {next} {print}'
mutant "M16 no empty-document fallback (the insert path runs on it)" L11 \
  '$0 == ENVIRON["A_EMPTY"] {print "        if false; then"; next} {print}'
mutant "M17 the empty document recorded as absent, not by its cksum" L11 \
  '$0 == ENVIRON["A_CK"] {print "        if grep -q \"^<launcher-pins\" \"$_f\" 2>/dev/null; then printf \"%s %s\\n\" \"$_n\" \"$_c\" >> \"$_stg/.w/ck\"; else printf \"%s absent\\n\" \"$_n\" >> \"$_stg/.w/ck\"; fi 2>/dev/null || _bad=1"; next} {print}'
mutant "M18 malformed= logs the dup count" L13 \
  '$0 == ENVIRON["A_LOG"] {sub(/malformed=\$_mal/, "malformed=$_dup")} {print}'
mutant "M19 a fourth unload before the verify" P2 \
  '$0 == ENVIRON["A_V3"] {print "    cmd shortcut unload-user --user \"$_uid\" </dev/null >/dev/null 2>&1"} {print}'
mutant "M20 verifyabsent never counted" L14 \
  '$0 == ENVIRON["A_VAB"] {next} {print}'
mutant "U1 the put-back skipped after a raced loop" G2 \
  '$0 == ENVIRON["A_GBACK"] {sub(/\[ "\$_u1" = yes \]/, "[ \"$_u1\" = yes ] \\&\\& [ \"$_cls\" != raced ]")} {print}'
mutant "U2 the guard taken after UNLOAD 1" G2 \
  '$0 == ENVIRON["A_GUARD"] {h=1} $0 == ENVIRON["A_U1C"] {h=0} h {b = b $0 "\n"; next} {print} $0 == ENVIRON["A_U1SET"] {printf "%s", b}'
mutant "U3 a waiting owner included in the guard" G4 \
  '$0 == ENVIRON["A_GWAIT"] {next} {print}'
mutant "U4 the restart not set after a guard put" G1c \
  '$0 == ENVIRON["A_GSTOP"] {print "      _gput=$((_gput+_cnt))"; next} {print}'
mutant "U5 a guard save failure ends the return" G5 \
  '$0 == ENVIRON["A_GSAVE"] {sub(/\|\| _gw=nosave$/, "|| { _gw=nosave; _cls=dbfail; break; }")} {print}'
mutant "U6 a failed guard put ends the loop" G6 \
  '$0 == ENVIRON["A_GFAIL"] {sub(/continue; fi$/, "break; fi")} {print}'
mutant "U7 a record file name with a newline enters the guard" G4 \
  '$0 == ENVIRON["A_GNL"] {next} {print}'
mutant "U8 the saved guard rows written to roam.log" L8 \
  '$0 == ENVIRON["A_GBACK"] {print; print "    awk '"'"'{print $NF}'"'"' \"$_stg/.w/guard\" >> \"$LOG\""; next} {print}'
mutant "U9 the saved guard rows written to stderr" G7 \
  '$0 == ENVIRON["A_GBACK"] {print; print "    awk '"'"'{print $NF}'"'"' \"$_stg/.w/guard\" >&2"; next} {print}'
echo; [ "$MRC" = 0 ] && echo "all mutations convicted" || echo "⚠ a mutation survived, did not apply, or was not convicted by its named assertion"
exit $MRC
