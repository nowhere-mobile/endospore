#!/usr/bin/env bash
# test-profile-home-fit-java.sh [--mutate] -- the Profile app's Session tab fits one screen at default display and font
# size on the smallest release device, and still scrolls past that size, run under javac (NWP-20261130-10, redrawn for
# frames B-Home and B-Throwaway by NWP-20261213-02, and for the "This session" card and the tab bar by NWP-20261225-25).
#
# WHY THIS IS COMMITTED. On a Pixel on 0.5.53 the main screen scrolled and "Done" sat below the fold (docs/backlog.md,
# "The Profile app's main screen scrolls: ..."). ProfileHomeFit.java holds the sizes. This suite compiles it with
# PresetPicker.java, adds up the screen's height with a model, and pins that ProfileActivity reads those sizes.
#
# THE BUDGET. Pixel 7a (lynx) and Pixel 8 are 1080x2400 at density 420, so 914dp high. Pixel 10 (frankel) is 1080x2424,
# so 923dp. 914 less a 52dp status bar is 838 with a 24dp gesture bar and 814 with a 48dp three-button bar. The bars and
# the text heights (1.33 x sp, rounded up) are allowances, not measurements: only a handset proves the fit.
#
# THE MODEL (NWP-20261225-25: the screen the Session tab draws since NWP-20261220-12, a stored session, no update, no
# support-end line): the top padding; the identity card (its edges and padding, the header -- the 56dp circle or the
# name over the state line, whichever is higher --, then Lock and Log off); the "This session" card (its edges and
# padding, the 18sp heading, then six rows, each with the gap above it: the save row, Storage, Google account, SIM,
# Privacy level, and Standby and auto-wipe, whose value is counted on two lines); the bottom padding; and the tab bar,
# which sits below the scrolling content. The model before this slice still counted the menu card and Delete this
# profile, which NWP-20261122-22 and NWP-20261213-06 removed from this screen, and not the "This session" card or the
# tab bar: F2 stayed green while lynx scrolled by about 57dp (Chester, 2026-12-04). F7 runs the model on the values
# before this slice and must reproduce that overflow: it is what makes F2 meaningful. A throwaway and an offline
# session are modelled from the same builders (SessionTab.parts decides their parts).
#
#   F1 each size has its exact value
#   F2 a stored session fits 838dp, and each part has the height worked out by hand from the builders
#   F3 every level's name, an offline session and a throwaway fit 814dp too
#   F4 control: at font scale 1.3 the model exceeds 838dp, so the ScrollView stays
#   F5 every tap target is at least 48dp           F6 the total in ProfileHomeFit's comment: 792dp
#   F7 control: the values before NWP-20261225-25 total 896dp, over 838dp
#   S1 showConfirm's padding                         S2 the identity card: its padding, part gap, circle and buttons;
#                                                       the save row: SAVE_PAD inside its two 48dp tap targets
#   S3 Delete (Settings tab): padding, height, gap   S4 the Privacy level card: padding, gap, height, its scale
#   S5 the ScrollView stays and nothing hides it     S6 nothing is removed, and Lock stays the filled button
#   S7 other screens do not move                     S8 the text sizes the model assumes
#   S9 the state line is a 48dp target when it is a tap target; the save text opens Your data
#   S10 the save text sets its own height, at least 48dp: a wrapped save text (large text, a long failure) makes the
#       save row higher; the model counts one line, so this pin is what guards the wrap
#   S11 the "This session" card: CARD_GAP above it, its 18sp heading, its rows' padding, minimum, text and PART_GAP
#   S12 the tab bar's sizes the model counts (tabBar is read, not changed, by this suite)
#
# S5, S6, S7 and some of S8, S9, S11 and S12 pin what must not change, so they hold on the tree before this slice;
# --mutate proves each can fail, M10 proves through F2 that the model can, and M38 and M39 prove that a model which
# miscounts the screen fails (a "model" mutant breaks the cases, not the source).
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
    /** The Privacy level row's width left for the level's name at 15sp, and a character's width there. */
    static final double PICK_WIDTH = 120, CHAR_WIDTH = 7.6;
    /** Standby and auto-wipe's value (the idle and wipe choices, then the tie state) can wrap: count two lines. */
    static final int STANDBY_LINES = 2;
    /** ProfileActivity.tabBar's literals: the 1dp line, the row's 8dp top and 18dp bottom padding, an item's 6dp
     *  padding, 48dp minimum, 30dp icon and 4dp label gap (S12 pins them). */
    static final int TAB_LINE = 1, TAB_ROW_TOP = 8, TAB_ROW_BOTTOM = 18, TAB_ITEM_PAD = 6, TAB_MIN = 48, TAB_ICON = 30,
            TAB_LABEL_GAP = 4;
    static int fails = 0;

    /** One set of the screen's spacings. scale is the font scale; padInside says where the save row's padding is:
     *  inside its two tap targets (this slice) or around them (before NWP-20261225-25, a 72dp row). */
    static final class Dims {
        final int padTop, cardGap, sessionPad, partGap;
        final boolean padInside;
        final double scale;

        Dims(int padTop, int cardGap, int sessionPad, int partGap, boolean padInside, double scale) {
            this.padTop = padTop; this.cardGap = cardGap; this.sessionPad = sessionPad; this.partGap = partGap;
            this.padInside = padInside; this.scale = scale;
        }

        /** A text line's height: 1.33 x sp at this font scale, rounded up. */
        int text(int sp) {
            return (int) Math.ceil(sp * 1.33 * scale);
        }
    }

    static Dims now(double scale) {
        return new Dims(ProfileHomeFit.PAD_TOP, ProfileHomeFit.CARD_GAP, ProfileHomeFit.SESSION_PAD,
                ProfileHomeFit.PART_GAP, true, scale);
    }

    /** The values on main before NWP-20261225-25, which scrolled by about 57dp on lynx on 2026-12-04. */
    static final Dims OLD = new Dims(36, 14, 20, 18, false, 1.0);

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

    /** The identity card: 1dp edges, the padding, the header (the circle, or the name over the state line, whichever
     *  is higher), then each part below it with the gap above it. */
    static int identity(Dims d, int[] parts) {
        int header = Math.max(ProfileHomeFit.AVATAR, d.text(28) + 2 + d.text(13));
        int h = 2 + 2 * d.sessionPad + header;
        for (int p : parts) h += d.partGap + p;
        return h;
    }

    /** The save row with the gap above it: the save text (14sp) and Back up, each a 48dp target. */
    static int saveRow(Dims d) {
        int row = d.padInside ? Math.max(ProfileHomeFit.MIN_TOUCH, 2 * ProfileHomeFit.SAVE_PAD + d.text(14))
                : 2 * ProfileHomeFit.SAVE_PAD + Math.max(ProfileHomeFit.MIN_TOUCH, d.text(14));
        return d.partGap + row;
    }

    /** A shortcut row with the gap above it: the 14sp title over valueLines 13sp lines (2dp apart), the 20sp chevron. */
    static int shortcut(Dims d, int valueLines) {
        int col = d.text(14) + (valueLines > 0 ? 2 + valueLines * d.text(13) : 0);
        return d.partGap + Math.max(ProfileHomeFit.MIN_TOUCH, 2 * ProfileHomeFit.SAVE_PAD + Math.max(d.text(20), col));
    }

    /** The Privacy level row with CARD_GAP above it: the shield, the 14sp title over the scale, the level's name. */
    static int privacy(Dims d, String shown) {
        int col = d.text(14) + ProfileHomeFit.SCALE_GAP + 4;
        int inner = Math.max(22, Math.max(col, lines(shown) * d.text(15)));
        return d.cardGap + Math.max(ProfileHomeFit.MIN_TOUCH, 2 + 2 * ProfileHomeFit.PRIVACY_PAD + inner);
    }

    /** The "This session" card with CARD_GAP above it: 1dp edges, the padding, the 18sp heading, then its rows. */
    static int thisSession(Dims d, int[] rows) {
        int h = d.cardGap + 2 + 2 * d.sessionPad + d.text(18);
        for (int r : rows) h += r;
        return h;
    }

    /** The tab bar, below the scrolling content: the line, the row's padding, one item (icon, gap, 12sp label). */
    static int tabBar(Dims d) {
        int item = Math.max(TAB_MIN, 2 * TAB_ITEM_PAD + TAB_ICON + TAB_LABEL_GAP + d.text(12));
        return TAB_LINE + TAB_ROW_TOP + TAB_ROW_BOTTOM + item;
    }

    /** A stored session's identity card: the header, then Lock and Log off. */
    static int storedIdentity(Dims d) {
        return identity(d, new int[] {ProfileHomeFit.BUTTON});
    }

    /** A stored session's "This session" card: the save row, Storage, Google account, SIM, Privacy level, Standby. */
    static int storedCard(Dims d, String shown) {
        return thisSession(d, new int[] {saveRow(d), shortcut(d, 1), shortcut(d, 1), shortcut(d, 1), privacy(d, shown),
                shortcut(d, STANDBY_LINES)});
    }

    /** A stored session, no update, no support-end line. */
    static int stored(Dims d, String shown) {
        return d.padTop + storedIdentity(d) + storedCard(d, shown) + ProfileHomeFit.PAD_BOTTOM + tabBar(d);
    }

    /** A throwaway: Save to your store, the note (three lines, 10dp above it), Log off…; no "This session" card. */
    static int throwaway(Dims d) {
        int note = 10 + 3 * (d.text(13) + 3) - d.partGap;
        return d.padTop + identity(d, new int[] {ProfileHomeFit.BUTTON, note, ProfileHomeFit.BUTTON})
                + ProfileHomeFit.PAD_BOTTOM + tabBar(d);
    }

    /** An offline session: the offline note (six lines), Log off; then Privacy level and Standby. */
    static int offline(Dims d, String shown) {
        int note = 6 * (d.text(13) + 3);
        return d.padTop + identity(d, new int[] {note, ProfileHomeFit.BUTTON})
                + thisSession(d, new int[] {privacy(d, shown), shortcut(d, STANDBY_LINES)}) + ProfileHomeFit.PAD_BOTTOM
                + tabBar(d);
    }

    public static void main(String[] a) {
        exact("PAD_TOP", ProfileHomeFit.PAD_TOP, 16);
        exact("PAD_SIDE", ProfileHomeFit.PAD_SIDE, 16);
        exact("PAD_BOTTOM", ProfileHomeFit.PAD_BOTTOM, 16);
        exact("CARD_GAP", ProfileHomeFit.CARD_GAP, 10);
        exact("SESSION_PAD", ProfileHomeFit.SESSION_PAD, 16);
        exact("PART_GAP", ProfileHomeFit.PART_GAP, 12);
        exact("AVATAR", ProfileHomeFit.AVATAR, 56);
        exact("SAVE_PAD", ProfileHomeFit.SAVE_PAD, 12);
        exact("BUTTON", ProfileHomeFit.BUTTON, 50);
        exact("UPDATE_PAD", ProfileHomeFit.UPDATE_PAD, 16);
        exact("PRIVACY_PAD", ProfileHomeFit.PRIVACY_PAD, 14);
        exact("SCALE_GAP", ProfileHomeFit.SCALE_GAP, 8);
        exact("LINK_GAP", ProfileHomeFit.LINK_GAP, 4);
        exact("LINK_PAD", ProfileHomeFit.LINK_PAD, 8);
        exact("MIN_TOUCH", ProfileHomeFit.MIN_TOUCH, 48);

        Dims d = now(1.0);
        String std = ProfilePresets.STANDARD;
        int standard = stored(d, std);
        check("F2", standard <= GESTURE_BUDGET, "a stored session at Standard is " + standard + "dp, budget "
                + GESTURE_BUDGET + "dp");
        // Each part, worked out by hand from the builders, so a changed gap or a dropped line shows even where the
        // total still fits.
        check("F2", storedIdentity(d) == 154, "the identity card is " + storedIdentity(d)
                + "dp, want 154 (2 edges + 2x16 + the 58dp header + 12 + 50)");
        check("F2", saveRow(d) == 60, "the save row is " + saveRow(d) + "dp with its gap, want 60 (12 + 48)");
        check("F2", shortcut(d, 1) == 75, "a one-line shortcut is " + shortcut(d, 1)
                + "dp with its gap, want 75 (12 + 2x12 + 19 + 2 + 18)");
        check("F2", shortcut(d, STANDBY_LINES) == 93, "Standby and auto-wipe is " + shortcut(d, STANDBY_LINES)
                + "dp with its gap, want 93 (12 + 2x12 + 19 + 2 + 2x18: its value on two lines)");
        check("F2", privacy(d, std) == 71, "Privacy level is " + privacy(d, std) + "dp with its gap, want 71 (10 + 61)");
        check("F2", storedCard(d, std) == 517, "the \"This session\" card is " + storedCard(d, std)
                + "dp with its gap, want 517 (10 + 2 + 2x16 + 24 + 60 + 3x75 + 71 + 93)");
        check("F2", tabBar(d) == 89, "the tab bar is " + tabBar(d) + "dp, want 89 (1 + 8 + 18 + 6 + 30 + 4 + 16 + 6)");
        check("F2", standard == 16 + 154 + 517 + 16 + 89, "the total is " + standard + "dp, want 792 (16 + 154 + 517"
                + " + 16 + 89)");

        List<String> names = PresetPicker.dropdownNames(true);
        check("F3", names.size() == 6, "control: 6 levels, got " + names.size());
        for (String n : names) {
            int t = stored(d, n);
            check("F3", t <= BUTTONS_BUDGET, n + " is " + t + "dp, budget " + BUTTONS_BUDGET + "dp");
            int o = offline(d, n);
            check("F3", o <= BUTTONS_BUDGET, n + " offline is " + o + "dp, budget " + BUTTONS_BUDGET + "dp");
        }
        int tw = throwaway(d);
        check("F3", tw <= BUTTONS_BUDGET, "a throwaway is " + tw + "dp, budget " + BUTTONS_BUDGET + "dp");

        int big = stored(now(1.3), std);
        check("F4", big > GESTURE_BUDGET, "control: at font scale 1.3 a stored session is " + big + "dp, over "
                + GESTURE_BUDGET + "dp, so the ScrollView stays");

        check("F5", ProfileHomeFit.MIN_TOUCH >= 48, "MIN_TOUCH is " + ProfileHomeFit.MIN_TOUCH + "dp");
        check("F5", ProfileHomeFit.BUTTON >= ProfileHomeFit.MIN_TOUCH, "BUTTON is " + ProfileHomeFit.BUTTON + "dp");
        check("F5", saveRow(d) - d.partGap >= ProfileHomeFit.MIN_TOUCH, "the save row is " + (saveRow(d) - d.partGap)
                + "dp high");
        check("F5", shortcut(d, 0) - d.partGap >= ProfileHomeFit.MIN_TOUCH, "a shortcut with no value line is "
                + (shortcut(d, 0) - d.partGap) + "dp high");
        check("F5", privacy(d, std) - d.cardGap >= ProfileHomeFit.MIN_TOUCH, "Privacy level is "
                + (privacy(d, std) - d.cardGap) + "dp high");
        check("F5", TAB_MIN >= ProfileHomeFit.MIN_TOUCH, "a tab is at least " + TAB_MIN + "dp high");

        check("F6", standard == 792, "a stored session at Standard totals " + standard
                + "dp, ProfileHomeFit's comment says 792dp");

        int old = stored(OLD, std);
        check("F7", old > GESTURE_BUDGET, "control: the values before NWP-20261225-25 total " + old + "dp, over "
                + GESTURE_BUDGET + "dp (lynx scrolled by about 57dp on 2026-12-04)");
        check("F7", old == 896, "control: the values before NWP-20261225-25 total " + old + "dp, want 896 (36 + 168 + 587"
                + " + 16 + 89)");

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
sscard = body(s, 'private LinearLayout sessionShortcutsCard(')
short = body(s, 'private TextView sessionShortcut(')
standby = body(s, 'private void sessionStandbyRow(')
tabbar = body(s, 'private android.view.View tabBar(')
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
# NWP-20261225-25: the save row is a one-line shortcut's height: its padding is inside its two tap targets.
ok('S2', srow != '', 'control: sessionSaveRow is found')
has('S2', srow, 'row.setPadding(dp(14), 0, dp(14), 0);')
has('S2', srow, 'row.setMinimumHeight(dp(ProfileHomeFit.MIN_TOUCH));')
has('S2', srow, 'stv.setPadding(0, dp(ProfileHomeFit.SAVE_PAD), 0, dp(ProfileHomeFit.SAVE_PAD));')
has('S2', srow, 'backUpLink.setPadding(dp(8), dp(ProfileHomeFit.SAVE_PAD), 0, dp(ProfileHomeFit.SAVE_PAD));')
has('S2', srow, 'backUpLink.setMinHeight(dp(ProfileHomeFit.MIN_TOUCH));')
has('S2', srow, 'backUpLink.setMinWidth(dp(ProfileHomeFit.MIN_TOUCH));')
has('S2', srow, 'card.addView(row, sessionPartLp());')
ok('S2', srow.count('setPadding(') == 3, 'the save row sets 3 paddings, got %d' % srow.count('setPadding('))
for lit in ('dp(12)', 'dp(24)', 'dp(48)'):
    hasnot('S2', srow, lit)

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
has('S6', home, 'addPrivacyLevelCard(shortcuts);')  # NWP-20261220-12: a row of the "This session" card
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
has('S10', srow, 'row.addView(stv, slp);')
has('S10', srow, 'stv.setMinHeight(dp(ProfileHomeFit.MIN_TOUCH));')
hasnot('S10', srow, 'new LinearLayout.LayoutParams(0, MATCH, 1f)')

# NWP-20261225-25: the "This session" card and its rows, as the model counts them.
ok('S11', sscard != '' and short != '' and standby != '', 'control: the "This session" card\'s builders are found')
has('S11', home, 'if (shortcuts == null && SessionTab.inCard(part)) shortcuts = sessionShortcutsCard(ll);')
has('S11', sscard, 'parent.addView(gap, new LinearLayout.LayoutParams(MATCH, dp(ProfileHomeFit.CARD_GAP)));')
has('S11', sscard, 'LinearLayout card = sessionCard(parent);')
has('S11', sscard, 'head.setTextSize(TypedValue.COMPLEX_UNIT_SP, 18);')
has('S11', sscard, 'card.addView(head, new LinearLayout.LayoutParams(MATCH, WRAP));')
has('S11', short, 'row.setPadding(dp(14), dp(ProfileHomeFit.SAVE_PAD), dp(14), dp(ProfileHomeFit.SAVE_PAD));')
has('S11', short, 'row.setMinimumHeight(dp(ProfileHomeFit.MIN_TOUCH));')
has('S11', short, 't.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);')
has('S11', short, 'val.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);')
has('S11', short, 'vlp.topMargin = dp(2);')
has('S11', short, 'chev.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);')
has('S11', short, 'card.addView(row, sessionPartLp());')
has('S11', standby, 'final TextView val = sessionShortcut(card, SessionTab.STANDBY_TITLE,')
has('S11', home, 'addPrivacyLevelCard(shortcuts);')

# NWP-20261225-25: the tab bar's sizes, which the model counts below the scrolling content (tabBar is not this slice's).
ok('S12', tabbar != '', 'control: tabBar is found')
ok('S12', s.count('framed.addView(tabBar(shownTab), new LinearLayout.LayoutParams(MATCH, WRAP));') == 2,
   'the bar is drawn below the content at WRAP height, twice')
has('S12', tabbar, 'bar.addView(line, new LinearLayout.LayoutParams(MATCH, dp(1)));')
has('S12', tabbar, 'row.setPadding(dp(8), dp(8), dp(8), dp(18));')
has('S12', tabbar, 'item.setPadding(0, dp(6), 0, dp(6));')
has('S12', tabbar, 'item.setMinimumHeight(dp(48));')
has('S12', tabbar, 'item.addView(icon, new LinearLayout.LayoutParams(dp(22 + 36), dp(22 + 8)));')
has('S12', tabbar, 'llp.topMargin = dp(4);')
has('S12', tabbar, 'label.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);')
sys.exit(1 if fails else 0)
PY

# cases <ProfileHomeFit.java> <PresetPicker.java> <the model's .java> -> 0 pass, 1 a case failed or the class is missing
# (the only codes that convict a mutant), 3 it did not compile.
cases() {
  local hf="$1" pp="$2" model="$3" d f rc
  if [ ! -f "$hf" ]; then
    echo "  FAIL  F1 F2 F3 F5 F6 ProfileHomeFit.java does not exist: $hf"
    return 1
  fi
  d=$(mktemp -d -p "$W") || return 3
  for f in ProfilePresets WipeChoice WipeOnSave SettingsText; do cp "$SRC/$f.java" "$d/"; done
  cp "$hf" "$d/ProfileHomeFit.java"; cp "$pp" "$d/PresetPicker.java"; cp "$model" "$d/ProfileHomeFitCases.java"
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d"/*.java; then rm -rf "$d"; return 3; fi
  "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.ProfileHomeFitCases; rc=$?
  rm -rf "$d"
  return "$rc"
}

# suite <ProfileHomeFit.java> <PresetPicker.java> <ProfileActivity.java> <the model's .java> -> 0 pass, 1 a check
# failed, 3 no compile.
suite() {
  local rc=0 c
  cases "$1" "$2" "$4"; c=$?
  [ "$c" -eq 3 ] && return 3
  [ "$c" -eq 0 ] || rc=1
  python3 -I "$PINS" "$3"; c=$?
  [ "$c" -eq 0 ] || [ "$c" -eq 1 ] || return 3
  [ "$c" -eq 0 ] || rc=1
  return "$rc"
}

suite "$HF" "$PP" "$PA" "$CASES"; rc=$?
if [ "$rc" -ne 0 ]; then echo "FAIL: the Profile main screen's spacings (rc $rc)" >&2; exit 1; fi
[ "$MUTATE" = yes ] || { echo "PASS"; exit 0; }

# mutant <name> <the assertions that must convict it, space-separated> <hf|pp|pa|model> <perl substitution>
# (model = the cases above: a mutant there is a model that miscounts the screen.)
mutfails=0
mutant() {
  local name="$1" tags="$2" which="$3" expr="$4" d f t out rc miss=""
  local mhf="$HF" mpp="$PP" mpa="$PA" mmodel="$CASES"
  d=$(mktemp -d -p "$W") || { mutfails=$((mutfails+1)); return; }
  case "$which" in
    hf) t="$HF"; mhf="$d/m.java" ;;
    pp) t="$PP"; mpp="$d/m.java" ;;
    pa) t="$PA"; mpa="$d/m.java" ;;
    model) t="$CASES"; mmodel="$d/m.java" ;;
  esac
  f="$d/m.java"
  cp "$t" "$f"
  perl -0pi -e "$expr" "$f"
  if cmp -s "$f" "$t"; then
    echo "  MUTANT $name: DID NOT APPLY"; mutfails=$((mutfails+1)); rm -rf "$d"; return
  fi
  out=$(suite "$mhf" "$mpp" "$mpa" "$mmodel" 2>&1); rc=$?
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
mutant "M1 PAD_TOP back to 36"             F1 hf 's/PAD_TOP = 16;/PAD_TOP = 36;/'
mutant "M2 PAD_BOTTOM back to 8"           F1 hf 's/PAD_BOTTOM = 16;/PAD_BOTTOM = 8;/'
mutant "M3 CARD_GAP back to 14"            F1 hf 's/CARD_GAP = 10;/CARD_GAP = 14;/'
mutant "M4 SESSION_PAD back to 20"         F1 hf 's/SESSION_PAD = 16;/SESSION_PAD = 20;/'
# The task's M11: with PART_GAP 18 the screen is 828dp and still fits 838dp, so F2's parts convict it, not its budget.
mutant "M5 PART_GAP back to 18 (task M11)" "F1 F2" hf 's/PART_GAP = 12;/PART_GAP = 18;/'
mutant "M6 AVATAR 48"                      F1 hf 's/AVATAR = 56;/AVATAR = 48;/'
mutant "M7 BUTTON 48"                      F1 hf 's/BUTTON = 50;/BUTTON = 48;/'
mutant "M8 PRIVACY_PAD 12"                 F1 hf 's/PRIVACY_PAD = 14;/PRIVACY_PAD = 12;/'
mutant "M9 PAD_SIDE back to 22"            F1 hf 's/PAD_SIDE = 16;/PAD_SIDE = 22;/'
mutant "M10 the screen too tall"           "F1 F2 F3 F6" hf 's/PAD_TOP = 16;/PAD_TOP = 120;/'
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
# NWP-20261225-25. The task's M12, M13 and M14 are M37, M38 and M39 here: M11 to M36 were taken.
mutant "M37 the save row's padding a literal 24 again (task M12)" S2 pa 's/row\.setPadding\(dp\(14\), 0, dp\(14\), 0\);/row.setPadding(dp(14), dp(12), dp(14), dp(12));/'
mutant "M38 the model drops the tab bar (task M13)" F7 model 's/(static int stored\(Dims d, String shown\) \{.*?)\s*\+ tabBar\(d\);/$1;/s'
mutant "M39 the model counts Standby as one line (task M14)" F2 model 's/STANDBY_LINES = 2;/STANDBY_LINES = 1;/'
mutant "M40 the save text's padding a literal"   S2 pa 's/stv\.setPadding\(0, dp\(ProfileHomeFit\.SAVE_PAD\), 0, dp\(ProfileHomeFit\.SAVE_PAD\)\);/stv.setPadding(0, dp(12), 0, dp(12));/'
mutant "M41 the save row loses its minimum height" S2 pa 's/\s*row\.setMinimumHeight\(dp\(ProfileHomeFit\.MIN_TOUCH\)\);(\s*GradientDrawable rbg)/$1/'
mutant "M42 the \"This session\" card's gap a literal 14" S11 pa 's/parent\.addView\(gap, new LinearLayout\.LayoutParams\(MATCH, dp\(ProfileHomeFit\.CARD_GAP\)\)\);/parent.addView(gap, new LinearLayout.LayoutParams(MATCH, dp(14)));/'
mutant "M43 a shortcut row loses its 48dp minimum" S11 pa 's/(\n\s*)row\.setMinimumHeight\(dp\(ProfileHomeFit\.MIN_TOUCH\)\);(\s*GradientDrawable sbg)/$2/'
mutant "M44 the tab bar grows, the model does not" S12 pa 's/row\.setPadding\(dp\(8\), dp\(8\), dp\(8\), dp\(18\)\);/row.setPadding(dp(8), dp(8), dp(8), dp(30));/'
mutant "M45 the heading's size grows, the model does not" S11 pa 's/head\.setTextSize\(TypedValue\.COMPLEX_UNIT_SP, 18\);/head.setTextSize(TypedValue.COMPLEX_UNIT_SP, 22);/'

if [ "$mutfails" -ne 0 ]; then echo "FAIL: $mutfails mutant(s) not convicted" >&2; exit 1; fi
echo "PASS (with --mutate)"
