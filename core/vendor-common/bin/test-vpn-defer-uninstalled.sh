#!/usr/bin/env bash
# test-vpn-defer-uninstalled.sh [<nowhere_roamd.sh>] [--mutate] -- the always-on VPN of an app that is not installed, or
# whose data is not fetched yet, is DEFERRED at sign-in and applied after the app's install (NWP-20261211-06).
#
# WHY THIS IS COMMITTED. Since NWP-20261130-03 a sign-in parks no data for an Auto app that is not installed, and
# vpn_apply deferred only on a parked hold. So it tried the uninstalled VPN app, Android refused it 46 times, the daemon
# gave up, and no deferral was left for the per-package apply after the Auto sweep's install: the VPN stayed off until
# the user opened the app by hand (0.5.60, 2026-11-20, the backlog row 'An always-on VPN app that the Auto sweep
# installs gets its always-on VPN only at the next save or when it is opened, and saves are held for the whole sweep,
# so the VPN stays off for most of a sign-in').
#
# roamd's od_unf_path, vpn_app_waiting, vpn_choice, vpn_diag_note, vpn_apply, vpn_apply_choice, vpn_pick_consume,
# vpn_deferred_retry, the cutoff functions, bootwake_list, bootwake_vpnapp and the bootwake arm are extracted BY ANCHOR
# and run against a fake device: `pm`, `am`, `settings`, `cmd` and `app_process` (the helper) are stubbed and every
# call is recorded. The arm's /data paths are re-rooted under the case's root. Every case runs under each shell found
# (bash, dash, mksh, and sh when it is not one of them).
#
#   bash test-vpn-defer-uninstalled.sh                 # the cases
#   bash test-vpn-defer-uninstalled.sh --mutate        # ... plus mutations that the named assertion must convict
#   bash test-vpn-defer-uninstalled.sh <old roamd>     # the cases against another copy (a baseline must fail)
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }

# One root for every temp; nothing outlives the suite.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

# bash, dash and mksh run under their own names; sh only when it is not the same binary as one of them.
SHELLS=()
if [ -n "${ONLY_SHELL:-}" ]; then
  case "$ONLY_SHELL" in bash|sh|dash|mksh) ;; *) echo "FAIL  ONLY_SHELL=$ONLY_SHELL is not an available shell"; exit 2 ;; esac
  command -v "$ONLY_SHELL" >/dev/null 2>&1 || { echo "FAIL  ONLY_SHELL=$ONLY_SHELL is not an available shell"; exit 2; }
  SHELLS=("$ONLY_SHELL")
else
  for s in bash dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS+=("$s"); done
  if p=$(command -v sh 2>/dev/null); then
    r=$(readlink -f "$p"); dup=""
    for s in "${SHELLS[@]}"; do [ "$(readlink -f "$(command -v "$s")")" = "$r" ] && { dup=$s; break; }; done
    if [ -n "$dup" ]; then echo "skip shell sh: same binary as $dup"; else SHELLS+=(sh); fi
  fi
fi
[ "${#SHELLS[@]}" -gt 0 ] || { echo "FAIL  no shell found"; exit 2; }

PASS=0; FAIL=0; SH=all; SHP=""
ok(){ PASS=$((PASS+1)); printf '  ok    [%s] %s\n' "$SH" "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  [%s] %s\n' "$SH" "$1"; }

# --- extraction -----------------------------------------------------------------------------------------
# func <name>: one function, from its label to the first closing brace in column 0.
func() { awk -v l="$1() {" '$0==l{on=1} on{print} on&&/^}$/{exit}' "$SUT"; }
F=$(awk '/^CUTOFF_BUDGET=/{on=1} on{print} on&&/^cutoff_run\(\) \{/{last=1} last&&/^}$/{exit}' "$SUT")
L=$(func bootwake_list)
BV=$(func bootwake_vpnapp)
A=$(awk -v l="  bootwake)" '$0==l{on=1} on{print} on&&/^    ;;$/{exit}' "$SUT")
U=$(func od_unf_path)
VW=$(func vpn_app_waiting)
VC=$(func vpn_choice)
VD=$(func vpn_diag_note)
VA=$(func vpn_apply)
C=$(func vpn_apply_choice)
K=$(func vpn_pick_consume)
R=$(func vpn_deferred_retry)
T=$(grep -m1 -E '^VPN_APPLY_TRIES=' "$SUT")
ODH=$(grep -m1 -E '^ODHOLD=' "$SUT")
case "$F" in *'cutoff_run()'*) ;; *) echo "EXTRACTION FAILED: the cutoff functions in $SUT" >&2; exit 2 ;; esac
case "$L" in *'query-receivers'*) ;; *) echo "EXTRACTION FAILED: bootwake_list in $SUT" >&2; exit 2 ;; esac
case "$BV" in *'android.net.VpnService'*) ;; *) echo "EXTRACTION FAILED: bootwake_vpnapp in $SUT" >&2; exit 2 ;; esac
case "$A" in *'cutoff_run boot'*) ;; *) echo "EXTRACTION FAILED: the bootwake arm in $SUT" >&2; exit 2 ;; esac
case "$U" in *'unfetched.'*) ;; *) echo "EXTRACTION FAILED: od_unf_path in $SUT" >&2; exit 2 ;; esac
case "$VC" in *'nowhere-vpn-pick'*|*'vpnlockdown='*) ;; *) echo "EXTRACTION FAILED: vpn_choice in $SUT" >&2; exit 2 ;; esac
case "$VD" in *'.vpndiag.'*) ;; *) echo "EXTRACTION FAILED: vpn_diag_note in $SUT" >&2; exit 2 ;; esac
case "$VA" in *'OK DEFERRED'*) ;; *) echo "EXTRACTION FAILED: vpn_apply in $SUT" >&2; exit 2 ;; esac
case "$C" in *'np.VpnAlwaysOn'*) ;; *) echo "EXTRACTION FAILED: vpn_apply_choice in $SUT" >&2; exit 2 ;; esac
case "$K" in *'nowhere-vpn-pick'*) ;; *) echo "EXTRACTION FAILED: vpn_pick_consume in $SUT" >&2; exit 2 ;; esac
case "$R" in *'.vpndeferred'*) ;; *) echo "EXTRACTION FAILED: vpn_deferred_retry in $SUT" >&2; exit 2 ;; esac
[ -n "$T" ] || { echo "EXTRACTION FAILED: VPN_APPLY_TRIES= not found in $SUT" >&2; exit 2; }
[ -n "$ODH" ] || { echo "EXTRACTION FAILED: ODHOLD= not found in $SUT" >&2; exit 2; }
# A copy from before NWP-20261211-06 has no vpn_app_waiting: a baseline run stands in "installed and fetched", so the
# cases run there and fail on behaviour, never on extraction.
case "$VW" in
  *'.nowhere-odhold'*) ;;
  *) echo "baseline: $SUT has no vpn_app_waiting -- stubbed as installed and fetched"; VW='vpn_app_waiting(){ return 1; }' ;;
esac
RA=$(printf '%s\n' "$A" | sed -E 's#([" |])/data/#\1$ROOT/data/#g')
n=$(printf '%s\n' "$RA" | sed -E 's/(^|[[:space:]])#.*$//' | sed 's#\$ROOT/data/##g' | grep -cE '(^|[^[:alnum:]_])/data/')
[ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: the bootwake arm keeps $n absolute /data path(s) in live code" >&2; exit 2; }

# --- the fake device ------------------------------------------------------------------------------------
# POSIX stubs, run inside each case's run file under each shell. `_st_*` names never meet roamd's.
#   pm list packages --user U            -> `package:<name>` per $ROOT/pk/<name>, recorded in $ROOT/pmcalls; exits 1
#                                           (printing the list) if $ROOT/pmrc1; prints nothing if $ROOT/listfail
#   pm list packages --user U -U ...     -> cutoff_list's form, `package:<name> stopped=<s> uid:<n>`; nothing if listfail
#   pm query-receivers ... -a <ACTION>   -> $ROOT/rcv.BOOT for BOOT_COMPLETED, nothing else declares
#   pm query-services ...                -> $ROOT/svc (the VpnService components)
#   am broadcast -p <pkg> ...            -> recorded as `broadcast <pkg>`; `pm unstop` as `unstop <pkg>`
#   settings get --user U secure <key>   -> $ROOT/live/<key>, else null; prints nothing if $ROOT/setfail
#   app_process ... np.VpnAlwaysOn U P M -> recorded as `helper U P M`; writes the live settings as the framework does,
#                                           unless $ROOT/helperfail
STUBS=$(cat <<'EOF'
timeout(){ if [ "$1" = -k ]; then shift 3; else shift 1; fi; "$@"; }
pm(){
  case "$1 $2" in
    "list packages")
      if [ $# = 4 ]; then
        echo "pmlist $*" >> "$ROOT/pmcalls"
        [ -e "$ROOT/listfail" ] && return 0
        for _st_q in "$ROOT"/pk/*; do [ -e "$_st_q" ] && printf 'package:%s\n' "${_st_q##*/}"; done
        [ -e "$ROOT/pmrc1" ] && return 1
        return 0
      fi
      [ -e "$ROOT/listfail" ] && return 0
      for _st_q in "$ROOT"/pk/*; do [ -e "$_st_q" ] && printf 'package:%s stopped=%s uid:%s\n' "${_st_q##*/}" "$(cat "$_st_q")" 1010123; done ;;
    "query-receivers "*)
      case "$*" in *android.intent.action.BOOT_COMPLETED*) cat "$ROOT/rcv.BOOT" ;; *) echo 'No receivers found' ;; esac ;;
    "query-services "*) cat "$ROOT/svc" ;;
    "unstop "*) echo "unstop $4" >> "$ROOT/calls" ;;
    *) echo "unexpected pm $*" >> "$ROOT/calls" ;;
  esac
  return 0
}
am(){
  case "$1" in
    broadcast)
      shift; _st_p=""
      while [ $# -gt 0 ]; do case "$1" in -p) _st_p=$2; shift ;; esac; shift; done
      echo "broadcast $_st_p" >> "$ROOT/calls" ;;
    *) echo "unexpected am $*" >> "$ROOT/calls" ;;
  esac
  return 0
}
settings(){
  [ -e "$ROOT/setfail" ] && return 0
  if [ -s "$ROOT/live/$5" ]; then cat "$ROOT/live/$5"; else echo null; fi
  return 0
}
cmd(){ echo "cmd $*" >> "$ROOT/cmdcalls"; return 0; }
pkg_live_pids(){ :; }   # NWP-20261230-16: the bootwake process count; test-bootwake.sh runs the real one
app_process(){
  echo "helper $3 $4 $5" >> "$ROOT/calls"
  [ -e "$ROOT/helperfail" ] && return 0
  echo "$4" > "$ROOT/live/always_on_vpn_app"
  if [ "$5" = defer ]; then echo "$4" > "$ROOT/live/nowhere_vpn_lockdown_pending"; else echo 0 > "$ROOT/live/always_on_vpn_lockdown"; fi
  return 0
}
EOF
)
BODY=$(printf '%s\n' "$ODH" "$F" "$L" "$BV" "$U" "$VW" "$VC" "$VD" "$K" "$C" "$VA" "$T" "$R" 'umask 022' 'case "$op" in' "$RA" \
  '  vpnup) vpn_apply "$uid" > "$RES" ;;' \
  '  seal) vpn_deferred_retry "$uid" ;;' \
  '  why) VPN_DR_WHY=unset; vpn_deferred_retry "$uid" "$srcunit"; echo "$VPN_DR_WHY" > "$RES" ;;' \
  '  waitq) _st_o=$(vpn_app_waiting "$wuid" "$srcunit"); echo "$? [$_st_o]" > "$RES" ;;' \
  'esac')

VPN=com.vpn.tail
# session: user 10 with the profile's always-on VPN com.vpn.tail (lockdown 1, the last seal's capture). The chooser and
# com.other are installed; the VPN app's CE data dir exists (so a helper call is never blocked by a missing dir) but
# the app is NOT installed until `inst`. Both unfetched lists exist and are empty. com.vpn.tail declares a boot
# receiver and a VpnService.
session() {
  local d n
  d=$(mktemp -d -p "$W")
  mkdir -p "$d/pk" "$d/state/odfetch.10" "$d/live" "$d/data/user/10/com.nowhere.chooser/files" "$d/data/user/10/$VPN" \
    "$d/data/user/10/com.other" "$d/data/user_de/10" "$d/data/media/10/Android/data" "$d/data/media/10/Android/obb"
  for n in calls cmdcalls pmcalls log stderr vpn.jar state/odfetch.10/unfetched.ce state/odfetch.10/unfetched.de; do ( : > "$d/$n" ); done
  for n in com.nowhere.chooser com.other; do echo true > "$d/pk/$n"; done
  printf 'app=%s\nlockdown=1\n' "$VPN" > "$d/data/user/10/com.nowhere.chooser/files/nowhere-vpn"
  printf '%s\n' "  $VPN/.Boot" '  com.other/.Boot' > "$d/rcv.BOOT"
  printf '%s\n' "  $VPN/.TunService" > "$d/svc"
  printf '%s\n' "$d"
}
inst() { echo true > "$1/pk/$VPN"; }
# script <root> <op> <srcunit> [<wuid>]: one op over the device under "$SHP". RES lands in <root>/res, fresh each op.
script() {
  local d="$1" o="$2" s="$3" wu="${4:-10}"
  rm -f "$d/res"
  {
    printf "ROOT='%s'; uid=10; wuid='%s'; STATE=\"\$ROOT/state\"; RES=\"\$ROOT/res\"; LOG=\"\$ROOT/log\"; srcunit='%s'; op=%s\n" "$d" "$wu" "$s" "$o"
    printf "NOWHERE_CUTOFF_BUDGET=45; NOWHERE_CUTOFF_PAR=8; VPN_USER_ROOT=\"\$ROOT/data/user\"; VPN_USER_DE_ROOT=\"\$ROOT/data/user_de\"; NOWHERE_VPN_JAR=\"\$ROOT/vpn.jar\"\n"
    printf '%s\n' "$STUBS" "$BODY"
  } > "$d/run.sh" || return 2
  "$SHP" "$d/run.sh" >/dev/null 2>>"$d/stderr"
}
signin() { script "$1" vpnup ""; }
seal() { script "$1" seal ""; }
bootwake() { script "$1" bootwake "$2"; }
why() { script "$1" why "$2"; res "$1"; }
waitq() { script "$1" waitq "$2" "${3:-10}"; res "$1"; }
res() { cat "$1/res" 2>/dev/null; }
helpers() { grep -c '^helper ' "$1/calls"; }
has() { grep -qF -- "$2" "$1/log"; }
dline() { grep -m1 '^\[roamd\] always-on VPN deferred for user 10 ' "$1/log"; }
vline() { grep -m1 '^\[roamd\] bootwake user 10: one package is a VPN app: ' "$1/log"; }
rec() { cat "$1/state/.vpndeferred.10" 2>/dev/null; }
deferred() { [ -e "$1/state/.vpndeferred.10" ]; }
herr() { local e; e=$(grep -m1 -E 'not found|unbound variable|syntax error|bad substitution' "$1/stderr" 2>/dev/null); printf '%s' "$e"; }
GIVEUP='given up for this session'
ONINST="applied on install of $VPN for user 10"

cases() {
  local d e x i

  echo "== [$SH] sign-in =="
  d=$(session); signin "$d"
  [ -z "$(herr "$d")" ] || no "harness: $(herr "$d")"
  x=$(dline "$d")
  { [ "$(res "$d")" = "OK DEFERRED" ] && [ "$(rec "$d")" = "$VPN 1 capture" ] && [ "$(helpers "$d")" = 0 ] \
    && [ "$(cat "$d/state/.vpndiag.10" 2>/dev/null)" = "at=signin rc=deferred lock=1" ]; } \
    && ok "(U1) not installed: OK DEFERRED, the record holds '$VPN 1 capture', no helper, noted deferred" \
    || no "(U1) answer [$(res "$d")], record [$(rec "$d")], helpers $(helpers "$d"), note [$(cat "$d/state/.vpndiag.10" 2>/dev/null)]"
  case "$x" in
    *"[roamd] always-on VPN deferred for user 10 (from capture): the app is notinstalled -- applied when it is installed (NWP-20261211-06) "*)
      case "$x" in *"$VPN"*) no "(U1) the deferred line names the app [$x]" ;; *) ok "(U1) one line, code notinstalled, no package name" ;; esac ;;
    *) no "(U1) the deferred line [$x], log [$(cat "$d/log")]" ;;
  esac

  d=$(session); inst "$d"; echo "$VPN" > "$d/state/odfetch.10/unfetched.ce"; signin "$d"
  { [ "$(res "$d")" = "OK DEFERRED" ] && [ "$(rec "$d")" = "$VPN 1 capture" ] && [ "$(helpers "$d")" = 0 ] \
    && case "$(dline "$d")" in *"the app is unfetched -- "*) true ;; *) false ;; esac; } \
    && ok "(U2) installed, data still unfetched (unfetched.ce): OK DEFERRED, code unfetched, no helper" \
    || no "(U2) answer [$(res "$d")], helpers $(helpers "$d"), line [$(dline "$d")]"
  d=$(session); inst "$d"; printf 'com.a\n%s\ncom.b\n' "$VPN" > "$d/state/odfetch.10/unfetched.de"; signin "$d"
  { [ "$(res "$d")" = "OK DEFERRED" ] && [ "$(helpers "$d")" = 0 ] \
    && case "$(dline "$d")" in *"the app is unfetched -- "*) true ;; *) false ;; esac; } \
    && ok "(U2) installed, named in unfetched.de among others: OK DEFERRED, code unfetched" \
    || no "(U2) unfetched.de: answer [$(res "$d")], line [$(dline "$d")]"

  d=$(session); inst "$d"; signin "$d"
  { [ "$(res "$d")" = "OK APPLIED" ] && [ "$(helpers "$d")" = 1 ] && ! deferred "$d" && [ -z "$(dline "$d")" ]; } \
    && ok "(U3) installed and fetched: the helper runs once, OK APPLIED, no deferral" \
    || no "(U3) answer [$(res "$d")], helpers $(helpers "$d"), record [$(rec "$d")]"

  d=$(session); ( : > "$d/pmrc1" ); signin "$d"
  { [ "$(res "$d")" = "OK APPLIED" ] && [ "$(helpers "$d")" = 1 ] && ! deferred "$d" && [ -z "$(dline "$d")" ]; } \
    && ok "(U4) pm exits 1: the list is not read, the helper runs (today's path)" \
    || no "(U4) answer [$(res "$d")], helpers $(helpers "$d"), line [$(dline "$d")]"
  d=$(session); ( : > "$d/listfail" ); signin "$d"
  { [ "$(res "$d")" = "OK APPLIED" ] && [ "$(helpers "$d")" = 1 ] && [ -z "$(dline "$d")" ]; } \
    && ok "(U4) pm prints no package: line: unread, the helper runs" \
    || no "(U4) empty list: answer [$(res "$d")], helpers $(helpers "$d")"

  echo "== [$SH] the 0.5.60 sequence =="
  d=$(session); signin "$d"; x=$(res "$d")
  for i in 1 2 3 4 5 6 7; do seal "$d"; done
  { [ "$x" = "OK DEFERRED" ] && [ "$(helpers "$d")" = 0 ] && [ ! -e "$d/state/.vpnretry.10" ] && ! has "$d" "$GIVEUP" \
    && [ "$(rec "$d")" = "$VPN 1 capture" ]; } && e=yes || e=no
  inst "$d"; bootwake "$d" "$VPN"
  { [ "$e" = yes ] && [ "$(helpers "$d")" = 1 ] && [ "$(cat "$d/live/always_on_vpn_app")" = "$VPN" ] \
    && [ "$(cat "$d/live/nowhere_vpn_lockdown_pending" 2>/dev/null)" = "$VPN" ] && has "$d" "$ONINST" && ! deferred "$d" \
    && [ "$(res "$d")" = "BOOTWAKE 1 2" ]; } \
    && ok "(U5) not installed: 7 seals run no helper and count nothing; the app's install applies it once" \
    || no "(U5) waiting leg clean=$e; helpers $(helpers "$d"), live [$(cat "$d/live/always_on_vpn_app" 2>/dev/null)], record [$(rec "$d")], log [$(cat "$d/log")]"

  d=$(session); echo "$VPN" > "$d/state/odfetch.10/unfetched.ce"; signin "$d"
  case "$(dline "$d")" in *"the app is unfetched -- "*) e=yes ;; *) e=no ;; esac
  for i in 1 2 3 4 5 6 7; do seal "$d"; done
  { [ "$e" = yes ] && [ "$(helpers "$d")" = 0 ] && [ ! -e "$d/state/.vpnretry.10" ] && ! has "$d" "$GIVEUP"; } || e=no
  ( : > "$d/state/odfetch.10/unfetched.ce" ); mkdir -p "$d/data/user/10/com.nowhere.chooser/.nowhere-odhold/$VPN"
  for i in 1 2 3 4 5 6 7; do seal "$d"; done
  { [ "$e" = yes ] && [ "$(helpers "$d")" = 0 ] && [ ! -e "$d/state/.vpnretry.10" ] && ! has "$d" "$GIVEUP" && deferred "$d"; } || e=no
  inst "$d"; rmdir "$d/data/user/10/com.nowhere.chooser/.nowhere-odhold/$VPN"; bootwake "$d" "$VPN"
  { [ "$e" = yes ] && [ "$(helpers "$d")" = 1 ] && [ "$(cat "$d/live/always_on_vpn_app")" = "$VPN" ] && has "$d" "$ONINST" \
    && ! deferred "$d"; } \
    && ok "(U5b) stored data: unfetched, then held, 14 seals with no helper and no count; the install applies it once" \
    || no "(U5b) waiting legs clean=$e; helpers $(helpers "$d"), record [$(rec "$d")], log [$(cat "$d/log")]"

  d=$(session); signin "$d"; inst "$d"; ( : > "$d/listfail" ); bootwake "$d" "$VPN"
  { [ "$(res "$d")" = ERR-LIST ] && [ "$(helpers "$d")" = 1 ] && has "$d" "$ONINST" && ! deferred "$d" \
    && ! grep -q '^broadcast ' "$d/calls"; } \
    && ok "(U6) the package list is unreadable: ERR-LIST, no broadcast, and the deferred VPN still applies" \
    || no "(U6) reply [$(res "$d")], helpers $(helpers "$d"), record [$(rec "$d")], log [$(cat "$d/log")]"

  d=$(session); inst "$d"; bootwake "$d" "$VPN"; x=$(vline "$d")
  case "$x" in
    *"(NWP-20261205-16), deferred apply nodeferral "*)
      case "$x" in *"$VPN"*|*TunService*) no "(U7) the VPN line names the app [$x]" ;;
        *) ok "(U7) no deferral: the VPN line ends ', deferred apply nodeferral', no package name" ;; esac ;;
    *) no "(U7) VPN line [$x], log [$(cat "$d/log")], stderr [$(herr "$d")]" ;;
  esac

  echo "== [$SH] vpn_app_waiting =="
  d=$(session); inst "$d"; mkdir -p "$d/data/user_de/10/com.nowhere.chooser/.nowhere-odhold/$VPN"; x=$(waitq "$d" "$VPN")
  { [ "$x" = "0 [held]" ] && [ "$(grep -c . "$d/pmcalls")" = 0 ]; } \
    && ok "(U8) a DE-only hold: held, rc 0, no pm call" || no "(U8) answer [$x], pm calls $(grep -c . "$d/pmcalls")"
  d=$(session); mkdir -p "$d/data/user/10/com.nowhere.chooser/.nowhere-odhold/$VPN"; x=$(waitq "$d" "$VPN")
  [ "$x" = "0 [held]" ] && ok "(U9) a CE hold: held" || no "(U9) CE hold answer [$x]"
  d=$(session); inst "$d"; x=$(waitq "$d" "$VPN")
  [ "$x" = "1 []" ] && ok "(U9) installed and fetched: rc 1, nothing printed" || no "(U9) installed answer [$x]"
  d=$(session); echo true > "$d/pk/$VPN.beta"; x=$(waitq "$d" "$VPN")
  [ "$x" = "0 [notinstalled]" ] && ok "(U9) only $VPN.beta is listed: notinstalled (an exact match)" || no "(U9) prefix answer [$x]"
  d=$(session); inst "$d"; echo "$VPN.beta" > "$d/state/odfetch.10/unfetched.ce"; x=$(waitq "$d" "$VPN")
  [ "$x" = "1 []" ] && ok "(U9) the list names only $VPN.beta: not unfetched (an exact match)" || no "(U9) list prefix answer [$x]"
  d=$(session); inst "$d"; mkdir -p "$d/state/odfetch.99"; echo "$VPN" > "$d/state/odfetch.99/unfetched.ce"; x=$(waitq "$d" "$VPN" 10)
  { [ "$x" = "1 []" ] && x=$(waitq "$d" "$VPN" 99) && [ "$x" = "0 [unfetched]" ]; } \
    && ok "(U9) the lists are read for the <uid> argument, never the op's global uid" || no "(U9) uid isolation answer [$x]"

  echo "== [$SH] VPN_DR_WHY =="
  d=$(session); inst "$d"
  x=$(why "$d" "$VPN")
  [ "$x" = nodeferral ] && ok "(U10) no record: nodeferral" || no "(U10) nodeferral [$x]"
  echo 'bad!pkg 1 capture' > "$d/state/.vpndeferred.10"; x=$(why "$d" "$VPN")
  [ "$x" = badrecord ] && ok "(U10) a bad record: badrecord" || no "(U10) badrecord [$x]"
  echo "$VPN 1 capture" > "$d/state/.vpndeferred.10"; x=$(why "$d" com.other)
  [ "$x" = otherpkg ] && ok "(U10) another package: otherpkg" || no "(U10) otherpkg [$x]"
  ( : > "$d/setfail" ); x=$(why "$d" "$VPN"); rm -f "$d/setfail"
  [ "$x" = liveunread ] && ok "(U10) an unreadable setting: liveunread" || no "(U10) liveunread [$x]"
  mkdir -p "$d/data/user/10/com.nowhere.chooser/.nowhere-odhold/$VPN"; x=$(why "$d" "$VPN")
  rmdir "$d/data/user/10/com.nowhere.chooser/.nowhere-odhold/$VPN"
  [ "$x" = held ] && ok "(U10) a CE hold: held" || no "(U10) held [$x]"
  rm -f "$d/pk/$VPN"; x=$(why "$d" "$VPN"); inst "$d"
  { [ "$x" = waiting ] && [ ! -e "$d/state/.vpnretry.10" ]; } && ok "(U10) not installed: waiting, no try counted" || no "(U10) waiting [$x]"
  ( : > "$d/helperfail" ); x=$(why "$d" "$VPN")
  [ "$x" = notready ] && ok "(U10) a read-back miss: notready" || no "(U10) notready [$x]"
  echo 4 > "$d/state/.vpnretry.10"; x=$(why "$d" "$VPN"); rm -f "$d/helperfail"
  [ "$x" = gaveup ] && ok "(U10) the last try: gaveup" || no "(U10) gaveup [$x]"
  echo "$VPN 1 capture" > "$d/state/.vpndeferred.10"; x=$(why "$d" "$VPN")
  [ "$x" = applied ] && ok "(U10) the apply lands: applied" || no "(U10) applied [$x]"
  echo "$VPN 1 capture" > "$d/state/.vpndeferred.10"; rm -f "$d/vpn.jar"; x=$(why "$d" "$VPN")
  [ "$x" = other-ok ] && ok "(U10) no helper in the image: other-ok" || no "(U10) other-ok [$x]"
  ( : > "$d/vpn.jar" ); echo "$VPN 1 capture" > "$d/state/.vpndeferred.10"; echo com.user.vpn > "$d/live/always_on_vpn_app"
  x=$(why "$d" "$VPN")
  [ "$x" = dropped ] && ok "(U10) the user chose another VPN: dropped" || no "(U10) dropped [$x]"
}

# Parse first, then every case, under each shell.
printf '%s\n' "ROOT=/x; STATE=/x; RES=/x; LOG=/x; uid=10; wuid=10; srcunit=; op=x" "$STUBS" "$BODY" > "$W/parse.sh"
for SH in "${SHELLS[@]}"; do
  SHP=$(command -v "$SH")
  "$SHP" -n "$W/parse.sh" 2>/dev/null || { no "THE BLOCKS DO NOT PARSE under $SH"; exit 2; }
  cases
done
SH=all

if [ "$MUTATE" = yes ]; then
  command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
  echo
  echo "== mutations (each must be CONVICTED by its named assertion under every shell; the control must SURVIVE) =="
  M=$(mktemp -d -p "$W")
  # mk <label> <old> <new>: $M/m.sh is the script with the literal <old>, which must occur EXACTLY once, made <new>.
  mk(){
    cp "$SUT" "$M/m.sh" || { no "MUTATION BROKEN: $1: no copy"; return 1; }
    if ! MO="$2" MN="$3" perl -0pi -e 'BEGIN { $o = $ENV{MO}; $n = $ENV{MN} } $c = () = /\Q$o\E/g;
        die "matches $c times\n" unless $c == 1; s/\Q$o\E/$n/' "$M/m.sh" 2>"$M/err"; then
      no "MUTATION BROKEN: $1: $(cat "$M/err")"; return 1
    fi
    if cmp -s "$SUT" "$M/m.sh"; then no "MUTATION INERT: $1"; return 1; fi
    return 0
  }
  # mutate <assertion> <label> <old> <new>: convicted only when the re-run under EACH shell exits 1 with a FAIL line
  # for that shell carrying (<assertion>).
  mutate(){
    local id="$1" label="$2" s out rc ev
    mk "$label" "$3" "$4" || return
    for s in "${SHELLS[@]}"; do
      SH=$s
      out=$(ONLY_SHELL="$s" TMPDIR="$W" bash "$0" "$M/m.sh" 2>&1); rc=$?
      ev=$(printf '%s\n' "$out" | grep -F "  FAIL  [$s] ($id)" || true)
      if [ "$rc" = 0 ]; then no "NOT CONVICTED: $label -- the suite passes on broken code"
      elif [ "$rc" != 1 ]; then no "MUTANT BROKEN: $label (rc=$rc): $(printf '%s\n' "$out" | tail -1)"
      elif [ -z "$ev" ]; then no "UNPROVEN: $label -- rc 1 with no ($id) FAIL line under $s"
      else ok "convicted by ($id): $label"; fi
    done
    SH=all
  }
  # survive <label> <old> <new>: a change that alters no behaviour; the suite must still pass under each shell.
  survive(){
    local label="$1" s out rc
    mk "$label" "$2" "$3" || return
    for s in "${SHELLS[@]}"; do
      SH=$s
      out=$(ONLY_SHELL="$s" TMPDIR="$W" bash "$0" "$M/m.sh" 2>&1); rc=$?
      if [ "$rc" = 0 ]; then ok "control survives: $label"
      else no "CONTROL CONVICTED: $label (rc=$rc): $(printf '%s\n' "$out" | grep -m1 'FAIL')"; fi
    done
    SH=all
  }
  mutate U1 "Z1 vpn_apply's new deferral block is removed" 'if _vw=$(vpn_app_waiting "$_uid" "$_pkg"); then' 'if false; then'
  mutate U2 "Z2 the unfetched branch is removed" '"*) echo unfetched; return 0 ;; esac' '"*) : ;; esac'
  mutate U4 "Z3 an unreadable list is read as notinstalled" \
    '_wc=$(timeout -k 2 20 pm list packages --user "$_uid" </dev/null 2>/dev/null) || return 1' \
    '_wc=$(timeout -k 2 20 pm list packages --user "$_uid" </dev/null 2>/dev/null) || { echo notinstalled; return 0; }'
  mutate U5 "Z4 vpn_deferred_retry's wait is removed (not installed)" '  vpn_app_waiting "$_uid" "$_pkg" >/dev/null && return 0
' ''
  mutate U5b "Z4 vpn_deferred_retry's wait is removed (unfetched)" '  vpn_app_waiting "$_uid" "$_pkg" >/dev/null && return 0
' ''
  mutate U6 "Z5 the ERR-LIST branch's apply is removed" '[ -z "$srcunit" ] || vpn_deferred_retry "$uid" "$srcunit"   # NWP-20261211-06
' ''
  mutate U7 "Z6 the deferred apply token is removed from the VPN line" \
    'always-on VPN $_bva (NWP-20261205-16), deferred apply $_bdr' 'always-on VPN $_bva (NWP-20261205-16)'
  mutate U1 "Z7 the deferred line prints the package" 'the app is $_vw -- applied' 'the app $_pkg is $_vw -- applied'
  mutate U8 "Z8 the DE hold check is removed" '[ -d "${VPN_USER_DE_ROOT:-/data/user_de}/$_uid/' \
    '[ -d "${VPN_USER_DE_ROOT:-/data/user_de}/x/$_uid/'
  survive "a comment edit in vpn_app_waiting" '# ⚠ The package is compared here and never printed: only the code leaves this function.
vpn_app_waiting() {' '# ⚠ The package is compared here, and never printed: only the code leaves this function.
vpn_app_waiting() {'
  rm -rf "$M"
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
