#!/usr/bin/env bash
# test-grant-applies-lane.sh [--mutate] -- the grant op's six settings applies run as one background lane beside the
# Keystore sweep and the permission grants, and the arm joins the lane before the account branch (NWP-20261211-08,
# backlog "A nearly empty profile takes about 85 s from submit to home; target under 60 s", cause (12)).
#
# It extracts the REAL _ms, _tlog, gwin_add, grant_perms_for and grant arm from nowhere_roamd.sh BY ANCHOR and runs
# them under every shell found (bash sh, plus dash and mksh when installed). Every helper the arm calls is a stub
# that appends `<name> start` and `<name> end` to an events file (and to the log, for L6). The grant_perms_for stub
# creates a file when it starts; the shortcut_apply stub waits for that file (at most 5 s), records `overlap` or
# `timeout`, then sleeps 0.5 s, so the order below is fixed, not a race. Cases:
#   L1 overlap: shortcut_apply sees grant_perms_for start (`overlap`, not `timeout`)
#   L2 join: every apply's end comes before the CHECKIN broadcast and before acct_reload's start
#   L3 order: the six start in the order home_pin nav_apply aod_apply a11y_apply autofill_apply shortcut_apply
#   L4 joined before the reply: shortcut_apply's end is in the events file when the arm returns, and RES is OK
#   L5 the log has one TIMING grant-applies line and one TIMING grant-applies-wait line
#   L6 the deferred branch (a planted .nowhere-odhold/$ACCT_AUTH_PKG): every apply ends before the DEFERRED line
#   L7 grant_perms_for has no bare `wait` line and its three drains read the guarded form
#   L8 one real drain line with the real gwin_add returns in under 1 s while an unrelated `sleep 2` job runs, with
#      one queued job and with an empty queue
# --mutate breaks the lane or a drain on a COPY of roamd; each mutant must be CONVICTED by its named assertion(s)
# under every shell. A mutant that does not apply, or that a shell refuses as a syntax error, is a failure. A comment
# edit (the control) must survive.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"
ROAMD=${ROAMD:-nowhere_roamd.sh}
[ -f "$ROAMD" ] || { echo "no such script: $ROAMD" >&2; exit 2; }
SHELLS="bash sh"
for s in dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
GUARD='[ -z "$_gwq" ] || wait $_gwq 2>/dev/null; _gwq=""'
APPLIES="home_pin nav_apply aod_apply a11y_apply autofill_apply shortcut_apply"

# fnbody <script> <name> -> the function's lines, `<name>() {` to the first `}` line
fnbody() { awk -v f="$2" '$0 ~ "^"f"\\(\\) \\{" {p=1} p {print} p && /^}/ {exit}' "$1"; }

# extract <script> <arm out> <gwin out> <gpf out> -> 0 when every anchor was found
extract() {
  local f="$1" piece fn
  rm -f "$2" "$3" "$4"
  for fn in _ms _tlog; do
    piece=$(sed -n "/^$fn() /p" "$f")
    [ -n "$piece" ] || return 1
    printf '%s\n' "$piece" >> "$2"
    printf '%s\n' "$piece" >> "$3"
  done
  # NWP-20261224-10: the arm reads _pc (/proc/stat); a stub keeps its counts empty, so the timing line is unchanged.
  printf '%s\n' '_pc() { _PC=""; }' >> "$2"
  piece=$(sed -n '/^  grant)$/,/^    ;;$/p' "$f" | sed '1d;$d')
  [ -n "$piece" ] || return 1
  printf '%s\n' "$piece" >> "$2"
  piece=$(fnbody "$f" gwin_add)
  [ -n "$piece" ] || return 1
  printf '%s\n' "$piece" >> "$3"
  piece=$(fnbody "$f" grant_perms_for)
  [ -n "$piece" ] || return 1
  printf '%s\n' "$piece" > "$4"
}

# lineof <file> <fixed text> -> the first line number holding it, or nothing
lineof() { grep -nF -- "$2" "$1" 2>/dev/null | head -n 1 | cut -d: -f1; }

# shellsuite <roamd> <shell> [quiet] [only] -> 0 when every case (or every case named in <only>) behaved. The ids
# of the failed cases are left in FAILED_IDS.
FAILED_IDS=""
shellsuite() {
  local f="$1" sh_="$2" quiet="${3:-}" only="${4:-L1 L2 L3 L4 L5 L6 L7 L8}" p=0 x=0 arm gw gpf T got n a b c e
  local fn bad line ord want drain ms1 ms2
  FAILED_IDS=""
  ok() { p=$((p+1)); [ -n "$quiet" ] || printf '  ok    [%s] %s\n' "$sh_" "$1"; }
  no() {
    FAILED_IDS="$FAILED_IDS ${1%% *}"
    case " $only " in *" ${1%% *} "*) x=$((x+1)); [ -n "$quiet" ] || printf '  FAIL  [%s] %s\n' "$sh_" "$1" ;; esac
  }
  arm=$(mktemp -p "$W") && gw=$(mktemp -p "$W") && gpf=$(mktemp -p "$W") || return 2
  if ! extract "$f" "$arm" "$gw" "$gpf"; then
    x=1; FAILED_IDS="EXTRACT"
    [ -n "$quiet" ] || echo "  FAIL  EXTRACTION -- _ms, _tlog, gwin_add, grant_perms_for or the grant arm is missing in $f"
    return 1
  fi

  # prep <dir> -> <dir>/run.sh: the re-rooted arm behind its variables and stubs
  prep() {
    local d="$1" fn
    mkdir -p "$d/state" "$d/data/user/10" "$d/data/nowhere"
    {
      printf "uid=10; srcunit=''; LOG='%s'; STATE='%s'; RES='%s'; EVENTS='%s'; D='%s'\n" "$d/log" "$d/state" "$d/res" \
        "$d/events" "$d"
      printf '%s\n' "ACCT_AUTH_PKG=com.google.android.gms; PLAY_STORE_PKG=com.android.vending"
      printf '%s\n' 'ev() { echo "$1" >> "$EVENTS"; echo "[ev] $1" >> "$LOG"; }'
      for fn in home_pin nav_apply aod_apply a11y_apply autofill_apply keystore_register_all acct_reload sync_apply \
        vpn_apply; do
        printf '%s() { ev "%s start"; ev "%s end"; return 0; }\n' "$fn" "$fn" "$fn"
      done
      printf '%s\n' 'compstate_apply() { :; }   # NWP-20261230-06'
      # NWP-20261231-05: the CHECKIN kick's helpers; capture off, so the send keeps /dev/null as before.
      printf '%s\n' 'checkin_can_capture(){ return 1; }; checkin_kick_note(){ echo "bc=nocap res=- live=no"; }; checkin_rcv_count(){ echo '\''?'\''; }'
      printf '%s\n' 'ks_in_dir() { return 1; }' 'pm() { return 0; }' \
        'am() { case "$*" in *CHECKIN*) ev "am checkin" ;; *) ev "am other" ;; esac; return 0; }' \
        'grant_perms_for() { ev "grant_perms_for start"; : > "$D/gp-started"; ev "grant_perms_for end"; return 0; }'
      # shellcheck disable=SC2016
      printf '%s\n' 'shortcut_apply() {
  ev "shortcut_apply start"
  _sd=$(( $(_ms) + 5000 ))
  while [ ! -e "$D/gp-started" ] && [ "$(_ms)" -lt "$_sd" ]; do sleep 0.05; done
  if [ -e "$D/gp-started" ]; then echo overlap > "$D/l1"; sleep 0.5; else echo timeout > "$D/l1"; fi
  ev "shortcut_apply end"; : > "$D/lane-done"; return 0
}'
      sed -e "s#/data/#$d/data/#g" "$arm"
    } > "$d/run.sh"
  }
  # run <dir>: the arm, a snapshot of the events at its return, then wait (at most 7 s) for a lane left running
  run() {
    local d="$1" i=0
    "$sh_" "$d/run.sh" >/dev/null 2>&1 </dev/null
    cp "$d/events" "$d/snap" 2>/dev/null || : > "$d/snap"
    while [ ! -e "$d/lane-done" ] && [ "$i" -lt 70 ]; do sleep 0.1; i=$((i+1)); done
  }

  # ---- the installed branch ----
  T=$(mktemp -d -p "$W") || return 2
  prep "$T"
  run "$T"
  got=$(cat "$T/l1" 2>/dev/null)
  [ "$got" = overlap ] && ok "L1 shortcut_apply ran while grant_perms_for ran (overlap)" \
    || no "L1 shortcut_apply read '${got:-nothing}', want overlap: the lane does not run beside the grants"
  a=$(lineof "$T/events" "am checkin"); b=$(lineof "$T/events" "acct_reload start"); bad=""
  for fn in $APPLIES; do
    e=$(lineof "$T/events" "$fn end")
    if [ -z "$e" ] || [ -z "$a" ] || [ -z "$b" ] || [ "$e" -gt "$a" ] || [ "$e" -gt "$b" ]; then bad="$bad $fn"; fi
  done
  [ -z "$bad" ] && ok "L2 every apply ends before the CHECKIN broadcast and acct_reload" \
    || no "L2 ends after the account branch began:$bad (checkin ${a:-none}, acct_reload ${b:-none})"
  ord=$(grep -E '^(home_pin|nav_apply|aod_apply|a11y_apply|autofill_apply|shortcut_apply) start$' "$T/events" \
    2>/dev/null | sed 's/ start$//' | tr '\n' ' ')
  want="$APPLIES "
  [ "$ord" = "$want" ] && ok "L3 the six start in today's order" || no "L3 start order '$ord', want '$want'"
  got=$(cat "$T/res" 2>/dev/null); n=$(grep -c '^shortcut_apply end$' "$T/snap" 2>/dev/null)
  [ "$n" = 1 ] && [ "$got" = OK ] && ok "L4 the lane ended before the arm returned, and RES is OK" \
    || no "L4 at the arm's return shortcut_apply end is $([ "$n" = 1 ] && echo present || echo absent), RES is '$got'"
  a=$(grep -cE '^\[roamd\] TIMING grant-applies [0-9]+ms \(user 10\) ' "$T/log" 2>/dev/null)
  b=$(grep -cE '^\[roamd\] TIMING grant-applies-wait [0-9]+ms \(user 10\) ' "$T/log" 2>/dev/null)
  [ "$a" = 1 ] && [ "$b" = 1 ] && ok "L5 one TIMING grant-applies and one TIMING grant-applies-wait line" \
    || no "L5 ${a:-0} TIMING grant-applies and ${b:-0} TIMING grant-applies-wait lines, want 1 and 1"

  # ---- the deferred branch: the authenticator is held on demand ----
  T=$(mktemp -d -p "$W") || return 2
  prep "$T"
  mkdir -p "$T/data/user/10/com.nowhere.chooser/.nowhere-odhold/com.google.android.gms"
  run "$T"
  c=$(lineof "$T/log" "GRANT acct_reload DEFERRED"); bad=""
  for fn in $APPLIES; do
    e=$(lineof "$T/log" "[ev] $fn end")
    if [ -z "$e" ] || [ -z "$c" ] || [ "$e" -gt "$c" ]; then bad="$bad $fn"; fi
  done
  [ -z "$bad" ] && ok "L6 deferred branch: every apply ends before the DEFERRED line" \
    || no "L6 deferred branch: ends after the DEFERRED line (${c:-no DEFERRED line}):$bad"

  # ---- L7: grant_perms_for's drains, as source ----
  n=$(grep -cE '^[[:space:]]*wait[[:space:]]*(;|$)' "$gpf")
  c=$(grep -cxF "  $GUARD" "$gpf"); e=$(grep -cF "  $GUARD             # drain the window" "$gpf")
  c=$((c + e))
  [ "$n" = 0 ] && [ "$c" = 3 ] && ok "L7 grant_perms_for has no bare wait line and three guarded drains" \
    || no "L7 grant_perms_for has $n bare wait line(s) and $c guarded drain(s), want 0 and 3"

  # ---- L8: the real first drain line beside an unrelated job ----
  drain=$(grep -m 1 -E 'wait.*; _gwq=""' "$gpf")
  # shellcheck disable=SC2016
  if [ -z "$drain" ]; then
    no "L8 no drain line found in grant_perms_for"
  else
    for c in queued empty; do
      {
        cat "$gw"
        printf '%s\n' '_gwq=""' 'sleep 2 </dev/null >/dev/null 2>&1 &' '_sl=$!'
        [ "$c" = queued ] && printf '%s\n' 'sleep 0.1 </dev/null >/dev/null 2>&1 &' 'gwin_add $!'
        printf '%s\n' '_t0=$(_ms)' "$drain" 'echo $(( $(_ms) - _t0 ))' 'kill "$_sl" 2>/dev/null; wait "$_sl" 2>/dev/null'
      } > "$T/l8-$c.sh"
      got=$("$sh_" "$T/l8-$c.sh" 2>/dev/null </dev/null)
      case "$got" in ''|*[!0-9]*) got=99999 ;; esac
      if [ "$c" = queued ]; then ms1=$got; else ms2=$got; fi
    done
    [ "$ms1" -lt 1000 ] && [ "$ms2" -lt 1000 ] \
      && ok "L8 the drain does not wait for an unrelated job (queued ${ms1} ms, empty ${ms2} ms)" \
      || no "L8 the drain waited for an unrelated job: queued ${ms1} ms, empty ${ms2} ms, want both under 1000"
  fi

  rm -f "$arm" "$gw" "$gpf"
  [ -n "$quiet" ] || printf '  [%s] (%d ok, %d failed)\n' "$sh_" "$p" "$x"
  [ "$x" = 0 ]
}

RC=0
echo "shells: $SHELLS"
for s in $SHELLS; do
  echo "== grant arm [$s] =="
  shellsuite "$ROAMD" "$s" || RC=1
done
[ "$RC" = 0 ] || { echo "test-grant-applies-lane: FAILED"; exit 1; }
echo "test-grant-applies-lane: all cases passed"
[ "${1:-}" = --mutate ] || exit 0

echo; echo "== mutants (each MUST be convicted by its named assertion(s) under every shell) =="
fails=0
# edit <file> <regex> <replacement>: exactly one substitution in place; nonzero when it did not apply
edit() {
  python3 - "$1" "$2" "$3" <<'PY'
import re, sys
p, pat, repl = sys.argv[1:4]
s = open(p).read()
n, k = re.subn(pat, lambda m: m.expand(repl), s, count=1, flags=re.S | re.M)
if k != 1 or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
}
# smut <label> <cases> <regex> <replacement>: a COPY of roamd; every case in <cases> must fail under every shell. With
# <cases> '-' (the control) every case must pass.
smut() {
  local label="$1" cases="$2" m s_ id miss
  m=$(mktemp -p "$W") || { fails=$((fails+1)); return; }
  cp "$ROAMD" "$m"
  edit "$m" "$3" "$4" || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
  for s_ in $SHELLS; do
    if ! "$s_" -n "$m" 2>/dev/null; then echo "  BROKEN    [$s_] $label -- a syntax error"; fails=$((fails+1)); continue; fi
    if [ "$cases" = - ]; then
      if shellsuite "$m" "$s_" quiet; then echo "  survived  [$s_] $label (control)"
      else echo "  FAIL      [$s_] $label (control) was convicted by:$FAILED_IDS"; fails=$((fails+1)); fi
      continue
    fi
    shellsuite "$m" "$s_" quiet "$cases"; miss=""
    for id in $cases; do case " $FAILED_IDS " in *" $id "*) ;; *) miss="$miss $id" ;; esac; done
    if [ -z "$miss" ]; then echo "  convicted [$s_] $label ($cases)"
    else echo "  SURVIVED  [$s_] $label -- not convicted by:$miss (failed:${FAILED_IDS:- none})"; fails=$((fails+1)); fi
  done
  rm -f "$m"
}

smut "n1 the lane's & removed" "L1" \
  '^(    \})( &)\n(    _gap=\$!)$' '\1\n\3'
smut "n2 the join's wait removed" "L4" \
  '(_tw=\$\(_ms\); )wait "\$_gap" 2>/dev/null; ' '\1'
smut "n3 the join moved after the account branch" "L2" \
  '^(    _tw=\$\(_ms\); wait "\$_gap" 2>/dev/null; _tlog grant-applies-wait "\$_tw"\n)(.*?\n)(    # NWP-20261119-07: one line, digits only)' \
  '\2\1\3'
smut "n4 shortcut_apply moved out of the lane, above it" "L1" \
  '^(    \{\n      _ta=\$\(_ms\)\n)(.*?)(      shortcut_apply "\$uid"[^\n]*\n)' '    shortcut_apply "$uid"\n\1\2'
smut "n5 nav_apply and aod_apply swapped" "L3" \
  '^(      nav_apply "\$uid"[^\n]*\n)(      aod_apply "\$uid"[^\n]*\n)' '\2\1'
smut "n6 the grant-applies-wait TIMING line dropped" "L5" \
  '(wait "\$_gap" 2>/dev/null); _tlog grant-applies-wait "\$_tw"' '\1'
smut "n7 the first drain back to a bare wait" "L7 L8" \
  '^  \[ -z "\$_gwq" \] \|\| wait \$_gwq 2>/dev/null; _gwq=""(             # drain the window before the count is read)$' \
  '  wait; _gwq=""\1'
smut "n8 the first drain's empty-queue guard dropped" "L8" \
  '^  \[ -z "\$_gwq" \] \|\| (wait \$_gwq 2>/dev/null; _gwq=""             # drain the window before the count is read)$' \
  '  \1'
smut "control: a comment's wording in the lane comment" - \
  '(# NWP-20261211-08: join the settings lane) \(above\)' '\1 (started above)'
[ "$fails" = 0 ] || { echo "test-grant-applies-lane: $fails mutant(s) not convicted, broken or inert (or the control was convicted)"; exit 1; }
echo "test-grant-applies-lane: every mutant convicted, the control survived"
