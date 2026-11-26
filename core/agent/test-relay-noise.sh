#!/usr/bin/env bash
# test-relay-noise.sh [--mutate] -- runs relay_noise_test.go (NWP-20261217-14): the call relay's Noise_KK_25519_AESGCM_SHA256
# handshake against the published cacophony vector (testdata/noise_kk_vectors.txt), a round trip, the refusals and the
# in-order transport. --mutate re-runs the tests against a copy-restored relay_noise.go with each mutant below; each
# must be CONVICTED by a `--- FAIL` of its NAMED test (a mutant that does not apply, does not compile, survives or
# fails only other tests is a failure). C0 is a control (a comment edit) that must pass. Restores everything on exit.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
SRC=relay_noise.go
RUN=(go test -count=1 -run 'RelayNoise' .)

case "${1:-}" in
  ''|--mutate) ;;
  *) echo "usage: $0 [--mutate]"; exit 2 ;;
esac

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

W=$(mktemp -d) || exit 2
cp "$SRC" "$W/relay_noise.go.orig" || exit 2
trap 'cp -f "$W/relay_noise.go.orig" "$SRC" 2>/dev/null; rm -rf "$W"' EXIT
fails=0

# apply <old> <new> <count>: replace the literal old with new; old must occur exactly <count> times.
apply() {
  python3 - "$SRC" "$1" "$2" "$3" <<'PY'
import sys
p, old, new, n = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
s = open(p).read()
if s.count(old) != n:
    sys.exit(1)
open(p, 'w').write(s.replace(old, new))
PY
}

# mut <label> <named test or PASS> <old> <new> <count> [<old> <new> <count> ...]: apply every edit, run, score, restore.
mut() {
  local label="$1" want="$2" res rc nl=$'\n'
  shift 2
  while [ "$#" -ge 3 ]; do
    if ! apply "$1" "$2" "$3"; then
      echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1))
      cp -f "$W/relay_noise.go.orig" "$SRC"; return
    fi
    shift 3
  done
  res=$("${RUN[@]}" 2>&1); rc=$?
  cp -f "$W/relay_noise.go.orig" "$SRC"
  if [[ "$res" == *'build failed'* ]]; then
    echo "  BROKEN    $label -- the mutant did not compile"; fails=$((fails+1))
  elif [ "$want" = PASS ]; then
    if [ "$rc" -eq 0 ] && [[ "$nl$res" == *"${nl}ok"* ]]; then echo "  passed    $label (control)"
    else echo "  FAILED    $label -- the control did not pass"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
  elif [ "$rc" -ne 0 ] && [[ "$nl$res" == *"$nl--- FAIL: $want "* ]]; then
    echo "  convicted $label by $want"
  elif [ "$rc" -ne 0 ] && [[ "$nl$res" == *"$nl--- FAIL"* ]]; then
    echo "  WRONG     $label -- failed, but not $want"; tail -n 15 <<<"$res"; fails=$((fails+1))
  elif [ "$rc" -eq 0 ]; then
    echo "  SURVIVED  $label"; fails=$((fails+1))
  else
    echo "  BROKEN    $label -- no ok line and no --- FAIL line, rc=$rc"; tail -n 15 <<<"$res"; fails=$((fails+1))
  fi
}

mut "C0 control: a comment edit" PASS \
  '// es' '// es (control)' 2
mut "M1 es omitted on both sides" TestRelayNoisePublishedVector \
  'if err := hs.mixDH(hs.e, hs.rs); err != nil { // es' 'if err := error(nil); err != nil { // es' 1 \
  'if err := hs.mixDH(hs.s, hs.re); err != nil { // es' 'if err := error(nil); err != nil { // es' 1
mut "M2 ss omitted on both sides" TestRelayNoisePublishedVector \
  'if err := hs.mixDH(hs.s, hs.rs); err != nil { // ss' 'if err := error(nil); err != nil { // ss' 2
mut "M3 the prologue not mixed into h" TestRelayNoiseCallBinding \
  'hs.sym.mixHash(prologue)' '_ = prologue' 1
mut "M4 the transport nonce not incremented" TestRelayNoiseTransportOrder \
  'c.n++ // the next frame takes the next nonce' '// mutant: the nonce stays' 1
mut "M5 Decrypt accepts any counter" TestRelayNoiseTransportOrder \
  'if n != t.recv.n { // only the next frame' 'if false { // only the next frame' 1
mut "M6 the ciphertext not mixed into h" TestRelayNoisePublishedVector \
  's.mixHash(ct) // h covers the ciphertext sent' '// mutant: h skips the ciphertext sent' 1 \
  's.mixHash(ct) // h covers the ciphertext received' '// mutant: h skips the ciphertext received' 1
[ "$fails" -eq 0 ] && echo "== all mutations convicted by their named tests" || { echo "== $fails mutation(s) not as required"; exit 1; }
