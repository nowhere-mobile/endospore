#!/usr/bin/env bash
# test-relay-ring.sh [--mutate] -- runs relay_ring_test.go (NWP-20261217-12): call relay R4, the agent half without the
# verb. The fixed 512-byte ring and cancel, their 572-byte seal to the profile's relay key under their own HKDF info,
# the 8 rules of docs/call-relay.md as fixed classes, and the TTL-0 push that drops a pairing whose endpoint is gone.
# --mutate re-runs it against a COPY of core/agent under a temp root, relay_ring.go broken in turn; the checked-out
# tree is never touched. Each mutant must be CONVICTED by a `--- FAIL` that names its assertion; one that fails to
# apply, or fails to compile, counts as a failure. The control mutant (a comment) must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" "$W/tmp"
export GOTMPDIR="$W/gotmp" TMPDIR="$W/tmp"
RUN=(go test -count=1 -run '^TestRelayRing' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

cp -a . "$W/agent"
fails=0
# mut <label> <python-regex pattern in relay_ring.go> <replacement> <the assertion text that must convict it>
# An empty assertion text marks the control: it must compile and pass.
mut() {
  local res
  cp -f relay_ring.go "$W/agent/relay_ring.go"
  python3 - "$W/agent/relay_ring.go" "$2" "$3" <<'PY' || { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); return; }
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
mut "M1 padding not zeroed: the plaintext is only as long as its fields" \
  '\n\treturn buf, nil\n' '\n\treturn buf[:off], nil\n' \
  'kind 1: the plaintext is '
mut "M2 the telephony HKDF info reused" \
  '\[\]byte\(relayRingInfo\)' '[]byte(telSealInfo)' \
  'a telephony-sealed blob opened as a ring'
mut "M3 the gate switch ignored" \
  'if gateOff \{' 'if gateOff && false {' \
  'gate-off: class "emergency", want "gate-off"'
mut "M4 the emergency window ignored" \
  'if relayRingEmergency\(st\) \{' 'if false {' \
  'emergency: class "other-call", want "emergency"'
mut "M5 the own-session wait ignored" \
  'if !st\.OwnSessionOK \{' 'if false {' \
  'own-session: class "ring", want "own-session"'
mut "M6 a long label refused instead of cut" \
  'label := relayRingCutLabel\(m\.Label\)' 'label := m.Label
	if len(label) > relayRingLabelMax {
		return nil, errRelayRingField
	}' \
  'a long label stopped the ring'
mut "M7 a redirect followed" \
  '\n\tc\.CheckRedirect = relayRingNoRedirect\n' '\n' \
  'the redirect was followed'
mut "M8 the visibility dial gates the ring" \
  'if b\.RelayOff \{' 'if b.RelayOff || normVisibility(b.Visibility) == "private" {' \
  'private: class "gate-off", want "ring"'
mut "M9 404 keeps the record" \
  'if class == "gone" \{' 'if false {' \
  '404 kept the record of the endpoint that is gone'
mut "M10 the TTL header dropped" \
  '\n\treq\.Header\.Set\("TTL", "0"\)[^\n]*\n' '\n' \
  'the push carried TTL'
mut "M11 the endpoint logged" \
  '"\[logind\] relay-ring push: %s%s\\n", class, note\)' '"[logind] relay-ring push: %s%s %s\\n", class, note, p.Endpoint)' \
  'the push log holds the endpoint'
mut "C1 control: a comment changed" '// relayRingGCM is the AES-256-GCM of a key\.' '// relayRingGCM is the AES-256-GCM for a key.' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
