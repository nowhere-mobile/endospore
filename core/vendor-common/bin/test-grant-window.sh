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
# the helper: it logs `S helper` and `E helper` to the calls file, keeps its stdin in helper.in, and answers `no <i>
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

SHELLS="bash sh"
for s in dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done

UIDV=15
PFREL="data/user/$UIDV/com.nowhere.chooser/files/nowhere-perms"
INET=android.permission.INTERNET

# POSIX sh stubs. `_dl` reads the package's delay (default 0.02 s); `_fl` is true for a call the fail file names.
STUBS='
_dl() { while read -r _p _s; do [ "$_p" = "$1" ] && { echo "$_s"; return 0; }; done < "$D/delay"; echo 0.02; }
_fl() { grep -qxF -- "$1 $2 $3" "$D/fail" 2>/dev/null; }
_ev() {
  echo "S $1 $2 $3" >> "$D/calls"
  sleep "$(_dl "$2")"
  echo "E $1 $2 $3" >> "$D/calls"
  ! _fl "$1" "$2" "${3%% *}"
}
pm() {
  case "$1 $2" in
    "list packages") sed "s/^/package:/" "$D/pkgs"; return 0 ;;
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
  : > "$d/calls"; : > "$d/pkgs"; : > "$d/delay"; : > "$d/fail"; : > "$d/log"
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
    printf '%s\n' "$STUBS"
    cat "$fn"
    printf 'grant_perms_for'; printf ' %s' "$@"; printf '\n'; } > "$r"
  "$sh" "$r" > "$d/out" 2> "$d/err"
}

# Helpers over a case dir.
slines() { sed -n 's/^S //p' "$1/calls" | sort; }                                   # the call multiset
gline() { sed -n 's/^\(\[roamd\] GRANT.*(user [0-9]*)\) .*$/\1/p' "$1/log"; }         # the GRANT line, no date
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
if [ "${4:-}" = declines ]; then k=declines; x=.declines
elif [ -e "$D/helper.grant.ran" ]; then k=internet; x=.internet
else k=grant; x=""; : > "$D/helper.grant.ran"; fi
echo "S helper $k $3" >> "$D/calls"
printf '%s|%s\n' "$CLASSPATH" "$*" >> "$D/helper$x.argv"
m=$(cat "$D/hmode$x" 2>/dev/null)
case "$m" in
  rc3) echo "ERR noservice"; echo "E helper $k $3" >> "$D/calls"; exit 3 ;;
  hang) exec sleep 5 ;;
esac
i=0; out=""
while IFS= read -r l; do
  i=$((i + 1)); echo "$l" >> "$D/helper$x.in"
  if [ "$k" = declines ]; then f="flags ${l% *}"; else f="grant $l"; fi
  if grep -qxF -- "$f" "$D/fail" 2>/dev/null; then r="no $i SecurityException"; else r="ok $i"; fi
  [ "$m" = dup ] && r="ok 1"
  out="$out$r
"
done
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
com.b deny:$INET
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
vcalls() {
  local d="$1" k
  shift
  { helperless "$d"
    for k in "$@"; do
      case "$k" in
        grant) sed 's/^/grant /' "$d/helper.in" 2>/dev/null ;;
        internet) sed 's/^/grant /' "$d/helper.internet.in" 2>/dev/null ;;
        declines) awk '{ f = $3; gsub(/,/, " ", f); print "flags " $1 " " $2 " " f; print "revoke " $1 " " $2 }' "$d/helper.declines.in" 2>/dev/null ;;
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
G8_GRANT="[roamd] GRANT -> 5 perms + 12 INTERNET default(s) + 3 declined kept (0 refused, 0 grant(s) withheld, declines on) + 0 left to the SMS role (user $UIDV)"
# NWP-20261228-14: the G12-G16 fixture's values (frozen from origin/main's function, 6c8059175).
G12_GRANT="[roamd] GRANT -> 7 perms + 11 INTERNET default(s) + 3 declined kept (2 refused, 0 grant(s) withheld, declines on) + 1 left to the SMS role (user $UIDV)"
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
G1_GRANT="[roamd] GRANT -> 7 perms + 12 INTERNET default(s) + 3 declined kept (0 refused, 0 grant(s) withheld, declines on) + 0 left to the SMS role (user $UIDV)"

# suite <sut> <shell> [<only case ids, space separated>]: every case under one shell. Exit 1 on any FAIL, 2 harness.
suite() {
  local sut="$1" sh="$2" only=" ${3:-G1 G2 G3 G4 G5 G6 G7 G8 G9 G10 G11 G12 G13 G14 G15 G16 G17} " fn rf d r e got i lastx firstf
  local inside s6 e6 he m want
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
      r=$(newcase) || return 2; g1_fixture "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$got" = "$(slines "$r")" ]; then ok "G1 the call multiset equals the reference's"; else no "G1 the call multiset differs from the reference's"; fi
      if [ "$(gline "$d")" = "$(gline "$r")" ]; then ok "G1 the GRANT line equals the reference's"; else no "G1 the GRANT line differs from the reference's: '$(gline "$r")'"; fi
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
      r=$(newcase) || return 2; g1_fixture "$r"; cp "$d/fail" "$r/fail"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$(gline "$d")" = "$(gline "$r")" ]; then ok "G4 the GRANT line equals the reference's"; else no "G4 the GRANT line differs from the reference's: '$(gline "$r")'"; fi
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
    printf '%s\n' "q01 appop:android:write_settings" "q02 deny:$INET" \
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
      r=$(newcase) || return 2; g8_fixture "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
      # NWP-20261228-14: the INTERNET defaults are in the second helper run's stdin, the declines in the third's.
      if [ "$( { gset "$d"; cat "$d/helper.in" "$d/helper.internet.in" 2>/dev/null; } | sort)" = "$(gset "$r")" ]; then
        ok "G8 the helper's stdin plus the forked grants equal the reference's grants"
      else no "G8 the helper's stdin plus the forked grants differ from the reference's grants"; fi
      if [ "$(vcalls "$d" grant internet declines | grep -v -e '^grant ' -e ' foreground$')" = "$(slines "$r" | grep -v -e '^grant ' -e ' foreground$')" ]; then
        ok "G8 the appop, deny and flags calls equal the reference's"
      else no "G8 the appop, deny and flags calls differ from the reference's"; fi
      if [ "$(gline "$d")" = "$(gline "$r")" ]; then ok "G8 the GRANT line equals the reference's"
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
        r=$(newcase) || return 2; g8_fixture "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
        # NWP-20261228-14: the INTERNET and declines helpers answer (no mode file for them), so their stdin stands in.
        if [ "$(vcalls "$d" internet declines)" = "$(slines "$r")" ]; then ok "G9 $m: the calls equal the reference's"
        else no "G9 $m: the calls differ from the reference's: $(diff <(slines "$r") <(vcalls "$d" internet declines) | tr '\n' ' ')"; fi
        if [ "$(gline "$d")" = "$(gline "$r")" ]; then ok "G9 $m: the GRANT line equals the reference's"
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
      r=$(newcase) || return 2; g8_fixture "$r"; run_fn "$rf" "$sh" "$r" "$UIDV" com.a 1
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
      r=$(newcase) || return 2; g8_fixture "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$(slines "$d")" = "$(slines "$r")" ]; then ok "G11 the calls equal the reference's"; else no "G11 the calls differ from the reference's"; fi
      if [ "$(gline "$d")" = "$(gline "$r")" ]; then ok "G11 the GRANT line equals the reference's"; else no "G11 the GRANT line differs from the reference's"; fi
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
      r=$(newcase) || return 2; g12_fixture "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$got" = 1 ] && [ "$(sort "$d/helper.internet.in")" = "$(refdflt "$r" | sort)" ]; then
        ok "G12 the INTERNET helper's stdin equals the reference's default grants"
      else no "G12 the INTERNET helper's stdin differs from the reference's default grants"; fi
      if [ "$(vcalls "$d" grant internet declines)" = "$(slines "$r")" ]; then ok "G12 the calls, helper lines included, equal the reference's"
      else no "G12 the calls differ from the reference's: $(diff <(slines "$r") <(vcalls "$d" grant internet declines) | tr '\n' ' ')"; fi
      if [ "$(gline "$d")" = "$(gline "$r")" ]; then ok "G12 the GRANT line equals the reference's"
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
        r=$(newcase) || return 2; g12_fixture "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
        if [ "$(vcalls "$d" grant declines)" = "$(slines "$r")" ]; then ok "G13 $m: the calls equal the reference's"
        else no "G13 $m: the calls differ from the reference's: $(diff <(slines "$r") <(vcalls "$d" grant declines) | tr '\n' ' ')"; fi
        if [ "$(gline "$d")" = "$(gline "$r")" ]; then ok "G13 $m: the GRANT line equals the reference's"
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
      r=$(newcase) || return 2; g12_fixture "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
      if [ "$(sort "$d/helper.declines.in" 2>/dev/null)" = "$(refdecl "$r")" ]; then ok "G14 the declines helper's stdin equals the reference's flags calls"
      else no "G14 the declines helper's stdin differs from the reference's flags calls: '$(refdecl "$r" | tr '\n' ',')'"; fi
      if [ "$(gline "$d")" = "$(gline "$r")" ]; then ok "G14 the GRANT line equals the reference's"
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
        r=$(newcase) || return 2; g12_fixture "$r"; run_fn "$rf" "$sh" "$r" "$UIDV"
        if [ "$(vcalls "$d" grant internet)" = "$(slines "$r")" ]; then ok "G15 $m: the calls equal the reference's"
        else no "G15 $m: the calls differ from the reference's: $(diff <(slines "$r") <(vcalls "$d" grant internet) | tr '\n' ' ')"; fi
        if [ "$(gline "$d")" = "$(gline "$r")" ]; then ok "G15 $m: the GRANT line equals the reference's"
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
      r=$(newcase) || return 2; g12_fixture "$r"; run_fn "$rf" "$sh" "$r" "$UIDV" com.c 1
      if [ "$(helperless "$d")" = "$(slines "$r")" ]; then ok "G16 the PKGFILTER call's calls equal the reference's"
      else no "G16 the PKGFILTER call's calls differ from the reference's"; fi
      if [ "$(gline "$d")" = "$(gline "$r")" ]; then ok "G16 the PKGFILTER call's GRANT line equals the reference's"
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
  '/^  # The fallback: the same subshell as the loop above, byte for byte, one per batched line\.$/,/^  done < "\$_gdb"$/{/^    gwin_add \$!$/d;}'
mutant "control: a comment's wording" - \
  's/^# queued, waits the OLDEST and drops it\./# queued, waits the FIRST and drops it./'
[ "$MFAIL" = 0 ] || { echo "test-grant-window: a mutant was not convicted (or the control was)"; exit 1; }
echo "test-grant-window: all cases passed, all mutants convicted, the control survived"
