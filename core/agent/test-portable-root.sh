#!/usr/bin/env bash
# test-portable-root.sh [--mutate] -- NWP-20261223-09: portable Keystore keys, slice 1 (docs/portable-keys.md §7.1 and
# §7.7 row 1): the key-root envelope in the vault (portable_root.go, the port_root field, its carryForward line).
#
# Go: `go test -run '^Test(PortRoot|VaultFieldsAreClassified)'` (portable_root_test.go, vault_fields_test.go), with
# fido2KeyAssertFn stubbed and counted. T2-T4 and T9 drive the real rotateVault and recoverVault over a test store.
# --mutate: each mutant must be CONVICTED by the test named for it (`--- FAIL: <test>`); one that does not apply, does
# not compile, or fails only another test counts as a failure. Mutants go in through `go test -overlay`, so the source
# tree is never edited.
#   P1 the DK-only envelope kept after the first key        TestPortRootNoDKEnvelopeWhileAKeyIsEnrolled (T7)
#   P2 the record's UV ignored                              TestPortRootEachRecordAssertsWithItsOwnUV (T5)
#   P3 the sign-in assertion's reuse skipped                TestPortRootLoginAssertionIsReused (T6)
#   P4 carryForward's PortRoot line removed                 TestPortRootSurvivesRotateAndRecover (T2)
#   P5 Gen out of the associated data                       TestPortRootTamperRefused (T8)
#   P6 a passphrase KEK in place of the DK                  TestPortRootSurvivesRotateAndRecover (T2)
#   P7 kekFido2's label reused for a record                 TestPortRootKeyDerivationLabels
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='^Test(PortRoot|VaultFieldsAreClassified)'
MUTATE=0
[ "${1:-}" = --mutate ] && MUTATE=1

out=$(go test -count=1 -run "$RUN_RE" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "$MUTATE" = 1 ] || exit 0

fails=0
mut() { # mut <label> <want test> <file> <old> <new> ...: replaces the FIRST exact match of each old in file
  local label="$1" want="$2" src="$3" m ov out rc
  shift 3
  m=$(mktemp -p "$W" mut.XXXX.go) && ov=$(mktemp -p "$W" ov.XXXX.json) || { echo "  INERT     $label -- no temp file"; fails=$((fails+1)); return; }
  python3 -I - "$src" "$m" "$@" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import sys
src, dst, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
s = open(src).read()
for k in range(0, len(pairs), 2):
    old, new = pairs[k], pairs[k + 1]
    if old not in s:
        sys.exit(1)
    s = s.replace(old, new, 1)
open(dst, 'w').write(s)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; fails=$((fails+1)); return
  fi
  out=$(go test -count=1 -overlay "$ov" -run "$RUN_RE" . 2>&1); rc=$?
  if ! score_mutant "$label" "$rc" "$out"; then fails=$((fails+1)); return; fi
  if [[ "$out" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG-TEST $label -- $want did not fail"; fails=$((fails+1))
  fi
}
mut "P1 the DK-only envelope kept after the first key" TestPortRootNoDKEnvelopeWhileAKeyIsEnrolled portable_root.go \
  $'\tnp.DK = "" // while a security key is enrolled, the vault holds no DK-only envelope\n' ''
mut "P2 the record's UV ignored" TestPortRootEachRecordAssertsWithItsOwnUV portable_root.go \
  'h, err := fido2KeyAssertFn(credID, salt, k.UV)' 'h, err := fido2KeyAssertFn(credID, salt, false)'
mut "P3 the sign-in assertion's reuse skipped" TestPortRootLoginAssertionIsReused portable_root.go \
  'if login != nil && len(login.HMAC) == fido2HMACLen {' 'if false && login != nil && len(login.HMAC) == fido2HMACLen {'
mut "P4 carryForward's PortRoot line removed" TestPortRootSurvivesRotateAndRecover main.go \
  $'\tnv.PortRoot = old.PortRoot ' $'\t_ = old.PortRoot '
mut "P5 Gen out of the associated data" TestPortRootTamperRefused portable_root.go \
  'ad = binary.BigEndian.AppendUint64(ad, gen)' '_ = binary.BigEndian.AppendUint64(nil, gen)'
mut "P6 a passphrase KEK in place of the DK" TestPortRootSurvivesRotateAndRecover portable_root.go \
  'return portRootKDF(dk, portRootInfoDK)' 'return portRootKDF(deriveKey("portroott2", "portroot t2 first passphrase"), portRootInfoDK)'
mut "P7 kekFido2's label reused for a record" TestPortRootKeyDerivationLabels portable_root.go \
  'portRootInfoFido2 = "nowhere-portroot-fido2-v1"' 'portRootInfoFido2 = "nowhere-fido2-kek-v1"'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
