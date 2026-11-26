#!/usr/bin/env bash
# run.sh <core/chooser dir> -- NWP-20261211-19: compile GateLossLog without its Android adapter (put and putQuiet are
# cut out; every other member is java.lang/java.util/java.text only) and run GateLossLogCases against it and against
# the source of the callers that cannot run without Android.
# JAVAC and JAVA name the tools (default: javac, java on PATH); core/vendor-common/bin/test-gate-loss-log-java.sh
# resolves them and is what CI runs. Temps go under $W when the driver exports it, else under a root of this run's own.
# The cases run in a non-UTC time zone, so a formatter that forgets UTC fails C1.
# Exit status: 0 every case passed; 1 a case or pin failed; 2 cannot run (a tool or a file missing); 3 the lifted
# class does not compile. --mutate counts only a 1.
set -uo pipefail
CH="${1:?usage: run.sh <core/chooser dir>}"
JAVAC="${JAVAC:-javac}"; JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
J="$CH/src/com/nowhere/chooser"
SRC="$J/GateLossLog.java"
for f in "$J/SmsDeliverReceiver.java" "$J/WapPushDeliverReceiver.java" "$J/ChooserActivity.java" "$here/GateLossLogCases.java"; do
  [ -f "$f" ] || { echo "run.sh: no such file: $f" >&2; exit 2; }
done
command -v "$JAVAC" >/dev/null 2>&1 && command -v "$JAVA" >/dev/null 2>&1 \
  || { echo "run.sh: FAIL -- no javac/java ($JAVAC, $JAVA); this suite does not skip" >&2; exit 2; }
if [ -n "${W:-}" ] && [ -d "$W" ]; then
  D=$(mktemp -d -p "$W") || exit 2
else
  W=$(mktemp -d) || exit 2
  trap 'rm -rf "$W"' EXIT
  D=$(mktemp -d -p "$W") || exit 2
fi
if [ ! -f "$SRC" ]; then
  # Before NWP-20261211-19 there is no GateLossLog: say so as a failed case, not as a tool error.
  echo "  FAIL  C1 GateLossLog.java exists (no reason, kind or post time is kept for a loss notice)"
  echo "  FAIL  P1 settle names a reason class for each loss notice"
  exit 1
fi
# The class without its package line and without put / putQuiet (the only members that need Android or org.json).
awk '
  /^package / { next }
  !cut && /^[ \t]*(private )?static void (put|putQuiet)[(]/ { cut=1; depth=0 }
  cut { n=gsub(/[{]/,"{"); c=gsub(/[}]/,"}"); depth+=n-c; if (depth==0 && n+c>0) cut=0; next }
  { print }
' "$SRC" > "$D/GateLossLog.java"
n=$(grep -c 'android\.\|org\.json' "$D/GateLossLog.java" || true)
[ "$n" = 0 ] || { echo "run.sh: the lifted GateLossLog still names android or org.json ($n line(s))" >&2; exit 3; }
cp "$here/GateLossLogCases.java" "$D/"
"$JAVAC" -encoding UTF-8 -d "$D" "$D/GateLossLog.java" "$D/GateLossLogCases.java" || { echo "run.sh: the lifted class does not compile" >&2; exit 3; }
"$JAVA" -Djava.io.tmpdir="$W" -Duser.timezone=Pacific/Auckland -cp "$D" GateLossLogCases "$J"
