#!/usr/bin/env bash
# run-relay.sh <ProfileActivity.java> -- NWP-20261229-01 (RF-002): lift relayYourApps and applyYourAppsRelay out of
# ProfileActivity.java AS THEY STAND, put them into RelayCases.java (at its METHODS line), compile with the one stub
# type they name (stub/android/content/Context.java) and run the cases under plain javac/java. The compiler and VM come
# from $JAVAC / $JAVA (default: PATH); core/vendor-common/bin/test-apps-tab-java.sh is the CI entry point. Its temp dir
# is made under $TMPDIR and removed on exit; the VM's tmpdir is that dir too.
#
# Exit codes: 1 = a case failed, or a method is not in the file; 3 = the cases did not compile.
set -euo pipefail
PRO="${1:?usage: run-relay.sh path/to/ProfileActivity.java}"
JAVAC="${JAVAC:-javac}"
JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
D=$(mktemp -d -p "${TMPDIR:-/tmp}")
trap 'rm -rf "$D"' EXIT
# lift <signature>: the method whose declaration line starts with <signature>, through the first line that is exactly
# four spaces and a closing brace.
lift() { SIG="$1" awk 'index($0, ENVIRON["SIG"]) == 1 { on = 1 } on { print } on && $0 == "    }" { exit }' "$PRO"; }
relay=$(lift '    private void relayYourApps(')
apply=$(lift '    private void applyYourAppsRelay(')
if [ -z "$relay" ] || [ -z "$apply" ]; then
  echo "FAIL R0 relayYourApps or applyYourAppsRelay is not in $PRO"; exit 1
fi
printf '%s\n\n%s\n' "$relay" "$apply" > "$D/methods.txt"
awk -v f="$D/methods.txt" '$0 == "    //@METHODS@" { while ((getline l < f) > 0) print l; next } { print }' \
  "$here/RelayCases.java" > "$D/RelayCases.java"
"$JAVAC" -J-Djava.io.tmpdir="$D" -encoding UTF-8 -nowarn -d "$D/out" "$D/RelayCases.java" \
  "$here/stub/android/content/Context.java" 2>"$D/javac.err" || { cat "$D/javac.err" >&2; exit 3; }
"$JAVA" -Djava.io.tmpdir="$D" -cp "$D/out" RelayCases
