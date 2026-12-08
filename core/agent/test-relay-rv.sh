#!/usr/bin/env bash
# test-relay-rv.sh [--mutate] -- runs relay_rv_test.go (NWP-20261220-20): call relay R4c, the rendezvous client for
# nowhere-cloud's GET /relay/rv/{id}. A test hub plays the gateway's wire: A joins on 0 and each B on 1..8, frames from
# A are routed by byte 0 and frames from B reach A behind B's channel byte, an empty binary frame is a keepalive, a
# refusal comes before the upgrade. The client is refused while NOWHERE_CALL_RELAY is off and logs one class per event.
# Since NWP-20261221-06 it also runs relay_signal_test.go on the same hub: call relay R5b's signalling leg
# (relay_signal.go) and its hooks in relay_ring_verb.go (RELAY-RING) and relay_open.go (RELAY-OPEN). Phone A and
# phone B finish the Noise KK handshake on the rendezvous and carry ACCEPT, WON, TAKEN and CANCEL; the first ACCEPT
# wins; each outcome leaves RAM at its TTL. The hub's relaySigBNeedsA field refuses B until A joins.
# Since NWP-20261223-07 a second phone B of one profile that answers a pairing another phone B already finished gets
# a fresh Noise KK first message ('K', once per channel) and finishes its own handshake (K1..K8, mutants R1..R8).
# --mutate re-runs it against a COPY of core/agent under a temp root, one of relay_rv.go, relay_signal.go or
# relay_ring_verb.go broken in turn; the checked-out tree is never touched. Each mutant must be CONVICTED by a
# `--- FAIL` that names its assertion; one that fails to apply, or fails to compile, counts as a failure. The control
# mutant (a comment) must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" "$W/tmp"
export GOTMPDIR="$W/gotmp" TMPDIR="$W/tmp"
RUN=(go test -count=1 -run '^TestRelay(Rv|Sig)' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

cp -a . "$W/agent"
fails=0
# mut <label> <file> <python-regex pattern> <replacement> <the assertion text that must convict it>
# Every mutant edits <file> in the copy, after every file a mutant edits is restored from the tree. An empty assertion
# text marks the control: it must compile and pass.
MUT_FILES=(relay_rv.go relay_signal.go relay_ring_verb.go)
mut() {
  local res f
  for f in "${MUT_FILES[@]}"; do cp -f "$f" "$W/agent/$f"; done
  python3 - "$W/agent/$2" "$3" "$4" <<'PY' || { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  res=$(cd "$W/agent" && "${RUN[@]}" 2>&1)
  if [[ "$res" == *'build failed'* || "$res" == *'[setup failed]'* ]]; then
    echo "  BROKEN    $1 -- did not compile"; fails=$((fails+1))
  elif [ -z "$5" ]; then
    if [[ "$res" == *'--- FAIL'* ]]; then echo "  CONVICTED $1 -- the control must survive"; fails=$((fails+1))
    else echo "  survived  $1 (control)"; fi
  elif [[ "$res" == *'--- FAIL'* && "$res" == *"$5"* ]]; then echo "  convicted $1 -- $5"
  elif [[ "$res" == *'--- FAIL'* ]]; then echo "  WRONG     $1 -- failed, but not on: $5"; fails=$((fails+1))
  else echo "  SURVIVED  $1"; fails=$((fails+1)); fi
}
mut "M1 the flag check removed" relay_rv.go 'if !relayFlagOn\(\) \{(\n\t+return nil, relayRvFail\("off"\))' \
  'if false {\1' \
  'F3: the flag off, the server saw'
mut "M2 the channel byte not prepended" relay_rv.go '\t\tframe = append\(frame, channel\)\n' \
  '' \
  '--- FAIL: TestRelayRvFrames'
mut "M3 keepalives surfaced to Recv" relay_rv.go 'return relayRvEvent\{\}, false // a keepalive' \
  'return relayRvEvent{Kind: relayRvFrame, Channel: c.channel}, true // a keepalive' \
  'K1: A'"'"'s first event'
mut "M4 B accepted on channel 0" relay_rv.go "case c\.role == 'b' && n >= 1 && n <= relayRvChannels:" \
  "case c.role == 'b' && n >= 0 && n <= relayRvChannels:" \
  'J1: B joined on 0'
mut "M5 the TURN grant logged" relay_rv.go 'relayRvLog\("joined"\)' \
  'relayRvLog("joined " + fmt.Sprint(c.turn))' \
  'G1: a log line holds a sensitive value'
mut "M6 the size cap off by one" relay_rv.go 'if len\(payload\) > relayRvMaxPayload \{' \
  'if len(payload) > relayRvMaxPayload+1 {' \
  'Z1: A sending 65536 bytes'
mut "M7 an oversized frame ends the socket" relay_rv.go 'continue // one oversized frame is skipped' \
  'return // one oversized frame is skipped' \
  'O1: A got'
mut "N1 the winner check removed" relay_signal.go 'if winner != 0 \{ // the call is taken' \
  'if false { // the call is taken' \
  'S2: the late ACCEPT got'
mut "N2 TAKEN not sent at the win" relay_signal.go 'send\(o, relaySigVerbTaken\)' \
  '_ = o' \
  'S2: B2, the real phone B that did not accept'
mut "N3 CANCEL sent to the winner" relay_signal.go 'if ca\.t != nil && !ca\.ignored && ch != winner \{' \
  'if ca.t != nil && !ca.ignored {' \
  'at a cancel after the win'
mut "N4 the digest match skipped, the first snapshot used" relay_signal.go 'if snaps\[i\]\.hs1Sum == sum \{' \
  'if true {' \
  'S5: a wrong digest'
mut "N5a phone A's flag check removed" relay_signal.go 'if !relayFlagOn\(\) \{(\n\t+relaySigFinish\(key, "off", ttl\) // phone A)' \
  'if false {\1' \
  'S6: signalling off must not call relayRvDial (role a)'
mut "N5b phone B's flag check removed" relay_signal.go 'if !relayFlagOn\(\) \{(\n\t+relaySigFinish\(key, "off", ttl\) // phone B)' \
  'if false {\1' \
  'S6: signalling off must not call relayRvDial (role b)'
mut "N6 phone B's join retry removed" relay_signal.go 'if relayRvClass\(err\) != "refused" \|\| try >= relaySigJoinTries \{' \
  'if true {' \
  'S7: B did not join after its first refusal'
mut "N7 RELAY-RING does not start phone A" relay_ring_verb.go '\trelaySigStartA\(callID, rvID, snaps\)[^\n]*\n' \
  '' \
  'S10: RELAY-RING did not start A'
mut "N8 an id logged" relay_signal.go 'relaySigLog\("handshake"\)' \
  'relaySigLog("handshake " + hex.EncodeToString(callID[:]))' \
  'S9: a log line holds a sensitive value'
mut "N9 no expiry job: an outcome waits for a later read or write" relay_signal.go '\t\trelaySigExpire\(key, seq\)\n' \
  '' \
  'S11: an idle outcome stayed in RAM past its TTL'
mut "N10 an older expiry removes a newer outcome" relay_signal.go 'ok && e\.seq == seq \{' \
  'ok && e.seq != 0 && seq != 0 {' \
  'S11: the older expiry removed the newer outcome'
# NWP-20261223-07: a second phone B of one profile gets a fresh 'K' from phone A (docs/call-relay.md 6.3).
mut "R1 phone A drops a spent pairing again instead of sending 'K'" relay_signal.go \
  'if spent\[i\] \{ // a second phone B of one profile[^\n]*\n' \
  'if spent[i] {\n\t\t\t\t\t\t\tdrop(ch, "spent")\n\t\t\t\t\t\t\tcontinue\n\t\t\t\t\t\t}\n\t\t\t\t\t\tif false {\n' \
  "K1: phone A sent the second phone B a 'K'"
mut "R2 the fresh initiator reuses the snapshot's state" relay_signal.go \
  'ca\.rekeyed, ca\.fresh, ca\.freshSum = true, fresh, ' \
  '_ = fresh\n\t\t\t\t\t\t\tca.rekeyed, ca.fresh, ca.freshSum = true, snaps[i].state, ' \
  "K1: the second phone B after its 'K'"
mut "R3 the rekeyed channel's 'H' matched against the snapshots, not freshSum" relay_signal.go \
  'if ca\.rekeyed && sum == ca\.freshSum \{' \
  'if ca.rekeyed && relaySigMatch(snaps, sum) >= 0 {' \
  "K1: the second phone B after its 'K'"
mut "R4 no once-per-channel limit on 'K'" relay_signal.go \
  'if ca\.rekeyed \{\n\t+drop\(ch, "bad-handshake"\) // one .K. per channel[^\n]*\n\t+continue\n\t+\}\n' \
  '' \
  "K4: phone A sent one channel a second 'K'"
mut "R5 phone B takes 'K' after a transport frame (WON)" relay_signal.go \
  'if !opened && !rekeyed && ' \
  'if (opened || !opened) && !rekeyed && ' \
  "K6: a 'K' after WON"
mut "R6 phone B's 'K' length check removed" relay_signal.go \
  'len\(p\) == 1\+relayNoiseMsg1Len && p\[0\] == relaySigFrameK' \
  'len(p) > 1 && p[0] == relaySigFrameK' \
  "K6: a 'K' one byte longer than message 1"
mut "R7 phone B does not send its ACCEPT again after the fresh 'H'" relay_signal.go \
  'if err == nil && s\.accepted \{' \
  'if false && s.accepted {' \
  "K3: the phone B that accepted before its 'K'"
mut "R8 phone A drops a non-H frame on a channel waiting for its fresh 'H'" relay_signal.go \
  'continue // a channel.s frame before its handshake is ignored' \
  'if ca.rekeyed {\n\t\t\t\t\t\tdrop(ch, "bad-frame")\n\t\t\t\t\t}\n\t\t\t\t\t\tcontinue' \
  "K3: the phone B that accepted before its 'K'"
mut "C1 control: a comment changed" relay_rv.go '// Channel is the channel the gateway gave' '// Channel is the channel the gateway assigned' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
