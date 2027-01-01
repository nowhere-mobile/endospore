#!/usr/bin/env bash
# test-signin-home.sh [--mutate] -- runs signin_home_test.go with the sign-in summary, day summary and gate-only tests
# (NWP-20261211-16, backlog: "An issue report times the sign-in's restore and grant but not the whole sign-in: no
# Unlock-to-home, no user switch, so a phone's sign-in time cannot be compared end to end"). The gate's SIGNIN-HOME
# appends `v=1 phase=home|create|switch ms=<n>` to the session's signin-summary.<uid>; a session issue report reads them as
# signin_home_ms, signin_create_ms and signin_switch_ms, and the day summary's signin line carries home=<n|->.
# NWP-20270102-17 adds the sign-in estimate (signin_estimate_test.go, TestSigninEst*): the bare vault's SignIns history,
# the seal's marker check, the range and its summary line, and SIGNIN-HOME's Unlock-only signin-home.last.
# NWP-20270103-09 adds the range's hand-off to the gate: the vault restore's signin-est, ROAM-IN's one SIGNINEST line
# and the file's removal at ROAM-IN's start and return (TestSigninEstStage, TestSigninEstRelay, TestSigninEstWiring).
# NWP-20270106-06 adds each kept sign-in's release and phase times: signin-home.last's long shape, the seal's judge, the
# `v=1 hist` lines and the report's signin_hist_<i> keys (TestSigninEstHist*).
# --mutate breaks signin_summary.go / signin_home.go / day_summary.go / owner_key.go / signin_estimate.go / main.go one
# part at a time and restores all six on exit. Each mutant must be CONVICTED by the named test's `--- FAIL`; one that fails to apply, or to compile, is a
# failure. The control (a comment edit) must survive.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
SUM=signin_summary.go
HOME_GO=signin_home.go
DAY=day_summary.go
OWN=owner_key.go
EST=signin_estimate.go
MAIN=main.go
trap 'for f in "$SUM" "$HOME_GO" "$DAY" "$OWN" "$EST" "$MAIN"; do [ -f "$W/$f.orig" ] && cp -f "$W/$f.orig" "$f"; done; rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" || exit 2
export TMPDIR="$W" GOTMPDIR="$W/gotmp"
RUN_RE='SigninHome|SigninSummary|DaySummary|GateOnly|TestSigninEst'
RUN=(go test -count=1 -timeout 600s -run "$RUN_RE" -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

for f in "$SUM" "$HOME_GO" "$DAY" "$OWN" "$EST" "$MAIN"; do cp "$f" "$W/$f.orig" || exit 2; done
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
      if [ "$rrc" -ne 0 ] && [[ "$res" == *"--- FAIL: $want ("* ]]; then echo "  convicted $label by $want"
      else echo "  SURVIVED  $label -- no --- FAIL: $want"; fails=$((fails+1)); fi
    done
  fi
  for f in "$SUM" "$HOME_GO" "$DAY" "$OWN" "$EST" "$MAIN"; do cp -f "$W/$f.orig" "$f"; done
}
mut "X1 home dropped from the phase shape" "$SUM" 'acct\|home\|create\|switch\) ms=' 'acct|create|switch) ms=' TestSigninHomeKeys
mut "X2 a later gate line adds instead of replacing" "$SUM" '\t\t\tif signinSummaryOnce\[m\[1\]\] \{\n\t\t\t\tphase\[m\[1\]\] = n\n.*?\t\t\t\tcontinue\n\t\t\t\}\n' '' TestSigninHomeLaterReplaces
mut "X3 the session-uid check removed" "$HOME_GO" 'live == "" \|\| live != uid \{' 'live == "#" {' TestSigninMemReap_InitialCheck_SigninHome
mut "X4 the ordering check removed" "$HOME_GO" 'if home < sw \|\| home < create \{' 'if home < 0 {' TestSigninHomeVerb
mut "X5 the day line's home field dropped" "$DAY" ' home=%s", daySummaryNow\(\)\.Unix\(\), strings\.Join\(parts, "\+"\), home\)' '", daySummaryNow().Unix(), strings.Join(parts, "+")) + strings.Repeat(home, 0)' TestDaySummarySigninHome
mut "X6 the gateOnlyCmd entry removed" "$OWN" '\tcase "SIGNIN-HOME":\n\t\treturn true\n' '' TestGateOnlyVerbs_RefuseARoamedPeer
# NWP-20270102-17: the sign-in estimate.
mut "S1 the dedupe removed" "$EST" 'o\.At == s\.At \{\n\t\t\t\tdup = true' 'o.At == s.At && false {\n\t\t\t\tdup = true' TestSigninEstAddedOnce
mut "S2 the per-unit cap removed" "$EST" 'per\[o\.Unit\] >= signinSamplesPerUnit \|\| ' '' TestSigninEstCaps
mut "S3 the 5/4 floor removed" "$EST" '\tif f := lo \* 5 / 4; hi < f \{\n\t\thi = f\n\t\}\n' '' TestSigninEstRange
mut "S4 the unit filter removed" "$EST" 'if s\.Unit == unit && signinSampleValid\(s\)' 'if signinSampleValid(s)' TestSigninEstOtherUnit
mut "S5 the marker check removed" "$EST" 'if name == "" \|\| name != profile \|\| uid != m\[1\] \{' 'if name == "#" && uid == "#" {' TestSigninEstSeal
mut "S6 the est line accepts a missing n" "$SUM" ' n=\(\[0-9\]\{1,3\}\)\$`\)' '(?: n=([0-9]{1,3}))?$`)' TestSigninEstSummary
mut "S7 a Create records a sample" "$HOME_GO" 'unlock := f\[4\] == "0"' 'unlock := f[4] != "#"' TestSigninEstHomeRecord
mut "S8 ROAM-IN keeps the last sample" "$MAIN" '\tsigninHomeForget\(dest\)\n' '' TestSigninEstHomeRecord
mut "S9 a scoped push drops its head's list" "$MAIN" '\tsigninsIdx := oldM\.SignIns ' '\tvar signinsIdx []signinSample; _ = oldM.SignIns ' TestSigninEstSealPush
mut "S10 a truncated est line refuses the file" "$SUM" 'l == strings\.TrimSpace\(signinSummaryEstPrefix\) \|\| ' '' TestSigninEstSummary
# NWP-20270103-09: the range handed to the gate during ROAM-IN.
mut "S11 the stage ignores NOWHERE_UNIT_SRC" "$EST" '\|\| os\.Getenv\("NOWHERE_UNIT_SRC"\) != "" \{\n\t\treturn\n\t\}\n\tlo, hi, n := signinRange' '{\n\t\treturn\n\t}\n\tlo, hi, n := signinRange' TestSigninEstStage
mut "S12 the relay sends on every call" "$EST" '\tif \*sent \{\n\t\treturn\n\t\}\n' '' TestSigninEstRelay
mut "S13 ROAM-IN keeps the last range" "$MAIN" '\n\tsigninEstForget\(dest\)\n' '\n' TestSigninEstWiring
mut "S14 the stage ignores the scope word" "$EST" 'if signinSummaryScope\[os\.Getenv\("NOWHERE_PHASE"\)\] != "vault" \|\| ' 'if ' TestSigninEstStage
mut "S15 the relay reads 65 bytes" "$EST" 'io\.LimitReader\(f, 64\)' 'io.LimitReader(f, 65)' TestSigninEstRelay
# NWP-20270106-06: the kept sign-ins' release and phase times.
mut "S16 a Create records the long shape" "$HOME_GO" '\tif unlock \{\n\t\tph := ' '\tif unlock || home >= 0 {\n\t\tph := ' TestSigninEstHistRecord
mut "S17 the seal reads 257 bytes" "$EST" 'const signinHomeLastMaxBytes = 256' 'const signinHomeLastMaxBytes = 257' TestSigninEstHistSeal
mut "S18 a bad Ph drops the whole sample" "$EST" '\t\ts\.Ver, s\.Ph = "", ""\n' '\t\tif s.Ph != "" {\n\t\t\ts.Ms = 0\n\t\t}\n\t\ts.Ver, s.Ph = "", ""\n' TestSigninEstHistSeal
mut "S19 the unit filter removed from the hist lines" "$EST" 's\.Unit == unit && signinSampleValid\(s\) && s\.Ver != ""' 'signinSampleValid(s) && s.Ver != ""' TestSigninEstHistSummary
mut "S20 the hist regexp accepts a missing fetched field" "$SUM" ' fetched=\(\?:-\|\[0-9\]\{1,12\}\)\)\$`\)' '(?: fetched=(?:-|[0-9]{1,12}))?)$`)' TestSigninEstHistStatus
mut "S21 the hist lines oldest first" "$EST" 'return mine\[i\]\.At > mine\[j\]\.At' 'return mine[i].At < mine[j].At' TestSigninEstHistSummary
mut "S22 a gate report keeps a caller's hist key" "$SUM" '\t\t\tdelete\(status, sent\)\n' '' TestSigninEstHistStatus
mut "S23 a manifest's pair is not judged" "$EST" '\*s = signinHistChecked\((signinSample\{Unit: d\.Unit[^\n]*\})\)\n' '*s = \1\n' TestSigninEstHistPush
mut "S24 a v or p of another type refuses the manifest" "$EST" 'Ph   json\.RawMessage `json:"p"`(.*?)Ph: text\(d\.Ph\)' 'Ph   string `json:"p"`\1Ph: d.Ph' TestSigninEstHistPush
mut "S25 an unreadable grant-timing file gives the long shape" "$EST" 'grant\["grant_timing"\]; bad' 'grant["grant_timing"]; bad && false' TestSigninEstHistRecord
mut "C0 a comment edit" "$HOME_GO" '// signinHomeAppend appends body to path in one write\.' '// signinHomeAppend appends body to path, in one write.'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
