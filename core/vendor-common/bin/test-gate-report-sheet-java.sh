#!/usr/bin/env bash
# test-gate-report-sheet-java.sh [--mutate] -- the gate's Report a device issue (owner mode) on one live sheet, as
# Profile's report, run under javac (NWP-20261211-21; docs/backlog.md, "Seven popups are still plain dialogs, outside
# the bottom-sheet design: ...", slice D01a).
#
# WHY THIS IS COMMITTED. The gate's Send closed its ask and showed "Sending…" in a status line, then opened Report sent
# as a plain AlertDialog, and What's sent was another. Now Send changes the same sheet in place to Sending report…,
# then to Report sent or Couldn't send the report (Try again when a retry can help), and What's sent is a sheet.
# GateReportSheets, ReportRepairSheets, LineReportPresetSheets and PopupSheet (with the pure classes they need) are
# compiled here with their cases:
#   C1 whatsSent and reportSent word for word, and no popup rule broken by them, sending() or failed(reply);
#   C2 failureSentence(reply) equals the five sentences the gate showed before this slice, character for character.
# Source pins on ChooserActivity.java (comments stripped, braces counted outside literals) hold what the cases cannot:
#   S1 buildReportScreen and renderGateReportResult hold no AlertDialog.Builder;
#   S2 the send click is confirmLive of gateSendReport, slot 0 SheetDialog.inPlace of sendGateReportOn, slot 1 null;
#   S3 sendGateReportOn shows ReportRepairSheets.sending() before its thread and sends gateReportJson(noteText, false);
#   S4 renderGateReportResult appends the ticket before its first screen check, closes the sheet and returns twice
#      when the screen is gone, its Done re-checks the screen, and its retry is inPlace only under retryable(reply);
#   S5 What's sent is SheetDialog.slot of GateReportSheets.whatsSent(), in a box at 60% of the display height.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below;
# the version is printed first so the log proves which compiler ran.
#
#   bash test-gate-report-sheet-java.sh            # the cases + the pins
#   bash test-gate-report-sheet-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
SHEETS="$SRC/GateReportSheets.java"
ACT="$SRC/ChooserActivity.java"
DEPS="PopupSheet.java ReportRepairSheets.java WalletRepairCopy.java LineReportPresetSheets.java PresetPicker.java
ProfilePresets.java SettingsText.java WipeChoice.java WipeOnSave.java"
CASES="$root/core/chooser/tests/gate-report-sheet/GateReportSheetCases.java"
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

# suite <GateReportSheets> <ChooserActivity> -> 0 pass, 1 a case or pin failed or a class is missing (the only codes
# that convict a mutant), 3 it did not compile.
suite() {
  local sheets="$1" act="$2" d f out rc
  [ -f "$sheets" ] || { echo "  FAIL  C0 GateReportSheets.java does not exist" >&2; return 1; }
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  for f in $DEPS; do cp "$SRC/$f" "$d/src/com/nowhere/chooser/$f" || { rm -rf "$d"; return 3; }; done
  cp "$sheets" "$d/src/com/nowhere/chooser/GateReportSheets.java"
  cp "$CASES" "$d/src/com/nowhere/chooser/GateReportSheetCases.java"
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then
    rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.GateReportSheetCases \
        "$act" 2>&1); rc=$?
  echo "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

echo "== GateReportSheets, ReportRepairSheets, PopupSheet (+ pins in ChooserActivity.java)"
suite "$SHEETS" "$ACT"; rc=$?
[ "$rc" -eq 0 ] || { echo "FAILED (rc=$rc)"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its own assertion -- a mutant that does not compile or does not apply proves nothing)"
# mut <label> <sheets|act> <the assertion that must convict it> <perl-expr> [<a second text the output must hold>]
mut() {
  local d c rc orig out s="$SHEETS" a="$ACT"
  d=$(mktemp -d -p "$W") || return 1
  case "$2" in sheets) orig="$SHEETS" ;; *) orig="$ACT" ;; esac
  c="$d/$(basename "$orig")"
  cp "$orig" "$c"
  if ! perl -0pi -e "$4" "$c"; then echo "  ERROR     $1 -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  case "$2" in sheets) s="$c" ;; *) a="$c" ;; esac
  out=$(suite "$s" "$a" 2>&1); rc=$?
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
  case "$out" in
    *"FAIL  $3"*)
      if [ -n "${5:-}" ]; then
        case "$out" in *"$5"*) ;; *) echo "  WRONG     $1 -- FAIL  $3, but no '$5'"; return 1 ;; esac
        echo "  convicted $1 -- FAIL  $3 ($5)"; return 0
      fi
      echo "  convicted $1 -- FAIL  $3"; return 0 ;;
  esac
  echo "  WRONG     $1 -- it failed, but not on '$3':"; printf '%s\n' "$out" | grep -F FAIL | head -3
  return 1
}
# control <label> <sheets|act> <perl-expr>: a change the suite must NOT convict (it applies, compiles and passes).
control() {
  local d c rc orig s="$SHEETS" a="$ACT"
  d=$(mktemp -d -p "$W") || return 1
  case "$2" in sheets) orig="$SHEETS" ;; *) orig="$ACT" ;; esac
  c="$d/$(basename "$orig")"
  cp "$orig" "$c"
  if ! perl -0pi -e "$3" "$c"; then echo "  ERROR     $1 -- perl failed on the control"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $1 -- the control changed nothing"; rm -rf "$d"; return 1; fi
  case "$2" in sheets) s="$c" ;; *) a="$c" ;; esac
  suite "$s" "$a" >/dev/null 2>&1; rc=$?
  rm -rf "$d"
  [ "$rc" -eq 0 ] && { echo "  survived  $1 (control)"; return 0; }
  echo "  CONVICTED $1 -- a control must survive (rc=$rc)"; return 1
}
fails=0
mut "M1 KEPT dropped"                          sheets "C1 reportSent lines are KEPT" \
  's/\n[ ]*new PopupSheet\.Line\(KEPT, null\),//' || fails=$((fails+1))
mut "M2 Done made OUTLINED"                    sheets "C1 reportSent breaks no popup rule" \
  's/new PopupSheet\.Button\(DONE, PopupSheet\.Style\.GREEN_FILLED\)/new PopupSheet.Button(DONE, PopupSheet.Style.OUTLINED)/' \
  "a routine sheet needs exactly one green button and all others outlined" || fails=$((fails+1))
mut "M3 the progress call removed"             act    "S3 sendGateReportOn shows Sending report" \
  's/\n[ ]*if \(sheet != null\) sheet\.progress\(ReportRepairSheets\.sending\(\)\);//' || fails=$((fails+1))
mut "M4 appendDeviceTicket after the check"    act    "S4 renderGateReportResult appends the ticket before" \
  's/(\n[ ]*appendDeviceTicket\(ticket, note\);[^\n]*)(\n[ ]*if \(!root\.isAttachedToWindow\(\)\) \{ if \(sheet != null\) sheet\.close\(\); return; \})/$2$1/' || fails=$((fails+1))
mut "M5 a detached branch keeps its sheet"     act    "S4 renderGateReportResult closes the sheet and returns twice" \
  's/if \(!root\.isAttachedToWindow\(\)\) \{ if \(sheet != null\) sheet\.close\(\); return; \} \/\/ nothing to persist/if (!root.isAttachedToWindow()) { return; } \/\/ nothing to persist/' || fails=$((fails+1))
mut "M6 the retry loses inPlace"               act    "S4 renderGateReportResult's retry is inPlace" \
  's/\? new Runnable\[\] \{ SheetDialog\.inPlace\(\(\) -> \{(.*?)\}\), null \}/? new Runnable[] { () -> {$1}, null }/s' || fails=$((fails+1))
mut "M7 What's sent back to an AlertDialog"    act    "S1 buildReportScreen holds no AlertDialog.Builder" \
  's/SheetDialog\.slot\(ChooserActivity\.this, GateReportSheets\.whatsSent\(\), box, new Runnable\[\] \{ null \}\);/new android.app.AlertDialog.Builder(ChooserActivity.this).setTitle("What\x27s sent").setView(box).setPositiveButton("Close", (d, w) -> {}).show();/' || fails=$((fails+1))
mut "M8 Done without its re-check"             act    "S4 renderGateReportResult's Done re-checks" \
  's/if \(root\.isAttachedToWindow\(\)\) setContentView\(buildReportScreen\(\)\);/setContentView(buildReportScreen());/' || fails=$((fails+1))
control "K1 a comment's wording changed"       act \
  's/Re-check at CLICK time -- the sheet can outlive the screen it was born over\./Re-check when Done is tapped: the sheet can outlive its screen./' || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all 8 mutations convicted, the control survived" || { echo "== $fails mutation(s) or control(s) wrong"; exit 1; }
