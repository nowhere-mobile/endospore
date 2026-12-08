#!/usr/bin/env bash
# test-gate-notice-sheets-java.sh [--mutate] -- the gate's Repair SIM bindings ask, OTA notes and lost-credit notice on
# the shared bottom sheet, run under javac (NWP-20261206-17; docs/backlog.md, "Popups are plain dialogs: the choice
# pickers and the confirmations move to one bottom-sheet design", slice 3).
#
# WHY THIS IS COMMITTED. The three were plain AlertDialogs with an OK or a Cancel button. GateNoticeSheets models them in
# design A with today's words: the Repair ask is routine, "Repair" green and "Not now" outlined; the OTA notes and the
# lost-credit notice are routine with one "Got it". GateNoticeSheets, BindingsRepair and PopupSheet are pure java.util and
# are compiled here with their cases (C1-C6). Source pins (comments stripped) hold what the cases cannot:
#   S1 showOtaNotes, refreshCreditLostNotice and confirmRepairBindings hold no AlertDialog.Builder;
#   S2 confirmRepairBindings reads owned before the sheet, its action is slot 0 and slot 1 ("Not now") is null;
#   S3 showOtaNotes passes view.title and view.body to the sheet;
#   S4 refreshCreditLostNotice shows a HELD sheet (Back and a touch outside do not close it: NWP-20261013-20 clears the
#      notice only after it is seen) whose slot-0 action is the clear, and the file clears it from that one place;
#   S5 SheetDialog.show holds the sheet only when held: setCancelable(false) and setCanceledOnTouchOutside(false), else
#      today's setCanceledOnTouchOutside(true); confirmHeld passes held, confirm and picker do not. The file sets
#      setCanceledOnTouchOutside five times: the two branches, slot()'s own true (NWP-20261206-05's slot sheet is
#      shown through window(), not show()), and the live sheet's progress() false and confirm() true; it sets
#      setCancelable three times: the held branch and the live sheet's two (NWP-20261208-28).
#   S6 ChooserActivity holds no Toast token (NWP-20261225-16; docs/product-decisions.md, 2026-12-03: the chooser's
#      toasts go): a failure, a consequence or a dead end is a sheet that stays until dismissed, an echo is removed;
#   S7 noticeSheet, lifted into a javac harness with SheetDialog stubbed: null or empty words, a finishing or a
#      destroyed gate show nothing; otherwise one SheetDialog.confirm(this, ...) with the tone passed through, the words
#      as the title, no context, no lines, one green "Got it", no actions and no link, and no PopupSheet violation;
#   S8 each failure (kind 1) calls noticeSheet(PopupSheet.Tone.WARNING, <the toast's words>) where the toast was, and
#      keeps what followed it (onChanged, the switch's revert, the read-back);
#   S9 Repair SIM bindings: REPAIRED and REPLACED (bind again) are a ROUTINE sheet; CLEAN is what the reloaded SIM
#      lines show, so it has none (kind 2 or 3 by outcome);
#   S10 the echoes (kind 3) show nothing and keep their navigation: the "mine" mark, "Store saved" twice, "Wi-Fi
#      connected", and a Mobile data read that confirms the tap;
#   S11 the Developer options dead end (kind 4) is a ROUTINE sheet, "Open Settings" green runs standDownForOwner() and
#      "Not now" outlined does nothing; the failure branch no longer stands down at once.
# Mutant X4 changes creditLost alone: otaNotes and creditLost share one builder, so creditLost gets its own "OK" body.
# Mutant X9 also runs core/chooser/test-popup-rules.sh on the mutated tree, which must report the breach as NEW.
# Mutant X14 runs it too, and it must PASS there: the lint cannot see a button style inside noticeSheet, so S7 alone
# convicts that mutant.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below;
# the version is printed first so the log proves which compiler ran.
#
#   bash test-gate-notice-sheets-java.sh            # the cases + the pins
#   bash test-gate-notice-sheets-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
POPUP="$SRC/PopupSheet.java"
REPAIR="$SRC/BindingsRepair.java"
SHEETS="$SRC/GateNoticeSheets.java"
ACT="$SRC/ChooserActivity.java"
DIALOG="$SRC/SheetDialog.java"
LINT="$root/core/chooser/test-popup-rules.sh"
CASES="$root/core/chooser/tests/gate-notice-sheets/GateNoticeSheetsCases.java"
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
"$JAVAC" -J-Djava.io.tmpdir="$W" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
[ -f "$CASES" ] || { echo "FAIL: missing $CASES" >&2; exit 2; }

# suite <PopupSheet> <BindingsRepair> <GateNoticeSheets> -> 0 pass, 1 a case failed or a class is missing (the only
# codes that convict a mutant), 3 it did not compile.
suite() {
  local popup="$1" repair="$2" sheets="$3" d out rc
  [ -f "$popup" ] || { echo "  FAIL  C0 PopupSheet.java does not exist" >&2; return 1; }
  [ -f "$repair" ] || { echo "  FAIL  C0 BindingsRepair.java does not exist" >&2; return 1; }
  [ -f "$sheets" ] || { echo "  FAIL  C0 GateNoticeSheets.java does not exist" >&2; return 1; }
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$popup" "$d/src/com/nowhere/chooser/PopupSheet.java"
  cp "$repair" "$d/src/com/nowhere/chooser/BindingsRepair.java"
  cp "$sheets" "$d/src/com/nowhere/chooser/GateNoticeSheets.java"
  cp "$CASES" "$d/src/com/nowhere/chooser/GateNoticeSheetsCases.java"
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then
    rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.GateNoticeSheetsCases 2>&1); rc=$?
  echo "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

# code <file> -> the file without comment lines and trailing // comments.
code() { sed -E -e '/^[[:space:]]*(\/\/|\*|\/\*)/d' -e 's/[[:space:]]+\/\/[[:space:]].*$//' "$1"; }
# meth <code file> <name> -> the method's lines, from its 4-space declaration to its 4-space closing brace.
meth() {
  awk -v n="$2" '$0 ~ ("^    [a-zA-Z].* " n "\\(") && !f { f = 1 } f { print } f && /^    }$/ { exit }' "$1"
}
# has <text> <fixed string> -> 0 when the text holds it.
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
# cnt <text> <fixed string> -> how many times the text holds it.
cnt() { local t="$1" n=0; while [[ "$t" == *"$2"* ]]; do n=$((n + 1)); t=${t#*"$2"}; done; echo "$n"; }
# at <text> <fixed string> -> the offset of its first occurrence, or -1.
at() { local p; [[ "$1" == *"$2"* ]] || { echo -1; return; }; p=${1%%"$2"*}; echo "${#p}"; }

OWN='final boolean owned = ownerSessionPass != null;'
REPAIR_SHEET='SheetDialog.confirm(this, GateNoticeSheets.repairBindings(), new Runnable[] { () -> {'
REPAIR_END='}, null }, null);'
SEND='sendDaemon("REPAIR-BINDINGS\n");'
OTA_SHEET='SheetDialog.confirm(this, GateNoticeSheets.otaNotes(view.title, view.body), null, null);'
HELD_SHEET='SheetDialog.confirmHeld(this, GateNoticeSheets.creditLost(CREDIT_LOST_TITLE,'
HELD_ACTION='new Runnable[] { () -> new Thread(() -> {'
CLEAR='sendDaemon(creditLostClearCommand(stamp))'

# pins <ChooserActivity.java> <SheetDialog.java> -> 0 when every pin holds, 1 (with each reason) when not.
pins() {
  local af df bad=0 b m k a e
  af=$(mktemp -p "$W") || return 1
  df=$(mktemp -p "$W") || return 1
  code "$1" > "$af"; code "$2" > "$df"

  for m in showOtaNotes refreshCreditLostNotice confirmRepairBindings; do
    b=$(meth "$af" "$m")
    [ -n "$b" ] || { echo "  FAIL  S1 $m( not found" >&2; bad=1; continue; }
    has "$b" "AlertDialog.Builder" && { echo "  FAIL  S1 $m holds an AlertDialog.Builder" >&2; bad=1; }
  done

  b=$(meth "$af" confirmRepairBindings)
  a=$(at "$b" "$REPAIR_SHEET"); e=$(at "$b" "$SEND")
  if [ "$(cnt "$b" "$OWN")" != 1 ] || [ "$a" -lt 0 ] || [ "$(at "$b" "$OWN")" -gt "$a" ] || [ "$e" -lt "$a" ] \
     || [ "$(cnt "$b" "$REPAIR_SHEET")" != 1 ] || [ "$(cnt "$b" "$REPAIR_END")" != 1 ] \
     || [ "$(at "$b" "$REPAIR_END")" -lt "$e" ]; then
    echo "  FAIL  S2 confirmRepairBindings does not read owned, then show the Repair sheet with the send in slot 0 and slot 1 null" >&2; bad=1
  fi

  has "$(meth "$af" showOtaNotes)" "$OTA_SHEET" \
    || { echo "  FAIL  S3 showOtaNotes does not show GateNoticeSheets.otaNotes(view.title, view.body)" >&2; bad=1; }

  b=$(meth "$af" refreshCreditLostNotice)
  a=$(at "$b" "$HELD_SHEET"); k=$(at "$b" "$HELD_ACTION"); e=$(at "$b" "$CLEAR")
  if [ "$a" -lt 0 ] || [ "$k" -lt "$a" ] || [ "$e" -lt "$k" ] || has "$b" "SheetDialog.confirm(" \
     || [ "$(grep -o -F 'creditLostClearCommand(stamp)' "$af" | wc -l | tr -d ' ')" != 1 ] \
     || [ "$(grep -c -F 'private android.app.Dialog creditLostDialog;' "$af")" != 1 ]; then
    echo "  FAIL  S4 refreshCreditLostNotice does not show a held sheet whose slot-0 action is the one clear" >&2; bad=1
  fi

  # S5: the held branch and the not-held branch, each once, and the three callers' flags.
  if ! perl -0e 'my $s = $ARGV[0]; exit($s =~ /if \(held\) \{\s*dlg\.setCancelable\(false\);\s*dlg\.setCanceledOnTouchOutside\(false\);\s*\} else \{\s*dlg\.setCanceledOnTouchOutside\(true\);\s*\}/ ? 0 : 1)' "$(meth "$df" show)" \
     || ! has "$(cat "$df")" "private static void show(Dialog dlg, LinearLayout panel, boolean held) {" \
     || [ "$(cnt "$(cat "$df")" 'setCancelable(')" != 3 ] || [ "$(cnt "$(cat "$df")" 'setCanceledOnTouchOutside(')" != 5 ] \
     || [ "$(cnt "$(meth "$df" slot)" 'dlg.setCanceledOnTouchOutside(true);')" != 1 ] \
     || ! has "$(meth "$df" confirmHeld)" "return confirmSheet(ctx, m, actions, null, true);" \
     || ! has "$(meth "$df" confirm)" "return confirmSheet(ctx, m, actions, onLink, false);" \
     || ! has "$(meth "$df" confirmSheet)" "show(dlg, panel, held);" \
     || ! has "$(meth "$df" picker)" "show(dlg, panel, false);"; then
    echo "  FAIL  S5 SheetDialog does not hold the sheet exactly when held (confirmHeld held; confirm and picker not)" >&2; bad=1
  fi

  # S6: no Toast token outside comments (a word boundary on each side: GateMobileData.toast is not one).
  b=$(grep -nE '(^|[^A-Za-z0-9_])Toast([^A-Za-z0-9_]|$)' "$af")
  [ -z "$b" ] || { echo "  FAIL  S6 ChooserActivity holds a Toast: $(printf '%s\n' "$b" | head -1 | cut -c1-120)" >&2; bad=1; }

  sites "$af" || bad=1
  rm -f "$af" "$df"
  [ "$bad" -eq 0 ]
}

# notice <PopupSheet> <ChooserActivity> -> S7: noticeSheet lifted (comments stripped) into a harness with SheetDialog
# stubbed. 0 pass, 1 a case failed or the method is missing, 3 it did not compile.
notice() {
  local d af body out rc
  d=$(mktemp -d -p "$W") || return 3
  af=$(mktemp -p "$d") || return 3
  code "$2" > "$af"
  body=$(meth "$af" noticeSheet)
  [ -n "$body" ] || { echo "  FAIL  S7 noticeSheet( not found in ChooserActivity" >&2; rm -rf "$d"; return 1; }
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$1" "$d/src/com/nowhere/chooser/PopupSheet.java"
  cat > "$d/src/com/nowhere/chooser/SheetDialog.java" <<'JAVA'
package com.nowhere.chooser;

/** The stub: records each confirm call instead of showing a sheet. */
final class SheetDialog {
    static int calls;
    static Object ctx;
    static PopupSheet.Confirm model;
    static Runnable[] actions;
    static Object onLink;

    static Object confirm(Object c, PopupSheet.Confirm m, Runnable[] a, java.util.function.Consumer<String> l) {
        calls++;
        ctx = c;
        model = m;
        actions = a;
        onLink = l;
        return null;
    }
}
JAVA
  {
    cat <<'JAVA'
package com.nowhere.chooser;

public final class NoticeSheetHarness {
    boolean finishing;
    boolean destroyed;

    boolean isFinishing() { return finishing; }

    boolean isDestroyed() { return destroyed; }

JAVA
    printf '%s\n' "$body"
    cat <<'JAVA'

    static int fails;

    static void check(String name, boolean ok, String why) {
        if (ok) return;
        fails++;
        System.out.println("  FAIL  S7 noticeSheet " + name + (why.isEmpty() ? "" : ": " + why));
    }

    static void none(String name, boolean fin, boolean des, PopupSheet.Tone tone, String words) {
        NoticeSheetHarness h = new NoticeSheetHarness();
        h.finishing = fin;
        h.destroyed = des;
        SheetDialog.calls = 0;
        h.noticeSheet(tone, words);
        check(name + " shows nothing", SheetDialog.calls == 0, "SheetDialog.confirm called " + SheetDialog.calls + " time(s)");
    }

    static void shown(PopupSheet.Tone tone) {
        String words = "Couldn't save that change \u2014 try again.";
        NoticeSheetHarness h = new NoticeSheetHarness();
        SheetDialog.calls = 0;
        SheetDialog.model = null;
        h.noticeSheet(tone, words);
        String n = tone + ": ";
        check(n + "one sheet", SheetDialog.calls == 1, "SheetDialog.confirm called " + SheetDialog.calls + " time(s)");
        PopupSheet.Confirm m = SheetDialog.model;
        if (m == null) { check(n + "a model", false, "none"); return; }
        check(n + "shown on this gate", SheetDialog.ctx == h, "");
        check(n + "the tone passed through", m.tone == tone, "tone " + m.tone);
        check(n + "the words are the title", words.equals(m.title), "title " + m.title);
        check(n + "no context", "".equals(m.context), "context " + m.context);
        check(n + "no lines", m.lines.isEmpty(), m.lines.size() + " line(s)");
        check(n + "one button", m.buttons.size() == 1, m.buttons.size() + " button(s)");
        if (m.buttons.size() == 1) {
            check(n + "the button is Got it", PopupSheet.GOT_IT.equals(m.buttons.get(0).label), "label " + m.buttons.get(0).label);
            check(n + "Got it is green", m.buttons.get(0).style == PopupSheet.Style.GREEN_FILLED, "style " + m.buttons.get(0).style);
        }
        check(n + "no actions", SheetDialog.actions == null, "");
        check(n + "no link", SheetDialog.onLink == null, "");
        check(n + "no PopupSheet violation", PopupSheet.violations(m).isEmpty(), String.valueOf(PopupSheet.violations(m)));
    }

    public static void main(String[] a) {
        none("null words", false, false, PopupSheet.Tone.WARNING, null);
        none("empty words", false, false, PopupSheet.Tone.WARNING, "");
        none("a finishing gate", true, false, PopupSheet.Tone.WARNING, "w");
        none("a destroyed gate", false, true, PopupSheet.Tone.ROUTINE, "w");
        shown(PopupSheet.Tone.WARNING);
        shown(PopupSheet.Tone.ROUTINE);
        if (fails > 0) System.exit(1);
        System.out.println("ok: S7 noticeSheet");
    }
}
JAVA
  } > "$d/src/com/nowhere/chooser/NoticeSheetHarness.java"
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then
    rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.NoticeSheetHarness 2>&1); rc=$?
  echo "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

# rx <text> <perl regex> -> 0 when the text matches (/s: . crosses lines).
rx() { perl -0e 'my ($t, $r) = @ARGV; exit($t =~ /$r/s ? 0 : 1)' "$1" "$2"; }

W1='noticeSheet\(PopupSheet\.Tone\.WARNING, '
# sites <comment-stripped ChooserActivity> -> S8-S11, one FAIL line per site that does not hold.
sites() {
  local af="$1" bad=0 b
  b=$(meth "$af" showOtaTimePicker)
  if [ "$(cnt "$b" 'if (!saved) noticeSheet(PopupSheet.Tone.WARNING, "Couldn'"'"'t save that change — try again.");')" != 2 ] \
     || ! rx "$b" 'if \(saved\) OtaTimeReceiver\.arm\(getApplicationContext\(\), hhmm\);\s*runOnUiThread\(\(\) -> \{\s*if \(!saved\) '"$W1"'"Couldn.t save that change — try again\."\);\s*onChanged\.run\(\);' \
     || ! rx "$b" 'if \(saved\) OtaTimeReceiver\.cancel\(getApplicationContext\(\)\);\s*runOnUiThread\(\(\) -> \{\s*if \(!saved\) '"$W1"'"Couldn.t save that change — try again\."\);\s*onChanged\.run\(\);'; then
    echo "  FAIL  S8 showOtaTimePicker does not warn on each unsaved SET-OTA-TIME, then run onChanged" >&2; bad=1
  fi
  rx "$(meth "$af" showSyncIntervalPicker)" 'if \(!saved\) '"$W1"'"Not changed — the phone didn.t save it"\);\s*onChanged\.run\(\);' \
    || { echo "  FAIL  S8 showSyncIntervalPicker does not warn on an unsaved SET-SYNC-INTERVAL, then run onChanged" >&2; bad=1; }
  rx "$(meth "$af" buildGateClockScreen)" 'b\.setChecked\(!c\);\s*'"$W1"'"Couldn.t change that setting"\);\s*\}' \
    || { echo "  FAIL  S8 buildGateClockScreen does not revert the switch, then warn \"Couldn't change that setting\"" >&2; bad=1; }
  rx "$(meth "$af" buildGateLookScreen)" 'b\.setOnCheckedChangeListener\(this\);\s*'"$W1"'GateLookCopy\.FAILED\);\s*\}' \
    || { echo "  FAIL  S8 buildGateLookScreen does not restore the listener, then warn GateLookCopy.FAILED" >&2; bad=1; }
  rx "$(meth "$af" toggleGateLook)" 'recreate\(\);\s*return;\s*\}\s*'"$W1"'GateLookCopy\.FAILED\);\s*\}\s*$' \
    || { echo "  FAIL  S8 toggleGateLook does not warn GateLookCopy.FAILED after the successful branch returns" >&2; bad=1; }
  b=$(meth "$af" buildOwnerMobileDataScreen)
  if ! rx "$b" 'b\.setChecked\(seen != null && seen\);\s*b\.setOnCheckedChangeListener\(self\[0\]\);\s*b\.setEnabled\(seen != null\);\s*if \(seen == null \|\| seen\.booleanValue\(\) != want\)\s*'"$W1"'GateMobileData\.toast\(want, seen\)\);\s*\}\);' \
     || [ "$(cnt "$b" 'noticeSheet(')" != 1 ]; then
    echo "  FAIL  S8 buildOwnerMobileDataScreen does not warn only when the read does not confirm the tap (S10: a confirmed read shows only on the switch)" >&2; bad=1
  fi
  b=$(meth "$af" confirmRepairBindings)
  if ! rx "$b" 'if \(BindingsRepair\.ok\(r\)\) \{\s*setContentView\(buildBindingScreen\(\)\);\s*if \(!BindingsRepair\.CLEAN\.equals\(line\)\) noticeSheet\(PopupSheet\.Tone\.ROUTINE, line\);\s*return;\s*\}\s*StatusLine\.error\(status, line\);' \
     || [ "$(cnt "$b" 'noticeSheet(')" != 1 ]; then
    echo "  FAIL  S9 confirmRepairBindings does not reload, then show REPAIRED or REPLACED on a ROUTINE sheet and CLEAN on none" >&2; bad=1
  fi
  b=$(meth "$af" buildBindSimScreen)
  if ! rx "$b" 'if \(BindingMarks\.mineBack\(r\)\) \{\s*setContentView\(buildBindingScreen\(\)\);\s*return;\s*\}' || has "$b" 'noticeSheet('; then
    echo "  FAIL  S10 buildBindSimScreen's mark does not reload the SIM lines with no notice" >&2; bad=1
  fi
  b=$(meth "$af" buildStoreScreen)
  if ! rx "$b" 'if \(r\.startsWith\("OK"\)\) \{\s*result\.setText\(""\);\s*if \(storeOnSaved != null\) storeOnSaved\.run\(\); else setContentView\(gateView\);' \
     || has "$b" '"Store saved"' || has "$b" 'noticeSheet('; then
    echo "  FAIL  S10 buildStoreScreen's save does not clear the result and move on with no notice" >&2; bad=1
  fi
  b=$(meth "$af" attemptManagedStore)
  if ! rx "$b" 'if \(r\.startsWith\("OK"\)\) \{\s*showFirstRunOwner\(\);\s*\}' || has "$b" '"Store saved"' || has "$b" 'noticeSheet('; then
    echo "  FAIL  S10 attemptManagedStore's save does not move to showFirstRunOwner with no notice" >&2; bad=1
  fi
  b=$(meth "$af" buildWifiScreen)
  if ! rx "$b" 'if \(r\.startsWith\("OK"\)\) \{\s*stopScanLocation\(\);\s*if \(wifiNextTo != null\) wifiNextTo\.run\(\); else setContentView\(buildSettingsScreen\(\)\);' \
     || has "$b" '"Wi-Fi connected"' || has "$b" 'noticeSheet('; then
    echo "  FAIL  S10 buildWifiScreen's join does not move on with no notice" >&2; bad=1
  fi
  b=$(meth "$af" buildLeaveScreen)
  if ! rx "$b" 'if \(devOn\) \{\s*standDownForOwner\(new android\.content\.Intent\(\s*android\.provider\.Settings\.ACTION_APPLICATION_DEVELOPMENT_SETTINGS\)\);\s*\} else \{\s*SheetDialog\.confirm\(this, new PopupSheet\.Confirm\(PopupSheet\.Tone\.ROUTINE,\s*"Couldn’t switch Developer options on — tap About phone → Build number seven times, then Developer options\.",\s*"", java\.util\.Collections\.emptyList\(\),\s*java\.util\.Arrays\.asList\(new PopupSheet\.Button\("Open Settings", PopupSheet\.Style\.GREEN_FILLED\),\s*new PopupSheet\.Button\(PopupSheet\.NOT_NOW, PopupSheet\.Style\.OUTLINED\)\)\),\s*new Runnable\[\] \{ \(\) -> standDownForOwner\(\), null \}, null\);\s*\}' \
     || has "$b" 'standDownForOwner();' || has "$b" 'noticeSheet('; then
    echo "  FAIL  S11 buildLeaveScreen's Developer options failure is not a ROUTINE sheet whose green \"Open Settings\" alone stands down" >&2; bad=1
  fi
  [ "$bad" -eq 0 ]
}

# check_all <PopupSheet> <BindingsRepair> <GateNoticeSheets> <ChooserActivity> <SheetDialog> -> 0 when the cases and
# every pin pass, 1 when one fails, 3 when the classes did not compile.
check_all() {
  local rc nrc
  suite "$1" "$2" "$3"; rc=$?
  [ "$rc" -eq 3 ] && return 3
  notice "$1" "$4"; nrc=$?
  [ "$nrc" -eq 3 ] && return 3
  [ "$nrc" -eq 0 ] || rc=1
  pins "$4" "$5" || rc=1
  return "$rc"
}

echo "== GateNoticeSheets, BindingsRepair, PopupSheet (+ pins in ChooserActivity.java and SheetDialog.java)"
check_all "$POPUP" "$REPAIR" "$SHEETS" "$ACT" "$DIALOG"; rc=$?
[ "$rc" -eq 0 ] || { echo "FAILED (rc=$rc)"; exit 1; }
echo "ok: cases C1-C6 + pins S1-S11"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its own assertion -- a mutant that does not compile or does not apply proves nothing)"
# mut <label> <repair|sheets|act|dialog> <the assertion that must convict it> <perl-expr>
mut() {
  local d c rc orig out p="$POPUP" r="$REPAIR" s="$SHEETS" a="$ACT" g="$DIALOG"
  d=$(mktemp -d -p "$W") || return 1
  case "$2" in repair) orig="$REPAIR" ;; sheets) orig="$SHEETS" ;; act) orig="$ACT" ;; *) orig="$DIALOG" ;; esac
  c="$d/$(basename "$orig")"
  cp "$orig" "$c"
  if ! perl -0pi -e "$4" "$c"; then echo "  ERROR     $1 -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  case "$2" in repair) r="$c" ;; sheets) s="$c" ;; act) a="$c" ;; *) g="$c" ;; esac
  out=$(check_all "$p" "$r" "$s" "$a" "$g" 2>&1); rc=$?
  MUTANT_DIR="$d"
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
  case "$out" in
    *"FAIL  $3"*) echo "  convicted $1 -- FAIL  $3"; return 0 ;;
  esac
  echo "  WRONG     $1 -- it failed, but not on '$3':"; printf '%s\n' "$out" | grep -F FAIL | head -3
  return 1
}
# lint_new <mutated ChooserActivity.java> <expected NEW line> -> 0 when test-popup-rules.sh on a tree holding the
# mutant reports that NEW breach.
lint_new() {
  local t out
  t=$(mktemp -d -p "$W") || return 1
  cp -r "$SRC/." "$t/"
  cp "$1" "$t/ChooserActivity.java"
  out=$(SRC_DIR="$t" bash "$LINT" 2>&1)
  rm -rf "$t"
  case "$out" in *"$2"*) echo "  convicted X9 by test-popup-rules.sh -- $2"; return 0 ;; esac
  echo "  SURVIVED  X9 in test-popup-rules.sh -- no '$2'"; return 1
}
# lint_pass <mutated ChooserActivity.java> <label> -> 0 when test-popup-rules.sh PASSES on a tree holding the mutant.
lint_pass() {
  local t out rc
  t=$(mktemp -d -p "$W") || return 1
  cp -r "$SRC/." "$t/"
  cp "$1" "$t/ChooserActivity.java"
  out=$(SRC_DIR="$t" bash "$LINT" 2>&1); rc=$?
  rm -rf "$t"
  if [ "$rc" -eq 0 ]; then echo "  lint      $2 -- test-popup-rules.sh passes on the mutant tree: S7 alone convicts it"; return 0; fi
  echo "  UNEXPECTED $2 -- test-popup-rules.sh fails on the mutant tree (rc=$rc):"; printf '%s\n' "$out" | tail -3
  return 1
}
T=$'\t'
fails=0
mut "X1 Repair outlined and Not now green"           sheets "C1 repairBindings button 0"  's/new PopupSheet\.Button\("Repair", PopupSheet\.Style\.GREEN_FILLED\)/new PopupSheet.Button("Repair", PopupSheet.Style.OUTLINED)/; s/new PopupSheet\.Button\(PopupSheet\.NOT_NOW, PopupSheet\.Style\.OUTLINED\)/new PopupSheet.Button(PopupSheet.NOT_NOW, PopupSheet.Style.GREEN_FILLED)/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
mut "X2 a word dropped from CONFIRM_AFTER"           repair "C2 CONFIRM_CONTEXT"          's/this phone\x27s own line/this phone\x27s line/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
mut "X3 otaNotes' title fixed"                       sheets "C3 otaNotes(X, Y)"           's/return gotIt\(title, body\);/return gotIt("What\x27s new", body);/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
mut "X4 creditLost's button OK"                      sheets "C4 creditLost(T, B)"         's/return gotIt\(title, text\);/return new PopupSheet.Confirm(PopupSheet.Tone.ROUTINE, title, text, Collections.emptyList(), Collections.singletonList(new PopupSheet.Button("OK", PopupSheet.Style.GREEN_FILLED)));/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
mut "X5 the repair action in slot 1"                 act    "S2 confirmRepairBindings"    's/GateNoticeSheets\.repairBindings\(\), new Runnable\[\] \{ \(\) -> \{/GateNoticeSheets.repairBindings(), new Runnable[] { null, () -> {/; s/(\}, "nowhere-bindings-repair"\)\.start\(\);\n\s*)\}, null \}, null\);/$1} }, null);/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
mut "X6 the lost-credit notice on a plain confirm"   act    "S4 refreshCreditLostNotice"  's/SheetDialog\.confirmHeld\(this, GateNoticeSheets\.creditLost\(/SheetDialog.confirm(this, GateNoticeSheets.creditLost(/; s/(\}, "nowhere-credit-lost"\)\.start\(\) \})\);/$1, null);/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
mut "X7 setCancelable(false) dropped"                dialog "S5 SheetDialog"              's/\n\s*dlg\.setCancelable\(false\);//' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
mut "X8 confirmHeld passes not held"                 dialog "S5 SheetDialog"              's/return confirmSheet\(ctx, m, actions, null, true\);/return confirmSheet(ctx, m, actions, null, false);/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
X9_EXPR='s/SheetDialog\.confirm\(this, GateNoticeSheets\.otaNotes\(view\.title, view\.body\), null, null\);/new android.app.AlertDialog.Builder(this).setTitle(view.title).setMessage(view.body).setPositiveButton("OK", null).show();/'
if mut "X9 an AlertDialog OK back in showOtaNotes"   act    "S1 showOtaNotes"             "$X9_EXPR"; then
  lint_new "$MUTANT_DIR/ChooserActivity.java" "NEW: ChooserActivity.java${T}showOtaNotes${T}R1${T}OK (baseline 0, found 1)" || fails=$((fails+1))
else
  fails=$((fails+1))
fi
rm -rf "${MUTANT_DIR:-}"
mut "X10 the display-setting failure a Toast again"  act    "S6 ChooserActivity"          's/noticeSheet\(PopupSheet\.Tone\.WARNING, "Couldn\x27t change that setting"\);/android.widget.Toast.makeText(this, "Couldn\x27t change that setting", android.widget.Toast.LENGTH_SHORT).show();/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
mut "X11 the display-setting failure at ROUTINE"     act    "S8 buildGateClockScreen"     's/noticeSheet\(PopupSheet\.Tone\.WARNING, "Couldn\x27t change that setting"\);/noticeSheet(PopupSheet.Tone.ROUTINE, "Couldn\x27t change that setting");/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
mut "X12 Store saved back as a sheet"                act    "S10 buildStoreScreen"        's/(result\.setText\(""\);\n)(\s*)(if \(storeOnSaved != null\))/$1$2noticeSheet(PopupSheet.Tone.ROUTINE, "Store saved");\n$2$3/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
mut "X13 noticeSheet's isFinishing guard dropped"    act    "S7 noticeSheet"              's/ \|\| isFinishing\(\)( \|\| isDestroyed\(\)\) return;)/$1/' || fails=$((fails+1))
rm -rf "${MUTANT_DIR:-}"
X14_EXPR='s/new PopupSheet\.Button\(PopupSheet\.GOT_IT, PopupSheet\.Style\.GREEN_FILLED\)\)\),\n(\s*)null, null\);/new PopupSheet.Button(PopupSheet.GOT_IT, PopupSheet.Style.OUTLINED))),\n$1null, null);/'
if mut "X14 noticeSheet's Got it outlined"           act    "S7 noticeSheet"              "$X14_EXPR"; then
  lint_pass "$MUTANT_DIR/ChooserActivity.java" "X14" || fails=$((fails+1))
else
  fails=$((fails+1))
fi
rm -rf "${MUTANT_DIR:-}"
[ "$fails" -eq 0 ] && echo "== all 14 mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
