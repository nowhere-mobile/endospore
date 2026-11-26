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
#   ManifestShape      package com.nowhere.relay, no sharedUserId, the eight permissions, nothing else exported
#   SelfManaged        the connection is PROPERTY_SELF_MANAGED with a VoIP audio mode and posts its full-screen ring in
#                      onShowIncomingCallUi; the PhoneAccount is CAPABILITY_SELF_MANAGED
#   NoCallLog          EXTRA_LOG_SELF_MANAGED_CALLS appears nowhere in core/relay/app/src (5.5: phone B logs no call)
#   NoLogLeak          no Log call in core/relay/app/src names a number, label or callId variable
#   CauseMap           TAKEN -> ANSWERED_ELSEWHERE, CANCELLED -> CANCELED, DECLINED -> REJECTED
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
for f in "$CASES" "$RT_CASES" "$STUBS/android/telecom/TelecomManager.java"; do
  [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 2; }
done

PKG=src/com/nowhere/relay/ring

# strip <file> -> the file with /* */ and // comments removed (Java), or <!-- --> (XML)
strip() {
  case "$1" in
    *.xml) perl -0pe 's{<!--.*?-->}{}gs' "$1" ;;
    *) perl -0pe 's{/\*.*?\*/}{}gs; s{(?<![:"])//[^\n]*}{}g' "$1" ;;
  esac
}

# cases <app dir> -> compiles RingRace.java + RingText.java from it with the cases, runs them; 0 all passed
cases() {
  local app="$1" out rc
  out=$(mktemp -d -p "$W") || return 2
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -parameters -nowarn -encoding UTF-8 -d "$out" \
      "$app/$PKG/RingRace.java" "$app/$PKG/RingText.java" "$CASES" 2>&1; then
    echo "  COMPILE FAILED (infrastructure, not a verdict)"; rm -rf "$out"; return 2
  fi
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$out" RingRaceCases
  rc=$?
  rm -rf "$out"
  return "$rc"
}

# roundtrip <app dir> -> compiles RelayConnectionService.java + RingRace.java from it, UNCHANGED, against the stand-ins in
# tests/ring-race/stubs (the Android types it uses, and RelayConnection / RelayPhoneAccount), runs ExtrasRoundTripCases;
# 0 all passed
roundtrip() {
  local app="$1" out rc args
  out=$(mktemp -d -p "$W") || return 2
  args=$(mktemp -p "$W") || return 2
  { printf '%s\n' "$app/$PKG/RelayConnectionService.java" "$app/$PKG/RingRace.java" "$RT_CASES"
    find "$STUBS" -name '*.java' -type f | LC_ALL=C sort; } > "$args"
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$out" @"$args" 2>&1; then
    echo "  COMPILE FAILED (infrastructure, not a verdict)"; rm -rf "$out" "$args"; return 2
  fi
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$out" com.nowhere.relay.ring.ExtrasRoundTripCases
  rc=$?
  rm -rf "$out" "$args"
  return "$rc"
}

# pins <app dir> -> 0 all hold; each failure prints "PIN <name> ..."
pins() {
  local app="$1" man src f rc=0 conn acct svc all j leaks mx
  man="$app/AndroidManifest.xml"; src="$app/src"
  for f in "$man" "$app/$PKG/RelayConnection.java" "$app/$PKG/RelayPhoneAccount.java" \
           "$app/$PKG/RelayConnectionService.java" "$app/$PKG/RingActivity.java"; do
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
pin("ManifestShape", root.get("package") == "com.nowhere.relay", "the package is not com.nowhere.relay")
pin("ManifestShape", root.get(A + "sharedUserId") is None, "the manifest sets a sharedUserId")
want = {"android.permission." + p for p in ("CALL_AUDIO_INTERCEPTION", "RECORD_AUDIO", "INTERNET", "MANAGE_OWN_CALLS",
        "FOREGROUND_SERVICE", "FOREGROUND_SERVICE_PHONE_CALL", "USE_FULL_SCREEN_INTENT", "POST_NOTIFICATIONS")}
have = {u.get(A + "name") for u in root.findall("uses-permission")}
pin("ManifestShape", have == want, "the permissions differ: missing %s, extra %s" % (sorted(want - have), sorted(have - want)))
exported = [c.get(A + "name") for c in kids
            if (c.get(A + "exported") == "true" or c.findall("intent-filter")) and c.get(A + "name") != ".ring.RelayConnectionService"]
pin("ManifestShape", not exported, "another component is exported or has an intent filter: %r" % exported)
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
      my $a = $1; $a =~ s/\s+/ /g; print "$a\n" if $a =~ /\b(?:number|label|callId|num|lbl|token)\b/ }')
  [ -z "$leaks" ] || { echo "PIN NoLogLeak a Log call names a number, label or call id: $leaks"; rc=1; }
  [ "$(printf '%s' "$all" | grep -cE '\bLog\s*\.\s*[a-z]+\s*\(')" -gt 0 ] || {
    echo "PIN NoLogLeak control: no Log call found at all, the scan read nothing"; rc=1; }

  # CauseMap
  svc=$(strip "$app/$PKG/RelayConnectionService.java")
  [[ "$svc" == *'case ANSWERED_ELSEWHERE: return DisconnectCause.ANSWERED_ELSEWHERE;'* \
     && "$svc" == *'case CANCELED: return DisconnectCause.CANCELED;'* \
     && "$svc" == *'case REJECTED: return DisconnectCause.REJECTED;'* ]] || {
    echo "PIN CauseMap disconnectCode does not map ANSWERED_ELSEWHERE, CANCELED and REJECTED to Telecom's own"; rc=1; }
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
  cp -R "$APP/AndroidManifest.xml" "$APP/src" "$d/" || { echo "NOT CONVICTED $name (copy failed)"; failed=$((failed + 1)); return; }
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

echo "mutants: $convicted convicted, $failed not"
[ "$failed" -eq 0 ] || { echo "FAIL: $failed mutant(s) not convicted" >&2; exit 1; }
echo "PASS"
