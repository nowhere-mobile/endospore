#!/usr/bin/env bash
# test-home-rows-notice-java.sh [--mutate] -- the card for a dropped home-screen shortcut, under javac (NWP-20270107-03).
#
# WHY THIS IS COMMITTED. Backlog row "A pinned home-screen shortcut (Chrome or Vanadium "Add shortcut") is lost at every
# sign-out: the icon is gone after a roam". A save that puts a dropped shortcut back, or cannot, leaves two numbers in
# the session chooser's file nowhere-homerows. The chooser reads them, deletes the file and shows one short card.
# It is a new suite because no other suite compiles these classes, and test-last-save-java.sh is tied to its own verb
# and its decided sentence.
#
# WHAT RUNS. HomeRowsCopy.java (pure, java.* only) is compiled with HomeRowsCases.java ALONE and run: C1 parse() takes
# the contract's one line and nothing else; C2 words() is the exact text; C3 mayShow() has one refusal per condition.
# C4 runs the real check(), lifted from HomeRowsNoticeActivity.java, with the real LandingQueue.java and Android test
# doubles (HomeRowsCheckCases.java). The landing card's notice loop, onResume() and onPause() are lifted from
# LandingNoticeActivity.java, so a card behind the home screen is run too: a landing card that is not in front, or that
# leaves the front or closes before it drew the words, leaves the event to this card at once, once, with no line left in
# the queue. A landing card still coming up is waited for with the file in place. A landing card reopened after it
# showed the words does not show them again, and keeps its other lines.
# WHAT IS PINNED BY ANCHOR (the chooser cannot be compiled off the build host; comments are stripped first):
#   P1 UnarchiveService.java: one start, in onStartCommand's if (!byHand) block, between the discard-notice start and the
#      skip-notice start, on its own daemon thread, with the application context and LandingQueue.DECIDE_MS.
#   P2 CredentialService.java: one start, in the claims branch after ReArchiveReceiver.keepArmed(this), on its own daemon
#      thread, with the application context and a wait of 0; none in claimsCycle.
#   P3 HomeRowsNoticeActivity.java, check(): one caller at a time; exists, mayShow, place, mayShow, read, delete, parse,
#      then the fold, confirmed drawn, or the card; a failed delete returns; the read is bounded; the card starts in a task of its own.
#   P4 the card shows HomeRowsCopy.words and LandingLine.GOT_IT and no other literal text, at the top, closed by a tap
#      outside; with no number above 0 it finishes first.
#   P5 AndroidManifest.xml: the entry is exported="false", excluded from recents, the dialog theme.
#   P6 LandingNoticeActivity.java: sync() skips a retired line, and reports the lines once, after it drew them, only
#      when it is not closing; onResume and onPause tell the queue that the card is in front.
# The merger's full javac / `m NowhereChooser` covers the Android classes themselves.
#
# What this does NOT prove: the lynx run (a dropped shortcut shows the card once after the save that put it back, and
# the file is gone) stays on the backlog row.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-home-rows-notice-java.sh            # the cases and the pins
#   bash test-home-rows-notice-java.sh --mutate   # ... plus mutants S1-S26 that must each CONVICT the suite
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
COPY="$SRC/HomeRowsCopy.java"
ACT="$SRC/HomeRowsNoticeActivity.java"
SVC="$SRC/UnarchiveService.java"
CRED="$SRC/CredentialService.java"
QUEUE="$SRC/LandingQueue.java"
LAND="$SRC/LandingNoticeActivity.java"
MAN="$root/core/chooser/AndroidManifest.xml"
CASES="$here/tests/home-rows-notice/HomeRowsCases.java"
CHECKCASES="$here/tests/home-rows-notice/HomeRowsCheckCases.java"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "test-home-rows-notice-java: FAIL -- no javac/java on PATH or in $HOST_JDK; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -J-Djava.io.tmpdir="$W" -version 2>&1 | sed 's/^/using /'

missing=0
for f in "$COPY" "$ACT" "$SVC" "$CRED" "$QUEUE" "$LAND" "$MAN" "$CASES" "$CHECKCASES"; do
  [ -f "$f" ] || { echo "test-home-rows-notice-java: FAIL -- $f is missing"; missing=1; }
done
[ "$missing" -eq 0 ] || exit 1

# cases <HomeRowsCopy.java>: 0 pass, 1 a case failed, 3 did not compile. Prints the cases' own output.
cases() {
  local src=$1 d out rc=0
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src" "$d/out"
  cp "$src" "$d/src/HomeRowsCopy.java"
  cp "$CASES" "$d/src/HomeRowsCases.java"
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d/src/HomeRowsCopy.java" \
      "$d/src/HomeRowsCases.java" 2>&1); then
    printf '%s\n' "$out"
    rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.HomeRowsCases 2>&1) || rc=$?
  printf '%s\n' "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

# checkcases <HomeRowsNoticeActivity.java> <LandingQueue.java> <LandingNoticeActivity.java>: C4. 0 pass, 1 a case failed, 3 did not lift or compile.
checkcases() {
  local d s out rc=0
  d=$(mktemp -d -p "$W") || return 3
  s="$d/src"
  mkdir -p "$s" "$d/out"
  # The class up to onCreate: the constants, check(), mayShow() and read(), without the card's own window.
  if ! out=$(python3 -I - "$1" "$s/HomeRowsNoticeActivity.java" <<'PY'
import io, sys
s = io.open(sys.argv[1], encoding='utf-8').read()
cut, head = '    @Override protected void onCreate(Bundle b) {', 'public class HomeRowsNoticeActivity extends Activity {'
if s.count(cut) != 1 or s.count(head) != 1: sys.exit("EXTRACTION FAILED: onCreate or the class header")
s = s[:s.index(cut)].replace(head, 'public class HomeRowsNoticeActivity {') + '}\n'
keep = ('import android.content.Context;', 'import android.content.Intent;')
s = '\n'.join(l for l in s.split('\n') if not l.startswith('import android.') or l in keep)
io.open(sys.argv[2], 'w', encoding='utf-8').write(s)
PY
  ); then
    printf '%s\n' "$out"; rm -rf "$d"; return 3
  fi
  # The landing card's own notice code on a bare Activity: its field, sync()'s loop, onResume, onPause.
  if ! out=$(python3 -I - "$3" "$s/LandingNoticeActivity.java" <<'PY'
import io, sys
s = io.open(sys.argv[1], encoding='utf-8').read()
def cut(first, last):
    a = s.find(first)
    e = s.find(last, a)
    if s.count(first) != 1 or e < 0: sys.exit("EXTRACTION FAILED: %r" % first)
    return s[a:e + len(last)]
parts = [
    cut('    private int noticeDrawn;\n', '\n'),
    '    void sync() {\n' + cut('        java.util.List<String> notices = LandingQueue.lines();\n', '        for (long time : skipShown) {\n')
        .replace('        for (long time : skipShown) {\n', '') + '    }\n',
    cut('    @Override protected void onResume() {\n', '\n    }\n'),
    cut('    @Override protected void onPause() {\n', '\n    }\n'),
]
io.open(sys.argv[2], 'w', encoding='utf-8').write(
    'package com.nowhere.chooser;\nfinal class LandingNoticeActivity extends CardDouble {\n'
    '    static final String ACTION_NOTICE = "notice";\n' + '\n'.join(parts) + '}\n')
PY
  ); then
    printf '%s\n' "$out"; rm -rf "$d"; return 3
  fi
  cp "$2" "$s/LandingQueue.java"
  cp "$COPY" "$CHECKCASES" "$s/"
  cat > "$s/Context.java" <<'J'
package android.content;
public abstract class Context {
    public abstract java.io.File getFilesDir();
    public abstract String getPackageName();
    public abstract <T> T getSystemService(Class<T> c);
    public abstract void sendBroadcast(Intent i);
    public abstract void startActivity(Intent i);
}
J
  cat > "$s/Intent.java" <<'J'
package android.content;
public class Intent {
    public static final int FLAG_ACTIVITY_NEW_TASK = 1, FLAG_ACTIVITY_MULTIPLE_TASK = 2;
    public final java.util.Map<String, Integer> extras = new java.util.HashMap<>();
    public Intent(String action) {}
    public Intent(Context c, Class<?> k) {}
    public Intent setPackage(String p) { return this; }
    public Intent addFlags(int f) { return this; }
    public Intent putExtra(String k, int v) { extras.put(k, v); return this; }
}
J
  cat > "$s/Log.java" <<'J'
package android.util;
public class Log {
    public static int i(String t, String m) { return 0; }
    public static int w(String t, String m) { return 0; }
}
J
  echo 'package android.os; public class UserHandle { public static int myUserId() { return 12; } }' > "$s/UserHandle.java"
  echo 'package android.app; public class ActivityManager { public static int getCurrentUser() { return 12; } }' > "$s/ActivityManager.java"
  echo 'package android.app; public abstract class KeyguardManager { public abstract boolean isKeyguardLocked(); }' > "$s/KeyguardManager.java"
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$s"/*.java 2>&1); then
    printf '%s\n' "$out"
    rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.HomeRowsCheckCases "$d" 2>&1) || rc=$?
  printf '%s\n' "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

# pin <P1..P6> <file>: 0 the pin holds, 1 it does not, 2 could not extract.
pin() {
  python3 -I - "$1" "$2" <<'PY'
import io, re, sys
which, path = sys.argv[1], sys.argv[2]
raw = io.open(path, encoding='utf-8').read()

def fail(why):
    print("FAIL %s: %s" % (which, why)); sys.exit(1)

if which == 'P5':
    xml = re.sub(r'<!--.*?-->', '', raw, flags=re.S)
    els = [e for e in re.findall(r'<activity\b[^>]*>', xml) if 'android:name=".HomeRowsNoticeActivity"' in e]
    if len(els) != 1: fail("the HomeRowsNoticeActivity entry occurs %d times, want 1" % len(els))
    for need in ('android:exported="false"', 'android:excludeFromRecents="true"',
                 'android:theme="@android:style/Theme.Material.Dialog.NoActionBar"'):
        if need not in els[0]: fail("the entry has no %s" % need)
    print("PASS P5 the manifest entry is not exported, excluded from recents, a dialog")
    sys.exit(0)

def strip(s):
    """Drop // and /* */ comments; keep string and char literals."""
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c in '"\'':
            j = i + 1
            while j < n and s[j] != c:
                j += 2 if s[j] == '\\' else 1
            out.append(s[i:j + 1]); i = j + 1
        elif s.startswith('//', i):
            j = s.find('\n', i); i = n if j < 0 else j
        elif s.startswith('/*', i):
            j = s.find('*/', i + 2); i = n if j < 0 else j + 2
        else:
            out.append(c); i += 1
    return ''.join(out)

def mask(s):
    """Blank the inside of every string and char literal, so braces in text never count. Same length."""
    out, i, n = list(s), 0, len(s)
    while i < n:
        c = s[i]
        if c in '"\'':
            j = i + 1
            while j < n and s[j] != c:
                j += 2 if s[j] == '\\' else 1
            for k in range(i + 1, min(j, n)): out[k] = ' '
            i = j + 1
        else:
            i += 1
    return ''.join(out)

src = strip(raw)
m = mask(src)

def close_of(o):
    """Index of the } that closes the { at o."""
    d = 0
    for k in range(o, len(m)):
        if m[k] == '{': d += 1
        elif m[k] == '}':
            d -= 1
            if d == 0: return k
    print("EXTRACTION FAILED: unbalanced braces"); sys.exit(2)

def body(sig):
    """[open, close] of the one block whose header matches sig."""
    hits = [x for x in re.finditer(sig, m, re.M)]
    if len(hits) != 1:
        print("EXTRACTION FAILED: %r matches %d times" % (sig, len(hits))); sys.exit(2)
    o = m.index('{', hits[0].end() - 1)
    return o, close_of(o)

def around(c):
    """The opening braces around c, innermost first."""
    opens, d = [], 0
    for k in range(c - 1, -1, -1):
        if m[k] == '}': d += 1
        elif m[k] == '{':
            if d == 0: opens.append(k)
            else: d -= 1
    return opens

def header(o):
    """The text before the { at o, back to the previous ; { or }."""
    k = o - 1
    while k >= 0 and m[k] not in ';{}': k -= 1
    return ' '.join(src[k + 1:o].split())

def one_start(wait):
    """The place of the file's one check() call, on its own daemon thread, in its own try, with <wait>."""
    calls = [x.start() for x in re.finditer(r'HomeRowsNoticeActivity\.check\(', m)]
    if len(calls) != 1: fail("HomeRowsNoticeActivity.check( occurs %d times, want 1" % len(calls))
    c = calls[0]
    t = around(c)[0]
    if header(t) != 'try': fail("the start is not in a try of its own")
    got = ' '.join(src[t + 1:close_of(t)].split())
    want = ('final android.content.Context hrCtx = getApplicationContext(); '
            'Thread hr = new Thread(() -> HomeRowsNoticeActivity.check(hrCtx, %s), "nowhere-home-rows"); '
            'hr.setDaemon(true); hr.start();' % wait)
    if got != want: fail("the start is %r, want %r" % (got, want))
    return c

if which == 'P1':
    c = one_start('LandingQueue.DECIDE_MS')
    so, sc = body(r'^    public int onStartCommand\(')
    if not so < c < sc: fail("the start is not in onStartCommand")
    ifs = [o for o in around(c) if header(o).startswith('if')]
    if not ifs or header(ifs[0]) != 'if (!byHand)': fail("the start is not inside if (!byHand)")
    blk = m[ifs[0]:close_of(ifs[0])]
    a, z = blk.find('DiscardNoticeActivity.check('), blk.find('SkipNoticeActivity.check(')
    if not 0 <= a < c - ifs[0] < z: fail("the start is not between the discard-notice start and the skip-notice start")
    print("PASS P1 one start at the landing, inside if (!byHand), on its own daemon thread, with DECIDE_MS")
elif which == 'P2':
    c = one_start('0')
    lo, lc = body(r'^    static void claimsCycle\(')
    if lo < c < lc: fail("the start is in claimsCycle")
    heads = [header(o) for o in around(c)]
    if 'if (intent != null && intent.getBooleanExtra("claims", false))' not in heads: fail("the start is not in the claims branch")
    b = around(c)[heads.index('if (intent != null && intent.getBooleanExtra("claims", false))')]
    k = m.find('ReArchiveReceiver.keepArmed(this);', b, close_of(b))
    if not 0 <= k < c: fail("the start does not come after ReArchiveReceiver.keepArmed(this)")
    print("PASS P2 one start in the claims branch after keepArmed, on its own daemon thread, with a wait of 0")
elif which == 'P3':
    o, e = body(r'^    static void check\(Context app, long waitMs\)')
    t = ' '.join(src[o:e + 1].split())
    want = [
        'if (!BUSY.compareAndSet(false, true)) return; try {',
        'new File(app.getFilesDir(), FILE);',
        'if (!f.exists()) return;',
        'if (!mayShow(app)) {', 'return; }',
        'LandingQueue.place(waitMs, id -> !LandingLine.Sweep.done(id));',
        'LandingQueue.awaitFront(LandingQueue.SHOW_MS);',
        'if (!mayShow(app)) {', 'return; }',
        'String text = read(f);',
        'if (!f.delete()) {', 'return; }',
        'int[] n = HomeRowsCopy.parse(text);',
        'if (n == null) {', 'return; }',
        'int line = LandingQueue.fold(HomeRowsCopy.words(n[0], n[1]), id -> !LandingLine.Sweep.done(id));',
        'if (line >= 0) {',
        'app.sendBroadcast(new Intent(LandingNoticeActivity.ACTION_NOTICE).setPackage(app.getPackageName()));',
        'if (LandingQueue.awaitDrawn(line, LandingQueue.SHOW_MS)) {', 'return; }',
        '} else { LandingQueue.awaitBack(LandingQueue.SHOW_MS); }',
        'if (SignOutGate.begun()) {', 'return; }',
        'app.startActivity(',
        '} finally { BUSY.set(false); }',
    ]
    at = 0
    for w in want:
        k = t.find(w, at)
        if k < 0: fail("check() has no %r at its place in the order" % w)
        # A refusal returns inside its own block: nothing but the log line stands before its return.
        if w == 'return; }' and '}' in t[at:k]: fail("a refusal in check() does not return")
        at = k + len(w)
    for w, n in (('startActivity(', 1), ('addLine(', 0), ('LandingQueue.fold(', 1), ('sendBroadcast(', 1), ('.delete()', 1), ('read(f)', 1),
                 ('LandingQueue.place(', 1), ('mayShow(app)', 2)):
        if t.count(w) != n: fail("check() has %s %d times, want %d" % (w, t.count(w), n))
    if '.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK)' not in t:
        fail("the card does not start in a task of its own")
    ro, re_ = body(r'^    private static String read\(File f\)')
    if 'new byte[READ_MAX]' not in m[ro:re_] or 'READ_MAX = 4096;' not in m: fail("the read is not bounded at 4096 bytes")
    if 'private static final String FILE = "nowhere-homerows";' not in src: fail("the file is not nowhere-homerows")
    lo, le = body(r'^    private static boolean mayShow\(Context app\)')
    got = ' '.join(m[lo:le].split())
    if ('return HomeRowsCopy.mayShow(android.os.UserHandle.myUserId(), android.app.ActivityManager.getCurrentUser(), '
            'km == null || km.isKeyguardLocked(), SignOutGate.begun());') not in got:
        fail("mayShow(app) does not pass the live user, current user, lock and sign-out")
    print("PASS P3 check() looks, waits, looks again, reads, deletes, and only then folds the words, confirmed drawn, or starts the card")
elif which == 'P4':
    st = re.findall(r'\.setText\(([^;]*)\);', src)
    if sorted(st) != ['HomeRowsCopy.words(putback, notput)', 'LandingLine.GOT_IT']: fail("the setText( arguments are %r" % st)
    if re.search(r'\bsetTitle\(', src): fail("the card sets a title")
    lits = re.findall(r'"(?:[^"\\]|\\.)*"', src)
    bad = [l for l in lits if l not in ('"NowhereChooser"', '"nowhere-homerows"', '"putback"', '"notput"')
           and not l.startswith('"home rows notice: ')]
    if bad: fail("literal text other than the file, the extras, the log tag and the log lines: %r" % bad)
    logs = re.findall(r'android\.util\.Log\.\w\([^;]*;', src)
    odd = [l for l in logs if not re.fullmatch(r'android\.util\.Log\.[iw]\("NowhereChooser", "home rows notice: [a-z ,]+"\);', l)]
    if odd: fail("a log line that is not fixed words: %r" % odd)
    o, e = body(r'^    @Override protected void onCreate\(Bundle b\)')
    t = ' '.join(src[o:e].split())
    guard = 'if (putback <= 0 && notput <= 0) { finish(); return; }'
    if not 0 <= t.find(guard) < t.find('setContentView('): fail("the card does not finish when neither number is above 0")
    for need in ('getIntent().getIntExtra(EXTRA_PUTBACK, 0)', 'getIntent().getIntExtra(EXTRA_NOTPUT, 0)',
                 'LandingLine.widthPx(', 'wl.gravity = Gravity.TOP | Gravity.CENTER_HORIZONTAL;',
                 'ok.setOnClickListener(v -> finish());', 'setFinishOnTouchOutside(true);'):
        if need not in t: fail("the card has no %s" % need)
    print("PASS P4 the card shows HomeRowsCopy's words and Got it, no other text, at the top, closed by a tap outside")
elif which == 'P6':
    o, e = body(r'^    private void sync\(\)')
    t = src[o:e]
    d, r = t.find('noticeBox.addView('), t.find('\n        if (!isFinishing()) LandingQueue.drawn(noticeDrawn);')
    if not 0 <= d < r: fail("sync() does not report the lines after it drew them")
    def members(sig):
        a, z = body(sig)
        return ' '.join(src[a + 1:z].split())
    if src.count('LandingQueue.drawn(') != 1: fail("the lines are not reported exactly once")
    if (members(r'^    @Override protected void onResume\(\)') != 'super.onResume(); LandingQueue.front(sweep);'
            or members(r'^    @Override protected void onPause\(\)') != 'LandingQueue.back(sweep); super.onPause();'):
        fail("in front is not exactly onResume to onPause")
    loop, skip = 'for (; noticeDrawn < notices.size(); noticeDrawn++) {', 'if (notices.get(noticeDrawn).isEmpty()) continue;'
    if ' '.join(t.split()).find(loop + ' ' + skip) < 0: fail("sync() draws a retired line")
    if 'if (noticeBox.getChildCount() > 0) noticeBox.setVisibility(View.VISIBLE);' not in t:
        fail("the notice box shows with no line in it")
    print("PASS P6 the landing card skips a retired line, and reports the lines it drew when not closing, and when it is in front")
else:
    print("EXTRACTION FAILED: no pin %s" % which); sys.exit(2)
PY
}

fails=0
if cases "$COPY"; then echo "PASS cases C1-C3"; else echo "FAIL cases"; fails=$((fails + 1)); fi
if checkcases "$ACT" "$QUEUE" "$LAND"; then echo "PASS cases C4"; else echo "FAIL cases C4"; fails=$((fails + 1)); fi
pin P1 "$SVC" || fails=$((fails + 1))
pin P2 "$CRED" || fails=$((fails + 1))
pin P3 "$ACT" || fails=$((fails + 1))
pin P4 "$ACT" || fails=$((fails + 1))
pin P5 "$MAN" || fails=$((fails + 1))
pin P6 "$LAND" || fails=$((fails + 1))
if [ "$fails" -ne 0 ]; then echo "test-home-rows-notice-java: FAIL ($fails check(s))"; exit 1; fi
echo "test-home-rows-notice-java: PASS"
[ "$MUTATE" = yes ] || exit 0

# --mutate: each mutant edits a COPY of one file and must make its check fail. A mutant that does not apply fails.
MFAILS=0
# mutate <Sn> <file> <out>: apply mutant Sn to <file>, write <out>; non-zero when it did not apply.
mutate() {
  python3 -I - "$1" "$2" "$3" <<'PY'
import io, sys
mid, src, dst = sys.argv[1], sys.argv[2], sys.argv[3]
s = io.open(src, encoding='utf-8').read()
def rep(t, old, new):
    if t.count(old) != 1:
        print("MUTANT %s DID NOT APPLY: %r occurs %d times" % (mid, old, t.count(old))); sys.exit(1)
    return t.replace(old, new)
def block(first, last):
    """The one run of lines from the line holding first to the line holding last."""
    if s.count(first) != 1 or s.find(last, s.find(first)) < 0:
        print("MUTANT %s DID NOT APPLY: the block is not found" % mid); sys.exit(1)
    a = s.rfind('\n', 0, s.find(first)) + 1
    return a, s.find('\n', s.find(last, a)) + 1
START = '// NWP-20270107-03'
ENDS = '"home rows notice: not started"); }'
if mid == 'S1':
    t = rep(s, '        if (putback == 0 && notput == 0) return null;\n', '')
elif mid == 'S2':
    if s.count('(0|[1-9][0-9]{0,4})') != 2:
        print("MUTANT S2 DID NOT APPLY"); sys.exit(1)
    t = s.replace('(0|[1-9][0-9]{0,4})', '([0-9]{1,5})')
elif mid == 'S3':
    t = rep(s, 'putback == 1 ?', 'putback != 1 ?')
elif mid == 'S4':
    t = rep(s, ' && !signingOut;', ';')
elif mid == 'S5':
    t = rep(s, ' && !keyguardLocked', '')
elif mid == 'S6':
    a, e = block(START, ENDS)
    g = s.rfind('                if (!byHand) {\n', 0, a)
    if g < 0:
        print("MUTANT S6 DID NOT APPLY: no if (!byHand) { before the start"); sys.exit(1)
    t = s[:g] + s[a:e] + s[g:a] + s[e:]
elif mid == 'S7':
    a, e = block(START, ENDS)
    t = s[:a] + s[e:]
elif mid == 'S8':
    a, e = block('app.startActivity(', '.putExtra(EXTRA_NOTPUT, n[1]));')
    card = s[a:e]
    parse = '            int[] n = HomeRowsCopy.parse(text);\n'
    t = rep(s[:a] + s[e:], parse, '')
    t = rep(t, '            if (!f.delete()) {\n', parse + card + '            if (!f.delete()) {\n')
elif mid == 'S9':
    t = rep(s, '"home rows notice: file not deleted");\n                return;\n', '"home rows notice: file not deleted");\n')
elif mid == 'S10':
    t = rep(s, '".HomeRowsNoticeActivity" android:exported="false"', '".HomeRowsNoticeActivity" android:exported="true"')
elif mid == 'S11':
    t = rep(s, 'HomeRowsNoticeActivity.check(hrCtx, 0)', 'HomeRowsNoticeActivity.check(hrCtx, LandingQueue.DECIDE_MS)')
elif mid == 'S12':
    t = rep(s, ' | Intent.FLAG_ACTIVITY_MULTIPLE_TASK', '')
elif mid == 'S13':
    a = s.find('            int line = LandingQueue.fold(')
    e = s.find('            // A lock that came meanwhile')
    if not 0 <= a < e:
        print("MUTANT S13 DID NOT APPLY"); sys.exit(1)
    t = rep(s[:a] + """            if (where == LandingQueue.Place.CARD) {
                LandingQueue.addLine(HomeRowsCopy.words(n[0], n[1]), 0);
                app.sendBroadcast(new Intent(LandingNoticeActivity.ACTION_NOTICE).setPackage(app.getPackageName()));
                return;
            }
""" + s[e:], '            LandingQueue.place(', '            LandingQueue.Place where = LandingQueue.place(')
elif mid == 'S14':
    t = rep(s, 'if (LandingQueue.awaitDrawn(line, LandingQueue.SHOW_MS)) {', 'if (true) {')
elif mid == 'S15':
    t = rep(s, 'LandingQueue.awaitBack(LandingQueue.SHOW_MS);', '')
elif mid == 'S16':
    t = rep(s, 'if (SignOutGate.begun()) {', 'if (false) {')
elif mid == 'S17':
    t = rep(s, '        if (ONCE.remove(line)) LINES.set(line, "");\n', '')
elif mid == 'S18':
    t = rep(s, 'if (!isFinishing()) LandingQueue.drawn(', 'LandingQueue.drawn(')
elif mid == 'S19':
    t = rep(s, 'if (id == card) retire(true);', '')
elif mid == 'S20':
    t = rep(s, 'if (id == card) retire(true);', 'if (id == card) LINES.replaceAll(x -> "");')
elif mid == 'S21':
    t = rep(s, 'if (id == card) retire(true);', 'retire(true);')
elif mid == 'S22':
    t = rep(s, 'if (notices.get(noticeDrawn).isEmpty()) continue;', '')
elif mid == 'S23':
    t = rep(s, 'if (!inFront() || ', 'if (!decided || card == 0 || gone() || ')
elif mid == 'S24':
    t = rep(s, 'if (id == card) retire(false);', '')
elif mid == 'S25':
    t = rep(s, '        LandingQueue.back(sweep);\n', '')
elif mid == 'S26':
    t = rep(s, 'LandingQueue.awaitFront(LandingQueue.SHOW_MS);', '')
else:
    print("no mutant %s" % mid); sys.exit(2)
if t == s:
    print("MUTANT %s DID NOT APPLY: no change" % mid); sys.exit(1)
io.open(dst, 'w', encoding='utf-8').write(t)
PY
}

# convict <Sn> <C1..C4|P1..P6> <file> <what>: the named check must fail, by its own FAIL line.
convict() {
  local id=$1 check=$2 file=$3 what=$4 d dst out rc
  d=$(mktemp -d -p "$W") || { echo "FAIL $id: no temp"; MFAILS=$((MFAILS + 1)); return; }
  dst="$d/$(basename "$file")"
  if ! mutate "$id" "$file" "$dst"; then
    echo "FAIL $id ($what): the mutant did not apply"; MFAILS=$((MFAILS + 1)); rm -rf "$d"; return
  fi
  case "$check" in
    C4) case "$file" in
          "$QUEUE") out=$(checkcases "$ACT" "$dst" "$LAND") ;;
          "$LAND") out=$(checkcases "$ACT" "$QUEUE" "$dst") ;;
          *) out=$(checkcases "$dst" "$QUEUE" "$LAND") ;;
        esac; rc=$? ;;
    C*) out=$(cases "$dst"); rc=$? ;;
    *) out=$(pin "$check" "$dst"); rc=$? ;;
  esac
  if [ "$rc" -eq 0 ]; then echo "SURVIVED $id ($what)"; MFAILS=$((MFAILS + 1))
  elif [ "$rc" -eq 1 ] && [[ $out == *"FAIL $check:"* ]]; then echo "CONVICTED $id by $check ($what)"
  else echo "FAIL $id ($what): $check did not convict it (rc $rc): $out"; MFAILS=$((MFAILS + 1)); fi
  rm -rf "$d"
}

# The mutants do not depend on each other: four run at a time, each into its own file, and the results print in order.
JOBS=()
start() {
  [ "${#JOBS[@]}" -lt 4 ] || wait "${JOBS[$((${#JOBS[@]} - 4))]}"
  ( trap - EXIT; convict "$@"; exit "$MFAILS" ) > "$W/mutant.${#JOBS[@]}" 2>&1 &
  JOBS+=("$!")
}

start S1 C1 "$COPY" "both 0 accepted"
start S2 C1 "$COPY" "a leading zero accepted"
start S3 C2 "$COPY" "one and many swapped"
start S4 C3 "$COPY" "the sign-out ignored"
start S5 C3 "$COPY" "the lock ignored"
start S6 P1 "$SVC" "the start moved out of if (!byHand)"
start S7 P2 "$CRED" "the claims start removed"
start S8 P3 "$ACT" "the card started before the delete"
start S9 P3 "$ACT" "a failed delete still shows"
start S10 P5 "$MAN" "the entry exported=\"true\""
start S11 P2 "$CRED" "the claims start waits DECIDE_MS"
start S12 P3 "$ACT" "the card can reuse a task that is open"
start S13 C4 "$ACT" "place()'s earlier answer decides the fold"
start S14 C4 "$ACT" "a fold counts before the card drew it"
start S15 C4 "$ACT" "the card starts over a landing card whose sweep just ended"
start S16 C4 "$ACT" "a sign-out that began while waiting is ignored"
start S17 C4 "$QUEUE" "a line no card drew in time stays in the queue"
start S18 C4 "$LAND" "a closing card reports the line drawn"
start S19 C4 "$QUEUE" "a reopened landing card shows the words again"
start S20 C4 "$QUEUE" "a closed landing card drops its other lines too"
start S21 C4 "$QUEUE" "another sweep's card retires the words"
start S22 P6 "$LAND" "the landing card draws a retired line"
start S23 C4 "$QUEUE" "the words go into a landing card behind the home screen"
start S24 C4 "$QUEUE" "a landing card that leaves the front keeps the words it has not drawn"
start S25 C4 "$LAND" "a landing card that left the front still counts as in front"
start S26 C4 "$ACT" "a landing card that is coming up is not waited for"

MUT=0
for ((i = 0; i < ${#JOBS[@]}; i++)); do
  wait "${JOBS[$i]}" || MUT=$((MUT + 1))
  cat "$W/mutant.$i"
done
MFAILS=$MUT

if [ "$MFAILS" -ne 0 ]; then echo "FAIL: $MFAILS mutant check(s) failed"; exit 1; fi
[ "${#JOBS[@]}" -eq 26 ] || { echo "FAIL: ${#JOBS[@]} mutants ran, want 26"; exit 1; }
echo "OK: all 26 mutants convicted"
