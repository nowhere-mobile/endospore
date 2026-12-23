#!/usr/bin/env bash
# test-grant-window.sh [<nowhere_roamd.sh>] [--ref <roamd.sh>|<empty file>] [--mutate] -- grant_perms_for's rolling
# window of 6 (NWP-20261210-09). (Superseded by NWP-20261122-21: "of 6" -- the window is 16; G2, G3 and their mutants test 16.)
#
# WHY THIS IS COMMITTED. A nearly empty profile takes about 85 s from submit to home (docs/backlog.md, section B, "A
# nearly empty profile takes about 85 s from submit to home; target under 60 s"); cause (5) is `TIMING grant-135
# 5784ms for 136 permissions`. `pm grant` takes ONE package and ONE permission, so the calls cannot be merged. Before
# this slice the per-line calls and the declines ran in BATCHES of 6 (each batch waited for its slowest call) and the
# INTERNET default ran one `pm grant` at a time. Now every call goes through one rolling FIFO window of 6 (gwin_add).
# This suite proves the change keeps the same calls, counts, record and ordering barriers, and that the window rolls.
#
#   G1 the multiset of (verb, package, permission) calls equals the reference's on a mixed fixture (grant, appop,
#      deny, flags and foreground lines, ten third-party packages with no line), and so does the GRANT line, apart
#      from its date. The reference is origin/main's grant_perms_for (`git show`), or --ref <file>; with neither,
#      only the committed expected set below is compared.
#   G2 never more than 16 calls in flight, and at least 10 (the window is used, not a smaller one); the INTERNET
#      default reaches more than 1 in flight.
#   G3 rolling, not batched: the SIXTEENTH call sleeps 2 s, the others 0.1 s; at least 10 other calls start and end
#      inside it, counting only q17-q34 (FIFO gives 15; a batch barrier of 16 gives 0 on any host).
#   G4 a failing default grant is not counted in `+ N INTERNET default(s)` and is not in .granted.<uid>; a failing
#      per-line grant is not in `-> N perms`; the GRANT line equals the reference's.
#   G5 every successful default's package is in .granted.<uid> while every default call is slow.
#   G6 the first flags call starts after the last grant, deny revoke, appops and default call ended.
#   G7 the sign-in call logs TIMING grant-lines, grant-list3, grant-internet and grant-declines once each (a sign-in
#      with no nowhere-perms file too); a PKGFILTER call logs none of them.
#   G2 (the default's >1 in flight), G3 and G7 FAIL against origin/main's roamd (pass it as the first argument).
# NWP-20261227-14: the sign-in call's plain grants go to ONE app_process helper, np.GrantPerms, when its jar exists.
# G1-G7 run with no jar (the nohelper fallback, which forks every line as before). An `app_process` stub on PATH plays
# the helper: it logs `S helper` and `E helper` to the calls file, keeps its stdin in helper.in (and, byte for byte, in
# helper.raw since NWP-20270103-03), and answers `no <i>
# SecurityException` for a line the fail file names as `grant <pkg> <perm>`, else `ok <i>`. A mode file makes it exit
# 3, hang past NOWHERE_GRANT_TIMEOUT=1, drop its last line, add a line, or repeat index 1.
#   G8 helper path: no `pm grant` for a plain line; the helper's stdin plus the forked grants equal the reference's
#      grants; a foreground op only for an `ok` line, each after the helper ended; the appop, deny and flags calls,
#      the GRANT line and .granted.<uid> equal the reference's (two failing lines, one with a foreground op).
#   G9 fallback on rc 3, on a timeout, on a short, a long and a repeated-index answer: one fallback line with its
#      code; the calls, the GRANT line and the record equal the reference's.
#   G10 a PKGFILTER call never runs app_process, with the jar present.
#   G11 no jar: one `nohelper` fallback line; the calls, the GRANT line and the record equal the reference's.
#   G8-G11 FAIL against the roamd before NWP-20261227-14 (no helper, no fallback line).
# NWP-20261228-14: the sign-in's INTERNET default and its declines pass go to the same helper, one run each (the
# declines run with `declines` as its fourth argument). The stub tells the runs apart and keeps each one's stdin, argv
# and mode file apart (helper.internet.*, helper.declines.*); a declines line answers `no` when the fail file names
# `flags <pkg> <perm>`. G12-G16 use the G1 fixture plus an SMS-role keep, two refused declines lines, a fourth declines
# line, a failing default and a failing flags call, with the jar present.
#   G12 INTERNET helper path: no `pm grant ... INTERNET` fork; its stdin equals the frozen default set and the
#      reference's; `+ N INTERNET default(s)`, the GRANT line and .granted.<uid> equal the frozen ones and the reference's.
#   G13 INTERNET fallback on rc 3 and on a short answer: one `(internet)` fallback line; every batched default forked;
#      the calls, the GRANT line and the record equal the frozen ones and the reference's.
#   G14 declines helper path: no set-permission-flags or declines revoke fork; its stdin (package, permission, flags)
#      equals the frozen set and the reference's flags calls; the SMS-role keep and the refused lines never reach it;
#      the GRANT line equals the frozen one and the reference's; it starts after every grant, default and the two
#      earlier helper runs ended (G6's barrier), also with slow forked defaults.
#   G15 declines fallback on rc 3 and on a short answer: one `(declines)` fallback line; the calls, the GRANT line and
#      the record equal the frozen ones and the reference's.
#   G16 a PKGFILTER call runs app_process for neither, and forks its default and its flags calls as the reference does.
#   G11 also checks one nohelper line for each new batch. G12, G14 and G15 FAIL against the roamd before
#   NWP-20261228-14 (G13's fallback line too); G16 pins behaviour that does not change.
# NWP-20270103-03: the three batch files are written once each, not by one printf per line (printf is /system/bin/printf
# on the device's mksh, so that was a process start per line). The stubs make printf, mktemp, rm, cat, sort, sed, wc
# and grep functions that append `F <tool>` to a forks file, so a run counts the function's tool starts under every
# shell. The helper stub keeps its stdin byte for byte (helper.raw, helper.internet.raw, helper.declines.raw).
#   G18 count: 10 plain lines (two with a foreground op), 3 appop:, 1 flagged deny:, 2 flags: lines and 6 packages
#      with no line, then 40 plain lines and 24 packages: the same F count, at most G18_MAX (30 on this branch: 5 cat,
#      7 mktemp, 7 rm, 7 wc, 2 printf, 1 sed, 1 sort). origin/main before this slice: 50 and 128.
#   G19 bytes: for both G18 fixtures the three helper stdins are cmp-identical to frozen copies (g18_want) and to the
#      reference's; the G12 fixture's three against the reference's too.
#   G20 write failure, once per batch file (the plain batch, its foreground ops, the INTERNET default, the declines)
#      and per way (the writer fails before writing, after part, or writes part and returns 0): no helper for that
#      batch, no fallback line, and the calls, the GRANT line and .granted.<uid> equal G1's frozen values and the
#      reference's. G20 injects into `cat`, so against a roamd that writes with printf it reports the write never failed.
# NWP-20270104-07: the sign-in's appop: lines, its flagged deny: lines and the foreground op of each `ok` plain line go to
# ONE np.GrantPerms run in its `ops` mode (`allow|fg <pkg> <op>`, `revoke <pkg> <perm>`), at or above
# NOWHERE_GRANT_OPS_MIN lines (default 40; a case sets it through an opsmin file). The stub plays that run too (`ops` as
# its fourth argument: helper.ops.in, .raw, .argv, hmode.ops; an ops line answers `no` when the fail file names the call
# it stands for, `appops <pkg> <op>` or `revoke <pkg> <perm>`; hmode usage answers `ERR usage` exit 2, an old jar).
# Every case above runs at the default threshold, where these fixtures fork as before; G19 and G20 also run at 1.
#   G21 ops path: no appops or revoke fork; the ops stdin is byte for byte the frozen one (allow and revoke lines in
#      file order, then the fg lines of the `ok` grant lines in batch order); it starts after the grant run ended; the
#      GRANT line and .granted.<uid> equal the frozen ones and the reference's.
#   G22 ops fallback on rc 3, a short answer and `ERR usage` exit 2: one `(ops)` fallback line with its code; the calls,
#      the GRANT line and .granted.<uid> equal the frozen ones and the reference's.
#   G23 count: 3 appop:, 1 deny: and 2 foreground lines, then 12, 4 and 8: no appops or revoke fork and the same F count
#      in both, at most G18_MAX + 2 (the ops batch's cat and wc). origin/main forks one call per line.
#   G24 threshold: the G1 fixture (5 ops lines) takes the ops run at MIN=5 and forks at MIN=6 (the calls, the GRANT line
#      and the record equal the frozen ones and the reference's), and forks with MIN unset or not a number; the
#      `GRANT ops:` line names the count, the path and the threshold.
#   G19 also cmp's the ops batch of both G18 fixtures with a frozen copy; G20 also fails the ops batch's write (the
#      second write to the first mktemp name): no ops run, no fallback line, every collected line forked.
#   G21-G24 FAIL against origin/main before NWP-20270104-07 (no ops run, no `GRANT ops:` line).
#
# The function (and gwin_add, when present) is EXTRACTED by anchor, never copied; its nowhere-perms path is re-rooted
# under a scratch dir as test-grant-internet-default.sh does. `pm` and `cmd` are shell-function stubs: each call
# appends `S <verb> <pkg> <args>`, sleeps for its package's entry in a delay table, and appends `E ...` to one calls
# file (O_APPEND, so the file order is the event order). A `<verb> <pkg> <perm>` line in a fail file fails that call.
# Every case runs under bash and sh, plus dash and mksh where installed.
#
#   bash test-grant-window.sh            # the cases
#   bash test-grant-window.sh --mutate   # ... plus mutants that must each be CONVICTED under every shell
set -uo pipefail

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

MUTATE=no; SUT=""; REF=""; _want_ref=no; _ref_given=no
for a in "$@"; do
  if [ "$_want_ref" = yes ]; then REF="$a"; _want_ref=no; _ref_given=yes; continue; fi
  case "$a" in --mutate) MUTATE=yes ;; --ref) _want_ref=yes ;; *) SUT="$a" ;; esac
done
HERE=$(cd "$(dirname "$0")" && pwd)
SUT="${SUT:-$HERE/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
if [ -z "$REF" ] && [ "$_ref_given" = no ]; then
  REF="$W/ref-roamd.sh"
  git -C "$HERE" show origin/main:core/vendor-common/bin/nowhere_roamd.sh > "$REF" 2>/dev/null || REF=""
  [ -n "$REF" ] && [ -s "$REF" ] || REF=""
fi
[ -z "$REF" ] || [ -f "$REF" ] || { echo "no such reference: $REF" >&2; exit 2; }
# NWP-20261228-14: `--ref <an empty file>` runs with no reference, as CI's checkout does (only the frozen values hold).
[ -z "$REF" ] || [ -s "$REF" ] || REF=""
REFOLD=no
[ -z "$REF" ] || grep -qF 'old Network-off line(s) not honoured' "$REF" || REFOLD=yes

SHELLS="bash sh"
for s in dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done

UIDV=15
PFREL="data/user/$UIDV/com.nowhere.chooser/files/nowhere-perms"
INET=android.permission.INTERNET

# POSIX sh stubs. `_dl` reads the package's delay (default 0.02 s); `_fl` is true for a call the fail file names.
STUBS='
_dl() { while read -r _p _s; do [ "$_p" = "$1" ] && { echo "$_s"; return 0; }; done < "$D/delay"; echo 0.02; }
_fl() { command grep -qxF -- "$1 $2 $3" "$D/fail" 2>/dev/null; }
_ev() {
  echo "S $1 $2 $3" >> "$D/calls"
  sleep "$(_dl "$2")"
  echo "E $1 $2 $3" >> "$D/calls"
  ! _fl "$1" "$2" "${3%% *}"
}
pm() {
  case "$1 $2" in
    "list packages") command sed "s/^/package:/" "$D/pkgs"; return 0 ;;
    "grant --user")  _ev grant "$4" "$5" ;;
    "revoke --user") _ev revoke "$4" "$5" ;;
    "set-permission-flags --user") _ev flags "$4" "$5${6:+ $6}${7:+ $7}" ;;
    *) echo "pm $*" >> "$D/unexpected"; return 1 ;;
  esac
}
cmd() {
  case "$1 $2 $3" in
    "appops set --user") _ev appops "$5" "$6 $7" ;;
    *) echo "cmd $*" >> "$D/unexpected"; return 1 ;;
  esac
}
# NWP-20270103-03: every tool the function runs outside pm, cmd and app_process is a function that appends `F <tool>`
# to forks and then runs the tool through `command`: a process start on the device, where printf is /system/bin/printf.
# A function wins over the printf builtin of bash and dash, so forks counts the same under every shell. The stubs
# above call their own tools through `command`, so forks counts the function only.
_fk() { command printf "F %s\n" "$1" >> "$D/forks"; }
printf() { _fk printf; command printf "$@"; }
rm() { _fk rm; command rm "$@"; }
sort() { _fk sort; command sort "$@"; }
sed() { _fk sed; command sed "$@"; }
wc() { _fk wc; command wc "$@"; }
grep() { _fk grep; command grep "$@"; }
# mktemp keeps each name it gives, in order, in mkt. With wfail (`<n> <mode>`) the cat whose stdout is the n-th name
# fails: rc writes nothing and fails, part writes all but the last line and fails, short does the same and returns 0.
mktemp() {
  local _mf
  _fk mktemp; _mf=$(command mktemp "$@") || return 1
  command printf "%s\n" "$_mf" >> "$D/mkt"; command printf "%s\n" "$_mf"
}
# NWP-20270104-07: with a third field k (`<n> <mode> <k>`) only the k-th write to the n-th name fails: the ops batch is
# the second write to the first name, after the plain batch.
cat() {
  local _wn _wm _wk _wf _wi=0 _wc
  _fk cat
  if [ "$#" = 0 ] && [ -s "$D/wfail" ] && read -r _wn _wm _wk < "$D/wfail"; then
    while IFS= read -r _wf; do _wi=$((_wi + 1)); [ "$_wi" = "$_wn" ] && break; done < "$D/mkt"
    if [ "$_wi" = "$_wn" ] && [ /dev/stdout -ef "$_wf" ] && [ -n "$_wk" ]; then
      echo x >> "$D/wcount"; _wc=$(command wc -l < "$D/wcount"); [ "$((_wc + 0))" = "$_wk" ] || _wi=0
    fi
    if [ "$_wi" = "$_wn" ] && [ /dev/stdout -ef "$_wf" ]; then
      command printf "%s\n" "$_wn $_wm${_wk:+ $_wk}" >> "$D/wfailed"
      case "$_wm" in
        rc) return 1 ;;
        part) command sed "\$d"; return 1 ;;
        short) command sed "\$d"; return 0 ;;
      esac
    fi
  fi
  command cat "$@"
}
'

# prep_fn <roamd.sh> <out>: _ms, _tlog, gwin_add (when present) and grant_perms_for, re-rooted. 0 ok, 2 harness error.
prep_fn() {
  local sut="$1" out="$2" raw
  raw=$(mktemp -p "$W")
  sed -n '/^grant_perms_for() {$/,/^}$/p' "$sut" > "$raw"
  if [ ! -s "$raw" ] || [ "$(head -1 "$raw")" != 'grant_perms_for() {' ] || [ "$(tail -1 "$raw")" != '}' ]; then
    echo "EXTRACTION FAILED: grant_perms_for() { ... } not found in $sut" >&2; return 2
  fi
  { grep '^_ms() { ' "$sut"; grep '^_tlog() { ' "$sut"
    sed -n '/^gwin_add() {$/,/^}$/p' "$sut"
    sed 's#PF="/data/user/#PF="$TROOT/data/user/#' "$raw"; } > "$out"
  if [ "$(grep -c '^_ms() { ' "$out")" != 1 ] || [ "$(grep -c '^_tlog() { ' "$out")" != 1 ]; then
    echo "EXTRACTION FAILED: _ms or _tlog not found once in $sut" >&2; return 2
  fi
  if [ "$(grep -c 'PF="\$TROOT/data/user/' "$out")" != 1 ] || [ "$(grep -c '/data/user/' "$out")" != 1 ]; then
    echo "REWRITE FAILED: want exactly one PF=\"/data/user/ assignment in grant_perms_for of $sut" >&2; return 2
  fi
  bash -n "$out" || { echo "EXTRACTION FAILED: the extract does not parse ($sut)" >&2; return 2; }
  return 0
}

# newcase: a fresh case dir; prints it. Fixture files: perms (nowhere-perms; "-" = no file), pkgs (the -3 list),
# delay (<pkg> <secs>), fail (<verb> <pkg> <perm>).
newcase() {
  local d
  d=$(mktemp -d -p "$W") || return 2
  mkdir -p "$d/state" "$d/${PFREL%/*}"
  : > "$d/calls"; : > "$d/pkgs"; : > "$d/delay"; : > "$d/fail"; : > "$d/log"; : > "$d/forks"; : > "$d/mkt"
  echo "$d"
}

# run_fn <fn> <shell> <dir> <args...>: run grant_perms_for <args> once. Shell errors go to <dir>/err.
run_fn() {
  local fn="$1" sh="$2" d="$3" r
  shift 3
  r="$d/run.sh"
  { printf "D='%s'\nTROOT='%s'\nSTATE='%s'\nLOG='%s'\n" "$d" "$d" "$d/state" "$d/log"
    # NWP-20261227-14: the helper's jar is <dir>/jar (absent unless a case makes it); the stub reads $D.
    printf "export D\nPATH='%s':\$PATH\nNOWHERE_GRANT_JAR='%s'\nNOWHERE_GRANT_TIMEOUT='%s'\n" "$W/bin" "$d/jar" \
      "$(cat "$d/tmo" 2>/dev/null || echo 30)"
    # NWP-20270104-07: <dir>/opsmin sets NOWHERE_GRANT_OPS_MIN; with none it is unset (the default threshold).
    if [ -f "$d/opsmin" ]; then printf "NOWHERE_GRANT_OPS_MIN='%s'\n" "$(cat "$d/opsmin")"; else printf 'unset NOWHERE_GRANT_OPS_MIN\n'; fi
    printf '%s\n' "$STUBS"
    cat "$fn"
    printf 'grant_perms_for'; printf ' %s' "$@"; printf '\n'; } > "$r"
  "$sh" "$r" > "$d/out" 2> "$d/err"
}

# Helpers over a case dir.
slines() { sed -n 's/^S //p' "$1/calls" | sort; }                                   # the call multiset
gline() { sed -n 's/^\(\[roamd\] GRANT.*(user [0-9]*)\) .*$/\1/p' "$1/log"; }         # the GRANT line, no date
# NWP-20270102-03: the reference compares. A reference from before that slice has no `+ <n> old Network-off line(s) not
# honoured` and honours only the bare `deny:android.permission.INTERNET`, which the fixtures now write flagged. So the
# compares drop that count (the frozen GRANT lines still pin it), and such a reference reads the bare form.
glinecmp() { gline "$1" | sed 's/ + [0-9]* old Network-off line(s) not honoured (user / (user /'; }
ref_compat() { [ "$REFOLD" != yes ] || sed -i 's/ deny:user-set:/ deny:/; s/ deny:user-fixed:/ deny:/' "$1/$PFREL"; }
maxin() {  # maxin <dir> [<awk regex on the call>]: the most calls in flight at once
  awk -v re="${2:-.}" '{ c=$0; sub(/^[SE] /, "", c) } c ~ re && $1=="S" { n++; if (n>m) m=n } c ~ re && $1=="E" { n-- } END { print m+0 }' "$1/calls"
}
tcount() { local c; c=$(grep -c "\[roamd\] TIMING $2 [0-9-]*ms " "$1/log" 2>/dev/null); echo "${c:-0}"; }

# NWP-20261227-14: the helper stub. An executable on PATH, because roamd runs it through `timeout`.
mkdir -p "$W/bin"
# NWP-20261228-14: the stub tells its three runs apart: `declines` as its fourth argument is the declines run, the first
# grant-mode run of a case is the plain batch, a later one the INTERNET default's. Each kind has its own files: helper.in,
# helper.argv and hmode for the plain batch (as before), helper.internet.* and helper.declines.* for the others. A
# declines line `<pkg> <perm> <flags>` answers `no <i> SecurityException` when the fail file names `flags <pkg> <perm>`.
cat > "$W/bin/app_process" <<'STUB'
#!/bin/sh
if [ "${4:-}" = ops ]; then k=ops; x=.ops
elif [ "${4:-}" = declines ]; then k=declines; x=.declines
elif [ -e "$D/helper.grant.ran" ]; then k=internet; x=.internet
else k=grant; x=""; : > "$D/helper.grant.ran"; fi
# NWP-20270103-03: the stdin byte for byte first (helper.raw, helper.internet.raw, helper.declines.raw); G19 cmp's it.
cat > "$D/helper$x.raw"
echo "S helper $k $3" >> "$D/calls"
printf '%s|%s\n' "$CLASSPATH" "$*" >> "$D/helper$x.argv"
m=$(cat "$D/hmode$x" 2>/dev/null)
case "$m" in
  rc3) echo "ERR noservice"; echo "E helper $k $3" >> "$D/calls"; exit 3 ;;
  usage) echo "ERR usage"; echo "E helper $k $3" >> "$D/calls"; exit 2 ;;
  hang) exec sleep 5 ;;
esac
i=0; out=""
while IFS= read -r l; do
  i=$((i + 1)); echo "$l" >> "$D/helper$x.in"
  if [ "$k" = declines ]; then f="flags ${l% *}"
  elif [ "$k" = ops ]; then
    case "${l%% *}" in allow|fg) f="appops ${l#* }" ;; revoke) f="revoke ${l#* }" ;; *) f="" ;; esac
  else f="grant $l"; fi
  if grep -qxF -- "$f" "$D/fail" 2>/dev/null; then r="no $i SecurityException"; else r="ok $i"; fi
  [ "$m" = dup ] && r="ok 1"
  out="$out$r
"
done < "$D/helper$x.raw"
case "$m" in
  short) printf '%s' "$out" | sed '$d' ;;
  long) printf '%sok %s\n' "$out" "$((i + 1))" ;;
  *) printf '%s' "$out" ;;
esac
sleep 0.2
echo "E helper $k $3" >> "$D/calls"
exit 0
STUB
chmod +x "$W/bin/app_process"

PASS=0; FAILN=0
ok() { PASS=$((PASS + 1)); [ "$QUIET" = yes ] || echo "  ok    $1 [$SH]"; }
no() { FAILN=$((FAILN + 1)); echo "  FAIL  $1 [$SH]"; }
harness() { local d="$1"
  if [ -s "$d/err" ] || [ -s "$d/unexpected" ] 2>/dev/null; then
    echo "  HARNESS ERROR [$SH]: $(cat "$d/err" "$d/unexpected" 2>/dev/null | head -3)"; HARN=1
  fi
}

# The G1 fixture. Expected calls (frozen from origin/main's function at 63edcd368, the base of NWP-20261210-09).
g1_fixture() {
  local d="$1" i
  cat > "$d/$PFREL" <<EOF
com.a android.permission.CAMERA
com.a android.permission.READ_CONTACTS
com.b appop:android:system_alert_window
com.b deny:user-set:$INET
com.c flags:user-set:android.permission.POST_NOTIFICATIONS
com.c flags:user-set,user-fixed:android.permission.READ_CALENDAR
com.c flags:user-fixed:android.permission.ACCESS_FINE_LOCATION
com.d android.permission.ACCESS_FINE_LOCATION
com.d $INET
com.e android.permission.RECORD_AUDIO
EOF
  printf '%s\n' com.a com.b com.c com.d > "$d/pkgs"
  for i in 01 02 03 04 05 06 07 08 09 10; do echo "p$i" >> "$d/pkgs"; done
}
G1_WANT='appops com.a CAMERA foreground
appops com.b android:system_alert_window allow
appops com.d FINE_LOCATION foreground
appops com.e RECORD_AUDIO foreground
flags com.c android.permission.ACCESS_FINE_LOCATION user-fixed
flags com.c android.permission.POST_NOTIFICATIONS user-set
flags com.c android.permission.READ_CALENDAR user-set user-fixed
grant com.a android.permission.CAMERA
grant com.a android.permission.INTERNET
grant com.a android.permission.READ_CONTACTS
grant com.c android.permission.INTERNET
grant com.d android.permission.ACCESS_FINE_LOCATION
grant com.d android.permission.INTERNET
grant com.e android.permission.RECORD_AUDIO
grant p01 android.permission.INTERNET
grant p02 android.permission.INTERNET
grant p03 android.permission.INTERNET
grant p04 android.permission.INTERNET
grant p05 android.permission.INTERNET
grant p06 android.permission.INTERNET
grant p07 android.permission.INTERNET
grant p08 android.permission.INTERNET
grant p09 android.permission.INTERNET
grant p10 android.permission.INTERNET
revoke com.b android.permission.INTERNET
revoke com.c android.permission.ACCESS_FINE_LOCATION
revoke com.c android.permission.POST_NOTIFICATIONS
revoke com.c android.permission.READ_CALENDAR'
# NWP-20261227-14: the G8-G11 fixture, the G1 one plus a package whose two lines both fail, and the fail file: three
# failing plain lines with no foreground op and one with (com.e RECORD_AUDIO). Seven plain lines reach the batch.
g8_fixture() {
  local d="$1"
  g1_fixture "$d"
  printf '%s\n' "com.f android.permission.READ_SMS" "com.f $INET" >> "$d/$PFREL"
  echo com.f >> "$d/pkgs"
  printf '%s\n' "grant com.a android.permission.READ_CONTACTS" "grant com.e android.permission.RECORD_AUDIO" \
    "grant com.f android.permission.READ_SMS" "grant com.f $INET" > "$d/fail"
}
G8_FG='appops com.a CAMERA foreground
appops com.d FINE_LOCATION foreground'
fbline() { grep '^\[roamd\] GRANT helper fallback: ' "$1/log" | sed 's/) .*$/)/'; }   # the fallback line(s), no date
helperless() { slines "$1" | grep -v '^helper '; }                                   # the call multiset, no helper run
gset() { sed -n 's/^S grant //p' "$1/calls" | sort; }                                # the grant calls, `<pkg> <perm>`
leftover() { ls -A "$1/state" | grep -v -e '^\.granted\.' -e '^\.declined\.' | tr '\n' ' '; }  # batch files left
# NWP-20261228-14: vcalls <dir> <kind>...: the call multiset with the named helper runs' stdin expanded into the calls
# each line stands for: a grant or internet line `<pkg> <perm>` is `grant <pkg> <perm>`; a declines line `<pkg> <perm>
# <flags>` is `flags <pkg> <perm> <flags, comma as space>` then `revoke <pkg> <perm>`, as the forked subshell calls them.
# NWP-20270104-07: an ops line `allow|fg <pkg> <op>` is `appops <pkg> <op> allow|foreground`, `revoke <pkg> <perm>` itself.
vcalls() {
  local d="$1" k
  shift
  { helperless "$d"
    for k in "$@"; do
      case "$k" in
        grant) sed 's/^/grant /' "$d/helper.in" 2>/dev/null ;;
        internet) sed 's/^/grant /' "$d/helper.internet.in" 2>/dev/null ;;
        declines) awk '{ f = $3; gsub(/,/, " ", f); print "flags " $1 " " $2 " " f; print "revoke " $1 " " $2 }' "$d/helper.declines.in" 2>/dev/null ;;
        ops) awk '$1 == "allow" { print "appops " $2 " " $3 " allow" } $1 == "fg" { print "appops " $2 " " $3 " foreground" } $1 == "revoke" { print "revoke " $2 " " $3 }' "$d/helper.ops.in" 2>/dev/null ;;
      esac
    done; } | sort
}
kfb() { grep "^\[roamd\] GRANT helper fallback ($2): " "$1/log" | sed 's/) .*$/)/'; }  # kfb <dir> internet|declines
hruns() { local c; c=$(grep -c "^S helper $2 " "$1/calls" 2>/dev/null); echo "${c:-0}"; }  # hruns <dir> <kind>
# The reference's flags calls as declines batch lines, `<pkg> <perm> <flags, comma-joined>`, sorted.
refdecl() { sed -n 's/^S flags //p' "$1/calls" | awk '{ f = $3; for (i = 4; i <= NF; i++) f = f "," $i; print $1 " " $2 " " f }' | sort; }
# The reference's INTERNET default grants: its INTERNET grants minus the perms file's own INTERNET grant lines.
refdflt() { gset "$1" | grep " $INET\$" | grep -vxF -f <(grep " $INET\$" "$1/$PFREL"); }

# NWP-20261228-14: the G12-G15 fixture, the G1 one plus four declines lines the pass must not send (an SMS-role keep, a
# refused flags word, a refused INTERNET) or must (com.android.messaging's CAMERA), one failing default (p03) and one
# failing flags call (com.c POST_NOTIFICATIONS).
g12_fixture() {
  local d="$1"
  g1_fixture "$d"
  printf '%s\n' "com.android.messaging flags:user-set:android.permission.READ_SMS" \
    "com.android.messaging flags:user-fixed:android.permission.CAMERA" "com.x flags:bogus:android.permission.CAMERA" \
    "com.y flags:user-set:$INET" >> "$d/$PFREL"
  printf '%s\n' "grant p03 $INET" "flags com.c android.permission.POST_NOTIFICATIONS" > "$d/fail"
}

# The G8 fixture's GRANT line (frozen from origin/main's function, 1b9228e2e). G8, G9 and G11 check it with no
# reference too: CI's checkout has no origin/main, and H1 survived there when only the reference compare held it.
G8_GRANT="[roamd] GRANT -> 5 perms + 12 INTERNET default(s) + 3 declined kept (0 refused, 0 grant(s) withheld, declines on) + 0 left to the SMS role + 0 old Network-off line(s) not honoured (user $UIDV)"
# NWP-20261228-14: the G12-G16 fixture's values (frozen from origin/main's function, 6c8059175).
G12_GRANT="[roamd] GRANT -> 7 perms + 11 INTERNET default(s) + 3 declined kept (2 refused, 0 grant(s) withheld, declines on) + 1 left to the SMS role + 0 old Network-off line(s) not honoured (user $UIDV)"
G12_INET='com.a android.permission.INTERNET
com.c android.permission.INTERNET
p01 android.permission.INTERNET
p02 android.permission.INTERNET
p03 android.permission.INTERNET
p04 android.permission.INTERNET
p05 android.permission.INTERNET
p06 android.permission.INTERNET
p07 android.permission.INTERNET
p08 android.permission.INTERNET
p09 android.permission.INTERNET
p10 android.permission.INTERNET'
G12_REC='com.a
com.b
com.c
com.d
p01
p02
p04
p05
p06
p07
p08
p09
p10'
G14_DECL='com.android.messaging android.permission.CAMERA user-fixed
com.c android.permission.ACCESS_FINE_LOCATION user-fixed
com.c android.permission.POST_NOTIFICATIONS user-set
com.c android.permission.READ_CALENDAR user-set,user-fixed'
G1_GRANT="[roamd] GRANT -> 7 perms + 12 INTERNET default(s) + 3 declined kept (0 refused, 0 grant(s) withheld, declines on) + 0 left to the SMS role + 0 old Network-off line(s) not honoured (user $UIDV)"

# NWP-20270103-03: the G18-G19 fixture, g18_fixture <dir> <plain lines> <packages with no line>. Names use every
# character a package or permission name can hold (letters of both cases, digits, `_` and `.`). Plain line 3 has a
# foreground op (CAMERA), line 7 too (COARSE_LOCATION); 3 appop:, 1 flagged deny: and 2 flags: lines sit after line 5.
# The packages of the other lines are not in the -3 list, so the INTERNET default is the <packages> alone.
g18plain() { local i; for i in $(seq 1 "$1"); do
  case "$i" in 3) echo "c03.Ab_9.z android.permission.CAMERA" ;; 7) echo "c07.Ab_9.z android.permission.ACCESS_COARSE_LOCATION" ;;
    *) printf 'c%02d.Ab_9.z android.permission.Q_%d.xY9\n' "$i" "$i" ;; esac; done; }
g18pkgs() { local j; for j in $(seq 1 "$1"); do printf 'd%02d.Zz_0.k\n' "$j"; done; }
g18_fixture() {
  local d="$1"
  { g18plain 5
    printf '%s\n' "a1.x_Y appop:android:write_settings" "a2.x9 appop:android:system_alert_window" \
      "a3.X.y appop:android:get_usage_stats" "n1.N_0 deny:user-fixed:$INET" \
      "f1.Q_0 flags:user-set:android.permission.READ_CONTACTS" "f2.q.9 flags:user-set,user-fixed:android.permission.CAMERA"
    g18plain "$2" | tail -n +6; } > "$d/$PFREL"
  g18pkgs "$3" > "$d/pkgs"
}
# The frozen helper stdins of a G18 fixture, g18_want <dir> <plain lines> <packages>: want.plain, want.internet and
# want.declines, in order and byte for byte (frozen from origin/main's function, 90b59d378, for 10/6 and 40/24).
g18_want() {
  g18plain "$2" > "$1/want.plain"
  g18pkgs "$3" | sed "s/\$/ $INET/" > "$1/want.internet"
  printf '%s\n' "f1.Q_0 android.permission.READ_CONTACTS user-set" "f2.q.9 android.permission.CAMERA user-set,user-fixed" > "$1/want.declines"
  # NWP-20270104-07: the ops batch at NOWHERE_GRANT_OPS_MIN=1 (both fixtures: plain lines 3 and 7 carry the fg ops).
  printf '%s\n' "allow a1.x_Y android:write_settings" "allow a2.x9 android:system_alert_window" \
    "allow a3.X.y android:get_usage_stats" "revoke n1.N_0 $INET" "fg c03.Ab_9.z CAMERA" "fg c07.Ab_9.z COARSE_LOCATION" > "$1/want.ops"
}
fcount() { local c; c=$(grep -c '^F ' "$1/forks" 2>/dev/null); echo "${c:-0}"; }   # the tool starts of one run
# The F count of a G18 sign-in on this branch (bash, sh, dash and mksh alike): it does not grow with the lines.
G18_MAX=30
# NWP-20270103-03: the G1 fixture's plain batch, INTERNET default and record, frozen (from origin/main, 90b59d378).
G1_PLAIN='com.a android.permission.CAMERA
com.a android.permission.READ_CONTACTS
com.d android.permission.ACCESS_FINE_LOCATION
com.d android.permission.INTERNET
com.e android.permission.RECORD_AUDIO'
G1_INET='com.a android.permission.INTERNET
com.c android.permission.INTERNET
p01 android.permission.INTERNET
p02 android.permission.INTERNET
p03 android.permission.INTERNET
p04 android.permission.INTERNET
p05 android.permission.INTERNET
p06 android.permission.INTERNET
p07 android.permission.INTERNET
p08 android.permission.INTERNET
p09 android.permission.INTERNET
p10 android.permission.INTERNET'
G1_REC='com.a
com.b
com.c
com.d
p01
p02
p03
p04
p05
p06
p07
p08
p09
p10'

# NWP-20270104-07: the G21-G22 fixture, the G1 one plus a second appop: line (com.e write_settings). G21 also fails com.e's
# RECORD_AUDIO grant, so its foreground op must not reach the ops run.
g21_fixture() { g1_fixture "$1"; echo "com.e appop:android:write_settings" >> "$1/$PFREL"; }
# The G21 fixture's ops batch (frozen from this branch's function: the order is the contract, allow and revoke lines in
# file order, then the fg lines of the `ok` grant lines in batch order) and the G22 values (frozen from origin/main,
# 9267b393e: G1's calls plus the second allow, and one more perm).
G21_OPS="allow com.b android:system_alert_window
revoke com.b $INET
allow com.e android:write_settings
fg com.a CAMERA
fg com.d FINE_LOCATION"
G22_WANT=$(printf '%s\n%s\n' "$G1_WANT" "appops com.e android:write_settings allow" | sort)
G22_GRANT="[roamd] GRANT -> 8 perms + 12 INTERNET default(s) + 3 declined kept (0 refused, 0 grant(s) withheld, declines on) + 0 left to the SMS role + 0 old Network-off line(s) not honoured (user $UIDV)"
# g23_fixture <dir> <appop: lines> <deny: lines> <foreground lines>: one plain line with no op, then the lines.
g23_fixture() {
  local d="$1" i
  { echo "b01.x android.permission.READ_CONTACTS"
    for i in $(seq 1 "$2"); do printf 'a%02d.x appop:android:write_settings\n' "$i"; done
    for i in $(seq 1 "$3"); do printf 'n%02d.x deny:user-set:%s\n' "$i" "$INET"; done
    for i in $(seq 1 "$4"); do printf 'c%02d.x android.permission.CAMERA\n' "$i"; done; } > "$d/$PFREL"
  printf '%s\n' p01 p02 > "$d/pkgs"
}
opsline() { sed -n 's/^\(\[roamd\] GRANT ops: .*)\) .*$/\1/p' "$1/log"; }   # the ops decision line(s), no date

# suite <sut> <shell> [<only case ids, space separated>]: every case under one shell. Exit 1 on any FAIL, 2 harness.
suite() {
  local sut="$1" sh="$2" only=" ${3:-G1 G2 G3 G4 G5 G6 G7 G8 G9 G10 G11 G12 G13 G14 G15 G16 G17 G18 G19 G20 G21 G22 G23 G24} " fn rf d r e got i lastx firstf
  local inside s6 e6 he m want n1 n2 k f wn wm wk
  SH="$sh"; PASS=0; FAILN=0; HARN=0
  fn=$(mktemp -p "$W"); prep_fn "$sut" "$fn" || return 2
  rf=""
  if [ -n "$REF" ]; then rf=$(mktemp -p "$W"); prep_fn "$REF" "$rf" || return 2; fi

  case "$only" in *" G1 "*)
    d=$(newcase) || return 2; g1_fixture "$d"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    got=$(slines "$d")
    if [ "$got" = "$G1_WANT" ]; then ok "G1 the call multiset equals the expected set"; else no "G1 the call multiset differs from the expected set: $(diff <(echo "$G1_WANT") <(echo "$got") | tr '\n' ' ')"; fi
    if [ "$(gline "$d")" = "$G1_GRANT" ]; then ok "G1 the GRANT line is the expected one"; else no "G1 the GRANT line is '$(gline "$d")'"; fi
    if [ -n "$rf" ]; then
      r=$(newcase) || return 2; g1_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$got" = "$(slines "$r")" ]; then ok "G1 the call multiset equals the reference's"; else no "G1 the call multiset differs from the reference's"; fi
      if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G1 the GRANT line equals the reference's"; else no "G1 the GRANT line differs from the reference's: '$(gline "$r")'"; fi
      if [ "$(sort -u "$d/state/.granted.$UIDV")" = "$(sort -u "$r/state/.granted.$UIDV")" ]; then ok "G1 .granted.<uid> equals the reference's"; else no "G1 .granted.<uid> differs from the reference's"; fi
    else
      [ "$QUIET" = yes ] || echo "  note  G1 no reference roamd (no origin/main, no --ref): compared with the committed set only [$sh]"
    fi
  ;; esac

  case "$only" in *" G2 "*)
    d=$(newcase) || return 2
    # NWP-20261122-21: 0.5 s calls (were 0.1 s), so 22 calls overlap enough that a cap above 16 shows above 16.
    for i in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20 21 22; do echo "q$i android.permission.READ_CONTACTS" >> "$d/$PFREL"; echo "q$i 0.5" >> "$d/delay"; done
    for i in 01 02 03 04 05 06 07 08 09 10; do echo "p$i" >> "$d/pkgs"; echo "p$i 0.5" >> "$d/delay"; done
    run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    e=$(maxin "$d")
    if [ "$e" -le 16 ] && [ "$e" -ge 10 ]; then ok "G2 between 10 and 16 calls in flight ($e)"; else no "G2 $e calls in flight at once, want 10 to 16 (the window is 16)"; fi
    e=$(maxin "$d" '^grant p[0-9]+ ')
    if [ "$e" -gt 1 ]; then ok "G2 the INTERNET default runs more than 1 call at once ($e)"; else no "G2 the INTERNET default ran $e call at a time"; fi
    got=$(grep -c '^S grant p' "$d/calls"); [ "$got" = 10 ] || no "G2 $got default grants, want 10"
  ;; esac

  case "$only" in *" G3 "*)
    d=$(newcase) || return 2
    for i in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34; do
      echo "q$i android.permission.READ_CONTACTS" >> "$d/$PFREL"
      if [ "$i" = 16 ]; then echo "q$i 2" >> "$d/delay"; else echo "q$i 0.1" >> "$d/delay"; fi
    done
    run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    s6=$(grep -n '^S grant q16 ' "$d/calls" | cut -d: -f1); e6=$(grep -n '^E grant q16 ' "$d/calls" | cut -d: -f1)
    # NWP-20261225-09: count only the calls queued AFTER q16 (q17-q34). A batch barrier cannot start one of them before
    # q16 ends, so it gives 0 on any host; q01-q15 started before q16 and, on a loaded runner, could write their S line
    # after q16's, which let the barrier mutant reach 10 under dash once (affected CI, 2026-12-04).
    inside=$(awk -v a="${s6:-0}" -v b="${e6:-0}" 'NR>a && NR<b && $1=="S" && substr($3,2)+0>16 { s[$2" "$3]=1 } NR>a && NR<b && $1=="E" && s[$2" "$3] { n++ } END { print n+0 }' "$d/calls")
    if [ -n "$s6" ] && [ -n "$e6" ] && [ "$inside" -ge 10 ]; then ok "G3 $inside other calls start and end inside the slow sixteenth call"
    else no "G3 $inside other calls start and end inside the slow sixteenth call, want at least 10 (a batch barrier)"; fi
  ;; esac

  case "$only" in *" G4 "*)
    d=$(newcase) || return 2; g1_fixture "$d"
    printf '%s\n' "grant p03 $INET" "grant com.a android.permission.READ_CONTACTS" > "$d/fail"
    run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    case "$(gline "$d")" in *"-> 6 perms + 11 INTERNET default(s) + "*) ok "G4 the failing calls are not counted (6 perms, 11 defaults)" ;;
      *) no "G4 the GRANT line counts a failing call: '$(gline "$d")'" ;; esac
    if grep -qxF p03 "$d/state/.granted.$UIDV" 2>/dev/null; then no "G4 the failing default's package is in .granted.<uid>"; else ok "G4 the failing default's package is not in .granted.<uid>"; fi
    if [ -n "$rf" ]; then
      r=$(newcase) || return 2; g1_fixture "$r"; ref_compat "$r"; cp "$d/fail" "$r/fail"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G4 the GRANT line equals the reference's"; else no "G4 the GRANT line differs from the reference's: '$(gline "$r")'"; fi
    fi
  ;; esac

  case "$only" in *" G5 "*)
    d=$(newcase) || return 2; : > "$d/$PFREL"
    for i in 01 02 03 04 05 06 07 08 09; do echo "p$i" >> "$d/pkgs"; echo "p$i 0.4" >> "$d/delay"; done
    run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    got=$(sort "$d/state/.granted.$UIDV" 2>/dev/null | tr '\n' ' ')
    if [ "$got" = "p01 p02 p03 p04 p05 p06 p07 p08 p09 " ]; then ok "G5 every slow default's package is in .granted.<uid>"
    else no "G5 .granted.<uid> is '$got', want p01..p09"; fi
  ;; esac

  case "$only" in *" G6 "*)
    d=$(newcase) || return 2
    for i in 01 02 03 04 05 06 07; do echo "q$i android.permission.CAMERA" >> "$d/$PFREL"; echo "q$i 0.3" >> "$d/delay"; done
    printf '%s\n' "q01 appop:android:write_settings" "q02 deny:user-fixed:$INET" \
      "f01 flags:user-set:android.permission.READ_CONTACTS" "f02 flags:user-fixed:android.permission.CAMERA" >> "$d/$PFREL"
    for i in 01 02 03 04 05 06 07 08; do echo "p$i" >> "$d/pkgs"; echo "p$i 0.4" >> "$d/delay"; done
    run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    lastx=$(grep -n -E "^E (grant |appops |revoke [^ ]+ $INET$)" "$d/calls" | tail -1 | cut -d: -f1)
    firstf=$(grep -n '^S flags ' "$d/calls" | head -1 | cut -d: -f1)
    if [ -n "$lastx" ] && [ -n "$firstf" ] && [ "$firstf" -gt "$lastx" ]; then ok "G6 the first flags call starts after every grant, deny revoke, appops and default ended"
    else no "G6 a flags call started (line ${firstf:-none}) before every grant ended (line ${lastx:-none})"; fi
  ;; esac

  case "$only" in *" G7 "*)
    d=$(newcase) || return 2; g1_fixture "$d"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    got=""; for i in grant-lines grant-list3 grant-internet grant-declines; do got="$got $i=$(tcount "$d" "$i")"; done
    if [ "$got" = " grant-lines=1 grant-list3=1 grant-internet=1 grant-declines=1" ]; then ok "G7 the sign-in call logs each phase once"; else no "G7 the sign-in call logs$got"; fi
    d=$(newcase) || return 2; rm -f "$d/$PFREL"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    got=""; for i in grant-lines grant-list3 grant-internet grant-declines; do got="$got $i=$(tcount "$d" "$i")"; done
    if [ "$got" = " grant-lines=1 grant-list3=1 grant-internet=1 grant-declines=1" ]; then ok "G7 a sign-in with no nowhere-perms logs each phase once"; else no "G7 a sign-in with no nowhere-perms logs$got"; fi
    d=$(newcase) || return 2; g1_fixture "$d"; run_fn "$fn" "$sh" "$d" "$UIDV" com.a 1; harness "$d"
    e=$(grep -c '\[roamd\] TIMING grant-' "$d/log"); e=${e:-0}
    if [ "$e" = 0 ]; then ok "G7 a PKGFILTER call logs no phase timing"; else no "G7 a PKGFILTER call logged $e phase timing line(s)"; fi
    if grep -q '^S grant com.a ' "$d/calls"; then :; else no "G7 the PKGFILTER call granted nothing (harness)"; fi
  ;; esac

  case "$only" in *" G8 "*)
    d=$(newcase) || return 2; g8_fixture "$d"; : > "$d/jar"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    got=$(hruns "$d" grant)
    if [ "$got" = 1 ] && [ "$(cat "$d/helper.argv" 2>/dev/null)" = "$d/jar|/system/bin np.GrantPerms $UIDV" ]; then
      ok "G8 one helper run, CLASSPATH the jar, arguments /system/bin np.GrantPerms <uid>"
    else no "G8 $got helper run(s), argv '$(tr '\n' ' ' < "$d/helper.argv" 2>/dev/null)'"; fi
    got=$(gset "$d" | grep -cxF -f "$d/helper.in" 2>/dev/null); got=${got:-0}
    if [ -s "$d/helper.in" ] && [ "$got" = 0 ]; then ok "G8 no pm grant for a line the helper took"
    else no "G8 $got pm grant call(s) for a line the helper took (or the helper took none)"; fi
    if [ -z "$(fbline "$d")" ]; then ok "G8 no fallback line"; else no "G8 a fallback line: '$(fbline "$d")'"; fi
    got=$(grep '^S appops .* foreground$' "$d/calls" | sed 's/^S //' | sort)
    if [ "$got" = "$G8_FG" ]; then ok "G8 a foreground op for each ok line and none for a no line"
    else no "G8 the foreground ops are '$(echo "$got" | tr '\n' ',')'"; fi
    he=$(grep -n '^E helper grant ' "$d/calls" | cut -d: -f1); e=$(grep -n '^S appops .* foreground$' "$d/calls" | head -1 | cut -d: -f1)
    if [ -n "$he" ] && [ -n "$e" ] && [ "$e" -gt "$he" ]; then ok "G8 every foreground op starts after the helper ended"
    else no "G8 a foreground op (line ${e:-none}) started before the helper ended (line ${he:-none})"; fi
    got=$(tcount "$d" grant-helper)
    if [ "$got" = 1 ]; then ok "G8 one TIMING grant-helper line"; else no "G8 $got TIMING grant-helper lines"; fi
    if [ "$(gline "$d")" = "$G8_GRANT" ]; then ok "G8 the GRANT line equals the frozen one"
    else no "G8 the GRANT line is '$(gline "$d")', want '$G8_GRANT'"; fi
    if [ -n "$rf" ]; then
      r=$(newcase) || return 2; g8_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
      # NWP-20261228-14: the INTERNET defaults are in the second helper run's stdin, the declines in the third's.
      if [ "$( { gset "$d"; cat "$d/helper.in" "$d/helper.internet.in" 2>/dev/null; } | sort)" = "$(gset "$r")" ]; then
        ok "G8 the helper's stdin plus the forked grants equal the reference's grants"
      else no "G8 the helper's stdin plus the forked grants differ from the reference's grants"; fi
      if [ "$(vcalls "$d" grant internet declines | grep -v -e '^grant ' -e ' foreground$')" = "$(slines "$r" | grep -v -e '^grant ' -e ' foreground$')" ]; then
        ok "G8 the appop, deny and flags calls equal the reference's"
      else no "G8 the appop, deny and flags calls differ from the reference's"; fi
      if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G8 the GRANT line equals the reference's"
      else no "G8 the GRANT line is '$(gline "$d")', the reference's '$(gline "$r")'"; fi
      if [ "$(sort -u "$d/state/.granted.$UIDV")" = "$(sort -u "$r/state/.granted.$UIDV")" ]; then ok "G8 .granted.<uid> equals the reference's"
      else no "G8 .granted.<uid> differs from the reference's"; fi
    fi
    got=$(leftover "$d")
    if [ -z "$got" ]; then ok "G8 no batch file is left in \$STATE"; else no "G8 left in \$STATE: $got"; fi
  ;; esac

  case "$only" in *" G9 "*)
    for m in rc3 hang short long dup; do
      d=$(newcase) || return 2; g8_fixture "$d"; : > "$d/jar"; echo "$m" > "$d/hmode"
      case "$m" in rc3) want=rc3 ;; hang) want=rc124; echo 1 > "$d/tmo" ;; *) want=short ;; esac
      run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
      got=$(fbline "$d")
      if [ "$got" = "[roamd] GRANT helper fallback: $want (lines=7)" ]; then ok "G9 $m: one fallback line, $want"
      else no "G9 $m: the fallback line(s) are '$(echo "$got" | tr '\n' '|')', want $want (lines=7)"; fi
      if [ "$(gline "$d")" = "$G8_GRANT" ]; then ok "G9 $m: the GRANT line equals the frozen one"
      else no "G9 $m: the GRANT line is '$(gline "$d")', want '$G8_GRANT'"; fi
      if [ -n "$rf" ]; then
        r=$(newcase) || return 2; g8_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
        # NWP-20261228-14: the INTERNET and declines helpers answer (no mode file for them), so their stdin stands in.
        if [ "$(vcalls "$d" internet declines)" = "$(slines "$r")" ]; then ok "G9 $m: the calls equal the reference's"
        else no "G9 $m: the calls differ from the reference's: $(diff <(slines "$r") <(vcalls "$d" internet declines) | tr '\n' ' ')"; fi
        if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G9 $m: the GRANT line equals the reference's"
        else no "G9 $m: the GRANT line is '$(gline "$d")', the reference's '$(gline "$r")'"; fi
        if [ "$(sort -u "$d/state/.granted.$UIDV")" = "$(sort -u "$r/state/.granted.$UIDV")" ]; then ok "G9 $m: .granted.<uid> equals the reference's"
        else no "G9 $m: .granted.<uid> differs from the reference's"; fi
      fi
      got=$(leftover "$d")
      if [ -z "$got" ]; then ok "G9 $m: no batch file is left in \$STATE"; else no "G9 $m: left in \$STATE: $got"; fi
    done
  ;; esac

  case "$only" in *" G10 "*)
    d=$(newcase) || return 2; g8_fixture "$d"; : > "$d/jar"; run_fn "$fn" "$sh" "$d" "$UIDV" com.a 1; harness "$d"
    got=$(grep -c '^S helper ' "$d/calls"); got=${got:-0}
    if [ "$got" = 0 ] && [ -z "$(fbline "$d")" ]; then ok "G10 a PKGFILTER call runs no helper and logs no fallback"
    else no "G10 a PKGFILTER call ran the helper $got time(s), fallback '$(fbline "$d")'"; fi
    if [ -n "$rf" ]; then
      r=$(newcase) || return 2; g8_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV" com.a 1
      if [ "$(helperless "$d")" = "$(slines "$r")" ]; then ok "G10 the PKGFILTER call's calls equal the reference's"
      else no "G10 the PKGFILTER call's calls differ from the reference's"; fi
    fi
  ;; esac

  case "$only" in *" G11 "*)
    d=$(newcase) || return 2; g8_fixture "$d"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    got=$(fbline "$d"); e=$(grep -c '^S helper ' "$d/calls"); e=${e:-0}
    if [ "$got" = "[roamd] GRANT helper fallback: nohelper (lines=7)" ] && [ "$e" = 0 ]; then ok "G11 no jar: one nohelper line and no helper run"
    else no "G11 no jar: $e helper run(s), the fallback line(s) are '$(echo "$got" | tr '\n' '|')'"; fi
    # NWP-20261228-14: Diaspore's sign-in (no jar) logs one nohelper line for each of the two new batches too.
    got="$(kfb "$d" internet)|$(kfb "$d" declines)"
    if [ "$got" = "[roamd] GRANT helper fallback (internet): nohelper (lines=12)|[roamd] GRANT helper fallback (declines): nohelper (lines=3)" ]; then
      ok "G11 no jar: one nohelper line for the INTERNET default and one for the declines"
    else no "G11 no jar: the INTERNET and declines fallback lines are '$got'"; fi
    if [ "$(gline "$d")" = "$G8_GRANT" ]; then ok "G11 the GRANT line equals the frozen one"
    else no "G11 the GRANT line is '$(gline "$d")', want '$G8_GRANT'"; fi
    if [ -n "$rf" ]; then
      r=$(newcase) || return 2; g8_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$(slines "$d")" = "$(slines "$r")" ]; then ok "G11 the calls equal the reference's"; else no "G11 the calls differ from the reference's"; fi
      if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G11 the GRANT line equals the reference's"; else no "G11 the GRANT line differs from the reference's"; fi
      if [ "$(sort -u "$d/state/.granted.$UIDV")" = "$(sort -u "$r/state/.granted.$UIDV")" ]; then ok "G11 .granted.<uid> equals the reference's"
      else no "G11 .granted.<uid> differs from the reference's"; fi
    fi
    got=$(leftover "$d")
    if [ -z "$got" ]; then ok "G11 no batch file is left in \$STATE"; else no "G11 left in \$STATE: $got"; fi
  ;; esac

  # NWP-20261228-14: the INTERNET default and the declines pass in the helper. The jar is present in G12-G16.
  case "$only" in *" G12 "*)
    d=$(newcase) || return 2; g12_fixture "$d"; : > "$d/jar"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    got=$(hruns "$d" internet)
    if [ "$got" = 1 ] && [ "$(cat "$d/helper.internet.argv" 2>/dev/null)" = "$d/jar|/system/bin np.GrantPerms $UIDV" ]; then
      ok "G12 one INTERNET helper run, CLASSPATH the jar, arguments /system/bin np.GrantPerms <uid>"
    else no "G12 $got INTERNET helper run(s), argv '$(tr '\n' ' ' 2>/dev/null < "$d/helper.internet.argv")'"; fi
    got=$(grep -c "^S grant [^ ]* $INET\$" "$d/calls"); got=${got:-0}
    if [ "$got" = 0 ]; then ok "G12 no pm grant of INTERNET is forked"; else no "G12 $got pm grant(s) of INTERNET forked"; fi
    got=$(sort "$d/helper.internet.in" 2>/dev/null)
    if [ "$got" = "$G12_INET" ]; then ok "G12 the INTERNET helper's stdin is the frozen default set"
    else no "G12 the INTERNET helper's stdin is '$(echo "$got" | tr '\n' ',')'"; fi
    if [ "$(gline "$d")" = "$G12_GRANT" ]; then ok "G12 the GRANT line equals the frozen one (the failing default not counted)"
    else no "G12 the GRANT line is '$(gline "$d")', want '$G12_GRANT'"; fi
    got=$(sort -u "$d/state/.granted.$UIDV" 2>/dev/null)
    if [ "$got" = "$G12_REC" ]; then ok "G12 .granted.<uid> equals the frozen record"
    else no "G12 .granted.<uid> is '$(echo "$got" | tr '\n' ' ')'"; fi
    if [ -z "$(kfb "$d" internet)$(kfb "$d" declines)$(fbline "$d")" ]; then ok "G12 no fallback line"; else no "G12 a fallback line"; fi
    got=$(tcount "$d" grant-helper-internet)
    if [ "$got" = 1 ]; then ok "G12 one TIMING grant-helper-internet line"; else no "G12 $got TIMING grant-helper-internet lines"; fi
    if [ -n "$rf" ]; then
      r=$(newcase) || return 2; g12_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$got" = 1 ] && [ "$(sort "$d/helper.internet.in")" = "$(refdflt "$r" | sort)" ]; then
        ok "G12 the INTERNET helper's stdin equals the reference's default grants"
      else no "G12 the INTERNET helper's stdin differs from the reference's default grants"; fi
      if [ "$(vcalls "$d" grant internet declines)" = "$(slines "$r")" ]; then ok "G12 the calls, helper lines included, equal the reference's"
      else no "G12 the calls differ from the reference's: $(diff <(slines "$r") <(vcalls "$d" grant internet declines) | tr '\n' ' ')"; fi
      if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G12 the GRANT line equals the reference's"
      else no "G12 the GRANT line is '$(gline "$d")', the reference's '$(gline "$r")'"; fi
      if [ "$(sort -u "$d/state/.granted.$UIDV")" = "$(sort -u "$r/state/.granted.$UIDV")" ]; then ok "G12 .granted.<uid> equals the reference's"
      else no "G12 .granted.<uid> differs from the reference's"; fi
    fi
    got=$(leftover "$d")
    if [ -z "$got" ]; then ok "G12 no batch file is left in \$STATE"; else no "G12 left in \$STATE: $got"; fi
  ;; esac

  case "$only" in *" G13 "*)
    for m in rc3 short; do
      d=$(newcase) || return 2; g12_fixture "$d"; : > "$d/jar"; echo "$m" > "$d/hmode.internet"
      run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
      got="$(kfb "$d" internet)|$(kfb "$d" declines)|$(fbline "$d")"
      if [ "$got" = "[roamd] GRANT helper fallback (internet): $m (lines=12)||" ]; then ok "G13 $m: one INTERNET fallback line, $m"
      else no "G13 $m: the fallback lines are '$got'"; fi
      got=$(sed -n 's/^S //p' "$d/calls" | grep -c "^grant [^ ]* $INET\$"); got=${got:-0}
      if [ "$got" = 12 ]; then ok "G13 $m: every batched default is forked"; else no "G13 $m: $got INTERNET grants forked, want 12"; fi
      if [ "$(gline "$d")" = "$G12_GRANT" ]; then ok "G13 $m: the GRANT line equals the frozen one"
      else no "G13 $m: the GRANT line is '$(gline "$d")', want '$G12_GRANT'"; fi
      if [ "$(sort -u "$d/state/.granted.$UIDV" 2>/dev/null)" = "$G12_REC" ]; then ok "G13 $m: .granted.<uid> equals the frozen record"
      else no "G13 $m: .granted.<uid> differs from the frozen record"; fi
      if [ -n "$rf" ]; then
        r=$(newcase) || return 2; g12_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
        if [ "$(vcalls "$d" grant declines)" = "$(slines "$r")" ]; then ok "G13 $m: the calls equal the reference's"
        else no "G13 $m: the calls differ from the reference's: $(diff <(slines "$r") <(vcalls "$d" grant declines) | tr '\n' ' ')"; fi
        if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G13 $m: the GRANT line equals the reference's"
        else no "G13 $m: the GRANT line differs from the reference's"; fi
        if [ "$(sort -u "$d/state/.granted.$UIDV")" = "$(sort -u "$r/state/.granted.$UIDV")" ]; then ok "G13 $m: .granted.<uid> equals the reference's"
        else no "G13 $m: .granted.<uid> differs from the reference's"; fi
      fi
      got=$(leftover "$d")
      if [ -z "$got" ]; then ok "G13 $m: no batch file is left in \$STATE"; else no "G13 $m: left in \$STATE: $got"; fi
    done
  ;; esac

  case "$only" in *" G14 "*)
    d=$(newcase) || return 2; g12_fixture "$d"; : > "$d/jar"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    got=$(hruns "$d" declines)
    if [ "$got" = 1 ] && [ "$(cat "$d/helper.declines.argv" 2>/dev/null)" = "$d/jar|/system/bin np.GrantPerms $UIDV declines" ]; then
      ok "G14 one declines helper run, CLASSPATH the jar, arguments /system/bin np.GrantPerms <uid> declines"
    else no "G14 $got declines helper run(s), argv '$(tr '\n' ' ' 2>/dev/null < "$d/helper.declines.argv")'"; fi
    got=$(sed -n 's/^S //p' "$d/calls" | grep -e '^flags ' -e '^revoke ' | grep -vxF "revoke com.b $INET" | wc -l)
    if [ "$got" = 0 ]; then ok "G14 no set-permission-flags or declines revoke is forked"; else no "G14 $got flags or revoke call(s) forked"; fi
    got=$(sort "$d/helper.declines.in" 2>/dev/null)
    if [ "$got" = "$G14_DECL" ]; then ok "G14 the declines helper's stdin is the frozen set"
    else no "G14 the declines helper's stdin is '$(echo "$got" | tr '\n' ',')'"; fi
    got=$(grep -c -e '^com\.android\.messaging android\.permission\.READ_SMS ' -e '^com\.x ' -e '^com\.y ' "$d/helper.declines.in" 2>/dev/null); got=${got:-0}
    if [ "$got" = 0 ]; then ok "G14 the SMS-role keep and the refused lines never reach the helper"
    else no "G14 $got SMS-role or refused line(s) reached the helper"; fi
    if [ "$(gline "$d")" = "$G12_GRANT" ]; then ok "G14 the GRANT line equals the frozen one (the failing flags call not counted)"
    else no "G14 the GRANT line is '$(gline "$d")', want '$G12_GRANT'"; fi
    got=$(tcount "$d" grant-helper-declines)
    if [ "$got" = 1 ]; then ok "G14 one TIMING grant-helper-declines line"; else no "G14 $got TIMING grant-helper-declines lines"; fi
    lastx=$(grep -n -E "^E (grant |appops |revoke |helper grant |helper internet )" "$d/calls" | tail -1 | cut -d: -f1)
    firstf=$(grep -n '^S helper declines ' "$d/calls" | head -1 | cut -d: -f1)
    if [ -n "$lastx" ] && [ -n "$firstf" ] && [ "$firstf" -gt "$lastx" ]; then ok "G14 the declines helper starts after every grant, default and helper ended"
    else no "G14 the declines helper started (line ${firstf:-none}) before every grant ended (line ${lastx:-none})"; fi
    if [ -n "$rf" ]; then
      r=$(newcase) || return 2; g12_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$(sort "$d/helper.declines.in" 2>/dev/null)" = "$(refdecl "$r")" ]; then ok "G14 the declines helper's stdin equals the reference's flags calls"
      else no "G14 the declines helper's stdin differs from the reference's flags calls: '$(refdecl "$r" | tr '\n' ',')'"; fi
      if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G14 the GRANT line equals the reference's"
      else no "G14 the GRANT line is '$(gline "$d")', the reference's '$(gline "$r")'"; fi
    fi
    got=$(leftover "$d")
    if [ -z "$got" ]; then ok "G14 no batch file is left in \$STATE"; else no "G14 left in \$STATE: $got"; fi
    # The barrier with slow forks in the window: the INTERNET helper fails, so its 0.4 s defaults fork.
    d=$(newcase) || return 2; g12_fixture "$d"; : > "$d/jar"; echo rc3 > "$d/hmode.internet"
    for i in 01 02 03 04 05 06 07 08 09 10; do echo "p$i 0.4" >> "$d/delay"; done; echo "com.b 0.4" >> "$d/delay"
    run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    lastx=$(grep -n -E "^E (grant |appops |revoke |helper grant |helper internet )" "$d/calls" | tail -1 | cut -d: -f1)
    firstf=$(grep -n '^S helper declines ' "$d/calls" | head -1 | cut -d: -f1)
    if [ -n "$lastx" ] && [ -n "$firstf" ] && [ "$firstf" -gt "$lastx" ]; then ok "G14 with slow forked defaults the declines helper starts after the last ended"
    else no "G14 with slow forked defaults the declines helper started (line ${firstf:-none}) before the last ended (line ${lastx:-none})"; fi
  ;; esac

  case "$only" in *" G15 "*)
    for m in rc3 short; do
      d=$(newcase) || return 2; g12_fixture "$d"; : > "$d/jar"; echo "$m" > "$d/hmode.declines"
      run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
      got="$(kfb "$d" internet)|$(kfb "$d" declines)|$(fbline "$d")"
      if [ "$got" = "|[roamd] GRANT helper fallback (declines): $m (lines=4)|" ]; then ok "G15 $m: one declines fallback line, $m"
      else no "G15 $m: the fallback lines are '$got'"; fi
      got=$(sed -n 's/^S flags //p' "$d/calls" | awk '{ f = $3; for (i = 4; i <= NF; i++) f = f "," $i; print $1 " " $2 " " f }' | sort)
      if [ "$got" = "$G14_DECL" ]; then ok "G15 $m: every batched line is forked as set-permission-flags"
      else no "G15 $m: the forked flags calls are '$(echo "$got" | tr '\n' ',')'"; fi
      if [ "$(gline "$d")" = "$G12_GRANT" ]; then ok "G15 $m: the GRANT line equals the frozen one"
      else no "G15 $m: the GRANT line is '$(gline "$d")', want '$G12_GRANT'"; fi
      if [ "$(sort -u "$d/state/.granted.$UIDV" 2>/dev/null)" = "$G12_REC" ]; then ok "G15 $m: .granted.<uid> equals the frozen record"
      else no "G15 $m: .granted.<uid> differs from the frozen record"; fi
      if [ -n "$rf" ]; then
        r=$(newcase) || return 2; g12_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
        if [ "$(vcalls "$d" grant internet)" = "$(slines "$r")" ]; then ok "G15 $m: the calls equal the reference's"
        else no "G15 $m: the calls differ from the reference's: $(diff <(slines "$r") <(vcalls "$d" grant internet) | tr '\n' ' ')"; fi
        if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G15 $m: the GRANT line equals the reference's"
        else no "G15 $m: the GRANT line differs from the reference's"; fi
      fi
      got=$(leftover "$d")
      if [ -z "$got" ]; then ok "G15 $m: no batch file is left in \$STATE"; else no "G15 $m: left in \$STATE: $got"; fi
    done
  ;; esac

  case "$only" in *" G16 "*)
    # com.c has no INTERNET line (a default) and three flags lines; DECLINES=1 runs its declines pass.
    d=$(newcase) || return 2; g12_fixture "$d"; : > "$d/jar"; run_fn "$fn" "$sh" "$d" "$UIDV" com.c 1; harness "$d"
    got="$(hruns "$d" grant) $(hruns "$d" internet) $(hruns "$d" declines)|$(kfb "$d" internet)$(kfb "$d" declines)"
    if [ "$got" = "0 0 0|" ]; then ok "G16 a PKGFILTER call runs app_process for neither the INTERNET default nor the declines"
    else no "G16 a PKGFILTER call: helper runs (grant internet declines) and fallback lines '$got'"; fi
    got=$(sed -n 's/^S //p' "$d/calls" | grep -c -e "^grant com.c $INET\$" -e '^flags com.c '); got=${got:-0}
    if [ "$got" = 4 ]; then ok "G16 the PKGFILTER call forks its default and its three flags calls"
    else no "G16 the PKGFILTER call forked $got default and flags call(s), want 4"; fi
    if [ -n "$rf" ]; then
      r=$(newcase) || return 2; g12_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV" com.c 1
      if [ "$(helperless "$d")" = "$(slines "$r")" ]; then ok "G16 the PKGFILTER call's calls equal the reference's"
      else no "G16 the PKGFILTER call's calls differ from the reference's"; fi
      if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G16 the PKGFILTER call's GRANT line equals the reference's"
      else no "G16 the PKGFILTER call's GRANT line differs from the reference's"; fi
    fi
  ;; esac

  # NWP-20261228-14 (merge-time check, moderator 2026-12-10): a sign-in with no jar and more declines than the window
  # replays them from the batch through gwin_add, so no more than 16 flags and revoke calls are in flight at once.
  case "$only" in *" G17 "*)
    d=$(newcase) || return 2; g1_fixture "$d"
    for i in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20 21 22; do
      echo "d$i flags:user-set:android.permission.CAMERA" >> "$d/$PFREL"; echo "d$i 0.5" >> "$d/delay"
    done
    run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    got=$(kfb "$d" declines)
    if [ "$got" = "[roamd] GRANT helper fallback (declines): nohelper (lines=25)" ]; then ok "G17 no jar: one declines nohelper line for 25 lines"
    else no "G17 no jar: the declines fallback line is '$got'"; fi
    e=$(maxin "$d" '^(flags|revoke) d[0-9]+ ')
    if [ "$e" -le 16 ] && [ "$e" -ge 10 ]; then ok "G17 the declines replay keeps 10 to 16 calls in flight ($e)"
    else no "G17 the declines replay had $e calls in flight at once, want 10 to 16 (the window is 16)"; fi
    got=$(grep -c '^S flags d' "$d/calls"); [ "$got" = 22 ] || no "G17 $got declines flags calls, want 22"
  ;; esac

  # NWP-20270103-03: the three batch files are written once each, with no process per line.
  case "$only" in *" G18 "*)
    d=$(newcase) || return 2; g18_fixture "$d" 10 6; : > "$d/jar"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    n1=$(fcount "$d")
    r=$(newcase) || return 2; g18_fixture "$r" 40 24; : > "$r/jar"; run_fn "$fn" "$sh" "$r" "$UIDV"; harness "$r"
    n2=$(fcount "$r")
    if [ "$n1" = "$n2" ] && [ "$n1" -le "$G18_MAX" ]; then ok "G18 the tool starts do not grow with the lines ($n1 for 10 lines and 6 defaults, $n2 for 40 and 24)"
    else no "G18 $n1 tool starts for 10 lines and 6 defaults, $n2 for 40 and 24, want the same and at most $G18_MAX"; fi
    got="$(hruns "$d" grant) $(hruns "$d" internet) $(hruns "$d" declines) $(hruns "$r" grant) $(hruns "$r" internet) $(hruns "$r" declines)"
    if [ "$got" = "1 1 1 1 1 1" ]; then ok "G18 each run batches all three"; else no "G18 helper runs (grant internet declines, twice) '$got'"; fi
  ;; esac

  case "$only" in *" G19 "*)
    for m in 10/6 40/24; do
      # NWP-20270104-07: at NOWHERE_GRANT_OPS_MIN=1, so the ops batch is written too (the other three do not change).
      d=$(newcase) || return 2; g18_fixture "$d" "${m%/*}" "${m#*/}"; : > "$d/jar"; echo 1 > "$d/opsmin"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
      g18_want "$d" "${m%/*}" "${m#*/}"
      for k in plain internet declines ops; do
        case "$k" in plain) f=helper.raw ;; *) f=helper.$k.raw ;; esac
        if [ -f "$d/$f" ] && cmp -s "$d/$f" "$d/want.$k"; then ok "G19 $m: the $k batch is byte for byte the frozen one"
        else no "G19 $m: the $k batch differs from the frozen one: $(diff "$d/want.$k" "$d/$f" 2>&1 | head -3 | tr '\n' ' ')"; fi
      done
      if [ -n "$rf" ]; then
        r=$(newcase) || return 2; g18_fixture "$r" "${m%/*}" "${m#*/}"; ref_compat "$r"; : > "$r/jar"; run_fn "$rf" "$sh" "$r" "$UIDV"
        for f in helper.raw helper.internet.raw helper.declines.raw; do
          if [ -f "$d/$f" ] && [ -f "$r/$f" ] && cmp -s "$d/$f" "$r/$f"; then ok "G19 $m: $f is byte for byte the reference's"
          else no "G19 $m: $f differs from the reference's (or one is missing)"; fi
        done
      fi
    done
    # The G12 fixture (every batch, its SMS-role keep and refused lines) against the reference, the same way.
    if [ -n "$rf" ]; then
      d=$(newcase) || return 2; g12_fixture "$d"; : > "$d/jar"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
      r=$(newcase) || return 2; g12_fixture "$r"; ref_compat "$r"; : > "$r/jar"; run_fn "$rf" "$sh" "$r" "$UIDV"
      for f in helper.raw helper.internet.raw helper.declines.raw; do
        if [ -f "$d/$f" ] && [ -f "$r/$f" ] && cmp -s "$d/$f" "$r/$f"; then ok "G19 G12 fixture: $f is byte for byte the reference's"
        else no "G19 G12 fixture: $f differs from the reference's (or one is missing)"; fi
      done
    fi
  ;; esac

  # A failed write, once per batch file (the mktemp order: 1 the plain batch, 2 its foreground ops, 4 the INTERNET
  # default, 6 the declines) and per way to fail: rc (nothing written), part (part written, rc 1), short (part, rc 0).
  # NWP-20270104-07: `1 <way> 2` fails the second write to the first name, the ops batch, at NOWHERE_GRANT_OPS_MIN=1.
  case "$only" in *" G20 "*)
    if [ -n "$rf" ]; then r=$(newcase) || return 2; g1_fixture "$r"; ref_compat "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"; fi
    for m in "1 rc" "1 part" "1 short" "2 short" "4 rc" "4 short" "6 part" "6 short" "1 rc 2" "1 part 2" "1 short 2"; do
      wn=${m%% *}; wm=${m#* }; wm=${wm%% *}
      case "$m" in *" 2") wk=ops; want="1 1 1 0" ;; 1*|2*) wk=plain; want="1 0 1 0" ;; 4*) wk=internet; want="1 0 1 0" ;; 6*) wk=declines; want="1 1 0 0" ;; esac
      d=$(newcase) || return 2; g1_fixture "$d"; : > "$d/jar"; echo "$m" > "$d/wfail"
      [ "$wk" != ops ] || echo 1 > "$d/opsmin"
      run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
      if [ "$(cat "$d/wfailed" 2>/dev/null)" != "$m" ]; then no "G20 $wk $m: the write did not fail once (harness: '$(cat "$d/wfailed" 2>/dev/null | tr '\n' ',')')"; continue; fi
      got="$(hruns "$d" grant) $(hruns "$d" internet) $(hruns "$d" declines) $(hruns "$d" ops)"
      # With no plain run the stub names the INTERNET run `grant`: its stdin must then be the defaults alone.
      case "$wk" in
        plain) [ "$(sort "$d/helper.in" 2>/dev/null)" = "$G1_INET" ] || got="$got (the grant-mode stdin is not the defaults alone)" ;;
        internet|ops) [ "$(sort "$d/helper.in" 2>/dev/null)" = "$G1_PLAIN" ] || got="$got (the grant-mode stdin is not the plain batch)" ;;
      esac
      if [ "$got" = "$want" ]; then ok "G20 $wk $m: no helper for that batch"; else no "G20 $wk $m: helper runs (grant internet declines ops) '$got', want '$want'"; fi
      got="$(fbline "$d")|$(kfb "$d" internet)|$(kfb "$d" declines)|$(kfb "$d" ops)"
      if [ "$got" = "|||" ]; then ok "G20 $wk $m: no fallback line"; else no "G20 $wk $m: fallback lines '$got'"; fi
      got=$(vcalls "$d" grant internet declines)
      if [ "$got" = "$G1_WANT" ]; then ok "G20 $wk $m: the calls equal G1's frozen set"
      else no "G20 $wk $m: the calls differ from G1's frozen set: $(diff <(echo "$G1_WANT") <(echo "$got") | tr '\n' ' ')"; fi
      if [ "$(gline "$d")" = "$G1_GRANT" ]; then ok "G20 $wk $m: the GRANT line equals G1's"; else no "G20 $wk $m: the GRANT line is '$(gline "$d")'"; fi
      if [ "$(sort -u "$d/state/.granted.$UIDV" 2>/dev/null)" = "$G1_REC" ]; then ok "G20 $wk $m: .granted.<uid> equals G1's frozen record"
      else no "G20 $wk $m: .granted.<uid> is '$(sort -u "$d/state/.granted.$UIDV" 2>/dev/null | tr '\n' ' ')'"; fi
      if [ -n "$rf" ]; then
        if [ "$got" = "$(slines "$r")" ]; then ok "G20 $wk $m: the calls equal the reference's"; else no "G20 $wk $m: the calls differ from the reference's"; fi
        if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G20 $wk $m: the GRANT line equals the reference's"; else no "G20 $wk $m: the GRANT line differs from the reference's"; fi
        if [ "$(sort -u "$d/state/.granted.$UIDV")" = "$(sort -u "$r/state/.granted.$UIDV")" ]; then ok "G20 $wk $m: .granted.<uid> equals the reference's"
        else no "G20 $wk $m: .granted.<uid> differs from the reference's"; fi
      fi
      got=$(leftover "$d")
      if [ -z "$got" ]; then ok "G20 $wk $m: no batch file is left in \$STATE"; else no "G20 $wk $m: left in \$STATE: $got"; fi
    done
  ;; esac

  # NWP-20270104-07: the appop:, flagged deny: and foreground-op lines in one ops run, at or above the threshold.
  case "$only" in *" G21 "*)
    d=$(newcase) || return 2; g21_fixture "$d"; echo "grant com.e android.permission.RECORD_AUDIO" > "$d/fail"
    : > "$d/jar"; echo 1 > "$d/opsmin"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
    got=$(hruns "$d" ops)
    if [ "$got" = 1 ] && [ "$(cat "$d/helper.ops.argv" 2>/dev/null)" = "$d/jar|/system/bin np.GrantPerms $UIDV ops" ]; then
      ok "G21 one ops run, CLASSPATH the jar, arguments /system/bin np.GrantPerms <uid> ops"
    else no "G21 $got ops run(s), argv '$(tr '\n' ' ' 2>/dev/null < "$d/helper.ops.argv")'"; fi
    got=$(grep -c -e '^S appops ' -e '^S revoke ' "$d/calls"); got=${got:-0}
    if [ "$got" = 0 ]; then ok "G21 no appops or revoke call is forked"; else no "G21 $got appops or revoke call(s) forked: $(grep -e '^S appops ' -e '^S revoke ' "$d/calls" | tr '\n' ',')"; fi
    if [ -f "$d/helper.ops.raw" ] && [ "$(cat "$d/helper.ops.raw")" = "$G21_OPS" ] && [ "$(tail -c 1 "$d/helper.ops.raw" | od -An -c | tr -d ' ')" = '\n' ]; then
      ok "G21 the ops stdin is byte for byte the frozen batch (allow and revoke in file order, then the fg of the ok lines)"
    else no "G21 the ops stdin is '$(tr '\n' ',' 2>/dev/null < "$d/helper.ops.raw")'"; fi
    got=$(grep -c '^fg com\.e ' "$d/helper.ops.in" 2>/dev/null); got=${got:-0}
    if [ "$got" = 0 ]; then ok "G21 no fg line for the no grant line"; else no "G21 a fg line for the no grant line"; fi
    he=$(grep -n '^E helper grant ' "$d/calls" | cut -d: -f1); e=$(grep -n '^S helper ops ' "$d/calls" | head -1 | cut -d: -f1)
    if [ -n "$he" ] && [ -n "$e" ] && [ "$e" -gt "$he" ]; then ok "G21 the ops run starts after the grant run ended"
    else no "G21 the ops run (line ${e:-none}) started before the grant run ended (line ${he:-none})"; fi
    got=$(tcount "$d" grant-helper-ops)
    if [ "$got" = 1 ]; then ok "G21 one TIMING grant-helper-ops line"; else no "G21 $got TIMING grant-helper-ops lines"; fi
    got="$(fbline "$d")|$(kfb "$d" internet)|$(kfb "$d" declines)|$(kfb "$d" ops)"
    if [ "$got" = "|||" ]; then ok "G21 no fallback line"; else no "G21 fallback lines '$got'"; fi
    got=$(opsline "$d")
    if [ "$got" = "[roamd] GRANT ops: 6 line(s) -> helper (min 1)" ]; then ok "G21 one GRANT ops line: 6 lines, helper, min 1"
    else no "G21 the GRANT ops line(s) are '$(echo "$got" | tr '\n' '|')'"; fi
    if [ "$(gline "$d")" = "$G1_GRANT" ]; then ok "G21 the GRANT line equals the frozen one"; else no "G21 the GRANT line is '$(gline "$d")', want '$G1_GRANT'"; fi
    if [ "$(sort -u "$d/state/.granted.$UIDV" 2>/dev/null)" = "$G1_REC" ]; then ok "G21 .granted.<uid> equals the frozen record"
    else no "G21 .granted.<uid> is '$(sort -u "$d/state/.granted.$UIDV" 2>/dev/null | tr '\n' ' ')'"; fi
    if [ -n "$rf" ]; then
      r=$(newcase) || return 2; g21_fixture "$r"; ref_compat "$r"; cp "$d/fail" "$r/fail"; : > "$r/jar"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$(vcalls "$d" grant internet declines ops | grep -v ' foreground$')" = "$(vcalls "$r" grant internet declines | grep -v ' foreground$')" ]; then
        ok "G21 the calls other than the foreground ops equal the reference's"
      else no "G21 the calls differ from the reference's: $(diff <(vcalls "$r" grant internet declines | grep -v ' foreground$') <(vcalls "$d" grant internet declines ops | grep -v ' foreground$') | tr '\n' ' ')"; fi
      if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G21 the GRANT line equals the reference's"
      else no "G21 the GRANT line is '$(gline "$d")', the reference's '$(gline "$r")'"; fi
      if [ "$(sort -u "$d/state/.granted.$UIDV")" = "$(sort -u "$r/state/.granted.$UIDV")" ]; then ok "G21 .granted.<uid> equals the reference's"
      else no "G21 .granted.<uid> differs from the reference's"; fi
    fi
    got=$(leftover "$d")
    if [ -z "$got" ]; then ok "G21 no batch file is left in \$STATE"; else no "G21 left in \$STATE: $got"; fi
  ;; esac

  case "$only" in *" G22 "*)
    if [ -n "$rf" ]; then r=$(newcase) || return 2; g21_fixture "$r"; ref_compat "$r"; : > "$r/jar"; run_fn "$rf" "$sh" "$r" "$UIDV"; fi
    for m in rc3 short usage; do
      case "$m" in usage) want=rc2 ;; *) want=$m ;; esac
      d=$(newcase) || return 2; g21_fixture "$d"; : > "$d/jar"; echo 1 > "$d/opsmin"; echo "$m" > "$d/hmode.ops"
      run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
      got="$(fbline "$d")|$(kfb "$d" internet)|$(kfb "$d" declines)|$(kfb "$d" ops)"
      if [ "$got" = "|||[roamd] GRANT helper fallback (ops): $want (lines=6)" ]; then ok "G22 $m: one ops fallback line, $want"
      else no "G22 $m: the fallback lines are '$got', want one (ops): $want (lines=6)"; fi
      got=$(vcalls "$d" grant internet declines)
      if [ "$got" = "$G22_WANT" ]; then ok "G22 $m: the calls equal the frozen set"
      else no "G22 $m: the calls differ from the frozen set: $(diff <(echo "$G22_WANT") <(echo "$got") | tr '\n' ' ')"; fi
      if [ "$(gline "$d")" = "$G22_GRANT" ]; then ok "G22 $m: the GRANT line equals the frozen one"; else no "G22 $m: the GRANT line is '$(gline "$d")'"; fi
      if [ "$(sort -u "$d/state/.granted.$UIDV" 2>/dev/null)" = "$G1_REC" ]; then ok "G22 $m: .granted.<uid> equals the frozen record"
      else no "G22 $m: .granted.<uid> differs from the frozen record"; fi
      if [ -n "$rf" ]; then
        if [ "$got" = "$(vcalls "$r" grant internet declines)" ]; then ok "G22 $m: the calls equal the reference's"; else no "G22 $m: the calls differ from the reference's"; fi
        if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G22 $m: the GRANT line equals the reference's"; else no "G22 $m: the GRANT line differs from the reference's"; fi
        if [ "$(sort -u "$d/state/.granted.$UIDV")" = "$(sort -u "$r/state/.granted.$UIDV")" ]; then ok "G22 $m: .granted.<uid> equals the reference's"
        else no "G22 $m: .granted.<uid> differs from the reference's"; fi
      fi
      got=$(leftover "$d")
      if [ -z "$got" ]; then ok "G22 $m: no batch file is left in \$STATE"; else no "G22 $m: left in \$STATE: $got"; fi
    done
  ;; esac

  case "$only" in *" G23 "*)
    n1=""; n2=""
    for m in 3/1/2 12/4/8; do
      d=$(newcase) || return 2; g23_fixture "$d" ${m//\// }; : > "$d/jar"; echo 1 > "$d/opsmin"; run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
      got=$(grep -c -e '^S appops ' -e '^S revoke ' "$d/calls"); got=${got:-0}
      if [ "$got" = 0 ]; then ok "G23 $m: no appops or revoke call is forked"; else no "G23 $m: $got appops or revoke call(s) forked"; fi
      k=$(( $(echo "$m" | tr '/' '+') ))
      got="$(hruns "$d" ops) $(wc -l < "$d/helper.ops.in" 2>/dev/null | tr -d ' ')"
      if [ "$got" = "1 $k" ]; then ok "G23 $m: one ops run of $k lines"; else no "G23 $m: ops runs and lines '$got', want '1 $k'"; fi
      case "$(gline "$d")" in "[roamd] GRANT -> $((k + 1)) perms "*) ok "G23 $m: the GRANT line counts the allow and revoke lines and the grants" ;;
        *) no "G23 $m: the GRANT line is '$(gline "$d")'" ;; esac
      if [ -z "$n1" ]; then n1=$(fcount "$d"); else n2=$(fcount "$d"); fi
    done
    if [ "$n1" = "$n2" ] && [ "$n1" -le $((G18_MAX + 2)) ]; then ok "G23 the tool starts do not grow with the ops lines ($n1 for 6, $n2 for 24)"
    else no "G23 $n1 tool starts for 6 ops lines, $n2 for 24, want the same and at most $((G18_MAX + 2))"; fi
  ;; esac

  case "$only" in *" G24 "*)
    # The G1 fixture: 1 appop: line, 1 flagged deny: line and 3 plain lines with a foreground op, 5 in all.
    for m in 5 6 - abc; do
      d=$(newcase) || return 2; g1_fixture "$d"; : > "$d/jar"; [ "$m" = - ] || echo "$m" > "$d/opsmin"
      run_fn "$fn" "$sh" "$d" "$UIDV"; harness "$d"
      case "$m" in 5) want="helper (min 5)"; k=1 ;; 6) want="forks (min 6)"; k=0 ;; *) want="forks (min 40)"; k=0 ;; esac
      got=$(opsline "$d")
      if [ "$got" = "[roamd] GRANT ops: 5 line(s) -> $want" ]; then ok "G24 MIN=$m: the GRANT ops line says 5 lines, $want"
      else no "G24 MIN=$m: the GRANT ops line(s) are '$(echo "$got" | tr '\n' '|')', want 5 line(s) -> $want"; fi
      got=$(hruns "$d" ops)
      if [ "$got" = "$k" ]; then ok "G24 MIN=$m: $k ops run(s)"; else no "G24 MIN=$m: $got ops run(s), want $k"; fi
      if [ "$k" = 0 ]; then
        got=$(vcalls "$d" grant internet declines)
        if [ "$got" = "$G1_WANT" ]; then ok "G24 MIN=$m: the calls equal G1's frozen set"
        else no "G24 MIN=$m: the calls differ from G1's frozen set: $(diff <(echo "$G1_WANT") <(echo "$got") | tr '\n' ' ')"; fi
      else got=$(vcalls "$d" grant internet declines ops); fi
      if [ "$(gline "$d")" = "$G1_GRANT" ]; then ok "G24 MIN=$m: the GRANT line equals G1's"; else no "G24 MIN=$m: the GRANT line is '$(gline "$d")'"; fi
      if [ "$(sort -u "$d/state/.granted.$UIDV" 2>/dev/null)" = "$G1_REC" ]; then ok "G24 MIN=$m: .granted.<uid> equals G1's frozen record"
      else no "G24 MIN=$m: .granted.<uid> differs from G1's frozen record"; fi
      if [ -n "$rf" ]; then
        r=$(newcase) || return 2; g1_fixture "$r"; ref_compat "$r"; : > "$r/jar"; run_fn "$rf" "$sh" "$r" "$UIDV"
        if [ "$got" = "$(vcalls "$r" grant internet declines)" ]; then ok "G24 MIN=$m: the calls equal the reference's"; else no "G24 MIN=$m: the calls differ from the reference's"; fi
        if [ "$(glinecmp "$d")" = "$(glinecmp "$r")" ]; then ok "G24 MIN=$m: the GRANT line equals the reference's"; else no "G24 MIN=$m: the GRANT line differs from the reference's"; fi
        if [ "$(sort -u "$d/state/.granted.$UIDV")" = "$(sort -u "$r/state/.granted.$UIDV")" ]; then ok "G24 MIN=$m: .granted.<uid> equals the reference's"
        else no "G24 MIN=$m: .granted.<uid> differs from the reference's"; fi
      fi
    done
  ;; esac

  [ "$QUIET" = yes ] || echo "  -- [$sh] $PASS ok, $FAILN failed"
  [ "$HARN" = 0 ] || return 2
  [ "$FAILN" = 0 ] || return 1
  return 0
}

QUIET=no; RC=0
for sh in $SHELLS; do
  suite "$SUT" "$sh"; r=$?
  [ "$r" = 0 ] || RC=$r
done
if [ "$RC" != 0 ]; then echo "test-grant-window: FAILED (rc $RC)"; exit "$RC"; fi
[ "$MUTATE" = yes ] || { echo "test-grant-window: all cases passed"; exit 0; }

# --- mutants -------------------------------------------------------------------------------------------------------
# mutant <name> <case id> <sed program>: the mutant must change the file and be CONVICTED (rc 1 and a FAIL line for
# the case) under every shell. The control mutant (case id "-") must SURVIVE the whole suite under every shell.
MFAIL=0
mutant() {
  local name="$1" cid="$2" prog="$3" t out r sh
  t=$(mktemp -p "$W")
  sed -e "$prog" "$SUT" > "$t"
  if cmp -s "$t" "$SUT"; then echo "  FAIL  mutant did not apply: $name"; MFAIL=1; return; fi
  for sh in $SHELLS; do
    if [ "$cid" = - ]; then
      out=$(QUIET=yes suite "$t" "$sh" 2>&1); r=$?
      if [ "$r" = 0 ]; then echo "  ok    control mutant survives: $name [$sh]"
      else echo "  FAIL  control mutant was convicted (rc $r): $name [$sh]"; printf '%s\n' "$out" | head -5; MFAIL=1; fi
      continue
    fi
    out=$(QUIET=yes suite "$t" "$sh" "$cid" 2>&1); r=$?
    case "$r:$out" in
      1:*"FAIL  $cid "*"[$sh]"*) echo "  ok    CONVICTED by $cid: $name [$sh]" ;;
      0:*) echo "  FAIL  NOT CONVICTED by $cid: $name [$sh]"; MFAIL=1 ;;
      *) echo "  FAIL  BROKEN (rc $r) for $cid: $name [$sh]"; printf '%s\n' "$out" | head -5; MFAIL=1 ;;
    esac
  done
}
QUIET=yes
mutant "the window cap 16 -> 60" G2 \
  '/^gwin_add() {$/,/^}$/s/while \[ "\$#" -ge 16 \]/while [ "$#" -ge 60 ]/'
mutant "the window cap 16 -> 6, the old window" G2 \
  '/^gwin_add() {$/,/^}$/s/while \[ "\$#" -ge 16 \]/while [ "$#" -ge 6 ]/'
mutant "gwin_add replaced by the old batch barrier" G3 \
  '/^gwin_add() {$/,/^}$/{/^gwin_add() {$/!{/^}$/!d;};};/^gwin_add() {$/a\
  _gbgm=$((${_gbgm:-0} + 1)); [ "$_gbgm" -ge 16 ] \&\& { wait; _gbgm=0; }'
# NWP-20261228-14: G2 and G4 sign in with no jar, so their defaults fork from the fallback loop (six spaces), not from
# the default loop (four), which only a PKGFILTER call or a sign-in with no batch file now forks from.
mutant "the INTERNET default back in the foreground" G2 \
  '/^      { pm grant --user "\$uid" "\$dpkg" android.permission.INTERNET /s/; } &$/; }/'
mutant "the drain before the record removed" G5 \
  's%^  \[ -z "\$_gwq" \] || wait \$_gwq 2>/dev/null; _gwq=""             # drain the window before the count and the record read it$%  :%'
mutant "every drain before the declines pass removed" G6 \
  's%^  \[ -z "\$_gwq" \] || wait \$_gwq 2>/dev/null; _gwq=""             # drain the window before the count.*$%  :%'
mutant "dflt counted whether pm succeeded" G4 \
  '/^      { pm grant --user "\$uid" "\$dpkg" android.permission.INTERNET /s/ 2>&1 && { echo x >> "\$_gdf";/ 2>\&1; _r=$?; echo x >> "$_gdf"; [ "$_r" = 0 ] \&\& {/'
mutant "the TIMING lines printed on a PKGFILTER call" G7 \
  's/^  \[ -n "\$pkgfilter" \] || _gtm=1$/  _gtm=1/'
# NWP-20261227-14: the helper's answer and the batch gate.
mutant "H1: an ok line from the helper is not counted" G8 \
  '/^grant_perms_for() {$/,/^}$/s/^          ok\\ \*) echo x >> "\$_gn"; echo "\$gpkg" >> "\$_gok" ;;$/          ok\\ *) echo "$gpkg" >> "$_gok" ;;/'
mutant "H2: a short answer is accepted" G9 \
  '/^grant_perms_for() {$/,/^}$/s/^    \[ "\$_hi" = "\$5" \] || _ghc=short$/    :/'
mutant "H3: a foreground op is applied for a no line" G8 \
  '/^grant_perms_for() {$/,/^}$/s/^          \*) continue ;;$/          *) ;;/'
mutant "H4: the helper runs for a PKGFILTER call" G10 \
  '/^grant_perms_for() {$/,/^}$/s/^  \[ "\$_gtm" != 1 \] || { _ghb=\$(mktemp/  { _ghb=$(mktemp/'
mutant "H5: a no line from the helper is counted" G8 \
  '/^grant_perms_for() {$/,/^}$/s/^          ok\\ \*)/          ok\\ *|no\\ *)/'
# NWP-20261228-14: the INTERNET default and the declines pass in the helper.
mutant "H6: an INTERNET no line is counted" G12 \
  '/^grant_perms_for() {$/,/^}$/s/^      case "\$_ghx" in ok\\ \*) echo x >> "\$_gdf";/      case "$_ghx" in ok\\ *|no\\ *) echo x >> "$_gdf";/'
mutant "H7: the INTERNET batch is used for a PKGFILTER call" G16 \
  '/^grant_perms_for() {$/,/^}$/s/^  \[ "\$_gtm" != 1 \] || { _gib=\$(mktemp/  { _gib=$(mktemp/'
mutant "H8: a declines ok line is not counted" G14 \
  '/^grant_perms_for() {$/,/^}$/s/^      case "\$_ghx" in ok\\ \*) echo x >> "\$_gd" ;; esac$/      :/'
mutant "H9: the declines helper starts before the grants and defaults drained" G14 \
  's%^  \[ -z "\$_gwq" \] || wait \$_gwq 2>/dev/null; _gwq=""             # drain the window before the count.*$%  :%'
mutant "H10: the SMS-role keep is skipped in the batch" G14 \
  '/^grant_perms_for() {$/,/^}$/s/^          _dsms=\$((_dsms + 1)); continue;;$/          ;;/'
mutant "H11: a short declines answer is accepted" G15 \
  '/^grant_perms_for() {$/,/^}$/s/^    \[ "\$_hi" = "\$5" \] || _ghc=short$/    [ "$_hi" = "$5" ] || [ "${6:-}" = declines ] || _ghc=short/'
mutant "H12: the declines replay forks without the window" G17 \
  '/^  # The fallback: the same subshell as the loop above, byte for byte, one per batched line\. NWP-20270103-03/,/^  done$/{/^    gwin_add \$!$/d;}'
# NWP-20270103-03: the batch writes, once per file.
mutant "L1: the plain batch written by printf per line again" G18 \
  '/^grant_perms_for() {$/,/^}$/s/^      _ghbt="\$_ghbt\$gpkg \$gperm\$NL"; /      printf %s "$gpkg" >> "$_ghb"; printf %s "$op" >> "$_gho"; &/'
mutant "L2: the INTERNET batch written by printf per line again" G18 \
  '/^grant_perms_for() {$/,/^}$/s/^    if \[ -n "\$_gib" \]; then _gibt=/    if [ -n "$_gib" ]; then printf %s "$dpkg" >> "$_gib"; _gibt=/'
mutant "L3: the declines batch written by printf per line again" G18 \
  '/^grant_perms_for() {$/,/^}$/s/^    if \[ -n "\$_gdb" \]; then _gdbt=/    if [ -n "$_gdb" ]; then printf %s "$gpkg" >> "$_gdb"; _gdbt=/'
mutant "L4: one foreground-op line dropped from _gho" G8 \
  '/^grant_perms_for() {$/,/^}$/s/ _ghot="\$_ghot\${op:--}\$NL";/ [ "$op" = CAMERA ] || _ghot="$_ghot${op:--}$NL";/'
mutant "L5: a failed plain write still runs the helper" G20 \
  '/^grant_perms_for() {$/,/^}$/s/^\(    grant_batch_write "\$_ghb" "\$_ghbt" && grant_batch_write "\$_gho" "\$_ghot"\) || _ghw=1$/\1 || :/'
mutant "L5i: a failed INTERNET write still runs the helper" G20 \
  '/^grant_perms_for() {$/,/^}$/s/ grant_batch_write "\$_gib" "\$_gibt" || _giw=1$/ grant_batch_write "$_gib" "$_gibt" || :/'
mutant "L5d: a failed declines write still runs the helper" G20 \
  '/^grant_perms_for() {$/,/^}$/s/ grant_batch_write "\$_gdb" "\$_gdbt" || _gdw=1$/ grant_batch_write "$_gdb" "$_gdbt" || :/'
mutant "L6: a failed plain write logs a fallback line" G20 \
  '/^grant_perms_for() {$/,/^}$/s/^    if \[ "\$_ghw" = 1 \]; then _ghc=-$/    if [ "$_ghw" = 1 ]; then _ghc=wfail/'
mutant "L6i: a failed INTERNET write logs a fallback line" G20 \
  '/^grant_perms_for() {$/,/^}$/s/ grant_batch_write "\$_gib" "\$_gibt" || _giw=1$/ grant_batch_write "$_gib" "$_gibt" || { _giw=1; _ghc=wfail; }/'
mutant "L6d: a failed declines write logs a fallback line" G20 \
  '/^grant_perms_for() {$/,/^}$/s/ grant_batch_write "\$_gdb" "\$_gdbt" || _gdw=1$/ grant_batch_write "$_gdb" "$_gdbt" || { _gdw=1; _ghc=wfail; }/'
mutant "L7: the size check after the write removed" G20 \
  '/^grant_perms_for() {$/,/^}$/s/^    \[ "\$((_bz + 0))" = "\${#2}" \]$/    :/'
# NWP-20270104-07: the ops run.
mutant "O1: an appop: line forks in the loop on the ops path (G21)" G21 \
  '/^grant_perms_for() {$/,/^}$/{/^            if \[ -n "\$_ghb" \]; then _gopt="\${_gopt}allow /d;}'
mutant "O1: an appop: line forks in the loop on the ops path (G23)" G23 \
  '/^grant_perms_for() {$/,/^}$/{/^            if \[ -n "\$_ghb" \]; then _gopt="\${_gopt}allow /d;}'
mutant "O2: an ok line's foreground op forks on the ops path" G21 \
  '/^grant_perms_for() {$/,/^}$/{/^        if \[ "\$_gopx" = 1 \]; then _gopt="\${_gopt}fg /d;}'
mutant "O3: a no line's foreground op is batched" G21 \
  '/^grant_perms_for() {$/,/^}$/s/^          \*) continue ;;$/          *) ;;/'
mutant "O4: an ops ok for revoke is not counted" G21 \
  '/^grant_perms_for() {$/,/^}$/s/^          revoke) echo x >> "\$_gn"; echo "\$_ogp" >> "\$_gok" ;;$/          revoke) ;;/'
mutant "O5: a short ops answer is accepted" G22 \
  '/^grant_perms_for() {$/,/^}$/s/^    \[ "\$_hi" = "\$5" \] || _ghc=short$/    [ "$_hi" = "$5" ] || [ "${6:-}" = ops ] || _ghc=short/'
mutant "O6: a failed ops write logs a fallback line" G20 \
  '/^grant_perms_for() {$/,/^}$/s/^    else _ghc=-$/    else _ghc=wfail/'
mutant "O7: the ops run starts before the grant run" G21 \
  '/^grant_perms_for() {$/,/^}$/s/^  if \[ -n "\$_ghb" \] && \[ "\$_ghn" -gt 0 \]; then$/  [ -z "$_ghb" ] || grant_ops_run\n&/'
mutant "O8: the threshold ignored" G24 \
  '/^grant_perms_for() {$/,/^}$/s/^    \[ "\$_gops" -lt "\$_gopmin" \] || _gopx=1$/    _gopx=1/'
mutant "O9: >= made >" G24 \
  '/^grant_perms_for() {$/,/^}$/s/^    \[ "\$_gops" -lt "\$_gopmin" \] || _gopx=1$/    [ "$_gops" -le "$_gopmin" ] || _gopx=1/'
mutant "control: a comment's wording" - \
  's/^# queued, waits the OLDEST and drops it\./# queued, waits the FIRST and drops it./'
[ "$MFAIL" = 0 ] || { echo "test-grant-window: a mutant was not convicted (or the control was)"; exit 1; }
echo "test-grant-window: all cases passed, all mutants convicted, the control survived"
