#!/usr/bin/env bash
# test-pkg-live-pids.sh [<nowhere_roamd.sh>] [--mutate] -- roamd's pkg_live_pids, executed (NWP-20261110-16,
# NWP-20270101-07).
#
# WHY THIS IS COMMITTED. silence-alarm and odrestore's hold path force-stop an app `--user "$uid"` and then ask whether
# it is still running; the bootwake pass counts the candidates with a process running (the receiver-reached evidence).
# All three ask pkg_live_pids <pkg> <uid>. It used to list pids with `pidof`, which reads every process's cmdline: on a
# user build roamd's domain (endospore_priv) has no sys_ptrace and /proc is hidepid, so every read was denied and the
# reached count read 0 on every pass (the backlog row "The boot wake reaches no receiver ...", its 2026-12-16 note).
# Now it reads the app id from /data/system/packages.list (exact on field 1) and keeps each /proc/<pid> whose status
# has the REAL uid <uid>*100000+<app id>. It prints `?` when it cannot tell: <uid> not all digits, packages.list not
# readable, a listed line with no app id or a non-numeric one, or no readable status with an app uid (the control: a
# scan that sees no app is blind).
# roamd's service joins group readproc (nowhere.rc) and endospore_priv may read app processes' /proc (endospore.te).
#
# The helper is extracted BY NAME (`pkg_live_pids() {` to the first `}` in column 0); its /proc/ and its
# /data/system/packages.list are rewritten to a fake root under this suite's temp dir (statuses shaped as the kernel's,
# a packages.list shaped as the framework's), and every case runs under bash, sh, dash and mksh where present (mksh is
# the device's /system/bin/sh). A case passes only on rc 0, the exact stdout AND an empty stderr: a quiet helper is
# part of the contract. A status the helper cannot read is a pid directory with no status file (a failed open, the
# same under root); a packages.list it cannot read is a missing one. The pins P1-P3 read the helper's text,
# endospore.te and nowhere.rc (the files the --mutate gate also watches); they report under each shell's tag, so every
# mutant must be convicted under each shell's own line.
#
# Mutant -> convicting case: M1 L2; M2 L5; M3 L9; M4 L6; M5 L8; M6 P1; M7 P2; M8 P3; M9 L9b; M10 L14.
#
#   bash test-pkg-live-pids.sh            # the cases
#   bash test-pkg-live-pids.sh --mutate   # ... plus mutations that must each CONVICT the suite
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
HERE=$(dirname "$0")
SUT="${SUT:-$HERE/nowhere_roamd.sh}"
TE="${PLP_TE:-$HERE/../../../editions/endospore/vendor/sepolicy/endospore.te}"
RC="${PLP_RC:-$HERE/../etc/nowhere.rc}"
for f in "$SUT" "$TE" "$RC"; do [ -f "$f" ] || { echo "no such file: $f" >&2; exit 2; }; done

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT

SHELLS=""
for s in bash sh dash mksh; do
  if command -v "$s" >/dev/null 2>&1; then SHELLS="$SHELLS $s"; else echo "  skip  shell $s not installed"; fi
done
[ -n "$SHELLS" ] || { echo "no shell to run under" >&2; exit 2; }

ext() { sed -n '/^pkg_live_pids() {$/,/^}$/p' "$1"; }

# status <fakeproc> <pid> <real> <eff> [<name>]: a /proc/<pid>/status shaped like the kernel's.
status() {
  mkdir -p "$1/$2"
  printf 'Name:\t%s\nUmask:\t0077\nState:\tS (sleeping)\nTgid:\t%s\nNgid:\t0\nPid:\t%s\nPPid:\t1\nTracerPid:\t0\nUid:\t%s\t%s\t%s\t%s\nGid:\t%s\t%s\t%s\t%s\n' \
    "${5:-clock}" "$2" "$2" "$3" "$4" "$4" "$4" "$3" "$3" "$3" "$3" > "$1/$2/status"
}
# blind <fakeproc> <pid>: a pid whose status cannot be opened.
blind() { mkdir -p "$1/$2"; }
# gate <fakeproc>: the gate's own process in user 0, a readable app uid on any running phone (the control).
gate() { status "$1" 50 10099 10099 com.nowhere.chooser; }
# plist <file> <lines...>: a packages.list (name, app id, debug flag, data dir, seinfo, gids).
plist() {
  local f="$1" l; shift
  : > "$f"
  for l in "$@"; do printf '%s 0 /data/user/0/%s default:targetSdkVersion=34 3003\n' "$l" "${l%% *}" >> "$f"; done
}
STD_LIST="com.example.clock 10050|com.example.other 10051|com.nowhere.chooser 10099"

# strip <file>: the policy text without comments.
strip() { sed -e 's/#.*$//' "$1"; }

suite() {
  local f="$1" te="$2" rc="$3" quiet="${4:-}" p=0 x=0 H sh d out rc2 err pol grp
  ok(){ p=$((p+1)); [ -n "$quiet" ] || printf '  ok    %s\n' "$1"; }
  no(){ x=$((x+1)); [ -n "$quiet" ] || printf '  FAIL  %s\n' "$1"; }
  H=$(ext "$f")
  case "$H" in *'/data/system/packages.list'*'/proc/[0-9]*'*) ;; *) no "EXTRACTION FAILED -- pkg_live_pids() missing, or without its packages.list or /proc/[0-9]* path, in $f"; return 2 ;; esac
  case "$H" in *'while read -r _k '*'done < "$_d/status"; } 2>/dev/null'*) ;; *) no "EXTRACTION FAILED -- pkg_live_pids no longer reads the status with the builtin read through { ...; } 2>/dev/null in $f"; return 2 ;; esac
  bash -n <<<"$H" 2>/dev/null || { no "EXTRACTION FAILED -- pkg_live_pids does not parse in $f"; return 2; }
  pol=$(strip "$te")
  grp=$(awk '/^service nowhere_roamd /{on=1; next} on&&/^service /{on=0} on&&$1=="group"{print; exit}' "$rc")

  # one <shell> <tag> <pkg> <ask user> <want stdout> <setup fn>: run the helper over a fresh fake root.
  one() {
    local sh="$1" tag="$2" pkg="$3" ask="$4" want="$5" setup="$6" d fp
    d=$(mktemp -d -p "$W"); fp="$d/proc"; mkdir -p "$fp"
    "$setup" "$fp" "$d/packages.list"
    {
      sed -e "s#/proc/#$fp/#g" -e "s#/data/system/packages.list#$d/packages.list#g" <<<"$H"
      echo 'pkg_live_pids "$PKG" "$ASK"'
    } > "$d/run.sh"
    case "$(cat "$d/run.sh")" in *' /proc/'*|*'"/proc/'*|*' /data/system/'*) no "[$sh] $tag: a path not rewritten"; rm -rf "$d"; return ;; esac
    if ! "$sh" -n "$d/run.sh" 2>/dev/null; then no "[$sh] $tag: the extracted helper does not parse under $sh"; rm -rf "$d"; return; fi
    out=$(PKG="$pkg" ASK="$ask" TMPDIR="$W" "$sh" "$d/run.sh" 2>"$d/err" </dev/null); rc2=$?
    err=$(cat "$d/err")
    if [ "$rc2" = 0 ] && [ "$out" = "$want" ] && [ -z "$err" ]; then ok "[$sh] $tag"
    else no "[$sh] $tag (rc=$rc2 stdout='$out' want='$want' stderr='$err')"; fi
    rm -rf "$d"
  }
  std(){ local IFS='|'; set -- "$2" $STD_LIST; local f="$1"; shift; plist "$f" "$@"; }
  s_l1(){ std "$1" "$2"; gate "$1"; status "$1" 101 1010050 1010050; }
  s_l2(){ std "$1" "$2"; gate "$1"; status "$1" 102 10050 10050; }
  s_l3(){ std "$1" "$2"; gate "$1"; status "$1" 201 1010050 1010050; status "$1" 202 1010050 1010050 com.example.clock:remote; }
  s_l4(){ std "$1" "$2"; gate "$1"; status "$1" 301 1010051 1010051 other; }
  s_l5(){ std "$1" "$2"; gate "$1"; status "$1" 401 10050 1010050; }
  s_l5b(){ std "$1" "$2"; gate "$1"; status "$1" 402 1010050 10050; }
  s_l6(){ gate "$1"; status "$1" 101 1010050 1010050; }
  s_l7(){ std "$1" "$2"; gate "$1"; status "$1" 101 1010050 1010050; }
  s_l8(){ plist "$2" "com.example.clockx 10060" "com.nowhere.chooser 10099"; gate "$1"; status "$1" 601 1010060 1010060 clockx; }
  s_l8b(){ std "$1" "$2"; gate "$1"; status "$1" 101 1010050 1010050; }
  s_l9(){ std "$1" "$2"; blind "$1" 50; blind "$1" 101; }
  s_l9b(){ std "$1" "$2"; status "$1" 1 0 0 init; status "$1" 2 1000 1000 system_server; blind "$1" 101; }
  s_l10(){ std "$1" "$2"; gate "$1"; status "$1" 101 1010050 1010050; blind "$1" 102; status "$1" 103 1010050 1010050; }
  s_l12(){ plist "$2" "com.example.clock 1oo50" "com.nowhere.chooser 10099"; gate "$1"; status "$1" 101 1010050 1010050; }
  s_l14(){ printf '%s\n' com.example.clock > "$2"; plist "$2.t" "com.nowhere.chooser 10099"; cat "$2.t" >> "$2"; rm -f "$2.t"; gate "$1"; status "$1" 101 1010050 1010050; }
  s_none(){ std "$1" "$2"; gate "$1"; }
  for sh in $SHELLS; do
    one "$sh" "L1 the app's process in user 10 (uid 1010050) -> its pid" com.example.clock 10 101 s_l1
    one "$sh" "L2 the same app in user 0 only (uid 10050) -> nothing" com.example.clock 10 "" s_l2
    one "$sh" "L3 main and :remote of the app's uid -> both pids" com.example.clock 10 "201 202" s_l3
    one "$sh" "L4 another app of the same user -> nothing" com.example.clock 10 "" s_l4
    one "$sh" "L5 real uid user 0, effective the app's -> nothing (judged by the real uid)" com.example.clock 10 "" s_l5
    one "$sh" "L5b real uid the app's, effective user 0 -> printed (judged by the real uid)" com.example.clock 10 402 s_l5b
    one "$sh" "L6 packages.list cannot be read -> ?" com.example.clock 10 "?" s_l6
    one "$sh" "L7 the package is not listed -> nothing" com.example.absent 10 "" s_l7
    one "$sh" "L8 a look-alike line (com.example.clockx) -> nothing" com.example.clock 10 "" s_l8
    one "$sh" "L8b a regex-special name (com.example.c.ock) -> nothing" com.example.c.ock 10 "" s_l8b
    one "$sh" "L9 every status unreadable -> ?" com.example.clock 10 "?" s_l9
    one "$sh" "L9b only non-app uids readable -> ? (the control)" com.example.clock 10 "?" s_l9b
    one "$sh" "L10 one unreadable status among readable ones -> only the matches" com.example.clock 10 "101 103" s_l10
    one "$sh" "L11 a user that is not all digits -> ?" com.example.clock 1x "?" s_l1
    one "$sh" "L11b an empty user -> ?" com.example.clock "" "?" s_l1
    one "$sh" "L12 a listed app id that is not a number -> ?" com.example.clock 10 "?" s_l12
    one "$sh" "L14 the app's line has no app id (field 1 only) -> ?" com.example.clock 10 "?" s_l14
    one "$sh" "L13 the gate only, the app stopped -> nothing" com.example.clock 10 "" s_none
    # The pins, under each shell's tag so a mutant of them is convicted on every shell's line.
    case "$H" in *pidof*) no "[$sh] P1 the helper's text holds pidof" ;; *) ok "[$sh] P1 the helper's text holds no pidof" ;; esac
    case "$pol" in *'r_dir_file(endospore_priv, appdomain)'*'dontaudit endospore_priv { domain -appdomain }:dir search;'*'dontaudit endospore_priv { domain -appdomain }:file { open read };'*)
      ok "[$sh] P2 endospore.te grants the appdomain /proc read and dontaudits the other domains" ;;
      *) no "[$sh] P2 endospore.te lacks the appdomain read grant or a dontaudit (comments stripped)" ;; esac
    case " $grp " in *" readproc "*) ok "[$sh] P3 nowhere_roamd's group line holds readproc [$grp]" ;;
      *) no "[$sh] P3 nowhere_roamd's group line lacks readproc [$grp]" ;; esac
  done
  [ -n "$quiet" ] || { echo "  info  shells: $SHELLS"; echo "$p passed, $x failed"; }
  [ "$x" = 0 ]
}

if [ "$MUTATE" = no ]; then suite "$SUT" "$TE" "$RC"; exit $?; fi

suite "$SUT" "$TE" "$RC" quiet || { echo "CONTROL FAILED -- the unmutated files do not pass"; suite "$SUT" "$TE" "$RC"; exit 1; }
echo "control: passes"
T=$(mktemp -d -p "$W")
bad=0
# mutate <name> <which: sut|te|rc> <sed-expr>: the copy must DIFFER from the original, the suite must then FAIL (rc 1;
# an extraction or parse failure, rc 2, is NOT a conviction), and every shell found must print its own FAIL line.
mutate() {
  local n="$1" which="$2" e="$3" src m rc res nb="" t s="$SUT" te="$TE" r="$RC"
  case "$which" in sut) src="$SUT" ;; te) src="$TE" ;; rc) src="$RC" ;; esac
  m="$T/m.$which"
  sed -e "$e" "$src" > "$m"
  if cmp -s "$src" "$m"; then echo "  MUTANT DID NOT APPLY  $n"; bad=1; return; fi
  case "$which" in sut) s="$m" ;; te) te="$m" ;; rc) r="$m" ;; esac
  res=$(suite "$s" "$te" "$r"); rc=$?
  for t in $SHELLS; do
    case "$res" in *"  FAIL  [$t]"*) ;; *) nb="$nb $t" ;; esac
  done
  if [ "$rc" = 1 ] && [ -z "$nb" ]; then echo "  convicted  $n"; else echo "  NOT CONVICTED (rc=$rc, no FAIL line under:${nb:- none})  $n"; bad=1; fi
  rm -f "$m"
}
PL='/^pkg_live_pids() {$/,/^}$/'
mutate "M1 the user scope dropped (the app id compared alone)" sut "$PL"'s#\[ "\$_r" = "\$_t" \]#[ "$((_r % 100000))" = "$_app" ]#'
mutate "M2 the effective uid read" sut "$PL"'s#read -r _k _r _rest#read -r _k _x _r _rest#'
mutate "M3 the blind-scan ? removed" sut "$PL"'s#\[ "\$_seen" = yes \] || { echo "?"; return 0; }#:#'
mutate "M4 an unreadable packages.list read as not listed" sut "$PL"'s#\[ "\$_rc" = 0 \] || { echo "?"; return 0; }#:#'
mutate "M5 the field-1 compare made a substring match" sut "$PL"'s#\$1 == ENVIRON\["NW_PKG"\]#index($1, ENVIRON["NW_PKG"]) == 1#'
mutate "M6 pidof re-added" sut "$PL"'s#^  case "\$2" in#  pidof "$1" >/dev/null 2>\&1; case "$2" in#'
mutate "M7 the appdomain read grant removed" te 's#^r_dir_file(endospore_priv, appdomain)$##'
mutate "M8 readproc removed from nowhere_roamd's group" rc 's#^    group root inet readproc$#    group root inet#'
mutate "M9 the app-uid control removed (any readable status counts)" sut "$PL"'s#\[ "\$((_r % 100000))" -ge 10000 \] && _seen=yes#_seen=yes#'
mutate "M10 a listed line with no app id read as not listed" sut "$PL"'s#{ if (NF < 2) print "?"; else print \$2; exit }#{ print $2; exit }#'
[ "$bad" = 0 ] && echo "all mutants convicted" || { echo "MUTATION RUN FAILED"; exit 1; }
