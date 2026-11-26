#!/usr/bin/env bash
# run.sh <DataTab.java> <ProfileActivity.java> <scratch-dir> -- NWP-20261213-05: compile the chooser's pure DataTab
# (java.lang only, no Android SDK) with DataTabCases and run them over ProfileActivity. $JAVAC / $JAVA come from the
# caller (core/vendor-common/bin/test-data-tab-java.sh, which is what CI runs); every temp is made under <scratch-dir>.
# Exit 0 pass, 1 a case failed, 3 did not compile.
set -uo pipefail
DT="$1"; PA="$2"; D="$3"
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$D/src/com/nowhere/chooser" "$D/out" || exit 3
cp "$DT" "$D/src/com/nowhere/chooser/DataTab.java" || exit 3
cp "$here/DataTabCases.java" "$D/src/com/nowhere/chooser/DataTabCases.java" || exit 3
"$JAVAC" -J-XX:-UsePerfData -J-Djava.io.tmpdir="$D" -encoding UTF-8 -d "$D/out" "$D"/src/com/nowhere/chooser/*.java || exit 3
"$JAVA" -XX:-UsePerfData -Djava.io.tmpdir="$D" -Dfile.encoding=UTF-8 -cp "$D/out" com.nowhere.chooser.DataTabCases "$PA" "$DT"
