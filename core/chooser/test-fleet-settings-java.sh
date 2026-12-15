#!/usr/bin/env bash
# test-fleet-settings-java.sh [--mutate] -- NWP-20261228-16: the fleet settings object v1 (docs/fleet-signed-objects.md
# sections 2, 3.3, 4 and 5; docs/product-decisions.md 2026-12-07 and 2026-12-10; backlog section G "A fleet's settings
# object (v1, six settings) is verified and read, but nothing fetches, stores or applies it").
#
# WHY A NEW SUITE. No suite compiles a settings verifier: test-pdb-container-java.sh pins PdbContainer alone with its
# python3 oracle, and test-pdb-probe-java.sh pins the debug-only probe.
#
# WHAT RUNS. FleetSettings (pure Java) is compiled with tests/fleet-settings/FleetSettingsCases.java and PdbContainer.java
# ALONE and RUN. The cases sign their objects with the JDK's Ed25519 from RFC 8032 section 7.1's published TEST 3 seed
# (TEST 2 for a stranger's key): (S1) the six-entry object is 114 bytes, its header matches a python3 struct oracle
# built here from the spec, never from the Java, and it verifies with UNIT all zero and with the ER's unit; (S2) every
# status, in order; (S3) no entries reads every absent meaning; (S4) push 0x04 changes nothing; (S5) unknown IDs are
# ignored and counted, a wrong LEN or value reads absent; (S6) duplicates, descending IDs and overruns reject; (S7) SEQ
# against the stored SEQ; (S8) another unit, another key; (S9) fromPdb and mayReplace; (S10) ENTLEN 264 and 265;
# (D1) verify never throws on 2000 random inputs. NWP-20261230-19 adds the store writer pdbWith (section 3.3, answers 2
# and 13): (S11) a SEQ 5 object is written into section 0x0006 byte for byte, 0x0001 and 0x0004 kept byte for byte;
# (S12) SEQ 5 and SEQ 4 over the stored SEQ 5 are refused, SEQ 6 replaces it whole (no merge); (S13) no 0x0001, no
# room, an EMPTY or random container, a duplicate type, another key, another unit and a null object each give null,
# never a throw; (S14) a stored object that no longer verifies is replaced, and ENTLEN 264 fits beside a 512-byte
# 0x0001. S-M1..S-M4 must each be convicted by the FAIL lines they name.
#
# What this does NOT prove: that anything fetches, stores on the device or applies a setting. Nothing calls
# FleetSettings yet.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC OR NO PYTHON3, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-fleet-settings-java.sh              # the cases and the oracle
#   bash test-fleet-settings-java.sh --mutate     # ... plus mutants that must each CONVICT the suite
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
  echo "test-fleet-settings-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "test-fleet-settings-java: FAIL -- no python3 for the oracle; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /'

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

FS="$SRC/FleetSettings.java"
PC="$SRC/PdbContainer.java"
CASES="$HERE/tests/fleet-settings/FleetSettingsCases.java"

# The oracle: S1's header in FleetSettingsCases, built from docs/fleet-signed-objects.md section 3.3: MAGIC 'NWFS',
# VER 1, CFLAGS 0, ENTLEN u16 = 18 (section 4's six entries), UNIT 0x10..0x1F, SEQ u32 0x01020304, RSVD 0.
ORACLE=$(python3 - <<'PY'
import struct
entries = bytes.fromhex('010101' '020101' '030100' '040101' '050101' '060101')
assert len(entries) == 18
unit = bytes(0x10 + i for i in range(16))
header = b'NWFS' + struct.pack('>BBH', 1, 0, len(entries)) + unit + struct.pack('>II', 0x01020304, 0)
assert len(header) == 32 and 32 + len(entries) + 64 == 114
print('hex S1 ' + header.hex())
PY
) || { echo "test-fleet-settings-java: FAIL -- the python3 oracle did not run"; exit 2; }

cases() { # cases <FleetSettings.java> [quiet]: 0 pass, 1 a case or the oracle failed, 2 did not compile
  local fs=$1 quiet=${2:-} cls out rc=0 want have
  if [ ! -f "$fs" ] || [ ! -f "$PC" ] || [ ! -f "$CASES" ]; then
    [ -z "$quiet" ] && echo "FAIL S1-D1 $fs, $PC or $CASES is missing"
    return 1
  fi
  cls=$(mktemp -d -p "$W") || return 2
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$cls" "$fs" "$PC" "$CASES" 2>&1); then
    [ -z "$quiet" ] && printf '%s\n' "$out"
    rm -rf "$cls"; return 2
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.FleetSettingsCases 2>&1) || rc=$?
  rm -rf "$cls"
  [ -z "$quiet" ] && printf '%s\n' "$out" | grep -v '^hex '
  want=$(printf '%s\n' "$ORACLE" | sed -n 's/^hex S1 //p')
  have=$(printf '%s\n' "$out" | sed -n 's/^hex S1 //p')
  if [ -n "$want" ] && [ "$have" = "$want" ]; then
    [ -z "$quiet" ] && echo "ok S1 the header matches the python3 oracle byte for byte"
  else
    [ -z "$quiet" ] && echo "FAIL S1 the header differs from the python3 oracle"
    rc=1
  fi
  [ "$rc" -eq 0 ] && return 0
  return 1
}

cases "$FS"; rc=$?
if [ "$rc" -ne 0 ]; then echo "test-fleet-settings-java: FAIL (rc $rc)"; exit 1; fi
echo "test-fleet-settings-java: cases and oracle pass"
[ "$MUTATE" -eq 1 ] || exit 0

fails=0
mutant() { # mutant <name> <exact anchor> <replacement> [want: convicted|survives] [FAIL line the mutant must print]...
  local name=$1 anchor=$2 rep=$3 want=${4:-convicted} d mfs rc=0 out must missing=""
  shift 3; [ "$#" -gt 0 ] && shift
  d=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  mfs="$d/FleetSettings.java"
  cp "$FS" "$mfs"
  if ! python3 - "$mfs" "$anchor" "$rep" <<'PY'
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
  if cmp -s "$mfs" "$FS"; then
    echo "  $name: ⚠ NOT APPLIED"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  out=$(cases "$mfs"); rc=$?
  for must in "$@"; do
    case "$out" in *"FAIL $must"*) ;; *) missing="$missing [$must]" ;; esac
  done
  if [ -n "$missing" ] && [ "$rc" -eq 1 ]; then
    echo "  $name: ⚠ convicted, but not by:$missing"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  if [ "$want" = survives ]; then
    if [ "$rc" -eq 0 ]; then echo "  $name: survives (control)"
    else echo "  $name: ⚠ the control FAILED the suite (rc $rc)"; fails=$((fails + 1)); fi
  elif [ "$rc" -eq 1 ]; then echo "  $name: convicted"
  elif [ "$rc" -eq 0 ]; then echo "  $name: ⚠ SURVIVED"; fails=$((fails + 1))
  else echo "  $name: ⚠ DID NOT COMPILE"; fails=$((fails + 1)); fi
  rm -rf "$d"
}

echo "mutants:"
mutant "M1 the signature label changed (S1)" 'SIG_LABEL = "nowhere-fleet-settings-v1|"' 'SIG_LABEL = "nowhere-fleet-settings-v2|"'
mutant "M2 the signature over the entries only (S1)" 's.update(obj, 0, HEADER + entlen);' 's.update(obj, HEADER, entlen);'
mutant "M3 the UNIT check removed (S2, S8)" 'if (!allZero(obj, 8, UNIT_LEN) && !sameUnit(obj, erUnit)) return fail(Status.OTHER_UNIT);' ''
mutant "M4 SEQ equal to the stored SEQ accepted (S7)" 'if (seq <= storedSeq) return fail(Status.STALE);' 'if (seq < storedSeq) return fail(Status.STALE);'
mutant "M5 SEQ 0 accepted (S7)" 'if (seq == 0) return fail(Status.STALE);' ''
mutant "M6 a duplicate ID accepted (S6)" 'if (id == prev) return fail(Status.BAD_ENTRIES);' ''
mutant "M7 descending IDs accepted (S2, S6)" 'if (id < prev) return fail(Status.BAD_ENTRIES);' ''
mutant "M8 an unknown ID rejects the object (S5, S10)" 'unknown++;' 'return fail(Status.BAD_ENTRIES);'
mutant "M9 LEN 2 honoured (S5)" '} else if (len == 1 && ' '} else if (len >= 1 && '
mutant "M10 push 0x04 honoured as the call relay (S4)" 'boolean callRelay = vals[CALL_RELAY] == 1;' 'boolean callRelay = vals[CALL_RELAY] == 1 || vals[PUSH_OFF] == 1;'
mutant "M11 the gate look absent read as FALSE (S3)" 'Boolean gateLook = tri(vals[GATE_LOOK_OWNER_ONLY]);' 'Boolean gateLook = vals[GATE_LOOK_OWNER_ONLY] == 1;'
mutant "M12 the call relay absent read as allowed (S3)" 'boolean callRelay = vals[CALL_RELAY] == 1;' 'boolean callRelay = vals[CALL_RELAY] != 0;'
mutant "M13 MAX_ENTLEN 265 (S10)" 'static final int MAX_ENTLEN = 264;' 'static final int MAX_ENTLEN = 265;'
mutant "M14 a CFLAGS bit accepted (S2)" 'if (obj[5] != 0) return fail(Status.BAD_FLAGS);' 'if ((obj[5] & 0xFE) != 0) return fail(Status.BAD_FLAGS);'
mutant "S-M1 the 0x0001 presence check removed (S13)" \
  'if (decoded.section(PdbContainer.STYPE_FLEET_ER) == null) return null;' '' convicted \
  'S13 a container with 0x0004 and no 0x0001 -> no write' 'S13 an EMPTY (all-zero) container -> no write'
mutant "S-M2 the stored SEQ passed as 0 always (S12)" \
  'stored.ok() ? stored.seq() : 0L' '0L' convicted 'S12 SEQ 5 over the stored SEQ 5 -> no write'
mutant "S-M3 replace's IllegalArgumentException rethrown (S13)" \
  'catch (IllegalArgumentException | IllegalStateException e) {' 'catch (IllegalStateException e) {' convicted \
  'S13 threw IllegalArgumentException'
mutant "S-M4 the enrolment-record check looks for 0x0004 (S13, S14)" \
  'decoded.section(PdbContainer.STYPE_FLEET_ER)' 'decoded.section(PdbContainer.STYPE_OWNER_SLOT)' convicted \
  'S13 a container with 0x0004 and no 0x0001 -> no write' \
  'S14 an ENTLEN 264 object fits beside a 512-byte 0x0001 with no 0x0004'
mutant "C0 a comment edit (control)" '// bytes 28..31, RSVD, are signed but not read.' '// bytes 28..31, RSVD, are signed but not read (control edit).' survives

if [ "$fails" -ne 0 ]; then echo "test-fleet-settings-java: FAIL -- $fails mutant(s) not convicted"; exit 1; fi
echo "test-fleet-settings-java: all mutants convicted, the control survives"
