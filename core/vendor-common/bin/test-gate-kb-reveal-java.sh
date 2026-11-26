#!/usr/bin/env bash
# test-gate-kb-reveal-java.sh [--mutate] -- the gate scrolls the form above the keyboard, and the Help intro's last step
# has no Skip, under javac (NWP-20261122-22).
#
# WHY THIS IS COMMITTED. Chester, 2026-11-22: tapping the profile field brought the keyboard up over the passphrase
# field and part of the profile field, because the gate scrolled only as far as Android's own focus scroll, the focused
# field's edge. GateKbReveal.scrollFor holds the rule (pure, java.lang only): never scroll back up; scroll down just far
# enough that the part below the focused field shows, with a margin; never so far that the focused field's top leaves
# the viewport. Chester, the same day, on duplicate links: the intro's last step showed Skip beside Done, and both go to
# Help home; GateHelpHome.skipShown says which steps show it.
#
# The CASES (core/chooser/tests/gate-kb-reveal/run.sh) compile GateKbReveal and GateHelpHome (with GateHelpPages and
# HelpPages, which it reads) as they stand with GateKbRevealCases: K1 nothing moves when everything fits; K2 it scrolls
# to show revealBottom + margin, exactly; K3 it never scrolls up; K4 on a short viewport it stops at the focused field's
# top; K5 a viewport <= 0, or a reveal that ends above the focused field, leaves curY; S1 skipShown is true for steps
# 0..n-2 and false for the last and out of range. ChooserActivity and GateHelpScreen cannot be compiled off the build
# host, so the PINS read them with comments stripped (string literals kept) and whitespace removed:
#   L1 the gate's ScrollView has one layout-change listener, added after it holds gateRoot, that runs gateKbReveal
#      (posted) only when the viewport got shorter (the keyboard came up);
#   L2 it has one global focus listener that runs gateKbReveal (posted) only when focus lands on the profile, passphrase
#      or confirm field; gateKbReveal(gateScroll, gateRoot) is called from those two and nowhere else;
#   R  gateKbReveal maps the focused field to what must show below it -- the profile field to gatePassRow (the
#      passphrase and its arrow), the passphrase to the confirm field's wrapper while creating a profile and to
#      gatePassRow otherwise, the confirm field to its own wrapper -- returns on any other focus, falls back to the
#      focused field when that view is not shown, measures both in root's coordinates, and asks
#      GateKbReveal.scrollFor(scrollY, height, focus top, the lower bottom, dp(24)), scrolling only when it moves;
#   G  GateHelpScreen.intro builds and adds Skip only inside `if (GateHelpHome.skipShown(step))`.
# test-gate-help-combo-java.sh walks the intro's real view tree (T7, T8) for Skip.
#
# What it does NOT prove: the scroll on a handset (the keyboard's height, the IME's own scroll). The merger opens the
# gate on lynx, taps the profile field and checks that the passphrase row and its arrow show above the keyboard, then
# Create a profile and the confirm field.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC OR NO PYTHON3, IT NEVER SKIPS. javac comes from PATH, else from the build host's
# JDK below.
#
#   bash test-gate-kb-reveal-java.sh            # the cases and the pins
#   bash test-gate-kb-reveal-java.sh --mutate   # ... plus broken copies that must each FAIL by their named check
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRCDIR="$root/core/chooser/src/com/nowhere/chooser"
KB="$SRCDIR/GateKbReveal.java"
HOME_SRC="$SRCDIR/GateHelpHome.java"
GPAGES="$SRCDIR/GateHelpPages.java"
PAGES="$SRCDIR/HelpPages.java"
ACT="$SRCDIR/ChooserActivity.java"
SCREEN="$SRCDIR/GateHelpScreen.java"
RUN="$root/core/chooser/tests/gate-kb-reveal/run.sh"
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
for f in "$KB" "$HOME_SRC" "$GPAGES" "$PAGES" "$ACT" "$SCREEN" "$RUN"; do
  [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 2; }
done

cat > "$W/pins.py" <<'PYEOF'
import re, sys

def lit_end(src, i):
    c = src[i]; j = i + 1
    while j < len(src) and src[j] != c:
        j += 2 if src[j] == '\\' else 1
    return j + 1

def strip(src):
    """Comments out, string and char literals kept verbatim."""
    out = []; i = 0; n = len(src)
    while i < n:
        d = src[i:i+2]
        if d == '//':
            while i < n and src[i] != '\n': i += 1
        elif d == '/*':
            j = src.find('*/', i + 2); i = n if j < 0 else j + 2; out.append(' ')
        elif src[i] in '"\'':
            e = lit_end(src, i); out.append(src[i:e]); i = e
        else:
            out.append(src[i]); i += 1
    return ''.join(out)

def match(code, i, o, c):
    d = 0; j = i
    while j < len(code):
        ch = code[j]
        if ch in '"\'': j = lit_end(code, j); continue
        if ch == o: d += 1
        elif ch == c:
            d -= 1
            if d == 0: return j
        j += 1
    return -1

def norm(s): return re.sub(r'\s+', '', s)

def method(code, name):
    """The body of the method `name` (between its braces, normalised), or None."""
    m = re.search(r'(?:private\s+|static\s+)+[\w.<>\[\]]+\s+' + name + r'\s*\(', code)
    if not m: return None
    pc = match(code, m.end() - 1, '(', ')')
    if pc < 0: return None
    o = code.find('{', pc); e = match(code, o, '{', '}')
    return None if o < 0 or e < 0 else norm(code[o + 1:e])

def calls(nb, tok):
    """Each call `tok(...)` in normalised text, its whole text."""
    out = []
    for m in re.finditer(re.escape(tok) + r'\(', nb):
        pc = match(nb, m.end() - 1, '(', ')')
        if pc > 0: out.append((m.start(), nb[m.start():pc + 1]))
    return out

acode = strip(open(sys.argv[1], encoding='utf-8').read())
act = norm(acode)
scr = strip(open(sys.argv[2], encoding='utf-8').read())
res = {}
def pin(name, fl): res[name] = fl

REVEAL = 'gateScroll.post(()->gateKbReveal(gateScroll,gateRoot))'

# L1 the layout listener
fl = []
ls = calls(act, 'gateScroll.addOnLayoutChangeListener')
held = act.find('gateScroll.addView(gateRoot);')
if len(ls) != 1: fl.append('gateScroll has %d layout-change listeners, want 1' % len(ls))
else:
    at, c = ls[0]
    want = 'gateScroll.addOnLayoutChangeListener((lv,lL,lT,lR,lB,oL,oT,oR,oB)->{if(lB-lT<oB-oT)' + REVEAL + ';})'
    if c != want: fl.append('the layout listener is %s, want %s' % (c, want))
    if held < 0 or not held < at: fl.append('the layout listener is not added after gateScroll holds gateRoot')
pin('L1 the reveal runs when the keyboard shrinks the gate', fl)

# L2 the focus listener, and no other caller
fl = []
fs = calls(act, 'gateScroll.getViewTreeObserver().addOnGlobalFocusChangeListener')
if len(fs) != 1: fl.append('gateScroll has %d global focus listeners, want 1' % len(fs))
else:
    at, c = fs[0]
    want = ('gateScroll.getViewTreeObserver().addOnGlobalFocusChangeListener((was,now)->{if(now==profileField||'
            'now==passField||now==confirmField)' + REVEAL + ';})')
    if c != want: fl.append('the focus listener is %s, want %s' % (c, want))
    if held < 0 or not held < at: fl.append('the focus listener is not added after gateScroll holds gateRoot')
n = act.count('gateKbReveal(gateScroll,gateRoot)')
if n != 2: fl.append('gateKbReveal(gateScroll, gateRoot) is called %d times, want 2 (the two listeners)' % n)
n = len(re.findall(r'(?<![\w.])gateKbReveal\s*\(', acode))
if n != 3: fl.append('gateKbReveal( appears %d times, want 3 (its declaration and the two listeners)' % n)
pin('L2 the reveal runs when focus lands on a form field, and from nowhere else', fl)

# R the mapping and the scroll
fl = []
b = method(acode, 'gateKbReveal')
if b is None: fl.append('gateKbReveal not found')
else:
    chain = ('Viewfocus=getCurrentFocus();Viewreveal;'
             'if(focus==profileField)reveal=gatePassRow;'
             'elseif(focus==passField)reveal=(createMode&&confirmField.getVisibility()==View.VISIBLE)'
             '?(View)confirmField.getParent():gatePassRow;'
             'elseif(focus==confirmField)reveal=(View)confirmField.getParent();'
             'elsereturn;'
             'if(reveal==null||reveal.getVisibility()!=View.VISIBLE)reveal=focus;')
    if chain not in b: fl.append('the focus-to-reveal mapping is not profile -> gatePassRow, passphrase -> the confirm '
                                 'wrapper while creating else gatePassRow, confirm -> its wrapper, else return, with '
                                 'the focused field as the fallback')
    for t in ('focus.getDrawingRect(f);((android.view.ViewGroup)root).offsetDescendantRectToMyCoords(focus,f);',
              'reveal.getDrawingRect(r);((android.view.ViewGroup)root).offsetDescendantRectToMyCoords(reveal,r);',
              'intto=GateKbReveal.scrollFor(sv.getScrollY(),sv.getHeight(),f.top,Math.max(f.bottom,r.bottom),dp(24));',
              'if(to!=sv.getScrollY())sv.smoothScrollTo(0,to);'):
        if b.count(t) != 1: fl.append('gateKbReveal does not hold %s once' % t)
    if b.count('smoothScrollTo(') != 1 or '.scrollTo(' in b or '.scrollBy(' in b or '.smoothScrollBy(' in b:
        fl.append('gateKbReveal scrolls more than once, or not through one smoothScrollTo')
pin('R the focused field reveals the right view, by GateKbReveal.scrollFor', fl)

# G Skip only under skipShown
fl = []
b = method(scr, 'intro')
if b is None: fl.append('GateHelpScreen.intro not found')
else:
    m = re.search(r'if\(GateHelpHome\.skipShown\(step\)\)\{', b)
    if not m: fl.append('intro has no if (GateHelpHome.skipShown(step)) {')
    else:
        o = m.end() - 1; e = match(b, o, '{', '}')
        inner = b[o:e + 1]; outer = b[:m.start()] + b[e + 1:]
        for t in ('TextViewskip=text(c,GateHelpHome.SKIP,', 'skip.setContentDescription(GateHelpHome.SKIP_DESCRIPTION);',
                  'skip.setOnClickListener(v->nav.show(home(c,p,nav)));', 'll.addView(skip,'):
            if inner.count(t) != 1: fl.append('the skipShown block does not hold %s once' % t)
        for t in ('GateHelpHome.SKIP', 'skip'):
            if re.search(r'(?<![\w.])' + re.escape(t) + r'(?![\w])', outer):
                fl.append('%s is used outside the skipShown block' % t)
    if b.count('GateHelpHome.skipShown(') != 1: fl.append('intro asks skipShown %d times, want 1' % b.count('GateHelpHome.skipShown('))
pin('G Skip is built and added only under GateHelpHome.skipShown(step)', fl)

bad = 0
for k in res:
    if res[k]:
        bad = 1
        print('--- FAIL: PIN %s: %s' % (k, '; '.join(res[k])))
    else: print('--- PASS: PIN %s' % k)
sys.exit(bad)
PYEOF

# suite <GateKbReveal.java> <GateHelpHome.java> <ChooserActivity.java> <GateHelpScreen.java> -> 0 pass, 1 a case or pin
# failed (only this may convict a mutant), 3 the cases did not compile or a check did not run. A failed case does not
# stop the pins.
suite() {
  local c p
  bash "$RUN" "$1" "$2" "$GPAGES" "$PAGES"; c=$?
  [ "$c" -le 1 ] || { echo "--- FAIL: COMPILE the cases did not compile (rc=$c)"; c=3; }
  python3 -I "$W/pins.py" "$3" "$4"; p=$?
  [ "$p" -le 1 ] || p=3
  if [ "$c" -eq 3 ] || [ "$p" -eq 3 ]; then return 3; fi
  [ "$c" -eq 0 ] && [ "$p" -eq 0 ] && return 0
  return 1
}

echo "== $KB + $HOME_SRC + pins in $ACT, $SCREEN"
out=$(suite "$KB" "$HOME_SRC" "$ACT" "$SCREEN" 2>&1); rc=$?
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then echo "FAILED (rc=$rc)"; exit 1; fi
[ "$MUTATE" = yes ] || { echo "PASS"; exit 0; }

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named check; one that does not apply or compile is a failure)"
# mut <label> <kb|home|act|screen> <convicting check, or - for the control that must survive> <perl-expr>
mut() {
  local label="$1" which="$2" want="$3" expr="$4" d orig m o rc k="$KB" h="$HOME_SRC" a="$ACT" s="$SCREEN"
  d=$(mktemp -d -p "$W") || return 1
  case "$which" in
    kb) orig="$KB"; m="$d/GateKbReveal.java"; k="$m" ;;
    home) orig="$HOME_SRC"; m="$d/GateHelpHome.java"; h="$m" ;;
    act) orig="$ACT"; m="$d/ChooserActivity.java"; a="$m" ;;
    screen) orig="$SCREEN"; m="$d/GateHelpScreen.java"; s="$m" ;;
    *) echo "  ERROR     $label -- unknown kind $which"; rm -rf "$d"; return 1 ;;
  esac
  if ! perl -0pe "$expr" "$orig" > "$m"; then echo "  ERROR     $label -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$m"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  o=$(suite "$k" "$h" "$a" "$s" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$want" = - ]; then
    [ "$rc" -eq 0 ] && { echo "  survived  $label (control)"; return 0; }
    echo "  FAILED    $label -- the control did not survive (rc=$rc):"; printf '%s\n' "$o" | grep -- '--- FAIL'; return 1
  fi
  case "$rc" in
    1) if [[ "$o" == *"--- FAIL: $want"* ]]; then echo "  convicted $label (by $want)"; return 0; fi
       echo "  BROKEN    $label -- failed, but not by $want:"; printf '%s\n' "$o" | grep -- '--- FAIL'; return 1 ;;
    0) echo "  SURVIVED  $label"; return 1 ;;
    *) echo "  BROKEN    $label -- the mutant did not compile or run (rc=$rc)"; return 1 ;;
  esac
}
fails=0
mut "G1 it scrolls back up" kb "K3" 's/return Math\.max\(curY, to\);/return to;/' || fails=$((fails+1))
mut "G2 no cap at the focused field's top" kb "K4" 's/int to = Math\.min\(want, cap\);/int to = want;/' || fails=$((fails+1))
mut "G3 the margin ignored" kb "K2" 's/int want = revealBottom \+ margin - viewport;/int want = revealBottom - viewport;/' \
  || fails=$((fails+1))
mut "G4 no viewport guard" kb "K5" 's/if \(viewport <= 0 \|\| revealBottom < focusTop\) return curY;/if (revealBottom < focusTop) return curY;/' \
  || fails=$((fails+1))
mut "G5 no guard for a reveal above the field" kb "K5" 's/if \(viewport <= 0 \|\| revealBottom < focusTop\) return curY;/if (viewport <= 0) return curY;/' \
  || fails=$((fails+1))
mut "G6 a zero-height reveal refused" kb "K5" 's/revealBottom < focusTop\) return curY;/revealBottom <= focusTop) return curY;/' \
  || fails=$((fails+1))
mut "G7 the cap is the reveal's bottom" kb "K4" 's/int cap = focusTop;/int cap = revealBottom;/' || fails=$((fails+1))
mut "S1 Skip on the last step" home "S1" 's/return i >= 0 && i < INTRO\.length - 1;/return i >= 0 \&\& i < INTRO.length;/' \
  || fails=$((fails+1))
mut "S2 Skip at step -1" home "S1" 's/return i >= 0 && i < INTRO\.length - 1;/return i < INTRO.length - 1;/' || fails=$((fails+1))
mut "S3 no Skip on the first step" home "S1" 's/return i >= 0 && i < INTRO\.length - 1;/return i > 0 \&\& i < INTRO.length - 1;/' \
  || fails=$((fails+1))
mut "A1 the reveal runs when the gate grows" act "PIN L1" 's/if \(lB - lT < oB - oT\)/if (lB - lT > oB - oT)/' || fails=$((fails+1))
mut "A2 the layout listener reveals nothing" act "PIN L1" \
  's/(if \(lB - lT < oB - oT\) )gateScroll\.post\(\(\) -> gateKbReveal\(gateScroll, gateRoot\)\);/${1}gateScroll.post(() -> {});/' \
  || fails=$((fails+1))
mut "A3 the focus listener skips the confirm field" act "PIN L2" 's/ \|\| now == confirmField\)/)/' || fails=$((fails+1))
mut "A4 no focus listener" act "PIN L2" \
  's/\n\s*gateScroll\.getViewTreeObserver\(\)\.addOnGlobalFocusChangeListener\(\(was, now\) -> \{\n.*?\n\s*\}\);//s' \
  || fails=$((fails+1))
mut "A5 the profile field reveals only itself" act "PIN R" 's/if \(focus == profileField\) reveal = gatePassRow;/if (focus == profileField) reveal = profileField;/' \
  || fails=$((fails+1))
mut "A6 the passphrase reveals the confirm field outside create mode" act "PIN R" \
  's/reveal = \(createMode && confirmField\.getVisibility\(\) == View\.VISIBLE\)/reveal = (confirmField.getVisibility() == View.VISIBLE)/' \
  || fails=$((fails+1))
mut "A7 the passphrase reveals its row while creating" act "PIN R" \
  's/\? \(View\) confirmField\.getParent\(\) : gatePassRow;/? gatePassRow : (View) confirmField.getParent();/' || fails=$((fails+1))
mut "A8 the confirm field reveals the passphrase row" act "PIN R" \
  's/else if \(focus == confirmField\) reveal = \(View\) confirmField\.getParent\(\);/else if (focus == confirmField) reveal = gatePassRow;/' \
  || fails=$((fails+1))
mut "A9 any other focus reveals itself" act "PIN R" 's/(else if \(focus == confirmField\) reveal = \(View\) confirmField\.getParent\(\);\n\s*)else return;/${1}else reveal = focus;/' \
  || fails=$((fails+1))
mut "A10 no margin" act "PIN R" 's/Math\.max\(f\.bottom, r\.bottom\), dp\(24\)\);/Math.max(f.bottom, r.bottom), 0);/' || fails=$((fails+1))
mut "A11 a third caller" act "PIN L2" 's/(\n(\s*)android\.widget\.FrameLayout gateFrame = new android\.widget\.FrameLayout\(this\);)/\n$2gateScroll.post(() -> gateKbReveal(gateScroll, gateRoot));$1/' \
  || fails=$((fails+1))
mut "A12 measured in the field's own coordinates" act "PIN R" \
  's/\(\(android\.view\.ViewGroup\) root\)\.offsetDescendantRectToMyCoords\(reveal, r\);//' || fails=$((fails+1))
mut "B1 Skip always on" screen "PIN G" 's/if \(GateHelpHome\.skipShown\(step\)\) \{/if (true) {/' || fails=$((fails+1))
mut "B2 Skip added outside the guard" screen "PIN G" \
  's/(\n(\s*)ll\.addView\(skip, slp\);\n(\s*)\})/\n$3}\n$3ll.addView(skip, slp);/' || fails=$((fails+1))
mut "B3 the guard asks about the next step" screen "PIN G" 's/GateHelpHome\.skipShown\(step\)/GateHelpHome.skipShown(step + 1)/' \
  || fails=$((fails+1))
mut "C1 a comment-only edit (control)" act - \
  's/(private void gateKbReveal\(android\.widget\.ScrollView sv, View root\) \{\n)/$1        \/\/ a comment: gateKbReveal(gateScroll, gateRoot); else return; "skip"\n/' \
  || fails=$((fails+1))
if [ "$fails" -ne 0 ]; then echo "FAILED: $fails mutant(s) not convicted"; exit 1; fi
echo "PASS: every mutant convicted, the control survived"
