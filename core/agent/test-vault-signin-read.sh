#!/usr/bin/env bash
# test-vault-signin-read.sh [--mutate] -- runs vault_signin_read_test.go (NWP-20270108-04): the vault reads around a
# sign-in and a resume (the LASTSEAL line, the three entries of the sealed-telephony hand-off, the last-round note) use
# a vault only after it opened and verified, and the sign-in runs no extra key derivation. --mutate re-runs it against
# a COPY of the package with main.go broken in turn; the tree is never touched. Each mutant must be CONVICTED by a real
# `--- FAIL`; one that fails to apply or to compile is a failure.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
. ./suite-report.sh
RUN=(go test -count=1 -timeout 300s -run 'TestVaultSignInRead_' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0 total=0
mut() { # mut <label> <function of main.go> <python regex> <replacement>: exactly one match inside that function
  local label=$1 fn=$2 pat=$3 rep=$4 P res mrc
  total=$((total+1))
  P=$(mktemp -d -p "$W") || { fails=$((fails+1)); return; }
  cp -a . "$P/agent"
  if ! python3 - "$P/agent/main.go" "$fn" "$pat" "$rep" <<'PY'
import re, sys
p, fn, pat, rep = sys.argv[1:5]
s = open(p).read()
i = s.index('\nfunc ' + fn + '(')
j = s.index('\n}\n', i)
n, c = re.subn(pat, rep, s[i:j])
if c != 1 or n == s[i:j]: sys.exit(1)
open(p, 'w').write(s[:i] + n + s[j:])
PY
  then echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); rm -rf "$P"; return; fi
  res=$(cd "$P/agent" && "${RUN[@]}" 2>&1); mrc=$?
  score_mutant "$label" "$mrc" "$res" || fails=$((fails+1))
  rm -rf "$P"
}
VERIFY='v\.Sig != "" && !verifyVault\(v, dk\)'
mut "V1 lastSealOf without the verify" lastSealOf "$VERIFY" 'false'
mut "V2 the roam-in hand-off without the verify" telHandoffRoamInGuarded "$VERIFY" 'false'
mut "V3 the resume hand-off without the verify" telHandoffResume "$VERIFY" 'false'
mut "V4 the live-session hand-off without the verify" stageTelInboxForLiveSession "$VERIFY" 'false'
mut "V5 the roam-in hand-off opens what the ref names by then" telHandoffRoamInGuarded \
  'openVaultDKSE\(v, name, pass, seKey\)' 'resolveDK("s3", name, pass, seKey)'
mut "V6 noteLastRound without the verify" noteLastRound "dk != nil && $VERIFY" 'false'
mut "V7 LASTSEAL opens the vault a second time" handleRoamIn \
  'lastSealOf\(headVault, headDK\)' 'lastSealOf(headVault, openVaultDKSE(headVault, name, pass, seKey))'
mut "V8 lastSealOf without its nil-key check" lastSealOf 'v == nil \|\| dk == nil' 'v == nil'
[ "$fails" -eq 0 ] || { echo "== $fails of $total mutations not convicted"; exit 1; }
echo "== all $total mutations convicted"
