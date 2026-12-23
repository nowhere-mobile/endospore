#!/usr/bin/env bash
# test-bootwake.sh [<nowhere_roamd.sh>] [--mutate] -- roamd's sign-in boot wake, the `bootwake` op (NWP-20261114-01).
#
# WHY THIS IS COMMITTED. At sign-in every restored app is still in Android's stopped state, so an app that asked to
# start at boot (a car key, a VPN, a clock's alarms) does nothing until it is opened. The decision
# (docs/product-decisions.md, 2026-10-24) sends LOCKED_BOOT_COMPLETED and BOOT_COMPLETED to every session package that
# declares a receiver for them, once its restore has landed. Each half fails SILENTLY: an op that sends nothing, sends
# to the wrong set, skips the unstop or sends before the data landed leaves no error anywhere.
#
# roamd's cutoff functions, bootwake_list and the bootwake arm are extracted BY ANCHOR and run against a fake device:
# one file per package holding its stopped flag, the two receiver queries as fixtures, `pm`, `am` and `timeout`
# stubbed over them, every call recorded in order. The arm's /data paths are re-rooted under the case's root. Every
# case runs under each shell found (bash, dash, mksh, and sh when it is not one of them).
#
#   bash test-bootwake.sh            # the cases
#   bash test-bootwake.sh --mutate   # ... plus mutations that must each CONVICT the suite under every shell
#
# NWP-20261128-37 (the B cases, N mutants): the log line also says how pm's receiver listing parsed.
# NWP-20261202-35 (the F cases, F-M mutants): the log line also counts the boot sends that finished delivery.
# NWP-20261205-16 (the V cases, V mutants): after an app's own restore, a VPN app gets one evidence line (boot receiver,
# always-on VPN, fixed tokens, no name). bootwake_vpnapp is extracted too; `pm query-services` answers from $ROOT/svc
# and `settings` from $ROOT/aov.
# NWP-20261210-16 (the R cases, R mutants): the log line also reads the stopped flags back after the pass, as counts.
# NWP-20261220-03 (the P cases, P mutants): a package the query leaves out (a receiver declared exported=false) is
# found in its own `dumpsys package` (stubbed: $ROOT/dump.<pkg>), from the -3 listing ($ROOT/third) or the srcunit.
# NWP-20270103-02 (P13-P18, P13M-P19M): that read also takes the package's `User <n>:` block for the session user: a
# package whose every matched boot receiver is in this user's disabledComponents is left out and counted; one in its
# enabledComponents is counted as enabled. The dump fixtures carry the block in Settings.dumpPackageLPr's form, read
# from AOSP source, not from a device.
# NWP-20261230-16 (the L cases, L-M mutants): after the pass the log line also counts the candidates with a process
# running for the user (a receiver that ran starts its app). The REAL pkg_live_pids is extracted, its /proc and
# /data/system/packages.list paths re-rooted under the case root (NWP-20270101-07: it reads each status, never pidof):
# $ROOT/packages.list gives each session app an id, $ROOT/proc/9 is the gate's own process (a readable app uid, as on
# any running phone), and the `am broadcast` stub writes $ROOT/proc/<pid>/status from $ROOT/spawn.<pkg> when that
# package is sent BOOT_COMPLETED (so a process exists only after its send). The harness adds one line at the helper's
# entry that records each read in $ROOT/plpreads. L10 and L-M5 (NWP-20270101-07): a read that answers `?` (the scan saw
# no app process) counts as unreadable, never as running.
# NWP-20261211-11 (the V12 NOSRC and V13 NOSRC cases, NOSRC mutants): kind `vpnonly` (an app that RESTORE-ODDATA answered
# `OK NOSRC` for) runs only the deferred always-on VPN apply and sends nothing. V12 NOSRC runs the REAL vpn_deferred_retry
# chain (vpn_apply_choice, vpn_pick_consume, vpn_diag_note, extracted too) with the helper, `cmd` and `settings` stubbed
# as test-vpn-apply-on-install.sh stubs them.
# NWP-20261230-02 (the K cases, K-M mutants): with NOWHERE_CONVERGE measure or 1 the pass appends the packages it sent the
# boot broadcasts to, one a line, to $STATE/restore-receipts/converge.woke (K1 all packages, K2 one package; K3 off
# writes nothing). K4 runs the convsettle arm, extracted by anchor too, with the agent a recording script: off answers
# OK OFF and runs nothing; on runs `converge-settle <name> <pass> <ce-dir> <de-dir>` bounded at 60 s and answers OK or
# ERR-SETTLE by its exit code, in one log line that names no package and no profile.
# NWP-20270101-03 (K5-K8, K-M7..K-M10): the convsettle arm writes the own list first (converge_own_prep, stubbed to
# append `own` to $ROOT/seq; the agent appends `agent`) when restore-receipts/converge.own is missing or empty, after
# the flag case and before the agent: K5 missing, K6 non-empty (agent only), K7 empty, K8 off (nothing at all).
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
# The cutoff functions run from CUTOFF_BUDGET= to the closing brace of cutoff_run; bootwake_list is its own function;
# an op arm runs from its label to the first line that is exactly "    ;;".
F=$(awk '/^CUTOFF_BUDGET=/{on=1} on{print} on&&/^cutoff_run\(\) \{/{last=1} last&&/^}$/{exit}' "$SUT")
L=$(awk '/^bootwake_list\(\) \{/{on=1} on{print} on&&/^}$/{exit}' "$SUT")
V=$(awk '/^bootwake_vpnapp\(\) \{/{on=1} on{print} on&&/^}$/{exit}' "$SUT")
A=$(awk -v l="  bootwake)" '$0==l{on=1} on{print} on&&/^    ;;$/{exit}' "$SUT")
CS=$(awk -v l="  convsettle)" '$0==l{on=1} on{print} on&&/^    ;;$/{exit}' "$SUT")   # NWP-20261230-02 (K4)
case "$CS" in *'converge-settle'*) ;; *) echo "EXTRACTION FAILED: the convsettle arm in $SUT" >&2; exit 2 ;; esac
ODH=$(grep -m1 -E '^ODHOLD=' "$SUT")
# NWP-20261230-16: the real pkg_live_pids, its /proc and packages.list paths re-rooted under the case root.
# NWP-20270101-07: one harness line after its opening records each read (`<pkg> res=yes|no`: whether $RES exists yet).
PLP0=$(awk '/^pkg_live_pids\(\) \{/{on=1} on{print} on&&/^}$/{exit}' "$SUT")
PLP=$(printf '%s\n' "$PLP0" | sed -e 's#/proc/#$ROOT/proc/#g' -e 's#/data/system/packages.list#$ROOT/packages.list#g' \
  -e '1a\
  if [ -e "$RES" ]; then echo "$1 res=yes" >> "$ROOT/plpreads"; else echo "$1 res=no" >> "$ROOT/plpreads"; fi')
# NWP-20261211-11: the real deferred-apply chain, for the V12 NOSRC case only.
fn() { awk -v l="$1() {" '$0==l{on=1} on{print} on&&/^}$/{exit}' "$SUT"; }
VC=$(fn vpn_apply_choice); VK=$(fn vpn_pick_consume); VR=$(fn vpn_deferred_retry); VDN=$(fn vpn_diag_note)
VT=$(grep -m1 -E '^VPN_APPLY_TRIES=' "$SUT")
case "$VC$VK$VR$VDN" in *'np.VpnAlwaysOn'*'nowhere-vpn-pick'*'.vpndeferred'*'.vpndiag.'*) ;;
  *) echo "EXTRACTION FAILED: the deferred VPN apply chain in $SUT" >&2; exit 2 ;; esac
[ -n "$VT" ] || { echo "EXTRACTION FAILED: VPN_APPLY_TRIES= not found in $SUT" >&2; exit 2; }
case "$F" in *'cutoff_run()'*) ;; *) echo "EXTRACTION FAILED: the cutoff functions in $SUT" >&2; exit 2 ;; esac
case "$A" in *'cutoff_run boot'*) ;; *) echo "EXTRACTION FAILED: the bootwake arm in $SUT" >&2; exit 2 ;; esac
case "$L" in *'query-receivers'*) ;; *) echo "EXTRACTION FAILED: bootwake_list in $SUT" >&2; exit 2 ;; esac
case "$V" in *'android.net.VpnService'*) ;; *) echo "EXTRACTION FAILED: bootwake_vpnapp in $SUT" >&2; exit 2 ;; esac
[ -n "$ODH" ] || { echo "EXTRACTION FAILED: ODHOLD= not found in $SUT" >&2; exit 2; }
case "$PLP0" in *'/data/system/packages.list'*'/proc/[0-9]*'*'done < "$_d/status"; } 2>/dev/null'*) ;; *) echo "EXTRACTION FAILED: pkg_live_pids in $SUT" >&2; exit 2 ;; esac
n=$(printf '%s\n' "$PLP" | sed -e 's#\$ROOT/proc/##g' -e 's#\$ROOT/packages.list##g' | grep -cE '/proc|/data/')
[ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: pkg_live_pids keeps $n /proc or /data path(s)" >&2; exit 2; }
# roamd's reap scrub (as test-stop-mediad-verify.sh reads it): B8 passes the bootwake line through it.
SCRUB=$(grep -m1 '^LOG_SCRUB_SED=' "$SUT")
[ -n "$SCRUB" ] || { echo "EXTRACTION FAILED: LOG_SCRUB_SED in $SUT" >&2; exit 2; }
eval "$SCRUB"
reroot() { printf '%s\n' "$1" | sed -E 's#([" |])/data/#\1$ROOT/data/#g'; }
nleft() { printf '%s\n' "$1" | sed -E 's/(^|[[:space:]])#.*$//' | sed 's#\$ROOT/data/##g' | grep -cE '(^|[^[:alnum:]_])/data/'; }
RA=$(reroot "$A")
n=$(printf '%s\n' "$RA" | grep -o '\$ROOT/data/' | grep -c .)
[ "$n" -ge 4 ] || { echo "RE-ROOT FAILED: the bootwake arm has $n rewritten paths, want >= 4" >&2; exit 2; }
n=$(nleft "$RA")
[ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: the bootwake arm keeps $n absolute /data path(s) in live code" >&2; exit 2; }

# --- the fake device ------------------------------------------------------------------------------------
# POSIX stubs, run inside each case's run file under each shell. `_st_*` names never meet roamd's.
#   pm list packages --user U -U --show-stopped        -> one line per $ROOT/pk/<name>; nothing if $ROOT/listfail, and
#                                                         nothing from the 2nd call on if $ROOT/listfail2. Each call
#                                                         also appends to $ROOT/lists whether $RES existed then.
#   pm query-receivers --user U ... -a <ACTION>        -> $ROOT/rcv.LOCKED or $ROOT/rcv.BOOT
#   pm unstop --user U <pkg>                           -> sets $ROOT/pk/<pkg> to false, unless $ROOT/nounstop.<pkg>
#   am broadcast --user U -p <pkg> ... -a <ACTION>     -> recorded; the scratch files' modes snapshotted; prints
#                                                         "Broadcast completed: result=0", or nothing when
#                                                         $ROOT/silent holds the line "<pkg> LOCKED" or "<pkg> BOOT"
#   pm query-services --user U ... -a <ACTION>         -> recorded with its flags; answers $ROOT/svc
#   settings ...                                       -> recorded; answers $ROOT/aov
#   date (no argument)                                 -> records in $ROOT/atline whether $RES exists yet
#   date +%s, when $ROOT/clock exists                  -> a fake clock: each call adds 5 to $ROOT/clock and prints it
#   pm list packages --user U -3                       -> $ROOT/third (NWP-20261220-03); recorded as `list3 user=U`,
#                                                         never in $ROOT/lists
#   dumpsys package <pkg>                              -> $ROOT/dump.<pkg> (nothing when absent), exit 0; exit 1 after
#                                                         the output when $ROOT/dumpfail.<pkg> exists; recorded as
#                                                         `dump <pkg>`. With $ROOT/dumpsleep it marks itself in
#                                                         $ROOT/inflight for 0.3 s and records the count it saw in
#                                                         $ROOT/maxin
#   am broadcast ... -a BOOT_COMPLETED -p <pkg>        -> also starts each `<pid> <full uid>` line of $ROOT/spawn.<pkg>:
#                                                         $ROOT/proc/<pid>/status naming <pkg> (a pid dir with no
#                                                         status when the uid is -) (NWP-20261230-16, NWP-20270101-07)
STUBS=$(cat <<'EOF'
# NWP-20261130-04: test-vpn-apply-on-install.sh runs the real one in this arm. Here it records its place (V11).
# NWP-20261211-06: it sets VPN_DR_WHY as the real one does; the VPN lines end with it (vp below).
vpn_deferred_retry(){ echo "vdr $1 $2" >> "$ROOT/calls"; VPN_DR_WHY=applied; }
# NWP-20261211-06 (merge with NWP-20261211-11): the real vpn_deferred_retry (V12) now asks vpn_app_waiting whether the app
# can take the apply; every case here has the app installed and fetched, so it answers "not waiting" (1). The real one
# reads `pm list packages` and the unfetched lists, which this fake device does not have.
vpn_app_waiting(){ return 1; }
settings(){ echo "settings $*" >> "$ROOT/calls"; cat "$ROOT/aov" 2>/dev/null; return 0; }
date(){
  if [ $# = 0 ]; then
    if [ -e "$RES" ]; then echo present >> "$ROOT/atline"; else echo absent >> "$ROOT/atline"; fi
  fi
  if [ "${1:-}" = +%s ] && [ -e "$ROOT/clock" ]; then
    _st_t=$(cat "$ROOT/clock"); _st_t=$((_st_t + 5)); echo "$_st_t" > "$ROOT/clock"; echo "$_st_t"; return 0
  fi
  command date "$@"
}
dumpsys(){
  [ "$1" = package ] || { echo "unexpected dumpsys $*" >> "$ROOT/calls"; return 0; }
  echo "dump $2" >> "$ROOT/calls"
  if [ -e "$ROOT/dumpsleep" ]; then
    : > "$ROOT/inflight/$2"; ls "$ROOT/inflight" | grep -c . >> "$ROOT/maxin"; sleep 0.3; rm -f "$ROOT/inflight/$2"
  fi
  [ -e "$ROOT/dump.$2" ] && cat "$ROOT/dump.$2"
  [ -e "$ROOT/dumpfail.$2" ] && return 1
  return 0
}
timeout(){ shift 3; echo "via-timeout $1 $2" >> "$ROOT/tcalls"; "$@"; }
pm(){
  case "$1" in
    list)
      if [ "${5:-}" = -3 ]; then echo "list3 user=$4" >> "$ROOT/calls"; cat "$ROOT/third" 2>/dev/null; return 0; fi
      echo "list user=$4" >> "$ROOT/calls"
      if [ -e "$RES" ]; then echo "list res=yes" >> "$ROOT/lists"; else echo "list res=no" >> "$ROOT/lists"; fi
      [ -e "$ROOT/listfail" ] && return 0
      _st_n=$(grep -c . "$ROOT/lists")
      [ -e "$ROOT/listfail2" ] && [ "$_st_n" -ge 2 ] && return 0   # the first call succeeds, the read-back fails
      for _st_q in "$ROOT"/pk/*; do printf 'package:%s stopped=%s uid:%s\n' "${_st_q##*/}" "$(cat "$_st_q")" 1010123; done ;;
    query-receivers)
      _st_u=""; _st_a=""; _st_c=no; _st_i=no; shift
      while [ $# -gt 0 ]; do
        case "$1" in --user) _st_u=$2; shift ;; -a) _st_a=$2; shift ;; --components) _st_c=yes ;; --include-stopped-packages) _st_i=yes ;; esac
        shift
      done
      echo "query user=$_st_u $_st_a components=$_st_c stopped=$_st_i" >> "$ROOT/calls"
      case "$_st_a" in
        android.intent.action.LOCKED_BOOT_COMPLETED) cat "$ROOT/rcv.LOCKED" ;;
        android.intent.action.BOOT_COMPLETED) cat "$ROOT/rcv.BOOT" ;;
      esac ;;
    query-services)
      _st_u=""; _st_a=""; _st_c=no; _st_i=no; shift
      while [ $# -gt 0 ]; do
        case "$1" in --user) _st_u=$2; shift ;; -a) _st_a=$2; shift ;; --components) _st_c=yes ;; --include-stopped-packages) _st_i=yes ;; esac
        shift
      done
      echo "svcquery user=$_st_u $_st_a components=$_st_c stopped=$_st_i" >> "$ROOT/calls"
      cat "$ROOT/svc" 2>/dev/null ;;
    unstop)
      echo "unstop $4 user=$3" >> "$ROOT/calls"
      [ -e "$ROOT/nounstop.$4" ] || { [ -e "$ROOT/pk/$4" ] && echo false > "$ROOT/pk/$4"; } ;;
    *) echo "unexpected pm $*" >> "$ROOT/calls" ;;
  esac
  return 0
}
am(){
  case "$1" in
    broadcast)
      _st_u=""; _st_p=""; _st_r=""; _st_a=""; _st_i=no; shift
      while [ $# -gt 0 ]; do
        case "$1" in --user) _st_u=$2; shift ;; -p) _st_p=$2; shift ;; --allow-fgs-start-reason) _st_r=$2; shift ;; -a) _st_a=$2; shift ;; --include-stopped-packages) _st_i=yes ;; esac
        shift
      done
      echo "broadcast $_st_p $_st_r $_st_a user=$_st_u stopped=$_st_i" >> "$ROOT/calls"
      # NWP-20261230-02: the woke list must not exist yet at any send of a fresh session (K1).
      [ -e "$STATE/restore-receipts/converge.woke" ] && echo "$_st_p" >> "$ROOT/wokeat"
      for _st_f in "$STATE"/.cutoff.10.bootwake*; do [ -e "$_st_f" ] && stat -c %a "$_st_f" >> "$ROOT/modes"; done
      # NWP-20261202-35: the token file's own mode at each send (none: it does not exist yet).
      if [ -e "$STATE/.cutoff.10.bootwake.out" ]; then stat -c %a "$STATE/.cutoff.10.bootwake.out" >> "$ROOT/omodes"
      else echo none >> "$ROOT/omodes"; fi
      _st_s=no; _st_k=other
      case "$_st_a" in android.intent.action.LOCKED_BOOT_COMPLETED) _st_k=LOCKED ;; android.intent.action.BOOT_COMPLETED) _st_k=BOOT ;; esac
      if [ -e "$ROOT/silent" ]; then
        while IFS= read -r _st_l; do [ "$_st_l" = "$_st_p $_st_k" ] && _st_s=yes; done < "$ROOT/silent"
      fi
      if [ "$_st_k" = BOOT ] && [ -e "$ROOT/spawn.$_st_p" ]; then
        while read -r _st_pid _st_uid; do
          mkdir -p "$ROOT/proc/$_st_pid"
          [ "$_st_uid" = - ] || printf 'Name:\t%s\nUid:\t%s\t%s\t%s\t%s\n' "$_st_p" "$_st_uid" "$_st_uid" "$_st_uid" "$_st_uid" > "$ROOT/proc/$_st_pid/status"
        done < "$ROOT/spawn.$_st_p"
      fi
      if [ "$_st_s" = no ]; then echo "Broadcasting: Intent { act=$_st_a }"; echo "Broadcast completed: result=0"; fi ;;
    *) echo "unexpected am $*" >> "$ROOT/calls" ;;
  esac
  return 0
}
EOF
)
# NWP-20270101-07: only an arm that calls pidof (the L-M1 mutant) gets a pidof, the device's: the pids whose status
# names the package, in every user.
case "$A" in *'pidof '*) STUBS="$STUBS
pidof(){ for _st_d in \"\$ROOT\"/proc/[0-9]*; do grep -qx \"Name:	\$1\" \"\$_st_d/status\" 2>/dev/null && printf '%s ' \"\${_st_d##*/}\"; done; echo; return 0; }" ;; esac
BODY=$(printf '%s\n' "$ODH" "$F" "$L" "$V" "$PLP" 'umask 022' 'case "$op" in' "$RA" 'esac')
# NWP-20261211-11: the V12 NOSRC body. The real chain comes after STUBS, so its vpn_deferred_retry replaces the recorder.
# Its stubs: `timeout` takes vpn_apply_choice's `timeout <s>` form too; `settings` answers $ROOT/live/<key> (null when empty) and records each read in calls; the helper records
# `helper U P M`, writes the live settings as the framework does, and records in $ROOT/atreply whether $RES exists yet.
VSTUBS=$(cat <<'EOF'
settings(){ echo "settings $*" >> "$ROOT/calls"; if [ -s "$ROOT/live/$5" ]; then cat "$ROOT/live/$5"; else echo null; fi; return 0; }
cmd(){ echo "cmd $*" >> "$ROOT/calls"; return 0; }
timeout(){ if [ "$1" = -k ]; then shift 3; echo "via-timeout $1 $2" >> "$ROOT/tcalls"; else shift 1; fi; "$@"; }
app_process(){
  echo "helper $3 $4 $5" >> "$ROOT/calls"
  if [ -e "$RES" ]; then echo present >> "$ROOT/atreply"; else echo absent >> "$ROOT/atreply"; fi
  echo "$4" > "$ROOT/live/always_on_vpn_app"
  if [ "$5" = defer ]; then echo "$4" > "$ROOT/live/nowhere_vpn_lockdown_pending"; else echo 0 > "$ROOT/live/always_on_vpn_lockdown"; fi
  return 0
}
EOF
)
BODYV=$(printf '%s\n' "$VSTUBS" "$VK" "$VC" "$VT" "$VDN" "$VR" "$BODY")

# The session of the cases. Declaring (7): android, com.car.key, com.clock, com.dup, com.nowhere.chooser, com.vpn.tail,
# com.held. Candidates (4): com.car.key, com.clock, com.dup, com.vpn.tail -- the chooser and the framework are fixed
# keeps and com.held's data is parked. Of those, stopped (3): com.car.key, com.clock, com.dup. com.plain declares neither.
DECL=7; CAND=4; UNST=3
NAMES="com.nowhere.chooser android com.car.key com.vpn.tail com.clock com.dup com.plain com.held"
session() {
  local d n
  d=$(mktemp -d -p "$W"); mkdir -p "$d/pk" "$d/state" "$d/data/user/10" "$d/data/user_de/10" "$d/data/media/10/Android/data" \
    "$d/data/media/10/Android/obb" "$d/inflight"
  ( : > "$d/calls" ); ( : > "$d/tcalls" ); ( : > "$d/log" ); ( : > "$d/lists" )
  for n in com.nowhere.chooser=false android=false com.car.key=true com.vpn.tail=false com.clock=true com.dup=true \
           com.plain=true com.held=true; do
    printf '%s\n' "${n#*=}" > "$d/pk/${n%%=*}"
  done
  # Lenient parse: a header, indents (blanks and a tab), a line with a blank in it, and a name that is not a plain one.
  printf '%s\n' 'Receivers:' '  android/com.android.server.BootReceiver' '  com.car.key/.LockedBootReceiver' \
    '    com.clock/com.clock.AlarmInit' '  com.dup/.A' '  com.dup/.B' '  -evil/.R' 'Receiver #0: com.plain/.X' > "$d/rcv.LOCKED"
  printf '%s\n' '  com.nowhere.chooser/.BootReceiver' '  com.car.key/.BootReceiver' '  com.vpn.tail/com.tailscale.ipn.StartVPNReceiver' \
    '  com.dup/.A' '  com.held/.Boot' '	com.dup/.C' > "$d/rcv.BOOT"
  mkdir -p "$d/data/user_de/10/com.nowhere.chooser/.nowhere-odhold/com.held"
  # NWP-20261205-16: the VpnService listing (an unknown header, com.vpn.tail and a VPN app outside the session) and
  # the always-on VPN setting. Every other srcunit reads `no` and writes no VPN line.
  printf '%s\n' 'Services:' '  com.vpn.tail/com.tailscale.ipn.IPNService' '  com.other.vpn/.V' > "$d/svc"
  printf '%s\n' com.vpn.tail > "$d/aov"
  # NWP-20261220-03: the third-party listing (pm list packages -3): the session's own apps. com.plain is the one the
  # queries do not list, so it is the one package-dump read of the standard session (it has no dump: it adds nothing).
  printf 'package:%s\n' com.car.key com.vpn.tail com.clock com.dup com.plain com.held > "$d/third"
  # NWP-20270101-07: the packages.list pkg_live_pids reads (app ids 10099 and 10123-10128), and the gate's own process in
  # user 0, the readable app uid a running phone always has. Without it every read would answer `?` (L10).
  printf '%s %s 0 /data/user/0/%s default:targetSdkVersion=34 3003\n' com.nowhere.chooser 10099 com.nowhere.chooser \
    com.car.key 10123 com.car.key com.vpn.tail 10124 com.vpn.tail com.clock 10125 com.clock com.dup 10126 com.dup \
    com.plain 10127 com.plain com.held 10128 com.held > "$d/packages.list"
  mkdir -p "$d/proc/9"
  printf 'Name:\t%s\nUid:\t%s\t%s\t%s\t%s\n' com.nowhere.chooser 10099 10099 10099 10099 > "$d/proc/9/status"
  printf '%s\n' "$d"
}
# run <root> [srcunit] [budget] [kind] [body]: the arm over the device, from <root>/run.sh under "$SHP". RES lands in
# <root>/res. kind is line 6 of the request (skind, empty by default); body is BODY unless given (NWP-20261211-11).
run() {
  local d="$1" s="${2:-}" b="${3:-45}" k="${4:-}" y="${5:-$BODY}"
  case "$s$b$k" in *"'"*) echo "run: a quote in the arguments" >&2; return 2 ;; esac
  {
    printf "ROOT='%s'; uid=10; STATE=\"\$ROOT/state\"; RES=\"\$ROOT/res\"; LOG=\"\$ROOT/log\"; srcunit='%s'; skind='%s'; op=bootwake\n" "$d" "$s" "$k"
    printf "NOWHERE_CUTOFF_BUDGET='%s'; NOWHERE_CUTOFF_PAR=8; ACCT_AUTH_PKG=com.google.android.gms\n" "$b"
    printf "VPN_USER_ROOT=\"\$ROOT/data/user\"; NOWHERE_VPN_JAR=\"\$ROOT/vpn.jar\"\n"
    # NWP-20261230-02: CV set (even empty) puts NOWHERE_CONVERGE in the run; unset leaves it out.
    [ -z "${CV+x}" ] || printf "NOWHERE_CONVERGE='%s'\n" "$CV"
    printf '%s\n' "$STUBS" "$y"
    # NWP-20261202-35: the arm clears CUTOFF_BOOTOUT, so the next op of the worker sends as cutoffwake does.
    printf '%s\n' 'printf '"'"'probe CUTOFF_BOOTOUT=[%s]\n'"'"' "${CUTOFF_BOOTOUT:-}" > "$ROOT/probe"'
  } > "$d/run.sh" || return 2
  "$SHP" "$d/run.sh" >/dev/null 2>>"$d/stderr"
}
res() { cat "$1/res" 2>/dev/null; }
has() { local c; c=$(grep -cxF -- "$2" "$1/calls"); [ "$c" -ge 1 ]; }
cnt() { grep -cxF -- "$2" "$1/calls"; }
lineno() { grep -nxF -- "$2" "$1/calls" | head -1 | cut -d: -f1; }
names() {   # names <root> <pkg>: how many unstop/broadcast calls name <pkg>
  awk -v p="$2" '($1=="unstop"||$1=="broadcast")&&$2==p{n++} END{print n+0}' "$1/calls"
}
sends() { awk '$1=="unstop"||$1=="broadcast"{n++} END{print n+0}' "$1/calls"; }
LB="android.intent.action.LOCKED_BOOT_COMPLETED"; BB="android.intent.action.BOOT_COMPLETED"
lk() { printf 'broadcast %s 202 %s user=10 stopped=yes' "$1" "$LB"; }
bt() { printf 'broadcast %s 200 %s user=10 stopped=yes' "$1" "$BB"; }
# NWP-20261128-37: the bootwake log line of a case, and the parse counts it must end with.
bwline() { grep -m1 '^\[roamd\] bootwake user 10: ' "$1/log"; }
# NWP-20261220-03: the private count follows, 0 unless a fourth argument is given.
# NWP-20270103-02: then the found ones' per-user state: <5> left out as disabled for this user, <6> of the found enabled
# for this user, each 0 unless given.
pl() { printf 'pm listed %s component line(s), %s no-receivers line(s), %s other line(s) (NWP-20261128-37), %s private receiver(s) found by the package dump (NWP-20261220-03), %s left out as disabled for this user, %s of the found enabled for this user (NWP-20270103-02)' "$1" "$2" "$3" "${4:-0}" "${5:-0}" "${6:-0}"; }
# fixtures <root> <LOCKED file> <BOOT file>: both receiver listings from files of the case (an empty file: no output).
# NWP-20261202-35: the clause of the sends that finished delivery.
sf() { printf 'sends finished: LOCKED_BOOT_COMPLETED %s of %s, BOOT_COMPLETED %s of %s (NWP-20261202-35)' "$1" "$3" "$2" "$3"; }
noout() { [ ! -e "$1/state/.cutoff.10.bootwake.out" ]; }
fixtures() { cp "$2" "$1/rcv.LOCKED" && cp "$3" "$1/rcv.BOOT"; }
noform() { [ ! -e "$1/state/.cutoff.10.bootwake.form" ]; }
# NWP-20261205-16: the VPN evidence lines of a case, and the tokens of the VPN-app line.
vline() { grep -m1 '^\[roamd\] bootwake user 10: one package is a VPN app: ' "$1/log"; }
uline() { grep -m1 '^\[roamd\] bootwake user 10: one package: VPN check unread ' "$1/log"; }
vlines() { grep -c 'NWP-20261205-16' "$1/log"; }
vp() { printf 'one package is a VPN app: boot receiver %s, always-on VPN %s (NWP-20261205-16), deferred apply applied' "$1" "$2"; }
oneline() { grep -c '^\[roamd\] bootwake user 10: one package: boot broadcasts sent to ' "$1/log"; }
# NWP-20261210-16: the stopped read-back clauses of the bootwake line.
rb() { printf 'after the pass %s of %s read stopped=false, %s still stopped, %s of %s declaring none still stopped (NWP-20261210-16)' "$@"; }
rb1() { printf 'after the pass %s of %s read stopped=false, %s still stopped (NWP-20261210-16)' "$@"; }
RBU='after the pass the stopped read-back was unreadable (NWP-20261210-16)'
# NWP-20261230-16: the process clause, and a process planted now (plant) or at the package's BOOT_COMPLETED send (spawn).
# A full uid is the Android user * 100000 + the app id; - plants a pid with no readable status.
# NWP-20270101-07: pf <running> <candidates> <not read> <unreadable>.
pf() { printf 'after the pass %s of %s had a process running, %s not read, %s unreadable (NWP-20261230-16, NWP-20270101-07)' "$@"; }
spawn() { printf '%s %s\n' "$3" "$4" >> "$1/spawn.$2"; }
plant() {
  mkdir -p "$1/proc/$3"
  [ "$4" = - ] || printf 'Name:\t%s\nUid:\t%s\t%s\t%s\t%s\n' "$2" "$4" "$4" "$4" "$4" > "$1/proc/$3/status"
}
herr() { local e; e=$(grep -m1 -E 'not found|unbound variable|syntax error|bad substitution' "$1/stderr" 2>/dev/null); printf '%s' "$e"; }

cases() {
  local d u a b k bad s line

  echo "== [$SH] the session, all packages =="
  d=$(session); ( : > "$d/state/.cutoff.10" ); echo com.plain > "$d/state/.cutoff.10.bootwake.u"; run "$d"
  [ -z "$(herr "$d")" ] || no "harness: $(herr "$d")"
  u=$(lineno "$d" "unstop com.car.key user=10"); a=$(lineno "$d" "$(lk com.car.key)"); b=$(lineno "$d" "$(bt com.car.key)")
  { [ -n "$u" ] && [ -n "$a" ] && [ -n "$b" ] && [ "$u" -lt "$a" ] && [ "$a" -lt "$b" ]; } \
    && ok "(a) a stopped declaring package: pm unstop, then LOCKED_BOOT_COMPLETED (202), then BOOT_COMPLETED (200), each -p with --include-stopped-packages" \
    || no "(a) com.car.key: unstop at [$u], LOCKED at [$a], BOOT at [$b]"
  [ "$(names "$d" com.plain)" = 0 ] && ok "(b) a package that declares neither gets no call" || no "(b) com.plain got $(names "$d" com.plain) call(s)"
  { has "$d" "$(lk com.vpn.tail)" && has "$d" "$(bt com.vpn.tail)" && [ "$(cnt "$d" "unstop com.vpn.tail user=10")" = 0 ]; } \
    && ok "(c) a declaring package that reads stopped=false gets both broadcasts and no unstop" \
    || no "(c) com.vpn.tail: $(names "$d" com.vpn.tail) call(s), unstops $(cnt "$d" "unstop com.vpn.tail user=10")"
  { has "$d" "$(lk com.clock)" && has "$d" "$(bt com.clock)"; } \
    && ok "(d) a package that declares only LOCKED_BOOT_COMPLETED is sent both" || no "(d) com.clock was not sent both broadcasts"
  { [ "$(cnt "$d" "$(lk com.dup)")" = 1 ] && [ "$(cnt "$d" "$(bt com.dup)")" = 1 ] && [ "$(cnt "$d" "unstop com.dup user=10")" = 1 ]; } \
    && ok "(e) a package listed more than once across the two queries is sent once" \
    || no "(e) com.dup: $(names "$d" com.dup) call(s)"
  bad=""; for k in com.nowhere.chooser android; do [ "$(names "$d" "$k")" = 0 ] || bad="$bad $k"; done
  [ -z "$bad" ] && ok "(k) the chooser and the framework, both declaring, are sent nothing" || no "(k) sent to a fixed keep:$bad"
  [ "$(names "$d" com.held)" = 0 ] && ok "(l) a declaring package with parked data (user_de hold) gets nothing" \
    || no "(l) com.held got $(names "$d" com.held) call(s)"
  line=$(grep -c '^\[roamd\] bootwake user 10: ' "$d/log")
  s="boot broadcasts sent to $CAND of $CAND package(s) ($UNST unstopped first, 1 skipped with parked data, $DECL declare a boot receiver) (NWP-20261114-01)"
  bad=""; for k in $NAMES -evil; do case "$(cat "$d/log")" in *"$k"*) bad="$bad $k" ;; esac; done
  { [ "$line" = 1 ] && grep -qF "$s" "$d/log" && [ -z "$bad" ]; } \
    && ok "(j) one log line, counts only: $s" || no "(j) log lines=$line, names:$bad, log [$(cat "$d/log")]"
  s=$(ls -A "$d/state" | grep '^\.cutoff\.10\.bootwake' | tr '\n' ' ')
  { [ -z "$s" ] && [ -e "$d/state/.cutoff.10" ]; } && ok "(m) no .cutoff.10.bootwake* file is left, and cutoffwake's record is untouched" \
    || no "(m) state holds [$(ls -A "$d/state" | tr '\n' ' ')]"
  [ "$(res "$d")" = "BOOTWAKE $CAND $DECL" ] && ok "(n) the answer: BOOTWAKE $CAND $DECL" || no "(n) the answer was [$(res "$d")]"
  { [ "$(stat -c %a "$d/res")" = 600 ] && [ -s "$d/modes" ] && [ -z "$(grep -vx 600 "$d/modes")" ]; } \
    && ok "(n) the answer and the scratch files are 0600 (umask 077)" \
    || no "(n) res mode $(stat -c %a "$d/res"), scratch modes [$(tr '\n' ' ' < "$d/modes" 2>/dev/null)]"
  { [ "$(grep -c '^query user=10 android.intent.action.\(LOCKED_\)\{0,1\}BOOT_COMPLETED components=yes stopped=yes$' "$d/calls")" = 2 ] \
    && [ "$(grep -c '^via-timeout pm query-receivers$' "$d/tcalls")" = 2 ] && [ "$(sends "$d")" = $((UNST + 2 * CAND)) ]; } \
    && ok "(n) two bounded receiver queries for user 10; $UNST unstops and $((2 * CAND)) broadcasts in all" \
    || no "(n) queries/sends: $(grep -c '^query' "$d/calls") / $(sends "$d")"
  { ! grep -q 'unexpected\|user=[^1]\|user=1[^0]' "$d/calls"; } && ok "(n) no unexpected call, every call names user 10" \
    || no "(n) $(grep 'unexpected\|user=[^1]\|user=1[^0]' "$d/calls" | head -2 | tr '\n' ' ')"

  echo "== [$SH] a spent budget =="
  d=$(session); run "$d" "" 0
  { [ "$(sends "$d")" = 0 ] && [ "$(res "$d")" = "BOOTWAKE 0 $DECL" ]; } \
    && ok "(f) NOWHERE_CUTOFF_BUDGET=0 starts no unstop and no broadcast: BOOTWAKE 0 $DECL" \
    || no "(f) $(sends "$d") call(s), answer [$(res "$d")]"

  echo "== [$SH] one package (srcunit) =="
  d=$(session); run "$d" com.car.key
  bad=$(awk '($1=="unstop"||$1=="broadcast")&&$2!="com.car.key"{print $2}' "$d/calls" | sort -u | tr '\n' ' ')
  { [ -z "$bad" ] && [ "$(sends "$d")" = 3 ] && [ "$(res "$d")" = "BOOTWAKE 1 $DECL" ]; } \
    && ok "(g) srcunit=com.car.key touches only that package: BOOTWAKE 1 $DECL" \
    || no "(g) srcunit=com.car.key sent to [$bad], $(sends "$d") call(s), answer [$(res "$d")]"
  s="one package: boot broadcasts sent to 1 of 1 (1 unstopped first, 0 skipped with parked data, $DECL declare a boot receiver)"
  bad=""; for k in $NAMES; do case "$(cat "$d/log")" in *"$k"*) bad="$bad $k" ;; esac; done
  { grep -qF "$s" "$d/log" && [ -z "$bad" ]; } && ok "(j) the one-package log line holds counts and no name" \
    || no "(j) one-package log [$(cat "$d/log")]"
  for k in com.plain android; do
    d=$(session); run "$d" "$k"
    { [ "$(sends "$d")" = 0 ] && [ "$(res "$d")" = "BOOTWAKE 0 $DECL" ]; } \
      && ok "(g) srcunit=$k is not a candidate: BOOTWAKE 0 $DECL, nothing sent" \
      || no "(g) srcunit=$k: $(sends "$d") call(s), answer [$(res "$d")]"
  done
  d=$(session); run "$d" com.held
  { [ "$(sends "$d")" = 0 ] && [ "$(res "$d")" = "BOOTWAKE 0 $DECL" ] && grep -qF "1 skipped with parked data" "$d/log"; } \
    && ok "(l) srcunit=com.held with parked data: nothing sent, BOOTWAKE 0 $DECL, 1 skipped with parked data" \
    || no "(l) srcunit=com.held: $(sends "$d") call(s), answer [$(res "$d")], log [$(cat "$d/log")]"
  s=$(ls -A "$d/state" | grep '^\.cutoff\.10\.bootwake' | tr '\n' ' ')
  [ -z "$s" ] && ok "(m) the one-package mode leaves no scratch file" || no "(m) left [$s]"

  echo "== [$SH] the refusals =="
  d=$(session); ( : > "$d/listfail" ); run "$d"
  { [ "$(res "$d")" = ERR-LIST ] && [ "$(sends "$d")" = 0 ] && ! grep -q '^query' "$d/calls"; } \
    && ok "(h) no package line: ERR-LIST, no query, no unstop, no broadcast" \
    || no "(h) answer [$(res "$d")], calls [$(tr '\n' ' ' < "$d/calls")]"
  for k in -evil a/b; do
    d=$(session); run "$d" "$k"
    { [ "$(res "$d")" = ERR-PKG ] && [ ! -s "$d/calls" ]; } && ok "(i) srcunit=$k: ERR-PKG, no call at all" \
      || no "(i) srcunit=$k: answer [$(res "$d")], calls [$(tr '\n' ' ' < "$d/calls")]"
  done

  # NWP-20261128-37: the line says how pm's receiver listing parsed, so a report tells no declared receiver from an
  # unknown output form and from an empty capture. Counts only, and the reap scrub leaves the line as it is.
  echo "== [$SH] how the receiver listing parsed (NWP-20261128-37) =="
  local fx BL S e
  fx=$(mktemp -d -p "$W")
  printf '%s\n' 'No receivers found' > "$fx/none"
  ( : > "$fx/empty" )
  printf '%s\n' 'Receiver #0:' '  priority=0 preferredOrder=0 match=0x108000' '  ActivityInfo:' \
    '    name=com.car.key.LockedBootReceiver' '    packageName=com.car.key' > "$fx/odd.L"
  printf '%s\n' 'Receiver #0:' '  priority=0 preferredOrder=0 match=0x108000' '  ActivityInfo:' \
    '    name=com.vpn.tail.StartVPNReceiver' '    packageName=com.vpn.tail' > "$fx/odd.B"

  d=$(session); run "$d"; BL=$(bwline "$d")
  # 5 + 6 component lines (com.dup 3 times, com.car.key twice: before the dedup), 3 other (the header, -evil, the
  # line with a blank); the answer still counts 7 declaring packages.
  case "$BL" in *"(NWP-20261114-01); $(pl 11 0 3); "*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ "$(res "$d")" = "BOOTWAKE $CAND $DECL" ]; } \
    && ok "(B1) component lines counted before the dedup: $(pl 11 0 3), BOOTWAKE $CAND $DECL" \
    || no "(B1) line [$BL], answer [$(res "$d")]"
  noform "$d" && ok "(B6) B1 leaves no .form file" || no "(B6) B1 left $(ls -Ad "$d/state/.cutoff.10.bootwake.form")"
  S=$(printf '%s\n' "$BL" | sed -E "$LOG_SCRUB_SED")
  case "$BL" in *"(NWP-20261128-37)"*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ "$S" = "$BL" ]; } && ok "(B8) the reap scrub leaves B1's line byte-identical" \
    || no "(B8) B1 line [$BL] scrubbed to [$S]"

  d=$(session); fixtures "$d" "$fx/none" "$fx/none"; run "$d"; BL=$(bwline "$d")
  case "$BL" in *"(NWP-20261114-01); $(pl 0 2 0); "*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ "$(res "$d")" = "BOOTWAKE 0 0" ] && [ "$(sends "$d")" = 0 ]; } \
    && ok "(B2) No receivers found twice: $(pl 0 2 0), BOOTWAKE 0 0, nothing sent" \
    || no "(B2) line [$BL], answer [$(res "$d")], $(sends "$d") call(s)"
  noform "$d" && ok "(B6) B2 leaves no .form file" || no "(B6) B2 left a .form file"
  S=$(printf '%s\n' "$BL" | sed -E "$LOG_SCRUB_SED")
  case "$BL" in *"(NWP-20261128-37)"*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ "$S" = "$BL" ]; } && ok "(B8) the reap scrub leaves B2's line byte-identical" \
    || no "(B8) B2 line [$BL] scrubbed to [$S]"

  d=$(session); fixtures "$d" "$fx/odd.L" "$fx/odd.B"; run "$d"; BL=$(bwline "$d")
  case "$BL" in *"(NWP-20261114-01); $(pl 0 0 10); "*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ "$(res "$d")" = "BOOTWAKE 0 0" ] && [ "$(sends "$d")" = 0 ]; } \
    && ok "(B3) an unknown listing form: $(pl 0 0 10), nothing sent" \
    || no "(B3) line [$BL], answer [$(res "$d")], $(sends "$d") call(s)"
  bad=""; for k in $NAMES -evil LockedBootReceiver StartVPNReceiver; do case "$(cat "$d/log")" in *"$k"*) bad="$bad $k" ;; esac; done
  [ -z "$bad" ] && ok "(B5) B3's log names no package or component" || no "(B5) B3's log names:$bad"
  noform "$d" && ok "(B6) B3 leaves no .form file" || no "(B6) B3 left a .form file"

  d=$(session); fixtures "$d" "$fx/empty" "$fx/empty"; run "$d"; BL=$(bwline "$d")
  case "$BL" in *"(NWP-20261114-01); $(pl 0 0 0); "*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ "$(res "$d")" = "BOOTWAKE 0 0" ]; } \
    && ok "(B7) pm printed nothing: $(pl 0 0 0), BOOTWAKE 0 0" || no "(B7) line [$BL], answer [$(res "$d")]"
  noform "$d" && ok "(B6) B7 leaves no .form file" || no "(B6) B7 left a .form file"

  d=$(session); run "$d" com.car.key
  noform "$d" && ok "(B6) the one-package mode leaves no .form file" || no "(B6) the one-package mode left a .form file"

  # B4: the form path is a directory; the op answers and sends as without it, and the line shows ? counts.
  d=$(session); mkdir "$d/state/.cutoff.10.bootwake.form"; run "$d"; BL=$(bwline "$d")
  case "$BL" in *"(NWP-20261114-01); $(pl '?' '?' '?' '?' '?' '?'); "*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ "$(res "$d")" = "BOOTWAKE $CAND $DECL" ] && [ "$(sends "$d")" = $((UNST + 2 * CAND)) ] \
    && [ -z "$(herr "$d")" ]; } \
    && ok "(B4) an unwritable form file: BOOTWAKE $CAND $DECL, $((UNST + 2 * CAND)) sends, $(pl '?' '?' '?' '?' '?' '?')" \
    || no "(B4) line [$BL], answer [$(res "$d")], $(sends "$d") call(s), stderr [$(herr "$d")]"
  s=$(ls -A "$d/state" | grep '^\.cutoff\.10\.bootwake' | tr '\n' ' ')
  { [ "$s" = ".cutoff.10.bootwake.form " ] && [ -d "$d/state/.cutoff.10.bootwake.form" ] \
    && [ -z "$(ls -A "$d/state/.cutoff.10.bootwake.form")" ]; } \
    && ok "(B6) B4 leaves only the planted directory, empty" || no "(B6) B4 state [$s]"
  bad=""; for k in $NAMES -evil; do case "$BL" in *"$k"*) bad="$bad $k" ;; esac; done
  [ -z "$bad" ] && ok "(B5) B4's line names no package" || no "(B5) B4's line names:$bad"

  # NWP-20261202-35: the line counts, per action, the boot sends whose `am broadcast` printed "Broadcast completed",
  # so a report tells a send that ran from one that timed out. Counts only, and the reap scrub keeps the line.
  echo "== [$SH] the sends that finished delivery (NWP-20261202-35) =="
  local ow
  d=$(session); run "$d"; BL=$(bwline "$d")
  case "$BL" in *"(NWP-20261114-01); $(pl 11 0 3); $(sf 4 4 4); after the pass "*) e=yes ;; *) e=no ;; esac
  [ "$e" = yes ] && ok "(F1) the standard session: ...; $(pl 11 0 3); $(sf 4 4 4); after the pass ..." || no "(F1) line [$BL]"
  [ "$(res "$d")" = "BOOTWAKE $CAND $DECL" ] && ok "(F7) F1's answer is unchanged: BOOTWAKE $CAND $DECL" \
    || no "(F7) F1's answer [$(res "$d")]"
  ow=$(grep -vx 600 "$d/omodes" 2>/dev/null)
  { [ -s "$d/omodes" ] && [ "$(grep -c . "$d/omodes")" = "$(grep -c '^broadcast ' "$d/calls")" ] && [ -z "$ow" ]; } \
    && ok "(F4) F1: the .out file exists at 0600 at every one of the $((2 * CAND)) sends" \
    || no "(F4) F1: .out modes at the sends [$(tr '\n' ' ' < "$d/omodes" 2>/dev/null)]"
  noout "$d" && ok "(F5) F1 leaves no .out file" || no "(F5) F1 left $(ls -Ad "$d/state/.cutoff.10.bootwake.out")"
  [ "$(cat "$d/probe" 2>/dev/null)" = "probe CUTOFF_BOOTOUT=[]" ] && ok "(F6) after the arm, CUTOFF_BOOTOUT is empty" \
    || no "(F6) after the arm: [$(cat "$d/probe" 2>/dev/null)]"
  S=$(printf '%s\n' "$BL" | sed -E "$LOG_SCRUB_SED")
  bad=""; for k in $NAMES -evil; do case "$(cat "$d/log")" in *"$k"*) bad="$bad $k" ;; esac; done
  { [ "$e" = yes ] && [ "$S" = "$BL" ] && [ -z "$bad" ]; } \
    && ok "(F8) the reap scrub leaves F1's line byte-identical, and the log names no package" \
    || no "(F8) F1 line [$BL] scrubbed to [$S], names:$bad"

  d=$(session); echo "com.clock BOOT" > "$d/silent"; run "$d"; BL=$(bwline "$d")
  case "$BL" in *"; $(sf 4 3 4); after the pass "*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ "$(res "$d")" = "BOOTWAKE $CAND $DECL" ]; } \
    && ok "(F2) one silent BOOT_COMPLETED send: $(sf 4 3 4), BOOTWAKE $CAND $DECL" \
    || no "(F2) line [$BL], answer [$(res "$d")]"
  S=$(printf '%s\n' "$BL" | sed -E "$LOG_SCRUB_SED")
  bad=""; for k in $NAMES -evil; do case "$(cat "$d/log")" in *"$k"*) bad="$bad $k" ;; esac; done
  { [ "$e" = yes ] && [ "$S" = "$BL" ] && [ -z "$bad" ]; } \
    && ok "(F8) the reap scrub leaves F2's line byte-identical, and the log names no package" \
    || no "(F8) F2 line [$BL] scrubbed to [$S], names:$bad"
  d=$(session); echo "com.car.key LOCKED" > "$d/silent"; run "$d"; BL=$(bwline "$d")
  case "$BL" in *"; $(sf 3 4 4); after the pass "*) e=yes ;; *) e=no ;; esac
  [ "$e" = yes ] && ok "(F2) one silent LOCKED_BOOT_COMPLETED send: $(sf 3 4 4)" || no "(F2) line [$BL]"

  d=$(session); run "$d" com.car.key; BL=$(bwline "$d")
  case "$BL" in *"; $(sf 1 1 1); after the pass "*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ "$(res "$d")" = "BOOTWAKE 1 $DECL" ]; } \
    && ok "(F3) the one-package pass: $(sf 1 1 1), BOOTWAKE 1 $DECL" || no "(F3) line [$BL], answer [$(res "$d")]"
  ow=$(grep -vx 600 "$d/omodes" 2>/dev/null)
  { [ "$(grep -c . "$d/omodes" 2>/dev/null)" = 2 ] && [ -z "$ow" ]; } \
    && ok "(F4) F3: the .out file exists at 0600 at both sends, the first one included" \
    || no "(F4) F3: .out modes at the sends [$(tr '\n' ' ' < "$d/omodes" 2>/dev/null)]"
  noout "$d" && ok "(F5) F3 leaves no .out file" || no "(F5) F3 left a .out file"

  d=$(session); ( : > "$d/listfail" ); run "$d"
  { noout "$d" && [ ! -s "$d/omodes" ] && [ "$(res "$d")" = ERR-LIST ]; } \
    && ok "(F5) the ERR-LIST branch never creates the .out file" || no "(F5) ERR-LIST: answer [$(res "$d")], .out or omodes present"
  d=$(session); run "$d" -evil
  { noout "$d" && [ "$(res "$d")" = ERR-PKG ]; } && ok "(F5) the ERR-PKG branch never creates the .out file" \
    || no "(F5) ERR-PKG: answer [$(res "$d")], .out present"

  # F9: the .out path is a directory. The create fails in its subshell; the op still answers and sends.
  d=$(session); mkdir "$d/state/.cutoff.10.bootwake.out"; run "$d"; BL=$(bwline "$d")
  case "$BL" in *"; $(sf '?' '?' 4); after the pass "*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ "$(res "$d")" = "BOOTWAKE $CAND $DECL" ] && [ "$(sends "$d")" = $((UNST + 2 * CAND)) ] \
    && [ -z "$(herr "$d")" ]; } \
    && ok "(F9) an unwritable .out file: BOOTWAKE $CAND $DECL, $((UNST + 2 * CAND)) sends, $(sf '?' '?' 4)" \
    || no "(F9) line [$BL], answer [$(res "$d")], $(sends "$d") call(s), stderr [$(herr "$d")]"
  { [ -d "$d/state/.cutoff.10.bootwake.out" ] && [ -z "$(ls -A "$d/state/.cutoff.10.bootwake.out")" ]; } \
    && ok "(F9) the planted directory is left as it was, empty" || no "(F9) the planted directory changed"
  # NWP-20261205-16: the Tailscale row's CLOSES WHEN forks on two facts. After an app's own restore a VPN app gets
  # one line with both, as fixed tokens, never a name.
  echo "== [$SH] the VPN evidence line (NWP-20261205-16) =="
  local VL="" x sq
  d=$(session); run "$d" com.vpn.tail; x=$(vline "$d"); VL="$VL$x
"
  { [ -n "$x" ] && case "$x" in *"$(vp yes this) "*) true ;; *) false ;; esac && [ "$(vlines "$d")" = 1 ] \
    && [ "$(res "$d")" = "BOOTWAKE 1 $DECL" ] && [ "$(oneline "$d")" = 1 ] && [ -z "$(herr "$d")" ]; } \
    && ok "(V1) a VPN app with a boot receiver, the always-on VPN: $(vp yes this); BOOTWAKE 1 $DECL and the line as before" \
    || no "(V1) VPN line [$x], $(vlines "$d") line(s), answer [$(res "$d")], log [$(cat "$d/log")], stderr [$(herr "$d")]"
  sq=$(grep '^svcquery' "$d/calls")
  { [ "$sq" = "svcquery user=10 android.net.VpnService components=yes stopped=yes" ] \
    && [ "$(grep -c '^via-timeout pm query-services$' "$d/tcalls")" = 1 ]; } \
    && ok "(V9) one bounded VpnService query: --user 10, --components, --include-stopped-packages, through timeout" \
    || no "(V9) queries [$sq], timeout calls [$(grep 'query-services' "$d/tcalls" | tr '\n' ' ')]"
  a=$(head -1 "$d/atline" 2>/dev/null)
  u=$(lineno "$d" "vdr 10 com.vpn.tail"); b=$(lineno "$d" "settings get --user 10 secure always_on_vpn_app")
  { [ "$a" = absent ] && [ -n "$u" ] && [ -n "$b" ] && [ "$u" -lt "$b" ]; } \
    && ok "(V11) the VPN line is written before the reply, and the always-on read comes after vpn_deferred_retry" \
    || no "(V11) at the VPN line the reply was [$a]; vpn_deferred_retry at [$u], the settings read at [$b]"

  d=$(session); grep -v 'com.vpn.tail' "$d/rcv.BOOT" > "$d/rcv.x"; mv "$d/rcv.x" "$d/rcv.BOOT"; echo null > "$d/aov"
  run "$d" com.vpn.tail; x=$(vline "$d"); VL="$VL$x
"
  case "$x" in *"$(vp no none) "*) ok "(V2) a VPN app with no boot receiver, no always-on VPN: $(vp no none)" ;;
    *) no "(V2) VPN line [$x]" ;; esac

  d=$(session); echo com.other.vpn > "$d/aov"; run "$d" com.vpn.tail; x=$(vline "$d"); VL="$VL$x
"
  case "$x" in *"$(vp yes another) "*) ok "(V3) another app is the always-on VPN: $(vp yes another)" ;;
    *) no "(V3) VPN line [$x]" ;; esac

  for k in empty 'bad name!'; do
    d=$(session); if [ "$k" = empty ]; then ( : > "$d/aov" ); else printf '%s\n' "$k" > "$d/aov"; fi
    run "$d" com.vpn.tail; x=$(vline "$d"); VL="$VL$x
"
    case "$x" in *"$(vp yes unread) "*) ok "(V4) the always-on setting reads [$k]: $(vp yes unread)" ;;
      *) no "(V4) aov [$k]: VPN line [$x]" ;; esac
  done

  d=$(session); ( : > "$d/rcv.LOCKED" ); ( : > "$d/rcv.BOOT" ); run "$d" com.vpn.tail; x=$(vline "$d"); VL="$VL$x
"
  case "$x" in *"$(vp unread this) "*) ok "(V4b) the receiver listing printed nothing: $(vp unread this)" ;;
    *) no "(V4b) VPN line [$x]" ;; esac

  d=$(session); run "$d" com.car.key; x="$(vline "$d")$(uline "$d")"
  { [ -z "$x" ] && [ "$(grep -c '^svcquery' "$d/calls")" = 1 ] && [ "$(res "$d")" = "BOOTWAKE 1 $DECL" ] \
    && [ "$(oneline "$d")" = 1 ] && [ "$(vlines "$d")" = 0 ]; } \
    && ok "(V5) a package that is not a VPN app: the check runs, no VPN line, BOOTWAKE 1 $DECL and the line as before" \
    || no "(V5) VPN lines [$x], $(grep -c '^svcquery' "$d/calls") query(ies), answer [$(res "$d")], log [$(cat "$d/log")]"

  d=$(session); ( : > "$d/svc" ); run "$d" com.vpn.tail; x=$(uline "$d"); VL="$VL$x
"
  { [ -n "$x" ] && [ -z "$(vline "$d")" ] && [ "$(vlines "$d")" = 1 ] && ! grep -q '^settings' "$d/calls" \
    && [ "$(res "$d")" = "BOOTWAKE 1 $DECL" ]; } \
    && ok "(V6) an empty VpnService capture: the VPN check unread line, no settings read" \
    || no "(V6) unread line [$x], log [$(cat "$d/log")], settings reads $(grep -c '^settings' "$d/calls")"

  d=$(session); printf '%s\n' 'No services found' > "$d/svc"; run "$d" com.vpn.tail
  { [ "$(vlines "$d")" = 0 ] && [ "$(grep -c '^svcquery' "$d/calls")" = 1 ] && [ "$(oneline "$d")" = 1 ]; } \
    && ok "(V7) No services found: the check runs, no VPN line" \
    || no "(V7) $(vlines "$d") VPN line(s), $(grep -c '^svcquery' "$d/calls") query(ies), log [$(cat "$d/log")]"

  d=$(session); run "$d"
  { [ "$(grep -c '^svcquery' "$d/calls")" = 0 ] && ! grep -q '^settings' "$d/calls" && [ "$(vlines "$d")" = 0 ] \
    && [ -n "$(printf '%s' "$VL" | grep -F "$(vp yes this)")" ]; } \
    && ok "(V8) the all-package pass: no VpnService query, no settings read, no VPN line (V1 wrote one)" \
    || no "(V8) $(grep -c '^svcquery' "$d/calls") query(ies), $(grep -c '^settings' "$d/calls") settings read(s), $(vlines "$d") VPN line(s)"

  d=$(session); printf '%s\n' '  com.held/.V' >> "$d/svc"; echo com.held > "$d/aov"; run "$d" com.held; x=$(vline "$d"); VL="$VL$x
"
  case "$x" in *"$(vp yes this) "*) ok "(V12) a VPN app with parked data (sent nothing) still reads its receiver: $(vp yes this)" ;;
    *) no "(V12) VPN line [$x]" ;; esac

  bad=""; for k in $NAMES com.other.vpn IPNService tailscale; do case "$VL" in *"$k"*) bad="$bad $k" ;; esac; done
  { [ -z "$bad" ] && [ -n "$(printf '%s' "$VL" | grep -F "$(vp yes this)")" ] \
    && [ -n "$(printf '%s' "$VL" | grep -F 'VPN check unread')" ]; } \
    && ok "(V10) neither VPN line names a package or a component" || no "(V10) the VPN lines name:$bad [$VL]"

  # NWP-20261210-16: after the pass the line reads the stopped flags back, as counts, before the reply. It is the
  # stopped half of the backlog row's handset proof: a declaring app reads stopped=false, one that declares neither
  # stays stopped=true. com.plain declares neither and stays true in the standard session.
  echo "== [$SH] the stopped read-back (NWP-20261210-16) =="
  local want ln ll lb r
  for r in R1 R2 R3 R4; do
    d=$(session)
    case "$r" in
      R1) run "$d"; want="(NWP-20261202-35); $(rb 4 4 0 1 1); $(pf 0 4 0 0) "; s="BOOTWAKE $CAND $DECL" ;;
      R2) ( : > "$d/nounstop.com.clock" ); run "$d"; want="(NWP-20261202-35); $(rb 3 4 1 1 1); $(pf 0 4 0 0) "; s="BOOTWAKE $CAND $DECL" ;;
      R3) run "$d" com.car.key; want="(NWP-20261202-35); $(rb1 1 1 0); $(pf 0 1 0 0) "; s="BOOTWAKE 1 $DECL" ;;
      R4) ( : > "$d/listfail2" ); run "$d"; want="(NWP-20261202-35); $RBU; $(pf 0 4 0 0) "; s="BOOTWAKE $CAND $DECL" ;;
    esac
    BL=$(bwline "$d")
    case "$BL" in *"$want"*) e=yes ;; *) e=no ;; esac
    case "$r:$BL" in R3:*"declaring none"*) e=no ;; esac
    [ "$e" = yes ] && ok "($r) the line reads [$want]" || no "($r) want [$want] in line [$BL]"
    k=$((UNST + 2 * CAND)); [ "$r" != R3 ] || k=3
    [ "$(sends "$d")" = "$k" ] && ok "($r) the sends are unchanged: $k" || no "($r) $(sends "$d") send(s), want $k"
    ln=$(grep -c . "$d/lists")
    { [ "$(res "$d")" = "$s" ] && [ "$ln" = 2 ]; } && ok "(R5) $r: the reply is $s, and the read-back ran (2 list calls)" \
      || no "(R5) $r: answer [$(res "$d")], $ln list call(s)"
    if [ "$r" != R2 ]; then
      S=$(printf '%s\n' "$BL" | sed -E "$LOG_SCRUB_SED")
      bad=""; for k in $NAMES -evil; do case "$(cat "$d/log")" in *"$k"*) bad="$bad $k" ;; esac; done
      case "$BL" in *"(NWP-20261210-16)"*) e=yes ;; *) e=no ;; esac
      { [ "$e" = yes ] && [ "$S" = "$BL" ] && [ -z "$bad" ]; } \
        && ok "(R6) the reap scrub leaves $r's line byte-identical, and the log names no package" \
        || no "(R6) $r line [$BL] scrubbed to [$S], names:$bad"
    fi
    if [ "$r" = R1 ]; then
      ll=$(awk '$1=="list"{n++; if(n==2) print NR}' "$d/calls"); lb=$(awk '$1=="broadcast"{l=NR} END{print l+0}' "$d/calls")
      { [ -n "$ll" ] && [ "$lb" -gt 0 ] && [ "$ll" -gt "$lb" ] && [ "$(sed -n 2p "$d/lists")" = "list res=no" ]; } \
        && ok "(R7) the read-back runs after the last broadcast and before the reply" \
        || no "(R7) read-back at call [$ll], last broadcast at [$lb], lists [$(tr '\n' ' ' < "$d/lists")]"
    fi
  done

  # NWP-20261230-16: after the pass the line counts the candidates with a process running for this user, the
  # receiver-reached evidence beside `sends finished`. The processes start only at their package's BOOT_COMPLETED send.
  echo "== [$SH] the candidates with a process after the pass (NWP-20261230-16) =="
  local lw lr lp
  for r in L1 L2 L3 L4 L6 L10; do
    d=$(session)
    case "$r" in
      L1) # com.dup's data is parked, so 3 candidates: com.car.key and com.vpn.tail start a user-10 process, com.clock none.
        mkdir -p "$d/data/user/10/com.nowhere.chooser/.nowhere-odhold/com.dup"
        spawn "$d" com.car.key 4242 1010123; spawn "$d" com.car.key 4243 1010123; spawn "$d" com.vpn.tail 4343 1010124
        run "$d"; want="$(pf 2 3 0 0) "; s="BOOTWAKE 3 $DECL" ;;
      L2) # the only process of the one candidate belongs to Android user 11.
        spawn "$d" com.car.key 4242 1110123; run "$d" com.car.key; want="$(pf 0 1 0 0) "; s="BOOTWAKE 1 $DECL" ;;
      L3) spawn "$d" com.car.key 4242 1010123; run "$d" com.car.key; want="$(pf 1 1 0 0) "; s="BOOTWAKE 1 $DECL" ;;
      L4) # the budget is spent: nothing is sent and no read starts, though two candidates already run.
        plant "$d" com.car.key 4242 1010123; plant "$d" com.clock 4545 1010125
        run "$d" "" 0; want="$(pf 0 4 4 0) "; s="BOOTWAKE 0 $DECL" ;;
      L6) # NWP-20270101-07: a pid whose status cannot be read is skipped, while the scan sees an app (the gate).
        spawn "$d" com.car.key 4242 -; run "$d" com.car.key; want="$(pf 0 1 0 0) "; s="BOOTWAKE 1 $DECL" ;;
      L10) # NWP-20270101-07: the scan sees no app process at all (the gate's status unreadable too): pkg_live_pids
        # answers `?`, which counts as unreadable, never as running.
        rm -f "$d/proc/9/status"; spawn "$d" com.car.key 4242 -; run "$d" com.car.key; want="$(pf 0 1 0 1) "
        s="BOOTWAKE 1 $DECL" ;;
    esac
    [ -z "$(herr "$d")" ] || no "($r) harness: $(herr "$d")"
    BL=$(bwline "$d")
    case "$BL" in *"(NWP-20261210-16); $want"*) e=yes ;; *) e=no ;; esac
    [ "$e" = yes ] && ok "($r) the line reads [$want]" || no "($r) want [$want] after the read-back in line [$BL]"
    [ "$(res "$d")" = "$s" ] && ok "($r) the reply is $s" || no "($r) answer [$(res "$d")], want [$s]"
  done

  # L5: the L1 session again: the fragment holds counts only, the reply is byte-for-byte BOOTWAKE <sent> <declaring>,
  # and every process read comes after the last send and before the reply.
  d=$(session); mkdir -p "$d/data/user/10/com.nowhere.chooser/.nowhere-odhold/com.dup"
  spawn "$d" com.car.key 4242 1010123; spawn "$d" com.vpn.tail 4343 1010124
  run "$d"; BL=$(bwline "$d")
  lw=$(grep -o '; after the pass [^;]*(NWP-20261230-16, NWP-20270101-07)' "$d/log")
  bad=""; for k in $NAMES -evil 4242 4343 1010123 1010124 /proc "$d"; do case "$(cat "$d/log")" in *"$k"*) bad="$bad $k" ;; esac; done
  { [ "$lw" = "; $(pf 2 3 0 0)" ] && [ "$(grep -c 'NWP-20261230-16' "$d/log")" = 1 ] && [ -z "$bad" ]; } \
    && ok "(L5) one fragment, counts only: no package, pid, uid or path in the log" \
    || no "(L5) fragment [$lw], log names:$bad"
  printf 'BOOTWAKE 3 %s\n' "$DECL" > "$d/want.res"
  cmp -s "$d/res" "$d/want.res" && ok "(L5) the reply is byte-for-byte BOOTWAKE 3 $DECL" \
    || no "(L5) the reply [$(od -c "$d/res" | head -2 | tr '\n' ' ')]"
  lr=$(sort -u "$d/plpreads" 2>/dev/null | tr '\n' ' ')
  lp=$(grep -c . "$d/plpreads" 2>/dev/null)
  { [ "$lp" = 3 ] && [ "$lr" = "com.car.key res=no com.clock res=no com.vpn.tail res=no " ] \
    && [ -e "$d/proc/4242/status" ] && [ -e "$d/proc/4343/status" ]; } \
    && ok "(L5) one process read per candidate, every one before the reply" \
    || no "(L5) $lp process read(s): [$lr]"
  S=$(printf '%s\n' "$BL" | sed -E "$LOG_SCRUB_SED")
  [ "$S" = "$BL" ] && ok "(L5) the reap scrub leaves the line byte-identical" || no "(L5) line [$BL] scrubbed to [$S]"
  # Zero candidates (no app declares a boot receiver): 0 of 0, no process read.
  d=$(session); printf '%s\n' 'No receivers found' > "$d/rcv.LOCKED"; cp "$d/rcv.LOCKED" "$d/rcv.BOOT"; run "$d"; BL=$(bwline "$d")
  case "$BL" in *"; $(pf 0 0 0 0) "*) e=yes ;; *) e=no ;; esac
  { [ "$e" = yes ] && [ ! -s "$d/plpreads" ] && [ "$(res "$d")" = "BOOTWAKE 0 0" ]; } \
    && ok "(L5) no candidate: $(pf 0 0 0 0), no process read, BOOTWAKE 0 0" \
    || no "(L5) no candidate: line [$BL], reads [$(tr '\n' ' ' < "$d/plpreads" 2>/dev/null)], answer [$(res "$d")]"

  # NWP-20261211-11: kind `vpnonly`, the daemon's op after RESTORE-ODDATA answered `OK NOSRC` (installed, no stored
  # data). The deferred always-on VPN that names the package applies; nothing is listed and nothing is sent.
  echo "== [$SH] one package with no stored data: VPN only (NWP-20261211-11) =="
  local vn vl
  vl='[roamd] bootwake user 10: one package with no stored data: deferred VPN apply only, no broadcast (NWP-20261211-11) '
  d=$(session); mkdir -p "$d/live" "$d/data/user/10/com.vpn.tail" "$d/data/user/10/com.nowhere.chooser/files"
  ( : > "$d/vpn.jar" ); ( : > "$d/atreply" ); printf '%s\n' 'com.vpn.tail 1 capture' > "$d/state/.vpndeferred.10"
  run "$d" com.vpn.tail 45 vpnonly "$BODYV"
  [ -z "$(herr "$d")" ] || no "harness: $(herr "$d")"
  vn=$(grep -c '^helper ' "$d/calls")
  { [ "$vn" = 1 ] && grep -qxF 'helper 10 com.vpn.tail defer' "$d/calls" \
    && grep -qF '[roamd] always-on VPN: applied on install of com.vpn.tail for user 10 ' "$d/log" \
    && [ ! -e "$d/state/.vpndeferred.10" ]; } \
    && ok "(V12 NOSRC) vpnonly runs the deferred apply: the helper once, applied on install, the deferral cleared" \
    || no "(V12 NOSRC) helper calls $vn, calls [$(tr '\n' ' ' < "$d/calls")], log [$(cat "$d/log")]"
  { [ "$(sends "$d")" = 0 ] && ! grep -qE '^(list|query|svcquery|broadcast|unstop) ' "$d/calls" && [ ! -s "$d/lists" ]; } \
    && ok "(V12 NOSRC) no pm listing, no receiver query, no unstop and no broadcast" \
    || no "(V12 NOSRC) calls [$(tr '\n' ' ' < "$d/calls")]"
  { [ "$(res "$d")" = "BOOTWAKE 0 0" ] && [ "$(cat "$d/atreply")" = absent ] && ! grep -qx present "$d/atline"; } \
    && ok "(V12 NOSRC) the reply is BOOTWAKE 0 0, after the apply and after every log line" \
    || no "(V12 NOSRC) answer [$(res "$d")], reply at the helper [$(cat "$d/atreply")], at the log lines [$(tr '\n' ' ' < "$d/atline")]"
  e=$(grep -cF "$vl" "$d/log")
  { [ "$e" = 1 ] && [ "$(oneline "$d")" = 0 ] && ! grep -F "$vl" "$d/log" | grep -qF com.vpn.tail; } \
    && ok "(V12 NOSRC) one VPN-only line with no package name, and no broadcast line" \
    || no "(V12 NOSRC) VPN-only lines $e, broadcast lines $(oneline "$d"), log [$(cat "$d/log")]"
  s=$(ls -A "$d/state" | grep '^\.cutoff\.10\.bootwake' | tr '\n' ' ')
  [ -z "$s" ] && ok "(V12 NOSRC) no scratch file is left" || no "(V12 NOSRC) left [$s]"
  # The control: the same session with an empty kind still sends the package its broadcasts.
  d=$(session); run "$d" com.car.key 45 "" "$BODY"
  { [ "$(sends "$d")" = 3 ] && [ "$(res "$d")" = "BOOTWAKE 1 $DECL" ]; } \
    && ok "(V12 NOSRC) control: an empty kind still sends one package its broadcasts" \
    || no "(V12 NOSRC) control: $(sends "$d") call(s), answer [$(res "$d")]"

  for k in "" -evil; do
    d=$(session); printf '%s\n' 'com.vpn.tail 1 capture' > "$d/state/.vpndeferred.10"
    run "$d" "$k" 45 vpnonly
    { [ "$(res "$d")" = ERR-PKG ] && [ ! -s "$d/calls" ] && [ -e "$d/state/.vpndeferred.10" ] && [ "$(oneline "$d")" = 0 ] \
      && ! grep -qF "$vl" "$d/log"; } \
      && ok "(V13 NOSRC) vpnonly with srcunit=[$k]: ERR-PKG, no call at all, the deferral kept" \
      || no "(V13 NOSRC) vpnonly with srcunit=[$k]: answer [$(res "$d")], calls [$(tr '\n' ' ' < "$d/calls")], log [$(cat "$d/log")]"
  done

  # NWP-20261220-03: a receiver the query leaves out (declared exported=false) is found in the package's own dump. The
  # dump fixtures follow AOSP's IntentResolver.dump form (an action key line, then `<hex> <pkg>/<cls> filter <hex>`
  # deeper), read from source, not from a device.
  echo "== [$SH] a private boot receiver, found by the package dump (NWP-20261220-03) =="
  local pd pk dl tn
  pk=com.priv.key
  pd=$(mktemp -d -p "$W")
  # rt <file> <action> <component token> [<table>] [<per-user block>...]: one dump with the action and the component in
  # one resolver table. NWP-20270103-02: each further argument (uk's output) goes at the end of the package's block.
  rt() {
    local f=$1
    printf '%s\n' 'Activity Resolver Table:' '  Non-Data Actions:' '      android.intent.action.MAIN:' \
      '        1a2b3c com.priv.key/.Main filter 4d5e6f' '' > "$f"
    printf '%s\n' "${4:-Receiver Resolver Table:}" '  Non-Data Actions:' "      $2:" "        7a8b9c $3 filter 1f2e3d" \
      '          Action: "'"${2%:}"'"' '' 'Service Resolver Table:' '  Non-Data Actions:' \
      '      android.intent.action.VIEW:' '        5c6d7e com.priv.key/.S filter 2b3c4d' '' 'Packages:' \
      '  Package [com.priv.key] (abc123):' '    userId=10123' >> "$f"
    shift 3; [ $# -gt 0 ] && shift
    [ $# -gt 0 ] && printf '%s\n' "$@" >> "$f"
    return 0
  }
  # uk <user> <disabled|enabled> <class>...: one per-user block in Settings.dumpPackageLPr's form (read from AOSP
  # source, not from a device): the `User <n>:` line at 4 spaces, the list at 6, one full class name a line at 8.
  uk() {
    local u=$1 l=$2 c; shift 2
    printf '%s\n' "    User $u: ceDataInode=1 installed=true stopped=true" "      ${l}Components:"
    for c in "$@"; do printf '        %s\n' "$c"; done
  }
  rt "$pd/boot" android.intent.action.BOOT_COMPLETED "$pk/.BootReceiver"
  rt "$pd/locked" android.intent.action.LOCKED_BOOT_COMPLETED "$pk/com.priv.key.LockedInit"
  rt "$pd/repl" android.intent.action.PACKAGE_REPLACED "$pk/.BootReceiver"
  rt "$pd/other" android.intent.action.BOOT_COMPLETED "com.other.app/.BootReceiver"
  rt "$pd/near" android.intent.action.BOOT_COMPLETED "com.priv.keyx/.BootReceiver"
  rt "$pd/prefix" android.intent.action.BOOT_COMPLETED_X "$pk/.BootReceiver"
  rt "$pd/act" android.intent.action.BOOT_COMPLETED "$pk/.BootReceiver" 'Provider Resolver Table:'
  # NWP-20270103-02: the user's component state. P13 disabled for user 10; P14 only for user 11; P15 enabled for user 10;
  # P16 a second boot receiver in neither list; P17 the full-name token disabled; P18 only a longer class disabled.
  rt "$pd/dis10" android.intent.action.BOOT_COMPLETED "$pk/.BootReceiver" "" "$(uk 10 disabled $pk.BootReceiver)"
  rt "$pd/dis11" android.intent.action.BOOT_COMPLETED "$pk/.BootReceiver" "" "$(uk 11 disabled $pk.BootReceiver)" \
    "$(uk 10 enabled $pk.Other)"
  rt "$pd/ena10" android.intent.action.BOOT_COMPLETED "$pk/.BootReceiver" "" "$(uk 11 disabled $pk.BootReceiver)" \
    "$(uk 10 enabled $pk.BootReceiver)"
  rt "$pd/two" android.intent.action.BOOT_COMPLETED "$pk/.BootReceiver" "" "$(uk 10 disabled $pk.BootReceiver)"
  sed -i "/^        7a8b9c $pk\/\.BootReceiver filter /a\\
        7a8b9d $pk/.Second filter 1f2e3e" "$pd/two"
  rt "$pd/dislk" android.intent.action.LOCKED_BOOT_COMPLETED "$pk/com.priv.key.LockedInit" "" \
    "$(uk 10 disabled $pk.LockedInit)"
  rt "$pd/longer" android.intent.action.BOOT_COMPLETED "$pk/.BootReceiver" "" "$(uk 10 disabled $pk.BootReceiverX)"
  ( : > "$pd/empty" ); printf '%s\n' 'Unable to find package: com.priv.key' 'Dexopt state:' '  [com.priv.key]' > "$pd/odd"
  # P9: the boot action names the package only in the Activity table; the receiver table holds another action.
  printf '%s\n' 'Activity Resolver Table:' '  Non-Data Actions:' '      android.intent.action.BOOT_COMPLETED:' \
    '        1a2b3c com.priv.key/.Main filter 4d5e6f' '' 'Receiver Resolver Table:' '  Non-Data Actions:' \
    '      android.intent.action.TIME_SET:' '        7a8b9c com.priv.key/.Clock filter 1f2e3d' > "$pd/acttab"
  # The next action at the same indent ends the boot action's entries.
  printf '%s\n' 'Receiver Resolver Table:' '  Non-Data Actions:' '      android.intent.action.BOOT_COMPLETED:' \
    '      android.intent.action.TIME_SET:' '        7a8b9c com.priv.key/.Clock filter 1f2e3d' > "$pd/next"
  # privsess <dump file>: the standard session plus com.priv.key (stopped, third-party, absent from both queries).
  privsess() { local q; q=$(session); echo true > "$q/pk/$pk"; echo "package:$pk" >> "$q/third"; cp "$1" "$q/dump.$pk"; printf '%s\n' "$q"; }
  # dumped <root>: the packages dumped, sorted, on one line.
  dumped() { awk '$1=="dump"{print $2}' "$1/calls" | sort | tr '\n' ' '; }

  d=$(privsess "$pd/boot"); run "$d"; BL=$(bwline "$d")
  [ -z "$(herr "$d")" ] || no "harness: $(herr "$d")"
  u=$(lineno "$d" "unstop $pk user=10"); a=$(lineno "$d" "$(lk $pk)"); b=$(lineno "$d" "$(bt $pk)")
  { [ -n "$u" ] && [ -n "$a" ] && [ -n "$b" ] && [ "$u" -lt "$a" ] && [ "$a" -lt "$b" ] \
    && [ "$(res "$d")" = "BOOTWAKE $((CAND + 1)) $((DECL + 1))" ]; } \
    && ok "(P1) a package whose only boot receiver is private: unstop, then both broadcasts; BOOTWAKE $((CAND + 1)) $((DECL + 1))" \
    || no "(P1) $pk: unstop at [$u], LOCKED at [$a], BOOT at [$b], answer [$(res "$d")]"
  case "$BL" in *"(NWP-20261114-01); $(pl 11 0 3 1); $(sf 5 5 5); "*) e=yes ;; *) e=no ;; esac
  [ "$e" = yes ] && ok "(P1) the line counts it: $(pl 11 0 3 1)" || no "(P1) line [$BL]"
  [ "$(names "$d" com.plain)" = 0 ] && ok "(P1) com.plain (dumped, no receiver) is still sent nothing" \
    || no "(P1) com.plain got $(names "$d" com.plain) call(s)"
  [ "$(dumped "$d")" = "com.plain $pk " ] && ok "(P6) only the unlisted third-party packages are dumped: com.plain $pk" \
    || no "(P6) dumped [$(dumped "$d")]"
  { [ "$(cnt "$d" "list3 user=10")" = 1 ] && [ "$(grep -c '^via-timeout dumpsys package$' "$d/tcalls")" = 2 ] \
    && [ "$(grep -c '^via-timeout pm list$' "$d/tcalls")" = 3 ] && [ "$(grep -c '^via-timeout pm query-receivers$' "$d/tcalls")" = 2 ]; } \
    && ok "(P6) one bounded -3 listing, one bounded dump per candidate, the two queries and the two package lists as before" \
    || no "(P6) list3 $(cnt "$d" "list3 user=10"), tcalls [$(sort "$d/tcalls" | uniq -c | tr '\n' ' ')]"
  S=$(printf '%s\n' "$BL" | sed -E "$LOG_SCRUB_SED")
  bad=""; for k in $NAMES $pk BootReceiver; do case "$(cat "$d/log")" in *"$k"*) bad="$bad $k" ;; esac; done
  { [ -z "$bad" ] && [ "$S" = "$BL" ]; } && ok "(P7) P1's log names no package, and the reap scrub keeps the line" \
    || no "(P7) P1's log names:$bad; scrubbed [$S]"
  s=$(ls -A "$d/state" | grep '^\.cutoff\.10\.bootwake' | tr '\n' ' ')
  [ -z "$s" ] && ok "(P8) the private read's scratch files are gone after the op" || no "(P8) left [$s]"

  d=$(privsess "$pd/locked"); run "$d"; BL=$(bwline "$d")
  { has "$d" "$(lk $pk)" && has "$d" "$(bt $pk)" && case "$BL" in *"$(pl 11 0 3 1)"*) true ;; *) false ;; esac; } \
    && ok "(P1) a private LOCKED_BOOT_COMPLETED receiver counts too" || no "(P1) LOCKED: $(names "$d" $pk) call(s), line [$BL]"

  d=$(privsess "$pd/boot"); run "$d" "$pk"; BL=$(bwline "$d")
  { [ "$(dumped "$d")" = "$pk " ] && [ "$(cnt "$d" "list3 user=10")" = 0 ] \
    && [ "$(grep -c '^via-timeout dumpsys package$' "$d/tcalls")" = 1 ] && [ "$(sends "$d")" = 3 ] \
    && [ "$(res "$d")" = "BOOTWAKE 1 $((DECL + 1))" ]; } \
    && ok "(P2) srcunit=$pk: one dump read, no -3 read, unstop and both broadcasts, BOOTWAKE 1 $((DECL + 1))" \
    || no "(P2) dumped [$(dumped "$d")], list3 $(cnt "$d" "list3 user=10"), $(sends "$d") send(s), answer [$(res "$d")]"
  case "$BL" in *"one package: boot broadcasts sent to 1 of 1 "*"$(pl 11 0 3 1)"*) e=yes ;; *) e=no ;; esac
  [ "$e" = yes ] && ok "(P2) the one-package line: sent to 1 of 1, $(pl 11 0 3 1)" || no "(P2) line [$BL]"
  d=$(privsess "$pd/boot"); run "$d" com.car.key
  { [ -z "$(dumped "$d")" ] && [ "$(cnt "$d" "list3 user=10")" = 0 ]; } \
    && ok "(P6) srcunit=com.car.key (listed by the query): no dump, no -3 read" || no "(P6) srcunit=com.car.key dumped [$(dumped "$d")]"

  for k in repl:P3 other:P4 near:P4 empty:P5 odd:P5 acttab:P9 act:P9 prefix:P10 next:P11; do
    tn=${k#*:}; d=$(privsess "$pd/${k%%:*}"); run "$d"; BL=$(bwline "$d")
    { [ "$(names "$d" $pk)" = 0 ] && [ "$(sends "$d")" = $((UNST + 2 * CAND)) ] \
      && [ "$(res "$d")" = "BOOTWAKE $CAND $DECL" ] && case "$BL" in *"$(pl 11 0 3 0)"*) true ;; *) false ;; esac; } \
      && ok "($tn) dump [${k%%:*}] adds nothing: no call to $pk, BOOTWAKE $CAND $DECL, 0 private" \
      || no "($tn) dump [${k%%:*}]: $(names "$d" $pk) call(s) to $pk, $(sends "$d") send(s), answer [$(res "$d")], line [$BL]"
  done
  # NWP-20270103-02: a receiver this user disabled is left out; another user's state, a receiver in neither list or a
  # longer class name does not leave it out. The line counts the left-out ones and the found ones enabled for the user.
  for k in dis10:P13 dislk:P17; do
    tn=${k#*:}; d=$(privsess "$pd/${k%%:*}"); run "$d"; BL=$(bwline "$d")
    { [ "$(names "$d" $pk)" = 0 ] && [ "$(sends "$d")" = $((UNST + 2 * CAND)) ] \
      && [ "$(res "$d")" = "BOOTWAKE $CAND $DECL" ] && case "$BL" in *"(NWP-20261114-01); $(pl 11 0 3 0 1 0); "*) true ;; *) false ;; esac; } \
      && ok "($tn) dump [${k%%:*}]: disabled for user 10, left out: no call to $pk, BOOTWAKE $CAND $DECL, $(pl 11 0 3 0 1 0)" \
      || no "($tn) dump [${k%%:*}]: $(names "$d" $pk) call(s) to $pk, $(sends "$d") send(s), answer [$(res "$d")], line [$BL]"
  done
  for k in dis11:P14:0 ena10:P15:1 two:P16:0 longer:P18:0; do
    tn=${k#*:}; e=${tn#*:}; tn=${tn%%:*}; d=$(privsess "$pd/${k%%:*}"); run "$d"; BL=$(bwline "$d")
    { has "$d" "unstop $pk user=10" && has "$d" "$(lk $pk)" && has "$d" "$(bt $pk)" \
      && [ "$(res "$d")" = "BOOTWAKE $((CAND + 1)) $((DECL + 1))" ] \
      && case "$BL" in *"(NWP-20261114-01); $(pl 11 0 3 1 0 "$e"); "*) true ;; *) false ;; esac; } \
      && ok "($tn) dump [${k%%:*}]: found, unstop and both broadcasts, BOOTWAKE $((CAND + 1)) $((DECL + 1)), $(pl 11 0 3 1 0 "$e")" \
      || no "($tn) dump [${k%%:*}]: $(names "$d" $pk) call(s) to $pk, answer [$(res "$d")], line [$BL]"
  done
  d=$(privsess "$pd/boot"); ( : > "$d/dumpfail.$pk" ); run "$d"
  { [ "$(names "$d" $pk)" = 0 ] && [ "$(res "$d")" = "BOOTWAKE $CAND $DECL" ]; } \
    && ok "(P5) a dump that prints the receiver and then fails (a timeout, a kill) adds nothing" \
    || no "(P5) dumpfail: $(names "$d" $pk) call(s), answer [$(res "$d")]"
  # Duplicates and bad names in the -3 listing: each candidate is dumped once; a bad name is never dumped.
  d=$(privsess "$pd/boot"); printf '%s\n' "package:$pk" 'package:-evil' 'package:a b' 'com.bare.name' 'package:' >> "$d/third"; run "$d"
  [ "$(dumped "$d")" = "com.plain $pk " ] && ok "(P6) a repeated, a bad or an unprefixed -3 line adds no dump" \
    || no "(P6) dumped [$(dumped "$d")]"

  # The deadline: the fake clock adds 5 s per `date +%s`, the budget is 45 s, so 8 reads start (one batch of
  # CUTOFF_PAR) and the other 4 never do; com.q8's private receiver is never read, so it is not counted.
  d=$(privsess "$pd/empty"); echo 1000 > "$d/clock"; ( : > "$d/dumpsleep" )
  for k in 0 1 2 3 4 5 6 7 8 9; do echo "package:com.q$k" >> "$d/third"; done
  cp "$pd/boot" "$d/dump.com.q8"; sed -i "s#$pk/#com.q8/#g" "$d/dump.com.q8"
  run "$d"; BL=$(bwline "$d")
  dl=$(grep -c '^dump ' "$d/calls"); tn=$(sort -n "$d/maxin" 2>/dev/null | tail -1)
  { [ "$dl" = 8 ] && [ "$(names "$d" com.q8)" = 0 ] && [ -n "$tn" ] && [ "$tn" -le 8 ] \
    && case "$BL" in *"$(pl 11 0 3 0)"*) true ;; *) false ;; esac; } \
    && ok "(P12) past the deadline no new dump starts: 8 of 12 read, at most $tn in flight, com.q8 not counted" \
    || no "(P12) $dl dump(s), max in flight [$tn], com.q8 $(names "$d" com.q8) call(s), line [$BL]"
  s=$(ls -A "$d/state" | grep '^\.cutoff\.10\.bootwake' | tr '\n' ' ')
  [ -z "$s" ] && ok "(P8) P12 leaves no scratch file" || no "(P8) P12 left [$s]"

  # NWP-20261230-02: the woke list (K1-K3) and the convsettle arm (K4).
  echo "== [$SH] the woke list and the convsettle arm (NWP-20261230-02) =="
  local want cv rc ag
  wl() { tr '\n' ' ' < "$1/state/restore-receipts/converge.woke" 2>/dev/null; }
  d=$(session); mkdir "$d/state/restore-receipts"; CV=1 run "$d"
  want="com.car.key com.clock com.dup com.vpn.tail "
  { [ "$(wl "$d" | tr ' ' '\n' | grep . | sort | tr '\n' ' ')" = "$want" ] && [ "$(grep -c . "$d/state/restore-receipts/converge.woke")" = "$CAND" ] \
    && [ "$(stat -c %a "$d/state/restore-receipts/converge.woke")" = 600 ] && [ "$(res "$d")" = "BOOTWAKE $CAND $DECL" ]; } \
    && ok "(K1) NOWHERE_CONVERGE=1, all packages: the woke list holds the $CAND sent candidates, 0600; held and fixed keeps are not in it" \
    || no "(K1) woke list [$(wl "$d")], answer [$(res "$d")]"
  [ ! -e "$d/wokeat" ] && ok "(K1) the woke list is written after the boot pass: no send saw it" \
    || no "(K1) the woke list existed at the send(s) to [$(tr '\n' ' ' < "$d/wokeat")]"
  bad=""; for k in $NAMES; do case "$(cat "$d/log")" in *"$k"*) bad="$bad $k" ;; esac; done
  [ -z "$bad" ] && ok "(K1) the log names no package" || no "(K1) the log names:$bad"
  d=$(session); mkdir "$d/state/restore-receipts"; CV=measure run "$d" com.car.key; CV=measure run "$d" com.clock
  { [ "$(wl "$d")" = "com.car.key com.clock " ] && [ "$(stat -c %a "$d/state/restore-receipts/converge.woke")" = 600 ]; } \
    && ok "(K2) NOWHERE_CONVERGE=measure, one package twice: each pass appends its package" \
    || no "(K2) woke list [$(wl "$d")]"
  d=$(session); CV=1 run "$d" com.car.key
  { [ "$(res "$d")" = "BOOTWAKE 1 $DECL" ] && [ ! -e "$d/state/restore-receipts" ] \
    && [ "$(grep -c '^\[roamd\] bootwake user 10: the woke list was not written (NWP-20261230-02) ' "$d/log")" = 1 ] \
    && [ ! -s "$d/stderr" ]; } \
    && ok "(K2) no receipts dir: one fixed line, nothing created, the answer as before" \
    || no "(K2) no receipts dir: answer [$(res "$d")], log [$(cat "$d/log")], stderr [$(cat "$d/stderr" 2>/dev/null)]"
  for cv in unset 0 off; do
    d=$(session); mkdir "$d/state/restore-receipts"
    if [ "$cv" = unset ]; then run "$d"; run "$d" com.car.key; else CV=$cv run "$d"; CV=$cv run "$d" com.car.key; fi
    { [ -z "$(ls -A "$d/state/restore-receipts")" ] && [ "$(res "$d")" = "BOOTWAKE 1 $DECL" ]; } \
      && ok "(K3) NOWHERE_CONVERGE $cv: no woke list is written" || no "(K3) NOWHERE_CONVERGE $cv: receipts [$(ls -A "$d/state/restore-receipts")]"
  done

  # K4: the convsettle arm. The agent is a script that records its arguments and its SE and FIDO2 inputs, prints a
  # counts line, and exits with $ROOT/agentrc. pw stages nothing here: it prints PW[<value>].
  ksettle() {   # ksettle <root> <NOWHERE_CONVERGE or unset> <agent rc>
    local d="$1"
    mkdir -p "$d/state"; echo "$3" > "$d/agentrc"; printf '%s\n' fh-k4 > "$d/state/.fido2hmac"
    printf '%s\n' '#!/bin/sh' 'd=$(dirname "$0")' 'printf "%s\n" "$@" > "$d/args"' \
      'printf "se=%s fh=%s\n" "$NOWHERE_SE_SECRET" "$NOWHERE_FIDO2_HMAC" > "$d/env"' \
      'echo agent >> "$d/seq"' 'echo "converge-settle: settled 2 woke=2"' 'exit "$(cat "$d/agentrc")"' > "$d/agent"
    chmod 755 "$d/agent"
    {
      printf "ROOT='%s'; uid=10; STATE=\"\$ROOT/state\"; RES=\"\$ROOT/res\"; LOG=\"\$ROOT/log\"; AGENT=\"\$ROOT/agent\"\n" "$d"
      printf '%s\n' "name='cvk4-profile-zz'; pass='pw-k4'; _se_v='se-k4'; _fh_v=''; srcunit=''; op=convsettle"
      [ "$2" = unset ] || printf "NOWHERE_CONVERGE='%s'\n" "$2"
      printf '%s\n' 'converge_own_prep(){ echo own >> "$ROOT/seq"; }'   # NWP-20270101-03 (K5-K8)
      printf '%s\n' 'pw(){ printf "PW[%s]\n" "$1"; }' 'pwv(){ [ -z "$1" ] || pw "$1"; }' \
        'timeout(){ echo "timeout $1 $2 $3" >> "$ROOT/tcalls"; shift 3; "$@"; }'
      printf '%s\n' 'case "$op" in' "$CS" 'esac' 'echo fell-through >> "$ROOT/tcalls"'
    } > "$d/run.sh"
    "$SHP" "$d/run.sh" >/dev/null 2>>"$d/stderr"
  }
  for cv in unset 0 off; do
    d=$(mktemp -d -p "$W"); ksettle "$d" "$cv" 0
    { [ "$(res "$d")" = "OK OFF" ] && [ ! -e "$d/args" ] && [ ! -e "$d/tcalls" ] && [ "$(stat -c %a "$d/res")" = 600 ]; } \
      && ok "(K4) NOWHERE_CONVERGE $cv: OK OFF, the agent is not run" \
      || no "(K4) NOWHERE_CONVERGE $cv: answer [$(res "$d")], agent args [$(tr '\n' ' ' < "$d/args" 2>/dev/null)]"
  done
  for k in 1:0:OK measure:0:OK 1:1:ERR-SETTLE 1:124:ERR-SETTLE; do
    cv=${k%%:*}; rc=${k#*:}; rc=${rc%%:*}; want=${k##*:}
    d=$(mktemp -d -p "$W"); ksettle "$d" "$cv" "$rc"
    ag=$(tr '\n' ' ' < "$d/args" 2>/dev/null)
    { [ "$(res "$d")" = "$want" ] && [ "$(stat -c %a "$d/res")" = 600 ] \
      && [ "$ag" = "converge-settle PW[cvk4-profile-zz] PW[pw-k4] /data/user/10 /data/user_de/10 " ] \
      && [ "$(cat "$d/env")" = "se=PW[se-k4] fh=PW[fh-k4]" ] && [ "$(cat "$d/tcalls")" = "timeout -k 5 60" ]; } \
      && ok "(K4) NOWHERE_CONVERGE $cv, agent exit $rc: converge-settle <name> <pass> <ce> <de> under timeout -k 5 60 with the SE and FIDO2 inputs, answer $want" \
      || no "(K4) NOWHERE_CONVERGE $cv, agent exit $rc: answer [$(res "$d")], args [$ag], env [$(cat "$d/env" 2>/dev/null)], timeout [$(cat "$d/tcalls" 2>/dev/null)]"
    line=$(grep '^\[roamd\] convsettle' "$d/log")
    case "$line" in "[roamd] convsettle user 10: rc=$rc (NWP-20261230-02) "*) e=yes ;; *) e=no ;; esac
    bad=""; for s in cvk4-profile-zz pw-k4 se-k4 fh-k4 $NAMES; do case "$(cat "$d/log")" in *"$s"*) bad="$bad $s" ;; esac; done
    { [ "$e" = yes ] && [ "$(grep -c '^\[roamd\] convsettle' "$d/log")" = 1 ] && [ -z "$bad" ]; } \
      && ok "(K4) one log line, the uid and the exit code only: rc=$rc" \
      || no "(K4) log line [$line], names:$bad"
  done
  # NWP-20270101-03: the own list is written first when the session has none. seq is the order of the calls.
  sq() { tr '\n' ' ' < "$1/seq" 2>/dev/null; }
  for cv in measure 1; do
    d=$(mktemp -d -p "$W"); ksettle "$d" "$cv" 0
    { [ "$(sq "$d")" = "own agent " ] && [ "$(res "$d")" = OK ]; } \
      && ok "(K5) NOWHERE_CONVERGE $cv, no own list: converge_own_prep runs, then the agent" \
      || no "(K5) NOWHERE_CONVERGE $cv, no own list: calls [$(sq "$d")], answer [$(res "$d")]"
  done
  d=$(mktemp -d -p "$W"); mkdir -p "$d/state/restore-receipts"; echo com.own.app > "$d/state/restore-receipts/converge.own"
  ksettle "$d" 1 0
  { [ "$(sq "$d")" = "agent " ] && [ "$(res "$d")" = OK ]; } \
    && ok "(K6) a non-empty own list: the agent runs and converge_own_prep does not" \
    || no "(K6) a non-empty own list: calls [$(sq "$d")], answer [$(res "$d")]"
  d=$(mktemp -d -p "$W"); mkdir -p "$d/state/restore-receipts"; : > "$d/state/restore-receipts/converge.own"
  ksettle "$d" 1 0
  { [ "$(sq "$d")" = "own agent " ] && [ "$(res "$d")" = OK ]; } \
    && ok "(K7) an empty own list: converge_own_prep runs, then the agent" \
    || no "(K7) an empty own list: calls [$(sq "$d")], answer [$(res "$d")]"
  for cv in unset 0 off; do
    d=$(mktemp -d -p "$W"); ksettle "$d" "$cv" 0
    { [ ! -e "$d/seq" ] && [ "$(res "$d")" = "OK OFF" ]; } \
      && ok "(K8) NOWHERE_CONVERGE $cv: OK OFF, neither converge_own_prep nor the agent runs" \
      || no "(K8) NOWHERE_CONVERGE $cv: calls [$(sq "$d")], answer [$(res "$d")]"
  done
}

# Parse first, then every case, under each shell.
printf '%s\n' "ROOT=/x; STATE=/x; RES=/x; LOG=/x; uid=10; srcunit=; op=x" "$STUBS" "$BODY" > "$W/parse.sh"
for SH in "${SHELLS[@]}"; do
  SHP=$(command -v "$SH")
  "$SHP" -n "$W/parse.sh" 2>/dev/null || { no "THE BLOCKS DO NOT PARSE under $SH"; exit 2; }
  cases
done
SH=all

if [ "$MUTATE" = yes ]; then
  command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
  echo
  echo "== mutations (each must CONVICT the suite under every shell) =="
  M=$(mktemp -d -p "$W")
  # mutate <label> <old> <new>: replace the literal <old>, which must occur EXACTLY once in the script (so no mutant
  # reaches cutoffwake or another arm), by <new>. A mutant convicts only when its re-run under EACH shell exits 1 with
  # a FAIL line tagged for that shell.
  mutate(){
    local s out rc ev
    if ! MO="$2" MN="$3" perl -0pe 'BEGIN { $o = $ENV{MO}; $n = $ENV{MN} } $c = () = /\Q$o\E/g;
        die "matches $c times\n" unless $c == 1; s/\Q$o\E/$n/' "$SUT" > "$M/m.sh" 2>"$M/err"; then
      no "MUTATION BROKEN: $1: $(cat "$M/err")"; return
    fi
    if cmp -s "$SUT" "$M/m.sh"; then no "MUTATION INERT: $1"; return; fi
    for s in "${SHELLS[@]}"; do
      SH=$s
      out=$(ONLY_SHELL="$s" TMPDIR="$W" bash "$0" "$M/m.sh" 2>&1); rc=$?
      ev=$(printf '%s\n' "$out" | grep -F "  FAIL  [$s] " || true)
      if [ "$rc" = 0 ]; then no "NOT CONVICTED: $1 -- the suite passes on broken code"
      elif [ "$rc" != 1 ]; then no "MUTANT BROKEN: $1 (rc=$rc): $(printf '%s\n' "$out" | tail -1)"
      elif [ -z "$ev" ]; then no "UNPROVEN: $1 -- rc 1 with no FAIL line under $s"
      else ok "convicted: $1"; printf '%s\n' "$ev" | sed 's/^/        /'; fi
    done
    SH=all
  }
  UN='          cutoff_run unstop "$uid" "$_bf.u" "$(( $(date +%s) + CUTOFF_BUDGET ))"; _bun=${CUTOFF_RAN:-0}
'
  BO='          cutoff_run boot "$uid" "$_bf" "$(( $(date +%s) + CUTOFF_BUDGET ))"; _bsent=${CUTOFF_RAN:-0}
'
  mutate "the unstop pass is dropped" "$UN" ''
  mutate "the boot pass runs before the unstop pass" "$UN$BO" "$BO$UN"
  mutate "stopped=false packages are skipped (a stopped-only filter)" \
    'cutoff_run boot "$uid" "$_bf" ' 'cutoff_run boot "$uid" "$_bf.u" '
  mutate "the receiver filter is dropped" '_blist=$(bootwake_list "$uid" "$_bf.form" "$srcunit")' \
    "_blist=\$(printf '%s\\n' \"\$_call\" | sed -n 's/^package:\\([^ ]*\\) .*/\\1/p')"
  mutate "the hold check is dropped" '[ -d "$_bv/com.nowhere.chooser/$ODHOLD/$_p" ] && { _bh=1; break; }' ':'
  mutate "the fixed-keep exclusion is dropped" 'case "$_bfixed" in *" $_p "*) continue ;; esac' ':'
  mutate "srcunit is ignored" 'if [ -n "$srcunit" ] && [ "$_p" != "$srcunit" ]; then continue; fi' ':'
  mutate "the unstop deadline is a far one" \
    'cutoff_run unstop "$uid" "$_bf.u" "$(( $(date +%s) + CUTOFF_BUDGET ))"' 'cutoff_run unstop "$uid" "$_bf.u" 9999999999'
  mutate "the boot deadline is a far one" \
    'cutoff_run boot "$uid" "$_bf" "$(( $(date +%s) + CUTOFF_BUDGET ))"' 'cutoff_run boot "$uid" "$_bf" 9999999999'
  mutate "the log names a package" '          rm -f "$_bf" "$_bf.u" "$_bf.form" "$_bf.out"   # the scratch goes at the end too' \
    '          cat "$_bf" >> "$LOG"; rm -f "$_bf" "$_bf.u" "$_bf.form" "$_bf.out"   # the scratch goes at the end too'
  mutate "the scratch file is left" '          rm -f "$_bf" "$_bf.u" "$_bf.form" "$_bf.out"   # the scratch goes at the end too
' ''
  # NWP-20261128-37: the parse counts. N1's line holds a real tab, as roamd's does.
  TB=$(printf '\t')
  N1O='      case "$_l" in *" "*|*"'"$TB"'"*) _no=$((_no + 1)); continue ;; ?*/?*) ;; *) _no=$((_no + 1)); continue ;; esac'
  N1N='      case "$_l" in *" "*|*"'"$TB"'"*) _np=$((_np + 1)); continue ;; ?*/?*) ;; *) _np=$((_np + 1)); continue ;; esac'
  mutate "N1 other lines are counted as parsed" "$N1O" "$N1N"
  mutate "N2 the No receivers found lines are counted as other" '_nn=$((_nn + 1))' '_no=$((_no + 1))'
  N3A='      _np=$((_np + 1))
'
  N3B='      case "$_o" in *" $_p "*) continue ;; esac
'
  mutate "N3 parsed is counted after the dedup" "$N3A$N3B" "$N3B$N3A"
  mutate "N4 the form scratch is not removed" 'rm -f "$_bf" "$_bf.u" "$_bf.form" "$_bf.out"   # the scratch goes at the end too' \
    'rm -f "$_bf" "$_bf.u" "$_bf.out"   # the scratch goes at the end too'
  mutate "N5 the counts are dropped from the line" \
    '; pm listed $_bfp component line(s), $_bfn no-receivers line(s), $_bfo other line(s)' ''
  mutate "N6 the no-receivers words are written quoted" '$_bfn no-receivers line(s)' '$_bfn \"No receivers found\" line(s)'
  # NWP-20261202-35: the counts of the sends that finished delivery.
  E2='rm -f "$_bf" "$_bf.u" "$_bf.form" "$_bf.out"   # the scratch goes at the end too'
  # The four lines from the L token to the B token, read from the script, and the same lines with L and B swapped.
  TOK=$(grep -A3 -F 'then echo L+ >> "$CUTOFF_BOOTOUT"' "$SUT" | head -4)
  TOKS=$(printf '%s\n' "$TOK" | sed 's/echo L\([+-]\)/echo X\1/g; s/echo B\([+-]\)/echo L\1/g; s/echo X/echo B/g')
  # Convicted by F2 (a silent BOOT send reads 3 of 4 under LOCKED).
  mutate "F-M1 the L and B tokens swapped" "$TOK" "$TOKS"
  # Convicted by F2 (the silent BOOT send counts: 4 of 4).
  mutate "F-M2 + is written regardless of the output" 'else echo B- >> "$CUTOFF_BOOTOUT"' 'else echo B+ >> "$CUTOFF_BOOTOUT"'
  # Convicted by F6 (the probe reads the .out path).
  mutate "F-M3 the clear line is removed" '          CUTOFF_BOOTOUT=
' ''
  # Convicted by F5 and (m) (the .out file is left).
  mutate "F-M4 the .out file is dropped from the end rm" "$E2" 'rm -f "$_bf" "$_bf.u" "$_bf.form"   # the scratch goes at the end too'
  # Convicted by F1 (the /dev/null pair writes no token: 0 of 4).
  mutate "F-M5 the opt-in path is ignored" 'elif [ -z "${CUTOFF_BOOTOUT:-}" ]; then' 'elif :; then'
  # Convicted by F4 (F3's first send finds no .out file).
  mutate "F-M6 the empty create is dropped" '( : > "$_bf.out" ) 2>/dev/null; ' ''
  # NWP-20261205-16: the VPN evidence line. VB is the arm's new block, read from the script under test.
  CALL='          [ -z "$srcunit" ] || vpn_deferred_retry "$uid" "$srcunit"
'
  REPLY='          echo "BOOTWAKE $_bsent $_bdecl" > "$RES"
'
  VB=$(awk -v c="${CALL%?}" -v r="${REPLY%?}" '$0==c{on=1; next} $0==r{exit} on{print}' "$SUT"); VB="$VB
"
  mutate "V9 the query drops --include-stopped-packages" \
    'pm query-services --user "$1" --components --include-stopped-packages -a' 'pm query-services --user "$1" --components -a'
  mutate "V5 yes for any component line (the package is not compared)" '[ "$_p" = "$2" ] && _r=yes' '_r=yes'
  mutate "V6 unread is treated as no" 'if [ "$_r" != yes ] && [ "$_k" = yes ]; then _r=no; fi' \
    'if [ "$_r" != yes ]; then _r=no; fi'
  mutate "V1/V12 the boot-receiver token is read from \$_bcand" 'for _bvp in $_blist; do' 'for _bvp in $_bcand; do'
  mutate "V11 the always-on read comes before vpn_deferred_retry" "$CALL$VB" "$VB$CALL"
  mutate "V11 the VPN step moves after the reply" "$CALL$VB$REPLY" "$CALL$REPLY$VB"
  mutate "V1 this is compared against \$_blist's first name" '[ "$_baov" = "$srcunit" ]' \
    '[ "$_baov" = "${_blist%%[!A-Za-z0-9._]*}" ]'
  mutate "V10 the line names \$srcunit" 'always-on VPN $_bva (NWP-20261205-16)' 'always-on VPN $_bva $srcunit (NWP-20261205-16)'
  mutate "V8 the VPN step runs for the all-package pass" 'if [ -n "$srcunit" ]; then
            _bvpn=' 'if :; then
            _bvpn='
  # NWP-20261210-16: the stopped read-back. mutate_by <assertion> <label> <old> <new> [<old> <new>]...: as mutate,
  # with several literal replacements, each of which must occur EXACTLY once; it convicts only with a FAIL line for
  # each shell that carries (<assertion>).
  mutate_by(){
    local id lb s out rc ev
    id=$1; lb=$2; shift 2
    cp "$SUT" "$M/m.sh"
    while [ $# -ge 2 ]; do
      if ! MO="$1" MN="$2" perl -0pi -e 'BEGIN { $o = $ENV{MO}; $n = $ENV{MN} } $c = () = /\Q$o\E/g;
          die "matches $c times\n" unless $c == 1; s/\Q$o\E/$n/' "$M/m.sh" 2>"$M/err"; then
        no "MUTATION BROKEN: ($id) $lb: $(cat "$M/err")"; return
      fi
      shift 2
    done
    if cmp -s "$SUT" "$M/m.sh"; then no "MUTATION INERT: ($id) $lb"; return; fi
    for s in "${SHELLS[@]}"; do
      SH=$s
      out=$(ONLY_SHELL="$s" TMPDIR="$W" bash "$0" "$M/m.sh" 2>&1); rc=$?
      ev=$(printf '%s\n' "$out" | grep -F "  FAIL  [$s] ($id)" || true)
      if [ "$rc" = 0 ]; then no "NOT CONVICTED: ($id) $lb -- the suite passes on broken code"
      elif [ "$rc" != 1 ]; then no "MUTANT BROKEN: ($id) $lb (rc=$rc): $(printf '%s\n' "$out" | tail -1)"
      elif [ -z "$ev" ]; then no "UNPROVEN: ($id) $lb -- rc 1 with no ($id) FAIL line under $s"
      else ok "convicted by ($id): $lb"; printf '%s\n' "$ev" | sed 's/^/        /'; fi
    done
    SH=all
  }
  RBL='          _brb=$(cutoff_list "$uid")
'
  mutate_by R1 "the read-back moves before the unstop pass" "$RBL" '' "$UN" "$RBL$UN"
  mutate_by R1 "<a> counts stopped=true" 'case "$_brf" in *" $_p "*) _bra=' 'case "$_brt" in *" $_p "*) _bra='
  mutate_by R1 "the non-declaring set includes the declaring packages" \
    'case "$_bdl$_bfixed" in *" $_p "*) continue ;; esac' ':'
  mutate_by R4 "the unreadable branch is removed" 'case "$_brb" in' 'case "package:$_brb" in'
  mutate_by R3 "the one-package pass prints the session-wide counts" \
    'if [ -z "$srcunit" ]; then   # the all-package pass' 'if :; then   # the all-package pass' \
    'if [ "$_brok" = 1 ] && [ -z "$srcunit" ]; then' 'if [ "$_brok" = 1 ]; then'
  mutate_by R5 "the reply carries the new counts" 'echo "BOOTWAKE $_bsent $_bdecl" > "$RES"' \
    'echo "BOOTWAKE $_bsent $_bdecl $_bra $_brc" > "$RES"'
  mutate_by R7 "the read-back moves after the reply" "$RBL" '' "$REPLY" "$REPLY$RBL"
  # NWP-20261230-16: the process count. LB is the new block, read from the script under test.
  LBK=$(awk '/^          # NWP-20261230-16: count the candidates/{on=1} on{print} on&&/^          _bpfrag=/{exit}' "$SUT")"
"
  mutate_by L2 "L-M1 the count reads pidof without the user scope" \
    '_bplive=$(pkg_live_pids "$_p" "$uid")' '_bplive=$(pidof "$_p" 2>/dev/null)'
  mutate_by L1 "L-M2 the fragment prints the sends" 'after the pass $_bprs of $_bcs had' 'after the pass $_bsent of $_bcs had'
  mutate_by L10 "L-M5 a ? read counts as running (NWP-20270101-07)" \
    'if [ "$_bplive" = "?" ]; then _bpb=$((_bpb + 1))' 'if false; then _bpb=$((_bpb + 1))'
  mutate_by L4 "L-M3 the deadline check is removed" \
    'if [ "$_bpu" -gt 0 ] || [ "$_bpnow" -ge "$_bpdl" ]; then _bpu=$((_bpu + 1)); continue; fi' ':'
  mutate_by L1 "L-M4 the read moves before the boot pass" "$LBK" '' "$BO" "$LBK$BO"
  # NWP-20261211-11: the VPN-only branch.
  VAPPLY='      vpn_deferred_retry "$uid" "$srcunit"
'
  VREPLY='      echo "BOOTWAKE 0 0" > "$RES"   # last: the daemon'"'"'s next op can start at the reply'"'"'s first byte
'
  mutate_by "V12 NOSRC" "the vpnonly branch is removed" 'elif [ "$skind" = vpnonly ] && cutoff_pkgok "$srcunit"; then' \
    'elif false; then'
  mutate_by "V12 NOSRC" "the vpnonly branch's vpn_deferred_retry call is removed" "$VAPPLY" ''
  VLINE=$(grep -m1 -F 'deferred VPN apply only, no broadcast (NWP-20261211-11)' "$SUT")"
"
  mutate_by "V12 NOSRC" "the vpnonly reply moves before the apply" "$VAPPLY$VLINE$VREPLY" "$VREPLY$VAPPLY$VLINE"
  mutate_by "V13 NOSRC" "vpnonly with no srcunit runs the all-package pass" \
    'if [ "$skind" = vpnonly ] && [ -z "$srcunit" ]; then' 'if false; then'
  # NWP-20261220-03: the private-receiver read of bootwake_list.
  mutate_by P1 "the package-dump read is dropped" \
    'if _v=$(timeout -k 2 10 dumpsys package "$_p" </dev/null 2>/dev/null); then' 'if false; then'
  mutate_by P9 "the Receiver Resolver Table bound is ignored" \
    'inr = (s == "Receiver Resolver Table:");' 'inr = 1;'
  mutate_by P10 "the action match is a prefix" \
    's == "android.intent.action.LOCKED_BOOT_COMPLETED:" || s == "android.intent.action.BOOT_COMPLETED:" {' \
    'index(s, "android.intent.action.LOCKED_BOOT_COMPLETED") == 1 || index(s, "android.intent.action.BOOT_COMPLETED") == 1 {'
  mutate_by P11 "the next action does not end the boot action's entries" '          act && ind <= ai { act = 0 }
' ''
  mutate_by P4 "the package compare is dropped" 'if (index(f[j], P "/") == 1) {' 'if (index(f[j], "/") > 0) {'
  mutate_by P6 "the packages the query listed are dumped too" \
    'case "$_o$_bpc" in *" $_p "*) continue ;; esac' 'case "$_bpc" in *" $_p "*) continue ;; esac'
  mutate_by P12 "the private read's deadline is ignored" '[ "$(date +%s)" -lt "$_bpd" ] || break' ':'
  mutate_by P1 "the private count is left out of the log line" \
    ', $_bfq private receiver(s) found by the package dump (NWP-20261220-03)' ''
  mutate_by P8 "the private read's scratch is not removed" '    rm -f "$_bpf.p$_bpk"
' ''
  # NWP-20270103-02: the per-user component state of the private read.
  UNL='else if (!(k in dis)) un = 1'
  mutate_by P13 "P13M the disabled check is dropped" "$UNL" 'else un = 1'
  mutate_by P14 "P14M the user compare is dropped" 'inu = (n == U)' 'inu = 1'
  mutate_by P15 "P15M on is read as yes" 'if (on) print "on"' 'if (on) print "yes"'
  mutate_by P16 "P16M off when any matched receiver is disabled" "$UNL" 'else if (k in dis) nd = 1; else un = 1' \
    'else if (un) print "yes"' 'else if (un && !nd) print "yes"'
  mutate_by P17 "P17M only the /. form is resolved (a full name is prefixed too)" 'if (substr(k, 1, 1) == ".") k = P k' 'k = P k'
  mutate_by P18 "P18M the disabled compare is a prefix" "$UNL" \
    'else { x = 0; for (q in dis) if (index(q, k) == 1) x = 1; if (!x) un = 1 }'
  mutate_by P13 "P19M the left-out count is dropped from the log line" ', $_bfd left out as disabled for this user' ''
  # NWP-20261230-02: the woke list and the convsettle arm. WB is the arm's woke-list block, read from the script.
  WB=$(awk '/^          # NWP-20261230-02 \(CV1b/{on=1} on{print} on&&/^          esac$/{exit}' "$SUT")"
"
  case "$WB" in *converge.woke*) ;; *) no "MUTATION BROKEN: the woke-list block was not found"; WB="(none)" ;; esac
  mutate_by K3 "K-M1 the append is outside the flag case" '            measure|1)
              { cat "$_bf" >>' '            *)
              { cat "$_bf" >>'
  mutate_by K1 "K-M2 the append comes before the boot pass" "$WB" '' "$BO" "$WB$BO"
  mutate_by K4 "K-M3 the arm answers OK on exit 1" 'if [ "$_cvrc" = 0 ]; then echo "OK" > "$RES"' \
    'if [ "$_cvrc" -le 1 ]; then echo "OK" > "$RES"'
  mutate_by K4 "K-M4 the CE and DE dirs are swapped" 'converge-settle "$(pw "$name")" "$(pw "$pass")" "/data/user/$uid" "/data/user_de/$uid"' \
    'converge-settle "$(pw "$name")" "$(pw "$pass")" "/data/user_de/$uid" "/data/user/$uid"'
  mutate_by K4 "K-M5 the off arm runs the agent" '      *) echo "OK OFF" > "$RES"; chmod 600 "$RES"; exit 0 ;;' \
    '      *) "$AGENT" converge-settle "$(pw "$name")" "$(pw "$pass")" "/data/user/$uid" "/data/user_de/$uid" >> "$LOG" 2>&1; echo "OK OFF" > "$RES"; chmod 600 "$RES"; exit 0 ;;'
  mutate_by K4 "K-M6 the log line names the profile" 'rc=$_cvrc (NWP-20261230-02)' 'rc=$_cvrc session=$name (NWP-20261230-02)'
  # NWP-20270101-03: the own line of the convsettle arm. OWN ends at the next line's start, so it is the arm's only.
  OWN='    [ -s "$STATE/restore-receipts/converge.own" ] || converge_own_prep
'
  FH='    [ -f "$STATE/.fido2hmac" ] && _fh_v'
  mutate_by K5 "K-M7 the own line is removed" "$OWN$FH" "$FH"
  mutate_by K5 "K-M8 the own line moves after the agent call" "$OWN$FH" "$FH" '    _cvrc=$?
' '    _cvrc=$?
'"$OWN"
  mutate_by K6 "K-M9 the non-empty guard is dropped" "$OWN$FH" '    converge_own_prep
'"$FH"
  mutate_by K8 "K-M10 the own line moves before the flag case" "$OWN$FH" "$FH" '    # code only, never a package or the profile.
' '    # code only, never a package or the profile.
'"$OWN"
  rm -rf "$M"
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
