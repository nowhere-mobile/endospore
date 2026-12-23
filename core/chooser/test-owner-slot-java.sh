#!/usr/bin/env bash
# test-owner-slot-java.sh [--mutate] -- NWP-20261229-08: OwnerSlot, the pure codec of the consumer owner slot
# (persistent-data-block section 0x0004, docs/owner-identity-spec.md section 5.2) and its reset-code tag TAG_U
# (section 2.2). Backlog section B "P0: no Factory Reset Protection — a reset unit lets anyone enrol as owner and reach
# OEM unlocking".
#
# WHY A NEW SUITE. No suite covers the consumer owner slot: test-pdb-container-java.sh pins the container alone, and
# test-fleet-enrolment-java.sh the fleet ER, a different section with a different trust root.
#
# WHAT RUNS. OwnerSlot and PdbContainer (pure Java) are compiled with tests/owner-slot/OwnerSlotCases.java ALONE and
# RUN. (O1) a golden TAG_U against a python3 oracle built here from the spec text, never from the Java; (O2) encodeArmed
# round-trips through decode, and its 82 bytes equal a python3 struct build of the same slot; (O3) matches(); (O4) each
# status in decode's order and the encoder's refusals; (O5) the one released form; (O6) read() through PdbContainer;
# (D1) never throws on 2000 random payloads.
#
# ARMING'S PURE HALF (NWP-20261230-04). Crockford and OwnerArm are compiled in the same pass, and
# tests/owner-slot/OwnerArmCases.java RUNS after OwnerSlotCases. (A1) Crockford.encode of 10 fixed bytes and REF16 of a
# fixed DPUB against the python3 oracle (int.from_bytes, 5-bit groups, the spec's alphabet); (A2) normalise(): case,
# O/I/L, dashes and spaces, the NWR prefix, 15 and 17 characters, a U; (A3) wrongGroup(), the first wrong group of
# four; (A4) mint()'s three SecureRandom draws (16, 10, 16 bytes, in that order) through a scripted SecureRandom, the
# NWR- card form (also against the oracle), the all-zero DPUB refused; (A5) slot() decodes ARMED with CEIL_ORIGIN 83,
# CEIL_DAYS 1095, CEIL_RTH 17520, and the re-typed code matches; (A6) monthsSince2020; (A7) REF6 and a toString with no
# code in it; (A8) the accessors hand out copies. --mutate adds A-M1..A-M10 against Crockford and OwnerArm.
#
# THE GATE'S VERDICT (NWP-20270102-01). OwnerGate is compiled in the same pass, and tests/owner-slot/OwnerGateCases.java
# RUNS after OwnerArmCases. (G1) fromRead() gives section 5.4's Claim and its Why for an empty block, 1024 zero bytes, no
# section 0x0004, garbage, a CFLAGS bit, the released form, an armed slot, a SecurityException, an IOException and a
# null read, and only NOT_READ and CLAIMED block enrol; (G2) the wall ceiling of origin 83 and 1095 days is 1890691200,
# a literal from python3, never from java.time, and fires at that second, not one before; (G3) the runtime ceiling
# fires at 17,520 h, reads a negative count as 0, and the wall branch wins when both fire; (G4) readAgain() retries
# only UNAVAILABLE, 3 reads in all; (G5) tryCode(): OK, WRONG, MALFORMED and NOT_CLAIMED, 10 counted tries a boot, and
# a malformed code or a refused try counts nothing; (G6) 2000 random reads never throw. --mutate adds G-M1..G-M10.
#
# What this does NOT prove: that a phone's persistent data block holds an owner slot, or that the gate honours it.
# Nothing calls OwnerArm or OwnerGate yet. The runtime accumulator, the binder read loop, the gate at the three enrol
# choke points with the claim screen, arming at enrol (the shown code, the PDB write and its read-back) and release
# are later slices; the device proof is theirs.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC OR NO PYTHON3, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-owner-slot-java.sh              # the cases and the oracle
#   bash test-owner-slot-java.sh --mutate     # ... plus mutants that must each CONVICT the suite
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
  echo "test-owner-slot-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "test-owner-slot-java: FAIL -- no python3 for the oracle; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /'

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

OS="$SRC/OwnerSlot.java"
PC="$SRC/PdbContainer.java"
CR="$SRC/Crockford.java"
OA="$SRC/OwnerArm.java"
OG="$SRC/OwnerGate.java"
CASES="$HERE/tests/owner-slot/OwnerSlotCases.java"
ACASES="$HERE/tests/owner-slot/OwnerArmCases.java"
GCASES="$HERE/tests/owner-slot/OwnerGateCases.java"

# The oracle, from docs/owner-identity-spec.md section 2.2 and section 5.2's table, never from the Java:
# TAG_U = HMAC-SHA256(PBKDF2-HMAC-SHA256(code_ascii, SALT_U, KDF_ITERS, 32), "nwid/v1/U|" || hex(DPUB)), and the
# 82-byte ARMED slot of the same inputs. The inputs equal OwnerSlotCases' CODE, DPUB, SALT, ITERS, ORIGIN, DAYS, RTH.
ORACLE=$(python3 - <<'PY'
import hashlib, hmac, struct
code = b'ABCD-EFGH-JKMN-PQRS'
dpub = bytes.fromhex('0123456789abcdeffedcba9876543210')
salt = bytes.fromhex('a0a1a2a3a4a5a6a7a8a9aaabacadaeaf')
iters, origin, days, rth = 1000, 83, 1095, 17520
k = hashlib.pbkdf2_hmac('sha256', code, salt, iters, 32)
tag = hmac.new(k, b'nwid/v1/U|' + dpub.hex().encode('ascii'), hashlib.sha256).digest()
# SVER CFLAGS AFLAGS STATE | DPUB | SALT_U | KDF_ID RSVD | KDF_ITERS | TAG_U | CEIL_ORIGIN CEIL_DAYS CEIL_RTH
slot = struct.pack('>BBBB16s16sBBI32sHHI', 1, 0, 0, 1, dpub, salt, 1, 0, iters, tag, origin, days, rth)
assert len(slot) == 82
print('tag O1 ' + tag.hex())
print('slot O2 ' + slot.hex())
# Section 6.3 and 2.2: Crockford base32 is the bits read most significant first, 5 per character, through this
# alphabet; the code is UNIT's 16 characters shown NWR-XXXX-XXXX-XXXX-XXXX; REF16 = crockford32(SHA-256("nwid/v1/ref|"
# || DPUB))[0..15]. The inputs equal OwnerArmCases' UNIT and DPUB.
alpha = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'
def crock(b, n):
    v, bits = int.from_bytes(b, 'big'), len(b) * 8
    return ''.join(alpha[(v >> (bits - 5 * (i + 1))) & 31] for i in range(n))
unit = bytes.fromhex('9a3f07c25e81d4b6f019')
adpub = bytes.fromhex('8f1e2d3c4b5a69788796a5b4c3d2e1f0')
code = crock(unit, 16)
print('crock A1 ' + code)
print('ref A1 ' + crock(hashlib.sha256(b'nwid/v1/ref|' + adpub).digest(), 16))
print('code A4 NWR-' + '-'.join(code[i:i + 4] for i in range(0, 16, 4)))
PY
) || { echo "test-owner-slot-java: FAIL -- the python3 oracle did not run"; exit 2; }

cases() { # cases [<a mutated copy of one source>] [quiet]: 0 pass, 1 a case or the oracle failed, 2 did not compile
  # The copy replaces the source of the same file name; with none, every source is the tree's own.
  local mut=${1:-} quiet=${2:-} cls out aout gout rc=0 key want have f
  local srcs=()
  for f in "$OS" "$PC" "$CR" "$OA" "$OG" "$CASES" "$ACASES" "$GCASES"; do
    if [ -n "$mut" ] && [ "$(basename "$f")" = "$(basename "$mut")" ]; then f=$mut; fi
    if [ ! -f "$f" ]; then
      [ -z "$quiet" ] && echo "FAIL O1-G6 $f is missing"
      return 1
    fi
    srcs+=("$f")
  done
  cls=$(mktemp -d -p "$W") || return 2
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$cls" "${srcs[@]}" 2>&1); then
    [ -z "$quiet" ] && printf '%s\n' "$out"
    rm -rf "$cls"; return 2
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.OwnerSlotCases 2>&1) || rc=1
  aout=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.OwnerArmCases 2>&1) || rc=1
  gout=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.OwnerGateCases 2>&1) || rc=1
  rm -rf "$cls"
  out=$(printf '%s\n%s\n%s\n' "$out" "$aout" "$gout")
  [ -z "$quiet" ] && printf '%s\n' "$out" | grep -v '^tag \|^slot \|^crock \|^ref \|^code '
  for key in "tag O1" "slot O2" "crock A1" "ref A1" "code A4"; do
    want=$(printf '%s\n' "$ORACLE" | sed -n "s/^$key //p")
    have=$(printf '%s\n' "$out" | sed -n "s/^$key //p")
    if [ -n "$want" ] && [ "$have" = "$want" ]; then
      [ -z "$quiet" ] && echo "ok ${key#* } the $key bytes match the python3 oracle"
    else
      [ -z "$quiet" ] && echo "FAIL ${key#* } the $key bytes ($have) differ from the python3 oracle ($want)"
      rc=1
    fi
  done
  [ "$rc" -eq 0 ] && return 0
  return 1
}

cases "$OS"; rc=$?
if [ "$rc" -ne 0 ]; then echo "test-owner-slot-java: FAIL (rc $rc)"; exit 1; fi
echo "test-owner-slot-java: cases and oracle pass"
[ "$MUTATE" -eq 1 ] || exit 0

fails=0
mutant() { # mutant <name> <exact anchor> <replacement> [want: convicted|survives] [target source, default OwnerSlot]
  local name=$1 anchor=$2 rep=$3 want=${4:-convicted} target=${5:-$OS} d mos rc=0
  d=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  mos="$d/$(basename "$target")"
  cp "$target" "$mos"
  if ! python3 - "$mos" "$anchor" "$rep" <<'PY'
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
  if cmp -s "$mos" "$target"; then
    echo "  $name: ⚠ NOT APPLIED"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  cases "$mos" quiet; rc=$?
  if [ "$want" = survives ]; then
    if [ "$rc" -eq 0 ]; then echo "  $name: survives (control)"
    else echo "  $name: ⚠ the control FAILED the suite (rc $rc)"; fails=$((fails + 1)); fi
  elif [ "$rc" -eq 1 ]; then echo "  $name: convicted"
  elif [ "$rc" -eq 0 ]; then echo "  $name: ⚠ SURVIVED"; fails=$((fails + 1))
  else echo "  $name: ⚠ DID NOT COMPILE"; fails=$((fails + 1)); fi
  rm -rf "$d"
}

echo "mutants:"
mutant "M1 the TAG_U label changed (O1)" 'U_LABEL = "nwid/v1/U|"' 'U_LABEL = "nwid/v1/u|"'
mutant "M2 upper-case hex of DPUB (O1)" '"0123456789abcdef".toCharArray()' '"0123456789ABCDEF".toCharArray()'
mutant "M3 PBKDF2 one iteration short (O1)" 'for (int i = 1; i < iters; i++) {' 'for (int i = 2; i < iters; i++) {'
mutant "M4 matches() compares a one-byte prefix (O3)" 'return MessageDigest.isEqual(want, slot.tagU);' \
  'return MessageDigest.isEqual(Arrays.copyOf(want, 1), Arrays.copyOf(slot.tagU, 1));'
mutant "M5 the CFLAGS check removed (O4)" 'if (u8(payload, OFF_CFLAGS) != 0) {' 'if (false) {'
mutant "M6 the KDF_ITERS ceiling one higher (O4)" 'iters == 0 || iters > MAX_KDF_ITERS)' \
  'iters == 0 || iters > MAX_KDF_ITERS + 1)'
mutant "M7 CEIL_RTH 0 accepted (O4)" 'days == 0 || rth == 0)' 'days == 0)'
mutant "M8 the released form keeps a DPUB (O5)" 'layout(STATE_RELEASED, new byte[DPUB_LEN],' \
  'layout(STATE_RELEASED, new byte[] {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16},'
mutant "M9 read() takes section 0x0001 (O6)" 'r.section(PdbContainer.STYPE_OWNER_SLOT)' \
  'r.section(PdbContainer.STYPE_FLEET_ER)'
mutant "M10 matches() true for RELEASED (O3)" 'if (slot.status != Status.ARMED) {' \
  'if (slot.status == Status.RELEASED) { return true; } if (slot.status != Status.ARMED) {'
mutant "M11 the all-zero DPUB check removed (O4)" 'if (allZero(payload, OFF_DPUB, DPUB_LEN)) {' 'if (false) {'
mutant "C0 a comment edit (control)" '// CFLAGS, AFLAGS and RSVD stay 0.' '// CFLAGS, AFLAGS and RSVD stay 0 (control edit).' survives
# NWP-20261230-04: arming's pure half, Crockford and OwnerArm.
mutant "A-M1 the alphabet with I in place of J (A1)" 'ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";' \
  'ALPHABET = "0123456789ABCDEFGHIKMNPQRSTVWXYZ";' convicted "$CR"
mutant "A-M2 least-significant bits first (A1)" 'long bit = (long) c * 5 + k;' 'long bit = (long) c * 5 + (4 - k);' \
  convicted "$CR"
mutant "A-M3 O->0 dropped (A2)" "if (ch == 'O') {" "if (ch == '\\0') {" convicted "$CR"
mutant "A-M4 U accepted (A2)" 'if (ALPHABET.indexOf(s.charAt(i)) < 0) {' \
  "if (ALPHABET.indexOf(s.charAt(i)) < 0 && s.charAt(i) != 'U') {" convicted "$CR"
mutant "A-M5 SALT_U drawn before UNIT (A4)" 'rnd.nextBytes(unit);
        byte[] saltU = new byte[SALT_LEN];
        rnd.nextBytes(saltU);' 'byte[] saltU = new byte[SALT_LEN];
        rnd.nextBytes(saltU);
        rnd.nextBytes(unit);' convicted "$OA"
mutant "A-M6 UNIT 9 bytes (A4)" 'UNIT_LEN = 10;' 'UNIT_LEN = 9;' convicted "$OA"
mutant "A-M7 the REF label changed (A1)" 'REF_LABEL = "nwid/v1/ref|";' 'REF_LABEL = "nwid/v1/REF|";' convicted "$OA"
mutant "A-M8 2020-01 counted as month 1 (A5, A6)" '+ t.getMonthValue() - 1;' '+ t.getMonthValue();' convicted "$OA"
mutant "A-M9 wrongGroup returns the last differing group (A3)" 'for (int g = 0; g < CODE_CHARS / GROUP; g++) {' \
  'for (int g = CODE_CHARS / GROUP - 1; g >= 0; g--) {' convicted "$CR"
mutant "A-M10 codeAscii keeps the dashes (A5)" 'return code16.getBytes(StandardCharsets.US_ASCII);' \
  'return resetCode().substring(CODE_PREFIX.length()).getBytes(StandardCharsets.US_ASCII);' convicted "$OA"
mutant "A-C0 a comment edit in OwnerArm (control)" '/** Never a field. */' '/** Never a field (control edit). */' survives "$OA"
# NWP-20270102-01: the gate's verdict, OwnerGate.
mutant "G-M1 the wall test > in place of >= (G2)" 'if (nowUnixSecs >= wallCeilingUnix(' 'if (nowUnixSecs > wallCeilingUnix(' \
  convicted "$OG"
mutant "G-M2 the runtime branch removed (G3)" 'if (hours >= s.ceilRth()) {' 'if (false) {' convicted "$OG"
mutant "G-M3 RELEASED read as CLAIMED (G1)" 'return of(Claim.RELEASED, Why.NONE);' \
  'return new Verdict(Claim.CLAIMED, Why.NONE, s);' convicted "$OG"
mutant "G-M4 DENIED mapped to NONE (G1)" 'return of(Claim.UNAVAILABLE, Why.DENIED);' 'return of(Claim.NONE, Why.DENIED);' \
  convicted "$OG"
mutant "G-M10 EMPTY decided by raw.length == 0 alone (G1)" \
  'return PdbContainer.decode(raw).status() == PdbContainer.Status.EMPTY' 'return raw.length == 0' convicted "$OG"
mutant "G-M5 MALFORMED counted (G5)" '            if (code == null) {
                return Attempt.MALFORMED;' '            if (code == null) {
                t.used++;
                return Attempt.MALFORMED;' convicted "$OG"
mutant "G-M6 MAX_TRIES 11 (G5)" 'MAX_TRIES = 10;' 'MAX_TRIES = 11;' convicted "$OG"
mutant "G-M7 the TOO_MANY check after matches (G5)" '            if (t.used >= MAX_TRIES) {
                return Attempt.TOO_MANY;
            }
            t.used++;
            return OwnerSlot.matches(v.slot, code.getBytes(StandardCharsets.US_ASCII)) ? Attempt.OK : Attempt.WRONG;' \
  '            t.used++;
            if (OwnerSlot.matches(v.slot, code.getBytes(StandardCharsets.US_ASCII))) {
                return Attempt.OK;
            }
            return t.used > MAX_TRIES ? Attempt.TOO_MANY : Attempt.WRONG;' convicted "$OG"
mutant "G-M8 READ_TRIES 4 (G4)" 'READ_TRIES = 3;' 'READ_TRIES = 4;' convicted "$OG"
mutant "G-M9 the origin month counted from 1 (G2)" '.plusMonths(originMonths)' '.plusMonths(originMonths - 1)' \
  convicted "$OG"
mutant "G-C0 a comment edit in OwnerGate (control)" '/** The enum names only. */' \
  '/** The enum names only (control edit). */' survives "$OG"

if [ "$fails" -ne 0 ]; then echo "test-owner-slot-java: FAIL -- $fails mutant(s) not convicted"; exit 1; fi
echo "test-owner-slot-java: all mutants convicted, the control survives"
