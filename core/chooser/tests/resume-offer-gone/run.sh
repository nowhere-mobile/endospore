#!/usr/bin/env bash
# run.sh <repo-root> -- NWP-20261211-17: compile the chooser's pure ResumeOfferGone (java.lang only, no Android SDK)
# with ResumeOfferGoneCases and run them against <repo-root>'s ChooserActivity.java. JAVAC and JAVA name the tools
# (default: javac, java on PATH); RUN_TMP names the directory its temp dir goes in (default: $TMPDIR).
# core/vendor-common/bin/test-resume-offer-gone-java.sh resolves them and is what CI runs. A tree with no
# ResumeOfferGone.java still runs the pins: the cases reach the class by reflection and C1 reports it missing.
set -euo pipefail
ROOT="${1:?usage: run.sh path/to/repo}"
JAVAC="${JAVAC:-javac}"; JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
D=$(mktemp -d -p "${RUN_TMP:-${TMPDIR:-/tmp}}")
trap 'rm -rf "$D"' EXIT
CH="$ROOT/core/chooser/src/com/nowhere/chooser"
srcs=("$here/ResumeOfferGoneCases.java")
[ -f "$CH/ResumeOfferGone.java" ] && srcs+=("$CH/ResumeOfferGone.java")
"$JAVAC" -J-Djava.io.tmpdir="$D" -encoding UTF-8 -d "$D" "${srcs[@]}"
"$JAVA" -Djava.io.tmpdir="$D" -cp "$D" com.nowhere.chooser.ResumeOfferGoneCases "$CH/ChooserActivity.java"
