#!/usr/bin/env bash
# test-shortcut-homerows.sh [<nowhere_roamd.sh>] [--mutate] -- pinned shortcuts: the home-screen rows of the waiting
# owners are saved at grant and carried by the seal (NWP-20261217-09).
#
# docs/product-decisions.md 2026-11-22, option (a): Launcher3 deletes the launcher.db row of a pinned shortcut whose
# owner is not installed, so at grant, after shortcut_apply has written .waiting and its marker, roamd asks
# nowhere_seed_home save-shortcuts for the waiting owners' rows and keeps them in nowhere-shortcuts' homerows; an
# owner that left .waiting at this grant gets its rows back with put-shortcuts; the seal carries the waiting owners'
# lines. Every failure here is silent: a put for a waiting owner writes a row Launcher3 deletes again; a save that
# found nothing must not lose the old lines; a seal without the carry loses them at the first sign-out; a -wal the
# root tool leaves with bare s0 locks Launcher3 out of its db; a call before the marker or after a failed apply runs
# against a home the apply never set up; a package in roam.log outlives the session.
#
# The five helpers (shortcut_xml, shortcut_pins, shortcut_seal_capture, shortcut_apply, shortcut_rows_grant) are
# extracted from nowhere_roamd.sh BY ANCHOR, each exactly once, never copied. pm, cmd, abx2xml/xml2abx, chown, chcon,
# stat, restorecon and _ms are stubbed; SEEDHOME_TOOL is a stub script that logs its mode and plays the tool's
# contract (the given lines, the counts, the exit codes), and prints a package on stderr. Every case runs under every
# shell found (bash, sh, dash, mksh). H10 (NWP-20261230-23): the save's infolder and nofolder counts reach the home-rows
# line, and an answer of any other shape logs both as 0.
#
#   bash test-shortcut-homerows.sh            # the truth table
#   bash test-shortcut-homerows.sh --mutate   # ... plus mutants that must each CONVICT, under every shell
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

# A real abx2xml/xml2abx on the host would replace the stubs' `command -v` answer: run every case without them.
CLEANPATH=""
IFS_OLD=$IFS; IFS=:
for d in $PATH; do [ -x "$d/abx2xml" ] || [ -x "$d/xml2abx" ] || CLEANPATH="${CLEANPATH:+$CLEANPATH:}$d"; done
IFS=$IFS_OLD

# The stub tool: save-shortcuts writes the lines of $FX/db.rows whose owner is a line of <owners>; put-shortcuts
# appends the lines of <rows> whose first field is P to $FX/db.put. TOOLRC (every call) or PUTRC + PUTFAIL (a put of
# that owner) set the exit code; MKSIDE=1 leaves a -wal, -shm and -journal beside the db. Each call logs its mode,
# its owner and whether the applied marker already exists, and prints a package and a title on stderr. A save counts
# the v2 (folder) lines it wrote as infolder and answers nofolder 0, unless $FX/saveout exists: then its stdout is that
# file, as it is (NWP-20261230-23).
TOOL="$W/nowhere_seed_home"
cat > "$TOOL" <<'TOOLEOF'
#!/bin/sh
m=no; for f in "$STATE"/.shortcutsapplied.*; do [ -e "$f" ] && m=yes; done
echo "tool $1 ${3:-} marker=$m" >> "$CALLS"
echo "nowhere_seed_home: com.x.gone Bank" >&2
if [ "${MKSIDE:-}" = 1 ]; then : > "$2-wal"; : > "$2-shm"; : > "$2-journal"; fi
[ -z "${TOOLRC:-}" ] || exit "$TOOLRC"
case "$1" in
  save-shortcuts)
    [ $# = 4 ] || exit 2
    awk -F'\t' 'FILENAME == ARGV[1] { k[$0] = 1; next } ($1 in k)' "$3" "$FX/db.rows" > "$4" || exit 4
    chmod 600 "$4"
    if [ -f "$FX/saveout" ]; then cat "$FX/saveout"; exit 0; fi
    echo "saved $(grep -c '' "$4") infolder $(awk -F'\t' '$2 == "v2"' "$4" | grep -c '') badowner 0 nofolder 0" ;;
  put-shortcuts)
    [ $# = 4 ] || exit 2
    [ "${PUTFAIL:-}" != "$3" ] || exit "${PUTRC:-6}"
    awk -F'\t' -v p="$3" '$1 == p' "$4" > "$FX/put.now" || exit 4
    cat "$FX/put.now" >> "$FX/db.put"
    echo "put $(grep -c '' "$FX/put.now") dup 0 occupied 0 malformed 0" ;;
  *) exit 2 ;;
esac
exit 0
TOOLEOF
chmod 755 "$TOOL"

extract() {  # $1 = script, $2 = dest lib -> 0 iff each function is found exactly once
  local f="$1" dest="$2" fn n
  : > "$dest"
  for fn in shortcut_xml shortcut_pins shortcut_seal_capture shortcut_apply shortcut_rows_grant; do
    n=$(grep -c "^${fn}() {\$" "$f")
    if [ "$n" != 1 ]; then echo "EXTRACTION FAILED: ${fn}() found $n times" >&2; return 1; fi
    sed -n "/^${fn}() {\$/,/^}\$/p" "$f" >> "$dest"
  done
  cat >> "$dest" <<'STUB'
pm() {
  echo "pm $*" >> "$CALLS"
  [ -f "$FX/pkgs" ] && sed 's/^/package:/' "$FX/pkgs"
  return 0
}
cmd() { echo "cmd $*" >> "$CALLS"; return "${UNLOADRC:-0}"; }
abx2xml() { echo "abx2xml $1" >> "$CALLS"; cp "$1" "$2" || return 1; return 0; }
xml2abx() { echo "xml2abx $1" >> "$CALLS"; cp "$1" "$2" || return 1; return "${XABXRC:-0}"; }
chown() { echo "chown $*" >> "$CALLS"; [ -z "${CHOWNRC:-}" ] || { echo "chown: com.x.gone: Operation not permitted" >&2; return 1; }; }
chcon() { echo "chcon $*" >> "$CALLS"; [ -z "${CHCONRC:-}" ] || { echo "chcon: com.x.gone: Permission denied" >&2; return 1; }; }
stat() {
  echo "stat $*" >> "$CALLS"
  case "$2" in %u:%g) echo 10057:10057 ;; %C) echo u:object_r:app_data_file:s0:c57,c258,c512,c768 ;; *) command stat "$@" ;; esac
}
restorecon() { echo "restorecon $*" >> "$CALLS"; }
_ms() { echo 1000; }
STUB
}

HDR="<?xml version='1.0' encoding='utf-8' standalone='yes' ?>"
pkgxml() {
  printf '%s\n' "$HDR" "<package name=\"$1\" call-count=\"0\" last-reset=\"0\">" \
    "<shortcut id=\"p-$1\" title=\"T\" intent-base=\"https://bank.example/\" bitmap-path=\"/data/system_ce/$2/shortcut_service/bitmaps/$1/7.png\" />" \
    '</package>'
}
userxml() { printf '%s\n' "$HDR" '<user locales="en-US" last-app-scan-time2="1699100000010" />'; }
hex() { printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }
TTL="Bank Login"
# row <owner> <screen>: one homerows line, TAB-separated, as save-shortcuts writes it
row() {
  printf '%s\tv1\t-100\t%s\t0\t0\t1\t1\t0\t%s\t%s\n' "$1" "$2" "$(hex "$TTL")" \
    "$(hex "#Intent;action=android.intent.action.VIEW;package=$1;S.url=https://bank.example/$2;end")"
}

# suite <roamd> <shell> [quiet] -> 0 iff every check holds under that shell
suite() {
  local sut="$1" sh="$2" quiet="${3:-}" p=0 x=0
  local lib="$W/lib.$$.sh" root="$W/root.$$" st="$W/state.$$" fx="$W/fx.$$" clog="$W/clog.$$" all="$W/all.$$"
  local calls="$W/calls.$$" ref="$W/ref.$$"
  local rec="$W/root.$$/user/10/com.nowhere.chooser/files/nowhere-shortcuts" files="$W/root.$$/user/10/com.nowhere.chooser/files"
  local live="$W/root.$$/ce/10/shortcut_service" db="$W/root.$$/user/10/com.android.launcher3/databases/launcher.db"
  local hr="$W/root.$$/user/10/com.nowhere.chooser/files/nowhere-shortcuts/homerows"
  ok() { p=$((p+1)); [ -n "$quiet" ] || printf '  ok   [%s] %s\n' "$sh" "$1"; }
  no() { x=$((x+1)); printf '  FAIL [%s] %s\n' "$sh" "$1"; }
  : > "$all"
  local have=yes f
  if ! extract "$sut" "$lib"; then
    have=no
    for f in H1 H2 H3 H4 H5 H6 H7 H8 H9 H10; do no "$f not run: the helpers are not in the script"; done
  fi

  run() {
    local e="$1"; shift
    : > "$clog"; : > "$calls"
    # shellcheck disable=SC2086
    env PATH="$CLEANPATH" FX="$fx" STATE="$st" LOG="$clog" CALLS="$calls" SHORTCUT_CE_ROOT="$root/ce" \
      SHORTCUT_USER_ROOT="$root/user" SEEDHOME_TOOL="$TOOL" $e "$sh" -c '. "$1"; shift; "$@"' x "$lib" "$@" </dev/null >/dev/null 2>&1
    cat "$clog" >> "$all"
  }
  app() { run "${1:-}" shortcut_apply 10; }
  cap() { run "${1:-}" shortcut_seal_capture "$root/user/10" 10; }
  pkgs() { printf '%s\n' "$@" > "$fx/pkgs"; }
  logs() { grep -qF -- "$1" "$clog"; }
  tcalls() { grep '^tool ' "$calls" | cut -d' ' -f2-3 | tr '\n' ';'; }
  # mkrec <owner...>: a tokenised record holding these owners, each with a pin and a package file
  mkrec() {
    local o
    rm -rf "$rec"; mkdir -p "$rec/packages" "$rec/launchers" "$rec/bitmaps"
    userxml > "$rec/user.xml"
    { printf '%s\n' "$HDR" '<launcher-pins package-name="com.android.launcher3" launcher-user="@U@">'
      for o in "$@"; do printf '%s\n' "<package package-name=\"$o\" package-user=\"@U@\">" "<pin value=\"p-$o\" />" '</package>'; done
      printf '%s\n' '</launcher-pins>'; } > "$rec/launchers/com.android.launcher3.xml"
    for o in "$@"; do pkgxml "$o" @U@ > "$rec/packages/$o.xml"; done
  }
  # reset: a fresh case -- an empty CE dir, a launcher.db, no marker, no tool records
  reset() {
    rm -rf "$root" "$st" "$fx"; mkdir -p "$files" "$st" "$fx" "${db%/*}"
    printf 'SQLite format 3' > "$db"; : > "$fx/db.rows"; : > "$fx/db.put"
  }
  nmode() { [ "$(stat -c %a "$1" 2>/dev/null)" = 600 ]; }

  if [ "$have" = yes ]; then
    local G0 G1 L0 L1 B0 B1 X0 c

    G0=$(row com.x.gone 1); G1=$(row com.x.gone 2); L0=$(row com.x.later 1); L1=$(row com.x.later 3)
    B0=$(row com.x.browser 1); B1=$(row com.x.browser 2); X0=$(row com.x.nopin 1)

    # H1 one owner absent at this grant: only its rows are saved, after the marker, file 0600, no work file left
    reset; mkrec com.x.browser com.x.gone; pkgs com.x.browser
    printf '%s\n' "$B1" "$G1" > "$fx/db.rows"
    app
    if [ "$(cat "$hr" 2>/dev/null)" = "$G1" ]; then ok "H1 homerows holds only the absent owner's saved line"; else no "H1 homerows: $(cat "$hr" 2>/dev/null)"; fi
    if [ "$(tcalls)" = "save-shortcuts $rec/.waiting;" ]; then ok "H1 one save of .waiting, no put"; else no "H1 tool calls: $(tcalls)"; fi
    if nmode "$hr" && [ -z "$(ls -A "$rec" | grep -v -x -e packages -e launchers -e bitmaps -e user.xml -e .waiting -e homerows)" ]; then ok "H1 homerows 0600, no work file left"; else no "H1 mode $(stat -c %a "$hr" 2>/dev/null), files: $(ls -A "$rec")"; fi
    if logs 'shortcuts: home rows for user 10: put=0 saved=1 kept=0 dropped=0 infolder=0 nofolder=0 (ok) (NWP-20261217-09)'; then ok "H1 counts logged"; else no "H1 log: $(cat "$clog")"; fi
    # H8 control: the fixture's record holds the package and the hex title and intent the log must never show
    if grep -qF -e com.x.gone "$hr" && grep -qF "$(hex "$TTL")" "$hr"; then ok "H8 control: homerows holds a package, a title and an intent"; else no "H8 control: fixture lost"; fi

    # H2 a waiting owner with no row in launcher.db keeps its old lines; a waiting owner with a row gets the new one
    reset; mkrec com.x.browser com.x.gone com.x.later; pkgs com.x.browser
    printf '%s\n' "$G0" "$L0" > "$hr"; printf '%s\n' "$B1" "$G1" > "$fx/db.rows"
    app
    if [ "$(cat "$hr" 2>/dev/null)" = "$(printf '%s\n' "$G1" "$L0")" ]; then ok "H2 the saved line replaces the old one; the unsaved owner's old line is kept"; else no "H2 homerows: $(cat "$hr" 2>/dev/null)"; fi
    if logs 'put=0 saved=1 kept=1 dropped=1 infolder=0 nofolder=0 (ok)'; then ok "H2 counts logged"; else no "H2 log: $(cat "$clog")"; fi

    # H3 an owner installed at this grant is put back and its lines dropped; a waiting owner is never put
    reset; mkrec com.x.browser com.x.gone com.x.later; pkgs com.x.browser com.x.gone
    printf '%s\n' "$G0" "$L0" > "$hr"; printf '%s\n' "$B1" "$L1" > "$fx/db.rows"
    app
    if [ "$(tcalls)" = "put-shortcuts com.x.gone;save-shortcuts $rec/.waiting;" ]; then ok "H3 put for the installed owner only, then one save"; else no "H3 tool calls: $(tcalls)"; fi
    if [ "$(cat "$fx/db.put")" = "$G0" ]; then ok "H3 the installed owner's line was put"; else no "H3 put: $(cat "$fx/db.put")"; fi
    if [ "$(cat "$hr" 2>/dev/null)" = "$L1" ] && logs 'put=1 saved=1 kept=0 dropped=2 infolder=0 nofolder=0 (ok)'; then ok "H3 its lines dropped, the waiting owner's saved"; else no "H3 homerows: $(cat "$hr" 2>/dev/null) log: $(cat "$clog")"; fi
    # ... and a put that exits 6 keeps them
    reset; mkrec com.x.browser com.x.gone com.x.later; pkgs com.x.browser com.x.gone
    printf '%s\n' "$G0" "$L0" > "$hr"; printf '%s\n' "$B1" "$L1" > "$fx/db.rows"
    app "PUTFAIL=com.x.gone PUTRC=6"
    if [ "$(cat "$hr" 2>/dev/null)" = "$(printf '%s\n' "$L1" "$G0")" ] && logs 'put=0 saved=1 kept=1 dropped=1 infolder=0 nofolder=0 (dbfail)'; then ok "H3 a put exit 6 keeps the owner's lines (dbfail)"; else no "H3 exit 6: homerows $(cat "$hr" 2>/dev/null) log: $(cat "$clog")"; fi

    # H4 a tool without the modes (exit 2): nomode, the old homerows and the marker intact
    reset; mkrec com.x.browser com.x.gone com.x.later; pkgs com.x.browser com.x.gone
    printf '%s\n' "$G0" "$L0" > "$hr"; cp "$hr" "$ref"
    app TOOLRC=2
    if cmp -s "$hr" "$ref" && [ -f "$st/.shortcutsapplied.10" ] && logs 'put=0 saved=0 kept=2 dropped=0 infolder=0 nofolder=0 (nomode)'; then ok "H4 exit 2 -> nomode, homerows and marker intact"; else no "H4 homerows $(cat "$hr" 2>/dev/null) log: $(cat "$clog")"; fi
    if [ "$(grep -c '^tool ' "$calls")" = 1 ]; then ok "H4 nothing more after nomode"; else no "H4 tool calls: $(tcalls)"; fi
    rm -f "$ref"

    # H5 every side file a save leaves takes launcher.db's owner and context, after the call
    reset; mkrec com.x.browser com.x.gone; pkgs com.x.browser; printf '%s\n' "$G1" > "$fx/db.rows"
    app MKSIDE=1
    for f in -wal -shm -journal; do
      if [ -n "$(grep -xF "chown 10057:10057 $db$f" "$calls")" ] && [ -n "$(grep -xF "chcon -h u:object_r:app_data_file:s0:c57,c258,c512,c768 $db$f" "$calls")" ]; then ok "H5 save: launcher.db$f chown + chcon -h"; else no "H5 save $f: $(grep -e chown -e chcon "$calls")"; fi
    done
    c=$(grep -n "^chown 10057:10057 $db-wal\$" "$calls" | head -n 1 | cut -d: -f1)
    if [ -n "$c" ] && [ "$c" -gt "$(grep -n '^tool ' "$calls" | head -n 1 | cut -d: -f1)" ]; then ok "H5 the fix-up follows the tool call"; else no "H5 order: $(cat "$calls")"; fi
    # ... and every side file a put leaves
    reset; mkrec com.x.browser com.x.gone; pkgs com.x.browser com.x.gone; printf '%s\n' "$G0" > "$hr"
    app MKSIDE=1
    if [ "$(tcalls)" = "put-shortcuts com.x.gone;" ]; then ok "H5 put only"; else no "H5 put calls: $(tcalls)"; fi
    for f in -wal -shm -journal; do
      if [ -n "$(grep -xF "chown 10057:10057 $db$f" "$calls")" ] && [ -n "$(grep -xF "chcon -h u:object_r:app_data_file:s0:c57,c258,c512,c768 $db$f" "$calls")" ]; then ok "H5 put: launcher.db$f chown + chcon -h"; else no "H5 put $f: $(grep -e chown -e chcon "$calls")"; fi
    done
    if [ ! -e "$hr" ] && logs 'put=1 saved=0 kept=0 dropped=1 infolder=0 nofolder=0 (ok)'; then ok "H5 a put with nothing left removes homerows"; else no "H5 put: homerows $(cat "$hr" 2>/dev/null) log: $(cat "$clog")"; fi
    # ... a failed fix-up is writefail and keeps the old homerows
    reset; mkrec com.x.browser com.x.gone com.x.later; pkgs com.x.browser; printf '%s\n' "$G0" "$L0" > "$hr"; cp "$hr" "$ref"
    printf '%s\n' "$G1" > "$fx/db.rows"
    app "MKSIDE=1 CHCONRC=1"
    if cmp -s "$hr" "$ref" && logs 'saved=0 kept=2 dropped=0 infolder=0 nofolder=0 (writefail)'; then ok "H5 a failed chcon -> writefail, old homerows kept"; else no "H5 chcon failure: homerows $(cat "$hr" 2>/dev/null) log: $(cat "$clog")"; fi
    rm -f "$ref"

    # H6 the seal keeps the new waiting owners' lines and drops the rest
    reset; : > "$st/.shortcutsapplied.10"; mkrec com.x.gone com.x.nopin com.x.browser; pkgs com.x.browser com.x.nopin
    mkdir -p "$live/packages" "$live/launchers"; userxml > "$live/shortcuts.xml"; pkgxml com.x.browser 10 > "$live/packages/com.x.browser.xml"
    printf '%s\n' "$HDR" '<launcher-pins package-name="com.android.launcher3" launcher-user="10">' \
      '<package package-name="com.x.browser" package-user="10">' '<pin value="p-com.x.browser" />' '</package>' \
      '</launcher-pins>' > "$live/launchers/com.android.launcher310.xml"
    printf '%s\n' "$B0" "$G0" "$X0" > "$hr"
    cap
    if [ "$(cat "$rec/.waiting" 2>/dev/null)" = com.x.gone ] && [ "$(cat "$hr" 2>/dev/null)" = "$G0" ]; then ok "H6 the seal carries only the waiting owner's line"; else no "H6 .waiting $(cat "$rec/.waiting" 2>/dev/null) homerows: $(cat "$hr" 2>/dev/null) log: $(cat "$clog")"; fi
    if nmode "$hr"; then ok "H6 the carried homerows is 0600"; else no "H6 mode $(stat -c %a "$hr" 2>/dev/null)"; fi
    # ... and writes no file when no waiting owner has a line
    mkrec com.x.gone com.x.browser; printf '%s\n' "$B0" "$X0" > "$hr"
    cap
    if [ "$(cat "$rec/.waiting" 2>/dev/null)" = com.x.gone ] && [ ! -e "$hr" ]; then ok "H6 no waiting owner's line -> no homerows"; else no "H6 none: homerows $(cat "$hr" 2>/dev/null) log: $(cat "$clog")"; fi

    # H7 a failed apply never calls the tool; neither does the no-record branch; a call sees the marker
    reset; mkrec com.x.browser com.x.gone; pkgs com.x.browser; printf '%s\n' "$G0" > "$hr"; printf '%s\n' "$G1" > "$fx/db.rows"
    app XABXRC=1
    if logs '(stagefail)' && [ "$(grep -c '^tool ' "$calls")" = 0 ] && ! logs 'home rows for user'; then ok "H7 stagefail -> no tool call"; else no "H7 stagefail: $(tcalls) log: $(cat "$clog")"; fi
    app UNLOADRC=1
    if logs '(unload-failed)' && [ "$(grep -c '^tool ' "$calls")" = 0 ]; then ok "H7 unload-failed -> no tool call"; else no "H7 unload: $(tcalls)"; fi
    rm -rf "$rec"
    app
    if logs '(none)' && [ "$(grep -c '^tool ' "$calls")" = 0 ]; then ok "H7 no record -> no tool call"; else no "H7 none: $(tcalls)"; fi
    reset; mkrec com.x.browser com.x.gone; pkgs com.x.browser; printf '%s\n' "$G1" > "$fx/db.rows"
    app
    if [ "$(grep -c '^tool .* marker=yes$' "$calls")" = 1 ] && [ "$(grep -c '^tool ' "$calls")" = 1 ] \
       && [ "$(grep -n 'shortcuts: placed for user 10' "$clog" | cut -d: -f1)" = 1 ] && [ "$(grep -n 'home rows for user 10' "$clog" | cut -d: -f1)" = 2 ]; then
      ok "H7 the tool runs after the marker and the placed line"
    else no "H7 order: $(cat "$calls") log: $(cat "$clog")"; fi

    # H9 the other classes: no launcher.db, no tool, exit 4, exit 5; each keeps the old homerows
    for c in nodb notool TOOLRC=4:writefail TOOLRC=5:nodock TOOLRC=3:dbfail; do
      reset; mkrec com.x.browser com.x.gone com.x.later; pkgs com.x.browser; printf '%s\n' "$G0" "$L0" > "$hr"; cp "$hr" "$ref"
      case "$c" in
        nodb) rm -f "$db"; app ;;
        notool) app SEEDHOME_TOOL="$W/no-such-tool" ;;
        *) app "${c%%:*}" ;;
      esac
      if cmp -s "$hr" "$ref" && logs "put=0 saved=0 kept=2 dropped=0 infolder=0 nofolder=0 (${c##*:})"; then ok "H9 ${c##*:}: old homerows kept"; else no "H9 ${c##*:}: homerows $(cat "$hr" 2>/dev/null) log: $(cat "$clog")"; fi
      rm -f "$ref"
    done
    # H9 nothing waiting and no homerows: no tool call, one ok line
    reset; mkrec com.x.browser; pkgs com.x.browser
    app
    if [ "$(grep -c '^tool ' "$calls")" = 0 ] && logs 'put=0 saved=0 kept=0 dropped=0 infolder=0 nofolder=0 (ok)'; then ok "H9 nothing to do -> no tool call"; else no "H9 idle: $(tcalls) log: $(cat "$clog")"; fi

    # H10 the save's folder counts reach the log (NWP-20261230-23): from the fixture's v2 line, from an answer as it is,
    # and 0 from any answer not exactly `saved N infolder F badowner B nofolder K`
    reset; mkrec com.x.browser com.x.gone; pkgs com.x.browser
    printf '%s\n' "$G1" | awk -F'\t' -v OFS='\t' '{ $2 = "v2"; $3 = 3; print $0, -100, 0, 3, 0 }' > "$fx/db.rows"
    app
    if [ "$(cut -f2 "$hr" 2>/dev/null)" = v2 ] && logs 'put=0 saved=1 kept=0 dropped=0 infolder=1 nofolder=0 (ok)'; then ok "H10 a saved folder line: infolder=1, and the v2 line kept"; else no "H10 v2: homerows $(cat "$hr" 2>/dev/null) log: $(cat "$clog")"; fi
    reset; mkrec com.x.browser com.x.gone; pkgs com.x.browser; printf '%s\n' "$G1" > "$fx/db.rows"
    printf 'saved 2 infolder 1 badowner 0 nofolder 1\n' > "$fx/saveout"
    app
    if logs 'dropped=0 infolder=1 nofolder=1 (ok)'; then ok "H10 'saved 2 infolder 1 badowner 0 nofolder 1' -> infolder=1 nofolder=1"; else no "H10 answer: $(cat "$clog")"; fi
    for c in 'saved 2 infolder x badowner 0 nofolder 1' 'saved 2 infolder 1 badowner 0' 'saved 2 infolder 1 badowner 0 nofolder 1 x' \
             'saved 2 infolder 1 badowner 0 nofolder 1\nsaved 2' 'saved 2 infolder  badowner 0 nofolder 1' \
             'saved 2 infolder 1 badowner 0 nofolder -1' 'saved 2 inside 1 badowner 0 nofolder 1' ' saved 2 infolder 1 badowner 0 nofolder 1' '' \
             'saved 2:1 infolder 1 badowner 0 nofolder 1' 'saved 2 infolder 1:2 badowner 0 nofolder 1' \
             'saved 2 infolder 1 badowner 0:0 nofolder 1' 'saved 2 infolder 1 badowner 0 nofolder 1:1' 'saved 2 infolder : badowner 0 nofolder 1'; do
      reset; mkrec com.x.browser com.x.gone; pkgs com.x.browser; printf '%s\n' "$G1" > "$fx/db.rows"
      printf "$c" > "$fx/saveout"
      app
      if logs 'infolder=0 nofolder=0 (ok)'; then ok "H10 malformed '$c' -> infolder=0 nofolder=0"; else no "H10 malformed '$c': $(cat "$clog")"; fi
    done

    # H8 no log line, in any case above, names a package, a title or an intent (plain or hex)
    if [ -s "$all" ] && ! grep -qF -e 'com.x.' -e 'Bank' -e 'bank.example' -e "$(hex "$TTL")" -e "$(hex '#Intent')" "$all"; then ok "H8 no log line names a package, title or intent"; else no "H8 log: $(grep -F -e 'com.x.' -e 'Bank' -e "$(hex "$TTL")" "$all")"; fi
  fi

  rm -rf "$root" "$st" "$fx" "$lib" "$clog" "$all" "$calls" "$ref"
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
apply_mut() {  # $1 dest, $2 sed expr
  sed "$2" "$SUT" > "$1" 2>/dev/null || return 1
  [ -s "$1" ] || return 1
  ! cmp -s "$1" "$SUT"
}
mutant() {  # <label> <assertion id> <sed>
  local m sh out; m=$(mktemp -p "$W")
  if ! apply_mut "$m" "$3"; then
    printf '  ⚠ NOT APPLIED  %s -- sed failed or changed nothing; NOT a conviction\n' "$1"; MRC=1; rm -f "$m"; return
  fi
  for sh in $SHELLS; do
    out=$(suite "$m" "$sh" quiet 2>&1)
    if [ $? = 0 ]; then printf '  ⚠ SURVIVED  %s [%s]\n' "$1" "$sh"; MRC=1
    elif [ -z "$(printf '%s\n' "$out" | grep -F "FAIL [$sh] $2 ")" ]; then printf '  ⚠ NOT BY %s  %s [%s]\n' "$2" "$1" "$sh"; MRC=1
    else printf '  convicted by %-3s %s [%s]\n' "$2" "$1" "$sh"; fi
  done
  rm -f "$m"
}
R='/^shortcut_rows_grant() {$/,/^}$/'
mutant "M1 an owner still waiting is put" H3 \
  "$R"'s#\[ -s "\$_wt" \] && grep -qxF -- "\$_p" "\$_wt" 2>/dev/null && continue#:#'
mutant "M2 a waiting owner's old lines dropped when the save found none" H2 \
  "$R"'s#((\$1 in w) && !(\$1 in s)) || (\$1 in r)#($1 in r)#'
mutant "M3 the seal without the carry" H6 \
  '/^shortcut_seal_capture() {$/,/^}$/{/"\$_rec\/homerows" > "\$_w\/h"/d;}'
mutant "M4 no side-file chown" H5 \
  "$R"'s#chown "\$_own" "\$_db\$_s" </dev/null >/dev/null 2>&1#true#'
mutant "M5 no fix-up after a save" H5 \
  "$R"'s#^      for _s in -wal -shm -journal; do$#      [ "$_m" = put ] \&\& for _s in -wal -shm -journal; do#'
mutant "M6 the package in the log" H8 \
  "$R"'s#(\$_cls) (NWP-20261217-09)#($_cls) $(head -n 1 "$_wt" 2>/dev/null) (NWP-20261217-09)#'
mutant "M7 the call before the marker" H7 \
  '/^shortcut_apply() {$/,/^}$/{/^  shortcut_rows_grant "\$_uid"$/d;s#^  if ! ( : > "\$STATE/.shortcutsapplied.\$_uid" ) 2>/dev/null; then$#  shortcut_rows_grant "$_uid"\n&#;}'
mutant "M8 the call on the stagefail path" H7 \
  '/^shortcut_apply() {$/,/^}$/s#^    echo "\[roamd\] shortcuts: staging failed#    shortcut_rows_grant "$_uid"; &#'
mutant "M9 the call removed" H1 \
  '/^shortcut_apply() {$/,/^}$/{/^  shortcut_rows_grant "\$_uid"$/d;}'
mutant "M10 the tool's stderr in the log" H8 \
  "$R"'s#"\$_tool" save-shortcuts "\$_db" "\$_wt" "\$_w/saved" </dev/null 2>/dev/null#"$_tool" save-shortcuts "$_db" "$_wt" "$_w/saved" </dev/null 2>>"$LOG"#'
mutant "M11 the log without infolder=" H10 \
  "$R"'s# infolder=\$_nf##'
mutant "M12 the save answer's digits-only check dropped" H10 \
  "$R"'s#^          case "\$_x" in \x27\x27|\*\[!0-9\]\*) _ok=0 ;; esac$#          case "$_x" in \x27\x27) _ok=0 ;; esac#'
echo; [ "$MRC" = 0 ] && echo "all mutations convicted" || echo "⚠ a mutation survived, did not apply, or was not convicted by its named assertion"
exit $MRC
