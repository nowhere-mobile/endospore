#!/usr/bin/env bash
# run-reads.sh <members> <ExportXml.java> -- NWP-20270107-22: put ProfileActivity's readRefused, buildSmsXml and
# buildCallLogXml (the file <members>, cut by test-export-copy-java.sh, the CI entry point) into ExportReadCases,
# compile it with the real ExportXml and run it. $JAVAC / $JAVA default to PATH.
# Exit codes: 1 = a case failed; 3 = it did not compile.
set -euo pipefail
MEMBERS="${1:?usage: run-reads.sh path/to/members path/to/ExportXml.java}"
XML="${2:?usage: run-reads.sh path/to/members path/to/ExportXml.java}"
JAVAC="${JAVAC:-javac}"
JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
mkdir -p "$D/com/nowhere/chooser"
cp "$XML" "$D/com/nowhere/chooser/ExportXml.java"
sed -e "/^    \/\/ MEMBERS\$/r $MEMBERS" "$here/ExportReadCases.java" > "$D/com/nowhere/chooser/ExportReadCases.java"
"$JAVAC" -encoding UTF-8 -J-Djava.io.tmpdir="$D" -d "$D/out" "$D/com/nowhere/chooser/ExportXml.java" \
  "$D/com/nowhere/chooser/ExportReadCases.java" || exit 3
"$JAVA" -Djava.io.tmpdir="$D" -Dfile.encoding=UTF-8 -cp "$D/out" com.nowhere.chooser.ExportReadCases || exit 1
