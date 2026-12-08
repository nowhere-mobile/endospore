#!/usr/bin/env bash
# test-call-path-java.sh [--mutate] -- the call relay's call path without the network, run under javac
# (NWP-20261217-15; docs/call-relay.md 5.4, 5.6, 6.4, slice R5a in section 14).
#
# WHAT IT HOLDS. The package com.nowhere.relay.call (src/com/nowhere/relay/call/, java.lang and java.util only) is
# compiled UNCHANGED with tests/call-path/: CallPathCases, a LoopbackLink that joins a PhoneACall and a PhoneBCall in
# one process, a FakeAudio and a FakeCarrier that record every call in one ordered list, and a FakeClock. The cases:
# LOCAL_LOOPBACK, ACCEPT_ORDER, SCREENING_FALLBACK, MODES_REFUSED, MODE_READBACK, READBACK_TIMEOUT, MODE_WATCH,
# MODE_THROWS, REMOTE_MUTE, DTMF_VALIDATION, B_HANGUP, FAR_END, LOSS_BOUNDARY, GAP_SILENCE, MEDIA_RESETS,
# CONTROL_NO_RESET, TEARDOWN_SAFE, DELAYED_DISCONNECT, PENDING_ANSWER, AUDIO_DEATH, LOST_SEND_FAILURE,
# TERMINAL_IDEMPOTENCE, MUTED_CONNECTED_60S and MUTED_MEDIA_LOSS.
#
# THE MODE (6.4 as amended by R0, NWP-20261223-03): the accept asks for MODE_CALL_SCREENING and stays STARTING; each
# tick reads the mode back, and 4 mutes, then starts the downlink and the uplink; no 4 within 300 ms ends the call
# UNAVAILABLE. Every ACTIVE tick reads the mode first and ends the call when it is not 4 (or the read throws); the
# microphone stays muted until the carrier leg has ended.
#
# PINS (comments stripped, read from captured text) hold what the cases cannot see, in
# src/com/nowhere/relay/phonea/AndroidCallAudio.java and the manifest: requestScreeningMode calls
# setMode(AudioManager.MODE_CALL_SCREENING) and nothing else sets a mode there; mode() returns am.getMode();
# restoreMode sets MODE_NORMAL; startDownlink uses getCallDownlinkExtractionAudioRecord (mono) and startUplink
# getCallUplinkInjectionAudioTrack (stereo); MODE_CALL_REDIRECT appears nowhere in core/relay/app/src outside
# comments; the manifest holds MODIFY_AUDIO_SETTINGS. A failed pin prints "FAIL PINS: <what>".
#
# The files it reads, by name for ci/mutate-gate.sh: CallAudio.java, CarrierLeg.java, LossRule.java, MediaLink.java,
# PhoneACall.java and PhoneBCall.java (the call package), AndroidCallAudio.java and AndroidManifest.xml (the pins), and
# CallPathCases.java, FakeAudio.java, FakeCarrier.java, FakeClock.java and LoopbackLink.java (tests/call-path).
#
# NWP-20261223-04 (R5a, phone A's carrier leg) adds tests/call-path/CarrierWireCases.java on CarrierWire, the relay
# app's copy of the wire to the chooser's RelayCarrierHost: CARRIER_ENDED_LATCHES (ended against a later UP or
# PENDING), CARRIER_PENDING_CLEARS_UP, CARRIER_DISCONNECT_ENDS (endedOnDisconnect), CARRIER_DIGITS and WIRE_CODES:
# every code equals the chooser's core/chooser/src/com/nowhere/chooser/RelayCarrierWire.java, which this suite reads
# (CHOOSER_WIRE=<file> points it at another copy) and passes to the cases as -Dchooser.wire. ChooserCarrierLeg needs
# Android, so test-ring-race-java.sh's whole-source javac check covers it, not this suite.
#
# THE MEDIA LEG'S JAVA SIDE (NWP-20261223-05, docs/call-relay.md 5.2-5.6, slice R5b in section 14). RelayMediaCases
# runs RelayMediaLink (MediaLink over the NativeMedia plug) through a FakeNative pair that joins two links in one
# process, with knobs to deliver at once, hold and release a burst, drop, and report the path gone: CONTROL_ROUNDTRIP
# (the fixed codes as bytes, every EndReason, and a whole call: accept, both audio directions, mute, unmute, a digit,
# B's hang-up), DTMF_FILTER, MALFORMED_DROPPED, JITTER_BOUND (100 ms: the oldest frame goes), WRONG_SIZE, COPIES,
# CONTROL_BEFORE_AUDIO, NATIVE_THREADS, CLOSED_SENDS_THROW (and phone A ends LOST at 15 s with the microphone muted
# until the carrier ends), CLOSE_ONCE, FLOOD_CLOSES (the native close waits for the lane's pump: FakeNative refuses a
# call back into it from its own listener) and ATTACH_ONCE. The native binding itself (libwebrtc, JNI) is
# operator work on the build host and is not here.
#
# --mutate applies each mutant below to a copy of the package; each must apply exactly once, COMPILE, and fail its
# named case ("FAIL <CASE>:"). A mutant that does not apply or does not compile fails the suite: it is never a
# conviction. C1 changes only a comment and must pass.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-call-path-java.sh            # the cases and the pins
#   bash test-call-path-java.sh --mutate   # ... plus the mutants M1-M22, the pin mutants P1-P3 and L1-L11 and the control C1
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
SRC="$here/src/com/nowhere/relay/call"
ACA=src/com/nowhere/relay/phonea/AndroidCallAudio.java
CASES="$here/tests/call-path"
CHOOSER_WIRE="${CHOOSER_WIRE:-$here/../../chooser/src/com/nowhere/chooser/RelayCarrierWire.java}"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
for f in CallPathCases.java RelayMediaCases.java FakeNative.java; do
  [ -f "$CASES/$f" ] || { echo "FAIL: missing $CASES/$f" >&2; exit 2; }
done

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
  local c r
  rc=0
  for c in CallPathCases RelayMediaCases; do
    "$JAVA" -Djava.io.tmpdir="$W" -Dchooser.wire="$CHOOSER_WIRE" -cp "$d" "$c"; r=$?
    [ "$r" -eq 0 ] || rc=1
  done
  return "$rc"
}

# strip <file> -> the file with /* */ and // comments removed (Java), or <!-- --> (XML)
strip() {
  case "$1" in
    *.xml) perl -0pe 's{<!--.*?-->}{}gs' "$1" ;;
    *) perl -0pe 's{/\*.*?\*/}{}gs; s{(?<![:"])//[^\n]*}{}g' "$1" ;;
  esac
}

# body <text> <declaration> -> the body of the first method declared "<declaration>(...) {", whitespace folded
body() {
  D="$2" perl -0777 -ne 'if (/\b\Q$ENV{D}\E\s*\([^)]*\)\s*\{(.*?)\n    \}/s) { my $b = $1; $b =~ s/\s+/ /g; print $b }' <<<"$1"
}

# pins <app dir> -> 0 when every pin holds; each failure prints "FAIL PINS: <what>"
pins() {
  local app="$1" aca man all b rc=0 f srcall n
  aca="$app/$ACA"; man="$app/AndroidManifest.xml"
  for f in "$aca" "$man"; do [ -f "$f" ] || { echo "FAIL PINS: missing $f"; return 1; }; done
  all=$(strip "$aca")
  b=$(body "$all" 'void requestScreeningMode')
  n=$(grep -o 'setMode(' <<<"$b" | wc -l)
  [[ "$b" == *'am.setMode(AudioManager.MODE_CALL_SCREENING);'* ]] && [ "$n" -eq 1 ] || {
    echo "FAIL PINS: requestScreeningMode does not call exactly am.setMode(AudioManager.MODE_CALL_SCREENING): $b"; rc=1; }
  b=$(body "$all" 'int mode')
  [[ "$b" == *'return am.getMode();'* ]] || { echo "FAIL PINS: mode() does not return am.getMode(): $b"; rc=1; }
  b=$(body "$all" 'void restoreMode')
  [[ "$b" == *'am.setMode(AudioManager.MODE_NORMAL);'* ]] || {
    echo "FAIL PINS: restoreMode does not set AudioManager.MODE_NORMAL: $b"; rc=1; }
  b=$(body "$all" 'void startDownlink')
  [[ "$b" == *'am.getCallDownlinkExtractionAudioRecord('*'AudioFormat.CHANNEL_IN_MONO'* ]] || {
    echo "FAIL PINS: startDownlink does not use getCallDownlinkExtractionAudioRecord (mono)"; rc=1; }
  b=$(body "$all" 'void startUplink')
  [[ "$b" == *'am.getCallUplinkInjectionAudioTrack('*'AudioFormat.CHANNEL_OUT_STEREO'* ]] || {
    echo "FAIL PINS: startUplink does not use getCallUplinkInjectionAudioTrack (stereo)"; rc=1; }
  n=$(grep -o 'setMode(' <<<"$all" | wc -l)
  [ "$n" -eq 2 ] || { echo "FAIL PINS: AndroidCallAudio calls setMode $n times, want 2 (the request, the restore)"; rc=1; }
  srcall=""
  while IFS= read -r f; do srcall+=$(strip "$f"); srcall+=$'\n'; done < <(find "$app/src" -name '*.java' -type f | LC_ALL=C sort)
  [[ "$srcall" == *'class AndroidCallAudio'* ]] || { echo "FAIL PINS: control: the source scan did not read AndroidCallAudio"; rc=1; }
  [[ "$srcall" != *MODE_CALL_REDIRECT* ]] || { echo "FAIL PINS: MODE_CALL_REDIRECT appears in core/relay/app/src"; rc=1; }
  b=$(strip "$man")
  [[ "$b" == *'<uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS"/>'* ]] || {
    echo "FAIL PINS: the manifest does not declare android.permission.MODIFY_AUDIO_SETTINGS"; rc=1; }
  return "$rc"
}

[ -d "$SRC" ] || { echo "FAIL: the call package $SRC does not exist" >&2; exit 3; }
out=$(run "$SRC"); rc=$?
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then echo "FAIL: the call path cases (rc=$rc)" >&2; exit "$rc"; fi
echo "ok: the call path cases pass"
out=$(pins "$here"); rc=$?
if [ "$rc" -ne 0 ]; then printf '%s\n' "$out" >&2; echo "FAIL: the pins" >&2; exit 1; fi
echo "ok: the pins hold"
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
  'if (clock.nowMillis() - acceptedAt >= READBACK_MILLIS) end(PhoneBCall.EndReason.UNAVAILABLE);' \
  'if (false) end(PhoneBCall.EndReason.UNAVAILABLE);'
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
# M13-M18: the mode read back and watched (6.4 as amended by R0, NWP-20261223-03).
mutant M13 PhoneACall.java MODE_READBACK \
  'if (screening()) { startStreams(); return; }' \
  'if (true) { startStreams(); return; }'
mutant M14 PhoneACall.java READBACK_TIMEOUT \
  'READBACK_MILLIS = 300L;' \
  'READBACK_MILLIS = 3000L;'
mutant M15 PhoneACall.java READBACK_TIMEOUT \
  $'            modeSet = true;\n            audio.requestScreeningMode();\n' \
  $'            audio.requestScreeningMode();\n'
mutant M16 PhoneACall.java MODE_WATCH \
  $'        if (!screening()) { end(PhoneBCall.EndReason.UNAVAILABLE); return; }\n' \
  ''
mutant M17 PhoneACall.java MODE_WATCH \
  'if (!screening()) { end(PhoneBCall.EndReason.UNAVAILABLE); return; }' \
  'if (!screening()) { audio.muteMic(false); end(PhoneBCall.EndReason.UNAVAILABLE); return; }'
mutant M18 PhoneACall.java MODE_THROWS \
  $'            return audio.mode() == CallAudio.MODE_CALL_SCREENING;\n        } catch (RuntimeException e) {\n            return false;' \
  $'            return audio.mode() == CallAudio.MODE_CALL_SCREENING;\n        } catch (RuntimeException e) {\n            return true;'
# M19-M22 (NWP-20261223-04): the carrier leg's wire and state.
mutant M19 CarrierWire.java CARRIER_ENDED_LATCHES \
  $'            } else if (state == STATE_UP) {\n                if (!ended) up = true;' \
  $'            } else if (state == STATE_UP) {\n                ended = false;\n                up = true;'
mutant M20 CarrierWire.java CARRIER_DISCONNECT_ENDS \
  $'        public void endedOnDisconnect() {\n            ended = true;' \
  $'        public void endedOnDisconnect() {\n            ended = false;'
mutant M21 CarrierWire.java WIRE_CODES \
  'public static final int MSG_DTMF_STOP = 4;' \
  'public static final int MSG_DTMF_STOP = 5;'
mutant M22 CarrierWire.java CARRIER_PENDING_CLEARS_UP \
  $'            } else if (state == STATE_PENDING) {\n                up = false;\n            }' \
  $'            } else if (state == STATE_PENDING) {\n            }'
# L1-L11: RelayMediaLink, the media leg's Java side (NWP-20261223-05).
mutant L1 RelayMediaLink.java JITTER_BOUND \
  $'                frames.pollFirst();\n                late++;' \
  $'                frames.pollLast();\n                late++;'
mutant L2 RelayMediaLink.java JITTER_BOUND \
  'MAX_QUEUED_FRAMES = 5;' \
  'MAX_QUEUED_FRAMES = 50;'
mutant L3 RelayMediaLink.java JITTER_BOUND \
  'if (frame != null) deliverFrame(frame, a, b);' \
  'if (frame != null) { deliverFrame(frame, a, b); deliverOneFrame(); }'
mutant L4 RelayMediaLink.java CONTROL_ROUNDTRIP \
  'case HANGUP: return 4;' \
  'case HANGUP: return 3;'
mutant L5 RelayMediaLink.java CONTROL_ROUNDTRIP \
  'nativeMedia.sendData(new byte[] {TYPE_ENDED, endCode(reason)});' \
  'nativeMedia.sendData(new byte[] {TYPE_ENDED, (byte) reason.ordinal()});'
mutant L6 RelayMediaLink.java MALFORMED_DROPPED \
  'if (msg == null || msg.length != 2) return false;' \
  'if (msg == null) return false;'
mutant L7 RelayMediaLink.java CLOSED_SENDS_THROW \
  'if (closed) throw new IllegalStateException("the path is closed");' \
  'if (closed) return;'
mutant L8 RelayMediaLink.java CONTROL_BEFORE_AUDIO \
  $'        deliverControls();\n        deliverOneFrame();\n' \
  $'        deliverOneFrame();\n        deliverControls();\n'
mutant L9 RelayMediaLink.java FLOOD_CLOSES \
  'if (controls.size() >= MAX_QUEUED_CONTROLS) {' \
  'if (false) {'
mutant L10 RelayMediaLink.java FLOOD_CLOSES \
  'if (!nativeClosed) nativeClosePending = true;' \
  'if (!nativeClosed) { nativeClosed = true; nativeMedia.close(); }'
mutant L11 RelayMediaLink.java FLOOD_CLOSES \
  $'        closeNativeIfPending();\n        deliverControls();\n' \
  $'        deliverControls();\n'
mutant C1 PhoneACall.java - \
  $'package com.nowhere.relay.call;\n' \
  $'package com.nowhere.relay.call;\n// mutation control: a comment changes nothing.\n'

# pmutant <id> <file under the app> <old> <new>: replace <old> (exactly once) in a copy of the app's src and manifest;
# the pins must fail ("FAIL PINS:").
pmutant() {
  local id="$1" file="$2" old="$3" new="$4" m o r
  m=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  cp -R "$here/src" "$here/AndroidManifest.xml" "$m"/
  if ! O="$old" N="$new" perl -0777 -i -pe '$c += s/\Q$ENV{O}\E/$ENV{N}/g; END { exit($c == 1 ? 0 : 4) }' "$m/$file"; then
    echo "  FAIL $id: the mutation does not apply exactly once to $file" >&2; fails=$((fails + 1)); return
  fi
  o=$(pins "$m"); r=$?
  local line
  line=$(grep -m1 -F -- "FAIL PINS:" <<<"$o")
  if [ "$r" -ne 1 ] || [ -z "$line" ]; then
    echo "  FAIL $id: SURVIVED (no FAIL PINS)" >&2; printf '%s\n' "$o" >&2; fails=$((fails + 1)); return
  fi
  echo "  ok $id: CONVICTED by $line"
}

pmutant P1 "$ACA" \
  $'    @Override public void requestScreeningMode() {\n        try {\n            am.setMode(AudioManager.MODE_CALL_SCREENING);' \
  $'    @Override public void requestScreeningMode() {\n        try {\n            am.setMode(AudioManager.MODE_IN_CALL);'
pmutant P2 "$ACA" \
  $'        am.setMode(AudioManager.MODE_NORMAL);\n' \
  $'        am.setMode(AudioManager.MODE_CALL_REDIRECT);\n        am.setMode(AudioManager.MODE_NORMAL);\n'
pmutant P3 AndroidManifest.xml \
  $'  <uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS"/>\n' \
  ''

if [ "$fails" -ne 0 ]; then echo "FAIL: $fails mutant(s) or control(s) failed" >&2; exit 1; fi
echo "ok: --mutate convicted M1-M22 and L1-L11 by their named cases, P1-P3 by the pins, and the control C1 passed"
