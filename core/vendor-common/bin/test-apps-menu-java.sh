#!/usr/bin/env bash
# test-apps-menu-java.sh [--mutate] -- the Apps tab's "⋯" menu and the fetch badge, under javac (NWP-20261213-04).
#
# WHY THIS IS COMMITTED. docs/product-decisions.md, 2026-11-20 ("DECIDED: the Profile app is redesigned with four tabs
# (Session, Apps, Data, Settings) ...", its Apps bullet): a "⋯" button holds Apps this device is holding, Offline media,
# App access and Re-archive idle apps, and an icon whose tap would fetch the app is drawn faded with a small download
# badge. Chester, 2026-11-20 ("let's do behind \"...\""): the controls the approved frame does not draw move behind the
# "⋯" too, unchanged. AppsMenu (pure java) is compiled as it stands with PopupSheet and AppsMenuCases
# (core/chooser/tests/apps-menu/run.sh): C1 the entries, C2 App access, C3 the content description byte for byte, C4 the
# labels are today's (the Settings tab's rows and StorageSheets.RECLAIM_TITLE), C5 the sheets break no PopupSheet rule.
# (Superseded by NWP-20261122-22: "the Settings tab's rows" -- Settings no longer draws Apps this device is holding or
# Offline media; C4 now checks that HELD and MEDIA are the titles of showHeldApps and showOfflineMedia, and that
# showSettings names neither.)
# ProfileActivity cannot be compiled off the build host, so the PINS below read it with comment lines stripped:
#   Q1 showYourApps holds no "Re-archive idle apps" and no showReclaimDialog(rcVal; showAppsMenu holds
#      showReclaimDialog(null (control).
#   Q2 showAppsMenu routes HELD to showHeldApps(), MEDIA to showOfflineMedia(), ACCESS to showAppAccess() and RECLAIM
#      to showReclaimDialog(null, ...); its sheet is SheetDialog.picker titled AppsMenu.TITLE, one Option per entry, no
#      chips, none current, only RECLAIM described by reclaimLabel(reclaimIdleMs(this)). showAppAccess opens a sheet
#      titled AppsMenu.ACCESS, or the one screen offered.
#   Q3 FetchBadge is added only inside appKeepRow's `if (keepRowFetch.contains(pkg)) {` block, with the icon at alpha
#      0.75, and appKeepRow holds exactly one icon.setOnClickListener.
#   Q4 no colour literal (0x + 8 hex digits, Color.rgb/argb/parseColor) in FetchBadge.java, AppsMenuButton.java,
#      showAppsMenu, showAppAccess or appsMenuAddMore; each drawn view reads its colours from GatePalette.active()
#      (control: GatePalette.java declares secondary and buttonLn).
#   Q5 no AlertDialog.Builder in any of them.
#   Q6 showReclaimDialog paints the chip only under `if (chip != null)`.
#   Q7 refreshPendingRow drops a late recount when the SCREEN has left, never on ll (the sheet's controls, off the
#      window while the sheet is closed).
#   A  the moved controls (the Google Play row, the intro note, the sign-in line, "Backups while apps set up", the
#      summary and the install-pending row) are added to `more` exactly once and never to ll, the screen above the list
#      (control: the list is still added to ll); showYourApps hands `more` to yourAppsMore, showAppsMenu puts
#      yourAppsMore in its sheet (appsMenuAddMore), and SheetDialog.picker still shows a ScrollView holding the panel.
#   B  the button is the head's first child, aligned to the end, described by AppsMenu.describe(appsMenuEntries()) and
#      opening showAppsMenu().
#   R  the "⋯" sheet closes before a moved control changes the screen (review RF-001): showAppsMenu keeps its sheet in
#      appsMenuDialog, closeAppsMenu dismisses it, and the setContentView override calls closeAppsMenu before
#      super.setContentView. The paths are pinned link by link: the install row's Offline media link opens
#      showOfflineMedia, which puts its screen up at once; turnPlayOn and turnPlayOff show Your apps again, which puts
#      its screen up (finishMenuScreen -> presentMenuScreen -> setContentView) before its list thread starts.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-apps-menu-java.sh            # the cases and the pins
#   bash test-apps-menu-java.sh --mutate   # ... plus broken copies that must each be CONVICTED, and one that must not
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRCDIR="$root/core/chooser/src/com/nowhere/chooser"
ACT="$SRCDIR/ProfileActivity.java"
MENU="$SRCDIR/AppsMenu.java"
BADGE="$SRCDIR/FetchBadge.java"
BTN="$SRCDIR/AppsMenuButton.java"
POP="$SRCDIR/PopupSheet.java"
PAL="$SRCDIR/GatePalette.java"
SHEET="$SRCDIR/SheetDialog.java"
STOR="$SRCDIR/StorageSheets.java"
RUN="$root/core/chooser/tests/apps-menu/run.sh"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

W=$(mktemp -d) || exit 2
export W
trap 'rm -rf "$W"' EXIT

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip." >&2
  exit 2
fi
export JAVAC JAVA
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FAIL: this suite needs python3" >&2; exit 2; }
for f in "$ACT" "$MENU" "$BADGE" "$BTN" "$POP" "$PAL" "$SHEET" "$STOR" "$RUN"; do
  [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 2; }
done

PINS="$W/pins.py"
cat > "$PINS" <<'PYEOF'
import re, sys

act, badge, btn, pal, sheet = (open(p, encoding='utf-8').read() for p in sys.argv[1:6])
bad = []

def nc(t):
    """t without // comment lines and without the trailing // comment of a line (outside a string)."""
    out = []
    for l in t.split('\n'):
        if l.lstrip().startswith('//') or l.lstrip().startswith('*') or l.lstrip().startswith('/*'):
            continue
        q, i = False, 0
        while i < len(l):
            c = l[i]
            if c == '\\' and q: i += 2; continue
            if c == '"': q = not q
            if not q and l.startswith('//', i): l = l[:i].rstrip(); break
            i += 1
        out.append(l)
    return '\n'.join(out)

def body(t, sig):
    """The member from its signature to the brace that closes it, or '' when it is not there exactly once."""
    if t.count(sig) != 1: return ''
    at = t.index(sig)
    j = t.index('{', at + len(sig) - 1)
    d = 0
    for k in range(j, len(t)):
        if t[k] == '{': d += 1
        elif t[k] == '}':
            d -= 1
            if d == 0: return t[at:k + 1]
    return ''

def block_at(t, at):
    """From the { at or after at to its matching }."""
    j = t.find('{', at)
    if j < 0: return ''
    d = 0
    for k in range(j, len(t)):
        if t[k] == '{': d += 1
        elif t[k] == '}':
            d -= 1
            if d == 0: return t[j:k + 1]
    return ''

def pin(name, ok, why):
    print(('  ok   ' if ok else '  PIN  ') + name + ('' if ok else ' -- ' + why))
    if not ok: bad.append(name)

A = nc(act)
sya = body(A, 'private void showYourApps() {')
menu = body(A, 'private void showAppsMenu() {')
access = body(A, 'private void showAppAccess() {')
addmore = body(A, 'private void appsMenuAddMore(android.app.Dialog dlg, LinearLayout more) {')
akr = body(A, 'private LinearLayout appKeepRow(final String pkg, Long sizeBytes, final boolean sideloaded, final Runnable onChange) {')
rcd = body(A, 'private void showReclaimDialog(final TextView chip, final long[] cur) {')
carried = body(A, 'private boolean appAccessCarried() {')
gcount = body(A, 'private int appAccessGoogleCount() {')
pin('P0 the members are there', all([sya, menu, access, addmore, akr, rcd, carried, gcount]),
    'a member is missing or declared twice')

# Q1
pin('Q1 showYourApps holds no "Re-archive idle apps" and no showReclaimDialog(rcVal',
    '"Re-archive idle apps"' not in sya and 'showReclaimDialog(rcVal' not in sya and 'rcRow' not in sya,
    'the re-archive row is still on the screen')
pin('Q1 control: showAppsMenu holds showReclaimDialog(null', 'showReclaimDialog(null' in menu, 'no showReclaimDialog(null')

# Q2
routes = [('HELD', r'showHeldApps\(\);'), ('MEDIA', r'showOfflineMedia\(\);'), ('ACCESS', r'showAppAccess\(\);'),
          ('RECLAIM', r'showReclaimDialog\(null, new long\[\] \{ reclaimIdleMs\(this\) \}\);')]
for k, call in routes:
    n = len(re.findall(r'AppsMenu\.' + k + r'\.equals\(e\)\)\s*' + call, menu))
    pin('Q2 showAppsMenu routes ' + k + ' to ' + call.replace('\\', '').split('(')[0] + '()', n == 1,
        '%d routes, want 1' % n)
for k, call in routes:
    n = len(re.findall(r'(?<![A-Za-z0-9_.])' + call.split('\\(')[0] + r'\(', menu))
    pin('Q2 ' + call.replace('\\', '').split('(')[0] + ' is called once in showAppsMenu', n == 1, '%d calls, want 1' % n)
pin('Q2 showAppsMenu reads its entries once and dispatches by the same list',
    menu.count('appsMenuEntries()') == 1 and 'String e = entries.get(which);' in menu, 'entries read twice or not used')
pin('Q2 the sheet is SheetDialog.picker titled AppsMenu.TITLE',
    'SheetDialog.picker(this, new PopupSheet.Picker(AppsMenu.TITLE, options), which -> {' in menu, 'not the picker')
pin('Q2 one Option per entry, no chips, none current, only RECLAIM described by reclaimLabel(reclaimIdleMs(this))',
    re.search(r'for \(String e : entries\)\s*options\.add\(new PopupSheet\.Option\(e, null,\s*AppsMenu\.RECLAIM\.equals\(e\) '
              r'\? reclaimLabel\(reclaimIdleMs\(this\)\) : null, false\)\);', menu) is not None, 'the options differ')
pin('Q2 the entries: AppsMenu.entries(offlineSession, access), access from AppsMenu.access on the two rules',
    re.search(r'AppsMenu\.access\(CarriedAccess\.ROW_LABEL, appAccessCarried\(\),\s*GoogleSignOut\.GROUP_LABEL, '
              r'appAccessGoogleCount\(\) > 0\)\.isEmpty\(\);\s*return AppsMenu\.entries\(offlineSession, access\);',
              body(A, 'private java.util.List<String> appsMenuEntries() {')) is not None, 'appsMenuEntries differs')
pin('Q2 carried is showSecurity\'s throwaway rule',
    'return !("LOCAL".equals(sessionType) && !offlineSession);' in carried, carried)
pin('Q2 Google: offered and at least one account, read as addGoogleSignOutCard reads them',
    'if (!GoogleSignOut.offered(sessionType, offlineSession)) return 0;' in gcount
    and 'getAccountsByType(GoogleSignOut.ACCOUNT_TYPE)' in gcount, gcount)
pin('Q2 showAppAccess: a sheet titled AppsMenu.ACCESS with the Google subtitle, or the one screen offered, or nothing',
    'if (offered.isEmpty()) return;' in access
    and 'SheetDialog.picker(this, new PopupSheet.Picker(AppsMenu.ACCESS, options), which -> {' in access
    and 'GoogleSignOut.GROUP_LABEL.equals(e) ? GoogleSignOut.groupSubtitle(google) : null, false));' in access
    and access.count('showCarriedAccess();') == 2 and access.count('showGoogleAccounts();') == 2,
    'showAppAccess differs')

# Q3
guard = 'if (keepRowFetch.contains(pkg)) {'
g = block_at(akr, akr.find(guard)) if akr.count(guard) == 1 else ''
pin('Q3 appKeepRow has one keepRowFetch guard', g != '', 'no single guard')
pin('Q3 FetchBadge is added only inside the keepRowFetch guard',
    A.count('new FetchBadge(') == 1 and g.count('iconFrame.addView(new FetchBadge(this), fblp);') == 1,
    'FetchBadge outside the guard, or more than one')
pin('Q3 the fetching icon is drawn at alpha 0.75, and no other icon is faded',
    g.count('icon.setAlpha(0.75f);') == 1 and akr.count('icon.setAlpha(') == 1, 'alpha differs')
pin('Q3 appKeepRow holds exactly one icon.setOnClickListener, after the guard (NWP-20261213-07: every icon acts on a tap)',
    akr.count('icon.setOnClickListener(') == 1 and g.count('icon.setOnClickListener(') == 0,
    '%d listeners' % akr.count('icon.setOnClickListener('))
pin('Q3 the icon is the 38dp child of a frame that leaves room for the 5dp offset',
    'new android.widget.FrameLayout.LayoutParams(dp(38), dp(38))' in akr and 'iconFrame.addView(icon, iflp);' in akr
    and 'new LinearLayout.LayoutParams(dp(48), dp(48))' in akr and 'row.addView(iconFrame, ilp);' in akr
    and 'new android.widget.FrameLayout.LayoutParams(dp(16), dp(16))' in g, 'the frame differs')

# Q4 / Q5
LIT = re.compile(r'0x[0-9A-Fa-f]{8}|Color\.(rgb|argb|parseColor)\s*\(')
for name, t in [('FetchBadge.java', nc(badge)), ('AppsMenuButton.java', nc(btn)), ('showAppsMenu', menu),
                ('showAppAccess', access), ('appsMenuAddMore', addmore)]:
    pin('Q4 no colour literal in ' + name, not LIT.search(t), 'found ' + (LIT.search(t).group(0) if LIT.search(t) else ''))
    pin('Q5 no AlertDialog.Builder in ' + name, 'AlertDialog.Builder' not in t, 'an AlertDialog')
pin('Q4 FetchBadge draws bg fill and an accent ring and arrow from GatePalette.active()',
    'GatePalette.active()' in badge and 'fill.setColor(p.bg);' in badge and 'ring.setColor(p.accent);' in badge
    and 'arrow.setColor(p.accent);' in badge, 'the badge colours differ')
pin('Q4 the button draws fieldBg, a buttonLn ring and secondary dots from GatePalette.active()',
    'GatePalette.active()' in btn and 'fill.setColor(p.fieldBg);' in btn and 'ring.setColor(p.buttonLn);' in btn
    and 'dot.setColor(p.secondary);' in btn, 'the button colours differ')
pin('Q4 control: GatePalette declares secondary and buttonLn',
    re.search(r'final int [^;]*\bsecondary\b[^;]*\bbuttonLn\b', pal) is not None, 'no B3 roles')

# Q6
pin('Q6 showReclaimDialog paints the chip only when there is one',
    rcd.count('if (chip != null) paintReclaimChip(chip, cur[0]);') == 1 and rcd.count('paintReclaimChip(') == 1,
    'the paint is not guarded')

# Q7
refresh = A.rfind('private void refreshPendingRow(')
rb = block_at(A, refresh) if refresh >= 0 else ''
pin('Q7 refreshPendingRow checks the screen, not ll, before it draws',
    'if (!screen.isAttachedToWindow()) return;' in rb and 'll.isAttachedToWindow()' not in rb,
    'the recount checks the wrong view')

# A: the moved controls
for name, on_more, on_ll in [
        ('the Google Play row', 'playRow(more);', r'playRow\(ll\)'),
        ('the intro note', 'more.addView(note, nlp);', r'll\.addView\(note\b'),
        ('the sign-in line', 'more.addView(signIn, silp);', r'll\.addView\(signIn\b'),
        ('"Backups while apps set up"', 'more.addView(shRow, new LinearLayout.LayoutParams(MATCH, WRAP));', r'll\.addView\(shRow\b'),
        ('the summary line', 'more.addView(summary, smlp);', r'll\.addView\(summary\b'),
        ('the install-pending row', 'applyPendingRow(more, summary, pendingRowView, pendingShown, pendingAuto.size());',
         r'applyPendingRow\(ll,')]:
    pin('A ' + name + ' is behind the "⋯" and not on the screen above the list',
        sya.count(on_more) == 1 and not re.search(on_ll, sya), 'on the screen, or not in more')
pin('A the install row redraws in more on a sweep-state change',
    'applyPendingRow(more, summary, pendingRowView, pendingShown, pendingShown[0]);' in sya
    and 'refreshPendingRow(ll, more, summary, pendingRowView, pendingShown, pendingTicket);' in sya
    and 'refreshPendingRow(ll, more, summary, pendingRowView, pendingShown, pendingTicket, true);' in sya,
    'a redraw targets the screen')
pin('A control: the list is still on the screen', 'll.addView(list, new LinearLayout.LayoutParams(MATCH, WRAP));' in sya,
    'no list')
pin('A showYourApps hands its controls to yourAppsMore, and showAppsMenu puts them in its sheet',
    sya.count('yourAppsMore = more;') == 1 and menu.count('appsMenuAddMore(dlg, yourAppsMore);') == 1
    and 'android.app.Dialog dlg = SheetDialog.picker(' in menu, 'the controls are not reachable from the sheet')
pin('A appsMenuAddMore finds the panel as SheetDialog.picker builds it and moves more out of its last sheet',
    'dlg.findViewById(android.R.id.content)' in addmore and 'instanceof android.widget.ScrollView' in addmore
    and '((android.widget.ScrollView) scroll).getChildAt(0)' in addmore and '.removeView(more);' in addmore
    and '((LinearLayout) panel).addView(more, mlp);' in addmore, 'appsMenuAddMore differs')
sp = body(sheet, 'static Dialog picker(Context ctx, PopupSheet.Picker m, IntConsumer onPick) {')
sh = body(sheet, 'private static void show(Dialog dlg, LinearLayout panel, boolean held) {')
pin('A SheetDialog.picker shows a ScrollView whose child is the panel',
    'show(dlg, panel, false);' in sp and 'scroll.addView(panel, ' in sh and 'window(dlg, scroll);' in sh,
    'the sheet shape changed: appsMenuAddMore would add nothing')

# B: the button
pin('B the button is the head\'s first child, 44dp, at the end, described and opening showAppsMenu()',
    'final AppsMenuButton menuButton = new AppsMenuButton(this);' in sya
    and 'menuButton.setContentDescription(AppsMenu.describe(appsMenuEntries()));' in sya
    and 'menuButton.setOnClickListener(v -> showAppsMenu());' in sya
    and 'new LinearLayout.LayoutParams(dp(44), dp(44));' in sya and 'mblp.gravity = Gravity.END;' in sya
    and 'head.addView(menuButton, 0, mblp);' in sya, 'the button differs')

# R: the sheet closes before a moved control changes the screen
scv = body(A, 'public void setContentView(android.view.View view) {')
close = body(A, 'private void closeAppsMenu() {')
pin('R setContentView closes the "⋯" sheet before it puts up the next screen',
    scv.count('closeAppsMenu();') == 1 and scv.count('super.setContentView(view);') == 1
    and scv.index('closeAppsMenu();') < scv.index('super.setContentView(view);'), 'the sheet stays over the next screen')
pin('R showAppsMenu keeps its sheet in appsMenuDialog',
    menu.count('appsMenuDialog = dlg;') == 1 and menu.index('android.app.Dialog dlg = SheetDialog.picker(') < menu.index('appsMenuDialog = dlg;'),
    'closeAppsMenu cannot reach the sheet')
pin('R closeAppsMenu forgets and dismisses the open sheet',
    'final android.app.Dialog d = appsMenuDialog;' in close and 'appsMenuDialog = null;' in close
    and 'if (d == null || !d.isShowing()) return;' in close and close.count('d.dismiss();') == 1,
    'closeAppsMenu does not dismiss')
pin('R the install row\'s Offline media link opens showOfflineMedia, which puts its screen up at once',
    A.count('to.setOnClickListener(v -> showOfflineMedia());') == 1
    and 'setContentView(loadingSc);' in body(A, 'private void showOfflineMedia() {'), 'the link path changed')
yfin = 'finishMenuScreen(ll, this::showPreferences, head);'
pin('R the Google Play row shows Your apps again, which puts its screen up before its list thread',
    'showYourApps();' in body(A, 'private void turnPlayOn() {') and 'showYourApps();' in body(A, 'private void turnPlayOff() {')
    and sya.count(yfin) == 1 and sya.index(yfin) < sya.index('new Thread(')
    and 'else presentMenuScreen(head, ll);' in body(A, 'private void finishMenuScreen(LinearLayout ll, Runnable onBack, LinearLayout head) {')
    and 'setContentView(root);' in body(A, 'private void presentMenuScreen(LinearLayout head, LinearLayout ll) {'),
    'the Play path changed')

sys.exit(1 if bad else 0)
PYEOF

# suite <AppsMenu.java> <ProfileActivity.java> <FetchBadge.java> -> 0 pass, 1 a case or a pin failed (the only rc
# that convicts a mutant), 2 a source is missing, 3 the class did not compile.
suite() {
  local menu="$1" act="$2" badge="$3" rc
  bash "$RUN" "$menu" "$POP" "$act" "$STOR"; rc=$?
  [ "$rc" = 0 ] || return "$rc"
  python3 "$PINS" "$act" "$badge" "$BTN" "$PAL" "$SHEET" || return 1
  return 0
}

echo "== $MENU + pins in $ACT"
suite "$MENU" "$ACT" "$BADGE" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || { echo "all cases and pins passed"; exit 0; }

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl" >&2; exit 2; }
echo "== mutations (each must be CONVICTED by the case or pin it names: rc 1 only)"
fails=0
# mut <label> <want: convict|survive> <target: menu|act|badge> <perl-expr>
# A convicted mutant must fail with rc 1 AND fail the case or pin its label names in parentheses.
mut() {
  local label="$1" want="$2" target="$3" expr="$4" d rc m a b orig t id
  d=$(mktemp -d -p "$W"); m="$d/AppsMenu.java"; a="$d/ProfileActivity.java"; b="$d/FetchBadge.java"
  cp "$MENU" "$m"; cp "$ACT" "$a"; cp "$BADGE" "$b"
  case "$target" in menu) orig="$MENU"; t="$m" ;; act) orig="$ACT"; t="$a" ;; badge) orig="$BADGE"; t="$b" ;; esac
  perl -0pi -e "$expr" "$t" || { echo "  ERROR     $label -- perl failed"; fails=$((fails+1)); return; }
  if cmp -s "$t" "$orig"; then echo "  INERT     $label"; fails=$((fails+1)); return; fi
  suite "$m" "$a" "$b" >"$d/out" 2>&1; rc=$?
  if [ "$want" = convict ]; then
    id=${label##*(}; id=${id%)}
    if [ "$rc" = 1 ] && grep -qE "^  (FAIL|PIN ) $id " "$d/out"; then echo "  CONVICTED $label"
    else echo "  SURVIVED  $label (rc $rc)"; grep -E 'FAIL|PIN ' "$d/out" | head -5 | sed 's/^/      /'; fails=$((fails+1)); fi
  else
    if [ "$rc" = 0 ]; then echo "  SURVIVED  $label (as it must)"
    else echo "  CONVICTED $label (it must survive, rc $rc)"; grep -E 'FAIL|PIN ' "$d/out" | head -5 | sed 's/^/      /'; fails=$((fails+1)); fi
  fi
}
mut 'N1 HELD offered offline (C1)' convict menu \
  's/if \(!offline\) \{\n(\s*)out\.add\(HELD\);/out.add(HELD);\n$1if (!offline) {/'
mut 'N2 ACCESS always offered (C1)' convict menu 's/if \(access\) out\.add\(ACCESS\);/out.add(ACCESS);/'
mut 'N3 describe() prefixes "More: " (C3)' convict menu 's/return String\.join\(", ", entries\);/return "More: " + String.join(", ", entries);/'
mut 'N4 the badge outside the guard (Q3)' convict act \
  's/\n([ \t]*)iconFrame\.addView\(new FetchBadge\(this\), fblp\);\n([ \t]*)\}/\n$2}\n$2iconFrame.addView(new FetchBadge(this), fblp);/'
mut 'N5 a second icon listener (Q3)' convict act \
  's/(\n([ \t]*)row\.addView\(iconFrame, ilp\);)/$1\n$2icon.setOnClickListener(v -> yourAppsTap(pkg));/'
mut 'N6 the Re-archive row back in showYourApps (Q1)' convict act \
  's/(\n([ \t]*)more\.addView\(signIn, silp\);)/$1\n$2final TextView rcVal = new TextView(this);\n$2rcVal.setText("Re-archive idle apps");\n$2rcVal.setOnClickListener(v -> showReclaimDialog(rcVal, new long[] { reclaimIdleMs(this) }));\n$2ll.addView(rcVal);/'
mut 'N7 MEDIA routed to showHeldApps (Q2)' convict act 's/AppsMenu\.MEDIA\.equals\(e\)\) showOfflineMedia\(\);/AppsMenu.MEDIA.equals(e)) showHeldApps();/'
mut 'N8 a literal colour in FetchBadge (Q4)' convict badge 's/fill\.setColor\(p\.bg\);/fill.setColor(0xFF0B0F14);/'
mut 'N9 the reclaim paint unguarded (Q6)' convict act 's/if \(chip != null\) paintReclaimChip\(chip, cur\[0\]\);/paintReclaimChip(chip, cur[0]);/'
mut 'A1 the summary line back on the screen above the list (A)' convict act 's/more\.addView\(summary, smlp\);/ll.addView(summary, smlp);/'
mut 'A2 the intro note back on the screen above the list (A)' convict act 's/more\.addView\(note, nlp\);/ll.addView(note, nlp);/'
mut 'A3 the sheet never shows the moved controls (A)' convict act 's/\n[ \t]*appsMenuAddMore\(dlg, yourAppsMore\);//'
mut 'A4 the recount checks ll, not the screen (Q7)' convict act 's/if \(!screen\.isAttachedToWindow\(\)\) return;/if (!ll.isAttachedToWindow()) return;/'
mut 'A5 the button opens nothing (B)' convict act 's/menuButton\.setOnClickListener\(v -> showAppsMenu\(\)\);//'
mut 'R1 setContentView leaves the sheet open (R)' convict act 's/\n[ \t]*closeAppsMenu\(\); \/\/ NWP-20261213-04: a new screen[^\n]*//'
mut 'R2 showAppsMenu forgets its sheet (R)' convict act 's/\n[ \t]*appsMenuDialog = dlg;//'
mut 'R3 closeAppsMenu never dismisses (R)' convict act 's/\n[ \t]*d\.dismiss\(\);//'
mut 'N10 Settings draws the HELD row again (C4)' convict act \
  's/(\n        \/\/ Delete: a deliberate, separate destructive action)/\n        sectionCard(ll, null, new String[]{"Apps this device is holding"}, new Runnable[]{() -> showHeldApps()}, false);$1/'
mut 'N11 HELD is no longer the held screen title (C4)' convict menu 's/HELD = "Apps this device is holding";/HELD = "Apps held here";/'
mut 'K1 control: a comment worded differently' survive act \
  's|// NWP-20261213-04: the "⋯" sheet has no chip|// NWP-20261213-04: no chip on the "⋯" sheet|'
[ "$fails" = 0 ] || { echo "FAILED: $fails mutant(s) not as wanted"; exit 1; }
echo "all mutants convicted, and the control survived"
