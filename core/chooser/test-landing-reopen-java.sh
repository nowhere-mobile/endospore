#!/usr/bin/env bash
# test-landing-reopen-java.sh [--mutate] -- NWP-20261211-20: the Auto sweep's card shows the photos as a "Photos &
# files" row, and a tap on the sweep's progress notification brings the card back after Got it.
#
# WHY. Backlog row 'The Auto sweep's card: the photos sentence becomes a "Photos & files" row in the card's list, and
# tapping the sweep's notification brings the card back after Got it'. Chester approved frame P2-Row on 2026-11-20 ("Let's
# go with 2 on photos and files"): the photos sentence becomes the last row of the card's app list, after a thin
# divider, with a picture icon in the accent, "Photos & files", and "in the background" right-aligned in the muted
# colour. He also asked: "after clicking got it, is it possible to get the window back? Maybe by tapping the
# notification?". Got it still only closes the card (docs/product-decisions.md 2026-11-12); the sweep goes on.
#
# WHAT RUNS. LandingLine (with AppDeps, as test-landing-line-java.sh compiles it) under
# tests/landing-reopen/LandingReopenCases.java, in one fresh JVM:
#   R1 no sweep: Sweep.current() is 0, reopen is 0;  R2 begin: current() is the id, reopen(id, 0) is the id;
#   R3 reopen(id, id) is 0 (the card is up: no second card);  R4 a paused sweep is still current;
#   R5 a stopped, an ended and a dropped sweep are not current;  R6 a later begin replaces the id;
#   R7 a waiting card's sweep is current.
# WHAT IS PINNED (the activity and the service cannot be compiled off the build host), on comment-stripped sources:
#   Q1 each of the four FG_ID writers (startForegroundNotice, updateNotice, updateNoticeBytes, updateNoticePhase) calls
#      applyReopen once, before its startForeground / nm.notify.
#   Q2 applyReopen gates on LandingLine.Sweep.current() before setContentIntent, which gets
#      PendingIntent.getActivity(this, LandingLine.REOPEN_REQUEST, an Intent for LandingNoticeActivity.class with
#      putExtra(LandingNoticeActivity.EXTRA_REOPEN, true) and no other putExtra, FLAG_IMMUTABLE); no FLAG_MUTABLE, no
#      setAutoCancel; a Throwable is caught and its log line is a fixed text.
#   Q3 REOPEN_REQUEST's value appears in no other chooser source (as a literal, or as FG_ID + n).
#   Q4 onCreate's reopen arm (EXTRA_REOPEN) reads LandingLine.reopen(LandingLine.Sweep.current(), up) and
#      LandingLine.Sweep.pkgs before its guard, which finishes on a 0 sweep or no rows; onCreate sets up = sweep after both
#      arms and before LandingQueue.cardShown(sweep); onDestroy clears up only when it equals this card's sweep.
#   Q5 addMediaLine sets MediaLanding.ROW_LABEL (look.ink) and MediaLanding.ROW_STATE (look.muted), tints
#      ic_menu_gallery with look.accent, draws a 1 dp divider in look.panelLn, and its container starts GONE.
#   Q6 IN_CARD appears nowhere in core/chooser/src, comments included.
#
# Mutants (--mutate; each on a copy, each must FAIL the check named beside it; a mutant that does not apply, or fails
# another way, is a failure): M1-M4 applyReopen dropped from each writer (Q1); M5 FLAG_MUTABLE (Q2); M6 the gate
# removed (Q2); M7 reopen returns open when open == up (R3); M8 current() ignores done (R5); M9 the reopen arm reads
# the intent's EXTRA_SWEEP (Q4); M10 ROW_STATE drawn in look.ink (Q5); M11 the divider in look.muted (Q5). The control
# mutant K1 (another log wording) must SURVIVE.
#
# What this does NOT prove: on lynx, a sign-in with Auto apps and over 200 photos shows the row, and after Got it a tap
# on the progress notification brings the card back with the current count. That handset run is the merger's.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-landing-reopen-java.sh            # the cases and the pins
#   bash test-landing-reopen-java.sh --mutate   # ... plus the mutants
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
SRC="$HERE/src/com/nowhere/chooser"
CASES="$HERE/tests/landing-reopen/LandingReopenCases.java"
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-landing-reopen-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "test-landing-reopen-java: FAIL -- no python3; this suite did NOT run" >&2; exit 2; }
. "$ROOT/core/agent/suite-report.sh"

# ONE temp root: every class dir and mutant tree lives under it, and the trap removes it however this ends.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"
"$JAVAC" -J-Djava.io.tmpdir="$W" -version 2>&1 | sed 's/^/using /'

for f in "$CASES" "$SRC/LandingLine.java" "$SRC/AppDeps.java" "$SRC/UnarchiveService.java" "$SRC/LandingNoticeActivity.java"; do
  [ -f "$f" ] || { echo "test-landing-reopen-java: FAIL -- $f is missing"; exit 2; }
done

# cases <src dir>: compile its LandingLine and AppDeps with the cases and run them. 0 pass, 1 a case failed, 3 no compile.
cases() {
  local src=$1 d out rc=0
  d=$(mktemp -d -p "$W") || return 3
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d" "$src/LandingLine.java" "$src/AppDeps.java" \
      "$CASES" 2>&1); then
    printf '%s\n' "$out"; echo "--- FAIL R cases: they did not compile"
    rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d" com.nowhere.chooser.LandingReopenCases 2>&1) || rc=$?
  rm -rf "$d"
  printf '%s\n' "$out"
  if [ "$rc" -ne 0 ]; then
    sed -n 's/^FAIL \(R[0-9]*\) .*/--- FAIL \1/p' <<<"$out"
    return 1
  fi
  return 0
}

# pins <src dir>: Q1-Q6. Prints `ok Qn ...` or `--- FAIL Qn: why` per check; 0 all hold, 1 one failed, 2 extraction.
pins() {
  python3 -I - "$1" <<'PY'
import io, os, re, sys
src_dir = sys.argv[1]

def read(name):
    return io.open(os.path.join(src_dir, name), encoding='utf-8').read()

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

class Missing(Exception):
    """A method a check reads is not there: that check fails, the others still run."""

def body(src, sig):
    """The text of the one method whose declaration matches sig, from its { to its }."""
    m = mask(src)
    hits = list(re.finditer(sig, m, re.M))
    if len(hits) != 1:
        raise Missing("%r matches %d times" % (sig, len(hits)))
    o = m.index('{', hits[0].end() - 1)
    d = 0
    for k in range(o, len(m)):
        if m[k] == '{': d += 1
        elif m[k] == '}':
            d -= 1
            if d == 0: return src[o:k + 1]
    raise Missing("unbalanced braces after %r" % sig)

bad = 0
def check(qid, what, why):
    global bad
    if why:
        print("--- FAIL %s: %s" % (qid, why)); bad = 1
    else:
        print("ok %s %s" % (qid, what))

us = strip(read('UnarchiveService.java'))
la = strip(read('LandingNoticeActivity.java'))
ll = strip(read('LandingLine.java'))

# Q1 the four FG_ID writers
def q1():
    global bad
    for name, sig, post in (
            ('startForegroundNotice', r'^    private void startForegroundNotice\(\)', 'startForeground(FG_ID'),
            ('updateNotice', r'^    private void updateNotice\(CharSequence title, String pkg\)', 'nm.notify(FG_ID'),
            ('updateNoticeBytes', r'^    private void updateNoticeBytes\(String pkg, long doneB, long totalB\)', 'nm.notify(FG_ID'),
            ('updateNoticePhase', r'^    private void updateNoticePhase\(String verb\)', 'nm.notify(FG_ID')):
        b = body(us, sig)
        n = len(re.findall(r'\bapplyReopen\(', b))
        a, p = b.find('applyReopen('), b.find(post)
        why = None
        if n != 1: why = "%s calls applyReopen %d times, want 1" % (name, n)
        elif p < 0: why = "%s has no %s" % (name, post)
        elif not a < p: why = "%s calls applyReopen after %s" % (name, post)
        check('Q1', "%s calls applyReopen once, before %s" % (name, post), why)

# Q2 applyReopen
def q2():
    global bad
    b = body(us, r'^    private void applyReopen\(Notification\.Builder b\)')
    why = None
    sci = b.find('setContentIntent(')
    gate = re.search(r'if \(LandingLine\.Sweep\.current\(\) == 0\) return;|if \(LandingLine\.Sweep\.current\(\) != 0\) \{', b)
    pi = re.search(r'setContentIntent\(android\.app\.PendingIntent\.getActivity\(this, LandingLine\.REOPEN_REQUEST,\s*'
                   r'new Intent\(this, LandingNoticeActivity\.class\)\.putExtra\(LandingNoticeActivity\.EXTRA_REOPEN, true\)\s*'
                   r'\.addFlags\(Intent\.FLAG_ACTIVITY_NEW_TASK\),\s*'
                   r'android\.app\.PendingIntent\.FLAG_IMMUTABLE \| android\.app\.PendingIntent\.FLAG_UPDATE_CURRENT\)\);', b)
    if sci < 0 or b.count('setContentIntent(') != 1: why = "applyReopen does not call setContentIntent once"
    elif not gate or not gate.start() < sci: why = "applyReopen does not gate on LandingLine.Sweep.current() before setContentIntent"
    elif not pi: why = ("setContentIntent does not get PendingIntent.getActivity(this, REOPEN_REQUEST, LandingNoticeActivity "
                        "with EXTRA_REOPEN true and FLAG_ACTIVITY_NEW_TASK, FLAG_IMMUTABLE | FLAG_UPDATE_CURRENT)")
    elif b.count('putExtra(') != 1: why = "applyReopen puts %d extras, want only EXTRA_REOPEN" % b.count('putExtra(')
    elif 'FLAG_MUTABLE' in b.replace('FLAG_IMMUTABLE', ''): why = "applyReopen names FLAG_MUTABLE"
    elif 'setAutoCancel' in b: why = "applyReopen sets auto-cancel"
    elif not re.search(r'\} catch \(Throwable \w+\) \{ android\.util\.Log\.w\("NowhereChooser", "[^"\\]*"\); \}', b):
        why = "applyReopen does not catch a Throwable with a fixed log line"
    check('Q2', "applyReopen gates on Sweep.current() and sets one immutable getActivity intent with only EXTRA_REOPEN", why)

# Q3 REOPEN_REQUEST's value is its own
def q3():
    global bad
    why = None
    mv = re.search(r'static final int REOPEN_REQUEST = (0[xX][0-9A-Fa-f]+|\d+);', ll)
    fg = re.search(r'private static final int FG_ID = (0[xX][0-9A-Fa-f]+|\d+);', us)
    if not mv or not fg: why = "REOPEN_REQUEST or FG_ID is not an int constant"
    else:
        val, fgv = int(mv.group(1), 0), int(fg.group(1), 0)
        hits = []
        for name in sorted(os.listdir(src_dir)):
            if not name.endswith('.java'): continue
            code = strip(read(name))
            lits = [int(x, 0) for x in re.findall(r'(?<![\w.])(0[xX][0-9A-Fa-f]+|[1-9][0-9]*)(?![\w.])', code)]
            n = lits.count(val)
            if name == 'LandingLine.java': n -= 1
            n += sum(1 for k in re.findall(r'\bFG_ID \+ (\d+)', code) if fgv + int(k) == val)
            if n > 0: hits.append("%s (%d)" % (name, n))
        if hits: why = "REOPEN_REQUEST's value %#x is used elsewhere: %s" % (val, ', '.join(hits))
    check('Q3', "REOPEN_REQUEST's value appears in no other chooser source", why)

# Q4 the reopen arm, up and onDestroy
def q4():
    global bad
    why = None
    ob = body(la, r'^    @Override protected void onCreate\(Bundle b\)')
    arm = re.search(r'if \(getIntent\(\) != null && getIntent\(\)\.getBooleanExtra\(EXTRA_REOPEN, false\)\) \{', ob)
    if not arm: why = "onCreate has no reopen arm on EXTRA_REOPEN"
    else:
        m = mask(ob); o = arm.end() - 1; d = 0; e = -1
        for k in range(o, len(m)):
            if m[k] == '{': d += 1
            elif m[k] == '}':
                d -= 1
                if d == 0: e = k; break
        ab = ob[o:e + 1]
        rd = ab.find('LandingLine.reopen(LandingLine.Sweep.current(), up)')
        pk = ab.find('LandingLine.Sweep.pkgs(')
        gd = re.search(r'if \((\w+) == 0 \|\| pkgs == null \|\| pkgs\.length == 0\) \{ finish\(\); return; \}', ab)
        if rd < 0: why = "the reopen arm does not read LandingLine.reopen(LandingLine.Sweep.current(), up)"
        elif pk < 0: why = "the reopen arm does not read its rows from LandingLine.Sweep.pkgs"
        elif 'EXTRA_PKGS)' in ab.replace('b.getStringArray(EXTRA_PKGS)', '') or 'getIntent().getLongExtra' in ab:
            why = "the reopen arm reads the sweep or the rows from the intent"
        elif not gd or not rd < gd.start() or not pk < gd.start():
            why = "the reopen arm does not read reopen and pkgs before a guard that finishes on a 0 sweep or no rows"
        else:
            rest = ob[e:]
            u = rest.find('up = sweep;'); cs = rest.find('LandingQueue.cardShown(sweep);')
            if u < 0 or cs < 0 or not u < cs: why = "onCreate does not set up = sweep after both arms and before cardShown"
    if not why and not re.search(r'private static volatile long up;', la): why = "up is not a private static volatile long"
    if not why:
        db = body(la, r'^    @Override protected void onDestroy\(\)')
        if 'if (up == sweep) up = 0;' not in db or len(re.findall(r'\bup = ', la)) != 2:
            why = "onDestroy does not clear up only when it equals this card's sweep, or up is written elsewhere"
    check('Q4', "the reopen arm reads the live record before its guard; up is set in onCreate and cleared in onDestroy", why)

# Q5 the media row
def q5():
    global bad
    why = None
    mb = body(la, r'^    private void addMediaLine\(LinearLayout card\)')
    lv = re.search(r'(\w+)\.setText\(MediaLanding\.ROW_LABEL\);', mb)
    sv = re.search(r'(\w+)\.setText\(MediaLanding\.ROW_STATE\);', mb)
    dv = re.search(r'(\w+)\.setBackgroundColor\(look\.panelLn\);', mb)
    cv = re.search(r'card\.addView\((\w+)\);', mb)
    if not lv or not sv: why = "addMediaLine does not set MediaLanding.ROW_LABEL and MediaLanding.ROW_STATE"
    elif '%s.setTextColor(look.ink);' % lv.group(1) not in mb: why = "the label is not drawn in look.ink"
    elif '%s.setTextColor(look.muted);' % sv.group(1) not in mb or len(re.findall(r'\b%s\.setTextColor\(' % sv.group(1), mb)) != 1:
        why = "the state is not drawn in look.muted"
    elif 'setImageResource(android.R.drawable.ic_menu_gallery);' not in mb \
            or 'setImageTintList(ColorStateList.valueOf(look.accent));' not in mb:
        why = "the icon is not ic_menu_gallery tinted look.accent"
    elif not dv: why = "no divider in look.panelLn"
    elif not re.search(r'new LinearLayout\.LayoutParams\(LinearLayout\.LayoutParams\.MATCH_PARENT, dp\(1\)\)', mb):
        why = "the divider is not 1 dp high"
    elif not cv or len(re.findall(r'card\.addView\(', mb)) != 1: why = "addMediaLine does not add one container to the card"
    elif '%s.setVisibility(View.GONE);' % cv.group(1) not in mb or 'mediaLine = %s;' % cv.group(1) not in mb:
        why = "the container does not start GONE, or it is not the media slot showMedia shows"
    elif 'IN_CARD' in mb: why = "addMediaLine still names IN_CARD"
    check('Q5', "addMediaLine draws the P2-Row row: label ink, state muted, accent icon, panelLn divider, hidden", why)

# Q6 IN_CARD is gone from the chooser sources, comments included
def q6():
    global bad
    hits = [n for n in sorted(os.listdir(src_dir)) if n.endswith('.java') and 'IN_CARD' in read(n)]
    check('Q6', "IN_CARD appears nowhere in core/chooser/src", "IN_CARD in %s" % ', '.join(hits) if hits else None)

for qid, fn in (('Q1', q1), ('Q2', q2), ('Q3', q3), ('Q4', q4), ('Q5', q5), ('Q6', q6)):
    try:
        fn()
    except Missing as e:
        check(qid, '', 'a method it reads is missing: %s' % e)

sys.exit(bad)
PY
}

# run <src dir>: the cases and the pins. 0 all pass.
run() {
  local rc=0
  cases "$1" || rc=1
  pins "$1" || rc=1
  return "$rc"
}

out=$(run "$SRC" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
echo "test-landing-reopen-java: PASS (R1-R7, Q1-Q6)"
[ "$MUTATE" = yes ] || exit 0

# --mutate: each mutant edits a COPY of one file in a copy of the source dir.
# mutate <id> <file> <out>: non-zero when the mutant did not apply.
mutate() {
  python3 -I - "$1" "$2" "$3" <<'PY'
import io, re, sys
mid, src, dst = sys.argv[1], sys.argv[2], sys.argv[3]
s = io.open(src, encoding='utf-8').read()
def rep(t, old, new):
    if t.count(old) != 1:
        print("MUTANT %s DID NOT APPLY: %r occurs %d times" % (mid, old, t.count(old))); sys.exit(1)
    return t.replace(old, new)
def in_method(t, sig, old, new):
    a = t.find(sig)
    if a < 0 or t.count(sig) != 1:
        print("MUTANT %s DID NOT APPLY: %r not found once" % (mid, sig)); sys.exit(1)
    e = t.find('\n    }\n', a)
    return t[:a] + rep(t[a:e], old, new) + t[e:]
if mid == 'M1':
    t = in_method(s, '    private void startForegroundNotice() {', '            applyReopen(nb);\n', '')
elif mid == 'M2':
    t = in_method(s, '    private void updateNotice(CharSequence title, String pkg) {', '            applyReopen(b);\n', '')
elif mid == 'M3':
    t = in_method(s, '    private void updateNoticeBytes(String pkg, long doneB, long totalB) {', '            applyReopen(b);\n', '')
elif mid == 'M4':
    t = in_method(s, '    private void updateNoticePhase(String verb) {', '            applyReopen(b);\n', '')
elif mid == 'M5':
    t = in_method(s, '    private void applyReopen(Notification.Builder b) {', 'PendingIntent.FLAG_IMMUTABLE', 'PendingIntent.FLAG_MUTABLE')
elif mid == 'M6':
    t = rep(s, '            if (LandingLine.Sweep.current() == 0) return;\n', '')
elif mid == 'M7':
    t = rep(s, 'return open != 0 && open != up ? open : 0;', 'return open != 0 ? open : 0;')
elif mid == 'M8':
    t = rep(s, 'return id != 0 && !done ? id : 0;', 'return id != 0 ? id : 0;')
elif mid == 'M9':
    t = rep(s, 'LandingLine.reopen(LandingLine.Sweep.current(), up)', 'LandingLine.reopen(getIntent().getLongExtra(EXTRA_SWEEP, 0L), up)')
elif mid == 'M10':
    t = rep(s, '        state.setTextColor(look.muted);\n', '        state.setTextColor(look.ink);\n')
elif mid == 'M11':
    t = rep(s, '        divider.setBackgroundColor(look.panelLn);\n', '        divider.setBackgroundColor(look.muted);\n')
elif mid == 'K1':
    t = rep(s, '"#130 sweep: the card reopen intent was not set"', '"#130 sweep: no reopen intent"')
else:
    print("no mutant %s" % mid); sys.exit(2)
if t == s:
    print("MUTANT %s DID NOT APPLY: no change" % mid); sys.exit(1)
io.open(dst, 'w', encoding='utf-8').write(t)
PY
}

MFAILS=0
# convict <id> <check id> <file> <what>: the mutant must fail with `--- FAIL <check id>`.
convict() {
  local id=$1 want=$2 file=$3 what=$4 d out rc
  d=$(mktemp -d -p "$W") || { echo "FAIL $id: no temp"; MFAILS=$((MFAILS + 1)); return; }
  cp -R "$SRC/." "$d/"
  if ! mutate "$id" "$SRC/$file" "$d/$file"; then
    echo "FAIL $id ($what): the mutant did not apply"; MFAILS=$((MFAILS + 1)); rm -rf "$d"; return
  fi
  out=$(run "$d" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$want" = SURVIVE ]; then
    if [ "$rc" -eq 0 ]; then echo "SURVIVED $id as it must ($what)"
    else echo "FAIL $id ($what): the control mutant was convicted"; printf '%s\n' "$out" | tail -n 15; MFAILS=$((MFAILS + 1)); fi
    return
  fi
  if [ "$rc" -eq 0 ]; then echo "SURVIVED $id ($what)"; MFAILS=$((MFAILS + 1)); return; fi
  if grep -qE -- "^--- FAIL $want(:|\$)" <<<"$out"; then
    echo "CONVICTED $id by $want ($what)"
  else
    echo "FAIL $id ($what): it failed, but not $want"; printf '%s\n' "$out" | tail -n 15; MFAILS=$((MFAILS + 1))
  fi
}

U=UnarchiveService.java; LL=LandingLine.java; LA=LandingNoticeActivity.java
convict M1 Q1 "$U" "startForegroundNotice drops applyReopen"
convict M2 Q1 "$U" "updateNotice drops applyReopen"
convict M3 Q1 "$U" "updateNoticeBytes drops applyReopen"
convict M4 Q1 "$U" "updateNoticePhase drops applyReopen"
convict M5 Q2 "$U" "the reopen intent is FLAG_MUTABLE"
convict M6 Q2 "$U" "the Sweep.current() gate removed"
convict M7 R3 "$LL" "reopen returns open when open == up"
convict M8 R5 "$LL" "current() ignores done"
convict M9 Q4 "$LA" "the reopen arm reads the intent's EXTRA_SWEEP"
convict M10 Q5 "$LA" "ROW_STATE drawn in look.ink"
convict M11 Q5 "$LA" "the divider in look.muted"
convict K1 SURVIVE "$U" "control: another fixed log wording"

if [ "$MFAILS" -ne 0 ]; then echo "test-landing-reopen-java: FAIL: $MFAILS mutant check(s) failed"; exit 1; fi
echo "test-landing-reopen-java: all 11 mutants convicted; the control survived"
