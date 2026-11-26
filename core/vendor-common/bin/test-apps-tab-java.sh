#!/usr/bin/env bash
# test-apps-tab-java.sh [--mutate] -- NWP-20261213-03: the Apps tab's list and its fixed header, run under javac.
#
# WHY. docs/product-decisions.md, 2026-11-20 ("DECIDED: the Profile app is redesigned with four tabs (Session, Apps,
# Data, Settings) and its launcher icon becomes P3, the Doorway"), its Apps bullet: the header stays put -- the title
# with the app count, the search, and one filter chip per keep mode with its count (All, Installed, Auto, On-demand,
# Off); the list keeps the KEEP ORDER, never alphabetical: kept apps under "Kept" with their drag handles, Off apps
# after them; a search or a filter pauses the drag. Chester, 2026-11-20, on about 100 apps: "still draggable right (to
# order in which way auto sweep picks)".
#
# WHAT RUNS. core/chooser/src/com/nowhere/chooser/AppsTab.java and AppFilter.java (pure Java) are compiled AS THEY
# STAND with core/chooser/tests/apps-tab/AppsTabCases.java, and the cases run:
#   C1 passes() for every filter and mode, null (Off) and an unknown word; the chip, title and header words
#   C2 counts() on a mixed list with an unknown word (All only) and a row missing from the modes (Off)
#   C3 "All 100" and "Kept · 93", byte for byte
#   C4 reorderable() is false under a search, under any filter but All, and on an Off row
#   C5 clampDrop() never lands above the first row or below the kept block
#   C6 sectionCounts() counts the rows shown under each header as the list stands: a newly kept row dragged above
#      the Off header counts under Kept, and an Off header with no row left counts 0 (RF-002)
#   C7 moveTarget() steps over a section header to the next kept row, so a row switched to Auto below the Off header
#      can Move up and the kept row above it can Move down; an Off row, a header or the list's end refuses (RF-003)
# WHAT IS PINNED (ProfileActivity cannot be compiled off the build host; each check has a control that must match):
#   P1 showYourApps has no menuScreen("Your apps" and exactly one AppsTab.TITLE
#   P2 applyYourAppsFilter calls AppsTab.passes and AppsTab.reorderable, and no AppFilter.reorderable(
#   P3 keepOrderDrag calls AppsTab.clampDrop, and no bare Math.min clamp
#   P4 showYourApps calls KeepOrder.keptFirst, then AppFilter.otherRowsAtoZ, once each
#   P5 ProfileActivity's MODE_INSTALLED, MODE_AUTO and MODE_ONDEMAND are the words AppsTab.passes tests
#   P6 no colour literal (an 8-digit 0x, Color.rgb/argb/parseColor) in showYourApps, applyYourAppsFilter or the new
#      helpers (control: GatePalette declares subtle)
#   P7 the chips' text comes from AppsTab.chip
#   P8 no AlertDialog.Builder in showYourApps
#   P9 the title's app count is set once, when the rows land and BEFORE the empty-list return, so an empty list
#      reads 0 and not a blank (control: the empty-list branch is there)
#   P10 the section headers are recounted from the list as it stands (recountYourAppsSections, through
#      AppsTab.sectionCounts) after each filter pass and after each move of a drag, and the Kept header is put in
#      whenever the list has a row, so a newly kept row dragged up has a header to land under (RF-002)
#   P11 Move up / Move down ask AppsTab.moveTarget with the headers marked as headers, and a move trades the two rows'
#      places, leaves every header where it is, recounts the headers and writes the order (RF-003)
# --mutate breaks a COPY of a source and requires the suite to fail on the named check (M1-M18); a comment-only mutant
# must SURVIVE, so the suite is shown not to fail on any change at all.
#
# IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below. The
# version is printed first so the log proves which compiler ran. Every temp is under one root, removed on exit.
#
# What this does NOT prove: the device run (lynx, both looks: each chip filters and counts, a filter pauses the drag, a
# drag reorders Kept and the next Auto sweep follows it) stays on the backlog row.
#
#   bash test-apps-tab-java.sh            # the cases + the pins
#   bash test-apps-tab-java.sh --mutate   # ... plus broken copies that must each FAIL them
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
DIR="$root/core/chooser/src/com/nowhere/chooser"
TAB="$DIR/AppsTab.java"
FIL="$DIR/AppFilter.java"
PRO="$DIR/ProfileActivity.java"
PAL="$DIR/GatePalette.java"
RUN="$root/core/chooser/tests/apps-tab/run.sh"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip: install a JDK or run it on the" \
       "build VM." >&2
  exit 1
fi
export JAVAC JAVA
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 1; }

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

for f in "$TAB" "$FIL" "$PRO" "$PAL" "$RUN"; do [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 1; }; done

# method <file> <signature>: the method whose declaration line starts with <signature>, through the first line that is
# exactly four spaces and a closing brace. Empty when it is not there.
method() { SIG="$2" awk 'index($0, ENVIRON["SIG"]) == 1 { on = 1 } on { print } on && $0 == "    }" { exit }' "$1"; }
# count_of <haystack> <needle>: how many times needle appears in haystack.
count_of() {
  local rest
  rest=${1//"$2"/}
  echo $(( (${#1} - ${#rest}) / ${#2} ))
}
fail() { echo "  PIN   $1" >&2; }

SYA='    private void showYourApps() {'
LITERAL='0x[0-9A-Fa-f]{8}|Color\.(rgb|argb|parseColor)\('
APPLY='    private boolean applyYourAppsFilter('
DRAG='    private View.OnDragListener keepOrderDrag('
HELPERS=('    private void addYourAppsSections(' '    private TextView yourAppsSection(' \
         '    private static void showYourAppsSection(' '    private android.graphics.drawable.Drawable appsHeadBackground(' \
         '    private static android.graphics.drawable.Drawable appsSearchGlyph(' '    private void paintAppsChip(' \
         '    private static void recountYourAppsSections(')

# pins <ProfileActivity> <AppsTab> <GatePalette> -> 0 when every pin holds; 1 otherwise (each failure printed).
pins() {
  local p="$1" t="$2" g="$3" bad=0 sya apply drag body h kf az pw tw k line
  sya=$(method "$p" "$SYA"); apply=$(method "$p" "$APPLY"); drag=$(method "$p" "$DRAG")
  # P1
  if [[ "$sya" != *'textField("Search your apps")'* ]]; then fail "P1 control: showYourApps is gone"; bad=1
  else
    [[ "$sya" == *'menuScreen("Your apps"'* ]] && { fail "P1 showYourApps still draws menuScreen(\"Your apps\""; bad=1; }
    [ "$(count_of "$sya" 'AppsTab.TITLE')" = 1 ] || { fail "P1 showYourApps does not set AppsTab.TITLE exactly once"; bad=1; }
  fi
  # P2
  if [[ "$apply" != *'AppFilter.matches(terms, t.key)'* ]]; then fail "P2 control: applyYourAppsFilter is gone"; bad=1
  else
    [[ "$apply" == *'AppsTab.passes(filter, t.mode)'* ]] || { fail "P2 applyYourAppsFilter does not test AppsTab.passes"; bad=1; }
    [[ "$apply" == *'AppsTab.reorderable(t.kept, searching, filter)'* ]] \
      || { fail "P2 applyYourAppsFilter does not ask AppsTab.reorderable"; bad=1; }
    [[ "$apply" == *'AppFilter.reorderable('* ]] && { fail "P2 applyYourAppsFilter asks AppFilter.reorderable"; bad=1; }
  fi
  # P3
  if [[ "$drag" != *'ACTION_DRAG_LOCATION'* ]]; then fail "P3 control: keepOrderDrag is gone"; bad=1
  else
    [[ "$drag" == *'to = AppsTab.clampDrop(to, firstRow, lastKept);'* ]] || { fail "P3 keepOrderDrag does not clamp with AppsTab.clampDrop"; bad=1; }
    [[ "$drag" == *'to = Math.min(to, lastKept + 1)'* ]] && { fail "P3 keepOrderDrag clamps with Math.min alone"; bad=1; }
  fi
  # P4
  kf='KeepOrder.keptFirst(pkgs, keptNow)'; az='AppFilter.otherRowsAtoZ(pkgs, keptNow, otherLabels)'
  if [ "$(count_of "$sya" "$kf")" != 1 ] || [ "$(count_of "$sya" "$az")" != 1 ]; then
    fail "P4 showYourApps does not call keptFirst and otherRowsAtoZ once each"; bad=1
  else
    body=${sya%%"$az"*}
    [[ "$body" == *"$kf"* ]] || { fail "P4 otherRowsAtoZ runs before keptFirst"; bad=1; }
  fi
  # P5
  for k in INSTALLED:MODE_INSTALLED AUTO:MODE_AUTO ONDEMAND:MODE_ONDEMAND; do
    pw=$(sed -n "s/^    static final String ${k#*:} *= \"\\(.*\\)\";\$/\\1/p" "$p")
    tw=$(sed -n "s/^            case ${k%%:*}: return \"\\(.*\\)\"\\.equals(mode);\$/\\1/p" "$t")
    if [ -z "$pw" ] || [ "$pw" != "$tw" ]; then fail "P5 ${k#*:} is \"$pw\" but AppsTab tests \"$tw\""; bad=1; fi
  done
  # P6
  if ! grep -q '^    final int .*\bsubtle\b' "$g"; then fail "P6 control: GatePalette declares no subtle"; bad=1
  else
    body="$sya"$'\n'"$apply"
    for h in "${HELPERS[@]}"; do
      line=$(method "$p" "$h")
      [ -n "$line" ] || { fail "P6 control: the helper ${h# *} is gone"; bad=1; }
      body+=$'\n'"$line"
    done
    if [[ "$body" =~ $LITERAL ]]; then
      fail "P6 a colour literal in showYourApps, applyYourAppsFilter or a new helper"; bad=1
    fi
  fi
  # P7
  [[ "$sya" == *'chips[f.ordinal()].setText(AppsTab.chip(f, n[f.ordinal()]))'* ]] \
    || { fail "P7 the chips' text does not come from AppsTab.chip"; bad=1; }
  # P8
  [[ "$sya" == *'AlertDialog.Builder'* ]] && { fail "P8 an AlertDialog.Builder in showYourApps"; bad=1; }
  # P9
  k='appCount.setText(String.valueOf(pkgs.size()));'
  line=$'                ll.removeView(spin);\n'
  if [[ "$sya" != *"$line"*'                if (pkgs.isEmpty()) {'* ]]; then fail "P9 control: the empty-list branch is gone"; bad=1
  elif [ "$(count_of "$sya" "$k")" != 1 ]; then fail "P9 showYourApps does not set the title's app count exactly once"; bad=1
  else
    body=${sya#*"$line"}; body=${body%%'                if (pkgs.isEmpty()) {'*}
    [[ "$body" == *"$k"* ]] || { fail "P9 the title's app count is not set before the empty-list return"; bad=1; }
  fi
  # P10
  line=$(method "$p" '    private static void recountYourAppsSections(')
  body=$(method "$p" '    private void addYourAppsSections(')
  if [ -z "$line" ] || [ -z "$body" ]; then fail "P10 control: recountYourAppsSections or addYourAppsSections is gone"; bad=1
  else
    [[ "$line" == *'int[] under = AppsTab.sectionCounts(kinds);'* ]] \
      || { fail "P10 recountYourAppsSections does not count with AppsTab.sectionCounts"; bad=1; }
    [[ "$line" == *'t instanceof KeepRowTag && c.getVisibility() == View.VISIBLE ? AppsTab.SHOWN : AppsTab.OTHER;'* ]] \
      || { fail "P10 recountYourAppsSections does not count only the rows that show"; bad=1; }
    [ "$(count_of "$apply" 'recountYourAppsSections(list);')" = 1 ] \
      || { fail "P10 applyYourAppsFilter does not recount the headers once"; bad=1; }
    k=$'                        list.addView(dragged, to);\n                        recountYourAppsSections(list);'
    [[ "$drag" == *"$k"* ]] || { fail "P10 keepOrderDrag does not recount the headers after it moves a row"; bad=1; }
    [[ "$body" == *'        if (list.getChildCount() > 0) list.addView(yourAppsSection(AppsTab.KEPT, true), 0);'* ]] \
      || { fail "P10 addYourAppsSections does not always put the Kept header first"; bad=1; }
  fi
  # P11
  line=$(method "$p" '    private static int keepRowMoveTarget(')
  body=$(method "$p" '    private boolean moveKeepRow(')
  h=$(method "$p" '    private static boolean keepRowCanMove(')
  if [ -z "$line" ] || [ -z "$body" ] || [ -z "$h" ]; then
    fail "P11 control: keepRowMoveTarget, moveKeepRow or keepRowCanMove is gone"; bad=1
  else
    [[ "$h" == *'        return keepRowMoveTarget(row, d) >= 0;'* ]] \
      || { fail "P11 keepRowCanMove does not ask keepRowMoveTarget"; bad=1; }
    [[ "$line" == *'kinds[i] = t instanceof SectionTag ? AppsTab.HEADER'* ]] \
      || { fail "P11 keepRowMoveTarget does not mark the section headers"; bad=1; }
    [[ "$line" == *'        return AppsTab.moveTarget(kinds, list.indexOfChild(row), d);'* ]] \
      || { fail "P11 keepRowMoveTarget does not ask AppsTab.moveTarget"; bad=1; }
    k=$'        list.removeView(bottom);\n        list.addView(bottom, lo);\n        list.removeView(top);\n        list.addView(top, hi);\n        if (list instanceof LinearLayout) recountYourAppsSections((LinearLayout) list);\n        writeKeepOrder(list);'
    [[ "$body" == *'        int to = keepRowMoveTarget(row, d);'* ]] \
      || { fail "P11 moveKeepRow does not move to keepRowMoveTarget's row"; bad=1; }
    [[ "$body" == *"$k"* ]] || { fail "P11 moveKeepRow does not trade the two rows, recount and write the order"; bad=1; }
  fi
  return "$bad"
}

# suite <AppsTab> <AppFilter> <ProfileActivity> <GatePalette> -> 0 pass; 1 a case or a pin failed; 3 no compile.
suite() {
  local rc bad=0
  pins "$3" "$1" "$4" || bad=1
  bash "$RUN" "$1" "$2"; rc=$?
  [ "$rc" = 0 ] || { [ "$rc" = 3 ] && return 3; bad=1; }
  if [ "$bad" = 0 ]; then echo "  pins P1-P11 hold"; return 0; fi
  return 1
}

echo "== $TAB (+ pins in $(basename "$PRO"))"
suite "$TAB" "$FIL" "$PRO" "$PAL" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by the check it names; a mutant that does not apply or compile is a failure)"
# mut <label> <which: T|P> <perl-expr> <check|SURVIVES>   (T = AppsTab.java, P = ProfileActivity.java)
mut() {
  local label="$1" which="$2" expr="$3" want="$4" d t m out rc tab="$TAB" pro="$PRO"
  d=$(mktemp -d -p "$W")
  case "$which" in T) t="$TAB" ;; P) t="$PRO" ;; esac
  m="$d/$(basename "$t")"
  if ! perl -0pe "$expr" "$t" > "$m"; then echo "  ERROR     $label -- perl failed"; return 1; fi
  if [ ! -s "$m" ] || cmp -s "$t" "$m"; then echo "  INERT     $label -- the mutation changed nothing"; return 1; fi
  case "$which" in T) tab="$m" ;; P) pro="$m" ;; esac
  out=$(suite "$tab" "$FIL" "$pro" "$PAL" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$want" = SURVIVES ]; then
    [ "$rc" = 0 ] && { echo "  survived  $label (as it must)"; return 0; }
    echo "  CONVICTED $label -- a comment-only change must not fail the suite (rc=$rc)"; return 1
  fi
  case "$rc" in
    0) echo "  SURVIVED  $label"; return 1 ;;
    1) ;;
    *) echo "  BROKEN    $label -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
  if [[ "$out" != *"$want"* ]]; then
    echo "  MISCREDITED $label -- failed, but not on \"$want\""; return 1
  fi
  echo "  convicted $label (by $want)"; return 0
}
fails=0
mut "M1 passes ignores the filter"          T 's/        switch \(f\) \{/        if (true) return true;\n        switch (f) {/' "FAIL C1 passes(INSTALLED" || fails=$((fails+1))
mut "M2 ONDEMAND tests \"auto\""            T 's/case ONDEMAND: return "ondemand"\.equals\(mode\);/case ONDEMAND: return "auto".equals(mode);/' "FAIL C1 passes(ONDEMAND" || fails=$((fails+1))
mut "M3 an unknown word is out of All"      T 's/n\[Filter\.ALL\.ordinal\(\)\] = rows\.size\(\);/n[Filter.ALL.ordinal()] = 0;\n        for (String p : rows) { String w = modes == null ? null : modes.get(p); if (w == null || w.equals("installed") || w.equals("auto") || w.equals("ondemand")) n[Filter.ALL.ordinal()]++; }/' "FAIL C2 counts by ordinal" || fails=$((fails+1))
mut "M4 the header joins with \" - \""      T 's/return word \+ " \\u00b7 " \+ n;/return word + " - " + n;/' "FAIL C3 the Kept header" || fails=$((fails+1))
mut "M5 reorderable ignores the filter"     T 's/return AppFilter\.reorderable\(kept, searching\) && f == Filter\.ALL;/return AppFilter.reorderable(kept, searching);/' "FAIL C4 kept under the" || fails=$((fails+1))
mut "M6 clampDrop without its max"          T 's/return Math\.max\(firstRow, Math\.min\(to, lastKept \+ 1\)\);/return Math.min(to, lastKept + 1);/' "FAIL C5 above the Kept header" || fails=$((fails+1))
mut "M7 back to AppFilter.reorderable"      P 's/AppsTab\.reorderable\(t\.kept, searching, filter\)/AppFilter.reorderable(t.kept, searching)/' "PIN   P2" || fails=$((fails+1))
mut "M8 the Math.min clamp alone"           P 's/to = AppsTab\.clampDrop\(to, firstRow, lastKept\);/to = Math.min(to, lastKept + 1);/' "PIN   P3" || fails=$((fails+1))
mut "M9 keptFirst removed"                  P 's/java\.util\.List<String> sorted = KeepOrder\.keptFirst\(pkgs, keptNow\);/java.util.List<String> sorted = new java.util.ArrayList<>(pkgs);/' "PIN   P4" || fails=$((fails+1))
mut "M10 a colour literal in showYourApps"  P 's/(        head\.setPadding\(dp\(16\), dp\(30\), dp\(16\), dp\(10\)\);\n)/$1        head.setBackgroundColor(0xFF8FA0AE);\n/' "PIN   P6" || fails=$((fails+1))
mut "M11 the count only for a full list"   P 's/(                appCount\.setText\(String\.valueOf\(pkgs\.size\(\)\)\);\n)(                if \(pkgs\.isEmpty\(\)\) \{\n(?:.*\n)*?                \}\n)/$2$1/' "PIN   P9" || fails=$((fails+1))
mut "M12 a drag never recounts the headers" P 's/(                        list\.addView\(dragged, to\);\n)                        recountYourAppsSections\(list\);[^\n]*\n/$1/' "PIN   P10" || fails=$((fails+1))
mut "M13 a hidden row counts under a header" T 's/else if \(k == SHOWN && h >= 0\) n\[h\]\+\+;/else if (k != HEADER \&\& h >= 0) n[h]++;/' "FAIL C6 a hidden row" || fails=$((fails+1))
mut "M14 Kept only when the first row is kept" P 's/        if \(list\.getChildCount\(\) > 0\) list\.addView\(yourAppsSection\(AppsTab\.KEPT, true\), 0\);/        if (list.getChildCount() > 0 \&\& list.getChildAt(0).getTag() instanceof KeepRowTag\n                \&\& ((KeepRowTag) list.getChildAt(0).getTag()).kept)\n            list.addView(yourAppsSection(AppsTab.KEPT, true), 0);/' "PIN   P10" || fails=$((fails+1))
mut "M15 moveTarget stops at a header"      T 's/        while \(i >= 0 && i < kinds\.length && kinds\[i\] == HEADER\) i \+= d;\n//' "FAIL C7 B moves up past the Off header" || fails=$((fails+1))
mut "M16 moveTarget takes any row"          T 's/return i >= 0 && i < kinds\.length && kinds\[i\] == KEPT_ROW \? i : -1;/return i >= 0 \&\& i < kinds.length \&\& kinds[i] != HEADER ? i : -1;/' "FAIL C7 B cannot move down onto the Off row C" || fails=$((fails+1))
mut "M17 headers not marked as headers"     P 's/kinds\[i\] = t instanceof SectionTag \? AppsTab\.HEADER\n(\s+: t instanceof KeepRowTag && \(\(KeepRowTag\) t\)\.kept \? AppsTab\.KEPT_ROW)/kinds[i] = t instanceof SectionTag ? AppsTab.OTHER\n$1/' "PIN   P11" || fails=$((fails+1))
mut "M18 a Move slides instead of trading"  P 's/        list\.removeView\(bottom\);\n        list\.addView\(bottom, lo\);\n        list\.removeView\(top\);\n        list\.addView\(top, hi\);\n/        list.removeView(row);\n        list.addView(row, to);\n/' "PIN   P11" || fails=$((fails+1))
mut "a comment-only change"                 T 's/one filter chip per keep mode with its count/one filter chip for each keep mode, with its count/' SURVIVES || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted, and the comment mutant survived" \
  || { echo "== $fails mutation(s) not as required"; exit 1; }
