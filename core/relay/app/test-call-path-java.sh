#!/usr/bin/env bash
# test-call-path-java.sh [--mutate] -- the call relay's call path without the network, run under javac
# (NWP-20261217-15; docs/call-relay.md 5.4, 5.6, 6.4, slice R5a in section 14).
#
# WHAT IT HOLDS. The package com.nowhere.relay.call (src/com/nowhere/relay/call/, java.lang and java.util only) is
# compiled UNCHANGED with tests/call-path/: CallPathCases, a LoopbackLink that joins a PhoneACall and a PhoneBCall in
# one process, a FakeAudio and a FakeCarrier that record every call in one ordered list, and a FakeClock. The cases:
# LOCAL_LOOPBACK, ACCEPT_ORDER, SCREENING_FALLBACK, MODES_REFUSED, REMOTE_MUTE, DTMF_VALIDATION, B_HANGUP, FAR_END,
# LOSS_BOUNDARY, GAP_SILENCE, MEDIA_RESETS, CONTROL_NO_RESET, TEARDOWN_SAFE, DELAYED_DISCONNECT, PENDING_ANSWER,
# AUDIO_DEATH, LOST_SEND_FAILURE, TERMINAL_IDEMPOTENCE, MUTED_CONNECTED_60S and MUTED_MEDIA_LOSS.
#
# --mutate applies each mutant below to a copy of the package; each must apply exactly once, COMPILE, and fail its
# named case ("FAIL <CASE>:"). A mutant that does not apply or does not compile fails the suite: it is never a
# conviction. C1 changes only a comment and must pass.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-call-path-java.sh            # the cases
#   bash test-call-path-java.sh --mutate   # ... plus the mutants M1-M12 and the control C1
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
SRC="$here/src/com/nowhere/relay/call"
CASES="$here/tests/call-path"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
[ -d "$CASES" ] && [ -f "$CASES/CallPathCases.java" ] || { echo "FAIL: missing $CASES/CallPathCases.java" >&2; exit 2; }

JAVAC=""; JAVA=""
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
fi
[ -n "$JAVAC" ] || { echo "FAIL: no javac on PATH or at $HOST_JDK" >&2; exit 2; }

# run <package dir> -> prints the cases' output; 0 pass, 1 a case failed, 3 the package or the cases did not compile.
run() {
  local pkg="$1" d rc
  d=$(mktemp -d -p "$W") || return 3
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -Xlint:all -Werror -d "$d" "$pkg"/*.java "$CASES"/*.java 2>&1; then
    echo "COMPILE FAILED"; return 3
  fi
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$d" CallPathCases; rc=$?
  [ "$rc" -le 1 ] || rc=1
  return "$rc"
}

[ -d "$SRC" ] || { echo "FAIL: the call package $SRC does not exist" >&2; exit 3; }
out=$(run "$SRC"); rc=$?
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then echo "FAIL: the call path cases (rc=$rc)" >&2; exit "$rc"; fi
echo "ok: the call path cases pass"
[ "$MUTATE" = yes ] || exit 0

# mutant <id> <file> <case> <old> <new> [<must also print>]: replace <old> (exactly once) in a copy of <file>; the
# cases must exit 1 and print "FAIL <case>:" (and the extra text, when given). <case> "-" is the control: it must pass.
fails=0
mutant() {
  local id="$1" file="$2" want="$3" old="$4" new="$5" extra="${6:-}" m o r
  m=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  cp "$SRC"/*.java "$m"/
  if ! O="$old" N="$new" perl -0777 -i -pe '$c += s/\Q$ENV{O}\E/$ENV{N}/g; END { exit($c == 1 ? 0 : 4) }' "$m/$file"; then
    echo "  FAIL $id: the mutation does not apply exactly once to $file" >&2; fails=$((fails + 1)); return
  fi
  o=$(run "$m"); r=$?
  if [ "$want" = - ]; then
    if [ "$r" -eq 0 ]; then echo "  ok $id: the comment-only control passes"
    else echo "  FAIL $id: the comment-only control did not pass (rc=$r)" >&2; printf '%s\n' "$o" >&2; fails=$((fails + 1)); fi
    return
  fi
  if [ "$r" -eq 3 ]; then
    echo "  FAIL $id: the mutant does not compile, which convicts nothing" >&2; printf '%s\n' "$o" >&2
    fails=$((fails + 1)); return
  fi
  local line
  line=$(grep -m1 -F -- "FAIL $want:" <<<"$o")
  if [ "$r" -ne 1 ] || [ -z "$line" ]; then
    echo "  FAIL $id: SURVIVED (no FAIL $want)" >&2; printf '%s\n' "$o" >&2; fails=$((fails + 1)); return
  fi
  if [ -n "$extra" ] && [ "${line#*"$extra"}" = "$line" ]; then
    echo "  FAIL $id: $want failed without $extra: $line" >&2; fails=$((fails + 1)); return
  fi
  echo "  ok $id: CONVICTED by $line"
}

mutant M1 PhoneACall.java TEARDOWN_SAFE \
  $'        if (answered && !legEnded()) {\n' \
  $'        audio.muteMic(false);\n        if (answered && !legEnded()) {\n'
mutant M2 PhoneACall.java DELAYED_DISCONNECT \
  $'        if (!legEnded()) {\n            if (!hungUpConnected' \
  $'        if (false) {\n            if (!hungUpConnected'
mutant M3 PhoneACall.java ACCEPT_ORDER \
  $'            micMuted = true;\n            audio.muteMic(true);\n            if (state != State.STARTING) return;\n            streams = true;\n            audio.startDownlink(downlink);\n            audio.startUplink();\n' \
  $'            streams = true;\n            audio.startDownlink(downlink);\n            audio.startUplink();\n            if (state != State.STARTING) return;\n            micMuted = true;\n            audio.muteMic(true);\n'
mutant M4 PhoneACall.java MODES_REFUSED \
  'if (!mode) { end(PhoneBCall.EndReason.UNAVAILABLE); return; }' \
  'if (false) { end(PhoneBCall.EndReason.UNAVAILABLE); return; }'
mutant M5 LossRule.java LOSS_BOUNDARY \
  'LOSS_MILLIS = 15_000L;' \
  'LOSS_MILLIS = 30_000L;'
mutant M6 PhoneACall.java CONTROL_NO_RESET \
  $'    private boolean controlArrived() {\n        return state == State.ACTIVE;' \
  $'    private boolean controlArrived() {\n        loss.media();\n        return state == State.ACTIVE;'
mutant M7 PhoneACall.java DTMF_VALIDATION \
  "return (d >= '0' && d <= '9') || d == '*' || d == '#' || (d >= 'A' && d <= 'D');" \
  'return true;'
mutant M8 PhoneBCall.java MUTED_CONNECTED_60S \
  'if (muted) sendQuietly(new byte[silenceLength]);' \
  'if (muted) { }' \
  'LOST'
# M9-M12: a pending answer read as an ended leg (review finding RF-001).
mutant M9 PhoneACall.java PENDING_ANSWER \
  'if (answered && !legEnded()) {' \
  'if (upQuietly()) {'
mutant M10 PhoneACall.java PENDING_ANSWER \
  $'        if (!legEnded()) {\n            if (!hungUpConnected' \
  $'        if (upQuietly()) {\n            if (!hungUpConnected'
mutant M11 PhoneACall.java PENDING_ANSWER \
  'if (legEnded()) { end(PhoneBCall.EndReason.FAR_END); return; }' \
  'if (!upQuietly()) { end(PhoneBCall.EndReason.FAR_END); return; }'
mutant M12 PhoneACall.java PENDING_ANSWER \
  'if (!hungUpConnected && upQuietly()) {' \
  'if (false) {'
mutant C1 PhoneACall.java - \
  $'package com.nowhere.relay.call;\n' \
  $'package com.nowhere.relay.call;\n// mutation control: a comment changes nothing.\n'

if [ "$fails" -ne 0 ]; then echo "FAIL: $fails mutant(s) or control(s) failed" >&2; exit 1; fi
echo "ok: --mutate convicted M1-M12 by their named cases and the control C1 passed"
