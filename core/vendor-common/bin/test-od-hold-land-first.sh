#!/usr/bin/env bash
# test-od-hold-land-first.sh [<nowhere_roamd.sh>] [--mutate] -- odrestore's hand-back of an EXTERNAL hold waits until
# mediad's lander has put the app's pending Android/data and Android/obb files in the hold (NWP-20261218-02).
#
# WHY THIS IS COMMITTED. With the widened after-gate split (NOWHERE_MEDIA_AFTER_GATE_ALL) an app's Android/data and
# Android/obb files restore after the gate, and the lander puts a parked app's files in its hold (NWP-20261217-02). The
# 2026-11-23 decision (option (a)) and Chester's 2026-11-25 answer (option 2, "open anyway") say the hand-back waits
# for them with NO time bound, and the user may open the app early. A hand-back before they land gives the app an
# Android/data without its files. od_hold_land_first is that wait; its files are $STATE/media.holdfirst (roamd ->
# lander), media.holdpending (lander -> roamd), media.holdwait (roamd -> the agent verb) and media.holdopen (package
# lines, the agent verb -> roamd); a queued sign-out is the login daemon's $STATE/od-cancel.
#
# So this suite EXECUTES the real extracted odrestore arm, od_hold_land_first and cutoff_prog, under every shell found
# (the device's is mksh), against a temp /data tree. `sleep` is a stub: each call is one 0.5 s poll of FAKE time,
# `date +%s` reads that fake clock, and a per-case lander stub writes media.holdpending at chosen ticks. Every other
# roamd helper is a stub.
#   A  pending 3 -> 0: the helper returns 0, the hand-back runs after the 0, the landed line is logged
#   B  pending never reaches 0 in 30 s of fake time: still waiting, no hand-back; progress at least every 2 s and each
#      line differs from the last; media.holdwait holds the right counts, refreshed when they change
#   C  a queued sign-out (od-cancel) ends the wait within 1 s: return 2, nothing handed back (CE included), the reply
#      is ERR-NOTREADY, the stopped count line is logged
#   E  the instance is killed in the wait (ctl.stop; init SIGKILLs it): it ends within 1 s, no hand-back, no
#      outcome line   E-restart  the next call removes what a killed one left
#   F  a media.holdopen line for PKG (open anyway) ends the wait within 1 s; the hand-back runs; open-anyway is
#      logged; only PKG's line is removed
#   G  no media.holdpending line (an image without the lander): no wait beyond 2 s, no outcome line
#   H  no after-gate marker, or no Android/data or obb hold: no request is written, no poll
#   I  the request keeps other packages' lines and holds PKG once
#   J  PKG leaves media.holdfirst and media.holdwait is gone after every outcome
#   K  no package name in an `od hold-land` line
#   L  the obb hold and the served-copy path wait too
#   M  the lander's file goes away while PKG has files pending: lander-gone with the last count
# The wait for the lander's FIRST answer (NWP-20270108-17): it reads the request only between two files.
#   N1 media.progress says RESTORING and the first line comes at 3 s: the wait follows the counts; media.holdwait only
#      after that line   N2  the same with the first line at 40 s
#   O  RESTORING and never an answer: handed back at 60 s, one count-free line without a package name, and the progress
#      line rewritten at least every 2 s to that end
#   P  any other media.progress line, or an empty file, is not RESTORING: no wait beyond 2 s, as case G
#   Q  od-cancel in that longer wait: ended within 1 s, nothing handed back
#   R  the RESTORING line goes away: ended within 1 s, the hand-back runs, no line logged
#   S  a media.holdopen line for PKG in that longer wait: as case F
#
#   bash test-od-hold-land-first.sh              # the cases, under every shell found
#   bash test-od-hold-land-first.sh --mutate     # ... plus mutants of roamd that must each CONVICT under each shell
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
HERE=$(cd "$(dirname "$0")" && pwd)
SUT="${SUT:-$HERE/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
# Every case root, driver and mutant copy is made inside W, so a run that passes, fails or convicts leaves nothing.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
. "$HERE/../../agent/suite-report.sh"

SHELLS=(); seen=" "
for s in bash sh dash mksh; do
  p=$(command -v "$s" 2>/dev/null) || continue
  r=$(readlink -f "$p")
  case "$seen" in *" $r "*) continue ;; esac
  seen="$seen$r "; SHELLS+=("$s")
done
[ "${#SHELLS[@]}" -gt 0 ] || { echo "no shell found" >&2; exit 2; }
echo "shells: ${SHELLS[*]}"

UID_=15
PKG=com.example.game
OTHER=org.example.other

anchor_of() { awk -v a="$2" 'index($0, a) == 1 {f=1} f{print} f&&/^\}$/{exit}' "$1"; }
arm_of() { awk -v a="  $2)" '$0 == a {f=1} f{print} f&&/^    ;;$/{exit}' "$1"; }
reroot() { printf '%s\n' "$1" | sed -E 's#([" |])/data/#\1$ROOT/data/#g'; }

suite() {  # suite <roamd.sh> [quiet] -> 0 all ok, 1 a case failed, 2 the harness could not run
  local f="$1" quiet="${2:-}" p=0 x=0 ODH PKGOK CP HL HLD HLR ARM ARMR sh HARN="" R L D X XO XC T0 HOOK STOPAT REAL dp wp n gone id at line
  say() { [ -n "$quiet" ] || printf '%s\n' "$1"; }
  chk() {
    local l="$1"; shift
    if "$@"; then p=$((p+1)); say "  ok    $l"; else x=$((x+1)); say "--- FAIL  $l"; fi
  }
  eqv() { [ "$1" = "$2" ]; }
  has() { grep -qxF -- "$2" "$1" 2>/dev/null; }          # has <file> <whole line>
  hasnt() { ! grep -qF -- "$2" "$1" 2>/dev/null; }       # hasnt <file> <substring>
  absent() { [ ! -e "$1" ]; }
  present() { [ -e "$1" ]; }
  le() { [ "$1" -le "$2" ]; }
  ge() { [ "$1" -ge "$2" ]; }

  ODH=$(grep -m1 -E '^ODHOLD=' "$f")
  PKGOK=$(anchor_of "$f" 'pkgname_ok() {')
  CP=$(anchor_of "$f" 'cutoff_prog() {')
  HL=$(anchor_of "$f" 'od_hold_land_first() {')
  HLD=$(anchor_of "$f" 'od_hold_line_drop() {')
  ARM=$(arm_of "$f" odrestore)
  [ -n "$ODH" ] || { echo "EXTRACTION FAILED: ODHOLD= not found in $f" >&2; return 2; }
  case "$PKGOK" in *'return 1'*'return 0'*) ;; *) echo "EXTRACTION FAILED: pkgname_ok in $f" >&2; return 2 ;; esac
  case "$CP" in *'CUTOFF_TICK'*) ;; *) echo "EXTRACTION FAILED: cutoff_prog in $f" >&2; return 2 ;; esac
  case "$ARM" in *'echo "ERR-PKG" > "$RES"'*'for vol in '*) ;; *) echo "EXTRACTION FAILED: the odrestore arm in $f" >&2; return 2 ;; esac
  # od_hold_land_first is absent before NWP-20261218-02: define nothing, so the cases RUN against that code and fail.
  HLR=$(reroot "$HLD
$HL")
  ARMR=$(reroot "$ARM")

  mkroot() {
    R=$(mktemp -d -p "$W") || exit 2
    mkdir -p "$R/sim" "$R/state/restore-receipts" "$R/data/system" \
             "$R/data/media/$UID_/Android/data" "$R/data/media/$UID_/Android/obb" "$R/data/user/$UID_" "$R/data/user_de/$UID_"
    echo "$PKG 10234 0 /data/user/0/$PKG default:targetSdkVersion=34 none 0 1 1234" > "$R/data/system/packages.list"
    echo "headref all" > "$R/state/restore-receipts/aftergate.0123abcd"
    D="$R/data/media/$UID_/Android/data/$PKG"
    X="$R/data/media/$UID_/Android/data/com.nowhere.chooser/.nowhere-odhold/$PKG"
    XO="$R/data/media/$UID_/Android/obb/com.nowhere.chooser/.nowhere-odhold/$PKG"
    XC="$R/data/user/$UID_/com.nowhere.chooser/.nowhere-odhold/$PKG"
    HOOK=':'; STOPAT=120; REAL=
  }
  plant() { mkdir -p "$(dirname "$1")"; printf '%s' "$2" > "$1"; }
  driver() {
    local d="$R/driver.sh"
    {
      printf "ROOT='%s'\nLOG='%s'\nRES='%s'\nuid=%s\nop=odrestore\nsrcunit=%s\nskind=\nSTATE='%s'\n" \
             "$R" "$R/roam.log" "$R/res" "$UID_" "$PKG" "$R/state"
      printf "USERDIR='%s'\nNOWHERE_PROGRESS='%s'\nSTOPAT=%s\nREAL='%s'\nDSTF='%s'\n" \
             "$R/data/user/$UID_" "$R/state/progress" "$STOPAT" "$REAL" "$R/data/media/$UID_/Android/*/$PKG/files/a.bin"
      printf 'hook() {\n%s\n}\n' "$HOOK"
      cat <<'EOF'
case "${KSH_VERSION:-}" in *MIRBSD*) ;; *) print() { while [ $# -gt 0 ]; do case "$1" in -r) shift ;; --) shift; break ;; *) break ;; esac; done; printf '%s\n' "$*"; } ;; esac
TICK=0
date() { case "${1:-}" in +%s) echo $((1000000 + TICK / 2)) ;; *) echo DATE ;; esac; }
# sleep: one 0.5 s poll of fake time. It records the progress line, media.holdwait, whether the hand-back has put a
# file in $dst, and the pid of the shell that runs the wait; then it runs the case's lander stub. STOPAT ends the run
# as a kill does (no cleanup), the bound for a case that must still be waiting.
sleep() {
  echo "$TICK $(cat "$NOWHERE_PROGRESS" 2>/dev/null)" >> "$ROOT/sim/prog"
  echo "$TICK $(cat "$STATE/media.holdwait" 2>/dev/null)" >> "$ROOT/sim/wait"
  for _f in $DSTF; do [ -e "$_f" ] && echo "$TICK" >> "$ROOT/sim/dstseen"; done
  command sh -c 'echo $PPID' > "$ROOT/sim/waiterpid"
  TICK=$((TICK + 1)); echo "$TICK" > "$ROOT/sim/ticks"
  hook "$TICK"
  [ "$TICK" -lt "$STOPAT" ] || { echo "$TICK" > "$ROOT/sim/stopped"; exit 0; }
  [ -z "$REAL" ] || command sleep 0.1
  return 0
}
pend() { echo "$1" > "$STATE/.hp.tmp" && mv -f "$STATE/.hp.tmp" "$STATE/media.holdpending"; }
restorecon() { :; }
od_fetch_data() { return 0; }; od_listed() { return 1; }; od_block_app() { return 0; }; od_unblock_app() { :; }; od_pending_clear() { :; }; od_block_installed() { :; }; od_shipped_prep() { return 0; }; od_park_var() { :; }; od_unf_path() { echo "$STATE/odfetch.$1/unfetched.$2"; }
am() { return 0; }
pidof() { :; }
pkg_live_pids() { :; }
od_gap_note() { echo 'live=no keys=none'; }   # NWP-20261230-11
reown_restored() { :; }
od_relabel() { :; }
od_label_watched() { return 0; }
od_watched() { shift; "$@" 2>&1; }
od_served_copy() { echo "$TICK" >> "$ROOT/sim/served"; echo "served=0"; return 2; }
grant_perms_for() { :; }
keystore_register() { :; }
ks_restage() { :; }   # NWP-20261215-05
reown_ext_appdata() { :; }
od_extdata_watched() { :; }
wait_acct_authenticator() { :; }
acct_reload() { :; }
sync_apply() { :; }
vpn_preconsent_off() { :; }
a11y_apply() { :; }
autofill_apply() { :; }
compstate_apply() { :; }   # NWP-20261230-06
shortcut_late() { :; }
EOF
      printf '%s\n%s\n%s\n%s\n' "$ODH" "$PKGOK" "$CP" "$HLR"
      printf 'case "$op" in\n%s\nesac\n' "$ARMR"
    } > "$d"
  }
  run() {  # run <sh>: the driver to its end, bounded by a real timeout as a second guard
    local e
    driver
    timeout -k 2 60 "$1" "$R/driver.sh" >/dev/null 2>"$R/sim/stderr"
    e=$(grep -m1 -E 'command not found|unbound variable|syntax error|bad substitution|not found|parameter not set' "$R/sim/stderr" 2>/dev/null)
    [ -z "$e" ] || HARN="$HARN [$1: $e]"
  }
  val() { [ -f "$1" ] && cat "$1" || echo -; }
  ticks() { val "$R/sim/ticks" | sed 's/^-$/0/'; }
  first() { [ -f "$1" ] && head -n1 "$1" || echo 999; }
  hl() { grep -F 'od hold-land:' "$R/roam.log" 2>/dev/null; }
  # progress_ok <end tick>: the progress line is rewritten at least every 4 polls (2 s), from the first poll to the last
  # rewrite and from that to <end tick>, where the wait ended; every rewrite differs from the line before it.
  progress_ok() {
    awk -v end="$1" '{ t = $1; $1 = ""; if (NR == 1 || $0 != last) { if (NR > 1 && t - lt > 4) bad = 1; lt = t; last = $0; n++ } }
         END { exit (bad || n < 2 || end - lt > 4) }' "$R/sim/prog"
  }
  # nowait_before <tick>: no poll recorded before <tick> saw a media.holdwait
  nowait_before() { awk -v t="$1" '$1 < t && NF > 1 { bad = 1 } END { exit (bad || NR == 0) }' "$R/sim/wait"; }
  hfirst() { val "$R/state/media.holdfirst" | tr '\n' ' '; }

  for sh in "${SHELLS[@]}"; do
    L="[$sh]"
    say "== $sh A: pending 3 -> 0, then the hand-back =="
    mkroot; plant "$X/files/a.bin" DATA
    HOOK='case "$1" in 1) pend "com.example.game 3 3000" ;; 6) pend "com.example.game 0 0" ;; esac'
    run "$sh"
    chk "$L A the hand-back put the file in \$dst" eqv "$(val "$D/files/a.bin")" DATA
    chk "$L A the wait lasted until the 0 (tick 6)" eqv "$(ticks)" 6
    chk "$L A no file in \$dst before the 0" absent "$R/sim/dstseen"
    chk "$L A the landed line" has "$R/roam.log" "[roamd] od hold-land: landed after 3s, 0 rel(s) pending DATE"
    chk "$L A the reply is OK" eqv "$(val "$R/res")" "OK $PKG"
    chk "$L J (A) PKG left media.holdfirst" absent "$R/state/media.holdfirst"
    chk "$L J (A) media.holdwait is gone" absent "$R/state/media.holdwait"
    chk "$L K (A) no package name in the hold-land line" eqv "$(hl | grep -c example)" 0

    say "== $sh B: pending never reaches 0 in 30 s of fake time =="
    mkroot; plant "$X/files/a.bin" DATA
    HOOK='case "$1" in 1) pend "com.example.game 3 3000" ;; 20) pend "com.example.game 2 2000" ;; esac'
    STOPAT=61
    run "$sh"
    chk "$L B still waiting at 30 s (the run reached the stop)" eqv "$(val "$R/sim/stopped")" 61
    chk "$L B no hand-back in 30 s" absent "$D/files/a.bin"
    chk "$L B no outcome line" eqv "$(hl | grep -c .)" 0
    chk "$L B progress at least every 2 s, each line differs" progress_ok 61
    T0=1000000
    chk "$L B media.holdwait had the first counts" has "$R/sim/wait" "10 $PKG 3 3000 $T0"
    chk "$L B media.holdwait refreshed to the new counts" has "$R/sim/wait" "60 $PKG 2 2000 $T0"
    chk "$L B media.holdwait is there at 30 s" eqv "$(val "$R/state/media.holdwait")" "$PKG 2 2000 $T0"
    chk "$L B the request names PKG" eqv "$(hfirst)" "$PKG "

    say "== $sh C: a queued sign-out (od-cancel) during the wait =="
    mkroot; plant "$X/files/a.bin" DATA; plant "$XC/f" CE
    printf '%s\n' "$OTHER" > "$R/state/media.holdfirst"
    HOOK='case "$1" in 1) pend "com.example.game 3 3000" ;; 8) echo 1 > "$STATE/od-cancel" ;; esac'
    run "$sh"
    chk "$L C the wait ended within 1 s of od-cancel" le "$(ticks)" 10
    chk "$L C the wait lasted until od-cancel" ge "$(ticks)" 8
    chk "$L C no hand-back after the stop" absent "$D/files/a.bin"
    chk "$L C the CE hold is not handed back either" eqv "$(val "$XC/f")" CE
    chk "$L C the reply is ERR-NOTREADY" eqv "$(val "$R/res")" ERR-NOTREADY
    chk "$L C the stopped line" has "$R/roam.log" "[roamd] od hold-land: stopped after 4s, 3 rel(s) pending DATE"
    chk "$L C the odrestore stop line" eqv "$(grep -c 'odrestore stopped for a sign-out before the hand-back' "$R/roam.log")" 1
    chk "$L J (C) PKG left media.holdfirst, the other line kept" eqv "$(hfirst)" "$OTHER "
    chk "$L J (C) media.holdwait is gone" absent "$R/state/media.holdwait"
    chk "$L K (C) no package name in a line this slice adds" eqv "$(grep -E 'od hold-land:|stopped for a sign-out' "$R/roam.log" | grep -c example)" 0

    say "== $sh E: the instance is killed in the wait =="
    mkroot; plant "$X/files/a.bin" DATA
    HOOK='pend "com.example.game 3 3000"'
    STOPAT=600; REAL=1
    driver
    timeout -k 2 60 "$sh" "$R/driver.sh" >/dev/null 2>"$R/sim/stderr" &
    dp=$!; wp=; n=0; gone=
    while [ "$n" -lt 100 ]; do
      grep -qF "$PKG" "$R/sim/wait" 2>/dev/null && break
      command sleep 0.05; n=$((n + 1))
    done
    wp=$(val "$R/sim/waiterpid")
    case "$wp" in ''|*[!0-9]*) wp= ;; esac
    [ -n "$wp" ] && kill -9 "$wp" 2>/dev/null
    n=0
    while [ -n "$wp" ] && [ "$n" -lt 10 ]; do
      kill -0 "$wp" 2>/dev/null || { gone=1; break; }
      command sleep 0.1; n=$((n + 1))
    done
    # the waiter is gone; give a survivor (a detached hand-back) time to show itself, then end the run
    command sleep 1
    kill -9 "$dp" 2>/dev/null; wait "$dp" 2>/dev/null
    chk "$L E the waiter was found" eqv "${wp:+y}" y
    chk "$L E the wait ended within 1 s of the kill" eqv "$gone" 1
    chk "$L E no hand-back after the kill" absent "$D/files/a.bin"
    chk "$L E no outcome line" eqv "$(hl | grep -c .)" 0
    # roamd alone cannot remove it after a SIGKILL: the login daemon clears it once init reports the stop
    # (core/agent/hold_land_stop.go, TestHoldLandStopClearsTheWaitRecord), and the next call below is the second net.
    chk "$L E the killed waiter left its media.holdwait (the daemon or the restart below removes it)" present "$R/state/media.holdwait"
    say "== $sh E-restart: the next call removes what the killed one left =="
    rm -f "$R/state/restore-receipts/aftergate.0123abcd"
    printf '%s\n%s\n' "$OTHER" "$PKG" > "$R/state/media.holdfirst"
    printf '%s\n%s\n' "$PKG" "$OTHER" > "$R/state/media.holdopen"
    rm -f "$R/sim/ticks"; HOOK=':'; STOPAT=120; REAL=
    run "$sh"
    chk "$L E-restart the stale media.holdwait is gone" absent "$R/state/media.holdwait"
    chk "$L E-restart PKG's stale request line is gone, the other kept" eqv "$(hfirst)" "$OTHER "
    chk "$L E-restart PKG's stale open line is gone, the other kept" eqv "$(val "$R/state/media.holdopen" | tr '\n' ' ')" "$OTHER "
    chk "$L E-restart no poll without the marker" eqv "$(ticks)" 0
    chk "$L E-restart the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA

    say "== $sh F: open anyway =="
    mkroot; plant "$X/files/a.bin" DATA
    # MGd's HOLD-OPEN-NOW: package lines, temp + rename (core/agent/hold_open_verb.go, holdOpenAdd + writeHoldOpen)
    HOOK='case "$1" in 1) pend "com.example.game 3 3000" ;; 3) printf "org.example.other\n" > "$STATE/.ho.tmp" && mv -f "$STATE/.ho.tmp" "$STATE/media.holdopen" ;; 8) printf "org.example.other\ncom.example.game\n" > "$STATE/.ho.tmp" && mv -f "$STATE/.ho.tmp" "$STATE/media.holdopen" ;; esac'
    run "$sh"
    chk "$L F the wait ended within 1 s of the open line" le "$(ticks)" 10
    chk "$L F the wait lasted until the open line" ge "$(ticks)" 8
    chk "$L F the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA
    chk "$L F the open-anyway line" has "$R/roam.log" "[roamd] od hold-land: open-anyway after 4s, 3 rel(s) pending DATE"
    chk "$L F PKG's line is removed, the other package's line kept" eqv "$(val "$R/state/media.holdopen" | tr '\n' ' ')" "$OTHER "
    chk "$L J (F) PKG left media.holdfirst" absent "$R/state/media.holdfirst"
    chk "$L J (F) media.holdwait is gone" absent "$R/state/media.holdwait"
    chk "$L K (F) no package name in the hold-land line" eqv "$(hl | grep -c example)" 0

    say "== $sh G: no media.holdpending line (an image without the lander) =="
    mkroot; plant "$X/files/a.bin" DATA
    printf '%s 4 4000\n' "$OTHER" > "$R/state/media.holdpending"
    run "$sh"
    chk "$L G no wait beyond 2 s" le "$(ticks)" 4
    chk "$L G the request was made (it polled)" ge "$(ticks)" 1
    chk "$L G the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA
    chk "$L G no outcome line" eqv "$(hl | grep -c .)" 0
    chk "$L J (G) PKG left media.holdfirst" absent "$R/state/media.holdfirst"
    chk "$L J (G) media.holdwait is gone" absent "$R/state/media.holdwait"

    say "== $sh H: no after-gate marker / no Android hold =="
    mkroot; plant "$X/files/a.bin" DATA
    rm -f "$R/state/restore-receipts/aftergate.0123abcd"
    HOOK=':'
    run "$sh"
    chk "$L H no marker: no poll" eqv "$(ticks)" 0
    chk "$L H no marker: the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA
    chk "$L H no marker: no request file" absent "$R/state/media.holdfirst"
    mkroot; plant "$R/data/user/$UID_/com.nowhere.chooser/.nowhere-odhold/$PKG/f" CE
    run "$sh"
    chk "$L H no Android hold: no poll" eqv "$(ticks)" 0
    chk "$L H no Android hold: no request file" absent "$R/state/media.holdfirst"

    say "== $sh I: the request keeps other packages' lines, PKG once =="
    mkroot; plant "$X/files/a.bin" DATA
    printf '%s\n%s\n%s\n' "$OTHER" "$PKG" "$PKG" > "$R/state/media.holdfirst"
    HOOK='case "$1" in 1) cp "$STATE/media.holdfirst" "$ROOT/sim/req"; pend "com.example.game 0 0" ;; esac'
    run "$sh"
    chk "$L I the request kept the other line and has PKG once" eqv "$(val "$R/sim/req" | tr '\n' ' ')" "$OTHER $PKG "
    chk "$L I after the hand-back only the other line is left" eqv "$(hfirst)" "$OTHER "
    chk "$L I the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA

    say "== $sh L: the obb hold and the served-copy path wait too =="
    mkroot; plant "$XO/files/a.bin" OBB
    echo "x y" > "$R/state/media-unders"
    HOOK='case "$1" in 1) pend "com.example.game 1 10" ;; 5) pend "com.example.game 0 0" ;; esac'
    run "$sh"
    chk "$L L the obb hold waited until the 0" eqv "$(ticks)" 5
    chk "$L L the served-copy path ran only after the wait" eqv "$(first "$R/sim/served")" 5
    chk "$L L the obb hand-back ran" eqv "$(val "$R/data/media/$UID_/Android/obb/$PKG/files/a.bin")" OBB

    say "== $sh M: the lander's file goes away with files pending =="
    mkroot; plant "$X/files/a.bin" DATA
    HOOK='case "$1" in 1) pend "com.example.game 3 3000" ;; 4) rm -f "$STATE/media.holdpending" ;; esac'
    run "$sh"
    chk "$L M the lander-gone line with the last count" has "$R/roam.log" "[roamd] od hold-land: lander-gone after 2s, 3 rel(s) pending DATE"
    chk "$L M the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA
    chk "$L J (M) media.holdwait is gone" absent "$R/state/media.holdwait"

    T0=1000000
    for id in N1 N2; do
      case "$id" in N1) at=6; line='RESTORING 3 40 1000\n' ;; *) at=80; line='LOADING 1 2 1 big.map\nRESTORING 3 40 1000\n' ;; esac
      say "== $sh $id: files are being restored, the lander's first line comes at tick $at =="
      mkroot; plant "$X/files/a.bin" DATA; printf "$line" > "$R/state/media.progress"
      HOOK="case \"\$1\" in $at) pend \"$PKG 3 3000\" ;; $((at + 6))) pend \"$PKG 0 0\" ;; esac"
      STOPAT=200
      run "$sh"
      chk "$L $id the wait lasted until the 0" eqv "$(ticks)" $((at + 6))
      chk "$L $id no file in \$dst before the 0" absent "$R/sim/dstseen"
      chk "$L $id no media.holdwait before the first line" nowait_before "$at"
      chk "$L $id media.holdwait has the counts after it" has "$R/sim/wait" "$at $PKG 3 3000 $T0"
      chk "$L $id the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA
      chk "$L $id the landed line, and only that" eqv "$(hl)" "[roamd] od hold-land: landed after $(((at + 6) / 2))s, 0 rel(s) pending DATE"
      chk "$L $id progress at least every 2 s, each line differs" progress_ok $((at + 6))
      chk "$L J ($id) PKG left media.holdfirst" absent "$R/state/media.holdfirst"
      chk "$L J ($id) media.holdwait is gone" absent "$R/state/media.holdwait"
    done

    say "== $sh O: files are being restored and no answer ever comes =="
    mkroot; plant "$X/files/a.bin" DATA; plant "$R/state/media.progress" 'RESTORING 3 40 1000
'
    STOPAT=200
    run "$sh"
    chk "$L O the wait ended at 60 s (tick 120)" eqv "$(ticks)" 120
    chk "$L O the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA
    chk "$L O the reply is OK" eqv "$(val "$R/res")" "OK $PKG"
    chk "$L O one no-answer line, no package name, no count" eqv "$(hl)" "[roamd] od hold-land: no answer after 60s, handed back DATE"
    chk "$L O no media.holdwait in the whole wait" nowait_before 200
    chk "$L O progress at least every 2 s to the 60 s end, each line differs" progress_ok 120
    chk "$L J (O) PKG left media.holdfirst" absent "$R/state/media.holdfirst"

    for line in 'LOADING 1 2 3' RESTORE-WAITING 'RESTORE-HELD 5' 'RESTORINGX 1 2 3' ''; do
      say "== $sh P: media.progress holds '$line' =="
      mkroot; plant "$X/files/a.bin" DATA; printf '%s' "${line:+$line
}" > "$R/state/media.progress"
      run "$sh"
      chk "$L P (${line:-empty}) no wait beyond 2 s" le "$(ticks)" 4
      chk "$L P (${line:-empty}) the request was made (it polled)" ge "$(ticks)" 1
      chk "$L P (${line:-empty}) the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA
      chk "$L P (${line:-empty}) no outcome line" eqv "$(hl | grep -c .)" 0
    done

    say "== $sh Q: a queued sign-out before the first answer =="
    mkroot; plant "$X/files/a.bin" DATA; plant "$XC/f" CE; plant "$R/state/media.progress" 'RESTORING 3 40 1000
'
    HOOK='case "$1" in 20) echo 1 > "$STATE/od-cancel" ;; esac'
    STOPAT=200
    run "$sh"
    chk "$L Q the wait lasted until od-cancel" ge "$(ticks)" 20
    chk "$L Q the wait ended within 1 s of od-cancel" le "$(ticks)" 22
    chk "$L Q no hand-back after the stop" absent "$D/files/a.bin"
    chk "$L Q the CE hold is not handed back either" eqv "$(val "$XC/f")" CE
    chk "$L Q the reply is ERR-NOTREADY" eqv "$(val "$R/res")" ERR-NOTREADY
    chk "$L J (Q) PKG left media.holdfirst" absent "$R/state/media.holdfirst"

    say "== $sh R: the RESTORING line goes away before the first answer =="
    mkroot; plant "$X/files/a.bin" DATA; plant "$R/state/media.progress" 'RESTORING 3 40 1000
'
    HOOK='case "$1" in 20) rm -f "$STATE/media.progress" ;; esac'
    STOPAT=200
    run "$sh"
    chk "$L R the wait lasted until the line went" ge "$(ticks)" 20
    chk "$L R the wait ended within 1 s of it" le "$(ticks)" 22
    chk "$L R the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA
    chk "$L R no outcome line" eqv "$(hl | grep -c .)" 0
    chk "$L J (R) PKG left media.holdfirst" absent "$R/state/media.holdfirst"

    say "== $sh S: open anyway before the first answer =="
    mkroot; plant "$X/files/a.bin" DATA; plant "$R/state/media.progress" 'RESTORING 3 40 1000
'
    HOOK='case "$1" in 20) printf "org.example.other\ncom.example.game\n" > "$STATE/.ho.tmp" && mv -f "$STATE/.ho.tmp" "$STATE/media.holdopen" ;; esac'
    STOPAT=200
    run "$sh"
    chk "$L S the wait lasted until the open line" ge "$(ticks)" 20
    chk "$L S the wait ended within 1 s of the open line" le "$(ticks)" 22
    chk "$L S the hand-back ran" eqv "$(val "$D/files/a.bin")" DATA
    chk "$L S the outcome is open-anyway" eqv "$(hl | grep -c 'od hold-land: open-anyway after 10s, ')" 1
    chk "$L S PKG's line is removed, the other package's line kept" eqv "$(val "$R/state/media.holdopen" | tr '\n' ' ')" "$OTHER "
    chk "$L J (S) PKG left media.holdfirst" absent "$R/state/media.holdfirst"
  done

  [ -z "$HARN" ] || { echo "HARNESS ERROR:$HARN" >&2; return 2; }
  say "$p passed, $x failed"
  [ "$x" = 0 ]
}

if [ "$MUTATE" = no ]; then
  out=$(suite "$SUT" 2>&1); rc=$?
  [ "$rc" = 2 ] && { printf '%s\n' "$out"; exit 2; }
  report_plain_run "$rc" "$out" || exit 1
  exit 0
fi
suite "$SUT"; rc=$?
[ "$rc" = 2 ] && exit 2

echo
echo "== mutations (each MUST be convicted under EACH shell's own line) =="
MF=0
mutate() {  # mutate <id> <label> <sed expr>
  local id="$1" label="$2" expr="$3" m out mrc nch s miss=""
  m=$(mktemp -p "$W") || exit 2
  if ! sed "$expr" "$SUT" > "$m" 2>/dev/null; then echo "  FAIL  MUTATION BROKEN (sed): $id $label"; MF=$((MF+1)); return; fi
  if cmp -s "$SUT" "$m"; then echo "  FAIL  MUTATION INERT (anchor never matched): $id $label"; MF=$((MF+1)); return; fi
  nch=$(diff "$SUT" "$m" | grep -c '^<')
  if [ "$nch" != 1 ]; then echo "  FAIL  MUTATION TOUCHES $nch lines, want 1: $id $label"; MF=$((MF+1)); return; fi
  for s in "${SHELLS[@]}"; do
    if ! "$s" -n "$m" 2>/dev/null; then echo "  FAIL  MUTATION DOES NOT PARSE under $s: $id $label"; MF=$((MF+1)); return; fi
  done
  out=$(suite "$m" 2>&1); mrc=$?
  if [ "$mrc" = 2 ]; then echo "  FAIL  INCONCLUSIVE (the harness could not run): $id $label"; printf '%s\n' "$out" | sed 's/^/          /'; MF=$((MF+1)); return; fi
  if [ "$mrc" = 0 ]; then echo "  FAIL  NOT CONVICTED: $id $label"; MF=$((MF+1)); return; fi
  for s in "${SHELLS[@]}"; do
    case "$out" in *"--- FAIL  [$s] $4"*) ;; *) miss="$miss $s" ;; esac
  done
  if [ -n "$miss" ]; then echo "  FAIL  NOT CONVICTED by \"$4\" under:$miss: $id $label"; MF=$((MF+1)); else echo "  ok    convicted by \"$4\": $id $label"; fi
}
mutate M1 "the wait skipped" \
       's#^    od_hold_land_first "\$pkg"$#    :#' \
       "A the wait lasted until the 0"
mutate M2 "a fixed bound brought back: the wait ends at 20 s with files pending" \
       's#^    sleep 0\.5$#    [ "$polls" -lt 40 ] || { out=landed; break; }; sleep 0.5#' \
       "B no hand-back in 30 s"
mutate M3 "the hand-back goes on in a process the kill does not reach" \
       's#^    od_hold_land_first "\$pkg"$#    od_hold_land_first "$pkg" \& _odw=$!; while kill -0 "$_odw" 2>/dev/null; do command sleep 0.1; done#' \
       "E no hand-back after the kill"
mutate M4 "the stale wait state not removed at the start" \
       's#^  rm -f "\$hw" 2>/dev/null; od_hold_line_drop "\$ho" "\$pkg"$#  :#' \
       "E-restart PKG's stale open line is gone, the other kept"
mutate M5 "open anyway not honoured" \
       's#^    if \[ -f "\$ho" \] && grep -qxF -- "\$pkg" "\$ho" 2>/dev/null; then$#    if false; then#' \
       "F the hand-back ran"
mutate M6 "the progress line not rewritten while the counts stand still" \
       's#^    \[ \$((polls % 2)) = 0 \] && cutoff_prog od$#    [ "$lb" = "${_olb:-}" ] || cutoff_prog od; _olb=$lb#' \
       "B progress at least every 2 s, each line differs"
mutate M7 "media.holdwait left behind" \
       's#^  rm -f "\$hw" 2>/dev/null$#  :#' \
       "J (A) media.holdwait is gone"
mutate M8 "the package logged" \
       's#rel(s) pending \$(date)" >> "\$LOG"$#rel(s) pending $pkg $(date)" >> "$LOG"#' \
       "K (A) no package name in the hold-land line"
mutate M9 "other packages' lines dropped from the request" \
       's#^  { \[ -f "\$hf" \] && grep -vxF -- "\$pkg" "\$hf"; echo "\$pkg"; } > "\$v" 2>/dev/null$#  { echo "$pkg"; } > "$v" 2>/dev/null#' \
       "I the request kept the other line and has PKG once"
mutate M10 "media.holdwait written once, never refreshed" \
       's#^    if \[ -n "\$ack" \] && v=\$(mktemp -p "\$STATE" 2>/dev/null); then$#    if [ -n "$ack" ] \&\& [ ! -e "$hw" ] \&\& v=$(mktemp -p "$STATE" 2>/dev/null); then#' \
       "B media.holdwait refreshed to the new counts"
mutate M11 "landed reported when the lander's file goes with files pending" \
       's#^      out=landed; \[ "\$lr" = 0 \] || out=lander-gone; break$#      out=landed; break#' \
       "M the lander-gone line with the last count"
mutate M12 "other packages' open lines dropped with PKG's" \
       's#^      od_hold_line_drop "\$ho" "\$pkg"; out=open-anyway; rc=3; break$#      rm -f "$ho"; out=open-anyway; rc=3; break#' \
       "F PKG's line is removed, the other package's line kept"
mutate M13 "the wait made only for the data hold, never the obb one" \
       's#^  for v in data obb; do \[ -d "/data/media/\$uid/Android/\$v/com.nowhere.chooser/\$ODHOLD/\$pkg" \] && ext=1; done$#  for v in data; do [ -d "/data/media/$uid/Android/$v/com.nowhere.chooser/$ODHOLD/$pkg" ] \&\& ext=1; done#' \
       "L the obb hold waited until the 0"
mutate M14 "PKG never taken off media.holdfirst after the hand-back" \
       's#^    od_hold_land_first "\$pkg" done$#    :#' \
       "J (A) PKG left media.holdfirst"
mutate M15 "the queued sign-out not honoured" \
       's#^    if \[ -e "\$oc" \] || \[ -L "\$oc" \]; then out=stopped; rc=2; break; fi$#    :#' \
       "C the wait ended within 1 s of od-cancel"
mutate M16 "the caller hands back after a stop" \
       's#^    if \[ "\$?" = 2 \]; then$#    if false; then#' \
       "C no hand-back after the stop"
mutate M17 "PKG left on media.holdfirst after a stop" \
       's#^  \[ "\$rc" = 2 \] && od_hold_line_drop "\$hf" "\$pkg"$#  :#' \
       "J (C) PKG left media.holdfirst, the other line kept"
mutate M18 "the longer wait for the first answer removed" \
       's#^      \[ -n "\$rst" \] || break$#      break#' \
       "N1 the wait lasted until the 0"
mutate M19 "no 60 s bound on the wait for the first answer" \
       's#^      \[ "\$polls" -lt 120 \] || { echo .*; break; }$#      :#' \
       "O the wait ended at 60 s"
mutate M20 "any line of media.progress taken as RESTORING" \
       "s#^          case \"\\\$a\" in 'RESTORING '\\*) rst=1; break ;; esac\$#          rst=1; break#" \
       "P (LOADING 1 2 3) no wait beyond 2 s"
mutate M21 "the space after RESTORING dropped" \
       "s#^          case \"\\\$a\" in 'RESTORING '\\*) #          case \"\$a\" in RESTORING*) #" \
       "P (RESTORINGX 1 2 3) no wait beyond 2 s"
mutate M22 "media.progress read once, before the loop" \
       's#^  mp="\$STATE/media\.progress"$#  mp="$STATE/.mp0"; cat "$STATE/media.progress" > "$mp" 2>/dev/null#' \
       "R the wait ended within 1 s of it"
mutate M23 "media.holdwait written before the first answer" \
       's#^    if \[ -n "\$ack" \] && v=\$(mktemp -p "\$STATE" 2>/dev/null); then$#    if v=$(mktemp -p "$STATE" 2>/dev/null); then#' \
       "N1 no media.holdwait before the first line"
mutate M24 "the 60 s end returns 2: nothing handed back" \
       's#handed back \$(date)" >> "\$LOG"; break; }$#handed back $(date)" >> "$LOG"; return 2; }#' \
       "O the hand-back ran"
mutate M25 "the package logged in the no-answer line" \
       's#no answer after 60s, handed back \$(date)"#no answer after 60s, handed back $pkg $(date)"#' \
       "O one no-answer line, no package name, no count"
mutate M26 "the progress line not rewritten in the last 18 s of the wait for the first answer" \
       's#^    \[ \$((polls % 2)) = 0 \] && cutoff_prog od$#    [ "$polls" -lt 86 ] \&\& [ $((polls % 2)) = 0 ] \&\& cutoff_prog od#' \
       "O progress at least every 2 s to the 60 s end, each line differs"

echo
echo "mutants failed: $MF"
[ "$rc" = 0 ] && [ "$MF" = 0 ]
