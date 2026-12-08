#!/usr/bin/env bash
# test-logout-wallet.sh [--mutate] -- runs logout_wallet_test.go (NWP-20261017-02; the store retry and the forget
# line's outcome, NWP-20261220-10); --mutate re-runs it against logout_wallet.go / wallet_lock.go / main.go with each
# guard broken in turn, restoring the files on exit. Each mutant must be CONVICTED by a real `--- FAIL`; one that
# fails to apply or to compile is a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
LW=logout_wallet.go; WL=wallet_lock.go; MAIN=main.go
RUN=(go test -count=1 -run 'TestLogoutWallet_' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
echo "$out" | grep -E '^(--- |ok|FAIL|PASS)' | tail -15
[ $rc -eq 0 ] || { echo FAILED; exit 1; }
[ "${1:-}" = --mutate ] || exit 0

for f in "$LW" "$WL" "$MAIN"; do cp "$f" "$f.orig"; done
trap 'for f in "$LW" "$WL" "$MAIN"; do mv -f "$f.orig" "$f"; done' EXIT
fails=0
mut() { # mut <label> <file> <regex pattern> <repl>
  python3 - "$2" "$3" "$4" <<'PY' || { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,lambda m: rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
  local res mrc
  res=$("${RUN[@]}" 2>&1); mrc=$?
  score_mutant "$1" "$mrc" "$res" || fails=$((fails+1))
  for f in "$LW" "$WL" "$MAIN"; do cp "$f.orig" "$f"; done
}
mut "M1 publish from the file, not the copy" "$LW" 'sealWalletValueDurable\("s3", name, pass, dk, wp, &w, basis, gen, proven\)' 'sealWalletDurable("s3", name, pass, dk, wp)'
mut "M2 bytes check removed" "$WL" '\|\| !bytes\.Equal\(cur, basis\)' '|| (false && !bytes.Equal(cur, basis))'
mut "M3 generation check removed from the drop" "$WL" 'if !walletAtGeneration\(walletPath, gen\) \{\n\t\treturn false, "the wallet changed hands"' 'if false && !walletAtGeneration(walletPath, gen) {
		return false, "the wallet changed hands"'
mut "M4 file removed on a publish error" "$LW" 'if err != nil \{\n(\t\t\tfmt\.Fprintf\(os\.Stderr, "\[logind\] logout wallet user %s: NOT)' 'if err != nil {
			os.Remove(wp)
			fmt.Fprintf(os.Stderr, "[logind] logout wallet user %s: NOT'
mut "M5a call removed" "$MAIN" '\t\tgoSafe\("logout-wallet", func\(\) \{\n\t\t\tlogoutRenewStep[^\n]*\n.*?\n\t\t\}\)\n' ''
cp "$MAIN" "$MAIN.m5"
python3 - "$MAIN" <<'PY' || { echo "  INERT     M5b -- the failed-arm insertion did not apply"; fails=$((fails+1)); }
import sys
p=sys.argv[1]; s=open(p).read()
a='\t\tgoSafe("logout-wallet", func() {\n\t\t\tlogoutRenewStep(dest, name, pass, seFromHex(seSecret), lgen, uid)\n\t\t\tlogoutWalletThenForget(dest, name, pass, seFromHex(seSecret), lgen, uid)\n\t\t})\n'
k='\t\t\tfmt.Fprintf(os.Stderr, "[logind] logout seal %q user %s FAILED (%s) -> staying signed in, NOT reaping\\n"'
assert s.count(a)==1 and s.count(k)==1
s=s.replace(a,'').replace(k,a+k)
open(p,'w').write(s)
PY
res=$("${RUN[@]}" 2>&1); mrc=$?
score_mutant "M5b call moved into the failed arm" "$mrc" "$res" || fails=$((fails+1))
for f in "$LW" "$WL" "$MAIN"; do cp "$f.orig" "$f"; done; rm -f "$MAIN.m5"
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
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
