#!/usr/bin/env bash
# test-relay-open.sh [--mutate] -- runs relay_open_test.go (NWP-20261218-13): call relay R4, phone B's RELAY-OPEN. It
# opens a sealed ring or cancel with the session profile's relay key, finds the sending pairing by its Noise hs1, keeps
# the matched responder in RAM for 2 minutes, and is refused while NOWHERE_CALL_RELAY is off.
# --mutate re-runs it against a COPY of core/agent under a temp root, relay_open.go broken in turn; the checked-out tree
# is never touched. Each mutant must be CONVICTED by a `--- FAIL` that names its assertion; one that fails to apply, or
# fails to compile, counts as a failure. The control mutant (a comment) must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" "$W/tmp"
export GOTMPDIR="$W/gotmp" TMPDIR="$W/tmp"
RUN=(go test -count=1 -run '^TestRelayOpen' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

cp -a . "$W/agent"
fails=0
# mut <label> <python-regex pattern> <replacement> <the assertion text that must convict it>
# Every mutant edits relay_open.go in the copy. An empty assertion text marks the control: it must compile and pass.
mut() {
  local res
  cp -f relay_open.go "$W/agent/relay_open.go"
  python3 - "$W/agent/relay_open.go" "$2" "$3" <<'PY' || { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); return; }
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
  elif [ -z "$4" ]; then
    if [[ "$res" == *'--- FAIL'* ]]; then echo "  CONVICTED $1 -- the control must survive"; fails=$((fails+1))
    else echo "  survived  $1 (control)"; fi
  elif [[ "$res" == *'--- FAIL'* && "$res" == *"$4"* ]]; then echo "  convicted $1 -- $4"
  elif [[ "$res" == *'--- FAIL'* ]]; then echo "  WRONG     $1 -- failed, but not on: $4"; fails=$((fails+1))
  else echo "  SURVIVED  $1"; fails=$((fails+1)); fi
}
mut "M1 the flag check removed" 'if !relayFlagOn\(\) \{(\n\t+relayReply\(conn, verb, "off", "ERR-OFF)' \
  'if false {\1' \
  'O6: a ring with the flag off'
mut "M2 the first entry taken without checking hs1" 'if _, err := hs\.readMessage1\(hs1\); err != nil \{' \
  'if false {' \
  'O1: a ring from pairing 2 matched entry 1'
mut "M3 the prologue without the rendezvous id" 'relayNoisePrologue\(callID, rvID\)' \
  'relayNoisePrologue(callID, [relayRingIDLen]byte{})' \
  'O1: a ring from pairing 2 = "ERR-NOMATCH'
mut "M4 the ring's label preferred over the entry's" 'label := rs\.Sims\[i\]\.Label\n(\t+)if label == "" \{\n(\t+)label = m\.Label' \
  'label := m.Label\n\1if label == "" {\n\2label = rs.Sims[i].Label' \
  'O13: the reply names "ro-stale-ring-label"'
mut "M5 the number logged" 'relayReply\(conn, verb, "ring", ' \
  'relayReply(conn, verb, "ring "+m.Number, ' \
  'O9: a log line holds a sensitive value "+447700900123"'
mut "M6 a wrong-length body accepted" 'if err != nil \|\| len\(sealed\) != relayRingSealedSize \{' \
  'if err != nil {' \
  'O10: 571 bytes = "ERR-NOTRING'
mut "C1 control: a comment changed" '// relayOpenTTL is how long' '// relayOpenTTL is the time' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
