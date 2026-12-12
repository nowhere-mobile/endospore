#!/usr/bin/env bash
# test-ring-race-java.sh [--mutate] -- phone B's ring side of the call relay, run under javac (NWP-20261217-13).
#
# WHY THIS IS COMMITTED. docs/call-relay.md R4 gives phone B a self-managed ConnectionService that rings for a call to
# the SIM in phone A. The race (first accept wins, 5.1; one call at a time, 8.4) lives in RingRace.java and the
# screen's words in RingText.java, both pure java.lang / java.util: tests/ring-race/RingRaceCases.java compiles them
# UNCHANGED and runs every case. The PINS check what the cases cannot see, with comments stripped first:
#   TelecomGuard       the manifest's RelayConnectionService is guarded by BIND_TELECOM_CONNECTION_SERVICE and holds
#                      the android.telecom.ConnectionService intent filter
#   RingActivityHidden RingActivity is exported=false, showWhenLocked and turnScreenOn, with no intent filter
#   ManifestShape      package com.nowhere.relay, no sharedUserId, the eleven permissions, nothing else exported
#   SelfManaged        the connection is PROPERTY_SELF_MANAGED with a VoIP audio mode and posts its full-screen ring in
#                      onShowIncomingCallUi; the PhoneAccount is CAPABILITY_SELF_MANAGED
#   NoCallLog          EXTRA_LOG_SELF_MANAGED_CALLS appears nowhere in core/relay/app/src (5.5: phone B logs no call)
#   NoLogLeak          no Log call in core/relay/app/src names a number, label or callId variable
#   CauseMap           TAKEN -> ANSWERED_ELSEWHERE, CANCELLED -> CANCELED, DECLINED -> REJECTED, REMOTE -> REMOTE
# THE IN-CALL SIDE (NWP-20261221-03, R5a phone B, docs/call-relay.md 5.4, 6.5): RingRaceCases also runs RingRace.remoteEnd
# (phone A ends an ACTIVE call: DISCONNECT, nothing sent back, REMOTE) and InCallText (the gate's mm:ss timer, the 12
# keys, Mute and Keypad live only with a PhoneBCall). tests/ring-race/InCallRoundTripCases.java drives the service's
# in-call doors with a fake MediaDoor and a recording MediaLink, src/com/nowhere/relay/call compiled UNCHANGED: the win
# accepts the PhoneBCall (ACCEPTED) and stamps inCallSince once, mute sends MUTE, a key sends DTMF, Hang up (the screen's
# or Telecom's) sends HANGUP and the RingSignal's sendEnd once, ended() disconnects REMOTE and ends the media FAR_END
# with no sendEnd, and with no door the win still activates and Hang up still ends. Its pins, with comments stripped:
#   InCallManifest     InCallActivity is exported=false, showWhenLocked, singleTop, excludeFromRecents, no intent filter;
#                      the app declares exactly the two activities (ManifestShape)
#   RingToInCall       RingActivity starts InCallActivity once, only when its own connection is current and ACTIVE
#   InCallTimer        InCallActivity's timer is InCallText.timer of (elapsedRealtime - inCallSince) / 1000
# NoLogLeak covers digit and key too.
# THE PUSH SIDE (NWP-20261220-17, docs/call-relay.md 4.3, R4b): tests/ring-race/PushLinkCases.java compiles PushLink.java
# and OpenReply.java (src/com/nowhere/relay/push, java.* only) UNCHANGED: the token, a MESSAGE only for the stored token
# and exactly 572 bytes, a NEW_ENDPOINT only as relayEndpointOK takes it, StateParse (NWP-20261227-13: "on <base64 blob>"
# registers on that blob, "on -" and a bare "on" register with none, "off" unregisters, a bad blob and anything else is
# NOTHING), BlobOk (THE BLOB nr1|<gateway token>|<stream secret>|<endpoint>, as NowherePush's parser reads it),
# GatewayToken (RELAY_PUSH's prior), RetrySchedule (the wait
# before StartReceiver asks RELAY_STATE again: 20 s, then 60 s, then stop), and RELAY-OPEN's reply read as RING, CANCEL
# or NONE. Its pins, with comments stripped:
#   PushReceivers      the manifest's StartReceiver (BOOT_COMPLETED, MY_PACKAGE_REPLACED) and PushReceiver (the four
#                      UnifiedPush connector actions) are exported with exactly those actions and no android:permission
#                      (the system and NowherePush send them; the token is PushReceiver's guard)
#   MessageFirst       PushReceiver's MESSAGE case refuses through PushLink.messageOk before its one RELAY_OPEN intent
#   ChooserPackage     every RELAY_* intent sets package com.nowhere.chooser; the hand-off names RelayHandoffReceiver,
#                      is foreground and ordered
#   StartOnlyOn        StartReceiver registers only in the REGISTER case of PushLink.stateParse, PushReceiver only in
#                      RELAY_PUSH's kept-differs branch
#   RegisterExtras     (NWP-20261227-13) REGISTER sends SHARED = the blob exactly when stateParse gave one (kept first)
#                      and EXPORT = true otherwise; unregister forgets the kept blob
#   SharedHandoff      a NEW_ENDPOINT with SHARED hands RELAY_PUSH (push = the blob, prior = the gateway token of the
#                      blob kept before) and only then; one with no SHARED keeps the RELAY_ENDPOINT hand-off
#   PushAnswer         RELAY_PUSH's answer: dropped when the app token changed, "own" unregisters, a kept blob that
#                      differs REGISTERs again with SHARED = kept
#   GateUser           both receivers return first in user 0 (inGateUser: no UserManager or the system user)
#   StartRetry         (NWP-20261226-02) an unknown RELAY_STATE answer (BUSY, ERR, none) is asked again: only stated()'s
#                      NOTHING branch stores the count + 1 and sets the one inexact ELAPSED_REALTIME alarm, through
#                      PushLink.retryDelayMs and only when it is >= 0; the alarm's intent is explicit to
#                      StartReceiver.class with the STATE_RETRY action, no extra, one request code, IMMUTABLE |
#                      UPDATE_CURRENT; no extra is read anywhere in StartReceiver; BOOT_COMPLETED and
#                      MY_PACKAGE_REPLACED reset the count and cancel the alarm before they ask, and REGISTER and
#                      UNREGISTER do the same before they act
#   Module             Android.bp's NowhereRelay module, and its header naming the operator's two staging edits
# NoLogLeak covers token, endpoint, ring, bytes and rvId too (string literals are stripped before the scan), and blob,
# prior, kept and sent (NWP-20261227-13).
# THE ANSWER AND HANG-UP VERBS (NWP-20261227-17, R5b phone B, docs/call-relay.md 5.1, 5.4, 6.3; flag off, no media door):
# tests/ring-race/ChooserSignalCases.java compiles ring/ChooserSignal.java and push/OutcomeWord.java UNCHANGED with the
# round trip below. O1: OutcomeWord over every relaySigOutcome class (phone A's "accepted" and every unknown word WAIT).
# O2: ChooserSignal with a fake hand-off, a fake main thread and clock, and fake doors: "sent" then "-", "-", "won"
# calls won once and starts the 1 s ACTIVE poll; "taken" calls taken; "none", no answer and a throwing hand-off cancel;
# the 30 s answer bound cancels once; ENDED while ACTIVE calls ended once; no poll after the end, a local hang-up, a
# replacing call or a state change elsewhere. O3: sendEnd hands RELAY_HANGUP exactly once per call. O4: the real
# RelayConnectionService with no media door: the win activates, Hang up ends LOCAL and hands RELAY_HANGUP once,
# "none" ends CANCELED, "taken" ANSWERED_ELSEWHERE, phone A's "ended" REMOTE. Its pins, with comments stripped:
#   SignalInstall      PushReceiver's RING case calls installSignal before RelayConnectionService.ring; installSignal
#                      calls setSignal once, guarded, with one ChooserSignal; no source but the service names setMedia
#   RelayWire          ACTION_ACCEPT/OUTCOME/HANGUP are THE WIRE's com.nowhere.chooser.action.RELAY_* strings, the
#                      extra is "call", and the hand-off is one explicit chooser intent through PushReceiver.handoff
# (ChooserSignal sits in the ring package, not push: it reads RelayConnectionService.RACE, which is package-private.)
# THE ROUND TRIP compiles RelayConnectionService.java UNCHANGED against tests/ring-race/stubs (stubs/README) and runs
# tests/ring-race/ExtrasRoundTripCases.java: the extras ring() hands addNewIncomingCall, passed through as
# ConnectionRequest.getExtras() the way Telecom does, must yield the ringing RelayConnection; the failure callback must
# free the ring. (Review RF-001: the token sat nested under EXTRA_INCOMING_CALL_EXTRAS, so every ring failed.)
# Then every core/relay/app/src .java goes through javac with no Android classpath, as core/chooser/
# test-chooser-javac-whole.sh does the chooser: the Android types are missing, so javac always exits non-zero; the
# verdict is that no diagnostic of the FATAL keys below is reported, and a control proves javac ran over the app.
# What it cannot catch: a wrong framework type or method. That is the compile against the framework on the build host,
# which comes with the later module slice.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS.
#
#   bash test-ring-race-java.sh            # the cases, the pins and the whole-source javac check
#   bash test-ring-race-java.sh --mutate   # ... plus broken copies that must each FAIL, naming the assertion
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
APP="$here"
CASES="$APP/tests/ring-race/RingRaceCases.java"
RT_CASES="$APP/tests/ring-race/ExtrasRoundTripCases.java"
IC_CASES="$APP/tests/ring-race/InCallRoundTripCases.java"
PL_CASES="$APP/tests/ring-race/PushLinkCases.java"
CS_CASES="$APP/tests/ring-race/ChooserSignalCases.java"
STUBS="$APP/tests/ring-race/stubs"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip: install a JDK or run it on the" \
       "build VM." >&2
  exit 2
fi
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
command -v perl >/dev/null 2>&1 || { echo "FAIL: this suite needs perl for its pins and mutants" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FAIL: this suite needs python3 to read the manifest" >&2; exit 2; }
for f in "$CASES" "$RT_CASES" "$IC_CASES" "$PL_CASES" "$CS_CASES" "$STUBS/android/telecom/TelecomManager.java"; do
  [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 2; }
done

PKG=src/com/nowhere/relay/ring
PUSH=src/com/nowhere/relay/push
CALL=src/com/nowhere/relay/call

# strip <file> -> the file with /* */ and // comments removed (Java), or <!-- --> (XML)
strip() {
  case "$1" in
    *.xml) perl -0pe 's{<!--.*?-->}{}gs' "$1" ;;
    *) perl -0pe 's{/\*.*?\*/}{}gs; s{(?<![:"])//[^\n]*}{}g' "$1" ;;
  esac
}

# cases <app dir> -> compiles RingRace.java + RingText.java + InCallText.java from it with the cases, runs them; 0 all passed
cases() {
  local app="$1" out rc
  out=$(mktemp -d -p "$W") || return 2
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -parameters -nowarn -encoding UTF-8 -d "$out" \
      "$app/$PKG/RingRace.java" "$app/$PKG/RingText.java" "$app/$PKG/InCallText.java" "$CASES" 2>&1; then
    echo "  COMPILE FAILED (infrastructure, not a verdict)"; rm -rf "$out"; return 2
  fi
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$out" RingRaceCases
  rc=$?
  rm -rf "$out"
  return "$rc"
}

# pushcases <app dir> -> compiles PushLink.java + OpenReply.java from it, UNCHANGED, with PushLinkCases, runs them; 0 all
# passed
pushcases() {
  local app="$1" out rc
  out=$(mktemp -d -p "$W") || return 2
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$out" \
      "$app/$PUSH/PushLink.java" "$app/$PUSH/OpenReply.java" "$PL_CASES" 2>&1; then
    echo "  COMPILE FAILED (infrastructure, not a verdict)"; rm -rf "$out"; return 2
  fi
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$out" PushLinkCases
  rc=$?
  rm -rf "$out"
  return "$rc"
}

# roundtrip <app dir> -> compiles RelayConnectionService.java + RingRace.java + ChooserSignal.java, push/OutcomeWord.java
# and src/com/nowhere/relay/call from it, UNCHANGED, against the stand-ins in tests/ring-race/stubs (the Android types
# they use, and RelayConnection / RelayPhoneAccount), runs ExtrasRoundTripCases, InCallRoundTripCases and
# ChooserSignalCases, each in its own JVM; 0 all passed
roundtrip() {
  local app="$1" out rc=0 args
  out=$(mktemp -d -p "$W") || return 2
  args=$(mktemp -p "$W") || return 2
  { printf '%s\n' "$app/$PKG/RelayConnectionService.java" "$app/$PKG/RingRace.java" "$app/$PKG/ChooserSignal.java" \
      "$app/$PUSH/OutcomeWord.java" "$RT_CASES" "$IC_CASES" "$CS_CASES"
    find "$app/$CALL" -name '*.java' -type f | LC_ALL=C sort
    find "$STUBS" -name '*.java' -type f | LC_ALL=C sort; } > "$args"
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$out" @"$args" 2>&1; then
    echo "  COMPILE FAILED (infrastructure, not a verdict)"; rm -rf "$out" "$args"; return 2
  fi
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$out" com.nowhere.relay.ring.ExtrasRoundTripCases || rc=1
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$out" com.nowhere.relay.ring.InCallRoundTripCases || rc=1
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$out" com.nowhere.relay.ring.ChooserSignalCases || rc=1
  rm -rf "$out" "$args"
  return "$rc"
}

# pins <app dir> -> 0 all hold; each failure prints "PIN <name> ..."
pins() {
  local app="$1" man src f rc=0 conn acct svc all j leaks mx ring incall
  man="$app/AndroidManifest.xml"; src="$app/src"
  for f in "$man" "$app/$PKG/RelayConnection.java" "$app/$PKG/RelayPhoneAccount.java" \
           "$app/$PKG/RelayConnectionService.java" "$app/$PKG/RingActivity.java" "$app/$PKG/InCallActivity.java" \
           "$app/$PKG/InCallText.java"; do
    [ -f "$f" ] || { echo "PIN Files missing $f"; return 1; }
  done

  # TelecomGuard, RingActivityHidden, ManifestShape: the manifest read as XML by python's parser.
  mx=$(mktemp -p "$W") || return 2
  strip "$man" > "$mx" || return 2
  python3 -I - "$mx" <<'PY' || rc=1
import sys, xml.etree.ElementTree as ET
A = "{http://schemas.android.com/apk/res/android}"
root = ET.parse(sys.argv[1]).getroot()
bad = 0
def pin(name, ok, why):
    global bad
    if not ok:
        print("PIN %s %s" % (name, why)); bad = 1
app = root.find("application")
kids = list(app) if app is not None else []
svcs = [s for s in kids if s.tag == "service" and s.get(A + "name") == ".ring.RelayConnectionService"]
pin("TelecomGuard", len(svcs) == 1, "RelayConnectionService is not declared exactly once")
if len(svcs) == 1:
    s = svcs[0]
    pin("TelecomGuard", s.get(A + "permission") == "android.permission.BIND_TELECOM_CONNECTION_SERVICE",
        "RelayConnectionService is not guarded by android.permission.BIND_TELECOM_CONNECTION_SERVICE")
    acts = [a.get(A + "name") for f in s.findall("intent-filter") for a in f.findall("action")]
    pin("TelecomGuard", acts == ["android.telecom.ConnectionService"],
        "RelayConnectionService's intent filter is not exactly android.telecom.ConnectionService: %r" % acts)
ras = [a for a in kids if a.tag == "activity" and a.get(A + "name") == ".ring.RingActivity"]
pin("RingActivityHidden", len(ras) == 1, "RingActivity is not declared exactly once")
if len(ras) == 1:
    a = ras[0]
    pin("RingActivityHidden", a.get(A + "exported") == "false", "RingActivity is not exported=false")
    pin("RingActivityHidden", a.get(A + "showWhenLocked") == "true" and a.get(A + "turnScreenOn") == "true",
        "RingActivity is not showWhenLocked and turnScreenOn")
    pin("RingActivityHidden", not a.findall("intent-filter"), "RingActivity has an intent filter")
ics = [a for a in kids if a.tag == "activity" and a.get(A + "name") == ".ring.InCallActivity"]
pin("InCallManifest", len(ics) == 1, "InCallActivity is not declared exactly once")
if len(ics) == 1:
    a = ics[0]
    pin("InCallManifest", a.get(A + "exported") == "false", "InCallActivity is not exported=false")
    pin("InCallManifest", a.get(A + "showWhenLocked") == "true", "InCallActivity is not showWhenLocked")
    pin("InCallManifest", a.get(A + "launchMode") == "singleTop" and a.get(A + "excludeFromRecents") == "true",
        "InCallActivity is not singleTop and excludeFromRecents")
    pin("InCallManifest", not a.findall("intent-filter"), "InCallActivity has an intent filter")
acts = sorted(a.get(A + "name") for a in kids if a.tag == "activity")
pin("ManifestShape", acts == [".ring.InCallActivity", ".ring.RingActivity"],
    "the activities are not exactly RingActivity and InCallActivity: %r" % acts)
pin("ManifestShape", root.get("package") == "com.nowhere.relay", "the package is not com.nowhere.relay")
pin("ManifestShape", root.get(A + "sharedUserId") is None, "the manifest sets a sharedUserId")
want = {"android.permission." + p for p in ("CALL_AUDIO_INTERCEPTION", "MODIFY_AUDIO_SETTINGS", "RECORD_AUDIO",
        "INTERNET", "MANAGE_OWN_CALLS", "FOREGROUND_SERVICE", "FOREGROUND_SERVICE_PHONE_CALL", "USE_FULL_SCREEN_INTENT",
        "POST_NOTIFICATIONS", "RECEIVE_BOOT_COMPLETED")} | {"com.nowhere.chooser.permission.RELAY"}
have = {u.get(A + "name") for u in root.findall("uses-permission")}
pin("ManifestShape", have == want, "the permissions differ: missing %s, extra %s" % (sorted(want - have), sorted(have - want)))
RECEIVERS = {".push.StartReceiver": ["android.intent.action.BOOT_COMPLETED", "android.intent.action.MY_PACKAGE_REPLACED"],
             ".push.PushReceiver": ["org.unifiedpush.android.connector." + a
                                    for a in ("NEW_ENDPOINT", "MESSAGE", "UNREGISTERED", "REGISTRATION_FAILED")]}
exported = [c.get(A + "name") for c in kids
            if (c.get(A + "exported") == "true" or c.findall("intent-filter"))
            and c.get(A + "name") not in {".ring.RelayConnectionService"} | set(RECEIVERS)]
pin("ManifestShape", not exported, "another component is exported or has an intent filter: %r" % exported)
for name, want_acts in RECEIVERS.items():
    rs = [c for c in kids if c.get(A + "name") == name]
    pin("PushReceivers", len(rs) == 1 and rs[0].tag == "receiver", "%s is not declared exactly once as a receiver" % name)
    if len(rs) == 1:
        r = rs[0]
        pin("PushReceivers", r.get(A + "exported") == "true", "%s is not exported=true" % name)
        pin("PushReceivers", r.get(A + "permission") is None,
            "%s requires a sender permission its senders (the system, NowherePush) do not hold" % name)
        acts = [a.get(A + "name") for f in r.findall("intent-filter") for a in f.findall("action")]
        pin("PushReceivers", acts == want_acts, "%s's actions are not exactly %r: %r" % (name, want_acts, acts))
sys.exit(bad)
PY
  rm -f "$mx"

  # SelfManaged
  conn=$(strip "$app/$PKG/RelayConnection.java")
  acct=$(strip "$app/$PKG/RelayPhoneAccount.java")
  [[ "$conn" == *'setConnectionProperties(PROPERTY_SELF_MANAGED);'* ]] || {
    echo "PIN SelfManaged RelayConnection does not setConnectionProperties(PROPERTY_SELF_MANAGED)"; rc=1; }
  [[ "$conn" == *'setAudioModeIsVoip(true);'* ]] || { echo "PIN SelfManaged RelayConnection does not setAudioModeIsVoip(true)"; rc=1; }
  [[ "$conn" == *'@Override public void onShowIncomingCallUi() {'*'.setFullScreenIntent(pi, true)'* ]] || {
    echo "PIN SelfManaged RelayConnection.onShowIncomingCallUi does not post the full-screen notification"; rc=1; }
  [[ "$acct" == *'.setCapabilities(PhoneAccount.CAPABILITY_SELF_MANAGED)'* ]] || {
    echo "PIN SelfManaged the PhoneAccount is not exactly CAPABILITY_SELF_MANAGED"; rc=1; }

  # NoCallLog and NoLogLeak, over every source file under src
  all=""
  while IFS= read -r j; do all+=$(strip "$j"); all+=$'\n'; done < <(find "$src" -name '*.java' -type f | LC_ALL=C sort)
  [[ "$all" != *EXTRA_LOG_SELF_MANAGED_CALLS* ]] || {
    echo "PIN NoCallLog EXTRA_LOG_SELF_MANAGED_CALLS appears in core/relay/app/src: phone B would write a call-log row"; rc=1; }
  leaks=$(printf '%s' "$all" | perl -0ne 'while (/\bLog\s*\.\s*[a-z]+\s*\(((?:[^();]|\([^();]*\))*)\)\s*;/g) {
      my $a = $1; $a =~ s/\s+/ /g; (my $v = $a) =~ s/"(?:[^"\\]|\\.)*"//g;
      print "$a\n" if $v =~ /\b(?:number|label|callId|num|lbl|token|stored|endpoint|ep|ring|bytes|rvId|digit|key|blob|prior|kept|sent)\b/ }')
  [ -z "$leaks" ] || { echo "PIN NoLogLeak a Log call names a number, label, call id, token, endpoint, ring, rvId, digit or blob: $leaks"; rc=1; }
  [ "$(printf '%s' "$all" | grep -cE '\bLog\s*\.\s*[a-z]+\s*\(')" -gt 0 ] || {
    echo "PIN NoLogLeak control: no Log call found at all, the scan read nothing"; rc=1; }

  # SignalInstall (NWP-20261227-17): no file but RelayConnectionService names setMedia: no media door is installed.
  j=$(find "$src" -name '*.java' -type f ! -name RelayConnectionService.java -exec grep -l 'setMedia' {} + | LC_ALL=C sort)
  [ -z "$j" ] || { echo "PIN SignalInstall setMedia is named outside RelayConnectionService: $j"; rc=1; }

  # CauseMap
  svc=$(strip "$app/$PKG/RelayConnectionService.java")
  [[ "$svc" == *'case ANSWERED_ELSEWHERE: return DisconnectCause.ANSWERED_ELSEWHERE;'* \
     && "$svc" == *'case CANCELED: return DisconnectCause.CANCELED;'* \
     && "$svc" == *'case REJECTED: return DisconnectCause.REJECTED;'* \
     && "$svc" == *'case REMOTE: return DisconnectCause.REMOTE;'* ]] || {
    echo "PIN CauseMap disconnectCode does not map ANSWERED_ELSEWHERE, CANCELED, REJECTED and REMOTE to Telecom's own"; rc=1; }

  # RingToInCall, InCallTimer: whitespace folded to one space.
  ring=$(strip "$app/$PKG/RingActivity.java" | tr -s ' \n\t' '   ')
  incall=$(strip "$app/$PKG/InCallActivity.java" | tr -s ' \n\t' '   ')
  [[ "$ring" == *'private boolean nowActive() { RelayConnection c = conn; return c != null && c == RelayConnectionService.current() && RelayConnectionService.RACE.stateOf(c.callId) == RingRace.State.ACTIVE; }'* \
     && "$ring" == *'private void repaint() { if (nowActive()) { startActivity(new Intent(this, InCallActivity.class)); finish(); return; }'* \
     && "$(printf '%s' "$ring" | grep -o 'InCallActivity\.class' | wc -l)" -eq 1 ]] || {
    echo "PIN RingToInCall RingActivity does not start InCallActivity once, only for its own current ACTIVE connection"; rc=1; }
  [[ "$incall" == *'long since = RelayConnectionService.inCallSince(); timerView.setText(InCallText.timer((SystemClock.elapsedRealtime() - since) / 1000));'* \
     && "$incall" == *'return RelayConnectionService.RACE.stateOf(c.callId) == RingRace.State.ACTIVE;'* ]] || {
    echo "PIN InCallTimer InCallActivity's timer is not InCallText.timer((elapsedRealtime - inCallSince) / 1000) for an ACTIVE call"; rc=1; }

  pushpins "$app" || rc=1
  return "$rc"
}

# pushpins <app dir> -> MessageFirst, ChooserPackage, StartOnlyOn, RegisterExtras, SharedHandoff, PushAnswer, StartRetry,
# GateUser and Module; 0 all hold
pushpins() {
  local app="$1" f pr sr bp
  for f in "$app/$PUSH/PushReceiver.java" "$app/$PUSH/StartReceiver.java" "$app/Android.bp"; do
    [ -f "$f" ] || { echo "PIN Files missing $f"; return 1; }
  done
  pr=$(mktemp -p "$W") || return 2; sr=$(mktemp -p "$W") || return 2; bp=$(mktemp -p "$W") || return 2
  strip "$app/$PUSH/PushReceiver.java" > "$pr"; strip "$app/$PUSH/StartReceiver.java" > "$sr"
  # Android.bp: its whole-line // comments dropped (strip() would eat the /**/ of its glob); the header is read whole below.
  perl -pe 's{^\s*//.*\n}{}' "$app/Android.bp" > "$bp"
  python3 -I - "$pr" "$sr" "$bp" "$app/Android.bp" <<'PY2'
import re, sys
pr, sr, bp, hdr = (open(p, encoding="utf-8").read() for p in sys.argv[1:5])
bad = 0
def pin(name, ok, why):
    global bad
    if not ok:
        print("PIN %s %s" % (name, why)); bad = 1
ws = lambda s: re.sub(r"\s+", " ", s)
pr1, sr1, bp1 = ws(pr), ws(sr), ws(bp)

# MessageFirst
m = re.search(r"case UP_MESSAGE: \{(.*?)\n            \}", pr, re.S)
body = ws(m.group(1)) if m else ""
chk = body.find("if (!PushLink.messageOk(stored, token, bytes)) { Log.w(TAG, \"message refused\"); return; }")
opn = body.find("new Intent(ACTION_OPEN)")
pin("MessageFirst", m is not None and 0 <= chk < opn,
    "PushReceiver's MESSAGE case does not refuse through PushLink.messageOk before its RELAY_OPEN intent")
pin("MessageFirst", pr1.count("new Intent(ACTION_OPEN)") == 1, "PushReceiver does not build exactly one RELAY_OPEN intent")
pin("MessageFirst", "storedToken(app)" in pr1 and "intent.getStringExtra(UP_TOKEN)" in pr1,
    "PushReceiver does not compare the broadcast's token with the stored one")

# ChooserPackage
for k, v in (("CHOOSER", "com.nowhere.chooser"), ("HANDOFF", "com.nowhere.chooser.RelayHandoffReceiver"),
             ("ACTION_STATE", "com.nowhere.chooser.action.RELAY_STATE"),
             ("ACTION_OPEN", "com.nowhere.chooser.action.RELAY_OPEN"),
             ("ACTION_ENDPOINT", "com.nowhere.chooser.action.RELAY_ENDPOINT"), ("DISTRIBUTOR", "com.nowhere.push")):
    pin("ChooserPackage", ('static final String %s = "%s";' % (k, v)) in pr1, "PushReceiver.%s is not %s" % (k, v))
both = pr1 + "\n" + sr1
for a in ("ACTION_STATE", "ACTION_OPEN", "ACTION_ENDPOINT"):
    made = re.findall(r"new Intent\((?:PushReceiver\.)?%s\)(\.setPackage\((?:PushReceiver\.)?CHOOSER\))?" % a, both)
    pin("ChooserPackage", made and all(made), "a %s intent does not set package com.nowhere.chooser" % a)
pin("ChooserPackage", "i.setComponent(new ComponentName(CHOOSER, HANDOFF));" in pr1
    and "i.addFlags(Intent.FLAG_RECEIVER_FOREGROUND);" in pr1
    and "app.sendOrderedBroadcast(i, null, done, null," in pr1,
    "handoff does not send an ordered, foreground broadcast to RelayHandoffReceiver")
pin("ChooserPackage", pr1.count("sendOrderedBroadcast(") == 1 and sr1.count("sendOrderedBroadcast(") == 0
    and "PushReceiver.handoff(app, new Intent(PushReceiver.ACTION_STATE)" in sr1,
    "a hand-off does not go through PushReceiver.handoff")

# StartOnlyOn
pin("StartOnlyOn", re.search(r"PushLink\.State st = PushLink\.stateParse\(data\); switch \(st\.act\) \{ case REGISTER: "
                             r"clearRetry\(app\); register\(app, st\.blob\); "
                             r"return; case UNREGISTER: clearRetry\(app\); unregister\(app\); return; default: \{", sr1)
    is not None,
    "StartReceiver does not register only in PushLink.stateParse's REGISTER case")
pin("StartOnlyOn", len(re.findall(r"\bregister\(app,", sr1)) == 1 and sr1.count("tokenForRegister(") == 1
    and sr1.count("UP_REGISTER") == 1 and len(re.findall(r"\bregister\(app,", pr1)) == 1,
    "StartReceiver registers from more than stated(), or PushReceiver from more than RELAY_PUSH's kept-differs branch")

# RegisterExtras (NWP-20261227-13): SHARED exactly when stateParse gave a blob (kept first), EXPORT otherwise.
rg = re.search(r"static void register\(Context app, String blob\) \{(.*?)\} static void unregister", sr1)
rg1 = rg.group(1) if rg else ""
pin("RegisterExtras", rg is not None, "StartReceiver.register(Context, String blob) is not followed by unregister")
pin("RegisterExtras", "if (blob != null) i.putExtra(PushReceiver.UP_SHARED, blob); "
    "else i.putExtra(PushReceiver.UP_EXPORT, true); app.sendBroadcast(i);" in rg1,
    "register does not send SHARED = blob exactly when it has one and EXPORT = true otherwise")
pin("RegisterExtras", 0 <= rg1.find("if (blob != null && !PushReceiver.keepBlob(app, blob)) {")
    < rg1.find("app.sendBroadcast(i);"), "register does not keep the blob before it sends SHARED")
pin("RegisterExtras", sr1.count("UP_SHARED") == 1 and sr1.count("UP_EXPORT") == 1
    and 'static final String UP_SHARED = "com.nowhere.push.extra.SHARED";' in pr1
    and 'static final String UP_EXPORT = "com.nowhere.push.extra.EXPORT";' in pr1,
    "SHARED or EXPORT is sent from somewhere else, or its name is not com.nowhere.push.extra.*")
un = re.search(r"static void unregister\(Context app\) \{(.*?)\}", sr1)
pin("RegisterExtras", un is not None and un.group(1).strip().startswith("PushReceiver.forgetBlob(app);"),
    "unregister does not forget the kept blob first, token or none")

# SharedHandoff: NEW_ENDPOINT with SHARED -> RELAY_PUSH (push = blob, prior from the blob kept before); none -> the old
# RELAY_ENDPOINT hand-off.
m = re.search(r"case UP_NEW_ENDPOINT: \{(.*?)\n            \}", pr, re.S)
ne = ws(m.group(1)) if m else ""
want_sh = ('if (intent.hasExtra(UP_SHARED)) { final String blob = intent.getStringExtra(UP_SHARED); '
           'if (!PushLink.tokenMatches(stored, token) || !PushLink.blobOk(blob)) { Log.w(TAG, "shared endpoint refused"); '
           'return; } String prior = PushLink.gatewayToken(keptBlob(app)); if (!keepBlob(app, blob)) { '
           'Log.w(TAG, "shared endpoint not kept"); return; } handoff(app, new Intent(ACTION_PUSH).setPackage(CHOOSER)'
           '.putExtra(EXTRA_PUSH, blob) .putExtra(EXTRA_PRIOR, prior), goAsync(), data -> pushed(app, stored, blob, data)); '
           'return; }')
pin("SharedHandoff", ne.strip().startswith(want_sh),
    "NEW_ENDPOINT does not hand RELAY_PUSH (push = blob, prior = the kept blob's gateway token) only when SHARED is present")
pin("SharedHandoff", ne.find("PushLink.endpointOk(stored, token, endpoint)") > ne.find(want_sh) >= 0
    and pr1.count("new Intent(ACTION_PUSH)") == 1 and pr1.count("new Intent(ACTION_ENDPOINT)") == 2,
    "the RELAY_ENDPOINT hand-off is not what is left for a NEW_ENDPOINT with no SHARED")
for k, v in (("ACTION_PUSH", "com.nowhere.chooser.action.RELAY_PUSH"), ("EXTRA_PUSH", "push"), ("EXTRA_PRIOR", "prior")):
    pin("SharedHandoff", ('static final String %s = "%s";' % (k, v)) in pr1, "PushReceiver.%s is not %s" % (k, v))

# PushAnswer: RELAY_PUSH's result. A stale token drops it; own unregisters; a kept blob that differs re-registers on it.
pa = re.search(r"static void pushed\(Context app, String sent, String blob, String data\) \{(.*?)\} private static", pr1)
pa1 = pa.group(1) if pa else ""
pin("PushAnswer", pa1.strip().startswith("if (!PushLink.tokenMatches(storedToken(app), sent)) {"),
    "RELAY_PUSH's answer is not dropped first when the app token changed since the hand-in")
pin("PushAnswer", 'if ("own".equals(data)) { StartReceiver.unregister(app);' in pa1,
    "the own answer does not unregister")
pin("PushAnswer", "String kept = PushLink.decodeBlob(data); if (kept == null) {" in pa1
    and "if (kept.equals(blob)) {" in pa1 and "StartReceiver.register(app, kept);" in pa1
    and pa1.find("if (kept.equals(blob)) {") < pa1.find("StartReceiver.register(app, kept);"),
    "a kept blob that differs from the one handed in does not REGISTER again with SHARED = kept")

# StartRetry: the default branch is the rest of stated()'s switch, up to the method's end.
m = re.search(r"static void stated\(Context app, String data\) \{ PushLink\.State st = PushLink\.stateParse\(data\); switch \(st\.act\) \{ (.*?) default: \{(.*?)\} \} \} ",
              sr1)
cases_, dflt = (m.group(1), m.group(2)) if m else ("", "")
pin("StartRetry", m is not None, "StartReceiver.stated() is not a switch on PushLink.stateParse with a default block")
pin("StartRetry", cases_ == "case REGISTER: clearRetry(app); register(app, st.blob); return; "
                           "case UNREGISTER: clearRetry(app); unregister(app); return;",
    "REGISTER and UNREGISTER do not each clear the count and cancel the retry, then act, and nothing else: %r" % cases_)
want_d = ("SharedPreferences p = prefs(app); int asked = p.getInt(KEY_ASKED, 0); if (asked < Integer.MAX_VALUE) asked++; "
          "p.edit().putInt(KEY_ASKED, asked).commit(); long delay = PushLink.retryDelayMs(asked); if (delay < 0) {")
pin("StartRetry", dflt.strip().startswith(want_d),
    "the NOTHING branch does not store the asked count + 1 and take its wait from PushLink.retryDelayMs, stopping below 0")
alarm = "am.set(AlarmManager.ELAPSED_REALTIME, SystemClock.elapsedRealtime() + delay, retryIntent(app));"
pin("StartRetry", alarm in dflt and dflt.find("if (delay < 0) {") < dflt.find(alarm),
    "the NOTHING branch does not set the inexact ELAPSED_REALTIME retry alarm after the stop check")
sets = re.findall(r"\.set[A-Za-z]*\(\s*AlarmManager\.", sr1)
pin("StartRetry", len(sets) == 1 and sr1.count("retryDelayMs(") == 1 and dflt.count("retryDelayMs(") == 1
    and not re.search(r"\.set[A-Za-z]*\(\s*AlarmManager\.", cases_ + pr1),
    "an alarm is set outside stated()'s NOTHING branch, or the wait does not come from PushLink.retryDelayMs alone")
pin("StartRetry", 'static final String ACTION_RETRY = "com.nowhere.relay.action.STATE_RETRY";' in sr1
    and "private static final int RETRY_REQUEST = 1;" in sr1, "the retry action or its fixed request code changed")
ri = re.search(r"private static PendingIntent retryIntent\(Context app\) \{(.*?)\}", sr1)
pin("StartRetry", ri is not None and ri.group(1).strip() ==
    "Intent i = new Intent(app, StartReceiver.class).setAction(ACTION_RETRY); return PendingIntent.getBroadcast(app, "
    "RETRY_REQUEST, i, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);",
    "the retry intent is not explicit to StartReceiver.class with the retry action, no extra, IMMUTABLE | UPDATE_CURRENT")
pin("StartRetry", sr1.count("StartReceiver.class") == 1 and sr1.count("ACTION_RETRY") == 3,
    "the retry action or StartReceiver.class is used outside the retry intent and onReceive's check")
pin("StartRetry", not re.search(r"\.(?:get[A-Za-z]*Extras?|hasExtra|getExtras)\s*\(", sr1),
    "StartReceiver reads an intent extra: the retry count must live only in its own preferences")
cr = re.search(r"private static void clearRetry\(Context app\) \{(.*?)\} private", sr1)
pin("StartRetry", cr is not None and cr.group(1).strip() ==
    "prefs(app).edit().putInt(KEY_ASKED, 0).commit(); AlarmManager am = app.getSystemService(AlarmManager.class); "
    "if (am != null) am.cancel(retryIntent(app));",
    "clearRetry does not reset the asked count to 0 and cancel the retry alarm")
pin("StartRetry", "String action = intent.getAction(); final Context app = ctx.getApplicationContext(); "
    "if (Intent.ACTION_BOOT_COMPLETED.equals(action) || Intent.ACTION_MY_PACKAGE_REPLACED.equals(action)) "
    "{ clearRetry(app); } else if (!ACTION_RETRY.equals(action)) { return; } "
    "PushReceiver.handoff(app, new Intent(PushReceiver.ACTION_STATE)" in sr1,
    "BOOT_COMPLETED and MY_PACKAGE_REPLACED do not reset the count before they ask, or the retry action does not ask")
pin("StartRetry", sr1.count("clearRetry(app)") == 3 and sr1.count("KEY_ASKED") == 4,
    "the asked count is reset or written somewhere else")

# SignalInstall (NWP-20261227-17): one ChooserSignal, installed before the first ring is shown; no media door.
pin("SignalInstall", pr1.count("RelayConnectionService.setSignal(") == 1
    and "static void installSignal(Context app) { if (sSignal != null) return; sSignal = new ChooserSignal("
        "chooserHandoff(app), ChooserSignal.mainScheduler(), ChooserSignal.service()); "
        "RelayConnectionService.setSignal(sSignal); }" in pr1,
    "PushReceiver does not install one ChooserSignal through a single guarded setSignal call")
pin("SignalInstall", pr1.count("installSignal(app)") == 1
    and "case RING: installSignal(app); RelayConnectionService.ring(app, r.callId, r.number, r.label); return;" in pr1,
    "PushReceiver's RING case does not install the signal before it rings")
pin("SignalInstall", "setMedia" not in pr1, "PushReceiver calls setMedia: the media door is the JNI binding's")

# RelayWire (NWP-20261227-17): the three chooser actions of THE WIRE, explicit, with the call id in "call".
for k, v in (("ACTION_ACCEPT", "com.nowhere.chooser.action.RELAY_ACCEPT"),
             ("ACTION_OUTCOME", "com.nowhere.chooser.action.RELAY_OUTCOME"),
             ("ACTION_HANGUP", "com.nowhere.chooser.action.RELAY_HANGUP"), ("EXTRA_CALL", "call")):
    pin("RelayWire", ('static final String %s = "%s";' % (k, v)) in pr1, "PushReceiver.%s is not %s" % (k, v))
pin("RelayWire", "switch (verb) { case ACCEPT: return ACTION_ACCEPT; case OUTCOME: return ACTION_OUTCOME; "
    "default: return ACTION_HANGUP; }" in pr1, "actionOf does not map ACCEPT, OUTCOME and HANGUP to their actions")
pin("RelayWire", "return (verb, callId, reply) -> handoff(app, new Intent(actionOf(verb)).setPackage(CHOOSER)"
    ".putExtra(EXTRA_CALL, callId), null, reply::on);" in pr1 and pr1.count("new Intent(actionOf(") == 1,
    "the chooser hand-off is not one explicit intent to the chooser with the call id in the call extra")

# GateUser
pin("GateUser", re.search(r"public void onReceive\(Context ctx, Intent intent\) \{ if \(PushReceiver\.inGateUser\(ctx\)\) return;",
                          sr1) is not None, "StartReceiver.onReceive does not return first in user 0")
pin("GateUser", re.search(r"public void onReceive\(Context ctx, Intent intent\) \{ if \(inGateUser\(ctx\)\) return;", pr1)
    is not None, "PushReceiver.onReceive does not return first in user 0")
pin("GateUser", "return um == null || um.isSystemUser();" in pr1, "inGateUser is not 'no UserManager or the system user'")

# Module
mods = re.findall(r"android_app \{(.*?)\}\s*$", bp1.strip(), re.S)
want = ('name: "NowhereRelay", srcs: ["src/**/*.java"], manifest: "AndroidManifest.xml", platform_apis: true, '
        'certificate: "platform", optimize: { enabled: false },')
pin("Module", bp1.count("android_app {") == 1 and bp1.strip().startswith("android_app {")
    and bp1.strip() == "android_app { " + want + " }",
    "Android.bp is not exactly the NowhereRelay android_app: %r" % bp1.strip())
pin("Module", "INERT UNTIL THE OPERATOR STAGES IT" in hdr and "editions/endospore/build/stage-vendor.sh" in hdr
    and "PRODUCT_PACKAGES" in hdr and "endospore.mk" in hdr, "Android.bp's header does not name the operator's staging")
sys.exit(bad)
PY2
  local rc=$?
  rm -f "$pr" "$sr" "$bp"
  return "$rc"
}

# The whole-source compile. Each FATAL key needs no Android type to be right.
FATAL_KEYS="already.defined duplicate.class unreachable.stmt missing.ret.stmt var.might.not.have.been.initialized var.might.already.be.assigned"
# whole <app dir> -> 0 when javac ran over the app (control) and no FATAL key is reported; prints the diagnostic classes
whole() {
  local app="$1" args out diag k findings="" n
  args=$(mktemp -p "$W") || return 2
  out=$(mktemp -d -p "$W") || return 2
  find "$app/src" -name '*.java' -type f | LC_ALL=C sort > "$args"
  n=$(wc -l < "$args")
  diag=$("$JAVAC" -J-Djava.io.tmpdir="$W" -XDrawDiagnostics -XDshould-stop.ifError=FLOW -Xmaxerrs 1000000 \
    -proc:none -implicit:none -nowarn -encoding UTF-8 -d "$out" @"$args" 2>&1)
  rm -rf "$out" "$args"
  if [ "$(printf '%s\n' "$diag" | grep -c ': compiler\.err\.doesnt\.exist: android\.telecom')" -eq 0 ]; then
    echo "WHOLE control: no compiler.err.doesnt.exist for android.telecom -- javac did not run over the app. javac printed:"
    printf '%s\n' "$diag" | head -20
    return 1
  fi
  for k in $FATAL_KEYS; do
    findings+=$(printf '%s\n' "$diag" | grep -E "^[^ :]+\.java:[0-9]+:[0-9]+: compiler\.err\.${k//./\\.}(:|$)")
    findings+=$'\n'
  done
  findings=$(printf '%s' "$findings" | awk 'NF')
  if [ -n "$findings" ]; then printf '%s\n' "$findings" | sed 's/^/WHOLE /'; return 1; fi
  echo "ok   whole: $n files, 0 of the FATAL keys; diagnostic classes:" \
    "$(printf '%s\n' "$diag" | grep -oE ': compiler\.err\.[a-z.]+' | sed 's/^: compiler\.err\.//' | LC_ALL=C sort | uniq -c \
       | awk '{ printf "%s%s x%s", (NR > 1 ? ", " : ""), $2, $1 }')"
  return 0
}

run_all() {
  local app="$1" rc=0
  cases "$app" || rc=1
  pushcases "$app" || rc=1
  roundtrip "$app" || rc=1
  pins "$app" || rc=1
  whole "$app" || rc=1
  return "$rc"
}

echo "== cases, pins and the whole-source javac check on core/relay/app =="
out=$(run_all "$APP" 2>&1); rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || { echo "FAIL: test-ring-race-java.sh" >&2; exit 1; }
[ "$MUTATE" = yes ] || { echo "PASS"; exit 0; }

# mutant <name> <convicting assertion regex> <file relative to the app> <perl substitution>
convicted=0; failed=0
mutant() {
  local name="$1" want="$2" rel="$3" sub="$4" d o rc before
  d=$(mktemp -d -p "$W") || { echo "NOT CONVICTED $name (no dir)"; failed=$((failed + 1)); return; }
  cp -R "$APP/AndroidManifest.xml" "$APP/Android.bp" "$APP/src" "$d/" || { echo "NOT CONVICTED $name (copy failed)"; failed=$((failed + 1)); return; }
  before=$(cat "$d/$rel")
  perl -0pi -e "$sub" "$d/$rel"
  if [ "$(cat "$d/$rel")" = "$before" ]; then
    echo "NOT CONVICTED $name (the mutant did not apply)"; failed=$((failed + 1)); rm -rf "$d"; return
  fi
  o=$(run_all "$d" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$(printf '%s\n' "$o" | grep -c 'COMPILE FAILED')" -gt 0 ]; then
    echo "NOT CONVICTED $name (the mutant did not compile)"; printf '%s\n' "$o" | head -5; failed=$((failed + 1)); return
  fi
  if [ "$rc" -ne 0 ] && [ "$(printf '%s\n' "$o" | grep -cE "$want")" -gt 0 ]; then
    echo "CONVICTED $name: $(printf '%s\n' "$o" | grep -E "$want" | head -1)"; convicted=$((convicted + 1))
  else
    echo "NOT CONVICTED $name (rc=$rc):"; printf '%s\n' "$o" | tail -5; failed=$((failed + 1))
  fi
}

R="$PKG/RingRace.java"
echo "== mutants: each must FAIL, naming its assertion =="
mutant "M1 TAKEN mapped to an active call" '^FAIL AcceptTaken:' "$R" \
  's{state = State\.TAKEN;\n(\s*)return new Step\(state, Action\.DISCONNECT, Signal\.NONE, Cause\.ANSWERED_ELSEWHERE\);}{state = State.ACTIVE;\n$1return new Step(state, Action.ACTIVATE, Signal.NONE, Cause.NONE);}'
mutant "M2 a decline that sends an end" '^FAIL DeclineLocal:' "$R" \
  's{Action\.DISCONNECT, Signal\.NONE, Cause\.REJECTED\)}{Action.DISCONNECT, Signal.END, Cause.REJECTED)}'
mutant "M3 a duplicate ring rings twice" '^FAIL DuplicateRing:' "$R" \
  's{\n\s*if \(seen\.contains\(callId\)\) return nothing\(\);}{}'
mutant "M4 the cancel memory dropped" '^FAIL CancelMemory:' "$R" \
  's{earlyCancels\.put\(callId, now \+ CANCEL_MEMORY_MS\);}{earlyCancels.remove(callId);}'
mutant "M5 the permission guard removed from the manifest" '^PIN TelecomGuard ' "AndroidManifest.xml" \
  's{\n\s*android:permission="android\.permission\.BIND_TELECOM_CONNECTION_SERVICE"}{}'
mutant "M6 RingActivity exported" '^PIN RingActivityHidden ' "AndroidManifest.xml" \
  's{(android:name="\.ring\.RingActivity"\s*android:exported=)"false"}{$1"true"}'
mutant "M7 the connection not self-managed" '^PIN SelfManaged ' "$PKG/RelayConnection.java" \
  's{setConnectionProperties\(PROPERTY_SELF_MANAGED\);}{setConnectionProperties(0);}'
mutant "M8 the PhoneAccount asks Telecom to log the calls" '^PIN NoCallLog ' "$PKG/RelayPhoneAccount.java" \
  's{(\.addSupportedUriScheme\(PhoneAccount\.SCHEME_TEL\))}{$1\n                .setExtras(logged())}; s{(\n\}\s*)$}{\n    private static android.os.Bundle logged() { android.os.Bundle b = new android.os.Bundle(); b.putBoolean(PhoneAccount.EXTRA_LOG_SELF_MANAGED_CALLS, true); return b; }$1}'
mutant "M9 a log line carries the call id" '^PIN NoLogLeak ' "$PKG/RelayConnectionService.java" \
  's{Log\.i\(TAG, "call " \+ s\.state\);}{Log.i(TAG, "call " + callId + " " + s.state);}'
mutant "M10 DECLINED mapped to Telecom's LOCAL" '^PIN CauseMap ' "$PKG/RelayConnectionService.java" \
  's{case REJECTED: return DisconnectCause\.REJECTED;}{case REJECTED: return DisconnectCause.LOCAL;}'
mutant "M11 a variable defined twice in RingActivity" '^WHOLE .*compiler\.err\.already\.defined' "$PKG/RingActivity.java" \
  's{(        boolean waiting = )}{        int waiting = 0;\n$1}'
S="$PKG/RelayConnectionService.java"
mutant "M12 the token nested under EXTRA_INCOMING_CALL_EXTRAS again" '^FAIL ExtrasRoundTrip:' "$S" \
  's{(Bundle extras = new Bundle\(\);\n\s*)extras\.putString\(EXTRA_TOKEN, token\);}{Bundle inner = new Bundle();\n        inner.putString(EXTRA_TOKEN, token);\n        $1extras.putBundle(TelecomManager.EXTRA_INCOMING_CALL_EXTRAS, inner);}'
mutant "M13 the failure callback keeps the ring" '^FAIL ExtrasRoundTrip\.failed:' "$S" \
  's{if \(p != null\) RACE\.release\(p\.callId\);}{}'
P="$PUSH/PushLink.java"; PR="$PUSH/PushReceiver.java"
mutant "M14 the MESSAGE token check dropped" '^FAIL MessageToken\.(wrong|none|unstored):' "$P" \
  's{(messageOk\(String stored, String got, byte\[\] bytes\) \{\n)\s*if \(!tokenMatches\(stored, got\)\) return false;\n}{$1}'
mutant "M15 the MESSAGE size check 571" '^FAIL MessageSize\.571:' "$P" \
  's{public static final int RING_SIZE = 572;}{public static final int RING_SIZE = 571;}'
mutant "M16 OpenReply accepts an uppercase id" '^FAIL (OpenId\.upper|OpenNone\.ring\.rv\.upper):' "$PUSH/OpenReply.java" \
  's{c >= \x27a\x27 && c <= \x27f\x27\)\)}{c >= \x27a\x27 && c <= \x27f\x27 || c >= \x27A\x27 && c <= \x27F\x27))}'
mutant "M17 an unknown relay state registers" '^FAIL StateParse\.nothing\.' "$P" \
  's{if \(result == null\) return NOTHING;}{if (result == null \|\| !"off".equals(result) \&\& !result.startsWith("on ")) return new State(StateAct.REGISTER, null);}'
mutant "M18 the user-0 return removed from StartReceiver" '^PIN GateUser StartReceiver' "$PUSH/StartReceiver.java" \
  's{\n\s*if \(PushReceiver\.inGateUser\(ctx\)\) return;}{}'
mutant "M19 a log line prints the endpoint" '^PIN NoLogLeak ' "$PR" \
  's{Log\.w\(TAG, "new endpoint refused"\);}{Log.w(TAG, "new endpoint refused " + endpoint);}'
mutant "M20 RELAY_OPEN without setPackage" '^PIN ChooserPackage a ACTION_OPEN intent' "$PR" \
  's{new Intent\(ACTION_OPEN\)\.setPackage\(CHOOSER\)}{new Intent(ACTION_OPEN)}'

IT="$PKG/InCallText.java"; IA="$PKG/InCallActivity.java"
mutant "M21 the timer drops the zero pad" '^FAIL InCallTimer:' "$IT" \
  's{return v < 10 \? "0" \+ v : Long\.toString\(v\);}{return Long.toString(v);}'
mutant "M22 controlsLive always true" '^FAIL InCallControls:' "$IT" \
  's{(controlsLive\(boolean hasCall\) \{\n\s*)return hasCall;}{${1}return true;}'
mutant "M23 ACTIVATE skips accept()" '^FAIL InCall\.won\.accepted:' "$S" \
  's{\n\s*call\.accept\(\);}{}'
mutant "M24 inCallHangUp skips localDisconnect" '^FAIL InCall\.hangUp\.sendEnd:' "$S" \
  's{if \(c != null\) localDisconnect\(c\);}{if (c != null \&\& sCall != null) sCall.hangUp();}'
mutant "M25 localDisconnect skips the PhoneBCall's hangUp" '^FAIL InCall\.(localDisconnect|hangUp\.media):' "$S" \
  's{\n\s*if \(call != null && c == sCurrent\) call\.hangUp\(\);}{}'
mutant "M26 ACTIVATE omits the timestamp" '^FAIL InCall\.won\.since:' "$S" \
  's{\n\s*sActiveSince = SystemClock\.elapsedRealtime\(\);}{}'
mutant "M27 DISCONNECT keeps the timestamp" '^FAIL InCall\.hangUp\.cleared:' "$S" \
  's{\n\s*sActiveSince = 0L;}{}'
mutant "M28 inCallMute calls setMuted(false)" '^FAIL InCall\.mute:' "$S" \
  's{if \(call != null\) call\.setMuted\(mute\);}{if (call != null) call.setMuted(false);}'
mutant "M29 InCallActivity exported" '^PIN InCallManifest ' "AndroidManifest.xml" \
  's{(android:name="\.ring\.InCallActivity"\s*android:exported=)"false"}{$1"true"}'
mutant "M30 RingActivity starts InCallActivity while RINGING" '^PIN RingToInCall ' "$PKG/RingActivity.java" \
  's{(stateOf\(c\.callId\) == RingRace\.State\.)ACTIVE;}{${1}RINGING;}'
mutant "M31 a log line prints the keypad digit" '^PIN NoLogLeak ' "$S" \
  's{(static void inCallKey\(char key\) \{\n)}{${1}        Log.i(TAG, "key " + key);\n}'
mutant "M32 remoteEnd acts on a RINGING call" '^FAIL RemoteEnd\.onlyActive:' "$R" \
  's{if \(!isCurrent\(callId\) \|\| state != State\.ACTIVE\) return nothing\(\);(\n\s*state = State\.ENDED;\n\s*return new Step\(state, Action\.DISCONNECT, Signal\.NONE, Cause\.REMOTE\))}{if (!isCurrent(callId) || !live(state)) return nothing();$1}'
mutant "M33 remoteEnd sends END" '^FAIL RemoteEnd(\.noSignal)?:' "$R" \
  's{Signal\.NONE, Cause\.REMOTE\)}{Signal.END, Cause.REMOTE)}'
mutant "M34 DISCONNECT leaves an open PhoneBCall un-ended" '^FAIL InCall\.ended\.media:' "$S" \
  's{\n\s*if \(call != null && call\.state\(\) != PhoneBCall\.State\.ENDED\) call\.onEnded\(PhoneBCall\.EndReason\.FAR_END\);}{}'

SR="$PUSH/StartReceiver.java"
mutant "M35 retryDelayMs never stops" '^FAIL RetrySchedule\.' "$P" \
  's{if \(asked < RETRY_ASKS\) return RETRY_SLOW_MS;\n\s*return -1L;}{return RETRY_SLOW_MS;}'
mutant "M36 an unknown state schedules no retry" '^PIN StartRetry ' "$SR" \
  's{\n\s*am\.set\(AlarmManager\.ELAPSED_REALTIME, SystemClock\.elapsedRealtime\(\) \+ delay, retryIntent\(app\)\);}{}'
mutant "M37 a retry scheduled after REGISTER" '^PIN StartRetry ' "$SR" \
  's{(\n(\s*)register\(app, st\.blob\);)}{$1\n$2app.getSystemService(AlarmManager.class).set(AlarmManager.ELAPSED_REALTIME, SystemClock.elapsedRealtime() + 20000L, retryIntent(app));}'
mutant "M38 the boot reset removed" '^PIN StartRetry ' "$SR" \
  's{(MY_PACKAGE_REPLACED\.equals\(action\)\) \{)\n\s*clearRetry\(app\);}{$1}'
mutant "M39 the asked count read from an intent extra" '^PIN StartRetry ' "$SR" \
  's{(\n(\s*)PushReceiver\.handoff\(app,)}{\n$2prefs(app).edit().putInt(KEY_ASKED, intent.getIntExtra("asked", 0)).commit();$1}'

SR_PR="$PR"
mutant "M40 a bare on read as NOTHING" '^FAIL StateParse\.bare:' "$P" \
  's{if \("on"\.equals\(result\) \|\| "on -"\.equals\(result\)\)}{if ("on -".equals(result))}'
mutant "M41 a bad blob adopted" '^FAIL StateParse\.nothing\.on\.(pipe|notblob|utf8):' "$P" \
  's{return blobOk\(blob\) \? blob : null;}{return blob;}'
mutant "M42 prior always -" '^PIN SharedHandoff NEW_ENDPOINT' "$SR_PR" \
  's{String prior = PushLink\.gatewayToken\(keptBlob\(app\)\);}{String prior = "-";}'
mutant "M43 the re-register on a different kept blob removed" '^PIN (PushAnswer a kept blob|StartOnlyOn)' "$SR_PR" \
  's{\n\s*StartReceiver\.register\(app, kept\);}{}'
mutant "M44 EXPORT never sent" '^PIN RegisterExtras register does not send' "$SR" \
  's{\n\s*else i\.putExtra\(PushReceiver\.UP_EXPORT, true\);}{}'
mutant "M45 a log line prints the blob" '^PIN NoLogLeak ' "$SR_PR" \
  's{Log\.w\(TAG, "shared endpoint refused"\);}{Log.w(TAG, "shared endpoint refused " + blob);}'

CS="$PKG/ChooserSignal.java"; OW="$PUSH/OutcomeWord.java"
mutant "M40 won and taken swapped" '^FAIL O[24]\.(won|taken)' "$CS" \
  's{doors\.won\(c\.callId\);}{SWAPPED_TAKEN}; s{doors\.taken\(c\.callId\);}{doors.won(c.callId);}; s{SWAPPED_TAKEN}{doors.taken(c.callId);}'
mutant "M41 the poll never stops when the call ends elsewhere" '^FAIL O2\.(stateChanged|activeStateChanged):' "$CS" \
  's{return doors\.stateOf\(c\.callId\) == want;}{return true;}'
mutant "M42 none not cancelled" '^FAIL O[24]\.none:' "$CS" \
  's{(Log\.i\(RelayConnectionService\.TAG, "accept not taken"\);)\n\s*doors\.cancel\(c\.callId\);}{$1}'
mutant "M43 sendEnd hands RELAY_HANGUP twice" '^FAIL O3\.hangup:' "$CS" \
  's{(\n(\s*)try \{\n\s*handoff\.send\(Verb\.HANGUP)}{\n$2handoff.send(Verb.HANGUP, callId, data -> {});$1}'
mutant "M44 an unknown word read as CANCEL" '^FAIL O1\.word\.' "$OW" \
  's{default: return Step\.WAIT;}{default: return Step.CANCEL;}'
mutant "M45 the signal installed after the ring" '^PIN SignalInstall ' "$PR" \
  's{installSignal\(app\);\n(\s*)(RelayConnectionService\.ring\(app, r\.callId, r\.number, r\.label\);)}{$2\n$1installSignal(app);}'
mutant "M46 RELAY_HANGUP misspelled" '^PIN RelayWire ' "$PR" \
  's{"com\.nowhere\.chooser\.action\.RELAY_HANGUP"}{"com.nowhere.chooser.action.RELAY_HANG_UP"}'
mutant "M47 a media door installed by the push receiver" '^PIN SignalInstall ' "$PR" \
  's{(\n(\s*)RelayConnectionService\.setSignal\(sSignal\);)}{$1\n$2RelayConnectionService.setMedia(null);}'

echo "mutants: $convicted convicted, $failed not"
[ "$failed" -eq 0 ] || { echo "FAIL: $failed mutant(s) not convicted" >&2; exit 1; }
echo "PASS"
