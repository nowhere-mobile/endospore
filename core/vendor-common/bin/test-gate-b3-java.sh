#!/usr/bin/env bash
# test-gate-b3-java.sh [--mutate] -- the B3 gate, under javac (NWP-20261211-10; docs/product-decisions.md 2026-11-20,
# "the gate is redesigned as B3 (a side clock), with Gate settings in two cards ...").
#
# WHY THIS IS COMMITTED. The chooser does not compile off the build host, so the B3 gate holds only if a test holds it.
# GateClock, GateFonts, GateTroubleSheet and GatePalette are compiled here with PopupSheet, the Android stubs in
# core/chooser/tests/gate-b3/stubs and core/chooser/tests/gate-b3/GateB3Cases.java (the clock's formats, the Trouble
# sheet's words and order, the thirteen B3 roles and their contrast, the fonts' choice and fallback). The PINS (comments
# stripped) hold the wiring in ChooserActivity the cases cannot see:
#   K1 three TextClocks, each from GateClock, in buildGateClock; onCreate calls buildGateClock once; no other TextClock;
#   K2 buildGateClock and GateClock name no field, no resumeName, no subTitle and no daemon call (blind login);
#   T1 troubleLink is in lockGateForm's list; T2 enterResumeMode hides it, exitResumeMode shows it;
#   T3 forgotLink and restoreDeviceLink are gone; T4 the link opens openTroubleSheet, whose picker runs the recover
#      screen on FORGOT_INDEX and pickRestoreDevice on RESTORE_INDEX;
#   O1 onCreate creates ownerGlyph once, with its description and click, and adds it to the top bar before the sun/moon;
#   E1 onCreate calls emergencyLink() once, recolours it dangerText and adds it to the bottom line;
#   B3-EMERGENCY-RESUME footerView is the footnote TextView, Emergency call is its sibling, enterResumeMode hides only
#      footerView of the two;
#   B3-SCREENOFF-TROUBLE / B3-SCREENOFF-RESTORE closeScreenOffSurfaces dismisses and clears troubleSheet / restorePicker,
#      and pickRestoreDevice keeps its list in restorePicker;
#   B3-RESTORE-GENERATION closeScreenOffSurfaces counts gateSurfaceGen first, unconditionally, and nothing else does;
#      pickRestoreDevice reads it before its worker starts and returns first thing in its UI callback on a change;
#   B3-TOUCH the top bar's four controls are 44dp views, the sun/moon with 8dp padding and no margin, and LookGlyphView
#      draws inside its padding (so the whole 44dp target takes a tap and the glyph stays 19dp);
#   F1 GateFonts falls back to Typeface.create(Typeface.SANS_SERIF, w, false) and logs "gate font " + name;
#   P1 no colour literal in ChooserActivity (comments included), GateClock, GateFonts or GateTroubleSheet.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-gate-b3-java.sh            # the cases and the pins
#   bash test-gate-b3-java.sh --mutate   # ... plus broken copies that must each FAIL on their own assertion
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
CA="$SRC/ChooserActivity.java"
CASES_DIR="$root/core/chooser/tests/gate-b3"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip." >&2
  exit 2
fi
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
for f in "$CASES_DIR/GateB3Cases.java" "$CA" "$SRC/PopupSheet.java" "$SRC/GatePalette.java"; do
  [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 2; }
done

# cases <src dir> -> 0 pass, 1 a case failed or a B3 class is missing (named), 3 it did not compile.
cases() {
  local src="$1" d out rc f
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  for f in GateClock GateFonts GateTroubleSheet; do
    [ -f "$src/$f.java" ] || { echo "--- FAIL C-MISSING: $f.java does not exist"; rm -rf "$d"; return 1; }
  done
  for f in GateClock GateFonts GateTroubleSheet GatePalette PopupSheet; do cp "$src/$f.java" "$d/src/com/nowhere/chooser/"; done
  cp "$CASES_DIR/GateB3Cases.java" "$d/src/com/nowhere/chooser/"
  if ! "$JAVAC" -encoding UTF-8 -J-Djava.io.tmpdir="$W" -d "$d/out" \
      $(find "$CASES_DIR/stubs" -name '*.java') "$d"/src/com/nowhere/chooser/*.java >&2; then
    rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.GateB3Cases 2>&1); rc=$?
  printf '%s\n' "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ]
}

# code <file> -> the file without comment lines and trailing " // " comments.
code() { sed -E -e '/^[[:space:]]*(\/\/|\*|\/\*)/d' -e 's/[[:space:]]+\/\/[[:space:]].*$//' "$1"; }
# meth <code file> <name> -> the method's lines, from its 4-space declaration to its 4-space closing brace.
meth() {
  awk -v n="$2" '$0 ~ ("^    [a-zA-Z].* " n "\\(") && !f { f = 1 } f { print } f && /^    }$/ { exit }' "$1"
}
# count <text> <fixed string> -> the number of lines that hold it.
count() { local n; n=$(printf '%s\n' "$1" | grep -cF -- "$2"); echo "${n:-0}"; }
# lineof <text> <fixed string> -> the line number of the first line that holds it, or 0.
lineof() { local n; n=$(printf '%s\n' "$1" | grep -nF -- "$2" | head -1); n=${n%%:*}; echo "${n:-0}"; }
# need <pin> <text> <fixed string> <want count> -> rc 1 (with the reason) unless the text holds it exactly that often.
need() {
  local n; n=$(count "$2" "$3")
  [ "$n" = "$4" ] && return 0
  echo "--- FAIL $1: $n line(s) hold '$3', want $4"; return 1
}
# before <pin> <text> <a> <b> -> rc 1 unless the first line holding a comes before the first holding b (both present).
before() {
  local la lb; la=$(lineof "$2" "$3"); lb=$(lineof "$2" "$4")
  [ "$la" -gt 0 ] && [ "$lb" -gt 0 ] && [ "$la" -lt "$lb" ] && return 0
  echo "--- FAIL $1: '$3' (line $la) is not before '$4' (line $lb)"; return 1
}

FORBIDDEN='0[xX][0-9A-Fa-f]{8}|parseColor\(|Color\.(BLACK|WHITE|GRAY|DKGRAY|LTGRAY|RED|GREEN|BLUE|YELLOW|CYAN|MAGENTA)\b'

# pins <src dir> -> 0 when every pin holds, 1 (with each reason) when not.
pins() {
  local src="$1" ca caf all oc b x f n bad=0 g1 g2
  ca="$src/ChooserActivity.java"
  caf=$(mktemp -p "$W") || return 1
  code "$ca" > "$caf"
  all=$(cat "$caf")
  oc=$(meth "$caf" onCreate)
  [ -n "$oc" ] || { echo "--- FAIL K1: no onCreate in ChooserActivity"; return 1; }

  # K1 the three clocks
  b=$(meth "$caf" buildGateClock)
  if [ -z "$b" ]; then echo "--- FAIL K1: no buildGateClock in ChooserActivity"; bad=1
  else
    for x in 'GateClock.hours(this);' 'GateClock.minutes(this);' 'GateClock.date(this);'; do need K1 "$b" "$x" 1 || bad=1; done
  fi
  need K1 "$oc" 'buildGateClock(pal);' 1 || bad=1
  need K1 "$all" 'new android.widget.TextClock(' 0 || bad=1
  need K1 "$all" 'new TextClock(' 0 || bad=1

  # K2 the clock reads nothing a person typed or a daemon said
  for f in "$b" "$( [ -f "$src/GateClock.java" ] && code "$src/GateClock.java")"; do
    for x in Field resumeName subTitle sendDaemon daemonCmd DaemonSocket profile; do
      n=$(count "$f" "$x")
      [ "$n" = 0 ] || { echo "--- FAIL K2: the clock code names $x on $n line(s)"; bad=1; }
    done
  done
  [ -f "$src/GateClock.java" ] || { echo "--- FAIL K2: GateClock.java does not exist"; bad=1; }

  # T1 lockGateForm's list
  b=$(meth "$caf" lockGateForm)
  x=$(printf '%s\n' "$b" | awk '/View\[\] vs = \{/ { f = 1 } f { print } f && /\};/ { exit }')
  n=$(printf '%s\n' "$x" | grep -ow 'troubleLink' | wc -l)
  [ "$n" = 1 ] || { echo "--- FAIL T1: lockGateForm's View[] list holds troubleLink $n time(s), want 1"; bad=1; }

  # T2 resume hides it, leaving resume shows it
  b=$(meth "$caf" enterResumeMode)
  need T2 "$b" 'troubleLink.setVisibility(View.GONE);' 1 || bad=1
  need T2 "$b" 'troubleLink.setVisibility(View.VISIBLE' 0 || bad=1
  b=$(meth "$caf" exitResumeMode)
  need T2 "$b" 'troubleLink.setVisibility(View.VISIBLE);' 1 || bad=1

  # T3 the two old links are in no layout
  need T3 "$all" 'forgotLink' 0 || bad=1
  need T3 "$all" 'restoreDeviceLink' 0 || bad=1

  # T4 the link, the sheet and its two destinations
  need T4 "$oc" 'troubleLink.setOnClickListener(v -> openTroubleSheet());' 1 || bad=1
  need T4 "$oc" 'troubleLink.setText(GateTroubleSheet.TITLE);' 1 || bad=1
  b=$(meth "$caf" openTroubleSheet)
  need T4 "$b" 'troubleSheet = SheetDialog.picker(this, GateTroubleSheet.model(multiDeviceEnabled()), i -> {' 1 || bad=1
  before T4 "$b" 'if (i == GateTroubleSheet.FORGOT_INDEX) {' 'gateSubScreen = buildRecoverScreen();' || bad=1
  before T4 "$b" '} else if (i == GateTroubleSheet.RESTORE_INDEX) {' 'pickRestoreDevice();' || bad=1
  before T4 "$b" 'gateSubScreen = buildRecoverScreen();' '} else if (i == GateTroubleSheet.RESTORE_INDEX) {' || bad=1

  # O1 the shield, in the top bar, left of the sun/moon
  need O1 "$oc" 'ownerGlyph = new OwnerGlyphView(this, pal.glyph, getResources().getDisplayMetrics().density);' 1 || bad=1
  need O1 "$oc" 'ownerGlyph.setContentDescription("Owner settings");' 1 || bad=1
  need O1 "$oc" 'ownerGlyph.setOnClickListener(v -> openOwnerMode());' 1 || bad=1
  need O1 "$all" 'addView(ownerGlyph' 1 || bad=1
  before O1 "$oc" 'topBar.addView(ownerGlyph, ' 'topBar.addView(lookGlyph, ' || bad=1

  # E1 Emergency call, once, dangerText, on the bottom line
  need E1 "$oc" 'emergencyLink()' 1 || bad=1
  need E1 "$oc" 'TextView emerg = emergencyLink();' 1 || bad=1
  need E1 "$oc" 'emerg.setTextColor(pal.dangerText);' 1 || bad=1
  need E1 "$oc" 'bottomRow.addView(emerg, ' 1 || bad=1
  before E1 "$oc" 'TextView emerg = emergencyLink();' 'bottomRow.addView(emerg, ' || bad=1

  # B3-EMERGENCY-RESUME footerView is the footnote only; Emergency call is its sibling and resume never hides it
  need B3-EMERGENCY-RESUME "$oc" 'TextView footer = new TextView(this);' 1 || bad=1
  need B3-EMERGENCY-RESUME "$all" 'footerView = ' 1 || bad=1
  need B3-EMERGENCY-RESUME "$oc" 'footerView = footer;' 1 || bad=1
  need B3-EMERGENCY-RESUME "$oc" 'bottomRow.addView(footer, ' 1 || bad=1
  need B3-EMERGENCY-RESUME "$oc" 'gateRoot.addView(bottomRow, ' 1 || bad=1
  b=$(meth "$caf" enterResumeMode)
  for x in 'bottomRow' 'emerg' 'gateRoot'; do
    n=$(printf '%s\n' "$b" | grep -cE "\\b$x\\b"); n=${n:-0}
    [ "$n" = 0 ] || { echo "--- FAIL B3-EMERGENCY-RESUME: enterResumeMode names $x"; bad=1; }
  done

  # B3-SCREENOFF-TROUBLE / -RESTORE
  b=$(meth "$caf" closeScreenOffSurfaces)
  need B3-SCREENOFF-TROUBLE "$b" 'if (troubleSheet != null) { troubleSheet.dismiss(); troubleSheet = null; }' 1 || bad=1
  need B3-SCREENOFF-RESTORE "$b" 'if (restorePicker != null) { restorePicker.dismiss(); restorePicker = null; }' 1 || bad=1
  need B3-SCREENOFF-RESTORE "$(meth "$caf" pickRestoreDevice)" 'restorePicker = SheetDialog.picker(this, GateSheets.restore(labels), which -> {' 1 || bad=1
  need B3-SCREENOFF-RESTORE "$all" '    private android.app.Dialog troubleSheet, restorePicker;' 1 || bad=1

  # B3-RESTORE-GENERATION
  g1=$(printf '%s\n' "$b" | sed -n '2p' | sed -E 's/^[[:space:]]+//')
  [ "$g1" = 'gateSurfaceGen++;' ] || { echo "--- FAIL B3-RESTORE-GENERATION: closeScreenOffSurfaces' first statement is '$g1', want 'gateSurfaceGen++;'"; bad=1; }
  need B3-RESTORE-GENERATION "$all" 'gateSurfaceGen++' 1 || bad=1
  n=$(printf '%s\n' "$all" | grep -E 'gateSurfaceGen[[:space:]]*(=[^=]|\+=|-=|--)' | grep -cvF 'final int surfaceGen = gateSurfaceGen;'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL B3-RESTORE-GENERATION: $n other line(s) write gateSurfaceGen"; bad=1; }
  b=$(meth "$caf" pickRestoreDevice)
  need B3-RESTORE-GENERATION "$b" 'final int surfaceGen = gateSurfaceGen;' 1 || bad=1
  before B3-RESTORE-GENERATION "$b" 'final int surfaceGen = gateSurfaceGen;' 'new Thread(() -> {' || bad=1
  g1=$(printf '%s\n' "$b" | grep -A1 -F 'runOnUiThread(() -> {' | sed -n '2p' | sed -E 's/^[[:space:]]+//')
  [ "$g1" = 'if (surfaceGen != gateSurfaceGen) return;' ] || {
    echo "--- FAIL B3-RESTORE-GENERATION: the UI callback's first line is '$g1', want the generation guard"; bad=1; }
  g2=$(lineof "$b" 'if (surfaceGen != gateSurfaceGen) return;')
  before B3-RESTORE-GENERATION "$b" 'if (surfaceGen != gateSurfaceGen) return;' 'SheetDialog.picker(' || bad=1
  [ "$g2" -gt 0 ] && [ "$(printf '%s\n' "$b" | sed -n "1,${g2}p" | grep -cF 'showMsg("No other devices')" = 0 ] || {
    echo "--- FAIL B3-RESTORE-GENERATION: the empty-list message comes before the guard"; bad=1; }

  # B3-TOUCH every top-bar control is a 44dp view (a margin takes no tap), and LookGlyphView draws inside its padding,
  # so the sun/moon fills its 44dp target and still draws the 19dp glyph (RF-001)
  for x in ownerGlyph lookGlyph helpIcon gear; do
    need B3-TOUCH "$oc" "topBar.addView($x, new LinearLayout.LayoutParams(dp(44), dp(44)));" 1 || bad=1
  done
  need B3-TOUCH "$oc" 'lookGlyph.setPadding(dp(8), dp(8), dp(8), dp(8));' 1 || bad=1
  n=$(printf '%s\n' "$oc" | grep -cE 'look[A-Za-z]*\.(leftMargin|rightMargin|topMargin|bottomMargin)'); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL B3-TOUCH: onCreate gives the sun/moon a margin on $n line(s)"; bad=1; }
  b=$(awk '/^    private static final class LookGlyphView / { f = 1 } f { print } f && /^    }$/ { exit }' "$caf")
  need B3-TOUCH "$b" 'int w = getWidth() - getPaddingLeft() - getPaddingRight(), h = getHeight() - getPaddingTop() - getPaddingBottom();' 1 || bad=1
  need B3-TOUCH "$b" 'float s = Math.min(w, h) * (22f / 32f) / 24f;' 1 || bad=1
  need B3-TOUCH "$b" 'float ox = getPaddingLeft() + (w - 24f * s) / 2f, oy = getPaddingTop() + (h - 24f * s) / 2f;' 1 || bad=1

  # F1 GateFonts' fallback
  if [ -f "$src/GateFonts.java" ]; then
    f=$(code "$src/GateFonts.java")
    need F1 "$f" 'return Typeface.create(Typeface.SANS_SERIF, w, false);' 1 || bad=1
    need F1 "$f" 'Log.w("NowhereChooser", "gate font " + name, e);' 1 || bad=1
    need F1 "$f" 'int id = c.getResources().getIdentifier(name, "font", c.getPackageName());' 1 || bad=1
  else echo "--- FAIL F1: GateFonts.java does not exist"; bad=1
  fi

  # P1 no colour literal
  n=$(grep -cE "$FORBIDDEN" "$ca"); n=${n:-0}
  [ "$n" = 0 ] || { echo "--- FAIL P1: $n line(s) of ChooserActivity hold a colour literal"; bad=1; }
  for f in GateClock GateFonts GateTroubleSheet; do
    [ -f "$src/$f.java" ] || continue
    n=$(grep -cE "$FORBIDDEN" "$src/$f.java"); n=${n:-0}
    [ "$n" = 0 ] || { echo "--- FAIL P1: $n line(s) of $f hold a colour literal"; bad=1; }
  done
  rm -f "$caf"
  [ "$bad" -eq 0 ]
}

# check_all <src dir> -> 0 when the cases and every pin pass, 1 when one fails, 3 when the cases did not compile.
check_all() {
  local rc
  cases "$1"; rc=$?
  [ "$rc" -eq 3 ] && { echo "  the B3 classes or the cases did not compile"; return 3; }
  pins "$1" || rc=1
  return "$rc"
}

echo "== the B3 gate: GateClock, GateFonts, GateTroubleSheet, the B3 roles, ChooserActivity's wiring"
out=$(check_all "$SRC"); rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || { echo "FAILED"; exit 1; }
echo "ok: cases + pins K1-K2 T1-T4 O1 E1 F1 P1 B3-EMERGENCY-RESUME B3-SCREENOFF-TROUBLE B3-SCREENOFF-RESTORE B3-RESTORE-GENERATION B3-TOUCH"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its own assertion; a mutant that does not apply or compile is a failure)"
# mut <label> <file basename> <the assertion that must convict it> <perl-expr>
mut() {
  local d rc out
  d=$(mktemp -d -p "$W") || return 1
  cp "$SRC"/*.java "$d/"
  if ! perl -0pi -e "$4" "$d/$2"; then echo "  ERROR     $1 -- perl failed"; rm -rf "$d"; return 1; fi
  if cmp -s "$SRC/$2" "$d/$2"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  out=$(check_all "$d" 2>&1); rc=$?
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
  case "$out" in
    *"--- FAIL $3"*) echo "  convicted $1 -- FAIL $3"; return 0 ;;
  esac
  echo "  WRONG     $1 -- it failed, but not on '$3':"; printf '%s\n' "$out" | grep -F -- '--- FAIL' | head -3
  return 1
}
fails=0
mut "X1 minutes' setFormat24Hour dropped"        GateClock.java        "C-CLOCK-MINUTES"   's/(t\.setFormat12Hour\(MINUTE\);\n)\s*t\.setFormat24Hour\(MINUTE\);\n/$1/' || fails=$((fails+1))
mut "X2 the date skeleton EEEE, MMMM d"          GateClock.java        "C-CLOCK-SKELETON"  's/DATE_SKELETON = "EEEEMMMMd";/DATE_SKELETON = "EEEE, MMMM d";/' || fails=$((fails+1))
mut "X3 Restore offered with multi-device off"   GateTroubleSheet.java "C-TROUBLE-OFF"     's/if \(multiDevice\) options\.add/options.add/' || fails=$((fails+1))
mut "X4 the two options swapped"                 GateTroubleSheet.java "C-TROUBLE-ON"      's/(\s+options\.add\(new PopupSheet\.Option\(FORGOT,[^\n]*)(\n\s+if \(multiDevice\)[^\n]*)/$2$1/' || fails=$((fails+1))
mut "X5 troubleLink out of lockGateForm"         ChooserActivity.java  "T1"                's/toggle, gear, troubleLink,/toggle, gear,/' || fails=$((fails+1))
mut "X6 troubleLink shown in resume"             ChooserActivity.java  "T2"                's/troubleLink\.setVisibility\(View\.GONE\);/troubleLink.setVisibility(View.VISIBLE);/' || fails=$((fails+1))
mut "X7 a colour literal in onCreate"            ChooserActivity.java  "P1"                's/footer\.setTextColor\(pal\.footnote\);/footer.setTextColor(0xFF7E8C99);/' || fails=$((fails+1))
mut "X8 LIGHT footnote 0xFF9AA0A6"               GatePalette.java      "C-CONTRAST footnote" 's/(footnote\s*= light \? )0xFF5C6570/${1}0xFF9AA0A6/' || fails=$((fails+1))
mut "X9 no ownerGlyph on the gate"               ChooserActivity.java  "O1"                's/\n\s*ownerGlyph = new OwnerGlyphView\(this, pal\.glyph[^\n]*//' || fails=$((fails+1))
mut "X10 no Emergency call on the gate"          ChooserActivity.java  "E1"                's/\n\s*bottomRow\.addView\(emerg, [^\n]*//' || fails=$((fails+1))
mut "X11 the date clock reads resumeName"        ChooserActivity.java  "K2"                's/(dateLp\.topMargin = dp\(18\);)/$1\n        if (resumeName != null) date.setContentDescription(resumeName);/' || fails=$((fails+1))
mut "X12 troubleSheet not dismissed"             ChooserActivity.java  "B3-SCREENOFF-TROUBLE" 's/\n\s*if \(troubleSheet != null\) \{ troubleSheet\.dismiss\(\); troubleSheet = null; \}//' || fails=$((fails+1))
mut "X13 restorePicker not dismissed"            ChooserActivity.java  "B3-SCREENOFF-RESTORE" 's/\n\s*if \(restorePicker != null\) \{ restorePicker\.dismiss\(\); restorePicker = null; \}//' || fails=$((fails+1))
mut "X14 the restore callback's guard removed"   ChooserActivity.java  "B3-RESTORE-GENERATION" 's/\n\s*if \(surfaceGen != gateSurfaceGen\) return;[^\n]*//' || fails=$((fails+1))
mut "X15 the bottom row assigned to footerView"  ChooserActivity.java  "B3-EMERGENCY-RESUME" 's/footerView = footer;/footerView = bottomRow;/' || fails=$((fails+1))
mut "X16 counted only when a sheet is open"      ChooserActivity.java  "B3-RESTORE-GENERATION" 's/(private void closeScreenOffSurfaces\(\) \{.*?)\n(\s*)gateSurfaceGen\+\+;/$1\n$2if (troubleSheet != null || restorePicker != null) gateSurfaceGen++;/s' || fails=$((fails+1))
mut "X17 GateFonts falls back to null"           GateFonts.java        "C-FONTS-FALLBACK"  's/return Typeface\.create\(Typeface\.SANS_SERIF, w, false\);/return null;/' || fails=$((fails+1))
mut "X18 the Forgot index runs pickRestoreDevice" ChooserActivity.java "T4"                's/(if \(i == GateTroubleSheet\.)FORGOT_INDEX(\) \{)(.*?)(\} else if \(i == GateTroubleSheet\.)RESTORE_INDEX/${1}RESTORE_INDEX$2$3${4}FORGOT_INDEX/s' || fails=$((fails+1))
mut "X19 the sun/moon back to a 28dp view"      ChooserActivity.java  "B3-TOUCH"          's/topBar\.addView\(lookGlyph, new LinearLayout\.LayoutParams\(dp\(44\), dp\(44\)\)\);/topBar.addView(lookGlyph, new LinearLayout.LayoutParams(dp(28), dp(28)));/' || fails=$((fails+1))
mut "X20 the sun/moon's 8dp as margins"          ChooserActivity.java  "B3-TOUCH"          's/\n(\s*)lookGlyph\.setPadding\(dp\(8\), dp\(8\), dp\(8\), dp\(8\)\);\n(\s*)topBar\.addView\(lookGlyph, new LinearLayout\.LayoutParams\(dp\(44\), dp\(44\)\)\);/\n$1LinearLayout.LayoutParams lookLp = new LinearLayout.LayoutParams(dp(28), dp(28));\n$1lookLp.leftMargin = dp(8);\n$1lookLp.rightMargin = dp(8);\n$2topBar.addView(lookGlyph, lookLp);/' || fails=$((fails+1))
mut "X21 LookGlyphView draws over its padding"  ChooserActivity.java  "B3-TOUCH"          's/int w = getWidth\(\) - getPaddingLeft\(\) - getPaddingRight\(\), h = getHeight\(\) - getPaddingTop\(\) - getPaddingBottom\(\);/int w = getWidth(), h = getHeight();/' || fails=$((fails+1))

# The control: a comment edit must survive.
d=$(mktemp -d -p "$W") || exit 1
cp "$SRC"/*.java "$d/"
perl -0pi -e 's/(\/\/ NWP-20261211-10: the B3 chip)/$1 (control edit)/' "$d/ChooserActivity.java"
if cmp -s "$SRC/ChooserActivity.java" "$d/ChooserActivity.java"; then echo "  INERT     control -- the comment edit changed nothing"; fails=$((fails+1))
elif check_all "$d" >/dev/null 2>&1; then echo "  survived  control (a comment edit) -- as it must"
else echo "  FAILED    control -- a comment edit broke the suite"; fails=$((fails+1))
fi
rm -rf "$d"
[ "$fails" -eq 0 ] && echo "== all 21 mutations convicted, the control survived" || { echo "== $fails mutation(s) or the control not right"; exit 1; }
