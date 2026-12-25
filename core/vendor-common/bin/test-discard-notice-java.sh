#!/usr/bin/env bash
# test-discard-notice-java.sh [--mutate] -- the discard notice's chooser half 1, under javac (NWP-20261220-04).
#
# WHY THIS IS COMMITTED. Backlog rows "⚠⚠ TELL THE USER WHEN A DIVERGENT COPY WAS DISCARDED ..." (§C) and "TWO
# SIGNED-IN HANDSETS DESTROY EACH OTHER'S APP DATA, ON THE SHIPPED DEFAULT ..." (§B). The agent (NWP-20261211-02)
# records each discard and answers GET-DISCARD-NOW and GET-DISCARD-NOTICE, but no chooser source read them, so a
# discard stayed silent: the shape the 2026-09-10 decision exists to avoid. Decisions (docs/product-decisions.md):
# 2026-09-10, 2026-11-17 answer 2 (a notification on the losing device at once, and the sealed notice at the next
# sign-in, shown once), 2026-09-12 (otherwise "your other device") and 2026-11-20 (the words are drafts).
#
# WHY A NEW SUITE. No chooser suite reads GET-DISCARD-* or compiles these classes: test-skip-notice-copy-java.sh
# compiles SkipNoticeCopy alone and pins the h48 #5 words; test-free-full-java.sh is FreeFullNotice's;
# test-loss-notice-stamp-java.sh and test-notice-tap-java.sh pin the gate banner in user 0; core/agent/
# test-discard-notice.sh is the agent's Go.
#
# WHAT RUNS (core/chooser/tests/discard-notice/, the REAL sources under javac, android stubs beside the cases):
#   PARSE WORDS WON NAMES DEDUP  DiscardNoticeCases with DiscardNoticeCopy alone: the reply parser (0/1/n lines, END,
#        NONE, ERR, a cut reply, a bad minute, a missing tab), the exact words and no "phone" in the notification's, the
#        device rule for an empty won label, several winners, the app-label fallback, and the cursor and told keys (the
#        same minute twice, two units in one minute, a restart, another user's file).
#   RECORD RNOTE  the record-kind unit (NWP-20261227-04, #contact:<n> / #event:<n>): the strict unit grammar, a mixed
#        reply, and the notification's record line ("made on this device", its winner and minute, never an app label).
#   SYS       the #sys unit (NWP-20261231-02, the profile's accounts, first-wins with a notice by the 2026-10-22
#        decision #69): exactly "#sys" parses and its told key survives a restart, "#sys:1" / "#sys2" / "#system" drop
#        alone; the notification's own #sys sentence with its empty-label fallback; never an app label, "phone" or
#        "until you sign in".
#   THE NOTIFICATION'S WORDS (NWP-20261230-22, backlog row "The "Changes not kept" notification names no apps and no
#        phone, though the sign-in card does"): WORDS, NAMES and RNOTE run notificationText(entries, labels, time) and
#        notificationLine: one sentence per entry with its app label, its winner and its minute (DiscardNoticeCopy.when),
#        at most 8 lines then "and <k> more.".
#   BLOCK EVENTS WINNER DATE  the sign-in card (NWP-20270106-05, decision 2026-12-22, backlog row "The sign-in card for
#        changes that were not kept shows one near-identical sentence per app ..."): one block per losing device and
#        minute, newest first; three names and a count, the system parts and the unlabelled apps only counted, the
#        expanded list; the same text for every won label, and "another device" for an empty lost label; the date first,
#        with the year when it is an earlier one. WORDS holds the card's constants to the decision's sentences.
#   RELAY     DiscardRelayCases with DiscardNowRelay, BackNowCycle and DaemonReadCap: GET-SEAL-LANDED at most every
#        60 s; one explicit broadcast into the session user per moved stamp; a failed read or send loses nothing; a
#        read that ends after its session sends nothing.
#   RECEIVER  DiscardReceiverCases with DiscardNowReceiver: the stored cursor goes with GET-DISCARD-NOW; one
#        notification per read; a refused post stores nothing; a restart tells nothing again; finish() always runs;
#        the collapsed text is exactly the first entry's line.
# WHAT IS PINNED BY ANCHOR (comments stripped; the chooser cannot be compiled off the build host):
#   RECV   readAndPost sends GET-DISCARD-NOW with the stored cursor (a literal verb) and calls post( once, in no loop,
#          before it records and stores the progress. post calls notificationText( once, with the label map and the
#          one time format (DiscardNoticeCopy.when) in the session zone; it reads appLabel only for a distinct unit that is a packageUnit;
#          setContentText gets the first line and BigTextStyle.bigText the whole text (the stub keeps no style).
#   CARD   DiscardNoticeActivity sends DISCARD-NOTICE-SHOWN only from recordShown, and calls recordShown only from
#          onResume behind the once-flag that onCreate restores and onSaveInstanceState saves; check() reads
#          GET-DISCARD-NOTICE with a 70 s cap and never folds into LandingQueue. onCreate builds the card from one
#          DiscardNoticeCopy.events(es) call and has no loop over the entries; it calls appLabel once per distinct unit
#          and only when DiscardNoticeCopy.packageUnit(u) is true (no record unit, no #sys). Which lists are expanded is
#          saved in onSaveInstanceState and restored in onCreate, and a tap sets it.
#   WIRE   ChooserActivity calls DiscardNowRelay.end(app) on the line after FreeFullNotice.end(app) and
#          DiscardNowRelay.tick(app, uid) on the line after FreeFullNotice.tick(app, uid), once each.
#   START  UnarchiveService starts DiscardNoticeActivity.check on its own daemon thread with the application context,
#          inside if (!byHand) and after the netRekick block returns; the manifest declares the card and the receiver,
#          not exported.
#   PRIV   no Log call in the four new classes holds anything but string literals, counts, the user id and the reply
#          word: never a unit, a label, a package or a Throwable.
# The merger's full javac / `m NowhereChooser` covers DiscardNoticeActivity's Android calls themselves.
#
# What this does NOT prove: delivery on a handset. A periodic-save discard notifying the losing device at once, and
# the next sign-in showing the record once, is the merger's device run on a beta image with NOWHERE_CONVERGE on.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-discard-notice-java.sh            # the cases and the pins
#   bash test-discard-notice-java.sh --mutate   # ... plus mutants (M1-M44 but the retired M6, M18, M31) that must each CONVICT their named check
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
MANIFEST="$root/core/chooser/AndroidManifest.xml"
TESTS="$root/core/chooser/tests/discard-notice"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "test-discard-notice-java: FAIL -- no javac/java on PATH or in $HOST_JDK; this suite did NOT run" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "test-discard-notice-java: FAIL -- no python3 for the pins" >&2; exit 2; }
"$JAVAC" -J-Djava.io.tmpdir="$W" -version 2>&1 | sed 's/^/using /'

NEW="DiscardNoticeCopy.java DiscardNoticeActivity.java DiscardNowReceiver.java DiscardNowRelay.java"
missing=0
for f in $NEW ChooserActivity.java UnarchiveService.java BackNowCycle.java DaemonReadCap.java; do
  [ -f "$SRC/$f" ] || { echo "test-discard-notice-java: FAIL -- $SRC/$f is missing"; missing=1; }
done
for f in DiscardNoticeCases.java DiscardRelayCases.java DiscardReceiverCases.java; do
  [ -f "$TESTS/$f" ] || { echo "test-discard-notice-java: FAIL -- $TESTS/$f is missing"; missing=1; }
done
[ -f "$MANIFEST" ] || { echo "test-discard-notice-java: FAIL -- $MANIFEST is missing"; missing=1; }
[ "$missing" -eq 0 ] || exit 1

# cases <src dir> <ID> [quiet]: run the case class that holds check ID against the sources in <src dir>.
# 0 pass, 1 the check ID failed, 3 did not compile or no line for ID.
cases() {
  local src=$1 id=$2 quiet=${3:-} d out cls f rc=0
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/out" "$d/nb"
  case "$id" in
    RELAY) cls=DiscardRelayCases ;;
    RECEIVER) cls=DiscardReceiverCases ;;
    *) cls=DiscardNoticeCases ;;
  esac
  local files=()
  if [ "$cls" = DiscardNoticeCases ]; then
    files=("$src/DiscardNoticeCopy.java" "$TESTS/DiscardNoticeCases.java")
  else
    while IFS= read -r f; do files+=("$f"); done < <(find "$TESTS/stubs" -name '*.java' | sort)
    for f in DiscardNowRelay.java DiscardNowReceiver.java DiscardNoticeCopy.java BackNowCycle.java DaemonReadCap.java; do
      files+=("$src/$f")
    done
    files+=("$TESTS/$cls.java")
  fi
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$d/out" "${files[@]}" 2>&1); then
    [ -z "$quiet" ] && printf '%s\n' "$out"
    rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" "com.nowhere.chooser.$cls" "$d/nb" 2>&1) || rc=$?
  [ -z "$quiet" ] && printf '%s\n' "$out"
  rm -rf "$d"
  case "$out" in *"FAIL $id "*) return 1 ;; esac
  case "$out" in *"ok $id "*) ;; *) return 3 ;; esac
  [ "$rc" -eq 0 ] && return 0
  return 3 # another check of the same class failed: not this check's verdict
}

# pin <RECV|CARD|WIRE|START|PRIV> <src dir>: 0 the pin holds, 1 it does not, 2 could not extract.
pin() {
  python3 -I - "$1" "$2" "$MANIFEST" <<'PY'
import io, os, re, sys
which, src_dir, manifest = sys.argv[1], sys.argv[2], sys.argv[3]

def read(name):
    p = os.path.join(src_dir, name)
    if not os.path.isfile(p):
        print("EXTRACTION FAILED: %s is missing" % name); sys.exit(2)
    return io.open(p, encoding='utf-8').read()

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
    """Blank the inside of every string and char literal, so braces and parens in text never count. Same length."""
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

def close_of(m, o, op='{', cl='}'):
    d = 0
    for k in range(o, len(m)):
        if m[k] == op: d += 1
        elif m[k] == cl:
            d -= 1
            if d == 0: return k
    print("EXTRACTION FAILED: unbalanced %s%s" % (op, cl)); sys.exit(2)

def body(m, sig):
    hits = list(re.finditer(sig, m, re.M))
    if len(hits) != 1:
        print("EXTRACTION FAILED: %r matches %d times" % (sig, len(hits))); sys.exit(2)
    o = m.index('{', hits[0].end() - 1)
    return o, close_of(m, o)

def header(m, src, o):
    k = o - 1
    while k >= 0 and m[k] not in ';{}': k -= 1
    return ' '.join(src[k + 1:o].split())

def fail(why):
    print("FAIL %s: %s" % (which, why)); sys.exit(1)

if which == 'RECV':
    src = strip(read('DiscardNowReceiver.java')); m = mask(src)
    o, e = body(m, r'^    static void readAndPost\(')
    b, bm = src[o:e], m[o:e]
    if 'DaemonSocket.roundTripLinesRaw("GET-DISCARD-NOW\\n" + p.cursor + "\\n", READ_CAP_MS)' not in b:
        fail("readAndPost does not send GET-DISCARD-NOW with the stored cursor p.cursor")
    if not re.search(r'DiscardNoticeCopy\.Progress p = DiscardNoticeCopy\.Progress\.load\(readText\(f\), token\);', b):
        fail("the cursor is not the stored progress")
    posts = [x.start() for x in re.finditer(r'\bpost\(', bm)]
    if len(posts) != 1: fail("readAndPost calls post( %d times, want 1" % len(posts))
    if re.search(r'\b(for|while|do)\b', bm): fail("readAndPost has a loop: at most one notification per read")
    i_post = b.find('if (!post(c, fresh)) return;')
    i_told = b.find('p.told(es);')
    i_write = b.find('writeText(f, p.serialize())')
    if i_post < 0: fail("a refused post does not return before the progress is recorded")
    if not (0 <= i_post < i_told < i_write): fail("the progress is not recorded and stored after the post")
    ro, re_ = body(m, r'^    @Override public void onReceive\(')
    r = src[ro:re_]
    if 'goAsync()' not in r or 'new Thread(' not in r or not re.search(r'finally \{\s*pr\.finish\(\);\s*\}', r):
        fail("onReceive does not run on its own thread under goAsync with finish() in a finally")
    po, pe = body(m, r'^    static boolean post\(')
    pb, pbm = src[po:pe], m[po:pe]
    nt = [x.start() for x in re.finditer(r'\bnotificationText\(', pbm)]
    if len(nt) != 1: fail("post calls notificationText( %d times, want 1" % len(nt))
    if not re.search(r'String text = DiscardNoticeCopy\.notificationText\(es, (\w+), (\w+) -> DiscardNoticeCopy\.when\(\2, zone\)\);', pb):
        fail("post does not build the text once from es, the label map and DiscardNoticeCopy.when in the session zone")
    if 'final java.util.TimeZone zone = java.util.TimeZone.getDefault();' not in pb:
        fail("the notification's time is not in the session's default zone")
    al = [x.start() for x in re.finditer(r'\bappLabel\(', pbm)]
    if len(al) != 1: fail("post calls appLabel( %d times, want 1" % len(al))
    g = re.search(r'for \(String (\w+) : DiscardNoticeCopy\.units\(es\)\) \{\s*'
                  r'if \(DiscardNoticeCopy\.packageUnit\(\1\)\) (\w+)\.put\(\1, appLabel\(c, \1\)\);\s*\}', pb)
    if not g: fail("post does not read appLabel once per distinct unit, only when DiscardNoticeCopy.packageUnit is true")
    if not re.search(r'String text = DiscardNoticeCopy\.notificationText\(es, %s,' % g.group(2), pb):
        fail("the label map read is not the one passed to notificationText")
    if not re.search(r"int (\w+) = text\.indexOf\('\\n'\);\s*String first = \1 < 0 \? text : text\.substring\(0, \1\);", pb):
        fail("the collapsed text is not the first line of the text")
    if '.setContentText(first)' not in pb: fail("setContentText is not the first line")
    if '.setStyle(new android.app.Notification.BigTextStyle().bigText(text))' not in pb:
        fail("BigTextStyle does not get the whole text")
    print("PASS RECV the receiver reads with the stored cursor and posts at most one notification per read, every entry's line")
elif which == 'CARD':
    src = strip(read('DiscardNoticeActivity.java')); m = mask(src)
    meth = {
        'check': body(m, r'^    static void check\('),
        'onCreate': body(m, r'^    @Override protected void onCreate\('),
        'onResume': body(m, r'^    @Override protected void onResume\('),
        'onSaveInstanceState': body(m, r'^    @Override protected void onSaveInstanceState\('),
        'recordShown': body(m, r'^    static void recordShown\('),
    }
    def inside(pos):
        return [k for k, (o, e) in meth.items() if o < pos < e]
    sr = [x.start() for x in re.finditer(r'DISCARD-NOTICE-SHOWN', src)]
    if len(sr) != 1 or inside(sr[0]) != ['recordShown']: fail("DISCARD-NOTICE-SHOWN is not sent from recordShown alone")
    if 'DaemonSocket.roundTrip("DISCARD-NOTICE-SHOWN\\n" + t + "\\n", READ_CAP_MS)' not in src:
        fail("recordShown does not send DISCARD-NOTICE-SHOWN\\n<minute>\\n one-line")
    decl = re.search(r'^    static void recordShown\(', m, re.M).start() + len('    static void ')
    ms = [x.start() for x in re.finditer(r'\brecordShown\(', m) if x.start() != decl]
    if not ms: fail("recordShown( is never called")
    for p in ms:
        if inside(p) != ['onResume']: fail("recordShown( is called outside onResume (%s)" % (inside(p) or 'no method'))
    ro, re_ = meth['onResume']
    rb = m[ro:re_]
    g = re.search(r'if \(!shownSent\b', rb)
    st = rb.find('shownSent = true;')
    if not g or st < 0 or not (g.start() < st < rb.find('recordShown(')):
        fail("onResume does not test !shownSent and set it before it starts recordShown")
    co, ce = meth['onCreate']
    if 'getBoolean(STATE_SHOWN_SENT' not in m[co:ce]: fail("onCreate does not restore shownSent")
    oo, oe = meth['onSaveInstanceState']
    if 'putBoolean(STATE_SHOWN_SENT' not in m[oo:oe]: fail("onSaveInstanceState does not save shownSent")
    ko, ke = meth['check']
    if 'DaemonSocket.roundTripLinesRaw("GET-DISCARD-NOTICE\\n", READ_CAP_MS)' not in src[ko:ke]:
        fail("check() does not read GET-DISCARD-NOTICE multi-line")
    if not re.search(r'static final int READ_CAP_MS = 70000;', src): fail("the read cap is not 70 s")
    if 'LandingQueue' in src: fail("the card folds into LandingQueue: that is the next slice")
    decl_l = re.search(r'^    private static String appLabel\(', m, re.M).start() + len('    private static String ')
    al = [x.start() for x in re.finditer(r'\bappLabel\(', m) if x.start() != decl_l]
    if len(al) != 1 or inside(al[0]) != ['onCreate']: fail("appLabel( is called %d times, want once, in onCreate" % len(al))
    cb = src[co:ce]
    if not re.search(r'for \(String (\w+) : DiscardNoticeCopy\.units\(es\)\) \{\s*'
                     r'if \(DiscardNoticeCopy\.packageUnit\(\1\)\) labels\.put\(\1, appLabel\(pm, \1\)\);\s*\}', cb):
        fail("onCreate does not read appLabel once per distinct unit, only when DiscardNoticeCopy.packageUnit is true")
    if 'List<DiscardNoticeCopy.Event> events = DiscardNoticeCopy.events(es);' not in cb or src.count('DiscardNoticeCopy.events(') != 1:
        fail("onCreate does not build the card from one DiscardNoticeCopy.events(es) call")
    if re.search(r'DiscardNoticeCopy\.Entry \w+ (?::|=)|\bes\.(get|iterator|forEach|stream)\(', cb):
        fail("onCreate walks the entries: the card is one block per event, not one line per entry")
    if not re.search(r'boolean\[\] was = b == null \? null : b\.getBooleanArray\(STATE_EXPANDED\);\s*'
                     r'expanded = was != null && was\.length == events\.size\(\) \? was\.clone\(\) : new boolean\[events\.size\(\)\];', cb):
        fail("onCreate does not restore which lists are expanded")
    if 'out.putBooleanArray(STATE_EXPANDED, expanded);' not in src[oo:oe]:
        fail("onSaveInstanceState does not save which lists are expanded")
    lo, le = body(m, r'^    private TextView listLine\(')
    if not re.search(r'setOnClickListener\(\w+ -> \{\s*expanded\[i\] = true;\s*v\.setText\(all\);', src[lo:le]):
        fail("a tap on a list line does not record and show the expanded list")
    if 'if (expanded[i]) { v.setText(all); return v; }' not in src[lo:le]:
        fail("a restored expanded list is not shown expanded")
    print("PASS CARD the card records the notice shown at its first onResume only, once, and shows one block per event")
elif which == 'WIRE':
    src = strip(read('ChooserActivity.java'))
    lines = [l.strip() for l in src.split('\n') if l.strip()]
    def after(a, b):
        idx = [i for i, l in enumerate(lines) if l == a]
        if len(idx) != 1: fail("%r occurs %d times, want 1" % (a, len(idx)))
        return idx[0] + 1 < len(lines) and lines[idx[0] + 1] == b
    if not after('FreeFullNotice.end(app);', 'DiscardNowRelay.end(app);'):
        fail("DiscardNowRelay.end(app); is not the line after FreeFullNotice.end(app);")
    if not after('FreeFullNotice.tick(app, uid);', 'DiscardNowRelay.tick(app, uid);'):
        fail("DiscardNowRelay.tick(app, uid); is not the line after FreeFullNotice.tick(app, uid);")
    if src.count('DiscardNowRelay.') != 2: fail("ChooserActivity calls DiscardNowRelay %d times, want 2" % src.count('DiscardNowRelay.'))
    print("PASS WIRE the relay is ticked and ended beside FreeFullNotice")
elif which == 'START':
    src = strip(read('UnarchiveService.java')); m = mask(src)
    calls = [x.start() for x in re.finditer(r'DiscardNoticeActivity\.check\(', m)]
    if len(calls) != 1: fail("DiscardNoticeActivity.check( occurs %d times, want 1" % len(calls))
    c = calls[0]
    so, sc = body(m, r'^    public int onStartCommand\(')
    if not (so < c < sc): fail("the check is not started inside onStartCommand")
    nr = re.search(r'if \(netRekick\) \{', m[so:sc])
    if not nr: fail("no if (netRekick) { block in onStartCommand")
    no = so + nr.end() - 1
    if c < close_of(m, no): fail("the check is started before the netRekick block returns")
    opens, d = [], 0
    for k in range(c, so, -1):
        if m[k] == '}': d += 1
        elif m[k] == '{':
            if d == 0: opens.append(k)
            else: d -= 1
    guard = None
    for o in opens:
        h = header(m, src, o)
        if h.startswith('if'):
            guard = (o, h); break
    if guard is None or guard[1] != 'if (!byHand)': fail("the first if around the check is not if (!byHand)")
    blk = src[guard[0]:close_of(m, guard[0]) + 1]
    if not re.search(r'Thread (\w+) = new Thread\(\(\) -> DiscardNoticeActivity\.check\((\w+)\), "nowhere-discard-notice"\);\s*\1\.setDaemon\(true\);\s*\1\.start\(\);', blk):
        fail("the check does not run on its own daemon thread")
    if not re.search(r'final android\.content\.Context dnCtx = getApplicationContext\(\);', blk):
        fail("the check does not get the application context")
    man = io.open(manifest, encoding='utf-8').read()
    man = re.sub(r'<!--.*?-->', '', man, flags=re.S)
    if not re.search(r'<activity android:name="\.DiscardNoticeActivity" android:exported="false"', man):
        fail("the manifest does not declare DiscardNoticeActivity, not exported")
    if not re.search(r'<receiver android:name="\.DiscardNowReceiver" android:exported="false"/>', man):
        fail("the manifest does not declare DiscardNowReceiver, not exported")
    print("PASS START the sign-in check starts on the switch landing only, on its own daemon thread")
elif which == 'PRIV':
    allowed = {'android', 'util', 'Log', 'i', 'w', 'e', 'd', 'v', 'none', 'n', 'fresh', 'size', 'uid', 'r', 'equals'}
    found = 0
    for f in ('DiscardNoticeCopy.java', 'DiscardNoticeActivity.java', 'DiscardNowReceiver.java', 'DiscardNowRelay.java'):
        src = strip(read(f)); m = mask(src)
        for x in re.finditer(r'\bLog\.[a-z]+\(', m):
            o = x.end() - 1
            e = close_of(m, o, '(', ')')
            arg = re.sub(r'"(?:[^"\\]|\\.)*"', '""', src[o + 1:e])
            ids = set(re.findall(r'[A-Za-z_][A-Za-z0-9_]*', arg))
            bad = sorted(ids - allowed)
            found += 1
            if bad: fail("%s: a Log line holds %s: logs hold fixed words and counts only" % (f, ', '.join(bad)))
    if found < 8: fail("only %d Log calls found: the scan is blind" % found)
    print("PASS PRIV %d Log calls hold fixed words and counts only" % found)
else:
    print("EXTRACTION FAILED: no pin %s" % which); sys.exit(2)
PY
}

fails=0
# Quiet on a pass; a failed check runs once more with its output.
for id in PARSE WORDS WON NAMES DEDUP RECORD RNOTE SYS BLOCK EVENTS WINNER DATE RELAY RECEIVER; do
  if cases "$SRC" "$id" quiet; then echo "PASS cases $id"
  else cases "$SRC" "$id" | grep -v '^ok '; echo "FAIL cases $id"; fails=$((fails + 1)); fi
done
for p in RECV CARD WIRE START PRIV; do
  pin "$p" "$SRC" || fails=$((fails + 1))
done
if [ "$fails" -ne 0 ]; then echo "test-discard-notice-java: FAIL ($fails check(s))"; exit 1; fi
echo "test-discard-notice-java: PASS"
[ "$MUTATE" = yes ] || exit 0

# --mutate: each mutant edits one file in a COPY of the sources and must make its named check fail. A mutant that
# does not apply, or a copy that does not compile, is a failure, never a conviction.
MFAILS=0
# mutate <Mn> <file> <out>: apply mutant Mn to <file>, write <out>; non-zero when it did not apply.
mutate() {
  python3 -I - "$1" "$2" "$3" <<'PY'
import io, sys
mid, src, dst = sys.argv[1], sys.argv[2], sys.argv[3]
s = io.open(src, encoding='utf-8').read()
def rep(t, old, new):
    if t.count(old) != 1:
        print("MUTANT %s DID NOT APPLY: %r occurs %d times" % (mid, old, t.count(old))); sys.exit(1)
    return t.replace(old, new)
if mid == 'M1':
    t = rep(s, 'OTHER_DEVICE = "your other device";', 'OTHER_DEVICE = "your other phone";')
elif mid == 'M2':
    t = rep(s, 'The copy from " + device(won)\n                + " was kept', 'The copy from " + won\n                + " was kept')
elif mid == 'M3':
    t = rep(s, 'if (e.minute <= cursor || told.contains(k) || !seen.add(k)) continue;',
            'if (e.minute <= cursor || !seen.add(k)) continue;')
elif mid == 'M4':
    t = rep(s, '''            Thread th = new Thread(() -> recordShown(t), "nowhere-discard-notice-shown");
            th.setDaemon(true);
            th.start();
''', '')
    t = rep(t, '            android.util.Log.i("NowhereChooser", "discard notice: showing n=" + n);\n',
            '            android.util.Log.i("NowhereChooser", "discard notice: showing n=" + n);\n'
            '            recordShown(DiscardNoticeCopy.newest(es));\n')
elif mid == 'M5':
    t = rep(s, '"discard now: told n=" + fresh.size());', '"discard now: told n=" + fresh.size() + " " + fresh.get(0).unit);')
elif mid == 'M7':
    t = rep(s, 'return lastMs < 0 || nowMs - lastMs >= POLL_MS;', 'return true;')
elif mid == 'M8':
    t = rep(s, 'if (gen != sGen) return; // the session ended while the read ran; its state is not ours', '')
elif mid == 'M9':
    t = rep(s, 'if (!END.equals(lines.get(lines.size() - 1))) return out; // NONE, ERR or a cut reply\n', '')
    t = rep(t, 'for (int i = 0; i < lines.size() - 1; i++) {', 'for (int i = 0; i < lines.size(); i++) {')
elif mid == 'M10':
    t = rep(s, 'if (!post(c, fresh)) return; // not told: keep the progress, so the next read tells them',
            'post(c, fresh);')
elif mid == 'M11':
    t = rep(s, 'if (!post(c, fresh)) return; // not told: keep the progress, so the next read tells them',
            'for (DiscardNoticeCopy.Entry x : fresh) if (!post(c, java.util.Collections.singletonList(x))) return;')
elif mid == 'M12':
    t = rep(s, '                    DiscardNowRelay.end(app); // NWP-20261220-04: the discard relay\'s stamp and latch end with the session\n', '')
elif mid == 'M13':
    t = rep(s, '''                        Thread dn = new Thread(() -> DiscardNoticeActivity.check(dnCtx), "nowhere-discard-notice");
                        dn.setDaemon(true);
                        dn.start();
''', '''                        DiscardNoticeActivity.check(dnCtx);
''')
elif mid == 'M14':
    t = rep(s, 'return n == 1;', 'return false;')
elif mid == 'M15':
    t = rep(s, "if (d.isEmpty() || d.length() > MAX_RECORD_DIGITS || d.charAt(0) == '0') return null;",
            "if (d.isEmpty() || d.length() > MAX_RECORD_DIGITS || d.equals(\"0\")) return null;")
elif mid == 'M16':
    t = rep(s, 'if (DiscardNoticeCopy.packageUnit(u)) labels.put(u, appLabel(pm, u));', 'labels.put(u, appLabel(pm, u));')
elif mid == 'M17':
    t = rep(s, '''        if (sysUnit(unit)) return sysNotKept(won, time);
        if (recordKind(unit) == null) {''', '''        if (sysUnit(unit)) return sysNotKept(won, time);
        if (true) {''')
elif mid == 'M19':
    t = rep(s, '''        StringBuilder b = new StringBuilder();
        int shown = Math.min(es.size(), NOTIFICATION_LINES);''', '''        if (units(es).size() > 1) {
            return units(es).size() + " apps were also changed on " + OTHER_DEVICE + ", so the changes made on this device were"
                    + " discarded. The copy from " + OTHER_DEVICE + " is kept.";
        }
        StringBuilder b = new StringBuilder();
        int shown = Math.min(es.size(), NOTIFICATION_LINES);''')
elif mid == 'M20':
    t = rep(s, 'return appKept(appLabel, won, THIS_DEVICE, time);', 'return appKept(appLabel, "", THIS_DEVICE, time);')
elif mid == 'M21':
    t = rep(s, 'b.append(notificationLine(e.unit, labels == null ? null : labels.get(e.unit), e.won, time.apply(e.minute)));',
            'b.append(notificationLine(e.unit, labels == null ? null : labels.get(e.unit), e.won, ""));')
elif mid == 'M22':
    t = rep(s, 'if (DiscardNoticeCopy.packageUnit(u)) labels.put(u, appLabel(c, u));', 'labels.put(u, appLabel(c, u));')
elif mid == 'M23':
    t = rep(s, 'int shown = Math.min(es.size(), NOTIFICATION_LINES);', 'int shown = es.size();')
elif mid == 'M24':
    t = rep(s, 'return recordKept(unit, won, THIS_DEVICE, time);', 'return recordKept(unit, won, device(""), time);')
    t = rep(t, 'return appKept(appLabel, won, THIS_DEVICE, time);', 'return appKept(appLabel, won, device(""), time);')
elif mid == 'M25':
    t = rep(s, 'if (recordKind(u) != null || sysUnit(u)) return true;', 'if (recordKind(u) != null) return true;')
elif mid == 'M26':
    t = rep(s, '        if (sysUnit(unit)) return sysNotKept(won, time);\n', '')
elif mid == 'M27':
    t = rep(s, 'return YOUR_ACCOUNTS + " were saved by " + device(won) + " first,', 'return YOUR_ACCOUNTS + " were saved by " + device("") + " first,')
elif mid == 'M28':
    t = rep(s, '" first, so account changes made on " + THIS_DEVICE', '" first, so account changes made on " + device("")')
elif mid == 'M29':
    t = rep(s, 'if (DiscardNoticeCopy.packageUnit(u)) labels.put(u, appLabel(c, u));',
            'if (DiscardNoticeCopy.recordKind(u) == null) labels.put(u, appLabel(c, u));')
elif mid == 'M30':
    t = rep(s, 'return "#sys".equals(u);', 'return u != null && u.startsWith("#sys");')
elif mid == 'M32':
    t = rep(s, 'String key = e.minute + "\\t" + e.lost;', 'String key = e.minute + "\\t";')
elif mid == 'M33':
    t = rep(s, 'String key = e.minute + "\\t" + e.lost;', 'String key = "\\t" + e.lost;')
elif mid == 'M34':
    t = rep(s, 'Long.compare(b.minute, a.minute)', 'Long.compare(a.minute, b.minute)')
elif mid == 'M35':
    t = rep(s, 'CARD_NAMES = 3;', 'CARD_NAMES = 4;')
elif mid == 'M36':
    t = rep(s, '(SYSTEM_PARTS.contains(u) ? it.system : it.named).add(l);', 'it.named.add(l);')
elif mid == 'M37':
    t = rep(s, 'if (l == null || l.trim().isEmpty()) it.unlabelled++;', 'if (l == null || l.trim().isEmpty()) it.named.add(app(l));')
elif mid == 'M38':
    t = rep(s, 'rest = total - shown;', 'rest = total - shown - 1;')
elif mid == 'M39':
    t = rep(s, 'ev = new Event(e.lost, e.minute)', 'ev = new Event(device(e.won), e.minute)')
elif mid == 'M40':
    t = rep(s, '(ev.lost == null || ev.lost.isEmpty()) ? ANOTHER_DEVICE : ev.lost;', 'device(ev.lost);')
elif mid == 'M41':
    t = rep(s, '"On %s at %s this profile was in use on two phones at once."', '"This profile was in use on two phones at once on %s at %s."')
elif mid == 'M42':
    t = rep(s, 'List<DiscardNoticeCopy.Event> events = DiscardNoticeCopy.events(es);',
            'List<DiscardNoticeCopy.Event> events = new ArrayList<>();\n'
            '        for (DiscardNoticeCopy.Entry x : es) events.addAll(DiscardNoticeCopy.events(java.util.Collections.singletonList(x)));')
elif mid == 'M43':
    t = rep(s, '        out.putBooleanArray(STATE_EXPANDED, expanded);\n', '')
elif mid == 'M44':
    t = rep(s, 'thisYear ? "MMM d" : "MMM d, yyyy"', '"MMM d"')
else:
    print("no mutant %s" % mid); sys.exit(2)
if t == s:
    print("MUTANT %s DID NOT APPLY: no change" % mid); sys.exit(1)
io.open(dst, 'w', encoding='utf-8').write(t)
PY
}

# convict <Mn> <check> <file> <what>: check is a case id (PARSE ... RECEIVER) or a pin (RECV CARD WIRE START PRIV).
convict() {
  local id=$1 check=$2 file=$3 what=$4 d rc
  d=$(mktemp -d -p "$W") || { echo "FAIL $id: no temp"; MFAILS=$((MFAILS + 1)); return; }
  cp -r "$SRC" "$d/src"
  if ! mutate "$id" "$SRC/$file" "$d/src/$file"; then
    echo "FAIL $id ($what): the mutant did not apply"; MFAILS=$((MFAILS + 1)); rm -rf "$d"; return
  fi
  case "$check" in
    RECV|CARD|WIRE|START|PRIV) pin "$check" "$d/src" >/dev/null; rc=$? ;;
    *) cases "$d/src" "$check" quiet; rc=$? ;;
  esac
  if [ "$rc" -eq 1 ]; then echo "CONVICTED $id by $check ($what)"
  elif [ "$rc" -eq 0 ]; then echo "SURVIVED $id ($what)"; MFAILS=$((MFAILS + 1))
  else echo "FAIL $id ($what): check $check could not run or did not fail by name (rc $rc)"; MFAILS=$((MFAILS + 1)); fi
  rm -rf "$d"
}

convict M1 WORDS DiscardNoticeCopy.java "a word says phone"
convict M2 WON DiscardNoticeCopy.java "an empty won label rendered as \"\""
convict M3 DEDUP DiscardNoticeCopy.java "the told keys dropped"
convict M4 CARD DiscardNoticeActivity.java "the notice marked shown at check() instead of onResume"
convict M5 PRIV DiscardNowReceiver.java "a Log line names the unit"
convict M7 RELAY DiscardNowRelay.java "the 60 s limit dropped"
convict M8 RELAY DiscardNowRelay.java "a read that ends after its session still sends"
convict M9 PARSE DiscardNoticeCopy.java "a reply without END accepted"
convict M10 RECEIVER DiscardNowReceiver.java "a refused post still stores the progress"
convict M11 RECV DiscardNowReceiver.java "one notification per entry"
convict M12 WIRE ChooserActivity.java "the relay not ended with the session"
convict M13 START UnarchiveService.java "the sign-in check run on the service thread"
convict M14 RNOTE DiscardNoticeCopy.java "a record unit of one edit worded in the plural"
convict M15 RECORD DiscardNoticeCopy.java "a record count with a leading zero accepted"
convict M16 CARD DiscardNoticeActivity.java "an app label read for a record unit or #sys on the card"
convict M17 RNOTE DiscardNoticeCopy.java "a notification's record entry given the app sentence"
convict M19 WORDS DiscardNoticeCopy.java "the old count-only sentence kept for several units"
convict M20 WORDS DiscardNoticeCopy.java "the won device dropped from a notification line"
convict M21 WORDS DiscardNoticeCopy.java "the time dropped from a notification line"
convict M22 RECV DiscardNowReceiver.java "an app label read for a record unit"
convict M23 WORDS DiscardNoticeCopy.java "the 8-line cap removed"
convict M24 RNOTE DiscardNoticeCopy.java "this device's own loss worded as device(lost): your other device"
convict M25 SYS DiscardNoticeCopy.java "unitOk refuses #sys, so its line drops"
convict M26 SYS DiscardNoticeCopy.java "a #sys notification entry given the app sentence (An app ...)"
convict M27 SYS DiscardNoticeCopy.java "the winner dropped from the #sys notification line"
convict M28 SYS DiscardNoticeCopy.java "the #sys notification's this device worded as device(lost): your other device"
convict M29 RECV DiscardNowReceiver.java "an app label read for a #sys unit"
convict M30 SYS DiscardNoticeCopy.java "sysUnit matches any #sys prefix, so #sys:1 is kept"
convict M32 EVENTS DiscardNoticeCopy.java "the grouping ignores the losing device"
convict M33 EVENTS DiscardNoticeCopy.java "the grouping ignores the minute"
convict M34 EVENTS DiscardNoticeCopy.java "the oldest event first"
convict M35 BLOCK DiscardNoticeCopy.java "a fourth name in the list line"
convict M36 BLOCK DiscardNoticeCopy.java "a system part named in the list line"
convict M37 BLOCK DiscardNoticeCopy.java "an unlabelled app named An app in the list line"
convict M38 BLOCK DiscardNoticeCopy.java "the count off by one"
convict M39 WINNER DiscardNoticeCopy.java "the heading names the winner, device(won)"
convict M40 WINNER DiscardNoticeCopy.java "an empty lost label worded your other device"
convict M41 DATE DiscardNoticeCopy.java "the date after the sentence"
convict M42 CARD DiscardNoticeActivity.java "one block per entry again"
convict M43 CARD DiscardNoticeActivity.java "the expanded lists forgotten on a rotation"
convict M44 DATE DiscardNoticeCopy.java "the year of an earlier year dropped"

if [ "$MFAILS" -ne 0 ]; then echo "FAIL: $MFAILS mutant check(s) failed"; exit 1; fi
echo "OK: all 41 mutants convicted"
