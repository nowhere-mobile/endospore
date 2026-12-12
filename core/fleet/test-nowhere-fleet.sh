#!/bin/bash
# test-nowhere-fleet.sh -- NWP-20261228-20. Runs test_nowhere_fleet.py against nowhere-fleet.py, the fleet owner's
# offline enrolment tool (docs/fleet-signed-objects.md 3.1, 3.2 and 6; docs/product-decisions.md 2026-12-07 and
# 2026-12-10).
#
# WHY A NEW SUITE. Nothing tested a fleet-owner tool before this one. test-sign-catalog.sh signs a catalog file; this
# tool writes a fixed-layout binary record, and the cases check it byte for byte against the spec's offsets.
#
# The keys are made at run time, inside this suite's temporary root, from the RFC 8032 section 7.1 test seeds. No key
# is committed. Every signature is checked with the openssl command line, not with the tool's own code.
#
# --mutate applies each mutant (one exact substring of nowhere-fleet.py) to a copy and runs the unit tests against
# it. A mutant is convicted only when its named test reports FAIL; a mutant that does not apply, or a copy that does
# not parse, is a failure of this suite. C0 (a comment edit) must stay green.
#
# Run:  bash core/fleet/test-nowhere-fleet.sh [--mutate]
# Exit: 0 pass, 1 a failed case or an unconvicted mutant, 2 no python3 or no openssl.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
TOOL="${NOWHERE_FLEET_TOOL:-$HERE/nowhere-fleet.py}"

command -v python3 > /dev/null 2>&1 || { echo "FAIL: python3 not found"; exit 2; }
command -v openssl > /dev/null 2>&1 || { echo "FAIL: openssl not found (1.1.1 or later is required)"; exit 2; }

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"
export PYTHONDONTWRITEBYTECODE=1

# run_tests <tool>: the unit tests of test_nowhere_fleet.py against <tool>, from this directory.
run_tests() {
  (cd "$HERE" && NOWHERE_FLEET_TOOL="$1" python3 -B -m unittest -v test_nowhere_fleet 2>&1)
}

if [ "${1:-}" = "--mutate" ]; then
  bad=0
  # mutant <label> <test name> <old> <new>; the test name "-" means the copy must pass (a control).
  mutant() {
    local label="$1" test="$2" m out rc
    m=$(mktemp -p "$W" nowhere-fleet.XXXXXX) || { bad=$((bad+1)); return; }
    if ! MU_SRC="$TOOL" MU_OUT="$m" MU_OLD="$3" MU_NEW="$4" python3 -I -c '
import ast, os, sys
s = open(os.environ["MU_SRC"]).read()
o = os.environ["MU_OLD"]
if s.count(o) != 1:
    sys.exit(1)
t = s.replace(o, os.environ["MU_NEW"], 1)
ast.parse(t)
open(os.environ["MU_OUT"], "w").write(t)'; then
      echo "  MUTANT DID NOT APPLY: $label"; bad=$((bad+1)); return
    fi
    out=$(run_tests "$m"); rc=$?
    if [ "$test" = "-" ]; then
      if [ "$rc" -eq 0 ]; then echo "  control passed: $label"
      else echo "  CONTROL FAILED: $label (rc=$rc)"; bad=$((bad+1)); fi
    elif [ "$rc" -ne 0 ] && [[ "$out" == *"FAIL: $test "* ]]; then echo "  convicted: $label (by $test)"
    else echo "  SURVIVED: $label (rc=$rc)"; bad=$((bad+1)); fi
  }
  mutant 'C0 a comment edit' - \
    '# It is offline: it opens no network connection' '# It is offline:  it opens no network connection'
  mutant 'M1 the ER label changed' test_t1_golden \
    'ER_LABEL = b"nowhere-fleet-er-v1|"' 'ER_LABEL = b"nowhere-fleet-er-v2|"'
  mutant 'M2 NAME at offset 300' test_t1_golden \
    'body[296:296 + len(name)] = name' 'body[300:300 + len(name)] = name'
  mutant 'M3 EPOCH_DAY from 1970-01-01' test_t1_golden \
    'EPOCH_ORIGIN = datetime.date(2020, 1, 1)' 'EPOCH_ORIGIN = datetime.date(1970, 1, 1)'
  mutant 'M4 a 33-byte name accepted' test_t2_refusals 'NAME_MAX = 32' 'NAME_MAX = 33'
  mutant 'M5 the ASCII check removed' test_t2_refusals \
    'return all(0x20 <= c <= 0x7E for c in text)' 'return True'
  mutant 'M6 CEILING_DAYS 366 accepted' test_t2_refusals 'CEILING_DAYS_MAX = 365' 'CEILING_DAYS_MAX = 366'
  mutant 'M7 the https check removed' test_t2_refusals \
    'if not src.startswith(b"https://"):' 'if False:'
  mutant 'M8 the FOC signature not checked' test_t2_refusals \
    'if not _verify(root_pub, CERT_LABEL + foc[:44], foc[44:], workdir):' 'if False:'
  mutant 'M9 an FOC for another key accepted' test_t2_refusals 'if foc[8:40] != fo_pub:' 'if False:'
  mutant 'M10 the seed printed' test_t3_seed_mode_and_quiet_output \
    'print("unit %s" % unit.hex())' 'print("unit %s %s" % (unit.hex(), seed.hex()))'
  mutant 'M11 the seed file left at the umask'"'"'s mode' test_t3_seed_mode_and_quiet_output \
    '_write_new(seed_path, seed, private=True)' '_write_new(seed_path, seed, private=False)'
  mutant 'M12 overwrite allowed' test_t2_refusals \
    'os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)


def _taken(path):
    return os.path.lexists(path)' 'os.O_TRUNC


def _taken(path):
    return False'
  mutant 'M13 base64url padded' test_t1_golden \
    'return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")' \
    'return base64.urlsafe_b64encode(data).decode("ascii")'
  mutant 'M14 ceilings little-endian' test_t1_golden \
    'struct.pack_into(">HH", body, 194' 'struct.pack_into("<HH", body, 194'
  mutant 'M15 SET_PUB defaulting to zeros' test_t5_defaults \
    'if a.set_pub is not None else fo_pub' 'if a.set_pub is not None else bytes(32)'
  mutant 'M16 the payload left at the umask'"'"'s mode' test_t3_payload_mode_under_umask_022 \
    '_write_new(nwe1_path, line, private=True)' '_write_new(nwe1_path, line, private=False)'
  [ "$bad" = 0 ] || { echo "FAIL: $bad mutant(s) not convicted or control failed"; exit 1; }
  echo "PASS: every mutant convicted (M1-M16), the control C0 passed"; exit 0
fi

[ -r "$TOOL" ] || { echo "FAIL: cannot read $TOOL"; exit 1; }
openssl version
out=$(run_tests "$TOOL"); rc=$?
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then echo "FAIL: test_nowhere_fleet.py (rc=$rc)"; exit 1; fi
echo "PASS: test_nowhere_fleet.py against nowhere-fleet.py"
