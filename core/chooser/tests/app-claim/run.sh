#!/usr/bin/env bash
# run.sh <core/chooser dir> -- NWP-20261015-27: lift AppClaim's pure claim-record reader, receipt reader and hold/release
# diff (readClaims, readClaimsFile, parseClaims, claimedElsewhere, parseReceipt, readReceiptFile, diff) into a plain
# class and run AppClaimCases against it (NWP-20261111-16 added readReceiptFile, the strict receipt reader;
# NWP-20261125-06 added parseClaimNames, readClaimNames and holdGroups, the holder's name per hold). NWP-20270102-18
# adds the pure AppHoldNotice and HeldElsewhereCopy, compiled whole without their package line, lifts applyFromFile with
# its Result class over scripted hold/release/readReceipt stubs, and hands the cases CredentialService.java for its source
# pins. Only android.content.Context (getFilesDir) and android.util.Log (i, w) are stubbed there.
# A SECOND compile (HoldNoticeCases) runs CredentialService's claimsCycle, announceHolds and writeNoticed, lifted as
# they are, against the Android stubs in stubs/ and scripted AppClaim/AppHeld stubs: the file-before-post order, the
# cancel of a release beside a refused hold, the retry of a cancel that failed, and two overlapping claims cycles. JAVAC and
# NWP-20270103-11 adds ReleaseHonourCases to that second compile: the pure ReleaseHonour (with SaveLinesRefresh and
# BackNowCycle, whose landed-stamp reader it calls) compiled whole, and claimsCycle's honour step (honourReleaseAsks,
# foregroundEvents) lifted beside it over the AppHeld, DaemonSocket and UsageStatsManager stubs. JAVAC and
# JAVA name the tools; core/vendor-common/bin/test-app-claim-java.sh resolves them and is what CI runs. Exit status:
# 0 every case passed; 1 a case failed; 2 cannot run (a tool, a file or a helper missing); 3 the lifted helpers do not
# compile. --mutate counts only a 1.
# NWP-20270103-10 adds the pure ReleaseAsk (compiled whole without its package line) and, in the second compile,
# CredentialService's completeReleaseAsks and readReleaseAsks beside the claims cycle, and ReleaseAskCases: the pure
# cases, the completion executed over the stubs (the scripted AppClaim stub gains claimedElsewhere, so a mutant that
# reads it compiles and is convicted by a case, and heldNow, the local suspension the completion checks), and source
# pins on ProfileActivity.java's Ask and CredentialService.java's claims cycle.
set -uo pipefail
CH="${1:?usage: run.sh <core/chooser dir>}"
JAVAC="${JAVAC:-javac}"; JAVA="${JAVA:-java}"
here=$(cd "$(dirname "$0")" && pwd)
AC="$CH/src/com/nowhere/chooser/AppClaim.java"
HN="$CH/src/com/nowhere/chooser/AppHoldNotice.java"
HE="$CH/src/com/nowhere/chooser/HeldElsewhereCopy.java"
CS="$CH/src/com/nowhere/chooser/CredentialService.java"
RH="$CH/src/com/nowhere/chooser/ReleaseHonour.java"
SL="$CH/src/com/nowhere/chooser/SaveLinesRefresh.java"
BN="$CH/src/com/nowhere/chooser/BackNowCycle.java"
AH="$CH/src/com/nowhere/chooser/AppHeld.java"
RA="$CH/src/com/nowhere/chooser/ReleaseAsk.java"
PA="$CH/src/com/nowhere/chooser/ProfileActivity.java"
for f in "$AC" "$HN" "$HE" "$CS" "$RH" "$SL" "$BN" "$AH" "$RA" "$PA" "$here/AppClaimCases.java" "$here/HoldNoticeCases.java" \
         "$here/ReleaseHonourCases.java" "$here/ReleaseAskCases.java"; do
  [ -f "$f" ] || { echo "run.sh: no such file: $f" >&2; exit 2; }
done
command -v "$JAVAC" >/dev/null 2>&1 && command -v "$JAVA" >/dev/null 2>&1 \
  || { echo "run.sh: FAIL -- no javac/java ($JAVAC, $JAVA); this suite does not skip" >&2; exit 2; }
# Every temp of this run, java.io.tmpdir included, lives inside $D.
D=$(mktemp -d) || exit 2
trap 'rm -rf "$D"' EXIT
lift(){ # lift <name> [file]: every static method of that name, declaration to its closing brace, minus the access modifier
  awk -v name="$1" '
    !on && $0 ~ "^[ \t]*(private |public )?static [^=;]* " name "[(]" { on=1; depth=0 }
    on { print; n=gsub(/[{]/,"{"); c=gsub(/[}]/,"}"); depth+=n-c; if (depth==0 && n+c>0) { on=0; print "" } }
  ' "${2:-$AC}" | sed -E 's/^([ \t]*)(private |public )?static /\1static /'
}
result_class(){ # AppClaim's outcome constants and its Result class, as they are
  sed -n -E 's/^    static final int (APPLIED|ALL_REFUSED|NOT_PERMITTED|ERROR) = ([0-9]+);$/  static final int \1 = \2;/p' "$AC"
  awk '
    !on && /^    static final class Result [{]/ { on=1; depth=0 }
    on { print; n=gsub(/[{]/,"{"); c=gsub(/[}]/,"}"); depth+=n-c; if (depth==0 && n+c>0) { on=0; print "" } }
  ' "$AC"
}
{
  echo "import java.io.File;"
  echo "final class Lifted {"
  echo "  static final String TAG = \"NowhereChooser\";"
  sed -n 's/^    private static final String CLAIMS = \(.*\)$/  static final String CLAIMS = \1/p' "$AC"
  echo "  static class Context { File dir; File getFilesDir() { return dir; } }"
  echo "  static class Log { static void i(String t, String m) {} static void w(String t, String m) {} static void w(String t, String m, Throwable e) {} }"
  result_class
  # applyFromFile's Android calls, scripted by the cases.
  echo "  static java.util.List<String> receipt = new java.util.ArrayList<>();"
  echo "  static java.util.function.Function<java.util.List<String>, Result> holdFn, releaseFn;"
  echo "  static java.util.List<String> readReceipt(Context ctx, int userId) { return receipt; }"
  echo "  static Result hold(Context ctx, int userId, java.util.List<String> pkgs, String where) { return holdFn.apply(pkgs); }"
  echo "  static Result release(Context ctx, int userId, java.util.List<String> pkgs) { return releaseFn.apply(pkgs); }"
  for m in readClaims readClaimsFile parseClaims claimedElsewhere parseReceipt readReceiptFile diff parseClaimNames readClaimNames holdGroups applyFromFile; do lift "$m"; done
  echo "}"
} > "$D/Lifted.java"
for m in readClaims readClaimsFile parseClaims claimedElsewhere readReceiptFile diff parseClaimNames readClaimNames holdGroups applyFromFile; do
  n=$(grep -cE "^[ \t]*static [^=;]* $m[(]" "$D/Lifted.java" || true)
  [ "$n" = 1 ] || { echo "run.sh: helper $m found $n time(s), want 1" >&2; exit 2; }
done
n=$(grep -cE "^[ \t]*static [^=;]* parseReceipt[(]" "$D/Lifted.java" || true)
[ "$n" = 2 ] || { echo "run.sh: helper parseReceipt found $n time(s), want 2" >&2; exit 2; }
grep -q 'CLAIMS = "nowhere-claims"' "$D/Lifted.java" || { echo "run.sh: CLAIMS constant not found" >&2; exit 2; }
grep -q '^    static final class Result [{]' "$D/Lifted.java" || { echo "run.sh: class Result not found" >&2; exit 2; }
n=$(grep -cE '^  static final int (APPLIED|ALL_REFUSED|NOT_PERMITTED|ERROR) = ' "$D/Lifted.java" || true)
[ "$n" = 4 ] || { echo "run.sh: $n of the 4 outcome constants found" >&2; exit 2; }
cp "$here/AppClaimCases.java" "$D/"
# AppHoldNotice and HeldElsewhereCopy are pure: compiled as they are, in the default package like the cases.
for f in "$HN" "$HE" "$RA"; do
  sed '/^package com\.nowhere\.chooser;$/d' "$f" > "$D/$(basename "$f")"
done
"$JAVAC" -encoding UTF-8 -d "$D" "$D/Lifted.java" "$D/AppHoldNotice.java" "$D/HeldElsewhereCopy.java" "$D/AppClaimCases.java" \
  || { echo "run.sh: the lifted helpers do not compile" >&2; exit 3; }
# java.io.tmpdir is /tmp whatever TMPDIR says: point it at $D.
"$JAVA" -Dfile.encoding=UTF-8 -Djava.io.tmpdir="$D" -cp "$D" AppClaimCases "$AC" "$CS"; rc1=$?

# The second compile: CredentialService's claims cycle over the stubs (NWP-20270102-18).
N="$D/n"; mkdir -p "$N/src" "$N/out"
cp -R "$here/stubs/." "$N/src/"
{
  echo "import android.content.Context;"
  echo "final class AppClaim {"
  result_class
  echo "  static java.util.function.BiFunction<Context, Integer, Result> applyFn;"
  echo "  static Result applyFromFile(Context ctx, int userId) { return applyFn.apply(ctx, userId); }"
  echo "  static java.util.LinkedHashMap<String, String> claims = new java.util.LinkedHashMap<>();"
  echo "  static java.util.LinkedHashMap<String, String> claimsForScreen(Context ctx) { return claims; }"
  echo "  static java.util.Set<String> claimedElsewhere(Context ctx) { return claims == null ? new java.util.HashSet<String>() : claims.keySet(); }"
  echo "  static java.util.LinkedHashMap<String, String> names = new java.util.LinkedHashMap<>();"
  echo "  static java.util.LinkedHashMap<String, String> namesForScreen(Context ctx) { return names; }"
  echo "  static java.util.List<String> receipt = new java.util.ArrayList<>();"
  echo "  static java.util.List<String> holdsOnRecord(Context ctx, int userId) { return receipt; }"
  echo "  static java.util.Set<String> suspended = new java.util.HashSet<>();"
  echo "  static boolean heldNow(Context ctx, int userId, String pkg) { return suspended.contains(pkg); }"
  echo "}"
} > "$N/src/AppClaim.java"
{
  echo "import android.content.Context;"
  echo "final class CsLifted {"
  sed -n -E 's/^    private static final Object CLAIMS_CYCLE_LOCK = new Object[(][)];$/  static final Object CLAIMS_CYCLE_LOCK = new Object();/p' "$CS"
  for m in claimsCycle announceHolds completeReleaseAsks readReleaseAsks writeNoticed honourReleaseAsks foregroundEvents; do lift "$m" "$CS"; done
  echo "}"
} > "$N/src/CsLifted.java"
grep -q 'static final Object CLAIMS_CYCLE_LOCK' "$N/src/CsLifted.java" || { echo "run.sh: CLAIMS_CYCLE_LOCK not found" >&2; exit 2; }
for m in claimsCycle announceHolds completeReleaseAsks readReleaseAsks writeNoticed honourReleaseAsks foregroundEvents; do
  n=$(grep -cE "^[ \t]*static [^=;]* $m[(]" "$N/src/CsLifted.java" || true)
  [ "$n" = 1 ] || { echo "run.sh: CredentialService.$m found $n time(s), want 1" >&2; exit 2; }
done
cp "$D/AppHoldNotice.java" "$D/HeldElsewhereCopy.java" "$D/ReleaseAsk.java" "$here/HoldNoticeCases.java" "$here/ReleaseHonourCases.java" "$here/ReleaseAskCases.java" "$N/src/"
for f in "$RH" "$SL" "$BN"; do
  sed '/^package com\.nowhere\.chooser;$/d' "$f" > "$N/src/$(basename "$f")"
done
mapfile -t srcs < <(find "$N/src" -name '*.java' | sort)
"$JAVAC" -encoding UTF-8 -d "$N/out" "${srcs[@]}" \
  || { echo "run.sh: the lifted claims cycle does not compile" >&2; exit 3; }
"$JAVA" -Dfile.encoding=UTF-8 -Djava.io.tmpdir="$D" -cp "$N/out" HoldNoticeCases; rc2=$?
"$JAVA" -Dfile.encoding=UTF-8 -Djava.io.tmpdir="$D" -cp "$N/out" ReleaseHonourCases "$CS" "$AH"; rc3=$?
# NWP-20270103-10: ReleaseAsk, its completion in the claims cycle, and the pins.
"$JAVA" -Dfile.encoding=UTF-8 -Djava.io.tmpdir="$D" -cp "$N/out" ReleaseAskCases "$PA" "$CS"; rc4=$?

# A case failure is 1 whichever compile it came from; anything else from either run is reported as it is.
for r in "$rc1" "$rc2" "$rc3" "$rc4"; do case "$r" in 0|1) ;; *) exit "$r" ;; esac; done
[ "$rc1" = 0 ] && [ "$rc2" = 0 ] && [ "$rc3" = 0 ] && [ "$rc4" = 0 ] && exit 0
exit 1
