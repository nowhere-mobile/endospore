#!/usr/bin/env bash
# test-pdb-container-java.sh [--mutate] -- NWP-20261227-26: the NWPB persistent-data-block container codec
# (docs/owner-claim-spec.md section 2.1; docs/owner-identity-spec.md sections 5.1 and 5.3; backlog section G
# "Reset-surviving enrolment record (ER) + owner claim on the PDB").
#
# WHY A NEW SUITE. test-pdb-probe-java.sh compiles PdbProbe alone and pins the debug-only receiver; the codec has no
# receiver and no manifest entry, and nothing calls it yet.
#
# WHAT RUNS. PdbContainer (pure Java) is compiled with tests/pdb-container/PdbContainerCases.java ALONE and RUN:
# (G1) the golden 144-byte container of owner-identity-spec section 5.3's example, whatever the input order;
# (G2) G1's bytes and a three-section container compared byte for byte with a python3 oracle built here from the spec
# (struct + hashlib), never from the Java; (R1) round trips, payload lengths 0..5, copies in and out; (P1) the 4-byte
# pad; (D1) every decode status; (D2) decode never throws, on 2000 random and 2000 framed inputs; (U1) unknown types
# kept; (F1) replace keeps foreign sections byte-for-byte, starts fresh over an unparseable container, refuses a
# duplicate type and the reserved types 0x0002/0x0003; (E1) encode's bounds; (T1) residue past TOTLEN is reported.
#
# What this does NOT prove: that a phone's persistent data block takes the 1024 bytes and gives them back. That is
# FleetStore's write path and the hardware checks, which do not exist yet.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC OR NO PYTHON3, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-pdb-container-java.sh              # the cases and the oracle
#   bash test-pdb-container-java.sh --mutate     # ... plus mutants that must each CONVICT the suite
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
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
  echo "test-pdb-container-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "test-pdb-container-java: FAIL -- no python3 for the oracle; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /'

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

PC="$SRC/PdbContainer.java"
CASES="$HERE/tests/pdb-container/PdbContainerCases.java"

# The oracle: the same inputs as G1 and G2 in PdbContainerCases, built from docs/owner-claim-spec.md section 2.1.
ORACLE=$(python3 - <<'PY'
import hashlib, struct

def container(sections):
    body = b''
    for stype, payload in sorted(sections, key=lambda s: s[0]):    # ascending STYPE
        body += struct.pack('>HH', stype, len(payload)) + payload + b'\x00' * (-len(payload) % 4)
    totlen = 12 + len(body) + 32
    c = b'NWPB' + struct.pack('>BBHHH', 1, len(sections), totlen, 0, 0) + body
    c += hashlib.sha256(b'nowhere-pdb-v1|' + c).digest()
    assert len(c) == totlen <= 1024
    return c + b'\x00' * (1024 - len(c))

owner = bytes(i & 0xFF for i in range(82))
portal = bytes(0xA0 + i for i in range(8))
g1 = container([(0x0004, owner), (0x0005, portal)])
assert g1[6:8] == b'\x00\x90'
print('hex G1 ' + g1.hex())
print('hex G2 ' + container([(0x7777, b''), (0x0001, bytes(0x10 + i for i in range(5))), (0x0004, owner)]).hex())
PY
) || { echo "test-pdb-container-java: FAIL -- the python3 oracle did not run"; exit 2; }

cases() { # cases <PdbContainer.java> [quiet]: 0 pass, 1 a case or the oracle failed, 2 did not compile
  local pc=$1 quiet=${2:-} cls out got rc=0 id want have
  if [ ! -f "$pc" ] || [ ! -f "$CASES" ]; then
    [ -z "$quiet" ] && echo "FAIL G1-T1 $pc or $CASES is missing"
    return 1
  fi
  cls=$(mktemp -d -p "$W") || return 2
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$cls" "$pc" "$CASES" 2>&1); then
    [ -z "$quiet" ] && printf '%s\n' "$out"
    rm -rf "$cls"; return 2
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.PdbContainerCases 2>&1) || rc=$?
  rm -rf "$cls"
  [ -z "$quiet" ] && printf '%s\n' "$out" | grep -v '^hex '
  for id in G1 G2; do
    want=$(printf '%s\n' "$ORACLE" | sed -n "s/^hex $id //p")
    have=$(printf '%s\n' "$out" | sed -n "s/^hex $id //p")
    if [ -n "$want" ] && [ "$have" = "$want" ]; then
      [ -z "$quiet" ] && echo "ok G2 the $id container matches the python3 oracle byte for byte"
    else
      [ -z "$quiet" ] && echo "FAIL G2 the $id container differs from the python3 oracle"
      rc=1
    fi
  done
  [ "$rc" -eq 0 ] && return 0
  return 1
}

cases "$PC"; rc=$?
if [ "$rc" -ne 0 ]; then echo "test-pdb-container-java: FAIL (rc $rc)"; exit 1; fi
echo "test-pdb-container-java: cases and oracle pass"
[ "$MUTATE" -eq 1 ] || exit 0

fails=0
mutant() { # mutant <name> <exact anchor> <replacement> [want: convicted|survives]
  local name=$1 anchor=$2 rep=$3 want=${4:-convicted} d mpc rc=0
  d=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  mpc="$d/PdbContainer.java"
  cp "$PC" "$mpc"
  if ! python3 - "$mpc" "$anchor" "$rep" <<'PY'
import io, re, sys
p, anchor, rep = sys.argv[1:4]
s = io.open(p, encoding='utf-8').read()
if s.count(anchor) != 1:
    sys.exit(3)  # the anchor must occur exactly once
io.open(p, 'w', encoding='utf-8').write(re.sub(re.escape(anchor), lambda m: rep, s, count=1))
PY
  then
    echo "  $name: ⚠ NOT APPLIED (the anchor does not occur exactly once)"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  if cmp -s "$mpc" "$PC"; then
    echo "  $name: ⚠ NOT APPLIED"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  cases "$mpc" quiet; rc=$?
  if [ "$want" = survives ]; then
    if [ "$rc" -eq 0 ]; then echo "  $name: survives (control)"
    else echo "  $name: ⚠ the control FAILED the suite (rc $rc)"; fails=$((fails + 1)); fi
  elif [ "$rc" -eq 1 ]; then echo "  $name: convicted"
  elif [ "$rc" -eq 0 ]; then echo "  $name: ⚠ SURVIVED"; fails=$((fails + 1))
  else echo "  $name: ⚠ DID NOT COMPILE"; fails=$((fails + 1)); fi
  rm -rf "$d"
}

echo "mutants:"
mutant "M1 a MAGIC letter changed (G1, G2)" '{0x4E, 0x57, 0x50, 0x42}' '{0x4E, 0x57, 0x50, 0x43}'
mutant "M2 the checksum label changed (G1, G2)" 'CHK_LABEL = "nowhere-pdb-v1|"' 'CHK_LABEL = "nowhere-pdb-v2|"'
mutant "M3 the checksum range one byte longer (G1, G2)" 'md.update(c, 0, totlen - CHK_LEN);' 'md.update(c, 0, totlen - CHK_LEN + 1);'
mutant "M4 TOTLEN written little-endian (G1, G2)" 'putU16(container, 6, total);' 'container[6] = (byte) total; container[7] = (byte) (total >>> 8);'
mutant "M5 no 4-byte pad (G1, P1)" 'return (n + 3) & ~3;' 'return n;'
mutant "M6 the CVER check removed (D1)" 'if (raw.length > 4 && (raw[4] & 0xFF) != CVER) return fail(Status.BAD_VERSION);' ''
mutant "M7 the checksum not compared on decode (D1)" 'if (!MessageDigest.isEqual(checksum(raw, totlen), stored))' 'if (false)'
mutant "M8 the overrun check removed (D1, D2)" 'if (next > end) return new Result(Status.BAD_FRAME, null, tailClean);' ''
mutant "M9 the duplicate-type check removed from decode (D1, F1)" 'if (seen[type]) dup = true;' ''
mutant "M10 encode returns TOTLEN bytes, not 1024 (G1, E1)" 'return container;' 'return Arrays.copyOf(container, total);'
mutant "M11 encode keeps the input order (G1, G2)" 'sorted.sort(BY_TYPE);' ''
mutant "M12 all-zero read as NOT_OURS (D1)" 'raw.length == 0 || allZero(raw)' 'raw.length == 0'
mutant "M13 replace throws on BAD_CHECKSUM (F1)" 'Result r = decode(raw);' 'Result r = decode(raw); if (r.status() == Status.BAD_CHECKSUM) throw new IllegalStateException("bad checksum");'
mutant "M14 replace accepts type 0x0002 (F1)" 's.type == 0x0002 || ' ''
mutant "M15 replace starts fresh over DUPLICATE_TYPE (F1)" 'if (r.status() == Status.DUPLICATE_TYPE) throw new IllegalStateException("duplicate section type: not written");' ''
mutant "C0 a comment edit (control)" '// bytes 8..11, CFLAGS and RSVD, stay 0.' '// bytes 8..11, CFLAGS and RSVD, stay 0 (control edit).' survives

if [ "$fails" -ne 0 ]; then echo "test-pdb-container-java: FAIL -- $fails mutant(s) not convicted"; exit 1; fi
echo "test-pdb-container-java: all mutants convicted, the control survives"
