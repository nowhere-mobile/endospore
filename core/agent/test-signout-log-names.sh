#!/usr/bin/env bash
# test-signout-log-names.sh [--mutate] -- runs signout_log_names_test.go (NWP-20261127-03, docs/backlog.md, "The
# sign-out renewal's login.log line keeps the profile name in cleartext until the next reap or boot: it is written
# after the reap's log scrub"): the lines handleLogout's "logout-wallet" goroutine writes beside the reap -- the
# sign-out renewal's, the wallet step's and payRentGenRule's under the sign-out rule -- name only the user, and their
# error text holds no spelling of the profile's name. --mutate re-runs it against a COPY of the package with each
# guard broken in turn; the tree is never touched. Each mutant must be CONVICTED by a `--- FAIL` of the test named
# beside it; one that fails to apply or to compile, or that only another test catches, is a failure.
#   M1 the renewal's error line prints %q name again       M2 its error text is logSafeStoreErr alone
#   M3 the recover is bestEffortPanic(..., name, ...)      M4 the wallet step's error text is logSafeErrText alone
#   M5 payRentWho names the profile on the sign-out rule
# NWP-20270107-39 (docs/backlog.md, "Five lines of the agent write the names of a person's apps into `roam.log` in a form
# that the scrub at the sign-out leaves in place"): five lines of main.go print a count of a person's apps. The
# TestSignoutLogNames_AppList... tests make the agent print each one and run it through roamd's scrub (read from
# ../vendor-common/bin/nowhere_roamd.sh) and the issue report's; one in log_name_scan_test.go scans the source.
#   L1 to L5 each puts one line's list back                L6 the source scan sees no list
# NWP-20270108-35 (docs/backlog.md, "Four log lines of the agent print one app's package name without quotes, a form the
# scrub leaves in place"): two [fetchapp] lines, the [heal] line and the gate alarm's silence line name no app. The
# TestSignoutLogNames_OneApp... tests make the agent print each one and run it through the same two scrubs.
#   L7 the cancel line prints the package                  L8 the failed-download line prints it
#   L9 that line prints the APK's file name                L10 the heal line prints the package
#   L11 the alarm line prints it                           L12 fetchAndVerify's HTTP error holds the URL
#   L13 fetchErrText returns the raw error text
# --mutate first runs one copy with no mutation, which must pass: a copy that fails by itself would convict anything.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
. ./suite-report.sh
RUN=(go test -count=1 -timeout 300s -run 'TestSignoutLogNames' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
# The copy sits beside a link to the real ../vendor-common, because the scrub program is read from there.
VC=$(cd ../vendor-common && pwd) || exit 2
copy() { cp -a . "$1/agent" && rm -f "$1"/agent/*.orig && ln -s "$VC" "$1/vendor-common"; } # copy <root>
C=$(mktemp -d -p "$W") && copy "$C" || { echo "FAILED: the unmutated copy was not made"; exit 1; }
out=$(cd "$C/agent" && "${RUN[@]}" 2>&1); rc=$?
rm -rf "$C"
report_plain_run "$rc" "$out" || { echo "the copy with no mutation fails, so no mutant can be judged"; exit 1; }
mut() { # mut <label> <test that must convict it> <file> <python expression over s: the mutated text, or None>
  local label=$1 want=$2 file=$3 expr=$4 P res mrc
  P=$(mktemp -d -p "$W") || { fails=$((fails+1)); return; }
  copy "$P" || { echo "  INERT     $label -- the package copy failed"; fails=$((fails+1)); rm -rf "$P"; return; }
  if ! (cd "$P/agent" && python3 - "$file" "$expr" <<'PY'
import re, sys
p, expr = sys.argv[1:3]
s = open(p).read()
n = eval(expr)
if n is None or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
  ); then echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); rm -rf "$P"; return; fi
  res=$(cd "$P/agent" && "${RUN[@]}" 2>&1); mrc=$?
  if ! score_mutant "$label" "$mrc" "$res"; then
    fails=$((fails+1))
  elif [[ "$res" != *"--- FAIL: $want"* ]]; then
    echo "  WRONG     $label -- no --- FAIL: $want"; fails=$((fails+1))
  fi
  rm -rf "$P"
}
one() { echo "(lambda r: r[0] if r[1] == 1 else None)(re.subn($1, $2, s, count=1))"; }
mut "M1 the renewal's error line prints %q name" TestSignoutLogNames_TheFreeTier402LineNamesOnlyTheUser logout_renew.go \
  "$(one "r'(case err != nil:\n\t\tfmt\.Fprintf\(os\.Stderr, \"\[logind\] signout-renewal )user %s: error \(%s\)(.{2}\", )uid,'" "lambda m: m.group(1) + '%q user %s: error (%s)' + m.group(2) + 'name, uid,'")"
mut "M2 the renewal's error text is logSafeStoreErr alone" TestSignoutLogNames_TheFreeTier402LineNamesOnlyTheUser logout_renew.go \
  "$(one "r'(case err != nil:\n\t\tfmt\.Fprintf\([^\n]*, )redactNameIn\((logSafeStoreErr\(\"signout-renewal\", err\)), name\)\)'" "lambda m: m.group(1) + m.group(2) + ')'")"
mut "M3 the recover is bestEffortPanic with the name" TestSignoutLogNames_EveryOtherBranchNamesOnlyTheUser/recover logout_renew.go \
  "$(one "r'signOutRenewalPanic\(uid, name, recover\(\)\)'" "'bestEffortPanic(\"signout-renewal\", name, recover())'")"
mut "M4 the wallet step's error text is logSafeErrText alone" TestSignoutLogNames_TheWalletStepErrorRedactsTheName logout_wallet.go \
  "$(one "r'redactNameIn\((logSafeErrText\(err\)), name\)'" "lambda m: m.group(1)")"
mut "M5 payRentWho names the profile on the sign-out rule" TestSignoutLogNames_PayRentLinesUnderTheSignOutRule/sign-out billing.go \
  "$(one "r'(if rule == renewSignOut \{\n\t\treturn )\"\(sign-out renewal\)\"'" "lambda m: m.group(1) + 'logProfile(name)'")"
mut "L1 the deleted-apps line lists them" TestSignoutLogNames_AppListDeleted main.go \
  "$(one "r'(the account has deleted)(.n\", logProfile\(profile\), len\(removed\))\)'" "lambda m: m.group(1) + ': %v' + m.group(2) + ', removed)'")"
mut "L2 the refused-claims line lists them" TestSignoutLogNames_AppListClaims main.go \
  "$(one "r'(another device holds them)(.n\",\s+logProfile\(profile\), len\(claimsRefused\))\)'" "lambda m: m.group(1) + ': %v' + m.group(2) + ', claimsRefused)'")"
mut "L3 the presence refusal lists the apps" TestSignoutLogNames_AppListPresence main.go \
  "$(one "r'(nothing declared their removal)(\.[^\n]*, len\(vanished\))\)'" "lambda m: m.group(1) + ': %v' + m.group(2) + ', vanished)'")"
mut "L4 the inferred-intent line lists the unexplained apps" TestSignoutLogNames_AppListInferred main.go \
  "$(one "r'%d package\(s\) unexplained(\)[^\n]*\n\s+logProfile\(profile\), )len\(unexplained\)'" "lambda m: 'unexplained: %v' + m.group(1) + 'unexplained'")"
mut "L5 the blind-package line lists the apps" TestSignoutLogNames_AppListBlind main.go \
  "$(one "r'(refusal blocked by %d package\(s\))( [^\n]*, len\(pkgs\))\)'" "lambda m: m.group(1) + ': %s' + m.group(2) + ', strings.Join(pkgs, \", \"))'")"
mut "L6 the source scan sees no list" TestSignoutLogNames_AppListScan log_name_scan_test.go \
  "$(one "r'appListIdents\[id\.Name\] \{'" "'false && appListIdents[id.Name] {'")"
mut "L7 the cancel line prints the package" TestSignoutLogNames_OneAppFetchCancel catalog.go \
  "$(one "r'fmt\.Fprint\((os\.Stderr, \"\[fetchapp\] )(cancelled for a sign-out \(Q116\).n\")\)'" "lambda m: 'fmt.Fprintf(' + m.group(1) + '%s: ' + m.group(2) + ', pkg)'")"
mut "L8 the failed-download line prints the package" TestSignoutLogNames_OneAppFetchFail catalog.go \
  "$(one "r'(\"\[fetchapp\] )(apk %d of %d: %s.n\", )(i\+1, )'" "lambda m: m.group(1) + '%s ' + m.group(2) + 'pkg, ' + m.group(3)")"
mut "L9 the failed-download line prints the APK's file name" TestSignoutLogNames_OneAppFetchFail catalog.go \
  "$(one "r'(\"\[fetchapp\] )(apk %d of %d: %s.n\", )(i\+1, )'" "lambda m: m.group(1) + '%s ' + m.group(2) + 'nm, ' + m.group(3)")"
mut "L10 the heal line prints the package" TestSignoutLogNames_OneAppHeal media_heal.go \
  "$(one "r'(\[heal\] a file )(stays deferred: %s.n\", )'" "lambda m: m.group(1) + 'of %s ' + m.group(2) + 'healPkgOf(rel), '")"
mut "L11 the alarm line prints the package" TestSignoutLogNames_OneAppGateAlarm main.go \
  "$(one "r'(gate alarm: silence )(in user %d -> %s.n\", )(uid, out)'" "lambda m: m.group(1) + '%s ' + m.group(2) + 'pkg, ' + m.group(3)")"
mut "L12 fetchAndVerify's HTTP error holds the URL" TestSignoutLogNames_OneAppFetchFail catalog.go \
  "$(one "r'fmt\.Errorf\(\"HTTP %d\", resp'" "'fmt.Errorf(\"%s -> HTTP %d\", url, resp'")"
mut "L13 fetchErrText returns the raw error text" TestSignoutLogNames_OneAppFetchErrText catalog.go \
  "$(one "r'(func fetchErrText\(err error\) string \{\n)'" "lambda m: m.group(1) + '\treturn err.Error()\n'")"
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
