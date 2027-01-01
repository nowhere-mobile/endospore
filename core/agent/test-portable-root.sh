#!/usr/bin/env bash
# test-portable-root.sh [--mutate] -- NWP-20261223-09: portable Keystore keys, slice 1 (docs/portable-keys.md §7.1 and
# §7.7 row 1): the key-root envelope in the vault (portable_root.go, the port_root field, its carryForward line).
#
# Go: `go test -run '^Test(PortRoot|VaultFieldsAreClassified|PortRootEnrol)'` (portable_root_test.go,
# portable_stage_test.go, portable_verbs_test.go, portable_enrol_test.go,
# vault_fields_test.go), with fido2KeyAssertFn stubbed and counted. T2-T4 and T9 drive the real rotateVault and
# recoverVault over a test store.
# --mutate: each mutant must be CONVICTED by every test named for it (`--- FAIL: <test>`; a list is space-separated);
# one that does not apply, does not compile, or fails only another test counts as a failure. Mutants go in through
# `go test -overlay`, so the source tree is never edited.
#   P1 the DK-only envelope kept after the first key        TestPortRootNoDKEnvelopeWhileAKeyIsEnrolled (T7)
#   P2 the record's UV ignored                              TestPortRootEachRecordAssertsWithItsOwnUV (T5)
#   P3 the sign-in assertion's reuse skipped                TestPortRootLoginAssertionIsReused (T6)
#   P4 carryForward's PortRoot line removed                 TestPortRootSurvivesRotateAndRecover (T2)
#   P5 Gen out of the associated data                       TestPortRootTamperRefused (T8)
#   P6 a passphrase KEK in place of the DK                  TestPortRootSurvivesRotateAndRecover (T2)
#   P7 kekFido2's label reused for a record                 TestPortRootKeyDerivationLabels
# NWP-20261227-23: the verbs over that envelope (portable_verbs.go, its two dispatch arms and TryLock entries in main.go,
# caller_gone.go), driven through handleLogin by portable_verbs_test.go's TestPortRootVerb* (RUN_RE matches them):
#   V1 off discards the field                               TestPortRootVerbOffKeepsEnvelope (T2)
#   V2 a DK-only envelope written beside a key record       TestPortRootVerbOnWithKey (T3)
#   V3 an enrolled slot without an hmac skipped             TestPortRootVerbNeedKey/onekey and /twokey (T4)
#   V4 on with a field remakes the key-root                 TestPortRootVerbOffKeepsEnvelope (T2)
#   V5 the edit made on the read before the bracket         TestPortRootVerbOnMakesDKOnlyRoot (T1)
#   V6 PORTABLE-KEYS-SET dropped from the #197 TryLock set  TestPortRootVerbBusy (T6)
# NWP-20261227-24 adds the sign-in stage (portable_stage.go, §7.2), its tests in portable_stage_test.go, portRootStage
# replaced by a recorder and fido2KeyAssertFn failing the test if called. A main.go mutant also sets
# PORTROOT_WIRED_SRC to its copy, so TestPortRootSignInWired reads the source the overlay compiles.
#   S1 the On check dropped                                 TestPortRootSignInOffOrAbsent (T2)
#   S2 records opened with a nil login, so they assert      TestPortRootSignInKeyRecord (T3)
#   S3 the key-root written to the log                      TestPortRootSignInNoSecretInLog (T6)
#   S4 verifyVault skipped                                  TestPortRootSignInUnverified (T5)
#   S5 the call removed from handleRoamIn                   TestPortRootSignInWired (T7)
#   S6 ERR-NOTMPFS treated as staged                        TestPortRootSignInReplies (T4)
# NWP-20270108-12: the stage verifies the vault, with the key the sign-in opened, before it reads the switch. A
# portable_stage.go mutant also sets PORTROOT_STAGE_SRC to its copy, for TestPortRootSignInNoSecondOpen:
#   S7 the switch read before the verify                    TestPortRootSignInSwitchAltered
#   S8 a second open of the vault in portable_stage.go      TestPortRootSignInNoSecondOpen
#   S9 a nil key treated as "off"                           TestPortRootSignInNoKey
#   S10 an unsigned vault with the switch on staged         TestPortRootSignInUnverified (T5)
# NWP-20261229-12 adds the envelope record of a key enrolled or removed later (portable_enrol.go, the two
# publishKeyslotVault edits in fido2.go, §7.1 answer 16 (a)(i)). portable_enrol_test.go's TestPortRootEnrol* drive the
# real enrollFido2 and removeFido2KeyTapped, with fido2KeyAssertFn failing the test if called:
#   E1 the enrolment's record add removed                   TestPortRootEnrolAddsRecordFromDK
#   E2 portEnrolRoot opens a record with a nil login        TestPortRootEnrolNeverAsserts
#   E3 the removal's record drop removed                    TestPortRootEnrolRemoval
#   E4 a record dropped when no key-root opens              TestPortRootEnrolRemoval
#   E5 the DK-only envelope kept after the first record     TestPortRootEnrolAddsRecordFromDK
# NWP-20270104-12: MUTJOBS=<n> (default 1, the serial run) judges n mutants at once through ci/mutjobs.sh. Each judge
# has its own files under $W (its mutated copy, its overlay, its TMPDIR and GOTMPDIR in one `mktemp -d -p "$W"` dir)
# and nothing else, so the judges share nothing. The parent applies each mutant in declaration order; a judge runs its
# `go vet` (NOCOMPILE), its `go test` and the score_mutant/WRONG-TEST scoring.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='^Test(PortRoot|VaultFieldsAreClassified|PortRootEnrol)'
MUTATE=0
[ "${1:-}" = --mutate ] && MUTATE=1

out=$(go test -count=1 -run "$RUN_RE" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "$MUTATE" = 1 ] || exit 0

fails=0
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
# judge <label> <want tests> <src> <mutant dir>: vet and test the package with the mutant's overlay, print its verdict;
# 0 only for a conviction by every wanted test. A job of mj_run. Its TMPDIR and GOTMPDIR are its own, in <mutant dir>,
# which it removes.
judge() {
  local label="$1" want="$2" src="$3" d="$4" out rc w wired="" stage="" vrc=1
  mkdir -p "$d/tmp" || { echo "  BROKEN    $label -- no temp dir"; rm -rf "$d"; return 1; }
  if ! out=$(TMPDIR="$d/tmp" GOTMPDIR="$d/tmp" go vet -overlay "$d/ov.json" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; rm -rf "$d"; return 1
  fi
  [ "$src" = main.go ] && wired="$d/$src"
  [ "$src" = portable_stage.go ] && stage="$d/$src"
  out=$(TMPDIR="$d/tmp" GOTMPDIR="$d/tmp" PORTROOT_WIRED_SRC="$wired" PORTROOT_STAGE_SRC="$stage" go test -count=1 -overlay "$d/ov.json" -run "$RUN_RE" . 2>&1); rc=$?
  if score_mutant "$label" "$rc" "$out" >"$d/verdict"; then
    vrc=0
    for w in $want; do
      if [[ "$out" != *"--- FAIL: $w "* ]]; then
        echo "  WRONG-TEST $label -- $w did not fail" >"$d/verdict"; vrc=1; break
      fi
    done
  fi
  cat "$d/verdict"; rm -rf "$d"
  return "$vrc"
}
mut() { # mut <label> <want tests> <file> <old> <new> ...: replaces the FIRST exact match of each old in file
  local label="$1" want="$2" src="$3" d
  shift 3
  d=$(mktemp -d -p "$W" mut.XXXX) || { mj_now "  INERT     $label -- no temp file" 1; return; }
  python3 -I - "$src" "$d/$src" "$@" <<'PY' || { mj_now "  INERT     $label -- the mutation did not apply" 1; rm -rf "$d"; return; }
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
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$d/$src" >"$d/ov.json" || { mj_now "  INERT     $label -- no temp file" 1; rm -rf "$d"; return; }
  mj_run "$label" judge "$label" "$want" "$src" "$d"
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
mut "V1 off discards the field" TestPortRootVerbOffKeepsEnvelope portable_verbs.go \
  'if err := portRootSetOn(cur, on); err != nil {' 'if !on { portRootDiscard(cur) } else if err := portRootSetOn(cur, on); err != nil {'
mut "V2 a DK-only envelope written beside a key record" TestPortRootVerbOnWithKey portable_verbs.go \
  'if err := portRootSeal(cur, dk, root, gen, keys); err != nil {' \
  'if err := portRootSeal(cur, dk, root, gen, keys); err != nil || func() bool { cur.PortRoot.DK, _ = portRootWrap(portRootKeyDK(dk), root, portRootAD(cur.PortRoot.V, cur.RecoveryRef, gen)); return false }() {'
mut "V3 an enrolled slot without an hmac skipped" "TestPortRootVerbNeedKey/onekey TestPortRootVerbNeedKey/twokey" portable_verbs.go \
  $'\t\t\treturn nil, errPortKeysNeedKey\n' $'\t\t\tcontinue\n'
mut "V4 on with a field remakes the key-root" TestPortRootVerbOffKeepsEnvelope portable_verbs.go \
  'if cur.PortRoot == nil {' 'if cur.PortRoot == nil || on {'
mut "V5 the edit made on the read before the bracket" TestPortRootVerbOnMakesDKOnlyRoot portable_verbs.go \
  'changed, err = portKeysApply(cur, dk, passKEK, h, on)' 'changed, err = portKeysApply(v, dk, passKEK, h, on); cur = v'
mut "V6 PORTABLE-KEYS-SET dropped from the #197 TryLock set" TestPortRootVerbBusy main.go \
  ' || name == "PORTABLE-KEYS-SET"' ''
mut "S1 the On check dropped" TestPortRootSignInOffOrAbsent portable_stage.go \
  'if v.PortRoot == nil || !v.PortRoot.On {' 'if v.PortRoot == nil {'
mut "S2 records opened with a nil login, so they assert" TestPortRootSignInKeyRecord portable_stage.go \
  'portRootOpen(v, dk, &portRootLogin{CredID: k.CredID, Salt: k.Salt, HMAC: h})' \
  'portRootOpen(v, dk, func() *portRootLogin { _ = k; return nil }())'
mut "S3 the key-root written to the log" TestPortRootSignInNoSecretInLog portable_stage.go \
  $'\tcase "OK":\n\t\treturn "staged"\n' $'\tcase "OK":\n\t\treturn "staged " + hex.EncodeToString(root)\n'
mut "S4 verifyVault skipped" TestPortRootSignInUnverified portable_stage.go \
  'if dk != nil && (v.Sig == "" || verifyVault(v, dk)) {' 'if dk != nil {' \
  'if dk == nil || !verifyVault(v, dk) {' 'if dk == nil {'
mut "S5 the call removed from handleRoamIn" TestPortRootSignInWired main.go \
  $'\t\tstagePortRootAtSignIn(dest, uid, headVault, headDK)\n' ''
mut "S6 ERR-NOTMPFS treated as staged" TestPortRootSignInReplies portable_stage.go \
  $'\tcase "ERR-NOTMPFS":\n\t\treturn "notmpfs"\n' $'\tcase "ERR-NOTMPFS":\n\t\treturn "staged"\n'
mut "S7 the switch read before the verify" TestPortRootSignInSwitchAltered portable_stage.go \
  $'\tif v == nil {\n' $'\tif v == nil || v.PortRoot == nil || !v.PortRoot.On {\n'
mut "S8 a second open of the vault in portable_stage.go" TestPortRootSignInNoSecondOpen portable_stage.go \
  $'\tcode := "unverified"\n' $'\t_ = openVaultDKSE(v, "", "", nil)\n\tcode := "unverified"\n'
mut "S9 a nil key treated as off" TestPortRootSignInNoKey portable_stage.go \
  $'\tif v == nil {\n' $'\tif v == nil || dk == nil {\n'
mut "S10 an unsigned vault with the switch on staged" TestPortRootSignInUnverified portable_stage.go \
  'if dk == nil || !verifyVault(v, dk) {' 'if dk == nil || (v.Sig != "" && !verifyVault(v, dk)) {'
mut "E1 the enrolment's record add removed" TestPortRootEnrolAddsRecordFromDK fido2.go \
  $'\t\tportEnrolRecordAdd(cur, dk, [][]byte{fido2HMAC()}, slot, h)\n' ''
mut "E2 portEnrolRoot opens a record with a nil login" TestPortRootEnrolNeverAsserts portable_enrol.go \
  'portRootOpen(cur, dk, &portRootLogin{CredID: k.CredID, Salt: k.Salt, HMAC: h})' \
  'portRootOpen(cur, dk, func() *portRootLogin { _ = k; return nil }())'
mut "E3 the removal's record drop removed" TestPortRootEnrolRemoval fido2.go \
  $'\t\tportEnrolRecordsRemove(cur, dk, hs, gone) ' $'\t\t_ = gone // '
mut "E4 a record dropped when no key-root opens" TestPortRootEnrolRemoval portable_enrol.go \
  $'\t\t\tclear(root)\n\t\t}\n' $'\t\t\tclear(root)\n\t\t} else {\n\t\t\tnp := portRootCopy(cur.PortRoot)\n\t\t\tnp.Keys = nil\n\t\t\tcur.PortRoot = &np\n\t\t}\n'
mut "E5 the DK-only envelope kept after the first record" TestPortRootEnrolAddsRecordFromDK portable_root.go \
  $'\tnp.DK = "" // while a security key is enrolled, the vault holds no DK-only envelope\n' ''
mj_drain; fails=$((fails + MJ_FAILS))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
