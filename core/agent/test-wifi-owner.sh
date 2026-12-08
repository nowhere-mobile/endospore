#!/usr/bin/env bash
# test-wifi-owner.sh [--mutate] -- runs wifi_owner_test.go, gate_only_verbs_test.go and the log-name scan
# (NWP-20261220-15: GET-WIFI-OWNER / PUT-WIFI-OWNER, docs/wifi-retention-spec.md §2.4). --mutate re-runs them against
# wifi_owner.go, main.go and owner_key.go with one rule broken in turn, restoring all three files on exit. Each mutant
# must be CONVICTED by a `--- FAIL`; one that fails to apply, or fails to compile, counts as a failure. The control
# (a reworded comment) must pass.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
WO=wifi_owner.go
MAIN=main.go
OK=owner_key.go
RUN=(go test -count=1 -run 'TestWifiOwner|TestGateOnly|TestNoLogPrintsAProfileNameOutsideQuotes' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

W=$(mktemp -d) || exit 2
trap 'cp -f "$W/wo.orig" "$WO" 2>/dev/null; cp -f "$W/main.orig" "$MAIN" 2>/dev/null; cp -f "$W/ok.orig" "$OK" 2>/dev/null; rm -rf "$W"' EXIT
cp "$WO" "$W/wo.orig"
cp "$MAIN" "$W/main.orig"
cp "$OK" "$W/ok.orig"
fails=0
restore() { cp "$W/wo.orig" "$WO"; cp "$W/main.orig" "$MAIN"; cp "$W/ok.orig" "$OK"; }
# apply <file> <python-regex pattern> <replacement>: exactly one match, or a non-zero exit.
apply() {
  python3 - "$1" "$2" "$3" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
if len(re.findall(pat,s,flags=re.S))!=1: sys.exit(1)
n=re.sub(pat,lambda m:m.expand(rep),s,count=1,flags=re.S)
if n==s: sys.exit(1)
open(p,'w').write(n)
PY
}
# mut <label> <file> <pattern> <replacement>: the mutant must apply, compile and fail a test.
mut() {
  local res rc
  if ! apply "$2" "$3" "$4"; then echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); restore; return; fi
  res=$("${RUN[@]}" 2>&1); rc=$?
  score_mutant "$1" "$rc" "$res" || fails=$((fails+1))
  restore
}
# control <label> <file> <pattern> <replacement>: the change must apply and the suite must still pass.
control() {
  local res rc
  if ! apply "$2" "$3" "$4"; then echo "  INERT     $1 -- the control did not apply"; fails=$((fails+1)); restore; return; fi
  res=$("${RUN[@]}" 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then echo "  survived  $1 (control)"; else echo "  FAILED    $1 -- the control must pass"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
  restore
}
mut "W1 the cap check removed from PUT" "$WO" ' \|\| n > wifiOwnerMax \{' ' {'
mut "W2 an absent file answered OK with no lines" "$WO" 'fmt\.Fprint\(conn, "NONE\\n"\)' 'fmt.Fprint(conn, "OK\\n")'
mut "W3 a malformed file answered NONE" "$WO" 'wifiOwnerUnreadable\(conn, "format"\)' 'fmt.Fprint(conn, "NONE\\n")'
mut "W4 PUT written in place, not temp+rename" "$WO" 'publishDeviceFlag\(wifiOwnerPath, wifiOwnerBody\(salt, hs\)\)' 'os.WriteFile(wifiOwnerPath, wifiOwnerBody(salt, hs), 0o600)'
mut "W5 the duplicate check removed" "$WO" ' \|\| seen\[h\] \{' ' {'
mut "W6 GET-WIFI-OWNER dropped from concurrentSafeCmd" "$MAIN" '\tcase "GET-WIFI-OWNER":\n\t\treturn true\n' ''
mut "W7 PUT-WIFI-OWNER dropped from gateOnlyCmd" "$OK" 'case "GET-WIFI-OWNER", "PUT-WIFI-OWNER":' 'case "GET-WIFI-OWNER":'
mut "W8 a hash printed in the ERR line" "$WO" 'wifiOwnerUnreadable\(conn, "format"\)' 'wifiOwnerUnreadable(conn, "format "+string(b))'
control "C1 a comment reworded" "$WO" '// wifiOwnerHex reports whether line is prefix' '// wifiOwnerHex says whether line is prefix'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
