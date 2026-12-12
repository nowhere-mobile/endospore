#!/usr/bin/env bash
# test-fleet-enrolment-java.sh [--mutate] -- NWP-20261228-15: the fleet-owner certificate (FOC) and the enrolment
# record (ER, NWPB section 0x0001) codec and verifier, FleetEnrolment (docs/fleet-signed-objects.md sections 2, 3.1,
# 3.2 and 5, decided 2026-12-10; backlog section G "Reset-surviving enrolment record (ER) + owner claim on the PDB").
#
# WHY A NEW SUITE. No suite compiles these classes together: test-pdb-container-java.sh pins PdbContainer alone with
# its python3 oracle, and FleetEnrolment reads the ER through PdbContainer.
#
# WHAT RUNS. FleetEnrolment and PdbContainer (pure Java) are compiled with tests/fleet-enrolment/FleetEnrolmentCases.java
# ALONE and RUN. Every fixture is signed in the cases with the JDK's Ed25519 from RFC 8032 section 7.1's TEST 1
# (root A) and TEST 2 (the fleet owner) secret keys; SET_PUB is TEST 3's public key. (K1) the key id against a python3
# hashlib oracle built here from the spec, never from the Java; (C1) the FOC's slots and every failure status; (E1) a
# full 512-byte ENROLLED payload, every getter, and read() through a PdbContainer; (E2) each failing check in the
# spec's order; (E3) a 332-byte body: verified whole, its tail at 400; (E4) the ceilings; (E5) the text bounds;
# (E6) the released form; (E7) read()'s container statuses; (E8) the tail offsets and the reserved bytes 8..11;
# (D1) never throws on 2000 random payloads.
#
# What this does NOT prove: that a phone's persistent data block holds an ER, or that Android's Ed25519 provider
# verifies as the JDK's does. That is FleetStore's device read and the hardware checks, which do not exist yet.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC OR NO PYTHON3, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-fleet-enrolment-java.sh              # the cases and the oracle
#   bash test-fleet-enrolment-java.sh --mutate     # ... plus mutants that must each CONVICT the suite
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
  echo "test-fleet-enrolment-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "test-fleet-enrolment-java: FAIL -- no python3 for the oracle; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /'

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

FE="$SRC/FleetEnrolment.java"
PC="$SRC/PdbContainer.java"
CASES="$HERE/tests/fleet-enrolment/FleetEnrolmentCases.java"

# The oracle: KID(pub) = SHA-256("nowhere-fleet-kid-v1|" || pub)[0..8] (docs/fleet-signed-objects.md section 2), of
# RFC 8032 section 7.1 TEST 1's public key.
ORACLE=$(python3 - <<'PY'
import hashlib
pub = bytes.fromhex('d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a')
print('hex K1 ' + hashlib.sha256(b'nowhere-fleet-kid-v1|' + pub).digest()[:8].hex())
PY
) || { echo "test-fleet-enrolment-java: FAIL -- the python3 oracle did not run"; exit 2; }

cases() { # cases <FleetEnrolment.java> [quiet]: 0 pass, 1 a case or the oracle failed, 2 did not compile
  local fe=$1 quiet=${2:-} cls out rc=0 want have
  if [ ! -f "$fe" ] || [ ! -f "$PC" ] || [ ! -f "$CASES" ]; then
    [ -z "$quiet" ] && echo "FAIL K1-D1 $fe, $PC or $CASES is missing"
    return 1
  fi
  cls=$(mktemp -d -p "$W") || return 2
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$cls" "$fe" "$PC" "$CASES" 2>&1); then
    [ -z "$quiet" ] && printf '%s\n' "$out"
    rm -rf "$cls"; return 2
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.FleetEnrolmentCases 2>&1) || rc=1
  rm -rf "$cls"
  [ -z "$quiet" ] && printf '%s\n' "$out" | grep -v '^hex '
  want=$(printf '%s\n' "$ORACLE" | sed -n 's/^hex K1 //p')
  have=$(printf '%s\n' "$out" | sed -n 's/^hex K1 //p')
  if [ -n "$want" ] && [ "$have" = "$want" ]; then
    [ -z "$quiet" ] && echo "ok K1 the key id matches the python3 oracle ($want)"
  else
    [ -z "$quiet" ] && echo "FAIL K1 the key id ($have) differs from the python3 oracle ($want)"
    rc=1
  fi
  [ "$rc" -eq 0 ] && return 0
  return 1
}

cases "$FE"; rc=$?
if [ "$rc" -ne 0 ]; then echo "test-fleet-enrolment-java: FAIL (rc $rc)"; exit 1; fi
echo "test-fleet-enrolment-java: cases and oracle pass"
[ "$MUTATE" -eq 1 ] || exit 0

fails=0
mutant() { # mutant <name> <exact anchor> <replacement> [want: convicted|survives]
  local name=$1 anchor=$2 rep=$3 want=${4:-convicted} d mfe rc=0
  d=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  mfe="$d/FleetEnrolment.java"
  cp "$FE" "$mfe"
  if ! python3 - "$mfe" "$anchor" "$rep" <<'PY'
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
  if cmp -s "$mfe" "$FE"; then
    echo "  $name: ⚠ NOT APPLIED"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  cases "$mfe" quiet; rc=$?
  if [ "$want" = survives ]; then
    if [ "$rc" -eq 0 ]; then echo "  $name: survives (control)"
    else echo "  $name: ⚠ the control FAILED the suite (rc $rc)"; fails=$((fails + 1)); fi
  elif [ "$rc" -eq 1 ]; then echo "  $name: convicted"
  elif [ "$rc" -eq 0 ]; then echo "  $name: ⚠ SURVIVED"; fails=$((fails + 1))
  else echo "  $name: ⚠ DID NOT COMPILE"; fails=$((fails + 1)); fi
  rm -rf "$d"
}

echo "mutants:"
mutant "M1 the cert label changed (C1)" 'CERT_LABEL = "nowhere-fleet-cert-v1|"' 'CERT_LABEL = "nowhere-fleet-cert-v2|"'
mutant "M2 the ER signature over BODY without the label (E1, E2)" 'ed25519(foPub, ER_LABEL_BYTES,' 'ed25519(foPub, new byte[0],'
mutant "M3 ROOT_ID 2 accepted (C1)" 'if (rootId > 1) {' 'if (rootId > 2) {'
mutant "M4 an all-zero root accepted (C1)" ' || allZero(root)' ''
mutant "M5 the cert signature not checked (C1)" 'if (!ed25519(root, CERT_LABEL_BYTES,' 'if (false && !ed25519(root, CERT_LABEL_BYTES,'
mutant "M6 the ER signature over 328 bytes when BODYLEN is larger (E3)" 'p, P_BODY, bodyLen, p,' 'p, P_BODY, BODY_LEN_V1, p,'
mutant "M7 check 2's length equality removed (E2)" 'p.length != P_BODY + bodyLen + SIG_LEN + TAIL_LEN' 'false'
mutant "M8 CEILING_DAYS 366 accepted (E4)" 'days > MAX_CEILING_DAYS' 'days > MAX_CEILING_DAYS + 1'
mutant "M9 CEILING_RUNTIME_H 0 accepted (E4)" 'hours == 0 || ' ''
mutant "M10 0x7F accepted (E5)" 'c > 0x7E' 'c > 0x7F'
mutant "M11 NAME_LEN 33 accepted (E5)" 'nameLen > NAME_MAX' 'nameLen > NAME_MAX + 1'
mutant "M12 a body CFLAGS bit accepted (E2)" ' || u8(p, P_CFLAGS) != 0' ''
mutant "M13 STATE 3 read as ENROLLED (E2)" 'if (state != STATE_ENROLLED) {' 'if (state != STATE_ENROLLED && state != 3) {'
mutant "M14 the KID label changed (K1)" 'KID_LABEL = "nowhere-fleet-kid-v1|"' 'KID_LABEL = "nowhere-fleet-kid-v2|"'
mutant "M15 read() takes 0x0004 (E1, E7)" 'r.section(PdbContainer.STYPE_FLEET_ER)' 'r.section(PdbContainer.STYPE_OWNER_SLOT)'
mutant "M16 seqFloor read at tail offset 8 (E8)" 'TAIL_SEQ_FLOOR = 4;' 'TAIL_SEQ_FLOOR = 8;'
mutant "M17 the tail read at the fixed payload offset 396 (E3)" 'this.tail = P_BODY + bodyLen + SIG_LEN;' 'this.tail = 396;'
mutant "C0 a comment edit (control)" '// Check 6.' '// Check 6 (control edit).' survives

if [ "$fails" -ne 0 ]; then echo "test-fleet-enrolment-java: FAIL -- $fails mutant(s) not convicted"; exit 1; fi
echo "test-fleet-enrolment-java: all mutants convicted, the control survives"
