#!/usr/bin/env bash
# run.sh <GateKbReveal.java> <GateHelpHome.java> <GateHelpPages.java> <HelpPages.java> -- NWP-20261122-22: compile
# GateKbReveal and GateHelpHome (with the two page classes GateHelpHome reads) as they stand with GateKbRevealCases under
# plain javac/java and run the cases. $JAVAC / $JAVA select the tools. Its temp dir nests under the suite's $W, and
# java.io.tmpdir is pinned to it.
#
# Exit codes: 1 = a case failed; 3 = it did not compile.
set -uo pipefail
JAVAC="${JAVAC:-javac}"
JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
D=$(mktemp -d -p "${W:-${TMPDIR:-/tmp}}") || exit 3
trap 'rm -rf "$D"' EXIT
mkdir -p "$D/src" "$D/out"
cp "$1" "$D/src/GateKbReveal.java"
cp "$2" "$D/src/GateHelpHome.java"
cp "$3" "$D/src/GateHelpPages.java"
cp "$4" "$D/src/HelpPages.java"
cp "$here/GateKbRevealCases.java" "$D/src/"
"$JAVAC" -encoding UTF-8 -J-Djava.io.tmpdir="$D" -nowarn -d "$D/out" "$D"/src/*.java 2>"$D/javac.err" \
  || { cat "$D/javac.err" >&2; exit 3; }
"$JAVA" -Djava.io.tmpdir="$D" -Dfile.encoding=UTF-8 -cp "$D/out" com.nowhere.chooser.GateKbRevealCases || exit 1
