#!/usr/bin/env bash
# test-free-full-java.sh [--mutate] -- NWP-20261218-10: "the free 1 GB is full" in the chooser (FreeFullNotice.java).
# Backlog row "The gateway refuses a free profile's renewal as "free quota exceeded" while the phone shows it well
# under its 1 GB ..." (Chester 2026-11-25: a notice at the refusal, and a line on Profile's Data tab).
#
# WHAT IT PROVES. C1-C6 compile the REAL FreeFullNotice against android stubs written into the work dir and RUN it:
# only an exact FULL or OK reply counts (C1); the Data tab line shows only on FULL (C2); the latch posts once per
# change to FULL, UNKNOWN changes nothing, OK re-arms it (C3); a background read is due at once, then not before 10
# minutes (C4); tick() reads nothing with the screen off, never two at once, posts one notice over repeated FULL
# polls, drops a reply for a session that ended, and end() cancels the notice (C5); the tap table (C6). Pins P1-P2
# read the comment-stripped ChooserActivity and ProfileActivity: the watcher calls end() in its no-session branch and
# tick() in the live one (P1); the Data tab's plan card reads dataLine, relabels the plan button START_PLAN, keeps
# "What's using space", and Profile honours OPEN_DATA (P2).
# What it does NOT prove: delivery of the notice on a handset, or that a tap opens the Data tab (the merger's check).
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS (exit 2).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/src/com/nowhere/chooser"
MUTATE=no; [ "${1:-}" = "--mutate" ] && MUTATE=yes
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- this suite did NOT run and does not skip" >&2; exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 for the pins" >&2; exit 2; }

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT

stub() { mkdir -p "$(dirname "$W/stubs/$1")"; cat > "$W/stubs/$1"; }
stub android/content/Context.java <<'J'
package android.content;
public class Context {
    public static int interactive = 1; // 1 on, 0 off, -1 no PowerManager
    public int user;
    public Context(int user) { this.user = user; }
    public String getPackageName() { return "com.nowhere.chooser"; }
    public Context createContextAsUser(android.os.UserHandle h, int flags) { return new Context(h.id); }
    @SuppressWarnings("unchecked")
    public <T> T getSystemService(Class<T> c) {
        if (c == android.os.PowerManager.class) return interactive < 0 ? null : (T) new android.os.PowerManager(interactive == 1);
        if (c == android.app.NotificationManager.class) return (T) new android.app.NotificationManager(user);
        return null;
    }
}
J
stub android/content/Intent.java <<'J'
package android.content;
public class Intent {
    public static final int FLAG_ACTIVITY_NEW_TASK = 0x10000000, FLAG_ACTIVITY_SINGLE_TOP = 0x20000000;
    public String cls; public int flags; public java.util.Map<String, String> extras = new java.util.HashMap<>();
    public Intent setClassName(Context c, String n) { cls = n; return this; }
    public Intent putExtra(String k, String v) { extras.put(k, v); return this; }
    public Intent addFlags(int f) { flags |= f; return this; }
}
J
stub android/app/PendingIntent.java <<'J'
package android.app;
public class PendingIntent {
    public static final int FLAG_UPDATE_CURRENT = 0x08000000, FLAG_IMMUTABLE = 0x04000000;
    public android.content.Intent intent; public int request;
    public static PendingIntent getActivity(android.content.Context c, int req, android.content.Intent i, int f) {
        PendingIntent p = new PendingIntent(); p.intent = i; p.request = req; return p;
    }
}
J
stub android/app/NotificationChannel.java <<'J'
package android.app;
public class NotificationChannel {
    public NotificationChannel(String id, CharSequence name, int imp) {}
    public void setDescription(String d) {}
}
J
stub android/app/NotificationManager.java <<'J'
package android.app;
public class NotificationManager {
    public static final int IMPORTANCE_DEFAULT = 3;
    public static final java.util.List<String> LOG = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static volatile Notification last;
    final int user;
    public NotificationManager(int user) { this.user = user; }
    public void createNotificationChannel(NotificationChannel c) {}
    public void notify(int id, Notification n) { last = n; LOG.add("notify " + user + " " + id); }
    public void cancel(int id) { LOG.add("cancel " + user + " " + id); }
}
J
stub android/app/Notification.java <<'J'
package android.app;
public class Notification {
    public CharSequence title, text; public PendingIntent content;
    public static class Style {}
    public static class BigTextStyle extends Style { public BigTextStyle bigText(CharSequence c) { return this; } }
    public static class Builder {
        final Notification n = new Notification();
        public Builder(android.content.Context c, String ch) {}
        public Builder setSmallIcon(int i) { return this; }
        public Builder setContentTitle(CharSequence c) { n.title = c; return this; }
        public Builder setContentText(CharSequence c) { n.text = c; return this; }
        public Builder setStyle(Style s) { return this; }
        public Builder setContentIntent(PendingIntent p) { n.content = p; return this; }
        public Builder setAutoCancel(boolean b) { return this; }
        public Notification build() { return n; }
    }
}
J
stub android/os/UserHandle.java <<'J'
package android.os;
public class UserHandle { public final int id; UserHandle(int i) { id = i; } public static UserHandle of(int i) { return new UserHandle(i); } }
J
stub android/os/SystemClock.java <<'J'
package android.os;
public class SystemClock { public static volatile long now = 1000; public static long elapsedRealtime() { return now; } }
J
stub android/os/PowerManager.java <<'J'
package android.os;
public class PowerManager { final boolean on; public PowerManager(boolean on) { this.on = on; } public boolean isInteractive() { return on; } }
J
stub android/util/Log.java <<'J'
package android.util;
public class Log { public static int w(String t, String m, Throwable e) { return 0; } }
J
stub com/nowhere/chooser/R.java <<'J'
package com.nowhere.chooser;
public final class R { public static final class drawable { public static final int ic_backup_warn = 1; } }
J
stub com/nowhere/chooser/LandingLine.java <<'J'
package com.nowhere.chooser;
final class LandingLine { static final String EXTRA_OPEN = "nowhere.profile.open"; }
J
stub com/nowhere/chooser/DaemonSocket.java <<'J'
package com.nowhere.chooser;
final class DaemonSocket {
    static volatile String reply = "FULL\n";
    static final java.util.concurrent.atomic.AtomicInteger CALLS = new java.util.concurrent.atomic.AtomicInteger();
    static final java.util.concurrent.Semaphore GATE = new java.util.concurrent.Semaphore(1000);
    static String roundTrip(String msg, int cap) {
        CALLS.incrementAndGet();
        GATE.acquireUninterruptibly();
        if (!"FREE-FULL\n".equals(msg)) return "ERR\n";
        return reply;
    }
}
J
cat > "$W/FreeFullCases.java" <<'J'
package com.nowhere.chooser;
import android.app.NotificationManager;
import android.content.Context;
public class FreeFullCases {
    static int fails;
    static void check(String id, boolean ok, String what) {
        if (!ok) { fails++; System.out.println("--- FAIL " + id + ": " + what); }
    }
    static void settle() throws Exception {
        for (int i = 0; i < 200; i++) { Thread.sleep(5); if (Thread.getAllStackTraces().keySet().stream().noneMatch(t -> "nowhere-free-full".equals(t.getName()))) return; }
    }
    public static void main(String[] a) throws Exception {
        // C1: only an exact FULL or OK line counts
        check("C1", FreeFullNotice.FULL.equals(FreeFullNotice.parse("FULL\n")), "FULL\\n is FULL");
        check("C1", FreeFullNotice.OK.equals(FreeFullNotice.parse("OK\n")), "OK\\n is OK");
        for (String r : new String[] {null, "", "UNKNOWN\n", "FULL 42\n", "FULLY\n", "ERR\n", "NONE\n", " FULL\n"})
            check("C1", FreeFullNotice.UNKNOWN.equals(FreeFullNotice.parse(r)), "reply " + r + " is UNKNOWN");
        // C2: the Data tab line only on FULL
        check("C2", FreeFullNotice.DATA_LINE.equals(FreeFullNotice.dataLine("FULL\n")), "FULL shows the line");
        for (String r : new String[] {"OK\n", "UNKNOWN\n", null, "FULL 42\n"})
            check("C2", FreeFullNotice.dataLine(r) == null, "no line for " + r);
        // C3: the latch
        FreeFullNotice.Latch l = new FreeFullNotice.Latch();
        String[] in = {"FULL", "FULL", "UNKNOWN", "FULL", "OK", "OK", "UNKNOWN", "FULL"};
        FreeFullNotice.Act[] want = {FreeFullNotice.Act.POST, FreeFullNotice.Act.NONE, FreeFullNotice.Act.NONE,
                FreeFullNotice.Act.NONE, FreeFullNotice.Act.CANCEL, FreeFullNotice.Act.NONE, FreeFullNotice.Act.NONE,
                FreeFullNotice.Act.POST};
        for (int i = 0; i < in.length; i++)
            check("C3", l.on(in[i]) == want[i], "step " + i + " (" + in[i + 0] + ") wants " + want[i]);
        // C4: the 10-minute interval
        check("C4", FreeFullNotice.POLL_MS == 600_000L, "POLL_MS is 10 minutes, got " + FreeFullNotice.POLL_MS);
        check("C4", FreeFullNotice.due(5, -1), "the first read is due at once");
        check("C4", !FreeFullNotice.due(FreeFullNotice.POLL_MS - 1, 0), "not due before 10 minutes");
        check("C4", FreeFullNotice.due(FreeFullNotice.POLL_MS, 0), "due at 10 minutes");
        // C5: tick, apply, end
        Context app = new Context(0);
        Context.interactive = 0;
        FreeFullNotice.tick(app, 10); settle();
        check("C5", DaemonSocket.CALLS.get() == 0, "a screen-off tick read FREE-FULL");
        Context.interactive = -1;
        FreeFullNotice.tick(app, 10); settle();
        check("C5", DaemonSocket.CALLS.get() == 0, "a tick with no PowerManager read FREE-FULL");
        Context.interactive = 1;
        DaemonSocket.GATE.drainPermits();
        FreeFullNotice.tick(app, 10);
        Thread.sleep(50);
        android.os.SystemClock.now += FreeFullNotice.POLL_MS;
        FreeFullNotice.tick(app, 10);
        Thread.sleep(50);
        check("C5", DaemonSocket.CALLS.get() == 1, "two reads at once, got " + DaemonSocket.CALLS.get());
        DaemonSocket.GATE.release(1000); settle();
        check("C5", NotificationManager.LOG.equals(java.util.List.of("notify 10 " + FreeFullNotice.NOTIF_ID)),
                "one notice in user 10 after the first FULL, got " + NotificationManager.LOG);
        check("C5", NotificationManager.last != null && FreeFullNotice.TITLE.equals(NotificationManager.last.title)
                && FreeFullNotice.TEXT.equals(NotificationManager.last.text), "the notice carries TITLE and TEXT");
        check("C5", NotificationManager.last != null && NotificationManager.last.content != null
                && FreeFullNotice.OPEN_DATA.equals(NotificationManager.last.content.intent.extras.get(LandingLine.EXTRA_OPEN))
                && "com.nowhere.chooser.ProfileActivity".equals(NotificationManager.last.content.intent.cls),
                "a tap opens Profile with OPEN_DATA");
        for (int i = 0; i < 3; i++) { android.os.SystemClock.now += FreeFullNotice.POLL_MS; FreeFullNotice.tick(app, 10); settle(); }
        check("C5", DaemonSocket.CALLS.get() == 4, "one read per 10 minutes, got " + DaemonSocket.CALLS.get());
        check("C5", NotificationManager.LOG.size() == 1, "repeated FULL polls posted again: " + NotificationManager.LOG);
        DaemonSocket.reply = "UNKNOWN\n";
        android.os.SystemClock.now += FreeFullNotice.POLL_MS; FreeFullNotice.tick(app, 10); settle();
        DaemonSocket.reply = "FULL\n";
        android.os.SystemClock.now += FreeFullNotice.POLL_MS; FreeFullNotice.tick(app, 10); settle();
        check("C5", NotificationManager.LOG.size() == 1, "an UNKNOWN between two FULL replies posted again: " + NotificationManager.LOG);
        FreeFullNotice.end(app);
        check("C5", NotificationManager.LOG.size() == 2 && NotificationManager.LOG.get(1).equals("cancel 10 " + FreeFullNotice.NOTIF_ID),
                "end() cancels the notice in user 10: " + NotificationManager.LOG);
        // a reply for an ended session is dropped
        NotificationManager.LOG.clear();
        FreeFullNotice.tick(app, 11); settle(); // session 11: one notice
        NotificationManager.LOG.clear();
        FreeFullNotice.end(app);
        NotificationManager.LOG.clear();
        FreeFullNotice.tick(app, 12); settle(); // session 12: posts its own
        NotificationManager.LOG.clear();
        FreeFullNotice.end(app); NotificationManager.LOG.clear();
        Context.interactive = 0;
        FreeFullNotice.tick(app, 13); // session 13 begins (screen off: no read)
        FreeFullNotice.apply(app, 12, FreeFullNotice.FULL); // a late reply of session 12
        check("C5", NotificationManager.LOG.isEmpty(), "a late reply of an ended session posted: " + NotificationManager.LOG);
        // C6: the tap table
        check("C6", FreeFullNotice.tap(null, true, true) == FreeFullNotice.Tap.NONE, "no extra -> NONE");
        check("C6", FreeFullNotice.tap("update", true, true) == FreeFullNotice.Tap.NONE, "another extra -> NONE");
        check("C6", FreeFullNotice.tap(FreeFullNotice.OPEN_DATA, false, true) == FreeFullNotice.Tap.WAIT, "before the probe -> WAIT");
        check("C6", FreeFullNotice.tap(FreeFullNotice.OPEN_DATA, true, false) == FreeFullNotice.Tap.DROP, "no Data tab -> DROP");
        check("C6", FreeFullNotice.tap(FreeFullNotice.OPEN_DATA, true, true) == FreeFullNotice.Tap.OPEN, "Data tab -> OPEN");
        System.out.println(fails == 0 ? "PASS cases C1-C6" : fails + " case check(s) failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
J

# cases <FreeFullNotice.java> -> 0 pass, 1 a case failed, 2 it did not compile
cases() {
  local out="$W/out.$RANDOM"
  rm -rf "$out"; mkdir -p "$out"
  if ! "$JAVAC" -nowarn -d "$out" -sourcepath "$W/stubs" $(find "$W/stubs" -name '*.java') "$1" "$W/FreeFullCases.java" >"$out.log" 2>&1; then
    cat "$out.log"; return 2
  fi
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$out" com.nowhere.chooser.FreeFullCases
}

# pins <ChooserActivity.java> <ProfileActivity.java> -> 0 hold, 1 a pin failed
pins() {
  python3 -I - "$1" "$2" <<'PY'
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
ch, pr = (strip(open(p, encoding='utf-8').read()) for p in sys.argv[1:3])
fails = 0
def pin(pid, ok, what):
    global fails
    if not ok: fails += 1; print('--- FAIL %s: %s' % (pid, what))
m = re.search(r'private void startSyncStatusWatcher\(\)', ch)
body = ch[m.start():m.start() + 20000] if m else ''
gate = re.search(r'if \(uid < 0\) \{(.*?)\n\s*continue;\s*\n\s*\}', body, re.S)
pin('P1', gate is not None and 'FreeFullNotice.end(app);' in gate.group(1), "the no-session branch does not call FreeFullNotice.end(app)")
after = body[gate.end():gate.end() + 400] if gate else ''
pin('P1', 'FreeFullNotice.tick(app, uid);' in after, "the live branch does not call FreeFullNotice.tick(app, uid)")
m = re.search(r'private void buildStorageCard\(', pr)
card = pr[m.start():m.start() + 20000] if m else ''
pin('P2', 'FreeFullNotice.dataLine(DaemonSocket.roundTrip("FREE-FULL\\n"' in card, "the plan card does not read FREE-FULL through dataLine")
pin('P2', 'planBtn.setText(FreeFullNotice.START_PLAN);' in card, "the plan button is not relabelled START_PLAN")
pin('P2', re.search(r'planRow\.addView\(planBtn,', card) is not None and 'secondaryButton("What\'s using space", () -> showStorageBreakdown())' in card,
    "the plan card lost its plan action or \"What's using space\"")
pin('P2', re.search(r'freeFull\.setVisibility\(View\.GONE\);', card) is not None, "the line is not hidden until FULL")
pin('P2', pr.count('openDataIfAsked();') >= 2 and 'if (act == FreeFullNotice.Tap.OPEN) showData();' in pr,
    "Profile does not honour OPEN_DATA from onNewIntent and after the probe")
print('PASS pins P1-P2' if fails == 0 else '%d pin(s) failed' % fails)
sys.exit(1 if fails else 0)
PY
}

run_all() { # <notice> <chooser> <profile>
  local rc=0
  cases "$1" || rc=1
  pins "$2" "$3" || rc=1
  return $rc
}

NOTICE="$SRC/FreeFullNotice.java"; CHOOSER="$SRC/ChooserActivity.java"; PROFILE="$SRC/ProfileActivity.java"
run_all "$NOTICE" "$CHOOSER" "$PROFILE" || { echo "FAIL: test-free-full-java.sh"; exit 1; }
[ "$MUTATE" = yes ] || { echo "PASS: test-free-full-java.sh"; exit 0; }

FAILS=0
# mutate <label> <which: notice|chooser|profile> <old> <new>: a broken copy that must FAIL its named assertion
mutate() {
  local lbl="$1" which="$2" old="$3" new="$4" src copy res n c p
  case "$which" in notice) src="$NOTICE" ;; chooser) src="$CHOOSER" ;; profile) src="$PROFILE" ;; esac
  copy="$(mktemp -d -p "$W")/$(basename "$src")"
  if ! F="$src" C="$copy" OLD="$old" NEW="$new" python3 -I -c "
import os
s = open(os.environ['F'], encoding='utf-8').read()
n = s.count(os.environ['OLD'])
if n != 1: raise SystemExit('anchor matched %d times' % n)
open(os.environ['C'], 'w', encoding='utf-8').write(s.replace(os.environ['OLD'], os.environ['NEW'], 1))"; then
    echo "  INERT     $lbl -- the mutation did not apply"; FAILS=$((FAILS+1)); return
  fi
  n="$NOTICE"; c="$CHOOSER"; p="$PROFILE"
  case "$which" in notice) n="$copy" ;; chooser) c="$copy" ;; profile) p="$copy" ;; esac
  res=$(run_all "$n" "$c" "$p" 2>&1)
  if [[ "$res" == *"--- FAIL"* ]]; then
    echo "  convicted $lbl"
  else
    echo "  SURVIVED  $lbl"; printf '%s\n' "$res" | tail -5 | sed 's/^/    /'; FAILS=$((FAILS+1))
  fi
}
# M1: convicted by C3 step 1 and C5 "repeated FULL polls posted again".
mutate "M1 a notice on every FULL poll" notice 'if (posted) return Act.NONE;' ''
# M2: convicted by C3 step 7 (FULL after OK posts).
mutate "M2 OK does not re-arm the latch" notice '                posted = false;
                return Act.CANCEL;' '                return Act.CANCEL;'
# M3: convicted by C3 steps 3 and C5 "an UNKNOWN between two FULL replies posted again".
mutate "M3 UNKNOWN resets the latch" notice 'return Act.NONE; // UNKNOWN' 'posted = false; return Act.NONE; // UNKNOWN'
# M4: convicted by C4 "POLL_MS is 10 minutes" and "not due before 10 minutes".
mutate "M4 a 1-minute interval" notice 'POLL_MS = 10L * 60 * 1000;' 'POLL_MS = 1L * 60 * 1000;'
# M5: convicted by C5 "a screen-off tick read FREE-FULL".
mutate "M5 a read with the screen off" notice ' || !screenOn(app)) return;' ') return;'
# M6: convicted by C5 "two reads at once".
mutate "M6 overlapping reads" notice 'if (sInFlight || !due' 'if (!due'
# M7: convicted by C5 "a late reply of an ended session posted".
mutate "M7 a stale session's reply applied" notice '            if (uid != sUid) return;
            act' '            act'
# M8: convicted by C2 "no line for OK".
mutate "M8 the Data tab line on every reply" notice 'return FULL.equals(parse(reply)) ? DATA_LINE : null;' 'return DATA_LINE;'
# M9: convicted by C1 "reply FULL 42 is UNKNOWN".
mutate "M9 a FULL prefix counts" notice 'if (FULL.equals(r)) return FULL;' 'if (r.startsWith(FULL)) return FULL;'
# M10: convicted by C5 "end() cancels the notice".
mutate "M10 end() leaves the notice up" notice 'if (sUid >= 0 && sLatch.posted) cancel(app, sUid);' ''
# M11: convicted by P1 "the no-session branch does not call FreeFullNotice.end(app)".
mutate "M11 the watcher never ends the session" chooser 'FreeFullNotice.end(app); //' '//'
# M12: convicted by P2 "the plan button is not relabelled START_PLAN".
mutate "M12 no Start a plan label" profile 'planBtn.setText(FreeFullNotice.START_PLAN);' ''
[ "$FAILS" -eq 0 ] && echo "== all mutations convicted" || { echo "== $FAILS mutation(s) not convicted"; exit 1; }
