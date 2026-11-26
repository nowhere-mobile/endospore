#!/usr/bin/env bash
# run.sh <AppsTab.java> <AppFilter.java> -- NWP-20261213-03: compile the chooser's AppsTab and AppFilter (pure Java, no
# Android types: both are compiled as they stand, nothing is lifted out of them) with AppsTabCases and run them under
# plain javac/java. The compiler and VM come from $JAVAC / $JAVA (default: PATH);
# core/vendor-common/bin/test-apps-tab-java.sh is the CI entry point and finds them. Its temp dir is made under $TMPDIR
# (the entry point sets it to its own root) and removed on exit; the VM's tmpdir is that dir too.
#
# Exit codes: 1 = a case failed; 3 = a class or the cases did not compile.
set -euo pipefail
TAB="${1:?usage: run.sh path/to/AppsTab.java path/to/AppFilter.java}"
FIL="${2:?usage: run.sh path/to/AppsTab.java path/to/AppFilter.java}"
JAVAC="${JAVAC:-javac}"
JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
D=$(mktemp -d -p "${TMPDIR:-/tmp}")
trap 'rm -rf "$D"' EXIT
cp "$TAB" "$D/AppsTab.java"
cp "$FIL" "$D/AppFilter.java"
cp "$here/AppsTabCases.java" "$D/"
"$JAVAC" -J-Djava.io.tmpdir="$D" -encoding UTF-8 -nowarn -d "$D/out" "$D/AppsTab.java" "$D/AppFilter.java" \
  "$D/AppsTabCases.java" 2>"$D/javac.err" || { cat "$D/javac.err" >&2; exit 3; }
"$JAVA" -Djava.io.tmpdir="$D" -cp "$D/out" com.nowhere.chooser.AppsTabCases
