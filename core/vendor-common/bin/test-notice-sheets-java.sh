#!/usr/bin/env bash
# test-notice-sheets-java.sh [--mutate] -- the save ceremony's EXISTS and SPLIT notices and the sign-out and restart
# failure notice (ProfileActivity.showNotice) as warning sheets with one "Got it", run under javac (NWP-20261206-08;
# docs/backlog.md, "Popups are plain dialogs: the choice pickers and the confirmations move to one bottom-sheet design",
# slice 3).
#
# WHY THIS IS COMMITTED. Design A says a failure the user can only acknowledge takes the warning tone with one green
# "Got it" (Chester, 2026-11-15: "3301 amber"), and a button never says OK. NoticeSheets is pure java.util and is compiled here with PopupSheet and its cases. Source pins (comments
# stripped) hold what the cases cannot:
#   S1 showNotice and handlePromoteReply hold no AlertDialog.Builder;
#   S2 showNotice shows NoticeSheets.notDone(msg) and calls setCancelable(false) on the returned dialog, so the notice
#      stays until "Got it", as the OK dialog did;
#   S3 the EXISTS arm shows NoticeSheets.saveExists and its dismiss listener reopens the ceremony (showSaveCeremony());
#      the SPLIT arm shows NoticeSheets.saveSplit and its dismiss listener returns to the hub (showConfirm());
#   S4 SheetDialog.confirm returns confirmSheet(ctx, m, actions, onLink, false), and confirmSheet's last statement is
#      `return dlg;` (the callers above need the dialog it shows; NWP-20261206-17 put the body in confirmSheet);
#   S5 ProfileActivity.noticeSheet is the shared helper, byte for byte (docs/product-decisions.md 2026-12-03, "the
#      chooser's toasts go ..."): the toast's words as a sheet's title with one green "Got it", nothing once the screen
#      is finishing. Both ProfileActivity slices (NWP-20261225-17 and -18) wrote this same text and check;
#   S6 NWP-20261225-17: the methods that held the toasts at ProfileActivity lines 1250-10678 hold no Toast, and each
#      site shows its kind (below, at S6_METHODS);
#   S7 each ProfileActivity method that held one of the toasts of lines 11386-17392 on 37cfdfb40 (NWP-20261225-18)
#      holds no Toast token, method by method (a whole-file count would go toothless once the other slice lands);
#   S8 those methods' sites that no other suite pins show their words by kind: a failure in a WARNING sheet, a
#      consequence or a dead end in a ROUTINE sheet, an echo in none (the others: test-profile-replies-java.sh,
#      test-setting-landed-java.sh, tests/hotspot, tests/loc-prefs, test-mobile-data-java.sh, test-keep-order-java.sh,
#      test-gos-store-link-java.sh, test-yourapps-fetch-java.sh, test-record-writes-java.sh);
#   S9 NWP-20261226-09 (docs/product-decisions.md 2026-12-03, "the chooser's toasts go ..."): the whole chooser, src and
#      mms, holds no Toast outside comments. Every *.java under core/chooser except its tests/ subtree, each read
#      through code(), holds no whole-word Toast. Its controls: the scan saw at least 100 files, ProfileActivity.java
#      and ChooserActivity.java, so an emptied or moved tree cannot pass.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below;
# the version is printed first so the log proves which compiler ran.
#
#   bash test-notice-sheets-java.sh            # the cases + the pins
#   bash test-notice-sheets-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
NOTICE_SHEET=$(cat <<'EOF'
    private void noticeSheet(PopupSheet.Tone tone, String words) {
        if (words == null || words.isEmpty() || isFinishing() || isDestroyed()) return;
        SheetDialog.confirm(this, new PopupSheet.Confirm(tone, words, "", java.util.Collections.emptyList(),
                java.util.Collections.singletonList(new PopupSheet.Button(PopupSheet.GOT_IT, PopupSheet.Style.GREEN_FILLED))), null, null);
    }
EOF
)

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
POPUP="$SRC/PopupSheet.java"
NOTICE="$SRC/NoticeSheets.java"
DIALOG="$SRC/SheetDialog.java"
PA="$SRC/ProfileActivity.java"
CHOOSER="$root/core/chooser"
CASES="$root/core/chooser/tests/notice-sheets/NoticeSheetsCases.java"
RULES="$root/core/chooser/test-popup-rules.sh"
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
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
for f in "$CASES" "$POPUP" "$PA" "$DIALOG"; do
  [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 2; }
done

# suite <PopupSheet.java> <NoticeSheets.java> -> 0 pass, 1 a case failed or a class is missing (the only codes that
# convict a mutant), 3 it did not compile.
suite() {
  local popup="$1" notice="$2" d out rc
  [ -f "$popup" ] || { echo "  FAIL  PopupSheet.java does not exist" >&2; return 1; }
  [ -f "$notice" ] || { echo "  FAIL  NoticeSheets.java does not exist (the class is missing)" >&2; return 1; }
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$popup" "$d/src/com/nowhere/chooser/PopupSheet.java"
  cp "$notice" "$d/src/com/nowhere/chooser/NoticeSheets.java"
  cp "$CASES" "$d/src/com/nowhere/chooser/NoticeSheetsCases.java"
  if ! "$JAVAC" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then rm -rf "$d"; return 3; fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.NoticeSheetsCases 2>&1); rc=$?
  echo "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  echo "  FAIL  NoticeSheetsCases" >&2
  return 1
}

# code <file> -> the file without comment lines and trailing // comments.
code() { sed -E -e '/^[[:space:]]*(\/\/|\*|\/\*)/d' -e 's/[[:space:]]+\/\/[[:space:]].*$//' "$1"; }
# meth <code file> <name> -> the method's lines, from its 4-space declaration to its 4-space closing brace.
meth() {
  awk -v n="$2" '$0 ~ ("^    [a-zA-Z].* " n "\\(") && !f { f = 1 } f { print } f && /^    }$/ { exit }' "$1"
}
# arm <method text> <CASE> -> the lines of `case <CASE>:` up to the next `case X:` or the method's end.
arm() {
  printf '%s\n' "$1" | awk -v c="$2" '
    $0 ~ ("^[[:space:]]+case " c ":") { f = 1; print; next }
    f && /^[[:space:]]+case [A-Z_]+:/ { exit }
    f { print }'
}
# has <text> <fixed string> -> 0 when the text holds it.
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
# toast <text> -> 0 when the text holds the whole word Toast (ProfileReplies.tzToast( and the like do not count).
toast() { printf '%s\n' "$1" | perl -ne '$f = 1 if /\bToast\b/; END { exit($f ? 0 : 1) }'; }
# S7's methods: each held one of this slice's toasts on 37cfdfb40 (NWP-20261225-18).
S7_METHODS="setTzAndApply showVpnPicker saveStandby showWipePicker locSwitchRow showHotspot hsTap mdSwitchRow roamSwitchRow
  writeSealHold writeSaveMode showReclaimDialog turnPlayOn openGosStore openPlayPage turnPlayOff appKeepRow writeKeepOrder
  yourAppsTap applyKeepModeOffThread"
# S8: <method>|<a line it holds>, one per site no other suite pins.
S8_LINES='showVpnPicker|noticeSheet(PopupSheet.Tone.ROUTINE, unsupported);
showVpnPicker|noticeSheet(PopupSheet.Tone.ROUTINE, "No VPN app installed yet — install one, set up a tunnel, then pick it here");
showVpnPicker|if (writeVpnPick(pkg, lock)) noticeSheet(PopupSheet.Tone.ROUTINE, vpnPickToast(labels.get(idx), pkg, lock));
showVpnPicker|else noticeSheet(PopupSheet.Tone.WARNING, "Couldn'"'"'t save the VPN choice — try again");
writeSealHold|noticeSheet(PopupSheet.Tone.WARNING, SealHold.afterSave(false, null));
writeSealHold|final PopupSheet.Tone tone = "ERR".equals(reply) ? PopupSheet.Tone.ROUTINE : PopupSheet.Tone.WARNING;
writeSealHold|if (msg != null) runOnUiThread(() -> noticeSheet(tone, msg));
writeSaveMode|noticeSheet(PopupSheet.Tone.WARNING, SaveMode.afterSave(false, null));
writeSaveMode|final PopupSheet.Tone tone = "ERR".equals(reply) ? PopupSheet.Tone.ROUTINE : PopupSheet.Tone.WARNING;
writeSaveMode|if (msg != null) runOnUiThread(() -> noticeSheet(tone, msg));
showReclaimDialog|noticeSheet(PopupSheet.Tone.WARNING, SettingsSaveCopy.NOT_SAVED);
turnPlayOn|noticeSheet(PopupSheet.Tone.WARNING, "Couldn'"'"'t save that change — try again.");
turnPlayOff|noticeSheet(PopupSheet.Tone.WARNING, "Couldn'"'"'t save that change — try again.");
openPlayPage|noticeSheet(PopupSheet.Tone.WARNING, "Couldn'"'"'t open Play Store.");
hsTap|if (!confirmed) noticeSheet(PopupSheet.Tone.WARNING, Hotspot.toast(type, on, reply));
hsTap|else if (on) noticeSheet(PopupSheet.Tone.ROUTINE, Hotspot.toast(type, on, reply));'
# rx <text> <perl regex> -> 0 when the text matches it (whole text, /s).
rx() { printf '%s' "$1" | RX="$2" perl -0ne 'exit(/$ENV{RX}/s ? 0 : 1)'; }

# NWP-20261225-17 (docs/product-decisions.md 2026-12-03, "the chooser's toasts go ..."): the ProfileActivity methods
# that held a Toast at lines 1250-10678 on 37cfdfb40 (35 sites), and removeKeyNotice, rollbackTone and
# promoteBackTone, which hold the branch by reply of confirmRemoveKey, doRollback and handlePromoteReply. S6 holds each
# method to no Toast token (per method, never a whole-file count), and each site to its kind: a failure a WARNING
# noticeSheet, a consequence or a dead end a ROUTINE one, an echo nothing.
S6_METHODS="confirmSignOutAndInstall carriedRow confirmRemoveKey removeKeyNotice runTieVerb showSessionPin
pickPreset applyPreset googleSignOutFailed showOfflineMedia mediaAppRow
showConfiguration appDefaultRow doRollback rollbackTone doDeleteSnapshot confirmRelease
doLogoffImpl doColdLock captureNextAlarm handlePromoteReply promoteBackTone renderStorageList
storageFolderRow addDeleteFolderLink storageAppRow applyStorageDrop showPlans addCreditsScreen"
# <method> TAB <what the site must be> TAB <perl regex the comment-stripped method must match>
S6_SITES=$(cat <<'EOF'
confirmSignOutAndInstall	the update failure is a WARNING sheet	\} else \{\s*noticeSheet\(PopupSheet\.Tone\.WARNING, "Couldn't start the update\. Nothing changed — try again\."\);
carriedRow	OFF_FAILED is a WARNING sheet	noticeSheet\(PopupSheet\.Tone\.WARNING, CarriedAccess\.OFF_FAILED\);
confirmRemoveKey	every reply goes to removeKeyNotice, then the list reloads	working\.dismiss\(\);\s*removeKeyNotice\(r\);\s*loadEnrolledKeys\(keyList, enroll\);
removeKeyNotice	a removal leaving the passphrase only is ROUTINE, a plain removal nothing	if \(rt\[0\]\.equals\("OK"\)\) \{\s*if \(rt\.length >= 2 && rt\[1\]\.equals\("false"\)\) noticeSheet\(PopupSheet\.Tone\.ROUTINE, Fido2KeyList\.removeText\(r\)\);\s*\} else if
removeKeyNotice	the dead ends are ROUTINE and the rest a WARNING	\|\| rt\[0\]\.equals\("ERR-WRONGKEY"\)\s*\|\| rt\[0\]\.equals\("ERR-NOTSTORED"\)\) \{\s*noticeSheet\(PopupSheet\.Tone\.ROUTINE, Fido2KeyList\.removeText\(r\)\);\s*\} else \{\s*noticeSheet\(PopupSheet\.Tone\.WARNING, Fido2KeyList\.removeText\(r\)\);\s*\}\s*\}$
runTieVerb	a tie is no notice, the redraw shows it	if \(r\.startsWith\("OK"\)\) \{\s*showPhoneTie\(\);\s*\} else if
runTieVerb	failText is a WARNING sheet, then the redraw	noticeSheet\(PopupSheet\.Tone\.WARNING, TieCopy\.failText\(r\)\);\s*showPhoneTie\(\);
showSessionPin	PIN saved is a ROUTINE sheet	noticeSheet\(PopupSheet\.Tone\.ROUTINE, "PIN saved — active after your next sign-in"\);\s*showPassKeyPin\(\);
showSessionPin	PIN removed is a ROUTINE sheet	noticeSheet\(PopupSheet\.Tone\.ROUTINE, "PIN removed — active after your next sign-in"\);\s*showPassKeyPin\(\);
pickPreset	NO_CUSTOM is a ROUTINE sheet	noticeSheet\(PopupSheet\.Tone\.ROUTINE, PresetPicker\.NO_CUSTOM\);\s*return;
applyPreset	a failed Custom save is a WARNING sheet	noticeSheet\(PopupSheet\.Tone\.WARNING, PresetPicker\.APPLY_FAILED\);\s*showConfirm\(\);\s*return;
applyPreset	a pick that did not land is a WARNING sheet	if \(!ok\) noticeSheet\(PopupSheet\.Tone\.WARNING, PresetPicker\.APPLY_FAILED\);\s*showConfirm\(\);
googleSignOutFailed	failLine is a WARNING sheet	noticeSheet\(PopupSheet\.Tone\.WARNING, GoogleSignOut\.failLine\(why\)\);\s*showGoogleAccounts\(\);
showOfflineMedia	the three NOT_SAVED are WARNING sheets	(?:noticeSheet\(PopupSheet\.Tone\.WARNING, SettingsSaveCopy\.NOT_SAVED\);.*){3}
showOfflineMedia	the next-sign-in line is a ROUTINE sheet	if \(!ok\) runOnUiThread\(\(\) -> noticeSheet\(PopupSheet\.Tone\.ROUTINE,\s*"Saved\. It takes effect from your next sign-in\."\)\);
mediaAppRow	NOT_SAVED is a WARNING sheet and a tier is no notice	noticeSheet\(PopupSheet\.Tone\.WARNING, SettingsSaveCopy\.NOT_SAVED\);\s*showOfflineMedia\(\);\s*return;\s*\}\s*new Thread\(\(\) -> sendDaemon\("PIN-MATERIALIZE\\n"\)\)\.start\(\);\s*if \(onToggle != null\) onToggle\.run\(\);
showConfiguration	SettingLanded.NOT_SAVED is a WARNING sheet	noticeSheet\(PopupSheet\.Tone\.WARNING, SettingLanded\.NOT_SAVED\);\s*showConfiguration\(\);
appDefaultRow	SettingLanded.NOT_SAVED is a WARNING sheet	noticeSheet\(PopupSheet\.Tone\.WARNING, SettingLanded\.NOT_SAVED\);\s*showConfiguration\(\);
doRollback	a failed reply is a sheet of rollbackTone(r), then the list	getWindow\(\)\.clearFlags\(android\.view\.WindowManager\.LayoutParams\.FLAG_KEEP_SCREEN_ON\);\s*noticeSheet\(rollbackTone\(r\), SnapshotCopy\.rollbackReply\(r\)\);\s*showSnapshots\(\);
rollbackTone	a dead end is ROUTINE, a failure a WARNING	return rf\.equals\("LOCAL"\) \|\| rf\.equals\("NOSNAP"\) \|\| rf\.equals\("NONE"\)\s*\? PopupSheet\.Tone\.ROUTINE : PopupSheet\.Tone\.WARNING;
doDeleteSnapshot	a delete is no notice, a dead end ROUTINE, a failure a WARNING	if \(df\.equals\("NOSNAP"\) \|\| df\.equals\("LOCAL"\) \|\| df\.equals\("NONE"\)\)\s*noticeSheet\(PopupSheet\.Tone\.ROUTINE, SnapshotCopy\.deleteReply\(r\)\);\s*else if \(!df\.equals\("OK"\)\) noticeSheet\(PopupSheet\.Tone\.WARNING, SnapshotCopy\.deleteReply\(r\)\);\s*if \(snapshotRows != null && snapshotRows\.isAttachedToWindow\(\)\) showSnapshots\(\);
confirmRelease	Released is a ROUTINE sheet	noticeSheet\(PopupSheet\.Tone\.ROUTINE, "Released\. It takes a few minutes to reach your "\s*\+ "other device\."\);
doLogoffImpl	the partial save is a WARNING sheet	runOnUiThread\(\(\) -> noticeSheet\(PopupSheet\.Tone\.WARNING, pm\)\);
doColdLock	the failed lock is a WARNING sheet	noticeSheet\(PopupSheet\.Tone\.WARNING, "Couldn't lock this session\. Try again\."\);\s*showConfirm\(\);
captureNextAlarm	may not ring is a ROUTINE sheet	runOnUiThread\(\(\) -> noticeSheet\(PopupSheet\.Tone\.ROUTINE,\s*"Your next alarm couldn't be handed to the locked phone, so it may not ring\."\)\);
handlePromoteReply	CEREMONY is a WARNING sheet	case CEREMONY:\s*noticeSheet\(PopupSheet\.Tone\.WARNING, PromoteCopy\.text\(r\)\);\s*showSaveCeremony\(\);\s*break;
handlePromoteReply	BACK is a sheet of promoteBackTone(r), then the hub	case BACK:\s*noticeSheet\(promoteBackTone\(r\), PromoteCopy\.text\(r\)\);\s*showConfirm\(\);\s*break;
promoteBackTone	ERR-NAME is a WARNING, NOSTORE and ERR-OFFLINE ROUTINE	^\s*private static PopupSheet\.Tone promoteBackTone\(String r\) \{\s*return "ERR-NAME"\.equals\(r\) \? PopupSheet\.Tone\.WARNING : PopupSheet\.Tone\.ROUTINE;\s*\}$
renderStorageList	a clear is no notice, no session ROUTINE, a failure a WARNING	if \(isFinishing\(\) \|\| isDestroyed\(\)\) return;\s*if \(r\.startsWith\("NONE"\)\) noticeSheet\(PopupSheet\.Tone\.ROUTINE, "No active session"\);\s*else if \(!r\.startsWith\("OK"\)\) noticeSheet\(PopupSheet\.Tone\.WARNING, "Couldn't free space — try again"\);\s*if \(r\.startsWith\("OK"\) && list\.isAttachedToWindow\(\)\) \{
storageFolderRow	a free is no notice, no session ROUTINE, a failure a WARNING	long freed = StorageFolders\.freedBytes\(r\);\s*if \(freed < 0\) noticeSheet\("NONE"\.equals\(r\) \? PopupSheet\.Tone\.ROUTINE : PopupSheet\.Tone\.WARNING,\s*StorageFolders\.freeMessage\(r, humanBytes\(Math\.max\(freed, 0\)\)\)\);\s*if \(freed > 0 && list\.isAttachedToWindow\(\)\)
addDeleteFolderLink	no plan is a WARNING, nothing to delete ROUTINE	if \(plan == null\) noticeSheet\(PopupSheet\.Tone\.WARNING, DeleteFolderPlan\.FAILED\);\s*else noticeSheet\(PopupSheet\.Tone\.ROUTINE, DeleteFolderPlan\.NOTHING\);\s*return;
addDeleteFolderLink	a delete or a changed plan is ROUTINE, a failure a WARNING	noticeSheet\(DeleteFolderPlan\.deleted\(r\) > 0 \|\| "ERR-PLAN"\.equals\(r\)\s*\? PopupSheet\.Tone\.ROUTINE : PopupSheet\.Tone\.WARNING,\s*DeleteFolderPlan\.applyMessage\(r, plan\.count\)\);
storageAppRow	job is ROUTINE, the rest a WARNING	noticeSheet\("job"\.equals\(verdict\) \? PopupSheet\.Tone\.ROUTINE : PopupSheet\.Tone\.WARNING,\s*FreeOnPhone\.message\(verdict\)\);\s*free\.setEnabled\(true\);
applyStorageDrop	a saved drop and no session are ROUTINE, the rest a WARNING	final boolean noSession = !ok && r\.startsWith\("NONE"\);.*noticeSheet\(saved \|\| noSession \? PopupSheet\.Tone\.ROUTINE : PopupSheet\.Tone\.WARNING,\s*StorageDropCopy\.line\(ok, saved, r, rep\.failed\(\), rep\.reason\(\), keptLabel\(pkg\)\)\);
showPlans	no browser is a ROUTINE sheet	noticeSheet\(PopupSheet\.Tone\.ROUTINE, "No browser here — scan the QR with another device"\);
addCreditsScreen	the scanner failure is a WARNING sheet	noticeSheet\(PopupSheet\.Tone\.WARNING, "Couldn't open the scanner\."\);
EOF
)

# pins <ProfileActivity.java> <SheetDialog.java> -> 0 when every pin holds, 1 (with each reason) when not.
pins() {
  local paf dlf bad=0 b m hp last row ln n what re
  [ -f "$2" ] || { echo "  FAIL  S4 SheetDialog.java does not exist" >&2; return 1; }
  paf=$(mktemp -p "$W") || return 1
  dlf=$(mktemp -p "$W") || return 1
  code "$1" > "$paf"
  code "$2" > "$dlf"

  for m in showNotice handlePromoteReply; do
    b=$(meth "$paf" "$m")
    [ -n "$b" ] || { echo "  FAIL  S1 $m( not found" >&2; bad=1; continue; }
    has "$b" "AlertDialog.Builder" && { echo "  FAIL  S1 $m holds an AlertDialog.Builder" >&2; bad=1; }
  done

  b=$(meth "$paf" showNotice)
  has "$b" "android.app.Dialog d = SheetDialog.confirm(this, NoticeSheets.notDone(msg), null, null);" \
    || { echo "  FAIL  S2 showNotice does not show NoticeSheets.notDone(msg) through SheetDialog.confirm" >&2; bad=1; }
  has "$b" "if (d != null) d.setCancelable(false);" \
    || { echo "  FAIL  S2 showNotice does not call setCancelable(false) on the returned dialog" >&2; bad=1; }

  hp=$(meth "$paf" handlePromoteReply)
  b=$(arm "$hp" EXISTS)
  has "$b" "SheetDialog.confirm(this, NoticeSheets.saveExists(PromoteCopy.text(r)), null, null);" \
    || { echo "  FAIL  S3 the EXISTS arm does not show NoticeSheets.saveExists(PromoteCopy.text(r))" >&2; bad=1; }
  has "$b" "if (d != null) d.setOnDismissListener(x -> showSaveCeremony());" \
    || { echo "  FAIL  S3 the EXISTS arm's dismiss listener does not reopen the ceremony (showSaveCeremony())" >&2; bad=1; }
  has "$b" "showConfirm()" && { echo "  FAIL  S3 the EXISTS arm calls showConfirm()" >&2; bad=1; }
  b=$(arm "$hp" SPLIT)
  has "$b" "SheetDialog.confirm(this, NoticeSheets.saveSplit(PromoteCopy.text(r)), null, null);" \
    || { echo "  FAIL  S3 the SPLIT arm does not show NoticeSheets.saveSplit(PromoteCopy.text(r))" >&2; bad=1; }
  has "$b" "if (d != null) d.setOnDismissListener(x -> showConfirm());" \
    || { echo "  FAIL  S3 the SPLIT arm's dismiss listener does not return to the hub (showConfirm())" >&2; bad=1; }

  # S6: no Toast in each method that held one of NWP-20261225-17's toasts, and each of its sites by kind.
  for m in $S6_METHODS; do
    b=$(meth "$paf" "$m")
    [ -n "$b" ] || { echo "  FAIL  S6 $m( not found" >&2; bad=1; continue; }
    has "$b" "Toast" && { echo "  FAIL  S6 $m holds a Toast" >&2; bad=1; }
  done
  while IFS=$'\t' read -r m what re; do
    [ -n "$m" ] || continue
    b=$(meth "$paf" "$m")
    rx "$b" "$re" || { echo "  FAIL  S6 $m site: $what" >&2; bad=1; }
  done <<<"$S6_SITES"

  # S7: no Toast in each method that held one of NWP-20261225-18's toasts. The scanner's own controls first.
  if toast 'ProfileReplies.tzToast(saved, reply, olson);' || ! toast 'android.widget.Toast.makeText(this, t, 1).show();'; then
    echo "  FAIL  S7 the Toast scanner does not tell Toast from tzToast" >&2; bad=1
  fi
  for m in $S7_METHODS; do
    b=$(meth "$paf" "$m")
    [ -n "$b" ] || { echo "  FAIL  S7 $m( not found" >&2; bad=1; continue; }
    toast "$b" && { echo "  FAIL  S7 $m holds a Toast" >&2; bad=1; }
  done

  # S8: the sites no other suite pins, by kind; each line once in its method, and no more notices than its lines.
  while IFS= read -r row; do
    m=${row%%|*}; ln=${row#*|}
    b=$(meth "$paf" "$m")
    n=$(printf '%s\n' "$b" | awk -v l="$ln" '{ sub(/^[[:space:]]+/, "") } $0 == l { c++ } END { print c + 0 }')
    [ "$n" -eq 1 ] || { echo "  FAIL  S8 $m does not hold, once, the line: $ln" >&2; bad=1; }
  done <<<"$S8_LINES"
  for m in showVpnPicker writeSealHold writeSaveMode showReclaimDialog turnPlayOn turnPlayOff openPlayPage hsTap; do
    b=$(meth "$paf" "$m")
    n=$(printf '%s\n' "$b" | grep -o 'noticeSheet(' | wc -l)
    ln=$(printf '%s\n' "$S8_LINES" | grep -c "^$m|.*noticeSheet(")
    [ "$m" = hsTap ] && ln=3   # + the refused START (tests/hotspot pins its WARNING tone)
    [ "$n" -eq "$ln" ] || { echo "  FAIL  S8 $m calls noticeSheet( $n times, not $ln" >&2; bad=1; }
  done

  b=$(meth "$dlf" confirm)
  [ -n "$b" ] || { echo "  FAIL  S4 SheetDialog.confirm( not found" >&2; bad=1; }
  has "$b" "return confirmSheet(ctx, m, actions, onLink, false);" \
    || { echo "  FAIL  S4 SheetDialog.confirm does not return confirmSheet(ctx, m, actions, onLink, false)" >&2; bad=1; }
  b=$(meth "$dlf" confirmSheet)
  [ -n "$b" ] || { echo "  FAIL  S4 SheetDialog.confirmSheet( not found" >&2; bad=1; }
  last=$(printf '%s\n' "$b" | sed -e '$d' | awk 'NF { l = $0 } END { sub(/^[[:space:]]+/, "", l); print l }')
  [ "$last" = "return dlg;" ] \
    || { echo "  FAIL  S4 SheetDialog.confirmSheet's last statement is '$last', not 'return dlg;'" >&2; bad=1; }
  b=$(meth "$paf" noticeSheet)
  [ "$b" = "$NOTICE_SHEET" ] || { echo "  FAIL  S5 noticeSheet is not the shared helper" >&2; bad=1; }
  [ "$bad" -eq 0 ]
}

# notoast <chooser dir> -> 0 when no *.java under the dir, its tests/ subtree excepted, holds a whole-word Toast
# outside comments (S9), 1 (with each file) when one does or when a control fails. The real tree does not change in a
# run, so its first scan is kept and replayed (the pa, notice and dialog mutants check it again with no new scan).
NOTOAST_REAL_RC=""; NOTOAST_REAL_OUT=""
notoast() {
  if [ "$1" = "$CHOOSER" ]; then
    if [ -z "$NOTOAST_REAL_RC" ]; then
      NOTOAST_REAL_OUT=$(notoast_scan "$1" 2>&1); NOTOAST_REAL_RC=$?
    fi
    [ -z "$NOTOAST_REAL_OUT" ] || printf '%s\n' "$NOTOAST_REAL_OUT" >&2
    return "$NOTOAST_REAL_RC"
  fi
  notoast_scan "$1"
}
notoast_scan() {
  local dir="$1" f rel n=0 bad=0 sawpa=no sawca=no
  [ -d "$dir" ] || { echo "  FAIL  S9 the scan did not see $dir" >&2; return 1; }
  while IFS= read -r -d '' f; do
    rel=${f#"$dir"/}
    n=$((n + 1))
    case "$rel" in
      src/com/nowhere/chooser/ProfileActivity.java) sawpa=yes ;;
      src/com/nowhere/chooser/ChooserActivity.java) sawca=yes ;;
    esac
    toast "$(code "$f")" && { echo "  FAIL  S9 $rel holds a Toast" >&2; bad=1; }
  done < <(find "$dir" -path "$dir/tests" -prune -o -type f -name '*.java' -print0 | sort -z)
  [ "$n" -ge 100 ] || { echo "  FAIL  S9 the scan saw $n files, not at least 100" >&2; bad=1; }
  [ "$sawpa" = yes ] || { echo "  FAIL  S9 the scan did not see src/com/nowhere/chooser/ProfileActivity.java" >&2; bad=1; }
  [ "$sawca" = yes ] || { echo "  FAIL  S9 the scan did not see src/com/nowhere/chooser/ChooserActivity.java" >&2; bad=1; }
  [ "$bad" -eq 0 ]
}

# check_all <PopupSheet.java> <NoticeSheets.java> <ProfileActivity.java> <SheetDialog.java> [<chooser dir>] -> 0 when
# the cases and every pin pass, 1 when one fails, 3 when the classes did not compile. The chooser dir is S9's scan
# root (default core/chooser).
check_all() {
  local rc
  suite "$1" "$2"; rc=$?
  [ "$rc" -eq 3 ] && return 3
  pins "$3" "$4" || rc=1
  notoast "${5:-$CHOOSER}" || rc=1
  return "$rc"
}

echo "== NoticeSheets, showNotice, handlePromoteReply, SheetDialog.confirm"
check_all "$POPUP" "$NOTICE" "$PA" "$DIALOG"; rc=$?
[ "$rc" -eq 0 ] || { echo "FAILED"; exit 1; }
echo "ok: cases + pins S1-S9"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its own assertion -- a mutant that does not compile or does not apply proves nothing)"
mut() { # mut <label> <notice|pa|dialog|tree:<path under core/chooser>> <the assertion that must convict it> <perl-expr>
        #     [<a second text the output must hold>]
  local d c rc orig out
  d=$(mktemp -d -p "$W") || return 1
  case "$2" in
    notice) orig="$NOTICE" ;;
    dialog) orig="$DIALOG" ;;
    tree:*) orig="$CHOOSER/${2#tree:}" ;;
    *) orig="$PA" ;;
  esac
  case "$2" in
    tree:*)
      [ -f "$orig" ] || { echo "  ERROR     $1 -- $orig does not exist"; rm -rf "$d"; return 1; }
      cp -R "$CHOOSER" "$d/chooser" && rm -rf "$d/chooser/tests" \
        || { echo "  ERROR     $1 -- the chooser copy failed"; rm -rf "$d"; return 1; }
      c="$d/chooser/${2#tree:}" ;;
    *) c="$d/$(basename "$orig")"; cp "$orig" "$c" ;;
  esac
  if ! perl -0pi -e "$4" "$c"; then echo "  ERROR     $1 -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  case "$2" in
    notice) out=$(check_all "$POPUP" "$c" "$PA" "$DIALOG" 2>&1); rc=$? ;;
    dialog) out=$(check_all "$POPUP" "$NOTICE" "$PA" "$c" 2>&1); rc=$? ;;
    tree:*) out=$(check_all "$POPUP" "$NOTICE" "$PA" "$DIALOG" "$d/chooser" 2>&1); rc=$? ;;
    *) out=$(check_all "$POPUP" "$NOTICE" "$c" "$DIALOG" 2>&1); rc=$? ;;
  esac
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
  case "$out" in
    *"FAIL  $3"*) ;;
    *) echo "  WRONG     $1 -- it failed, but not on '$3':"; printf '%s\n' "$out" | grep -F FAIL | head -3; return 1 ;;
  esac
  if [ -n "${5:-}" ]; then
    case "$out" in
      *"$5"*) ;;
      *) echo "  WRONG     $1 -- it failed on '$3', but the output does not hold '$5'"; return 1 ;;
    esac
  fi
  echo "  convicted $1 -- FAIL  $3"
  return 0
}

# rules_new <perl-expr on ProfileActivity.java> <expected NEW line> -> 0 when test-popup-rules.sh, run on a copy of the
# chooser sources with the mutation, fails and reports the NEW line.
rules_new() {
  local d out rc
  command -v python3 >/dev/null 2>&1 || { echo "  ERROR     test-popup-rules.sh needs python3, and there is none"; return 1; }
  d=$(mktemp -d -p "$W") || return 1
  cp -R "$SRC" "$d/src" || { rm -rf "$d"; return 1; }
  perl -0pi -e "$1" "$d/src/ProfileActivity.java" || { echo "  ERROR     perl failed on the rules mutation"; rm -rf "$d"; return 1; }
  if cmp -s "$PA" "$d/src/ProfileActivity.java"; then echo "  INERT     the rules mutation changed nothing"; rm -rf "$d"; return 1; fi
  out=$(TMPDIR="$W" SRC_DIR="$d/src" bash "$RULES" 2>&1); rc=$?
  rm -rf "$d"
  [ "$rc" -ne 0 ] || { echo "  SURVIVED  test-popup-rules.sh passed the mutant"; return 1; }
  case "$out" in
    *"$2"*) echo "  convicted test-popup-rules.sh -- $2"; return 0 ;;
  esac
  echo "  WRONG     test-popup-rules.sh failed, but not with '$2':"; printf '%s\n' "$out" | tail -5
  return 1
}
# rules_pass <perl-expr on ProfileActivity.java> -> 0 when test-popup-rules.sh still passes the changed tree.
rules_pass() {
  local d out rc
  command -v python3 >/dev/null 2>&1 || { echo "  ERROR     test-popup-rules.sh needs python3, and there is none"; return 1; }
  d=$(mktemp -d -p "$W") || return 1
  cp -R "$SRC" "$d/src" || { rm -rf "$d"; return 1; }
  perl -0pi -e "$1" "$d/src/ProfileActivity.java" || { echo "  ERROR     perl failed on the rules mutation"; rm -rf "$d"; return 1; }
  if cmp -s "$PA" "$d/src/ProfileActivity.java"; then echo "  INERT     the rules mutation changed nothing"; rm -rf "$d"; return 1; fi
  out=$(TMPDIR="$W" SRC_DIR="$d/src" bash "$RULES" 2>&1); rc=$?
  rm -rf "$d"
  [ "$rc" -eq 0 ] || { echo "  WRONG     test-popup-rules.sh failed on H2:"; printf '%s\n' "$out"; return 1; }
  echo "  ok: test-popup-rules.sh passes H2"
  return 0
}

T=$'\t'
BUILDER='    private void showNotice(String msg) {\n        new android.app.AlertDialog.Builder(this).setMessage(msg).setPositiveButton("OK", null).show();\n'
fails=0
mut "M1 a title emptied"                         notice "saveExists title"     's/SAVE_EXISTS_TITLE = "Not saved yet";/SAVE_EXISTS_TITLE = "";/' || fails=$((fails+1))
mut "M2 Got it made OUTLINED"                    notice "notDone one Got it"   's/PopupSheet\.GOT_IT, PopupSheet\.Style\.GREEN_FILLED/PopupSheet.GOT_IT, PopupSheet.Style.OUTLINED/' || fails=$((fails+1))
mut "M3 notDone's tone made ROUTINE"             notice "notDone tone"         's/(notDone\(String msg\) \{ return gotIt\(PopupSheet\.Tone\.)WARNING/${1}ROUTINE/' || fails=$((fails+1))
mut "M8 saveSplit's tone made DESTRUCTIVE"       notice "saveSplit violations" 's/(saveSplit\(String msg\) \{ return gotIt\(PopupSheet\.Tone\.)WARNING/${1}DESTRUCTIVE/' \
  'a lone "Got it" is only for the routine or the warning tone' || fails=$((fails+1))
mut "M4 setCancelable(false) removed"            pa     "S2 showNotice"        's/\n        if \(d != null\) d\.setCancelable\(false\);//' || fails=$((fails+1))
mut "M5 the EXISTS listener calls showConfirm()" pa     "S3 the EXISTS arm"    's/d\.setOnDismissListener\(x -> showSaveCeremony\(\)\);/d.setOnDismissListener(x -> showConfirm());/' || fails=$((fails+1))
# M6: the chooser would not compile either (confirmSheet returns Dialog, so a missing return is a javac error); the
# pins read text, so this suite still names S4.
mut "M6 return dlg; removed from confirmSheet"   dialog "S4 SheetDialog.confirmSheet's last" 's/(        show\(dlg, panel, held\);\n)        return dlg;\n/$1/' || fails=$((fails+1))
mut "M7 an OK builder put back in showNotice"    pa     "S1 showNotice"        "s/    private void showNotice\\(String msg\\) \\{\\n/$BUILDER/" || fails=$((fails+1))
mut "H1 noticeSheet's isFinishing guard dropped" pa "S5 noticeSheet is not the shared helper" 's/(words\.isEmpty\(\)) \|\| isFinishing\(\) \|\|/$1 ||/' || fails=$((fails+1))
mut "H2 noticeSheet's Got it outlined" pa "S5 noticeSheet is not the shared helper" 's/(PopupSheet\.GOT_IT, PopupSheet\.Style\.)GREEN_FILLED(\)\)\), null, null\);)/${1}OUTLINED$2/' || fails=$((fails+1))
rules_pass 's/(PopupSheet\.GOT_IT, PopupSheet\.Style\.)GREEN_FILLED(\)\)\), null, null\);)/${1}OUTLINED$2/' || fails=$((fails+1))
# NWP-20261225-17: the 35 ProfileActivity sites at lines 1250-10678 (S6).
mut "P1 Profile failure restored as Toast (doColdLock)" pa "S6 doColdLock holds a Toast" \
  's/noticeSheet\(PopupSheet\.Tone\.WARNING, "Couldn\x27t lock this session\. Try again\."\);/android.widget.Toast.makeText(this, "Couldn\x27t lock this session. Try again.", android.widget.Toast.LENGTH_LONG).show();/' || fails=$((fails+1))
mut "P2 Profile failure uses ROUTINE (doColdLock)" pa "S6 doColdLock site: the failed lock is a WARNING sheet" \
  's/noticeSheet\(PopupSheet\.Tone\.WARNING, "Couldn\x27t lock this session/noticeSheet(PopupSheet.Tone.ROUTINE, "Couldn\x27t lock this session/' || fails=$((fails+1))
mut "P3 Profile echo restored as sheet (runTieVerb)" pa "S6 runTieVerb site: a tie is no notice" \
  's/(if \(r\.startsWith\("OK"\)\) \{\n\s*)showPhoneTie\(\);/${1}noticeSheet(PopupSheet.Tone.ROUTINE, "Tied to this phone");\n                    showPhoneTie();/' || fails=$((fails+1))
mut "P4 Profile echo restored as sheet (mediaAppRow)" pa "S6 mediaAppRow site" \
  's/(\n(\s*)new Thread\(\(\) -> sendDaemon\("PIN-MATERIALIZE\\n"\)\)\.start\(\);(?:\s*\/\/[^\n]*)?\n\s*if \(onToggle != null\))/\n$2noticeSheet(PopupSheet.Tone.ROUTINE, appLabel(app) + " will stream on demand");$1/' || fails=$((fails+1))
mut "P5 Profile BACK reply all ROUTINE (promoteBackTone)" pa "S6 promoteBackTone site: ERR-NAME is a WARNING" \
  's/return "ERR-NAME"\.equals\(r\) \? PopupSheet\.Tone\.WARNING : /return /' || fails=$((fails+1))
mut "P6 Profile storage failure uses ROUTINE (renderStorageList)" pa "S6 renderStorageList site" \
  's/noticeSheet\(PopupSheet\.Tone\.WARNING, "Couldn\x27t free space/noticeSheet(PopupSheet.Tone.ROUTINE, "Couldn\x27t free space/' || fails=$((fails+1))
mut "P7 Profile no-session dead end uses WARNING (applyStorageDrop)" pa "S6 applyStorageDrop site: a saved drop and no session are ROUTINE" \
  's/noticeSheet\(saved \|\| noSession \? /noticeSheet(saved ? /' || fails=$((fails+1))
rules_new "s/    private void showNotice\\(String msg\\) \\{\\n/$BUILDER/" \
  "NEW: ProfileActivity.java${T}showNotice${T}R1${T}OK (baseline 0, found 1)" || fails=$((fails+1))
# NWP-20261225-18: the sites at lines 11386-17392 (S7, S8).
mut "C1 a failure restored as a Toast (openPlayPage)" pa "S7 openPlayPage holds a Toast" 's/noticeSheet\(PopupSheet\.Tone\.WARNING, ("Couldn.t open Play Store\.")\);/android.widget.Toast.makeText(this, $1, android.widget.Toast.LENGTH_SHORT).show();/' || fails=$((fails+1))
mut "C2 a failure changed to ROUTINE (the VPN choice not saved)" pa "S8 showVpnPicker does not hold, once, the line: else noticeSheet(PopupSheet.Tone.WARNING" 's/else noticeSheet\(PopupSheet\.Tone\.WARNING, ("Couldn.t save the VPN choice)/else noticeSheet(PopupSheet.Tone.ROUTINE, $1/' || fails=$((fails+1))
mut "C3 a live echo restored as a sheet (a confirmed hotspot off)" pa "S8 hsTap does not hold, once, the line: else if (on)" 's/else if \(on\) (noticeSheet\(PopupSheet\.Tone\.ROUTINE, Hotspot\.toast\(type, on, reply\)\);)/else $1/' || fails=$((fails+1))
mut "C4 an unknown after-save outcome at ROUTINE (seal hold)" pa "S8 writeSealHold does not hold, once, the line: final PopupSheet.Tone tone" 's/(final PopupSheet\.Tone tone = )"ERR"\.equals\(reply\) \? PopupSheet\.Tone\.ROUTINE : PopupSheet\.Tone\.WARNING;/${1}PopupSheet.Tone.ROUTINE;/' || fails=$((fails+1))
mut "C5 a second notice added to turnPlayOff" pa "S8 turnPlayOff calls noticeSheet( 2 times, not 1" 's/(    private void turnPlayOff\(\) \{\n)/$1        noticeSheet(PopupSheet.Tone.ROUTINE, "x");\n/' || fails=$((fails+1))
# NWP-20261226-09: the whole chooser holds no Toast (S9).
mut "T1 a Toast in MobileData" tree:src/com/nowhere/chooser/MobileData.java "S9 src/com/nowhere/chooser/MobileData.java holds a Toast" \
  's/(    static String applyToast\(boolean on, String reply, boolean stillChosen\) \{)/    static void t(android.content.Context c) { android.widget.Toast.makeText(c, "x", android.widget.Toast.LENGTH_SHORT).show(); }\n$1/' || fails=$((fails+1))
mut "T2 a Toast import in the vendored mms tree" tree:mms/com/google/android/mms/ContentType.java "S9 mms/com/google/android/mms/ContentType.java holds a Toast" \
  's/^(package com\.google\.android\.mms;\n)/${1}import android.widget.Toast;\n/m' || fails=$((fails+1))
mut "T3 a Toast behind a trailing comment" tree:src/com/nowhere/chooser/GateShade.java "S9 src/com/nowhere/chooser/GateShade.java holds a Toast" \
  's/(\n(\s*))(return GateAirplane\.toast\(want, seen\);)/$1android.widget.Toast.makeText(null, "x", 0).show(); \/\/ shown$1$3/' || fails=$((fails+1))
# T4 is a control, not a mutant: a Toast in a comment only must pass S9.
t4() {
  local d f out
  d=$(mktemp -d -p "$W") || return 1
  cp -R "$CHOOSER" "$d/chooser" && rm -rf "$d/chooser/tests" || { echo "  ERROR     T4 -- the chooser copy failed"; rm -rf "$d"; return 1; }
  f="$d/chooser/src/com/nowhere/chooser/FreeOnPhone.java"
  perl -0pi -e 's/(\n\}\s*)\z/\n    \/\/ a Toast in a comment$1/' "$f" || { echo "  ERROR     T4 -- perl failed"; rm -rf "$d"; return 1; }
  if cmp -s "$CHOOSER/src/com/nowhere/chooser/FreeOnPhone.java" "$f"; then echo "  INERT     T4 -- the change changed nothing"; rm -rf "$d"; return 1; fi
  if out=$(notoast "$d/chooser" 2>&1); then rm -rf "$d"; echo "  ok: S9 ignores a Toast in a comment"; return 0; fi
  rm -rf "$d"
  echo "  WRONG     T4 a comment-only Toast failed S9:"; printf '%s\n' "$out"
  return 1
}
t4 || fails=$((fails+1))
# T5 deletes the file, so it applies no perl to it: a variant of mut's tree target.
t5() {
  local d out rc want="S9 the scan did not see src/com/nowhere/chooser/ProfileActivity.java"
  d=$(mktemp -d -p "$W") || return 1
  cp -R "$CHOOSER" "$d/chooser" && rm -rf "$d/chooser/tests" || { echo "  ERROR     T5 -- the chooser copy failed"; rm -rf "$d"; return 1; }
  rm -f "$d/chooser/src/com/nowhere/chooser/ProfileActivity.java"
  if [ -e "$d/chooser/src/com/nowhere/chooser/ProfileActivity.java" ]; then echo "  INERT     T5 -- the delete changed nothing"; rm -rf "$d"; return 1; fi
  out=$(check_all "$POPUP" "$NOTICE" "$PA" "$DIALOG" "$d/chooser" 2>&1); rc=$?
  rm -rf "$d"
  case "$rc" in 0) echo "  SURVIVED  T5 the scan root emptied"; return 1 ;; 1) ;; *) echo "  BROKEN    T5 (rc=$rc)"; return 1 ;; esac
  case "$out" in
    *"FAIL  $want"*) echo "  convicted T5 the scan root emptied -- FAIL  $want"; return 0 ;;
  esac
  echo "  WRONG     T5 -- it failed, but not on '$want':"; printf '%s\n' "$out" | grep -F FAIL | head -3
  return 1
}
t5 || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted (M7 by test-popup-rules.sh too; H2 passes it)" \
  || { echo "== $fails mutation(s) not convicted"; exit 1; }
