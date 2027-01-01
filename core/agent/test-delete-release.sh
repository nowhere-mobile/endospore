#!/usr/bin/env bash
# test-delete-release.sh [--mutate] -- runs delete_release_test.go (NWP-20261107-07: a verified profile delete releases
# the vault's blobs on per-blob proofs; NWP-20261117-13: and the scope heads' blobs, read before the purge, each under
# the key its own seal leased with; NWP-20270108-08: a vault or a scope vault that does not verify releases nothing) and
# the TestSnapshotList* tests of snapshot_history_test.go (NWP-20270108-08: the list of earlier versions answers ERR,
# never EMPTY or a list, for a vault that does not verify); --mutate breaks each guard in turn in a copy of
# delete_release.go or main.go, injected with `go test -overlay`, so the source tree is never edited, and runs only the
# test that pins that guard (the plain run runs them all): all of them for every mutant took over 15 minutes.
# Each mutant must be CONVICTED by a real `--- FAIL`; one that does not apply, does not compile, or dies without a
# FAIL line counts as a failure, and so does one whose test name matches no test (its run is then green).
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
PAT='TestDeleteRelease|TestSnapshotList'
RUN=(go test -count=1 -run "$PAT" .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <test> <file> <python-regex pattern> <replacement>
  local label="$1" t="$2" src="$3" m="$W/mut.go" ov="$W/overlay.json" out rc
  python3 - "$src" "$m" "$4" "$5" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
src,dst,pat,rep=sys.argv[1:5]
s=open(src).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(dst,'w').write(n)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
  out=$(go test -count=1 -overlay "$ov" -run "^$t\$" . 2>&1); rc=$?
  score_mutant "$label" "$rc" "$out" || fails=$((fails+1))
}
mut "D1 released on gone too" TestDeleteReleaseCalledOnlyOnAVerifiedDelete main.go 'if state == "deleted" \{(\n\t+releaseDeletedProfileFn)' 'if state != "notfound" {\1'
mut "D2 History skipped" TestDeleteReleaseSetIsEveryVersionsBlobs delete_release.go 'for _, h := range v\.History \{' 'for _, h := range []headSnap{} {'
mut "D3 a manifest error ignored" TestDeleteReleaseSetReleasesNothingWhenAVersionIsUnreadable delete_release.go '(h\.Manifest, set\); err != nil \{\n\t+)return nil, err' '\1continue'
mut "D4 proofs from another key" TestDeleteReleaseSendsExactlyTheSetsProofs delete_release.go 'blobReleaseProof\(dk, k\)' 'blobReleaseProof(blobReleaseKey(dk), k)'
mut "D5 the call before the verify loop" TestDeleteReleaseCalledOnlyOnAVerifiedDelete main.go '(\tscoped = append\(scoped, accountDeleteRefs[^\n]*\n)(.*?)(\t// Q119 \(NWP-20261107-07\)[^\n]*\n[^\n]*\n\tif state == "deleted" \{\n[^\n]*\n\t\}\n)' '\1\3\2'
mut "D6 the eviction removed" TestDeleteReleaseSendsExactlyTheSetsProofs delete_release.go 'blobCacheEvict\(workerBlobCachePath\(\), union\)' '0, error(nil)'
mut "D7 the release waited on inline" TestDeleteReleaseWaitIsBounded delete_release.go 'goSafe\("delete-release", func\(\) \{(.*?)\n\t\}\)\n' 'func() {\1\n\t}()\n'
mut "D8 the scope heads captured after the purge" TestDeleteReleaseHandsOverTheHeadsReadBeforeThePurge main.go '(\n\t+if dk != nil && capMode\(\) && !multiDeviceEnabled\(\) \{\n\t+heads = deleteScopeHeads\(base, name, pass\)\n\t+\})(.*?\n)(\tif refusedTombs > 0 \{)' '\2\1\n\3'
mut "D9 a scope's proofs under the DK" TestDeleteReleaseScopeKeys delete_release.go 'blobReleaseProof\(s\.key, k\)' 'blobReleaseProof(dk, k)'
mut "D10 the wallet's proof under its derived key" TestDeleteReleaseScopeKeys delete_release.go '(if scopeSealedUnderDK\(h\.suf\) \{\n\t+if scopeKeyOpens\(base, h\.head, dk\) \{\n\t+return )dk' '\1h.derived'
mut "D11 the scope index skipped, deriveKey only" TestDeleteReleaseScopeKeys delete_release.go 'if rec, ok := idx\[h\.suf\]; ok \{' 'if rec, ok := idx[h.suf]; ok && false {'
mut "D12 a vault-shaped scope head read as a manifest" TestDeleteReleaseScopeKeys delete_release.go 'if sv, isV := parseVault\(blob\); isV \{' 'if sv, isV := parseVault(blob); isV && false {'
mut "D13 the capture reads a value the probe already carried" TestDeleteReleaseCaptureReadCount delete_release.go 'if !have && !\(isS3\(base\) && capMode\(\)\) \{' 'if !have {'
mut "D14 a list that does not verify answered as no list" TestSnapshotListAltered main.go 'return nil, errors\.New\("the vault does not verify against its signature -- [^\n]*"\)' 'return nil, nil'
mut "D15 the list opened without the session's secret" TestSnapshotListTied main.go 'snapshotListSE\(base, name, pass, seFromSession\(dest\)\)' 'snapshotListSE(base, name, pass, nil)'
mut "D16 the vault's signature not checked before the release" TestDeleteReleaseAlteredVault delete_release.go 'if v\.Sig != "" && !verifyVault\(v, dk\) \{' 'if false {'
mut "D17 a scope vault's signature not checked" TestDeleteReleaseAlteredScope delete_release.go 'if sv\.Sig != "" && !verifyVault\(sv, key\) \{' 'if false {'
mut "D18 the handler answers EMPTY on a list error" TestSnapshotListAltered main.go '(fmt\.Fprintf\(os\.Stderr, "\[logind\] snapshots: %v\\n", lerr\)[^\n]*\n\t+fmt\.Fprint\(conn, ")ERR' '\1EMPTY'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
