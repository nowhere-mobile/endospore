#!/usr/bin/env bash
# test-ssaid-prep.sh [--mutate] -- runs ssaid_prep_test.go with the gate-only and state-tmpfs tests (NWP-20261211-07):
# SSAID-PREP starts SEED-SSAID's Argon2, vault read and head prefetch while the gate creates the user, and SEED-SSAID
# takes that result. Backlog row "A nearly empty profile takes about 85 s from submit to home; target under 60 s",
# cause (9). --mutate re-runs them against a COPY of core/agent and the chooser source under a temp root, broken nine
# ways in turn (P1-P9); the checked-out tree is never touched. Each mutant must be CONVICTED by a `--- FAIL` of the
# test named beside it; one that fails to apply, or fails to compile, counts as a failure. A comment edit (the
# control) must pass.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" "$W/tmp"
export GOTMPDIR="$W/gotmp" TMPDIR="$W/tmp"
RUN_RE='SsaidPrep|GateOnly|StateTmpfs'
RUN=(go test -count=1 -timeout 300s -run "$RUN_RE" .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

mkdir -p "$W/core/chooser"
cp -a . "$W/core/agent" || exit 2
cp -a ../chooser/src "$W/core/chooser/src" || exit 2
CA=core/chooser/src/com/nowhere/chooser/ChooserActivity.java
FILES=(core/agent/main.go core/agent/ssaid_prep.go core/agent/owner_key.go "$CA")
fails=0
# mut <label> <test that must convict it, or - for the control> <file under $W> <python-regex pattern> <replacement>
mut() {
  local label="$1" want="$2" file="$3" res rc f nl=$'\n'
  for f in "${FILES[@]}"; do cp -f "../../$f" "$W/$f" || exit 2; done
  python3 - "$W/$file" "$4" "$5" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  res=$(cd "$W/core/agent" && "${RUN[@]}" 2>&1); rc=$?
  if [ "$want" = - ]; then
    if [ "$rc" -eq 0 ]; then echo "  passed    $label"; else printf '%s\n' "$res"; echo "  FAILED    $label -- the control did not pass"; fails=$((fails+1)); fi
    return
  fi
  if [[ "$res" == *'build failed'* ]]; then echo "  BROKEN    $label -- the mutant did not compile"; fails=$((fails+1)); return; fi
  if [ "$rc" -ne 0 ] && [[ "$nl$res" == *"$nl--- FAIL: $want "* ]]; then echo "  convicted $label (by $want)"; return; fi
  printf '%s\n' "$res" | grep -E '^(--- FAIL|FAIL|ok)' || true
  echo "  SURVIVED  $label -- $want did not fail"; fails=$((fails+1))
}
mut "P1 handleSeedSsaid ignores the prepared slot" TestSsaidPrepHit core/agent/main.go \
  'uk, hit := takeSsaidPrep\(nm, pw\)' 'uk, hit := "", false'
mut "P2 the slot key omits the passphrase" TestSsaidPrepMismatch core/agent/ssaid_prep.go \
  'sha256\.Sum256\(\[\]byte\(nm \+ "\\x00" \+ pw\)\)' 'sha256.Sum256([]byte(nm + "\\x00"))'
mut "P3 no TTL check" TestSsaidPrepTTL core/agent/ssaid_prep.go \
  ' \|\| time\.Since\(s\.started\) >= ssaidPrepTTL' ''
mut "P4 the take does not wait on done" TestSsaidPrepOverlap core/agent/ssaid_prep.go \
  '\n\t<-s\.done\n' '\n'
mut "P5 the chooser sends SSAID-PREP after createAndManageUser" TestSsaidPrepChooserSendsBeforeCreate "$CA" \
  '(            // NWP-20261211-07: start the SSAID.*?"ssaid-prep"\)\.start\(\);\n            \}\n)(.*?gateTiming\("create-user"[^\n]*\n)' '\2\1'
mut "P6 SSAID-PREP not gate-only" TestSsaidPrepGateOnly core/agent/owner_key.go \
  '\tcase "SSAID-PREP":[^\n]*\n\t\treturn true\n' ''
mut "P7 done not closed on a panic" TestSsaidPrepPanic core/agent/ssaid_prep.go \
  'defer close\(s\.done\)[^\n]*\n(\t\ts\.uk = ssaidPrepKey\(nm, pw\)\n)' '\1\t\tclose(s.done)\n'
mut "P8 no expiry: an untaken slot stays in RAM" TestSsaidPrepExpires core/agent/ssaid_prep.go \
  '\n\tgoSafe\("ssaid-prep-expire", func\(\) \{ expireSsaidPrep\(s, ttl\) \}\)\n' '\n\t_ = ttl\n'
mut "P9 the expiry clears a newer slot" TestSsaidPrepExpires core/agent/ssaid_prep.go \
  'if ssaidPrepCur == s \{' 'if ssaidPrepCur != nil {'
mut "control: a comment edit" - core/agent/ssaid_prep.go \
  'belongs to a sign-in that never reached SEED-SSAID\.' 'belongs to a sign-in that did not reach SEED-SSAID.'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
