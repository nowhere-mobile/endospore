#!/usr/bin/env bash
# test-grant-timing.sh [--mutate] -- the grant op's bundle count and step timings reach an in-session issue report
# (NWP-20261119-07, backlog: 0.5.49's grant op runs the Keystore sweep, at least fifteen execs per restored bundle,
# while the GRANT-PERMS handler holds the daemon's session lock, ...). roam.log's TIMING lines fall outside the
# report's trimmed tail, so roamd's grant arm also writes one line to $STATE/grant-timing
# (v=1 bundles=<n> keystore_ms=<n> perms_ms=<n> total_ms=<n>) and grant_timing.go reads it into four status keys,
# at session scope only.
#
# The Go half runs grant_timing_test.go. The shell half extracts the REAL grant arm, _ms, _tlog and ks_in_dir from
# nowhere_roamd.sh BY ANCHOR and runs them under every shell found (bash sh, plus dash and mksh when installed),
# with every other helper the arm calls stubbed and two bundles planted in keystore-in/<uid>. The keystore_register_all
# stub MOVES the bundles out of keystore-in, as the real sweep does, so a count taken after the sweep reads 0. Cases:
#   A  a full run leaves one line of the exact shape with bundles=2, no .tmp, OK in $RES, and both TIMING lines
#      in roam.log unchanged;
#   B  a run cut off before its end (grant_perms_for exits) leaves no earlier grant-timing file;
#   C  an unset uid counts 0 bundles;
#   D  the arm drops an earlier session's $STATE/od-grow-timing (od_watched's du timings, NWP-20261202-34): an app's
#      data size is a profile fact, so a report never carries an earlier session's sizes;
#   E  the arm drops an earlier $STATE/coldde-unpark (de_recreated_note's figures, NWP-20261206-14): a report never
#      carries an earlier session's resume.
# NWP-20261224-10 (backlog: A sign-in starts a process for nearly every step, and on a phone where a process start is
# expensive that roughly doubles the sign-in): the REAL _pc is extracted too, and A runs over a fake stat file named by
# _PROC_STAT whose processes counter the keystore_register_all and grant_perms_for stubs advance by 40 and 7, so the
# line ends in keystore_procs=40 perms_procs=7 total_procs=47 exactly;
#   F  with no stat file the line is the four-field line exactly, with no procs field;
#   G  a stat file the keystore stub empties (a read that fails mid-arm) gives the four-field line exactly.
# --mutate breaks each guard in turn on a COPY (the roamd script or the Go package); each mutant must be CONVICTED
# (the shell ones under every shell; the Go ones by a real `--- FAIL`). One that fails to apply or compile is a failure.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
. ./suite-report.sh
TESTS='TestGrantTiming'
ROAMD=../vendor-common/bin/nowhere_roamd.sh
[ -f "$ROAMD" ] || { echo "no such script: $ROAMD" >&2; exit 2; }
SHELLS="bash sh"
for s in dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done

out=$(go test -count=1 -timeout 180s -run "$TESTS" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1

# extract <script> <out> -> 0 when every anchor was found
extract() {
  local f="$1" out="$2" piece fn
  rm -f "$out"
  for fn in _ms _tlog; do
    piece=$(sed -n "/^$fn() /p" "$f")
    [ -n "$piece" ] || return 1
    printf '%s\n' "$piece" >> "$out"
  done
  piece=$(sed -n '/^_pc() {$/,/^}$/p' "$f")   # NWP-20261224-10
  [ -n "$piece" ] || return 1
  printf '%s\n' "$piece" >> "$out"
  piece=$(sed -n '/^ks_in_dir() {$/,/^}$/p' "$f")
  [ -n "$piece" ] || return 1
  printf '%s\n' "$piece" >> "$out"
  piece=$(sed -n '/^  grant)$/,/^    ;;$/p' "$f" | sed '1d;$d')
  [ -n "$piece" ] || return 1
  printf '%s\n' "$piece" >> "$out"
}

# shellsuite <roamd> <shell> [quiet] -> 0 when every case behaved
shellsuite() {
  local f="$1" sh_="$2" quiet="${3:-}" p=0 x=0 body T line n
  ok() { p=$((p+1)); [ -n "$quiet" ] || printf '  ok    [%s] %s\n' "$sh_" "$1"; }
  no() { x=$((x+1)); [ -n "$quiet" ] || printf '  FAIL  [%s] %s\n' "$sh_" "$1"; }
  body=$(mktemp -p "$W") || return 2
  extract "$f" "$body" || { no "EXTRACTION FAILED -- _ms, _tlog, _pc, ks_in_dir or the grant arm is missing in $f"; return 1; }

  # prep <dir> <uid> <grant_perms_for body> [stat] -> <dir>/run.sh, the re-rooted arm behind its variables and stubs.
  # stat: "" no stat file; "count" a fake /proc/stat that the stubs advance; "drop" one the keystore stub empties.
  # pbump <n>: advance the fake counter by n (a stub's own processes), only when the stat file holds one.
  prep() {
    local d="$1"
    case "${4:-}" in
      count|drop) printf 'cpu  1 2 3 4\nctxt 77\nprocesses 5000\nprocs_running 1\n' > "$d/stat" ;;
    esac
    mkdir -p "$d/data/nowhere/keystore-in/10" "$d/state"
    printf 'k\n' > "$d/data/nowhere/keystore-in/10/com.ex.a.keys"
    printf 'k\n' > "$d/data/nowhere/keystore-in/10/com.ex.b.keys"
    {
      printf "uid=%s; LOG='%s'; STATE='%s'; RES='%s'; KS_IN='%s'; MOVED='%s'; _PROC_STAT='%s'\n" "$2" "$d/log" "$d/state" "$d/res" \
        "$d/data/nowhere/keystore-in" "$d/moved" "$d/stat"
      printf '%s\n' 'pbump() { local l n; [ -f "$_PROC_STAT" ] || return 0; l=$(grep "^processes " "$_PROC_STAT") || return 0; n=${l#processes }; sed -i "s/^processes .*/processes $((n + $1))/" "$_PROC_STAT"; }'
      if [ "${4:-}" = drop ]; then
        printf '%s\n' 'ks_bump() { : > "$_PROC_STAT"; }'
      else
        printf '%s\n' 'ks_bump() { pbump 40; }'
      fi
      printf '%s\n' "ACCT_AUTH_PKG=com.google.android.gms; PLAY_STORE_PKG=com.android.vending"
      printf '%s\n' 'home_pin() { :; }; nav_apply() { :; }; aod_apply() { :; }; a11y_apply() { :; }; compstate_apply() { :; }; autofill_apply() { :; }; shortcut_apply() { :; }'
      printf '%s\n' 'acct_reload() { :; }; sync_apply() { :; }; am() { :; }; pm() { :; }; immersive_confirm_apply() { :; }'
      # NWP-20261231-05: the CHECKIN kick's helpers; capture off, so the send keeps /dev/null as before.
      printf '%s\n' 'checkin_can_capture(){ return 1; }; checkin_kick_note(){ echo "bc=nocap res=- live=no"; }; checkin_rcv_count(){ echo '\''?'\''; }'
      printf 'grant_perms_for() { pbump 7; %s; }\n' "$3"
      printf '%s\n' 'keystore_register_all() { mkdir -p "$MOVED"; mv "$KS_IN/10"/*.keys "$MOVED/" 2>/dev/null; ks_bump; return 0; }'
      sed "s#/data/#$d/data/#g" "$body"
    } > "$d/run.sh"
  }

  # ---- A: a full run ----
  T=$(mktemp -d -p "$W") || return 2
  prep "$T" 10 ':' count
  "$sh_" "$T/run.sh" >/dev/null 2>"$T/err"
  line=$(cat "$T/state/grant-timing" 2>/dev/null)
  n=$(awk 'END { print NR }' "$T/state/grant-timing" 2>/dev/null)
  if [[ "$line" =~ ^v=1\ bundles=2\ keystore_ms=[0-9]+\ perms_ms=[0-9]+\ total_ms=[0-9]+\ keystore_procs=40\ perms_procs=7\ total_procs=47$ ]] && [ "$n" = 1 ]; then
    ok "A one line of the shape, bundles=2, procs 40 7 47: $line"
  else
    no "A grant-timing is '$line' ($n line(s)), want one line v=1 bundles=2 keystore_ms=<n> perms_ms=<n> total_ms=<n> keystore_procs=40 perms_procs=7 total_procs=47"
  fi
  [ ! -s "$T/err" ] && ok "A nothing on stderr" || no "A stderr: $(head -n 1 "$T/err")"
  [ ! -e "$T/state/grant-timing.tmp" ] && ok "A no grant-timing.tmp left" || no "A grant-timing.tmp left behind"
  [ "$(cat "$T/res" 2>/dev/null)" = OK ] && ok "A the arm answered OK" || no "A the arm did not answer OK"
  n=$(grep -cE '^\[roamd\] TIMING grant-keystore [0-9]+ms \(user 10\) ' "$T/log" 2>/dev/null)
  [ "$n" = 1 ] && ok "A roam.log keeps one TIMING grant-keystore line" || no "A ${n:-0} TIMING grant-keystore lines, want 1"
  n=$(grep -cE '^\[roamd\] TIMING grant-135 [0-9]+ms \(user 10\) ' "$T/log" 2>/dev/null)
  [ "$n" = 1 ] && ok "A roam.log keeps one TIMING grant-135 line" || no "A ${n:-0} TIMING grant-135 lines, want 1"

  # ---- B: cut off before its end, over an earlier session's file ----
  T=$(mktemp -d -p "$W") || return 2
  prep "$T" 10 'exit 0'
  printf 'v=1 bundles=9 keystore_ms=1 perms_ms=1 total_ms=1\n' > "$T/state/grant-timing"
  "$sh_" "$T/run.sh" >/dev/null 2>&1
  [ ! -e "$T/state/grant-timing" ] && ok "B a grant cut off before its end leaves no earlier grant-timing" \
    || no "B the earlier grant-timing survived: '$(cat "$T/state/grant-timing" 2>/dev/null)'"
  [ "$(cat "$T/res" 2>/dev/null)" != OK ] && ok "B the cut-off arm did not answer OK" || no "B the stub did not cut the arm off"

  # ---- C: an unset uid counts 0 ----
  T=$(mktemp -d -p "$W") || return 2
  prep "$T" '' ':'
  "$sh_" "$T/run.sh" >/dev/null 2>&1
  line=$(cat "$T/state/grant-timing" 2>/dev/null)
  if [[ "$line" =~ ^v=1\ bundles=0\ keystore_ms=[0-9]+\ perms_ms=[0-9]+\ total_ms=[0-9]+$ ]]; then
    ok "C an unset uid counts bundles=0"
  else
    no "C an unset uid wrote '$line', want bundles=0"
  fi

  # ---- D: the arm drops an earlier session's od-grow-timing (NWP-20261202-34) ----
  T=$(mktemp -d -p "$W") || return 2
  prep "$T" 10 ':'
  printf 'v=1 vols=3 reads=9 du_ms=9 max_ms=9 kib=9\n' > "$T/state/od-grow-timing"
  "$sh_" "$T/run.sh" >/dev/null 2>&1
  [ ! -e "$T/state/od-grow-timing" ] && ok "D the grant arm drops the last session's od-grow-timing" \
    || no "D the earlier od-grow-timing survived: '$(cat "$T/state/od-grow-timing" 2>/dev/null)'"

  # ---- E: the arm drops an earlier session's coldde-unpark (NWP-20261206-14) ----
  T=$(mktemp -d -p "$W") || return 2
  prep "$T" 10 ':'
  printf 'v=1 found=1 after_park_s=9 db_bytes=9 wal_bytes=9 emails=0 ss_fds=1 pkgs_delta_s=9 pkgr_delta_s=9\n' > "$T/state/coldde-unpark"
  "$sh_" "$T/run.sh" >/dev/null 2>&1
  [ ! -e "$T/state/coldde-unpark" ] && ok "E the grant arm drops the last session's coldde-unpark" \
    || no "E the earlier coldde-unpark survived: '$(cat "$T/state/coldde-unpark" 2>/dev/null)'"

  # ---- F: no stat file: the four-field line exactly (NWP-20261224-10) ----
  T=$(mktemp -d -p "$W") || return 2
  prep "$T" 10 ':'
  "$sh_" "$T/run.sh" >/dev/null 2>"$T/err"
  line=$(cat "$T/state/grant-timing" 2>/dev/null)
  if [[ "$line" =~ ^v=1\ bundles=2\ keystore_ms=[0-9]+\ perms_ms=[0-9]+\ total_ms=[0-9]+$ ]]; then
    ok "F no stat file: the four-field line, no procs field"
  else
    no "F no stat file: '$line', want v=1 bundles=2 keystore_ms=<n> perms_ms=<n> total_ms=<n> and nothing after it"
  fi
  [ ! -s "$T/err" ] && ok "F nothing on stderr" || no "F stderr: $(head -n 1 "$T/err")"

  # ---- G: the counter read fails after the keystore sweep: the four-field line exactly ----
  T=$(mktemp -d -p "$W") || return 2
  prep "$T" 10 ':' drop
  "$sh_" "$T/run.sh" >/dev/null 2>"$T/err"
  line=$(cat "$T/state/grant-timing" 2>/dev/null)
  if [[ "$line" =~ ^v=1\ bundles=2\ keystore_ms=[0-9]+\ perms_ms=[0-9]+\ total_ms=[0-9]+$ ]]; then
    ok "G a read that fails mid-arm: the four-field line, no part of the procs group"
  else
    no "G a read that fails mid-arm: '$line', want the four-field line and nothing after it"
  fi
  [ ! -s "$T/err" ] && ok "G nothing on stderr" || no "G stderr: $(head -n 1 "$T/err")"

  [ -n "$quiet" ] || printf '  [%s] (%d ok, %d failed)\n' "$sh_" "$p" "$x"
  [ "$x" = 0 ]
}

SRC=0
echo "shells: $SHELLS"
for s in $SHELLS; do
  echo "== grant arm [$s] =="
  shellsuite "$ROAMD" "$s" || SRC=1
done
[ "$SRC" = 0 ] || { echo "shell half FAILED"; exit 1; }
echo "shell half passed"
[ "${1:-}" = --mutate ] || exit 0

echo; echo "== mutants (each MUST be convicted) =="
fails=0
# smut <label> <sed args...>: a COPY of roamd, refused when the sed changed nothing; convicted under EVERY shell
smut() {
  local label="$1" m s_; shift
  m=$(mktemp -p "$W") || { fails=$((fails+1)); return; }
  sed "$@" "$ROAMD" > "$m"
  if cmp -s "$ROAMD" "$m"; then echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); rm -f "$m"; return; fi
  for s_ in $SHELLS; do
    if shellsuite "$m" "$s_" quiet; then echo "  SURVIVED  [$s_] $label"; fails=$((fails+1)); else echo "  convicted [$s_] $label"; fi
  done
  rm -f "$m"
}
# mut <label> <file> <regex> <replacement>: exactly one substitution in a package copy; needs a real `--- FAIL`
mut() {
  local label=$1 file=$2 P res
  P=$(mktemp -d -p "$W") || { fails=$((fails+1)); return; }
  cp -a . "$P" || { fails=$((fails+1)); return; }
  python3 - "$P/$file" "$3" "$4" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); rm -rf "$P"; return; }
import re, sys
p, pat, repl = sys.argv[1:4]
s = open(p).read()
n, k = re.subn(pat, lambda m: m.expand(repl), s, count=1)
if k != 1 or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
  res=$(cd "$P" && go test -count=1 -timeout 180s -run "$TESTS" -v . 2>&1)
  if grep -qE '^\s*--- FAIL' <<<"$res"; then echo "  convicted $label"
  elif grep -q 'build failed' <<<"$res"; then echo "  BROKEN    $label -- the mutant did not compile"; fails=$((fails+1))
  else echo "  SURVIVED  $label"; fails=$((fails+1)); fi
  rm -rf "$P"
}

smut "m1 the write removed" -e '/^           printf .v=1 bundles=/,/ "\$STATE\/grant-timing" 2>\/dev\/null$/c\           :'
smut "m2 bundles counted after the sweep" \
  -e '/^    _gtb=0; /{h;d;}' -e '/^    _tt=\$(_ms); _pc; _gpk0=\$_PC; keystore_register_all grant; _pc; _gpk1=\$_PC; _tlog grant-keystore "\$_tt"$/G'
mut "m3 the deviceScope guard dropped" report_issue.go 'if !deviceScope \{(\n\t+for k, v := range grantTimingStatus)' 'if true {\1'
mut "m4 the reader accepts a non-digit value" grant_timing.go 'bundles=\(\[0-9\]\{1,9\}\)' 'bundles=([^ ]{1,9})'
smut "m5 the top-of-arm rm removed" -e '/^    if \[ -n "\${STATE:-}" \]; then rm -f "\$STATE\/grant-timing" 2>\/dev\/null; fi$/d'
smut "m6 the od-grow-timing rm removed (D)" \
  -e '/^    if \[ -n "\${STATE:-}" \]; then rm -f "\$STATE\/od-grow-timing" 2>\/dev\/null; fi$/d'
smut "m7 the coldde-unpark rm removed (E)" \
  -e '/^    if \[ -n "\${STATE:-}" \]; then rm -f "\$STATE\/coldde-unpark" 2>\/dev\/null; fi$/d'
# NWP-20261224-10. Each names the case that convicts it. m8: F, the procs fields written after a failed read (all three
# 0). m9: TestGrantTimingMalformed's partial groups. m10: A's exact counts, the keystore and permission counts swapped.
# m11: A's total_procs, the whole arm's start count read after the keystore sweep.
smut "m8 the procs fields written after a failed read" \
  -e 's/^    case "\$_gpk0\.\$_gpk1\.\$_gpp0\.\$_gpp1\.\$_gpt0\.\$_gpt1" in$/    case "${_gpk0:-0}.${_gpk1:-0}.${_gpp0:-0}.${_gpp1:-0}.${_gpt0:-0}.${_gpt1:-0}" in/'
mut "m9 grantTimingRe accepts a partial group" grant_timing.go \
  '\(\?: keystore_procs=\(\[0-9\]\{1,12\}\) perms_procs=\(\[0-9\]\{1,12\}\) total_procs=\(\[0-9\]\{1,12\}\)\)\?' \
  '(?: keystore_procs=([0-9]{1,12}))?(?: perms_procs=([0-9]{1,12}))?(?: total_procs=([0-9]{1,12}))?'
smut "m10 the keystore and permission counts swapped" \
  -e 's/_gtq=" keystore_procs=\$_gpk perms_procs=\$_gpp /_gtq=" keystore_procs=$_gpp perms_procs=$_gpk /'
smut "m11 the whole-arm start count read after the keystore sweep" \
  -e 's/^    _gt0=\$(_ms); _pc; _gpt0=\$_PC /    _gt0=$(_ms) /' -e 's/; _pc; _gpk1=\$_PC; /; _pc; _gpk1=$_PC; _gpt0=$_PC; /'
[ "$fails" -eq 0 ] && echo "== all 11 mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
