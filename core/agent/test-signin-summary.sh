#!/usr/bin/env bash
# test-signin-summary.sh [--mutate] -- a sign-in's restore and parked summary reach an in-session issue report
# (NWP-20261122-09, backlog: An issue report's logs sections keep only the last 299 lines of each log, so a sign-in's
# own summary lines ... roll out under the Auto sweep's per-app lines before the report is sent). The `in` arm exports
# NOWHERE_SIGNIN_SUMMARY=$STATE/signin-summary.<uid>; each CDC restore (signinSummaryAppend), od_parked_report and each
# timed step of the arm (_ssum, NWP-20261130-08) append one line to it; signin_summary.go reads it into signin_* status
# keys, digits only, at session scope only, for the report's own uid only.
#
# The Go half runs signin_summary_test.go (the writer, the reader, the merge and the two call-site pins). The shell
# half extracts the REAL head of the `in` arm from nowhere_roamd.sh BY ANCHOR (from `  in)` to the line that exports
# NOWHERE_SIGNIN_SUMMARY) and runs it under every shell found (bash sh, plus dash and mksh when installed):
#   A  uid=10: an old signin-summary.10 is removed, signin-summary.11 is untouched, the export names .10;
#   B  uid='' and uid=1a: no export, and no file is removed;
#   C  _ssum, extracted BY NAME: the exact line for an ordinary and a 13-digit start (both signs of mksh's 32-bit wrap),
#      and no line and nothing on stderr for no variable, a bad start, a bad end or an end before the start;
#   D  the whole arm and the script head: each bracket sits around its step (signin_in_ms, reap, acct and the three reown;
#      the CE reown's bracket is the barrier's wait, NWP-20261210-04);
#   E  the real timer lines in file order behind a stub clock: 35 s of work before the arm and 1 s after it give
#      phase=reap ms=35000 and phase=in ms=36000.
# NWP-20261224-10 (backlog: A sign-in starts a process for nearly every step, and on a phone where a process start is
# expensive that roughly doubles the sign-in): C also runs the REAL _pc (extracted by name) on a fake stat file named by
# _PROC_STAT: a good pair writes procs=<end minus start>; a missing, unreadable or non-digit file and an end below the
# start write the line without it. D also pins: every _ssum call passes a third argument, every bracket's start and
# _sum0 read _pc beside them, _pc's body forks nothing, and endospore.te holds the proc_stat read once. m43-m50.
# NWP-20261226-10 (the same row, step 2a): the restore inside `in` is split into three brackets, in_vault (the vault
# restore, from its start in the elif chain to TIMING in-vault, on the landing path and on the failed one), in_lanes
# (from the lanes' start in in_lanes_early to TIMING in-lanes) and in_tail (from _ttail to TIMING in-tail). D also pins:
# each new start reads _pc beside its clock, each `_ssum in_*` passes its start count, both in-vault paths write
# in_vault, and each line comes before the unset of its start. E runs the real bracket edges in the order a sign-in runs
# them (in_lanes_early, the first term of the elif, before the vault start) behind the stub clock AND the real _pc on a
# fake stat file: the landing path, the failed path, and a failed path whose vault never started. m51-m55.
# NWP-20261203-09 (backlog: A sign-in fetches every CE vault chunk fresh: ...): each scope line also carries the restore
# split (restore_split.go): fetched_bytes, wait_ms, write_ms and the parked skip's three counts; m29-m36 break it.
# NWP-20261217-03 (backlog: All of shared storage restores after the gate, ...): the #media line also carries the split
# mediaRestorePlan made (split, bg_files/bytes, pre_other_files/bytes); m38-m42 break it.
# NWP-20261228-13 (backlog §B 'A nearly empty profile takes about 85 s from submit to home; target under 60 s', cause
# 15): each step of the landing tail writes its own line, tail_mediad, tail_surface, tail_ks (the Keystore part, INSIDE
# surface), tail_hold, tail_claims, tail_reap, tail_bt (INSIDE the Bluetooth job) and tail_btwait. D also pins each
# bracket: its start reads _pc beside its clock, its `_ssum tail_*` follows its TIMING in-tail-* line, tail_bt is in the
# job's parentheses, tail_ks starts before ks_signin_reset and ends after the #drm stage's rm, and tail_reap reuses the
# reap's _sumt/_sump. E runs the real tail edges (the job included) behind the stub clock and the real _pc, and checks
# each tail_* line's ms and procs; the job and the foreground take turns on the clock (the job waits for stop_mediad's
# go, stop_mediad waits for the job), so no value depends on scheduling. m56-m61.
# test-od-parked-report.sh pins od_parked_report's own append.
# --mutate breaks each guard in turn on a COPY (the roamd script or the Go package); each mutant must be CONVICTED
# (the shell one under every shell; the Go ones by a real `--- FAIL`). One that fails to apply or compile is a failure.
# NWP-20270102-13: MUTJOBS=<n> (default 1, the serial run) judges n mutants at once through ci/mutjobs.sh. The parent
# builds each Go mutant's own package copy under $W in declaration order; the judge runs the Go tests in that copy,
# scores it and removes the copy. Each judge has its own copy under $W and nothing else, so the judges share nothing.
# The shell mutants stay in the parent (they are cheap) and give their verdicts, one per shell, in declaration order.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
. ./suite-report.sh
TESTS='TestSigninSummary'
ROAMD=../vendor-common/bin/nowhere_roamd.sh
[ -f "$ROAMD" ] || { echo "no such script: $ROAMD" >&2; exit 2; }
TE=../../editions/endospore/vendor/sepolicy/endospore.te   # NWP-20261224-10: case D's proc_stat read
[ -f "$TE" ] || { echo "no such file: $TE" >&2; exit 2; }
SHELLS="bash sh"
for s in dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done

out=$(go test -count=1 -timeout 180s -run "$TESTS" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1

# extract <script> <out> -> 0 when the arm head was found and holds both exports
extract() {
  local f="$1" out="$2" piece
  rm -f "$out"
  piece=$(awk '$0 == "  in)" {f=1; next} f{print} f&&/export NOWHERE_SIGNIN_SUMMARY=/{exit}' "$f")
  case "$piece" in *'export NOWHERE_HEAL_UNTIL'*'export NOWHERE_SIGNIN_SUMMARY='*) ;; *) return 1 ;; esac
  printf '%s\n' "$piece" > "$out"
}

# shellsuite <roamd> <shell> [quiet] [endospore.te] -> 0 when every case behaved
shellsuite() {
  local f="$1" sh_="$2" quiet="${3:-}" te="${4:-$TE}" p=0 x=0 body T u got fn arm c ACR pcf TS mode want FRAG
  ok() { p=$((p+1)); [ -n "$quiet" ] || printf '  ok    [%s] %s\n' "$sh_" "$1"; }
  no() { x=$((x+1)); [ -n "$quiet" ] || printf '  FAIL  [%s] %s\n' "$sh_" "$1"; }
  body=$(mktemp -p "$W") || return 2
  extract "$f" "$body" || { no "EXTRACTION FAILED -- the in arm head or its NOWHERE_SIGNIN_SUMMARY export is missing in $f"; return 1; }

  # prep <dir> <uid> -> <dir>/run.sh: the arm head behind its variables and stubs, then the export it left
  prep() {
    local d="$1"
    mkdir -p "$d/state"
    printf 'old\n' > "$d/state/signin-summary.10"
    printf 'other\n' > "$d/state/signin-summary.11"
    printf 'shared\n' > "$d/state/signin-summary."
    printf 'odd\n' > "$d/state/signin-summary.1a"
    {
      printf "uid='%s'; STATE='%s'; LOG='%s'\n" "$2" "$d/state" "$d/log"
      printf '%s\n' 'unset NOWHERE_SIGNIN_SUMMARY; uiderrors_floor_take() { :; }'
      cat "$body"
      printf 'printf "%%s\\n" "${NOWHERE_SIGNIN_SUMMARY:-unset}" > "%s"\n' "$d/env"
    } > "$d/run.sh"
  }

  # ---- A: uid=10 ----
  T=$(mktemp -d -p "$W") || return 2
  prep "$T" 10
  "$sh_" "$T/run.sh" >/dev/null 2>"$T/err"
  [ ! -e "$T/state/signin-summary.10" ] && ok "A the old signin-summary.10 is removed" \
    || no "A signin-summary.10 survived the arm head: '$(cat "$T/state/signin-summary.10" 2>/dev/null)'"
  [ "$(cat "$T/state/signin-summary.11" 2>/dev/null)" = other ] && ok "A signin-summary.11 is untouched" \
    || no "A another uid's signin-summary.11 was touched"
  got=$(cat "$T/env" 2>/dev/null)
  [ "$got" = "$T/state/signin-summary.10" ] && ok "A the export names this uid's file" \
    || no "A NOWHERE_SIGNIN_SUMMARY is '$got', want $T/state/signin-summary.10"
  [ ! -s "$T/err" ] && ok "A the head ran with nothing on stderr" || no "A stderr: $(head -n 2 "$T/err")"

  # ---- B: a uid that is empty or not all digits ----
  for u in '' 1a; do
    T=$(mktemp -d -p "$W") || return 2
    prep "$T" "$u"
    "$sh_" "$T/run.sh" >/dev/null 2>/dev/null
    got=$(cat "$T/env" 2>/dev/null)
    [ "$got" = unset ] && ok "B uid='$u': no export" || no "B uid='$u': NOWHERE_SIGNIN_SUMMARY is '$got', want unset"
    if [ -e "$T/state/signin-summary." ] && [ -e "$T/state/signin-summary.1a" ] && [ -e "$T/state/signin-summary.10" ]; then
      ok "B uid='$u': no file removed"
    else
      no "B uid='$u': a signin-summary file was removed"
    fi
  done

  # ---- C: _ssum ----
  fn=$(mktemp -p "$W") || return 2
  awk '$0 == "_ssum() {" {f=1} f{print} f&&/^}$/{exit}' "$f" > "$fn"
  # NWP-20261224-10: the real _pc, by name, beside it
  pcf=$(mktemp -p "$W") || return 2
  awk '$0 == "_pc() {" {f=1} f{print} f&&/^}$/{exit}' "$f" > "$pcf"
  if [ ! -s "$fn" ] || [ ! -s "$pcf" ]; then
    no "C EXTRACTION FAILED -- no _ssum or no _pc in $f"
  else
    # ssum_run <dir> <now> <word> <start> [pstart]: _ssum behind a stub clock, under this shell. The stat file is
    # $1/stat, absent unless a case plants it.
    ssum_run() {
      { cat "$pcf" "$fn"; printf '_PROC_STAT=%s\n_ms() { echo %s; }\n_ssum "%s" "%s" "%s"\necho "rc=$?"\n' "$1/stat" "$2" "$3" "$4" "${5:-}"; } > "$1/run.sh"
      "$sh_" "$1/run.sh" >"$1/out" 2>"$1/err"
    }
    T=$(mktemp -d -p "$W") || return 2
    export NOWHERE_SIGNIN_SUMMARY="$T/s"
    ssum_run "$T" 1250 reap 1000
    got=$(cat "$T/s" 2>/dev/null)
    [ "$got" = "v=1 phase=reap ms=250" ] && ok "C start 1000, end 1250: the exact line" || no "C start 1000, end 1250: '$got'"
    # The second start's low 32 bits have the sign bit set: on mksh a raw numeric test reads it as negative.
    for c in 1762000000000 1764147483648; do
      rm -f "$T/s"
      ssum_run "$T" "$((c + 250))" in "$c"
      got=$(cat "$T/s" 2>/dev/null)
      [ "$got" = "v=1 phase=in ms=250" ] && ok "C the 13-digit start $c: 250" || no "C the 13-digit start $c: '$got'"
      [ ! -s "$T/err" ] && ok "C the 13-digit start $c: nothing on stderr" || no "C the 13-digit start $c: stderr: $(head -n 1 "$T/err")"
    done
    for c in '1250 reap ' '1250 reap 0' '1250 reap x' '1250 reap 5+5' '0 reap 1000' '999 reap 1000'; do
      rm -f "$T/s"
      # shellcheck disable=SC2086
      set -- $c
      ssum_run "$T" "$1" "$2" "${3:-}"
      [ ! -e "$T/s" ] && ok "C now=$1 start='${3:-}': no line" || no "C now=$1 start='${3:-}': wrote '$(cat "$T/s")'"
      [ ! -s "$T/err" ] && ok "C now=$1 start='${3:-}': nothing on stderr" || no "C now=$1 start='${3:-}': stderr: $(head -n 1 "$T/err")"
      got=$(cat "$T/out" 2>/dev/null)
      [ "$got" = rc=0 ] && ok "C now=$1 start='${3:-}': returns 0" || no "C now=$1 start='${3:-}': '$got', want rc=0"
    done
    # NWP-20261224-10: the processes count. A fake stat file in /proc/stat's shape; _pc reads its processes line.
    # pstat <file> <processes>: write it
    pstat() { printf 'cpu  1 2 3 4\ncpu0 1 2 3 4\nintr 99 1 2\nctxt 12345\nbtime 1700000000\nprocesses %s\nprocs_running 2\n' "$2" > "$1"; }
    for c in '5000 5432 procs=432' '5000 5000 procs=0' '2147480000 2147490000 procs=10000'; do
      # shellcheck disable=SC2086
      set -- $c
      rm -f "$T/s"; pstat "$T/stat" "$2"
      ssum_run "$T" 1250 reown 1000 "$1"
      got=$(cat "$T/s" 2>/dev/null)
      [ "$got" = "v=1 phase=reown ms=250 $3" ] && ok "C counter $1 to $2: $3" || no "C counter $1 to $2: '$got', want 'v=1 phase=reown ms=250 $3'"
      [ ! -s "$T/err" ] && ok "C counter $1 to $2: nothing on stderr" || no "C counter $1 to $2: stderr: $(head -n 1 "$T/err")"
    done
    # Each of these writes the line without procs, nothing on stderr, and returns 0: no stat file, an unreadable
    # one (a directory), a non-digit or a leading-zero counter, a stat file with no processes line, an end below the
    # start, and no or a bad start.
    for c in 'none 5000 5432' 'dir 5000 5432' 'bad 5000 54x2' 'bad 5000 05432' 'noline 5000 5432' 'bad 5432 5000' \
             'bad - 5432' 'bad x1 5432' 'bad 012 5432'; do
      # shellcheck disable=SC2086
      set -- $c
      rm -rf "$T/s" "$T/stat"
      case "$1" in
        dir) mkdir "$T/stat" ;;
        bad) pstat "$T/stat" "$3" ;;
        noline) printf 'cpu  1 2 3 4\nctxt 12345\n' > "$T/stat" ;;
      esac
      u=$2; [ "$u" = - ] && u=
      ssum_run "$T" 1250 reown 1000 "$u"
      got=$(cat "$T/s" 2>/dev/null)
      [ "$got" = "v=1 phase=reown ms=250" ] && ok "C stat $1 start='$u' end=$3: no procs" \
        || no "C stat $1 start='$u' end=$3: '$got', want 'v=1 phase=reown ms=250'"
      [ ! -s "$T/err" ] && ok "C stat $1 start='$u' end=$3: nothing on stderr" || no "C stat $1 start='$u' end=$3: stderr: $(head -n 1 "$T/err")"
      got=$(cat "$T/out" 2>/dev/null)
      [ "$got" = rc=0 ] && ok "C stat $1 start='$u' end=$3: returns 0" || no "C stat $1 start='$u' end=$3: '$got', want rc=0"
    done
    rm -rf "$T/stat"
    unset NOWHERE_SIGNIN_SUMMARY
    rm -f "$T/s"; ssum_run "$T" 1250 reap 1000
    [ ! -e "$T/s" ] && ok "C no NOWHERE_SIGNIN_SUMMARY: no file" || no "C no NOWHERE_SIGNIN_SUMMARY: a file was written"
  fi

  # ---- D: the brackets in the whole arm ----
  arm=$(mktemp -p "$W") || return 2
  awk '$0 == "  in)" {f=1} f{print} f&&/^    ;;$/{exit}' "$f" > "$arm"
  # NWP-20261211-04: lane M (#media and its tail) starts in in_lanes_early, which the arm calls; its lines are read with it
  awk '$0 == "in_lanes_early() {" {f=1} f{print} f&&/^\}$/{exit}' "$f" >> "$arm"
  # adj <label> <regex of a line> <regex of the next line>: exactly one such pair of lines in the arm
  adj() {
    local got_
    got_=$(A_="$2" B_="$3" awk 'p && $0 ~ ENVIRON["B_"] {n++} {p = ($0 ~ ENVIRON["A_"])} END {print n+0}' "$arm")
    [ "$got_" = 1 ] && ok "D $1" || no "D $1 ($got_ such pairs of lines, want 1)"
  }
  adj "the pre-arm reap line follows the file's export" '^      export NOWHERE_SIGNIN_SUMMARY=' '^    _ssum reap "\$_sumt" "\$\{_sump:-\}"'
  adj "signin_in_ms ends right before the commit of the OK reply" '^      _ssum in "\$_sum0" "\$\{_sum0p:-\}"$' '^      uiderrors_floor_commit "\$_uefloor"'
  adj "the OK reply is next" '^      uiderrors_floor_commit "\$_uefloor"' '^      echo "OK \$uid" > "\$RES"; _inres=OK$'
  # NWP-20261210-03: the lanes start at the vault restore's success. NWP-20261211-04: lanes M and K start beside it, in
  # in_lanes_early; the vault's TIMING line and then lane A's setup follow its success
  adj "the vault's TIMING in-vault line follows the vault restore's success" '^      _ceok=1$' '^      _tlog in-vault "\$_tv"'
  # (Superseded by NWP-20261216-02: "lane A's setup ends with its no-lane-dir branch" -- lane A starts in in_lanes_early, and
  # the join moves its stage onto .appcode; the stage's removal follows the publication and precedes TIMING in-join.)
  adj "the join removes lane A's stage right before TIMING in-join" '^      rm -rf "\$APPCODE_STAGE" 2>> "\$LOG"$' '^      _tlog in-join "\$_tj"'
  adj "in_lanes_early's setup ends with its no-lane-dir branch" '^    echo "\[roamd\] IN restore lanes NOT started' '^  fi$'
  # NWP-20261210-04: the CE reown runs as a background job; its bracket is the barrier's wait, on the barrier's one line.
  c=$(grep -cxF '      if [ -n "$_cerp" ]; then _sumt=$(_ms); _pc; _sump=$_PC; _tt=$(_ms); wait "$_cerp" 2>/dev/null; _tlog reown-ce-wait "$_tt"; _ssum reown "$_sumt" "${_sump:-}"; _cerp=""; fi' "$arm")
  [ "$c" = 1 ] && ok "D the CE reown bracket is the barrier's wait" || no "D the barrier line with the CE reown bracket: $c, want 1"
  adj "the #de reown starts in its success branch" '^      if \[ "\$_derc" = 0 \]; then$' '^        _sumt=\$\(_ms\); _pc; _sump=\$_PC$'
  adj "the #de reown ends after its restorecon" '_tlog restorecon-de ' '^        _ssum reown "\$_sumt" "\$\{_sump:-\}"$'
  # NWP-20261210-03: the #media restore and its tail run in lane M. NWP-20261211-04: lane M is in in_lanes_early, and a
  # stopped lane (the vault failed) skips the tail
  adj "the #media reown starts before the tail" '^      if \[ "\$_mdrc" = 0 \] && \[ ! -e "\$_inlanes/stop" \]; then$' '^        _sumt=\$\(_ms\); _pc; _sump=\$_PC$'
  adj "the #media tail is next" '^        _sumt=\$\(_ms\); _pc; _sump=\$_PC$' '^        restore_media_tail "\$MEDIADIR"$'
  adj "the #media reown ends after the tail" '^        restore_media_tail "\$MEDIADIR"$' '^        _ssum reown "\$_sumt" "\$\{_sump:-\}"$'
  # NWP-20261122-21: lane S fetched #sys beside the vault, so acct_restore takes lane S's status when there is one; the
  # bracket is still the one line that calls it (lane S's wait before it is TIMING sys-wait, outside the bracket)
  ACR='^        if \[ -n "\$_slrc" \]; then acct_restore "\$uid" "\$_slrc"; else acct_restore "\$uid"; fi; _acrc=\$\?'
  adj "acct starts right before acct_restore" '^        _sumt=\$\(_ms\); _pc; _sump=\$_PC$' "$ACR"
  adj "acct ends after acct_restore" "$ACR" '^        _ssum acct "\$_sumt" "\$\{_sump:-\}"$'
  adj "reap ends after reap_orphan_provisioned" '^      reap_orphan_provisioned "\$CHOOSER0' '^      _ssum reap "\$_sumt" "\$\{_sump:-\}"$'
  adj "reap starts right before reap_stale_ondemand" '^      _sumt=\$\(_ms\); _pc; _sump=\$_PC$' '^      reap_stale_ondemand "\$CHOOSER0'
  c=$(grep -c '_ssum reown "\$_sumt" "\${_sump:-}"' "$arm")
  [ "$c" = 3 ] && ok "D the arm and in_lanes_early hold exactly three reown lines" || no "D the arm and in_lanes_early hold $c reown lines, want 3"
  got=$(awk '/^_ms\(\) \{/{a=NR} /^ *_sum0=/{n++; b=NR} /^\[ -f "\$REQ" \]/{c=NR} END{print (n==1 && a && a<b && b<c)}' "$f")
  [ "$got" = 1 ] && ok "D _sum0 is set once, after _ms and before the request is read" \
    || no "D _sum0 is not set once, between _ms and the request read"
  # NWP-20261224-10: the processes count. Every _ssum call passes the bracket's start count as its third argument.
  c=$(grep -cE '^[^#]*_ssum (in|reap|reown|acct) ' "$f")
  u=$(grep -cE '^[^#]*_ssum (reap|reown|acct) "\$_sumt" "\$\{_sump:-\}"($|[ ;])|^[^#]*_ssum in "\$_sum0" "\$\{_sum0p:-\}"$' "$f")
  [ "$c" = 7 ] && [ "$u" = 7 ] && ok "D the seven _ssum calls each pass the start count" \
    || no "D $c _ssum calls, $u of them with the start count, want 7 and 7"
  # Each _ssum bracket's start reads _pc beside it (a bracket without it would count from the last read's value): the six
  # _sumt brackets (two reap, three reown, acct) and _sum0. The sys-wait _sumt feeds only a TIMING line, so it has none.
  c=$(grep -cE '_sumt=\$\(_ms\); _pc; _sump=\$_PC($|[; ])' "$f")
  u=$(grep -cE '_sumt=\$\(_ms\)($|[; ])' "$f")
  [ "$c" = 6 ] && [ "$u" = 7 ] && ok "D each of the six _sumt brackets reads _pc at its start (and sys-wait does not)" \
    || no "D $c of $u _sumt starts read _pc, want 6 of 7"
  c=$(grep -cxF '_sum0=$(_ms); _pc; _sum0p=$_PC' "$f")
  [ "$c" = 1 ] && ok "D _sum0 reads _pc beside it" || no "D the _sum0 line with its _pc: $c, want 1"
  # _pc forks nothing: no command substitution, no backquote, no pipe in its body.
  got=$(awk '$0 == "_pc() {" {f=1} f{print} f&&/^}$/{exit}' "$f" | grep -v '^ *#')
  case "$got" in
    '') no "D no _pc in the script" ;;
    *'$('*|*'`'*|*'|'*) no "D _pc's body forks: $(printf '%s' "$got" | tr '\n' ' ')" ;;
    *'done < "${_PROC_STAT:-/proc/stat}"'*) ok "D _pc reads /proc/stat on a redirect and forks nothing" ;;
    *) no "D _pc does not read \${_PROC_STAT:-/proc/stat} on a redirect" ;;
  esac
  # NWP-20261226-10: the three `in` sub-steps. Each start reads _pc beside its clock, once in the script.
  for c in '_tv=$(_ms) && { _pc; _tvp=$_PC; } && NOWHERE_RESTORE_OWNER=' '_tlanes=$(_ms); _pc; _tlp=$_PC' \
           '_ttail=$(_ms); _pc; _ttp=$_PC; _btrd='; do
    u=$(grep -cF "$c" "$arm")
    [ "$u" = 1 ] && ok "D the start reads _pc beside its clock: $c" || no "D the start '$c': $u, want 1"
  done
  c=$(grep -cE '(_tv|_tlanes|_ttail)=\$\(_ms\)' "$f")
  [ "$c" = 3 ] && ok "D the three sub-step clocks start once each" || no "D $c sub-step clock starts, want 3"
  # Each `_ssum in_*` passes its start count: two in_vault (both paths), one in_lanes, one in_tail.
  c=$(grep -cE '^[^#]*_ssum in_' "$f")
  u=$(grep -cE '^      _ssum in_vault "\$_tv" "\$\{_tvp:-\}"($| )|^      _ssum in_lanes "\$_tlanes" "\$\{_tlp:-\}"($| )|^      _ssum in_tail "\$_ttail" "\$\{_ttp:-\}"($| )' "$f")
  [ "$c" = 4 ] && [ "$u" = 4 ] && ok "D the four _ssum in_* calls each pass the start count" \
    || no "D $c _ssum in_* calls, $u of them with the start count, want 4 and 4"
  adj "the landing path writes in_vault after its TIMING line" '^      _tlog in-vault "\$_tv"' '^      _ssum in_vault "\$_tv" "\$\{_tvp:-\}"'
  adj "the failed path writes in_vault after its TIMING line" '^      \[ -z "\$_tv" \] \|\| _tlog in-vault "\$_tv"' '^      _ssum in_vault "\$_tv" "\$\{_tvp:-\}"'
  adj "in_lanes follows TIMING in-lanes" '^      _tlog in-lanes "\$_tlanes"$' '^      _ssum in_lanes "\$_tlanes" "\$\{_tlp:-\}"'
  adj "in_tail follows TIMING in-tail, before its unset" '^      _tlog in-tail "\$_ttail"$' '^      _ssum in_tail "\$_ttail" "\$\{_ttp:-\}"'
  adj "the tail's unset is next and drops _ttp and the step starts" '^      _ssum in_tail ' '^      unset _btrd _btpid _btjrc _btjn _tit _ttail _ttp _titp _tks _tksp$'
  # NWP-20261228-13: the eight tail steps. Each line follows its step's TIMING line; each start reads _pc beside its clock.
  TS='"\$_tit" "\$\{_titp:-\}"$'
  adj "tail_mediad starts right before stop_mediad" '^      _tit=\$\(_ms\); _pc; _titp=\$_PC$' '^      stop_mediad '
  adj "tail_mediad follows TIMING in-tail-mediad" '^      _tlog in-tail-mediad "\$_tit"$' "^      _ssum tail_mediad $TS"
  adj "tail_surface starts right after the tail_mediad line" '^      _ssum tail_mediad ' '^      _tit=\$\(_ms\); _pc; _titp=\$_PC$'
  adj "tail_ks starts right before ks_signin_reset" '^      _tks=\$\(_ms\); _pc; _tksp=\$_PC$' '^      ks_signin_reset "\$uid"'
  adj "TIMING in-tail-ks follows the #drm stage's rm" '^      \[ -z "\$\{DRM_IN_ROOT:-\}" \] \|\| rm -rf "\$DRM_IN_ROOT/\$uid" 2>/dev/null$' '^      _tlog in-tail-ks "\$_tks"$'
  adj "tail_ks follows TIMING in-tail-ks" '^      _tlog in-tail-ks "\$_tks"$' '^      _ssum tail_ks "\$_tks" "\$\{_tksp:-\}"$'
  got=$(awk '/^      _tks=\$\(_ms\)/{a=NR} /^      ks_signin_reset /{b=NR} /^      keystore_restore /{c=NR} /drm_lay "\$DRM_IN_ROOT\/\$uid" signin/{d=NR} /^      _ssum tail_ks /{e=NR} /^      _tlog in-tail-surface /{g=NR} END{print (a && a<b && b<c && c<d && d<e && e<g)}' "$arm")
  [ "$got" = 1 ] && ok "D tail_ks holds ks_signin_reset, keystore_restore and drm_lay, inside surface" \
    || no "D tail_ks does not hold ks_signin_reset, keystore_restore and drm_lay inside surface"
  adj "tail_surface follows TIMING in-tail-surface" '^      _tlog in-tail-surface "\$_tit"$' "^      _ssum tail_surface $TS"
  adj "tail_hold starts at the hold's Serial note" '^      # Serial \(NWP-20261211-05\): hold_ondemand follows' '^      _tit=\$\(_ms\); _pc; _titp=\$_PC$'
  adj "tail_hold follows TIMING in-tail-hold" '^      _tlog in-tail-hold "\$_tit"$' "^      _ssum tail_hold $TS"
  adj "tail_claims starts right after the tail_hold line" '^      _ssum tail_hold ' '^      _tit=\$\(_ms\); _pc; _titp=\$_PC$'
  adj "tail_claims follows TIMING in-tail-claims" '^      _tlog in-tail-claims "\$_tit"$' "^      _ssum tail_claims $TS"
  adj "tail_reap follows TIMING in-tail-reap and reuses the reap's start" '^      _tlog in-tail-reap "\$_sumt"' '^      _ssum tail_reap "\$_sumt" "\$\{_sump:-\}"($| )'
  c=$(grep -cxF '      _tit=$(_ms); _pc; _titp=$_PC; wait "$_btpid" 2>/dev/null; _tlog in-tail-bt-wait "$_tit"' "$arm")
  [ "$c" = 1 ] && ok "D the bt-wait start reads _pc beside its clock" || no "D the bt-wait line with its _pc: $c, want 1"
  adj "tail_btwait follows TIMING in-tail-bt-wait" '_tlog in-tail-bt-wait "\$_tit"$' "^      _ssum tail_btwait $TS"
  c=$(grep -cxF '      ( _tbt=$(_ms); _pc; _tbtp=$_PC; bt_reset "$USERDIR"; _btjrc=$?; [ -z "$_btrd" ] || echo "$_btjrc ${BT_RESTORED:-}" > "$_btrd/bt" 2>> "$LOG"; _tlog in-tail-bt "$_tbt"; _ssum tail_bt "$_tbt" "${_tbtp:-}" ) &' "$arm")
  [ "$c" = 1 ] && ok "D tail_bt is written inside the Bluetooth job, after its TIMING line" || no "D the Bluetooth job line with tail_bt inside: $c, want 1"
  c=$(grep -cE '_tit=\$\(_ms\)' "$arm"); u=$(grep -cE '_tit=\$\(_ms\); _pc; _titp=\$_PC($|;)' "$arm")
  [ "$c" = 5 ] && [ "$u" = 5 ] && ok "D each of the five _tit starts reads _pc beside it" || no "D $u of $c _tit starts read _pc, want 5 of 5"
  c=$(grep -cE '^[^#]*_ssum tail_' "$f")
  u=$(grep -cE '_ssum tail_(mediad|surface|hold|claims|btwait) "\$_tit" "\$\{_titp:-\}"$|_ssum tail_ks "\$_tks" "\$\{_tksp:-\}"$|_ssum tail_reap "\$_sumt" "\$\{_sump:-\}"($| )|_ssum tail_bt "\$_tbt" "\$\{_tbtp:-\}" \) &$' "$f")
  [ "$c" = 8 ] && [ "$u" = 8 ] && ok "D the eight _ssum tail_* calls each pass the start count" \
    || no "D $c _ssum tail_* calls, $u of them with the start count, want 8 and 8"
  # each tail line comes before TIMING in-tail, so before the unset of its start
  got=$(awk '/^[^#]*_ssum tail_/{n++; if (NR>a) a=NR} /^      _tlog in-tail "\$_ttail"$/{b=NR} END{print (n==8 && a && a<b)}' "$arm")
  [ "$got" = 1 ] && ok "D every tail_* line comes before TIMING in-tail" || no "D a tail_* line is after TIMING in-tail"
  # in_lanes is written before the unset of its start, and both of the lanes' unsets drop _tlp
  got=$(awk '/^      _ssum in_lanes /{a=NR} /^      unset .* _tlanes _tlp /{n++; if (!b) b=NR} END{print (n==2 && a && a<b)}' "$arm")
  [ "$got" = 1 ] && ok "D in_lanes comes before the lanes' unset, and both unsets drop _tlp" \
    || no "D in_lanes is not before the lanes' unset, or an unset of _tlanes keeps _tlp"
  c=$(grep -cxF 'allow endospore_priv proc_stat:file { getattr open read };' "$te")
  [ "$c" = 1 ] && ok "D endospore.te lets endospore_priv read proc_stat, once" || no "D endospore.te holds the proc_stat read $c times, want 1"

  # ---- E: work before the arm is in the total and in the reap key; the three `in` sub-steps ----
  # NWP-20261226-10: the real _pc on a fake stat file; advance <ms> <processes> moves the clock and the counter. The
  # sub-steps' edges run in the order a sign-in runs them: the lanes' start (in_lanes_early, the elif's first term), the
  # vault's start (the elif's own link, cut out of its line), then the arm's lines in file order. Three runs:
  #   s  the vault landed:  reap 35000/500, in_vault 40000/300, in_lanes 52100/1210, the tail steps (NWP-20261228-13),
  #      in_tail 23600/579, in 111700/2309. The tail: bt 1700/60 (the job; stop_mediad's wait for it puts it in mediad
  #      too), mediad 4200/150, ks 800/35 (ks_signin_reset, keystore_restore, drm_lay), surface 7800/235, hold
  #      3000/70, claims 3300/80, reap (and the second reap line) 5300/44, btwait 0/0.
  #   f  the vault failed:  reap, then in_vault 2000/30 from the failed path
  #   n  the vault never started (an empty _tv): reap alone
  if [ -s "$fn" ] && [ -s "$pcf" ]; then
    for mode in s f n; do
      T=$(mktemp -d -p "$W") || return 2
      echo 1000000 > "$T/clock"
      printf 'cpu  1 2 3 4\nprocesses 5000\nprocs_running 2\n' > "$T/stat"
      {
        cat "$pcf" "$fn"
        printf 'CLOCK=%s\nPSTAT=%s\n_PROC_STAT=%s\nSTATE=%s\nLOG=/dev/null\nLANE=rw\nNOWHERE_SIGNIN_SUMMARY=%s\n' "$T/clock" "$T/stat" "$T/stat" "$T" "$T/s"
        cat <<'EOS'
export NOWHERE_SIGNIN_SUMMARY
_ms() { cat "$CLOCK"; }
_tlog() { :; }
advance() {
  echo $(( $(cat "$CLOCK") + $1 )) > "$CLOCK"
  printf 'cpu  1 2 3 4\nprocesses %s\nprocs_running 2\n' $(( $(sed -n 's/^processes //p' "$PSTAT") + $2 )) > "$PSTAT"
}
reap_retry_run() { advance 30000 400; }
userdir_recheck() { advance 5000 100; }
# NWP-20261228-13: the tail's steps. The job's bt_reset waits for stop_mediad's go, and stop_mediad waits for the job,
# so the job's clock reads fall between the foreground's, in one order. Bounded: a timeout is on stderr, never a pass.
bt_reset() {
  _bw=0
  while [ ! -e "$STATE/go" ]; do
    _bw=$((_bw+1)); [ "$_bw" -lt 200 ] || { echo "E: bt_reset never got its go" >&2; break; }
    sleep 0.05
  done
  advance 1700 60; BT_RESTORED=0; return 0
}
stop_mediad() { : > "$STATE/go"; wait "$_btpid" 2>/dev/null; advance 2500 90; }
ks_signin_reset() { advance 300 10; }
keystore_restore() { advance 400 20; }
drm_lay() { advance 100 5; }
tz_surface() { advance 7000 200; }
hold_ondemand() { advance 3000 70; }
reap_stale_ondemand() { advance 5000 40; }
reap_orphan_provisioned() { advance 300 4; }
uid=11
DRM_IN_ROOT=$STATE/drm
mkdir -p "$DRM_IN_ROOT/11"
EOS
        # The real lines, in the script's own order, so a start moved past the two steps gives a short total.
        awk '/^ *_sum0=\$\(_ms\)/ || /^_sumt=\$\(_ms\)/ || /^\[ "\$LANE" = rw \] && (reap_retry_run|userdir_recheck)$/ || /^    _ssum reap "\$_sumt"/ {print}' "$f"
        awk '/^  _tlanes=\$\(_ms\)/ {print; print "advance 100 10"}' "$f"
        FRAG=$(sed -n 's/^    elif in_lanes_early && od_shipped_prep && \(.*\) && NOWHERE_RESTORE_OWNER=.*/\1/p' "$f")
        [ "$mode" = n ] && FRAG=:
        MODE=$mode FRAG=$FRAG awk '
          /^    elif in_lanes_early && od_shipped_prep && / { e = NR; print ENVIRON["FRAG"]; print (ENVIRON["MODE"] == "s" ? "advance 40000 300" : "advance 2000 30"); next }
          /^      _rrc=\$\?$/ { r = NR }
          ENVIRON["MODE"] == "s" && e && !r {
            if ($0 ~ /^      _tlog in-lanes /) print "advance 12000 900"
            if ($0 ~ /_tlog in-vault|_ssum in_vault|_tlog in-lanes|_ssum in_lanes|^      unset .*_tlanes/) print
          }
          ENVIRON["MODE"] == "s" && r {
            # NWP-20261228-13: from the tail start on, its edges and the steps the stubs above time; claims has no stub
            if ($0 ~ /_ttail=\$\(_ms\)/) t = 1
            if (t && $0 ~ /_ttail=\$\(_ms\)|^      \( _tbt=|^      _btpid=\$!$|^      (_tit|_tks|_sumt)=\$\(_ms\)|^      (stop_mediad|ks_signin_reset|keystore_restore|tz_surface|hold_ondemand|reap_stale_ondemand|reap_orphan_provisioned) |^      if \[ -n "\$\{DRM_IN_ROOT:-\}" \]|^      \[ -z "\$\{DRM_IN_ROOT:-\}" \] \|\| rm -rf "\$DRM_IN_ROOT\/\$uid" 2>\/dev\/null$|_tlog in-tail|^ *_ssum (tail_|reap |in_tail)|^      unset .*_ttail/) {
              if ($0 ~ /^      _tlog in-tail-claims /) print "advance 3300 80"
              print
            }
            if ($0 ~ /^      _ssum in "/) { print "advance 1000 20"; print; exit }
          }
          ENVIRON["MODE"] != "s" && r {
            if ($0 ~ /_rrc=\$\?$|_tlog in-vault|_ssum in_vault/) print
            if ($0 ~ /^      unset _inshare /) { print; exit }
          }' "$f"
      } > "$T/run.sh"
      "$sh_" "$T/run.sh" >/dev/null 2>"$T/err"
      got=$(tr '\n' ';' < "$T/s" 2>/dev/null)
      case $mode in
        s) want='v=1 phase=reap ms=35000 procs=500;v=1 phase=in_vault ms=40000 procs=300;v=1 phase=in_lanes ms=52100 procs=1210;'
           want="${want}v=1 phase=tail_bt ms=1700 procs=60;v=1 phase=tail_mediad ms=4200 procs=150;v=1 phase=tail_ks ms=800 procs=35;"
           want="${want}v=1 phase=tail_surface ms=7800 procs=235;v=1 phase=tail_hold ms=3000 procs=70;v=1 phase=tail_claims ms=3300 procs=80;"
           want="${want}v=1 phase=reap ms=5300 procs=44;v=1 phase=tail_reap ms=5300 procs=44;v=1 phase=tail_btwait ms=0 procs=0;"
           want="${want}v=1 phase=in_tail ms=23600 procs=579;v=1 phase=in ms=111700 procs=2309;" ;;
        f) want='v=1 phase=reap ms=35000 procs=500;v=1 phase=in_vault ms=2000 procs=30;' ;;
        n) want='v=1 phase=reap ms=35000 procs=500;' ;;
      esac
      [ "$got" = "$want" ] && ok "E run $mode: $want" || no "E run $mode: '$got', want '$want'"
      [ ! -s "$T/err" ] && ok "E run $mode: nothing on stderr" || no "E run $mode: stderr: $(head -n 1 "$T/err")"
    done
  else
    no "E EXTRACTION FAILED -- no _ssum or no _pc in $f"
  fi

  [ -n "$quiet" ] || printf '  [%s] (%d ok, %d failed)\n' "$sh_" "$p" "$x"
  [ "$x" = 0 ]
}

SRC=0
echo "shells: $SHELLS"
for s in $SHELLS; do
  echo "== in arm head [$s] =="
  shellsuite "$ROAMD" "$s" || SRC=1
done
[ "$SRC" = 0 ] || { echo "shell half FAILED"; exit 1; }
echo "shell half passed"
[ "${1:-}" = --mutate ] || exit 0

echo; echo "== mutants (each MUST be convicted) =="
fails=0
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
# smut <label> <sed args...>: a COPY of roamd, refused when the sed changed nothing; convicted under EVERY shell
smut() {
  local label="$1" m s_; shift
  m=$(mktemp -p "$W") || { mj_now "  INERT     $label -- no temp file" 1; return; }
  sed "$@" "$ROAMD" > "$m"
  if cmp -s "$ROAMD" "$m"; then mj_now "  INERT     $label -- the mutation did not apply" 1; rm -f "$m"; return; fi
  for s_ in $SHELLS; do
    if shellsuite "$m" "$s_" quiet; then mj_now "  SURVIVED  [$s_] $label" 1; else mj_now "  convicted [$s_] $label" 0; fi
  done
  rm -f "$m"
}
# judge <label> <copy>: one Go mutant's verdict (score_mutant), run as a job by mj_run; it removes the copy
judge() {
  local label="$1" P="$2" res mrc
  res=$(cd "$P" && go test -count=1 -timeout 180s -run "$TESTS" -v . 2>&1); mrc=$?
  rm -rf "$P"
  score_mutant "$label" "$mrc" "$res"
}
# mut <label> <file> <regex> <replacement>: exactly one substitution in a package copy; needs a real `--- FAIL`
mut() {
  local label=$1 file=$2 P
  P=$(mktemp -d -p "$W") || { mj_now "  INERT     $label -- no temp dir" 1; return; }
  cp -a . "$P" || { mj_now "  INERT     $label -- the package copy failed" 1; rm -rf "$P"; return; }
  python3 - "$P/$file" "$3" "$4" <<'PY' || { mj_now "  INERT     $label -- the mutation did not apply" 1; rm -rf "$P"; return; }
import re, sys
p, pat, repl = sys.argv[1:4]
s = open(p).read()
n, k = re.subn(pat, lambda m: m.expand(repl), s, count=1)
if k != 1 or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
  mj_run "$label" judge "$label" "$P"
}

mut "m1 the scope table accepts any phase" signin_summary.go \
  'if !ok \{\n\t\treturn\n\t\}\n(\tms := restMs)' 'if !ok {\n\t\tword = os.Getenv("NOWHERE_PHASE")\n\t}\n\1'
mut "m2 the reader accepts a non-digit value" signin_summary.go 'ms=\(\[0-9\]\{1,12\}\)' 'ms=([^ ]{1,12})'
mut "m3 the merge runs at device scope" signin_summary.go 'if deviceScope \|\| status == nil' 'if status == nil'
mut "m4 the writer call removed" main.go '\n\t+signinSummaryAppend\(m, restMs, hr\.ms\)[^\n]*' '\n\t\t\t_ = hr'
mut "m5 the merge ignores the uid" signin_summary.go 'signinSummaryPrefix\+uid' '"signin-summary"'
smut "m6 the in arm's per-uid rm removed" -e 's#rm -f "\$STATE/signin-summary\.\$uid" 2>/dev/null##'
# NWP-20261130-08. Each names the assertion that convicts it.
# m7, m8, m9: the heal counted twice. TestSigninSummaryAppendHeal and TestSigninSummaryHealCountsOnce; TestSigninSummaryStatusHeal; TestSigninSummarySourcePins.
mut "m7 the writer keeps the heal in ms" signin_summary.go 'ms := restMs - healMs' 'ms := restMs'
mut "m8 the reader adds the heal per line, not last per scope" signin_summary.go \
  'heal\[s\], _ = strconv\.ParseInt\(m\[6\], 10, 64\)' 'hv, _ := strconv.ParseInt(m[6], 10, 64)\n\t\t\theal[s] += hv'
mut "m9 the restore verb passes no heal" main.go 'signinSummaryAppend\(m, restMs, hr\.ms\)' 'signinSummaryAppend(m, restMs, 0*hr.ms)'
# m10-m13: a key dropped. TestSigninSummaryStatusFull's exact map.
mut "m10 signin_<scope>_store_reads dropped" signin_summary.go \
  'out\["signin_"\+s\+"_store_reads"\], out\["signin_"\+s\+"_cap_calls"\] = m\[7\], m\[8\]' 'out["signin_"+s+"_cap_calls"] = m[8]'
mut "m11 signin_<scope>_cap_calls dropped" signin_summary.go \
  'out\["signin_"\+s\+"_store_reads"\], out\["signin_"\+s\+"_cap_calls"\] = m\[7\], m\[8\]' 'out["signin_"+s+"_store_reads"] = m[7]'
mut "m12 signin_heal_ms dropped" signin_summary.go 'out\["signin_heal_ms"\] = strconv\.FormatInt\(sum, 10\)' '_ = sum'
mut "m13 the phase keys dropped" signin_summary.go 'out\["signin_"\+w\+"_ms"\] = strconv\.FormatInt\(n, 10\)' '_, _ = w, n'
# m14: TestSigninSummaryAppendEachPhase's exact line. m15: TestSigninSummaryPrefetchCountsCapCalls. m16: TestSigninSummaryRestoreHealTime.
mut "m14 the writer puts the cap count in store_reads" signin_summary.go \
  'healMs, atomic\.LoadInt64\(&traceGetN\)' 'healMs, atomic.LoadInt64(&traceCapN)'
mut "m15 the batch prefetch is not counted" main.go \
  'traceSince\(&traceCapN, &traceCapNs, func\(\) \{\n\t\t\tcaps, ttl, err = gw\.readCaps\(keys\[i:end\]\)\n\t\t\}\)' 'caps, ttl, err = gw.readCaps(keys[i:end])'
mut "m16 restoreHeal does not time the heal" media_heal.go 'hr\.ms = time\.Since\(hStart\)\.Milliseconds\(\)' '_ = hStart'
# m17-m23: shell half case D (m23: its "_sum0 is set once"). m24: case C, the sign-bit start under mksh and the non-digit starts under bash and dash.
smut "m17 _ssum in removed" -e '/^      _ssum in "\$_sum0" "\${_sum0p:-}"$/d'
smut "m18 _ssum reap removed" -e '/^      _ssum reap "\$_sumt" "\${_sump:-}"$/d'
smut "m19 _ssum acct removed" -e '/^        _ssum acct "\$_sumt" "\${_sump:-}"$/d'
smut "m20 the CE _ssum reown removed" -e 's/_tlog reown-ce-wait "\$_tt"; _ssum reown "\$_sumt" "\${_sump:-}"; /_tlog reown-ce-wait "$_tt"; /'
smut "m21 the #de _ssum reown removed" -e '/_tlog restorecon-de /{n;/_ssum reown/d;}'
smut "m22 the #media _ssum reown removed" -e '/^        restore_media_tail "\$MEDIADIR"$/{n;/_ssum reown/d;}'
smut "m23 _sum0 removed" -e '/^_sum0=\$(_ms); _pc; _sum0p=\$_PC$/d'
smut "m24 _ssum guards the raw start with a numeric test" -e 's/^  case "\${2:-}" in .*) return 0 ;; esac$/  [ "${2:-0}" -gt 0 ] || return 0/'
# m25-m28: the start of signin_in_ms and the pre-arm reap line. Each names the case that convicts it.
# m25, m26: case E's exact lines, the total short by the 35 s. m27: case E, no reap line. m28: case D's "pre-arm reap line".
smut "m25 _sum0 starts on the arm's first line" -e '/^_sum0=\$(_ms); _pc; _sum0p=\$_PC$/d' -e '/^  in)$/a\    _sum0=$(_ms); _pc; _sum0p=$_PC'
smut "m26 _sum0 starts after the two steps" -e '/^_sum0=\$(_ms); _pc; _sum0p=\$_PC$/d' -e '/^\[ "\$LANE" = rw \] \&\& userdir_recheck$/a\_sum0=$(_ms); _pc; _sum0p=$_PC'
smut "m27 the pre-arm reap line removed" -e '/^    _ssum reap "\$_sumt"/d'
smut "m28 the pre-arm reap line before the file's rm" -e '/^    _ssum reap "\$_sumt"/d' \
  -e '/^    case "\$uid" in .*rm -f "\$STATE\/signin-summary\.\$uid"/i\    _ssum reap "$_sumt"'
# NWP-20261203-09: the restore split. Each names the assertion that convicts it.
# m29: TestSigninSummaryRestoreSplit run A, fetched bytes == the head's sizes. m30: run A, wait >= 40 ms. m31: run B, write >= 40 ms.
mut "m29 getChunk adds no fetched bytes" main.go 'atomic\.AddInt64\(&restoreFetchedBytes, int64\(len\(b\)\)\)' '_ = b'
mut "m30 the writer does not time the futures wait" main.go 'atomic\.AddInt64\(&restoreWaitNs, int64\(time\.Since\(w0\)\)\)' '_ = w0'
mut "m31 the writer does not time pw.Write" main.go 'atomic\.AddInt64\(&restoreWriteNs, int64\(time\.Since\(p0\)\)\)' '_ = p0'
# m32: TestSigninSummaryUnfetchedCounts, the counters against the unfetched: line.
mut "m32 restoreSkippingParked stores no unfetched counts" unfetched_fetch.go \
  'atomic\.StoreInt64\(&restoreUnfetchedPkgs,[^\n]*\n\t*atomic\.StoreInt64\(&restoreUnfetchedBytes,[^\n]*\n\t*atomic\.StoreInt64\(&restoreUnfetchedChunks,[^\n]*' \
  '_, _, _ = skip, notFetched, nChunks'
# m33, m35: TestSigninSummarySplitKeys's exact values (write_ms reads 7; wait_ms reads 3).
mut "m33 the reader puts wait_ms under signin_<scope>_write_ms" signin_summary.go '= m\[10\], m\[11\]' '= m[11], m[10]'
# m34: TestSigninSummaryStatusUnreadable, the old-shape line.
mut "m34 the six split groups made optional" signin_summary.go \
  '( fetched_bytes=\(\[0-9\]\{1,15\}\).*? unfetched_chunks=\(\[0-9\]\{1,12\}\))' '(?:\1)?'
mut "m35 the writer prints the write time as wait_ms" signin_summary.go 'atomic\.LoadInt64\(&restoreWaitNs\)' 'atomic.LoadInt64(&restoreWriteNs)'
# m36: TestSigninSummaryStatusFull's signin_media_user_files (it reads the vault's fetched_bytes group).
mut "m36 the media groups not renumbered" signin_summary.go '= m\[15\], m\[16\]' '= m[9], m[10]'
# NWP-20261122-21: m37, case D's "acct starts right before acct_restore" (the acct line now takes lane S's status).
smut "m37 acct's start removed" -e '/^      if \[ -z "\$_innet" \]; then$/{n;/^        _sumt=\$(_ms); _pc; _sump=\$_PC$/d;}'
# NWP-20261217-03 (backlog: All of shared storage restores after the gate, ...): the #media line's split group. Each names
# the assertion that convicts it.
# m38: TestSigninSummaryMediaSplitCounts's exact pre_other (the user-media .db and .nomedia stay before the gate).
mut "m38 pre_other counts user media" media_after_gate.go '!inBg\[rel\] && !isUserMediaRel\(rel\)' '!inBg[rel]'
# m39: TestSigninSummaryMediaNoSplit's split=0 on every arm that does not split.
mut "m39 the plan always records split=1" media_after_gate.go \
  'rec := mediaSplitRec\{preOtherFiles: otherFiles' 'rec := mediaSplitRec{split: true, preOtherFiles: otherFiles'
# m40: TestSigninSummaryMediaSplitReader's "an indexed line without the group" (an old line must still read).
mut "m40 the split group made mandatory" signin_summary.go \
  '(pre_other_bytes=\(\[0-9\]\{1,15\}\)\))\?\$' '\1$'
# m41: TestSigninSummaryMediaSplitReader's "the group" values (bg_files 4, pre_other_files 2).
mut "m41 the reader swaps bg_files and pre_other_files" signin_summary.go \
  '\{"split", "bg_files", "bg_bytes", "pre_other_files", "pre_other_bytes"\}' '{"split", "pre_other_files", "bg_bytes", "bg_files", "pre_other_bytes"}'
# m42: TestSigninSummaryMediaSplitReader's "a later line without the group".
mut "m42 the five split keys left out of the delete list" signin_summary.go \
  'append\((\[\]string\{"user_files", "user_bytes", "other_files", "other_bytes", "indexed"\}), signinSummaryMediaSplitKeys\.\.\.\)' '\1'
# NWP-20261224-10: the processes count. Each names the case that convicts it.
# m43: D, _pc forks. m44: C, the procs field dropped. m45: C, a negative count written. m46, m47: D, a bracket's _pc removed.
smut "m43 _pc forks" -e 's/^          \*) _PC=\$_v ;;$/          *) _PC=$(echo "$_v") ;;/'
smut "m44 _ssum drops procs" -e 's/^  echo "v=1 phase=\$1 ms=\$_d\$_p"/  echo "v=1 phase=$1 ms=$_d"/'
smut "m45 _ssum writes a negative count" -e 's/^      if \[ "\$_p" -ge 0 \]; then _p=" procs=\$_p"; else _p=""; fi ;;$/      _p=" procs=$_p" ;;/'
smut "m46 the acct bracket's _pc removed" -e '/^        _sumt=\$(_ms); _pc; _sump=\$_PC$/{N;s/^\(        _sumt=\$(_ms)\); _pc; \(_sump=\$_PC\n        if \[ -n "\$_slrc" \]; then acct_restore\)/\1; \2/;}'
smut "m47 the _sum0 _pc removed" -e 's/^_sum0=\$(_ms); _pc; _sum0p=\$_PC$/_sum0=$(_ms); _sum0p=$_PC/'
# m48: D, _ssum in without its start count. m49: TestSigninSummaryPhaseProcs, the reown procs summed. m50: D, endospore.te.
smut "m48 _ssum in without its start count" -e 's/^      _ssum in "\$_sum0" "\${_sum0p:-}"$/      _ssum in "$_sum0"/'
mut "m49 the reown procs replaced instead of summed" signin_summary.go '\t\t\t\tprocs\[m\[1\]\] \+= pn' '\t\t\t\tprocs[m[1]] = pn'
tm=$(mktemp -p "$W") || exit 2
sed '/^allow endospore_priv proc_stat:file { getattr open read };$/d' "$TE" > "$tm"
if cmp -s "$TE" "$tm"; then mj_now "  INERT     m50 the proc_stat read removed -- the mutation did not apply" 1
else
  for s_ in $SHELLS; do
    if shellsuite "$ROAMD" "$s_" quiet "$tm"; then mj_now "  SURVIVED  [$s_] m50 the proc_stat read removed" 1
    else mj_now "  convicted [$s_] m50 the proc_stat read removed" 0; fi
  done
fi
# NWP-20261226-10: the three `in` sub-steps. Each names the case that convicts it.
# m51: D's start-count calls and E run s's in_vault line. m52: D's tail start and E run s's in_tail count.
# m53: D's failed-path adjacency and E run f's in_vault line.
smut "m51 in_vault's third argument dropped" -e '/^      _tlog in-vault "\$_tv"/{n;s/^\(      _ssum in_vault "\$_tv"\) "\${_tvp:-}"/\1/;}'
smut "m52 the _pc read at in_tail's start removed" -e 's/^      _ttail=\$(_ms); _pc; _ttp=\$_PC; /      _ttail=$(_ms); _ttp=$_PC; /'
smut "m53 the failed in-vault path's _ssum removed" -e '/^      \[ -z "\$_tv" \] || _tlog in-vault /{n;/^      _ssum in_vault /d;}'
# m54: TestSigninSummaryInSubsteps and TestSigninSummaryWidestFits, the in_lanes keys. m55: TestSigninSummaryInSubsteps,
# the two in_vault lines' sum (a once-phase's second line replaces).
mut "m54 in_lanes dropped from signinSummaryPhaseRe" signin_summary.go \
  'reown\|in_vault\|in_lanes\|in_tail\|tail_mediad\|' 'reown|in_vault|in_tail|tail_mediad|'
mut "m55 in_vault put in signinSummaryOnce" signin_summary.go \
  'signinSummaryOnce = map\[string\]bool\{"home": true' 'signinSummaryOnce = map[string]bool{"in_vault": true, "home": true'
# NWP-20261228-13: the tail steps. Each names the case that convicts it.
# m56: D's tail_surface adjacency and count, E run s's tail_surface line. m57: D's job line and count, E run s's tail_bt
# line (the parent has no _tbt). m58: D's tail_ks start and order, E run s's tail_ks ms. m59: D's tail_reap adjacency
# and count, E run s's tail_reap line.
smut "m56 _ssum tail_surface removed" -e '/^      _ssum tail_surface /d'
smut "m57 tail_bt moved after the join (outside the job)" -e 's/; _ssum tail_bt "\$_tbt" "\${_tbtp:-}" ) &$/ ) \&/' \
  -e '/^      _ssum tail_btwait /a\      _ssum tail_bt "$_tbt" "${_tbtp:-}"'
smut "m58 tail_ks starts after keystore_restore" -e '/^      _tks=\$(_ms); _pc; _tksp=\$_PC$/d' \
  -e '/^      keystore_restore   # #210 p2/a\      _tks=$(_ms); _pc; _tksp=$_PC'
smut "m59 tail_reap reads a fresh start, not _sumt" \
  -e 's/^      _ssum tail_reap "\$_sumt" "\${_sump:-}"/      _trs=$(_ms); _pc; _trsp=$_PC; _ssum tail_reap "$_trs" "${_trsp:-}"/'
# m60: TestSigninSummaryTailSteps and TestSigninSummaryWidestFits, the tail_hold keys. m61: TestSigninSummaryWidestFits,
# the widest file over the old bound.
mut "m60 tail_hold dropped from signinSummaryPhaseRe" signin_summary.go \
  'tail_ks\|tail_hold\|tail_claims\|tail_reap\|tail_bt\|tail_btwait\|acct\|' 'tail_ks|tail_claims|tail_reap|tail_bt|tail_btwait|acct|'
mut "m61 signinSummaryMaxBytes back to 4096" signin_summary.go 'const signinSummaryMaxBytes = 6144' 'const signinSummaryMaxBytes = 4096'
mj_drain; fails=$((fails + MJ_FAILS))
[ "$fails" -eq 0 ] && echo "== all 61 mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
