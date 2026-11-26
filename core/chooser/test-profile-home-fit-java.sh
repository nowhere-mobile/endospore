#!/usr/bin/env bash
# test-profile-home-fit-java.sh [--mutate] -- the Profile app's Session tab fits one screen at default display and font
# size on the smallest release device, and still scrolls past that size, run under javac (NWP-20261130-10, redrawn for
# frames B-Home and B-Throwaway by NWP-20261213-02).
#
# WHY THIS IS COMMITTED. On a Pixel on 0.5.53 the main screen scrolled and "Done" sat below the fold (docs/backlog.md,
# "The Profile app's main screen scrolls: ..."). ProfileHomeFit.java holds the sizes. This suite compiles it with
# PresetPicker.java, adds up the screen's height with a model, and pins that ProfileActivity reads those sizes.
#
# THE BUDGET. Pixel 7a (lynx) and Pixel 8 are 1080x2400 at density 420, so 914dp high. Pixel 10 (frankel) is 1080x2424,
# so 923dp. 914 less a 52dp status bar is 838 with a 24dp gesture bar and 814 with a 48dp three-button bar. The bars and
# the text heights (1.33 x sp, rounded up) are allowances, not measurements: only a handset proves the fit.
#
# THE MODEL (a stored session, no update, no support-end line): the top padding; the session card (its edges and
# padding, the header -- the 56dp circle or the name over the state line, whichever is higher --, the save row, Lock and
# Log off); the Privacy level card (one row: the title over the scale); and, while they stay on this screen, the six-row
# menu and Delete this profile; then the bottom padding.
# NWP-20261213-06 (docs/product-decisions.md 2026-11-20): Security and Preferences are one Settings row and Delete this
# profile moved to the foot of Settings (showSettings), so S3's and S8's Delete lines read showSettings and S6 pins that
# the home has no Delete. The model still counts six menu rows and Delete, so the home is shorter than the model and F2
# and F3 still bound it from above.
# NWP-20261122-22 (Chester, 2026-11-22: duplicate links, "yes remove those"): the Session tab has no menu card either;
# every row it held is a tab or the Settings tab's "?". The model keeps counting the menu and Delete, so it still bounds
# the screen from above, and S6 pins that showConfirm draws no menu card. (Superseded by NWP-20261122-22: S6's "nothing
# is removed" -- the menu card is removed on purpose; S6 now pins that it stays removed, and that the rest stays.)
#
#   F1 each size has its exact value                F2 a stored session fits 838dp
#   F3 every level's name fits 814dp too, and so does a throwaway; an offline session (its note is six lines) fits 838dp
#   F4 control: the model can exceed 838dp          F5 every tap target is at least 48dp
#   F6 the total in ProfileHomeFit's comment: 777dp
#   S1 showConfirm's padding                         S2 the session card: its padding, part gap, circle and buttons
#   S3 Delete: padding, minimum height, gap          S4 the Privacy level card: padding, gap, height, its scale
#   S5 the ScrollView stays and nothing hides it     S6 nothing is removed, and Lock stays the filled button
#   S7 other screens do not move                     S8 the text sizes the model assumes
#   S9 the state line is a 48dp target when it is a tap target; the save text opens Your data
#   S10 the save text sets its own height, at least 48dp: a wrapped save text (large text, a long failure) makes the
#       save row higher; the model counts one line, so this pin is what guards the wrap
#
# S5, S6, S7 and some of S8 and S9 pin what must not change, so they hold on the tree before this slice; --mutate proves
# each can fail, and M10 proves through F2 that the model can.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK; the version
# is printed first so the log proves which compiler ran.
#
#   bash test-profile-home-fit-java.sh            # the cases and the pins
#   bash test-profile-home-fit-java.sh --mutate   # ... plus broken copies that must each FAIL
# PROFILE_ACTIVITY=<file> / PROFILE_HOME_FIT=<file> / PRESET_PICKER=<file> point the suite at other copies.
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
SRC="$here/src/com/nowhere/chooser"
PA="${PROFILE_ACTIVITY:-$SRC/ProfileActivity.java}"
HF="${PROFILE_HOME_FIT:-$SRC/ProfileHomeFit.java}"
PP="${PRESET_PICKER:-$SRC/PresetPicker.java}"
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
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3, the source pins need it" >&2; exit 2; }
[ -f "$PA" ] || { echo "FAIL: missing $PA" >&2; exit 2; }
[ -f "$PP" ] || { echo "FAIL: missing $PP" >&2; exit 2; }

CASES="$W/ProfileHomeFitCases.java"
cat > "$CASES" <<'JAVA'
package com.nowhere.chooser;

import java.util.List;

public final class ProfileHomeFitCases {
    static final int GESTURE_BUDGET = 838, BUTTONS_BUDGET = 814;
    /** Six 54dp rows and five 1px dividers. */
    static final int MENU = 326;
    /** Text heights, 1.33 x sp rounded up: the name at 28sp, 13sp, 14sp and 15sp lines. */
    static final int NAME = 38, SP13 = 18, SP14 = 19, SP15 = 20;
    /** The Privacy level row's width left for the level's name at 15sp, and a character's width there. */
    static final double PICK_WIDTH = 120, CHAR_WIDTH = 7.6;
    static int fails = 0;

    static void check(String tag, boolean ok, String what) {
        System.out.println((ok ? "  ok    " : "  FAIL  ") + tag + " " + what);
        if (!ok) fails++;
    }

    static void exact(String name, int got, int want) {
        check("F1", got == want, name + " = " + got + ", want " + want);
    }

    /** The lines the level's name and its arrow take. */
    static int lines(String shown) {
        return Math.max(1, (int) Math.ceil((shown + " ▾").length() * CHAR_WIDTH / PICK_WIDTH));
    }

    /** The session card: 1dp edges, the padding, the header, then the parts below it. */
    static int sessionCard(int[] parts) {
        int header = Math.max(ProfileHomeFit.AVATAR, NAME + 2 + SP13);
        int h = 2 + 2 * ProfileHomeFit.SESSION_PAD + header;
        for (int p : parts) h += ProfileHomeFit.PART_GAP + p;
        return h;
    }

    static int saveRow() {
        return 2 * ProfileHomeFit.SAVE_PAD + Math.max(ProfileHomeFit.MIN_TOUCH, SP14);
    }

    static int privacyCard(String shown) {
        int col = SP14 + ProfileHomeFit.SCALE_GAP + 4;
        int inner = Math.max(22, Math.max(col, lines(shown) * SP15));
        return ProfileHomeFit.CARD_GAP + Math.max(ProfileHomeFit.MIN_TOUCH, 2 + 2 * ProfileHomeFit.PRIVACY_PAD + inner);
    }

    static int delete() {
        return ProfileHomeFit.LINK_GAP + Math.max(ProfileHomeFit.MIN_TOUCH, SP14 + 2 * ProfileHomeFit.LINK_PAD);
    }

    /** A stored session: the save row, then Lock and Log off; Privacy level; the menu; Delete. */
    static int stored(String shown) {
        return ProfileHomeFit.PAD_TOP + sessionCard(new int[] {saveRow(), ProfileHomeFit.BUTTON}) + privacyCard(shown)
                + ProfileHomeFit.CARD_GAP + MENU + delete() + ProfileHomeFit.PAD_BOTTOM;
    }

    /** A throwaway: Save to your store, the note (three lines), Log off…; no Privacy level; a three-row menu. */
    static int throwaway() {
        int note = 10 + 3 * (SP13 + 3);
        return ProfileHomeFit.PAD_TOP + sessionCard(new int[] {ProfileHomeFit.BUTTON, note - ProfileHomeFit.PART_GAP,
                ProfileHomeFit.BUTTON}) + ProfileHomeFit.CARD_GAP + 3 * 54 + 2 + ProfileHomeFit.PAD_BOTTOM;
    }

    /** An offline stored session: the offline note (six lines), Lock and Log off; Privacy level; the menu; Delete. */
    static int offline(String shown) {
        int note = 6 * (SP13 + 3);
        return ProfileHomeFit.PAD_TOP + sessionCard(new int[] {note, ProfileHomeFit.BUTTON}) + privacyCard(shown)
                + ProfileHomeFit.CARD_GAP + MENU + delete() + ProfileHomeFit.PAD_BOTTOM;
    }

    public static void main(String[] a) {
        exact("PAD_TOP", ProfileHomeFit.PAD_TOP, 36);
        exact("PAD_SIDE", ProfileHomeFit.PAD_SIDE, 16);
        exact("PAD_BOTTOM", ProfileHomeFit.PAD_BOTTOM, 16);
        exact("CARD_GAP", ProfileHomeFit.CARD_GAP, 14);
        exact("SESSION_PAD", ProfileHomeFit.SESSION_PAD, 20);
        exact("PART_GAP", ProfileHomeFit.PART_GAP, 18);
        exact("AVATAR", ProfileHomeFit.AVATAR, 56);
        exact("SAVE_PAD", ProfileHomeFit.SAVE_PAD, 12);
        exact("BUTTON", ProfileHomeFit.BUTTON, 50);
        exact("UPDATE_PAD", ProfileHomeFit.UPDATE_PAD, 16);
        exact("PRIVACY_PAD", ProfileHomeFit.PRIVACY_PAD, 14);
        exact("SCALE_GAP", ProfileHomeFit.SCALE_GAP, 8);
        exact("LINK_GAP", ProfileHomeFit.LINK_GAP, 4);
        exact("LINK_PAD", ProfileHomeFit.LINK_PAD, 8);
        exact("MIN_TOUCH", ProfileHomeFit.MIN_TOUCH, 48);

        int standard = stored(ProfilePresets.STANDARD);
        check("F2", standard <= GESTURE_BUDGET, "a stored session at Standard is " + standard + "dp, budget "
                + GESTURE_BUDGET + "dp");

        List<String> names = PresetPicker.dropdownNames(true);
        check("F3", names.size() == 6, "control: 6 levels, got " + names.size());
        for (String n : names) {
            int t = stored(n);
            check("F3", t <= BUTTONS_BUDGET, n + " is " + t + "dp, budget " + BUTTONS_BUDGET + "dp");
            int o = offline(n);
            // The offline note is six lines: it fits the gesture-bar budget, and scrolls a little with three buttons.
            check("F3", o <= GESTURE_BUDGET, n + " offline is " + o + "dp, budget " + GESTURE_BUDGET + "dp");
        }
        int tw = throwaway();
        check("F3", tw <= BUTTONS_BUDGET, "a throwaway is " + tw + "dp, budget " + BUTTONS_BUDGET + "dp");

        int big = stored(ProfilePresets.STANDARD) + 2 * MENU / 3;
        check("F4", big > GESTURE_BUDGET, "control: the screen with four more menu rows is " + big + "dp, over "
                + GESTURE_BUDGET + "dp");
        check("F5", ProfileHomeFit.MIN_TOUCH >= 48, "MIN_TOUCH is " + ProfileHomeFit.MIN_TOUCH + "dp");
        check("F5", ProfileHomeFit.BUTTON >= ProfileHomeFit.MIN_TOUCH, "BUTTON is " + ProfileHomeFit.BUTTON + "dp");
        check("F6", standard == 777, "a stored session at Standard totals " + standard
                + "dp, ProfileHomeFit's comment says 777dp");

        if (fails > 0) System.exit(1);
    }
}
JAVA

PINS="$W/pins.py"
cat > "$PINS" <<'PY'
import sys

def strip_comments(s):
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c in '"\'':
            j = i + 1
            while j < n and s[j] != c:
                j += 2 if s[j] == '\\' else 1
            out.append(s[i:j + 1]); i = j + 1
        elif s.startswith('//', i):
            i = s.find('\n', i)
            if i < 0: break
        elif s.startswith('/*', i):
            i = s.find('*/', i) + 2
        else:
            out.append(c); i += 1
    return ''.join(out)

def body(s, sig):
    i = s.find(sig)
    if i < 0: return ''
    i = s.index('{', i); j = i; depth = 0; n = len(s)
    while j < n:
        c = s[j]
        if c in '"\'':
            k = j + 1
            while k < n and s[k] != c:
                k += 2 if s[k] == '\\' else 1
            j = k
        elif c == '{':
            depth += 1
        elif c == '}':
            depth -= 1
            if depth == 0: return s[i:j + 1]
        j += 1
    return ''

s = strip_comments(open(sys.argv[1], encoding='utf-8').read())
home = body(s, 'private void showConfirm()')
settings = body(s, 'private void showSettings()')
card = body(s, 'private void addPrivacyLevelCard(LinearLayout parent)')
five = body(s, 'private void sectionCard(LinearLayout parent, String header, String[] labels, Runnable[] actions, boolean danger) {')
six = body(s, 'private void sectionCard(LinearLayout parent, String header, String[] labels, Runnable[] actions, boolean danger, int gapDp)')
row = body(s, 'private LinearLayout cardRow(')
menu = body(s, 'private LinearLayout menuScreen(')
accent = body(s, 'private Button accentBtn(')
second = body(s, 'private Button secondaryButton(')
upd = body(s, 'private void addUpdateCard(')
scard = body(s, 'private LinearLayout sessionCard(')
part = body(s, 'private LinearLayout.LayoutParams sessionPartLp(')
srow = body(s, 'private LinearLayout sessionSaveRow(')
sbtn = body(s, 'private Button sessionButton(')
fails = 0

def ok(tag, cond, what):
    global fails
    print(('  ok    ' if cond else '  FAIL  ') + tag + ' ' + what)
    if not cond: fails += 1

def has(tag, text, want, n=1):
    ok(tag, text.count(want) == n, want + (' (want %d)' % n if n != 1 else ''))

def hasnot(tag, text, want):
    ok(tag, want not in text, 'no ' + want)

ok('S1', home != '', 'control: showConfirm is found')
has('S1', home, 'll.setPadding(dp(ProfileHomeFit.PAD_SIDE), dp(ProfileHomeFit.PAD_TOP), dp(ProfileHomeFit.PAD_SIDE),')
has('S1', home, 'dp(ProfileHomeFit.PAD_BOTTOM));')
hasnot('S1', home, 'dp(22)')

has('S2', scard, 'int pad = dp(ProfileHomeFit.SESSION_PAD);')
has('S2', scard, 'card.setPadding(pad, pad, pad, pad);')
has('S2', part, 'lp.topMargin = dp(ProfileHomeFit.PART_GAP);')
has('S2', home, 'new LinearLayout.LayoutParams(dp(ProfileHomeFit.AVATAR), dp(ProfileHomeFit.AVATAR))')
has('S2', home, 'new LinearLayout.LayoutParams(0, dp(ProfileHomeFit.BUTTON), 1f)', 2)
has('S2', sbtn, 'b.setMinHeight(dp(ProfileHomeFit.BUTTON));')
has('S2', srow, 'row.setPadding(dp(14), dp(ProfileHomeFit.SAVE_PAD), dp(14), dp(ProfileHomeFit.SAVE_PAD));')
has('S2', srow, 'backUpLink.setMinHeight(dp(ProfileHomeFit.MIN_TOUCH));')

ok('S3', settings != '', 'control: showSettings is found')
has('S3', settings, 'del.setPadding(dp(8), dp(ProfileHomeFit.LINK_PAD), dp(8), dp(ProfileHomeFit.LINK_PAD));')
has('S3', settings, 'del.setMinHeight(dp(ProfileHomeFit.MIN_TOUCH));')
has('S3', settings, 'll.addView(del, btnLp(dp(ProfileHomeFit.LINK_GAP)));')

ok('S4', card != '', 'control: addPrivacyLevelCard is found')
has('S4', card, 'card.setPadding(dp(18), dp(ProfileHomeFit.PRIVACY_PAD), dp(18), dp(ProfileHomeFit.PRIVACY_PAD));')
has('S4', card, 'clp.topMargin = dp(ProfileHomeFit.CARD_GAP);')
has('S4', card, 'sclp.topMargin = dp(ProfileHomeFit.SCALE_GAP);')
has('S4', card, 'card.setMinimumHeight(dp(ProfileHomeFit.MIN_TOUCH));')
has('S4', card, 'new LinearLayout.LayoutParams(0, dp(4), 1f)')
has('S4', upd, 'card.setPadding(dp(18), dp(ProfileHomeFit.UPDATE_PAD), dp(18), dp(ProfileHomeFit.UPDATE_PAD));')
has('S4', upd, 'clp.topMargin = dp(ProfileHomeFit.CARD_GAP);')

has('S5', home, 'android.widget.ScrollView sc = new android.widget.ScrollView(this);')
has('S5', home, 'sc.addView(ll);')
has('S5', home, 'confirmView = sc;')
has('S5', home, 'setContentView(sc);')
hasnot('S5', home, 'setFillViewport')
hasnot('S5', home, 'setVerticalScrollBarEnabled')
hasnot('S5', home, 'setScrollbarFadingEnabled')

# NWP-20261122-22: no menu card on the Session tab, in any session: its doors are the tabs and Settings' "?".
for gone in ('sectionCard(', 'showStorage()', 'showSettings()', 'showReportIssue()', 'showHelp()', '"Report an issue"',
             '"Help"', '"Storage"'):
    hasnot('S6', home, gone)
hasnot('S6', home, '"Delete this profile"')
has('S6', settings, 'del.setText("Delete this profile");')
has('S6', home, 'addPrivacyLevelCard(ll);')
has('S6', home, 'headCol.addView(nameTv, new LinearLayout.LayoutParams(MATCH, WRAP));')
has('S6', home, 'headCol.addView(status, stlp);')
has('S6', home, 'actions.addView(sessionButton("Lock", true, () -> doColdLock()),')

has('S7', row, 'row.setPadding(dp(16), dp(15), dp(16), dp(15));')
has('S7', menu, 'll.setPadding(dp(22), dp(44), dp(22), dp(30));')
has('S7', five, 'sectionCard(parent, header, labels, actions, danger, 20);')
has('S7', six, 'parent.addView(sp, new LinearLayout.LayoutParams(MATCH, dp(gapDp)));')
has('S7', accent, 'b.setPadding(0, dp(14), 0, dp(14));')
has('S7', second, 'b.setPadding(0, dp(13), 0, dp(13));')

has('S8', home, 'nameTv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 28);')
has('S8', home, 'status.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);')
has('S8', settings, 'del.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);')
has('S8', srow, 'stv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);')
has('S8', card, 'title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);')
has('S8', card, 'pick.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);')

has('S9', home, 'status.setOnClickListener(v -> probeSession());')
has('S9', home, 'if (status.hasOnClickListeners()) status.setMinHeight(dp(ProfileHomeFit.MIN_TOUCH));')
has('S9', home, 'stv.setOnClickListener(v -> showYourData());')
has('S10', srow, 'new LinearLayout.LayoutParams(0, WRAP, 1f)')
has('S10', srow, 'stv.setMinHeight(dp(ProfileHomeFit.MIN_TOUCH));')
hasnot('S10', srow, 'new LinearLayout.LayoutParams(0, MATCH, 1f)')
sys.exit(1 if fails else 0)
PY

# cases <ProfileHomeFit.java> <PresetPicker.java> -> 0 pass, 1 a case failed or the class is missing (the only codes that
# convict a mutant), 3 it did not compile.
cases() {
  local hf="$1" pp="$2" d f rc
  if [ ! -f "$hf" ]; then
    echo "  FAIL  F1 F2 F3 F5 F6 ProfileHomeFit.java does not exist: $hf"
    return 1
  fi
  d=$(mktemp -d -p "$W") || return 3
  for f in ProfilePresets WipeChoice WipeOnSave SettingsText; do cp "$SRC/$f.java" "$d/"; done
  cp "$hf" "$d/ProfileHomeFit.java"; cp "$pp" "$d/PresetPicker.java"; cp "$CASES" "$d/"
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d"/*.java; then rm -rf "$d"; return 3; fi
  "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.ProfileHomeFitCases; rc=$?
  rm -rf "$d"
  return "$rc"
}

# suite <ProfileHomeFit.java> <PresetPicker.java> <ProfileActivity.java> -> 0 pass, 1 a check failed, 3 no compile.
suite() {
  local rc=0 c
  cases "$1" "$2"; c=$?
  [ "$c" -eq 3 ] && return 3
  [ "$c" -eq 0 ] || rc=1
  python3 -I "$PINS" "$3"; c=$?
  [ "$c" -eq 0 ] || [ "$c" -eq 1 ] || return 3
  [ "$c" -eq 0 ] || rc=1
  return "$rc"
}

suite "$HF" "$PP" "$PA"; rc=$?
if [ "$rc" -ne 0 ]; then echo "FAIL: the Profile main screen's spacings (rc $rc)" >&2; exit 1; fi
[ "$MUTATE" = yes ] || { echo "PASS"; exit 0; }

# mutant <name> <the assertions that must convict it, space-separated> <hf|pp|pa> <perl substitution>
mutfails=0
mutant() {
  local name="$1" tags="$2" which="$3" expr="$4" d f t out rc miss=""
  local mhf="$HF" mpp="$PP" mpa="$PA"
  d=$(mktemp -d -p "$W") || { mutfails=$((mutfails+1)); return; }
  case "$which" in
    hf) cp "$HF" "$d/m.java"; mhf="$d/m.java" ;;
    pp) cp "$PP" "$d/m.java"; mpp="$d/m.java" ;;
    pa) cp "$PA" "$d/m.java"; mpa="$d/m.java" ;;
  esac
  f="$d/m.java"
  perl -0pi -e "$expr" "$f"
  case "$which" in hf) t="$HF" ;; pp) t="$PP" ;; pa) t="$PA" ;; esac
  if cmp -s "$f" "$t"; then
    echo "  MUTANT $name: DID NOT APPLY"; mutfails=$((mutfails+1)); rm -rf "$d"; return
  fi
  out=$(suite "$mhf" "$mpp" "$mpa" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$rc" -ne 1 ]; then
    echo "  MUTANT $name: NOT CONVICTED (rc $rc)"; mutfails=$((mutfails+1)); return
  fi
  for t in $tags; do
    case "$out" in *"FAIL  $t "*) ;; *) miss="$miss $t" ;; esac
  done
  if [ -n "$miss" ]; then
    echo "  MUTANT $name: failed, but not through$miss"; mutfails=$((mutfails+1)); return
  fi
  echo "  convicted by $tags: $name"
}

echo "== mutants =="
mutant "M1 PAD_TOP back to 16"             F1 hf 's/PAD_TOP = 36;/PAD_TOP = 16;/'
mutant "M2 PAD_BOTTOM back to 8"           F1 hf 's/PAD_BOTTOM = 16;/PAD_BOTTOM = 8;/'
mutant "M3 CARD_GAP back to 12"            F1 hf 's/CARD_GAP = 14;/CARD_GAP = 12;/'
mutant "M4 SESSION_PAD 16"                 F1 hf 's/SESSION_PAD = 20;/SESSION_PAD = 16;/'
mutant "M5 PART_GAP 12"                    F1 hf 's/PART_GAP = 18;/PART_GAP = 12;/'
mutant "M6 AVATAR 48"                      F1 hf 's/AVATAR = 56;/AVATAR = 48;/'
mutant "M7 BUTTON 48"                      F1 hf 's/BUTTON = 50;/BUTTON = 48;/'
mutant "M8 PRIVACY_PAD 12"                 F1 hf 's/PRIVACY_PAD = 14;/PRIVACY_PAD = 12;/'
mutant "M9 PAD_SIDE back to 22"            F1 hf 's/PAD_SIDE = 16;/PAD_SIDE = 22;/'
mutant "M10 the screen too tall"           "F1 F2 F3 F6" hf 's/PAD_TOP = 36;/PAD_TOP = 120;/'
mutant "M11 MIN_TOUCH down to 44"          "F1 F5" hf 's/MIN_TOUCH = 48;/MIN_TOUCH = 44;/'
mutant "M12 showConfirm's top padding a literal"  S1 pa 's/dp\(ProfileHomeFit\.PAD_SIDE\), dp\(ProfileHomeFit\.PAD_TOP\),/dp(ProfileHomeFit.PAD_SIDE), dp(16),/'
mutant "M13 the session card's padding 16"        S2 pa 's/int pad = dp\(ProfileHomeFit\.SESSION_PAD\);/int pad = dp(16);/'
mutant "M14 the parts 8 apart"                    S2 pa 's/lp\.topMargin = dp\(ProfileHomeFit\.PART_GAP\);/lp.topMargin = dp(8);/'
mutant "M15 the buttons lose their height"        S2 pa 's/\s*b\.setMinHeight\(dp\(ProfileHomeFit\.BUTTON\)\);//'
mutant "M16 Back up loses its tap target"         S2 pa 's/\s*backUpLink\.setMinHeight\(dp\(ProfileHomeFit\.MIN_TOUCH\)\);//'
mutant "M17 Delete loses its minimum height"      S3 pa 's/\s*del\.setMinHeight\(dp\(ProfileHomeFit\.MIN_TOUCH\)\);//'
mutant "M18 no gap above Delete"                  S3 pa 's/ll\.addView\(del, btnLp\(dp\(ProfileHomeFit\.LINK_GAP\)\)\);/ll.addView(del, btnLp(0));/'
mutant "M19 Privacy level's padding back to 12/2" S4 pa 's/card\.setPadding\(dp\(18\), dp\(ProfileHomeFit\.PRIVACY_PAD\), dp\(18\), dp\(ProfileHomeFit\.PRIVACY_PAD\)\);/card.setPadding(dp(18), dp(12), dp(18), dp(2));/'
mutant "M20 Privacy level below 48dp"             S4 pa 's/\s*card\.setMinimumHeight\(dp\(ProfileHomeFit\.MIN_TOUCH\)\);//'
mutant "M21 the scale back to 6dp"                S4 pa 's/new LinearLayout\.LayoutParams\(0, dp\(4\), 1f\)/new LinearLayout.LayoutParams(0, dp(6), 1f)/'
mutant "M22 a plain container, no ScrollView"     S5 pa 's/android\.widget\.ScrollView sc = new android\.widget\.ScrollView\(this\);/android.widget.FrameLayout sc = new android.widget.FrameLayout(this);/'
mutant "M23 the scrollbar is hidden, not fixed"   S5 pa 's/(sc\.addView\(ll\);)/sc.setVerticalScrollBarEnabled(false);\n        $1/'
mutant "M24 the content is stretched to the window" S5 pa 's/(sc\.addView\(ll\);)/sc.setFillViewport(true);\n        $1/'
# (Superseded by NWP-20261122-22: M25 was "the Help row is removed", on the menu card that is gone. M25 and M25b put
# the card back.)
mutant "M25 the menu card back on the Session tab" S6 pa 's/(\n(\s*)\/\/ NWP-20261213-02: no Done link\.)/\n$2sectionCard(ll, null, new String[]{"Storage", "Settings", "Your data", "Report an issue", "Help"}, new Runnable[]{() -> showStorage(), () -> showSettings(), () -> showYourData(), () -> showReportIssue(), () -> showHelp()}, false, ProfileHomeFit.CARD_GAP);$1/'
mutant "M25b a throwaway's Help row back"          S6 pa 's/(\n(\s*)\/\/ NWP-20261213-02: no Done link\.)/\n$2if (local) sectionCard(ll, null, new String[]{"Help"}, new Runnable[]{() -> showHelp()}, false);$1/'
mutant "M26 Delete this profile is removed"       S6 pa 's/del\.setText\("Delete this profile"\);/del.setText("");/'
mutant "M27 Lock loses its fill"                  S6 pa 's/actions\.addView\(sessionButton\("Lock", true,/actions.addView(sessionButton("Lock", false,/'
mutant "M28 menu rows lowered in every screen"    S7 pa 's/row\.setPadding\(dp\(16\), dp\(15\), dp\(16\), dp\(15\)\);/row.setPadding(dp(16), dp(12), dp(16), dp(12));/'
mutant "M29 sub-screens lose their top padding"   S7 pa 's/(private LinearLayout menuScreen\(.*?ll\.setPadding\(dp\(22\), )dp\(44\)/$1dp(16)/s'
mutant "M30 other cards lose the 20dp gap"        S7 pa 's/danger, 20\);/danger, 12);/'
mutant "M31 the name's size grows, the model does not" S8 pa 's/nameTv\.setTextSize\(TypedValue\.COMPLEX_UNIT_SP, 28\);/nameTv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 40);/'
mutant "M32 the retry line loses its 48dp tap target" S9 pa 's/\s*if \(status\.hasOnClickListeners\(\)\) status\.setMinHeight\(dp\(ProfileHomeFit\.MIN_TOUCH\)\);//'
mutant "M33 the state line no longer checks again" S9 pa 's/\s*if \(unknown && !checking && !offline\) status\.setOnClickListener\(v -> probeSession\(\)\);//'
mutant "M34 the save text no longer opens Your data" S9 pa 's/\s*stv\.setOnClickListener\(v -> showYourData\(\)\);//'
mutant "M35 the save text clipped to Back up's height" S10 pa 's/new LinearLayout\.LayoutParams\(0, WRAP, 1f\);\n(\s*)slp\.leftMargin/new LinearLayout.LayoutParams(0, MATCH, 1f);\n$1slp.leftMargin/'
mutant "M36 the save text loses its 48dp tap target" S10 pa 's/\s*stv\.setMinHeight\(dp\(ProfileHomeFit\.MIN_TOUCH\)\);//'

if [ "$mutfails" -ne 0 ]; then echo "FAIL: $mutfails mutant(s) not convicted" >&2; exit 1; fi
echo "PASS (with --mutate)"
