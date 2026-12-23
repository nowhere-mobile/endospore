#!/usr/bin/env bash
# test-heat-trace-java.sh [--mutate] -- NWP-20261227-21: the evidence for the backlog row "The Auto sweep and the
# after-gate restore run at full priority and make the phone hot and slow". The gate's notification watcher reads the
# thermal status once per tick and, through the chooser's pure HeatTrace, sends one HEAT-TRACE line per closed Auto
# sweep or after-gate #media restore window to login.log. Silent when it regresses: a report then simply has no heat
# lines, or wrong ones.
# Compiles HeatTrace with core/chooser/tests/heat-trace ALONE and EXECUTES the cases (H1-H6), then checks the REAL
# ChooserActivity watcher (startSyncStatusWatcher) over its code with comments dropped (S1-S5):
#   H1  a sweep window read 1, 3, 2 gives "sweep 1 3 2 <secs> 2"; a closing reading can be the peak; 2 is hot, 1 not.
#   H2  overlapping sweep and lander windows close independently, sweep first on one tick.
#   H3  a failed read (-1, or a value outside 0..6) inside a window neither lowers nor raises the peak.
#   H4  a window whose every reading failed reports -1 -1 -1.
#   H5  endAll closes an open window once; a closed window sends nothing.
#   H6  flags that stay false send nothing.
#   S1  the watcher calls heat.tick once, with the sweep and lander flags, the thermal reading and its time.
#   S2  the watcher reads getCurrentThermalStatus once, and a failed read is HeatTrace.FAILED.
#   S3  a changed or ended session (uid != heatUid) closes the old trace with endAll, before the no-session branch.
#   S4  "HEAT-TRACE\n" is sent at exactly one place in the chooser, the watcher's literal-first send, in try/catch.
#   S5  sweepLive comes from the one GET-SWEEP read of the tick, which the rescan hold reuses; landerLive is
#       MediaStatus.restoring(restLine) != null.
# NWP-20270104-02 adds the sweep's thermal pacing: ThermalPace is compiled with tests/heat-trace ALONE and its cases
# EXECUTED (T1-T6), then UnarchiveService's call and heatPace, and SweepStall's bound, are checked the same way (S6-S10):
#   T1  status 0 and 1 go now (0).
#   T2  status 2..6 wait POLL_MS (15 s) at waited 0.
#   T3  the last poll is cut to MAX_WAIT_MS - waited; waited >= MAX_WAIT_MS (3 min) goes now.
#   T4  a failed read (-1, or 7) goes now: it never holds the sweep.
#   T5  MAX_WAIT_MS is below 5 minutes (SweepStall.STALL_MS).
#   T6  a fake status sequence 3, 3, 2, 1 waits 45 s and stops at the 1.
#   S6  the per-app loop's first statement is `if (i > 0 && busyTries == 0) heatPace(i + 1, work.size());`.
#   S7  heatPace calls getCurrentThermalStatus at exactly one call site, inside try/catch, with -1 on a throw.
#   S8  heatPace's loop stops on SignOutGate.begun(), SweepHold.held() and SweepStall.abandoned(), calls
#       stepProgress() and re-asserts the interrupt in its catch.
#   S9  heatPace's log line concatenates no pkg variable: numbers only.
#   S10 SweepStall.STALL_MS is 5L * 60 * 1000, the premise of the 3-minute bound.
#
# It needs a JDK, and it FAILS when there is none. javac/java come from PATH, then the build VM's prebuilt JDK 21.
# --mutate re-runs it against broken copies of HeatTrace, ThermalPace, ChooserActivity and UnarchiveService, each of which must FAIL a named check. A
# mutant that does not apply (INERT) or does not compile (BROKEN) counts as a failure, never a pass.
#
#   bash test-heat-trace-java.sh            # the cases and the source checks
#   bash test-heat-trace-java.sh --mutate   # ... plus the mutants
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
  echo "test-heat-trace-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
command -v perl >/dev/null 2>&1 || { echo "test-heat-trace-java: FAIL -- no perl; this suite did NOT run" >&2; exit 2; }
# ONE temp root: every class dir and mutant tree lives under it, and the trap removes it however this ends.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
"$JAVAC" -version 2>&1 | sed 's/^/using /' # proves which compiler ran
CH=core/chooser/src/com/nowhere/chooser
CASES=$ROOT/core/chooser/tests/heat-trace/HeatTraceCases.java
TCASES=$ROOT/core/chooser/tests/heat-trace/ThermalPaceCases.java

# cases <root>: compile <root>'s HeatTrace with its cases, and <root>'s ThermalPace with its cases, each into a fresh
# dir, and run both. 3 when either does not compile.
cases() {
  local d t rc=0
  d=$(mktemp -d -p "$W")
  t=$(mktemp -d -p "$W")
  "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d" "$1/$CH/HeatTrace.java" "$CASES" || return 3
  "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$t" "$1/$CH/ThermalPace.java" "$TCASES" || return 3
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$d" com.nowhere.chooser.HeatTraceCases || rc=1
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$t" com.nowhere.chooser.ThermalPaceCases || rc=1
  return "$rc"
}

# code <file> <signature line>: the method from its signature to its closing `    }`, with whole-line comments dropped
# and trailing `//` comments stripped (a `//` inside a string is kept). With no signature: the whole file, the same way.
code() {
  perl -e '
    my ($f, $sig) = @ARGV; open(my $h, "<", $f) or die "$f: $!";
    my $in = defined($sig) ? 0 : 1;
    while (my $l = <$h>) {
      if (!$in) { next unless index($l, $sig) == 0; $in = 1; }
      last if defined($sig) && $l =~ /^    \}$/;
      next if $l =~ m{^\s*(//|\*|/\*)};
      $l =~ s{^((?:[^"/\n]|"(?:[^"\\\n]|\\.)*"|/(?![/*]))*)//.*$}{$1};
      print $l;
    }' "$@"
}

# pin <id> <what> <perl body over $c (whitespace runs folded to one space), exit 0 on pass> <<<"$code"
pin() {
  if perl -0e 'my $c = do { local $/; <STDIN> }; $c =~ s/\s+/ /g; '"$3"; then echo "ok $1 $2"; else echo "FAIL $1 $2"; return 1; fi
}

# sources <root>: S1-S5 over <root>'s ChooserActivity.java and every chooser source.
sources() {
  local r=$1 w all bad=0 f
  w=$(code "$r/$CH/ChooserActivity.java" "    private void startSyncStatusWatcher() {")
  [ -n "$w" ] || { echo "FAIL S1 startSyncStatusWatcher not found"; return 1; }
  all=""
  for f in "$r/$CH"/*.java; do all+=$(code "$f"); all+=$'\n'; done
  pin S1 "the watcher calls heat.tick once per tick with both flags and the reading" '
    my $n = () = $c =~ /\.tick\(sweepLive/g; exit 1 unless $n == 1;
    my $t = () = $c =~ /\bheat\.tick\(/g; exit 1 unless $t == 1;
    exit((index($c, "heatSend.accept(heat.tick(sweepLive, landerLive, thermal, heatNow));") >= 0) ? 0 : 1);' <<<"$w" || bad=1
  pin S2 "the watcher reads getCurrentThermalStatus once, a failed read is HeatTrace.FAILED" '
    my $n = () = $c =~ /getCurrentThermalStatus\(/g; exit 1 unless $n == 1;
    exit((index($c, "int thermal; try { thermal = heatPm.getCurrentThermalStatus(); } catch (Throwable th) { thermal = HeatTrace.FAILED; }") >= 0) ? 0 : 1);' <<<"$w" || bad=1
  pin S3 "a changed or ended session closes the old trace with endAll, before the no-session branch" '
    my $n = () = $c =~ /\.endAll\(/g; exit 1 unless $n == 1;
    my $i = index($c, "if (uid != heatUid) { heatSend.accept(heat.endAll(thermal, heatNow)); heat = new HeatTrace(); heatUid = uid; }");
    my $g = index($c, "if (uid < 0) {");
    exit(($i >= 0 && $g > $i) ? 0 : 1);' <<<"$w" || bad=1
  pin S4 "the watcher is the one place that sends HEAT-TRACE, literal first, in try/catch" '
    my $n = () = $c =~ /"HEAT-TRACE\\n"/g; exit 1 unless $n == 1;' <<<"$all" || bad=1
  pin S4 "the watcher sends each closed window literal first, and drops a failed send" '
    exit((index($c, "for (String line : lines) { try { DaemonSocket.roundTrip(\"HEAT-TRACE\\n\" + line + \"\\n\", 2000); } catch (Throwable th) {") >= 0) ? 0 : 1);' <<<"$w" || bad=1
  pin S5 "sweepLive and the rescan hold share one GET-SWEEP read; landerLive is the restore running" '
    my $n = () = $c =~ /"GET-SWEEP\\n"/g; exit 1 unless $n == 1;
    my $sw = index($c, "String sw = pollDaemon(\"GET-SWEEP\\n\"); boolean sweepLive = sw != null && sw.startsWith(\"LIVE \"); boolean landerLive = MediaStatus.restoring(restLine) != null;");
    my $hold = index($c, "MediaStatus.holdRescanForSweep(sw, ");
    exit(($sw >= 0 && $hold > $sw) ? 0 : 1);' <<<"$w" || bad=1
  return "$bad"
}

# pace <root>: S6-S10 over <root>'s UnarchiveService.java (sweepAuto's per-app loop and heatPace) and SweepStall.java.
pace() {
  local r=$1 sa hp ss bad=0
  sa=$(code "$r/$CH/UnarchiveService.java" "    private void sweepAuto(boolean byHand) {")
  hp=$(code "$r/$CH/UnarchiveService.java" "    private void heatPace(int i, int n) {")
  ss=$(code "$r/$CH/SweepStall.java")
  [ -n "$sa" ] || { echo "FAIL S6 sweepAuto not found"; bad=1; }
  [ -n "$hp" ] || { echo "FAIL S7 heatPace not found"; echo "FAIL S8 heatPace not found"; echo "FAIL S9 heatPace not found"; bad=1; }
  pin S6 "the per-app loop's first statement paces between two apps, never inside a busy retry" '
    my $n = () = $c =~ /\bheatPace\(/g; exit 1 unless $n == 1;
    exit((index($c, "for (int i = 0; i < work.size(); i++) { if (i > 0 && busyTries == 0) heatPace(i + 1, work.size()); if (SignOutGate.begun()) {") >= 0) ? 0 : 1);' <<<"$sa" || bad=1
  pin S7 "heatPace reads getCurrentThermalStatus at one call site, in try/catch, -1 on a throw" '
    my $n = () = $c =~ /getCurrentThermalStatus\(/g; exit 1 unless $n == 1;
    exit(($c =~ /try \{ android\.os\.PowerManager pm = getSystemService\(android\.os\.PowerManager\.class\); status = pm == null \? -1 : pm\.getCurrentThermalStatus\(\); \} catch \(Throwable t\) \{ status = -1; \}/) ? 0 : 1);' <<<"$hp" || bad=1
  pin S8 "heatPace stops on a sign-out, a Pause or Stop and the abandon, marks progress, re-asserts the interrupt" '
    my $l = index($c, "long d = ThermalPace.next(status, waited); if (d == 0 || SignOutGate.begun() || SweepHold.held() || SweepStall.abandoned()) break; stepProgress(); try { Thread.sleep(d); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; } waited += d; }");
    exit(($l >= 0) ? 0 : 1);' <<<"$hp" || bad=1
  pin S9 "heatPace logs numbers only, never a package" '
    my $n = () = $c =~ /android\.util\.Log\./g; exit 1 unless $n == 1;
    exit 1 if $c =~ /\bpkg\b/;
    exit((index($c, "if (waited > 0) android.util.Log.i(\"NowhereChooser\", \"#130 sweep: thermal pacing waited \" + (waited / 1000) + \"s before app \" + i + \"/\" + n + \" (status \" + first + \"..\" + last + \")\");") >= 0) ? 0 : 1);' <<<"$hp" || bad=1
  pin S10 "SweepStall.STALL_MS is 5 minutes, the premise of ThermalPace.MAX_WAIT_MS" '
    exit((index($c, "static final long STALL_MS = 5L * 60 * 1000;") >= 0) ? 0 : 1);' <<<"$ss" || bad=1
  return "$bad"
}

# check <root>: 0 pass, 1 a failed check, 3 the cases did not compile.
check() {
  local rc=0 crc
  cases "$1"; crc=$?
  [ "$crc" -eq 3 ] && return 3
  [ "$crc" -eq 0 ] || rc=1
  sources "$1" || rc=1
  pace "$1" || rc=1
  return "$rc"
}

check "$ROOT" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED; a mutant that does not apply or compile proves nothing)"
mut() { # mut <label> <path under the root> <perl-expr> <check the mutant must fail>
  local d f out rc n
  d=$(mktemp -d -p "$W")
  mkdir -p "$d/$CH"
  for n in "$ROOT/$CH"/*.java; do cp "$n" "$d/$CH/"; done
  f="$d/$2"
  if ! perl -0pi -e "$3" "$f"; then echo "  ERROR     $1 -- perl failed"; rm -rf "$d"; return 1; fi
  if cmp -s "$ROOT/$2" "$f"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  out=$(check "$d" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$rc" -eq 0 ]; then echo "  SURVIVED  $1"; return 1; fi
  if [ "$rc" -eq 3 ]; then echo "  BROKEN    $1 -- it did not compile"; return 1; fi
  if ! grep -qF -- "FAIL $4" <<<"$out"; then echo "  BROKEN    $1 -- it failed, but not '$4' (rc=$rc)"; return 1; fi
  echo "  convicted $1 (fails '$4')"
}
H=$CH/HeatTrace.java
C=$CH/ChooserActivity.java
fails=0
mut "J1 hot counts status >= 3" "$H" 's/public static final int HOT = 2;/public static final int HOT = 3;/' H1 || fails=$((fails+1))
mut "J2 the peak ignores the closing reading" "$H" 's/\n\s*if \(s > peak\) peak = s; \/\/ the closing reading counts toward the peak\n/\n/' H1 \
  || fails=$((fails+1))
mut "J3 endAll not called on the uid change" "$C" 's/\n\s*heatSend\.accept\(heat\.endAll\(thermal, heatNow\)\);\n/\n/' S3 || fails=$((fails+1))
mut "J4 the failed-read guard removed (a failed read becomes 0)" "$H" 's/\? FAILED : status;/? 0 : status;/' H4 || fails=$((fails+1))
T=$CH/ThermalPace.java
U=$CH/UnarchiveService.java
mut "J5 pacing starts at status 3" "$T" 's/public static final int MODERATE = 2;/public static final int MODERATE = 3;/' T2 \
  || fails=$((fails+1))
mut "J6 the bound removed" "$T" 's/if \(waitedMs >= MAX_WAIT_MS\) return 0L;\n\s*return Math\.min\(POLL_MS, MAX_WAIT_MS - waitedMs\);/return POLL_MS;/' T3 \
  || fails=$((fails+1))
mut "J7 a failed read holds the sweep" "$T" 's/if \(status < MODERATE \|\| status > MAX_STATUS\) return 0L;/if (status >= 0 \&\& status < MODERATE) return 0L;/' T4 \
  || fails=$((fails+1))
mut "J8 the busyTries guard dropped from the call" "$U" 's/if \(i > 0 && busyTries == 0\) heatPace\(/if (i > 0) heatPace(/' S6 \
  || fails=$((fails+1))
mut "J9 the sign-out stop removed from heatPace" "$U" 's/if \(d == 0 \|\| SignOutGate\.begun\(\) \|\| SweepHold/if (d == 0 || SweepHold/' S8 \
  || fails=$((fails+1))
mut "J10 heatPace's catch swallows the interrupt" "$U" 's/catch \(InterruptedException ie\) \{ Thread\.currentThread\(\)\.interrupt\(\); break; \}\n(\s*)waited \+= d;/catch (InterruptedException ie) { break; }\n$1waited += d;/' S8 \
  || fails=$((fails+1))
mut "J11 stepProgress removed from heatPace" "$U" 's/SweepStall\.abandoned\(\)\) break;\n\s*stepProgress\(\);\n/SweepStall.abandoned()) break;\n/' S8 \
  || fails=$((fails+1))
mut "J12 SweepStall's stall bound changed (S10 is not inert)" "$CH/SweepStall.java" 's/static final long STALL_MS = 5L \* 60 \* 1000;/static final long STALL_MS = 2L * 60 * 1000;/' S10 \
  || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
