#!/usr/bin/env bash
# test-reap-orphan-provisioned.sh [<nowhere_roamd.sh>] [--mutate] -- roamd's cross-profile reap at roam-in,
# reap_orphan_provisioned, and the #647 guard that keeps it off another profile's apps (NWP-20261011-07).
#
# WHY THIS IS COMMITTED. reap_orphan_provisioned runs at every roam-in, on every `installer=com.nowhere.chooser`
# package outside this profile's keep-set, and its reap with no other user is `pm uninstall` with no --user --
# USER_ALL. A FRESH profile's keep-set is
# empty by construction (no manifest, no nowhere-apps.list, no nowhere-appkeep), and `pm list packages -a -i` also
# lists packages that are installed only for ANOTHER user. On lynx, 2026-08-11 (DIA-20260811-07), a fresh profile's
# sign-in therefore uninstalled another profile's Play Store and YouTube device-wide, with nothing left to restore
# them from. The #647 guard (skip a package installed only for users that are neither 0 nor the roaming user) is the
# one thing between that keep-set and the next profile's apps -- and nothing could FAIL when it regressed: on a
# device "the guard held" and "there was nothing to reap" look the same (docs/backlog.md #98 / #99). This suite runs
# the real function against stubbed pm/dumpsys and asserts the exact uninstall set and the log line of every branch:
# the three keep-set sources, the whole-line keep match, the malformed-name skip, the /data/app codePath gate, the
# user-0 / roaming-user / no-user arms of the reap verdict, the guard, and the installer filter. Since NWP-20261129-11
# (decided 2026-11-05, h59 #12) it also pins the mixed case: a package installed for user 0 or the roaming user AND
# for another user is uninstalled --user 0 and --user <ruid> only, so that the other user's copy and data stay.
# Since NWP-20261218-07 (decided 2026-11-24, "a departing profile's app code is removed at its sign-out ...") it pins
# the per-boot memory -- a record installed for no user whose USER_ALL call ran this boot (rc 0 or not) makes no pm
# call again this boot, keyed on its name only, in $STATE (the tmpfs): a record pm refused, and a record removed with
# rc 0 and re-created by a later session (an archived placeholder PackageManager keeps across removeUser), at its old
# codePath or a new one; a reboot tries it once more; a record of that name installed for user 0 is still reaped -- and
# the log: one count line per run, no package name in it for any outcome.
# Since NWP-20261229-09 it pins the process count: one `dumpsys package` per package that passes the name guard and the
# keep-set (v), read by one awk that gives the codePath and the users exactly as the two seds did (w), and the keep-set
# matched by `case`, still whole-line and fixed-string, also for a name holding glob characters (u).
# Since NWP-20261231-06 (decided 2026-12-15, "a sign-in silently removes third-party apps the profile did not bring,
# before the session raises", with its shared-user-id exception, NWP-20261215-14) it pins the FOREIGN arm: one more
# enumeration, `pm list packages -a -3 -i`, whose `package:` lines outside the chooser filter join the same loop after
# the chooser lines; user 0 is one more other user for them, so no `--user 0` call and a user-0 install stays (x-xb,
# z); an updated system app outside -3 is never touched (xc); the keep-set and the per-boot memory hold (xd, xe); a
# failed -3 read feeds nothing (xf); a foreign package that declares a shared user id stays and is counted, and an
# unread dump permits no call and makes that count `?` (xh, xi); the chooser arm ignores the shared user id (xj); and
# the count line gains `foreign=<n|?>` and ends with `foreign_shared=<n|?>` (xg, every case).
#
# The function is extracted from nowhere_roamd.sh BY ANCHOR, never copied, and the extraction is asserted (exit 2 if
# it is empty or truncated), so a stale copy cannot keep passing after the real code moves. pm, dumpsys and timeout
# are stubbed as shell functions that RECORD to a temp dir; everything else it calls (cut, grep, sed, awk, date)
# runs for real. roamd's shebang is /system/bin/sh, so every case runs in its own process under bash, sh, and
# dash/mksh when the host has them.
#
# ⚠ NO `cmd | grep -q` ANYWHERE IN THIS FILE: under pipefail an early-exiting grep -q makes the writer die of SIGPIPE
# (141) and the pipeline FAIL although grep matched (test-sync-vpn-roam.sh). Match against a here-string instead.
#
#   bash test-reap-orphan-provisioned.sh            # the cases
#   bash test-reap-orphan-provisioned.sh --mutate   # ... plus mutations that must each CONVICT the suite
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }

has() {  # has <fixed text> <haystack> -- no pipe, so no SIGPIPE under pipefail
  grep -qF -- "$1" <<<"$2"
}

# --- extraction: fail CLOSED. An empty or truncated function would make every "nothing uninstalled" case pass. ----
# Only its SHAPE is asserted here; what its branches do is the cases' job, so a roamd copy with the guard deleted
# reports FAIL e, not an extraction error.
TMP=$(mktemp -d); trap 'command rm -rf "$TMP"' EXIT
FN="$TMP/fn.sh"
sed -n '/^reap_orphan_provisioned() {$/,/^}$/p' "$SUT" > "$FN"
FNTEXT=$(cat "$FN")
if [ -z "$FNTEXT" ] || [ "$(head -1 "$FN")" != 'reap_orphan_provisioned() {' ] || [ "$(tail -1 "$FN")" != '}' ] \
   || ! has 'pm list packages -a -i' "$FNTEXT" || ! has 'pm uninstall' "$FNTEXT"; then
  echo "EXTRACTION FAILED -- reap_orphan_provisioned moved or changed shape in $SUT" >&2
  exit 2
fi

echo "reap_orphan_provisioned: $SUT"
SHELLS=""
for s in bash sh dash mksh; do
  if command -v "$s" >/dev/null 2>&1; then SHELLS="$SHELLS $s"
  elif [ "$s" = bash ]; then echo "bash is required" >&2; exit 2
  else echo "$s: absent on this host (skipped)"
  fi
done
SHELLS="${SHELLS# }"

# --- the stubs, POSIX only (they run under dash) ----------------------------------------------------------------
# pm: `list packages -a -i` answers $D/pmlist; `list packages -a -3 -i` answers $D/pmlist3 (absent -> nothing, rc 0),
# and when $D/fail3 exists it still prints $D/pmlist3 and returns 1 (a partial answer); `uninstall <pkg>` and `uninstall --user <n> <pkg>` append exactly that
# line to $D/calls (roamd sends pm's stdout to /dev/null, so the record goes to a file) and read their stdin to the
# end, as a call with no </dev/null would eat the rest of the function's package list. An uninstall of a package
# named on a line of $D/fail returns 1 (pm refused it), any other returns 0. dumpsys: `package <pkg>` appends <pkg> to
# $D/dumpsys.calls (NWP-20261229-09) and answers $D/dumpsys/<pkg> with `/` mapped to `_`; absent -> nothing; when
# $D/dfail/<pkg> exists it returns 1 after its answer (NWP-20261231-06). timeout: drops `-k 5 30`. Any other argv is recorded in $D/unexpected.
STUBS=$(cat <<'EOS'
pm() {
  if [ "$*" = "list packages -a -i" ]; then cat "$D/pmlist"
  elif [ "$*" = "list packages -a -3 -i" ]; then cat "$D/pmlist3" 2>/dev/null; [ ! -e "$D/fail3" ]
  elif [ "$1" = uninstall ] && [ $# = 2 ]; then cat >/dev/null; echo "uninstall $2" >> "$D/calls"
    if grep -qxF -- "$2" "$D/fail" 2>/dev/null; then return 1; fi
  elif [ "$1" = uninstall ] && [ "$2" = --user ] && [ $# = 4 ]; then cat >/dev/null; echo "uninstall --user $3 $4" >> "$D/calls"
    if grep -qxF -- "$4" "$D/fail" 2>/dev/null; then return 1; fi
  else echo "pm $*" >> "$D/unexpected"; return 1
  fi
}
dumpsys() {
  if [ "$1" = package ] && [ $# = 2 ]; then printf '%s\n' "$2" >> "$D/dumpsys.calls"; cat "$D/dumpsys/$(printf '%s' "$2" | tr / _)" 2>/dev/null
    [ ! -e "$D/dfail/$(printf '%s' "$2" | tr / _)" ]; return; fi
  echo "dumpsys $*" >> "$D/unexpected"; return 1
}
timeout() {
  if [ "$1 $2 $3" = "-k 5 30" ]; then shift 3; "$@"; else echo "timeout $*" >> "$D/unexpected"; return 1; fi
}
EOS
)

# --- fixture builders (bash side; $D is the current case's dir) --------------------------------------------------
KEEPDIR=user/com.nowhere.chooser/files
fx_pm() { printf 'package:%s  installer=%s\n' "$1" "$2" >> "$D/pmlist"; }   # <pkg> <installer>, the full list only
# <pkg> <installer>: a third-party package, in the full list AND the -3 list (NWP-20261231-06)
fx_pm3() { fx_pm "$1" "$2"; printf 'package:%s  installer=%s\n' "$1" "$2" >> "$D/pmlist3"; }
fx_dump() {  # <pkg> <codePath> [N:true|N:false ...]
  local p="$1" cp="$2" f u; shift 2
  f="$D/dumpsys/${p//\//_}"
  { printf 'Packages:\n  Package [%s] (1a2b3c):\n    userId=10123\n    codePath=%s\n    resourcePath=%s\n' "$p" "$cp" "$cp"
    for u in "$@"; do
      printf '    User %s: ceDataInode=1 installed=%s hidden=false suspended=false distractionFlags=0 stopped=false\n' "${u%%:*}" "${u#*:}"
    done; } > "$f"
}
# <pkg> [N:true|N:false ...]: a /data/app dump that declares a shared user id (NWP-20261231-06)
fx_dumpsh() {
  local p="$1"; shift
  fx_dump "$p" "$(dapp "$p")" "$@"
  printf '    sharedUser=SharedUserSetting{5e6f7a8 %s.shared/10123}\n' "$p" >> "$D/dumpsys/${p//\//_}"
}
fx_raw() { printf '%b' "$2" > "$D/dumpsys/${1//\//_}"; }   # <pkg> <dump text, printf %b> (NWP-20261229-09)
fx_manifest() { printf '%s\tv1\tabc123\n' "$1" >> "$D/manifest.tsv"; }
fx_apps_list() { printf '%s\n' "$1" >> "$D/$KEEPDIR/nowhere-apps.list"; }
fx_appkeep() { printf '%s\t1\t2026-10-11\n' "$1" >> "$D/$KEEPDIR/nowhere-appkeep"; }
fx_fail() { printf '%s\n' "$1" >> "$D/fail"; }   # pm refuses every uninstall of <pkg>
dapp() { printf '/data/app/~~x/%s-y' "$1"; }
# reapable <pkg> [users...] -- a chooser-installed /data/app package; with no user args, installed for user 0. A
# chooser install is a third-party app, so it is in the -3 list too (where the foreign arm must leave it).
reapable() { local p="$1"; shift; fx_pm3 "$p" com.nowhere.chooser; fx_dump "$p" "$(dapp "$p")" "${@:-0:true}"; }

RUID=11
CTRL=com.example.leak   # a user-0 leftover every case carries, so "nothing uninstalled" can never pass vacuously

# run <shell> <fn-file>: run the function once in a fresh process. Sets OUTRC, CALLS, LOGTXT, UNEXP, DCALLS (the
# dumpsys package calls, one name per line). Each run starts
# with no calls, no log and nothing unexpected; $D/state ($STATE, the per-boot tmpfs) is kept, so a second run is a
# second sign-in of the same boot. `reboot` empties it.
reboot() { command rm -rf "$D/state"; mkdir "$D/state"; }
run() {
  local sh="$1" fn="$2"
  command rm -f "$D/calls" "$D/log" "$D/unexpected" "$D/dumpsys.calls"
  { printf 'D=%s\nLOG=$D/log\nUSERDIR=$D/user\nSTATE=$D/state\n' "'$D'"
    printf '%s\n' "$STUBS"
    cat "$fn"
    printf 'reap_orphan_provisioned "$D/manifest.tsv" %s\n' "$RUID"
  } > "$D/run.sh"
  "$sh" "$D/run.sh" > "$D/out" 2>&1; OUTRC=$?
  CALLS=$(cat "$D/calls" 2>/dev/null); LOGTXT=$(cat "$D/log" 2>/dev/null); UNEXP=$(cat "$D/unexpected" 2>/dev/null)
  DCALLS=$(cat "$D/dumpsys.calls" 2>/dev/null)
  return 0
}

# suite <fn-file> [quiet] -> 0 iff every case behaved under every shell. Own counters, never touches globals.
suite() {
  local fn="$1" quiet="${2:-}" p=0 x=0 pre sh c lbl ctrl D OUTRC CALLS LOGTXT UNEXP DCALLS gl
  ok(){ p=$((p+1)); [ -n "$quiet" ] || printf '  ok    %s\n' "$1"; }
  no(){ x=$((x+1)); [ -n "$quiet" ] || printf '  FAIL  %s\n' "$1"; }

  # Android's grep and sed (toybox) have none of GNU's BRE extensions -- `\|`, `\+`, `\?` -- and a GNU runner
  # accepts them, so no case can see it. Lint the extracted code instead (comments excluded).
  gl=$(grep -E '(grep|sed) ' "$fn"); gl=$(grep -v '^ *#' <<<"$gl")
  if grep -qF -e '\|' -e '\+' -e '\?' <<<"$gl"; then no "a grep or sed uses a GNU-only BRE escape"
  else ok "no grep or sed uses a GNU-only BRE escape"; fi

  # expect <want-calls> -- the exact uninstall set, the shell's exit, and no unexpected stub call
  expect() {
    if [ "$OUTRC" = 0 ] && [ -z "$UNEXP" ] && [ "$CALLS" = "$1" ]; then return 0; fi
    no "$lbl: calls=[${CALLS//$'\n'/; }] want [${1//$'\n'/; }] rc=$OUTRC unexpected=[$UNEXP] out=[$(tr '\n' ' ' < "$D/out")]"
    return 1
  }
  # summary <reaped> <skipped_other> <mixed> <failed> <skipped_tried> <foreign> <foreign_shared> -- the run logged
  # exactly ONE line, the count line, with these counts, and no fixture package name appears anywhere in the log
  # (NWP-20261218-07). Every fixture name starts with com. and no other log text holds that, so the name check needs no
  # list. NWP-20261231-06: foreign= before the work id, foreign_shared= last, after the date.
  summary() {
    local want="[roamd] reap-orphan-provisioned reaped=$1 skipped_other=$2 mixed=$3 failed=$4 skipped_tried=$5 foreign=$6 (NWP-20261231-06) "
    local tail=" foreign_shared=$7"
    if [ -n "$LOGTXT" ] && [ "${LOGTXT#*$'\n'}" = "$LOGTXT" ] && [ "${LOGTXT#"$want"}" != "$LOGTXT" ] \
       && [ "${LOGTXT%"$tail"}" != "$LOGTXT" ]; then :
    else no "$lbl: log is not the one count line [$want...$tail]; log=[${LOGTXT//$'\n'/ | }]"; return 1; fi
    if has "com." "$LOGTXT"; then no "$lbl: the log names a package; log=[$LOGTXT]"; return 1; fi
    return 0
  }
  # the control's uninstall line, last in every case's pmlist
  ctrl="uninstall $CTRL"

  for sh in $SHELLS; do
    for c in a b c d e f g h i j k l m n o p q r s t u v w x y z xa xb xc xd xe xf xg xh xi xj; do
      D=$(mktemp -d -p "$TMP"); mkdir -p "$D/dumpsys" "$D/dfail" "$D/$KEEPDIR" "$D/state"
      case "$c" in
        a) lbl="a [$sh] a package in the keep-installed manifest is kept"
           reapable com.example.kept; fx_manifest com.example.kept; fx_manifest com.example.other ;;
        b) lbl="b [$sh] a package only in nowhere-apps.list is kept"
           reapable com.example.vpn; fx_apps_list com.example.other; fx_apps_list com.example.vpn ;;
        c) lbl="c [$sh] a package only in nowhere-appkeep (field 1 of a tab-separated line) is kept"
           reapable com.example.appkeep; fx_appkeep com.example.appkeep ;;
        d) lbl="d [$sh] a codePath under /product is never targeted"
           fx_pm com.example.bundled com.nowhere.chooser
           fx_dump com.example.bundled /product/app/Bundled 0:true ;;
        e) lbl="e [$sh] DIA-20260811-07: a FRESH profile (empty keep-set) leaves another profile's apps alone"
           reapable com.google.android.youtube 0:false 12:true
           reapable com.android.vending 12:true ;;
        f) lbl="f [$sh] a user-0 install is a leak and is reaped"
           reapable com.example.user0 0:true 12:false ;;
        g) lbl="g [$sh] an install for the roaming user outside its keep-set is reaped"
           reapable com.example.mine 0:false 11:true ;;
        h) lbl="h [$sh] a dangling record (installed for nobody) is reaped"
           fx_pm com.example.dangling com.nowhere.chooser; fx_dump com.example.dangling "$(dapp com.example.dangling)" ;;
        i) lbl="i [$sh] h59 #12: installed for user 0 AND another profile: only user 0's copy goes"
           reapable com.example.both 0:true 12:true ;;
        j) lbl="j [$sh] an other-installer package outside -3 is never touched"
           fx_pm com.example.store null; fx_dump com.example.store "$(dapp com.example.store)" 0:true ;;
        k) lbl="k [$sh] the keep-set match is whole-line: com.foo.bar kept does not keep com.foo"
           reapable com.foo; reapable com.foo.bar; fx_apps_list com.foo.bar ;;
        l) lbl="l [$sh] a malformed package name is never passed to pm"
           reapable com.example/evil ;;
        m) lbl="m [$sh] h59 #12: installed for the roaming user AND another profile: only the roaming user's copy goes"
           reapable com.example.mine2 11:true 12:true ;;
        n) lbl="n [$sh] h59 #12: user 0, the roaming user AND another profile: two per-user calls, user 0 first"
           reapable com.example.all 0:true 11:true 12:true ;;
        o) lbl="o [$sh] h59 #12: two other profiles: both kept, only user 0's copy goes"
           reapable com.example.two 0:true 12:true 13:true ;;
        p) lbl="p [$sh] NWP-20261218-07: a record installed for nobody that pm refused is not tried again this boot, once after a reboot"
           fx_pm com.example.stuck com.nowhere.chooser; fx_dump com.example.stuck "$(dapp com.example.stuck)"
           fx_fail com.example.stuck ;;
        q) lbl="q [$sh] NWP-20261218-07: a record removed with rc 0 and re-created by a later session is not tried again this boot, once after a reboot"
           fx_pm com.example.back com.nowhere.chooser; fx_dump com.example.back "$(dapp com.example.back)" ;;
        r) lbl="r [$sh] NWP-20261218-07: a name tried as a record for nobody that a later session installs for user 0 is reaped again"
           fx_pm com.example.again com.nowhere.chooser; fx_dump com.example.again "$(dapp com.example.again)" ;;
        s) lbl="s [$sh] NWP-20261218-07: every outcome in one run is counted, and no package is named"
           fx_pm com.example.stuck2 com.nowhere.chooser; fx_dump com.example.stuck2 "$(dapp com.example.stuck2)"
           fx_fail com.example.stuck2
           reapable com.example.theirs 12:true
           reapable com.example.mixfail 0:true 11:true 12:true; fx_fail com.example.mixfail ;;
        t) lbl="t [$sh] NWP-20261218-07: an empty enumeration still logs the count line, all zero"
           fx_pm com.example.store2 null; fx_dump com.example.store2 "$(dapp com.example.store2)" 0:true ;;
        # NWP-20261229-09: the keep-set is matched by `case`, still whole line and fixed string. com.a.bX is not kept by
        # com.a.b, com.c.d not by com.c.dX, and com.a.* (glob characters; the name guard admits them) not by com.a.b.
        u) lbl="u [$sh] NWP-20261229-09: the keep-set match is whole-line and fixed-string, also for a name holding glob characters"
           fx_apps_list com.a.b; fx_apps_list com.c.dX
           reapable com.a.b; reapable com.a.bX; reapable com.c.d; reapable 'com.a.*' ;;
        # NWP-20261229-09: one dumpsys per package that passes the name guard and the keep-set: four eligible ones (a
        # user-0 install, a record for nobody, another profile's app, a mixed one) and one outside /data/app; none for
        # the kept and the malformed one.
        v) lbl="v [$sh] NWP-20261229-09: one dumpsys per eligible package, none for a kept or malformed one"
           fx_apps_list com.example.kept
           reapable com.example.kept; reapable com.example/evil
           reapable com.example.u0 0:true
           fx_pm com.example.none com.nowhere.chooser; fx_dump com.example.none "$(dapp com.example.none)"
           reapable com.example.theirs 12:true
           reapable com.example.mix 0:true 12:true
           fx_pm com.example.bundled com.nowhere.chooser; fx_dump com.example.bundled /product/app/Bundled 0:true ;;
        # NWP-20261229-09: the dumps the one awk reads as the two seds did. The codePath is the text after the LAST
        # codePath= of the FIRST line holding one; a later codePath line does not count; a User line counts only with
        # installed=true.
        w) lbl="w [$sh] NWP-20261229-09: two codePath= on a line, a later codePath line and installed=false read as before"
           fx_pm com.w.last com.nowhere.chooser
           fx_raw com.w.last '  Package [com.w.last]:\n    codePath=/product/app/W legacy codePath=/data/app/~~a/com.w.last-1\n    User 0: ceDataInode=1 installed=true hidden=false\n'
           fx_pm com.w.first com.nowhere.chooser
           fx_raw com.w.first '  Package [com.w.first]:\n    codePath=/data/app/~~b/com.w.first-1 legacy codePath=/product/app/W2\n    User 0: ceDataInode=1 installed=true hidden=false\n'
           fx_pm com.w.line com.nowhere.chooser
           fx_raw com.w.line '  Package [com.w.line]:\n    codePath=/data/app/~~c/com.w.line-1\n    User 10: ceDataInode=1 installed=false hidden=false\n    User 0: ceDataInode=1 installed=true hidden=false\n  Hidden system packages:\n    codePath=/product/app/W3\n'
           fx_pm com.w.later com.nowhere.chooser
           fx_raw com.w.later '  Package [com.w.later]:\n    codePath=/product/app/W4\n    User 0: ceDataInode=1 installed=true hidden=false\n    codePath=/data/app/~~d/com.w.later-1\n'
           fx_pm com.w.theirs com.nowhere.chooser
           fx_raw com.w.theirs '  Package [com.w.theirs]:\n    codePath=/data/app/~~e/com.w.theirs-1\n    User 0: ceDataInode=1 installed=false hidden=false\n    User 12: ceDataInode=1 installed=true hidden=false\n' ;;
        # NWP-20261231-06, the foreign arm. A record "installed for no user" lists its users installed=false, as a
        # real dump does: a dump with no User line is UNREAD (xi).
        x) lbl="x [$sh] NWP-20261231-06: a foreign record installed for no user gets the USER_ALL call"
           fx_pm3 com.example.fnone com.android.vending; fx_dump com.example.fnone "$(dapp com.example.fnone)" 0:false 11:false ;;
        y) lbl="y [$sh] NWP-20261231-06: a foreign package installed for the roaming user only gets the USER_ALL call"
           fx_pm3 com.example.fmine com.android.vending; fx_dump com.example.fmine "$(dapp com.example.fmine)" 0:false 11:true ;;
        z) lbl="z [$sh] NWP-20261231-06: a foreign install for user 0, alone or with another user, stays"
           fx_pm3 com.example.f0 com.android.vending; fx_dump com.example.f0 "$(dapp com.example.f0)" 0:true
           fx_pm3 com.example.f012 com.android.vending; fx_dump com.example.f012 "$(dapp com.example.f012)" 0:true 12:true ;;
        xa) lbl="xa [$sh] NWP-20261231-06: a foreign install for user 0 and the roaming user: only --user $RUID, never --user 0"
           fx_pm3 com.example.f0r com.android.vending; fx_dump com.example.f0r "$(dapp com.example.f0r)" 0:true 11:true ;;
        xb) lbl="xb [$sh] NWP-20261231-06: a foreign install for the roaming user and another user: only --user $RUID"
           fx_pm3 com.example.fr12 com.android.vending; fx_dump com.example.fr12 "$(dapp com.example.fr12)" 11:true 12:true ;;
        # xc: store updates of bundled apps live in /data/app and are SYSTEM apps (Q156), so -3 never lists them.
        xc) lbl="xc [$sh] NWP-20261231-06: updated system apps (in /data/app, outside -3) get no call and no dumpsys"
           fx_pm com.example.webview com.android.vending; fx_dump com.example.webview "$(dapp com.example.webview)" 0:false 11:false
           fx_pm com.example.upd null; fx_dump com.example.upd "$(dapp com.example.upd)" 0:false 11:true ;;
        xd) lbl="xd [$sh] NWP-20261231-06: a foreign package in each keep-set source gets no call and no dumpsys"
           fx_pm3 com.example.fman com.android.vending; fx_dump com.example.fman "$(dapp com.example.fman)" 11:true; fx_manifest com.example.fman
           fx_pm3 com.example.flist null; fx_dump com.example.flist "$(dapp com.example.flist)" 11:true; fx_apps_list com.example.flist
           fx_pm3 com.example.fkeep com.android.vending; fx_dump com.example.fkeep "$(dapp com.example.fkeep)" 0:false; fx_appkeep com.example.fkeep ;;
        xe) lbl="xe [$sh] NWP-20261231-06: a foreign record for no user that pm refused is not tried again this boot, once after a reboot"
           fx_pm3 com.example.fstuck com.android.vending; fx_dump com.example.fstuck "$(dapp com.example.fstuck)" 0:false
           fx_fail com.example.fstuck ;;
        xf) lbl="xf [$sh] NWP-20261231-06: a failed -3 read feeds the foreign arm nothing and logs foreign=?"
           fx_pm3 com.example.fpart com.android.vending; fx_dump com.example.fpart "$(dapp com.example.fpart)" 0:false
           : > "$D/fail3" ;;
        # xg: every foreign outcome in one run, and a line of the -3 answer that is not a package: line. gtried is
        # already in the per-boot memory, as a record tried earlier this boot.
        xg) lbl="xg [$sh] NWP-20261231-06: every foreign outcome in one run is counted, no package is named, a non-package line is ignored"
           fx_pm3 com.example.gnone com.android.vending; fx_dump com.example.gnone "$(dapp com.example.gnone)" 0:false
           printf 'WARNING:  installer=com.android.vending\n' >> "$D/pmlist3"
           fx_pm3 com.example.gnull null; fx_dump com.example.gnull "$(dapp com.example.gnull)" 11:true; fx_fail com.example.gnull
           fx_pm3 com.example.g0 com.android.vending; fx_dump com.example.g0 "$(dapp com.example.g0)" 0:true
           fx_pm3 com.example.gmix com.android.vending; fx_dump com.example.gmix "$(dapp com.example.gmix)" 0:true 11:true
           fx_pm3 com.example.gshared com.android.vending; fx_dumpsh com.example.gshared 0:false
           fx_pm3 com.example.gtried com.android.vending; fx_dump com.example.gtried "$(dapp com.example.gtried)" 0:false
           printf 'com.example.gtried\n' > "$D/state/reap-orphan-provisioned.tried" ;;
        xh) lbl="xh [$sh] NWP-20261215-14: a foreign package that declares a shared user id stays, counted foreign_shared"
           fx_pm3 com.example.hnone com.android.vending; fx_dumpsh com.example.hnone 0:false 11:false
           fx_pm3 com.example.hmine com.android.vending; fx_dumpsh com.example.hmine 11:true
           fx_pm3 com.example.hmix com.android.vending; fx_dumpsh com.example.hmix 11:true 12:true ;;
        # xi: five unread dumps (dumpsys rc 1 with a whole-looking answer, DUMP TIMEOUT, no User line, no package block,
        # nothing), then a readable shared one (the count stays ?) and a readable removable one (still removed).
        xi) lbl="xi [$sh] NWP-20261231-06: an unread foreign dump permits no call and makes foreign_shared ?"
           fx_pm3 com.example.ifail com.android.vending; fx_dump com.example.ifail "$(dapp com.example.ifail)" 11:true
           : > "$D/dfail/com.example.ifail"
           fx_pm3 com.example.itime com.android.vending; fx_dump com.example.itime "$(dapp com.example.itime)" 11:true
           printf '*** SERVICE package DUMP TIMEOUT (10000ms) EXPIRED ***\n' >> "$D/dumpsys/com.example.itime"
           fx_pm3 com.example.inouser com.android.vending; fx_dump com.example.inouser "$(dapp com.example.inouser)"
           fx_pm3 com.example.inopkg com.android.vending
           fx_raw com.example.inopkg '    codePath=/data/app/~~i/com.example.inopkg-1\n    User 11: ceDataInode=1 installed=true hidden=false\n'
           fx_pm3 com.example.iempty com.android.vending
           fx_pm3 com.example.ishared com.android.vending; fx_dumpsh com.example.ishared 11:true
           fx_pm3 com.example.iok com.android.vending; fx_dump com.example.iok "$(dapp com.example.iok)" 11:true ;;
        xj) lbl="xj [$sh] NWP-20261231-06: a chooser package that declares a shared user id is reaped as before"
           fx_pm3 com.example.cshared com.nowhere.chooser; fx_dumpsh com.example.cshared 0:true ;;
      esac
      [ "$c" = t ] || reapable "$CTRL"
      run "$sh" "$fn"; pre=$((p + x))
      case "$c" in
        a|b|c|d|j|l) expect "$ctrl" && summary 1 0 0 0 0 0 0 && ok "$lbl" ;;
        e) expect "$ctrl" && summary 1 2 0 0 0 0 0 && ok "$lbl" ;;
        f) expect "uninstall com.example.user0"$'\n'"$ctrl" && summary 2 0 0 0 0 0 0 && ok "$lbl" ;;
        g) expect "uninstall com.example.mine"$'\n'"$ctrl" && summary 2 0 0 0 0 0 0 && ok "$lbl" ;;
        h) expect "uninstall com.example.dangling"$'\n'"$ctrl" && summary 2 0 0 0 0 0 0 && ok "$lbl" ;;
        i) expect "uninstall --user 0 com.example.both"$'\n'"$ctrl" && summary 1 0 1 0 0 0 0 && ok "$lbl" ;;
        k) expect "uninstall com.foo"$'\n'"$ctrl" && summary 2 0 0 0 0 0 0 && ok "$lbl" ;;
        m) expect "uninstall --user $RUID com.example.mine2"$'\n'"$ctrl" && summary 1 0 1 0 0 0 0 && ok "$lbl" ;;
        n) expect "uninstall --user 0 com.example.all"$'\n'"uninstall --user $RUID com.example.all"$'\n'"$ctrl" \
             && summary 1 0 1 0 0 0 0 && ok "$lbl" ;;
        o) expect "uninstall --user 0 com.example.two"$'\n'"$ctrl" && summary 1 0 1 0 0 0 0 && ok "$lbl" ;;
        # p: sign-in 1 tries it and pm refuses; the memory file is root-only; sign-in 2 (same boot) makes no call for
        # it; after a reboot sign-in 3 tries it once more. The user-0 control is not memory-eligible and goes every time.
        p) expect "uninstall com.example.stuck"$'\n'"$ctrl" && summary 1 0 0 1 0 0 0 \
             && { [ "$(stat -c %a "$D/state/reap-orphan-provisioned.tried" 2>/dev/null)" = 600 ] \
                  || { no "$lbl: the per-boot memory is not a mode-600 file"; false; }; } \
             && run "$sh" "$fn" && expect "$ctrl" && summary 1 0 0 0 1 0 0 \
             && reboot && run "$sh" "$fn" && expect "uninstall com.example.stuck"$'\n'"$ctrl" && summary 1 0 0 1 0 0 0 \
             && ok "$lbl" ;;
        # q: the re-creation path. installArchivedPlaceholder raises the record for a session's user and PM keeps it
        # across removeUser, so after each sign-out the stub's pmlist still lists it installed for nobody. pm removes it
        # with rc 0 at sign-in 1; the memory file holds its name; sign-in 2 sees the re-created record at the SAME
        # codePath and sign-in 3 at a NEW one, and neither makes a call for it; after a reboot sign-in 4 reaps it once.
        q) expect "uninstall com.example.back"$'\n'"$ctrl" && summary 2 0 0 0 0 0 0 \
             && { [ "$(cat "$D/state/reap-orphan-provisioned.tried" 2>/dev/null)" = com.example.back ] \
                  || { no "$lbl: the rc 0 call did not leave exactly its name in the per-boot memory"; false; }; } \
             && run "$sh" "$fn" && expect "$ctrl" && summary 1 0 0 0 1 0 0 \
             && fx_dump com.example.back "/data/app/~~z/com.example.back-w" \
             && run "$sh" "$fn" && expect "$ctrl" && summary 1 0 0 0 1 0 0 \
             && reboot && run "$sh" "$fn" && expect "uninstall com.example.back"$'\n'"$ctrl" && summary 2 0 0 0 0 0 0 \
             && ok "$lbl" ;;
        # r: the memory covers ONLY a record installed for no user. The name was tried as such at sign-in 1; a later
        # session installs it for user 0, and sign-in 2 still sends it the USER_ALL call (the breadth is unchanged).
        r) expect "uninstall com.example.again"$'\n'"$ctrl" && summary 2 0 0 0 0 0 0 \
             && fx_dump com.example.again "$(dapp com.example.again)" 0:true \
             && run "$sh" "$fn" && expect "uninstall com.example.again"$'\n'"$ctrl" && summary 2 0 0 0 0 0 0 && ok "$lbl" ;;
        # s: two failed per-user calls of one mixed package count failed once; a failed USER_ALL counts failed, not
        # reaped; the second sign-in of the boot skips the refused record and still tries the mixed one.
        s) expect "uninstall com.example.stuck2"$'\n'"uninstall --user 0 com.example.mixfail"$'\n'"uninstall --user $RUID com.example.mixfail"$'\n'"$ctrl" \
             && summary 1 1 1 2 0 0 0 \
             && run "$sh" "$fn" \
             && expect "uninstall --user 0 com.example.mixfail"$'\n'"uninstall --user $RUID com.example.mixfail"$'\n'"$ctrl" \
             && summary 1 1 1 1 1 0 0 && ok "$lbl" ;;
        t) expect "" && summary 0 0 0 0 0 0 0 && ok "$lbl" ;;
        u) expect "uninstall com.a.bX"$'\n'"uninstall com.c.d"$'\n'"uninstall com.a.*"$'\n'"$ctrl" && summary 4 0 0 0 0 0 0 && ok "$lbl" ;;
        v) expect "uninstall com.example.u0"$'\n'"uninstall com.example.none"$'\n'"uninstall --user 0 com.example.mix"$'\n'"$ctrl" \
             && summary 3 1 1 0 0 0 0 \
             && { [ "$DCALLS" = "com.example.u0"$'\n'"com.example.none"$'\n'"com.example.theirs"$'\n'"com.example.mix"$'\n'"com.example.bundled"$'\n'"$CTRL" ] \
                  || { no "$lbl: dumpsys calls [${DCALLS//$'\n'/; }], want one per eligible package and the bundled one"; false; }; } \
             && ok "$lbl" ;;
        # w: com.w.last (its line's last codePath= is /data/app) and com.w.line (the later /product line does not count)
        #    are reaped; com.w.first (last codePath= on its line is /product) and com.w.later (first codePath line is
        #    /product) are not; com.w.theirs (user 0 installed=false, user 12 true) is another profile's.
        w) expect "uninstall com.w.last"$'\n'"uninstall com.w.line"$'\n'"$ctrl" && summary 3 1 0 0 0 0 0 && ok "$lbl" ;;
        # NWP-20261231-06: the chooser lines come first, so the control's call precedes every foreign one.
        x) expect "$ctrl"$'\n'"uninstall com.example.fnone" && summary 2 0 0 0 0 1 0 && ok "$lbl" ;;
        y) expect "$ctrl"$'\n'"uninstall com.example.fmine" && summary 2 0 0 0 0 1 0 && ok "$lbl" ;;
        z) expect "$ctrl" && summary 1 2 0 0 0 0 0 && ok "$lbl" ;;
        xa) expect "$ctrl"$'\n'"uninstall --user $RUID com.example.f0r" && summary 1 0 1 0 0 1 0 && ok "$lbl" ;;
        xb) expect "$ctrl"$'\n'"uninstall --user $RUID com.example.fr12" && summary 1 0 1 0 0 1 0 && ok "$lbl" ;;
        xc|xd) expect "$ctrl" && summary 1 0 0 0 0 0 0 \
             && { [ "$DCALLS" = "$CTRL" ] || { no "$lbl: dumpsys calls [${DCALLS//$'\n'/; }], want the control's only"; false; }; } \
             && ok "$lbl" ;;
        xe) expect "$ctrl"$'\n'"uninstall com.example.fstuck" && summary 1 0 0 1 0 1 0 \
             && run "$sh" "$fn" && expect "$ctrl" && summary 1 0 0 0 1 0 0 \
             && reboot && run "$sh" "$fn" && expect "$ctrl"$'\n'"uninstall com.example.fstuck" && summary 1 0 0 1 0 1 0 \
             && ok "$lbl" ;;
        xf) expect "$ctrl" && summary 1 0 0 0 0 '?' '?' \
             && { [ "$DCALLS" = "$CTRL" ] || { no "$lbl: dumpsys calls [${DCALLS//$'\n'/; }], want the control's only"; false; }; } \
             && ok "$lbl" ;;
        xg) expect "$ctrl"$'\n'"uninstall com.example.gnone"$'\n'"uninstall com.example.gnull"$'\n'"uninstall --user $RUID com.example.gmix" \
             && summary 2 1 1 1 1 3 1 \
             && { [ "$DCALLS" = "$CTRL"$'\n'"com.example.gnone"$'\n'"com.example.gnull"$'\n'"com.example.g0"$'\n'"com.example.gmix"$'\n'"com.example.gshared"$'\n'"com.example.gtried" ] \
                  || { no "$lbl: dumpsys calls [${DCALLS//$'\n'/; }], want one per foreign package and none for the non-package line"; false; }; } \
             && ok "$lbl" ;;
        # xh: no call, no memory entry, and the same at the second sign-in of the boot.
        xh) expect "$ctrl" && summary 1 0 0 0 0 0 3 \
             && { [ ! -e "$D/state/reap-orphan-provisioned.tried" ] || { no "$lbl: a shared-user package reached the per-boot memory"; false; }; } \
             && run "$sh" "$fn" && expect "$ctrl" && summary 1 0 0 0 0 0 3 && ok "$lbl" ;;
        xi) expect "$ctrl"$'\n'"uninstall com.example.iok" && summary 2 0 0 0 0 1 '?' && ok "$lbl" ;;
        xj) expect "uninstall com.example.cshared"$'\n'"$ctrl" && summary 2 0 0 0 0 0 0 && ok "$lbl" ;;
      esac
      [ $((p + x)) != "$pre" ] || no "$lbl: the case reached no verdict (a step of its chain failed)"
      command rm -rf "$D"
    done
  done
  [ -n "$quiet" ] || printf '  -- %d ok, %d failed\n' "$p" "$x"
  [ "$x" -eq 0 ] && return 0 || return 1
}

echo "shells: $SHELLS (sh -> $(readlink -f "$(command -v sh)"))"
suite "$FN"; rc=$?
[ "$rc" = 0 ] || FAILED=1

if [ "$MUTATE" = yes ]; then
  echo
  echo "mutations of the extracted function (each must CONVICT):"
  mutate() {  # <label> <sed program>
    local label="$1" prog="$2" mf="$TMP/mutant.sh" r s
    if ! sed "$prog" "$FN" > "$mf"; then printf '  ERR   %-62s sed program failed\n' "$label"; MFAIL=1; return; fi
    if cmp -s "$FN" "$mf"; then printf '  SKIP  %-62s mutation was a NO-OP\n' "$label"; MFAIL=1; return; fi
    for s in $SHELLS; do
      "$s" -n "$mf" 2>/dev/null || { printf '  ERR   %-62s mutant does not parse under %s\n' "$label" "$s"; MFAIL=1; return; }
    done
    for s in $SHELLS; do
      ( SHELLS="$s"; suite "$mf" quiet >/dev/null 2>&1 ); r=$?
      case "$r" in
        0) printf '  XX    %-62s SURVIVED under %s\n' "$label" "$s"; MFAIL=1 ;;
        1) printf '  ok    %-62s CONVICTED under %s\n' "$label" "$s" ;;
        *) printf '  ERR   %-62s harness error under %s (rc=%s), not a conviction\n' "$label" "$s" "$r"; MFAIL=1 ;;
      esac
    done
  }
  # m1 deletes the four-line #647 guard (if / the SKIP count / continue / fi): the first `    fi` after its `if` is its own.
  mutate 'm1 the #647 guard is gone (DIA-20260811-07 again)'      '/^    if \[ "\$reap" != 1 \]; then$/,/^    fi$/d'
  mutate 'm2 a user-0 install no longer counts as a leak'          's/\[ "\$u" = 0 \]/[ "$u" = 99 ]/'
  mutate 'm3 the keep-set is ignored (also F5: xd, a shared line)'  '/^    case "\$_kw" in \*"\$_nl\$p\$_nl"\*) continue ;; esac/d'
  mutate 'm4 every codePath is reap-eligible'                      's@case "\$cp" in /data/app/\*) ;;@case "$cp" in *) ;;@'
  mutate 'm5 the keep-set match is a substring match'              's/case "\$_kw" in \*"\$_nl\$p\$_nl"\*)/case "$_kw" in *"$p"*)/'
  mutate 'm6 malformed package names reach pm'                     's@case "\$p" in ""|\*/\*|\*" "\*) continue;; esac@case "$p" in "") continue;; esac@'
  mutate 'm7 the mixed case is back to USER_ALL'                   's/^    if \[ -n "\$_others" \]; then$/    if false; then/'
  mutate 'm8 the --user 0 call is dropped'                         's/^\( *\)timeout -k 5 30 pm uninstall --user 0 .*/\1:/'
  mutate 'm9 the --user "$ruid" call is dropped'                   's/^\( *\)timeout -k 5 30 pm uninstall --user "\$ruid" .*/\1:/'
  # m10 re-anchored by NWP-20261231-06 to the same line, which now also reads the arm.
  mutate 'm10 _others counts user 0 too (f becomes per-user)'      's/^      if \[ "\$u" = 0 \] && \[ "\$_fa" = 0 \]; then _in0=1$/      if [ "$u" = 0 ] \&\& [ "$_fa" = 0 ]; then _in0=1; _others="${_others:+$_others }$u"/'
  mutate 'm11 the two per-user calls swap order'                   '/^      if \[ "\$_in0" = 1 \]; then$/,/^      fi$/{H;d;};/^      if \[ "\$_inr" = 1 \]; then$/,/^      fi$/{/^      fi$/{G;s/\n\n/\n/;};}'
  mutate 'm12 the --user 0 call loses its stdin redirect'          '/pm uninstall --user 0 /s@ </dev/null@@'
  mutate 'm13 the --user "$ruid" call loses its stdin redirect'    '/pm uninstall --user "\$ruid" /s@ </dev/null@@'
  # NWP-20261218-07. The cross-profile SKIP dropped is m1 above (case e convicts it).
  mutate 'm14 the per-boot memory is ignored (p, q, s; F6: xe)'  's/^      if grep -qxF -- "\$p" "\$_tried" 2>\/dev\/null; then$/      if false; then/'
  mutate 'm15 a package name is logged (summary, every case)'      '/; _rc=\$?$/a\    echo "[roamd] reap-orphan-provisioned $p (rc=$_rc)" >> "$LOG"'
  mutate 'm16 a record tried this boot is uninstalled again (p, q)' '/^        _nt=\$((_nt + 1))$/{n;d;}'
  mutate 'm17 the memory keys on name and codePath (q)'            's/grep -qxF -- "\$p" "\$_tried"/grep -qxF -- "$p $cp" "$_tried"/; s/printf '"'"'%s\\n'"'"' "\$p" >> "\$_tried"/printf '"'"'%s %s\\n'"'"' "$p" "$cp" >> "$_tried"/'
  mutate 'm18 a failed USER_ALL counts as reaped (p, s)'           's/^    if \[ "\$_rc" = 0 \]; then _nr=/    if true; then _nr=/'
  mutate 'm19 the summary line is gone (every case)'               '/reap-orphan-provisioned reaped=/d'
  mutate 'm20 only a failed call is remembered (q)'                '/^      ( umask 077; printf .*_tried/d; s/else _nf=\$((_nf + 1)); fi$/else _nf=$((_nf + 1)); [ -z "$inst" ] \&\& printf "%s\\n" "$p" >> "$_tried"; fi/'
  mutate 'm21 a user-0 record is remembered and skipped too (r)'   '/^    # NWP-20261218-07: a record installed for no user whose USER_ALL/,/^    if \[ -z "\$inst" \]; then$/s/^    if \[ -z "\$inst" \]; then$/    if true; then/'
  # NWP-20261229-09: one dumpsys per package, the keep-set match by `case`.
  mutate 'O1 the second dumpsys is back (v)'                       's/^    inst=\${_dp#\*"\$_nl"}$/&; inst=$(dumpsys package "$p" 2>\/dev\/null | sed -n '"'"'s\/^ *User \\([0-9][0-9]*\\): .*installed=true.*\/\\1\/p'"'"')/'
  mutate 'O2 the codePath is after the FIRST codePath= (w)'         's/sub(\/\.\*codePath=\/, "", s)/s = substr(s, index(s, "codePath=") + 9)/'
  mutate 'O3 the keep-set pattern leaves $p unquoted (u)'           's/case "\$_kw" in \*"\$_nl\$p\$_nl"\*)/case "$_kw" in *"$_nl"$p"$_nl"*)/'
  mutate 'O4 the users answer is dropped (e, i, m, n, o, w)'        's/^    inst=\${_dp#\*"\$_nl"}$/    inst=/'
  mutate 'O5 the keep-set match is a prefix match (u)'              's/case "\$_kw" in \*"\$_nl\$p\$_nl"\*)/case "$_kw" in *"$_nl$p"*)/'
  # NWP-20261231-06, the foreign arm. F5 (keep-set) and F6 (memory) are m3 and m14: the arm shares those lines.
  mutate 'F1 the foreign list without -3 (xc)'                     's/pm list packages -a -3 -i/pm list packages -a -i/'
  mutate 'F2 user 0 makes a foreign package reapable (z)'          's/{ { \[ "\$u" = 0 \] && \[ "\$_fa" = 0 \]; }/{ { [ "$u" = 0 ]; }/'
  mutate 'F3 a foreign 0+ruid package also gets --user 0 (xa)'     's/^      if \[ "\$_in0" = 1 \]; then$/      if [ "$_in0" = 1 ] || [ "$_fa" = 1 ]; then/'
  mutate 'F4 the foreign mixed case goes USER_ALL (xa, xb)'        's/^    if \[ -n "\$_others" \]; then$/    if [ -n "$_others" ] \&\& [ "$_fa" = 0 ]; then/'
  mutate 'F7a a failed -3 read still feeds the arm (xf)'           's/^    if \[ "\$_f3rc" = 0 \]; then$/    if true; then/'
  mutate 'F7b a failed -3 read logs foreign=0 (xf)'                "s/_nfo='?'; //"
  mutate 'F8 the complement filter dropped (a, every control)'     "s/ | grep -v 'installer=com.nowhere.chooser'//"
  mutate 'F9 the foreign enumeration is gone (x, y)'               's/^  _f3=\$(pm list packages -a -3 -i 2>\/dev\/null); _f3rc=\$?$/  _f3=; _f3rc=0/'
  mutate 'F10 a foreign package name is logged (x, xg)'            '/^    \[ "\$_fa" = 1 \] && _nfo=/a\    [ "$_fa" = 1 ] \&\& echo "[roamd] reap-orphan-provisioned foreign $p" >> "$LOG"'
  mutate 'F11 the package: filter dropped (xg)'                    "s/grep '^package:' <<EOF_ROP3 | /cat <<EOF_ROP3 | /"
  mutate 'F12 the foreign shared-user skip dropped (xh)'           's/^    if \[ "\$_fa" = 1 \] && \[ "\$_sh" = s \]; then$/    if false; then/'
  mutate 'F13 an unread foreign dump is read as safe (xi)'         "s/then _nsh='?'; continue; fi/then _nsh='?'; fi/"
  mutate 'F14 an unread foreign dump counts as zero (xi)'          "s/then _nsh='?'; continue; fi/then continue; fi/"
  mutate 'F15 the shared-user skip applies to chooser packages (xj)' 's/^    if \[ "\$_fa" = 1 \] && \[ "\$_sh" = s \]; then$/    if [ "$_sh" = s ]; then/'
  echo
  [ "${MFAIL:-0}" = 0 ] && echo "ALL MUTATIONS BEHAVED" || { echo "PROBLEM: a mutation did not behave"; FAILED=1; }
fi

exit "${FAILED:-0}"
