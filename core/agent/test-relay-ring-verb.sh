#!/usr/bin/env bash
# test-relay-ring-verb.sh [--mutate] -- runs relay_ring_verb_test.go (NWP-20261218-09): call relay R4, the verb. Phone
# A's RELAY-RING and RELAY-RING-CANCEL over the socket protocol: ERR-OFF while NOWHERE_CALL_RELAY is off, the user-0
# gate chooser as the only caller, one Noise hs1 per pairing over the prologue of both ids, one 572-byte seal per
# owner, the cancel to the same targets, the two-minute table, and a log that names no number, label, SIM or endpoint.
# --mutate re-runs it against a COPY of core/agent under a temp root, relay_ring_verb.go or main.go broken in turn; the
# checked-out tree is never touched. Each mutant must be CONVICTED by a `--- FAIL` that names its assertion; one that
# fails to apply, or fails to compile, counts as a failure. The control mutant (a comment) must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" "$W/tmp"
export GOTMPDIR="$W/gotmp" TMPDIR="$W/tmp"
RUN=(go test -count=1 -run '^TestRelayRingVerb' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

cp -a . "$W/agent"
fails=0
# mut <label> <file> <the assertion text that must convict it> <python-regex> <replacement> [<regex> <replacement>]...
# Every pair must apply exactly once. An empty assertion text marks the control: it must compile and pass.
mut() {
  local label=$1 file=$2 want=$3 res
  shift 3
  cp -f relay_ring_verb.go "$W/agent/relay_ring_verb.go"
  cp -f main.go "$W/agent/main.go"
  python3 - "$W/agent/$file" "$@" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p=sys.argv[1]
s=open(p).read()
pairs=sys.argv[2:]
for i in range(0,len(pairs),2):
    n,c=re.subn(pairs[i],pairs[i+1],s,count=1,flags=re.S)
    if c!=1 or n==s: sys.exit(1)
    s=n
open(p,'w').write(s)
PY
  res=$(cd "$W/agent" && "${RUN[@]}" 2>&1)
  if [[ "$res" == *'build failed'* || "$res" == *'[setup failed]'* ]]; then
    echo "  BROKEN    $label -- did not compile"; fails=$((fails+1))
  elif [ -z "$want" ]; then
    if [[ "$res" == *'--- FAIL'* ]]; then echo "  CONVICTED $label -- the control must survive"; fails=$((fails+1))
    else echo "  survived  $label (control)"; fi
  elif [[ "$res" == *'--- FAIL'* && "$res" == *"$want"* ]]; then echo "  convicted $label -- $want"
  elif [[ "$res" == *'--- FAIL'* ]]; then echo "  WRONG     $label -- failed, but not on: $want"; fails=$((fails+1))
  else echo "  SURVIVED  $label"; fails=$((fails+1)); fi
}
mut "M1a the flag check removed from RELAY-RING" relay_ring_verb.go \
  'FlagOff: ring from peer' \
  '(okAll = false\n\t\t\tbreak\n\t\t\}\n\t\}\n\t)if !relayFlagOn\(\) \{' '\1if false {'
mut "M1b the flag check removed from RELAY-RING-CANCEL" relay_ring_verb.go \
  'FlagOff: cancel from peer' \
  '(arg, ok := relayArg\(r\)\n\t)if !relayFlagOn\(\) \{' '\1if false {'
mut "M2 one hs1 shared across targets" relay_ring_verb.go \
  'TwoOwners: both targets got the same hs1' \
  '\n\tbodies := make\(\[\]\[\]byte, len\(targets\)\)\n' '\n\tbodies := make([][]byte, len(targets))\n\tvar sharedHS1 []byte\n' \
  '\n(\t\tplain, err := relayRingEncode\(relayRingMessage\{Kind: relayRingKindRing)' '\n\t\tif sharedHS1 == nil {\n\t\t\tsharedHS1 = hs1\n\t\t}\n\t\ths1 = sharedHS1\n\1'
mut "M3 the prologue built without the rendezvous id" relay_ring_verb.go \
  'PairingHandshake: the hs1 to' \
  'prologue := relayNoisePrologue\(callID, rvID\)' 'prologue := relayNoisePrologue(callID, [relayRingIDLen]byte{})'
mut "M4 the cancel sent as kind ring" relay_ring_verb.go \
  'want 2 (cancel)' \
  'Kind: relayRingKindCancel, CallID' 'Kind: relayRingKindRing, CallID'
mut "M5 the number logged" relay_ring_verb.go \
  'Privacy: the log holds the number' \
  'relayReply\(conn, verb, "ring "\+counts,' 'relayReply(conn, verb, "ring "+counts+" "+number,'
mut "M6 the caller check removed" relay_ring_verb.go \
  'Caller: RELAY-RING from peer uid 0 = ' \
  'if ownerCallerOK\(sessionPeerUID\(conn\)\) \{' 'if true {'
mut "M7a RELAY-RING dropped from concurrentSafeCmd" main.go \
  'ConcurrentSafe: RELAY-RING is not in concurrentSafeCmd' \
  'case "RELAY-RING", "RELAY-RING-CANCEL":' 'case "RELAY-RING-CANCEL":'
mut "M7b RELAY-RING-CANCEL dropped from concurrentSafeCmd" main.go \
  'ConcurrentSafe: RELAY-RING-CANCEL is not in concurrentSafeCmd' \
  'case "RELAY-RING", "RELAY-RING-CANCEL":' 'case "RELAY-RING":'
mut "C1 control: a comment changed" relay_ring_verb.go '' \
  '// relayRingVerbID is 16 random bytes\.' '// relayRingVerbID is sixteen random bytes.'
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
