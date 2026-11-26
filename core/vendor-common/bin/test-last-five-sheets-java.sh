#!/usr/bin/env bash
# test-last-five-sheets-java.sh [--mutate] -- the last five plain dialogs outside the gate's report are design A sheets
# with today's words, run under javac (NWP-20261211-22; docs/backlog.md, "Seven popups are still plain dialogs, outside
# the bottom-sheet design: ...").
#
# WHY THIS IS COMMITTED. The gate's "Notices", the build warning, the Private DNS downgrade prompt (on the gate and in a
# session) and Profile's working box were still AlertDialogs after every other popup moved to the sheet. They are now
# models: GateNoticeSheets.notices(), BuildWarningNotice.sheet(), PrivateDnsDowngrade.sheet() and PopupSheet.Working,
# which SheetDialog draws. Three forms are drafts for Chester's mockup: the working sheet, the amber build warning with
# a lone green Continue (PopupSheet's warning-notice rule now takes CONTINUE beside GOT_IT), and Stay private first.
# PopupSheet, GateNoticeSheets (with BindingsRepair), BuildWarningNotice and PrivateDnsDowngrade are pure, and are
# compiled here as they are with LastFiveSheetsCases (C1). Source pins (comments stripped) hold what the cases cannot:
#   S1 refreshBuildWarningNotice and showNoticePopup, and the whole of ProfileActivity, PrivateDnsWatch and
#      PrivateDnsPromptActivity, hold no AlertDialog;
#   S2 the build warning is SheetDialog.confirmHeld on BuildWarningNotice.sheet(), whose slot 0 sets buildWarningDismissed;
#   S3 both DNS sheets are confirmHeld on PrivateDnsDowngrade.sheet(), slot 0 onStay / CHOICE_STAY and slot 1 onContinue /
#      CHOICE_CONTINUE, and each sets its dismiss listener (the gate's onDismissed, the session's finish());
#   S4 showWorking returns SheetDialog.working( on a PopupSheet.Working of its sentence, as an android.app.Dialog;
#   S5 SheetDialog.working is held (show(dlg, panel, true)), draws the SpinnerIcon and no buttons, and returns null for a
#      null model;
#   S6 showNoticePopup puts its lines in SheetDialog.slot on GateNoticeSheets.notices(), keeps the sheet in noticePopup,
#      draws them in GatePalette.active() ink and accent, and caps their box at 60% of the display height.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below;
# the version is printed first so the log proves which compiler ran.
#
#   bash test-last-five-sheets-java.sh            # the cases + the pins
#   bash test-last-five-sheets-java.sh --mutate   # ... plus broken copies that must each FAIL on their named assertion
# SRC=<dir> points the suite at another copy of the chooser's source dir.
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="${SRC:-$root/core/chooser/src/com/nowhere/chooser}"
CASES="$root/core/chooser/tests/last-five-sheets/LastFiveSheetsCases.java"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
PURE="PopupSheet GateNoticeSheets BindingsRepair BuildWarningNotice PrivateDnsDowngrade"
PINNED="ChooserActivity ProfileActivity PrivateDnsWatch PrivateDnsPromptActivity SheetDialog"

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
command -v python3 >/dev/null 2>&1 || { echo "FAIL: this suite needs python3, and there is none" >&2; exit 2; }
[ -f "$CASES" ] || { echo "FAIL: missing $CASES" >&2; exit 2; }
for f in $PURE $PINNED; do [ -f "$SRC/$f.java" ] || { echo "FAIL: missing $SRC/$f.java" >&2; exit 2; }; done

cat >"$W/pins.py" <<'PY'
import os, re, sys

src = sys.argv[1]


def strip(t):
    """Drop // and /* */ comments; string and char literals are kept."""
    out, i, n = [], 0, len(t)
    while i < n:
        c = t[i]
        if c in "\"'":
            j = i + 1
            while j < n and t[j] != c:
                j += 2 if t[j] == "\\" else 1
            out.append(t[i:j + 1])
            i = j + 1
        elif t.startswith("//", i):
            j = t.find("\n", i)
            i = n if j < 0 else j
        elif t.startswith("/*", i):
            j = t.find("*/", i + 2)
            i = n if j < 0 else j + 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def read(name):
    with open(os.path.join(src, name + ".java"), encoding="utf-8") as f:
        return strip(f.read())


def body(text, sig):
    """The braces of the one member whose declaration matches sig, else None."""
    found = list(re.finditer(sig, text))
    if len(found) != 1:
        return None
    j = text.find("{", found[0].end() - 1)
    depth = 0
    for k in range(j, len(text)):
        if text[k] == "{":
            depth += 1
        elif text[k] == "}":
            depth -= 1
            if depth == 0:
                return text[j:k + 1]
    return None


fails = []


def ok(cond, what):
    print(("  ok    " if cond else "  FAIL  ") + what)
    if not cond:
        fails.append(what)


ca, pa, pw, pp, sd = (read(n) for n in ("ChooserActivity", "ProfileActivity", "PrivateDnsWatch",
                                        "PrivateDnsPromptActivity", "SheetDialog"))
rb = body(ca, r"private void refreshBuildWarningNotice\(\) \{")
np = body(ca, r"private void showNoticePopup\(\) \{")
gs = body(pw, r"private boolean showGate\(long token\) \{")
oc = body(pp, r"protected void onCreate\(Bundle b\) \{")
sw = body(pa, r"private android\.app\.Dialog showWorking\(String msg\) \{")
wk = body(sd, r"static Dialog working\(Context ctx, PopupSheet\.Working m\) \{")
WS = r"\s*"

# S1
for name, text in (("refreshBuildWarningNotice", rb), ("showNoticePopup", np)):
    ok(text is not None and "AlertDialog" not in text, "S1 %s is found and holds no AlertDialog" % name)
for name, text in (("ProfileActivity", pa), ("PrivateDnsWatch", pw), ("PrivateDnsPromptActivity", pp)):
    ok("AlertDialog" not in text, "S1 %s holds no AlertDialog" % name)

# S2
ok(rb is not None and re.search(r"buildWarningDialog = SheetDialog\.confirmHeld\(this," + WS
                                + r"BuildWarningNotice\.sheet\(\)," + WS + r"new Runnable\[\]" + WS + r"\{" + WS
                                + r"\(\) -> buildWarningDismissed = true" + WS + r"\}\);", rb) is not None,
   "S2 the build warning is confirmHeld on BuildWarningNotice.sheet() and its slot 0 sets buildWarningDismissed")
ok(re.search(r"private android\.app\.Dialog buildWarningDialog;", ca) is not None,
   "S2 buildWarningDialog is an android.app.Dialog")

# S3
ok(gs is not None and re.search(r"Dialog d = SheetDialog\.confirmHeld\(a," + WS + r"PrivateDnsDowngrade\.sheet\(\),"
                                + WS + r"new Runnable\[\]" + WS + r"\{" + WS + r"\(\) -> gate\.onStay\(token\)," + WS
                                + r"\(\) -> gate\.onContinue\(token\)" + WS + r"\}\);", gs) is not None,
   "S3 the gate's sheet puts onStay in slot 0 and onContinue in slot 1")
ok(gs is not None and re.search(r"if \(d == null\) return false;" + WS
                                + r"d\.setOnDismissListener\(x -> gate\.onDismissed\(token\)\);" + WS + r"dialog = d;" + WS
                                + r"return true;", gs) is not None,
   "S3 the gate's sheet sets its dismiss listener to gate.onDismissed(token) and is kept in dialog")
ok(oc is not None and re.search(r"dialog = SheetDialog\.confirmHeld\(this," + WS + r"PrivateDnsDowngrade\.sheet\(\),"
                                + WS + r"new Runnable\[\]" + WS + r"\{" + WS
                                + r"\(\) -> send\(PrivateDnsDowngrade\.CHOICE_STAY\)," + WS
                                + r"\(\) -> send\(PrivateDnsDowngrade\.CHOICE_CONTINUE\)" + WS + r"\}\);", oc) is not None,
   "S3 the session's sheet puts CHOICE_STAY in slot 0 and CHOICE_CONTINUE in slot 1")
ok(oc is not None and "dialog.setOnDismissListener(d -> finish());" in oc,
   "S3 the session's sheet sets its dismiss listener to finish()")

# S4
ok(sw is not None and re.fullmatch(r"\{" + WS + r"return SheetDialog\.working\(this, new PopupSheet\.Working\(msg\)\);"
                                   + WS + r"\}", sw) is not None,
   "S4 showWorking returns SheetDialog.working( on new PopupSheet.Working(msg), as an android.app.Dialog")
ok(len(re.findall(r"final android\.app\.Dialog working =\s*showWorking\(", pa)) == 4
   and len(re.findall(r"=\s*showWorking\(", pa)) == 4,
   "S4 the four callers hold the working sheet as an android.app.Dialog")

# S5
ok(wk is not None and re.search(r"if \(m == null\) return null;", wk) is not None
   and "show(dlg, panel, true);" in wk and "new SpinnerIcon(ctx, p)" in wk and "buttons(" not in wk
   and "warn(PopupSheet.violations(m));" in wk,
   "S5 SheetDialog.working is held, draws the SpinnerIcon and no buttons, and returns null for a null model")

# S6
ok(np is not None and "noticePopup = SheetDialog.slot(this, GateNoticeSheets.notices(), box, new Runnable[] { null });" in np,
   "S6 showNoticePopup keeps SheetDialog.slot on GateNoticeSheets.notices() in noticePopup")
ok(np is not None and "final GatePalette pal = GatePalette.active();" in np and "line.setTextColor(pal.ink);" in np
   and "inbox.setTextColor(pal.accent);" in np and "dialogContext()" not in np,
   "S6 the notice lines take GatePalette.active() ink and accent, not the dialog theme")
ok(np is not None and "getDisplayMetrics().heightPixels * 60 / 100" in np
   and "box.addView(scroll," in np, "S6 the box caps the lines' ScrollView at 60% of the display height")
ok(re.search(r"private android\.app\.Dialog noticePopup;", ca) is not None, "S6 noticePopup is an android.app.Dialog")
sys.exit(1 if fails else 0)
PY

# suite <src dir> -> 0 pass, 1 a case or a pin failed (the only code that convicts a mutant), 3 it did not compile.
suite() {
  local s="$1" d rc=0 f
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src" "$d/out"
  for f in $PURE; do cp "$s/$f.java" "$d/src/"; done
  cp "$CASES" "$d/src/"
  if "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d"/src/*.java >"$d/javac.log" 2>&1; then
    "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.LastFiveSheetsCases || rc=1
  else
    cat "$d/javac.log"; echo "  FAIL  C1 the pure classes and the cases did not compile"; rc=3
  fi
  python3 -I "$W/pins.py" "$s" || { [ "$rc" -eq 0 ] && rc=1; }
  rm -rf "$d"
  return "$rc"
}

echo "== $SRC"
suite "$SRC"; rc=$?
[ "$rc" -eq 0 ] || { echo "FAILED (rc=$rc)"; exit 1; }
echo "PASS: C1 and S1-S6"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its own assertion -- a mutant that does not apply or compile proves nothing)"
fails=0
# mut <label> <file stem> <the assertion that must convict it> <perl-expr>
mut() {
  local label="$1" stem="$2" want="$3" expr="$4" d f out rc
  d=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  for f in $PURE $PINNED; do cp "$SRC/$f.java" "$d/"; done
  if ! perl -0pi -e "$expr" "$d/$stem.java"; then echo "  ERROR     $label -- perl failed"; fails=$((fails + 1)); rm -rf "$d"; return; fi
  if cmp -s "$SRC/$stem.java" "$d/$stem.java"; then echo "  INERT     $label -- the mutation changed nothing"; fails=$((fails + 1)); rm -rf "$d"; return; fi
  out=$(suite "$d" 2>&1); rc=$?
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $label"; fails=$((fails + 1)); return ;;
    1) ;;
    *) echo "  BROKEN    $label -- the mutant did not compile (rc=$rc)"; fails=$((fails + 1)); return ;;
  esac
  case "$out" in
    *"FAIL  $want"*) echo "  CONVICTED $label -- FAIL  $want" ;;
    *) echo "  WRONG     $label -- it failed, but not on '$want':"; printf '%s\n' "$out" | grep -F FAIL | head -3
       fails=$((fails + 1)) ;;
  esac
}

mut "M1 Stay private made red-outlined" PrivateDnsDowngrade "C1 dns button 0 is Stay private, green" \
  's/new PopupSheet\.Button\(STAY, PopupSheet\.Style\.GREEN_FILLED\)/new PopupSheet.Button(STAY, PopupSheet.Style.RED_OUTLINED)/'
mut "M2 the gate's DNS slots swapped" PrivateDnsWatch "S3 the gate's sheet puts onStay in slot 0" \
  's/\(\) -> gate\.onStay\(token\), \(\) -> gate\.onContinue\(token\)/() -> gate.onContinue(token), () -> gate.onStay(token)/'
mut "M3 the gate's dismiss listener dropped" PrivateDnsWatch "S3 the gate's sheet sets its dismiss listener" \
  's/\n[ \t]*d\.setOnDismissListener\(x -> gate\.onDismissed\(token\)\);//'
mut "M4 the warning-notice rule accepts any lone green label" PopupSheet \
  "C1 a warning with one green Go on breaks R_WARNING_BUTTONS" \
  's/\(GOT_IT\.equals\(buttons\.get\(0\)\.label\) \|\| CONTINUE\.equals\(buttons\.get\(0\)\.label\)\)/true/'
mut "M5 a builder left in showNoticePopup" ChooserActivity "S1 showNoticePopup is found and holds no AlertDialog" \
  's/(\n(\s+)noticePopup = SheetDialog\.slot\()/\n$2new android.app.AlertDialog.Builder(this).setTitle("Notices").show();$1/'
mut "M6 Working accepts an empty sentence" PopupSheet "C1 Working(\"\") gives R_EMPTY" \
  's/if \(w == null \|\| w\.text == null \|\| w\.text\.isEmpty\(\)\)/if (w == null || w.text == null)/'
mut "M7 the session's DNS slots swapped" PrivateDnsPromptActivity "S3 the session's sheet puts CHOICE_STAY in slot 0" \
  's/\(\) -> send\(PrivateDnsDowngrade\.CHOICE_STAY\), \(\) -> send\(PrivateDnsDowngrade\.CHOICE_CONTINUE\)/() -> send(PrivateDnsDowngrade.CHOICE_CONTINUE), () -> send(PrivateDnsDowngrade.CHOICE_STAY)/'
mut "M8 showWorking back to a plain dialog" ProfileActivity "S4 showWorking returns SheetDialog.working(" \
  's/return SheetDialog\.working\(this, new PopupSheet\.Working\(msg\)\);/android.app.Dialog d = new android.app.Dialog(this); d.show(); return d;/'
mut "M9 the working sheet closes on Back" SheetDialog "S5 SheetDialog.working is held" \
  's/(static Dialog working\(.*?)show\(dlg, panel, true\);/${1}show(dlg, panel, false);/s'
mut "M10 the build warning's Continue does not set buildWarningDismissed" ChooserActivity \
  "S2 the build warning is confirmHeld on BuildWarningNotice.sheet() and its slot 0" \
  's/new Runnable\[\] \{ \(\) -> buildWarningDismissed = true \}/new Runnable[] { null }/'
mut "M11 the build warning's button outlined" BuildWarningNotice "C1 build warning has one button, BUTTON, green" \
  's/new PopupSheet\.Button\(BUTTON, PopupSheet\.Style\.GREEN_FILLED\)/new PopupSheet.Button(BUTTON, PopupSheet.Style.OUTLINED)/'
mut "M12 the notice lines back to the dialog theme" ChooserActivity "S6 the notice lines take GatePalette.active()" \
  's/TextView line = new TextView\(this\);\n(\s+)line\.setText\(lines\.get\(i\)\);\n\s+line\.setTextColor\(pal\.ink\);/TextView line = new TextView(dialogContext());\n${1}line.setText(lines.get(i));/'

# A control that must SURVIVE: rewording a comment beside the gate's DNS sheet changes nothing the suite judges.
d=$(mktemp -d -p "$W") || exit 2
for f in $PURE $PINNED; do cp "$SRC/$f.java" "$d/"; done
perl -0pi -e 's/(\n(\s+)Dialog d = SheetDialog\.confirmHeld\(a,)/\n$2\/\/ a control comment, nothing more$1/' "$d/PrivateDnsWatch.java"
if cmp -s "$SRC/PrivateDnsWatch.java" "$d/PrivateDnsWatch.java"; then
  echo "  INERT     K1 the control did not apply"; fails=$((fails + 1))
elif suite "$d" >/dev/null 2>&1; then
  echo "  SURVIVED  K1 a comment beside the gate's DNS sheet (a control: it must survive)"
else
  echo "  WRONG     K1 a comment beside the gate's DNS sheet failed the suite"; fails=$((fails + 1))
fi
rm -rf "$d"

[ "$fails" -eq 0 ] && echo "== all 12 mutations convicted, the control survived" \
  || { echo "== $fails mutation(s) or control(s) wrong"; exit 1; }
