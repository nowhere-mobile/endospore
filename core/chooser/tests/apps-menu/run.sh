#!/usr/bin/env bash
# run.sh <AppsMenu.java> <PopupSheet.java> <ProfileActivity.java> <StorageSheets.java> -- NWP-20261213-04: compile
# AppsMenu and PopupSheet as they stand with AppsMenuCases under plain javac/java and run the cases. $JAVAC / $JAVA
# select the tools. Its temp dir nests under the suite's $W, and java.io.tmpdir is pinned to it.
#
# Exit codes: 1 = a case failed; 3 = it did not compile.
set -uo pipefail
JAVAC="${JAVAC:-javac}"
JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
D=$(mktemp -d -p "${W:-${TMPDIR:-/tmp}}") || exit 2
trap 'rm -rf "$D"' EXIT
mkdir -p "$D/src" "$D/out"
cp "$1" "$D/src/AppsMenu.java"
cp "$2" "$D/src/PopupSheet.java"
cp "$here/AppsMenuCases.java" "$D/src/"
"$JAVAC" -encoding UTF-8 -J-Djava.io.tmpdir="$D" -nowarn -d "$D/out" "$D/src/AppsMenu.java" "$D/src/PopupSheet.java" \
  "$D/src/AppsMenuCases.java" 2>"$D/javac.err" || { cat "$D/javac.err" >&2; exit 3; }
"$JAVA" -Djava.io.tmpdir="$D" -cp "$D/out" com.nowhere.chooser.AppsMenuCases "$3" "$4" || exit 1
