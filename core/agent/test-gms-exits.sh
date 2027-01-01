#!/usr/bin/env bash
# test-gms-exits.sh [--mutate] -- the issue report's Play services exit records (NWP-20261201-02): the Go half
# (report_gms_exits_test.go) and roamd's `gmsexits)` arm, run for real under every shell found (bash sh dash mksh).
# --mutate re-runs each against a COPY with one part broken. Each mutant must be CONVICTED by the assertion it names; one
# that fails to apply, or fails to compile, counts as a failure.
# NWP-20270108-16: also boot_app_exits, the counts of the woken apps that ended (report_boot_exits_test.go, roamd's
# `bootexits)` arm, and the BOOTWOKE block of its `bootwake)` arm, which keeps the list of the woken apps).
#
#   bash test-gms-exits.sh                          # the Go tests and the arm, under every shell found
#   bash test-gms-exits.sh --mutate                 # ... plus the mutants
#   bash test-gms-exits.sh --arm <roamd> <shell>    # the arm alone, one roamd copy and one shell (the mutant runner)
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run '^Test(GmsExits|BootExits)' .)

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

MUTATE=no; SUT=../vendor-common/bin/nowhere_roamd.sh; ARM_ONLY=no; ONLY=""
case "${1:-}" in
  --mutate) MUTATE=yes ;;
  --arm)    ARM_ONLY=yes; SUT="$2"; ONLY="$3" ;;
esac
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
SELF="$PWD/$(basename "$0")"

SHELLS=""
for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
[ -z "$ONLY" ] || SHELLS=" $ONLY"
[ -n "$SHELLS" ] || { echo "no shell to run under" >&2; exit 2; }

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# --- the arm ------------------------------------------------------------------------------------------------
# Extracted BY ANCHOR, never copied; if the anchors move, extraction fails loudly.
OP=$(sed -n '/^  gmsexits)$/,/^    ;;$/p' "$SUT" | sed '1d;$d')
case "$OP" in *'"$AGENT" gmsexits'*) ;; *) echo "EXTRACTION FAILED: the gmsexits) op" >&2; exit 2 ;; esac
BOP=$(sed -n '/^  bootexits)$/,/^    ;;$/p' "$SUT" | sed '1d;$d')
case "$BOP" in *'"$AGENT" bootexits'*) ;; *) echo "EXTRACTION FAILED: the bootexits) op" >&2; exit 2 ;; esac
WAKE=$(sed -n '/^  bootwake)$/,/^    ;;$/p' "$SUT")
WOKE=$(printf '%s\n' "$WAKE" | sed -n '/# BOOTWOKE-BEGIN/,/# BOOTWOKE-END/p')
case "$WOKE" in *'.bootwoke'*) ;; *) echo "EXTRACTION FAILED: the BOOTWOKE block of the bootwake) op" >&2; exit 2 ;; esac

# Modes are asserted only where the filesystem keeps them. Probed, never assumed.
P=$(mktemp -d -p "$W"); : > "$P/f"; chmod 600 "$P/f" 2>/dev/null
MODES=no; [ "$(stat -c %a "$P/f" 2>/dev/null)" = 600 ] && MODES=yes; rm -rf "$P"
mode600(){ [ "$MODES" = no ] || [ "$(stat -c %a "$1" 2>/dev/null)" = 600 ]; }

SENTINEL=dumpsys-stderr-sentinel

mkstubs(){   # mkstubs <dir> <dumpsys exit status> <ok|fail|silent>
  mkdir -p "$1/bin"
  cat > "$1/bin/date" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  +%s) echo 1614904500 ;;
  '+%Y-%m-%d %H:%M:%S') echo '2021-03-05 00:35:00' ;;
  *) echo stub-date ;;
esac
STUB
  cat > "$1/bin/dumpsys" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" > "$1/dumpsys.args"
readlink /proc/self/fd/0 > "$1/dumpsys.stdin"
echo framework-output
echo "$SENTINEL" >&2
exit $2
STUB
  cat > "$1/agent" <<STUB
#!/usr/bin/env bash
printf '%s|%s|%s\n' "\$#" "\$1" "\$2" > "$1/agent.args"
cat > "$1/agent.stdin"
[ "$3" = fail ] && exit 1
[ "$3" = silent ] && exit 0
echo "OK 2 0"
[ -e "$1/roamro.res" ] && : > "$1/partial"
echo "main reason=OTHER sub=OTHER imp=400 age_s=60"
echo "persistent reason=LOW_MEMORY sub=OTHER imp=400 age_s=299"
STUB
  chmod +x "$1/bin/date" "$1/bin/dumpsys" "$1/agent"
}

RACE=no
runop(){     # runop <shell> <dir> <dumpsys exit status> <ok|fail|silent>: the arm with uid 10 under <shell>
  local sh="$1" T="$2"; mkstubs "$T" "$3" "$4"
  { printf 'STATE=%s\nLOG=%s\nRES=%s\nAGENT=%s\nuid=10\n' "$T" "$T/log" "$T/roamro.res" "$T/agent"
    if [ "$RACE" = yes ]; then
      printf '%s\n' 'mv(){ for _a in "$@"; do _dst=$_a; done; command mv "$@" || return' '  rm -f "$_dst"; }'
    fi
    printf '%s\n' "$OP"; } > "$T/op.sh"
  PATH="$T/bin:$PATH" "$sh" "$T/op.sh" >/dev/null 2>&1
}

behaviour(){   # behaviour <shell>: every case that runs the arm, under that shell
  local sh="$1" T first last lg
  echo "== [$sh] the arm's clock line, dump and exit status reach the agent; the reply is published by rename =="
  T=$(mktemp -d -p "$W"); runop "$sh" "$T" 0 ok
  first=$(sed -n 1p "$T/agent.stdin" 2>/dev/null)
  [ "$first" = "nowhere-now=1614904500 2021-03-05 00:35:00" ] && ok "[$sh] the nowhere-now line reaches the agent first" \
    || no "[$sh] the agent's first stdin line was '$first'"
  last=$(sed '/^$/d' "$T/agent.stdin" 2>/dev/null | tail -n 1)
  [ "$last" = "nowhere-dump-rc=0" ] && ok "[$sh] nowhere-dump-rc=0 is the last line" || no "[$sh] the last stdin line was '$last'"
  [ "$(cat "$T/dumpsys.args" 2>/dev/null)" = "activity exit-info com.google.android.gms" ] && ok "[$sh] dumpsys gets the fixed arguments" \
    || no "[$sh] dumpsys got '$(cat "$T/dumpsys.args" 2>/dev/null)'"
  [ "$(cat "$T/dumpsys.stdin" 2>/dev/null)" = /dev/null ] && ok "[$sh] dumpsys reads /dev/null" \
    || no "[$sh] dumpsys stdin was '$(cat "$T/dumpsys.stdin" 2>/dev/null)'"
  [ "$(cat "$T/agent.args" 2>/dev/null)" = "2|gmsexits|10" ] && ok "[$sh] the agent gets gmsexits and the uid" \
    || no "[$sh] the agent's argv was '$(cat "$T/agent.args" 2>/dev/null)'"
  [ "$(head -n 1 "$T/roamro.res" 2>/dev/null)" = "OK 2 0" ] && [ "$(wc -l < "$T/roamro.res")" -eq 3 ] \
    && ok "[$sh] the whole reply lands in RES" || no "[$sh] RES holds '$(cat "$T/roamro.res" 2>/dev/null)'"
  [ ! -e "$T/partial" ] && ok "[$sh] RES did not exist while the agent was writing" || no "[$sh] RES existed mid-write"
  [ ! -e "$T/roamro.res.part" ] && ok "[$sh] no .part left behind" || no "[$sh] .part left behind"
  mode600 "$T/roamro.res" && ok "[$sh] RES is 600 (modes checked: $MODES)" || no "[$sh] RES mode is $(stat -c %a "$T/roamro.res" 2>/dev/null)"
  lg=$(cat "$T/log" 2>/dev/null)
  case "$lg" in *"[roamd] gmsexits -> OK 2 0 stub-date"*) ok "[$sh] the log line carries the reply's first line" ;;
    *) no "[$sh] the log was '$lg'" ;; esac
  case "$lg" in *reason=*) no "[$sh] the log carries a record line" ;; *) ok "[$sh] the log carries counts only" ;; esac
  case "$lg" in *"$SENTINEL"*) no "[$sh] dumpsys's stderr reached the log" ;; *) ok "[$sh] dumpsys's stderr stays out of the log" ;; esac
  rm -rf "$T"

  T=$(mktemp -d -p "$W"); runop "$sh" "$T" 3 ok
  last=$(sed '/^$/d' "$T/agent.stdin" 2>/dev/null | tail -n 1)
  [ "$last" = "nowhere-dump-rc=3" ] && ok "[$sh] a failed dumpsys reaches the agent as nowhere-dump-rc=3" || no "[$sh] the last stdin line was '$last'"
  rm -rf "$T"

  T=$(mktemp -d -p "$W"); RACE=yes runop "$sh" "$T" 0 ok
  case "$(cat "$T/log" 2>/dev/null)" in *"[roamd] gmsexits -> OK 2 0"*) ok "[$sh] a poller that removes RES at once does not blank the log line" ;;
    *) no "[$sh] the raced log was '$(cat "$T/log" 2>/dev/null)'" ;; esac
  rm -rf "$T"

  T=$(mktemp -d -p "$W"); runop "$sh" "$T" 0 fail
  [ "$(cat "$T/roamro.res" 2>/dev/null)" = "ERR-READ the agent exited non-zero" ] && ok "[$sh] a failing agent answers ERR-READ" \
    || no "[$sh] a failing agent left RES '$(cat "$T/roamro.res" 2>/dev/null)'"
  rm -rf "$T"

  T=$(mktemp -d -p "$W"); runop "$sh" "$T" 0 silent
  [ "$(cat "$T/roamro.res" 2>/dev/null)" = "ERR-READ the agent printed nothing" ] && ok "[$sh] a silent agent answers ERR-READ" \
    || no "[$sh] a silent agent left RES '$(cat "$T/roamro.res" 2>/dev/null)'"
  rm -rf "$T"
}

# --- the bootexits arm (NWP-20270108-16) --------------------------------------------------------------------
BOOTREPLY="OK apps=2 ended=1 down=1 low_memory=1 crash=0 anr=0 user=0 updated=0 other=0 last_s=60"

runboot(){   # runboot <shell> <dir> <dumpsys exit status> <ok|fail|silent> <yes|no|empty: the woke list> [awkfail]
  local sh="$1" T="$2"; mkstubs "$T" "$3" "$4"
  cat > "$T/agent" <<STUB
#!/usr/bin/env bash
printf '%s|%s|%s\n' "\$#" "\$1" "\$2" > "$T/agent.args"
cat > "$T/agent.stdin"
[ "$4" = fail ] && exit 1
[ "$4" = silent ] && exit 0
[ -e "$T/roamro.res" ] && : > "$T/partial"
echo "$BOOTREPLY"
echo "a second line"
STUB
  : > "$T/.roamsession"; touch -d @1614900000 "$T/.roamsession"
  case "$5" in
    yes)   printf '%s\n' com.b.two com.a.one com.b.two > "$T/.cutoff.10.bootwoke" ;;
    empty) : > "$T/.cutoff.10.bootwoke" ;;
  esac
  # The formatter dies after its first line, as a process that the kernel stops does.
  [ "${6:-}" != awkfail ] || { printf '%s\n' '#!/usr/bin/env bash' 'echo nowhere-pkg=com.b.two' 'exit 137' > "$T/bin/awk"; chmod +x "$T/bin/awk"; }
  { printf 'STATE=%s\nLOG=%s\nRES=%s\nAGENT=%s\nuid=10\n' "$T" "$T/log" "$T/roamro.res" "$T/agent"
    printf '%s\n' "$BOP"; } > "$T/op.sh"
  PATH="$T/bin:$PATH" "$sh" "$T/op.sh" >/dev/null 2>&1
}

bootcases(){   # bootcases <shell>: every case that runs the bootexits arm, under that shell
  local sh="$1" T want got lg
  echo "== [$sh] bootexits: the clock, the session, each woken app once, the dump and its status reach the agent =="
  T=$(mktemp -d -p "$W"); runboot "$sh" "$T" 0 ok yes
  want=$(printf '%s\n' 'nowhere-now=1614904500 2021-03-05 00:35:00' 'nowhere-session=1614900000' \
    nowhere-pkg=com.b.two nowhere-pkg=com.a.one framework-output '' nowhere-dump-rc=0)
  got=$(cat "$T/agent.stdin" 2>/dev/null)
  [ "$got" = "$want" ] && ok "[$sh] bootexits: the agent's stdin is exact" || no "[$sh] bootexits: the agent's stdin was '$got'"
  [ "$(cat "$T/dumpsys.args" 2>/dev/null)" = "activity exit-info" ] && ok "[$sh] bootexits: one dump of every package" \
    || no "[$sh] bootexits: dumpsys got '$(cat "$T/dumpsys.args" 2>/dev/null)'"
  [ "$(cat "$T/dumpsys.stdin" 2>/dev/null)" = /dev/null ] && ok "[$sh] bootexits: dumpsys reads /dev/null" \
    || no "[$sh] bootexits: dumpsys stdin was '$(cat "$T/dumpsys.stdin" 2>/dev/null)'"
  [ "$(cat "$T/agent.args" 2>/dev/null)" = "2|bootexits|10" ] && ok "[$sh] bootexits: the agent gets the verb and the uid" \
    || no "[$sh] bootexits: the agent's argv was '$(cat "$T/agent.args" 2>/dev/null)'"
  [ "$(head -n 1 "$T/roamro.res" 2>/dev/null)" = "$BOOTREPLY" ] && ok "[$sh] bootexits: the reply lands in RES" \
    || no "[$sh] bootexits: RES holds '$(cat "$T/roamro.res" 2>/dev/null)'"
  { [ ! -e "$T/partial" ] && [ ! -e "$T/roamro.res.part" ]; } && ok "[$sh] bootexits: RES comes by rename, no .part left" \
    || no "[$sh] bootexits: RES existed mid-write, or .part was left"
  mode600 "$T/roamro.res" && ok "[$sh] bootexits: RES is 600 (modes checked: $MODES)" \
    || no "[$sh] bootexits: RES mode is $(stat -c %a "$T/roamro.res" 2>/dev/null)"
  lg=$(cat "$T/log" 2>/dev/null)
  [ "$lg" = "[roamd] bootexits -> $BOOTREPLY stub-date" ] && ok "[$sh] bootexits: the log holds the reply's first line only" \
    || no "[$sh] bootexits: the log was '$lg'"
  case "$lg" in *"$SENTINEL"*) no "[$sh] bootexits: dumpsys's stderr reached the log" ;;
    *) ok "[$sh] bootexits: dumpsys's stderr stays out of the log" ;; esac
  rm -rf "$T"

  T=$(mktemp -d -p "$W"); runboot "$sh" "$T" 3 ok yes
  got=$(tail -n 1 "$T/agent.stdin" 2>/dev/null)
  [ "$got" = "nowhere-dump-rc=3" ] && ok "[$sh] bootexits: a failed dumpsys reaches the agent as nowhere-dump-rc=3" \
    || no "[$sh] bootexits: the last stdin line was '$got'"
  rm -rf "$T"

  T=$(mktemp -d -p "$W"); runboot "$sh" "$T" 0 ok no
  { [ "$(cat "$T/roamro.res" 2>/dev/null)" = ERR-NOLIST ] && mode600 "$T/roamro.res" && [ ! -e "$T/dumpsys.args" ] \
    && [ ! -e "$T/agent.args" ] && [ "$(cat "$T/log" 2>/dev/null)" = "[roamd] bootexits -> ERR-NOLIST stub-date" ]; } \
    && ok "[$sh] bootexits: no list answers ERR-NOLIST and dumps nothing" \
    || no "[$sh] bootexits: with no list RES was '$(cat "$T/roamro.res" 2>/dev/null)'"
  rm -rf "$T"

  # With no nowhere-dump-rc line the agent answers ERR-DUMP (TestBootExitsFailedDump, "a cut woke list").
  T=$(mktemp -d -p "$W"); runboot "$sh" "$T" 0 ok yes awkfail
  want=$(printf '%s\n' 'nowhere-now=1614904500 2021-03-05 00:35:00' 'nowhere-session=1614900000' nowhere-pkg=com.b.two)
  got=$(cat "$T/agent.stdin" 2>/dev/null)
  { [ "$got" = "$want" ] && [ ! -e "$T/dumpsys.args" ]; } && ok "[$sh] bootexits: a woke list cut short sends no dump and no exit status" \
    || no "[$sh] bootexits: after a cut woke list the agent's stdin was '$got'"
  rm -rf "$T"

  T=$(mktemp -d -p "$W"); runboot "$sh" "$T" 0 ok empty
  want=$(printf '%s\n' 'nowhere-now=1614904500 2021-03-05 00:35:00' 'nowhere-session=1614900000' framework-output '' nowhere-dump-rc=0)
  got=$(cat "$T/agent.stdin" 2>/dev/null)
  [ "$got" = "$want" ] && ok "[$sh] bootexits: an empty woke list is a good read" \
    || no "[$sh] bootexits: with an empty woke list the agent's stdin was '$got'"
  rm -rf "$T"

  T=$(mktemp -d -p "$W"); runboot "$sh" "$T" 0 fail yes
  [ "$(cat "$T/roamro.res" 2>/dev/null)" = "ERR-READ the agent exited non-zero" ] && ok "[$sh] bootexits: a failing agent answers ERR-READ" \
    || no "[$sh] bootexits: a failing agent left RES '$(cat "$T/roamro.res" 2>/dev/null)'"
  rm -rf "$T"

  T=$(mktemp -d -p "$W"); runboot "$sh" "$T" 0 silent yes
  [ "$(cat "$T/roamro.res" 2>/dev/null)" = "ERR-READ the agent printed nothing" ] && ok "[$sh] bootexits: a silent agent answers ERR-READ" \
    || no "[$sh] bootexits: a silent agent left RES '$(cat "$T/roamro.res" 2>/dev/null)'"
  rm -rf "$T"
}

# --- the woke list of the bootwake arm ----------------------------------------------------------------------
runwoke(){   # runwoke <shell> <dir>: one pass of the BOOTWOKE block, with <dir>/pass as the apps it woke
  { printf 'umask 077\nSTATE=%s\nuid=10\n_bf=%s\n' "$2" "$2/pass"; printf '%s\n' "$WOKE"; echo 'echo went-on'; } > "$2/woke.sh"
  "$1" "$2/woke.sh" 2>&1
}

wokecases(){   # wokecases <shell>
  local sh="$1" T L out
  echo "== [$sh] the boot wake keeps the list of the apps it woke =="
  T=$(mktemp -d -p "$W"); L="$T/.cutoff.10.bootwoke"
  printf 'com.a.one\ncom.b.two\n' > "$T/pass"; out=$(runwoke "$sh" "$T")
  printf 'com.c.three\n' > "$T/pass"; out="$out $(runwoke "$sh" "$T")"
  { [ "$(cat "$L" 2>/dev/null)" = "$(printf 'com.a.one\ncom.b.two\ncom.c.three')" ] && [ "$out" = "went-on went-on" ]; } \
    && ok "[$sh] woke list: two passes add up" || no "[$sh] woke list: two passes left '$(cat "$L" 2>/dev/null)', output '$out'"
  mode600 "$L" && ok "[$sh] woke list: 600 (modes checked: $MODES)" || no "[$sh] woke list: mode $(stat -c %a "$L" 2>/dev/null)"
  rm -rf "$T"
  T=$(mktemp -d -p "$W"); L="$T/.cutoff.10.bootwoke"; : > "$T/pass"; out=$(runwoke "$sh" "$T")
  { [ -f "$L" ] && [ ! -s "$L" ] && [ "$out" = went-on ]; } && ok "[$sh] woke list: an empty pass makes an empty file" \
    || no "[$sh] woke list: an empty pass left '$(ls -A "$T")', output '$out'"
  rm -rf "$T"
  # The pass's own file is gone, so the append fails after an earlier pass wrote the list.
  T=$(mktemp -d -p "$W"); L="$T/.cutoff.10.bootwoke"; echo com.a.one > "$L"; out=$(runwoke "$sh" "$T")
  { [ ! -e "$L" ] && [ "$out" = went-on ]; } && ok "[$sh] woke list: a failed append leaves no list and prints nothing" \
    || no "[$sh] woke list: a failed append left '$(cat "$L" 2>/dev/null)', output '$out'"
  rm -rf "$T"
}

wokestatic(){   # where the block and the sign-in's removal stand; text, so read once and not per shell
  local fill begin end last
  echo "== [static] the woke list's place in roamd =="
  fill=$(printf '%s\n' "$WAKE" | grep -nF '} > "$_bf"' | tail -n 1 | cut -d: -f1)
  begin=$(printf '%s\n' "$WAKE" | grep -nF '# BOOTWOKE-BEGIN' | cut -d: -f1)
  end=$(printf '%s\n' "$WAKE" | grep -nF '# BOOTWOKE-END' | cut -d: -f1)
  last=$(printf '%s\n' "$WAKE" | grep -n '^ *rm -f "$_bf" ' | tail -n 1 | cut -d: -f1)
  { [ "${fill:-0}" -gt 0 ] && [ "${begin:-0}" -gt "$fill" ] && [ "${end:-0}" -gt "$begin" ] && [ "${last:-0}" -gt "$end" ]; } \
    && ok "[static] the append stands after the pass's list is made and before the scratch is removed" \
    || no "[static] the append is misplaced: list at ${fill:-none}, block ${begin:-none}-${end:-none}, final rm at ${last:-none}"
  # Not on the line right after .shortcutsapplied's: test-shortcut-homerows.sh D9 wants .homesnap's within three lines of it.
  if sed -n '/^  in)$/,/^    ;;$/p' "$SUT" | sed -n '/^    rm -f "\$STATE\/\.shortcutsapplied\.\$uid" 2>\/dev\/null/,$p' \
    | grep -c '^    rm -f "$STATE/.cutoff.$uid.bootwoke" 2>/dev/null ' > "$W/in.count"; then
    ok "[static] the sign-in removes a recycled uid's woke list"
  else no "[static] the sign-in does not remove a recycled uid's woke list"; fi
}

armcases(){
  local sh
  echo "shells:$SHELLS"
  wokestatic
  for sh in $SHELLS; do behaviour "$sh"; bootcases "$sh"; wokecases "$sh"; done
  echo "arm: passed $PASS, failed $FAIL"
  [ "$FAIL" -eq 0 ]
}

if [ "$ARM_ONLY" = yes ]; then armcases; exit $?; fi

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
armcases || exit 1
[ "$MUTATE" = yes ] || exit 0

# --- mutants ------------------------------------------------------------------------------------------------
P="$W/pkg"; mkdir -p "$P" || exit 2
cp ./*.go go.mod go.sum "$P"/ && cp -r blindrsa third_party "$P"/ || exit 2
fails=0
apply(){   # apply <file> <python-regex> <replacement>: exactly one match, or a non-zero exit
  python3 - "$1" "$2" "$3" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or len(re.findall(pat,s,flags=re.S))!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
}
# mut <label> <the test that must convict it> <file> <python-regex> <replacement>
mut(){
  local label="$1" want="$2" f="$3" res rc
  cp "$P/$f" "$W/orig.go"
  if apply "$P/$f" "$4" "$5"; then
    res=$(cd "$P" && "${RUN[@]}" 2>&1); rc=$?
    if ! score_mutant "$label" "$rc" "$res"; then fails=$((fails+1))
    elif [[ "$res" != *"--- FAIL: $want"* ]]; then echo "  WRONG     $label -- $want did not fail"; fails=$((fails+1)); fi
  else
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1))
  fi
  cp "$W/orig.go" "$P/$f"
}
G=report_gms_exits.go
mut "M1 user filter removed" TestGmsExitsOtherUserAndProcessDropped $G 'if b\.user != uid \{' 'if false && b.user != uid {'
mut "M2 process filter removed" TestGmsExitsOtherUserAndProcessDropped $G 'if !ok \{\n\t\t\tdropped\+\+' 'if !ok && label == "x" {\n\t\t\tdropped++'
mut "M3 session-age filter removed" TestGmsExitsOlderThanSessionDropped $G 'if perr != nil \|\| age >= sessionAge \{' 'if perr != nil || (age >= sessionAge && false) {'
mut "M4 age from time.Now()" TestGmsExitsLocalClock $G 'age := int64\(now\.Sub\(ts\) / time\.Second\)' 'age := int64(time.Now().Add(0*now.Sub(ts)).Sub(ts) / time.Second)'
mut "M5 WORD validation removed" TestGmsExitsBadWordIsUnparsed $G 'if !gmsExitWordRe\.MatchString\(w\) \{' 'if false && !gmsExitWordRe.MatchString(w) {'
mut "M6 deviceScope guard removed" TestGmsExitsDeviceScope $G 'if deviceScope \|\| status == nil \{' 'if status == nil {'
mut "M7 rc check removed" TestGmsExitsFailedDump $G 'if rc\[1\] != "0" \{' 'if false && rc[1] != "0" {'
mut "M8 laneFor drops gmsexits" TestGmsExitsLaneAndCap main.go '(case "storagebreakdown"[^\n]*?), "gmsexits"' '\1'
mut "M10 framework header check removed" TestGmsExitsFailedDump $G 'if !sawHeader \{' 'if false && !sawHeader {'
mut "M11 word normalization removed" TestGmsExitsRealFrameworkWords $G 'w := strings\.Trim\(gmsExitSepRe\.ReplaceAllString\(s, "_"\), "_"\)' 'w := s'
mut "M12 failed-parse check removed" TestGmsExitsFormatDriftIsNotCollected $G 'if blocks > 0 && parsed == 0 \{' 'if blocks < 0 && parsed == 0 {'
mut "M13 header pattern narrowed" TestGmsExitsChangedHeaderOpensABlock $G 'regexp\.MustCompile\(`\^\\s\*ApplicationExitInfo\\b`\)' 'regexp.MustCompile(`^\\s*ApplicationExitInfo #\\d+:\\s*$`)'
mut "M14 failed-parse check over-eager" TestGmsExitsHonestReplies $G 'if blocks > 0 && parsed == 0 \{' 'if blocks > 0 && (parsed == 0 || len(kept) == 0) {'
mut "M15 handleReportIssue no longer merges the records" TestGmsExitsReportHandlerIsWired report_issue.go 'mergeGmsExits\(rep\.Status, func\(\) string \{ return fetchGmsExits\(dest, name, uid\) \}, dest, deviceScope\)\n' ''
mut "M16 caller-sent keys kept" TestGmsExitsCallerKeysDeletedAtSessionScope $G 'if strings\.HasPrefix\(k, prefix\) \{' 'if false && strings.HasPrefix(k, prefix) {'

# NWP-20270108-16: boot_app_exits.
B=report_boot_exits.go
mut "B1 user filter removed" TestBootExitsOtherUserDropped $B 'if b\.user != uid \{' 'if false && b.user != uid {'
mut "B2 session-age filter removed" TestBootExitsOlderThanSessionDropped $B 'if age < 0 \|\| age >= sessionAge \{' 'if age < 0 {'
mut "B3 list filter removed" TestBootExitsUnlistedPackageDropped $B 'if !listed\[b\.pkg\] \{' 'if false && !listed[b.pkg] {'
mut "B4 process name matched instead of the package line" TestBootExitsPackageLineNotProcessName $B 'cur\.reason = normalizeGmsWord\(m\[2\]\)' 'cur.pkg, cur.reason = m[1], normalizeGmsWord(m[2])'
mut "B5 rc check removed" TestBootExitsFailedDump $B 'if rc\[1\] != "0" \{' 'if false && rc[1] != "0" {'
mut "B6 framework header check removed" TestBootExitsFailedDump $B 'if !sawHeader \{' 'if false && !sawHeader {'
mut "B7 DUMP TIMEOUT check removed" TestBootExitsFailedDump $B 'if strings\.Contains\(ln, "DUMP TIMEOUT"\) \{' 'if false && strings.Contains(ln, "DUMP TIMEOUT") {'
mut "B8 an app counted once per record" TestBootExitsTwoRecordsOneApp $B 'len\(listed\), len\(ended\),' 'len(listed), counts["low_memory"]+counts["crash"]+counts["updated"],'
mut "B9 down=0 when nothing is visible" TestBootExitsDownUnknown $B 'if !sawApp \{\n\t\treturn "\?"' 'if !sawApp {\n\t\treturn "0"'
mut "B10 a package name in the reply" TestBootExitsReplyNamesNoPackage $B 'return fmt\.Sprintf\("OK apps=%d(.*?)last_s=%s\\n",(.*?)lastS\)' 'return fmt.Sprintf("OK apps=%d\1last_s=%s %s\\n",\2lastS, pkg)'
mut "B11 gate scope guard removed" TestBootExitsGateScope $B 'if deviceScope \|\| status == nil \{' 'if status == nil {'
mut "B12 laneFor drops bootexits" TestBootExitsLaneAndCap main.go 'case "bootexits":\n(\t\t//[^\n]*\n)+\t\treturn laneRO' 'case "bootexits":\n\t\treturn laneRW'
mut "B13 a failed parse reads as zero" TestBootExitsFailedDump $B 'if blocks > 0 && parsed == 0 \{' 'if blocks < 0 && parsed == 0 {'
mut "B14 a caller-sent value kept" TestBootExitsGateScope $B '\tdelete\(status, "boot_app_exits"\)\n' ''
mut "B15 handleReportIssue no longer merges the counts" TestBootExitsReportHandlerIsWired report_issue.go 'mergeBootExits\(rep\.Status, func\(\) string \{ return fetchBootExits\(dest, name, uid\) \}, deviceScope\)\n' ''

# M9 runs the arm against a copy of roamd, once per shell, and each shell must convict it on its own line.
M="$W/roamd.sh"
if cp "$SUT" "$M" && apply "$M" 'dumpsys activity exit-info com\.google\.android\.gms </dev/null 2>/dev/null' 'dumpsys activity exit-info com.google.android.gms </dev/null 2>>"$LOG"'; then
  for sh in $SHELLS; do
    res=$(bash "$SELF" --arm "$M" "$sh" 2>&1); rc=$?
    if [ "$rc" -ne 0 ] && [[ "$res" == *"FAIL  [$sh] dumpsys's stderr reached the log"* ]]; then echo "  convicted M9 the arm's dumpsys stderr sent to \$LOG [$sh]"
    else echo "  SURVIVED  M9 the arm's dumpsys stderr sent to \$LOG [$sh] (rc $rc)"; fails=$((fails+1)); fi
  done
else
  echo "  INERT     M9 the mutation did not apply"; fails=$((fails+1))
fi
# B16 and B17 likewise, on roamd's bootexits arm and its BOOTWOKE block.
if cp "$SUT" "$M" && apply "$M" 'dumpsys activity exit-info </dev/null 2>/dev/null' 'dumpsys activity exit-info </dev/null 2>>"$LOG"'; then
  for sh in $SHELLS; do
    res=$(bash "$SELF" --arm "$M" "$sh" 2>&1); rc=$?
    if [ "$rc" -ne 0 ] && [[ "$res" == *"FAIL  [$sh] bootexits: dumpsys's stderr reached the log"* ]]; then echo "  convicted B16 the bootexits dump's stderr sent to \$LOG [$sh]"
    else echo "  SURVIVED  B16 the bootexits dump's stderr sent to \$LOG [$sh] (rc $rc)"; fails=$((fails+1)); fi
  done
else
  echo "  INERT     B16 the mutation did not apply"; fails=$((fails+1))
fi
# B18: the woke list's read status ignored, as in the first version of the arm.
if cp "$SUT" "$M" && apply "$M" '(\{ print "nowhere-pkg=" \$0 \}\x27 "\$STATE/\.cutoff\.\$uid\.bootwoke" 2>/dev/null) \|\| exit 1' '\1'; then
  for sh in $SHELLS; do
    res=$(bash "$SELF" --arm "$M" "$sh" 2>&1); rc=$?
    if [ "$rc" -ne 0 ] && [[ "$res" == *"FAIL  [$sh] bootexits: after a cut woke list the agent's stdin was"* ]]; then echo "  convicted B18 the woke list's read status ignored [$sh]"
    else echo "  SURVIVED  B18 the woke list's read status ignored [$sh] (rc $rc)"; fails=$((fails+1)); fi
  done
else
  echo "  INERT     B18 the mutation did not apply"; fails=$((fails+1))
fi
# The place of the append is text, so one shell is enough.
if cp "$SUT" "$M" && apply "$M" '( *# BOOTWOKE-BEGIN.*?# BOOTWOKE-END\n)( *rm -f "\$_bf" [^\n]*\n)' '\2\1'; then
  res=$(bash "$SELF" --arm "$M" "${SHELLS##* }" 2>&1); rc=$?
  if [ "$rc" -ne 0 ] && [[ "$res" == *"FAIL  [static] the append is misplaced"* ]]; then echo "  convicted B17 the append after the scratch is removed"
  else echo "  SURVIVED  B17 the append after the scratch is removed (rc $rc)"; fails=$((fails+1)); fi
else
  echo "  INERT     B17 the mutation did not apply"; fails=$((fails+1))
fi
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
