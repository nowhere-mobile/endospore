#!/usr/bin/env bash
# test-converge-swap-java.sh [--mutate] -- NWP-20261220-08: the convergence swap's "not on screen" trigger in the
# chooser (ConvergeSwap, ConvergeSwapReceiver, ConvergeSwapRelay). Backlog rows "❌❌ TWO SIGNED-IN HANDSETS DESTROY
# EACH OTHER'S APP DATA, ON THE SHIPPED DEFAULT ..." and "⚠⚠ TELL THE USER WHEN A DIVERGENT COPY WAS DISCARDED ...";
# decision docs/product-decisions.md 2026-11-17, answer 1 ("swaps in the saved copy the next time the app is not on
# screen"). core/agent/test-converge-swap.sh is the agent's half; no chooser suite covered CONVERGE-SWAP before this.
#
# WHAT IT PROVES. core/chooser/tests/converge-swap/run.sh compiles the REAL three classes against android stubs and runs
# ConvergeSwapCases: the GET-DISCARD-NOW parse keeps valid package units only (parse-units); the GET-BEHIND parse keeps the
# order and the words, and what it cannot read is never "no app" (parse-behind); swapped apps and apps with
# three tries are not pending (swapped-filter, attempt-cap); the on-screen rule over event sequences (usage-order,
# absent-package, empty-query, null-manager, screen-off, delayed-screen-off); a landed-save trigger with the screen off
# swaps whatever the usage data reads, because each pass reads the screen state itself (landed-screen-off); only an exact OK records a swap (ok-only);
# a new user serial clears the record (session-reset); the broadcast is finished before any swap (broadcast-finish);
# triggers at once never run two swaps at once (serialized-worker); no log line names a package (private-logs); the
# relay's 60 s poll, stamp change, screen-off and end (relay-hooks). Pins P1-P3 read the comment-stripped sources:
# ChooserActivity calls the relay after FreeFullNotice.tick/end (only other relays' calls may sit between) and in the
# user-0 screen-off path (P1); the receiver
# sends CONVERGE-SWAP once, for a package ConvergeSwap returned, records OK only, and onReceive never runs a pass (P2);
# no Log call takes a package-bearing variable (P3).
# What it does NOT prove: usage access, broadcast delivery or the swap itself on a handset (the merger's device run).
#
# It needs a JDK, and it FAILS when there is none (exit 2): a Java suite that skips would read green on a runner that
# never ran it.
set -uo pipefail
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-converge-swap-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 for the pins and mutants" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export JAVAC JAVA W TMPDIR="$W"
SRC="$ROOT/core/chooser/src/com/nowhere/chooser"
RUN="$ROOT/core/chooser/tests/converge-swap/run.sh"
POL="$SRC/ConvergeSwap.java"; REC="$SRC/ConvergeSwapReceiver.java"; REL="$SRC/ConvergeSwapRelay.java"
BNC="$SRC/BackNowCycle.java"; CHO="$SRC/ChooserActivity.java"

# pins <ConvergeSwap> <Receiver> <Relay> <ChooserActivity> -> 0 hold, 1 a pin failed
pins() {
  python3 -I - "$@" <<'PY'
import re, sys
def strip(src):
    out = []; i = 0; n = len(src)
    while i < n:
        c = src[i]
        if c in '"\'':
            j = i + 1
            while j < n and src[j] != c:
                j += 2 if src[j] == '\\' else 1
            out.append(src[i:j + 1]); i = j + 1; continue
        if src.startswith('//', i):
            j = src.find('\n', i); i = n if j < 0 else j; continue
        if src.startswith('/*', i):
            j = src.find('*/', i + 2); i = n if j < 0 else j + 2; out.append(' '); continue
        out.append(c); i += 1
    return ''.join(out)
def read(p):
    try: return strip(open(p, encoding='utf-8').read())
    except OSError: return ''
pol, rec, rel, ch = (read(p) for p in sys.argv[1:5])
fails = 0
def pin(pid, ok, what):
    global fails
    if not ok: fails += 1; print('--- FAIL %s: %s' % (pid, what))
def body(src, sig):
    m = re.search(sig, src)
    if not m: return ''
    i = src.find('{', m.end() - 1); d = 0
    for j in range(i, len(src)):
        if src[j] == '{': d += 1
        elif src[j] == '}':
            d -= 1
            if d == 0: return src[i:j + 1]
    return ''
# P1: the three ChooserActivity calls
w = body(ch, r'private void startSyncStatusWatcher\(\)')
pin('P1', re.search(r'FreeFullNotice\.end\(app\);\s*(?:\w+Relay\.end\(app\);\s*)*ConvergeSwapRelay\.end\(app\);\s*continue;', w) is not None,
    'the watcher\'s no-session branch does not call ConvergeSwapRelay.end(app) beside FreeFullNotice.end(app)')
pin('P1', re.search(r'FreeFullNotice\.tick\(app, uid\);\s*(?:\w+Relay\.tick\(app, uid\);\s*)*ConvergeSwapRelay\.tick\(app, uid\);', w) is not None,
    'the watcher\'s live branch does not call ConvergeSwapRelay.tick(app, uid) beside FreeFullNotice.tick(app, uid)')
iw = body(ch, r'private static void armIdleWatcher\(')
so = re.search(r'sScreenOn = false;(.*?)if \(!sessionLive', iw, re.S)
pin('P1', so is not None and 'ConvergeSwapRelay.screenOff(appCtx);' in so.group(1),
    'the user-0 ACTION_SCREEN_OFF handling does not call ConvergeSwapRelay.screenOff(appCtx) before its early return')
pin('P1', ch.count('ConvergeSwapRelay.') == 3, 'ChooserActivity calls the relay %d times, want 3' % ch.count('ConvergeSwapRelay.'))
# P2: the receiver's swap
rp = body(rec, r'static void runPass\(')
pin('P2', rec.count('"CONVERGE-SWAP\\n"') == 1 and '"CONVERGE-SWAP\\n" + pkg + "\\n"' in rp,
    'CONVERGE-SWAP is not sent once, from runPass, for pkg')
pin('P2', re.search(r'List<String> todo = ConvergeSwap\.pending\(units, st\.swapped, st\.attempts\);', rp) is not None
    and re.search(r'for \(String pkg : todo\)', rp) is not None
    and re.search(r'if \(!ConvergeSwap\.swapNow\(pkg, off, usageEvents\(app, since\)\)\) \{\s*waiting\+\+;\s*continue;', rp) is not None,
    'the swap loop is not over ConvergeSwap.pending, gated by ConvergeSwap.swapNow')
pin('P2', rec.count('st.swapped.add(pkg);') == 1 and re.search(r'if \(ConvergeSwap\.ok\(r\)\) \{\s*st\.swapped\.add\(pkg\);', rp) is not None,
    'a swap is recorded outside if (ConvergeSwap.ok(r))')
orc = body(rec, r'public void onReceive\(')
pin('P2', 'runPass(' not in orc and 'pr.finish();' in orc, 'onReceive runs a pass or never finishes its PendingResult')
pin('P2', 'Executors.newSingleThreadExecutor' in rec and rec.count('runPass(') == 2, 'the swaps do not run on one worker')
# P3: no Log call takes a package-bearing variable
bad = re.compile(r'\b(pkg|units|todo|u|r|reply|reply\w*|line|text|st|a)\b')
for name, src in (('ConvergeSwap', pol), ('ConvergeSwapReceiver', rec), ('ConvergeSwapRelay', rel)):
    for m in re.finditer(r'Log\.[a-z]+\((.*?)\);', src, re.S):
        pin('P3', not bad.search(m.group(1)), '%s logs a variable: Log(%s)' % (name, m.group(1).strip()[:80]))
print('PASS pins P1-P3' if fails == 0 else '%d pin(s) failed' % fails)
sys.exit(1 if fails else 0)
PY
}

# run_all <ConvergeSwap> <Receiver> <Relay> <ChooserActivity> -> 0 pass, 1 a check failed, 3 a mutant did not compile
run_all() {
  local rc=0 c
  bash "$RUN" "$1" "$2" "$3" "$BNC"; c=$?
  [ "$c" -eq 0 ] || rc=$c
  pins "$1" "$2" "$3" "$4" || { [ "$rc" -eq 0 ] && rc=1; }
  return "$rc"
}

"$JAVAC" -version 2>&1 | sed 's/^/using /'
run_all "$POL" "$REC" "$REL" "$CHO" || { echo "FAIL: test-converge-swap-java.sh"; exit 1; }
[ "$MUTATE" = yes ] || { echo "PASS: test-converge-swap-java.sh"; exit 0; }

echo "== mutations (each must be CONVICTED by its named check; a mutant that does not apply or compile is a failure)"
FAILS=0
# mutate <label> <check> <pol|rec|rel|cho> <old> <new>
mutate() {
  local lbl="$1" want="$2" which="$3" old="$4" new="$5" src copy res rc p r l c
  case "$which" in pol) src="$POL" ;; rec) src="$REC" ;; rel) src="$REL" ;; cho) src="$CHO" ;; esac
  copy="$(mktemp -d -p "$W")/$(basename "$src")"
  if ! F="$src" C="$copy" OLD="$old" NEW="$new" python3 -I -c "
import os
s = open(os.environ['F'], encoding='utf-8').read()
n = s.count(os.environ['OLD'])
if n != 1: raise SystemExit('anchor matched %d times' % n)
open(os.environ['C'], 'w', encoding='utf-8').write(s.replace(os.environ['OLD'], os.environ['NEW'], 1))"; then
    echo "  INERT     $lbl -- the mutation did not apply"; FAILS=$((FAILS+1)); return
  fi
  p="$POL"; r="$REC"; l="$REL"; c="$CHO"
  case "$which" in pol) p="$copy" ;; rec) r="$copy" ;; rel) l="$copy" ;; cho) c="$copy" ;; esac
  res=$(run_all "$p" "$r" "$l" "$c" 2>&1); rc=$?
  if [ "$rc" -eq 3 ]; then
    echo "  BROKEN    $lbl -- the mutant did not compile"; FAILS=$((FAILS+1))
  elif [[ "$res" == *"--- FAIL $want:"* ]]; then
    echo "  convicted $lbl (by $want)"
  else
    echo "  SURVIVED  $lbl (want --- FAIL $want)"; printf '%s\n' "$res" | tail -5 | sed 's/^/    /'; FAILS=$((FAILS+1))
  fi
}
mutate "M1 swap while resumed" usage-order pol \
  'return !last.containsValue(ACTIVITY_RESUMED);' 'return true;'
mutate "M2 an ERR recorded as swapped" ok-only rec \
  'if (ConvergeSwap.ok(r)) {' 'if (r != null) {'
mutate "M3 the attempt cap removed" attempt-cap pol \
  'if (n != null && n >= MAX_ATTEMPTS) continue;' ''
mutate "M4 a null manager read as off screen" null-manager pol \
  'if (events == null) return false;' 'if (events == null) return true;'
mutate "M5 a Log naming the package" private-logs rec \
  '                Integer n = st.attempts.get(pkg);' '                android.util.Log.i(TAG, "converge-swap: swap " + pkg);
                Integer n = st.attempts.get(pkg);'
mutate "M6 an empty event query read as off screen" empty-query pol \
  'if (events.isEmpty()) return false;' 'if (events.isEmpty()) return true;'
mutate "M7 a swap run inside goAsync before finish()" broadcast-finish rec \
  '                pr.finish(); // the broadcast ends here: no swap runs under its budget
            }
            if (units != null && !units.isEmpty()) enqueue(app, units);' '            }
            if (units != null && !units.isEmpty()) runPass(app, units);
            pr.finish();'
mutate "M8 the watcher never ends the relay" P1 cho \
  'ConvergeSwapRelay.end(app); //' '//'
mutate "M9 no swap trigger at screen off" P1 cho \
  'ConvergeSwapRelay.screenOff(appCtx); //' '//'
mutate "M10 the relay sends on an unchanged stamp" relay-hooks rel \
  'send = gen == sGen && v >= 0 && v != sStamp;' 'send = gen == sGen && v >= 0;'
mutate "M11 two swap workers" serialized-worker rec \
  'if (submit) WORKER.execute(ConvergeSwapReceiver::drain);' 'new Thread(() -> runPass(app, units)).start();'
mutate "M12 the screen state read only on a screen-off trigger" landed-screen-off rec \
  'boolean off = !interactive(app);' 'boolean off = false;'
mutate "B1 a GET-BEHIND reply with no END read as no app" parse-behind pol \
  '        if (!"END".equals(reply.get(reply.size() - 1).trim())) return null;
        LinkedHashMap<String, Integer> out = new LinkedHashMap<>();' '        if (!"END".equals(reply.get(reply.size() - 1).trim())) return new LinkedHashMap<>();
        LinkedHashMap<String, Integer> out = new LinkedHashMap<>();'
mutate "B2 an unknown word read past" parse-behind pol \
  'IDLE : KEYS;' 'IDLE : 0;'
mutate "B3 a line that names no package read past" parse-behind pol \
  'if (!validPkg(f[0])) return null;' 'if (!validPkg(f[0])) continue;'
[ "$FAILS" -eq 0 ] && echo "== all mutations convicted" || { echo "== $FAILS mutation(s) not convicted"; exit 1; }
