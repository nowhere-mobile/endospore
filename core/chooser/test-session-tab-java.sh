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
#     NWP-20261220-12, the "This session" card: P-card its rows in order, each only on its destination's rule
#     P-google no Google row below 1 account  P-throw a throwaway has none of the card's shortcuts
#     V-storage V-google V-sim V-tie V-standby the value lines, and no line for a failed read
#     V-term Storage's term: a pending purchase, a moving plan, no grant and a failed read are never "free tier"
#     NWP-20270101-16, the Storage read's log line: V-read readClass's five classes  V-log storageReadLog's exact line
#     V-nodigit a reply with bytes, covered or dates gives a class, so the line holds no digit but the duration's
#   pins (showConfirm, addUpdateCard, addPrivacyLevelCard and every session* helper, comments stripped):
#     N1 SessionTab.parts drives the card            N2 Lock and Log off share one horizontal row, weight 1 each
#     N3 Back up runs showYourData() before doBackup() N4 no "Done"
#     N5 no 0xFF literal and no Color.parseColor      N6 "Sign out & install" still calls confirmSignOutAndInstall(local)
#     N7 a throwaway: Save to your store < its note < "Log off…"
#     N8 the labels: Lock, Log off, Log off…, Save to your store, Back up, and their actions
#     N9 what stays: the two card calls, confirmView, the busy line, the Your data tap, the failed read's error line
#     N10 the save text wraps: its own height (WRAP), at least 48dp, never Back up's height (MATCH)
#     P-card each shortcut is drawn only in its own case, in the card's order, and opens its screen
#     P-save the SAVE_ROW block is byte for byte origin/main's (NWP-20261213-02), apart from its parent card
#     P-sim the SIM line copies only labels out of RELAY-STATUS, never an ICCID, and reads it only for an owned SIM
#     P-nolink showConfirm and the session* helpers open neither Report an issue nor Help
#     P-busy a value that does not land (a failed read, a Session tab no longer shown) clears the busy line's
#            spinner before it hides the second line; sessionPlanTerm is SessionTab.planTerm (V-term)
#     NWP-20270101-16, sessionStorageRow: S-a the read thread starts only under !storageReading
#     S-b storageReading is set before the thread and cleared in a finally of the UI-thread completion
#     S-c the answer paints storageVal (the current draw's view), never the view of the draw that started the read
#     S-d the last line (storageLast) is drawn without a spinner  S-e the thread logs SessionTab.storageReadLog once
#     S-f GET-BILLING, GET-USAGE and GET-ENTITLEMENT go through sendDaemonReply, so each read's class is known
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK.
#
#   bash test-session-tab-java.sh            # the cases and the pins
#   bash test-session-tab-java.sh --mutate   # ... plus broken copies that must each FAIL through the named check
# SESSION_TAB=<file> / GATE_PALETTE=<file> / PROFILE_ACTIVITY=<file> point the suite at other copies.
# The files it reads, by name (ci/mutate-gate.sh matches them): SessionTab.java GatePalette.java ProfileActivity.java
# SessionTabCases.java PresetPicker.java ProfilePresets.java WipeChoice.java WipeOnSave.java SettingsText.java
# SaveStatusLine.java ProfileTabs.java GoogleSignOut.java SettingsRows.java StandbySheets.java PopupSheet.java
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
raw = open(sys.argv[1], encoding='utf-8').read()
fails = 0

def ok(tag, cond, what):
    global fails
    print(('  ok    ' if cond else '  FAIL  ') + tag + ' ' + what)
    if not cond: fails += 1

def count(tag, text, want, n=1):
    ok(tag, text.count(want) == n, want + ' (%d, want %d)' % (text.count(want), n))

ok('N1', home != '', 'control: showConfirm is found')
count('N1', home, 'final SessionTab.Part[] parts = SessionTab.parts(sessionType, offline, us.avail, offers);')
count('N1', home, 'for (SessionTab.Part part : parts) {')
count('N1', home, 'switch (part) {')
for c in ('OFFLINE_NOTE', 'SAVE_ROW', 'SAVE_TO_STORE', 'SAVE_NOTE', 'LOG_OFF_MORE', 'LOCK', 'LOG_OFF', 'LOG_OFF_ALONE',
          'STORAGE', 'GOOGLE', 'SIM', 'PRIVACY', 'STANDBY'):
    count('N1', home, 'case %s:' % c)

count('N2', home, 'actions.setOrientation(LinearLayout.HORIZONTAL);')
count('N2', home, 'actions.addView(sessionButton("Lock", true, () -> doColdLock()),')
count('N2', home, 'actions.addView(sessionButton("Log off", false, () -> logoffTapped()), olp);')
count('N2', home, 'new LinearLayout.LayoutParams(0, dp(ProfileHomeFit.BUTTON), 1f)', 2)
count('N2', home, 'olp.leftMargin = dp(10);')
ok('N2', 0 <= home.find('case LOCK:') < home.find('case LOG_OFF: {')
   and 'VERTICAL' not in home[home.find('case LOCK:'):home.find('case STORAGE:')],
   'no vertical layout between case LOCK and the switch default')

count('N3', home, 'sessionSaveRow(shortcuts, () -> { showYourData(); doBackup(); });')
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
count('N8', home, 'sessionButton("Log off", false, () -> logoffTapped())')
count('N8', home, '() -> logoffTapped()', 2)
count('N8', home, '() -> doLogoff()', 0)
ok('N8', home.find('case LOG_OFF_MORE:') < home.find('case LOG_OFF_ALONE:') < home.find('"Log off…" : "Log off"'),
   'case LOG_OFF_MORE and case LOG_OFF_ALONE share the full-width button')
count('N8', helpers.get('sessionSaveRow', ''), 'backUpLink.setText("Back up");')
ok('N8', 'Lock — keep' not in s and '"Log off " + name' not in s, 'no old label: "Lock — keep…" or "Log off " + name')

count('N9', home, 'if (us.avail) addUpdateCard(ll, us, local);')
count('N9', home, 'addPrivacyLevelCard(ll)', 0)
count('N9', home, 'addPrivacyLevelCard(shortcuts);')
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

# --- NWP-20261220-12: the "This session" card ---
def case_body(c):
    i = home.find('case %s:' % c)
    if i < 0: return ''
    j = home.find('break;', i)
    return home[i:j]
order = ['SAVE_ROW', 'STORAGE', 'GOOGLE', 'SIM', 'PRIVACY', 'STANDBY']
pos = [home.find('case %s:' % c) for c in order]
ok('P-card', all(x >= 0 for x in pos) and pos == sorted(pos), 'the cases in the card order %s (%s)' % (order, pos))
count('P-card', home, 'if (shortcuts == null && SessionTab.inCard(part)) shortcuts = sessionShortcutsCard(ll);')
calls = {'STORAGE': 'sessionStorageRow(shortcuts);',
         'GOOGLE': 'sessionShortcut(shortcuts, SessionTab.GOOGLE_TITLE, SessionTab.googleLine(offers.googleCount),',
         'SIM': 'sessionSimRow(shortcuts, simCase);',
         'PRIVACY': 'addPrivacyLevelCard(shortcuts);',
         'STANDBY': 'sessionStandbyRow(shortcuts, SettingsRows.tie(sessionType, offline, name != null));'}
for c, call in sorted(calls.items()):
    count('P-card', home, call)
    ok('P-card', call in case_body(c), '%s is drawn inside case %s only' % (call.split('(')[0], c))
ok('P-card', '() -> showGoogleAccounts()' in case_body('GOOGLE'), 'Google account opens showGoogleAccounts')
count('P-card', helpers.get('sessionStorageRow', ''), 'sessionShortcut(card, SessionTab.STORAGE_TITLE, "", () -> showData());')
count('P-card', helpers.get('sessionSimRow', ''), '() -> showNetPrefs()')
count('P-card', helpers.get('sessionStandbyRow', ''), '() -> showStandbyWipe()')
count('P-card', helpers.get('sessionShortcutsCard', ''), 'head.setText(SessionTab.CARD_TITLE);')
count('P-card', helpers.get('sessionShortcutsCard', ''), 'LinearLayout card = sessionCard(parent);')
ok('P-card', 0 <= home.find('case STANDBY:') < home.find('if (us.avail) addUpdateCard(ll, us, local);'),
   'the Update card follows the This session card')

SAVE_MAIN = r'''                case SAVE_ROW: {
                    // NWP-20260901-28 (#145 S4): the stored session's save status, read off-thread (SEAL-DELTA's RAM
                    // half is instant), and the door to the screen that explains it. NWP-20261213-02: it is its own row
                    // now, with Back up; a read that fails says so instead of leaving the busy line up.
                    LinearLayout saveRow = sessionSaveRow(card, () -> { showYourData(); doBackup(); });
                    final android.view.View dot = saveRow.getChildAt(0);
                    final TextView stv = (TextView) saveRow.getChildAt(1);
                    StatusLine.busy(stv, "Checking what's saved…");
                    stv.setOnClickListener(v -> showYourData());
                    new Thread(() -> {
                        try {
                            String[] lr = daemonLenReply("SEAL-DELTA\n", 8000);
                            if (lr == null || lr[1] == null || lr[1].isEmpty()) {
                                sessionSaveUnknown(dot, stv);
                                return;
                            }
                            org.json.JSONObject o = new org.json.JSONObject(lr[1]);
                            if (!"stored".equals(o.optString("session"))) { sessionSaveUnknown(dot, stv); return; }
                            final long lastOK = o.optLong("lastOK", 0);
                            final String run = o.optString("run", "");
                            // NWP-20261104-09 (Q058): the last attempt's verdict is part of the line, and a failed save
                            // is soft red. NWP-20261220-06: a failed save whose cause is "server" (a gateway 5xx)
                            // says the server refused it; with no cause the line is what it was before.
                            final String verdict = SaveStatusLine.verdictOf(o.optString("verdict", ""),
                                    o.optString("cause", ""));
                            final String line = SaveStatusLine.text(run, lastOK > 0 ? fmtAgo(lastOK) : null, verdict);
                            final boolean err = run.isEmpty() && SaveStatusLine.isError(verdict);
                            final String saved = SessionTab.saveText(line);
                            runOnUiThread(() -> {
                                sessionDot(dot, err);
                                if (err) StatusLine.error(stv, saved); else stv.setText(saved);
                            });
                        } catch (Throwable t) {
                            sessionSaveUnknown(dot, stv);
                        }
                    }).start();
                    break;
                }
'''
END = '                    break;\n                }\n'
i = raw.find('                case SAVE_ROW: {')
j = raw.find(END, i) if i >= 0 else -1
got = raw[i:j + len(END)] if j >= 0 else ''
want = SAVE_MAIN.replace('sessionSaveRow(card, ', 'sessionSaveRow(shortcuts, ', 1)
ok('P-save', want != SAVE_MAIN and got in (SAVE_MAIN, want), "the SAVE_ROW block is origin/main's, its parent card apart")

sim = helpers.get('sessionSimRow', '')
ok('P-sim', sim != '', 'control: sessionSimRow is found')
for name, text in [('showConfirm', home)] + sorted(helpers.items()):
    ok('P-sim', '.iccid' not in text, name + ' reads no ICCID')
count('P-sim', sim, 'for (int i = 0; i < labels.length; i++) labels[i] = rows.get(i).label;')
# NWP-20261227-05: the read is asked again while it answers BUSY (RelayCalls.untilNotBusy) and the whole last reply is
# parsed after it, so the read and the parse are counted apart.
count('P-sim', sim, 'java.util.List<String> got = DaemonSocket.roundTripLines("RELAY-STATUS\\n", DaemonReadCap.LONG_MS);')
count('P-sim', sim, 'final java.util.List<RelayCalls.Row> rows = RelayCalls.parse(last.get());')
ok('P-sim', 0 <= sim.find('if (!c.ownsAny) return;') < sim.find('RELAY-STATUS'), 'RELAY-STATUS only for an owned SIM')
count('P-sim', sim, 'if (sessionLive(val)) sessionValue(val, line);')

ok('P-nolink', 'sessionShortcutsCard' in helpers, 'control: the This session card (sessionShortcutsCard) is found')
for name, text in [('showConfirm', home)] + sorted(helpers.items()):
    ok('P-nolink', 'showReportIssue' not in text and 'showHelp' not in text, name + ' opens neither Report an issue nor Help')
val = helpers.get('sessionValue', '')
ok('P-busy', val != '', 'control: sessionValue is found')
vi = val.find('if (value == null) {')
ok('P-busy', 0 <= vi < val.find('val.setText("");', vi) < val.find('val.setVisibility(android.view.View.GONE);', vi),
   'a null value clears the text (and the spinner with it) before it hides the line')
stor = helpers.get('sessionStorageRow', '')
count('P-busy', stor, 'StatusLine.busy(val, "Checking your plan…");')
count('P-busy', stor, 'if (now != null) sessionValue(now, sessionLive(now) ? storageLast : null);')
count('P-busy', stor, 'if (val != now) sessionValue(val, null);')
count('P-busy', stor, 'runOnUiThread(', 1)
count('P-busy', body(s, 'private static String sessionPlanTerm('),
      'return SessionTab.planTerm(billReply, entitled, System.currentTimeMillis() / 1000L);')

# --- NWP-20270101-16: one plan read at a time, its answer on the current draw, the last line kept, a log line ---
def flat(t):
    return re.sub(r'\s+', ' ', t)
ok('S-a', stor != '', 'control: sessionStorageRow is found')
gi = stor.find('if (!storageReading) {')
guard = body_at(stor, gi) if gi >= 0 else ''
count('S-a', stor, 'if (!storageReading) {')
count('S-a', stor, 'new Thread(', 1)
ok('S-a', 'new Thread(' in guard, 'the read thread starts only under if (!storageReading)')
count('S-b', stor, 'storageReading = true;')
count('S-b', stor, 'storageReading = false;')
ok('S-b', 0 <= guard.find('storageReading = true;') < guard.find('new Thread('),
   'storageReading = true is set before the thread starts')
ui = stor.find('runOnUiThread(() -> {')
uib = body_at(stor, ui) if ui >= 0 else ''
fi = uib.find('} finally {')
ok('S-b', fi >= 0 and 'storageReading = false;' in body_at(uib, fi + 2),
   'storageReading = false is in a finally inside the UI-thread completion')
tf = stor.find('} finally {')
ok('S-b', 0 <= tf < ui and stor.find('runOnUiThread(', tf) == ui,
   'the UI-thread completion is posted from the thread\'s finally')
count('S-c', stor, 'storageVal = val;')
count('S-c', uib, 'final TextView now = storageVal;')
ok('S-c', 'sessionValue(val, sessionLive' not in uib and 'sessionValue(val, shown' not in uib
   and 'sessionValue(val, storageLast' not in uib, 'the answer never paints the starting draw\'s view')
ok('S-c', 0 <= stor.find('storageVal = val;') < gi, 'each draw sets storageVal before the read guard')
fs = flat(stor)
count('S-d', fs, 'if (storageLast != null) sessionValue(val, storageLast); else StatusLine.busy(val, "Checking your plan…");')
count('S-d', stor, 'StatusLine.busy(', 1)
count('S-d', uib, 'if (shown != null) storageLast = shown;')
count('S-d', stor, 'storageLast =', 1)
count('S-e', stor, 'SessionTab.storageReadLog(', 1)
count('S-e', fs, 'Log.i("NowhereChooser", SessionTab.storageReadLog(bc, uc, ec, android.os.SystemClock.elapsedRealtime() - t0));')
ok('S-e', 0 <= tf < stor.find('SessionTab.storageReadLog(') < ui, 'the log line is written from the thread, before the UI post')
ok('S-e', re.search(r'storageReadLog\([^;]*\.text', stor) is None, 'no reply text reaches the log line')
count('S-f', stor, 'sendDaemonReply("GET-BILLING\\n")')
count('S-f', stor, 'sendDaemonReply("GET-USAGE\\n")')
count('S-f', stor, 'sendDaemonReply("GET-ENTITLEMENT\\n")')
count('S-f', stor, 'sendDaemon(', 0)
for k, v in (('bc', 'b'), ('uc', 'u'), ('ec', 'e')):
    count('S-f', stor, '%s = SessionTab.readClass(%s.text, %s.timedOut, %s.unreachable);' % (k, v, v, v))
sys.exit(1 if fails else 0)
PY

# cases <SessionTab.java> <GatePalette.java> -> 0 pass, 1 a case failed or SessionTab is missing, 3 no compile.
cases() {
  local st="$1" gp="$2" d f rc
  if [ ! -f "$st" ]; then
    echo "  FAIL  I1 G1 T1 P1 P2 P3 P4 P5 P6 P7 P-card P-google P-throw V-storage V-google V-sim V-tie V-standby" \
         "V-term SessionTab.java does not exist: $st"
    return 1
  fi
  d=$(mktemp -d -p "$W") || return 3
  for f in PresetPicker ProfilePresets WipeChoice WipeOnSave SettingsText SaveStatusLine ProfileTabs GoogleSignOut \
           SettingsRows StandbySheets PopupSheet; do cp "$SRC/$f.java" "$d/"; done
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
mutant "Z6 Back up calls doBackup() alone" N3 pa 's/sessionSaveRow\(shortcuts, \(\) -> \{ showYourData\(\); doBackup\(\); \}\);/sessionSaveRow(shortcuts, () -> doBackup());/'
mutant "Z7 Done back"                      N4 pa 's/(\n        android\.widget\.ScrollView sc = new android\.widget\.ScrollView\(this\);)/\n        TextView done = new TextView(this);\n        done.setText("Done");\n        done.setOnClickListener(v -> finish());\n        ll.addView(done, new LinearLayout.LayoutParams(MATCH, WRAP));$1/'
mutant "Z8 a colour literal in sessionSaveRow" N5 pa 's/rbg\.setColor\(p\.bg\);/rbg.setColor(0xFF0B0F14);/'
mutant "Z9 Lock and Log off stacked"       N2 pa 's/actions\.setOrientation\(LinearLayout\.HORIZONTAL\);/actions.setOrientation(LinearLayout.VERTICAL);/'
mutant "Z10 LIGHT cardLn 0xFF1E2731"       R1 gp 's/cardLn     = light \? 0xFFD0D7DE :/cardLn     = light ? 0xFF1E2731 :/'
mutant "Z11 save text clipped to Back up"   N10 pa 's/LinearLayout\.LayoutParams slp = new LinearLayout\.LayoutParams\(0, WRAP, 1f\);/LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(0, MATCH, 1f);/'
mutant "Z12 Session headings in the system face" N11 pa 's/return GateFonts\.heading\(this, w\);/return android.graphics.Typeface.create(android.graphics.Typeface.SANS_SERIF, w, false);/'
mutant "Z13 Session body in the system face"  N11 pa 's/return GateFonts\.body\(this, w\);/return android.graphics.Typeface.create(android.graphics.Typeface.SANS_SERIF, w, false);/'
mutant "M1 SIM drawn without a SIM case"     P-card st 's/ && o\.simCase\) out\[n\+\+\] = Part\.SIM;/) out[n++] = Part.SIM;/'
mutant "M2 Google and SIM swapped"          P-card st 's/(\n        if \(GoogleSignOut\.offered[^\n]*)(\n        if \(SettingsRows\.net[^\n]*)/$2$1/'
mutant "M3 Google shown at 0 accounts"      P-google st 's/o\.googleCount >= 1/o.googleCount >= 0/'
mutant "M4 the SIM line names an ICCID"     P-sim pa 's/labels\[i\] = rows\.get\(i\)\.label;/labels[i] = rows.get(i).iccid;/'
mutant "M5 the throwaway rule dropped"      P-throw st 's/if \(SettingsRows\.standby\(sessionType, offline, o\.hasName\)\)/if (true)/'
mutant "M6 a colour literal in a shortcut"  N5 pa 's/sbg\.setColor\(p\.bg\);/sbg.setColor(0xFF0B0F14);/'
mutant "M7 a shortcut drawn outside its case" P-card pa 's/(\n                case SIM:\n                    sessionSimRow\(shortcuts, simCase\);)/\n                case PRIVACY: sessionSimRow(shortcuts, simCase);$1/'
mutant "M8 the save row rewritten"          P-save pa 's/daemonLenReply\("SEAL-DELTA\\n", 8000\)/daemonLenReply("SEAL-DELTA\\n", 4000)/'
mutant "M9 the Session tab opens Help"      P-nolink pa 's/(head\.setText\(SessionTab\.CARD_TITLE\);)/$1\n        head.setOnClickListener(v -> showHelp());/'
mutant "M10 a failed value keeps the spinner" P-busy pa 's/(if \(value == null\) \{\n(?:\s*\/\/[^\n]*\n)*)\s*val\.setText\(""\);\n/$1/'
mutant "M11 a stale Storage read left busy" P-busy pa 's/if \(now != null\) sessionValue\(now, sessionLive\(now\) \? storageLast : null\);/if (now != null \&\& sessionLive(now)) sessionValue(now, storageLast);/'
mutant "M15 the starting draw left busy"   P-busy pa 's/\n\s*if \(val != now\) sessionValue\(val, null\);//'
mutant "S1 the read guard removed"         S-a pa 's/if \(!storageReading\) \{/if (true) {/'
mutant "S2 storageReading never cleared"   S-b pa 's/(\} finally \{\n\s*)storageReading = false;/$1;/'
mutant "S3 the answer on the starting view" S-c pa 's/final TextView now = storageVal;/final TextView now = val;/'
mutant "S4 the last line under a spinner"  S-d pa 's/if \(storageLast != null\) sessionValue\(val, storageLast\);/if (storageLast != null) StatusLine.busy(val, storageLast);/'
mutant "S5 the read logged from the UI post" S-e pa 's/(\n\s*)(Log\.i\("NowhereChooser", SessionTab\.storageReadLog\(bc, uc, ec,\n\s*android\.os\.SystemClock\.elapsedRealtime\(\) - t0\)\);)(.*?runOnUiThread\(\(\) -> \{)/$3$1$2/s'
mutant "S6 billing uses sendDaemon"        S-f pa 's/final DaemonReply b = sendDaemonReply\("GET-BILLING\\n"\);\n(\s*)bc = [^\n]*\n(\s*)final String billReply = b\.text;/final String billReply = sendDaemon("GET-BILLING\\n").trim();/'
mutant "S7 entitlement uses sendDaemon"    S-f pa 's/final DaemonReply e = sendDaemonReply\("GET-ENTITLEMENT\\n"\);\n(\s*)ec = [^\n]*\n(\s*)final String entReply = e\.text;/final String entReply = sendDaemon("GET-ENTITLEMENT\\n").trim();/'
mutant "S8 readClass gives the raw reply"  "V-read V-nodigit" st 's/if \(t\.split\("\\\\s\+", 2\)\[0\]\.startsWith\("ERR"\)\) return "err";\n(\s*)return "ok";/if (t.split("\\\\s+", 2)[0].startsWith("ERR")) return "err";\n$1return t;/'
mutant "S9 a class outside the five logged" V-log st 's/return "ok"\.equals\(c\) \|\| /return c != null || "ok".equals(c) || /'
mutant "M12 free tier before the wallet"   V-term st 's/(static String planTerm\(String billReply, long entitled, long nowSec\) \{\n)/$1        if (entitled == 0) return "free tier";\n/'
mutant "M13 a pending purchase unstated"   V-term st 's/return pending > 0 \? "starting shortly" : null;/return null;/'
mutant "M14 an unconfirmed term stated"    V-term st 's/if \(through < nowEp \|\| entitled <= 0\) return null;/if (through < nowEp) return null;/'
mutant "control: a comment edit"           "" st 's/One element of the Session tab, in screen order\./One part of the Session tab, in screen order./'

if [ "$mutfails" -ne 0 ]; then echo "FAIL: $mutfails mutant(s) not convicted" >&2; exit 1; fi
echo "PASS (with --mutate)"
