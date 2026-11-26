#!/usr/bin/env bash
# run.sh <core/chooser dir> -- NWP-20261217-22: compile the REAL GateBarsEvidence.java against the host stubs beside
# this file (stubs/: the few android.* and org.json members it touches, with a settable clock and a recording Context),
# and run GateBarsEvidenceCases: its counters and formatting executed, then pins on ChooserActivity's call sites.
# JAVAC and JAVA name the tools (default: javac, java on PATH); core/vendor-common/bin/test-gate-bars-evidence-java.sh
# resolves them and is what CI runs. Temps go under $W when the driver exports it, else under a root of this run's own.
# Exit status: 0 every case passed; 1 a case or pin failed; 2 cannot run (a tool or a file missing);
# 3 the sources do not compile. --mutate counts only a 1.
set -uo pipefail
CH="${1:?usage: run.sh <core/chooser dir>}"
JAVAC="${JAVAC:-javac}"; JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
J="$CH/src/com/nowhere/chooser"
for f in "$J/GateBarsEvidence.java" "$J/ChooserActivity.java" "$here/GateBarsEvidenceCases.java"; do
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
mapfile -t stubs < <(find "$here/stubs" -name '*.java' | sort)
[ "${#stubs[@]}" -gt 0 ] || { echo "run.sh: no stubs under $here/stubs" >&2; exit 2; }
"$JAVAC" -encoding UTF-8 -d "$D" "${stubs[@]}" "$J/GateBarsEvidence.java" "$here/GateBarsEvidenceCases.java" \
  || { echo "run.sh: the sources do not compile" >&2; exit 3; }
"$JAVA" -Djava.io.tmpdir="$W" -cp "$D" com.nowhere.chooser.GateBarsEvidenceCases "$J"
