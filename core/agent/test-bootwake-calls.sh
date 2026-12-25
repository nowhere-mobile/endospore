#!/usr/bin/env bash
# test-bootwake-calls.sh [--mutate] -- runs boot_wake_test.go (NWP-20261114-05): the daemon's calls of roamd's bootwake
# op after GRANT-PERMS' seed-home and after each later RESTORE-ODDATA that restored a package, and (NWP-20261211-11) its
# VPN-only op after each later RESTORE-ODDATA that answered `OK NOSRC`, and (NWP-20261230-02) the one convsettle op
# convergeSettleDelay after the last wake that sent something, and (NWP-20270105-03) coldlock_recsnap_test.go too: the
# recbase op after the bootwake, only while that session is still signed in, and the cold lock's removal of the record
# base snapshot before the STOP, and (NWP-20270105-06) the lock-free BOOTWAKE-UPDATED <pkg>
# verb, the one-package wake after an app update. --mutate re-runs it with
# each call or gate broken in turn, restoring the files on exit. Each mutant must be CONVICTED by a `--- FAIL`; one
# that fails to apply or to compile counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES=(boot_wake.go main.go app_code.go coldlock_evict.go)
trap 'for f in "${FILES[@]}"; do [ -f "$W/$f.orig" ] && cp -f "$W/$f.orig" "$f"; done; rm -rf "$W"' EXIT
RUN=(go test -count=1 -run 'TestGrantTail_|TestBootWakeGate_|TestRestoreOdData|TestBootWakeVpnOnly_|TestConvergeSettleCall_|TestRecSnapAtLock_|TestBootWakeUpdated_' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

for f in "${FILES[@]}"; do cp "$f" "$W/$f.orig"; done
fails=0
mut() { # mut <label> <file> <python-regex pattern> <repl>
  local label="$1" file="$2" res rc
  if ! python3 - "$file" "$3" "$4" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
  then
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); cp -f "$W/$file.orig" "$file"; return
  fi
  res=$("${RUN[@]}" 2>&1); rc=$?
  score_mutant "$label" "$rc" "$res" || fails=$((fails+1))
  cp -f "$W/$file.orig" "$file"
}
SEED='(\tverdict := strings\.TrimSpace\(seedHomeOp\(dest, uid\)\)\n\tfmt\.Fprintf\(os\.Stderr, "\[logind\] seed-home user[^\n]*\n)'
BOOT='(\tr := strings\.TrimSpace\(bootWakeOp\(dest, uid, ""\)\)\n\tfmt\.Fprintf\(os\.Stderr, "\[logind\] bootwake user[^\n]*\n)'
mut "B1 bootwake before seed-home" boot_wake.go "$SEED$BOOT" '\2\1'
mut "B2 no bootwake in grantTail" boot_wake.go 'bootWakeOp\(dest, uid, ""\)' '"BOOTWAKE 0 0"'
mut "B3 the gate never cleared at roam-in" main.go '\tbootWakeGate\.clear\(\)[^\n]*\n' ''
mut "B4 the restore tail ignores the gate" boot_wake.go '&& bootWakeGate\.armed\(uid\)' '&& true'
mut "B5 the restore tail fires on OK NOSRC" boot_wake.go 'reply == "OK "\+pkg' 'strings.HasPrefix(reply, "OK ")'
mut "B6 the gate never armed at grant" main.go '\tbootWakeGate\.arm\(uid\)\n' ''
# NWP-20261211-11: the VPN-only op after `OK NOSRC`. Each names the assertion that convicts it.
mut "N1 the VPN-only tail never fires (TestBootWakeVpnOnly_NosrcAfterGrantRunsTheVpnOnlyOp)" boot_wake.go \
  'return reply == "OK NOSRC" && bootWakeGate\.armed\(uid\)' 'return false'
mut "N2 the VPN-only tail fires on OK <pkg> (TestBootWakeVpnOnly_RestoredPackageRunsTheBroadcastOpOnly)" boot_wake.go \
  'reply == "OK NOSRC" &&' '(reply == "OK NOSRC" || reply == "OK "+pkg) &&'
mut "N3 the VPN-only tail ignores the gate (TestBootWakeVpnOnly_NosrcWithTheGateNotArmedForTheUidRunsNothing)" boot_wake.go \
  'reply == "OK NOSRC" && bootWakeGate\.armed\(uid\)' 'reply == "OK NOSRC"'
mut "N4 the VPN-only op loses its kind (TestBootWakeVpnOnly_NosrcAfterGrantRunsTheVpnOnlyOp)" boot_wake.go \
  '"vpnonly", pkg' '"", pkg'
# NWP-20261230-02: the settle op after a wake that sent something. Each names the test that convicts it.
mut "S1 grantTail starts no settle (TestConvergeSettleCall_AfterGrantTail)" boot_wake.go \
  '(fmt\.Fprintf\(os\.Stderr, "\[logind\] bootwake user %s -> %s\\n", uid, r\)\n)\tif bootWakeSentSome\(r\) \{\n\t\tconvergeSettleSoon\(dest, uid\)\n\t\}\n' '\1'
mut "S2 every wake runs its own settle, no generation check (TestConvergeSettleCall_CoalescesWakes)" boot_wake.go \
  '\t\tif s\.gen != g \{\n\t\t\ts\.mu\.Unlock\(\)\n\t\t\tcontinue\n\t\t\}\n' ''
mut "S3 a wake that sent nothing starts a settle (TestConvergeSettleCall_NothingSentNoOp)" boot_wake.go \
  'return err == nil && n > 0' 'return err == nil && n >= 0'
mut "S4 the settle ignores the signed-in uid (TestConvergeSettleCall_OtherUidNoOp)" boot_wake.go \
  'sUID != uid \{' 'false && sUID != uid {'
# NWP-20270105-03: the recbase op after home and the cold lock's snapshot removal. Each names the test that convicts it.
mut "RB1 grantTail sends no recbase (TestGrantTail_RecBaseAfterBootWake)" boot_wake.go \
  'rb := recBaseOp' 'rb := func(dest, name, pass, uid, se string) string { return "OK" }'
mut "RB2 the recbase ignores the signed-in uid (TestGrantTail_RecBaseOnlyForTheSignedInUser)" boot_wake.go \
  'name != "" && sUID == uid \{' 'name != "" && (sUID == uid || true) {'
mut "RB3 the cold lock keeps the snapshot (TestRecSnapAtLock_RemovedBeforeTheStop)" main.go \
  '\tdropRecSnapAtLock\(dest, uid\)\n' ''
mut "RB4 the uid guard dropped (TestRecSnapAtLock_RemovesOnlyItsUID)" coldlock_evict.go \
  'if dest == "" \|\| !allDigits\(uid\) \{' 'if dest == "" {'
# NWP-20270105-06: the BOOTWAKE-UPDATED verb. Each names the test that convicts it.
mut "BU1 the verb ignores the gate (TestBootWakeUpdated_UnarmedRunsNothing)" boot_wake.go \
  'if !bootWakeGate\.armed\(uid\) \{\n\t\treturn "OK UNARMED"' 'if false {\n\t\treturn "OK UNARMED"'
mut "BU2 the verb ignores the caller (TestBootWakeUpdated_OtherCallerDenied)" boot_wake.go \
  'if !sessionCaller\(conn, uid\) \{\n\t\treturn "DENIED"' 'if false {\n\t\treturn "DENIED"'
mut "BU3 the verb takes any package name (TestBootWakeUpdated_BadPackageRefused)" boot_wake.go \
  'if !validPkgName\(pkg\) \{' 'if false {'
mut "BU4 the verb queues a second wake of a busy package (TestBootWakeUpdated_OneAtATimePerPackage)" boot_wake.go \
  'if bootWakeUpdatedBusy\[pkg\] \{' 'if false {'
mut "BU5 the verb waits on sessionMu (TestBootWakeUpdated_IsConcurrentSafe)" main.go \
  '\t\t"BOOTWAKE-UPDATED",\n' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
