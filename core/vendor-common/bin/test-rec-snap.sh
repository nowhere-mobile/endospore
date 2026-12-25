#!/usr/bin/env bash
# test-rec-snap.sh [<nowhere_roamd.sh>] [--mutate] -- the record base snapshot and roamd's recbase op, on the host
# (NWP-20270104-04; docs/multi-device-convergence.md §5.3 B2, slice a of the refiled NOWHERE-2462).
#
# WHAT IT PINS. rec_snap copies one kind's restored db, -wal and -shm into $STATE/recsnap.<uid>/<kind>/ with a
# `status` (and for sms a `storage`). Each rec_base_<kind> calls it in place of its build when it gets ONE argument,
# _recsnap is 1 and NOWHERE_CONVERGE is measure. With a SECOND argument (the snapshot dir) it builds from the
# snapshot and stages inside it. The recbase op runs the four over the snapshot and removes it. Five lines remove the
# snapshot: the `in` op's start, a sign-in that did not land, `out`, coldsweep and the reap (cleanstorage). Since
# NWP-20270105-03 the `in` op sets _recsnap under measure only (N8), and the login daemon's grantTail sends recbase after
# home (core/agent/test-bootwake-calls.sh); NOWHERE_CONVERGE=1 still builds inline, as core/agent/test-rec-base.sh
# pins. THE RULE (RF-002 of NOWHERE-2462): every plaintext copy made from or for the snapshot lives inside
# $STATE/recsnap.<uid>, so one removal of that dir removes all of it, interrupted or not.
#   N1 snapshot write (_recsnap=1, measure): each kind's db, -wal and -shm copied byte-identical, status ok, mode 700,
#      no agent or tool call, no $STATE/recbase* dir, one `rec snap <kind>: ok` line; sms DE fallback -> storage de;
#      no db -> no-db (sms storage none); a failing cp -> copy, no partial file
#   N2 _recsnap unset (measure), or NOWHERE_CONVERGE=1 with _recsnap=1: today's commands (the tool reads
#      $STATE/recbase*, the agent runs; under 1 the #rec restore runs), no snapshot
#   N3 snapshot mode: the live db rewritten after the snapshot; the tool reads the snapshot's bytes; roamd's line is
#      today's shape; copy -> `unread copy` (sms `db=ce`); storage de -> `db=de`
#   N4 RF-002: every path the tool is given is under $STATE/recsnap.10, and no $STATE/recbase, recbase-sms,
#      recbase-contact or recbase-event exists at any call
#   N5 end to end: the snapshot N1's path wrote -> the op: four agent calls in order, the FIDO2 input read, the summary
#      exported and appended to, dir gone, `OK`; one kind incomplete, absent, a link -> `OK NOSNAP`, no agent, gone;
#      NOWHERE_CONVERGE unset or 1 -> `OK OFF`, gone; R5/S6/H4/I4's call-site patterns still occur once each
#   N6 each removal line, extracted by text from its site and run with STATE set: the dir is gone
#   N7 RF-002 interrupted: the shell killed with SIGKILL (a) inside rec_snap after a partial cp and (b) inside the
#      tool of rec_base_call 10 <dir> after it made its -shm and -journal; before any removal every file under $STATE
#      is under recsnap.10; after the coldsweep and `out` removal lines `find "$STATE" -type f` prints nothing (a
#      control file outside STATE proves find ran)
#   N8 (NWP-20270105-03) the `in` op's line that sets _recsnap: once in the file, inside the `  in)` arm, after the
#      start removal and before `rec_base_call "$uid"`; run alone under the case shell, NOWHERE_CONVERGE measure ->
#      _recsnap=1, 1 and unset -> empty
#
# EXTRACTION. rec_snap by name (rh_fn). The four rec_base_* by their header lines (`rec_base_call() { # <uid>`): rh_fn
# matches `<name>() {` exactly and these headers carry a comment that test-rec-base.sh extracts by, so neither may
# change. The recbase arm by text, from `  recbase)` to its `    ;;`. Every `"/data/` path is re-rooted to the case
# dir, /system/bin/nowhere_db_fix becomes "$TOOL"; cp, pw, pwv and timeout are shell stubs and $AGENT and $TOOL are
# executables in the case's bin dir. The tool stub records its argv, the bytes it read, and which $STATE/recbase*
# dirs exist, and makes <db>-shm and <db>-journal beside the path it is given, as sqlite does.
#
# The cases run under every shell rh_shells finds (bash, sh, dash, mksh); the mutants are judged under rh_mut_shells
# (mksh alone when installed, AGENTS.md "Mutate under the device shell"), MUTJOBS at once. A mutant's name ends with
# the cases that must convict it; it is convicted only with rc 1 and a FAIL line of each of those cases under each
# mutation shell. A mutant that does not apply is a failure.
#
# ⚠ NO `cmd | grep -q` ANYWHERE IN THIS FILE (pipefail + SIGPIPE): match against a variable or a file.
#
#   bash test-rec-snap.sh            # the cases
#   bash test-rec-snap.sh --mutate   # ... plus K1-K11, each of which must be CONVICTED
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT

RH_LIB="${RH_LIB:-$(dirname "$0")/roamd-harness-lib.sh}"
[ -f "$RH_LIB" ] || { echo "no such harness: $RH_LIB" >&2; exit 2; }
# shellcheck source=/dev/null
. "$RH_LIB"

{ SHELLS=$(rh_shells); } 2>&1 || { echo "no shell to run under" >&2; exit 2; }
{ MSHELLS=$(rh_mut_shells); } 2>&1 || { echo "no shell to run under" >&2; exit 2; }

# The shell stubs every case shell gets. cp copies for real, and records `cp <src>`; with $T/cpfail holding a pattern
# its source matches, it writes a partial destination and fails; with $T/cpkill as well it then SIGKILLs the shell
# (N7 a). pw/pwv give a fixed token, timeout drops its bound.
STUBS=$(cat <<'EOS'
cp() {
  local _s _d
  _s=$1; _d=$2
  printf 'cp %s\n' "$_s" >> "$T/calls"
  if [ -s "$T/cpfail" ] && case "$_s" in $(cat "$T/cpfail")) true ;; *) false ;; esac; then
    case "$_d" in */) _d="$_d${_s##*/}" ;; esac
    printf 'PARTIAL' > "$_d"
    [ ! -e "$T/cpkill" ] || kill -9 $$
    return 1
  fi
  command cp "$@"
}
pw() { printf '%s\n' "tok"; }
pwv() { [ -z "$1" ] || pw "$1"; }
timeout() { while [ "${1:-}" = -k ]; do shift 2; done; shift; "$@"; }
EOS
)

# mkbin -- the agent and the tool, in the current $W/bin (here for the cases, and again in each judge's own $W).
# agent: records `<args>|fh=<FIDO2 input>|sum=<summary path>|in=<stdin>` in $T/agent, and appends `agent <kind>` to
# the summary when one is exported. tool: records `<sub> <path>` in $T/tool, the path's bytes in $T/toolread, and in
# $T/toolstate the $STATE/recbase* dirs that exist; makes <path>-shm and <path>-journal; with $T/toolkill it SIGKILLs
# the shell whose pid is in $T/shpid, and itself; else prints one row.
mkbin() {
  mkdir -p "$W/bin" || exit 2
  cat > "$W/bin/agent" <<'EOA'
#!/bin/sh
_in=$(cat)
_k=""; for _a in "$@"; do _k=$_a; done
case "$1" in restore) _k=restore ;; esac
printf '%s|fh=%s|sum=%s|in=%s\n' "$*" "${NOWHERE_FIDO2_HMAC:-}" "${NOWHERE_SIGNIN_SUMMARY:-}" "$_in" >> "$T/agent"
[ -z "${NOWHERE_SIGNIN_SUMMARY:-}" ] || printf 'agent %s\n' "$_k" >> "$NOWHERE_SIGNIN_SUMMARY"
exit 0
EOA
  cat > "$W/bin/tool" <<'EOT'
#!/bin/sh
printf '%s %s\n' "$1" "$2" >> "$T/tool"
cat "$2" >> "$T/toolread" 2>/dev/null; printf '\n' >> "$T/toolread"
for _d in "$STATE"/recbase*; do [ -e "$_d" ] && printf '%s\n' "${_d##*/}" >> "$T/toolstate"; done
: > "$2-shm"; : > "$2-journal"
if [ -e "$T/toolkill" ]; then kill -9 "$(cat "$T/shpid")"; kill -9 $$; fi
printf 'row-%s\n' "$1"
EOT
  chmod 755 "$W/bin/agent" "$W/bin/tool" || exit 2
}
mkbin

# extract <script> -> rec_snap and the four rec_base_* with the rewrites above; on a missing piece, its name on stderr.
extract() {
  local out piece k
  out=$(rh_fn "$1" rec_snap 2>/dev/null) || { echo rec_snap >&2; return 1; }
  for k in call sms contact event; do
    piece=$(awk -v h="rec_base_$k() { # <uid>" '$0 == h {f = 1} f {print} f && /^\}$/ {exit}' "$1")
    case "$piece" in *"rec base $k"*) ;; *) echo "rec_base_$k" >&2; return 1 ;; esac
    out="$out
$piece"
  done
  printf '%s\n' "$out" | sed -e 's|"/data/|"$ROOT/data/|g' -e 's|/system/bin/nowhere_db_fix|"$TOOL"|g'
}
# arm <script> <label> -> the case arm from `  <label>)` to its first `    ;;` line.
arm() { awk -v l="  $2)" '$0 == l {f = 1} f {print} f && /^    ;;$/ {exit}' "$1"; }

# Kind table: <kind> <db dir under data/user/10> <db name> <tool subcommand>.
kdir() { case "$1" in call|contact) echo com.android.providers.contacts ;; sms) echo com.android.providers.telephony ;; event) echo com.android.providers.calendar ;; esac; }
kdb() { case "$1" in call) echo calllog.db ;; sms) echo mmssms.db ;; contact) echo contacts2.db ;; event) echo calendar.db ;; esac; }
ksub() { case "$1" in call) echo calllog-rows ;; sms) echo sms-rows ;; contact) echo contacts-rows ;; event) echo calendar-rows ;; esac; }

# suite <script> [quiet] -> 0 iff every case passed, 1 when one failed, 2 on an extraction failure.
suite() {
  local f="$1" quiet="${2:-}" p=0 x=0 FN PRE ARM_RB ARM_IN ARM_OUT ARM_CS CLEAN T sh k RC
  local d db md rb left pat mode want ag rsn wr rd kinds sumv tl bad q how where rg cl which mark what s n N8R n8 got cv
  ok() { p=$((p + 1)); [ -n "$quiet" ] || printf '  ok    [%s] %s\n' "$sh" "$1"; }
  no() { x=$((x + 1)); printf '  FAIL  [%s] %s\n' "$sh" "$1"; }

  FN=$(extract "$f" 2> "$W/moved") || { echo "EXTRACTION FAILED -- $(cat "$W/moved") moved in $f" >&2; return 2; }
  ARM_RB=$(arm "$f" recbase)
  case "$ARM_RB" in *'rec_base_$_rk'*) ;; *) echo "EXTRACTION FAILED -- the recbase arm in $f" >&2; return 2 ;; esac
  # The removal sites (N6). Each is the region its line must sit in; a missing line is a FAIL, never an extraction
  # failure, so a mutant that drops one is convicted.
  ARM_IN=$(awk '$0 == "  in)" {f = 1} f && /^    export NOWHERE_HEAL_UNTIL=/ {exit} f {print}' "$f")
  ARM_OUT=$(awk '$0 == "  out)" {f = 1; next} f && /out start user/ {g = 1; next} g {print; exit}' "$f")
  ARM_CS=$(awk '$0 == "  coldsweep)" {f = 1; next} f && $0 == "    stop_mediad" {exit} f {print}' "$f")
  CLEAN=$(awk '/^if \[ "\$op" = "cleanstorage" \]; then$/ {f = 1} f && /^fi$/ {exit} f {print}' "$f")
  # N8's region: the `in` arm from its label to the first call site of rec_base_call (a missing line is a FAIL).
  N8R=$(awk '$0 == "  in)" {f = 1} f {print} f && /^[[:space:]]*rec_base_call "\$uid"/ {exit}' "$f")
  [ -n "$ARM_IN" ] && [ -n "$ARM_OUT" ] && [ -n "$ARM_CS" ] && [ -n "$CLEAN" ] \
    || { echo "EXTRACTION FAILED -- a removal site (in, out, coldsweep, cleanstorage) in $f" >&2; return 2; }
  PRE=$(mktemp -p "$W") || exit 2
  printf '%s\n%s\n' "$STUBS" "$FN" > "$PRE"

  # newcase -- a fresh $T: state/, data/, ctl/control (outside STATE), empty records.
  newcase() {
    T=$(mktemp -d -p "$W") || exit 2
    mkdir -p "$T/state" "$T/ctl" || exit 2
    : > "$T/ctl/control"; : > "$T/log"; : > "$T/agent"; : > "$T/tool"; : > "$T/toolread"; : > "$T/toolstate"; : > "$T/calls"
  }
  # live <kind> [de] -- the live db (CE, or DE with `de`) and its -wal and -shm, each with its own bytes.
  live() {
    local v=user d
    [ "${2:-}" = de ] && v=user_de
    d="$T/data/$v/10/$(kdir "$1")/databases"
    mkdir -p "$d" || exit 2
    printf 'DB-%s-%s' "$1" "$v" > "$d/$(kdb "$1")"
    printf 'WAL-%s' "$1" > "$d/$(kdb "$1")-wal"
    printf 'SHM-%s' "$1" > "$d/$(kdb "$1")-shm"
  }
  livedb() { local v=user; [ "${2:-}" = de ] && v=user_de; echo "$T/data/$v/10/$(kdir "$1")/databases/$(kdb "$1")"; }
  # rs <mode> <script text> -- run the text under $sh with the functions, the stubs and the session variables;
  # NOWHERE_CONVERGE=<mode> (- = unset). The shell's pid goes to $T/shpid first. Leaves its status in $RC.
  rs() {
    local cv="export NOWHERE_CONVERGE='$1'"
    [ "$1" = - ] && cv="unset NOWHERE_CONVERGE"
    {
      printf "T='%s'; export T; ROOT='%s'; STATE='%s/state'; export STATE; LOG='%s/log'; RES='%s/res'; AGENT='%s/bin/agent'; TOOL='%s/bin/tool'\n" \
        "$T" "$T" "$T" "$T" "$T" "$W" "$W"
      printf '%s\n' "name='nm'; pass='pp'; _se_v=''; _fh_v=''; uid=10; $cv"
      cat "$PRE"
      printf '%s\n' 'echo $$ > "$T/shpid"' "$2"
    } > "$T/run.sh"
    { "$sh" "$T/run.sh" < /dev/null > "$T/out" 2>&1; } 2>/dev/null
    RC=$?
  }
  # rl <text> -- run removal lines under $sh with STATE and uid=10 set.
  rl() { printf "STATE='%s/state'; uid=10\n%s\n" "$T" "$1" > "$T/rl.sh"; "$sh" "$T/rl.sh" < /dev/null > "$T/out" 2>&1; }
  # snap_all -- N1's path for the four kinds: _recsnap=1, measure, rec_base_<kind> 10.
  snap_all() { rs measure '_recsnap=1; rec_base_call 10; rec_base_sms 10; rec_base_contact 10; rec_base_event 10'; }
  # op <mode> -- the recbase arm, as roamd's case runs it.
  op() { rs "$1" "$(printf 'op=recbase\ncase "$op" in\n%s\nesac' "$ARM_RB")"; }
  # stray -> the files under $STATE that are not under recsnap.10, one per line.
  stray() { find "$T/state" -type f ! -path "$T/state/recsnap.10/*" 2>/dev/null; }
  same() { cmp -s "$1" "$2"; }
  logline() { grep -cxF -- "$1" "$T/log"; }

  for sh in $SHELLS; do
    # ---------------------------------------------------------------- N1
    newcase
    for k in call sms contact event; do live "$k"; done
    snap_all
    for k in call sms contact event; do
      d="$T/state/recsnap.10/$k"; db=$(livedb "$k")
      if same "$db" "$d/$(kdb "$k")" && same "$db-wal" "$d/$(kdb "$k")-wal" && same "$db-shm" "$d/$(kdb "$k")-shm" \
        && [ "$(cat "$d/status" 2>/dev/null)" = ok ] && [ "$(logline "[roamd] rec snap $k: ok (user 10)")" = 1 ]; then
        ok "N1 $k: db, -wal and -shm copied byte-identical, status ok, one line"
      else no "N1 $k: snapshot wrong (status $(cat "$d/status" 2>/dev/null) files $(ls "$d" 2>/dev/null | tr '\n' ' ') log $(tr '\n' ';' < "$T/log"))"; fi
    done
    md=$(stat -c %a "$T/state/recsnap.10" 2>/dev/null)
    [ "$md" = 700 ] && ok "N1 the snapshot dir is mode 700" || no "N1 the snapshot dir is mode [$md], want 700"
    [ "$(cat "$T/state/recsnap.10/sms/storage" 2>/dev/null)" = ce ] && ok "N1 sms CE: storage ce" || no "N1 sms CE: storage [$(cat "$T/state/recsnap.10/sms/storage" 2>/dev/null)]"
    if [ ! -s "$T/agent" ] && [ ! -s "$T/tool" ]; then ok "N1 no agent and no tool call"
    else no "N1 the snapshot ran the agent or the tool (agent: $(tr '\n' ';' < "$T/agent") tool: $(tr '\n' ';' < "$T/tool"))"; fi
    rb=$(ls -d "$T/state"/recbase* 2>/dev/null)
    [ -z "$rb" ] && ok "N1 no \$STATE/recbase* dir" || no "N1 a stage dir exists: $rb"
    [ "$RC" = 0 ] && ok "N1 the functions return 0" || no "N1 rc=$RC: $(cat "$T/out")"
    # sms DE fallback, no db, a failing cp
    newcase; live sms de
    rs measure '_recsnap=1; rec_base_sms 10'
    d="$T/state/recsnap.10/sms"
    if [ "$(cat "$d/storage" 2>/dev/null)" = de ] && [ "$(cat "$d/status" 2>/dev/null)" = ok ] && same "$(livedb sms de)" "$d/mmssms.db"; then
      ok "N1 sms DE only: the DE db copied, storage de"
    else no "N1 sms DE only: storage [$(cat "$d/storage" 2>/dev/null)] status [$(cat "$d/status" 2>/dev/null)]"; fi
    newcase
    rs measure '_recsnap=1; rec_base_call 10; rec_base_sms 10'
    if [ "$(cat "$T/state/recsnap.10/call/status" 2>/dev/null)" = no-db ] && [ "$(cat "$T/state/recsnap.10/sms/status" 2>/dev/null)" = no-db ] \
      && [ "$(cat "$T/state/recsnap.10/sms/storage" 2>/dev/null)" = none ] && [ "$(logline '[roamd] rec snap call: no-db (user 10)')" = 1 ] && [ ! -s "$T/agent" ]; then
      ok "N1 no db: status no-db, sms storage none, no agent"
    else no "N1 no db: call [$(cat "$T/state/recsnap.10/call/status" 2>/dev/null)] sms [$(cat "$T/state/recsnap.10/sms/status" 2>/dev/null)/$(cat "$T/state/recsnap.10/sms/storage" 2>/dev/null)] agent $(tr '\n' ';' < "$T/agent")"; fi
    for pat in '*-wal' '*-shm' '*.db'; do
      newcase; live contact; printf '%s' "$pat" > "$T/cpfail"
      rs measure '_recsnap=1; rec_base_contact 10'
      d="$T/state/recsnap.10/contact"; left=$(ls "$d" 2>/dev/null | tr '\n' ' ')
      if [ "$(cat "$d/status" 2>/dev/null)" = copy ] && [ "$left" = "status " ] && [ ! -s "$T/agent" ]; then ok "N1 a failing cp ($pat): status copy, no partial file"
      else no "N1 a failing cp ($pat): status [$(cat "$d/status" 2>/dev/null)] files [$left] agent $(tr '\n' ';' < "$T/agent")"; fi
    done

    # ---------------------------------------------------------------- N2
    for mode in measure 1; do
      newcase
      for k in call sms contact event; do live "$k"; done
      if [ "$mode" = 1 ]; then rs 1 '_recsnap=1; rec_base_call 10; rec_base_sms 10; rec_base_contact 10; rec_base_event 10'
      else rs measure 'rec_base_call 10; rec_base_sms 10; rec_base_contact 10; rec_base_event 10'; fi
      want="calllog-rows $T/state/recbase/calllog.db
sms-rows $T/state/recbase-sms/mmssms.db
contacts-rows $T/state/recbase-contact/contacts2.db
calendar-rows $T/state/recbase-event/calendar.db"
      ag=$(grep -c '^rec-base s3 tok tok ' "$T/agent"); rsn=$(grep -c '^restore ' "$T/agent")
      wr=4; [ "$mode" = 1 ] || wr=0
      if [ "$(cat "$T/tool")" = "$want" ] && [ "$ag" = 4 ] && [ "$rsn" = "$wr" ] && [ ! -e "$T/state/recsnap.10" ] \
        && [ "$(logline '[roamd] rec base call: rc=0'"$([ "$mode" = 1 ] && echo ' set=0')"' (user 10)')" = 1 ]; then
        ok "N2 $([ "$mode" = 1 ] && echo 'NOWHERE_CONVERGE=1 with _recsnap=1' || echo '_recsnap unset'): today's commands, no snapshot"
      else no "N2 mode $mode: not today's commands (tool: $(tr '\n' ';' < "$T/tool") agent rec-base $ag restore $rsn snapshot $(ls "$T/state" | tr '\n' ' '))"; fi
    done

    # ---------------------------------------------------------------- N3 and N4 (direct)
    newcase
    for k in call sms contact event; do live "$k"; done
    snap_all
    for k in call sms contact event; do printf 'LIVE-AFTER-%s' "$k" > "$(livedb "$k")"; done
    : > "$T/log"; : > "$T/agent"
    rs measure "rec_base_call 10 \"\$STATE/recsnap.10\""
    rd=$(head -1 "$T/toolread")
    if [ "$rd" = "DB-call-user" ] && [ "$(logline '[roamd] rec base call: rc=0 (user 10)')" = 1 ] && [ "$(grep -c 'rec-base s3 tok tok call|' "$T/agent")" = 1 ]; then
      ok "N3 snapshot mode: the tool reads the snapshot's bytes, roamd's line is today's"
    else no "N3 snapshot mode: the tool read [$rd], log $(tr '\n' ';' < "$T/log") agent $(tr '\n' ';' < "$T/agent")"; fi
    # copy -> unread copy (call and sms), storage de -> db=de
    newcase; live call; live sms; printf '*-wal' > "$T/cpfail"
    rs measure '_recsnap=1; rec_base_call 10; rec_base_sms 10'
    rm -f "$T/cpfail"; : > "$T/log"; : > "$T/agent"
    rs measure "rec_base_call 10 \"\$STATE/recsnap.10\"; rec_base_sms 10 \"\$STATE/recsnap.10\""
    if [ "$(logline '[roamd] rec base call: unread copy (user 10)')" = 1 ] && [ "$(logline '[roamd] rec base sms: unread copy db=ce (user 10)')" = 1 ] \
      && [ "$(grep -c '|in=$' "$T/agent")" = 2 ] && [ ! -s "$T/tool" ]; then
      ok "N3 status copy: \`unread copy\` (sms db=ce), the agent on an empty stdin, no tool"
    else no "N3 status copy: log $(tr '\n' ';' < "$T/log") agent $(tr '\n' ';' < "$T/agent") tool $(tr '\n' ';' < "$T/tool")"; fi
    newcase; live sms de
    rs measure '_recsnap=1; rec_base_sms 10'
    : > "$T/log"
    rs measure "rec_base_sms 10 \"\$STATE/recsnap.10\""
    if [ "$(logline '[roamd] rec base sms: rc=0 db=de (user 10)')" = 1 ] && [ "$(head -1 "$T/toolread")" = DB-sms-user_de ]; then ok "N3 storage de: \`db=de\`, the snapshot's DE bytes"
    else no "N3 storage de: log $(tr '\n' ';' < "$T/log") read [$(head -1 "$T/toolread")]"; fi

    # ---------------------------------------------------------------- N5 and N4 (through the op)
    newcase
    for k in call sms contact event; do live "$k"; done
    snap_all
    : > "$T/log"; : > "$T/agent"
    printf 'fh-x' > "$T/state/.fido2hmac"; printf 'prior line\n' > "$T/state/signin-summary.10"
    op measure
    kinds=$(sed -n 's/^rec-base s3 tok tok \([a-z]*\)|.*/\1/p' "$T/agent" | tr '\n' ' ')
    if [ "$(cat "$T/res" 2>/dev/null)" = OK ] && [ "$kinds" = "call sms contact event " ] && [ ! -e "$T/state/recsnap.10" ]; then
      ok "N5 the op: four agent calls in order, OK, the dir gone"
    else no "N5 the op: res [$(cat "$T/res" 2>/dev/null)] kinds [$kinds] dir $(ls "$T/state" | tr '\n' ' ') out $(cat "$T/out")"; fi
    sumv=$(cat "$T/state/signin-summary.10" 2>/dev/null | tr '\n' ';')
    if [ "$(grep -c "|fh=tok|sum=$T/state/signin-summary.10|" "$T/agent")" = 4 ] && [ "$sumv" = "prior line;agent call;agent sms;agent contact;agent event;" ]; then
      ok "N5 the FIDO2 input read, the summary exported and appended to"
    else no "N5 summary [$sumv] agent $(tr '\n' ';' < "$T/agent")"; fi
    [ "$(logline '[roamd] rec snap call: ok (user 10)')" = 0 ] && [ "$(grep -c '^\[roamd\] recbase user 10: OK (NWP-20270104-04) ' "$T/log")" = 1 ] \
      && ok "N5 one line: the uid and the reply word" || no "N5 the op's line: $(tr '\n' ';' < "$T/log")"
    md=$(stat -c %a "$T/res" 2>/dev/null); [ "$md" = 600 ] && ok "N5 RES is mode 600" || no "N5 RES mode [$md]"
    tl=$(cut -d' ' -f2 "$T/tool"); bad=""
    for q in $tl; do case "$q" in "$T/state/recsnap.10/"*) ;; *) bad="$bad $q" ;; esac; done
    if [ "$(grep -c . "$T/tool")" = 4 ] && [ -z "$bad" ] && [ ! -s "$T/toolstate" ]; then
      ok "N4 every tool path under \$STATE/recsnap.10, no \$STATE/recbase* at any call"
    else no "N4 tool paths [$(tr '\n' ';' < "$T/tool")] outside [$bad] recbase dirs seen [$(tr '\n' ' ' < "$T/toolstate")]"; fi
    # incomplete, absent, a link
    for how in incomplete absent link; do
      newcase
      for k in call sms contact event; do live "$k"; done
      snap_all; : > "$T/agent"
      case "$how" in
        incomplete) rm -f "$T/state/recsnap.10/event/status" ;;
        absent) rm -rf "$T/state/recsnap.10" ;;
        link) mv "$T/state/recsnap.10" "$T/ctl/snap"; ln -s "$T/ctl/snap" "$T/state/recsnap.10" ;;
      esac
      op measure
      if [ "$(cat "$T/res" 2>/dev/null)" = "OK NOSNAP" ] && [ ! -s "$T/agent" ] && [ ! -e "$T/state/recsnap.10" ] && [ ! -L "$T/state/recsnap.10" ]; then
        ok "N5 $how: OK NOSNAP, no agent, gone"
      else no "N5 $how: res [$(cat "$T/res" 2>/dev/null)] agent $(tr '\n' ';' < "$T/agent") state $(ls "$T/state" | tr '\n' ' ')"; fi
    done
    for mode in - 1; do
      newcase; for k in call sms contact event; do live "$k"; done
      snap_all; : > "$T/agent"
      op "$mode"
      if [ "$(cat "$T/res" 2>/dev/null)" = "OK OFF" ] && [ ! -s "$T/agent" ] && [ ! -e "$T/state/recsnap.10" ]; then ok "N5 NOWHERE_CONVERGE $mode: OK OFF, gone"
      else no "N5 NOWHERE_CONVERGE $mode: res [$(cat "$T/res" 2>/dev/null)] agent $(tr '\n' ';' < "$T/agent") state $(ls "$T/state" | tr '\n' ' ')"; fi
    done

    # ---------------------------------------------------------------- N6
    site() { # site <label> <region text> <exact code> [<shell prefix>]
      local ln
      ln=$(printf '%s\n' "$2" | awk -v c="$3" 'index($0, c) == 1 && (length($0) == length(c) || substr($0, length(c) + 1, 1) == " ") {print; n++} END {exit n != 1}') || ln=""
      if [ -z "$ln" ]; then no "N6 $1: the removal line is not in its site once"; return; fi
      newcase; mkdir -p "$T/state/recsnap.10/call"; : > "$T/state/recsnap.10/call/calllog.db"
      rl "${4:-:}
$ln"
      if [ ! -e "$T/state/recsnap.10" ] && [ -e "$T/ctl/control" ]; then ok "N6 $1: the dir is gone"; else no "N6 $1: the dir is still there"; fi
    }
    site "the in op's start" "$ARM_IN" '    rm -rf "$STATE/recsnap.$uid" 2>/dev/null'
    site "a sign-in that did not land" "$(awk '$0 == "  in)" {f = 1} f && $0 == "  out)" {exit} f {print}' "$f")" '    [ "$_inres" = OK ] || rm -rf "$STATE/recsnap.$uid" 2>/dev/null' '_inres=BLANK'
    site "out at its start" "$ARM_OUT" '    rm -rf "$STATE/recsnap.$uid" 2>/dev/null'
    site "coldsweep before stop_mediad" "$ARM_CS" '    rm -rf "$STATE/recsnap.$uid" 2>/dev/null'
    site "the reap (cleanstorage)" "$CLEAN" '  [ -n "${STATE:-}" ] && rm -rf "$STATE/recsnap.$uid" 2>/dev/null'

    # ---------------------------------------------------------------- N7
    # Each of the coldsweep and the out removal lines alone, after each kill: so a missing one is a FAIL.
    for where in coldsweep out; do
      if [ "$where" = coldsweep ]; then rg=$ARM_CS; else rg=$ARM_OUT; fi
      cl=$(printf '%s\n' "$rg" | awk 'index($0, "    rm -rf \"$STATE/recsnap.$uid\" 2>/dev/null") == 1')
      for which in a b; do
        newcase; live call
        if [ "$which" = a ]; then
          printf '*-wal' > "$T/cpfail"; : > "$T/cpkill"
          rs measure '_recsnap=1; rec_base_call 10'
          mark="$T/state/recsnap.10/call/calllog.db-wal"; what="(a) killed inside rec_snap after a partial cp"
        else
          rs measure '_recsnap=1; rec_base_call 10'
          : > "$T/toolkill"
          rs measure 'rec_base_call 10 "$STATE/recsnap.10"'
          mark="$T/state/recsnap.10/call/stage/calllog.db-journal"; what="(b) killed inside the tool after its -shm and -journal"
        fi
        s=$(stray)
        if [ "$RC" = 137 ] && [ -e "$mark" ] && [ -z "$s" ]; then ok "N7 $what: every file under \$STATE is under recsnap.10"
        else no "N7 $what: rc=$RC mark $([ -e "$mark" ] && echo there || echo absent) outside recsnap.10: [$(printf '%s' "$s" | tr '\n' ' ')]"; fi
        rl "${cl:-:}"
        left=$(find "$T/state" "$T/ctl" -type f)
        if [ "$left" = "$T/ctl/control" ]; then ok "N7 $what: after the $where removal line no file is left under \$STATE"
        else no "N7 $what: after the $where removal line files are left: [$(printf '%s' "$left" | tr '\n' ' ')]"; fi
      done
    done

    # ---------------------------------------------------------------- N8
    n=$(grep -c '_recsnap=1 ;;' "$f")
    n8=$(printf '%s\n' "$N8R" | awk -v r='    rm -rf "$STATE/recsnap.$uid" 2>/dev/null' \
      'index($0, r) == 1 {g = 1; next} g && /_recsnap=1 ;;/ {print; c++} END {exit c != 1}') || n8=""
    case "$N8R" in *'rec_base_call "$uid"'*) ;; *) n8="" ;; esac
    if [ "$n" = 1 ] && [ -n "$n8" ]; then
      ok "N8 the line that sets _recsnap: once, in the in arm, after the start removal, before rec_base_call"
    else no "N8 the line that sets _recsnap: $n in the file, in its place [${n8:-none}]"; fi
    for mode in measure 1 -; do
      newcase
      want=""; [ "$mode" = measure ] && want=1
      cv="export NOWHERE_CONVERGE='$mode'"; [ "$mode" = - ] && cv="unset NOWHERE_CONVERGE"
      printf "%s\nunset _recsnap\n%s\nprintf '%%s' \"\${_recsnap:-}\"\n" "$cv" "${n8:-:}" > "$T/n8.sh"
      got=$("$sh" "$T/n8.sh" < /dev/null 2>&1)
      if [ -n "$n8" ] && [ "$got" = "$want" ]; then ok "N8 NOWHERE_CONVERGE $mode: _recsnap [$want]"
      else no "N8 NOWHERE_CONVERGE $mode: _recsnap [$got], want [$want]"; fi
    done
  done

  # R5/S6/H4/I4 of test-rec-base.sh count these call-site patterns over the whole script; the recbase op's dispatch
  # loop must not add one.
  sh=static
  for k in call sms contact event; do
    n=$(grep -cE "^[[:space:]]*rec_base_$k \"\\\$uid\"" "$f")
    [ "$n" = 1 ] && ok "N5 the call site rec_base_$k \"\$uid\" occurs once" || no "N5 the call site rec_base_$k \"\$uid\" occurs $n times"
  done

  [ -n "$quiet" ] || echo "  -- $p ok, $x failed"
  [ "$x" = 0 ]
}

echo "== the record base snapshot and the recbase op (NWP-20270104-04) =="
suite "$SUT"; rc=$?
[ "$rc" = 0 ] || { echo "RESULT: FAIL"; exit "$rc"; }

if [ "$MUTATE" = yes ]; then
  echo "== mutations (each must be CONVICTED under:$MSHELLS) =="
  SHELLS=$MSHELLS
  # sub1 <old> <new> <file>: the file with <old> replaced, only when <old> occurs exactly once (else nothing printed,
  # so the runner reports the mutant as an error, never a pass).
  PYSUB='import sys
o, n, p = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(p).read()
if s.count(o) != 1:
    sys.exit(1)
sys.stdout.write(s.replace(o, n))'
  judge() { # judge <kind> <label> <copy>
    local name="$2" m="$3" res rc want c t bad=""
    mkbin
    if [ "$1" = ctl ]; then
      suite "$m" quiet > /dev/null 2>&1; rc=$?
      if [ "$rc" = 0 ]; then echo "  survived  $name (the control, as it must)"; return 0; fi
      echo "  KILLED    $name -- the control failed the suite (rc=$rc)"; return 1
    fi
    want=${name##*\(}; want=${want%\)}; want=$(printf '%s' "$want" | tr ',' ' ')
    res=$(suite "$m" quiet 2>&1); rc=$?
    for t in $MSHELLS; do
      for c in $want; do
        case "$res" in *"  FAIL  [$t] $c "*) ;; *) bad="$bad $t:$c" ;; esac
      done
    done
    if [ "$rc" = 0 ]; then echo "  SURVIVED  $name"; return 1
    elif [ "$rc" = 1 ] && [ -z "$bad" ]; then echo "  CONVICTED $name"; return 0
    else echo "  NOT CONVICTED (rc $rc, no FAIL line for:${bad:- none})  $name"; return 1; fi
  }
  say() { echo "  $1: the mutation did not apply ($2) -- $3"; }
  RH_SRC=$SUT; RH_JUDGE=judge; RH_SAY=say
  rh_ctl "C0 one comment line added" sed '1s/^/# the control\n/'
  rh_flush || { echo "RESULT: FAIL (the control C0 did not pass)"; exit 1; }
  mut() { rh_mut "$1" python3 -c "$PYSUB" "$2" "$3"; }
  mut "K1 the snapshot branch runs the agent too (N1)" \
    'rec_snap "$1" call "$_db" none; return 0; fi' 'rec_snap "$1" call "$_db" none; fi'
  mut "K2 NOWHERE_CONVERGE=1 snapshots (N2)" \
    '[ "${NOWHERE_CONVERGE:-}" = measure ]; then rec_snap "$1" call' '{ [ "${NOWHERE_CONVERGE:-}" = measure ] || [ "${NOWHERE_CONVERGE:-}" = 1 ]; }; then rec_snap "$1" call'
  mut "K3 snapshot mode reads the live db (N3)" \
    'then _db="$2/call/${_db##*/}"; _st="$2/call/stage";' 'then _st="$2/call/stage";'
  mut "K4 snapshot mode stages in \$STATE/recbase (N4,N7)" \
    '_st="$2/call/stage";' '_st="$STATE/recbase";'
  mut "K5 the op skips the completeness check (N5)" \
    '        case "$_rss" in ok|no-db|copy) ;; *) _rsw="OK NOSNAP" ;; esac' '        :'
  mut "K6 the op keeps the dir (N5)" \
    '    rm -rf "$_rsd" 2>/dev/null' '    :'
  mut "K7 coldsweep's removal dropped (N6,N7)" \
    '    rm -rf "$STATE/recsnap.$uid" 2>/dev/null   # NWP-20270104-04: the record base snapshot (plaintext) goes before the CE eviction' '    :'
  mut "K8 out's removal dropped (N6)" \
    '    rm -rf "$STATE/recsnap.$uid" 2>/dev/null   # NWP-20270104-04: a record base snapshot no recbase consumed never outlives a save' '    :'
  mut "K9 rec_snap copies into \$STATE/recbase-<kind> (N7)" \
    '_d="$STATE/recsnap.$1"; _k="$_d/$2";' '_d="$STATE/recsnap.$1"; _k="$STATE/recbase-$2";'
  mut "K10 the in op never sets _recsnap (N8)" \
    '    case "${NOWHERE_CONVERGE:-}" in measure) _recsnap=1 ;; esac   # NWP-20270105-03: snapshot now, grantTail sends recbase after home' '    :'
  mut "K11 NOWHERE_CONVERGE=1 sets _recsnap too (N8)" \
    'in measure) _recsnap=1 ;; esac' 'in measure|1) _recsnap=1 ;; esac'
  rh_flush; MISSED=$?
  [ "$MISSED" -eq 0 ] || { echo "RESULT: FAIL ($MISSED mutant(s) not convicted)"; exit 1; }
fi
echo "RESULT: PASS"
