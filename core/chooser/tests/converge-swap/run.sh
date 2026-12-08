#!/usr/bin/env bash
# run.sh <ConvergeSwap.java> <ConvergeSwapReceiver.java> <ConvergeSwapRelay.java> <BackNowCycle.java> -- NWP-20261220-08:
# compile the three convergence-swap classes against the android stubs beside this file and run ConvergeSwapCases.
# BackNowCycle's landedStamp is lifted byte for byte into a class of that name. $JAVAC / $JAVA select the tools.
# Its temp dir nests under the suite's $W, and java.io.tmpdir is pinned to it.
# Exit codes: 1 = a case failed; 3 = it did not compile; 4 = landedStamp was not found.
set -euo pipefail
JAVAC="${JAVAC:-javac}"
JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
D=$(mktemp -d -p "${W:-${TMPDIR:-/tmp}}")
trap 'rm -rf "$D"' EXIT
mkdir -p "$D/src/com/nowhere/chooser" "$D/out"
cp "$1" "$D/src/com/nowhere/chooser/ConvergeSwap.java"
cp "$2" "$D/src/com/nowhere/chooser/ConvergeSwapReceiver.java"
cp "$3" "$D/src/com/nowhere/chooser/ConvergeSwapRelay.java"
{
  echo "package com.nowhere.chooser;"
  echo "final class BackNowCycle {"
  awk '/static long landedStamp\(String reply\) \{/ { on = 1 } on { print } on && /^    \}$/ { exit }' "$4"
  echo "}"
} > "$D/src/com/nowhere/chooser/BackNowCycle.java"
grep -q 'landedStamp' "$D/src/com/nowhere/chooser/BackNowCycle.java" || { echo "FAIL: no landedStamp in $4" >&2; exit 4; }
cp "$here/ConvergeSwapCases.java" "$D/src/com/nowhere/chooser/"
"$JAVAC" -encoding UTF-8 -nowarn -d "$D/out" $(find "$here/stubs" "$D/src" -name '*.java') 2>"$D/javac.err" \
  || { cat "$D/javac.err" >&2; exit 3; }
"$JAVA" -Djava.io.tmpdir="$D" -cp "$D/out" com.nowhere.chooser.ConvergeSwapCases
