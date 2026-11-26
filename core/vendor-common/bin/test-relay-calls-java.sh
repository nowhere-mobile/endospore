#!/usr/bin/env bash
# test-relay-calls-java.sh [--mutate] -- the Profile app's Settings > Calls screen, the call relay's profile switch,
# run under javac (NWP-20261217-11).
#
# WHY THIS IS COMMITTED. docs/call-relay.md 6.2a gives each profile one switch per SIM it owns, in the vault, roaming,
# default off, shown in Profile > Calls only while the profile is signed in on the phone that holds the SIM. The agent
# verbs are NWP-20261214-02's (core/agent/relay_pair.go): RELAY-STATUS lists the SIMs ("OK", then
# "<iccid> on|off <label_b64>"), RELAY-PAIR turns one on (its endpoint line EMPTY until the relay app's push
# registration exists), RELAY-OFF turns one off. All three block, so none may run on the UI thread.
#
# The CASES compile RelayCalls.java and SettingsRows.java unchanged with core/chooser/tests/relay-calls/
# RelayCallsCases.java:
#   CASE R1-*  an OK reply with two SIMs gives two rows with their states and labels
#   CASE R2-*  OFF, BUSY, DENIED, ERR-NOTSTORED, ERR, "", null ... give no rows and shows() false
#   CASE R3-*  a two-field (old) line, a state "maybe", an empty state and a four-field line are skipped
#   CASE R4-*  "-" and an undecodable label give a row with a null label
#   CASE R5-*  toggled: OK and OK UNCHANGED are DONE
#   CASE R6-*  toggled: ERR-NOTOWNER, ERR-OFF, BUSY, ERR, "", null ... are REVERT
#   CASE R7-* / R8-*  SettingsRows.calls is false for LOCAL, offline, unknown and no name; true for stored online
# The PINS (comments stripped, string literals kept) hold the wiring in ProfileActivity:
#   PIN calls-row     showSettings adds "Calls" once, inside if (RelayCalls.shows(relayRows)) inside
#                     if (SettingsRows.calls(st, offline, hasName)), as the last Preferences row; it opens showRelayCalls
#   PIN background    every "RELAY-STATUS\n", "RELAY-PAIR\n" and "RELAY-OFF\n" frame sits inside a new Thread(() -> {..})
#                     body, and each RELAY-STATUS read is RelayCalls.parse(DaemonSocket.roundTripLines(.., LONG_MS))
#   PIN endpoint      the one RELAY-PAIR frame is "RELAY-PAIR\n" + r.iccid + "\n\n": an empty endpoint line
#   PIN revert        a REVERT answer puts the switch back without its listener, shows the failure line and re-reads
#                     RELAY-STATUS; the failure sentence is an existing one, reused verbatim
#   PIN screen        the Calls screen's title, the switch's words, the "SIM" fallback, its Back to Settings, the
#                     switch set before its listener, and no log line naming a SIM, a label or a row
# Every case and pin fails against the tree before this slice (no RelayCalls, no calls rule, no Calls screen).
#
# What it does NOT prove: the screen on a handset (the chooser cannot be compiled off the build host). The merger turns
# the switch on in Settings > Calls on lynx and reads RELAY-STATUS back.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-relay-calls-java.sh            # the cases and the pins
#   bash test-relay-calls-java.sh --mutate   # ... plus broken copies that must each FAIL by their named check
# RELAY_CALLS=<file> / SETTINGS_ROWS=<file> / PROFILE_ACTIVITY=<file> point the suite at other copies.
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
RC="${RELAY_CALLS:-$SRC/RelayCalls.java}"
SR="${SETTINGS_ROWS:-$SRC/SettingsRows.java}"
PA="${PROFILE_ACTIVITY:-$SRC/ProfileActivity.java}"
CASES="$root/core/chooser/tests/relay-calls/RelayCallsCases.java"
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

def norm(s):
    """Whitespace out, outside string literals only."""
    out = []; i = 0
    while i < len(s):
        if s[i] in '"\'':
            e = lit_end(s, i); out.append(s[i:e]); i = e
        elif s[i].isspace(): i += 1
        else: out.append(s[i]); i += 1
    return ''.join(out)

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
        else: e = nb.find(';', k)
        if e > 0: res.append((nb[po+1:pc], k, e))
    return res

def guards(nb, i):
    """The conditions of every if span holding i, innermost first."""
    g = [s for s in ifs(nb) if s[1] <= i <= s[2]]
    return [s[0] for s in sorted(g, key=lambda s: s[2] - s[1])]

def threads(nb):
    """(start, end) of every `new Thread(() -> { ... }` lambda body in normalised text."""
    res = []
    for m in re.finditer(r'newThread\(\(\)->\{', nb):
        o = m.end() - 1; e = match(nb, o, '{', '}')
        if e > 0: res.append((o, e))
    return res

code = strip(open(sys.argv[1], encoding='utf-8').read())
nb = norm(code)
res = {}
def pin(name, fl): res[name] = fl

settings = method(code, 'showSettings')
calls = method(code, 'showRelayCalls')
row = method(code, 'relayCallsRow')
probe = method(code, 'probeRelayCalls')
reread = method(code, 'rereadRelayCalls')

# calls-row
fl = []
if settings is None: fl.append('showSettings not found')
else:
    t = 'labels.add("Calls");actions.add(()->showRelayCalls(relayRows,null));'
    i = settings.find(t)
    if i < 0 or settings.count('labels.add("Calls");') != 1: fl.append('showSettings does not add the Calls row -> showRelayCalls(relayRows, null) once')
    else:
        g = guards(settings, i)
        if not g or g[0] != 'RelayCalls.shows(relayRows)': fl.append('the Calls row is under if (%s), want RelayCalls.shows(relayRows)' % (g[0] if g else None))
        if 'SettingsRows.calls(st,offline,hasName)' not in g[1:]: fl.append('the Calls row is not inside if (SettingsRows.calls(st, offline, hasName)): %s' % g)
        mob = settings.find('labels.add("Mobile data, hotspot, location");')
        pref = settings.find('sectionCard(ll,"Preferences",')
        if not 0 <= mob < i < pref: fl.append('Calls is not the last Preferences row (net %d, Calls %d, card %d)' % (mob, i, pref))
        p = settings.find('probeRelayCalls(relayGenNow);')
        if p < 0 or 'SettingsRows.calls(st,offline,hasName)' not in guards(settings, p): fl.append('showSettings does not probe under SettingsRows.calls')
    if settings.count('SettingsRows.calls(st,offline,hasName)') != 1: fl.append('showSettings does not consult SettingsRows.calls once')
if probe is None: fl.append('probeRelayCalls not found')
else:
    for t in ('if(!RelayCalls.shows(rows))return;',
              'if(gen!=relayGen||shownTab!=ProfileTabs.Tab.SETTINGS||loggingOff||isFinishing()||isDestroyed())return;',
              'relayRowsCache=rows;showSettings();'):
        if t not in probe: fl.append('probeRelayCalls lacks %s' % t)
pin('calls-row', fl)

# background
fl = []
spans = threads(nb)
for frame in ('"RELAY-STATUS\\n"', '"RELAY-PAIR\\n"', '"RELAY-OFF\\n"'):
    idx = [m.start() for m in re.finditer(re.escape(frame), nb)]
    if not idx: fl.append('no %s frame' % frame)
    for i in idx:
        if not any(o < i < e for o, e in spans): fl.append('a %s frame at %d is not inside a new Thread body' % (frame, i))
st = '"RELAY-STATUS\\n"'
if nb.count(st) != nb.count('RelayCalls.parse(DaemonSocket.roundTripLines("RELAY-STATUS\\n",DaemonReadCap.LONG_MS))'):
    fl.append('a RELAY-STATUS read is not RelayCalls.parse(DaemonSocket.roundTripLines(.., DaemonReadCap.LONG_MS))')
pin('background', fl)

# endpoint
fl = []
if nb.count('"RELAY-PAIR\\n"') != 1: fl.append('%d RELAY-PAIR frames, want 1' % nb.count('"RELAY-PAIR\\n"'))
if nb.count('"RELAY-PAIR\\n"+r.iccid+"\\n\\n"') != 1: fl.append('the RELAY-PAIR frame is not "RELAY-PAIR\\n" + r.iccid + "\\n\\n" (an empty endpoint line)')
if nb.count('"RELAY-OFF\\n"+r.iccid+"\\n"') != 1: fl.append('the RELAY-OFF frame is not "RELAY-OFF\\n" + r.iccid + "\\n"')
pin('endpoint', fl)

# revert
fl = []
SENT = '"Couldn\'t check this right now. Go back and try again."'
if 'privatestaticfinalStringRELAY_FAILED=%s;' % SENT not in nb: fl.append('RELAY_FAILED is not the existing failure sentence')
if nb.count(SENT) < 2: fl.append('the failure sentence is not reused: it is in ProfileActivity %d time(s)' % nb.count(SENT))
if row is None: fl.append('relayCallsRow not found')
else:
    if 'RelayCalls.toggled(sendDaemon(' not in row: fl.append('the switch does not read its reply through RelayCalls.toggled')
    t = 'if(t==RelayCalls.Toggle.REVERT){hsSetChecked(sw,l[0],!on);fail.setVisibility(android.view.View.VISIBLE);again=r.iccid;}rereadRelayCalls(gen,again);'
    if t not in row: fl.append('a REVERT answer does not put the switch back, show the failure line and re-read')
    if 'if(!relayCallsLive(gen))return;' not in row: fl.append('a late answer is not dropped (relayCallsLive)')
    if 'for(android.widget.Switchs:all)s.setEnabled(false);' not in row: fl.append('a change does not disable the switches')
    if 'fail.setText(RELAY_FAILED);' not in row or 'fail.setVisibility(failed?android.view.View.VISIBLE:android.view.View.GONE);' not in row:
        fl.append('the failure line is not RELAY_FAILED, shown when failed')
if reread is None or 'runOnUiThread(()->{if(relayCallsLive(gen))showRelayCalls(rows,failedIccid);});' not in reread:
    fl.append('rereadRelayCalls does not redraw the live Calls screen from the new rows')
pin('revert', fl)

# screen
fl = []
if calls is None: fl.append('showRelayCalls not found')
else:
    for t in ('finalintgen=++relayGen;', 'LinearLayoutll=menuScreen("Calls",null);', 'none.setText(RELAY_FAILED);',
              'finishMenuScreen(ll,this::showSettings);relayCallsView=shownView;'):
        if t not in calls: fl.append('showRelayCalls lacks %s' % t)
if row is not None:
    for t in ('lab.setText(r.label!=null?r.label:"SIM");', 'sub.setText("Ring my other phones for calls to this SIM");'):
        if t not in row: fl.append('relayCallsRow lacks %s' % t)
    c = row.find('sw.setChecked(r.on);'); l = row.find('sw.setOnCheckedChangeListener(l[0]);')
    if not 0 <= c < l: fl.append('the switch is not set from r.on before its listener')
for name, b in (('showSettings', settings), ('probeRelayCalls', probe), ('showRelayCalls', calls), ('relayCallsRow', row), ('rereadRelayCalls', reread)):
    for m in re.finditer(r'Log\.\w\((.*?)\);', b or ''):
        if re.search(r'iccid|label|rows|relayRows|\br\b|r\.', m.group(1)): fl.append('%s logs %s' % (name, m.group(1)))
pin('screen', fl)

bad = 0
for k in res:
    if res[k]:
        bad = 1
        print('--- FAIL: PIN %s: %s' % (k, '; '.join(res[k])))
    else: print('--- PASS: PIN %s' % k)
sys.exit(bad)
PYEOF

# suite <RelayCalls.java> <SettingsRows.java> <ProfileActivity.java> -> 0 pass, 1 a case or pin failed (only this may
# convict a mutant), 3 the cases did not compile or a check did not run. A cases compile failure does not stop the pins.
suite() {
  local rc_="$1" sr="$2" pa="$3" d c p
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser" "$d/out"
  if [ -f "$rc_" ] && [ -f "$sr" ]; then
    cp "$rc_" "$d/src/com/nowhere/chooser/RelayCalls.java"
    cp "$sr" "$d/src/com/nowhere/chooser/SettingsRows.java"
    cp "$CASES" "$d/src/com/nowhere/chooser/RelayCallsCases.java"
    if "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -nowarn -d "$d/out" "$d"/src/com/nowhere/chooser/*.java 2>&1; then
      "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.RelayCallsCases; c=$?
      [ "$c" -le 1 ] || c=3
    else
      echo "--- FAIL: COMPILE the cases did not compile"; c=3
    fi
  else
    echo "--- FAIL: CASE RelayCalls.java or SettingsRows.java does not exist: $rc_ $sr"; c=1
  fi
  python3 -I "$W/pins.py" "$pa"; p=$?
  [ "$p" -le 1 ] || p=3
  rm -rf "$d"
  if [ "$c" -eq 3 ] || [ "$p" -eq 3 ]; then return 3; fi
  [ "$c" -eq 0 ] && [ "$p" -eq 0 ] && return 0
  return 1
}

echo "== $RC + $SR + $PA"
out=$(suite "$RC" "$SR" "$PA" 2>&1); rc=$?
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then echo "FAILED (rc=$rc)"; exit 1; fi
[ "$MUTATE" = yes ] || { echo "PASS"; exit 0; }

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named check; one that does not apply or compile is a failure)"
# mut <label> <rc|sr|pa> <convicting check, or - for the control that must survive> <perl-expr>
mut() {
  local label="$1" which="$2" want="$3" expr="$4" d orig m o rc r="$RC" s="$SR" p="$PA"
  d=$(mktemp -d -p "$W") || return 1
  case "$which" in
    rc) orig="$RC"; m="$d/RelayCalls.java"; r="$m" ;;
    sr) orig="$SR"; m="$d/SettingsRows.java"; s="$m" ;;
    pa) orig="$PA"; m="$d/ProfileActivity.java"; p="$m" ;;
    *) echo "  ERROR     $label -- unknown kind $which"; rm -rf "$d"; return 1 ;;
  esac
  if ! perl -0pe "$expr" "$orig" > "$m"; then echo "  ERROR     $label -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$m"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  o=$(suite "$r" "$s" "$p" 2>&1); rc=$?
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
mut "M1 rows from a non-OK reply" rc "CASE R2-not-ok-BUSY" \
  's/if \(reply == null \|\| reply\.isEmpty\(\) \|\| !"OK"\.equals\(reply\.get\(0\)\)\) return/if (reply == null || reply.isEmpty()) return/' || fails=$((fails+1))
mut "M2 a row with no on/off state read as on" rc "CASE R3-bad-lines-skipped" \
  's/(else if \("off"\.equals\(f\[1\]\)\) on = false;\n\s*)else continue;/${1}else on = true;/' || fails=$((fails+1))
mut "M3 REVERT ignored by toggled" rc "CASE R6-revert-ERR-NOTOWNER" \
  's/return "OK"\.equals\(reply\) \|\| "OK UNCHANGED"\.equals\(reply\) \? Toggle\.DONE : Toggle\.REVERT;/return Toggle.DONE;/' || fails=$((fails+1))
mut "M4 REVERT ignored by the switch" pa "PIN revert" \
  's/if \(t == RelayCalls\.Toggle\.REVERT\) \{/if (false) {/' || fails=$((fails+1))
mut "M5 calls() true offline" sr "CASE R7-calls-stored-offline" \
  's/return "STORED"\.equals\(sessionType\) && !offline && hasName;/return "STORED".equals(sessionType) \&\& hasName;/' || fails=$((fails+1))
mut "M6 the Calls row unconditional" pa "PIN calls-row" \
  's/if \(RelayCalls\.shows\(relayRows\)\) \{ labels\.add\("Calls"\);/if (true) { labels.add("Calls");/' || fails=$((fails+1))
mut "M7 the Calls row outside SettingsRows.calls" pa "PIN calls-row" \
  's/(final int relayGenNow = \+\+relayGen;\n\s*)if \(SettingsRows\.calls\(st, offline, hasName\)\) \{\n(\s*)(if \(RelayCalls\.shows\(relayRows\)\) \{[^\n]*\n)(\s*else probeRelayCalls\(relayGenNow\);\n)\s*\}\n/${1}${3}${2}if (SettingsRows.calls(st, offline, hasName)) probeRelayCalls(relayGenNow);\n/' || fails=$((fails+1))
mut "M8 RELAY-PAIR sent on the UI thread" pa "PIN background" \
  's/new Thread\(\(\) -> \{(\n\s*final RelayCalls\.Toggle t = )(.*?)\}, "relay-toggle"\)\.start\(\);/((Runnable) () -> {$1$2}).run();/s' || fails=$((fails+1))
mut "M9 RELAY-PAIR with a non-empty endpoint" pa "PIN endpoint" \
  's/"RELAY-PAIR\\n" \+ r\.iccid \+ "\\n\\n"/"RELAY-PAIR\\n" + r.iccid + "\\nhttps:\/\/relay.invalid\/x\\n"/' || fails=$((fails+1))
mut "M10 the label falls back to the ICCID" pa "PIN screen" \
  's/lab\.setText\(r\.label != null \? r\.label : "SIM"\);/lab.setText(r.label != null ? r.label : r.iccid);/' || fails=$((fails+1))
mut "C1 a comment-only edit (control)" pa - \
  's/(private void showRelayCalls\([^\n]*\{\n)/$1        \/\/ a comment that changes nothing; "RELAY-PAIR\\n"; labels.add("Calls");\n/' || fails=$((fails+1))
if [ "$fails" -ne 0 ]; then echo "FAILED: $fails mutant(s) not convicted"; exit 1; fi
echo "PASS: every mutant convicted, the control survived"
