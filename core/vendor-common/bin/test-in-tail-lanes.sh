#!/usr/bin/env bash
# test-in-tail-lanes.sh [<nowhere_roamd.sh>] [--mutate] -- the landing tail of a sign-in: the Bluetooth reset runs as a
# background job beside the other tail steps and is joined before the IN line and the OK; every step logs a TIMING line
# (NWP-20261211-05; backlog §B 'A nearly empty profile takes about 85 s from submit to home; target under 60 s', causes 10
# and 11).
#
# WHY THIS IS COMMITTED. The landing branch of the `in)` arm ran about 10 s of steps one after another before
# `IN ... -> user` (lynx 2026112003). bt_reset (#154) reads only the chooser's bt-bond-* and bt-name-* files and writes
# the Bluetooth stores and user 0's Bluetooth name settings, which no other tail step touches, so it now runs as a job
# from the branch's first statement. It must still end before the OK: it clears the last profile's bonds, and removing
# data is never deferred. It must never start before the scope verdict: a refused sign-in never clears the phone's
# Bluetooth. A regression is silent on a device: a foreground bt_reset costs the sign-in its time back; a join after
# the OK lets the user land on the last profile's bonds; a missing result read as success logs a clear that never
# happened.
#
# The arm is EXTRACTED by anchor, never copied, and re-rooted to a temp tree, with the REAL qn, in_scope_tokens,
# ks_in_dir, acct_restore, acct_fetch, keystore_fetch, restore_media_tail and _restore_tail_prog. $AGENT is an executable
# stub; it creates the file NOWHERE_KEEP_READY names and waits (3 s at most) for the one NOWHERE_KEEP_WAIT names, as the
# agent's keep-list handoff does (NWP-20261122-21: #de runs as lane D beside the vault, #sys as lane S). Each
# tail helper is a stub that records `call <name> <ms>` (and `end <name> <ms>` when it sleeps) in one event file;
# `date` prints DATE except for the `+%s...` forms, so roam.log lines compare byte for byte. `_tlog` records
# `TIMING <label> <ms>`. Cases run under every shell found among bash, sh, dash and mksh (the device's /system/bin/sh).
#   T1  bt_reset sleeps 1.5 s, hold_ondemand 1 s: the bt start precedes the hold end and the hold start precedes the bt
#       end (they overlap); the bt end precedes the IN line; the bt line appears once, byte-identical to main's, with
#       the job's BT_RESTORED (3), before the IN line; no ERR line; OK 11; the private result dir is gone.
#       (bt sleeps 1.5 s, not 1 s: with equal sleeps a join after the IN line could still end first, by chance.)
#   T2  bt_reset returns 1: the ERR line once, no success line, OK 11, the private dir gone.
#   T3  the job's result file is removed before the join (by the reap stub, after the job wrote it): the ERR line, OK 11,
#       no private dir left in $STATE.
#   T3b the job's result holds a status and no count (`0 x`): the ERR line, OK 11.
#   T3c the private dir cannot be made: bt_reset still runs; the ERR line, OK 11.
#   T4  a #de exit 5 (BLANK NET): no bt_reset call at all, and no private dir. (NWP-20261122-21: the exit 5 is lane D's
#       status, read at the #de wait.)
#   T4b a #sys exit 5 (BLANK NET, lane S's status, which acct_restore reads; NWP-20261122-21): no bt_reset call, no
#       private dir.
#   T5  a landing sign-in logs each TIMING line once: lane-M, lane-A, lane-K, in-fg, in-join, in-tail-mediad,
#       in-tail-ks (NWP-20261228-13), in-tail-surface, in-tail-bt, in-tail-bt-wait, in-tail-hold, in-tail-claims, in-tail-reap, in-tail; and
#       (NWP-20261122-21) lane-D, lane-S, de-wait and sys-wait; no keep wait ran out.
#
#   bash test-in-tail-lanes.sh              # the cases
#   bash test-in-tail-lanes.sh --mutate     # ... plus mutants of roamd that must each CONVICT under every shell
#   bash test-in-tail-lanes.sh <old roamd>  # T1, T3 and T5 fail against origin/main's serial tail
#
# Pure logic -- no device. Exit 0 all pass, 1 a check failed, 2 the harness could not extract or run (never a pass).
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; -*) echo "usage: $0 [<nowhere_roamd.sh>] [--mutate]" >&2; exit 2 ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT   # every case root and mutant copy is made inside it

SHELLS=""; for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
[ -n "$SHELLS" ] || { echo "no shell to run under" >&2; exit 2; }
IDPROBE='_id="${KSH_VERSION:+ksh:$KSH_VERSION}${BASH_VERSION:+bash:$BASH_VERSION}"; [ -n "$_id" ] || _id=posix; _pr=none; command -v print >/dev/null 2>&1 && _pr=builtin'
REF_SH=""; command -v sh >/dev/null 2>&1 && REF_SH=$(sh -c "$IDPROBE; printf '%s|%s\n' \"\$_id\" \"\$_pr\"")
PRINT_SHIM='command -v print >/dev/null 2>&1 || print() { _pn=1; while [ $# -gt 0 ]; do case "$1" in -rn|-nr) _pn=0; shift ;; -r) shift ;; --) shift; break ;; *) break ;; esac; done; if [ "$_pn" = 1 ]; then printf "%s\n" "$*"; else printf "%s" "$*"; fi; }'
sq(){ printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
# idok <shell> <id file> -> 0 iff the file holds at least one line and every line is that shell's identity
idok(){
  local s="$1" f="$2" l n=0
  [ -s "$f" ] || return 1
  while IFS= read -r l; do
    n=$((n+1))
    case "$s" in
      bash) case "$l" in bash:*'|none') ;; *) return 1 ;; esac ;;
      dash) [ "$l" = 'posix|none' ] || return 1 ;;
      mksh) case "$l" in 'ksh:|'*) return 1 ;; ksh:?*'|builtin') ;; *) return 1 ;; esac ;;
      sh)   [ "$l" = "$REF_SH" ] || return 1 ;;
      *)    return 1 ;;
    esac
  done < "$f"
  [ "$n" -gt 0 ]
}

fn_of() { awk -v n="$2" '$0 == n "() {" {f=1} f{print} f&&/^\}$/{exit}' "$1"; }
arm_of() { awk -v a="  $2)" '$0 == a {f=1} f{print} f&&/^    ;;$/{exit}' "$1"; }
reroot() { printf '%s\n' "$1" | sed -E 's#([" ])/data/#\1$ROOT/data/#g'; }
nleft() { printf '%s\n' "$1" | sed -E 's/(^|[[:space:]])#.*$//' | sed 's#\$ROOT/data/##g' | grep -cE '(^|[^[:alnum:]_])/data/'; }

# The two Bluetooth lines of the landing, as origin/main writes them (with `date` printing DATE). The statements that
# write them must be in the arm byte for byte (checked at extraction).
BT_OK_STMT='        echo "[roamd] bt: device cleared, $BT_RESTORED profile file(s) restored (user $uid, login) $(date)" >> "$LOG"'
BT_ERR_STMT='        echo "[roamd] bt ERR: device NOT cleared at login (user $uid) -- see the bt ERR above $(date)" >> "$LOG"'
BT_OK_LINE='[roamd] bt: device cleared, 3 profile file(s) restored (user 11, login) DATE'
BT_ERR_LINE='[roamd] bt ERR: device NOT cleared at login (user 11) -- see the bt ERR above DATE'
TIMINGS='lane-M lane-A lane-K lane-D lane-S de-wait sys-wait in-fg in-join in-tail-mediad in-tail-ks in-tail-surface in-tail-bt in-tail-bt-wait in-tail-hold in-tail-claims in-tail-reap in-tail'

# The agent: one process per call; sim/case sets RC_<scope> and SL_<scope> (seconds).
AGENT_SRC='#!/bin/sh
R=$(dirname "$0")
case "$1" in restore) ;; *) exit 1 ;; esac
case "$3" in pw-*) ;; *) echo "bare-profile $3" >> "$R/sim/events"; exit 1 ;; esac   # NWP-20261218-06: the profile arrives through pw
case "$3" in *"#"*) sc=${3#*#} ;; *) sc=vault ;; esac
. "$R/sim/case"
eval "rc=\${RC_$sc:-0}; sl=\${SL_$sc:-0}"
echo "start $sc $(date +%s%3N)" >> "$R/sim/events"
case "$sc" in
  vault) printf "org.example.held\n" > "$R/state/claims.seed" ;;
  apps) mkdir -p "$5/x.app"; : > "$5/x.app/base.apk"; : > "$5/manifest.tsv" ;;
  sys) mkdir -p "$5/ce"; echo rows > "$5/ce/accounts_ce.db" ;;
  keys) : > "$5/x.keys" ;;
esac
# THE KEEP-LIST HANDOFF (NWP-20261122-21): the vault signals, the #de restore waits for the signal
[ -z "${NOWHERE_KEEP_READY:-}" ] || : > "$NOWHERE_KEEP_READY"
if [ -n "${NOWHERE_KEEP_WAIT:-}" ]; then
  n=0; while [ ! -e "$NOWHERE_KEEP_WAIT" ] && [ "$n" -lt 60 ]; do sleep 0.05; n=$((n+1)); done
  [ -e "$NOWHERE_KEEP_WAIT" ] || echo "keepwait-timeout $sc" >> "$R/sim/events"
fi
sleep "$sl"
echo "end $sc $(date +%s%3N)" >> "$R/sim/events"
exit "$rc"
'

suite() {  # suite <roamd.sh> <shell> [quiet] -> 0 all ok, 1 a case failed, 2 the harness could not run
  local f="$1" SH="$2" quiet="${3:-}" p=0 x=0 QN IST KID ACR ACF KSF IEL RTP RMT IN RI R S n PF tl NOID=0 WRONGSH=0 HARN="" HARNN=0 HARN1=""
  say() { [ -n "$quiet" ] || printf '%s\n' "$1"; }
  chk() {
    local l="$1"; shift
    if "$@"; then p=$((p+1)); say "  ok    [$SH] $l"; else x=$((x+1)); say "  FAIL  [$SH] $l"; fi
  }
  eqv() { [ "$1" = "$2" ]; }
  holds() { [ -f "$1" ] && [ "$(cat "$1")" = "$2" ]; }
  ncall() { local c; c=$(grep -cE -- "^call $1( |\$)" "$R/sim/events" 2>/dev/null); printf '%s' "${c:-0}"; }
  # msof <call|end> <name>: that event's ms, or empty
  msof() { sed -n "s/^$1 $2 \\([0-9][0-9]*\\)\$/\\1/p" "$R/sim/events" | head -n 1; }
  # lt <a> <b>: both numbers, a < b
  lt() { case "$1$2" in ''|*[!0-9]*) return 1 ;; esac; [ -n "$1" ] && [ -n "$2" ] && [ "$1" -lt "$2" ]; }
  # logln <exact line>: its first line number in roam.log, or 0;  logn <exact line>: how many times it is there
  logln() { local c; c=$(grep -nxF -- "$1" "$R/roam.log" 2>/dev/null | head -n 1 | cut -d: -f1); printf '%s' "${c:-0}"; }
  logn() { local c; c=$(grep -cxF -- "$1" "$R/roam.log" 2>/dev/null); printf '%s' "${c:-0}"; }
  inln() { local c; c=$(grep -n '^\[roamd\] IN "prof" -> user 11 ' "$R/roam.log" 2>/dev/null | head -n 1 | cut -d: -f1); printf '%s' "${c:-0}"; }
  # nodir: every dir the arm made with mktemp is gone
  nodir() {
    local d
    while IFS= read -r d; do [ -n "$d" ] && [ -e "$d" ] && return 1; done < "$R/sim/mktemps"
    return 0
  }
  ntiming() { local c; c=$(grep -c "^TIMING $1 [0-9][0-9]*\$" "$R/sim/tlog" 2>/dev/null); printf '%s' "${c:-0}"; }

  QN=$(fn_of "$f" qn); IST=$(fn_of "$f" in_scope_tokens); KID=$(fn_of "$f" ks_in_dir)
  ACR=$(fn_of "$f" acct_restore); KSF=$(fn_of "$f" keystore_fetch)
  # NWP-20261219-01: lane K's #drm fetch is test-drm-roam.sh's; here it stages nothing and answers 0
  [ -z "$KSF" ] || KSF="$KSF
drm_fetch() { return 0; }"
  ACF=$(fn_of "$f" acct_fetch)   # NWP-20261122-21: lane S's #sys restore; absent before it (acct_restore restored itself)
  RTP=$(fn_of "$f" _restore_tail_prog); RMT=$(fn_of "$f" restore_media_tail)
  IN=$(arm_of "$f" in)
  IEL=$(fn_of "$f" in_lanes_early)   # NWP-20261211-04: lanes M and K start beside the vault; absent before it
  [ -n "$IEL" ] || IEL='in_lanes_early() { return 0; }'
  for n in QN IST KID ACR KSF RTP RMT; do
    eval "[ -n \"\$$n\" ]" || { echo "EXTRACTION FAILED: a function ($n) not found in $f" >&2; return 2; }
  done
  case "$IN" in *'"${name}#de"'*'echo "OK $uid" > "$RES"'*) ;;
    *) echo "EXTRACTION FAILED: the in arm in $f" >&2; return 2 ;; esac
  for n in "$BT_OK_STMT" "$BT_ERR_STMT"; do
    [ "$(printf '%s\n' "$IN" | grep -cxF -- "$n")" = 1 ] || { echo "EXTRACTION FAILED: a Bluetooth line is not, once and byte for byte, in the in arm of $f: $n" >&2; return 2; }
  done
  RI=$(reroot "$IN"); ACR=$(reroot "$ACR"); ACF=$(reroot "$ACF"); IEL=$(reroot "$IEL")
  RMT=$(printf '%s\n' "$RMT" | sed '1s/^restore_media_tail() {$/_rmt_real() {/')
  n=$(nleft "$RI$ACR$ACF$KSF$IEL$RMT$RTP")
  [ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: $n absolute /data path(s) left in live code" >&2; return 2; }

  harness_check() {
    local e
    e=$(grep -m1 -E 'not found|unbound variable|parameter not set|syntax error|Syntax error|bad substitution|Bad substitution|BARRIER TIMEOUT' "$1/sim/stderr" 2>/dev/null)
    [ -z "$e" ] || { HARN="$HARN [$e]"; HARNN=$((HARNN+1)); [ -n "$HARN1" ] || HARN1="$e"; }
  }
  idcheck() {
    if [ ! -s "$1/sim/shell.id" ]; then NOID=1
    elif ! idok "$SH" "$1/sim/shell.id"; then WRONGSH=1; fi
  }
  mkrunner() {  # mkrunner <file> <root>
    {
      printf '%s; printf "%%s|%%s\\n" "$_id" "$_pr" >> %s\n' "$IDPROBE" "$(sq "$2/sim/shell.id")"
      printf '%s\n' "$PRINT_SHIM"
      printf 'set -u\n'
      printf 'ROOT=%s; uid=11; op=in; name=prof; pass=pw; keymode=""; srcunit=""; sesec=""\n' "$(sq "$2")"
      cat <<'STUB'
LOG="$ROOT/roam.log"; RES="$ROOT/res"; STATE="$ROOT/state"; USERDIR="$ROOT/data/user/$uid"; AGENT="$ROOT/agent"
KS_IN="$ROOT/data/nowhere/keystore-in"
unset NOWHERE_PROGRESS NOWHERE_DOWNLOAD_WORKERS
. "$ROOT/sim/case"
_ms() { command date +%s%3N; }
date() { case "${1:-}" in +%s*) command date "$@" ;; *) printf 'DATE\n' ;; esac; }
rec() { printf 'call %s %s\n' "$1" "$(_ms)" >> "$ROOT/sim/events"; }
recend() { printf 'end %s %s\n' "$1" "$(_ms)" >> "$ROOT/sim/events"; }
pw() { printf 'pw-%s\n' "$1"; }   # NWP-20261218-06: carries its value, so the agent stub sees the profile staged, never bare
pwv() { [ -z "$1" ] || pw "$1"; }
_tlog() { printf 'TIMING %s %s\n' "$1" "$(( $(_ms) - ${2:-0} ))" >> "$ROOT/sim/tlog"; }
od_fetch_data() { return 0; }; od_listed() { return 1; }; od_block_app() { return 0; }; od_unblock_app() { :; }; od_pending_clear() { :; }; od_block_installed() { :; }; od_shipped_prep() { return 0; }; od_park_var() { :; }; od_unf_path() { echo "$STATE/odfetch.$1/unfetched.$2"; }
_pc() { _PC=""; }   # NWP-20261224-10: the processes count reads nothing here
_sum0=0; _sumt=0; _sum0p=""; _sump=""; _se_v=""; _fh_v=""
acct_mark_file() { return 1; }
sleep() { command sleep 0.05; }
mktemp() {
  [ -e "$ROOT/sim/nomktemp" ] && return 1
  _mt=$(command mktemp "$@") || return 1
  printf '%s\n' "$_mt" >> "$ROOT/sim/mktemps"; printf '%s\n' "$_mt"
}
for t in usb_host remap_media_db insert_deferred_media remap_tree reown_ext_appdata keystore_push uiderrors_floor_take _ssum rec_base_call rec_base_sms rec_base_contact rec_base_event; do
  eval "$t() { :; }"
done
for t in relabel_launcher rescan_media ks_signin_reset keystore_restore tz_surface sroam_surface od_parked_report \
         reap_stale_ondemand uiderrors_floor_commit stop_mediad; do
  eval "$t() { rec $t; }"
done
restore_media_tail() { rec restore_media_tail; _rmt_real "$@"; }
remap_per_pkg() { :; }
restorecon() { :; }
bt_reset() {
  rec bt_reset
  [ -z "${BT_SL:-}" ] || command sleep "$BT_SL"
  BT_RESTORED=3
  echo "[stub] bt_reset end" >> "$LOG"; recend bt_reset
  if [ -n "${BT_RC:-}" ]; then return "$BT_RC"; fi
  return 0
}
hold_ondemand() { rec hold_ondemand; [ -z "${HO_SL:-}" ] || command sleep "$HO_SL"; recend hold_ondemand; }
# T3 / T3b: the last foreground step before the join removes (or spoils) the job's result once the job wrote it.
# Bounded: a timeout is a harness error, never a conviction. No private dir (an arm that makes none): nothing to do.
reap_orphan_provisioned() {
  rec reap_orphan_provisioned
  [ -n "${SPOIL:-}" ] || return 0
  [ -s "$ROOT/sim/mktemps" ] || return 0
  _d=$(head -n 1 "$ROOT/sim/mktemps"); _bw=0
  while [ ! -s "$_d/bt" ]; do
    _bw=$((_bw+1)); [ "$_bw" -lt 200 ] || { echo "BARRIER TIMEOUT: the Bluetooth job's result never appeared" >&2; return 0; }
    command sleep 0.05
  done
  case "$SPOIL" in rm) command rm -f "$_d/bt" ;; *) printf '%s\n' "$SPOIL" > "$_d/bt" ;; esac
}
STUB
      printf '%s\n' "$QN" "$IST" "$KID" "$ACR" "$ACF" "$KSF" "$IEL" "$RTP" "$RMT"
      printf 'case "$op" in\n%s\nesac\n' "$RI"
    } > "$1"
  }
  mkroot() {  # mkroot <case lines>
    R=$(mktemp -d -p "$W"); S="$R/state"
    mkdir -p "$R/sim" "$S" "$R/data/nowhere" "$R/data/user/11/com.nowhere.chooser/files" \
      "$R/data/user/0/com.nowhere.chooser/files" "$R/data/system/users/11" "$R/data/user_de/11" "$R/data/media/11"
    : > "$R/sim/events"; : > "$R/sim/mktemps"; : > "$R/sim/tlog"
    printf '%s\n' "$1" > "$R/sim/case"
    printf '%s' "$AGENT_SRC" > "$R/agent"; chmod +x "$R/agent"
    return 0
  }
  run_in() {
    mkrunner "$R/sim/run.sh" "$R"
    "$SH" "$R/sim/run.sh" >/dev/null 2>>"$R/sim/stderr"
    harness_check "$R"
    idcheck "$R"
  }
  errlanded() {  # errlanded <id>: the ERR line once, no success line, before the IN line; OK 11; no private dir
    chk "$1 the bt ERR line, once" eqv "$(logn "$BT_ERR_LINE")" 1
    chk "$1 no bt success line" eqv "$(logn "$BT_OK_LINE")" 0
    chk "$1 the ERR line precedes the IN line" eval '[ "$(logln "$BT_ERR_LINE")" -gt 0 ] && [ "$(logln "$BT_ERR_LINE")" -lt "$(inln)" ]'
    chk "$1 the reply is OK 11" holds "$R/res" "OK 11"
    chk "$1 no private dir left in \$STATE" nodir
  }

  PF=$(mktemp -p "$W") || return 2
  mkrunner "$PF" "$W"
  if ! "$SH" -n "$PF" 2>/dev/null; then
    command rm -f "$PF"; chk "THE ARM DOES NOT PARSE under $SH" false; return 1
  fi
  command rm -f "$PF"

  say "== T1: bt_reset (1.5 s) runs beside hold_ondemand (1 s), and ends before the IN line =="
  mkroot 'BT_SL=1.5; HO_SL=1'; run_in
  chk "T1 the bt start precedes the hold end ($(msof call bt_reset) < $(msof end hold_ondemand))" \
    lt "$(msof call bt_reset)" "$(msof end hold_ondemand)"
  chk "T1 the hold start precedes the bt end ($(msof call hold_ondemand) < $(msof end bt_reset))" \
    lt "$(msof call hold_ondemand)" "$(msof end bt_reset)"
  chk "T1 the bt end precedes the IN line" eval '[ "$(logln "[stub] bt_reset end")" -gt 0 ] && [ "$(logln "[stub] bt_reset end")" -lt "$(inln)" ]'
  chk "T1 the bt success line, once, byte-identical to main's (with the job's count)" eqv "$(logn "$BT_OK_LINE")" 1
  chk "T1 the bt line precedes the IN line" eval '[ "$(logln "$BT_OK_LINE")" -gt 0 ] && [ "$(logln "$BT_OK_LINE")" -lt "$(inln)" ]'
  chk "T1 no bt ERR line" eqv "$(logn "$BT_ERR_LINE")" 0
  chk "T1 one bt_reset call" eqv "$(ncall bt_reset)" 1
  chk "T1 the reply is OK 11" holds "$R/res" "OK 11"
  chk "T1 the private result dir is gone" nodir
  [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
  command rm -rf "$R"

  say ""
  say "== T2: bt_reset fails: the ERR line, and the sign-in lands =="
  mkroot 'BT_RC=1'; run_in
  errlanded T2
  [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
  command rm -rf "$R"

  say ""
  say "== T3: the job's result is gone at the join: read as failed =="
  mkroot 'SPOIL=rm'; run_in
  errlanded T3
  chk "T3 a private dir was made in \$STATE (and is gone)" eval '[ -s "$R/sim/mktemps" ] && case "$(head -n 1 "$R/sim/mktemps")" in "$S"/*) true ;; *) false ;; esac'
  [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
  command rm -rf "$R"
  say "== T3b: the job's result holds no count: read as failed =="
  mkroot "SPOIL='0 x'"; run_in
  errlanded T3b
  [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
  command rm -rf "$R"
  say "== T3c: the private dir cannot be made: bt_reset still runs, read as failed =="
  mkroot ''; : > "$R/sim/nomktemp"; run_in
  errlanded T3c
  chk "T3c bt_reset still ran" eqv "$(ncall bt_reset)" 1
  [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
  command rm -rf "$R"

  say ""
  say "== T4: a #de exit 5 (BLANK NET): no bt_reset at all =="
  mkroot 'RC_de=5'; run_in
  chk "T4 the reply is exactly BLANK NET" holds "$R/res" "BLANK NET"
  chk "T4 no bt_reset call" eqv "$(ncall bt_reset)" 0
  chk "T4 no bt line of either kind" eqv "$(logn "$BT_OK_LINE")$(logn "$BT_ERR_LINE")" 00
  chk "T4 no private dir left" nodir
  [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
  command rm -rf "$R"
  say "== T4b: a #sys exit 5 (lane S's status; BLANK NET): no bt_reset at all =="
  mkroot 'RC_sys=5'; run_in
  chk "T4b the reply is exactly BLANK NET" holds "$R/res" "BLANK NET"
  chk "T4b no bt_reset call" eqv "$(ncall bt_reset)" 0
  chk "T4b no bt line of either kind" eqv "$(logn "$BT_OK_LINE")$(logn "$BT_ERR_LINE")" 00
  chk "T4b no private dir left" nodir
  [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
  command rm -rf "$R"

  say ""
  say "== T5: a landing sign-in logs each TIMING line once =="
  mkroot ''; run_in
  for tl in $TIMINGS; do
    chk "T5 one TIMING $tl ($(ntiming "$tl"))" eqv "$(ntiming "$tl")" 1
  done
  chk "T5 no keep wait ran out (lane D's wait ended by the vault's signal)" eqv "$(grep -c '^keepwait-timeout ' "$R/sim/events")" 0
  chk "T5 the reply is OK 11" holds "$R/res" "OK 11"
  [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
  command rm -rf "$R"

  say ""
  chk "the harness ran clean (no undefined function, unbound variable or parse error)" eqv "$HARN" ""
  if [ "$NOID" = 1 ]; then echo "HARNESS ERROR: a runner left no identity: $SH did not launch it" >&2; return 2; fi
  if [ -n "$HARN" ]; then echo "HARNESS ERROR: a runner under $SH failed at run time, in $HARNN case(s); the first: $HARN1" >&2; return 2; fi
  chk "identity: every case ran under $SH" eqv "$WRONGSH" 0
  say "  -- [$SH] $p passed, $x failed"
  [ "$x" = 0 ]
}

echo "the sign-in's landing tail: $SUT"
echo "shells:$SHELLS"
echo "sh identity: $REF_SH"
rc=0
for s in $SHELLS; do
  suite "$SUT" "$s"; r=$?
  if [ "$r" = 2 ]; then rc=2; elif [ "$r" != 0 ] && [ "$rc" = 0 ]; then rc=1; fi
done
if [ "$MUTATE" = no ]; then exit "$rc"; fi
[ "$rc" = 0 ] || exit "$rc"

# --- mutants ------------------------------------------------------------------------------------------------
# Each is one exact-text transform of roamd (python, bytes); one that changes nothing, or whose anchor matches other
# than once, is a failure of the suite. A mutant is CONVICTED only by a failing check under EACH shell; a harness error
# never convicts.
mutate_to() {
  python3 - "$1" "$SUT" "$2" <<'PY'
import sys
m, src, dst = sys.argv[1:]
s = open(src).read()
START = '      _ttail=$(_ms); _pc; _ttp=$_PC; _btrd=$(mktemp -d -p "$STATE" 2>> "$LOG") || _btrd=""\n'
JOB = '      ( _tbt=$(_ms); _pc; _tbtp=$_PC; bt_reset "$USERDIR"; _btjrc=$?; [ -z "$_btrd" ] || echo "$_btjrc ${BT_RESTORED:-}" > "$_btrd/bt" 2>> "$LOG"; _tlog in-tail-bt "$_tbt"; _ssum tail_bt "$_tbt" "${_tbtp:-}" ) &\n'
PID = '      _btpid=$!\n'
VERDICT = '    if [ -n "$_innet" ]; then\n'
JOIN_HEAD = '      _tit=$(_ms); _pc; _titp=$_PC; wait "$_btpid" 2>/dev/null; _tlog in-tail-bt-wait "$_tit"\n'
JOIN_TAIL = '      unset _btrd _btpid _btjrc _btjn _tit _ttail _ttp _titp _tks _tksp\n'
IN_LINE = '      print -r -- "[roamd] IN $(qn "$name") -> user $uid ($(in_scope_tokens "$_derc" "$_mdrc")) $(date)" >> "$LOG"\n'
def one(a):
    if s.count(a) != 1:
        sys.exit('%s: an anchor matched %d times (want 1): %r' % (m, s.count(a), a[:80]))
if m == 'B1':     # bt_reset back in the foreground, at the job's place
    one(JOB); s = s.replace(JOB, JOB.replace(' ) &\n', ' )\n'), 1)
elif m == 'B2':   # the job joined after the IN line
    one(JOIN_HEAD); one(JOIN_TAIL); one(IN_LINE)
    i = s.index(JOIN_HEAD); j = s.index(JOIN_TAIL) + len(JOIN_TAIL)
    blk = s[i:j]; s = s[:i] + s[j:]
    s = s.replace(IN_LINE, IN_LINE + blk, 1)
elif m == 'B3':   # a missing result read as success
    a = '      _btjrc=1; _btjn=""\n'; one(a); s = s.replace(a, '      _btjrc=0; _btjn=0\n', 1)
elif m == 'B4':   # the job started before the verdict
    one(START + JOB + PID); one(VERDICT)
    s = s.replace(START + JOB + PID, '', 1)
    s = s.replace(VERDICT, START + JOB + PID + VERDICT, 1)
elif m == 'M1':   # a TIMING line dropped
    a = '      _tlog in-tail-claims "$_tit"\n'; one(a); s = s.replace(a, '', 1)
elif m == 'M2':   # lane D's status not read (NWP-20261122-21)
    a = '        if [ -f "$_inlanes/D" ]; then read -r _derc < "$_inlanes/D" || _derc=1; fi\n'; one(a); s = s.replace(a, '', 1)
elif m == 'M3':   # lane S's status ignored (NWP-20261122-21)
    a = 'if [ -n "$_slrc" ]; then acct_restore "$uid" "$_slrc"; else acct_restore "$uid"; fi; _acrc=$?'
    one(a); s = s.replace(a, 'acct_restore "$uid" 0; _acrc=$?', 1)
elif m == 'M4':   # the TIMING sys-wait line dropped (NWP-20261122-21)
    a = '        _tlog sys-wait "$_sumt"\n'; one(a); s = s.replace(a, '', 1)
elif m == 'C1':   # control
    one(PID); s = s.replace(PID, PID + '      # a comment the cases cannot see\n', 1)
open(dst, 'w').write(s)
PY
}
MFAIL=0
# mut <id> <want: convict|survive> <description>
mut() {
  local id="$1" want="$2" desc="$3" t s r
  t=$(mktemp -p "$W") || exit 2
  if ! mutate_to "$id" "$t" || cmp -s "$t" "$SUT"; then echo "  FAIL  mutant did not apply: $id $desc"; MFAIL=1; command rm -f "$t"; return; fi
  for s in $SHELLS; do
    suite "$t" "$s" quiet >/dev/null 2>&1; r=$?
    if [ "$want" = convict ]; then
      if [ "$r" = 1 ]; then echo "  ok    CONVICTED [$s]: $id $desc"
      else echo "  FAIL  NOT CONVICTED [$s] (rc=$r): $id $desc"; MFAIL=1; fi
    else
      if [ "$r" = 0 ]; then echo "  ok    SURVIVED as it must [$s]: $id $desc"
      else echo "  FAIL  the control mutant did not survive [$s] (rc=$r): $id $desc"; MFAIL=1; fi
    fi
  done
  command rm -f "$t"
}
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 on this host -- the mutants did NOT run" >&2; exit 2; }
echo "== mutants (each must CONVICT under every shell found) =="
mut B1 convict "bt_reset back in the foreground (T1: the hold starts after the bt end)"
mut B2 convict "the Bluetooth job joined after the IN line (T1: the bt end and the bt line follow the IN line)"
mut B3 convict "a missing result read as success (T3: the success line, no ERR line)"
mut B4 convict "the Bluetooth job started before the verdict (T4: bt_reset runs on a BLANK NET sign-in)"
mut M1 convict "the TIMING in-tail-claims line dropped (T5: no TIMING in-tail-claims)"
mut M2 convict "lane D's status not read (T4: a #de exit 5 reads as 1, the sign-in lands and bt_reset runs)"
mut M3 convict "lane S's status ignored (T4b: acct_restore told 0 for a #sys exit 5, the sign-in lands)"
mut M4 convict "the TIMING sys-wait line dropped (T5: no TIMING sys-wait)"
mut C1 survive "control: a comment line added (must SURVIVE)"
[ "$MFAIL" = 0 ] || exit 1
echo "all mutants convicted, the control survived"
