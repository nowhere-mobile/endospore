#!/usr/bin/env bash
# test-recovery-reissue.sh [--mutate] -- NWP-20261216-09 (#24, h53 #3, h57 #6): REISSUE-RECOVERY mints a replacement
# 12-word recovery code for the signed-in profile after the passphrase and, on a key-enrolled vault, one fresh USB-C
# tap of any enrolled key, and revokes the old code. Runs recovery_reissue_test.go (TestRecoveryReissue_*: the verb
# through handleLogin with roamd's fido2adopt stubbed, against the cap-mode fake store). --mutate applies each mutant
# to recovery_reissue.go in place (restored on exit) and requires a real `--- FAIL` of the test it names: a mutant that
# does not apply, does not compile, or fails only some other test is a failure, never a conviction.
# What it does NOT prove: a reissue on a handset (the USB tap itself is roamd's fido2adopt), the NFC tap, or the
# chooser button (later slices).
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap '[ -f "$W/recovery_reissue.go.orig" ] && cp -f "$W/recovery_reissue.go.orig" recovery_reissue.go; rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"

RUN='TestRecoveryReissue_'
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0

F=recovery_reissue.go
cp "$F" "$W/$F.orig" || exit 2
FAILS=0
N=0
# mutate <label> <convicting test> <old> <new>: replace the one occurrence of old in the pristine file, then require
# the run to fail with a `--- FAIL: <convicting test>` line.
mutate() {
  local lbl="$1" test="$2" old="$3" new="$4" o r nl=$'\n'
  N=$((N+1))
  cp -f "$W/$F.orig" "$F"
  if ! python3 - "$F" "$old" "$new" <<'PY'
import sys
path, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path).read()
if s.count(old) != 1:
    raise SystemExit('mutant did not apply: %d matches' % s.count(old))
open(path, 'w').write(s.replace(old, new, 1))
PY
  then
    echo "  BROKEN    $lbl -- the mutant did not apply"; FAILS=$((FAILS+1)); cp -f "$W/$F.orig" "$F"; return
  fi
  o=$(go test -count=1 -run "$RUN" . 2>&1); r=$?
  if score_mutant "$lbl" "$r" "$o"; then
    if [[ "$nl$o" != *"$nl--- FAIL: $test "* ]]; then
      echo "  NOT BY    $lbl -- $test did not fail; the run's failing tests:"
      grep -- '--- FAIL' <<<"$o" || true
      FAILS=$((FAILS+1))
    else
      echo "            by $test"
    fi
  else
    FAILS=$((FAILS+1))
  fi
  cp -f "$W/$F.orig" "$F"
}
echo "== mutations =="
mutate "M1: the old ref not tombstoned" TestRecoveryReissue_ReplacesCode \
  'if oldRef != "" && oldRef != newRef {' 'if false && oldRef != "" && oldRef != newRef {'
mutate "M2: the tap check skipped" TestRecoveryReissue_MissingTap \
  $'\tif len(listFido2Slots(v)) > 0 {\n\t\tif len(tap) == 0 {' $'\tif false && len(listFido2Slots(v)) > 0 {\n\t\tif len(tap) == 0 {'
mutate "M3: the passphrase check skipped" TestRecoveryReissue_WrongPassphrase \
  'if subtle.ConstantTimeCompare([]byte(pass), []byte(ps)) != 1 {' \
  'if false && subtle.ConstantTimeCompare([]byte(pass), []byte(ps)) != 1 {'
mutate "M4: the words logged" TestRecoveryReissue_NoSecretOutput \
  'fmt.Fprintf(os.Stderr, "[logind] reissue-recovery %q: new code published, old code revoked\n", nm)' \
  'fmt.Fprintf(os.Stderr, "[logind] reissue-recovery %q: new code published, old code revoked: %s\n", nm, words)'
[ "$FAILS" = 0 ] || { echo "== $FAILS mutant(s) not convicted"; exit 1; }
echo "== $N mutants convicted"
