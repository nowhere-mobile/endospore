#!/usr/bin/env bash
# test-sweep-kick-check-java.sh [--mutate] -- NWP-20261216-05: the gate checks that the Auto sweep it kicked ran.
# Backlog row "The gate never checks that the Auto sweep it kicked actually ran, so a sweep service that Android leaves
# half-restarted swallows every start until a lock": kickAutoMaterialise started UnarchiveService once and logged it;
# on husky 0.5.59 (2026-11-19) that start was swallowed and no app installed until a lock.
# Compiles the chooser's pure SweepKickCheck (java.lang only) with core/chooser/tests/sweep-kick-check ALONE and
# EXECUTES the cases (J1-J12), then checks the REAL ChooserActivity and UnarchiveService over their code with comments
# dropped (P1-P3):
#   J1  NONE/NONE at the bound: REKICK on attempt 1, GIVE_UP on attempt 2.   J2  a PASS with no lease (empty pass): OK.
#   J3  LIVE is OK, on either attempt, never re-kicked.                      J4  a PASS older than the kick: not OK.
#   J5  before BOUND_MS (60 s): WAIT, whatever the replies.                  J6  a null or malformed reply: OK.
#   J7  the tolerance: age <= sinceKick/1000 + 2, exactly.
#   J8  run(): a start that never runs, re-kick swallowed too: exactly two starts, then rekick + gave-up lines; each
#       read a bound after its start.
#   J9  run(): the re-kick runs: rekick + ok.      J10 run(): an empty pass, a live sweep, a failed read: one start, ok.
#   J11 run(): another user in front, or an interrupt: no verdict, no line, no read, no re-kick.
#   J12 the three verdict lines byte for byte (no package, no uid).
#   P1  sweepAuto's first statement sends SWEEP-PASS through DaemonSocket.roundTrip with a short timeout, failure ignored.
#   P2  kickAutoMaterialise runs SweepKickCheck.run(new SweepKickIo(appCtx, uid, sw)) once, on its own new Thread, right
#       after the kick's log line, inside the kick's try.
#   P3  SweepKickIo: elapsedRealtime, Thread.sleep, getCurrentUser() == uid, GET-SWEEP-PASS and GET-SWEEP through
#       DaemonSocket.roundTrip with a short timeout, a re-kick that re-sends the same sw to the same user, Log.i of the line.
#
# It needs a JDK, and it FAILS when there is none. javac/java come from PATH, then the build VM's prebuilt JDK 21.
# --mutate re-runs it against broken copies, each of which must FAIL a named check. A mutant that does not apply
# (INERT) or does not compile (BROKEN) counts as a failure, never a pass.
#
#   bash test-sweep-kick-check-java.sh            # the cases and the source checks
#   bash test-sweep-kick-check-java.sh --mutate   # ... plus the mutants
set -uo pipefail
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-sweep-kick-check-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
command -v perl >/dev/null 2>&1 || { echo "test-sweep-kick-check-java: FAIL -- no perl; this suite did NOT run" >&2; exit 2; }
# ONE temp root: every class dir and mutant tree lives under it, and the trap removes it however this ends.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
"$JAVAC" -version 2>&1 | sed 's/^/using /' # proves which compiler ran
CH=core/chooser/src/com/nowhere/chooser
CASES=$ROOT/core/chooser/tests/sweep-kick-check/SweepKickCheckCases.java

# cases <root>: compile <root>'s SweepKickCheck with the cases into a fresh dir and run them.
cases() {
  local d
  d=$(mktemp -d -p "$W")
  "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d" "$1/$CH/SweepKickCheck.java" "$CASES" || return 3
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$d" com.nowhere.chooser.SweepKickCheckCases
}

# code <file> <signature line> [<indent of its closing brace>]: the block from its signature to its closing brace, with
# whole-line comments dropped and trailing `//` comments stripped (a `//` inside a string literal is kept).
code() {
  perl -e '
    my ($f, $sig, $ind) = @ARGV; $ind = "    " unless defined $ind; open(my $h, "<", $f) or die "$f: $!";
    my $in = 0;
    while (my $l = <$h>) {
      if (!$in) { next unless index($l, $sig) == 0; $in = 1; }
      next if $l =~ m{^\s*(//|\*|/\*)};
      $l =~ s{^((?:[^"/\n]|"(?:[^"\\\n]|\\.)*"|/(?![/*]))*)//.*$}{$1};
      print $l;
      last if $l =~ /^\Q$ind\E\}$/;
    }' "$@"
}

# pin <id> <what> <perl body over $c, exit 0 on pass> <<<"$code": one source check.
pin() {
  if perl -0e 'my $c = do { local $/; <STDIN> }; '"$3" ; then echo "ok $1 $2"; else echo "FAIL $1 $2"; return 1; fi
}

# sources <root>: P1-P3 over <root>'s UnarchiveService.java and ChooserActivity.java.
sources() {
  local r=$1 sweep kick io bad=0
  sweep=$(code "$r/$CH/UnarchiveService.java" "    private void sweepAuto(boolean byHand) {")
  kick=$(code "$r/$CH/ChooserActivity.java" "    private static void kickAutoMaterialise(final android.content.Context appCtx, final int uid) {")
  io=$(code "$r/$CH/ChooserActivity.java" "    private static final class SweepKickIo implements SweepKickCheck.Io {")
  pin P1 "sweepAuto's first statement sends SWEEP-PASS (roundTrip, short timeout, failure ignored)" '
      $c =~ /\A    private void sweepAuto\(boolean byHand\) \{\n\s*try \{ DaemonSocket\.roundTrip\("SWEEP-PASS\\n", (\d+)\); \} catch \(Throwable \w+\) \{ \}\s*\n/ or exit 1;
      exit 1 if $1 > 5000;
      my $n = () = $c =~ /SWEEP-PASS/g; exit 1 unless $n == 1;
      exit 0;' <<<"$sweep" || bad=1
  pin P2 "kickAutoMaterialise runs SweepKickCheck.run(new SweepKickIo(appCtx, uid, sw)) once, on its own thread, after the kick's log line, inside its try" '
      my $n = () = $c =~ /SweepKickCheck\.run\(/g; exit 1 unless $n == 1;
      my $th = index($c, "new Thread(() -> {");
      my $kick = index($c, "appCtx.startServiceAsUser(sw, android.os.UserHandle.of(uid));");
      my $log = index($c, q{"#130 auto-materialise sweep kicked -> user " + uid);});
      my $run = index($c, "SweepKickCheck.run(new SweepKickIo(appCtx, uid, sw));");
      my $catch = index($c, q{catch (Throwable t) { android.util.Log.w("NowhereChooser", "#130 auto sweep kick", t); }});
      my $start = index($c, "}).start();");
      exit 1 unless $th >= 0 && $th < $kick && $kick < $log && $log < $run && $run < $catch && $catch < $start;
      my $between = substr($c, $log, $run - $log);
      exit 1 if $between =~ /\b(return|if|for|while)\b/;
      exit 0;' <<<"$kick" || bad=1
  pin P3 "SweepKickIo reads the clock, the user and both daemon replies, and re-kicks the same sw to the same user" '
      for my $w (q{@Override public long now() { return android.os.SystemClock.elapsedRealtime(); }},
                 q{@Override public void sleep(long ms) throws InterruptedException { Thread.sleep(ms); }},
                 q{try { return android.app.ActivityManager.getCurrentUser() == uid; }},
                 q{catch (Throwable t) { return false; }},
                 q{@Override public void log(String line) { android.util.Log.i("NowhereChooser", line); }}) {
        exit 1 if index($c, $w) < 0;
      }
      $c =~ /public String passReply\(\) \{ return DaemonSocket\.roundTrip\("GET-SWEEP-PASS\\n", (\d+)\); \}/ or exit 1;
      exit 1 if $1 > 5000;
      $c =~ /public String sweepReply\(\) \{ return DaemonSocket\.roundTrip\("GET-SWEEP\\n", (\d+)\); \}/ or exit 1;
      exit 1 if $1 > 5000;
      $c =~ /public void rekick\(\) \{\s*try \{ appCtx\.startServiceAsUser\(sw, android\.os\.UserHandle\.of\(uid\)\); \}/ or exit 1;
      my $n = () = $c =~ /startServiceAsUser\(/g; exit 1 unless $n == 1;
      $c =~ /this\.appCtx = appCtx;\s*this\.uid = uid;\s*this\.sw = sw;/ or exit 1;
      exit 0;' <<<"$io" || bad=1
  return "$bad"
}

# check <root>: 0 pass, 1 a failed check, 3 the cases did not compile.
check() {
  local rc=0 crc
  cases "$1"; crc=$?
  [ "$crc" -eq 3 ] && return 3
  [ "$crc" -eq 0 ] || rc=1
  sources "$1" || rc=1
  return "$rc"
}

if check "$ROOT"; then echo "test-sweep-kick-check-java: cases and source checks pass"; else echo "test-sweep-kick-check-java: FAILED"; exit 1; fi
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED; a mutant that does not apply or compile proves nothing)"
mut() { # mut <label> <path under the root> <perl-expr> <check the mutant must fail>
  local d f out rc n
  d=$(mktemp -d -p "$W")
  mkdir -p "$d/$CH"
  for n in "$CH/SweepKickCheck.java" "$CH/UnarchiveService.java" "$CH/ChooserActivity.java"; do cp "$ROOT/$n" "$d/$n"; done
  f="$d/$2"
  if ! perl -0pi -e "$3" "$f"; then echo "  ERROR     $1 -- perl failed"; rm -rf "$d"; return 1; fi
  if cmp -s "$ROOT/$2" "$f"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  out=$(check "$d" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$rc" -eq 0 ]; then echo "  SURVIVED  $1"; return 1; fi
  if [ "$rc" -eq 3 ]; then echo "  BROKEN    $1 -- it did not compile"; return 1; fi
  if ! grep -qF -- "FAIL $4" <<<"$out"; then echo "  BROKEN    $1 -- it failed, but not '$4' (rc=$rc)"; return 1; fi
  echo "  CONVICTED $1 (fails '$4')"
}
K=$CH/SweepKickCheck.java
U=$CH/UnarchiveService.java
C=$CH/ChooserActivity.java
fails=0
mut "M1 no bound (decide ignores sinceKickMs)" "$K" 's/if \(sinceKickMs < BOUND_MS\) return Verdict\.WAIT;/if (false) return Verdict.WAIT;/' J5 || fails=$((fails+1))
mut "M2 a LIVE sweep re-kicked" "$K" 's/if \(live >= 0\) return Verdict\.OK;/if (false) return Verdict.OK;/' J3 || fails=$((fails+1))
mut "M3 unlimited re-kicks (attempt 2 -> REKICK)" "$K" 's/return attempt <= 1 \? Verdict\.REKICK : Verdict\.GIVE_UP;/return Verdict.REKICK;/' J1 || fails=$((fails+1))
mut "M4 a pass older than the kick counted" "$K" 's/age >= 0 && age <= sinceKickMs \/ 1000 \+ SLACK_S/age >= 0/' J4 || fails=$((fails+1))
mut "M5 the bound shortened to 15 s" "$K" 's/BOUND_MS = 60_000L;/BOUND_MS = 15_000L;/' J5 || fails=$((fails+1))
mut "M6 a null reply re-kicks (no information treated as none)" "$K" 's/if \(reply == null\) return BAD;/if (reply == null) return NONE;/' J6 || fails=$((fails+1))
mut "M7 run reads before the bound" "$K" 's/if \(waited < BOUND_MS\) \{/if (false) {/' J8 || fails=$((fails+1))
mut "M8 run ignores a user change" "$K" 's/if \(!io\.current\(\)\) return null;\n(\s*String pass)/$1/' J11 || fails=$((fails+1))
mut "M9 sweepAuto no longer sends SWEEP-PASS" "$U" 's/\n[ \t]*try \{ DaemonSocket\.roundTrip\("SWEEP-PASS\\n", 2000\); \}[^\n]*//' P1 || fails=$((fails+1))
mut "M10 the kick check never runs" "$C" 's/\n[ \t]*SweepKickCheck\.run\(new SweepKickIo\(appCtx, uid, sw\)\);//' P2 || fails=$((fails+1))
mut "M11 the re-kick sends a fresh intent with no extras" "$C" 's/try \{ appCtx\.startServiceAsUser\(sw, /try { appCtx.startServiceAsUser(new android.content.Intent(appCtx, UnarchiveService.class), /' P3 || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
