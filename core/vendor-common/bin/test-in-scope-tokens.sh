#!/usr/bin/env bash
# test-in-scope-tokens.sh [<nowhere_roamd.sh>] [--mutate] -- a sign-in's `[roamd] IN ... -> user N (...)` line names a
# #de or #media restore that was skipped or failed, instead of always printing `(+de +media)` (NWP-20261113-15;
# backlog §A ⚠ A TRANSIENT DIAL FAILURE OFFERS THE USER A DESTRUCTIVE ROLLBACK).
#
# WHY THIS IS COMMITTED. The `in)` arm runs the #de and #media restores best-effort and dropped both exit statuses,
# then printed the fixed literal `(+de +media)`. On lynx 2026102201 (NWP-20261024-18) Wi-Fi was cut during the #media
# chunk download: roam.log read `ERR: fetch chunk 80 ...` and then `IN "odtest30" -> user 18 (+de +media)`, a sign-in
# called restored although #media had failed. The arm now keeps each status (_derc / _mdrc, or `skip` when the per-user
# dir is absent) and prints in_scope_tokens of them. This suite runs the REAL in_scope_tokens and the REAL two
# capture-and-tail segments of the arm under every shell found, and checks the landing line's source.
# NWP-20261122-21: the #de restore runs as lane D beside the vault (in_lanes_early), and the arm's #de segment waits for
# the lane and reads its status file; with no lane D it restores in the foreground, as before. The S cases run the #de
# segment both ways: `fg` (no lane), and `lane` / `stop`, where the REAL lane D block of in_lanes_early (from its
# `if [ -d "$DEDIR" ]` to its `fi`) starts first, so its status reaches _derc through the file, as on a device.
#
#   bash test-in-scope-tokens.sh              # the cases
#   bash test-in-scope-tokens.sh --mutate     # ... plus mutants of roamd that must each CONVICT under every shell
#
# Pure logic -- no device. Exit 0 all pass, 1 a check failed, 2 the harness could not extract (never a pass).
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SELF="$0"
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT   # every case root and mutant copy is made inside it

SHELLS=""
if [ -n "${IST_SHELLS:-}" ]; then SHELLS="$IST_SHELLS"
else for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done; fi

arm_of() { awk -v a="  $2)" '$0 == a {f=1} f{print} f&&/^    ;;$/{exit}' "$1"; }
fn_of() { awk -v a="$2() {" '$0 == a {f=1} f{print} f&&/^}$/{exit}' "$1"; }
codeonly() { grep -vE '^[[:space:]]*#' ; }
# seg_of <code> <var> [<n>]: from `<indent><var>=skip` (alone, or first of `; `-separated assignments: the #de line
# also clears _derl since NWP-20261122-21) through the <n>th (default 1st) `<indent>fi` after it (the
# capture and the tail), at any indent: since NWP-20261124-05 the #media segment sits deeper than the #de one, and since
# NWP-20261211-04 it is in in_lanes_early, where the capture (stoppable) and the tail are two ifs at one indent
seg_of() {
  printf '%s\n' "$1" | awk -v v="$2=skip" -v n="${3:-1}" '
    !f && match($0, /^ +/) && (substr($0, RLENGTH + 1) == v || index(substr($0, RLENGTH + 1), v "; ") == 1) { f = 1; e = substr($0, 1, RLENGTH) "fi" }
    f { print } f && $0 == e && ++k == n { exit }'
}
# lane_of <code>: lane D's block, from `    if [ -d "$DEDIR" ]; then` through its `    fi` (NWP-20261122-21)
lane_of() { printf '%s\n' "$1" | awk '$0 == "    if [ -d \"$DEDIR\" ]; then" {f=1} f{print} f&&$0 == "    fi"{exit}'; }

LANDING='      print -r -- "[roamd] IN $(qn "$name") -> user $uid ($(in_scope_tokens "$_derc" "$_mdrc")) $(date)" >> "$LOG"'

suite() {  # suite <roamd.sh> <quiet|""> -> 0 all ok, 1 a check failed, 2 the harness could not extract
  local f="$1" quiet="${2:-}" p=0 x=0 FN IN IEL CODE SDE SMD LD n sh s m out
  say() { [ -n "$quiet" ] || printf '%s\n' "$1"; }
  chk() {
    local l="$1"; shift
    if "$@"; then p=$((p+1)); say "  ok    $l"; else x=$((x+1)); say "  FAIL  $l"; fi
  }

  FN=$(fn_of "$f" in_scope_tokens)
  [ -n "$FN" ] || { echo "EXTRACTION FAILED: in_scope_tokens in $f" >&2; return 2; }
  IN=$(arm_of "$f" in)
  [ -n "$IN" ] || { echo "EXTRACTION FAILED: the in arm in $f" >&2; return 2; }
  IEL=$(fn_of "$f" in_lanes_early)   # NWP-20261211-04: lane M (#media) starts in it, beside the vault restore
  [ -n "$IEL" ] || { echo "EXTRACTION FAILED: in_lanes_early in $f" >&2; return 2; }
  CODE=$(printf '%s\n%s\n' "$IN" "$IEL" | codeonly)
  # NWP-20261122-21: the #de segment is two ifs at one indent, the lane wait (or the foreground restore) and the tail
  SDE=$(seg_of "$CODE" _derc 2); SMD=$(seg_of "$IEL" _mdrc 2 | codeonly); LD=$(lane_of "$IEL" | codeonly)
  [ -n "$SDE" ] || { echo "EXTRACTION FAILED: the #de capture segment (_derc=skip ... fi ... fi) in the in arm" >&2; return 2; }
  [ -n "$SMD" ] || { echo "EXTRACTION FAILED: the #media capture segment (_mdrc=skip ... fi ... fi) in in_lanes_early" >&2; return 2; }
  case "$LD" in *'_inkr='*'"${name}#de"'*'> "$_inlanes/D"'*'_dpid=$!'*) ;;
    *) echo "EXTRACTION FAILED: lane D (if [ -d \"\$DEDIR\" ] ... _dpid=\$! ... fi) in in_lanes_early" >&2; return 2 ;; esac
  printf '%s\n' "$FN" > "$W/fn.sh"
  printf '%s\n' "$SDE" > "$W/seg-de.sh"
  printf '%s\n' "$SMD" > "$W/seg-media.sh"
  printf '%s\n' "$LD" > "$W/lane-de.sh"

  # tok <shell> <derc> <mdrc>: what the real helper prints
  tok() { "$1" -c '. "$1"; in_scope_tokens "$2" "$3"' _ "$W/fn.sh" "$2" "$3" 2>&1; }
  # seg <shell> <de|media> <dir present 0|1> <agent rc> [fg|lane|stop] [owned]: runs the real segment; prints
  # `<rc var>|<tail calls>|<agent calls>|<remap_per_pkg's second argument>`. For #de, `fg` (the default) is no lane D;
  # `lane` runs the real lane D block first; `stop` does too, with the vault-failure arm's stop file already written.
  # `owned` plants $_inlanes/de-owned, the marker the agent leaves when it owned DIR whole.
  seg() {
    local root
    root=$(mktemp -d -p "$W")
    mkdir -p "$root/user_de" "$root/media" "$root/lanes"
    [ "$3" = 1 ] && mkdir -p "$root/user_de/11" "$root/media/11"
    [ "${5:-fg}" = stop ] && : > "$root/lanes/stop"
    [ "${6:-}" = owned ] && : > "$root/lanes/de-owned"   # NWP-20261122-21: the marker a restore that owned DIR leaves
    cat > "$root/case.sh" <<CASE
ROOT="$root"; LOG="\$ROOT/log"; uid=11; name=prof; pass=pw; AGENT=agent_sim; SIM_RC=$4
DEDIR="\$ROOT/user_de/11"; MEDIADIR="\$ROOT/media/11"   # the segment starts after the arm's own two assignments
_inlanes="\$ROOT/lanes"; _inshare=6; _inpb=""   # NWP-20261211-04: lane M's pid file and stop check
_dpid=""; _inkr=""; _tlanes=0   # NWP-20261122-21: in_lanes_early's own setup of lane D's variables
: > "\$ROOT/calls"
pw() { printf '%s\n' x; }
pwv() { [ -z "\$1" ] || pw "\$1"; }
_se_v=""; _fh_v=""   # set at the top level in the script (NWP-20261205-18)
agent_sim() { echo "agent \$1 \$3" >> "\$ROOT/calls"; return "\$SIM_RC"; }
_ms() { echo 0; }
_pc() { _PC=""; }   # NWP-20261224-10
_tlog() { :; }
_ssum() { :; }
remap_per_pkg() { echo tail >> "\$ROOT/calls"; printf '%s' "\${2:-}" > "\$ROOT/remaparg"; }   # NWP-20261122-21: DIR [owned]
rescan_media() { :; }   # NWP-20261113-45: the #media tail calls it after the reown
restorecon() { :; }
restore_media_tail() { echo tail >> "\$ROOT/calls"; }
od_park_var() { :; }   # NWP-20261130-03
[ "$2" = de ] && [ "${5:-fg}" != fg ] && . "$W/lane-de.sh"
. "$W/seg-$2.sh"
if [ "$2" = de ]; then v="\$_derc"; else v="\$_mdrc"; fi
printf '%s|%s|%s|%s' "\$v" "\$(grep -c '^tail\$' "\$ROOT/calls")" "\$(grep -c '^agent ' "\$ROOT/calls")" "\$(cat "\$ROOT/remaparg" 2>/dev/null)"
CASE
    "$1" "$root/case.sh" 2>&1
  }

  for sh in $SHELLS; do
    say "== $sh"
    out=$(tok "$sh" 0 0);       chk "T1 [$sh] (0,0) -> '+de +media', the old literal byte for byte (got '$out')" [ "$out" = "+de +media" ]
    out=$(tok "$sh" 0 5);       chk "T2 [$sh] (0,5) -> '+de !media(rc=5)' (got '$out')" [ "$out" = "+de !media(rc=5)" ]
    out=$(tok "$sh" 1 0);       chk "T3 [$sh] (1,0) -> '!de(rc=1) +media' (got '$out')" [ "$out" = "!de(rc=1) +media" ]
    out=$(tok "$sh" skip 0);    chk "T4 [$sh] (skip,0) -> '-de +media' (got '$out')" [ "$out" = "-de +media" ]
    out=$(tok "$sh" skip skip); chk "T5 [$sh] (skip,skip) -> '-de -media' (got '$out')" [ "$out" = "-de -media" ]
    # out is `<rc>|<tail calls>|<agent calls>|<remap arg>`; for #de, each mode is named in the label (NWP-20261122-21)
    for s in de media de:lane; do
      m=fg; case "$s" in *:*) m=${s#*:}; s=${s%%:*} ;; esac
      [ "$s" = de ] && s="de ($m)"   # the label; seg reads the scope from its first word
      out=$(seg "$sh" "${s%% *}" 1 0 "$m"); chk "S1 [$sh] #$s restore exit 0 -> rc 0, the tail runs once (got '$out')" [ "$out" = "0|1|1|" ]
      out=$(seg "$sh" "${s%% *}" 1 5 "$m"); chk "S2 [$sh] #$s restore exit 5 -> rc 5, no tail (got '$out')" [ "$out" = "5|0|1|" ]
      out=$(seg "$sh" "${s%% *}" 0 0 "$m"); chk "S3 [$sh] #$s dir absent -> skip, no restore and no tail (got '$out')" [ "$out" = "skip|0|0|" ]
    done
    # NWP-20261122-21: a lane D that found the stop file writes 1 without starting the agent; the arm reads it as damage
    out=$(seg "$sh" de 1 0 stop); chk "S4 [$sh] #de (stop) lane D stopped before its agent -> rc 1, no restore and no tail (got '$out')" [ "$out" = "1|0|0|" ]
    # NWP-20261122-21: the DE reown passes `owned` only when lane D ran the restore AND its marker stands; a marker the
    # foreground restore did not leave (it names none) never skips the reown's chowns
    out=$(seg "$sh" de 1 0 lane owned); chk "S5 [$sh] #de (lane) with lane D's de-owned marker -> the DE reown is remap_per_pkg DIR owned (got '$out')" [ "$out" = "0|1|1|owned" ]
    out=$(seg "$sh" de 1 0 fg owned); chk "S6 [$sh] #de (fg) with a de-owned file present -> the DE reown is the full remap_per_pkg DIR (got '$out')" [ "$out" = "0|1|1|" ]
  done

  # source checks over the arm, comments dropped
  n=$(printf '%s\n' "$CODE" | grep -cxF -- "$LANDING")
  chk "L1 the IN landing line prints in_scope_tokens of both statuses" [ "$n" = 1 ]
  n=$(printf '%s\n' "$CODE" | grep -F -- '[roamd] IN ' | grep -cF -- '(+de +media)')
  chk "L2 no IN line in the arm prints the literal (+de +media)" [ "$n" = 0 ]
  # NWP-20261218-06: the profile scope is staged through pw, so the pins read `"$(pw "${name}#de")"`
  n=$(printf '%s\n' "$CODE" | grep -F -- '"${name}#de"' | grep -cE -- '^ +\[ -d "\$DEDIR" \] && \{ .*restore s3 "\$\(pw "\$\{name\}#de"\)" .*; _derc=\$\?; \}$')
  chk "L3 the #de restore sets _derc from \$?" [ "$n" = 1 ]
  n=$(printf '%s\n' "$SMD" | grep -cE -- '^ +NOWHERE_DOWNLOAD_WORKERS=.*restore s3 "\$\(pw "\$\{name\}#media"\)" "\$\(pw "\$pass"\)" "\$MEDIADIR" >> "\$LOG" 2>&1 &$')
  n=$n/$(printf '%s\n' "$SMD" | grep -cxE -- ' +wait "\$_mag"; _mdrc=\$\?')
  chk "L4 the #media restore runs in the background and sets _mdrc from its wait (NWP-20261211-04; got $n)" [ "$n" = 1/1 ]

  [ -z "$quiet" ] && printf '%s: passed %d, failed %d\n' "$f" "$p" "$x"
  [ "$x" = 0 ]
}

mutate_to() {  # mutate_to <mutant> <out file> -- one textual replace of $SUT, written to <out file>
  python3 - "$1" "$SUT" "$2" <<'PY'
import sys
m, src, dst = sys.argv[1:]
s = open(src).read()
R = {
  'M1': ('if [ "$_ist_s" = de ]; then _ist_rc="$1"; else _ist_rc="$2"; fi',
         'if [ "$_ist_s" = de ]; then _ist_rc="$1"; else _ist_rc=0; fi'),
  'M2': ('skip) _ist_out="${_ist_out:+$_ist_out }-$_ist_s" ;;',
         'skip) _ist_out="${_ist_out:+$_ist_out }+$_ist_s" ;;'),
  'M3': ('-> user $uid ($(in_scope_tokens "$_derc" "$_mdrc"))',
         '-> user $uid (+de +media)'),
  'M4': ('wait "$_mag"; _mdrc=$?',
         'wait "$_mag"'),
  # NWP-20261122-21: lane D and the arm's wait for it
  'M5': ('wait "$_dag"; _dlrc=$?',
         'wait "$_dag"'),
  'M6': ('if [ -f "$_inlanes/D" ]; then read -r _derc < "$_inlanes/D" || _derc=1; fi',
         ':'),
  'M7': ('"$DEDIR" >> "$LOG" 2>&1; _derc=$?; }',
         '"$DEDIR" >> "$LOG" 2>&1; }'),
  'M8': ('if [ -n "$_dpid" ]; then',
         'if false; then'),
  'M9': ('        _derl=1   # lane D ran this restore',
         '        _derl=""   # lane D ran this restore'),
  'M10': ('_deo=""; [ -n "$_derl" ] && [ -e "$_inlanes/de-owned" ] && _deo=owned',
          '_deo=""; [ -e "$_inlanes/de-owned" ] && _deo=owned'),
}
a, b = R[m]
open(dst, 'w').write(s.replace(a, b, 1))
PY
}

run_mutants() {
  local m c sh rc bad=0 desc
  for m in M1 M2 M3 M4 M5 M6 M7 M8 M9 M10; do
    case "$m" in
      M1) desc="the helper prints +media for any rc" ;;
      M2) desc="the helper prints +de for skip" ;;
      M3) desc="the landing line goes back to the literal (+de +media)" ;;
      M4) desc="the #media rc is not captured" ;;
      M5) desc="lane D does not capture its agent's rc (S1 lane)" ;;
      M6) desc="the arm does not read lane D's status file (S1 lane)" ;;
      M7) desc="the foreground #de rc is not captured (S1 fg, L3)" ;;
      M8) desc="the arm restores #de again beside lane D (S1 lane: two agent calls)" ;;
      M9) desc="the lane-D path does not set _derl: the DE reown never passes owned (S5)" ;;
      M10) desc="the DE reown passes owned on any de-owned file, lane D or not (S6)" ;;
    esac
    c=$(mktemp -p "$W")
    mutate_to "$m" "$c"
    if cmp -s "$c" "$SUT"; then echo "  FAIL  $m did not apply: $desc"; bad=1; rm -f "$c"; continue; fi
    for sh in $SHELLS; do
      IST_SHELLS="$sh" bash "$SELF" "$c" >/dev/null 2>&1; rc=$?
      if [ "$rc" = 1 ]; then echo "  ok    $m CONVICTED under $sh: $desc"
      else echo "  FAIL  $m rc=$rc under $sh (want 1): $desc"; bad=1; fi
    done
    rm -f "$c"
  done
  return $bad
}

[ -n "$SHELLS" ] || { echo "no shell found" >&2; exit 2; }
suite "$SUT" ""; rc=$?
[ "$rc" = 0 ] || exit "$rc"
if [ "$MUTATE" = yes ]; then
  run_mutants || exit 1
  echo "all mutants convicted"
fi
exit 0
