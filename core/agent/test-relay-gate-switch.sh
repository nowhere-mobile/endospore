#!/usr/bin/env bash
# test-relay-gate-switch.sh [--mutate] -- runs relay_gate_test.go and the owner-mode verb tests (NWP-20261214-03): the
# call relay's gate switch, one per SIM in bindings.conf (docs/call-relay.md 6.2a). A line without a sixth field reads
# on, a sixth field exactly "norelay" reads off, any other is damaged; SET-SIM-RELAY sets the switch from the user-0
# gate only and answers BUSY while sessionMu is held; the binding writers keep the switch; GET-BINDINGS lists one
# "RELAY-OFF <iccid>" line per SIM whose switch is off, then "RELAY-FLAG OFF" while NOWHERE_CALL_RELAY is off
# (NWP-20261220-21). --mutate re-runs it against a COPY of core/agent under a temp
# root, bindings.go, bindings_check.go, main.go and owner_key.go broken in turn; the checked-out tree is never touched.
# Each mutant names the test that must convict it, and is CONVICTED only by that test's `--- FAIL`; one that fails to
# apply, or fails to compile, counts as a failure. The control mutant changes a comment only and must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" "$W/tmp"
export GOTMPDIR="$W/gotmp" TMPDIR="$W/tmp"
RUN=(go test -count=1 -run '^TestRelayGate|^TestOwnerMode' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

cp -a . "$W/agent"
fails=0
# mut <label> <the test that must convict it, or SURVIVE for the control> <file in the copy> <python-regex> <replacement>
mut() {
  local label="$1" want="$2" res rc f
  for f in bindings.go bindings_check.go main.go owner_key.go; do cp -f "$f" "$W/agent/$f"; done
  python3 - "$W/agent/$3" "$4" "$5" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  res=$(cd "$W/agent" && "${RUN[@]}" 2>&1); rc=$?
  if [ "$want" = SURVIVE ]; then
    if [ "$rc" -eq 0 ] && [[ "$res" == *$'\nok '* || "$res" == 'ok '* || "$res" == *$'\nok\t'* || "$res" == $'ok\t'* ]]; then
      echo "  survived  $label (the control)"
    else
      echo "  FAILED    $label -- the control mutant did not pass, rc=$rc"; tail -n 15 <<<"$res"; fails=$((fails+1))
    fi
    return
  fi
  if [[ "$res" == *"--- FAIL: $want "* ]]; then
    score_mutant "$label (by $want)" "$rc" "$res" || fails=$((fails+1))
  elif [[ "$res" == *'build failed'* ]]; then
    echo "  BROKEN    $label -- the mutant did not compile"; fails=$((fails+1))
  else
    echo "  NOT CONVICTED BY $want: $label, rc=$rc"; tail -n 15 <<<"$res"; fails=$((fails+1))
  fi
}
mut "G1 the norelay field is always written" TestRelayGateAnOldLineReadsOn bindings.go \
  'if b\.RelayOff \{ // NWP-20261214-03' 'if true { // NWP-20261214-03'
mut "G3 any sixth field is accepted" TestRelayGateAnyOtherSixthFieldIsDamaged bindings_check.go \
  'relayOff := len\(f\) == 6 && f\[5\] == relayOffField(.*?)if serializeLine\(b\) != line \{' \
  'relayOff := len(f) == 6\1if len(f) == 5 && serializeLine(b) != line {'
mut "G4 setBindingOwner resets the switch" TestRelayGateTheWritersKeepTheSwitch bindings.go \
  '(func setBindingOwner.*?)(\t)target\.SubID = subID' '\1\2target.RelayOff = false\n\2target.SubID = subID'
mut "G2 OK UNCHANGED writes the file" TestRelayGateOffAndOnRoundTrip bindings.go \
  '(if target\.RelayOff == !on \{\n)(\t+)(return "OK UNCHANGED\\n")' '\1\2writeBindingsMarked(st.lines, st.damaged, marksAfter(st))\n\2\3'
mut "G5 ownerModeCmd lacks SET-SIM-RELAY" TestRelayGateVerbIsGateOnlyAndAnswersBusy owner_key.go \
  '"SET-SIM-MINE", "SET-SIM-RELAY":' '"SET-SIM-MINE":'
mut "G5 the TryLock set lacks SET-SIM-RELAY" TestRelayGateVerbIsGateOnlyAndAnswersBusy main.go \
  'name == "DELETE-BINDING" \|\| name == "SET-SIM-RELAY" \|\| ' 'name == "DELETE-BINDING" || '
mut "G6 GET-BINDINGS lists no RELAY-OFF" TestRelayGateGetBindingsListsRelayOff main.go \
  'bindingsMarksReply\(st\)\+relayOffReply\(st\)\+relayFlagReply\(\)\+damagedMarker\(st\)' 'bindingsMarksReply(st)+relayFlagReply()+damagedMarker(st)'
mut "G6 RELAY-OFF comes after DAMAGED" TestRelayGateGetBindingsListsRelayOff main.go \
  'bindingsMarksReply\(st\)\+relayOffReply\(st\)\+relayFlagReply\(\)\+damagedMarker\(st\)' 'bindingsMarksReply(st)+relayFlagReply()+damagedMarker(st)+relayOffReply(st)'
mut "G7 RELAY-FLAG OFF is written while the flag is on" TestRelayGateGetBindingsSaysTheFlagIsOff bindings.go \
  '(func relayFlagReply\(\) string \{\n\tif )relayFlagOn\(\)' '\1false'
mut "G7 RELAY-FLAG OFF comes before the RELAY-OFF lines" TestRelayGateGetBindingsSaysTheFlagIsOff main.go \
  'bindingsMarksReply\(st\)\+relayOffReply\(st\)\+relayFlagReply\(\)\+damagedMarker\(st\)' 'bindingsMarksReply(st)+relayFlagReply()+relayOffReply(st)+damagedMarker(st)'
mut "G7 GET-BINDINGS says no RELAY-FLAG OFF" TestRelayGateGetBindingsSaysTheFlagIsOff main.go \
  'relayOffReply\(st\)\+relayFlagReply\(\)\+damagedMarker\(st\)' 'relayOffReply(st)+damagedMarker(st)'
mut "C0 a comment changes (the control)" SURVIVE bindings.go \
  '// relayOffField is the sixth field' '// relayOffField: the sixth field'
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
