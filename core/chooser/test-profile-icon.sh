#!/usr/bin/env bash
# test-profile-icon.sh [--mutate] [SUT root] -- Profile draws the Doorway everywhere; the gate keeps the spore
# (NWP-20261213-08).
#
# WHY THIS IS COMMITTED. The row "Profile is redesigned: four tabs and the Doorway icon (Session, Apps, Data,
# Settings), in the gate's look, dark and light", decided by docs/product-decisions.md 2026-11-20 (first bullet):
# Profile's launcher icon is P3, the Doorway -- on the dark canvas #0B0F14 an arch in ink #EAF1EE, stroke 5, round
# caps; a figure in the accent, head radius 7.5, shoulders an arc of stroke 6; Endospore's figure #9AA0A6; the themed
# icon uses the same shapes. The spore stays the gate's mark. Amended 2026-11-20 (Chester: "everywhere"): the Doorway
# is the <application> icon too, and the gate's activities pin the spore explicitly. The frame's coordinates ride ONE group scaled 2/3 about
# the centre, because a launcher shows only the adaptive canvas's inner circle. Checks (XML parsed, comments ignored):
#   I1 the ProfileActivity element carries android:icon and android:roundIcon = @mipmap/ic_profile, and it is still
#      the only element with category LAUNCHER;
#   I2 mipmap-anydpi-v26/ic_profile.xml: background @color/nowhere_icon_bg, foreground @drawable/ic_profile_fg,
#      monochrome @drawable/ic_profile_mono; nowhere_icon_bg is #0B0F14;
#   I3 core ic_profile_fg.xml: 108dp, viewport 108x108, one group (scale 2/3, pivot 54,54) holding exactly the three
#      paths and nothing outside it; each pathData (normalised) as decided; the arch and shoulders stroked (5, 6,
#      round caps, no fill), the head filled #4FD6AC with no stroke; the arch #EAF1EE, the shoulders #4FD6AC;
#   I4 Endospore ic_profile_fg.xml: the same group, paths, widths and caps; the arch #EAF1EE, the figure #9AA0A6;
#   I5 ic_profile_mono.xml: the same group, paths, widths and caps; every colour attribute holds one value, white;
#   I6 the spore kept: the gate's five activities (ChooserActivity, IncomingCallActivity, GateAlarmActivity, and the
#      user-0 role stubs ComposeSmsActivity and DialProxyActivity) each carry android:icon and android:roundIcon =
#      @mipmap/ic_nowhere; no other activity or alias but ProfileActivity sets either attribute (they inherit
#      Profile's); ic_nowhere.xml still names @drawable/ic_nowhere_fg;
#      ic_nowhere_fg.xml still holds six filled paths, no stroke;
#   I7 the package icon: <application> android:icon and android:roundIcon = @mipmap/ic_profile.
# Control: the count of files read (the manifest + seven resource files).
#
# ⚠ IT FAILS WHEN THERE IS NO PYTHON3. IT NEVER SKIPS.
#
#   bash test-profile-icon.sh                 # the checks against this checkout
#   bash test-profile-icon.sh --mutate        # ... plus broken copies that must each FAIL on their named check
#   bash test-profile-icon.sh /path/to/root   # the checks against another tree
set -uo pipefail

MUTATE=no
SUT=
for a in "$@"; do
  case "$a" in
    --mutate) MUTATE=yes ;;
    -*) echo "usage: $0 [--mutate] [SUT root]" >&2; exit 2 ;;
    *) SUT=$a ;;
  esac
done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=${SUT:-$(cd "$here/../.." && pwd)}
[ -d "$root" ] || { echo "FAIL: no SUT root $root" >&2; exit 2; }

command -v python3 >/dev/null 2>&1 || {
  echo "FAIL: no python3 -- this suite does not skip: install python3 or run it on the build VM." >&2; exit 2; }

# Every file the checks read, relative to the root.
FILES="core/chooser/AndroidManifest.xml
core/chooser/res/mipmap-anydpi-v26/ic_profile.xml
core/chooser/res/values/ic_launcher_bg.xml
core/chooser/res/drawable/ic_profile_fg.xml
editions/endospore/vendor/chooser/res/drawable/ic_profile_fg.xml
core/chooser/res/drawable/ic_profile_mono.xml
core/chooser/res/mipmap-anydpi-v26/ic_nowhere.xml
core/chooser/res/drawable/ic_nowhere_fg.xml"

CHK=$(mktemp -p "$W" icon.XXXXXX.py) || exit 2
cat > "$CHK" <<'PY'
import os, re, sys
import xml.etree.ElementTree as ET

root = sys.argv[1]
A = '{http://schemas.android.com/apk/res/android}'
bad = []
read = []

def load(rel, cid):
    p = os.path.join(root, rel)
    try:
        t = ET.parse(p).getroot()          # the default parser drops comments
    except (OSError, ET.ParseError) as e:
        bad.append('%s cannot read %s (%s)' % (cid, rel, e.__class__.__name__))
        return None
    if rel not in read:
        read.append(rel)
    return t

def a(el, name):
    return el.get(A + name)

def norm(d):
    return re.sub(r'\s+', ' ', (d or '').replace(',', ' ')).strip()

ARCH = norm('M37,80 V50 a17,17 0 0,1 34,0 V80')
HEAD = norm('M54,52 m-7.5,0 a7.5,7.5 0 1,0 15,0 a7.5,7.5 0 1,0 -15,0 Z')
SHOULDERS = norm('M44,77 a10,9 0 0,1 20,0')

def transparent(c):
    if c is None:
        return True
    c = c.strip().lower()
    return c in ('@android:color/transparent', '#0000', '#00000000') or (len(c) == 9 and c.startswith('#00'))

def up(c):
    return (c or '').strip().upper()

def shapes(rel, cid):
    """The three paths of a Doorway layer, or None with the failures recorded under cid."""
    v = load(rel, cid)
    if v is None:
        return None
    ok = True
    def no(msg):
        bad.append('%s %s: %s' % (cid, rel, msg))
    if v.tag != 'vector':
        no('root is <%s>, not <vector>' % v.tag); return None
    for k, want in (('width', '108dp'), ('height', '108dp'), ('viewportWidth', '108'), ('viewportHeight', '108')):
        if a(v, k) != want:
            no('%s is %r, want %r' % (k, a(v, k), want)); ok = False
    kids = list(v)
    if len(kids) != 1 or kids[0].tag != 'group':
        no('want exactly one <group> under <vector> and nothing beside it, found %s' % [k.tag for k in kids])
        return None
    g = kids[0]
    for k in ('scaleX', 'scaleY'):
        try:
            s = float(a(g, k))
        except (TypeError, ValueError):
            s = None
        if s is None or abs(s - 2.0 / 3.0) > 0.001:
            no('group %s is %r, want 2/3 (the frame shows at the canvas inner 72)' % (k, a(g, k))); ok = False
    for k in ('pivotX', 'pivotY'):
        try:
            pv = float(a(g, k))
        except (TypeError, ValueError):
            pv = None
        if pv != 54.0:
            no('group %s is %r, want 54' % (k, a(g, k))); ok = False
    ps = list(g)
    if len(ps) != 3 or any(p.tag != 'path' for p in ps) or any(len(list(p)) for p in ps):
        no('the group must hold exactly three bare <path>s, found %s' % [p.tag for p in ps]); return None
    arch, head, sh = ps
    for p, want, what in ((arch, ARCH, 'arch'), (head, HEAD, 'head'), (sh, SHOULDERS, 'shoulders')):
        if norm(a(p, 'pathData')) != want:
            no('%s pathData %r, want %r' % (what, norm(a(p, 'pathData')), want)); ok = False
    for p, w, what in ((arch, '5', 'arch'), (sh, '6', 'shoulders')):
        if a(p, 'strokeWidth') != w:
            no('%s strokeWidth %r, want %s' % (what, a(p, 'strokeWidth'), w)); ok = False
        if a(p, 'strokeLineCap') != 'round':
            no('%s strokeLineCap %r, want round' % (what, a(p, 'strokeLineCap'))); ok = False
        if not transparent(a(p, 'fillColor')):
            no('%s has a fillColor %r; it is a stroke only' % (what, a(p, 'fillColor'))); ok = False
        if a(p, 'strokeColor') is None:
            no('%s has no strokeColor' % what); ok = False
    for k in ('strokeColor', 'strokeWidth', 'strokeLineCap'):
        if a(head, k) is not None:
            no('head carries %s=%r; it is a fill only' % (k, a(head, k))); ok = False
    if a(head, 'fillColor') is None:
        no('head has no fillColor'); ok = False
    return (arch, head, sh) if ok else None

def colours(t, cid, rel, arch_c, fig_c):
    arch, head, sh = t
    for what, got, want in (('arch strokeColor', a(arch, 'strokeColor'), arch_c),
                            ('head fillColor', a(head, 'fillColor'), fig_c),
                            ('shoulders strokeColor', a(sh, 'strokeColor'), fig_c)):
        if up(got) != want:
            bad.append('%s %s: %s %r, want %s' % (cid, rel, what, got, want))

# ---- I1 + I6: the manifest.
mf = load('core/chooser/AndroidManifest.xml', 'I1')
if mf is None:
    bad.append('I6 cannot read the manifest')
else:
    app = mf.find('application')
    acts = [] if app is None else [e for e in app if e.tag in ('activity', 'activity-alias')]
    byname = {a(e, 'name'): e for e in acts}
    pe = byname.get('.ProfileActivity')
    if pe is None:
        bad.append('I1 no ProfileActivity element in the manifest')
    else:
        for k in ('icon', 'roundIcon'):
            if a(pe, k) != '@mipmap/ic_profile':
                bad.append('I1 ProfileActivity android:%s is %r, want @mipmap/ic_profile' % (k, a(pe, k)))
    launchers = [a(e, 'name') for e in acts
                 if any(a(c, 'name') == 'android.intent.category.LAUNCHER'
                        for f in e.findall('intent-filter') for c in f.findall('category'))]
    if launchers != ['.ProfileActivity']:
        bad.append('I1 LAUNCHER elements are %s, want only .ProfileActivity' % launchers)
    if app is None:
        bad.append('I7 no <application> in the manifest')
    else:
        for k in ('icon', 'roundIcon'):
            if a(app, k) != '@mipmap/ic_profile':
                bad.append('I7 <application> android:%s is %r, want @mipmap/ic_profile (the Doorway)' % (k, a(app, k)))
    GATE = ('.ChooserActivity', '.IncomingCallActivity', '.GateAlarmActivity', '.ComposeSmsActivity',
            '.DialProxyActivity')
    for e in acts:
        if a(e, 'name') in GATE + ('.ProfileActivity',):
            continue
        for k in ('icon', 'roundIcon'):
            if a(e, k) is not None:
                bad.append('I6 %s sets android:%s=%r; only the gate and ProfileActivity set an icon'
                           % (a(e, 'name'), k, a(e, k)))
    for gate in GATE:
        ge = byname.get(gate)
        if ge is None:
            bad.append('I6 no %s element in the manifest' % gate)
            continue
        for k in ('icon', 'roundIcon'):
            if a(ge, k) != '@mipmap/ic_nowhere':
                bad.append('I6 %s android:%s is %r, want @mipmap/ic_nowhere (the gate pins the spore)'
                           % (gate, k, a(ge, k)))

# ---- I2: the adaptive icon.
ai = load('core/chooser/res/mipmap-anydpi-v26/ic_profile.xml', 'I2')
if ai is not None:
    if ai.tag != 'adaptive-icon':
        bad.append('I2 ic_profile.xml root is <%s>, want <adaptive-icon>' % ai.tag)
    for layer, want in (('background', '@color/nowhere_icon_bg'), ('foreground', '@drawable/ic_profile_fg'),
                        ('monochrome', '@drawable/ic_profile_mono')):
        got = [a(e, 'drawable') for e in ai.findall(layer)]
        if got != [want]:
            bad.append('I2 ic_profile.xml <%s> drawable %s, want [%r]' % (layer, got, want))
bg = load('core/chooser/res/values/ic_launcher_bg.xml', 'I2')
if bg is not None:
    c = [e.text for e in bg.findall('color') if e.get('name') == 'nowhere_icon_bg']
    if [up(x) for x in c] != ['#0B0F14']:
        bad.append('I2 nowhere_icon_bg is %s, want #0B0F14' % c)

# ---- I3, I4, I5: the three Doorway layers.
CORE = 'core/chooser/res/drawable/ic_profile_fg.xml'
ENDO = 'editions/endospore/vendor/chooser/res/drawable/ic_profile_fg.xml'
MONO = 'core/chooser/res/drawable/ic_profile_mono.xml'
t = shapes(CORE, 'I3')
if t:
    colours(t, 'I3', CORE, '#EAF1EE', '#4FD6AC')
t = shapes(ENDO, 'I4')
if t:
    colours(t, 'I4', ENDO, '#EAF1EE', '#9AA0A6')
t = shapes(MONO, 'I5')
if t:
    vals = set(up(p.get(A + k)) for p in t for k in ('fillColor', 'strokeColor') if p.get(A + k) is not None)
    if len(vals) != 1 or vals - {'#FFFFFFFF', '#FFFFFF'}:
        bad.append('I5 %s: colours %s, want one value, white (the launcher tints it)' % (MONO, sorted(vals)))

# ---- I6: the spore files.
sp = load('core/chooser/res/mipmap-anydpi-v26/ic_nowhere.xml', 'I6')
if sp is not None:
    got = [a(e, 'drawable') for e in sp.findall('foreground')]
    if got != ['@drawable/ic_nowhere_fg']:
        bad.append('I6 ic_nowhere.xml foreground %s, want [@drawable/ic_nowhere_fg]' % got)
sf = load('core/chooser/res/drawable/ic_nowhere_fg.xml', 'I6')
if sf is not None:
    ps = list(sf.iter('path'))
    if len(ps) != 6 or any(a(p, 'fillColor') is None or a(p, 'strokeColor') is not None
                           or a(p, 'strokeWidth') is not None for p in ps):
        bad.append('I6 ic_nowhere_fg.xml: want six filled paths and no stroke, found %d paths' % len(ps))

print('files read: %d' % len(read))
for b in bad:
    print('FAIL ' + b)
sys.exit(1 if bad else 0)
PY

# check <root> -> sets OUT and RC.
check() {
  OUT=$(python3 -I "$CHK" "$1" 2>&1)
  RC=$?
}

check "$root"
printf '%s\n' "$OUT"
if [ "$RC" -ne 0 ]; then
  echo "FAIL: test-profile-icon ($root)"
  exit 1
fi
n=$(printf '%s\n' "$OUT" | sed -n 's/^files read: //p')
if [ "${n:-0}" -lt 5 ]; then
  echo "FAIL: control: read ${n:-0} files, want the manifest + at least four icon files"
  exit 1
fi
echo "PASS: I1-I7 (Profile draws the Doorway everywhere; the gate keeps the spore)"

[ "$MUTATE" = yes ] || exit 0

# copy_tree <dest>: the files the checks read, nothing else.
copy_tree() {
  local dest=$1 f
  while IFS= read -r f; do
    mkdir -p "$dest/$(dirname "$f")" || return 1
    cp "$root/$f" "$dest/$f" || return 1
  done <<< "$FILES"
}

FAILS=0
# mutate <id> <check that must convict, or SURVIVE> <file> <sed script>
mutate() {
  local id=$1 want=$2 rel=$3 expr=$4 d
  d=$(mktemp -d -p "$W" mut.XXXXXX) || { echo "FAIL $id: no temp dir"; FAILS=$((FAILS + 1)); return; }
  if ! copy_tree "$d"; then echo "FAIL $id: cannot copy the tree"; FAILS=$((FAILS + 1)); return; fi
  cp "$d/$rel" "$d/orig" || { echo "FAIL $id: no $rel"; FAILS=$((FAILS + 1)); return; }
  sed -i -e "$expr" "$d/$rel"
  if cmp -s "$d/orig" "$d/$rel"; then
    echo "FAIL $id: the mutation changed nothing in $rel"; FAILS=$((FAILS + 1)); return
  fi
  check "$d"
  if [ "$want" = SURVIVE ]; then
    if [ "$RC" -eq 0 ]; then echo "ok   $id survives (control)"
    else echo "FAIL $id: the control mutant was convicted:"; printf '%s\n' "$OUT"; FAILS=$((FAILS + 1)); fi
    return
  fi
  case "$OUT" in
    *"FAIL $want "*) echo "ok   $id convicted by $want" ;;
    *) echo "FAIL $id: not convicted by $want (rc=$RC):"; printf '%s\n' "$OUT"; FAILS=$((FAILS + 1)) ;;
  esac
}

MF=core/chooser/AndroidManifest.xml
AI=core/chooser/res/mipmap-anydpi-v26/ic_profile.xml
CF=core/chooser/res/drawable/ic_profile_fg.xml
EF=editions/endospore/vendor/chooser/res/drawable/ic_profile_fg.xml
MO=core/chooser/res/drawable/ic_profile_mono.xml

mutate M1  I1 $MF '/name=".ProfileActivity"/,/>/{s|android:icon="@mipmap/ic_profile"|android:icon="@mipmap/ic_nowhere"|}'
mutate M2  I1 $MF '/name=".ProfileActivity"/,/>/{s| android:roundIcon="@mipmap/ic_profile"||}'
mutate M3  I2 $AI '/<monochrome /d'
mutate M4  I2 $AI 's|@drawable/ic_profile_fg|@drawable/ic_nowhere_fg|'
mutate M5  I3 $CF 's|strokeWidth="5"|strokeWidth="4"|'
mutate M6  I3 $CF 's|strokeWidth="6"|strokeWidth="5"|'
mutate M7  I3 $CF 's|m-7.5,0 a7.5,7.5 0 1,0 15,0 a7.5,7.5 0 1,0 -15,0|m-7,0 a7,7 0 1,0 14,0 a7,7 0 1,0 -14,0|'
mutate M8  I3 $CF '0,/android:strokeLineCap="round"/{/android:strokeLineCap="round"/d}'
mutate M9  I3 $CF 's|fillColor="#4FD6AC"|fillColor="#9AA0A6"|'
mutate M10 I4 $EF 's|strokeColor="#9AA0A6"|strokeColor="#4FD6AC"|'
mutate M11 I4 $EF 's|V50 a17|V48 a17|'
mutate M12 I5 $MO 's|M44,77 a10,9 0 0,1 20,0|M44,76 a10,9 0 0,1 20,0|'
mutate M13 I7 $MF 's|android:icon="@mipmap/ic_profile" android:roundIcon="@mipmap/ic_profile">|android:icon="@mipmap/ic_nowhere" android:roundIcon="@mipmap/ic_profile">|'
mutate M14 I6 $MF '/name=".ChooserActivity"/,/>/{/android:icon="@mipmap\/ic_nowhere"/d}'
mutate M15 I3 $CF 's|scaleX="0.6666667" android:scaleY="0.6666667"|scaleX="1" android:scaleY="1"|'
mutate M16 I4 $EF 's|pivotY="54"|pivotY="50"|'
mutate M17 I5 $MO '/<group /,/pivotY="54">/d; /<\/group>/d'
mutate M18 I7 $MF 's|android:roundIcon="@mipmap/ic_profile">|>|'
mutate M19 I6 $MF '/name=".IncomingCallActivity"/,/>/{/android:icon="@mipmap\/ic_nowhere"/d}'
mutate M20 I6 $MF '/name=".GateAlarmActivity"/,/>/{s|@mipmap/ic_nowhere|@mipmap/ic_profile|g}'
mutate M21 I6 $MF '/name=".ChooserActivity"/,/>/{s|android:icon="@mipmap/ic_nowhere"|android:icon="@mipmap/ic_profile"|}'
mutate M22 I6 $MF '/name=".ComposeSmsActivity"/,/>/{/android:icon="@mipmap\/ic_nowhere"/d}'
mutate M23 I6 $MF '/name=".DialProxyActivity"/,/>/{s| android:roundIcon="@mipmap/ic_nowhere"||}'
mutate M24 I6 $MF 's|<activity android:name=".ColdLockCoverActivity"|<activity android:name=".ColdLockCoverActivity" android:icon="@mipmap/ic_nowhere"|'
mutate C1  SURVIVE $CF 's|Why the group scales|Why the group is scaled|'

if [ "$FAILS" -ne 0 ]; then
  echo "FAIL: $FAILS mutant(s) not convicted as named"
  exit 1
fi
echo "PASS: 24 mutants convicted by their named checks; the comment-only control survives"
