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
#                          Help: the Session tab's old menu card stays gone (NWP-20261122-22). NWP-20261220-12: the
#                          "This session" card's shortcuts are deliberate: showConfirm, its session* helpers and
#                          addPrivacyLevelCard open exactly showYourData, showAddCredits, showData, showGoogleAccounts,
#                          showNetPrefs, showStandbyWipe and showPresetPicker
#   PIN pages              each page is menuScreen(<its name>, null) ... finishMenuScreen(ll, this::showSettings), and
#                          menuScreen skips a null subtitle
#   PIN key-parent / pin-parent / pass-parent  the security key, Session PIN and Change passphrase return to
#                          showPassKeyPin
#   PIN idle-parent / wipe-parent  the standby and wipe sheets return to showStandbyWipe
#   PIN net-parent         Mobile data, Hotspot & tethering and Location services return to showNetPrefs
#   PIN delete-parent      showDeleteConfirm's no-name exit and Cancel return to showSettings
# Every case and pin fails against the tree before this slice (no SettingsRows, no showSettings).
#
# NWP-20261220-13 (docs/backlog.md §C, "Profile's Session tab gains a "This session" card of shortcuts, and every
# Settings row gains an icon and a second line naming its current value", Task 2): each Settings row has an icon tile and
# a second line naming its current value (SettingsValues). The CASES also compile SettingsValues.java with GatePalette,
# StandbySheets, PopupSheet, WipeChoice, WipeOnSave and ZoneSearch ("values-*": every value function over every input its
# source gives, a null or failed input giving no line; "tint-*": I2's palette half). The two cards are settingsCard now,
# so settings-order and settings-foot find settingsCard(ll, "Security", ...) and settingsCard(ll, "Preferences", ...)
# where they found sectionCard. New pins:
#   PIN I1 icons           every row showSettings adds carries an icon kind and a value beside its label and action, in
#                          the same guard, each row its own kind; both cards go through settingsCard, which checks the
#                          four lists' sizes and draws each row through settingsRow; settingsIcon maps every kind to its
#                          ic_settings_* drawable, and each drawable exists
#   PIN I2 tints           the Security card is drawn with security = true, the Preferences card with false; settingsRow
#                          takes the glyph and tile from SettingsValues.glyph / tile over GatePalette.active(), which are
#                          the accent and help roles; no colour literal in settingsCard, settingsRow or SettingsValues
#   PIN I3 sim-line        the ForeignSimLine text is read once under SettingsRows.simLine and is the second line of
#                          "Mobile data, hotspot, location", under SettingsRows.net; no paragraph draws it
#   PIN I4 off-thread      SE-STATUS, LIST-FIDO2 and PIN-STATUS are read only inside new Thread bodies (readTieLine,
#                          readCredentialsLine), LIST-FIDO2 only when the securityKey rule holds and PIN-STATUS only when
#                          the pin rule does; the line is set only in runOnUiThread, after a good answer, and only while
#                          settingsLive; the Tie and credentials rows start with no line; the Calls line comes from the
#                          RELAY-STATUS answer probeRelayCalls read; no "Checking" and no StatusLine.busy on the screen
# --mutate adds M1-M5 (M5 is convicted by test-security-throwaway-rows.sh's s2, run through its --check-only).
#
# NWP-20261223-12 (docs/backlog.md §C, "Profile snapshot onto DIFFERENT hardware — does `#keys` survive, does the Google
# account survive"; docs/portable-keys.md §7.7 slice 3): Passphrase, key and PIN gains "Portable app keys", the
# per-profile switch, held off until both editions ship slice 4 (§6 question 7). The CASES also compile PortableKeys.java
# and read docs/portable-keys.md: K1 SettingsRows.portableKeys is securityKey's rule over every session; K2 the switch
# is held off (BOTH_EDITIONS_SHIP, canTurnOn); K3 the five lines at the switch word for word, and TITLE plus them are
# the six candidates of §6 question 9 as a set; K4 the security key is recommended, not required; K5 More holds the five
# drafts, none of them a line at the switch.
# NWP-20261228-18 (same row): the page reads the stored switch with PORTABLE-KEYS-STATUS and sets it with
# PORTABLE-KEYS-SET. K2 also holds stored() over ON, OFF, NONE, BUSY, ERR, ERR-NOSESSION and null, checkedAt, enabledAt
# (unknown disabled; held, a stored OFF disabled; a stored ON enabled, so it can be turned off), both setFrame requests,
# afterSet over OK, ERR-NEEDKEY, BUSY, ERR-ARG and null, and the class-word-only log lines; K6 the four status lines
# word for word, none naming the product. New pins:
#   PIN portable-row       "Portable app keys" -> showPortableKeys() is added once in showPassKeyPin, only inside
#                          if (SettingsRows.portableKeys(...)), after "Use a security key"
#   PIN portable-switch    showPortableKeys draws one GateSwitch, setChecked(false) and setEnabled(false) first; it is
#                          set from PortableKeys.checkedAt / enabledAt only inside a runOnUiThread after the STATUS read,
#                          and its OnCheckedChangeListener is attached only there; the listener disables the switch
#                          first; a redraw detaches it while it sets the switch; READ_FAILED and afterSet's line show
#   PIN portable-words     showPortableKeys is menuScreen(PortableKeys.TITLE, null), draws every atSwitch() line,
#                          NOT_YET only under if (!PortableKeys.canTurnOn()), and MORE_LINK opening showPortableKeysMore;
#                          that page draws every more() line; Back goes to showPassKeyPin and showPortableKeys; neither
#                          method holds a string literal but the STATUS frame, the log tag and the two thread names
#                          (the words are PortableKeys')
#   PIN portable-daemon    (replaces portable-nodaemon, NWP-20261228-18) showPortableKeys asks PORTABLE-KEYS-STATUS
#                          (twice: the read, the re-read after a set) and sends PortableKeys.setFrame(...) (once) only
#                          through RelayCalls.untilNotBusy(() -> DaemonSocket.roundTrip(..), 4, sleep, 2000) inside a
#                          new Thread and outside runOnUiThread, each followed by its one PortableKeys.readLog/setLog
#                          line; showPortableKeysMore holds no daemon call and no thread
# --mutate adds Q1-Q13. Each K check and pin fails against the tree before its slice.
#
# What it does NOT prove: the screen on a handset (the chooser cannot be compiled off the build host). The merger opens
# Settings on lynx in a stored, an offline and a throwaway session, dark and light.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-settings-tab-java.sh            # the cases and the pins
#   bash test-settings-tab-java.sh --mutate   # ... plus broken copies that must each FAIL by their named check
# SETTINGS_ROWS=<file> / PROFILE_ACTIVITY=<file> / SETTINGS_VALUES=<file> / PORTABLE_KEYS=<file> point the suite at
# other copies.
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
SV="${SETTINGS_VALUES:-$SRC/SettingsValues.java}"
PK="${PORTABLE_KEYS:-$SRC/PortableKeys.java}"
# K3 reads the candidate words of §6 question 9 out of portable-keys.md.
DOC="$root/docs/portable-keys.md"
SECROWS="$root/core/chooser/test-security-throwaway-rows.sh"
# PIN I1 reads these drawables (named here for ci/mutate-gate.sh): ic_settings_credentials.xml ic_settings_standby.xml
# ic_settings_tie.xml ic_settings_vpn.xml ic_settings_configuration.xml ic_settings_time_zone.xml ic_settings_network.xml
# ic_settings_calls.xml
DRAW="$root/core/chooser/res/drawable"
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
[ -f "$DOC" ] || { echo "FAIL: missing $DOC" >&2; exit 2; }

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
    m = re.search(r'private\s+(?:static\s+)?[\w.<>\[\]]+\s+' + name + r'\s*\(', code)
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
    # NWP-20261220-13: the two cards are settingsCard (icon and second line); no sectionCard is left.
    s = settings.find('settingsCard(ll,"Security",'); p = settings.find('settingsCard(ll,"Preferences",')
    # NWP-20261122-22: no headless card and no Google card after them.
    if not (0 <= s < p): fl.append('the order is not Security %d, then Preferences %d' % (s, p))
    if settings.count('settingsCard(') != 2: fl.append('showSettings draws %d cards, want 2' % settings.count('settingsCard('))
    if 'sectionCard(' in settings: fl.append('showSettings still draws a sectionCard')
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
        g = settings.find('settingsCard(ll,"Preferences",')  # NWP-20261122-22: the last card (no Google card after it)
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
# NWP-20261220-12 (Chester, 2026-11-27): the "This session" card adds shortcuts deliberately. showConfirm and its
# session* helpers open exactly showYourData (the save row), showAddCredits (the claim notice), showData,
# showGoogleAccounts, showNetPrefs, showStandbyWipe and the Privacy level sheet (addPrivacyLevelCard's
# showPresetPicker), and nothing else -- never Report an issue or Help.
sess = [method(code, n) or '' for n in sorted(set(re.findall(r'private\s+[\w.<>\[\]]+\s+(session[A-Z]\w*)\s*\(', code)))]
priv = method(code, 'addPrivacyLevelCard') or ''
if len(sess) < 8: fl.append('control: %d session* helpers found' % len(sess))
opens = set(re.findall(r'(show[A-Z]\w*)\(', home + ''.join(sess) + priv))
want = {'showYourData', 'showAddCredits', 'showData', 'showGoogleAccounts', 'showNetPrefs', 'showStandbyWipe',
        'showPresetPicker'}
if opens != want: fl.append('the Session tab opens %s, want %s' % (sorted(opens), sorted(want)))
for t in ('showReportIssue(', 'showHelp(', 'sectionCard('):
    if any(norm(t) in b for b in sess): fl.append('a session* helper holds %s' % t)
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

# ---- NWP-20261220-13 ----
svpath = sys.argv[2]; drawdir = sys.argv[3]
try: sv = strip(open(svpath, encoding='utf-8').read())
except OSError: sv = None
card = method(code, 'settingsCard'); srow = method(code, 'settingsRow'); sline = method(code, 'settingsLine')
sicon = method(code, 'settingsIcon'); live = method(code, 'settingsLive')
tie = method(code, 'readTieLine'); cred = method(code, 'readCredentialsLine')
ROWS = (('Passphrase, key and PIN', 'ICON_CREDENTIALS'), ('Standby and auto-wipe', 'ICON_STANDBY'),
        ('Tie to this phone', 'ICON_TIE'), ('Always-on VPN', 'ICON_VPN'), ('Configuration', 'ICON_CONFIGURATION'),
        ('Time zone', 'ICON_TIME_ZONE'), ('Mobile data, hotspot, location', 'ICON_NETWORK'), ('Calls', 'ICON_CALLS'))

def span_of(nb, i):
    g = [s for s in ifs(nb) if s[1] <= i <= s[2]]
    return min(g, key=lambda s: s[2] - s[1]) if g else None

# I1 icons
fl = []
if settings is None: fl.append('showSettings not found')
else:
    n = settings.count('labels.add(')
    for t in ('actions.add(', 'icons.add(', 'values.add('):
        if settings.count(t) != n: fl.append('showSettings adds %d labels but %d %s' % (n, settings.count(t), t))
    if settings.count('icons.add(SettingsValues.ICON_') != n: fl.append('an icons.add in showSettings is not a SettingsValues.ICON_ kind')
    for label, kind in ROWS:
        i = settings.find(norm('labels.add("%s");' % label))
        if i < 0: fl.append('no row %s' % label); continue
        sp = span_of(settings, i)
        blk = settings[sp[1]:sp[2] + 1] if sp else ''
        if blk.count('icons.add(SettingsValues.%s);' % kind) != 1: fl.append('the row %s does not add its icon %s in its own guard' % (label, kind))
        if blk.count('values.add(') != 1: fl.append('the row %s does not add one value in its own guard' % label)
    for h, sec in (('Security', 'true'), ('Preferences', 'false')):
        if settings.count('settingsCard(ll,"%s",labels,actions,icons,values,%s)' % (h, sec)) != 1 and \
           not re.search(r'settingsCard\(ll,"%s",labels,actions,icons,values,(true|false)\)' % h, settings):
            fl.append('the %s card is not settingsCard(ll, "%s", labels, actions, icons, values, ..)' % (h, h))
    if 'cardRow(' in settings: fl.append('showSettings draws a cardRow')
if card is None: fl.append('settingsCard not found')
else:
    if 'if(actions.size()!=n||icons.size()!=n||values.size()!=n){thrownewIllegalStateException(' not in card:
        fl.append('settingsCard does not refuse lists of different sizes')
    if card.count('settingsRow(labels.get(i),actions.get(i),icons.get(i),values.get(i),security,lines[i])') != 1:
        fl.append('settingsCard does not draw each row through settingsRow(labels.get(i), actions.get(i), icons.get(i), values.get(i), security, lines[i])')
    if 'cardRow(' in card: fl.append('settingsCard draws a cardRow')
if srow is None: fl.append('settingsRow not found')
else:
    for t in ('iv.setImageResource(settingsIcon(icon));', 'row.addView(iv,ilp);', 'l.setText(label);', 'settingsLine(line,value);',
              'row.setOnClickListener(v->onClick.run());', 'iv.setImportantForAccessibility(android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO);'):
        if t not in srow: fl.append('settingsRow lacks %s' % t)
if sline is None or 'line.setVisibility(value==null?android.view.View.GONE:android.view.View.VISIBLE);' not in sline:
    fl.append('settingsLine does not hide a null line')
if sicon is None: fl.append('settingsIcon not found')
else:
    import os
    for label, kind in ROWS:
        d = 'ic_settings_' + kind[5:].lower()
        if 'caseSettingsValues.%s:returnR.drawable.%s;' % (kind, d) not in sicon: fl.append('settingsIcon does not map %s to %s' % (kind, d))
        if not os.path.isfile(os.path.join(drawdir, d + '.xml')): fl.append('no drawable %s.xml' % d)
if sv is None: fl.append('SettingsValues.java not found')
else:
    for label, kind in ROWS:
        if not re.search(r'static final int %s = \d+;' % kind, sv): fl.append('SettingsValues has no %s' % kind)
pin('I1 icons', fl)

# I2 tints
fl = []
if settings is not None:
    if 'settingsCard(ll,"Security",labels,actions,icons,values,true)' not in settings: fl.append('the Security card is not drawn with the Security tint (true)')
    if 'settingsCard(ll,"Preferences",labels,actions,icons,values,false)' not in settings: fl.append('the Preferences card is not drawn with the Preferences tint (false)')
if srow is not None:
    for t in ('finalGatePalettep=GatePalette.active();', 'iv.setColorFilter(SettingsValues.glyph(p,security));',
              'tbg.setColor(SettingsValues.tile(p,security));'):
        if t not in srow: fl.append('settingsRow lacks %s' % t)
for nm, b in (('settingsCard', card), ('settingsRow', srow)):
    if b is not None and re.search(r'0x[0-9A-Fa-f]{6,8}|Color\.(rgb|argb|parseColor|[A-Z]{3,})|#[0-9A-Fa-f]{6}', b):
        fl.append('%s holds a colour literal' % nm)
if sv is not None:
    if re.search(r'0x[0-9A-Fa-f]{6,8}|#[0-9A-Fa-f]{6}', sv): fl.append('SettingsValues holds a colour literal')
    g = re.search(r'static int glyph\(GatePalette p, boolean security\) \{\s*return security \? p\.accent : p\.help;\s*\}', sv)
    if not g: fl.append('SettingsValues.glyph is not security ? p.accent : p.help')
    if not re.search(r'return GatePalette\.withAlpha\(glyph\(p, security\), TILE_ALPHA\);', sv): fl.append('SettingsValues.tile is not withAlpha(glyph, TILE_ALPHA)')
pin('I2 tints', fl)

# I3 sim-line
fl = []
if settings is not None:
    decl = 'StringsimLine=SettingsRows.simLine(st,offline,hasName)?ForeignSimLine.line(SimCaseReceiver.stored()):null;'
    if settings.count(decl) != 1: fl.append('showSettings does not read the SIM line once under SettingsRows.simLine')
    if settings.count('ForeignSimLine.line(') != 1: fl.append('showSettings reads ForeignSimLine.line %d times, want 1' % settings.count('ForeignSimLine.line('))
    i = settings.find('values.add(SettingsValues.network(simLine));')
    if i < 0 or settings.count('values.add(SettingsValues.network(simLine));') != 1: fl.append('the SIM line is not the network row\'s value once')
    else:
        g = guard(settings, i)
        if not (g or '').startswith('SettingsRows.net('): fl.append('the network row\'s value is under if (%s), want SettingsRows.net' % g)
        if not 0 <= settings.find(decl) < i < settings.find('settingsCard(ll,"Preferences",'): fl.append('the SIM line is not read before the network row, in the Preferences card')
    uses = [m.start() for m in re.finditer(r'(?<!\.)simLine(?![\w(])', settings)]
    if len(uses) != 2: fl.append('simLine is used %d times in showSettings, want 2 (its read and the network value)' % len(uses))
    if re.search(r'setText\(simLine\)', settings): fl.append('a paragraph still draws the SIM line')
pin('I3 sim-line', fl)

# I4 off-thread
def thread_spans(nb):
    out = []
    for m in re.finditer(r'newThread\(', nb):
        e = match(nb, m.end() - 1, '(', ')')
        if e > 0: out.append((m.start(), e))
    return out
fl = []
ncode = norm(code)
tsp = thread_spans(ncode)
for frame in ('"SE-STATUS\\n"', '"LIST-FIDO2\\n"', '"PIN-STATUS\\n"', '"RELAY-STATUS\\n"'):
    for m in re.finditer(re.escape(frame), ncode):
        if not any(o < m.start() < e for o, e in tsp): fl.append('a %s read at %d is not inside a new Thread body' % (frame, m.start()))
for nm, b in (('showSettings', settings), ('settingsCard', card), ('settingsRow', srow), ('settingsLine', sline)):
    if b is None: continue
    for t in ('"SE-STATUS', '"LIST-FIDO2', '"PIN-STATUS', '"RELAY-STATUS', 'sendDaemon', 'roundTripLines', 'StatusLine.busy', 'Checking'):
        if t in b: fl.append('%s holds %s' % (nm, t))
if sv is not None and ('Checking' in sv or 'StatusLine' in sv or '\u2026' in sv or '…' in sv): fl.append('SettingsValues holds a busy word')
if tie is None: fl.append('readTieLine not found')
else:
    want = 'newThread(()->{finalStringv=SettingsValues.tie(sendDaemon("SE-STATUS\\n"));if(v==null)return;runOnUiThread(()->{if(settingsLive(gen,line))settingsLine(line,v);});},"settings-tie").start();'
    if tie != want: fl.append('readTieLine is not <%s>' % want)
if cred is None: fl.append('readCredentialsLine not found')
else:
    for t in ('if(key){finaljava.util.List<String[]>keys=Fido2KeyList.parse(sendDaemonMulti("LIST-FIDO2\\n"));',
              'if(pin)n=SettingsValues.pinFactor(sendDaemon("PIN-STATUS\\n").trim());',
              'finalStringv=SettingsValues.credentials(k,n);if(v==null)return;runOnUiThread(()->{if(settingsLive(gen,line))settingsLine(line,v);});'):
        if t not in cred: fl.append('readCredentialsLine lacks %s' % t)
    if not cred.startswith('newThread(()->{intk=SettingsValues.FACTOR_EXCLUDED,n=SettingsValues.FACTOR_EXCLUDED;'): fl.append('readCredentialsLine does not start a thread with both factors excluded')
    if cred.count('settingsLine(') != 1: fl.append('readCredentialsLine sets a line other than in its callback')
if live is None or live != 'returngen==settingsGen&&line.isAttachedToWindow()&&shownTab==ProfileTabs.Tab.SETTINGS&&!loggingOff&&!isFinishing()&&!isDestroyed();':
    fl.append('settingsLive does not drop a late answer for another draw, screen or session')
if settings is not None:
    for t in ('finalintgen=++settingsGen;',
              'if(credAt>=0)readCredentialsLine(gen,lines[credAt],SettingsRows.securityKey(st,offline,hasName),SettingsRows.pin(st,offline,hasName));',
              'if(tieAt>=0)readTieLine(gen,lines[tieAt]);'):
        if settings.count(t) != 1: fl.append('showSettings does not hold %s once' % t)
    for label, at in (('Passphrase, key and PIN', 'credAt'), ('Tie to this phone', 'tieAt')):
        i = settings.find(norm('labels.add("%s");' % label)); sp = span_of(settings, i)
        blk = settings[sp[1]:sp[2] + 1] if sp else ''
        if '%s=icons.size();' % at not in blk or 'values.add(null);' not in blk: fl.append('the row %s does not start with no line' % label)
    # NWP-20261205-19: since NWP-20261204-31 the row is drawn before the answer, so its one value (PIN I1) is the count
    # only when RelayCalls.shows that answer, else none.
    if settings.count('values.add(RelayCalls.shows(relayRows)?SettingsValues.calls(relayOn(relayRows)):null);') != 1:
        fl.append('the Calls line is not counted from the RELAY-STATUS answer, when RelayCalls.shows(relayRows), else none')
    if settings.count('settingsLine(') != 0: fl.append('showSettings sets a second line itself')
pin('I4 off-thread', fl)

# ---- NWP-20261223-12: Portable app keys ----
pks = method(code, 'showPortableKeys'); pkm = method(code, 'showPortableKeysMore')

# portable-row
fl = []
if pkp is None: fl.append('showPassKeyPin not found')
else:
    t = norm('labels.add("Portable app keys");actions.add(()->showPortableKeys());')
    i = pkp.find(t)
    if i < 0 or pkp.count(t) != 1: fl.append('the row Portable app keys -> showPortableKeys is not added once')
    else:
        g = guard(pkp, i)
        if g != 'SettingsRows.portableKeys(%s)' % ARGS: fl.append('the row Portable app keys is under if (%s), want SettingsRows.portableKeys(%s)' % (g, ARGS))
        k = pkp.find('labels.add("Useasecuritykey");')
        if not 0 <= k < i: fl.append('the row Portable app keys is not after Use a security key')
    if pkp.count('showPortableKeys(') != 1: fl.append('showPassKeyPin opens showPortableKeys %d times, want 1' % pkp.count('showPortableKeys('))
pin('portable-row', fl)

# portable-switch (NWP-20261228-18: the switch is set from the store, and listens only after the read)
def bodies(b, head):
    """(start, end) of the brace body of every `<head>(()->{...}` in b (start is past the {, end is the })."""
    out = []; k = 0
    while True:
        i = b.find(head + '(()->{', k)
        if i < 0: return out
        o = i + len(head) + len('(()->'); e = match(b, o, '{', '}')
        if e < 0: return out
        out.append((o + 1, e)); k = o + 1
def inside(spans, i): return [s for s in spans if s[0] <= i < s[1]]
STATUS_LIT = '"PORTABLE-KEYS-STATUS\\n"'
fl = []
if pks is None: fl.append('showPortableKeys not found')
else:
    thr = bodies(pks, 'newThread'); ui = bodies(pks, 'runOnUiThread')
    m = re.search(r'finalandroid\.widget\.Switch(\w+)=GateSwitch\.style\(newandroid\.widget\.Switch\(this\),GatePalette\.active\(\)\);', pks)
    if not m or pks.count('Switch(this)') != 1: fl.append('showPortableKeys does not draw one GateSwitch-styled Switch')
    else:
        v = m.group(1)
        first = '%s.setChecked(false);%s.setEnabled(false);' % (v, v)
        i0 = pks.find(first)
        if i0 != m.end() or pks.count(first) != 1: fl.append('the switch is not drawn %s.setChecked(false) and %s.setEnabled(false) right after it is made' % (v, v))
        dd = [x for x in (pks.find('newThread('), pks.find('DaemonSocket')) if x >= 0]
        if dd and i0 > min(dd): fl.append('the switch is drawn after a daemon call or a thread')
        def after_read(i):
            """i is in a runOnUiThread body inside a new Thread body that asks STATUS before that runOnUiThread."""
            for u in inside(ui, i):
                for t in inside(thr, u[0]):
                    if STATUS_LIT in pks[t[0]:u[0]]: return True
            return False
        for call, want in (('setChecked', 'PortableKeys.checkedAt('), ('setEnabled', 'PortableKeys.enabledAt(')):
            n = 0
            for mm in re.finditer(re.escape('%s.%s(' % (v, call)), pks):
                if mm.start() == i0 or (call == 'setEnabled' and mm.start() == i0 + len('%s.setChecked(false);' % v)): continue
                arg = pks[mm.end():]
                if arg.startswith(want):
                    n += 1
                    if not after_read(mm.start()): fl.append('%s.%s(%s...) is outside a runOnUiThread after the STATUS read' % (v, call, want))
                elif not (call == 'setEnabled' and arg.startswith('false);')):
                    fl.append('%s.%s is set from <%s>, want only %s...) after the read' % (v, call, arg[:40], want))
            if n < 2: fl.append('%s.%s(%s...) appears %d times, want the read and the re-read after a set' % (v, call, want, n))
        if pks.count('PortableKeys.checkedAt(') != pks.count('PortableKeys.enabledAt('): fl.append('checkedAt and enabledAt are not set together')
        n = 0
        for mm in re.finditer(re.escape('%s.setOnCheckedChangeListener(' % v), pks):
            n += 1
            if not after_read(mm.start()): fl.append('the listener is attached outside a runOnUiThread after the STATUS read')
        if n == 0: fl.append('the switch has no OnCheckedChangeListener')
        ml = re.search(r'(\w+)\[0\]=\(\w+,(\w+)\)->\{', pks)
        if not ml: fl.append('no listener (<arr>[0] = (b, on) -> {...}) found')
        else:
            if not pks[ml.end():].startswith('%s.setEnabled(false);newThread(' % v): fl.append('the listener does not disable the switch first, then start one thread')
            for u in ui:
                ub = pks[u[0]:u[1]]
                if '%s.setChecked(' % v in ub and v + '.setOnCheckedChangeListener(%s[0]);' % ml.group(1) not in ub:
                    fl.append('a redraw does not re-attach the listener')
                if ub.count('%s.setChecked(' % v) and ub.find('%s.setOnCheckedChangeListener(%s[0]);' % (v, ml.group(1))) < ub.find('%s.setChecked(' % v) \
                        and ub.find('%s.setOnCheckedChangeListener(null);' % v) < 0:
                    fl.append('a redraw sets the switch with the listener attached')
        if pks.count('PortableKeys.afterSet(') != 1: fl.append('the set reply is not shown through PortableKeys.afterSet once')
        if 'PortableKeys.READ_FAILED' not in pks or not all(after_read(x.start()) for x in re.finditer(re.escape('PortableKeys.READ_FAILED'), pks)):
            fl.append('READ_FAILED is not shown after the STATUS read')
        if ('%s.setOnClickListener(' % v) in pks or ('%s.setOnTouchListener(' % v) in pks: fl.append('the switch has a click or touch listener')
    if pkm is not None and 'setOnCheckedChangeListener(' in pkm: fl.append('showPortableKeysMore sets an OnCheckedChangeListener')
pin('portable-switch', fl)

# portable-words
def loop_over(b, call):
    """The body of `for (String x : <call>) {...}` in b, and x; or (None, None)."""
    m = re.search(r'for\(String(\w+):' + re.escape(call) + r'\)\{', b)
    if not m: return None, None
    e = match(b, m.end() - 1, '{', '}')
    return (None, None) if e < 0 else (b[m.end():e], m.group(1))
fl = []
if pks is None: fl.append('showPortableKeys not found')
else:
    if not pks.startswith('LinearLayoutll=menuScreen(PortableKeys.TITLE,null);'): fl.append('showPortableKeys is not menuScreen(PortableKeys.TITLE, null)')
    if not pks.endswith('finishMenuScreen(ll,this::showPassKeyPin);') or pks.count('finishMenuScreen(') != 1:
        fl.append('showPortableKeys does not end with finishMenuScreen(ll, this::showPassKeyPin)')
    if pks.count('lab.setText(PortableKeys.TITLE);') != 1: fl.append('the switch row is not labelled PortableKeys.TITLE')
    body, v = loop_over(pks, 'PortableKeys.atSwitch()')
    if body is None or pks.count('PortableKeys.atSwitch()') != 1: fl.append('showPortableKeys does not loop once over PortableKeys.atSwitch()')
    elif not re.search(r'(\w+)\.setText\(%s\);' % v, body) or 'll.addView(' not in body: fl.append('the atSwitch() loop does not draw each line on the screen')
    i = pks.find('.setText(PortableKeys.NOT_YET);')
    if i < 0 or pks.count('PortableKeys.NOT_YET') != 1: fl.append('NOT_YET is not drawn once')
    else:
        sp = span_of(pks, i)
        if not sp or sp[0] != '!PortableKeys.canTurnOn()': fl.append('NOT_YET is under if (%s), want !PortableKeys.canTurnOn()' % (sp[0] if sp else 'nothing'))
        else:
            blk = pks[sp[1]:sp[2] + 1]
            if 'setTextColor(MUTED);' not in blk or 'setTextSize(TypedValue.COMPLEX_UNIT_SP,13);' not in blk or 'll.addView(' not in blk:
                fl.append('NOT_YET is not a muted 13 sp line on the screen')
    m = re.search(r'(\w+)\.setText\(PortableKeys\.MORE_LINK\);', pks)
    if not m: fl.append('MORE_LINK is not drawn')
    elif pks.count('%s.setOnClickListener(v->showPortableKeysMore());' % m.group(1)) != 1: fl.append('MORE_LINK does not open showPortableKeysMore')
    elif span_of(pks, m.start()): fl.append('MORE_LINK is drawn under a condition')
    # NWP-20261228-18: the STATUS frame, the log tag and the two thread names are the only literals; the words shown
    # on the screen, the SET frame and the log lines are PortableKeys'.
    for t in re.findall(r'"(?:[^"\\]|\\.)*"', pks):
        if t not in (STATUS_LIT, '"NowhereChooser"', '"portable-keys-read"', '"portable-keys-set"'):
            fl.append('showPortableKeys holds the string literal %s (the words are PortableKeys\')' % t)
if pkm is None: fl.append('showPortableKeysMore not found')
else:
    if not pkm.startswith('LinearLayoutll=menuScreen(PortableKeys.TITLE,null);'): fl.append('showPortableKeysMore is not menuScreen(PortableKeys.TITLE, null)')
    if not pkm.endswith('finishMenuScreen(ll,this::showPortableKeys);') or pkm.count('finishMenuScreen(') != 1:
        fl.append('showPortableKeysMore does not end with finishMenuScreen(ll, this::showPortableKeys)')
    body, v = loop_over(pkm, 'PortableKeys.more()')
    if body is None: fl.append('showPortableKeysMore does not loop over PortableKeys.more()')
    elif not re.search(r'(\w+)\.setText\(%s\);' % v, body) or 'll.addView(' not in body: fl.append('the more() loop does not draw each line on the screen')
    if '"' in pkm: fl.append('showPortableKeysMore holds a string literal')
if code.count('showPortableKeysMore(') != 2: fl.append('showPortableKeysMore( appears %d times in ProfileActivity, want 2 (its declaration and More)' % code.count('showPortableKeysMore('))
pin('portable-words', fl)

# portable-daemon (NWP-20261228-18): STATUS and SET only through RelayCalls.untilNotBusy, 4 asks 2000 ms apart, off the
# UI thread, each followed by its one log line; More asks nothing.
fl = []
if pkm is None: fl.append('showPortableKeysMore not found')
else:
    for t in ('DaemonSocket', 'sendDaemon', 'roundTrip', 'newThread(', 'Executor', '.execute('):
        if t in pkm: fl.append('showPortableKeysMore holds %s' % t)
if pks is None: fl.append('showPortableKeys not found')
else:
    thr = bodies(pks, 'newThread'); ui = bodies(pks, 'runOnUiThread')
    for t in ('sendDaemon', 'roundTripLines', 'Executor', '.execute('):
        if t in pks: fl.append('showPortableKeys holds %s' % t)
    ask = re.compile(r'finalString(\w+)=RelayCalls\.untilNotBusy\(\(\)->DaemonSocket\.roundTrip\((' + re.escape(STATUS_LIT)
                     + r'|PortableKeys\.setFrame\((\w+)\)),DaemonReadCap\.LONG_MS\),4,(\w+)->\{try\{Thread\.sleep\(\4\);\}'
                     r'catch\(InterruptedException(\w+)\)\{Thread\.currentThread\(\)\.interrupt\(\);\}\},2000\);'
                     r'Log\.i\("NowhereChooser",PortableKeys\.(readLog|setLog)\(')
    asks = list(ask.finditer(pks)); st = se = 0
    for a in asks:
        if not inside(thr, a.start()) or inside(ui, a.start()): fl.append('a %s ask is not inside a new Thread, off the UI thread' % a.group(2)[:24])
        if a.group(2) == STATUS_LIT:
            st += 1
            if a.group(6) != 'readLog' or not pks[a.end():].startswith(a.group(1) + '));'): fl.append('a STATUS read is not logged by PortableKeys.readLog(<reply>)')
        else:
            se += 1
            if a.group(6) != 'setLog' or not pks[a.end():].startswith('%s,%s));' % (a.group(3), a.group(1))): fl.append('the SET is not logged by PortableKeys.setLog(<on>, <reply>)')
    if st != 2: fl.append('PORTABLE-KEYS-STATUS is asked through untilNotBusy %d times, want 2 (the read, the re-read after a set)' % st)
    if se != 1: fl.append('PortableKeys.setFrame is sent through untilNotBusy %d times, want 1' % se)
    for t, want in (('DaemonSocket.', st + se), ('roundTrip(', st + se), (STATUS_LIT, st), ('PortableKeys.setFrame(', se), ('untilNotBusy(', st + se)):
        if pks.count(t) != want: fl.append('showPortableKeys holds %s %d times, want %d (each inside one untilNotBusy ask)' % (t, pks.count(t), want))
pin('portable-daemon', fl)

bad = 0
for k in res:
    if res[k]:
        bad = 1
        print('--- FAIL: PIN %s: %s' % (k, '; '.join(res[k])))
    else: print('--- PASS: PIN %s' % k)
sys.exit(bad)
PYEOF

# suite <SettingsRows.java> <ProfileActivity.java> [SettingsValues.java] [PortableKeys.java] -> 0 pass, 1 a case or pin failed (only this may convict a mutant),
# 3 the cases did not compile or a check did not run. A cases compile failure does not stop the pins.
suite() {
  local sr="$1" pa="$2" sv="${3:-$SV}" pk="${4:-$PK}" d c p f
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser" "$d/out"
  if [ ! -f "$sv" ]; then
    echo "--- FAIL: CASE SettingsValues.java does not exist: $sv"; c=1
  elif [ -f "$sr" ]; then
    cp "$sr" "$d/src/com/nowhere/chooser/SettingsRows.java"
    cp "$sv" "$d/src/com/nowhere/chooser/SettingsValues.java"
    for f in GatePalette.java StandbySheets.java PopupSheet.java WipeChoice.java WipeOnSave.java ZoneSearch.java; do
      cp "$SRC/$f" "$d/src/com/nowhere/chooser/$f" || { rm -rf "$d"; return 3; }
    done
    # NWP-20261223-12: a tree without PortableKeys still compiles the cases; each K check then fails by name.
    if [ -f "$pk" ]; then cp "$pk" "$d/src/com/nowhere/chooser/PortableKeys.java"; else echo "--- FAIL: CASE PortableKeys.java does not exist: $pk"; fi
    cp "$CASES" "$d/src/com/nowhere/chooser/SettingsTabCases.java"
    if "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -nowarn -d "$d/out" "$d"/src/com/nowhere/chooser/*.java 2>&1; then
      "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.SettingsTabCases "$DOC"; c=$?
      [ "$c" -le 1 ] || c=3
    else
      echo "--- FAIL: COMPILE the cases did not compile"; c=3
    fi
  else
    echo "--- FAIL: CASE SettingsRows.java does not exist: $sr"; c=1
  fi
  python3 -I "$W/pins.py" "$pa" "$sv" "$DRAW"; p=$?
  [ "$p" -le 1 ] || p=3
  rm -rf "$d"
  [ -f "$pk" ] || [ "$c" -ne 0 ] || c=1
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
# mut <label> <sr|pa|pk> <convicting check, or - for the control that must survive> <perl-expr>
mut() {
  local label="$1" which="$2" want="$3" expr="$4" d orig m o rc s="$SR" p="$PA" k="$PK"
  d=$(mktemp -d -p "$W") || return 1
  case "$which" in
    sr) orig="$SR"; m="$d/SettingsRows.java"; s="$m" ;;
    pa) orig="$PA"; m="$d/ProfileActivity.java"; p="$m" ;;
    pk) orig="$PK"; m="$d/PortableKeys.java"; k="$m" ;;
    *) echo "  ERROR     $label -- unknown kind $which"; rm -rf "$d"; return 1 ;;
  esac
  if ! perl -0pe "$expr" "$orig" > "$m"; then echo "  ERROR     $label -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$m"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  o=$(suite "$s" "$p" "$SV" "$k" 2>&1); rc=$?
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
# P10: NWP-20261205-19 re-aimed it at the NWP-20261204-31 shape (the row under SettingsRows.calls alone).
mut "P10 the Calls row outside SettingsRows.calls (NWP-20261217-11)" pa "PIN settings-rules" \
  's/if \(SettingsRows\.calls\(st, offline, hasName\)\) \{(\n\s*labels\.add\("Calls"\);)/{ boolean callsAsked = SettingsRows.calls(st, offline, hasName);$1/' || fails=$((fails+1))
mut "P10b the Calls line counted before RELAY-STATUS answers (NWP-20261205-19)" pa "PIN I4 off-thread" \
  's/values\.add\(RelayCalls\.shows\(relayRows\) \? /values.add(true ? /' || fails=$((fails+1))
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
mut "P12 a This session shortcut opens Help" pa "PIN home-no-menu" \
  's/(head\.setText\(SessionTab\.CARD_TITLE\);)/$1\n        head.setOnClickListener(v -> showHelp());/' \
  || fails=$((fails+1))
mut "P13 the Storage shortcut opens Settings" pa "PIN home-no-menu" \
  's/SessionTab\.STORAGE_TITLE, "", \(\) -> showData\(\)\)/SessionTab.STORAGE_TITLE, "", () -> showSettings())/' \
  || fails=$((fails+1))
# NWP-20261220-13: the icons and second lines.
mut "M1 a row without its icon" pa "PIN I1 icons" \
  's/ icons\.add\(SettingsValues\.ICON_VPN\);//' || fails=$((fails+1))
mut "M2 the Security tint on the Preferences card" pa "PIN I2 tints" \
  's/settingsCard\(ll, "Preferences", labels, actions, icons, values, false\);/settingsCard(ll, "Preferences", labels, actions, icons, values, true);/' || fails=$((fails+1))
mut "M3 the SIM paragraph kept as well" pa "PIN I3 sim-line" \
  's/(settingsCard\(ll, "Preferences", labels, actions, icons, values, false\);\n)/$1        if (simLine != null) {\n            TextView note = new TextView(this);\n            note.setText(simLine);\n            ll.addView(note);\n        }\n/' || fails=$((fails+1))
mut "M4 a Checking line before the SE-STATUS answer" pa "PIN I4 off-thread" \
  's/(tieAt = icons\.size\(\); icons\.add\(SettingsValues\.ICON_TIE\); )values\.add\(null\);/${1}values.add("Checking…");/' || fails=$((fails+1))
# M5 a guard changed: convicted by test-security-throwaway-rows.sh's s2, read through its --check-only.
mut_s2() {
  local d m o rc
  d=$(mktemp -d -p "$W") || return 1; m="$d/ProfileActivity.java"
  perl -0pe 's/if \(SettingsRows\.standby\(st, offline, hasName\)\) \{ labels\.add\("Standby and auto-wipe"\);/if (SettingsRows.vpn(st, offline, hasName)) { labels.add("Standby and auto-wipe");/' "$PA" > "$m" \
    || { echo "  ERROR     M5 -- perl failed on the mutation"; rm -rf "$d"; return 1; }
  if cmp -s "$PA" "$m"; then echo "  INERT     M5 a guard changed -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  o=$(bash "$SECROWS" --check-only "$m" "$SR" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$rc" -eq 1 ] && [[ "$o" == *"FAIL s2:"* ]]; then echo "  convicted M5 a guard changed (by s2)"; return 0; fi
  echo "  SURVIVED  M5 a guard changed -- rc=$rc, not by s2:"; printf '%s\n' "$o"; return 1
}
mut_s2 || fails=$((fails+1))
# NWP-20261223-12: Portable app keys.
mut "Q1 the switch can be turned on before both editions ship" pk "CASE K2-held-off" \
  's/static final boolean BOTH_EDITIONS_SHIP = false;/static final boolean BOTH_EDITIONS_SHIP = true;/' || fails=$((fails+1))
# NWP-20261228-18: Q2, Q5 and Q7 re-pointed at the members that replaced checkedAtDraw and the no-daemon page.
mut "Q2 the switch drawn on for a stored OFF" pk "CASE K2-checked-at" \
  's/return Boolean\.TRUE\.equals\(stored\);/return stored != null;/' || fails=$((fails+1))
mut "Q3 a risk line dropped from the switch" pk "CASE K3-at-switch" \
  's/return new String\[\]\{WHAT, RISK_PASSPHRASE, RISK_SOFTWARE, HARDWARE_APPS, RECOMMEND\};/return new String[]{WHAT, RISK_PASSPHRASE, HARDWARE_APPS, RECOMMEND};/' || fails=$((fails+1))
mut "Q4 the security key required" pk "CASE K4-recommend-not-required" \
  's/"We recommend a security key\. You can turn this on without one\."/"We recommend a security key. You need one to turn this on."/' || fails=$((fails+1))
mut "Q5 the switch drawn enabled before the read" pa "PIN portable-switch" \
  's/sw\.setChecked\(false\);\n(\s*)sw\.setEnabled\(false\);/sw.setChecked(false);\n${1}sw.setEnabled(true);/' || fails=$((fails+1))
mut "Q6 the row without its guard" pa "PIN portable-row" \
  's/if \(SettingsRows\.portableKeys\(st, offline, hasName\)\) \{ labels\.add\("Portable app keys"\);/{ labels.add("Portable app keys");/' || fails=$((fails+1))
mut "Q7 the STATUS read on the UI thread" pa "PIN portable-daemon" \
  's/\n        new Thread\(\(\) -> \{(\n            final String reply = RelayCalls\.untilNotBusy\(.*?\n        \}), "portable-keys-read"\)\.start\(\);/\n        {$1/s' || fails=$((fails+1))
mut "Q8 enabledAt ignores the gate" pk "CASE K2-enabled-at" \
  's/return stored != null && \(canTurnOn\(\) \|\| stored\);/return stored != null;/' || fails=$((fails+1))
mut "Q9 a BUSY status read as OFF" pk "CASE K2-stored" \
  's/if \("OFF"\.equals\(statusReply\) \|\| "NONE"\.equals\(statusReply\)\)/if ("OFF".equals(statusReply) || "NONE".equals(statusReply) || "BUSY".equals(statusReply))/' || fails=$((fails+1))
mut "Q10 the listener attached before the read" pa "PIN portable-switch" \
  's/(\n(\s*)new Thread\(\(\) -> \{\n\s*final String reply = RelayCalls\.untilNotBusy\()/\n${2}sw.setOnCheckedChangeListener(onChange[0]);$1/' || fails=$((fails+1))
mut "Q11 the SET sent without untilNotBusy" pa "PIN portable-daemon" \
  's/RelayCalls\.untilNotBusy\(\n\s*\(\) -> (DaemonSocket\.roundTrip\(PortableKeys\.setFrame\(on\), DaemonReadCap\.LONG_MS\)), 4, ms -> \{\n.*?\n\s*\}, 2000\);/$1;/s' || fails=$((fails+1))
mut "Q12 afterSet treats ERR-NEEDKEY as OK" pk "CASE K2-after-set" \
  's/if \("OK"\.equals\(reply\)\) return null;/if ("OK".equals(reply) || "ERR-NEEDKEY".equals(reply)) return null;/' || fails=$((fails+1))
mut "Q13 BOTH_EDITIONS_SHIP true, so canTurnOn opens" pk "CASE K2-held-off" \
  's/(static boolean canTurnOn\(\) \{\n\s*return )BOTH_EDITIONS_SHIP;/${1}true;/' || fails=$((fails+1))
mut "C1 a comment-only edit (control)" pa - \
  's/(private void showSettings\(\) \{\n)/$1        \/\/ a comment that changes nothing; showSecurity(); "Delete this profile"\n/' || fails=$((fails+1))
if [ "$fails" -ne 0 ]; then echo "FAILED: $fails mutant(s) not convicted"; exit 1; fi
echo "PASS: every mutant convicted, the control survived"
