#!/usr/bin/env bash
# test-logout-wallet.sh [--mutate] -- runs logout_wallet_test.go (NWP-20261017-02; the store retry and the forget
# line's outcome, NWP-20261220-10); --mutate re-runs it against logout_wallet.go / wallet_lock.go / main.go with each
# guard broken in turn. Each mutant must be CONVICTED by a real `--- FAIL`; one that fails to apply or to compile is a
# failure.
# NWP-20270103-08: MUTJOBS=<n> (default 1, the serial run) judges n mutants at once through ci/mutjobs.sh. The parent
# writes each mutant's file to its own copy under $W (`mktemp -d -p "$W"`) and the judge reads it through
# `go test -overlay`, so no mutant edits the package. A whole-package copy is not needed: each mutant changes one file,
# and no TestLogoutWallet_ test reads a source file. Each judge has its own copy under $W and nothing else, so the
# judges share nothing; the verdicts print in declaration order.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
LW=logout_wallet.go; WL=wallet_lock.go; MAIN=main.go
RUN=(go test -count=1 -run 'TestLogoutWallet_' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
echo "$out" | grep -E '^(--- |ok|FAIL|PASS)' | tail -15
[ $rc -eq 0 ] || { echo FAILED; exit 1; }
[ "${1:-}" = --mutate ] || exit 0

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
fails=0
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
# judge <label> <mutant dir>: one mutant's verdict, run as a job by mj_run; it reads the mutant through the overlay
# in <mutant dir>, prints the verdict block of score_mutant and removes its copy.
judge() {
  local fails=0 res mrc
  res=$(go test -overlay "$2/ov.json" "${RUN[@]:2}" 2>&1); mrc=$?
  score_mutant "$1" "$mrc" "$res" || fails=$((fails+1))
  rm -rf "$2"
  return "$fails"
}
mut() { # mut <label> <file> <regex pattern> <repl>: exactly one substitution in a copy of <file> under $W, or INERT
  local d
  d=$(mktemp -d -p "$W" mut.XXXX) || { mj_now "  INERT     $1 -- no temp dir" 1; return; }
  python3 - "$2" "$d/$2" "$3" "$4" <<'PY' || { mj_now "  INERT     $1 -- the mutation did not apply" 1; rm -rf "$d"; return; }
import re,sys
p,dst,pat,rep=sys.argv[1:5]
s=open(p).read()
n,c=re.subn(pat,lambda m: rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(dst,'w').write(n)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$2" "$d/$2" > "$d/ov.json"
  mj_run "$1" judge "$1" "$d"
}
mut "M1 publish from the file, not the copy" "$LW" 'sealWalletValueDurable\("s3", name, pass, dk, wp, &w, basis, gen, proven\)' 'sealWalletDurable("s3", name, pass, dk, wp)'
mut "M2 bytes check removed" "$WL" '\|\| !bytes\.Equal\(cur, basis\)' '|| (false && !bytes.Equal(cur, basis))'
mut "M3 generation check removed from the drop" "$WL" 'if !walletAtGeneration\(walletPath, gen\) \{\n\t\treturn false, "the wallet changed hands"' 'if false && !walletAtGeneration(walletPath, gen) {
		return false, "the wallet changed hands"'
mut "M4 file removed on a publish error" "$LW" 'if err != nil \{\n(\t\t\tfmt\.Fprintf\(os\.Stderr, "\[logind\] logout wallet user %s: NOT)' 'if err != nil {
			os.Remove(wp)
			fmt.Fprintf(os.Stderr, "[logind] logout wallet user %s: NOT'
mut "M5a call removed" "$MAIN" '\t\tgoSafe\("logout-wallet", func\(\) \{\n\t\t\tlogoutRenewStep[^\n]*\n.*?\n\t\t\}\)\n' ''
# M5b: two edits of one copy of main.go (the call removed, then put back in the failed arm), judged as one mutant.
# A failed mktemp is a failed mutant, never an exit: an exit here would remove $W under the running judges.
if ! m5=$(mktemp -d -p "$W" mut.XXXX); then
  mj_now "  INERT     M5b -- no temp dir" 1
elif python3 - "$MAIN" "$m5/$MAIN" <<'PY'
import sys
p,dst=sys.argv[1:3]; s=open(p).read()
a='\t\tgoSafe("logout-wallet", func() {\n\t\t\tlogoutRenewStep(dest, name, pass, seFromHex(seSecret), lgen, uid)\n\t\t\tlogoutWalletThenForget(dest, name, pass, seFromHex(seSecret), lgen, uid)\n\t\t})\n'
k='\t\t\tfmt.Fprintf(os.Stderr, "[logind] logout seal %q user %s FAILED (%s) -> staying signed in, NOT reaping\\n"'
assert s.count(a)==1 and s.count(k)==1
s=s.replace(a,'').replace(k,a+k)
open(dst,'w').write(s)
PY
then
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$MAIN" "$m5/$MAIN" > "$m5/ov.json"
  mj_run "M5b call moved into the failed arm" judge "M5b call moved into the failed arm" "$m5"
else
  mj_now "  INERT     M5b -- the failed-arm insertion did not apply" 1; rm -rf "$m5"
fi
mut "M6 proven check removed" "$LW" 'if !proven \{\n\t\treturn logoutWalletResult\{\}, errWalletNotRestored\n\t\}' 'proven = true'
mut "M7 removal outcome ignored" "$WL" 'if len\(left\) > 0 \{' 'if false && len(left) > 0 {'
# NWP-20261220-10: the retry of a store failure, its bound and its stops, and the forget line's outcome.
mut "M8 no retry (W1)" "$LW" 'for _, d := range logoutWalletRetryDelays \{' 'for _, d := range logoutWalletRetryDelays[:0] {'
mut "M9 a deterministic refusal retried (W2)" "$LW" 'if !errors\.Is\(err, errLogoutWalletStore\) \{\n\t\t\tbreak' 'if err == nil {
			break'
mut "M10 the attempt bound removed (W3)" "$LW" 'for _, d := range logoutWalletRetryDelays \{\n' 'for i := 0; ; i++ {
		d := logoutWalletRetryDelays[i%len(logoutWalletRetryDelays)]
'
mut "M11 the generation check before a retry dropped (W4)" "$LW" 'if !walletAtGeneration\(wp, lgen\) \{\n\t\t\tlogoutWalletStopped' 'if false && !walletAtGeneration(wp, lgen) {
			logoutWalletStopped'
mut "M12 the forget called after a stop (W4)" "$LW" '\t\t\tlogoutWalletStopped\(uid\)\n\t\t\treturn\n' '			logoutWalletStopped(uid)
			forgetSessionKeys("sign-out wallet published")
			return
'
mut "M13 the check after the last retried attempt dropped (W7)" "$LW" 'if !logoutWalletStillOurs\(wp, lgen, r\) \{' 'if false && !logoutWalletStillOurs(wp, lgen, r) {'
mut "M14 the fixed published literal restored (W2/W3/W5)" "$LW" 'forgetSessionKeys\(logoutWalletForgetWhy\(r, err\)\)' 'forgetSessionKeys("sign-out wallet published")'
mut "M15 the drop's generation accepted unconditionally (W8)" "$LW" '\(r\.postGen != "" && walletAtGeneration\(wp, r\.postGen\)\)' 'r.postGen != ""'
mut "M16 the drop's generation never accepted (W1)" "$LW" ' \|\| \(r\.postGen != "" && walletAtGeneration\(wp, r\.postGen\)\)' ''
mut "M17 the drop's generation not captured under its lock (W1)" "$WL" '\t\tpostGen = g\n' '		_ = g
'
mut "M20 the drop's generation lost on a failed removal (W9)" "$WL" 'strings\.Join\(left, ", "\), postGen' 'strings.Join(left, ", "), ""'
mut "M21 the drop's generation accepted only on a full drop (W9)" "$LW" '\|\| \(r\.postGen != ""' '|| (r.dropped && r.postGen != ""'
mut "M18 the store sentinel not answered (W1)" "$LW" 'return target == errLogoutWalletStore' 'return false'
mut "M19 the reap queued behind the retry (W6)" "$MAIN" '(\t\t\tlogoutWalletThenForget\([^\n]*\n)(\t\t\}\)\n)(\t\treapOrReboot\(uid\)[^\n]*\n)' '			logoutWalletThenForget(dest, name, pass, seFromHex(seSecret), lgen, uid)
			reapOrReboot(uid)
		})
'
mj_drain; fails=$((fails + MJ_FAILS))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
