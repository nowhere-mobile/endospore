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
# The seven helpers (shortcut_xml, shortcut_pins, shortcut_seal_capture, shortcut_apply, shortcut_rows_grant,
# home_rows_notice, home_rows_check) are extracted from nowhere_roamd.sh BY ANCHOR, each exactly once, never copied. pm, cmd, abx2xml/xml2abx, chown, chcon,
# stat, am, restorecon and _ms are stubbed; SEEDHOME_TOOL is a stub script that logs its mode and plays the tool's
# contract (the given lines, the counts, the exit codes), and prints a package on stderr. Every case runs under every
# shell found (bash, sh, dash, mksh). H10 (NWP-20261230-23): the save's infolder and nofolder counts reach the home-rows
# line, and an answer of any other shape logs both as 0.
# D1-D9 (NWP-20270105-04): home_rows_check, run at each seal, saves the live owners' rows into $STATE/.homesnap.<uid>
# and counts the rows gone since the last save while their pins stayed (dropped=, dropowners=, session=); a row that
# moved keeps its intent, a removal that unpinned is not counted, a failed save keeps the snapshot, and the seal, the
# `in` op and the reap are pinned in the source.
# P1-P10 (NWP-20270106-02): a row counted dropped with its owner's pins unchanged is pended, and put back by the next
# check that reaches the compare (pending=, putback=, occupied=, putfail=), once per session, with one launcher restart
# after a put that inserted a row or answered nothing that parses; a row that came back, a pin that went, or an owner
# that left puts nothing.
# N1-N8 (NWP-20270107-02): home_rows_notice leaves the rows put back and the rows not put in the chooser's
# nowhere-homerows, one line of counts; an unread file adds up, any other content is replaced, a failed write keeps the
# older file, and nothing names a package, a title or an intent.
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
# that owner) set the exit code; MKSIDE=1 leaves a -wal, -shm and -journal beside the db, MKSIDE=put only at a put. A put
# also copies the whole <rows> it was given to $FX/rows.last, and answers $FX/putout as it is when that exists. Each call logs its mode,
# its owner and whether the applied marker already exists, and prints a package and a title on stderr. A save counts
# the v2 (folder) lines it wrote as infolder and answers nofolder 0, unless $FX/saveout exists: then its stdout is that
# file, as it is (NWP-20261230-23).
TOOL="$W/nowhere_seed_home"
cat > "$TOOL" <<'TOOLEOF'
#!/bin/sh
m=no; for f in "$STATE"/.shortcutsapplied.*; do [ -e "$f" ] && m=yes; done
echo "tool $1 ${3:-} marker=$m" >> "$CALLS"
echo "nowhere_seed_home: com.x.gone Bank" >&2
if [ "${MKSIDE:-}" = 1 ] || { [ "${MKSIDE:-}" = put ] && [ "$1" = put-shortcuts ]; }; then : > "$2-wal"; : > "$2-shm"; : > "$2-journal"; fi
[ -z "${TOOLRC:-}" ] || exit "$TOOLRC"
case "$1" in
  save-shortcuts)
    [ $# = 4 ] || exit 2
    cp "$3" "$FX/owners.last" 2>/dev/null
    awk -F'\t' 'FILENAME == ARGV[1] { k[$0] = 1; next } ($1 in k)' "$3" "$FX/db.rows" > "$4" || exit 4
    chmod 600 "$4"
    if [ -f "$FX/saveout" ]; then cat "$FX/saveout"; exit 0; fi
    echo "saved $(grep -c '' "$4") infolder $(awk -F'\t' '$2 == "v2"' "$4" | grep -c '') badowner 0 nofolder 0" ;;
  put-shortcuts)
    [ $# = 4 ] || exit 2
    [ "${PUTFAIL:-}" != "$3" ] || exit "${PUTRC:-6}"
    awk -F'\t' -v p="$3" '$1 == p' "$4" > "$FX/put.now" || exit 4
    cat "$FX/put.now" >> "$FX/db.put"
    cp "$4" "$FX/rows.last"
    if [ -f "$FX/putout" ]; then cat "$FX/putout"; exit 0; fi
    echo "put $(grep -c '' "$FX/put.now") dup 0 occupied 0 malformed 0" ;;
  *) exit 2 ;;
esac
exit 0
TOOLEOF
chmod 755 "$TOOL"

extract() {  # $1 = script, $2 = dest lib -> 0 iff each function is found exactly once
  local f="$1" dest="$2" fn n
  : > "$dest"
  for fn in shortcut_xml shortcut_pins shortcut_seal_capture shortcut_apply shortcut_rows_grant home_rows_notice home_rows_check; do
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
am() { echo "am $*" >> "$CALLS"; }
restorecon() { echo "restorecon $*" >> "$CALLS"; }
# HEADRC and CMPRC fail the read and the compare of an unread nowhere-homerows; with TAKEN=1 the file goes at that moment
# (the chooser took it). RMRC fails each rm that names its .tmp, and leaves it there.
_taken() { [ -z "${TAKEN:-}" ] || command rm -f "$1"; }
head() { case "${HEADRC:-}:$*" in :*) ;; *nowhere-homerows) _taken "$3"; return "$HEADRC" ;; esac; command head "$@"; }
cmp() { case "${CMPRC:-}:$*" in :*) ;; *nowhere-homerows) _taken "$3"; return "$CMPRC" ;; esac; command cmp "$@"; }
rm() { case "${RMRC:-}:$*" in :*) ;; *nowhere-homerows.tmp*) return "$RMRC" ;; esac; command rm "$@"; }
mv() { case "$*" in *nowhere-homerows*) echo "mv $*" >> "$CALLS" ;; esac; command mv "$@"; }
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
  local calls="$W/calls.$$" ref="$W/ref.$$" dall="$W/dall.$$" derr="$W/derr.$$" snap="$W/state.$$/.homesnap.10" nall="$W/nall.$$"
  local rec="$W/root.$$/user/10/com.nowhere.chooser/files/nowhere-shortcuts" files="$W/root.$$/user/10/com.nowhere.chooser/files"
  local live="$W/root.$$/ce/10/shortcut_service" db="$W/root.$$/user/10/com.android.launcher3/databases/launcher.db"
  local hr="$W/root.$$/user/10/com.nowhere.chooser/files/nowhere-shortcuts/homerows"
  ok() { p=$((p+1)); [ -n "$quiet" ] || printf '  ok   [%s] %s\n' "$sh" "$1"; }
  no() { x=$((x+1)); printf '  FAIL [%s] %s\n' "$sh" "$1"; }
  : > "$all"; : > "$dall"; : > "$derr"
  local have=yes f
  if ! extract "$sut" "$lib"; then
    have=no
    for f in H1 H2 H3 H4 H5 H6 H7 H8 H9 H10 D1 D2 D3 D3b D4 D4b D5 D6 D7 D8 D9 P1 P2 P3 P4 P5 P6 P7 P8 P9 P10 N1 N2 N3 N4 N5 N6 N7 N8; do no "$f not run: the helpers are not in the script"; done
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
  # hrc [<env>|unset]: home_rows_check for user 10, SHORTCUT_CAP_CLS=captured unless <env> sets it, or with it unset
  # inside the child when the argument is "unset"; its log goes to $dall and the caller's stderr to $derr (D8).
  # home_rows_check returns 0 on every path, so any other exit status (the child, or env itself) is a failure.
  hrc() {
    local e="${1:-}" u=0 rc
    [ "$e" = unset ] && { e=; u=1; }
    : > "$clog"; : > "$calls"
    # shellcheck disable=SC2086
    env PATH="$CLEANPATH" FX="$fx" STATE="$st" LOG="$clog" CALLS="$calls" SEEDHOME_TOOL="$TOOL" SHORTCUT_CAP_CLS=captured HRC_UNSET="$u" $e \
      "$sh" -c '[ "$HRC_UNSET" = 1 ] && unset SHORTCUT_CAP_CLS; unset HRC_UNSET; . "$1"; shift; "$@"' x "$lib" home_rows_check "$root/user/10" 10 </dev/null >/dev/null 2>>"$derr"
    rc=$?
    [ "$rc" = 0 ] || no "hrc ${1:-}: home_rows_check exited $rc"
    cat "$clog" >> "$dall"
  }
  # mkrecp <owner:pins...>: a tokenised record whose launcher file holds <pins> pins of each owner
  mkrecp() {
    local o n i
    rm -rf "$rec"; mkdir -p "$rec/packages" "$rec/launchers" "$rec/bitmaps"
    userxml > "$rec/user.xml"
    { printf '%s\n' "$HDR" '<launcher-pins package-name="com.android.launcher3" launcher-user="@U@">'
      for o in "$@"; do
        n=${o#*:}; printf '%s\n' "<package package-name=\"${o%%:*}\" package-user=\"@U@\">"
        i=0; while [ "$i" -lt "$n" ]; do printf '%s\n' "<pin value=\"p$i-${o%%:*}\" />"; i=$((i+1)); done
        printf '%s\n' '</package>'
      done
      printf '%s\n' '</launcher-pins>'; } > "$rec/launchers/com.android.launcher3.xml"
    for o in "$@"; do pkgxml "${o%%:*}" @U@ > "$rec/packages/${o%%:*}.xml"; done
  }
  dlog() { grep -qF -- "shortcuts: home rows check for user 10: $1 (NWP-20270105-04)" "$clog"; }
  # Pn: helpers of the put-back cases. twogone: a session whose first save saw one row each of browser and gone.
  twogone() {
    reset; : > "$st/.shortcutsapplied.10"; mkrecp com.x.browser:1 com.x.gone:1
    printf '%s\n' "$B0" "$G0" > "$fx/db.rows"
    hrc
  }
  puts() { grep '^tool put-shortcuts ' "$calls" | cut -d' ' -f3 | tr '\n' ';'; }
  ams() { grep -c '^am ' "$calls"; }
  idle() { [ -z "$(puts)" ] && [ "$(ams)" = 0 ]; }
  snapn() { grep -c "^$1$(printf '\t')" "$snap" 2>/dev/null; }
  noleft() { [ ! -e "$st/.homesnap.10.w" ] && [ ! -e "$st/.homesnap.10.new" ]; }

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

    # ---- home_rows_check (NWP-20270105-04): rows the launcher dropped while their pins stayed, counted per save ----
    local MV FD

    # D1 no snapshot: one save of exactly the live owners (a waiting owner and a malformed name excluded), class first,
    # the snapshot 0600 with its pins, row and total lines, no work file left
    reset; : > "$st/.shortcutsapplied.10"; mkrecp com.x.browser:1 com.x.gone:1 com.x.later:1
    printf '%s\n' com.x.later > "$rec/.waiting"; pkgxml nodots @U@ > "$rec/packages/nodots.xml"
    printf '%s\n' "$B0" "$G0" "$L0" > "$fx/db.rows"
    hrc
    if [ "$(tcalls)" = "save-shortcuts $st/.homesnap.10.w/owners;" ] && [ "$(cat "$fx/owners.last" 2>/dev/null)" = "$(printf '%s\n' com.x.browser com.x.gone)" ]; then
      ok "D1 one save of exactly the live owners"
    else no "D1 tool calls: $(tcalls) owners: $(cat "$fx/owners.last" 2>/dev/null | tr '\n' ' ')"; fi
    if [ "$(cat "$snap" 2>/dev/null)" = "$(printf 'pins\t%s\t1\npins\t%s\t1\nrow\t%s\nrow\t%s\ntotal\t0' com.x.browser com.x.gone "$B0" "$G0")" ] && nmode "$snap" && noleft; then
      ok "D1 the snapshot holds pins, row and total lines, 0600, no work file left"
    else no "D1 snapshot ($(stat -c %a "$snap" 2>/dev/null)): $(cat "$snap" 2>/dev/null)"; fi
    if dlog 'owners=2 rows=2 dropped=0 dropowners=0 session=0 pending=0 putback=0 occupied=0 putfail=0 (first)'; then ok "D1 the first run logs first"; else no "D1 log: $(cat "$clog")"; fi

    # D2 a row of a live owner gone from launcher.db, its pin unchanged: dropped=1; a second drop next run: session=2
    printf '%s\n' "$B0" > "$fx/db.rows"
    hrc
    if dlog 'owners=2 rows=1 dropped=1 dropowners=1 session=1 pending=1 putback=0 occupied=0 putfail=0 (ok)'; then ok "D2 a dropped row is counted"; else no "D2 log: $(cat "$clog")"; fi
    : > "$fx/db.rows"
    hrc
    if dlog 'owners=2 rows=0 dropped=1 dropowners=1 session=2 pending=1 putback=1 occupied=0 putfail=0 (ok)' && [ "$(grep '^total' "$snap" 2>/dev/null)" = "$(printf 'total\t2')" ]; then ok "D2 a second drop: session=2"; else no "D2 second: $(cat "$clog")"; fi
    hrc
    if dlog 'owners=2 rows=0 dropped=0 dropowners=0 session=2 pending=0 putback=1 occupied=0 putfail=0 (ok)'; then ok "D2 a drop is counted once"; else no "D2 third: $(cat "$clog")"; fi

    # D3 a row gone and its owner's pin count one lower: the user removed it, not dropped
    reset; : > "$st/.shortcutsapplied.10"; mkrecp com.x.browser:1 com.x.gone:2
    printf '%s\n' "$B0" "$G0" "$G1" > "$fx/db.rows"
    hrc
    mkrecp com.x.browser:1 com.x.gone:1; printf '%s\n' "$B0" "$G0" > "$fx/db.rows"
    hrc
    if dlog 'owners=2 rows=2 dropped=0 dropowners=0 session=0 pending=0 putback=0 occupied=0 putfail=0 (ok)'; then ok "D3 a row removed with its pin: dropped=0"; else no "D3 log: $(cat "$clog")"; fi

    # D3b the row moved to another cell, then into a folder: same intent, not lost
    reset; : > "$st/.shortcutsapplied.10"; mkrecp com.x.browser:1 com.x.gone:1
    printf '%s\n' "$B0" "$G0" > "$fx/db.rows"
    hrc
    MV=$(printf '%s\n' "$G0" | awk -F'\t' -v OFS='\t' '{ $4 = 5; $5 = 2; print }')
    printf '%s\n' "$B0" "$MV" > "$fx/db.rows"
    hrc
    if dlog 'owners=2 rows=2 dropped=0 dropowners=0 session=0 pending=0 putback=0 occupied=0 putfail=0 (ok)'; then ok "D3b a row moved to another cell: dropped=0"; else no "D3b cell: $(cat "$clog")"; fi
    FD=$(printf '%s\n' "$G0" | awk -F'\t' -v OFS='\t' '{ $2 = "v2"; $3 = 7; print $0, -100, 0, 3, 0 }')
    printf '%s\n' "$B0" "$FD" > "$fx/db.rows"
    hrc
    if dlog 'owners=2 rows=2 dropped=0 dropowners=0 session=0 pending=0 putback=0 occupied=0 putfail=0 (ok)'; then ok "D3b a row moved into a folder: dropped=0"; else no "D3b folder: $(cat "$clog")"; fi
    printf '%s\n' "$B0" > "$fx/db.rows"
    hrc
    if dlog 'owners=2 rows=1 dropped=1 dropowners=1 session=1 pending=1 putback=0 occupied=0 putfail=0 (ok)'; then ok "D3b control: the folder row's intent is compared (v2 field 11)"; else no "D3b v2: $(cat "$clog")"; fi

    # D4 an owner gone from the record: its rows are not compared
    reset; : > "$st/.shortcutsapplied.10"; mkrecp com.x.browser:1 com.x.gone:1
    printf '%s\n' "$B0" "$G0" > "$fx/db.rows"
    hrc
    mkrecp com.x.browser:1; printf '%s\n' "$B0" > "$fx/db.rows"
    hrc
    if dlog 'owners=1 rows=1 dropped=0 dropowners=0 session=0 pending=0 putback=0 occupied=0 putfail=0 (ok)'; then ok "D4 an owner that left the record is not compared"; else no "D4 log: $(cat "$clog")"; fi

    # D4b noowners after a counted drop: the snapshot keeps total, and the next run with an owner prints the same session=
    reset; : > "$st/.shortcutsapplied.10"; mkrecp com.x.browser:1 com.x.gone:1
    printf '%s\n' "$B0" "$G0" > "$fx/db.rows"
    hrc; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
    rm -rf "$rec"
    hrc
    if dlog 'owners=0 rows=0 dropped=0 dropowners=0 session=1 pending=0 putback=0 occupied=0 putfail=0 (noowners)' && [ "$(cat "$snap" 2>/dev/null)" = "$(printf 'total\t1')" ] && nmode "$snap" && noleft; then
      ok "D4b noowners: the snapshot is its total line alone"
    else no "D4b noowners: $(cat "$clog") snapshot: $(cat "$snap" 2>/dev/null)"; fi
    if [ "$(grep -c '^tool ' "$calls")" = 0 ]; then ok "D4b noowners: no tool call"; else no "D4b calls: $(tcalls)"; fi
    mkrecp com.x.browser:1
    hrc
    if dlog 'owners=1 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=0 occupied=0 putfail=0 (ok)'; then ok "D4b the next run keeps the session count"; else no "D4b next: $(cat "$clog")"; fi

    # D5 a failed save keeps the old snapshot byte for byte and leaves no work dir: exit 6 and 3 dbfail, 2 nomode,
    # 4 writefail, no tool, no launcher.db, a failed fix-up
    for c in TOOLRC=6:dbfail TOOLRC=2:nomode TOOLRC=3:dbfail TOOLRC=4:writefail notool nodb MKSIDE=1@CHOWNRC=1:writefail; do
      reset; : > "$st/.shortcutsapplied.10"; mkrecp com.x.browser:1 com.x.gone:1
      printf '%s\n' "$B0" "$G0" > "$fx/db.rows"
      hrc; cp "$snap" "$ref"; : > "$fx/db.rows"
      case "$c" in
        notool) hrc SEEDHOME_TOOL="$W/no-such-tool" ;;
        nodb) rm -f "$db"; hrc ;;
        *) hrc "$(printf '%s' "${c%%:*}" | tr '@' ' ')" ;;
      esac
      if cmp -s "$snap" "$ref" && noleft && dlog "owners=2 rows=0 dropped=0 dropowners=0 session=0 pending=0 putback=0 occupied=0 putfail=0 (${c##*:})"; then ok "D5 ${c%%:*}: ${c##*:}, the snapshot kept byte for byte"; else no "D5 ${c%%:*}: $(cat "$clog") snapshot: $(cat "$snap" 2>/dev/null)"; fi
      rm -f "$ref"
    done

    # D6 no applied marker, or a capture class other than captured/unchanged: no tool call and no line
    reset; mkrecp com.x.browser:1; printf '%s\n' "$B0" > "$fx/db.rows"
    hrc
    if [ ! -s "$clog" ] && [ "$(grep -c '^tool ' "$calls")" = 0 ] && [ ! -e "$snap" ]; then ok "D6 no marker: no call, no line"; else no "D6 no marker: $(tcalls) log: $(cat "$clog")"; fi
    : > "$st/.shortcutsapplied.10"
    for c in other '' unset; do
      if [ "$c" = unset ]; then hrc unset; else hrc "SHORTCUT_CAP_CLS=$c"; fi
      if [ ! -s "$clog" ] && [ "$(grep -c '^tool ' "$calls")" = 0 ] && [ ! -e "$snap" ]; then ok "D6 SHORTCUT_CAP_CLS '$c': no call, no line"; else no "D6 class '$c': $(tcalls) log: $(cat "$clog")"; fi
    done
    hrc SHORTCUT_CAP_CLS=unchanged
    if dlog 'owners=1 rows=1 dropped=0 dropowners=0 session=0 pending=0 putback=0 occupied=0 putfail=0 (first)'; then ok "D6 control: unchanged runs the check"; else no "D6 unchanged: $(cat "$clog")"; fi

    # D7 every side file the save leaves takes launcher.db's owner and context, after the call
    reset; : > "$st/.shortcutsapplied.10"; mkrecp com.x.browser:1; printf '%s\n' "$B0" > "$fx/db.rows"
    hrc MKSIDE=1
    for f in -wal -shm -journal; do
      if [ -n "$(grep -xF "chown 10057:10057 $db$f" "$calls")" ] && [ -n "$(grep -xF "chcon -h u:object_r:app_data_file:s0:c57,c258,c512,c768 $db$f" "$calls")" ]; then ok "D7 launcher.db$f chown + chcon -h"; else no "D7 $f: $(grep -e chown -e chcon "$calls")"; fi
    done
    c=$(grep -n "^chown 10057:10057 $db-wal\$" "$calls" | head -n 1 | cut -d: -f1)
    if [ -n "$c" ] && [ "$c" -gt "$(grep -n '^tool ' "$calls" | head -n 1 | cut -d: -f1)" ] && grep -qF '(first) (NWP-20270105-04)' "$clog"; then ok "D7 the fix-up follows the tool call"; else no "D7 order: $(cat "$calls")"; fi

    # D8 no home rows check line, and nothing on the caller's stderr, names a package, a title or an intent
    if [ -s "$dall" ] && grep -qF -e 'com.x.' "$snap" && grep -qF "$(hex "$TTL")" "$snap"; then ok "D8 control: lines were logged, the snapshot holds a package and a hex title"; else no "D8 control: fixture lost"; fi
    if ! grep -qF -e 'com.x.' -e 'Bank' -e 'bank.example' -e "$(hex "$TTL")" -e "$(hex '#Intent')" -e 'p0-' "$dall" "$derr"; then ok "D8 no line and no caller stderr names a package, title or intent"; else no "D8 leak: $(grep -hF -e 'com.x.' -e 'Bank' -e "$(hex "$TTL")" "$dall" "$derr")"; fi

    # D9 source pins: the seal calls home_rows_check on the line after shortcut_seal_capture; `in` and the reap remove
    # .homesnap.<uid>, its .new and its .w; shortcut_seal_capture sets SHORTCUT_CAP_CLS on entry and before every return
    c=$(grep -A1 '^    shortcut_seal_capture "\$USERDIR" "\$uid"' "$sut" | sed -n 2p)
    case "$c" in '    home_rows_check "$USERDIR" "$uid"'*) ok "D9 the seal calls home_rows_check on the line after shortcut_seal_capture" ;; *) no "D9 the seal's next line: $c" ;; esac
    c=$(grep -A3 '^    rm -f "\$STATE/.shortcutsapplied.\$uid" 2>/dev/null' "$sut" | grep -cF '    rm -rf "$STATE/.homesnap.$uid" "$STATE/.homesnap.$uid.new" "$STATE/.homesnap.$uid.w" 2>/dev/null')
    if [ "$c" = 1 ]; then ok "D9 the in op removes the snapshot, its .new and its .w"; else no "D9 in op remove: $c"; fi
    c=$(grep -A3 '^  \[ -n "\${STATE:-}" \] && rm -rf "\$STATE/recsnap.\$uid" 2>/dev/null' "$sut" | grep -cF '  [ -n "${STATE:-}" ] && rm -rf "$STATE/.homesnap.$uid" "$STATE/.homesnap.$uid.new" "$STATE/.homesnap.$uid.w" 2>/dev/null')
    if [ "$c" = 1 ]; then ok "D9 the reap removes the snapshot, its .new and its .w"; else no "D9 reap remove: $c"; fi
    c=$(sed -n '/^shortcut_seal_capture() {$/,/^}$/p' "$sut" | grep -E '(^|[^A-Za-z_])return [0-9]' | grep -cv 'SHORTCUT_CAP_CLS=[a-z]*; return 0')
    if [ "$c" = 0 ] && [ "$(sed -n '/^shortcut_seal_capture() {$/,/^}$/p' "$sut" | grep -c '^  SHORTCUT_CAP_CLS=other ')" = 1 ] \
       && [ "$(sed -n '/^shortcut_seal_capture() {$/,/^}$/p' "$sut" | grep -c 'SHORTCUT_CAP_CLS=captured; return 0')" = 2 ] \
       && [ "$(sed -n '/^shortcut_seal_capture() {$/,/^}$/p' "$sut" | grep -c 'SHORTCUT_CAP_CLS=unchanged; return 0')" = 1 ]; then
      ok "D9 shortcut_seal_capture sets SHORTCUT_CAP_CLS on entry and before every return"
    else no "D9 capture class: $c return(s) without it"; fi

    # ---- the put-back (NWP-20270106-02): a row lost with its pin kept goes back at the next check, once per session ----
    local Z='occupied=0 putfail=0'
    : > "$dall"; : > "$derr"

    # P1 the check that sees the loss only pends; the next one puts exactly that row and restarts the launcher once
    twogone; printf '%s\n' "$B0" > "$fx/db.rows"
    hrc
    if dlog "owners=2 rows=1 dropped=1 dropowners=1 session=1 pending=1 putback=0 $Z (ok)" && idle; then ok "P1 the check that sees the loss pends it: no put, no restart"; else no "P1 pend: $(cat "$clog") calls: $(tcalls)"; fi
    if [ "$(grep '^pend' "$snap")" = "$(printf 'pend\t1\t%s' "$G0")" ] && [ "$(snapn back)" = 0 ]; then ok "P1 the pend line holds the owner's pins and the save line"; else no "P1 snapshot: $(cat "$snap")"; fi
    hrc
    if dlog "owners=2 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=1 $Z (ok)" && [ "$(puts)" = 'com.x.gone;' ] && [ "$(cat "$fx/rows.last" 2>/dev/null)" = "$G0" ]; then ok "P1 the next check puts exactly that row, once"; else no "P1 put: $(cat "$clog") calls: $(tcalls)"; fi
    if [ "$(grep '^am ' "$calls")" = 'am force-stop --user 10 com.android.launcher3' ]; then ok "P1 one launcher restart for that user"; else no "P1 restart: $(grep '^am ' "$calls")"; fi
    if [ "$(grep '^back' "$snap")" = "$(printf 'back\tcom.x.gone\t%s' "$(printf '%s' "$G0" | cut -f11)")" ] && [ "$(snapn pend)" = 0 ] && nmode "$snap" && noleft; then ok "P1 the snapshot holds the back line, 0600, no work file left"; else no "P1 back: $(cat "$snap")"; fi
    hrc
    if idle; then ok "P1 nothing more at the check after it"; else no "P1 after: $(tcalls)"; fi
    # ... two owners due at one check: one put each, one restart after both; a v2 (folder) row goes back as saved
    twogone; FD=$(printf '%s\n' "$G0" | awk -F'\t' -v OFS='\t' '{ $2 = "v2"; $3 = 7; print $0, -100, 0, 3, 0 }')
    printf '%s\n' "$B0" "$FD" > "$fx/db.rows"; hrc; : > "$fx/db.rows"; hrc
    if dlog "owners=2 rows=0 dropped=2 dropowners=2 session=2 pending=2 putback=0 $Z (ok)" && idle; then ok "P1 two owners: both rows pended"; else no "P1 two pend: $(cat "$clog")"; fi
    hrc
    if dlog "owners=2 rows=0 dropped=0 dropowners=0 session=2 pending=0 putback=2 $Z (ok)" && [ "$(puts)" = 'com.x.browser;com.x.gone;' ] && [ "$(cat "$fx/db.put")" = "$(printf '%s\n' "$B0" "$FD")" ] \
       && [ "$(ams)" = 1 ] && [ "$(grep -e '^tool ' -e '^am ' "$calls" | tail -n 1 | cut -d' ' -f1)" = am ]; then ok "P1 two owners: one put each, one restart after both"; else no "P1 two put: $(cat "$clog") calls: $(cat "$calls")"; fi

    # P2 the row is back by itself before the next check (in another cell): nothing is put, the pend line is gone
    twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
    MV=$(printf '%s\n' "$G0" | awk -F'\t' -v OFS='\t' '{ $4 = 5; $5 = 2; print }'); printf '%s\n' "$B0" "$MV" > "$fx/db.rows"
    hrc
    if dlog "owners=2 rows=2 dropped=0 dropowners=0 session=1 pending=0 putback=0 $Z (ok)" && idle && [ "$(snapn pend)" = 0 ] && [ "$(snapn back)" = 0 ]; then ok "P2 a row that came back by itself is not put"; else no "P2 log: $(cat "$clog") calls: $(tcalls)"; fi

    # P3 the pin went before the next check (THE BOUND's late-saved unpin): the user removed it, nothing is put
    twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
    mkrecp com.x.browser:1 com.x.gone:0
    hrc
    if dlog "owners=2 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=0 $Z (ok)" && idle && [ "$(snapn pend)" = 0 ]; then ok "P3 the owner's pin count fell: nothing is put"; else no "P3 log: $(cat "$clog") calls: $(tcalls)"; fi
    # ... and an owner that lost two rows and one pin at one check pends nothing: which one the user removed is unknown
    reset; : > "$st/.shortcutsapplied.10"; mkrecp com.x.browser:1 com.x.gone:2; printf '%s\n' "$B0" "$G0" "$G1" > "$fx/db.rows"; hrc
    mkrecp com.x.browser:1 com.x.gone:1; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
    if dlog "owners=2 rows=1 dropped=1 dropowners=1 session=1 pending=0 putback=0 $Z (ok)"; then ok "P3 an owner with a removed pin pends nothing"; else no "P3 mixed: $(cat "$clog")"; fi
    hrc
    if idle; then ok "P3 ... and nothing is put after it"; else no "P3 mixed calls: $(tcalls)"; fi

    # P4 the owner left the record, or is in .waiting, at the next check: nothing is put
    for c in left waiting; do
      twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
      if [ "$c" = left ]; then mkrecp com.x.browser:1; else printf '%s\n' com.x.gone > "$rec/.waiting"; fi
      hrc
      if dlog "owners=1 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=0 $Z (ok)" && idle && [ "$(snapn pend)" = 0 ]; then ok "P4 owner $c: nothing is put"; else no "P4 $c: $(cat "$clog") calls: $(tcalls)"; fi
    done
    # ... a noowners check in between forgets the pend line as well
    twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
    rm -rf "$rec"; hrc; mkrecp com.x.browser:1 com.x.gone:1; hrc
    if dlog "owners=2 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=0 $Z (ok)" && idle; then ok "P4 a noowners check drops the pend line"; else no "P4 noowners: $(cat "$clog") calls: $(tcalls)"; fi

    # P5 a row already put back and lost again is counted, never pended or put again, also across a noowners check
    for c in direct noowners; do
      twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc; hrc
      if [ "$c" = noowners ]; then
        rm -rf "$rec"; hrc
        if dlog "owners=0 rows=0 dropped=0 dropowners=0 session=1 pending=0 putback=0 $Z (noowners)" && [ "$(snapn back)" = 1 ] && [ "$(snapn total)" = 1 ] && [ "$(grep -c '' "$snap")" = 2 ] && nmode "$snap"; then ok "P5 noowners keeps the total and back lines alone"; else no "P5 noowners: $(cat "$clog") snapshot: $(cat "$snap")"; fi
        mkrecp com.x.browser:1 com.x.gone:1
      fi
      printf '%s\n' "$B0" "$G0" > "$fx/db.rows"; hrc; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
      if dlog "owners=2 rows=1 dropped=1 dropowners=1 session=2 pending=0 putback=0 $Z (ok)" && idle; then ok "P5 $c: the same row lost again is counted, not pended"; else no "P5 $c again: $(cat "$clog")"; fi
      hrc
      if idle && [ "$(grep -c '' "$fx/db.put")" = 1 ] && [ "$(snapn back)" = 1 ]; then ok "P5 $c: put once in the session"; else no "P5 $c put again: $(tcalls)"; fi
    done

    # P6 a put that exits 6, or whose exit-0 answer does not parse, is putfail=1 and is never retried
    twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
    hrc 'PUTFAIL=com.x.gone PUTRC=6'
    if dlog 'owners=2 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=0 occupied=0 putfail=1 (ok)' && [ "$(puts)" = 'com.x.gone;' ] && [ "$(ams)" = 0 ]; then ok "P6 exit 6: putfail=1, no restart"; else no "P6 exit 6: $(cat "$clog") calls: $(cat "$calls")"; fi
    hrc
    if idle && dlog "owners=2 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=0 $Z (ok)"; then ok "P6 exit 6: not retried"; else no "P6 exit 6 retried: $(tcalls)"; fi
    for c in 'put 1 dup 0 occupied 0' 'put x dup 0 occupied 0 malformed 0' ''; do
      twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
      printf '%s\n' "$c" > "$fx/putout"
      hrc
      if dlog 'owners=2 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=0 occupied=0 putfail=1 (ok)' && [ "$(ams)" = 1 ]; then ok "P6 answer '$c': putfail=1, one restart"; else no "P6 answer '$c': $(cat "$clog") calls: $(cat "$calls")"; fi
      hrc
      if idle; then ok "P6 answer '$c': not retried"; else no "P6 answer '$c' retried: $(tcalls)"; fi
    done

    # P7 the cell is taken, or the row is a dup: nothing was inserted, so no restart
    for c in 'put 0 dup 0 occupied 1 malformed 0:1' 'put 0 dup 1 occupied 0 malformed 0:0'; do
      twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
      printf '%s\n' "${c%:*}" > "$fx/putout"
      hrc
      if dlog "owners=2 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=0 occupied=${c##*:} putfail=0 (ok)" && [ "$(puts)" = 'com.x.gone;' ] && [ "$(ams)" = 0 ]; then ok "P7 '${c%:*}': occupied=${c##*:}, no restart"; else no "P7 '${c%:*}': $(cat "$clog") calls: $(cat "$calls")"; fi
    done

    # P8 a dbfail save between the pend and its due check keeps the snapshot byte for byte; the put comes at the next ok
    twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc; cp "$snap" "$ref"
    hrc TOOLRC=6
    if cmp -s "$snap" "$ref" && [ "$(snapn pend)" = 1 ] && idle && dlog "owners=2 rows=0 dropped=0 dropowners=0 session=1 pending=0 putback=0 $Z (dbfail)"; then ok "P8 dbfail keeps the pend line byte for byte, puts nothing"; else no "P8 dbfail: $(cat "$clog") snapshot: $(cat "$snap")"; fi
    rm -f "$ref"
    hrc
    if dlog "owners=2 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=1 $Z (ok)" && [ "$(puts)" = 'com.x.gone;' ]; then ok "P8 the put comes at the next ok check"; else no "P8 next: $(cat "$clog") calls: $(tcalls)"; fi

    # P9 every side file the put leaves takes launcher.db's owner and context, after the put; a failed chcon is putfail
    twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
    hrc MKSIDE=put
    c=$(grep -n '^tool put-shortcuts ' "$calls" | head -n 1 | cut -d: -f1)
    for f in -wal -shm -journal; do
      if [ "$(sed "1,${c:-1}d" "$calls" | grep -cxF "chown 10057:10057 $db$f")" = 1 ] && [ "$(sed "1,${c:-1}d" "$calls" | grep -cxF "chcon -h u:object_r:app_data_file:s0:c57,c258,c512,c768 $db$f")" = 1 ]; then ok "P9 put: launcher.db$f chown + chcon -h, after the put"; else no "P9 $f: $(cat "$calls")"; fi
    done
    if dlog "owners=2 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=1 $Z (ok)"; then ok "P9 a good fix-up: putfail=0"; else no "P9 log: $(cat "$clog")"; fi
    twogone; printf '%s\n' "$B0" > "$fx/db.rows"; hrc
    hrc 'MKSIDE=put CHCONRC=1'
    if dlog 'owners=2 rows=1 dropped=0 dropowners=0 session=1 pending=0 putback=1 occupied=0 putfail=1 (ok)' && [ "$(snapn back)" = 1 ] && [ "$(ams)" = 1 ]; then ok "P9 a failed chcon: putfail=1, the row inserted and the launcher restarted"; else no "P9 chcon: $(cat "$clog") calls: $(cat "$calls")"; fi
    hrc
    if idle; then ok "P9 a failed chcon: not retried"; else no "P9 chcon retried: $(tcalls)"; fi

    # P10 across P1-P9 nothing in roam.log or on the caller's stderr names a package, a title or an intent
    if [ -n "$(grep -F ' putback=1 ' "$dall")" ] && [ -n "$(grep -F ' putfail=1 ' "$dall")" ]; then ok "P10 control: the put lines were logged"; else no "P10 control: no put line"; fi
    if ! grep -qF -e 'com.x.' -e 'Bank' -e 'bank.example' -e "$(hex "$TTL")" -e "$(hex '#Intent')" -e 'p0-' "$dall" "$derr"; then ok "P10 no line and no caller stderr names a package, title or intent"; else no "P10 leak: $(grep -hF -e 'com.x.' -e 'Bank' -e "$(hex "$TTL")" "$dall" "$derr" | head -n 3)"; fi

    # ---- the notice's file (NWP-20270107-02): what a put-back did, two counts for the session's chooser ----
    local nf="$files/nowhere-homerows" old
    : > "$dall"; : > "$derr"; : > "$nall"
    # nhrc [<env>]: hrc, and the file it left kept for N8. onedue: a session whose next check has com.x.gone's row due.
    nhrc() { hrc "$@"; cat "$nf" >> "$nall" 2>/dev/null; }
    onedue() { twogone; printf '%s\n' "$B0" > "$fx/db.rows"; nhrc; }
    # ndir <folder> <putback> <notput> [<env>]: the helper alone, for the forms of an unread file
    ndir() {
      : > "$clog"; : > "$calls"
      env PATH="$CLEANPATH" LOG="$clog" CALLS="$calls" ${4:-} "$sh" -c '. "$1"; home_rows_notice "$2" 10 "$3" "$4"' x "$lib" "$1" "$2" "$3" </dev/null >/dev/null 2>>"$derr" || no "ndir: home_rows_notice failed"
      cat "$clog" >> "$dall"; cat "$nf" >> "$nall" 2>/dev/null
    }
    nfis() { printf 'v1 putback=%s notput=%s\n' "$1" "$2" | cmp -s - "$nf" && [ ! -L "$nf" ] && [ ! -e "$nf.tmp" ]; }
    nlog() { [ "$(grep -c 'home rows notice' "$clog")" = 1 ] && grep -qF -- "[roamd] shortcuts: home rows notice for user 10: putback=$1 notput=$2 ($3) (NWP-20270107-02) " "$clog"; }
    nonote() { [ ! -e "$nf" ] && [ ! -e "$nf.tmp" ] && ! grep -q 'home rows notice' "$clog"; }
    nsay() { printf 'file: %s log: %s' "$(cat "$nf" 2>/dev/null)" "$(cat "$clog")"; }

    # N1 the check that only pends writes nothing; the one that puts the row back leaves the file, after its own line
    onedue
    if nonote && dlog "owners=2 rows=1 dropped=1 dropowners=1 session=1 pending=1 putback=0 $Z (ok)"; then ok "N1 a row only pended: no file, no notice line"; else no "N1 pend: $(nsay)"; fi
    nhrc
    if nfis 1 0 && nmode "$nf" && nlog 1 0 written; then ok "N1 the put-back leaves putback=1 notput=0, 0600, no .tmp, one line"; else no "N1 put: $(nsay)"; fi
    if [ "$(grep -F "$files" "$calls" | grep -F -e "stat -c %u:%g $files" -e 'nowhere-homerows')" = "$(printf '%s\n' "stat -c %u:%g $files" "chown 10057:10057 $nf.tmp" "mv -f $nf.tmp $nf" "restorecon $nf")" ]; then ok "N1 the folder's owner before the move, restorecon after it"; else no "N1 calls: $(cat "$calls")"; fi
    if [ "$(tail -n 1 "$clog" | grep -c 'home rows notice')" = 1 ] && [ "$(grep -c '' "$clog")" = 2 ]; then ok "N1 the notice line follows the check's line"; else no "N1 order: $(cat "$clog")"; fi
    # ... and no folder: no file, no line, no error
    ndir "$root/none" 1 0
    if [ ! -s "$clog" ] && [ ! -e "$root/none" ]; then ok "N1 no chooser folder: nothing written"; else no "N1 no folder: $(cat "$clog")"; fi

    # N2 a put that exits 6, or whose exit-0 answer does not parse: the owner's row is not put
    onedue; nhrc 'PUTFAIL=com.x.gone PUTRC=6'
    if nfis 0 1 && nlog 0 1 written; then ok "N2 exit 6: putback=0 notput=1"; else no "N2 exit 6: $(nsay)"; fi
    onedue; printf 'put x dup 0 occupied 0 malformed 0\n' > "$fx/putout"; nhrc
    if nfis 0 1 && nlog 0 1 written; then ok "N2 an answer that does not parse: putback=0 notput=1"; else no "N2 answer: $(nsay)"; fi

    # N3 a taken cell and a malformed line are not put; a dup is on the screen already
    for c in 'put 0 dup 0 occupied 1 malformed 0' 'put 0 dup 0 occupied 0 malformed 1'; do
      onedue; printf '%s\n' "$c" > "$fx/putout"; nhrc
      if nfis 0 1 && nlog 0 1 written; then ok "N3 '$c': notput=1"; else no "N3 '$c': $(nsay)"; fi
    done
    onedue; printf 'put 0 dup 1 occupied 0 malformed 0\n' > "$fx/putout"; nhrc
    if nonote && [ "$(puts)" = 'com.x.gone;' ]; then ok "N3 a dup: no file, no notice line"; else no "N3 dup: $(nsay)"; fi

    # N4 two owners due, the put of the one with two due rows fails: rows are counted, not owners
    reset; : > "$st/.shortcutsapplied.10"; mkrecp com.x.browser:1 com.x.gone:2; printf '%s\n' "$B0" "$G0" "$G1" > "$fx/db.rows"; nhrc
    : > "$fx/db.rows"; nhrc
    nhrc 'PUTFAIL=com.x.gone PUTRC=6'
    if nfis 1 2 && nlog 1 2 written && dlog 'owners=2 rows=0 dropped=0 dropowners=0 session=3 pending=0 putback=1 occupied=0 putfail=1 (ok)'; then ok "N4 one row put, two of a failed owner: putback=1 notput=2"; else no "N4 $(nsay)"; fi

    # N5 a second event before the file is read adds up, and the line has this check's numbers alone
    onedue; nhrc; : > "$fx/db.rows"; nhrc
    if nfis 1 0; then ok "N5 a check with nothing to tell leaves the unread file"; else no "N5 between: $(nsay)"; fi
    nhrc 'PUTFAIL=com.x.browser PUTRC=6'
    if nfis 1 1 && nlog 0 1 written; then ok "N5 a second event adds up: putback=1 notput=1"; else no "N5 second: $(nsay)"; fi
    for c in '3 4:4 4' '99998 0:99999 0' '99999 99998:99999 99998' '99999 0:99999 0'; do
      old=${c%%:*}; printf 'v1 putback=%s notput=%s\n' "${old% *}" "${old#* }" > "$nf"; ndir "$root/user/10" 1 0
      old=${c##*:}
      if nfis "${old% *}" "${old#* }" && nlog 1 0 written; then ok "N5 unread ${c%%:*}, one row more: $old"; else no "N5 $c: $(nsay)"; fi
    done
    # ... any other content is replaced
    for c in 'v2 putback=3 notput=1\n' 'v1 putback=03 notput=1\n' 'v1 putback=3 notput=01\n' 'v1 putback=3 notput=1\nv1 putback=3 notput=1\n' \
             'v1 putback=3 notput=1\n\n' 'v1 putback=3 notput=1 com.x.gone\n' 'v1 com.x.gone putback=3 notput=1\n' 'v1 putback=100000 notput=1\n' \
             'v1 putback=-3 notput=1\n' 'v1 putback=3\n' 'v1  putback=3 notput=1\n' 'v1 putback=3 notput=1\0\n' ''; do
      printf "$c" > "$nf"; ndir "$root/user/10" 1 0
      if nfis 1 0 && nlog 1 0 written; then ok "N5 '$c' is replaced"; else no "N5 '$c': $(nsay)"; fi
    done
    rm -f "$nf"; printf 'v1 putback=3 notput=1\n' > "$fx/elsewhere"; ln -s "$fx/elsewhere" "$nf"; ndir "$root/user/10" 1 0
    if nfis 1 0 && [ "$(cat "$fx/elsewhere")" = 'v1 putback=3 notput=1' ]; then ok "N5 a link is replaced, its target untouched"; else no "N5 link: $(nsay)"; fi
    rm -f "$nf"; mkdir -p "$nf/d" "$nf.tmp/d"; ndir "$root/user/10" 1 0
    if nfis 1 0 && [ -f "$nf" ]; then ok "N5 a folder of that name is replaced"; else no "N5 folder: $(ls -R "$files" | head -n 20)"; fi

    # N6 a failed chown: writefail, no .tmp, an older file byte for byte (with none, none)
    onedue; nhrc CHOWNRC=1
    if [ ! -e "$nf" ] && [ ! -e "$nf.tmp" ] && nlog 1 0 writefail; then ok "N6 a failed chown: writefail, no file, no .tmp"; else no "N6 none: $(ls "$files") $(nsay)"; fi
    onedue; printf 'v1 putback=3 notput=4\n' > "$nf"; nhrc CHOWNRC=1
    if nfis 3 4 && nlog 1 0 writefail; then ok "N6 a failed chown: the older file as it was"; else no "N6 older: $(ls "$files") $(nsay)"; fi
    # ... a read or a compare that fails says nothing about the content: the unread numbers stay
    for c in HEADRC=1 CMPRC=2; do
      printf 'v1 putback=3 notput=4\n' > "$nf"; ndir "$root/user/10" 1 0 "$c"
      if nfis 3 4 && nlog 1 0 writefail && ! grep -q '^mv ' "$calls"; then ok "N6 $c: writefail, the older file as it was"; else no "N6 $c: $(ls "$files") $(nsay)"; fi
      # ... unless the chooser took the file at that moment: this check's numbers are written alone
      printf 'v1 putback=3 notput=4\n' > "$nf"; ndir "$root/user/10" 1 0 "$c TAKEN=1"
      if nfis 1 0 && nlog 1 0 written; then ok "N6 $c, the file taken meanwhile: putback=1 notput=0"; else no "N6 $c taken: $(nsay)"; fi
    done
    # ... a leftover .tmp that cannot be removed is never written through, with an older file and with none
    for c in older none; do
      rm -rf "$nf" "$nf.tmp"; printf 'another file\n' > "$fx/elsewhere"; ln -s "$fx/elsewhere" "$nf.tmp"
      [ "$c" = none ] || printf 'v1 putback=3 notput=4\n' > "$nf"
      ndir "$root/user/10" 1 0 RMRC=1
      old=$(cat "$nf" 2>/dev/null)
      if [ "$(cat "$fx/elsewhere")" = 'another file' ] && [ ! -L "$nf" ] && nlog 1 0 writefail && ! grep -q '^mv ' "$calls" \
        && { [ "$c:$old" = 'older:v1 putback=3 notput=4' ] || { [ "$c" = none ] && [ ! -e "$nf" ]; }; }; then ok "N6 a leftover link that stays ($c): writefail, its target untouched, no move"; else no "N6 link $c: $(cat "$fx/elsewhere") $(nsay)"; fi
      rm -rf "$nf" "$nf.tmp"
    done

    # N7 a failed side-file fix-up after a good put: the row is on the screen
    onedue; nhrc 'MKSIDE=put CHCONRC=1'
    if nfis 1 0 && nlog 1 0 written && logs 'putback=1 occupied=0 putfail=1 (ok)'; then ok "N7 a failed fix-up after a good put: putback=1 notput=0"; else no "N7 $(nsay)"; fi

    # N8 across N1-N7 neither the file, roam.log nor the caller's stderr names a package, a title or an intent
    if grep -q '^v1 putback=1 notput=0$' "$nall" && grep -qF '(written)' "$dall" && grep -qF '(writefail)' "$dall"; then ok "N8 control: files and both notice lines were kept"; else no "N8 control: nothing kept"; fi
    if ! grep -qF -e 'com.x.' -e 'Bank' -e 'bank.example' -e "$(hex "$TTL")" -e "$(hex '#Intent')" -e 'p0-' "$dall" "$derr" "$nall"; then ok "N8 no file, no line and no caller stderr names a package, title or intent"; else no "N8 leak: $(grep -hF -e 'com.x.' -e 'Bank' -e "$(hex "$TTL")" "$dall" "$derr" "$nall" | head -n 3)"; fi

    # H8 no log line, in any case above, names a package, a title or an intent (plain or hex)
    if [ -s "$all" ] && ! grep -qF -e 'com.x.' -e 'Bank' -e 'bank.example' -e "$(hex "$TTL")" -e "$(hex '#Intent')" "$all"; then ok "H8 no log line names a package, title or intent"; else no "H8 log: $(grep -F -e 'com.x.' -e 'Bank' -e "$(hex "$TTL")" "$all")"; fi
  fi

  rm -rf "$root" "$st" "$fx" "$lib" "$clog" "$all" "$calls" "$ref" "$dall" "$derr" "$nall"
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
HC='/^home_rows_check() {$/,/^}$/'
mutant "M-D1 the waiting filter dropped" D1 \
  "$HC"'{/^      \[ -f "\$_rec\/.waiting" \] && grep -qxF -- "\$_p" "\$_rec\/.waiting" 2>\/dev\/null && continue$/d;}'
mutant "M-D2 the compare by whole line instead of intent" D3b \
  "$HC"'{s#oi\[no\] = \$12#oi[no] = substr($0, 5)#;s#ni\[\$1 SUBSEP \$11\] = 1#ni[$1 SUBSEP $0] = 1#;}'
mutant "M-D3 unpinned not subtracted" D3 \
  "$HC"'s#d = lost\[p\] - u;#d = lost[p];#'
mutant "M-D5 the snapshot rewritten after a failed save" D5 \
  "$HC"'s#^        \*) _cls=dbfail ;;$#        *) : > "$_w/rows" ;;#'
mutant "M-D6 the capture-class guard removed" D6 \
  "$HC"'{/^  case "\${SHORTCUT_CAP_CLS:-}" in captured|unchanged) ;; \*) return 0 ;; esac$/d;}'
mutant "M-D8 the tool's stderr in the log" D8 \
  "$HC"'s#"\$_tool" save-shortcuts "\$_db" "\$_w/owners" "\$_w/rows" </dev/null >/dev/null 2>/dev/null#"$_tool" save-shortcuts "$_db" "$_w/owners" "$_w/rows" </dev/null >/dev/null 2>>"$LOG"#'
mutant "M-D9 the in op's snapshot remove dropped" D9 \
  '/^    rm -rf "\$STATE\/.homesnap.\$uid" "\$STATE\/.homesnap.\$uid.new" "\$STATE\/.homesnap.\$uid.w" 2>\/dev\/null/d'
mutant "M-P1 the put runs at the check that first sees the loss" P1 \
  "$HC"'s#print "pend\\t" np\[ow\[i\]\] "\\t" ol\[i\] > out#print ol[i] > due#'
mutant "M-P2 a due row not checked against the current rows" P2 \
  "$HC"'{/^              if (k in ni) continue$/d;}'
mutant "M-P3 the pin test dropped" P3 \
  "$HC"'{/^              if (np\[qw\[i\]\] + 0 < qn\[i\] + 0) continue$/d;}'
mutant "M-P5 the back line not written" P5 \
  "$HC"'{/print "back\\t" qw\[i\]/d;}'
mutant "M-P6 a failed put is retried" P6 \
  "$HC"'s#^            if \[ "\$_rc" != 0 \]; then #&{ grep -v "^back" "$_snap"; sed "s/^/pend\\t0\\t/" "$_w/due"; } > "$_snap.r"; mv -f "$_snap.r" "$_snap"; #'
mutant "M-P7 the restart on every put, inserted or not" P7 \
  "$HC"'s#^            \[ "\${_x% \*}" = 0 \] || _hstop=yes$#            _hstop=yes#'
mutant "M-P10 the put's stderr in the log" P10 \
  "$HC"'s#put-shortcuts "\$_db" "\$_p" "\$_w/due" </dev/null 2>/dev/null#put-shortcuts "$_db" "$_p" "$_w/due" </dev/null 2>>"$LOG"#'
HN='/^home_rows_notice() {$/,/^}$/'
mutant "M-N1 the file written when a row is only pended" N1 \
  "$HC"'s#^  _nnp=\$((_nnp+_nocc))$#  _nnp=$((_nnp+_nocc+_npd))#'
mutant "M-N2 a failed owner counted as one row" N4 \
  "$HC"'s#_nnp=\$((_nnp+_nw))#_nnp=$((_nnp+1))#g'
mutant "M-N3 taken cells left out" N3 \
  "$HC"'{/^  _nnp=\$((_nnp+_nocc))$/d;}'
mutant "M-N4 the unread numbers not added" N5 \
  "$HN"'{s#_a=\$((_a+_pb))#_a=$_pb#;s#_b=\$((_b+_nq))#_b=$_nq#;}'
mutant "M-N5 any old content accepted" N5 \
  "$HN"'s#cmp -s "\$_nf.tmp" "\$_nf" 2>/dev/null; _rc=\$?#_rc=0#'
mutant "M-N6 the .tmp left after a failed chown" N6 \
  "$HN"'s#^    rm -f "\$_nf.tmp" 2>/dev/null$#    :#'
mutant "M-N7 a failed fix-up counted as not put" N7 \
  "$HC"'s#^            \[ "\$_fix" = 0 \] || _npf=\$((_npf+1))$#            [ "$_fix" = 0 ] || { _npf=$((_npf+1)); _nnp=$((_nnp+_nw)); }#'
mutant "M-N8 an owner's name in the notice line" N8 \
  "$HN"'s#(\$_cls) (NWP-20270107-02)#($_cls) (NWP-20270107-02) $(ls "$_bd/nowhere-shortcuts/packages" 2>/dev/null | head -n 1)#'
mutant "M-N9 malformed lines left out" N3 \
  "$HC"'s#_nnp=\$((_nnp+_x))#:#'
mutant "M-N10 a failed read or compare taken for other content" N6 \
  "$HN"'s#^    if \[ "\$_rc" -gt 1 \] && \[ -e "\$_nf" \]; then _go=no; fi$#    :#'
mutant "M-N11 a leftover .tmp that stays is written through" N6 \
  "$HN"'{s#^  rm -rf "\$_nf.tmp" 2>/dev/null || _go=no$#  rm -rf "$_nf.tmp" 2>/dev/null#;/^  if \[ -e "\$_nf.tmp" \] || /d;}'
mutant "M-N12 a file taken meanwhile called a failure" N6 \
  "$HN"'s#\[ "\$_rc" -gt 1 \] && \[ -e "\$_nf" \]#[ "$_rc" -gt 1 ]#'
echo; [ "$MRC" = 0 ] && echo "all mutations convicted" || echo "⚠ a mutation survived, did not apply, or was not convicted by its named assertion"
exit $MRC
