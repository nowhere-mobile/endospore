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
#
# It needs a JDK, and it FAILS when there is none. javac/java come from PATH, then the build VM's prebuilt JDK 21.
# --mutate re-runs it against broken copies of HeatTrace and ChooserActivity, each of which must FAIL a named check. A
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

# cases <root>: compile <root>'s HeatTrace with the cases into a fresh dir and run them.
cases() {
  local d
  d=$(mktemp -d -p "$W")
  "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d" "$1/$CH/HeatTrace.java" "$CASES" || return 3
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$d" com.nowhere.chooser.HeatTraceCases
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

# check <root>: 0 pass, 1 a failed check, 3 the cases did not compile.
check() {
  local rc=0 crc
  cases "$1"; crc=$?
  [ "$crc" -eq 3 ] && return 3
  [ "$crc" -eq 0 ] || rc=1
  sources "$1" || rc=1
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
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
