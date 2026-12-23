#!/usr/bin/env bash
# test-resume-offer-gone-java.sh [--mutate] -- NWP-20261211-17: the gate withdraws its resume offer when it removes
# the user the offer names. Runs core/chooser/tests/resume-offer-gone: the pure ResumeOfferGone rule (C1-C5) and the
# pins on its call sites in ChooserActivity (P0-P5): doRemove's wiped branch, consumeNoneRemoval's NONE_REMOVED arm,
# enterResumeMode's first statement, resume()'s first guard and its two log lines, and the btn listener's resumeMode
# branch. Backlog row: "After the gate's re-check wipes a cold-locked session, the gate keeps offering \"Welcome
# back\" for it: the resume screen stays up for a session that no longer exists".
# NWP-20270101-14 adds ResumeOfferGone.reveal (R1-R7: only an exact NONE leaves resume mode, no answer keeps the
# screen) and pins applyColdLockReveal's EXIT-only exit, the KEEP branch's re-ask, onPause's cancel, the re-ask's
# lack of an orphan sweep and the reused waiting line (P-a-P-e). Backlog row: "With the login daemon unreachable,
# the gate drops a cold-locked session's resume screen and shows plain sign-in, with nothing on screen".
#
# It needs a JDK, and it FAILS when there is none: a Java suite that skips without one would read green on a runner
# that never ran it. javac/java come from PATH, then the build VM's prebuilt JDK 21.
#
# --mutate re-runs the suite against broken copies of ResumeOfferGone.java and ChooserActivity.java. Each mutant must
# FAIL its named case; a mutant that does not apply (INERT), does not compile (BROKEN) or fails another case only
# counts as a failure, never a pass. One control mutant (a comment's wording) must SURVIVE.
#
#   bash test-resume-offer-gone-java.sh            # the cases
#   bash test-resume-offer-gone-java.sh --mutate   # ... plus the mutants
set -uo pipefail
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-resume-offer-gone-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -J-Djava.io.tmpdir="$W" -version 2>&1 | sed 's/^/using /' # proves which compiler ran
CH=core/chooser/src/com/nowhere/chooser
run() { JAVAC=$JAVAC JAVA=$JAVA RUN_TMP=$W bash "$ROOT/core/chooser/tests/resume-offer-gone/run.sh" "$1"; }
run "$ROOT" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

command -v python3 >/dev/null 2>&1 || { echo "FAIL: --mutate needs python3, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named case; a mutant that does not apply or compile proves nothing)"
# mutate <dir> <file> <python-regex> <replacement>: rewrites one match in the copy; non-zero when it did not apply.
mutate() {
  python3 - "$1/$CH/$2" "$3" "$4" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,lambda m: m.expand(rep),s,count=1,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
}
copy() { # copy -> a fresh tree in $W holding the sources the cases read (TapProbes.java: P-e)
  local d
  d=$(mktemp -d -p "$W")
  mkdir -p "$d/$CH"
  cp "$ROOT/$CH/ResumeOfferGone.java" "$ROOT/$CH/ChooserActivity.java" "$ROOT/$CH/TapProbes.java" "$d/$CH/"
  echo "$d"
}
mut() { # mut <label> <case id that must convict it> <file> <python-regex> <replacement>
  local d out rc
  d=$(copy)
  if ! mutate "$d" "$3" "$4" "$5"; then echo "  INERT     $1 -- the mutation did not apply"; rm -rf "$d"; return 1; fi
  out=$(run "$d" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$rc" -eq 0 ]; then echo "  SURVIVED  $1"; return 1; fi
  if grep -q 'error:' <<<"$out"; then echo "  BROKEN    $1 -- it did not compile"; return 1; fi
  if ! grep -q "^FAIL $2 " <<<"$out"; then echo "  BROKEN    $1 -- it failed, but not in $2 (rc=$rc)"; printf '%s\n' "$out" | grep '^FAIL' | sed 's/^/            /'; return 1; fi
  echo "  convicted $1 (by $2)"
}
control() { # control <label> <file> <python-regex> <replacement>: must apply and SURVIVE
  local d out rc
  d=$(copy)
  if ! mutate "$d" "$2" "$3" "$4"; then echo "  INERT     control $1 -- the mutation did not apply"; rm -rf "$d"; return 1; fi
  out=$(run "$d" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$rc" -ne 0 ]; then echo "  KILLED    control $1 -- a comment's wording must not fail the suite"; printf '%s\n' "$out" | grep '^FAIL' | sed 's/^/            /'; return 1; fi
  echo "  survived  control $1"
}
fails=0
mut "M1 exits ignores resumeMode" C2 ResumeOfferGone.java 'if \(!resumeMode \|\| ' 'if (' || fails=$((fails+1))
mut "M2 exits compares nothing" C3 ResumeOfferGone.java 'return Integer\.parseInt\(offeredUid\) == removedUid;' 'Integer.parseInt(offeredUid); return true;' || fails=$((fails+1))
mut "M3 the wiped branch's exit removed" P1 ChooserActivity.java '(if \(ResumeOfferGone\.exits\(g\.resumeMode, g\.resumeUid, uid\)\) \{.*?)g\.hideRestore\(\); g\.exitResumeMode\(\);' '\1' || fails=$((fails+1))
mut "M4 the exit placed after the first block's applySigningOutUi" P1 ChooserActivity.java '(\n\s*// NWP-20261211-17: the gate offered this user.*?g\.exitResumeMode\(\);\n\s*\}\n)(.*?g\.applySigningOutUi\(\);\n)' '\n\2\1' || fails=$((fails+1))
mut "M5 sGoneOfferUid never set in doRemove" P1 ChooserActivity.java '(signingOut = false; [^\n]*\n)\s*sGoneOfferUid = uid;[^\n]*\n' '\1' || fails=$((fails+1))
mut "M6 consumeNoneRemoval exits on NONE_KEPT too" P2 ChooserActivity.java 'if \(r == ColdWipeGate\.NONE_REMOVED\) \{' 'if (r != ColdWipeGate.NONE_REFUSED) {' || fails=$((fails+1))
mut "M7 enterResumeMode does not clear it" P3 ChooserActivity.java '\n\s*if \(String\.valueOf\(sGoneOfferUid\)\.equals\(uid\)\) sGoneOfferUid = -1;[^\n]*' '' || fails=$((fails+1))
mut "M8 resume()'s guard removed" P4 ChooserActivity.java '(private void resume\(final String pass, final boolean keyAlreadyAsserted\) \{\n[^\n]*\n)\s*if \(ResumeOfferGone\.exits[^\n]*\n' '\1' || fails=$((fails+1))
mut "M9 resume()'s guard after sendDaemon" P4 ChooserActivity.java '(private void resume\(final String pass, final boolean keyAlreadyAsserted\) \{\n[^\n]*\n)(\s*if \(ResumeOfferGone\.exits[^\n]*\n)(.*?sendDaemon[^\n]*\n)' '\1\3\2' || fails=$((fails+1))
mut "M10 the btn listener's guard removed" P4b ChooserActivity.java '(btn\.setOnClickListener\(v -> \{\n\s*if \(resumeMode\) \{\n[^\n]*\n)\s*if \(ResumeOfferGone\.exits[^\n]*\n' '\1' || fails=$((fails+1))
mut "M11 the busy return's log removed" P4 ChooserActivity.java 'if \(resumeBusy\) \{\n\s*android\.util\.Log\.i\([^\n]*\n' 'if (resumeBusy) {\n' || fails=$((fails+1))
# M12/M12b: each mutated statement stays valid Java in its own scope. consumeNoneRemoval is an instance method, so
# the field resumeName is in scope there; doRemove's first sLiveGate block holds the local ChooserActivity g.
mut "M12 consumeNoneRemoval's withdrawn line prints the profile name" P5 ChooserActivity.java '(if \(ResumeOfferGone\.exits\(resumeMode, resumeUid, uid\)\) \{\n\s*android\.util\.Log\.i\("NowhereChooser", "resume offer for user " \+ uid)\n' '\1 + " " + resumeName\n' || fails=$((fails+1))
mut "M12b doRemove's withdrawn line prints the profile name" P5 ChooserActivity.java '(if \(ResumeOfferGone\.exits\(g\.resumeMode, g\.resumeUid, uid\)\) \{\n\s*android\.util\.Log\.i\("NowhereChooser", "resume offer for user " \+ uid)\n' '\1 + " " + g.resumeName\n' || fails=$((fails+1))
# NWP-20270101-14: the reveal rule and the re-ask. G1/G6 break ResumeOfferGone.reveal; G2-G5 break its call sites.
mut "G1 reveal returns EXIT for an empty reply" R3 ResumeOfferGone.java 'if \(t\.equals\("NONE"\)\) return REVEAL_EXIT;' 'if (t.equals("NONE") || t.isEmpty()) return REVEAL_EXIT;' || fails=$((fails+1))
mut "G2 the KEEP branch of applyColdLockReveal exits resume mode again" P-a ChooserActivity.java '(\} else \{\n\s*)if \(resumeMode\) \{ result\.setTextColor\(MUTED\); result\.setText\(TapProbes\.NO_ANSWER\); \}' '\1exitResumeMode();' || fails=$((fails+1))
mut "G3 the KEEP branch does not post the re-ask" P-b ChooserActivity.java '\n\s*scheduleRevealReask\(\);' '' || fails=$((fails+1))
mut "G4 onPause does not drop the re-ask" P-c ChooserActivity.java '\n\s*cancelRevealReask\(\); // NWP-20270101-14: the re-ask runs only while the gate is in front' '' || fails=$((fails+1))
mut "G5 the re-ask runs the #73 orphan sweep" P-d ChooserActivity.java '(private void reaskColdLockReveal\(\) \{.*?applyColdLockReveal\(cl\);\n\s*\}\);)' '\1 reapOrphanSecondaryUsers(-1);' || fails=$((fails+1))
mut "G6 reveal matches NONE as a prefix" R7 ResumeOfferGone.java 'if \(t\.equals\("NONE"\)\) return REVEAL_EXIT;' 'if (t.startsWith("NONE")) return REVEAL_EXIT;' || fails=$((fails+1))
control "C0b a comment naming exitResumeMode and the sweep in the KEEP branch" ChooserActivity.java '(\n(\s*)scheduleRevealReask\(\);)' '\n\2// exitResumeMode(); reapOrphanSecondaryUsers(-1);\1' || fails=$((fails+1))
control "C0 a comment's wording" ChooserActivity.java '// NWP-20261211-17: the gate removed the user this offer names -> the normal gate, no RESUME verb\.' '// NWP-20261211-17: the offered user was removed, so show the normal gate and send no RESUME verb.' || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
