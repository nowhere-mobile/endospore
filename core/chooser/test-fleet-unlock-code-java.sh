#!/usr/bin/env bash
# test-fleet-unlock-code-java.sh [--mutate] -- NWP-20261230-17: the spoken fleet unlock code, NWU, of class extend
# (docs/fleet-lock-design.md section 5.2; docs/fleet-signed-objects.md sections 3.2 and 3.5; docs/product-decisions.md
# 2026-08-18 and 2026-12-10; backlog section G "Gate lock states, term refresh, and the OFFLINE extension code").
#
# WHY A NEW SUITE. The NWU code is its own object with its own key (an HMAC seed, no Ed25519 and no ER fixture), as
# FleetTerm and FleetSettings have their own suites; test-fleet-enrolment-java.sh pins the ER.
#
# WHAT RUNS. FleetUnlockCode (pure Java) is compiled with tests/fleet-unlock-code/FleetUnlockCodeCases.java ALONE and
# RUN. The oracle is a python3 block here, built from section 5.2's text with hmac, hashlib and a hand-written Crockford
# encoder, never from the Java: codes for the seed 0x00..0x1F and the unit 0x10..0x1F at counters 1, 2, 999, 1000,
# 1001 and 0xFFFFFFFF, each duration, plus counter 5, another unit, another seed, an unblock-class mac and two codes
# holding a 1 and a 0 for the decode map. The cases: (U1) every oracle code verifies at stored 0 (1000 OK, 1001
# NO_MATCH) with its hours and counter, typed grouped, in lower case and with spaces; (U2) the I/L/O decode map, and U,
# 11 or 13 characters and null are MALFORMED; (U3) the window; (U4) another unit, another seed and the unblock class are
# NO_MATCH; (U5) BAD_INPUT; (D1) verifyExtend never throws on 2000 random strings.
#
# What this does NOT prove: that the gate reads a typed code, writes the counter or throttles attempts. Nothing calls
# FleetUnlockCode yet.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC OR NO PYTHON3, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-fleet-unlock-code-java.sh              # the cases against the oracle
#   bash test-fleet-unlock-code-java.sh --mutate     # ... plus mutants that must each CONVICT the suite
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SRC="$HERE/src/com/nowhere/chooser"
MUTATE=0
for a in "$@"; do
  case "$a" in --mutate) MUTATE=1 ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac
done

VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-fleet-unlock-code-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "test-fleet-unlock-code-java: FAIL -- no python3 for the oracle; this suite did NOT run" >&2
  exit 2
fi
. "$ROOT/core/agent/suite-report.sh"

# ONE temp root: the oracle's fixtures, every class dir and every mutant live under it, and the trap removes it.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"
"$JAVAC" -J-Djava.io.tmpdir="$W" -version 2>&1 | sed 's/^/using /'

FU="$SRC/FleetUnlockCode.java"
CASES="$HERE/tests/fleet-unlock-code/FleetUnlockCodeCases.java"
for f in "$FU" "$CASES"; do
  [ -f "$f" ] || { echo "test-fleet-unlock-code-java: FAIL -- $f is missing"; exit 1; }
done

# The oracle, from docs/fleet-lock-design.md section 5.2:
#   mac  = HMAC-SHA256(unlock_seed, "nwu-v1|" || hex(unit) || "|" || class || "|" || counter || "|" || arg)
#   code = crockford_base32(mac)[0:12]
# hex is lower case; counter and arg are decimal with no leading zeros; Crockford takes the bits most significant
# first. One line per code: "<tag> <counter> <hours> <code>".
FIX=$(mktemp -p "$W") || exit 2
if ! python3 -I - "$FIX" <<'PY'
import hashlib, hmac, sys

CROCKFORD = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'
assert len(CROCKFORD) == 32 and not set('ILOU') & set(CROCKFORD)

def crockford(data):
    bits = ''.join(format(b, '08b') for b in data)
    bits += '0' * (-len(bits) % 5)
    return ''.join(CROCKFORD[int(bits[i:i + 5], 2)] for i in range(0, len(bits), 5))

def nwu(seed, unit, cls, counter, arg):
    msg = 'nwu-v1|' + unit.hex() + '|' + cls + '|' + str(counter) + '|' + str(arg)
    return crockford(hmac.new(seed, msg.encode('ascii'), hashlib.sha256).digest())[:12]

SEED = bytes(range(0x00, 0x20))
UNIT = bytes(range(0x10, 0x20))
OTHER_UNIT = bytes(range(0x20, 0x30))
OTHER_SEED = bytes(range(0x20, 0x40))
HOURS = (24, 72, 168, 720)
out = []
for c in (1, 2, 999, 1000, 1001, 0xFFFFFFFF):
    for h in HOURS:
        out.append(('main', c, h, nwu(SEED, UNIT, 'extend', c, h)))
for h in HOURS:
    out.append(('used', 5, h, nwu(SEED, UNIT, 'extend', 5, h)))
    out.append(('other-unit', 1, h, nwu(SEED, OTHER_UNIT, 'extend', 1, h)))
    out.append(('other-seed', 1, h, nwu(OTHER_SEED, UNIT, 'extend', 1, h)))
out.append(('unblock', 1, 24, nwu(SEED, UNIT, 'unblock', 1, 24)))
out.append(('unblock', 1, 0, nwu(SEED, UNIT, 'unblock', 1, 0)))
# The decode map: the first in-window codes holding a 1 and a 0.
for digit, tag in (('1', 'alias1'), ('0', 'alias0')):
    for c in range(3, 999):
        code = nwu(SEED, UNIT, 'extend', c, 72)
        if digit in code:
            out.append((tag, c, 72, code))
            break
with open(sys.argv[1], 'w') as f:
    for tag, c, h, code in out:
        f.write('%s %d %d %s\n' % (tag, c, h, code))
PY
then
  echo "test-fleet-unlock-code-java: FAIL -- the python3 oracle did not run"; exit 2
fi

cases() { # cases <FleetUnlockCode.java>: prints the run and a `--- FAIL Un` per failed case; 0 pass, 1 fail, 2 no compile
  local fu=$1 cls out rc=0
  cls=$(mktemp -d -p "$W") || return 2
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$cls" "$fu" "$CASES" 2>&1); then
    printf '%s\n' "$out"; echo "DID NOT COMPILE"
    rm -rf "$cls"; return 2
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$cls" com.nowhere.chooser.FleetUnlockCodeCases "$FIX" 2>&1) \
    || rc=$?
  rm -rf "$cls"
  printf '%s\n' "$out"
  if [ "$rc" -ne 0 ]; then
    sed -n 's/^FAIL \([UD][0-9]*\) .*/--- FAIL \1/p' <<<"$out" | sort -u
    return 1
  fi
  return 0
}

out=$(cases "$FU"); rc=$?
report_plain_run "$rc" "$out" || { echo "test-fleet-unlock-code-java: FAIL (rc $rc)"; exit 1; }
echo "test-fleet-unlock-code-java: cases pass against the python3 oracle"
[ "$MUTATE" -eq 1 ] || exit 0

fails=0
mutant() { # mutant <name> <exact anchor> <replacement> <cases that must fail, or "survives">
  local name=$1 anchor=$2 rep=$3 want=$4 d mfu rc=0 out c missing=""
  d=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  mfu="$d/FleetUnlockCode.java"
  cp "$FU" "$mfu"
  if ! python3 -I - "$mfu" "$anchor" "$rep" <<'PY'
import io, sys
p, anchor, rep = sys.argv[1:4]
s = io.open(p, encoding='utf-8').read()
if s.count(anchor) != 1:
    sys.exit(3)  # the anchor must occur exactly once
io.open(p, 'w', encoding='utf-8').write(s.replace(anchor, rep, 1))
PY
  then
    echo "  $name: ⚠ NOT APPLIED (the anchor does not occur exactly once)"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  if cmp -s "$mfu" "$FU"; then
    echo "  $name: ⚠ NOT APPLIED"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  out=$(cases "$mfu"); rc=$?
  rm -rf "$d"
  if [ "$want" = survives ]; then
    if [ "$rc" -eq 0 ]; then echo "  $name: survives (control)"
    else echo "  $name: ⚠ the control FAILED the suite (rc $rc)"; fails=$((fails + 1)); fi
    return
  fi
  if [ "$rc" -eq 2 ]; then echo "  $name: ⚠ DID NOT COMPILE"; fails=$((fails + 1)); return; fi
  if [ "$rc" -eq 0 ]; then echo "  $name: ⚠ SURVIVED"; fails=$((fails + 1)); return; fi
  for c in $want; do
    [[ $'\n'"$out"$'\n' == *$'\n'"--- FAIL $c"$'\n'* ]] || missing="$missing $c"
  done
  if [ -n "$missing" ]; then
    echo "  $name: ⚠ failed the suite, but not in$missing"; fails=$((fails + 1))
  else
    echo "  $name: convicted ($want)"
  fi
}

echo "mutants:"
mutant "M1 upper-case hex of UNIT" 'HEX = "0123456789abcdef"' 'HEX = "0123456789ABCDEF"' "U1"
mutant "M2 the counter zero-padded to 10 digits" 'Long.toString(c)' 'String.format("%010d", c)' "U1"
mutant "M3 the RFC 4648 base32 alphabet" 'ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"' \
  'ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"' "U1 U2"
mutant "M4 a window of 10" 'WINDOW = 1000;' 'WINDOW = 10;' "U1"
mutant "M5 the window starts at storedCounter" 'long c = storedCounter + 1;' 'long c = storedCounter;' "U3"
mutant "M6 the I/L/O map dropped" 'c = decodeAlias(c);' '' "U2"
mutant "M7 the hours left out of the MAC" ' + "|" + Integer.toString(hours)' '' "U1"
mutant "M8 the label nwu-v2|" 'LABEL = "nwu-v1|"' 'LABEL = "nwu-v2|"' "U1"
mutant "C0 a comment edit (control)" "// Crockford's decode rule: I and L read as 1" \
  "// Crockford's decode rule (control edit): I and L read as 1" survives

if [ "$fails" -ne 0 ]; then echo "test-fleet-unlock-code-java: FAIL -- $fails mutant(s) not convicted"; exit 1; fi
echo "test-fleet-unlock-code-java: all mutants convicted, the control survives"
