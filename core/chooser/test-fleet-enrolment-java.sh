#!/usr/bin/env bash
# test-fleet-enrolment-java.sh [--mutate] -- NWP-20261228-15: the fleet-owner certificate (FOC) and the enrolment
# record (ER, NWPB section 0x0001) codec and verifier, FleetEnrolment (docs/fleet-signed-objects.md sections 2, 3.1,
# 3.2 and 5, decided 2026-12-10; backlog section G "Reset-surviving enrolment record (ER) + owner claim on the PDB").
#
# WHY A NEW SUITE. No suite compiles these classes together: test-pdb-container-java.sh pins PdbContainer alone with
# its python3 oracle, and FleetEnrolment reads the ER through PdbContainer.
#
# WHAT RUNS. FleetEnrolment, PdbContainer and FleetRoots (pure Java) are compiled with
# tests/fleet-enrolment/FleetEnrolmentCases.java ALONE and RUN. Every fixture is signed in the cases with the JDK's Ed25519 from RFC 8032 section 7.1's TEST 1
# (root A) and TEST 2 (the fleet owner) secret keys; SET_PUB is TEST 3's public key. (K1) the key id against a python3
# hashlib oracle built here from the spec, never from the Java; (C1) the FOC's slots and every failure status; (E1) a
# full 512-byte ENROLLED payload, every getter, and read() through a PdbContainer; (E2) each failing check in the
# spec's order; (E3) a 332-byte body: verified whole, its tail at 400; (E4) the ceilings; (E5) the text bounds;
# (E6) the released form; (E7) read()'s container statuses; (E8) the tail offsets and the reserved bytes 8..11;
# (D1) never throws on 2000 random payloads.
# FleetRoots (NWP-20261229-15) is compiled with them: (R1) the committed root A, root B and log key hold
# FleetRoots.invariant(), so a commit that sets one root, the same root twice, roots without a log key, a log key equal
# to a root, or an RFC 8032 test key FAILS here and cannot merge; (R2) every invariant reason, in order, on synthetic
# slots; (R3) the committed roots refuse a ROOT_ID 0 and a ROOT_ID 1 FOC with NO_ROOT; (R4) roots() and logKey()
# return copies; (R5) pair() keeps ROOT_ID order and turns a malformed string into a zero slot.
# NWP-20261229-17 adds FleetTail (the ER payload's tail writer and the blocked latch's rules,
# docs/fleet-lock-design.md section 3.3 steps 6a to 10 and section 5.2) to the same javac line: (L1) setLatch, only
# FLAGS and WRITES change, again -> null; (L2) clearLatch reverses it; (L3) advanceFloor moves SEQ_FLOOR and
# TC_RUNTIME_BASE in one write, an equal or lower seq -> null; (L4) WRITES saturates at 0xFFFFFFFF; (L5) a body that
# is not er.body() and a non-ENROLLED Er are refused; (L6) the reset story: a latched ER rewritten into a container
# by pdbWith keeps its 0x0004 section byte for byte and reads BLOCKED with the TC ABSENT; (L7) step10's 14 cases,
# unblockClears' four, and the released form and a fresh ER carry no set latch.
# NWP-20261230-15 adds FleetTail's redeemed-extend tail write and the term-end and budget arithmetic
# (docs/fleet-signed-objects.md section 3.5, answer 12): (L8) extend on the four rows of section 3.5's example table,
# each a 72-hour code: EXT_RUNTIME_UNTIL, EXT_UNTIL, UNLOCK_COUNTER, RUNTIME_SECS and WRITES read back, no other byte
# changes, and remainingBudget's verdict before and after; (L9) EXT_UNTIL's max, the 0xFFFFFFFF cap of
# EXT_RUNTIME_UNTIL, each accepted duration, and the refusals (an equal or lower counter, hours 48, t -1, r below
# RUNTIME_SECS, a body that is not er.body()); (L10) termEnd, lowestTrueTime (r below HWM_RUNTIME refused) and
# budgetExhausted, true only at 0.
# NWP-20261230-18 adds FleetRuntime (witness B's accrual rules, docs/fleet-lock-design.md section 5.3) to the same
# javac line, and FleetTail.checkpoint: (U1) deltaMs is max(0, min(delta, 2 x tick)) and refuses a tick <= 0;
# (U2) ten 120 s ticks from base 1000 -> R 2200, a 10-minute gap adds 240 s; (U3) R saturates at 0xFFFFFFFF;
# (U4) a checkpoint is due at 21600 s accrued, not at 21599, and not again after checkpointed(R); (U5) checkpoint
# raises RUNTIME_SECS and WRITES only, never lowers R, refuses a non-u32 R and a foreign body; (U6) the reset story:
# R checkpointed at 50000 into a container reads 50000, and a new FleetRuntime starts there.
#
# NWP-20261230-13 adds FleetStore (the chooser's one reader and writer of the persistent data block,
# docs/fleet-lock-design.md sections 2.3 and 2.4, docs/owner-identity-spec.md section 5.3 and section 8 row 33) to the
# same javac line, and runs tests/fleet-enrolment/FleetStoreCases.java after FleetEnrolmentCases, through an in-memory
# Block: (S1) no block -> UNAVAILABLE/NO_SERVICE and a write NO_SERVICE; (S2) a read SecurityException, other throw
# and null read -> UNAVAILABLE with DENIED, READ_ERROR, NULL_READ, never NONE; (S3) empty, zeros, owner-only and a
# BAD_SIG ER -> NONE, the signed ER -> ENROLLED with its payload, the released form -> RELEASED; (S4) a write onto an
# empty block is 1024 bytes and reads ENROLLED, and keeps 0x0004 byte for byte; (S5) FleetTail.setLatch's payload
# written reads blocked; (S6) FRP_ACTIVE, WRITE_ERROR, SHORT_WRITE, MISMATCH and READBACK_ERROR, one write() each;
# (S7) an unreadable pre-read writes nothing; (S8) a duplicate type, a reserved type and an oversize payload write
# nothing; (S9) two threads' writes both land (the static lock); (S10) raw() and erPayload() are copies; (S11) every
# log line is fixed tokens in three default locales. PINS, on the comment-stripped source: PdbBlock implements
# FleetStore.Block, calls getSystemService(PersistentDataBlockManager.class), and has no wipe( and no Log.;
# FleetStore has no android import. PdbBlock is pinned, never compiled here: it compiles only in `m NowhereChooser`.
#
# What this does NOT prove: that a phone's persistent data block holds an ER, that PersistentDataBlockManager reads
# and writes as the in-memory Block does, or that Android's Ed25519 provider verifies as the JDK's does. That is the
# gate-start read and the hardware checks, which do not exist yet: nothing calls FleetStore or FleetTail yet. Nor that R accrues on a
# phone: nothing ticks FleetRuntime and nothing writes its checkpoint to the PDB yet (the syncLoop tick and FleetStore's
# write are later slices).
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
FR="$SRC/FleetRoots.java"
FT="$SRC/FleetTail.java"
FS="$SRC/FleetStore.java"
PB="$SRC/PdbBlock.java"
FU="$SRC/FleetRuntime.java"
CASES="$HERE/tests/fleet-enrolment/FleetEnrolmentCases.java"
SCASES="$HERE/tests/fleet-enrolment/FleetStoreCases.java"

pins() { # pins <PdbBlock.java> <FleetStore.java> [quiet]: 0 every pin holds, 1 one does not, on comment-stripped text
  local pb=$1 fs=$2 quiet=${3:-} out
  out=$(python3 - "$pb" "$fs" <<'PY'
import io, re, sys
def strip(p):
    s = io.open(p, encoding='utf-8').read()
    out, i, n = [], 0, len(s)
    while i < n:
        if s.startswith('//', i):
            j = s.find('\n', i)
            i = n if j < 0 else j
        elif s.startswith('/*', i):
            j = s.find('*/', i + 2)
            i = n if j < 0 else j + 2
            out.append(' ')
        elif s[i] == '"':
            j = i + 1
            while j < n and s[j] != '"':
                j += 2 if s[j] == '\\' else 1
            out.append(s[i:j + 1])
            i = j + 1
        else:
            out.append(s[i])
            i += 1
    return ''.join(out)
pb, fs = strip(sys.argv[1]), strip(sys.argv[2])
bad = 0
def pin(what, ok):
    global bad
    print(('ok ' if ok else 'FAIL ') + what)
    bad += 0 if ok else 1
pin('P1 PdbBlock implements FleetStore.Block', re.search(r'\bimplements\s+FleetStore\s*\.\s*Block\b', pb) is not None)
pin('P2 PdbBlock calls getSystemService(PersistentDataBlockManager.class)',
    re.search(r'\bgetSystemService\s*\(\s*PersistentDataBlockManager\s*\.\s*class\s*\)', pb) is not None)
pin('P3 PdbBlock has no wipe(', re.search(r'\bwipe\s*\(', pb) is None)
pin('P4 PdbBlock has no Log.', re.search(r'\bLog\s*\.', pb) is None)
pin('P5 FleetStore has no android import', re.search(r'\bimport\s+(static\s+)?android\.', fs) is None)
sys.exit(1 if bad else 0)
PY
  ) && { [ -z "$quiet" ] && printf '%s\n' "$out"; return 0; }
  [ -z "$quiet" ] && printf '%s\n' "$out"
  return 1
}

# The oracle: KID(pub) = SHA-256("nowhere-fleet-kid-v1|" || pub)[0..8] (docs/fleet-signed-objects.md section 2), of
# RFC 8032 section 7.1 TEST 1's public key.
ORACLE=$(python3 - <<'PY'
import hashlib
pub = bytes.fromhex('d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a')
print('hex K1 ' + hashlib.sha256(b'nowhere-fleet-kid-v1|' + pub).digest()[:8].hex())
PY
) || { echo "test-fleet-enrolment-java: FAIL -- the python3 oracle did not run"; exit 2; }

cases() { # cases <source> [quiet]: 0 pass, 1 a case or the oracle failed, 2 did not compile
  # <source> is FleetEnrolment.java or a mutated copy of any compiled source; it replaces the compiled source whose
  # basename equals its basename.
  local src=$1 quiet=${2:-} cls out sout rc=0 want have f pb=$PB fs=$FS
  local -a srcs=()
  [ "$(basename "$PB")" = "$(basename "$src")" ] && pb=$src
  for f in "$FE" "$PC" "$FR" "$FT" "$FU" "$FS" "$CASES" "$SCASES"; do
    [ "$(basename "$f")" = "$(basename "$src")" ] && f=$src
    if [ ! -f "$f" ]; then
      [ -z "$quiet" ] && echo "FAIL K1-U6 $f is missing"
      return 1
    fi
    srcs+=("$f")
  done
  [ "$(basename "$FS")" = "$(basename "$src")" ] && fs=$src
  if [ ! -f "$pb" ]; then
    [ -z "$quiet" ] && echo "FAIL P1-P5 $pb is missing"
    return 1
  fi
  cls=$(mktemp -d -p "$W") || return 2
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$cls" "${srcs[@]}" 2>&1); then
    [ -z "$quiet" ] && printf '%s\n' "$out"
    rm -rf "$cls"; return 2
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.FleetEnrolmentCases 2>&1) || rc=1
  sout=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.FleetStoreCases 2>&1) || rc=1
  rm -rf "$cls"
  [ -z "$quiet" ] && printf '%s\n' "$out" | grep -v '^hex '
  [ -z "$quiet" ] && printf '%s\n' "$sout"
  pins "$pb" "$fs" "$quiet" || rc=1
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
mutant() { # mutant <name> <exact anchor> <replacement> [want: convicted|survives] [target: a path, default "$FE"]
  local name=$1 anchor=$2 rep=$3 want=${4:-convicted} tgt=${5:-$FE} d mfe rc=0
  d=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  mfe="$d/$(basename "$tgt")"
  cp "$tgt" "$mfe"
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
  if cmp -s "$mfe" "$tgt"; then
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
# NWP-20261229-17: FleetTail.
mutant "L-M1 setLatch writes bit 1 (L1)" 'out[t + FLAGS] | 0x01' 'out[t + FLAGS] | 0x02' convicted "$FT"
mutant "L-M2 WRITES not incremented (L1, L2, L3)" '            w++;' '' convicted "$FT"
mutant "L-M3 WRITES wraps to 0 (L4)" 'if (w < U32_MAX) {' 'if (true) {' convicted "$FT"
mutant "L-M4 latchedVerdict BLOCKED on UNREADABLE (L6)" '            case ABSENT:' '            case UNREADABLE:
            case ABSENT:' convicted "$FT"
mutant "L-M5 latchedVerdict ignores ROLLBACK (L6)" '            case ROLLBACK:
' '' convicted "$FT"
mutant "L-M6 step10 clears on VERIFIED_BLOCKED (L7)" 'if (o == TcOutcome.VERIFIED_OPEN && latched) {' 'if ((o == TcOutcome.VERIFIED_OPEN || o == TcOutcome.VERIFIED_BLOCKED) && latched) {' convicted "$FT"
mutant "L-M7 advanceFloor accepts an equal seq (L3)" 'if (seq <= u32(payload, t + SEQ_FLOOR)) {' 'if (seq < u32(payload, t + SEQ_FLOOR)) {' convicted "$FT"
mutant "L-M8 the body check removed (L5)" 'if (!Arrays.equals(Arrays.copyOfRange(payload, P_BODY, P_BODY + bodyLen), er.body())) {' 'if (false) {' convicted "$FT"
mutant "L-M9 unblockClears ignores recoverable (L7)" 'return latched && tcInstalledAndRecoverable;' 'return latched;' convicted "$FT"
mutant "L-M10 pdbWith re-encodes from a fresh section list (L6)" 'return PdbContainer.replace(pdb, s);' 'return PdbContainer.encode(java.util.Collections.singletonList(s));' convicted "$FT"
mutant "L-M11 advanceFloor leaves TC_RUNTIME_BASE unchanged (L3)" '        putU32(out, t + TC_RUNTIME_BASE, runtimeBase);
' '' convicted "$FT"
# NWP-20261230-15: FleetTail.extend, lowestTrueTime and the budget arithmetic (docs/fleet-signed-objects.md 3.5).
mutant "L-M12 extend sets EXT_RUNTIME_UNTIL without the max (L8 row four)" 'long extRt = Math.max(u32(payload, ts + EXT_RUNTIME_UNTIL), r + span);' 'long extRt = r + span;' convicted "$FT"
mutant "L-M13 the extend budget read on an unlimited TC (L8 row three)" '        if (budgetSecs == 0) {
            return -1;
        }
' '' convicted "$FT"
mutant "L-M14 extend overwrites EXT_UNTIL without the max (L9)" 'long extCal = Math.max(u64(payload, ts + EXT_UNTIL), t + span);' 'long extCal = t + span;' convicted "$FT"
mutant "L-M15 EXT_RUNTIME_UNTIL wraps above u32 instead of the cap (L9)" 'Math.min(extRt, U32_MAX)' 'extRt' convicted "$FT"
mutant "L-M16 extend does not write UNLOCK_COUNTER (L9)" '        putU32(out, ts + UNLOCK_COUNTER, counter);
' '' convicted "$FT"
mutant "L-M17 extend accepts a counter equal to UNLOCK_COUNTER (L9)" 'counter <= u32(payload, ts + UNLOCK_COUNTER)' 'counter < u32(payload, ts + UNLOCK_COUNTER)' convicted "$FT"
mutant "L-M18 extend does not write RUNTIME_SECS (L8)" '        putU32(out, ts + RUNTIME_SECS, r);
' '' convicted "$FT"
mutant "L-M19 lowestTrueTime adds HWM_RUNTIME instead of subtracting it (L10)" 'return er.wallHwm() + (r - hwmRt);' 'return er.wallHwm() + (r + hwmRt);' convicted "$FT"
# NWP-20261230-18: FleetRuntime and FleetTail.checkpoint.
mutant "U-M1 deltaMs unbounded (U1, U2)" '        return Math.min(d, cap);' '        return d;' convicted "$FU"
mutant "U-M2 deltaMs clamps at one tick (U1)" '? Long.MAX_VALUE : 2 * tickMs;' '? Long.MAX_VALUE : tickMs;' convicted "$FU"
mutant "U-M3 a backwards reading counted (U1)" '        if (nowMs <= prevMs) {
            return 0;
        }
        long d = nowMs - prevMs;' '        long d = Math.abs(nowMs - prevMs);' convicted "$FU"
mutant "U-M4 checkpoint writes a lower value (U5)" 'if (r <= u32(payload, t + RUNTIME_SECS)) {' 'if (r == u32(payload, t + RUNTIME_SECS)) {' convicted "$FT"
mutant "U-M5 checkpointDue with > (U4)" 'r() - lastCheckpoint >= CHECKPOINT_SECS' 'r() - lastCheckpoint > CHECKPOINT_SECS' convicted "$FU"
mutant "U-M6 r() wraps instead of saturating (U3)" 'return r > U32_MAX ? U32_MAX : r;' 'return r & U32_MAX;' convicted "$FU"
mutant "U-M7 checkpoint does not bump WRITES (U5)" '        putU32(out, t + RUNTIME_SECS, r);
        bumpWrites(out, t);' '        putU32(out, t + RUNTIME_SECS, r);' convicted "$FT"
mutant "U-M8 CHECKPOINT_SECS 3600 (U4)" 'CHECKPOINT_SECS = 21600;' 'CHECKPOINT_SECS = 3600;' convicted "$FU"
mutant "U-C0 a FleetRuntime comment edit (control)" '// the readings are farther apart than a long holds' '// the readings are farther apart than a long holds (control edit)' survives "$FU"

# FleetRoots (NWP-20261229-15): the baked root and log-key slots and their invariant.
FR_EMPTY='    private static final String ROOT_A_HEX = "0000000000000000000000000000000000000000000000000000000000000000";
    private static final String ROOT_B_HEX = "0000000000000000000000000000000000000000000000000000000000000000";
    private static final String LOG_KEY_HEX = "0000000000000000000000000000000000000000000000000000000000000000";'
mutant "R-M1 the same root baked twice, a distinct log key (R1 via SAME_ROOT)" "$FR_EMPTY" '    private static final String ROOT_A_HEX = "1111111111111111111111111111111111111111111111111111111111111111";
    private static final String ROOT_B_HEX = "1111111111111111111111111111111111111111111111111111111111111111";
    private static final String LOG_KEY_HEX = "3333333333333333333333333333333333333333333333333333333333333333";' convicted "$FR"
mutant "R-M2 only root A baked (R1 via ONE_ROOT)" "$FR_EMPTY" '    private static final String ROOT_A_HEX = "1111111111111111111111111111111111111111111111111111111111111111";
    private static final String ROOT_B_HEX = "0000000000000000000000000000000000000000000000000000000000000000";
    private static final String LOG_KEY_HEX = "0000000000000000000000000000000000000000000000000000000000000000";' convicted "$FR"
mutant "R-M3 RFC 8032 TEST 1 and TEST 2 as the roots, a distinct log key (R1 via TEST_KEY)" "$FR_EMPTY" '    private static final String ROOT_A_HEX = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a";
    private static final String ROOT_B_HEX = "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c";
    private static final String LOG_KEY_HEX = "3333333333333333333333333333333333333333333333333333333333333333";' convicted "$FR"
mutant "R-M4 two distinct roots, no log key (R1 via NO_LOG)" "$FR_EMPTY" '    private static final String ROOT_A_HEX = "1111111111111111111111111111111111111111111111111111111111111111";
    private static final String ROOT_B_HEX = "2222222222222222222222222222222222222222222222222222222222222222";
    private static final String LOG_KEY_HEX = "0000000000000000000000000000000000000000000000000000000000000000";' convicted "$FR"
mutant "R-M5 the ONE_ROOT check removed (R2)" '        if (za != zb) {
            return "ONE_ROOT";
        }
' '' convicted "$FR"
mutant "R-M6 roots() returns shared arrays, not copies (R4)" '    static byte[][] roots() {
        return pair(ROOT_A_HEX, ROOT_B_HEX);
    }' '    private static final byte[][] SHARED = pair(ROOT_A_HEX, ROOT_B_HEX);

    static byte[][] roots() {
        return SHARED;
    }' convicted "$FR"
mutant "R-M7 pair() order swapped (R5)" '{slot(aHex), slot(bHex)}' '{slot(bHex), slot(aHex)}' convicted "$FR"
mutant "R-M8 the LOG_IS_ROOT check removed (R2)" '        if (!zl && (Arrays.equals(log, a) || Arrays.equals(log, b))) {
            return "LOG_IS_ROOT";
        }
' '' convicted "$FR"

# NWP-20261230-13: FleetStore and its PdbBlock adapter.
mutant "FS-M1 a read SecurityException read as NONE (S2)" '            return unavailable(Why.DENIED);' \
  '            return new Snapshot(Anchor.NONE, Why.NONE, new byte[0], null, null, null);' convicted "$FS"
mutant "FS-M2 synchronized removed from writeSection (S9)" 'static synchronized WriteStatus writeSection(' \
  'static WriteStatus writeSection(' convicted "$FS"
mutant "FS-M3 the read-back compare removed (S6)" 'return Arrays.equals(back, next) ? WriteStatus.OK : WriteStatus.MISMATCH;' \
  'return WriteStatus.OK;' convicted "$FS"
mutant "FS-M4 a failed pre-read writes a fresh container (S7)" '        if (raw == null) {
            return WriteStatus.UNREADABLE;' '        if (raw == null) {
            raw = new byte[0];' convicted "$FS"
mutant "FS-M5 a write SecurityException folded into WRITE_ERROR (S6)" '            return WriteStatus.FRP_ACTIVE;' \
  '            return WriteStatus.WRITE_ERROR;' convicted "$FS"
mutant "FS-M6 any non-negative write() return accepted (S6)" 'if (n != PdbContainer.SIZE) {' 'if (n < 0) {' \
  convicted "$FS"
mutant "FS-M7 RELEASED mapped to NONE (S3)" '            a = Anchor.RELEASED;' '            a = Anchor.NONE;' convicted "$FS"
mutant "FS-M8 raw() returns the internal array (S10)" 'return raw == null ? null : raw.clone();' 'return raw;' \
  convicted "$FS"
mutant "FS-M9 the write built by PdbContainer.encode of the one section (S4)" 'next = PdbContainer.replace(raw.clone(), s);' \
  'next = PdbContainer.encode(java.util.Collections.singletonList(s));' convicted "$FS"
mutant "FS-M10 PdbBlock gains a wipe() call (P3)" '        return pdb.read();' '        pdb.wipe();
        return pdb.read();' convicted "$PB"
mutant "FS-C0 a FleetStore comment edit (control)" '/** Why a read is UNAVAILABLE. NONE on every other anchor. */' \
  '/** Why a read is UNAVAILABLE (control edit). NONE on every other anchor. */' survives "$FS"

if [ "$fails" -ne 0 ]; then echo "test-fleet-enrolment-java: FAIL -- $fails mutant(s) not convicted"; exit 1; fi
echo "test-fleet-enrolment-java: all mutants convicted, the control survives"
