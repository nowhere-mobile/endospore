#!/usr/bin/env bash
# test-profile-recents.sh [--mutate] -- Profile shows in Recents; its recovery-code screen is FLAG_SECURE (NWP-20261203-20).
#
# WHY THIS IS COMMITTED. The row "The Profile app closes on Back from any screen and never shows in recent apps",
# part (3), decided by docs/product-decisions.md 2026-11-05 h59 #6: the Profile app shows in Recents, and the screen
# that shows a recovery code keeps it out of the thumbnail (FLAG_SECURE). The manifest excluded ProfileActivity from
# Recents. Source checks (comments stripped) over ProfileActivity.java and the manifest:
#   R1 ProfileActivity's element has no excludeFromRecents; the gate's (ChooserActivity) still has it "true";
#   R2 showRecovery sets `pendingSecure = true;` before its setContentView(sc), and nothing else sets it true;
#   R3 the setContentView override reads pendingSecure, resets it to false, adds FLAG_SECURE when it was set and
#      clears FLAG_SECURE otherwise, all before super.setContentView(view);
#   R4 (keep) each sign-out block still drops its task from Recents at runtime after `loggingOff = true;`, and
#      onUserLeaveHint still re-fronts the screen while loggingOff.
# NWP-20261220-25, the row "The sign-out screens show the system gesture handle, inviting the swipe away that their
# own text warns against": every sign-out cover hides the navigation bar for its whole life and restores it when the
# cover gives way and this window shows the menu again. No Lock Task, no pinning.
#   R5 every `loggingOff = true;` is followed by hideNavForCover() before the next setContentView, thread start or
#      method end, and showEndingSession, doLogoffImpl, doColdLock and showDeleteConfirm each hold one;
#   R6 every `loggingOff = false;` (the field excluded) is next followed by restoreNavAfterCover(); that helper is
#      guarded to API 30, null-safe, shows navigationBars() with BEHAVIOR_DEFAULT and logs a fixed text only;
#   R7 hideNavForCover is guarded to API 30, null-safe, hides WindowInsets.Type.navigationBars() with
#      BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE (never BEHAVIOR_DEFAULT) and logs a fixed text only;
#   R8 onWindowFocusChanged calls super and hides again only when it has focus AND loggingOff;
#   R9 ProfileActivity calls neither startLockTask nor startSystemLockTaskMode (pins what stays absent).
# NWP-20270101-19, the same row's 2026-12-16 note (a swipe up during the cover showed the handle for about 2 s, the
# transient bars): the cover also disables Home and Recents through StatusBarManager, so SystemUI draws no handle.
#   R10 holdCoverBars calls coverBars.disable( with exactly DISABLE_HOME | DISABLE_RECENT (either order), never
#       DISABLE_EXPAND or DISABLE_BACK, inside its try, and logs one fixed text only;
#   R11 releaseCoverBars calls coverBars.disable(...DISABLE_NONE) under a null test of coverBars, and logs one fixed
#       text only;
#   R12 hideNavForCover calls holdCoverBars() and restoreNavAfterCover calls releaseCoverBars(), each before its
#       SDK_INT guard, and onDestroy calls releaseCoverBars();
#   R13 the "statusbar" service is fetched only inside holdCoverBars, into coverBars, and no other ProfileActivity
#       method calls .disable( (one token: the release uses the hold's own instance).
# Pins are per element and per method, never a manifest-wide count of excludeFromRecents.
#
# ⚠ IT FAILS WHEN THERE IS NO PYTHON3 (AND, FOR --mutate, NO PERL). IT NEVER SKIPS.
#
#   bash test-profile-recents.sh            # the source checks
#   bash test-profile-recents.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
PROFILE="${PROFILE_ACTIVITY_SRC:-$root/core/chooser/src/com/nowhere/chooser/ProfileActivity.java}"
MANIFEST="${CHOOSER_MANIFEST:-$root/core/chooser/AndroidManifest.xml}"

command -v python3 >/dev/null 2>&1 || {
  echo "FAIL: no python3 -- this suite does not skip: install python3 or run it on the build VM." >&2; exit 2; }

CHK=$(mktemp -p "$W" recents.XXXXXX.py) || exit 2
cat > "$CHK" <<'PY'
import re, sys

def strip(src):
    # Drop /* */ and // comments outside string and char literals; keep every newline so line order holds.
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c in '"\'':
            q = c; j = i + 1
            while j < n and src[j] != q:
                j += 2 if src[j] == '\\' else 1
            out.append(src[i:j + 1]); i = j + 1
        elif src.startswith('//', i):
            j = src.find('\n', i)
            i = n if j < 0 else j
        elif src.startswith('/*', i):
            j = src.find('*/', i + 2)
            j = n if j < 0 else j + 2
            out.append('\n' * src.count('\n', i, j)); i = j
        else:
            out.append(c); i += 1
    return ''.join(out)

def method(src, sig):
    # From the first line holding sig to the first following line that is exactly "    }"; "" when absent.
    lines = src.split('\n')
    for k, l in enumerate(lines):
        if sig in l:
            for e in range(k + 1, len(lines)):
                if lines[e] == '    }':
                    return '\n'.join(lines[k:e + 1])
            return ''
    return ''

def element(mf, name):
    m = re.search(r'<activity android:name="\.' + re.escape(name) + r'"[^>]*>', mf, re.S)
    return m.group(0) if m else ''

pa = strip(open(sys.argv[1], encoding='utf-8').read())
mf = re.sub(r'<!--.*?-->', '', open(sys.argv[2], encoding='utf-8').read(), flags=re.S)
bad = []

# R1 per element.
pe, ce = element(mf, 'ProfileActivity'), element(mf, 'ChooserActivity')
if not pe:
    bad.append('R1 no ProfileActivity element in the manifest')
elif 'excludeFromRecents' in pe:
    bad.append('R1 ProfileActivity still carries excludeFromRecents (h59 #6: it shows in Recents)')
if not ce:
    bad.append('R1 no ChooserActivity element in the manifest')
elif 'android:excludeFromRecents="true"' not in ce:
    bad.append('R1 ChooserActivity lost excludeFromRecents="true" (the gate stays out of Recents)')

# R2 showRecovery is the one setter.
sr = method(pa, 'private void showRecovery(String words)')
set_re = re.compile(r'pendingSecure\s*=\s*true\s*;')
if not sr:
    bad.append('R2 no showRecovery(String words) in ProfileActivity')
else:
    m = set_re.search(sr); s = sr.find('setContentView(sc);')
    if not m or s < 0 or m.start() > s:
        bad.append('R2 showRecovery does not set pendingSecure = true; before its setContentView(sc)')
n = len(set_re.findall(pa))
if n != 1:
    bad.append('R2 %d pendingSecure = true; in ProfileActivity, want 1 (showRecovery only)' % n)

# R3 the override consumes it.
scv = method(pa, 'public void setContentView(android.view.View view)')
if not scv:
    bad.append('R3 no setContentView(android.view.View) override in ProfileActivity')
else:
    sup = scv.find('super.setContentView(view);')
    def at(rx):
        m = re.search(rx, scv, re.M)
        return m.start() if m else -1
    rd = at(r'=\s*pendingSecure\s*;')
    rs = at(r'pendingSecure\s*=\s*false\s*;')
    ad = at(r'^[ \t]*if \(secure\)[^\n]*\.addFlags\((android\.view\.)?WindowManager\.LayoutParams\.FLAG_SECURE\)')
    cl = at(r'^[ \t]*else[^\n]*\.clearFlags\((android\.view\.)?WindowManager\.LayoutParams\.FLAG_SECURE\)')
    if sup < 0:
        bad.append('R3 the override does not call super.setContentView(view);')
    for what, o in (('read pendingSecure', rd), ('reset pendingSecure = false;', rs),
                    ('addFlags(FLAG_SECURE) under if (secure)', ad), ('clearFlags(FLAG_SECURE) under else', cl)):
        if o < 0 or (sup >= 0 and o > sup):
            bad.append('R3 the override does not %s before super.setContentView(view);' % what)
    if rd >= 0 and rs >= 0 and rs < rd:
        bad.append('R3 the override resets pendingSecure before it reads it')

# R4 keep: the sign-out's runtime Recents exclusion and the re-front.
for sig in ('private void doLogoffImpl(', 'private void doColdLock()'):
    b = method(pa, sig)
    lo = b.find('loggingOff = true;'); ex = b.find('setExcludeFromRecents(true)')
    if lo < 0 or ex < lo:
        bad.append('R4 %s no longer calls setExcludeFromRecents(true) after loggingOff = true;' % sig.split('(')[0])
ul = method(pa, 'protected void onUserLeaveHint()')
if not ('if (loggingOff)' in ul and 'startActivity(' in ul and 'FLAG_ACTIVITY_REORDER_TO_FRONT' in ul):
    bad.append('R4 onUserLeaveHint no longer re-fronts the screen while loggingOff')

# R5-R9 (NWP-20261220-25): the sign-out covers hide the navigation bar.
lines = pa.split('\n')
def method_end(pos):
    # Offset of the first line that is exactly "    }" after pos; len(pa) when none.
    k = pa.find('\n    }\n', pos)
    return len(pa) if k < 0 else k
on_re = re.compile(r'(?<![\w.])loggingOff\s*=\s*true\s*;')
ons = list(on_re.finditer(pa))
if len(ons) < 4:
    bad.append('R5 only %d loggingOff = true; statement(s), want 4 or more' % len(ons))
for m in ons:
    rest = pa[m.end():method_end(m.end())]
    stops = [x for x in (rest.find('setContentView('), rest.find('new Thread(')) if x >= 0]
    stop = min(stops) if stops else len(rest)
    h = rest.find('hideNavForCover();')
    if h < 0 or h > stop:
        ln = pa.count('\n', 0, m.start()) + 1
        bad.append('R5 loggingOff = true; at stripped line %d is not followed by hideNavForCover() before the '
                   'next setContentView, thread start or method end' % ln)
for sig in ('private void showEndingSession(', 'private void doLogoffImpl(', 'private void doColdLock()',
            'private void showDeleteConfirm('):
    b = method(pa, sig)
    if not b:
        bad.append('R5 no %s in ProfileActivity' % sig.split('(')[0])
    elif not on_re.search(b) or 'hideNavForCover();' not in b:
        bad.append('R5 %s does not hide the navigation bar after loggingOff = true;' % sig.split('(')[0])

off_re = re.compile(r'(?<![\w.])loggingOff\s*=\s*false\s*;')
offs = [m for m in off_re.finditer(pa) if not re.search(r'boolean\s+$', pa[max(0, m.start() - 20):m.start()])]
if len(offs) < 4:
    bad.append('R6 only %d loggingOff = false; statement(s), want 4 or more' % len(offs))
for m in offs:
    if not re.match(r'\s*restoreNavAfterCover\(\);', pa[m.end():]):
        ln = pa.count('\n', 0, m.start()) + 1
        bad.append('R6 loggingOff = false; at stripped line %d is not next followed by restoreNavAfterCover();' % ln)

GUARD = r'if \(android\.os\.Build\.VERSION\.SDK_INT < 30\) return;'
FIXED_LOG = r'catch \(Throwable t\) \{\s*android\.util\.Log\.w\("NowhereChooser", "[^"\\]*"\);\s*\}'
def nav_helper(tag, sig, verb, behaviour, other):
    b = method(pa, sig)
    if not b:
        bad.append('%s no %s in ProfileActivity' % (tag, sig)); return
    g = re.search(GUARD, b); ic = b.find('getInsetsController()')
    if not g or ic < 0 or g.start() > ic:
        bad.append('%s %s is not guarded by SDK_INT >= 30 before getInsetsController()' % (tag, sig))
    if not re.search(r'if \(c == null\) return;', b):
        bad.append('%s %s is not null-safe on the insets controller' % (tag, sig))
    if not re.search(r'c\.' + verb + r'\((android\.view\.)?WindowInsets\.Type\.navigationBars\(\)\);', b):
        bad.append('%s %s does not %s WindowInsets.Type.navigationBars()' % (tag, sig, verb))
    if not re.search(r'c\.setSystemBarsBehavior\((android\.view\.)?WindowInsetsController\.' + behaviour + r'\);', b) \
            or other in b:
        bad.append('%s %s does not set %s (and only it)' % (tag, sig, behaviour))
    if 'statusBars()' in b or 'systemBars()' in b:
        bad.append('%s %s touches more than the navigation bar' % (tag, sig))
    if not re.search(FIXED_LOG, b) or len(re.findall(r'Log\.', b)) != 1:
        bad.append('%s %s does not log one fixed text only in its catch' % (tag, sig))
nav_helper('R7', 'private void hideNavForCover()', 'hide', 'BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE', 'BEHAVIOR_DEFAULT')
nav_helper('R6', 'private void restoreNavAfterCover()', 'show', 'BEHAVIOR_DEFAULT', 'BEHAVIOR_SHOW_TRANSIENT')

wf = method(pa, 'public void onWindowFocusChanged(boolean hasFocus)')
if not wf:
    bad.append('R8 no onWindowFocusChanged(boolean hasFocus) override in ProfileActivity')
else:
    if 'super.onWindowFocusChanged(hasFocus);' not in wf:
        bad.append('R8 onWindowFocusChanged does not call super.onWindowFocusChanged(hasFocus);')
    if wf.count('hideNavForCover();') != 1 or \
            not re.search(r'if \((hasFocus && loggingOff|loggingOff && hasFocus)\) hideNavForCover\(\);', wf):
        bad.append('R8 onWindowFocusChanged does not hide again only while hasFocus && loggingOff')

for call in ('startLockTask(', 'startSystemLockTaskMode('):
    if call in pa:
        bad.append('R9 ProfileActivity calls %s (no Lock Task and no pinning on the sign-out covers)' % call[:-1])

# R10-R13 (NWP-20270101-19): the cover's Home and Recents disable, one StatusBarManager, one token.
SBM = 'android.app.StatusBarManager.'
def one_fixed_log(tag, sig, b):
    if not re.search(FIXED_LOG, b) or len(re.findall(r'Log\.', b)) != 1:
        bad.append('%s %s does not log one fixed text only in its catch' % (tag, sig))
def disable_args(b):
    # The argument text of each coverBars.disable( call in b, up to its matching parenthesis.
    out = []
    for m in re.finditer(r'coverBars\.disable\(', b):
        i, depth = m.end(), 1
        while i < len(b) and depth:
            depth += {'(': 1, ')': -1}.get(b[i], 0); i += 1
        out.append((m.start(), b[m.end():i - 1]))
    return out
hold = method(pa, 'private void holdCoverBars()')
if not hold:
    bad.append('R10 no holdCoverBars() in ProfileActivity')
else:
    calls = disable_args(hold)
    tr = hold.find('try {'); ca = hold.find('catch (')
    if len(calls) != 1:
        bad.append('R10 holdCoverBars has %d coverBars.disable( call(s), want 1' % len(calls))
    else:
        at, arg = calls[0]
        flags = sorted(x.strip().replace(SBM, '') for x in arg.split('|'))
        if flags != ['DISABLE_HOME', 'DISABLE_RECENT']:
            bad.append('R10 holdCoverBars disables %s, want exactly DISABLE_HOME | DISABLE_RECENT' % '|'.join(flags))
        if tr < 0 or ca < 0 or not (tr < at < ca):
            bad.append('R10 holdCoverBars does not call coverBars.disable( inside its try')
    for f in ('DISABLE_EXPAND', 'DISABLE_BACK'):
        if f in hold:
            bad.append('R10 holdCoverBars names %s (Home and Recents only)' % f)
    one_fixed_log('R10', 'holdCoverBars', hold)
rel = method(pa, 'private void releaseCoverBars()')
if not rel:
    bad.append('R11 no releaseCoverBars() in ProfileActivity')
else:
    if not re.search(r'if \(coverBars != null\)\s*\{?\s*coverBars\.disable\(' + re.escape(SBM) + r'DISABLE_NONE\);', rel) \
            or len(disable_args(rel)) != 1:
        bad.append('R11 releaseCoverBars does not call coverBars.disable(DISABLE_NONE) once under if (coverBars != null)')
    one_fixed_log('R11', 'releaseCoverBars', rel)
for sig, call in (('private void hideNavForCover()', 'holdCoverBars();'),
                  ('private void restoreNavAfterCover()', 'releaseCoverBars();')):
    b = method(pa, sig); c = b.find(call); g = re.search(GUARD, b)
    if c < 0 or (g and g.start() < c):
        bad.append('R12 %s does not call %s before its SDK_INT guard' % (sig.split('(')[0].split()[-1], call))
od = method(pa, 'protected void onDestroy()')
if 'releaseCoverBars();' not in od:
    bad.append('R12 onDestroy does not call releaseCoverBars();')
fetch_re = re.compile(r'"statusbar"|STATUS_BAR_SERVICE|StatusBarManager\.class')
if len(fetch_re.findall(pa)) != len(fetch_re.findall(hold)) or \
        not re.search(r'coverBars\s*=\s*\(android\.app\.StatusBarManager\)\s*getSystemService\("statusbar"\);', hold):
    bad.append('R13 the "statusbar" service is not fetched only inside holdCoverBars, into coverBars')
nd = len(re.findall(r'\.disable\(', pa))
if nd != len(re.findall(r'\.disable\(', hold)) + len(re.findall(r'\.disable\(', rel)):
    bad.append('R13 a ProfileActivity method other than holdCoverBars and releaseCoverBars calls .disable(')

for b in bad:
    print('  PIN   ' + b)
print('ok' if not bad else 'FAILED (%d)' % len(bad))
sys.exit(1 if bad else 0)
PY

# check <ProfileActivity.java> <AndroidManifest.xml> -> 0 when every pin holds, 1 when one fails, 2 the checker broke.
check() { python3 -I "$CHK" "$1" "$2"; }

echo "== $PROFILE"
echo "== $MANIFEST"
out=$(check "$PROFILE" "$MANIFEST" 2>&1); rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || { echo "FAILED (rc=$rc)"; exit 1; }
echo "PASS"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by the check it names -- a mutant that does not apply proves nothing)"

# mut <label> <profile|manifest> <perl-expr> <check id> -> 0 when the named check convicts the mutant.
mut() {
  local label="$1" which="$2" expr="$3" want="$4" d orig c rc out pr="$PROFILE" mf="$MANIFEST"
  case "$which" in profile) orig="$PROFILE" ;; manifest) orig="$MANIFEST" ;; esac
  d=$(mktemp -d -p "$W") || return 1
  c="$d/$(basename "$orig")"
  cp "$orig" "$c"
  if ! perl -0pi -e "$expr" "$c"; then
    echo "  ERROR     $label -- perl failed on the mutation"; rm -rf "$d"; return 1
  fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  case "$which" in profile) pr="$c" ;; manifest) mf="$c" ;; esac
  out=$(check "$pr" "$mf" 2>&1); rc=$?
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $label"; return 1 ;;
    1) case "$out" in
         *"PIN   $want "*) echo "  CONVICTED $label"; return 0 ;;
         *) echo "  WRONG CHECK $label -- not convicted by $want:"; printf '%s\n' "$out"; return 1 ;;
       esac ;;
    *) echo "  BROKEN    $label -- the checker failed (rc=$rc):"; printf '%s\n' "$out"; return 1 ;;
  esac
}
fails=0
mut "M1 excludeFromRecents left on ProfileActivity (R1)" manifest \
  's/(<activity android:name="\.ProfileActivity"[^>]*?android:theme="\@style\/Theme\.Nowhere")/$1\n              android:excludeFromRecents="true"/s' \
  R1 || fails=$((fails+1))
mut "M2 excludeFromRecents removed from ChooserActivity too (R1)" manifest \
  's/(<activity android:name="\.ChooserActivity"[^>]*?)\n[ \t]*android:excludeFromRecents="true"/$1/s' R1 || fails=$((fails+1))
mut "M3 showRecovery does not set pendingSecure (R2)" profile 's/^[ \t]*pendingSecure = true;[^\n]*\n//m' R2 \
  || fails=$((fails+1))
mut "M4 the clearFlags arm removed, FLAG_SECURE stays set after the screen (R3)" profile \
  's/^[ \t]*else getWindow\(\)\.clearFlags\([^\n]*FLAG_SECURE\);\n//m' R3 || fails=$((fails+1))
mut "M5 pendingSecure never reset (R3)" profile 's/^[ \t]*pendingSecure = false;\n//m' R3 || fails=$((fails+1))
mut "M6 the addFlags arm removed (R3)" profile \
  's/if \(secure\) getWindow\(\)\.addFlags\([^;]*FLAG_SECURE\);/if (secure) { }/' R3 || fails=$((fails+1))
mut "M7 sign-out's setExcludeFromRecents(true) removed (R4)" profile \
  's/^[ \t]*for \(android\.app\.ActivityManager\.AppTask t : am\.getAppTasks\(\)\) t\.setExcludeFromRecents\(true\);\n//m' \
  R4 || fails=$((fails+1))
mut "M8 showRecovery sets pendingSecure after its setContentView(sc) (R2)" profile \
  's/^([ \t]*pendingSecure = true;[^\n]*\n)([ \t]*setContentView\(sc\);\n)/$2$1/m' R2 || fails=$((fails+1))
# NWP-20261220-25: C1-C6 are the task's M1-M6 (a distinct prefix, so the labels above keep their meaning).
mut "C1 (task M1) the hide dropped from doLogoffImpl (R5)" profile \
  's/(loggingOff = true; \/\/ from here on, block Back[^\n]*\n[^\n]*\n)[ \t]*hideNavForCover\(\);\n/$1/' R5 || fails=$((fails+1))
mut "C2 (task M2) the hide dropped from showEndingSession (R5)" profile \
  's/(private void showEndingSession\(boolean restart, String warning\) \{\n[^\n]*\n[^\n]*\n)[ \t]*hideNavForCover\(\);\n/$1/' \
  R5 || fails=$((fails+1))
mut "C3 (task M3) the restore dropped from the failed sign-out branch (R6)" profile \
  's/(sealBlindPkgs\(\) : new String\[0\];\n(?:[^\n]*\n)?[ \t]*runOnUiThread\(\(\) -> \{\n[ \t]*loggingOff = false;\n)[ \t]*restoreNavAfterCover\(\);\n/$1/' \
  R6 || fails=$((fails+1))
mut "C4 (task M4) BEHAVIOR_DEFAULT instead of the transient behaviour in the hide (R7)" profile \
  's/WindowInsetsController\.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE\)/WindowInsetsController.BEHAVIOR_DEFAULT)/' R7 \
  || fails=$((fails+1))
mut "C5 (task M5) the focus re-hide without the loggingOff test (R8)" profile \
  's/if \(hasFocus && loggingOff\) hideNavForCover\(\);/if (hasFocus) hideNavForCover();/' R8 || fails=$((fails+1))
mut "C6 (task M6) the SDK_INT guard dropped from the hide (R7)" profile \
  's/(private void hideNavForCover\(\) \{\n(?:[ \t]*holdCoverBars\(\);\n)?)[ \t]*if \(android\.os\.Build\.VERSION\.SDK_INT < 30\) return;\n/$1/' R7 \
  || fails=$((fails+1))
# NWP-20270101-19: C7-C12, the cover's Home and Recents disable.
mut "C7 the hold dropped from hideNavForCover (R12)" profile \
  's/(private void hideNavForCover\(\) \{\n)[ \t]*holdCoverBars\(\);\n/$1/' R12 || fails=$((fails+1))
mut "C8 the release dropped from restoreNavAfterCover (R12)" profile \
  's/(private void restoreNavAfterCover\(\) \{\n)[ \t]*releaseCoverBars\(\);\n/$1/' R12 || fails=$((fails+1))
mut "C9 the release dropped from onDestroy (R12)" profile \
  's/(LIVE\.remove\(this\);\n[^\n]*\n)[ \t]*releaseCoverBars\(\);\n/$1/' R12 || fails=$((fails+1))
mut "C10 DISABLE_RECENT dropped from the mask, the handle stays drawn (R10)" profile \
  's/(coverBars\.disable\(android\.app\.StatusBarManager\.DISABLE_HOME)\s*\|\s*android\.app\.StatusBarManager\.DISABLE_RECENT\)/$1)/' \
  R10 || fails=$((fails+1))
mut "C11 the release on a fresh StatusBarManager instead of coverBars (R13)" profile \
  's/coverBars\.disable\((android\.app\.StatusBarManager\.DISABLE_NONE\))/((android.app.StatusBarManager) getSystemService("statusbar")).disable($1/' \
  R13 || fails=$((fails+1))
mut "C12 DISABLE_EXPAND added to the mask (R10)" profile \
  's/(\|\s*android\.app\.StatusBarManager\.DISABLE_RECENT)\);/$1 | android.app.StatusBarManager.DISABLE_EXPAND);/' \
  R10 || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
