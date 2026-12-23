#!/usr/bin/env bash
# run.sh <RestorePhase.java> <ChooserActivity.java> -- NWP-20261027-11: compile RestorePhase (pure Java) with
# RestorePhaseCases and run them, which also pin onRestoreProgress's wiring in ChooserActivity. NWP-20270103-09:
# SweepEstimate.java (beside RestorePhase.java) compiles with them, as RestorePhase.signinEstLine uses its words, and
# roamInStreaming's read loop, lifted from ChooserActivity.java into RoamInReader, runs the reader cases (C3). JAVAC and JAVA name the
# tools; core/chooser/test-restore-phase-java.sh resolves them and is what CI runs. Exit status: 0 pass; 1 a case or pin
# failed; 2 cannot run (a file missing); 3 the sources did not compile.
set -uo pipefail
RP="${1:?usage: run.sh RestorePhase.java ChooserActivity.java}"; CA="${2:?}"
JAVAC="${JAVAC:-javac}"; JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
SE="$(dirname "$RP")/SweepEstimate.java"
[ -f "$SE" ] || SE="$here/../../src/com/nowhere/chooser/SweepEstimate.java" # a mutant's copy of RestorePhase sits alone
for f in "$RP" "$CA" "$SE" "$here/RestorePhaseCases.java"; do
  [ -f "$f" ] || { echo "run.sh: no such file: $f" >&2; exit 2; }
done
D=$(mktemp -d) || exit 2
trap 'rm -rf "$D"' EXIT
mkdir -p "$D/src/com/nowhere/chooser"
cp "$RP" "$D/src/com/nowhere/chooser/RestorePhase.java"
cp "$SE" "$D/src/com/nowhere/chooser/SweepEstimate.java"
cp "$here/RestorePhaseCases.java" "$D/src/com/nowhere/chooser/"
# The reader cases (C3) run roamInStreaming's own read loop: lift it, from `String line, verdict = "";` to
# `return verdict;`, into RoamInReader, beside stub members that record what the loop sets.
loop=$(perl -0ne 'print $1 if /private String roamInStreaming\(.*?\n([ \t]*String line, verdict = "";\n.*?\n[ \t]*return verdict;)/s' "$CA")
[ -n "$loop" ] || { echo "run.sh: roamInStreaming's read loop not found in $CA" >&2; exit 3; }
{
  printf '%s\n' 'package com.nowhere.chooser;' '' 'class RoamInReader {' \
    '    long lastSealTs, signinEstLo, signinEstHi;' \
    '    final java.util.List<String> progress = new java.util.ArrayList<>();' \
    '    void onRestoreProgress(String s) { progress.add(s); }' \
    '    String read(java.io.BufferedReader br) throws java.io.IOException {'
  printf '%s\n' "$loop" '    }' '}'
} > "$D/src/com/nowhere/chooser/RoamInReader.java"
"$JAVAC" -encoding UTF-8 -d "$D/out" "$D"/src/com/nowhere/chooser/*.java || exit 3
"$JAVA" -Djava.io.tmpdir="$D" -cp "$D/out" com.nowhere.chooser.RestorePhaseCases "$CA"
