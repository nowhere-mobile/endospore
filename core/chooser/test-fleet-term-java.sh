#!/usr/bin/env bash
# test-fleet-term-java.sh [--mutate] -- NWP-20261229-16: the fleet term certificate (TC) (docs/fleet-signed-objects.md
# sections 2 and 3.4; docs/fleet-lock-design.md section 3.3 steps 8 and 9; docs/product-decisions.md 2026-12-07 and
# 2026-12-10; backlog section G "Reset-surviving enrolment record (ER) + owner claim on the PDB").
#
# WHY A NEW SUITE. The TC is its own signed object with its own key path (FO_PUB and UNIT from a verified ER), as the
# settings object has its own suite (test-fleet-settings-java.sh); test-fleet-enrolment-java.sh pins the ER, not the TC.
#
# WHAT RUNS. FleetTerm (pure Java) is compiled with tests/fleet-term/FleetTermCases.java, FleetEnrolment.java and
# PdbContainer.java ALONE and RUN. The cases sign the ER fixture and every TC with the JDK's Ed25519 from RFC 8032
# section 7.1's published seeds (TEST 1 root A, TEST 2 the fleet owner, TEST 3 a stranger): (T1) a full TC, its 56-byte
# header against a python3 struct oracle built here from the spec, never from the Java, and every getter; (T2) every
# status in order, a forged other-unit TC reporting BAD_SIG; (T3) MODE and TFLAGS; (T4) the NOT_AFTER bounds; (T5) the
# grace floor and the unlimited budget; (T6) the 432-byte maximum and the text rules; (T7) step 9's floor compare;
# (T8) an ER that is not ENROLLED gives NO_ER; (D1) verify never throws on 2000 random inputs.
#
# NWP-20261230-14 (backlog section G "DEFECT: a factory reset launders `BLOCKED` into `LAPSED` -- `blocked` is never
# latched in the PDB"; docs/fleet-lock-design.md section 3.3 steps 6a to 10): FleetEval (steps 7 to 10) and
# FleetTail.accept (steps 9 and 10 in one PDB write) are compiled with the above, FleetTail.java and
# tests/fleet-term/FleetEvalCases.java, and FleetEvalCases RUNS after FleetTermCases, over the same ER and TC fixtures:
# (V1) outcome()'s table; (V2) a set latch with the TC absent, ignored or a rollback is BLOCKED, an unreadable TC never;
# (V3) no latch: NO_TC or UNCHANGED, no write; (V4) a blocked TC latches, moves the floor and stores R twice in ONE
# write, WRITES + 1, every other byte kept; (V5) a higher blocked TC over a set latch; (V6) an open TC clears the latch
# and ends the extension; (V7) a released TC writes the released record alone; (V8) the reset story: V4's write re-read
# with the same TC, or with none, is BLOCKED; (V9) accept's refusals and its equal-R and WRITES bounds.
#
# What this does NOT prove: that anything reads /data/nowhere/pub/term, calls FleetEval or makes the PDB write, or that
# a factory-reset BLOCKED unit is still BLOCKED on a device. Nothing calls FleetTerm or FleetEval yet.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC OR NO PYTHON3, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-fleet-term-java.sh              # the cases and the oracle
#   bash test-fleet-term-java.sh --mutate     # ... plus mutants that must each CONVICT the suite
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
  echo "test-fleet-term-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "test-fleet-term-java: FAIL -- no python3 for the oracle; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /'

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

FT="$SRC/FleetTerm.java"
FE="$SRC/FleetEnrolment.java"
PC="$SRC/PdbContainer.java"
FTAIL="$SRC/FleetTail.java"
FEVAL="$SRC/FleetEval.java"
CASES="$HERE/tests/fleet-term/FleetTermCases.java"
ECASES="$HERE/tests/fleet-term/FleetEvalCases.java"

# The oracle: T1's header in FleetTermCases, built from docs/fleet-signed-objects.md section 3.4: MAGIC 'NWFT', VER 1,
# CFLAGS 0, MODE 2 (blocked), TFLAGS 1 (recoverable), UNIT 0x10..0x1F, SEQ u32 0x01020304, ISSUED u64 2026-01-01,
# NOT_AFTER u64 2027-01-01, GRACE_SECS u32 172800, BUDGET_SECS u32 0x00ABCDEF, ORG_LEN 10, CONTACT_LEN 12,
# MESSAGE_LEN u16 20.
ORACLE=$(python3 - <<'PY'
import struct
org, contact, message = b'Fleet Co 1', b'ops@fleet.ex', b'Return the unit now.'
assert (len(org), len(contact), len(message)) == (10, 12, 20)
unit = bytes(0x10 + i for i in range(16))
header = (b'NWFT' + struct.pack('>BBBB', 1, 0, 2, 1) + unit
          + struct.pack('>IQQII', 0x01020304, 1767225600, 1798761600, 172800, 0x00ABCDEF)
          + struct.pack('>BBH', len(org), len(contact), len(message)))
assert len(header) == 56 and len(header) + len(org) + len(contact) + len(message) == 98
print('hex T1 ' + header.hex())
PY
) || { echo "test-fleet-term-java: FAIL -- the python3 oracle did not run"; exit 2; }

cases() { # cases [<a mutated source, replacing the one of its file name> [quiet]]: 0 pass, 1 a case or the oracle
  # failed, 2 did not compile
  local mut=${1:-} quiet=${2:-} cls out eout rc=0 want have f
  local -a srcs=()
  for f in "$FT" "$FE" "$PC" "$FTAIL" "$FEVAL" "$CASES" "$ECASES"; do
    if [ -n "$mut" ] && [ "$(basename "$f")" = "$(basename "$mut")" ]; then f=$mut; fi
    if [ ! -f "$f" ]; then
      [ -z "$quiet" ] && echo "FAIL T1-V9 $f is missing"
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
    com.nowhere.chooser.FleetTermCases 2>&1) || rc=$?
  eout=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.FleetEvalCases 2>&1) || rc=$?
  rm -rf "$cls"
  [ -z "$quiet" ] && printf '%s\n' "$out" | grep -v '^hex '
  [ -z "$quiet" ] && printf '%s\n' "$eout"
  want=$(printf '%s\n' "$ORACLE" | sed -n 's/^hex T1 //p')
  have=$(printf '%s\n' "$out" | sed -n 's/^hex T1 //p')
  if [ -n "$want" ] && [ "$have" = "$want" ]; then
    [ -z "$quiet" ] && echo "ok T1 the header matches the python3 oracle byte for byte"
  else
    [ -z "$quiet" ] && echo "FAIL T1 the header differs from the python3 oracle"
    rc=1
  fi
  [ "$rc" -eq 0 ] && return 0
  return 1
}

cases; rc=$?
if [ "$rc" -ne 0 ]; then echo "test-fleet-term-java: FAIL (rc $rc)"; exit 1; fi
echo "test-fleet-term-java: cases and oracle pass"
[ "$MUTATE" -eq 1 ] || exit 0

fails=0
mutant() { # mutant <name> <exact anchor> <replacement> [want: convicted|survives] [target: a path, default "$FT"]
  local name=$1 anchor=$2 rep=$3 want=${4:-convicted} tgt=${5:-$FT} d mft rc=0
  d=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  mft="$d/$(basename "$tgt")"
  cp "$tgt" "$mft"
  if ! python3 - "$mft" "$anchor" "$rep" <<'PY'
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
  if cmp -s "$mft" "$tgt"; then
    echo "  $name: ⚠ NOT APPLIED"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  cases "$mft" quiet; rc=$?
  if [ "$want" = survives ]; then
    if [ "$rc" -eq 0 ]; then echo "  $name: survives (control)"
    else echo "  $name: ⚠ the control FAILED the suite (rc $rc)"; fails=$((fails + 1)); fi
  elif [ "$rc" -eq 1 ]; then echo "  $name: convicted"
  elif [ "$rc" -eq 0 ]; then echo "  $name: ⚠ SURVIVED"; fails=$((fails + 1))
  else echo "  $name: ⚠ DID NOT COMPILE"; fails=$((fails + 1)); fi
  rm -rf "$d"
}

SIG_LINE='        if (!signatureOk(er.foPub(), term, sig)) return fail(Status.BAD_SIG);'
UNIT_LINE='        if (!sameUnit(term, er.unit())) return fail(Status.OTHER_UNIT);'

echo "mutants:"
mutant "M1 the signature label changed (T1)" 'SIG_LABEL = "nowhere-fleet-tc-v1|"' 'SIG_LABEL = "nowhere-fleet-tc-v2|"'
mutant "M2 the signature over the header only (T1)" 's.update(term, 0, term.length);' 's.update(term, 0, HEADER);'
mutant "M3 the UNIT check removed (T2)" "$UNIT_LINE" ''
mutant "M4 advances uses >= (T7)" 'return tc.seq() > er.seqFloor();' 'return tc.seq() >= er.seqFloor();'
mutant "M5 SEQ 0 accepted (T2)" 'if (seq == 0) return fail(Status.BAD_SEQ);' ''
mutant "M6 MODE 4 accepted (T3)" 'mode > MODE_RELEASED)' 'mode > MODE_RELEASED + 1)'
mutant "M7 a TFLAGS bit 1 accepted (T3)" 'if ((tflags & ~TFLAG_RECOVERABLE) != 0)' 'if ((tflags & ~(TFLAG_RECOVERABLE | 2)) != 0)'
mutant "M8 the NOT_AFTER upper bound removed (T4)" ' || notAfter > NOT_AFTER_MAX' ''
mutant "M9 the grace not raised (T5)" 'Math.max(grace, MIN_GRACE_SECS)' 'grace'
mutant "M10 the length equation dropped (T2)" 'if (term.length != HEADER + orgLen + contactLen + messageLen) return fail(Status.BAD_LENGTH);' ''
mutant "M11 a CFLAGS bit accepted (T2)" 'if (term[O_CFLAGS] != 0) return fail(Status.BAD_FLAGS);' 'if ((term[O_CFLAGS] & 0xFE) != 0) return fail(Status.BAD_FLAGS);'
mutant "M12 BAD_SIG checked after OTHER_UNIT (T2 forged other unit)" "$SIG_LINE
$UNIT_LINE" "$UNIT_LINE
$SIG_LINE"
mutant "C0 a comment edit (control)" '// The signature first: a forged TC reports' '// The signature first (control edit): a forged TC reports' survives

# FleetEval and FleetTail.accept (NWP-20261230-14).
mutant "E-M1 outcome uses tc.ok() instead of FleetTerm.advances (V1, V8)" 'if (!FleetTerm.advances(tc, er)) return' 'if (!tc.ok()) return' convicted "$FEVAL"
mutant "E-M2 UNREADABLE treated as ABSENT (V2)" 'if (read == TcRead.UNREADABLE) return FleetTail.TcOutcome.UNREADABLE;' 'if (read == TcRead.UNREADABLE) return FleetTail.TcOutcome.ABSENT;' convicted "$FEVAL"
mutant "E-M3 accept ignores the latch action (V4)" '        out[t + FLAGS] = (byte) flags;
' '' convicted "$FTAIL"
mutant "E-M4 accept bumps WRITES twice (V4)" 'bumpWrites(out, t); // once: steps 9 and 10 are one write' 'bumpWrites(out, t); bumpWrites(out, t);' convicted "$FTAIL"
mutant "E-M5 released returns accept() not the released form (V7)" 'new Step(Next.RELEASED, o, FleetEnrolment.releasedPayload())' 'new Step(Next.RELEASED, o, FleetTail.accept(payload, er, tc.seq(), r, FleetTail.Action.NONE, false))' convicted "$FEVAL"
mutant "E-M6 accept leaves RUNTIME_SECS (V4)" '        putU32(out, t + RUNTIME_SECS, r);
        putU32(out, t + TC_RUNTIME_BASE, r);
' '        putU32(out, t + TC_RUNTIME_BASE, r);
' convicted "$FTAIL"
mutant "E-M7 accept takes an r below the stored RUNTIME_SECS (V9)" 'if (r < u32(payload, t + RUNTIME_SECS)) {' 'if (false) {' convicted "$FTAIL"
mutant "E-M8 VERIFIED_OPEN never clears the latch (V6)" 'FleetTail.step10(latched, o), true)' 'FleetTail.Action.NONE, true)' convicted "$FEVAL"
mutant "E-M9 IGNORED skips the latch check (V2)" '        if (FleetTail.latchedVerdict(latched, o) == FleetTail.Verdict.BLOCKED) {' '        if (o == FleetTail.TcOutcome.IGNORED) return new Step(Next.UNCHANGED, o, null);
        if (FleetTail.latchedVerdict(latched, o) == FleetTail.Verdict.BLOCKED) {' convicted "$FEVAL"
mutant "E-M10 the mode-open EXT_* zeroing removed (V6)" 'if (modeOpen) {' 'if (false) {' convicted "$FTAIL"
mutant "E-C0 a comment edit (control)" '/** steps7to10'"'"'s answer. */' '/** steps7to10'"'"'s answer (control edit). */' survives "$FEVAL"

if [ "$fails" -ne 0 ]; then echo "test-fleet-term-java: FAIL -- $fails mutant(s) not convicted"; exit 1; fi
echo "test-fleet-term-java: all mutants convicted, the control survives"
