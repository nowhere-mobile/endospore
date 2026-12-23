#!/usr/bin/env bash
# test-no-name-in-argv.sh [<nowhere_roamd.sh>] [--mutate] -- roamd passes the profile name to the agent as an @file:
# argument, never in argv (NWP-20261218-06); so does mediad's launcher (NWP-20270102-14, THE MEDIAD LEG below).
#
# WHY THIS IS COMMITTED. /proc/<pid>/cmdline is world-readable on Android, so `ps -A -o args` shows every argument of
# every agent process roamd starts. The passphrase left argv in DIA-20260812-02 (#106): roamd's pw() stages it in a
# 0600 file on the state tmpfs and passes `@file:<path>`, and the agent's resolveArgFiles (core/agent/main.go) reads
# and unlinks that file before its dispatch switch. The profile NAME stayed a bare argument at every call, so a
# sign-in put it in a process list for the length of each fetch, seal and restore. That breaks the blind-login
# property: nothing may show which profiles exist on this device. backlog section B, "The profile name is visible
# in plain text in a process's command line: roamd starts `nowhere_agent fetch-oddata` with the name as an argument".
#
# WHAT IT RUNS. Each case takes ONE agent call statement out of nowhere_roamd.sh BY ANCHOR (never copied: the anchor
# must match exactly one line, and the statement is the anchor line plus the `\` continuation lines on each side of
# it), wraps it only to complete its shell syntax (an `if ... then` gets `: fi`, a background call gets `wait`, a
# call that reads positional parameters runs inside a function called with its caller's arguments), and runs it
# with roamd's REAL pw() and pwv() and a stub agent. round_record runs as its whole real function. The stub agent
# records each argument to its own file before it reads anything, then reads and UNLINKS each staged file, as
# resolveArgFiles does. The only text change to any statement: each rec-base or rec-save pipe (call log, SMS, contacts, calendar) starts with
# /system/bin/nowhere_db_fix, which the run replaces with a stub function of that name.
#
# WHAT IT ASSERTS, per call site and per shell (bash, sh, dash, mksh, whichever the host has):
#   <site>/noname    no argument holds the sentinel profile name (the assertion every mutant must trip)
#   <site>/nopass    no argument holds the sentinel passphrase
#   <site>/name-file argument 3 is @file:<STATE>/.pw.roamd.* and that file held exactly the profile value (plus the
#                    one newline pw writes, which resolveArgFiles strips) -- the scope form included, `<name>#de`
#   <site>/pass-file argument 4 is the same for the passphrase
#   <site>/argv      the verb, `s3`, the argument count and every other argument are exactly what the agent expects
#   <site>/consumed  one agent call ran, and no staged file was left in STATE
# The sentinel name and passphrase hold spaces, both quote kinds, a backslash, a leading `-n` and an inner `@file:`,
# so a staging path that collapsed or split them would fail name-file or pass-file.
#
# MUTANTS (--mutate): for each call site, the profile argument goes back to the bare value (`"$(pw "${name}#de")"` ->
# `"${name}#de"`; for a site that stages it in a variable first, `"$_dpn"` -> the value its `_dpn=$(pw "...")` staged). The mutant must change exactly one line, and <site>/noname must fail for it under every shell.
#
# THE MEDIAD LEG (NWP-20270102-14). nowhere_mediad.sh EXECs the agent as `mediad s3 <name> <pass> ...`, a daemon that
# lives for the whole session, so a bare name there sat in `ps -A -o args` from login to logoff. backlog section B,
# "The mediad process carries the profile name in its command line for the whole session: `nowhere_mediad.sh` starts
# `nowhere_agent mediad s3 <name> ...`". test-mediad-serve.sh EXECUTES both exec lines under every shell; this suite
# scans the launcher's source, $HERE/nowhere_mediad.sh, independently of the roamd harness above:
#   mediad/noname    no line holding `"$AGENT"` passes a bare `"$name"` or `"${name}...` argument (each
#                    `$(pw "...")` is removed from the line first, so the staged form does not match), and exactly
#                    2 lines hold `"$AGENT" mediad s3 "$(pw "$name")"`, so a renamed or deleted line cannot pass by
#                    absence.
#   mutant (--mutate): the exec without MEDIADIR goes back to `"$name"`; mediad/noname must fail for it.
#
# ⚠ NO `cmd | grep -q` ANYWHERE IN THIS FILE (a SIGPIPE under pipefail fails a pipeline whose grep matched).
#
#   bash test-no-name-in-argv.sh            # the cases
#   bash test-no-name-in-argv.sh --mutate   # ... plus the mutants, each of which must be CONVICTED
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
HERE=$(cd "$(dirname "$0")" && pwd)
SUT="${SUT:-$HERE/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
. "$HERE/../../agent/suite-report.sh"

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

SHELLS=""
for s in bash sh dash mksh; do
  if command -v "$s" >/dev/null 2>&1; then SHELLS="$SHELLS $s"
  elif [ "$s" = bash ]; then echo "bash is required" >&2; exit 2
  else echo "$s: absent on this host (skipped)"
  fi
done
SHELLS="${SHELLS# }"

# The sentinels. Neither may appear in any argument; NMS and PWS are what the noname / nopass checks look for.
NMS=NmSentinel7f3a; PWS=PwSentinel91e2
NAME="$NMS o'k \"q\" b\\s @file:x"
PASS="-n $PWS x'y \\e"

# The call sites: id | verb | anchor A | anchor B | wrap | name suffix | expected arguments after the passphrase.
# The anchor line is the ONE line of the script that holds `"$AGENT" <verb> s3 ` and both fixed strings A and B.
# wrap: plain, bg (append wait), if (append `: fi`), elif (put it inside `if false; then :`), fn:<args> (run inside
# site() called with <args>), round_record (the whole real function), func:<fn> <args> (the whole real function <fn>,
# called with <args>: a word in capitals is that fixture's variable, any other word is literal; NWP-20261219-01,
# drm_push, which stages the name in a variable so it can remove the file on every return). Expected arguments are words of fixture names
# (see fixture() below), separated by spaces; `-` means none.
SITES=$(cat <<'EOS'
fetch-oddata|fetch-oddata|NOWHERE_FIDO2_HMAC|"/data/user_de/$uid"|plain||PKG USER_CE USER_DE
round-record|round-record|timeout -k 5 60|"$3"|round_record||PARTS
push-keys|push|"$KSTAGE"|kret=$?|plain|#keys|KSTAGE
fido2-enroll|fido2-enroll|if NOWHERE_SE_SECRET|; then|if||-
fido2-adopt|fido2-adopt|H="$(|"$STATE"|plain||STATE
push-apps|push|"$STAGE"|ret=$?|plain|#apps|STAGE
rec-base-empty|rec-base|call </dev/null|2>&1   # measure|plain||call
rec-base-db|rec-base|nowhere_db_fix calllog-rows|2>&1   # measure|plain||call
rec-base-empty-set|rec-base|call </dev/null|NOWHERE_REC_SET_RC="$_rs"|plain||call
rec-base-db-set|rec-base|nowhere_db_fix calllog-rows|NOWHERE_REC_SET_RC="$_rs"|plain||call
restore-rec-set|restore|"$STATE/recset" >/dev/null|timeout -k 5 60|plain|#rec|RECSET
restore-rec-save|restore|"$_st/in" >/dev/null|timeout -k 5 60|plain|#rec|RECIN
rec-save-call|rec-save|NOWHERE_REC_OUT="$_st/out"|call >>|plain||call
push-rec|push|NOWHERE_CARRY_ESSENTIAL=0|"$_st/out" >/dev/null|plain|#rec|RECOUT
rec-save-commit|rec-save|timeout -k 5 60|commit >>|plain||commit
rec-base-sms-empty|rec-base|sms </dev/null|2>&1   # measure|plain||sms
rec-base-sms-db|rec-base|nowhere_db_fix sms-rows|2>&1   # measure|plain||sms
rec-base-sms-empty-set|rec-base|sms </dev/null|NOWHERE_REC_SET_RC="$_rs"|plain||sms
rec-base-sms-db-set|rec-base|nowhere_db_fix sms-rows|NOWHERE_REC_SET_RC="$_rs"|plain||sms
restore-rec-set-sms|restore|"$STATE/recset-sms" >/dev/null|timeout -k 5 60|plain|#rec|RECSETSMS
rec-save-sms|rec-save|NOWHERE_REC_OUT="$_st/out"|sms >>|plain||sms
rec-save-call-drop|rec-save|call </dev/null|timeout -k 5 60|plain||call
rec-save-sms-drop|rec-save|sms </dev/null|timeout -k 5 60|plain||sms
rec-base-contact-empty|rec-base|contact </dev/null|2>&1   # measure|plain||contact
rec-base-contact-db|rec-base|nowhere_db_fix contacts-rows|2>&1   # measure|plain||contact
rec-base-event-empty|rec-base|event </dev/null|2>&1   # measure|plain||event
rec-base-event-db|rec-base|nowhere_db_fix calendar-rows|2>&1   # measure|plain||event
rec-base-contact-empty-set|rec-base|contact </dev/null|NOWHERE_REC_SET_RC="$_rs"|plain||contact
rec-base-contact-db-set|rec-base|nowhere_db_fix contacts-rows|NOWHERE_REC_SET_RC="$_rs"|plain||contact
restore-rec-set-contact|restore|"$STATE/recset-contact" >/dev/null|timeout -k 5 60|plain|#rec|RECSETCONTACT
rec-base-event-empty-set|rec-base|event </dev/null|NOWHERE_REC_SET_RC="$_rs"|plain||event
rec-base-event-db-set|rec-base|nowhere_db_fix calendar-rows|NOWHERE_REC_SET_RC="$_rs"|plain||event
restore-rec-set-event|restore|"$STATE/recset-event" >/dev/null|timeout -k 5 60|plain|#rec|RECSETEVENT
rec-save-contact|rec-save|NOWHERE_REC_OUT="$_st/out"|contact >>|plain||contact
rec-save-contact-drop|rec-save|contact </dev/null|timeout -k 5 60|plain||contact
rec-save-event|rec-save|NOWHERE_REC_OUT="$_st/out"|event >>|plain||event
rec-save-event-drop|rec-save|event </dev/null|timeout -k 5 60|plain||event
push-sys|push|"$stage"|r=$?|plain|#sys|SYSSTAGE
restore-sys|restore|NOWHERE_PHASE=accounts|"$hold"|plain|#sys|HOLD
restore-keys|restore|NOWHERE_PHASE=keys|"$_krd"|bg|#keys|KRD
restore-media|restore|NOWHERE_PHASE=media|"$MEDIADIR"|bg|#media|MEDIADIR
restore-apps|restore|NOWHERE_PHASE=appcode|"$APPCODE_STAGE"|bg|#apps|APPCODE_STAGE
restore-de-lane|restore|NOWHERE_RESTORE_OWNED="$_inlanes/de-owned"|"$DEDIR"|bg|#de|DEDIR
fido2-is-enrolled|fido2-is-enrolled|NOWHERE_FIDO2_HMAC|2>/dev/null|plain||-
fido2-hmac|fido2-hmac|fresh_hmac="$(|"$STATE"|plain||STATE
restore-ce-lane|restore|elif in_lanes_early|"$USERDIR"|elif||USERDIR
restore-de-fallback|restore|[ -d "$DEDIR" ] && {|_derc=$?|plain|#de|DEDIR
push-helper-vault|push|NOWHERE_FIDO2_HMAC|"$3" >>|fn:vault N USERDIR|<|USERDIR
push-helper-de|push|NOWHERE_FIDO2_HMAC|"$3" >>|fn:de N#de USER_DE|<#de|USER_DE
push-helper-media|push|NOWHERE_FIDO2_HMAC|"$3" >>|fn:media N#media MEDIA_SRC|<#media|MEDIA_SRC
restore-app|restore-app|NOWHERE_OD_CANCEL|"$APPCODE"|if|#apps|PKG APPCODE
converge-park|converge-park|NOWHERE_FIDO2_HMAC|"$pkg"|plain||PKG
push-drm|push|NOWHERE_SE_SECRET="$_dps"|"$_dpp" "$1"|func:drm_push DRMSTAGE 9|#drm|DRMSTAGE
restore-drm|restore|NOWHERE_PHASE=drm|"$_dfd"|bg|#drm|DFD
EOS
)

# fixture <word> -> the value the run gives that name. The harness (run.sh) sets the same variables from this.
fixture() {
  case "$1" in
    PKG) printf '%s' com.example.app ;;
    UID) printf '%s' 11 ;;
    USER_CE) printf '%s' /data/user/11 ;;
    USER_DE) printf '%s' /data/user_de/11 ;;
    PARTS) printf '%s' 'sys=failed' ;;
    STATE) printf '%s' "$D/state" ;;
    RECSET) printf '%s' "$D/state/recset" ;;     # NWP-20261225-04: rec_base_call's #rec restore
    RECSETSMS) printf '%s' "$D/state/recset-sms" ;;   # NWP-20261228-06: rec_base_sms's #rec restore
    RECSETCONTACT) printf '%s' "$D/state/recset-contact" ;;   # NWP-20261229-04: rec_base_contact's #rec restore
    RECSETEVENT) printf '%s' "$D/state/recset-event" ;;       # NWP-20261229-04: rec_base_event's #rec restore
    RECIN) printf '%s' "$D/state/recsave/in" ;;  # NWP-20261225-04: rec_save_call's stage ($_st)
    RECOUT) printf '%s' "$D/state/recsave/out" ;;
    MEDIA_SRC) printf '%s' /data/media/11 ;;
    *) printf '%s' "$D/dir.$1" ;;
  esac
}

# site_line <sut> <verb> <A> <B> -> the line number of the ONE matching line, or nothing.
site_line() {
  awk -v v="\"\$AGENT\" $2 s3 " -v a="$3" -v b="$4" \
    'index($0, v) && index($0, a) && index($0, b) { n++; at = NR } END { if (n == 1) print at }' "$1"
}

# statement <sut> <line> -> the anchor line and its `\` continuation lines on each side of it.
statement() {
  awk -v L="$2" '{ l[NR] = $0 } END {
    s = L; while (s > 1 && l[s - 1] ~ /\\[ \t]*$/) s--
    e = L; while (l[e] ~ /\\[ \t]*$/) e++
    for (i = s; i <= e; i++) print l[i]
  }' "$1"
}

PRINT_SHIM='command -v print >/dev/null 2>&1 || print() { _pn=1; while [ $# -gt 0 ]; do case "$1" in -rn|-nr) _pn=0; shift ;; -r) shift ;; --) shift; break ;; *) break ;; esac; done; if [ "$_pn" = 1 ]; then printf "%s\n" "$*"; else printf "%s" "$*"; fi; }'

# The stub agent: an executable, as "$AGENT" is. One dir per call; each argument goes to its own file BEFORE any
# staged file is read, then each @file: is read into file.<i> and unlinked, as resolveArgFiles does.
AGENT_STUB="$W/agent"
cat > "$AGENT_STUB" <<'EOA'
#!/bin/sh
n=1; while [ -e "$REC_DIR/call.$n" ]; do n=$((n+1)); done
C="$REC_DIR/call.$n"; mkdir -p "$C"
i=0
for a in "$@"; do i=$((i+1)); printf '%s' "$a" > "$C/arg.$i"; done
printf '%s' "$i" > "$C/argc"
i=0
for a in "$@"; do
  i=$((i+1))
  case "$a" in @file:*) p=${a#@file:}; if [ -f "$p" ]; then cat "$p" > "$C/file.$i"; rm -f "$p"; fi ;; esac
done
case "$1" in fido2-adopt|fido2-hmac) echo 0123abcd ;; esac
cat >/dev/null
exit 0
EOA
chmod 700 "$AGENT_STUB"

# extract <sut> <name> -> the whole function <name>() { ... } at column 0, or nothing
extract() { sed -n "/^$2() {/,/^}/p" "$1"; }

# build_case <sut> <site-row> <file> -> 0 and the case body in <file>, or 1 with the reason on stdout
build_case() {
  local sut="$1" row="$2" out="$3" id verb a b wrap sfx exp ln body args w
  IFS='|' read -r id verb a b wrap sfx exp <<<"$row"
  ln=$(site_line "$sut" "$verb" "$a" "$b")
  [ -n "$ln" ] || { echo "the anchor of $id does not match exactly one line"; return 1; }
  if [ "${wrap#func:}" != "$wrap" ]; then
    set -- ${wrap#func:}
    body=$(extract "$sut" "$1")
    [ -n "$body" ] || { echo "$1() not found"; return 1; }
    args="$1"; shift
    for w in "$@"; do case "$w" in [A-Z]*) args="$args \"\$$w\"" ;; *) args="$args $w" ;; esac; done
    body="$body"$'\n'"$args"
  elif [ "$wrap" = round_record ]; then
    body=$(extract "$sut" round_record)
    [ -n "$body" ] || { echo "round_record() not found"; return 1; }
    body="$body"$'\n''round_record "$name" "$pass" "$PARTS"'
  else
    body=$(statement "$sut" "$ln")
    case "$wrap" in
      plain) ;;
      bg) body="$body"$'\n''wait' ;;
      if) body="$body"$'\n'':'$'\n''fi' ;;
      elif) body='if false; then :'$'\n'"$body"$'\n'':'$'\n''fi' ;;
      fn:*)
        args=""
        for w in ${wrap#fn:}; do
          case "$w" in N) args="$args \"\$name\"" ;; N#*) args="$args \"\${name}#${w#N#}\"" ;;
            [A-Z]*) args="$args \"\$$w\"" ;; *) args="$args $w" ;; esac
        done
        body='site() {'$'\n'"$body"$'\n''}'$'\n'"site$args" ;;
      *) echo "unknown wrap $wrap"; return 1 ;;
    esac
    body=${body//\/system\/bin\/nowhere_db_fix /nowhere_db_fix }
  fi
  printf '%s\n' "$body" > "$out"
}

# run_case <shell> <sut> <site-row> <pw-file> <quiet> -> prints ok/--- FAIL lines; returns the failure count.
# Sets FAILED_IDS (space-separated assertion ids that failed).
run_case() {
  local sh="$1" sut="$2" row="$3" pwf="$4" quiet="$5" id verb a b wrap sfx exp D f i n w want got lbl nfail=0 left
  IFS='|' read -r id verb a b wrap sfx exp <<<"$row"
  D=$(mktemp -d -p "$W") || return 1
  mkdir -p "$D/rec" "$D/state" "$D/dir.DEDIR" "$D/dir.CHOOSERU" "$D/dir.CHOOSER0"
  printf '%s' "$NAME" > "$D/name.in"; printf '%s' "$PASS" > "$D/pass.in"
  ok() { [ -n "$quiet" ] || printf 'ok      %s [%s]\n' "$1" "$sh"; }
  no() { nfail=$((nfail+1)); FAILED_IDS="$FAILED_IDS $1"; [ -n "$quiet" ] || printf -- '--- FAIL %s [%s]: %s\n' "$1" "$sh" "$2"; }
  if ! build_case "$sut" "$row" "$D/case.sh" > "$D/why"; then
    no "$id/extract" "$(cat "$D/why")"; return "$nfail"
  fi
  {
    printf 'D=%s\n' "'$D'"
    printf 'export REC_DIR="$D/rec"\nSTATE="$D/state"; LOG="$D/log"; LANE=rw; AGENT=%s\n' "'$AGENT_STUB'"
    printf 'name=$(cat "$D/name.in"); pass=$(cat "$D/pass.in"); _se_v=""; _fh_v=""\n'
    printf 'pkg=%s; uid=%s; lim=60; try=1\n' "$(fixture PKG)" "$(fixture UID)"
    for w in KSTAGE STAGE HOLD KRD MEDIADIR APPCODE_STAGE DEDIR USERDIR APPCODE CHOOSERU CHOOSER0 SYSSTAGE DRMSTAGE DFD; do
      printf '%s=%s\n' "$w" "'$(fixture "$w")'"
    done
    printf 'stage="$SYSSTAGE"; hold="$HOLD"; _krd="$KRD"; _dfd="$DFD"; PARTS=%s; USER_DE=%s; MEDIA_SRC=%s\n' \
      "'$(fixture PARTS)'" "'$(fixture USER_DE)'" "'$(fixture MEDIA_SRC)'"
    printf '_inlanes="$D/lanes"; _inshare=4; _invw=4; _inkr=""; HELDLIST=""; CLAIMSOUT=""; _unf=""\n'
    printf '_st="$STATE/recsave"; _rs=0; _s=0\n'   # NWP-20261225-04: rec_base_call's and rec_save_call's locals
    printf '%s\n' "$PRINT_SHIM"
    printf '%s\n' 'od_park_var() { printf "%s" "$D/park.$1"; }' '_ms() { echo 0; }' \
      'in_lanes_early() { return 0; }' 'od_shipped_prep() { return 0; }' \
      'nowhere_db_fix() { printf "row\n"; }' \
      'timeout() { if [ "$1" = -k ]; then shift 2; fi; shift; "$@"; }'
    cat "$pwf"
    cat "$D/case.sh"
  } > "$D/run.sh"
  "$sh" "$D/run.sh" > "$D/out" 2>&1 < /dev/null

  # one call, all of it recorded
  n=0; for f in "$D/rec"/call.*; do [ -d "$f" ] && n=$((n+1)); done
  if [ "$n" != 1 ]; then
    no "$id/consumed" "$n agent calls ran, want 1; out=[$(tr '\n' ' ' < "$D/out")]"; return "$nfail"
  fi
  f="$D/rec/call.1"
  # noname / nopass: no argument holds a sentinel
  got=""; for i in "$f"/arg.*; do case "$(cat "$i")" in *"$NMS"*) got="$got ${i##*.}" ;; esac; done
  if [ -z "$got" ]; then ok "$id/noname"; else no "$id/noname" "the profile name is in argument(s)$got"; fi
  got=""; for i in "$f"/arg.*; do case "$(cat "$i")" in *"$PWS"*) got="$got ${i##*.}" ;; esac; done
  if [ -z "$got" ]; then ok "$id/nopass"; else no "$id/nopass" "the passphrase is in argument(s)$got"; fi
  # name-file / pass-file
  case "$sfx" in "<"*) sfx=${sfx#<} ;; esac
  for w in name pass; do
    lbl="$id/$w-file"; i=3; want="$NAME$sfx"
    [ "$w" = pass ] && { i=4; want="$PASS"; }
    got=$(cat "$f/arg.$i" 2>/dev/null)
    case "$got" in
      "@file:$D/state/.pw.roamd."*)
        if [ ! -f "$f/file.$i" ]; then no "$lbl" "argument $i names a file the agent could not read"
        elif [ "$(cat "$f/file.$i"; echo x)" != "$want"$'\n'x ]; then no "$lbl" "argument $i's file does not hold the expected value"
        else ok "$lbl"; fi ;;
      *) no "$lbl" "argument $i is not an @file: under STATE/.pw.roamd.*" ;;
    esac
  done
  # argv: verb, s3, count, and every other argument
  want="$verb"$'\n'"s3"; n=4
  if [ "$exp" != - ]; then for w in $exp; do
    case "$w" in [A-Z]*) want="$want"$'\n'"$(fixture "$w")" ;; *) want="$want"$'\n'"$w" ;; esac; n=$((n+1))
  done; fi
  got="$(cat "$f/arg.1" 2>/dev/null)"$'\n'"$(cat "$f/arg.2" 2>/dev/null)"
  i=5; while [ -f "$f/arg.$i" ]; do got="$got"$'\n'"$(cat "$f/arg.$i")"; i=$((i+1)); done
  if [ "$(cat "$f/argc")" = "$n" ] && [ "$got" = "$want" ]; then ok "$id/argv"
  else no "$id/argv" "argc=$(cat "$f/argc") want $n; args (less 3 and 4)=[${got//$'\n'/ | }] want [${want//$'\n'/ | }]"; fi
  # consumed: no staged file left behind
  left=""; for i in "$D/state"/.pw.*; do [ -e "$i" ] && left="$left ${i##*/}"; done
  if [ -z "$left" ]; then ok "$id/consumed"; else no "$id/consumed" "staged file(s) left in STATE:$left"; fi
  return "$nfail"
}

# pw_file <sut> <out> -> roamd's real pw() and pwv(), or 1
pw_file() {
  local p v
  p=$(extract "$1" pw); v=$(grep '^pwv() {' "$1")
  if [ -z "$p" ] || [ -z "$v" ] || [[ "$p" != *'print -r -- "@file:$f"'* ]]; then return 1; fi
  printf '%s\n%s\n' "$p" "$v" > "$2"
}

# suite <sut> [quiet] [site-id] -> the number of failed assertions; FAILED_IDS lists them
suite() {
  local sut="$1" quiet="${2:-}" only="${3:-}" sh row total=0 r pwf
  FAILED_IDS=""
  pwf=$(mktemp -p "$W") || return 1
  if ! pw_file "$sut" "$pwf"; then
    [ -n "$quiet" ] || echo "--- FAIL extract: pw() or pwv() not found in $sut"
    FAILED_IDS=" extract"; return 1
  fi
  for sh in $SHELLS; do
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      [ -z "$only" ] || [ "${row%%|*}" = "$only" ] || continue
      run_case "$sh" "$sut" "$row" "$pwf" "$quiet"; r=$?
      total=$((total + r))
    done <<<"$SITES"
  done
  return "$total"
}

# mediad_scan <nowhere_mediad.sh> -> prints the ok / --- FAIL line of mediad/noname; returns 1 on a failure.
# A source scan, so it runs once, not per shell.
MEDIAD="$HERE/nowhere_mediad.sh"
mediad_scan() {
  local f="$1" bare staged
  [ -f "$f" ] || { printf -- '--- FAIL mediad/noname: no such script: %s\n' "$f"; return 1; }
  bare=$(awk 'index($0, "\"$AGENT\"") { l = $0; gsub(/\$\(pw "[^"]*"\)/, "", l)
                if (index(l, "\"$name\"") || index(l, "\"${name")) printf " %d", NR }' "$f")
  staged=$(awk 'index($0, "\"$AGENT\" mediad s3 \"$(pw \"$name\")\"") { n++ } END { print n + 0 }' "$f")
  if [ -n "$bare" ]; then
    printf -- '--- FAIL mediad/noname: a bare profile name in an agent call on line(s)%s\n' "$bare"; return 1
  fi
  if [ "$staged" != 2 ]; then
    printf -- '--- FAIL mediad/noname: %s line(s) hold "$AGENT" mediad s3 "$(pw "$name")", want 2\n' "$staged"; return 1
  fi
  printf 'ok      mediad/noname\n'
}

echo "no-name-in-argv: $SUT (shells: $SHELLS)"
out=$(suite "$SUT"); rc=$?
mout=$(mediad_scan "$MEDIAD") || rc=$((rc + 1))
out="$out"$'\n'"$mout"
nok=$(grep -c '^ok ' <<<"$out")
if [ "$rc" = 0 ]; then out="$out"$'\n'"PASS: $nok assertions, $(grep -c . <<<"$SITES") call sites and the mediad launcher"
else out="$out"$'\n'"$rc assertion(s) failed"; rc=1; fi
report_plain_run "$rc" "$out" || exit 1

[ "$MUTATE" = yes ] || exit 0

# --- mutants: one call site at a time back to a bare profile argument ---------------------------------------------
echo "mutants:"
mfail=0
while IFS= read -r row; do
  [ -n "$row" ] || continue
  IFS='|' read -r id verb a b wrap sfx exp <<<"$row"
  case "$id" in push-helper-de|push-helper-media) continue ;; esac   # one helper line: push-helper-vault covers it
  M=$(mktemp -p "$W") || exit 2
  ln=$(site_line "$SUT" "$verb" "$a" "$b")
  if [ -z "$ln" ]; then echo "  BROKEN    $id -- no anchor line"; mfail=1; continue; fi
  sed "${ln}s/\"\\\$AGENT\" $verb s3 \"\\\$(pw \"\\([^\"]*\\)\")\"/\"\$AGENT\" $verb s3 \"\\1\"/" "$SUT" > "$M"
  if cmp -s "$SUT" "$M"; then   # the staged-variable form: "$_v" back to what its _v=$(pw "...") staged
    awk -v L="$ln" -v vb="$verb" '
      NR == FNR { if (match($0, /(^|[; ])_[A-Za-z0-9_]+=\$\(pw "[^"]*"\)/)) { a = substr($0, RSTART, RLENGTH); sub(/^[; ]/, "", a)
                    k = a; sub(/=.*/, "", k); v = a; sub(/^[^=]*=\$\(pw "/, "", v); sub(/"\)$/, "", v); S[k] = v }; next }
      FNR == L { p = "\"$AGENT\" " vb " s3 \"$"; i = index($0, p)
                 if (i) { r = substr($0, i + length(p)); k = r; sub(/".*/, "", k)
                          if (k in S) $0 = substr($0, 1, i - 1) "\"$AGENT\" " vb " s3 \"" S[k] "\"" substr(r, length(k) + 2) } }
      { print }' "$SUT" "$SUT" > "$M"
  fi
  d=$(diff "$SUT" "$M" | grep -c '^>')
  if [ "$d" != 1 ]; then echo "  BROKEN    $id -- the mutant changed $d line(s), want 1"; mfail=1; continue; fi
  suite "$M" quiet "$id" >/dev/null
  hit=0; for f in $FAILED_IDS; do [ "$f" = "$id/noname" ] && hit=$((hit+1)); done
  nsh=$(wc -w <<<"$SHELLS")
  if [ "$hit" = "$nsh" ]; then echo "  CONVICTED $id -- by $id/noname under $SHELLS"
  else echo "  SURVIVED  $id -- $id/noname failed under $hit of $nsh shell(s); failed: [$FAILED_IDS ]"; mfail=1; fi
done <<<"$SITES"
# The mediad leg: the exec without MEDIADIR back to the bare name. It must change exactly one line.
M=$(mktemp -p "$W") || exit 2
sed '/^exec "\$AGENT" mediad s3 /s/"\$(pw "\$name")"/"$name"/' "$MEDIAD" > "$M"
d=$(diff "$MEDIAD" "$M" | grep -c '^>')
if [ "$d" != 1 ]; then echo "  BROKEN    mediad-exec -- the mutant changed $d line(s), want 1"; mfail=1
elif mout=$(mediad_scan "$M"); then echo "  SURVIVED  mediad-exec -- mediad/noname passed"; mfail=1
else echo "  CONVICTED mediad-exec -- by mediad/noname"; fi
if [ "$mfail" != 0 ]; then echo "MUTATE FAILED"; exit 1; fi
echo "MUTATE OK: every mutant convicted"
