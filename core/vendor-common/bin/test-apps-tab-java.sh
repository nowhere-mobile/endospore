#!/usr/bin/env bash
# test-apps-tab-java.sh [--mutate] -- NWP-20261213-03: the Apps tab's list and its fixed header, run under javac.
#
# WHY. docs/product-decisions.md, 2026-11-20 ("DECIDED: the Profile app is redesigned with four tabs (Session, Apps,
# Data, Settings) and its launcher icon becomes P3, the Doorway"), its Apps bullet: the header stays put -- the title
# with the app count, the search, and one filter chip per keep mode with its count (All, Installed, Auto, On-demand,
# Off); the list keeps the KEEP ORDER; a search or a filter pauses the drag. Chester, 2026-11-20, on about 100 apps:
# "still draggable right (to order in which way auto sweep picks)". NWP-20261229-01: docs/product-decisions.md,
# 2026-12-10 ("DECIDED: Your apps lists its apps in four groups by keep mode -- Installed, Auto (in the Auto sweep's
# order), On-demand, Off"), which supersedes the one "Kept" list: four groups, each under its chip's word and only when
# it has apps; Auto in the KEEP ORDER (the sweep's order), Installed and On-demand in their relative KEEP ORDER, Off A to
# Z; a drag or a Move stays in its group (Chester, 2026-12-10: "Yes, within group").
#
# WHAT RUNS. core/chooser/src/com/nowhere/chooser/AppsTab.java and AppFilter.java (pure Java) are compiled AS THEY
# STAND with core/chooser/tests/apps-tab/AppsTabCases.java, and the cases run:
#   C1 passes() for every filter and mode, null (Off) and an unknown word; the chip and title words; the groups'
#      order (Installed, Auto, On-demand, Off) and each group's header word equal to its chip's word
#   C2 counts() on a mixed list with an unknown word (All only) and a row missing from the modes (Off)
#   C3 "All 100" and the four headers "Installed · 3", "Auto · 12", "On-demand · 4", "Off · 7", byte for byte
#   C4 reorderable() is false under a search, under any filter but All, and on an Off row
#   C5 clampDrop(to, lo, hi) keeps an insertion index in [lo, hi]: inside a group, after its last row, from the next
#      group, and from above its header
#   C6 sectionCounts() counts the rows shown under each header as the list stands; a header with none counts 0 (RF-002)
#   C7 moveTarget() never steps over a header: the neighbour must be a kept row of the same group; an Off row, a
#      header, a row of another group or the list's end refuses
#   C8 groupOf() for each mode word, null (Off) and an unknown word (Installed); each Group's stored mode word, which
#      groupOf maps back to that Group (RF-001: the order write checks each line against it when it lands)
#   C9 ordered() on a mixed keep list: the four groups in order, Auto equal to the keep order filtered to auto (the
#      sweep's order), Installed and On-demand in relative keep order, Off A to Z by label, no row added or lost
#   C10 an empty group has no row to put a header before, and a header with no row shown counts 0
#   C11 groupSpan() and clampDrop() keep a drop inside the dragged row's group
# and, RF-002, ProfileActivity's relayYourApps and applyYourAppsRelay are lifted out AS THEY STAND by
# core/chooser/tests/apps-tab/run-relay.sh into RelayCases.java (one stub type, stub/android/content/Context.java), with
# a queue for the KEEP_ROW_WRITES thread and one for the UI thread that each case runs step by step:
#   R0 both methods are in ProfileActivity.java
#   R1 two drained mode changes (Installed to Auto, then to On-demand) whose first read is applied after the second
#      request: the list shows On-demand, the older read is never applied, and no re-lay is owed after
#   R2 two requests queued before either read: applied once, with the newest mode
#   R3 one drained mode change re-lays the list once
#   R4 an order write made after the read was queued holds the re-lay back until the landed write asks again (RF-001)
#   R5 a re-lay for a list no longer on screen is not applied
# WHAT IS PINNED (ProfileActivity cannot be compiled off the build host; each check has a control that must match):
#   P1 showYourApps has no menuScreen("Your apps" and exactly one AppsTab.TITLE
#   P2 applyYourAppsFilter calls AppsTab.passes and AppsTab.reorderable, and no AppFilter.reorderable(
#   P3 keepOrderDrag clamps with AppsTab.clampDrop by the dragged row's group span (AppsTab.groupSpan), and no
#      kept-block clamp (lastKept) is left
#   P4 showYourApps reads the modes once under APPKEEP_LOCK and lists AppsTab.ordered once (its only other call is the
#      list's re-lay, P14); it no longer calls
#      KeepOrder.keptFirst or AppFilter.otherRowsAtoZ itself
#   P5 ProfileActivity's MODE_INSTALLED, MODE_AUTO and MODE_ONDEMAND are the words AppsTab.passes tests
#   P6 no colour literal (an 8-digit 0x, Color.rgb/argb/parseColor) in showYourApps, applyYourAppsFilter or the new
#      helpers (control: GatePalette declares subtle)
#   P7 the chips' text comes from AppsTab.chip
#   P8 no AlertDialog.Builder in showYourApps
#   P9 the title's app count is set once, when the rows land and BEFORE the empty-list return, so an empty list
#      reads 0 and not a blank (control: the empty-list branch is there)
#   P10 the section headers are recounted from the list as it stands (recountYourAppsSections, through
#      AppsTab.sectionCounts) after each filter pass and after each move of a drag, and addYourAppsSections puts one
#      header, of the row's group, before each group's first row (RF-002)
#   P11 Move up / Move down ask AppsTab.moveTarget with the headers marked as headers and each row's group, and a move
#      trades the two rows' places, leaves every header where it is, recounts the headers and writes its group's order
#   P12 writeKeepOrder passes only the rows of its group to StoreInstaller.reorderKeepLinesWithin, and a drag's end
#      writes the dragged row's group
#   P13 no header reads AppsTab.KEPT (control: a header's text is its group's word)
#   P14 a drained keep-mode change re-lays the list (onRowChange's MODE_PENDING.get() == 0 branch calls
#      relayYourApps, and the list's re-lay lays out AppsTab.ordered's order from the stored modes). RF-001: relayYourApps
#      reads the modes on KEEP_ROW_WRITES under APPKEEP_LOCK, so behind every queued order write; applyYourAppsRelay
#      applies it only while owed, when no later order write was made and (RF-002) when it is the newest request
#      (yourAppsRelays); and a write that lands re-asks an owed re-lay
#   P15 keepRowPosition counts within the row's group
# NWP-20261229-01 REWROTE C1, C3, C5, C7, P3, P4, P10 and P11 to the four-group rule: the one "Kept" header is gone,
# clampDrop's third argument is the inclusive insertion limit, and a header is a group boundary that Move up / Move
# down never step over (it was stepped over under RF-003).
# --mutate breaks a COPY of a source and requires the suite to fail on the named check (M1-M33); a comment-only mutant
# must SURVIVE, so the suite is shown not to fail on any change at all.
#
# IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below. The
# version is printed first so the log proves which compiler ran. Every temp is under one root, removed on exit.
#
# What this does NOT prove: the device run (a profile with apps in all four modes shows the four groups in order, a drag
# reorders inside one group, and the next Auto sweep installs the Auto apps in the order the Auto group shows) stays on
# the backlog row.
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
RELAY="$root/core/chooser/tests/apps-tab/run-relay.sh" # RelayCases.java + stub/android/content/Context.java beside it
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

for f in "$TAB" "$FIL" "$PRO" "$PAL" "$RUN" "$RELAY"; do [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 1; }; done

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
    [[ "$drag" == *'int[] span = AppsTab.groupSpan(groupOfOthers, yourAppsGroupOf(dragged.getTag()));'* ]] \
      || { fail "P3 keepOrderDrag does not take the dragged row's group span"; bad=1; }
    [[ "$drag" == *'to = span[0] < 0 ? list.indexOfChild(dragged) : AppsTab.clampDrop(to, span[0], span[1] + 1);'* ]] \
      || { fail "P3 keepOrderDrag does not clamp with AppsTab.clampDrop by the group span"; bad=1; }
    [[ "$drag" == *'groupOfOthers[others] = yourAppsGroupOf(c.getTag());'* ]] \
      || { fail "P3 keepOrderDrag does not mark each other child's group"; bad=1; }
    [[ "$drag" == *'lastKept'* ]] && { fail "P3 keepOrderDrag still clamps to the kept block"; bad=1; }
  fi
  # P4
  kf=$'                synchronized (StoreInstaller.APPKEEP_LOCK) {\n                    rowModes.putAll(readAppModes());'
  az='AppsTab.ordered(pkgs, new java.util.ArrayList<>(rowModes.keySet()), rowModes, rowLabels);'
  if [[ "$sya" != *"$kf"* ]]; then fail "P4 control: showYourApps does not read the modes under APPKEEP_LOCK"; bad=1
  else
    # twice in all: the list build here, and the list's re-lay after a drained keep-mode change (P14)
    [ "$(count_of "$sya" 'AppsTab.ordered(')" = 2 ] && [ "$(count_of "$sya" "$az")" = 1 ] \
      || { fail "P4 showYourApps does not list AppsTab.ordered once"; bad=1; }
    [ "$(count_of "$sya" 'rowModes.putAll(readAppModes())')" = 1 ] && [[ "$sya" != *'readAppKeep()'* ]] \
      || { fail "P4 the list thread reads the keep-set more than once"; bad=1; }
    [[ "$sya" == *'KeepOrder.keptFirst('* ]] && { fail "P4 showYourApps still calls KeepOrder.keptFirst"; bad=1; }
    [[ "$sya" == *'AppFilter.otherRowsAtoZ('* ]] && { fail "P4 showYourApps still calls AppFilter.otherRowsAtoZ"; bad=1; }
    body=${sya%%"$az"*}
    [[ "$body" == *'for (String p : pkgs) rowLabels.put(p, String.valueOf(keptLabel(p)));'* ]] \
      || { fail "P4 not every row's label is read on the list thread before AppsTab.ordered"; bad=1; }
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
    k=$'            if (g != last) {\n                list.addView(yourAppsSection(g), at++);\n                last = g;\n            }'
    [[ "$body" == *"$k"* ]] || { fail "P10 addYourAppsSections does not put one header before each group's first row"; bad=1; }
    [[ "$body" == *'            AppsTab.Group g = AppsTab.groupOf(modes.get(p));'* ]] \
      || { fail "P10 addYourAppsSections does not take each row's group from the stored modes"; bad=1; }
    [[ "$body" == *'            if (t instanceof SectionTag) list.removeViewAt(i);'* ]] \
      || { fail "P10 addYourAppsSections does not drop the old headers"; bad=1; }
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
    [[ "$line" == *'            groups[i] = yourAppsGroupOf(t);'* ]] \
      || { fail "P11 keepRowMoveTarget does not mark each child's group"; bad=1; }
    [[ "$line" == *'        return AppsTab.moveTarget(kinds, groups, list.indexOfChild(row), d);'* ]] \
      || { fail "P11 keepRowMoveTarget does not ask AppsTab.moveTarget"; bad=1; }
    k=$'        list.removeView(bottom);\n        list.addView(bottom, lo);\n        list.removeView(top);\n        list.addView(top, hi);\n        if (list instanceof LinearLayout) recountYourAppsSections((LinearLayout) list);\n        writeKeepOrder(list, ((KeepRowTag) row.getTag()).group);'
    [[ "$body" == *'        int to = keepRowMoveTarget(row, d);'* ]] \
      || { fail "P11 moveKeepRow does not move to keepRowMoveTarget's row"; bad=1; }
    [[ "$body" == *"$k"* ]] || { fail "P11 moveKeepRow does not trade the two rows, recount and write the order"; bad=1; }
  fi
  # P12
  line=$(method "$p" '    private void writeKeepOrder(')
  if [ -z "$line" ]; then fail "P12 control: writeKeepOrder is gone"; bad=1
  else
    [[ "$line" == *'            if (t instanceof KeepRowTag && ((KeepRowTag) t).group == group) order.add(((KeepRowTag) t).pkg);'* ]] \
      || { fail "P12 writeKeepOrder does not pass only its group's rows"; bad=1; }
    [[ "$line" == *'        final String mode = group.mode;'* \
       && "$line" == *'            if (StoreInstaller.reorderKeepLinesWithin(app, order, mode)) {'* ]] \
      || { fail "P12 writeKeepOrder does not write through StoreInstaller.reorderKeepLinesWithin"; bad=1; }
    [[ "$line" == *'StoreInstaller.reorderKeepLines(app'* ]] && { fail "P12 writeKeepOrder still writes the whole order"; bad=1; }
    k=$'                    dragged.setAlpha(1f);\n                    writeKeepOrder(list, ((KeepRowTag) dragged.getTag()).group);'
    [[ "$drag" == *"$k"* ]] || { fail "P12 a drag's end does not write the dragged row's group"; bad=1; }
  fi
  # P13
  if [[ "$(method "$p" '    private TextView yourAppsSection(')" != *'        h.setText(group.word);'* ]]; then
    fail "P13 control: a header's text is not its group's word"; bad=1
  elif grep -qE 'AppsTab\.KEPT([^_A-Za-z0-9]|$)' "$p"; then fail "P13 a header reads AppsTab.KEPT"; bad=1
  fi
  # P14
  k='                final Runnable onRowChange = () -> {'
  if [[ "$sya" != *"$k"* ]]; then fail "P14 control: onRowChange is gone"; bad=1
  else
    body=${sya#*"$k"}; body=${body%%$'\n                };'*}
    [[ "$body" == *'                    if (MODE_PENDING.get() == 0) relayYourApps(list);'* ]] \
      || { fail "P14 a drained keep-mode change does not re-lay the list"; bad=1; }
    k=$'                yourAppsRelay = modes -> {\n                    java.util.List<String> keepOrder = new java.util.ArrayList<>(modes.keySet());\n                    addYourAppsSections(list, AppsTab.ordered(pkgs, keepOrder, modes, rowLabels), modes);'
    [[ "$sya" == *"$k"* ]] || { fail "P14 the list's re-lay does not lay out AppsTab.ordered from the stored modes"; bad=1; }
    line=$(method "$p" '    private void relayYourApps(')
    k=$'        KEEP_ROW_WRITES.execute(() -> {\n            final java.util.LinkedHashMap<String, String> modes;\n            synchronized (StoreInstaller.APPKEEP_LOCK) {\n                modes = readAppModesIn(app.getFilesDir());\n            }\n            runOnUiThread(() -> applyYourAppsRelay(list, relay, write, modes));'
    [[ "$line" == *$'        yourAppsRelayOwed = true;\n        final int relay = ++yourAppsRelays;'* && "$line" == *"$k"* ]] \
      || { fail "P14 relayYourApps does not read the stored modes behind the queued order writes"; bad=1; }
    line=$(method "$p" '    private void applyYourAppsRelay(')
    [[ "$line" == *'        if (!yourAppsRelayOwed || relay != yourAppsRelays || list != yourAppsRelayList || write != keepOrderWrites) return;'* \
       && "$line" == *$'        yourAppsRelayOwed = false;\n        yourAppsRelay.accept(modes);'* ]] \
      || { fail "P14 applyYourAppsRelay applies a re-lay that a later order write made stale"; bad=1; }
    line=$(method "$p" '    private void writeKeepOrder(')
    k=$'                    if (!yourAppsRelayOwed || write != keepOrderWrites || list != yourAppsRelayList) return;\n                    relayYourApps(yourAppsRelayList);'
    [[ "$line" == *"$k"* ]] || { fail "P14 a landed order write does not re-ask an owed re-lay"; bad=1; }
  fi
  # P15
  line=$(method "$p" '    private static String keepRowPosition(')
  if [[ "$line" != *'return "Position " + n + " of " + m;'* ]]; then fail "P15 control: keepRowPosition is gone"; bad=1
  else
    [[ "$line" == *'        final AppsTab.Group g = ((KeepRowTag) row.getTag()).group;'* \
       && "$line" == *' || ((KeepRowTag) t).group != g) continue;'* ]] \
      || { fail "P15 keepRowPosition does not count within the row's group"; bad=1; }
  fi
  return "$bad"
}

# suite <AppsTab> <AppFilter> <ProfileActivity> <GatePalette> -> 0 pass; 1 a case or a pin failed; 3 no compile.
suite() {
  local rc bad=0
  pins "$3" "$1" "$4" || bad=1
  bash "$RUN" "$1" "$2"; rc=$?
  [ "$rc" = 0 ] || { [ "$rc" = 3 ] && return 3; bad=1; }
  bash "$RELAY" "$3"; rc=$?
  [ "$rc" = 0 ] || { [ "$rc" = 3 ] && return 3; bad=1; }
  if [ "$bad" = 0 ]; then echo "  pins P1-P15 hold"; return 0; fi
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
mut "M4 the header joins with \" - \""      T 's/return word \+ " \\u00b7 " \+ n;/return word + " - " + n;/' "FAIL C3 the Installed header" || fails=$((fails+1))
mut "M5 reorderable ignores the filter"     T 's/return AppFilter\.reorderable\(kept, searching\) && f == Filter\.ALL;/return AppFilter.reorderable(kept, searching);/' "FAIL C4 kept under the" || fails=$((fails+1))
mut "M6 clampDrop without its max"          T 's/return Math\.max\(lo, Math\.min\(to, hi\)\);/return Math.min(to, hi);/' "FAIL C5 above the group's header" || fails=$((fails+1))
mut "M7 back to AppFilter.reorderable"      P 's/AppsTab\.reorderable\(t\.kept, searching, filter\)/AppFilter.reorderable(t.kept, searching)/' "PIN   P2" || fails=$((fails+1))
mut "M8 the clamp back to the kept block"   P 's/AppsTab\.clampDrop\(to, span\[0\], span\[1\] \+ 1\);/AppsTab.clampDrop(to, 1, others);/' "PIN   P3" || fails=$((fails+1))
mut "M9 AppsTab.ordered removed"            P 's/AppsTab\.ordered\(pkgs, new java\.util\.ArrayList<>\(rowModes\.keySet\(\)\), rowModes, rowLabels\);/new java.util.ArrayList<>(pkgs);/' "PIN   P4" || fails=$((fails+1))
mut "M10 a colour literal in showYourApps"  P 's/(        head\.setPadding\(dp\(16\), dp\(30\), dp\(16\), dp\(10\)\);\n)/$1        head.setBackgroundColor(0xFF8FA0AE);\n/' "PIN   P6" || fails=$((fails+1))
mut "M11 the count only for a full list"   P 's/(                appCount\.setText\(String\.valueOf\(pkgs\.size\(\)\)\);\n)(                if \(pkgs\.isEmpty\(\)\) \{\n(?:.*\n)*?                \}\n)/$2$1/' "PIN   P9" || fails=$((fails+1))
mut "M12 a drag never recounts the headers" P 's/(                        list\.addView\(dragged, to\);\n)                        recountYourAppsSections\(list\);[^\n]*\n/$1/' "PIN   P10" || fails=$((fails+1))
mut "M13 a hidden row counts under a header" T 's/else if \(k == SHOWN && h >= 0\) n\[h\]\+\+;/else if (k != HEADER \&\& h >= 0) n[h]++;/' "FAIL C6 a hidden row" || fails=$((fails+1))
mut "M14 writeKeepOrder passes every row"  P 's/if \(t instanceof KeepRowTag && \(\(KeepRowTag\) t\)\.group == group\) order\.add/if (t instanceof KeepRowTag) order.add/' "PIN   P12" || fails=$((fails+1))
mut "M15 moveTarget steps over a header again" T 's/(        int i = from \+ d;\n)/$1        while (i >= 0 \&\& i < kinds.length \&\& kinds[i] == HEADER) i += d;\n/' "FAIL C7 a header is a boundary even between two rows of one group" || fails=$((fails+1))
mut "M16 moveTarget ignores the group"      T 's/ && kinds\[i\] == KEPT_ROW && groups\[i\] == groups\[from\] \? i : -1;/ \&\& kinds[i] == KEPT_ROW ? i : -1;/' "FAIL C7 two kept neighbours of different groups do not trade" || fails=$((fails+1))
mut "M17 headers not marked as headers"     P 's/kinds\[i\] = t instanceof SectionTag \? AppsTab\.HEADER\n(\s+: t instanceof KeepRowTag && \(\(KeepRowTag\) t\)\.kept \? AppsTab\.KEPT_ROW)/kinds[i] = t instanceof SectionTag ? AppsTab.OTHER\n$1/' "PIN   P11" || fails=$((fails+1))
mut "M18 a Move slides instead of trading"  P 's/        list\.removeView\(bottom\);\n        list\.addView\(bottom, lo\);\n        list\.removeView\(top\);\n        list\.addView\(top, hi\);\n/        list.removeView(row);\n        list.addView(row, to);\n/' "PIN   P11" || fails=$((fails+1))
mut "M19 ordered puts Off before On-demand" T 's/for \(Group g : all\) \{\n            if \(g == Group\.OFF\)/for (Group g : new Group[] { Group.INSTALLED, Group.AUTO, Group.OFF, Group.ONDEMAND }) {\n            if (g == Group.OFF)/' "FAIL C9 the four groups in order" || fails=$((fails+1))
mut "M20 Auto sorted A to Z"                T 's/            else out\.addAll\(by\.get\(g\.ordinal\(\)\)\);/            else out.addAll(g == Group.AUTO ? AppFilter.otherRowsAtoZ(by.get(g.ordinal()), Collections.<String>emptySet(), labels) : by.get(g.ordinal()));/' "FAIL C9 Auto is the keep order filtered to auto" || fails=$((fails+1))
mut "M21 an unknown mode word dropped"      T 's/(\n(\s+)Group g = groupOf\(modes == null \? null : modes\.get\(p\)\);\n)/$1$2if (modes != null \&\& modes.get(p) != null \&\& !java.util.Arrays.asList("installed", "auto", "ondemand").contains(modes.get(p))) continue;\n/g' "FAIL C9 no row added or lost" || fails=$((fails+1))
mut "M22 the relayout call removed"         P 's/                    if \(MODE_PENDING\.get\(\) == 0\) relayYourApps\(list\);\n//' "PIN   P14" || fails=$((fails+1))
mut "M23 the position counts every group"   P 's/ \|\| \(\(KeepRowTag\) t\)\.group != g\) continue;/) continue;/' "PIN   P15" || fails=$((fails+1))
mut "M24 the write back to the whole order" P 's/StoreInstaller\.reorderKeepLinesWithin\(app, order, mode\)/StoreInstaller.reorderKeepLines(app, order)/' "PIN   P12" || fails=$((fails+1))
mut "M25 the Kept header is back"           P 's/(        int at = 0;\n)/$1        list.addView(yourAppsSection(AppsTab.Group.INSTALLED), 0); String w = AppsTab.KEPT;\n/' "PIN   P13" || fails=$((fails+1))
mut "M26 groupSpan ends at its first row"   T 's/            last = i;\n/            if (last < 0) last = i;\n/' "FAIL C11 the Auto span" || fails=$((fails+1))
mut "M27 groupOf drops an unknown word to Off" T 's/            default: return Group\.INSTALLED;/            default: return Group.OFF;/' "FAIL C8 groupOf an unknown word is Installed" || fails=$((fails+1))
mut "M28 groupSpan spans a header's mark"    T 's/        if \(group < 0\) return new int\[\] \{ first, last \};\n//' "FAIL C11 no group (a header's mark) spans nothing" || fails=$((fails+1))
mut "M29 the re-lay read on the UI thread"  P 's/        KEEP_ROW_WRITES\.execute\(\(\) -> \{\n(            final java\.util\.LinkedHashMap<String, String> modes;\n)/        runOnUiThread(() -> {\n$1/' "PIN   P14" || fails=$((fails+1))
mut "M30 a stale re-lay applied after a later write" P 's/ \|\| list != yourAppsRelayList \|\| write != keepOrderWrites\) return;\n        yourAppsRelayOwed = false;/ || list != yourAppsRelayList) return;\n        yourAppsRelayOwed = false;/' "FAIL R4 a later order write holds the re-lay back" || fails=$((fails+1))
mut "M31 a landed write never re-asks the re-lay" P 's/                    relayYourApps\(yourAppsRelayList\);\n//' "PIN   P14" || fails=$((fails+1))
mut "M32 the group lost its mode word"      T 's/        AUTO\(Filter\.AUTO, "auto"\),/        AUTO(Filter.AUTO, "installed"),/' "FAIL C8 Auto's mode word" || fails=$((fails+1))
mut "M33 an older re-lay clears a newer one's debt" P 's/        if \(!yourAppsRelayOwed \|\| relay != yourAppsRelays \|\| /        if (!yourAppsRelayOwed || /' "FAIL R1 two mode refreshes" || fails=$((fails+1))
mut "a comment-only change"                 T 's/one filter chip per keep mode with its count/one filter chip for each keep mode, with its count/' SURVIVES || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted, and the comment mutant survived" \
  || { echo "== $fails mutation(s) not as required"; exit 1; }
