#!/usr/bin/env bash
# test-data-tab-java.sh [--mutate] -- Profile's Data screen, run under javac (NWP-20261213-05).
#
# WHY THIS IS COMMITTED. The 2026-11-20 Profile redesign (docs/product-decisions.md) puts Storage and Your data on one
# Data screen and moves "Save automatically" there from Your apps. The screen itself cannot be compiled off the build
# host, so this suite compiles the pure DataTab (the storage bar's arithmetic and its GET-ENTITLEMENT reader) with
# core/chooser/tests/data-tab/DataTabCases.java and reads ProfileActivity as data, comments stripped:
#   C1 DataTab.barPermille and DataTab.coveredFrom;
#   S1 showStorage() and showYourData() are exactly showData();
#   S2 showData builds the Storage card, then the Your data card, then finishMenuScreen(ll), loadSealDelta() and
#      startSaveLinesPoll(savedHeadTv), in that order (a tabRoot(ProfileTabs.Tab.DATA) may come first);
#   S3 buildYourDataCard calls addSaveModeRow( once, after Restore a snapshot;
#   S4 showYourApps has no Save automatically row;
#   S5 buildStorageCard keeps its three actions and has no setContentView;
#   S6 no 0x colour literal or parseColor in the five new methods or DataTab.java;
#   S7 (NWP-20261225-19) buildYourDataCard adds Back up now, dataStatusTv, dataBar, then the Export/Restore row, each
#      once, so a tap's start, progress and refusal are drawn under the button, not below the tab bar;
#   S8 (NWP-20261225-19, NWP-20270102-22) doBackup registers one layout listener after its "Backing up…" line and
#      before its Thread starts; it brings the line into view again only when DataTab.revealAgain says the line's y in
#      the scrolled content (getTop() sums) or its height changed, and it is removed only at the flow's ends;
#   S10 (NWP-20270102-22) doBackup's poll loads SEAL-DELTA once at its first SEALING frame, so the headline shows the
#      running save.
#   C3 (NWP-20270102-22) DataTab.revealAgain.
#   C2 (NWP-20261214-08) DataTab.remainder splits the plan's remainder into earlier versions (automatic and Back up
#      now) and other data, and versionsLine says what the Back up now saves hold;
#   S9 (NWP-20261214-08) renderStorageList (What's using space) draws the earlier versions row before the other
#      row through DataTab.remainder, and parseStorageBreakdown reads snap_auto, snap_manual and snap_measured.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-data-tab-java.sh            # the cases
#   bash test-data-tab-java.sh --mutate   # ... plus broken copies that must each FAIL their named case
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
DT="$SRC/DataTab.java"
PA="$SRC/ProfileActivity.java"
RUN="$root/core/chooser/tests/data-tab/run.sh"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip: install a JDK or run it on the" \
       "build VM." >&2
  exit 2
fi
export JAVAC JAVA
"$JAVAC" -J-XX:-UsePerfData -J-Djava.io.tmpdir="$W" -version 2>&1 | sed 's/^/using /' # proves which compiler ran
[ -f "$RUN" ] || { echo "FAIL: missing $RUN" >&2; exit 2; }
[ -f "$DT" ] || { echo "FAIL: missing $DT" >&2; exit 1; }

# suite <DataTab.java> <ProfileActivity.java> -> run.sh's code: 0 pass, 1 a case failed, 3 did not compile.
suite() {
  local d rc
  d=$(mktemp -d -p "$W") || return 3
  bash "$RUN" "$1" "$2" "$d"; rc=$?
  rm -rf "$d"
  return "$rc"
}

echo "== $DT + $PA"
suite "$DT" "$PA" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named case; a mutant that does not apply or compile proves nothing)"
mut() { # mut <label> <tab|screen> <perl-expr> <case that must fail>
  local label="$1" kind="$2" expr="$3" want="$4" d c orig out rc
  d=$(mktemp -d -p "$W") || return 1
  if [ "$kind" = tab ]; then orig="$DT"; c="$d/DataTab.java"; else orig="$PA"; c="$d/ProfileActivity.java"; fi
  cp "$orig" "$c"
  if ! perl -0pi -e "$expr" "$c"; then echo "  ERROR     $label -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  if [ "$kind" = tab ]; then out=$(suite "$c" "$PA" 2>&1); rc=$?; else out=$(suite "$DT" "$c" 2>&1); rc=$?; fi
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $label"; return 1 ;;
    1) ;;
    *) echo "  BROKEN    $label -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
  case "$out" in
    *"FAIL $want "*) echo "  convicted $label (fails $want)"; return 0 ;;
    *) echo "  BROKEN    $label -- it failed, but not case $want"; return 1 ;;
  esac
}
fails=0
mut "M1 barPermille returns 0 for an unknown covered" tab \
  's/if \(used < 0 \|\| covered <= 0\) return -1;/if (used < 0 || covered <= 0) return 0;/' C1 || fails=$((fails+1))
mut "M2 the clamp is removed" tab 's/\n *if \(used >= covered\) return FULL;//' C1 || fails=$((fails+1))
mut "M3 the Save row is put back in showYourApps" screen \
  's/(\n( +)playRow\(more\);[^\n]*\n)/$1$2addSaveModeRow(ll);\n/' S4 \
  || fails=$((fails+1))
mut "M4 the addSaveModeRow call is dropped" screen 's/\n *addSaveModeRow\(ll\);//' S3 || fails=$((fails+1))
mut "M5 showYourData delegates to showConfirm" screen \
  's/(private void showYourData\(\) \{\n *)showData\(\);/${1}showConfirm();/' S1 || fails=$((fails+1))
mut "M6 startSaveLinesPoll before loadSealDelta" screen \
  's/(\n *loadSealDelta\(\);[^\n]*)(\n *startSaveLinesPoll\(savedHeadTv\);[^\n]*)(\n    \}\n\n    \/\*\* NWP-20261213-05: one card)/$2$1$3/' S2 \
  || fails=$((fails+1))
mut "M7 a 0xFF0B0F14 literal in dataCard" screen 's/cbg\.setColor\(FIELD_BG\);\n( +)cbg\.setCornerRadius\(dp\(22\)\);/cbg.setColor(0xFF0B0F14);\n${1}cbg.setCornerRadius(dp(22));/' S6 \
  || fails=$((fails+1))
mut "M8 Plans & buying storage is dropped" screen \
  's/\n *ll\.addView\(secondaryButton\("Plans & buying storage", \(\) -> showPlans\(\)\), btnLp\(dp\(10\)\)\);//' S5 \
  || fails=$((fails+1))
mut "M9 the status line back at the card's end" screen \
  's/\n *ll\.addView\(dataStatusTv, dlp\);//; s/(\n( +)addSaveModeRow\(ll\);)/$1\n$2ll.addView(dataStatusTv, dlp);/' S7 \
  || fails=$((fails+1))
mut "M10 the bar above Back up now" screen \
  's/\n *ll\.addView\(dataBar, barLp\);//; s/(\n( +))(ll\.addView\(accentButton\("Back up now")/$1ll.addView(dataBar, barLp);$1$3/' S7 \
  || fails=$((fails+1))
mut "M11 the tap's scroll is removed" screen 's/\n *st\.requestRectangleOnScreen\(new android\.graphics\.Rect\([^;]*;//' S8 \
  || fails=$((fails+1))
mut "M12 the listener is registered inside the poll loop" screen \
  'my $b; s/(\n +obs\[0\]\.addOnGlobalLayoutListener\(reveal\);)//s and $b = $1; s/(\n +misses = 0;)/$1$b/' S8 \
  || fails=$((fails+1))
mut "M13 other keeps the whole remainder" tab \
  's/return new long\[\] \{ versions, manual, Math\.max\(0, storeOther - versions\) \};/return new long[] { versions, manual, storeOther };/' C2 \
  || fails=$((fails+1))
mut "M14 versions leaves out the Back up now saves" tab \
  's/long versions = Math\.max\(0, snapAuto\) \+ manual;/long versions = Math.max(0, snapAuto);/' C2 || fails=$((fails+1))
mut "M15 not measured reads as zero versions" tab \
  's/if \(!snapMeasured\) return new long\[\] \{ -1, -1, storeOther \};/if (!snapMeasured) return new long[] { 0, 0, storeOther };/' C2 \
  || fails=$((fails+1))
mut "M16 the other row drawn before the versions row" screen \
  's/(\n +final long\[\] rem = DataTab\.remainder\([^\n]*)(\n +if \(rem\[0\] > 0\) \{.*?\n        \})(\n +if \(si\.storeMeasured && rem\[2\] > 0\) \{.*?\n        \})/$1$3$2/s' S9 \
  || fails=$((fails+1))
mut "M17 snap_measured is not read" screen 's/\n *si\.snapMeasured  = o\.optBoolean\("snap_measured", false\);//' S9 || fails=$((fails+1))
mut "M18 the listener is removed after its first layout" screen \
  's/if \(ended\[0\]\) obs\[0\]\.removeOnGlobalLayoutListener\(this\);/obs[0].removeOnGlobalLayoutListener(this);/' S8 \
  || fails=$((fails+1))
mut "M19 the first-SEALING loadSealDelta call is deleted" screen \
  's/(\n +if \(!sawSealing\) \{[^\n]*\n +sawSealing = true;)\n +loadSealDelta\(\);/$1/' S10 || fails=$((fails+1))
mut "M20 revealAgain ignores a change of height" tab \
  's/return lastY == -1 \|\| lastY != y \|\| lastH != h;/return lastY == -1 || lastY != y;/' C3 || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all 20 mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
