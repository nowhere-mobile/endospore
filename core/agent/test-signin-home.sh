#!/usr/bin/env bash
# test-signin-home.sh [--mutate] -- runs signin_home_test.go with the sign-in summary, day summary and gate-only tests
# (NWP-20261211-16, backlog: "An issue report times the sign-in's restore and grant but not the whole sign-in: no
# Unlock-to-home, no user switch, so a phone's sign-in time cannot be compared end to end"). The gate's SIGNIN-HOME
# appends `v=1 phase=home|create|switch ms=<n>` to the session's signin-summary.<uid>; a session issue report reads them as
# signin_home_ms, signin_create_ms and signin_switch_ms, and the day summary's signin line carries home=<n|->.
# --mutate breaks signin_summary.go / signin_home.go / day_summary.go / owner_key.go one part at a time and restores all
# four on exit. Each mutant must be CONVICTED by the named test's `--- FAIL`; one that fails to apply, or to compile, is a
# failure. The control (a comment edit) must survive.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
SUM=signin_summary.go
HOME_GO=signin_home.go
DAY=day_summary.go
OWN=owner_key.go
trap 'for f in "$SUM" "$HOME_GO" "$DAY" "$OWN"; do [ -f "$W/$f.orig" ] && cp -f "$W/$f.orig" "$f"; done; rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" || exit 2
export TMPDIR="$W" GOTMPDIR="$W/gotmp"
RUN_RE='SigninHome|SigninSummary|DaySummary|GateOnly'
RUN=(go test -count=1 -timeout 600s -run "$RUN_RE" -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

for f in "$SUM" "$HOME_GO" "$DAY" "$OWN"; do cp "$f" "$W/$f.orig" || exit 2; done
fails=0
# mut <label> <file> <python-regex> <replacement> <convicting test>... ; with no convicting test it is the control,
# which must pass.
mut() {
  local label="$1" file="$2" pat="$3" rep="$4" res rrc want f
  shift 4
  python3 - "$file" "$pat" "$rep" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  res=$("${RUN[@]}" 2>&1); rrc=$?
  if [[ "$res" == *'[build failed]'* ]]; then echo "  BROKEN    $label -- did not compile"; fails=$((fails+1))
  elif [ "$#" -eq 0 ]; then
    if [ "$rrc" -eq 0 ]; then echo "  survived  $label (control)"
    else echo "  CONTROL FAILED $label"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
  else
    for want in "$@"; do
      if [ "$rrc" -ne 0 ] && [[ "$res" == *"--- FAIL: $want"* ]]; then echo "  convicted $label by $want"
      else echo "  SURVIVED  $label -- no --- FAIL: $want"; fails=$((fails+1)); fi
    done
  fi
  for f in "$SUM" "$HOME_GO" "$DAY" "$OWN"; do cp -f "$W/$f.orig" "$f"; done
}
mut "X1 home dropped from the phase shape" "$SUM" 'acct\|home\|create\|switch\) ms=' 'acct|create|switch) ms=' TestSigninHomeKeys
mut "X2 a later gate line adds instead of replacing" "$SUM" '\t\t\tif signinSummaryOnce\[m\[1\]\] \{\n\t\t\t\tphase\[m\[1\]\] = n\n.*?\t\t\t\tcontinue\n\t\t\t\}\n' '' TestSigninHomeLaterReplaces
mut "X3 the session-uid check removed" "$HOME_GO" 'live == "" \|\| live != uid \{' 'live == "#" {' TestSigninHomeVerb
mut "X4 the ordering check removed" "$HOME_GO" 'if home < sw \|\| home < create \{' 'if home < 0 {' TestSigninHomeVerb
mut "X5 the day line's home field dropped" "$DAY" ' home=%s", daySummaryNow\(\)\.Unix\(\), strings\.Join\(parts, "\+"\), home\)' '", daySummaryNow().Unix(), strings.Join(parts, "+")) + strings.Repeat(home, 0)' TestDaySummarySigninHome
mut "X6 the gateOnlyCmd entry removed" "$OWN" '\tcase "SIGNIN-HOME":\n\t\treturn true\n' '' TestGateOnlyVerbs_RefuseARoamedPeer
mut "C0 a comment edit" "$HOME_GO" '// signinHomeAppend appends body to path in one write\.' '// signinHomeAppend appends body to path, in one write.'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
