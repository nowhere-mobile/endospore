#!/usr/bin/env bash
# test-settings-tab-java.sh [--mutate] -- the Profile app's Settings tab content, run under javac (NWP-20261213-06).
#
# WHY THIS IS COMMITTED. docs/product-decisions.md 2026-11-20, "the Profile app is redesigned with four tabs (Session,
# Apps, Data, Settings) and its launcher icon becomes P3, the Doorway", gives Settings two groups, Security (Passphrase,
# key and PIN; Standby and auto-wipe; Tie to this phone; Always-on VPN) and Preferences (Configuration; Time zone;
# Mobile data, hotspot, location), a "?" button for Help and Report an issue, and "Delete this profile" at the foot.
# "Nothing behaves differently except where named": every rule that decides a row is the one showSecurity,
# showPreferences and showConfirm used before this slice, moved into SettingsRows (pure java.lang).
#
# The CASES compile SettingsRows.java unchanged with core/chooser/tests/settings-tab/SettingsTabCases.java: every rule
# over stored, offline (LOCAL + offline), throwaway (LOCAL), unknown, checking and the input pairs the probe does not
# send, each with and without a name, against a table written out by hand; and net with each offered flag alone, all
# and none. The PINS (comments stripped, string literals kept) hold the wiring in ProfileActivity:
#   PIN security-delegate / preferences-delegate  showSecurity and showPreferences are exactly `showSettings();`
#   PIN settings-rules     showSettings consults every row rule, showPassKeyPin its three; "Calls" (NWP-20261217-11)
#                          is added only inside if (SettingsRows.calls(...))
#   PIN settings-order     showSettings sweeps first (after its tabRoot, the Settings tab's root since the merge with
#                          NWP-20261213-01's tab bar), adds the "Security" card before the "Preferences" card, the
#                          headless card after both, then addGoogleSignOutCard (Superseded by NWP-20261122-22: "the
#                          headless card after both, then addGoogleSignOutCard" -- showSettings draws exactly the two
#                          cards, Security before Preferences)
#   PIN carried-headless   the "Accessibility and usage access" row (CarriedAccess.ROW_LABEL) is added once in
#                          ProfileActivity, in the headless card, and the literal is nowhere in ProfileActivity
#                          (Superseded by NWP-20261122-22 -- see PIN removed-doors)
#   PIN removed-doors      NWP-20261122-22 (Chester, 2026-11-22: duplicate links, "yes remove those"): showSettings
#                          draws no Your apps, Apps this device is holding, Offline media, Accessibility and usage
#                          access or Google accounts door (each is the Apps tab's), no row in ProfileActivity is
#                          labelled CarriedAccess.ROW_LABEL, the literal is nowhere in it, and addGoogleSignOutCard is
#                          gone
#   PIN help-button        the "?" has the content description "Help and Report an issue", opens that sheet only under
#                          SettingsRows.helpSheet, and Help directly otherwise
#   PIN settings-foot      "Delete this profile" under SettingsRows.delete opens showDeleteConfirm(name), and
#                          finishMenuScreen(ll) is the last statement
#   PIN home-no-delete     showConfirm has no Delete, and its menus open Settings, not Security or Preferences
#                          (Superseded by NWP-20261122-22: "its menus open Settings" -- it has no menu; PIN
#                          home-no-menu)
#   PIN home-no-menu       showConfirm draws no sectionCard and opens none of Storage, Settings, Report an issue or
#                          Help: the Session tab's old menu card stays gone (NWP-20261122-22)
#   PIN pages              each page is menuScreen(<its name>, null) ... finishMenuScreen(ll, this::showSettings), and
#                          menuScreen skips a null subtitle
#   PIN key-parent / pin-parent / pass-parent  the security key, Session PIN and Change passphrase return to
#                          showPassKeyPin
#   PIN idle-parent / wipe-parent  the standby and wipe sheets return to showStandbyWipe
#   PIN net-parent         Mobile data, Hotspot & tethering and Location services return to showNetPrefs
#   PIN delete-parent      showDeleteConfirm's no-name exit and Cancel return to showSettings
# Every case and pin fails against the tree before this slice (no SettingsRows, no showSettings).
#
# What it does NOT prove: the screen on a handset (the chooser cannot be compiled off the build host). The merger opens
# Settings on lynx in a stored, an offline and a throwaway session, dark and light.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-settings-tab-java.sh            # the cases and the pins
#   bash test-settings-tab-java.sh --mutate   # ... plus broken copies that must each FAIL by their named check
# SETTINGS_ROWS=<file> / PROFILE_ACTIVITY=<file> point the suite at other copies.
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
SR="${SETTINGS_ROWS:-$SRC/SettingsRows.java}"
PA="${PROFILE_ACTIVITY:-$SRC/ProfileActivity.java}"
CASES="$root/core/chooser/tests/settings-tab/SettingsTabCases.java"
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
command -v python3 >/dev/null 2>&1 || { echo "FAIL: this suite needs python3" >&2; exit 2; }
[ -f "$CASES" ] || { echo "FAIL: missing $CASES" >&2; exit 2; }
[ -f "$PA" ] || { echo "FAIL: missing $PA" >&2; exit 2; }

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
    """The body of the private method `name` (between its braces, normalised), or None."""
    m = re.search(r'private\s+[\w.<>\[\]]+\s+' + name + r'\s*\(', code)
    if not m: return None
    pc = match(code, m.end() - 1, '(', ')')
    if pc < 0: return None
    o = code.find('{', pc); e = match(code, o, '{', '}')
    return None if o < 0 or e < 0 else norm(code[o + 1:e])

def ifs(nb):
    """(condition, start, end) of every `if(...)` span in normalised text: its block or its one statement."""
    res = []
    for m in re.finditer(r'(?<![\w.])if\(', nb):
        po = m.end() - 1; pc = match(nb, po, '(', ')')
        if pc < 0: continue
        k = pc + 1
        if nb[k:k+1] == '{': e = match(nb, k, '{', '}')
        else:
            e = nb.find(';', k)
        if e > 0: res.append((nb[po+1:pc], k, e))
    return res

def guard(nb, i):
    g = [s for s in ifs(nb) if s[1] <= i <= s[2]]
    return min(g, key=lambda s: s[2] - s[1])[0] if g else None

code = strip(open(sys.argv[1], encoding='utf-8').read())
res = {}
def pin(name, fl): res[name] = fl

ARGS = 'st,offline,hasName'
settings = method(code, 'showSettings')
pkp = method(code, 'showPassKeyPin')
sw = method(code, 'showStandbyWipe')
netp = method(code, 'showNetPrefs')
home = method(code, 'showConfirm') or ''

for name, which in (('security-delegate', 'showSecurity'), ('preferences-delegate', 'showPreferences')):
    b = method(code, which)
    pin(name, [] if b == 'showSettings();' else ['%s body is <%s>, want exactly showSettings();' % (which, b)])

# settings-rules
fl = []
if settings is None: fl.append('showSettings not found')
else:
    # NWP-20261122-22: yourApps, held and carriedAccess are gone with their rows (PIN removed-doors).
    for r in ('passKeyPin', 'standby', 'tie', 'vpn', 'throwawayNote', 'configuration', 'timeZone', 'helpSheet',
              'delete', 'simLine', 'calls'):
        if settings.count('SettingsRows.%s(%s)' % (r, ARGS)) != 1:
            fl.append('showSettings does not consult SettingsRows.%s(%s) once' % (r, ARGS))
    if settings.count('SettingsRows.net(%s,MobileData.offered(st,offline),Hotspot.offered(st,offline),'
                      'locOffered(st,offline,locServicesAvailable()))' % ARGS) != 1:
        fl.append('showSettings does not consult SettingsRows.net over the three offered tests once')
    for row, rule, act in (('Passphrase, key and PIN', 'passKeyPin', 'showPassKeyPin'),
                           ('Standby and auto-wipe', 'standby', 'showStandbyWipe'),
                           ('Tie to this phone', 'tie', 'showPhoneTie'),
                           ('Always-on VPN', 'vpn', 'showVpnPicker'),
                           ('Configuration', 'configuration', 'showConfiguration'),
                           ('Time zone', 'timeZone', 'showTimezonePicker')):
        t = norm('labels.add("%s");actions.add(()->%s());' % (row, act))
        i = settings.find(t)
        if i < 0 or settings.count(t) != 1: fl.append('the row %s -> %s is not added once' % (row, act)); continue
        g = guard(settings, i)
        if g != 'SettingsRows.%s(%s)' % (rule, ARGS): fl.append('the row %s is under if (%s), want SettingsRows.%s' % (row, g, rule))
    t = norm('labels.add("Mobile data, hotspot, location");actions.add(()->showNetPrefs());')
    i = settings.find(t)
    if i < 0 or not (guard(settings, i) or '').startswith('SettingsRows.net('): fl.append('the row Mobile data, hotspot, location is not under SettingsRows.net')
    # NWP-20261217-11: "Calls" is added only inside if (SettingsRows.calls(...)), around its RelayCalls.shows test
    # (test-relay-calls-java.sh pins the inner test, the probe and the screen).
    i = settings.find('labels.add("Calls");')
    if i < 0 or not any(c == 'SettingsRows.calls(%s)' % ARGS for c, o, e in ifs(settings) if o <= i <= e):
        fl.append('the row Calls is not inside if (SettingsRows.calls(%s))' % ARGS)
if pkp is None: fl.append('showPassKeyPin not found')
else:
    for row, rule, act in (('Change passphrase', 'changePass', 'showChangePass(name)'),
                           ('Use a security key', 'securityKey', 'showAddSecurityKey()'),
                           ('Session PIN', 'pin', 'showSessionPin()')):
        t = norm('labels.add("%s");actions.add(()->%s);' % (row, act))
        i = pkp.find(t)
        if i < 0 or guard(pkp, i) != 'SettingsRows.%s(%s)' % (rule, ARGS): fl.append('showPassKeyPin: %s is not under SettingsRows.%s' % (row, rule))
pin('settings-rules', fl)

# settings-order
fl = []
if settings is not None:
    if not settings.startswith('tabRoot(ProfileTabs.Tab.SETTINGS);sweepGoogleMarks();'): fl.append('showSettings does not sweep first, after its tabRoot')
    s = settings.find('sectionCard(ll,"Security",'); p = settings.find('sectionCard(ll,"Preferences",')
    # NWP-20261122-22: no headless card and no Google card after them.
    if not (0 <= s < p): fl.append('the order is not Security %d, then Preferences %d' % (s, p))
    if settings.count('sectionCard(') != 2: fl.append('showSettings draws %d cards, want 2' % settings.count('sectionCard('))
else: fl.append('showSettings not found')
pin('settings-order', fl)

# removed-doors (NWP-20261122-22; it replaces carried-headless, whose row is gone)
fl = []
if '"Accessibility and usage access"' in code: fl.append('the row\'s words are a literal in ProfileActivity, not CarriedAccess.ROW_LABEL')
# The Apps tab's App access sheet (NWP-20261213-04) names the label; no ROW is added with it.
if code.count('labels.add(CarriedAccess.ROW_LABEL);') != 0: fl.append('a row with CarriedAccess.ROW_LABEL is added %d times in ProfileActivity, want 0' % code.count('labels.add(CarriedAccess.ROW_LABEL);'))
if 'addGoogleSignOutCard(' in code: fl.append('addGoogleSignOutCard is back')
if settings is not None:
    for t in ('"Your apps"', '"Apps this device is holding"', '"Offline media"', 'CarriedAccess.ROW_LABEL',
              'showYourApps(', 'showHeldApps(', 'showOfflineMedia(', 'showCarriedAccess(', 'showGoogleAccounts(',
              'googleCard(', 'GoogleSignOut.GROUP_LABEL', 'sectionCard(ll,null,'):
        if t in settings: fl.append('showSettings holds %s' % t)
else: fl.append('showSettings not found')
pin('removed-doors', fl)

# help-button
fl = []
if settings is not None:
    for t in ('help.setText("?");', 'help.setContentDescription("Help and Report an issue");',
              'hbg.setShape(GradientDrawable.OVAL);', 'hbg.setColor(FIELD_BG);', 'hbg.setStroke(dp(1), FIELD_LN);',
              'help.setTextColor(HINT);', 'head.addView(help, new LinearLayout.LayoutParams(dp(44), dp(44)));'):
        if settings.count(norm(t)) != 1: fl.append('showSettings does not hold %s once' % t)
    m = re.search(r'if\(SettingsRows\.helpSheet\(' + ARGS + r'\)\)\{(.*?)\}else\{help\.setOnClickListener\(v->showHelp\(\)\);\}', settings)
    if not m: fl.append('the "?" is not the sheet under SettingsRows.helpSheet and Help otherwise')
    else:
        b = m.group(1)
        for t in ('SheetDialog.picker(this, new PopupSheet.Picker("Help and Report an issue",',
                  'new PopupSheet.Option("Help",', 'new PopupSheet.Option("Report an issue",',
                  'if (idx == 0) showHelp(); else showReportIssue();'):
            if norm(t) not in b: fl.append('the sheet does not hold %s' % t)
else: fl.append('showSettings not found')
pin('help-button', fl)

# settings-foot
fl = []
if settings is not None:
    d = settings.find(norm('del.setText("Delete this profile");'))
    if d < 0: fl.append('showSettings has no Delete this profile')
    else:
        if guard(settings, d) != 'SettingsRows.delete(%s)' % ARGS: fl.append('Delete is under if (%s), want SettingsRows.delete(%s)' % (guard(settings, d), ARGS))
        if 'del.setTextColor(DANGER);' not in settings: fl.append('Delete is not in the danger colour')
        if 'del.setOnClickListener(v->showDeleteConfirm(name));' not in settings: fl.append('Delete does not open showDeleteConfirm(name)')
        g = settings.find('sectionCard(ll,"Preferences",')  # NWP-20261122-22: the last card (no Google card after it)
        if not 0 <= g < d: fl.append('Delete is not after the cards')
    if not settings.endswith('finishMenuScreen(ll);') or settings.count('finishMenuScreen(') != 1:
        fl.append('finishMenuScreen(ll) is not the last statement, or not the only one')
else: fl.append('showSettings not found')
pin('settings-foot', fl)

# home-no-delete
fl = []
if not home: fl.append('showConfirm not found')
for t in ('"Delete this profile"', 'showDeleteConfirm(', 'showSecurity()', 'showPreferences()'):
    if norm(t) in home: fl.append('showConfirm holds %s' % t)
pin('home-no-delete', fl)

# home-no-menu (NWP-20261122-22: it was "showConfirm's menus open Settings", whose two arrays are gone)
fl = []
if not home: fl.append('showConfirm not found')
for t in ('sectionCard(', 'showStorage()', 'showSettings()', 'showReportIssue()', 'showHelp()', '"Report an issue"',
          '"Help"', '"Storage"', '"Your data"'):
    if norm(t) in home: fl.append('showConfirm holds %s' % t)
pin('home-no-menu', fl)

# pages
fl = []
for name, title, b in (('showPassKeyPin', 'Passphrase, key and PIN', pkp), ('showStandbyWipe', 'Standby and auto-wipe', sw),
                       ('showNetPrefs', 'Mobile data, hotspot, location', netp)):
    if b is None: fl.append('%s not found' % name); continue
    if b.count(norm('LinearLayout ll = menuScreen("%s", null);' % title)) != 1:
        fl.append('%s is not menuScreen("%s", null)' % (name, title))
    if not b.endswith('finishMenuScreen(ll,this::showSettings);'): fl.append('%s does not end with finishMenuScreen(ll, this::showSettings)' % name)
if sw is not None:
    for t in ('labels.add("Auto standby when idle"); actions.add(() -> showIdlePicker());',
              'labels.add("Auto-wipe when left locked"); actions.add(() -> showWipePicker());'):
        if norm(t) not in sw: fl.append('showStandbyWipe lacks %s' % t)
if netp is not None:
    for t in ('if (MobileData.offered(sessionType, offlineSession)) { rows.add("Mobile data"); acts.add(() -> showMobileData()); }',
              'if (Hotspot.offered(sessionType, offlineSession)) { rows.add("Hotspot & tethering"); acts.add(() -> showHotspot()); }',
              'if (locOffered(sessionType, offlineSession, locServicesAvailable())) { rows.add("Location services");'
              ' acts.add(() -> showLocationServices()); }'):
        if norm(t) not in netp: fl.append('showNetPrefs lacks %s' % t)
mb = method(code, 'menuScreen')
if mb is None or 'if(subtitle==null)returnll;' not in mb: fl.append('menuScreen does not skip a null subtitle')
pin('pages', fl)

def parent(name, method_name, want, bad):
    b = method(code, method_name)
    if b is None: pin(name, ['%s not found' % method_name.split('(')[0]]); return
    fl = ['%s lacks %s' % (method_name, w) for w in want if w not in b]
    fl += ['%s holds %s' % (method_name, x) for x in bad if x in b]
    pin(name, fl)

OLD = ('showSecurity()', 'showSettings()', 'this::showSecurity', 'this::showSettings', 'showConfirm()', 'showPreferences()')
parent('key-parent', r'showAddSecurityKey(?=\s*\(\s*final\s+String\s+flash)', ['backLink(back,()->{NfcFido2.stop(this);showPassKeyPin();});'], OLD)
b = method(code, 'showSessionPin') or ''
fl = [] if b else ['showSessionPin not found']
if b.count('showPassKeyPin();') != 2: fl.append('showSessionPin returns to showPassKeyPin %d times after a set or a remove, want 2' % b.count('showPassKeyPin();'))
if 'backLink(back,this::showPassKeyPin);' not in b: fl.append('the Session PIN Back is not showPassKeyPin')
fl += ['showSessionPin holds %s' % x for x in OLD if x in b]
pin('pin-parent', fl)
parent('pass-parent', 'showChangePass', ['cancel.setOnClickListener(v->showPassKeyPin());', 'change.setOnClickListener(w->showPassKeyPin());'],
       ('showSecurity()', 'showSettings()', 'showPreferences()'))
parent('idle-parent', 'showIdlePicker', ['()->showStandbyWipe(),()->showStandbyWipe()),'], OLD)
parent('wipe-parent', 'showWipePicker', ['showStandbyWipe();},()->showStandbyWipe()));'], OLD)
fl = []
for m in ('showMobileData', 'showHotspot', 'showLocationServices'):
    b = method(code, m)
    if b is None: fl.append('%s not found' % m); continue
    if 'finishMenuScreen(ll,()->showNetPrefs());' not in b: fl.append('%s does not return to showNetPrefs' % m)
    fl += ['%s holds %s' % (m, x) for x in ('showPreferences()', 'showSettings()', 'showSecurity()') if x in b]
pin('net-parent', fl)
parent('delete-parent', 'showDeleteConfirm', ['if(name==null){showSettings();return;}', 'cancel.setOnClickListener(v->showSettings());'],
       ('showConfirm()', 'showSecurity()', 'showPreferences()'))

bad = 0
for k in res:
    if res[k]:
        bad = 1
        print('--- FAIL: PIN %s: %s' % (k, '; '.join(res[k])))
    else: print('--- PASS: PIN %s' % k)
sys.exit(bad)
PYEOF

# suite <SettingsRows.java> <ProfileActivity.java> -> 0 pass, 1 a case or pin failed (only this may convict a mutant),
# 3 the cases did not compile or a check did not run. A cases compile failure does not stop the pins.
suite() {
  local sr="$1" pa="$2" d c p
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser" "$d/out"
  if [ -f "$sr" ]; then
    cp "$sr" "$d/src/com/nowhere/chooser/SettingsRows.java"
    cp "$CASES" "$d/src/com/nowhere/chooser/SettingsTabCases.java"
    if "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -nowarn -d "$d/out" "$d"/src/com/nowhere/chooser/*.java 2>&1; then
      "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.SettingsTabCases; c=$?
      [ "$c" -le 1 ] || c=3
    else
      echo "--- FAIL: COMPILE the cases did not compile"; c=3
    fi
  else
    echo "--- FAIL: CASE SettingsRows.java does not exist: $sr"; c=1
  fi
  python3 -I "$W/pins.py" "$pa"; p=$?
  [ "$p" -le 1 ] || p=3
  rm -rf "$d"
  if [ "$c" -eq 3 ] || [ "$p" -eq 3 ]; then return 3; fi
  [ "$c" -eq 0 ] && [ "$p" -eq 0 ] && return 0
  return 1
}

echo "== $SR + $PA"
out=$(suite "$SR" "$PA" 2>&1); rc=$?
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then echo "FAILED (rc=$rc)"; exit 1; fi
[ "$MUTATE" = yes ] || { echo "PASS"; exit 0; }

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named check; one that does not apply or compile is a failure)"
# mut <label> <sr|pa> <convicting check, or - for the control that must survive> <perl-expr>
mut() {
  local label="$1" which="$2" want="$3" expr="$4" d orig m o rc s="$SR" p="$PA"
  d=$(mktemp -d -p "$W") || return 1
  case "$which" in
    sr) orig="$SR"; m="$d/SettingsRows.java"; s="$m" ;;
    pa) orig="$PA"; m="$d/ProfileActivity.java"; p="$m" ;;
    *) echo "  ERROR     $label -- unknown kind $which"; rm -rf "$d"; return 1 ;;
  esac
  if ! perl -0pe "$expr" "$orig" > "$m"; then echo "  ERROR     $label -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$m"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  o=$(suite "$s" "$p" 2>&1); rc=$?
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
mut "X1 tie ignores local" sr "CASE tie-throwaway" \
  's/(static boolean tie\([^)]*\) \{\n\s*return )!local\(sessionType\);/${1}true;/' || fails=$((fails+1))
mut "X2 standby uses local, so offline loses it" sr "CASE standby-offline" \
  's/(static boolean standby\([^)]*\) \{\n\s*return )!throwaway\(sessionType, offline\);/${1}!local(sessionType);/' || fails=$((fails+1))
mut "X3 changePass ignores hasName" sr "CASE changePass-stored" \
  's/(static boolean changePass\([^)]*\) \{\n\s*return )!local\(sessionType\) && hasName;/${1}!local(sessionType);/' || fails=$((fails+1))
mut "X4 net true with nothing offered" sr "CASE net-none" \
  's/return !local\(sessionType\) && \(mobile \|\| hotspot \|\| loc\);/return !local(sessionType);/' || fails=$((fails+1))
mut "X5 helpSheet true offline" sr "CASE helpSheet-offline" \
  's/(static boolean helpSheet\([^)]*\) \{\n\s*return )!local\(sessionType\);/${1}!local(sessionType) || offline;/' || fails=$((fails+1))
mut "X6 delete true when offline" sr "CASE delete-offline" \
  's/return hasName && !local\(sessionType\);/return hasName && (!local(sessionType) || offline);/' || fails=$((fails+1))
mut "X7 calls true offline (NWP-20261217-11)" sr "CASE calls-stored-offline" \
  's/return "STORED"\.equals\(sessionType\) && !offline && hasName;/return "STORED".equals(sessionType) \&\& hasName;/' || fails=$((fails+1))
mut "P10 the Calls row outside SettingsRows.calls (NWP-20261217-11)" pa "PIN settings-rules" \
  's/(final int relayGenNow = \+\+relayGen;\n\s*)if \(SettingsRows\.calls\(st, offline, hasName\)\) \{\n(\s*)(if \(RelayCalls\.shows\(relayRows\)\) \{[^\n]*\n)(\s*else probeRelayCalls\(relayGenNow\);\n)\s*\}\n/${1}${3}${2}if (SettingsRows.calls(st, offline, hasName)) probeRelayCalls(relayGenNow);\n/' || fails=$((fails+1))
mut "P1 showPreferences draws its old screen again" pa "PIN preferences-delegate" \
  's/(private void showPreferences\(\) \{\n)        showSettings\(\);/$1        LinearLayout ll = menuScreen("Preferences", "how this profile behaves");\n        sectionCard(ll, null, new String[]{"Time zone"}, new Runnable[]{() -> showTimezonePicker()}, false);\n        finishMenuScreen(ll);/' \
  || fails=$((fails+1))
mut "P2 the PIN Back returns to showSettings" pa "PIN pin-parent" \
  's/backLink\(back, this::showPassKeyPin\);/backLink(back, this::showSettings);/' || fails=$((fails+1))
mut "P3 the wipe redraw goes to showSettings" pa "PIN wipe-parent" \
  's/(\n\s*)showStandbyWipe\(\);(\n\s*\}, \(\) -> showStandbyWipe\(\)\)\);)/$1showSettings();$2/' || fails=$((fails+1))
mut "P4 Delete back in showConfirm" pa "PIN home-no-delete" \
  's/(\n        \/\/ NWP-20261213-02: no Done link\.)/\n        TextView del = new TextView(this);\n        del.setText("Delete this profile");\n        ll.addView(del);\n        del.setOnClickListener(v -> showDeleteConfirm(name));$1/' \
  || fails=$((fails+1))
mut "P5 showDeleteConfirm's Cancel returns to showConfirm" pa "PIN delete-parent" \
  's/cancel\.setOnClickListener\(v -> showSettings\(\)\);/cancel.setOnClickListener(v -> showConfirm());/' || fails=$((fails+1))
mut "P6 the headless card back on Settings" pa "PIN removed-doors" \
  's/(\n        \/\/ Delete: a deliberate, separate destructive action)/\n        sectionCard(ll, null, new String[]{"Your apps", "Offline media"}, new Runnable[]{() -> showYourApps(), () -> showOfflineMedia()}, false);$1/' \
  || fails=$((fails+1))
mut "P7 the Google accounts card back on Settings" pa "PIN removed-doors" \
  's/(\n        \/\/ Delete: a deliberate, separate destructive action)/\n        googleCard(ll).addView(googleCardRow(GoogleSignOut.GROUP_LABEL, GoogleSignOut.groupSubtitle(1), () -> showGoogleAccounts()));$1/' \
  || fails=$((fails+1))
mut "P8 a third card on Settings" pa "PIN settings-order" \
  's/(\n        \/\/ Delete: a deliberate, separate destructive action)/\n        sectionCard(ll, "More", new String[]{"Time zone"}, new Runnable[]{() -> showTimezonePicker()}, false);$1/' \
  || fails=$((fails+1))
mut "P9 the menu card back on the Session tab" pa "PIN home-no-menu" \
  's/(\n        \/\/ NWP-20261213-02: no Done link\.)/\n        sectionCard(ll, null, new String[]{"Storage", "Settings", "Your data", "Report an issue", "Help"}, new Runnable[]{() -> showStorage(), () -> showSettings(), () -> showYourData(), () -> showReportIssue(), () -> showHelp()}, false, ProfileHomeFit.CARD_GAP);$1/' \
  || fails=$((fails+1))
mut "C1 a comment-only edit (control)" pa - \
  's/(private void showSettings\(\) \{\n)/$1        \/\/ a comment that changes nothing; showSecurity(); "Delete this profile"\n/' || fails=$((fails+1))
if [ "$fails" -ne 0 ]; then echo "FAILED: $fails mutant(s) not convicted"; exit 1; fi
echo "PASS: every mutant convicted, the control survived"
