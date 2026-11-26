#!/usr/bin/env bash
# test-session-tab-java.sh [--mutate] -- the Profile app's Session tab (frames B-Home, B-Home-light, B-Throwaway), run
# under javac (NWP-20261213-02; docs/product-decisions.md 2026-11-20, "the Profile app is redesigned with four tabs").
#
# WHY THIS IS COMMITTED. ProfileActivity.showConfirm draws the Session tab from SessionTab.parts: the session card
# (initial, name, save status, Back up, Lock and Log off side by side), then the Update card, then Privacy level. The
# chooser compiles only on the build host, so this suite compiles SessionTab.java with the classes it calls and
# GatePalette.java, runs core/chooser/tests/session-tab/SessionTabCases.java, and pins the drawing code by source.
#
#   cases (SessionTabCases): I1 initial  G1 glyph  T1 saveText  P1-P6 the parts per session  P7 PRIVACY = cardShown
#                            R1 the 13 B3 roles in both looks
#   pins (showConfirm, addUpdateCard, addPrivacyLevelCard and every session* helper, comments stripped):
#     N1 SessionTab.parts drives the card            N2 Lock and Log off share one horizontal row, weight 1 each
#     N3 Back up runs showYourData() before doBackup() N4 no "Done"
#     N5 no 0xFF literal and no Color.parseColor      N6 "Sign out & install" still calls confirmSignOutAndInstall(local)
#     N7 a throwaway: Save to your store < its note < "Log off…"
#     N8 the labels: Lock, Log off, Log off…, Save to your store, Back up, and their actions
#     N9 what stays: the two card calls, confirmView, the busy line, the Your data tap, the failed read's error line
#     N10 the save text wraps: its own height (WRAP), at least 48dp, never Back up's height (MATCH)
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK.
#
#   bash test-session-tab-java.sh            # the cases and the pins
#   bash test-session-tab-java.sh --mutate   # ... plus broken copies that must each FAIL through the named check
# SESSION_TAB=<file> / GATE_PALETTE=<file> / PROFILE_ACTIVITY=<file> point the suite at other copies.
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
SRC="$here/src/com/nowhere/chooser"
ST="${SESSION_TAB:-$SRC/SessionTab.java}"
GP="${GATE_PALETTE:-$SRC/GatePalette.java}"
PA="${PROFILE_ACTIVITY:-$SRC/ProfileActivity.java}"
CASES="$here/tests/session-tab/SessionTabCases.java"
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
[ -f "$CASES" ] || { echo "FAIL: missing $CASES" >&2; exit 2; }
[ -f "$GP" ] || { echo "FAIL: missing $GP" >&2; exit 2; }
[ -f "$PA" ] || { echo "FAIL: missing $PA" >&2; exit 2; }

PINS="$W/pins.py"
cat > "$PINS" <<'PY'
import re, sys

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

def body_at(s, i):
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

def body(s, sig):
    i = s.find(sig)
    return body_at(s, i) if i >= 0 else ''

s = strip_comments(open(sys.argv[1], encoding='utf-8').read())
home = body(s, 'private void showConfirm()')
upd = body(s, 'private void addUpdateCard(')
priv = body(s, 'private void addPrivacyLevelCard(')
helpers = {}
for m in re.finditer(r'\n    private [\w.<>\[\]]+ (session[A-Z]\w*)\(', s):
    helpers[m.group(1)] = body_at(s, m.start())
allsess = home + upd + priv + ''.join(helpers.values())
fails = 0

def ok(tag, cond, what):
    global fails
    print(('  ok    ' if cond else '  FAIL  ') + tag + ' ' + what)
    if not cond: fails += 1

def count(tag, text, want, n=1):
    ok(tag, text.count(want) == n, want + ' (%d, want %d)' % (text.count(want), n))

ok('N1', home != '', 'control: showConfirm is found')
count('N1', home, 'final SessionTab.Part[] parts = SessionTab.parts(sessionType, offline, us.avail);')
count('N1', home, 'for (SessionTab.Part part : parts) {')
count('N1', home, 'switch (part) {')
for c in ('OFFLINE_NOTE', 'SAVE_ROW', 'SAVE_TO_STORE', 'SAVE_NOTE', 'LOG_OFF_MORE', 'LOCK', 'LOG_OFF', 'LOG_OFF_ALONE'):
    count('N1', home, 'case %s:' % c)

count('N2', home, 'actions.setOrientation(LinearLayout.HORIZONTAL);')
count('N2', home, 'actions.addView(sessionButton("Lock", true, () -> doColdLock()),')
count('N2', home, 'actions.addView(sessionButton("Log off", false, () -> doLogoff()), olp);')
count('N2', home, 'new LinearLayout.LayoutParams(0, dp(ProfileHomeFit.BUTTON), 1f)', 2)
count('N2', home, 'olp.leftMargin = dp(10);')
ok('N2', 0 <= home.find('case LOCK:') < home.find('case LOG_OFF: {')
   and 'VERTICAL' not in home[home.find('case LOCK:'):home.find('default: // UPDATE')],
   'no vertical layout between case LOCK and the switch default')

count('N3', home, 'sessionSaveRow(card, () -> { showYourData(); doBackup(); });')
count('N3', allsess, 'doBackup()')

ok('N4', '"Done"' not in home, 'no "Done" in showConfirm')
ok('N4', 'finish()' not in home, 'no finish() in showConfirm')

ok('N5', 'session' in ' '.join(helpers) and len(helpers) >= 8, 'control: %d session* helpers found' % len(helpers))
for name, text in [('showConfirm', home), ('addUpdateCard', upd), ('addPrivacyLevelCard', priv)] + sorted(helpers.items()):
    ok('N5', re.search(r'0x[fF]{2}[0-9a-fA-F]{6}', text) is None, name + ' holds no 0xFF colour literal')
    ok('N5', 'Color.parseColor' not in text and 'Color.rgb' not in text and 'Color.argb' not in text,
       name + ' holds no Color.parseColor/rgb/argb')

ok('N6', upd != '', 'control: addUpdateCard is found')
count('N6', upd, 'install.setText("Sign out & install");')
count('N6', upd, 'install.setOnClickListener(v -> confirmSignOutAndInstall(local));')
count('N6', upd, 'new LinearLayout.LayoutParams(WRAP, WRAP);')

a = home.find('sessionButton("Save to your store"')
b = home.find('"Saving keeps this profile')
c = home.find('"Log off…" : "Log off"')
ok('N7', 0 <= a < b < c, 'Save to your store (%d) < the note (%d) < "Log off…" (%d)' % (a, b, c))

count('N8', home, 'sessionButton("Save to your store", true, () -> doPromote())')
count('N8', home, 'sessionButton(part == SessionTab.Part.LOG_OFF_MORE ? "Log off…" : "Log off", false,')
count('N8', home, 'sessionButton("Log off", false, () -> doLogoff())')
count('N8', home, '() -> doLogoff()', 2)
ok('N8', home.find('case LOG_OFF_MORE:') < home.find('case LOG_OFF_ALONE:') < home.find('"Log off…" : "Log off"'),
   'case LOG_OFF_MORE and case LOG_OFF_ALONE share the full-width button')
count('N8', helpers.get('sessionSaveRow', ''), 'backUpLink.setText("Back up");')
ok('N8', 'Lock — keep' not in s and '"Log off " + name' not in s, 'no old label: "Lock — keep…" or "Log off " + name')

count('N9', home, 'if (us.avail) addUpdateCard(ll, us, local);')
count('N9', home, 'if (PresetPicker.cardShown(local, offline)) addPrivacyLevelCard(ll);')
count('N9', home, 'confirmView = sc;')
count('N9', home, 'StatusLine.busy(stv, "Checking what\'s saved…");')
count('N9', home, 'stv.setOnClickListener(v -> showYourData());')
count('N9', home, 'final String saved = SessionTab.saveText(line);')
count('N9', home, 'if (err) StatusLine.error(stv, saved); else stv.setText(saved);')
count('N9', home, 'sessionSaveUnknown(dot, stv);', 3)
count('N9', helpers.get('sessionSaveUnknown', ''), 'StatusLine.error(stv, "Can\'t check what\'s saved right now.");')
count('N9', priv, 'card.setOnClickListener(v -> showPresetPicker());')
srow = helpers.get('sessionSaveRow', '')
ok('N10', srow != '', 'control: sessionSaveRow is found')
count('N10', srow, 'LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(0, WRAP, 1f);')
count('N10', srow, 'stv.setMinHeight(dp(ProfileHomeFit.MIN_TOUCH));')
count('N10', srow, 'new LinearLayout.LayoutParams(0, MATCH, 1f)', 0)
count('N11', helpers.get('sessionHeading', ''), 'return GateFonts.heading(this, w);')
count('N11', helpers.get('sessionBody', ''), 'return GateFonts.body(this, w);')
for name, text in [('showConfirm', home), ('addUpdateCard', upd), ('addPrivacyLevelCard', priv)] + sorted(helpers.items()):
    ok('N11', 'Typeface.SANS_SERIF' not in text and 'Typeface.create(' not in text,
       name + ' uses no system face (the faces come from GateFonts)')
sys.exit(1 if fails else 0)
PY

# cases <SessionTab.java> <GatePalette.java> -> 0 pass, 1 a case failed or SessionTab is missing, 3 no compile.
cases() {
  local st="$1" gp="$2" d f rc
  if [ ! -f "$st" ]; then
    echo "  FAIL  I1 G1 T1 P1 P2 P3 P4 P5 P6 P7 SessionTab.java does not exist: $st"
    return 1
  fi
  d=$(mktemp -d -p "$W") || return 3
  for f in PresetPicker ProfilePresets WipeChoice WipeOnSave SettingsText SaveStatusLine; do cp "$SRC/$f.java" "$d/"; done
  cp "$st" "$d/SessionTab.java"; cp "$gp" "$d/GatePalette.java"; cp "$CASES" "$d/"
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d"/*.java; then rm -rf "$d"; return 3; fi
  "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.SessionTabCases; rc=$?
  rm -rf "$d"
  return "$rc"
}

# suite <SessionTab.java> <GatePalette.java> <ProfileActivity.java> -> 0 pass, 1 a check failed, 3 no compile.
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

suite "$ST" "$GP" "$PA"; rc=$?
if [ "$rc" -ne 0 ]; then echo "FAIL: the Session tab (rc $rc)" >&2; exit 1; fi
[ "$MUTATE" = yes ] || { echo "PASS"; exit 0; }

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }

# mutant <name> <the checks that must convict it, space-separated> <st|gp|pa> <perl substitution>
mutfails=0
mutant() {
  local name="$1" tags="$2" which="$3" expr="$4" d f t out rc miss=""
  local mst="$ST" mgp="$GP" mpa="$PA"
  d=$(mktemp -d -p "$W") || { mutfails=$((mutfails+1)); return; }
  f="$d/m.java"
  case "$which" in
    st) cp "$ST" "$f"; mst="$f"; t="$ST" ;;
    gp) cp "$GP" "$f"; mgp="$f"; t="$GP" ;;
    pa) cp "$PA" "$f"; mpa="$f"; t="$PA" ;;
  esac
  perl -0pi -e "$expr" "$f"
  if cmp -s "$f" "$t"; then
    echo "  MUTANT $name: DID NOT APPLY"; mutfails=$((mutfails+1)); rm -rf "$d"; return
  fi
  out=$(suite "$mst" "$mgp" "$mpa" 2>&1); rc=$?
  rm -rf "$d"
  if [ -z "$tags" ]; then # the control: it must pass
    if [ "$rc" -eq 0 ]; then echo "  survived (control, as it must): $name"; else
      echo "  CONTROL $name: FAILED (rc $rc)"; mutfails=$((mutfails+1)); fi
    return
  fi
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
mutant "Z1 initial upper-cases"            I1 st 's/return t\.substring\(0, t\.offsetByCodePoints\(0, 1\)\);/return t.substring(0, t.offsetByCodePoints(0, 1)).toUpperCase();/'
mutant "Z2 saveText keeps the prefix"      T1 st 's/String t = line\.substring\(SIGNED_IN_PREFIX\.length\(\)\);/String t = line;/'
mutant "Z3 SAVE_ROW for UNKNOWN"           P5 st 's/final boolean unknown = "CHECKING"\.equals\(sessionType\) \|\| "UNKNOWN"\.equals\(sessionType\);/final boolean unknown = "CHECKING".equals(sessionType);/'
mutant "Z4 LOCK for LOCAL"                 P2 st 's/if \(!local\) \{\n(\s*)out\[n\+\+\] = Part\.LOCK;/if (true) {\n$1out[n++] = Part.LOCK;/'
mutant "Z5 PRIVACY ignores cardShown"      P7 st 's/if \(PresetPicker\.cardShown\(local, offline\)\) out\[n\+\+\] = Part\.PRIVACY;/out[n++] = Part.PRIVACY;/'
mutant "Z6 Back up calls doBackup() alone" N3 pa 's/sessionSaveRow\(card, \(\) -> \{ showYourData\(\); doBackup\(\); \}\);/sessionSaveRow(card, () -> doBackup());/'
mutant "Z7 Done back"                      N4 pa 's/(\n        android\.widget\.ScrollView sc = new android\.widget\.ScrollView\(this\);)/\n        TextView done = new TextView(this);\n        done.setText("Done");\n        done.setOnClickListener(v -> finish());\n        ll.addView(done, new LinearLayout.LayoutParams(MATCH, WRAP));$1/'
mutant "Z8 a colour literal in sessionSaveRow" N5 pa 's/rbg\.setColor\(p\.bg\);/rbg.setColor(0xFF0B0F14);/'
mutant "Z9 Lock and Log off stacked"       N2 pa 's/actions\.setOrientation\(LinearLayout\.HORIZONTAL\);/actions.setOrientation(LinearLayout.VERTICAL);/'
mutant "Z10 LIGHT cardLn 0xFF1E2731"       R1 gp 's/cardLn     = light \? 0xFFD0D7DE :/cardLn     = light ? 0xFF1E2731 :/'
mutant "Z11 save text clipped to Back up"   N10 pa 's/LinearLayout\.LayoutParams slp = new LinearLayout\.LayoutParams\(0, WRAP, 1f\);/LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(0, MATCH, 1f);/'
mutant "Z12 Session headings in the system face" N11 pa 's/return GateFonts\.heading\(this, w\);/return android.graphics.Typeface.create(android.graphics.Typeface.SANS_SERIF, w, false);/'
mutant "Z13 Session body in the system face"  N11 pa 's/return GateFonts\.body\(this, w\);/return android.graphics.Typeface.create(android.graphics.Typeface.SANS_SERIF, w, false);/'
mutant "control: a comment edit"           "" st 's/One element of the Session tab, in screen order\./One part of the Session tab, in screen order./'

if [ "$mutfails" -ne 0 ]; then echo "FAIL: $mutfails mutant(s) not convicted" >&2; exit 1; fi
echo "PASS (with --mutate)"
