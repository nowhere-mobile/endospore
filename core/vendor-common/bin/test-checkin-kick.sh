#!/usr/bin/env bash
# test-checkin-kick.sh [<nowhere_roamd.sh>] [--mutate] -- what roamd's CHECKIN kicks log (NWP-20261231-05).
#
# WHY THIS IS COMMITTED. roamd sends Play services `am broadcast ... -a android.server.checkin.CHECKIN` at three
# sites: the grant's installed path, odrestore and cutoffwake. Until NWP-20261231-05 each sent it with stdout on
# /dev/null and then logged "kicked" whatever the broadcast did, and on lynx 2026-12-15 Play services read
# stopped=true notLaunched=true after such a kick. Each site now captures the send's output where roamd may
# (Endospore: checkin_can_capture), and logs one fragment `bc=<done|noline|none|timeout|nocap> res=<n|->
# live=<yes|no>` (checkin_kick_note); odrestore also logs rcv=<n|?> (checkin_rcv_count). On Diaspore (su:s0) a
# captured am is never sent (DIA-56), so there the send keeps /dev/null and the line says bc=nocap.
# No existing suite fits: the three helpers are shared by three arms that each have their own suite, and
# test-pkg-live-pids.sh is that one helper's alone.
#
# The three helpers are extracted BY NAME (`<name>() {` to the first `}` in column 0). Each site's block is extracted
# BY ANCHOR: grant and odrestore from the first line after the comment block above the send to the site's log line
# (plus a following `unset _ck...` line); cutoffwake from `_wgms=no` to its `fi`, plus its log line. A missing anchor
# is EXTRACTION FAILED, rc 2. pkg_live_pids, pm, am, timeout and date are planted; every case runs under each shell
# found: bash (as `bash --posix`), dash and mksh (the device's /system/bin/sh).
#
#   K1-K9  checkin_kick_note: bc, res and live, and nothing else in the fragment
#   R1-R4  checkin_rcv_count: the count of Play services lines, 0, `?`, and no pm without a capture
#   C1     the REAL checkin_can_capture returns 1 on this host (not an Endospore context)
#   W1-W3  each site with a capture: its line carries bc=done res=0 (odrestore's also rcv=), stdout was a pipe
#   W4     each site without a capture: am's stdout is /dev/null, the line says bc=nocap, the argv is unchanged
#   W5     cutoffwake keeps `play services kicked=yes` then ` (bc=`; without Play services, no fragment, none stale
#   W6     no line names a package
#
# Each mutant must be CONVICTED by its named case under every shell; one that does not apply is a failure.
#
#   bash test-checkin-kick.sh            # the cases
#   bash test-checkin-kick.sh --mutate   # ... plus mutations that must each CONVICT the suite
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do
  case "$a" in --mutate) MUTATE=yes ;; -*) echo "unknown option: $a" >&2; exit 2 ;; *) SUT="$a" ;; esac
done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT

# The shells, de-duplicated by the file they resolve to. bash runs as `bash --posix`.
SHELLS=()
seen=" "
for s in bash dash mksh; do
  p=$(command -v "$s" 2>/dev/null) || { echo "  skip  shell $s not installed"; continue; }
  r=$(readlink -f "$p")
  case "$seen" in *" $r "*) continue ;; esac
  seen="$seen$r "; SHELLS+=("$s")
done
[ "${#SHELLS[@]}" -gt 0 ] || { echo "no shell to run under" >&2; exit 2; }
shcmd() { case "$1" in bash) echo "bash --posix" ;; *) echo "$1" ;; esac; }

# fn <file> <name>: the function <name>, from `<name>() {` to the first `}` in column 0.
fn() { awk -v n="$2() {" 'index($0,n)==1&&length($0)==length(n){on=1} on{print} on&&/^}$/{exit}' "$1"; }
# site <file> <text1> <text2>: the lines since the last comment line up to the first one holding both texts (fixed
# strings), plus a following `unset _ck...` line.
site() {
  awk -v a="$2" -v b="$3" '
    /^[ \t]*#/ { buf=""; next }
    { buf = buf $0 "\n" }
    index($0, a) && index($0, b) { printf "%s", buf; if ((getline nx) > 0 && nx ~ /^[ \t]*unset _ck/) print nx; exit }' "$1"
}
# cw <file>: cutoffwake's kick, from `_wgms=no` to the first `      fi`, then its log line.
cw() {
  awk '/^      _wgms=no/{on=1} on{print} on&&/^      fi$/{exit}' "$1"
  grep -F 'play services kicked=' "$1"
}

# extract <file> <dir>: the helpers and blocks into <dir>. rc 2 and EXTRACTION FAILED on a missing anchor.
extract() {
  local f="$1" d="$2" n
  fn "$f" checkin_can_capture > "$d/can.sh"
  fn "$f" checkin_kick_note > "$d/note.sh"
  fn "$f" checkin_rcv_count > "$d/rcv.sh"
  site "$f" '[roamd] GRANT checkin kick' '[roamd] GRANT checkin kick' > "$d/grant.sh"
  site "$f" '[roamd] odrestore ' 'checkin kick' > "$d/od.sh"
  cw "$f" > "$d/cw.sh"
  for n in can:checkin_can_capture note:checkin_kick_note rcv:checkin_rcv_count; do
    grep -q "^${n#*:}() {" "$d/${n%%:*}.sh" || { echo "  FAIL  EXTRACTION FAILED -- ${n#*:} moved in $f"; return 2; }
  done
  for n in grant od cw; do
    grep -q 'android.server.checkin.CHECKIN' "$d/$n.sh" || { echo "  FAIL  EXTRACTION FAILED -- the $n kick moved in $f"; return 2; }
  done
  [ "$(grep -c 'GRANT checkin kick' "$f")" = 1 ] && [ "$(grep -c '\[roamd\] odrestore .*checkin kick' "$f")" = 1 ] \
    && [ "$(grep -c 'play services kicked=' "$f")" = 1 ] || { echo "  FAIL  EXTRACTION FAILED -- a kick's log line is not unique in $f"; return 2; }
  return 0
}

# The driver: run by each shell with the extraction dir and a scratch dir. One line per check, PASS or FAIL, then END.
cat > "$W/driver.sh" <<'DRIVER'
X="$1"; S="$2"; n=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 [got: $2] [want: $3]"; fi; }
newcase() { n=$((n + 1)); T="$S/c$n"; mkdir "$T"; : > "$T/calls"; : > "$T/stdout"; : > "$T/plp"; }
date() { echo DATE; }
pkg_live_pids() { echo "$1 $2" >> "$T/plp"; [ "$1" = com.google.android.gms ] && [ "$2" = "${LIVEUID:-none}" ] && echo 4242; return 0; }
timeout() { echo "timeout $1 $2 $3" >> "$T/calls"; shift 3; "$@"; }
pm() { echo "pm $*" >> "$T/calls"; [ -f "$T/pmout" ] && cat "$T/pmout"; return "${PMRC:-0}"; }
am() {
  echo "am $*" >> "$T/calls"
  if [ -c /dev/stdout ]; then echo devnull >> "$T/stdout"; else echo pipe >> "$T/stdout"; fi
  printf 'Broadcast completed: result=0\n'
  return 0
}
ACCT_AUTH_PKG=com.google.android.gms
. "$X/can.sh"; . "$X/note.sh"; . "$X/rcv.sh"

# C1: the REAL checkin_can_capture, on this host.
( checkin_can_capture ); eq C1 "$?" 1

CANCAP=0
checkin_can_capture() { return "$CANCAP"; }

# K: checkin_kick_note.
newcase; eq K1 "$(checkin_kick_note 'Broadcast completed: result=0' 0 11)" "bc=done res=0 live=no"
newcase; o=$(printf 'Broadcasting: Intent { act=android.server.checkin.CHECKIN flg=0x400010 }\r\nBroadcast completed: result=0\r\n')
eq K2a "$(checkin_kick_note "$o" 0 11)" "bc=done res=0 live=no"
newcase; o=$(printf 'Broadcasting: Intent { act=android.server.checkin.CHECKIN flg=0x400010 }\r\nBroadcast completed: result=0, data="x"\r\n')
eq K2b "$(checkin_kick_note "$o" 0 11)" "bc=done res=0 live=no"
newcase; eq K3a "$(checkin_kick_note 'Broadcast completed: result=-1' 0 11)" "bc=done res=-1 live=no"
newcase; eq K3b "$(checkin_kick_note 'Broadcast completed: result=x' 0 11)" "bc=noline res=- live=no"
newcase; eq K3c "$(checkin_kick_note 'Broadcast completed: result=1-2' 0 11)" "bc=noline res=- live=no"
newcase; eq K4a "$(checkin_kick_note 'Broadcast completed: result=0' 124 11)" "bc=timeout res=- live=no"
newcase; eq K4b "$(checkin_kick_note '' 137 11)" "bc=timeout res=- live=no"
newcase; eq K5 "$(checkin_kick_note '' 0 11)" "bc=none res=- live=no"
newcase; eq K6 "$(checkin_kick_note 'Error: Bad component name' 1 11)" "bc=noline res=- live=no"
newcase; eq K7 "$(checkin_kick_note '' nocap 11)" "bc=nocap res=- live=no"
newcase; LIVEUID=11; eq K8a "$(checkin_kick_note 'Broadcast completed: result=0' 0 11)" "bc=done res=0 live=yes"
eq K8b "$(cat "$T/plp")" "com.google.android.gms 11"
newcase; eq K8c "$(checkin_kick_note 'Broadcast completed: result=0' 0 12)" "bc=done res=0 live=no"
LIVEUID=
newcase; o=$(printf 'Broadcasting: Intent { pkg=com.google.android.gms }\nBroadcast completed: result=0, data="secret"\n')
eq K9 "$(checkin_kick_note "$o" 0 11)" "bc=done res=0 live=no"

# R: checkin_rcv_count.
RCVQ="timeout -k 2 10
pm query-receivers --user 11 --components --include-stopped-packages -a android.server.checkin.CHECKIN"
newcase; printf '  com.google.android.gms/.checkin.CheckinService$Receiver\n  com.google.android.gms/.gcm.Other\n  com.example.app/.X\n' > "$T/pmout"
eq R1a "$(checkin_rcv_count 11)" 2
eq R1b "$(cat "$T/calls")" "$RCVQ"
newcase; echo 'No receivers found' > "$T/pmout"; eq R2 "$(checkin_rcv_count 11)" 0
newcase; eq R3a "$(checkin_rcv_count 11)" '?'
newcase; echo '  com.google.android.gms/.checkin.CheckinService$Receiver' > "$T/pmout"; PMRC=1
eq R3b "$(checkin_rcv_count 11)" '?'; PMRC=0
newcase; echo '  com.google.android.gms/.checkin.CheckinService$Receiver' > "$T/pmout"; CANCAP=1
eq R4a "$(checkin_rcv_count 11)" '?'; eq R4b "$(cat "$T/calls")" ""; CANCAP=0

# W: each site's block.
ARGV="am broadcast --user 11 --include-stopped-packages -a android.server.checkin.CHECKIN"
# runsite <block> <cancap>: the block in a subshell, uid 11, Play services the package; the log is $T/log.
runsite() {
  ( uid=11; pkg=com.google.android.gms; LOG="$T/log"; CANCAP="$2"
    _cf="$T/rec"; _wn=1; _wleft=0; _wboot=1
    # a stale fragment from an earlier wake must not reach this one's line
    _wck=" (bc=stale)"; _ckout=stale; _ckrc=0; _ckrcv=stale
    . "$X/$1.sh"
    echo "${_ckout+_ckout}${_ckrc+ _ckrc}${_ckrcv+ _ckrcv}" > "$T/vars" )
}
for site in grant od cw; do
  case "$site" in grant) id=W1 ;; od) id=W2 ;; cw) id=W3 ;; esac
  newcase; echo com.google.android.gms > "$T/rec"
  printf '  com.google.android.gms/.checkin.CheckinService$Receiver\n' > "$T/pmout"
  runsite "$site" 0
  lg=$(cat "$T/log" 2>/dev/null)
  case "$lg" in *"bc=done res=0 live=no"*) pass "$id $site captured: bc=done res=0" ;; *) fail "$id $site captured: [$lg]" ;; esac
  eq "$id $site captured: am's stdout" "$(cat "$T/stdout")" pipe
  eq "$id $site argv" "$(grep '^am ' "$T/calls")" "$ARGV"
  case "$site" in
    grant) eq "$id grant line" "$lg" "[roamd] GRANT checkin kick for user 11 (installed path): bc=done res=0 live=no DATE"
      eq "$id grant vars unset" "$(cat "$T/vars")" " _ckrcv" ;;
    od) eq "$id odrestore line" "$lg" "[roamd] odrestore user 11: checkin kick rcv=1 bc=done res=0 live=no DATE"
      eq "$id odrestore vars unset" "$(cat "$T/vars")" "" ;;
  esac
  case "$lg" in *com.*|*gms*) fail "W6 $site captured: the line names a package [$lg]" ;; *) pass "W6 $site captured" ;; esac

  newcase; echo com.google.android.gms > "$T/rec"
  printf '  com.google.android.gms/.checkin.CheckinService$Receiver\n' > "$T/pmout"
  runsite "$site" 1
  lg=$(cat "$T/log" 2>/dev/null)
  eq "W4 $site not captured: am's stdout" "$(cat "$T/stdout")" devnull
  case "$lg" in *"bc=nocap res=- live=no"*) pass "W4 $site not captured: bc=nocap" ;; *) fail "W4 $site not captured: [$lg]" ;; esac
  eq "W4 $site argv" "$(grep '^am ' "$T/calls")" "$ARGV"
  case "$site" in
    od) case "$lg" in *"checkin kick rcv=? bc=nocap"*) pass "W4 odrestore rcv=?" ;; *) fail "W4 odrestore rcv=? [$lg]" ;; esac
      case "$(cat "$T/calls")" in *"pm "*) fail "W4 odrestore ran pm without a capture" ;; *) pass "W4 odrestore no pm" ;; esac ;;
    cw) eq "W4 cutoffwake via timeout" "$(grep '^timeout ' "$T/calls")" "timeout -k 2 10" ;;
  esac
  case "$lg" in *com.*|*gms*) fail "W6 $site not captured: the line names a package [$lg]" ;; *) pass "W6 $site not captured" ;; esac
done

# W5: cutoffwake's line.
newcase; echo com.google.android.gms > "$T/rec"; runsite cw 0; lg=$(cat "$T/log" 2>/dev/null)
case "$lg" in *"play services kicked=yes (bc=done res=0 live=no) (NWP-20261011-04) DATE") pass "W5 kicked=yes (fragment)" ;;
  *) fail "W5 kicked=yes (fragment) [$lg]" ;; esac
newcase; echo com.example.app > "$T/rec"; runsite cw 0; lg=$(cat "$T/log" 2>/dev/null)
case "$lg" in *"play services kicked=no (NWP-20261011-04) DATE") pass "W5 kicked=no, no fragment, none stale" ;;
  *) fail "W5 kicked=no [$lg]" ;; esac
eq "W5 no send without Play services" "$(cat "$T/calls")" ""
echo END
DRIVER

# run_all <sut> <quiet> <summary>: every case under every shell. Writes "<shell> <pass> <fail> <END|NOEND> <failed
# ids>" per shell to <summary>; the case lines go to stdout unless quiet. rc 2 on an extraction failure.
run_all() {
  local sut="$1" quiet="$2" sum="$3" d s out np nf end ids
  : > "$sum"
  d=$(mktemp -d -p "$W")
  extract "$sut" "$d" || return 2
  for s in "${SHELLS[@]}"; do
    mkdir "$d/s.$s"
    out=$($(shcmd "$s") "$W/driver.sh" "$d" "$d/s.$s" 2>/dev/null)
    np=$(printf '%s\n' "$out" | grep -c '^PASS ')
    nf=$(printf '%s\n' "$out" | grep -c '^FAIL ')
    end=NOEND; case "$out" in *END) end=END ;; esac
    ids=$(printf '%s\n' "$out" | sed -n 's/^FAIL \([A-Z][0-9][0-9a-z]*\).*/\1/p' | tr '\n' ' ')
    [ "$quiet" = yes ] || printf '%s\n' "$out" | sed -n "s/^PASS /  ok    [$s] /p; s/^FAIL /  FAIL  [$s] /p"
    echo "$s $np $nf $end $ids" >> "$sum"
  done
  return 0
}

echo "== test-checkin-kick.sh: $SUT under ${SHELLS[*]} =="
fails=0
run_all "$SUT" no "$W/sum"; rc=$?
[ "$rc" = 2 ] && exit 2
while read -r s np nf end ids; do
  if [ "$nf" -gt 0 ] || [ "$end" != END ] || [ "$np" -eq 0 ]; then
    echo "  FAIL  [$s] $nf failed, $np passed, $end"; fails=$((fails + 1))
  else
    echo "  ok    [$s] all $np checks pass"
  fi
done < "$W/sum"
[ "$fails" -eq 0 ] || { echo "RESULT: FAIL ($fails shell(s))"; exit 1; }
[ "$MUTATE" = yes ] || { echo "RESULT: PASS"; exit 0; }

# mut <name> <witness> <nth> <old> <new>: replace the nth occurrence (1-based) of <old> with <new> in a copy of the
# SUT. The witness's checks must FAIL under every shell, and the run must reach END.
mfails=0
mut() {
  local name="$1" wit="$2" nth="$3" old="$4" new="$5" m s np nf end ids ok
  m=$(mktemp -p "$W")
  if ! python3 - "$SUT" "$m" "$nth" "$old" "$new" <<'PY'
import sys
src, dst, nth, old, new = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5]
s = open(src).read()
i = -1
for _ in range(nth):
    i = s.find(old, i + 1)
    if i < 0:
        sys.exit(1)
open(dst, "w").write(s[:i] + new + s[i + len(old):])
PY
  then echo "  FAIL  MUTANT DID NOT APPLY: $name"; mfails=$((mfails + 1)); return; fi
  ok=yes
  run_all "$m" yes "$m.sum" >/dev/null || { echo "  FAIL  $name: EXTRACTION FAILED on the mutant (not a conviction)"; mfails=$((mfails + 1)); return; }
  while read -r s np nf end ids; do
    case " $ids " in *" $wit "*) [ "$end" = END ] && { echo "  CONVICTED [$s] $name ($wit)"; continue; } ;; esac
    echo "  SURVIVED  [$s] $name (witness $wit; failed: ${ids:-none}; $end)"; ok=no
  done < "$m.sum"
  [ "$ok" = yes ] || mfails=$((mfails + 1))
}

echo "== mutations =="
mut "digit check dropped" K3b 1 \
  "case \"\$_v\" in ''|-|*[!0-9-]*|?*-*) continue ;; esac" ":"
mut "minus sign refused" K3a 1 \
  "''|-|*[!0-9-]*|?*-*) continue ;; esac" "''|-|*[!0-9]*|?*-*) continue ;; esac"
mut "CR not stripped" K2a 1 \
  "_o=\$(printf '%s\\n' \"\$1\" | tr -d '\\r')" "_o=\$(printf '%s\\n' \"\$1\")"
mut "124 unmapped" K4a 1 "    124|137) _bc=timeout ;;" "    137) _bc=timeout ;;"
mut "empty -> noline" K5 1 "local _bc=none _res=- _live=no" "local _bc=noline _res=- _live=no"
mut "nocap unmapped" K7 1 "    nocap) _bc=nocap ;;" "    nocapX) _bc=nocap ;;"
mut "live always yes" K8c 1 \
  "[ -n \"\$(pkg_live_pids \"\$ACCT_AUTH_PKG\" \"\$3\")\" ] && _live=yes" "_live=yes"
mut "output echoed into the fragment" K9 1 \
  "printf 'bc=%s res=%s live=%s\\n' \"\$_bc\" \"\$_res\" \"\$_live\"" \
  "printf 'bc=%s res=%s live=%s %s\\n' \"\$_bc\" \"\$_res\" \"\$_live\" \"\$_o\""
mut "rcv counts every line" R1a 1 \
  "case \"\$_l\" in \"\$ACCT_AUTH_PKG\"/*) _n=\$((_n + 1)) ;; esac" "_n=\$((_n + 1))"
mut "\"No receivers found\" -> ?" R2 1 \
  "if [ \"\$_rc\" -ne 0 ] || [ -z \"\$_out\" ]; then echo '?'; return 0; fi" \
  "case \"\$_out\" in ''|*'No receivers found'*) echo '?'; return 0 ;; esac; [ \"\$_rc\" -eq 0 ] || { echo '?'; return 0; }"
mut "checkin_can_capture always 0" C1 1 \
  "  case \"\$_ctx\" in u:r:endospore_*) return 0 ;; esac
  return 1" "  return 0"
GSEND='am broadcast --user "$uid" --include-stopped-packages -a android.server.checkin.CHECKIN'
mut "grant captures in both branches" W4 1 \
  "        $GSEND </dev/null >/dev/null 2>&1; _ckout=; _ckrc=nocap" "        _ckout=\$($GSEND </dev/null 2>/dev/null); _ckrc=nocap"
mut "odrestore captures in both branches" W4 2 \
  "        $GSEND </dev/null >/dev/null 2>&1; _ckout=; _ckrc=nocap" "        _ckout=\$($GSEND </dev/null 2>/dev/null); _ckrc=nocap"
mut "cutoffwake captures in both branches" W4 1 \
  "          timeout -k 2 10 $GSEND </dev/null >/dev/null 2>&1; _ckout=; _ckrc=nocap" \
  "          _ckout=\$(timeout -k 2 10 $GSEND </dev/null 2>/dev/null); _ckrc=nocap"
mut "odrestore without rcv" W2 1 "checkin kick rcv=\$_ckrcv \$(checkin_kick_note" "checkin kick \$(checkin_kick_note"
mut "cutoffwake's fragment dropped" W5 1 "play services kicked=\$_wgms\$_wck (" "play services kicked=\$_wgms ("

[ "$mfails" -eq 0 ] || { echo "RESULT: FAIL ($mfails mutant(s) not convicted under every shell)"; exit 1; }
echo "RESULT: PASS (every mutant convicted under every shell)"
