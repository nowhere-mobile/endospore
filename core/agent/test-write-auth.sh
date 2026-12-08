#!/usr/bin/env bash
# test-write-auth.sh [--mutate] -- runs the write-authority cases (write_auth_test.go; NWP-20261215-02,
# docs/store-write-authorization.md §11.2-11.5): W = HMAC-SHA256(K, "nowhere-write-v1"), write_auth on every write
# request that names a profile, the P -> W registry, prior pairing and the !wauth record. --mutate re-runs them
# against a COPY of the package with each part broken in turn; the tree is never touched. Each mutant must be
# CONVICTED by a real `--- FAIL`; one that fails to apply or to compile is a failure. The control mutant (a comment)
# must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
. ./suite-report.sh
RUN=(go test -count=1 -timeout 300s -run 'TestWriteAuth' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
# apply <dir> <file> <python expression over s that returns the mutated text, or None when it does not apply>
apply() {
  local dir=$1 file=$2 expr=$3
  (cd "$dir" && python3 - "$file" "$expr" <<'PY'
import re, sys
p, expr = sys.argv[1:3]
s = open(p).read()
n = eval(expr)
if n is None or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
  )
}
# mut <label> <file> <expr>: the mutant must be convicted.
mut() {
  local label=$1 file=$2 expr=$3 P res rc
  P=$(mktemp -d -p "$W") || { fails=$((fails+1)); return; }
  cp -a . "$P/agent" && rm -f "$P"/agent/*.orig
  if ! apply "$P/agent" "$file" "$expr"; then
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); rm -rf "$P"; return
  fi
  res=$(cd "$P/agent" && "${RUN[@]}" 2>&1); rc=$?
  score_mutant "$label" "$rc" "$res" || fails=$((fails+1))
  rm -rf "$P"
}
# control <label> <file> <expr>: a mutant that changes no behaviour, which must SURVIVE.
control() {
  local label=$1 file=$2 expr=$3 P res rc nl=$'\n'
  P=$(mktemp -d -p "$W") || { fails=$((fails+1)); return; }
  cp -a . "$P/agent" && rm -f "$P"/agent/*.orig
  if ! apply "$P/agent" "$file" "$expr"; then
    echo "  INERT     $label -- the control did not apply"; fails=$((fails+1)); rm -rf "$P"; return
  fi
  res=$(cd "$P/agent" && "${RUN[@]}" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && [[ "$nl$res" == *"${nl}ok"* ]]; then echo "  survived  $label (control)"
  else echo "  CONTROL FAILED $label -- a no-op change failed the suite"; tail -n 15 <<<"$res"; fails=$((fails+1)); fi
  rm -rf "$P"
}
one() { echo "(lambda r: r[0] if r[1] == 1 else None)(re.subn($1, $2, s, count=1))"; }

# M1: TestWriteAuthKnownAnswer convicts it.
mut "M1 the label nowhere-write-v1 -> nowhere-write-v2" write_auth.go \
  "$(one "r'const writeAuthLabel = \"nowhere-write-v1\"'" "'const writeAuthLabel = \"nowhere-write-v2\"'")"
# M2: TestWriteAuthKnownAnswer convicts it (and TestWriteAuthIsNotTheHeadKeyAndCostsNoArgon2: the registry disagrees).
mut "M2 W keyed by the P string instead of K" write_auth.go \
  "$(one "r'return writeAuthOfKey\(deriveKey\(name, pass\)\)'" "'return writeAuthOfKey([]byte(profileRefV2(name, pass)))'")"
# M3: TestWriteAuthOnEveryWriteSender (leaseFreeExpire), _OutlivesTheKDFCache and _CapFlushSendsIt convict it.
mut "M3 write_auth dropped from leaseFreeExpire" billing.go \
  "$(one "r'(leaseReq\{Free: true, [^\n]*?), WriteAuth: writeAuthFor\(profile\)\}'" "lambda m: m.group(1) + '}'")"
# M4: TestWriteAuthOnEveryWriteSender (leaseEntitledExpire) and _CapFlushSendsIt (the 402 -> entitled lease) convict it.
mut "M4 write_auth dropped from leaseEntitledExpire" billing.go \
  "$(one "r'(leaseReq\{Tokens: tokens, [^\n]*?), WriteAuth: writeAuthFor\(profile\)\}'" "lambda m: m.group(1) + '}'")"
# M5: TestWriteAuthOnEveryWriteSender (writeCapBound), _OnTheDeleteTombstones and _CapFlushSendsIt (re-mint) convict it.
mut "M5 write_auth dropped from writeCapBound" billing.go \
  "$(one "r'capBoundReq\{Ref: ref, Profile: profile, WriteAuth: writeAuthFor\(profile\), '" "'capBoundReq{Ref: ref, Profile: profile, '")"
# M6: TestWriteAuthOnEntitlementAndRebind convicts it.
mut "M6 write_auth dropped from entitlement" billing.go \
  "$(one "r'\t\tbody\[\"write_auth\"\] = w\n'" "''")"
# M7: TestWriteAuthOutlivesTheKDFCacheAndEndsWithTheSession convicts it (20 profiles pass the 16-key reset).
mut "M7 the registry cleared on deriveKey's cache reset" main.go \
  "$(one "r'(\tif len\(deriveKeyCache\) >= 16 \{[^\n]*\n)'" "lambda m: m.group(1) + '\t\twriteAuthForget()\n'")"
# M8: TestWriteAuthOutlivesTheKDFCacheAndEndsWithTheSession convicts it.
mut "M8 deriveKeyForget leaves the registry" main.go \
  "$(one "r'\twriteAuthForget\(\) // NWP-20261215-02[^\n]*\n'" "''")"
# M9: TestWriteAuthCapFlushSendsItAndNeverLogsIt convicts it.
mut "M9 a log line printing W added to leaseFreeExpire" billing.go \
  "$(one "r'(func \(g \*gatewayClient\) leaseFreeExpire\([^\n]*\{\n)'" "lambda m: m.group(1) + '\tfmt.Fprintf(os.Stderr, \"lease as %s\\\\n\", writeAuthFor(profile))\n'")"
# M10: TestWriteAuthRecordAtEveryBareSeal (deriveScopeIndex) convicts it.
mut "M10 !wauth not written in deriveScopeIndex" scope_index.go \
  "$(one "r'\tidx\[scopeWauthKey\] = wauthRec\(name, pass\)[^\n]*\n'" "''")"
# M11: TestWriteAuthRecordAtEveryBareSeal (isScopeSuffix, and observeScopes' store I/O) convicts it.
mut "M11 \"!wauth\" removed from isScopeSuffix" scope_index.go \
  "$(one "r'k != scopeWauthKey && '" "''")"
# M12: TestWriteAuthRecordAtEveryBareSeal (Ref must stay p2:, and the published walker must never ask for W) convicts it.
mut "M12 W moved into Ref as p2:<W>" write_auth.go \
  "$(one "r'scopeRec\{Ref: billRefPrefix, Wrapped: writeAuth\(name, pass\)\}'" "'scopeRec{Ref: billRefPrefix + writeAuth(name, pass), Wrapped: writeAuth(name, pass)}'")"
# M13: TestWriteAuthRotationAndCompensationPairPriorWithW (and _RecoveryReadsTheOldW) convicts it.
mut "M13 cleanPrior's pairing removed" billing.go \
  "$(one "r'\t\t\tif w := writeAuthFor\(k\); w != \"\" && !seen\[w\] \{\n\t\t\t\tseen\[w\] = true\n\t\t\t\tout = append\(out, w\)\n\t\t\t\}\n'" "''")"
# M14: TestWriteAuthRecoveryReadsTheOldW (with-wauth) convicts it.
mut "M14 recoverVault's noteWriteAuth removed" main.go \
  "$(one "r'\t\t\tnoteWriteAuth\(oldBill, wauthOf\(idx\)\)[^\n]*\n'" "''")"
# M15: TestWriteAuthCleanPriorDropsTheOwnW convicts it.
mut "M15 cleanPrior keeps an entry equal to write_auth" billing.go \
  "$(one "r'\tif w := writeAuthFor\(profile\); w != \"\" \{\n\t\tseen\[w\] = true\n\t\}\n'" "''")"
# M16: TestWriteAuthRecordAtEveryBareSeal (repointScopes for newpass) convicts it.
mut "M16 !wauth not advanced in repointScopes" scope_repoint.go \
  "$(one "r'\tnext\[scopeWauthKey\] = wauthRec\(name, newpass\)[^\n]*\n'" "''")"
# M17: TestWriteAuthRecordAtEveryBareSeal (the pushProfile backfill, in sealRepointVault since NWP-20261211-01) convicts it.
mut "M17 the pushProfile !wauth backfill removed" main.go \
  "$(one "r'\t\t\tif want := wauthRec\(profile, pass\); idx\[scopeWauthKey\] != want \{[^\n]*\n\t\t\t\tidx\[scopeWauthKey\] = want\n\t\t\t\tchanged = true\n\t\t\t\}\n'" "''")"
# C1: a comment changes no behaviour, so the suite must pass.
control "C1 a comment reworded" write_auth.go \
  "$(one "r'// writeAuthOfKey is W for the root key k\.'" "'// writeAuthOfKey returns W for the root key k.'")"
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
