#!/usr/bin/env bash
# test-media-health-java.sh [--mutate] -- the media-health rule: a hung media service fires, a slow or busy phone does
# not, and the notice's Fix sends only MEDIA-RESTART (NWP-20261202-26). Since NWP-20261227-08 also the chooser's other
# health rule, `sweep-stalled` (SweepHealth): a stopped Auto sweep gets a notice with Fix, then Sign out.
#
# WHY THIS IS COMMITTED. Backlog row "The phone does not notice when the session's media service stops answering,
# although restarting it brings back the alarm list, the Gallery and shared storage at once" (§B). The decision of
# record (docs/product-decisions.md, 2026-11-08) says a rule never repairs on its own and the user decides. MediaHealth
# is pure, so javac compiles the real file with no stubs and the cases drive its probe with fake Callables: a hung one
# waits on a latch that is never released, a slow one sleeps 200 ms under the 5000 ms limit, an error one throws.
# MediaFixReceiver compiles against small android.* stubs. The PINS read the sources as data.
#
# SWEEP-STALLED (NWP-20261227-08). Backlog row "The phone does not notice when the Auto sweep stops installing apps"
# (it diagnoses "P1: An Auto sweep stalls after its first fetch and no app installs for the rest of the session ...").
# SweepHealth is pure: javac compiles the real file with its cases H1-H14 alone, no stubs, on a fake clock.
# SweepHealthReceiver and SweepHealthRelay compile against the same android.* stubs, with a stub UnarchiveService and
# DaemonSocket, for the notice cases (P-S9 among them) and the relay's schedule (R1-R4). The P-S pins read
# SweepHealthReceiver.java, SweepHealthRelay.java, UnarchiveService.java, ChooserActivity.java, ProfileActivity.java and
# AndroidManifest.xml as data; --mutate plants into SweepHealth.java, SweepHealthReceiver.java, UnarchiveService.java
# and ProfileActivity.java (S1-S20). NWP-20270104-03 (H12-H14, P-S14, S15-S20): a stuck pass (abandoned, its thread
# not unwound; UnarchiveService.sweepStuck) gets Sign out alone after SweepHealth.STUCK_MS, since its Fix only joins it.
#
# Every java run is under `timeout 60`: a probe that ignores its wait limit hangs on a hung Callable, and the guard
# reports HANG (rc 124) as a failure.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS.
#
#   bash test-media-health-java.sh            # the cases and the pins
#   bash test-media-health-java.sh --mutate   # ... plus broken copies that must each be convicted by a named assertion
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
DIR="$root/core/chooser/src/com/nowhere/chooser"
MH="$DIR/MediaHealth.java"
MR="$DIR/MediaFixReceiver.java"
CH="$DIR/ChooserActivity.java"
PA="$DIR/ProfileActivity.java"
MF="$root/core/chooser/AndroidManifest.xml"
SH="$DIR/SweepHealth.java"
SR="$DIR/SweepHealthReceiver.java"
SL="$DIR/SweepHealthRelay.java"
US="$DIR/UnarchiveService.java"
SJ="$DIR/SweepJoin.java"
HN="$DIR/HealthNotice.java"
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
export TMPDIR="$W"
"$JAVAC" -J-Djava.io.tmpdir="$W" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
command -v perl >/dev/null 2>&1 || { echo "FAIL: the pins need perl, and there is none -- refusing to report" >&2; exit 2; }
command -v timeout >/dev/null 2>&1 || { echo "FAIL: the hang guard needs timeout, and there is none" >&2; exit 2; }
for f in "$MH" "$MR" "$CH" "$PA" "$MF" "$SH" "$SR" "$SL" "$US" "$SJ" "$HN"; do [ -f "$f" ] || { echo "FAIL: $f is missing"; exit 1; }; done

# The android.* stubs: just enough to compile MediaFixReceiver, and to read back what it built.
STUBS="$W/stubs"; mkdir -p "$STUBS/android/app" "$STUBS/android/content" "$STUBS/android/util" "$STUBS/android/graphics/drawable" "$STUBS/android/os"
cat > "$STUBS/android/util/Log.java" <<'EOF'
package android.util;
public class Log {
    public static final java.util.List<String> lines = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static int i(String t, String m) { lines.add(m); System.out.println("LOG " + m); return 0; }
    public static int w(String t, String m, Throwable e) { lines.add(m); System.out.println("LOGW " + m + " " + e); return 0; }
    public static int w(String t, String m) { lines.add(m); System.out.println("LOGW " + m); return 0; }
}
EOF
cat > "$STUBS/android/graphics/drawable/Icon.java" <<'EOF'
package android.graphics.drawable;
public class Icon {}
EOF
cat > "$STUBS/android/content/Context.java" <<'EOF'
package android.content;
public class Context {
    public final int user;
    public Context(int u) { user = u; }
    public <T> T getSystemService(Class<T> c) { return c.cast(new android.app.NotificationManager(this)); }
    // NWP-20261227-08: the relay's sends, and a start a receiver must never make.
    public static final java.util.List<String> sends = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static volatile boolean failSend;
    public void sendBroadcastAsUser(Intent i, android.os.UserHandle u) {
        if (failSend) throw new SecurityException("refused");
        sends.add((i.target == null ? "null" : i.target.getSimpleName()) + "@" + u.id);
    }
    public Object startForegroundService(Intent i) { return null; }
}
EOF
cat > "$STUBS/android/content/Intent.java" <<'EOF'
package android.content;
public class Intent {
    public static final int FLAG_ACTIVITY_NEW_TASK = 0x10000000;
    public Class<?> target; public String action, className; public int flags;
    public final java.util.Map<String, Object> extras = new java.util.TreeMap<>();
    public Intent() {}
    public Intent(Context c, Class<?> t) { target = t; }
    public Intent setAction(String a) { action = a; return this; }
    public String getAction() { return action; }
    public Intent putExtra(String k, boolean v) { extras.put(k, v); return this; }
    public Intent setClassName(Context c, String n) { className = n; return this; }
    public Intent addFlags(int f) { flags |= f; return this; }
}
EOF
cat > "$STUBS/android/content/BroadcastReceiver.java" <<'EOF'
package android.content;
public abstract class BroadcastReceiver {
    public static class PendingResult { public final java.util.concurrent.CountDownLatch finished = new java.util.concurrent.CountDownLatch(1); public void finish() { finished.countDown(); } }
    public static volatile PendingResult last;
    public final PendingResult goAsync() { last = new PendingResult(); return last; }
    public abstract void onReceive(Context c, Intent i);
}
EOF
cat > "$STUBS/android/app/PendingIntent.java" <<'EOF'
package android.app;
public class PendingIntent {
    public static final int FLAG_UPDATE_CURRENT = 1, FLAG_IMMUTABLE = 2;
    public final String kind; public final int user; public final android.content.Intent intent; public final int flags;
    PendingIntent(String k, android.content.Context c, android.content.Intent i, int f) { kind = k; user = c.user; intent = i; flags = f; }
    public static PendingIntent getBroadcast(android.content.Context c, int r, android.content.Intent i, int f) { return new PendingIntent("broadcast", c, i, f); }
    public static PendingIntent getForegroundService(android.content.Context c, int r, android.content.Intent i, int f) { return new PendingIntent("fgservice", c, i, f); }
    public static PendingIntent getActivity(android.content.Context c, int r, android.content.Intent i, int f) { return new PendingIntent("activity", c, i, f); }
}
EOF
cat > "$STUBS/android/app/NotificationChannel.java" <<'EOF'
package android.app;
public class NotificationChannel { public final String id; public final int importance; public NotificationChannel(String i, CharSequence n, int imp) { id = i; importance = imp; } public void setDescription(String d) {} }
EOF
cat > "$STUBS/android/app/NotificationManager.java" <<'EOF'
package android.app;
public class NotificationManager {
    public static final int IMPORTANCE_DEFAULT = 3;
    public static int lastUser = -1, posts = 0, cancels = 0, lastId = -1; public static String lastChannel; public static Notification last;
    final android.content.Context c;
    public NotificationManager(android.content.Context c) { this.c = c; }
    public void createNotificationChannel(NotificationChannel ch) { lastChannel = ch.id; }
    public void notify(int id, Notification n) { posts++; lastUser = c.user; lastId = id; last = n; }
    public void cancel(int id) { cancels++; lastUser = c.user; lastId = id; }
    public static void reset() { lastUser = -1; posts = 0; cancels = 0; lastId = -1; lastChannel = null; last = null; }
}
EOF
cat > "$STUBS/android/app/Notification.java" <<'EOF'
package android.app;
import java.util.*;
public class Notification {
    public List<Action> actions = new ArrayList<>(); public CharSequence title, text; public boolean alertOnce, ongoing; public String channel;
    public static class Style {}
    public static class BigTextStyle extends Style { public CharSequence big; public BigTextStyle bigText(CharSequence c) { big = c; return this; } }
    public static class Action {
        public CharSequence title; public PendingIntent intent;
        public static class Builder { Action a = new Action(); public Builder(android.graphics.drawable.Icon i, CharSequence t, PendingIntent p) { a.title = t; a.intent = p; } public Action build() { return a; } }
    }
    public static class Builder {
        Notification n = new Notification();
        public Builder(android.content.Context c, String ch) { n.channel = ch; }
        public Builder setSmallIcon(int i) { return this; }
        public Builder setContentTitle(CharSequence c) { n.title = c; return this; }
        public Builder setContentText(CharSequence c) { n.text = c; return this; }
        public Builder setStyle(Style s) { return this; }
        public Builder addAction(Action a) { n.actions.add(a); return this; }
        public Builder setOnlyAlertOnce(boolean b) { n.alertOnce = b; return this; }
        public Builder setOngoing(boolean b) { n.ongoing = b; return this; }
        public Builder setShowWhen(boolean b) { return this; }
        public Notification build() { return n; }
    }
}
EOF
cat > "$STUBS/android/os/SystemClock.java" <<'EOF'
package android.os;
public class SystemClock { public static volatile long now; public static long elapsedRealtime() { return now; } }
EOF
cat > "$STUBS/android/os/UserHandle.java" <<'EOF'
package android.os;
public class UserHandle { public final int id; UserHandle(int i) { id = i; } public static UserHandle of(int i) { return new UserHandle(i); } }
EOF

CASES="$W/MediaHealthCases.java"
cat > "$CASES" <<'EOF'
package com.nowhere.chooser;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import android.app.*;
import android.content.*;
public class MediaHealthCases {
    static int failed = 0;
    static void eq(String name, Object got, Object want) {
        if (!Objects.equals(got, want)) { System.out.println("--- FAIL " + name + ": got " + got + ", want " + want); failed++; }
        else System.out.println("ok   " + name);
    }
    static final List<CountDownLatch> latches = new ArrayList<>();
    static CountDownLatch latch() { CountDownLatch l = new CountDownLatch(1); latches.add(l); return l; }
    static Callable<Object> hung(final CountDownLatch l) { return () -> { l.await(); return null; }; }
    static final Callable<Object> ANSWER = () -> null;
    static final Callable<Object> SLOW = () -> { Thread.sleep(200); return null; };
    static final Callable<Object> THROWS = () -> { throw new SecurityException("refused"); };
    static final long HUNG_LIMIT = 300;

    /** One check run, as the watcher's check thread does it: probe the session, then user 0, count, decide. */
    static int run(Callable<?> s, Callable<?> o, long limit, AtomicReference<Thread> sr, AtomicReference<Thread> or, int[] misses) {
        int session = MediaHealth.probe(s, limit, sr);
        int owner = MediaHealth.probe(o, limit, or);
        misses[0] = MediaHealth.nextMisses(misses[0], session, owner);
        return MediaHealth.offer(misses[0], session);
    }
    static AtomicReference<Thread> ref() { return new AtomicReference<>(); }
    static boolean joined(AtomicReference<Thread> r) throws InterruptedException {
        Thread t = r.get();
        if (t == null) return true;
        t.join(2000);
        return !t.isAlive();
    }

    public static void main(String[] a) throws Exception {
        final int FIRE = MediaHealth.FIRE, KEEP = MediaHealth.KEEP, CANCEL = MediaHealth.CANCEL;
        eq("the three outcomes are distinct", new HashSet<>(Arrays.asList(MediaHealth.ANSWERED, MediaHealth.TIMED_OUT, MediaHealth.ERROR)).size(), 3);
        eq("the three offers are distinct", new HashSet<>(Arrays.asList(KEEP, FIRE, CANCEL)).size(), 3);
        eq("PROBE_LIMIT_MS is 5000", MediaHealth.PROBE_LIMIT_MS, 5000L);
        eq("CHECK_EVERY_MS is 5 minutes", MediaHealth.CHECK_EVERY_MS, 300000L);

        { String n = "hung session, owner answering: no FIRE on run 1, FIRE on run 2";
          AtomicReference<Thread> sr = ref(), or = ref(); int[] m = {0}; CountDownLatch ls = latch();
          int o1 = run(hung(ls), ANSWER, HUNG_LIMIT, sr, or, m);
          if (o1 == FIRE) { System.out.println("--- FAIL " + n + ": run 1 fired"); failed++; }
          int o2 = run(hung(ls), ANSWER, HUNG_LIMIT, sr, or, m);
          if (o1 != FIRE && o2 == FIRE) System.out.println("ok   " + n);
          else if (o2 != FIRE) { System.out.println("--- FAIL " + n + ": run 2 did not fire (" + o2 + ")"); failed++; } }

        { String n = "hung session, owner ERROR: FIRE on run 2";
          AtomicReference<Thread> sr = ref(), or = ref(); int[] m = {0}; CountDownLatch ls = latch();
          int o1 = run(hung(ls), THROWS, HUNG_LIMIT, sr, or, m);
          int o2 = run(hung(ls), THROWS, HUNG_LIMIT, sr, or, m);
          eq(n, o1 + "," + o2, KEEP + "," + FIRE); }

        { String n = "slow session never fires";
          AtomicReference<Thread> sr = ref(), or = ref(); int[] m = {0}; boolean fired = false;
          for (int i = 0; i < 3; i++) if (run(SLOW, ANSWER, MediaHealth.PROBE_LIMIT_MS, sr, or, m) != CANCEL) fired = true;
          eq(n, fired + " misses=" + m[0], "false misses=0"); }

        { String n = "one miss then an answer never fires";
          AtomicReference<Thread> sr = ref(), or = ref(); int[] m = {0}; CountDownLatch ls = latch();
          int o1 = run(hung(ls), ANSWER, HUNG_LIMIT, sr, or, m);
          int c1 = m[0];
          ls.countDown();
          if (!joined(sr)) { System.out.println("--- FAIL " + n + ": the run-1 session thread did not end"); failed++; }
          int o2 = run(ANSWER, ANSWER, HUNG_LIMIT, sr, or, m);
          eq(n, o1 + "," + c1 + "," + o2 + "," + m[0], KEEP + ",1," + CANCEL + ",0"); }

        { String n = "session and owner both time out: never fires and resets the count";
          AtomicReference<Thread> sr = ref(), or = ref(); int[] m = {0}; CountDownLatch ls = latch(), lo = latch();
          int o1 = run(hung(ls), ANSWER, HUNG_LIMIT, sr, or, m);
          if (m[0] != 1 || o1 == FIRE) { System.out.println("--- FAIL " + n + ": run 1 count " + m[0] + " offer " + o1); failed++; }
          int o2 = run(hung(ls), hung(lo), HUNG_LIMIT, sr, or, m);
          boolean ok2 = m[0] == 0 && o2 != FIRE;
          if (!ok2) { System.out.println("--- FAIL " + n + ": run 2 count " + m[0] + " offer " + o2); failed++; }
          lo.countDown();
          if (!joined(or)) { System.out.println("--- FAIL " + n + ": the run-2 owner thread did not end"); failed++; }
          int o3 = run(hung(ls), ANSWER, HUNG_LIMIT, sr, or, m);
          boolean ok3 = m[0] == 1 && o3 == KEEP;
          if (!ok3) { System.out.println("--- FAIL " + n + ": run 3 count " + m[0] + " offer " + o3); failed++; }
          if (ok2 && ok3) System.out.println("ok   " + n + " (counts 1, 0, 1)"); }

        { String n = "a session exception never fires";
          AtomicReference<Thread> sr = ref(), or = ref(); int[] m = {0}; boolean fired = false;
          for (int i = 0; i < 3; i++) if (run(THROWS, ANSWER, HUNG_LIMIT, sr, or, m) == FIRE) fired = true;
          eq(n, fired + " misses=" + m[0], "false misses=0");
          eq("a session exception is ERROR", MediaHealth.probe(THROWS, HUNG_LIMIT, ref()), MediaHealth.ERROR); }

        { String n = "a stuck probe blocks a second probe: TIMED_OUT, Callable not invoked";
          final AtomicInteger calls = new AtomicInteger(); final CountDownLatch l = latch();
          Callable<Object> c = () -> { calls.incrementAndGet(); l.await(); return null; };
          AtomicReference<Thread> r = ref();
          int p1 = MediaHealth.probe(c, HUNG_LIMIT, r);
          int p2 = MediaHealth.probe(c, HUNG_LIMIT, r);
          eq(n, p1 + "," + p2 + " calls=" + calls.get(), MediaHealth.TIMED_OUT + "," + MediaHealth.TIMED_OUT + " calls=1"); }

        { String n = "concurrent probes on one reference start one query (64 callers at once, 5 rounds)";
          final AtomicInteger calls = new AtomicInteger(); final CountDownLatch l = latch();
          final Callable<Object> c = () -> { calls.incrementAndGet(); l.await(); return null; };
          String worst = "";
          for (int round = 0; round < 5; round++) {
              calls.set(0);
              final AtomicReference<Thread> r = ref(); final CountDownLatch go = new CountDownLatch(1);
              final AtomicInteger notTimedOut = new AtomicInteger();
              List<Thread> callers = new ArrayList<>();
              for (int i = 0; i < 64; i++) {
                  Thread th = new Thread(() -> {
                      try { go.await(); } catch (InterruptedException e) { return; }
                      if (MediaHealth.probe(c, HUNG_LIMIT, r) != MediaHealth.TIMED_OUT) notTimedOut.incrementAndGet();
                  });
                  th.setDaemon(true); th.start(); callers.add(th);
              }
              go.countDown();
              for (Thread th : callers) th.join(10000);
              if (calls.get() != 1 || notTimedOut.get() != 0) { worst = "round " + round + " calls=" + calls.get() + " not-timed-out=" + notTimedOut.get(); break; }
          }
          eq(n, worst, ""); }

        eq("a probe that answers clears its reference", MediaHealth.probe(ANSWER, HUNG_LIMIT, ref()), MediaHealth.ANSWERED);
        eq("offer CANCEL on an answer", MediaHealth.offer(5, MediaHealth.ANSWERED), CANCEL);
        eq("offer CANCEL on an error", MediaHealth.offer(0, MediaHealth.ERROR), CANCEL);
        eq("offer KEEP on one miss", MediaHealth.offer(1, MediaHealth.TIMED_OUT), KEEP);

        eq("fixAccepted: QUEUED", MediaHealth.fixAccepted("QUEUED"), true);
        eq("fixAccepted: DENIED", MediaHealth.fixAccepted("DENIED"), false);
        eq("fixAccepted: ERR-NOSESSION", MediaHealth.fixAccepted("ERR-NOSESSION"), false);
        eq("fixAccepted: BLANK (a daemon without MEDIA-RESTART)", MediaHealth.fixAccepted("BLANK"), false);
        eq("fixAccepted: empty (no daemon)", MediaHealth.fixAccepted(""), false);
        eq("fixAccepted: null", MediaHealth.fixAccepted(null), false);

        eq("reportValue answered", MediaHealth.reportValue(MediaHealth.ANSWERED, 12), "answered ms=12");
        eq("reportValue timeout", MediaHealth.reportValue(MediaHealth.TIMED_OUT, 5003), "timeout ms=5000");
        eq("reportValue error", MediaHealth.reportValue(MediaHealth.ERROR, 3), "error");
        eq("logLine FIRING", MediaHealth.logLine(true, MediaHealth.TIMED_OUT, MediaHealth.ANSWERED, 2),
                "media health: FIRING (session=timeout owner=answered misses=2)");
        eq("logLine CLEAR", MediaHealth.logLine(false, MediaHealth.ANSWERED, MediaHealth.ERROR, 0),
                "media health: CLEAR (session=answered owner=error misses=0)");

        // MediaFixReceiver: the Fix sends only MEDIA-RESTART; a refusal re-posts without Fix and cancels nothing.
        for (String reply : new String[]{"DENIED", "ERR-NOSESSION", "BLANK", ""}) {
            String n = "fix refused re-posts without Fix (" + (reply.isEmpty() ? "no reply" : reply) + ")";
            fix(reply);
            eq(n + ": sends MEDIA-RESTART only", DaemonSocket.sent, Arrays.asList("MEDIA-RESTART\n"));
            eq(n + ": read cap 20 s", DaemonSocket.lastCap, 20000);
            eq(n + ": one post, no cancel", NotificationManager.posts + "/" + NotificationManager.cancels, "1/0");
            Notification nt = NotificationManager.last;
            eq(n, nt == null ? "none" : nt.actions.size() + " " + nt.text, "0 " + MediaHealth.BODY_NO_FIX);
            eq(n + ": the id", NotificationManager.lastId, 0x0D27);
            eq(n + ": the roamed user", NotificationManager.lastUser, 11);
            eq(n + ": logs the fixed code", android.util.Log.lines.contains("media health: fix refused"), true);
        }
        fix("QUEUED");
        eq("fix QUEUED changes nothing", NotificationManager.posts + "/" + NotificationManager.cancels + " "
                + android.util.Log.lines.contains("media health: fix refused"), "0/0 false");
        eq("fix QUEUED logs the reply word", android.util.Log.lines.contains("media fix -> QUEUED"), true);

        NotificationManager.reset();
        MediaFixReceiver.post(new Context(11), true);
        Notification nt = NotificationManager.last;
        eq("post with Fix: one action", nt.actions.size(), 1);
        eq("post with Fix: the action is Fix", nt.actions.get(0).title, MediaHealth.FIX);
        eq("post with Fix: the title and body", nt.title + " / " + nt.text, MediaHealth.TITLE + " / " + MediaHealth.BODY);
        PendingIntent pi = nt.actions.get(0).intent;
        eq("Fix is a broadcast", pi.kind, "broadcast");
        eq("Fix fires in the roamed user", pi.user, 11);
        eq("Fix targets MediaFixReceiver", pi.intent.target, MediaFixReceiver.class);
        eq("Fix is immutable", (pi.flags & PendingIntent.FLAG_IMMUTABLE) != 0, true);
        eq("the notice is dismissible", nt.ongoing, false);
        eq("the notice alerts once", nt.alertOnce, true);
        eq("the notice rides the health channel", nt.channel + " " + NotificationManager.lastChannel, "nowhere.health nowhere.health");
        eq("the notice id is 0x0D27", NotificationManager.lastId, 0x0D27);
        eq("the notice goes to the roamed user", NotificationManager.lastUser, 11);

        for (CountDownLatch l : latches) l.countDown();
        if (failed > 0) { System.out.println(failed + " case(s) failed"); System.exit(1); }
        System.out.println("all cases passed");
    }

    static void fix(String reply) throws Exception {
        NotificationManager.reset(); android.util.Log.lines.clear(); DaemonSocket.sent.clear(); DaemonSocket.lastCap = -1;
        DaemonSocket.reply = reply;
        new MediaFixReceiver().onReceive(new Context(11), new Intent());
        if (!BroadcastReceiver.last.finished.await(10, TimeUnit.SECONDS)) { System.out.println("--- FAIL the receiver did not finish"); failed++; }
    }
}
EOF

# run <MediaHealth> <MediaFixReceiver> -> 0 pass, 1 a case failed or HANG, 3 compile.
run() {
  local d p rc
  d=$(mktemp -d -p "$W"); p="$d/com/nowhere/chooser"; mkdir -p "$p"
  cp "$1" "$p/MediaHealth.java"; cp "$2" "$p/MediaFixReceiver.java"; cp "$CASES" "$p/MediaHealthCases.java"
  cat > "$p/R.java" <<'EOF'
package com.nowhere.chooser;
class R { static class drawable { static final int ic_backup_warn = 1; } }
EOF
  cat > "$p/DaemonSocket.java" <<'EOF'
package com.nowhere.chooser;
class DaemonSocket {
    static final java.util.List<String> sent = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    static volatile int lastCap = -1;
    static volatile String reply = "";
    static String roundTrip(String m, int cap) { sent.add(m); lastCap = cap; return reply; }
}
EOF
  "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$d/out" $(find "$STUBS" "$p" -name '*.java') || return 3
  timeout 60 "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/out" com.nowhere.chooser.MediaHealthCases; rc=$?
  if [ "$rc" = 124 ]; then echo "HANG: the cases did not finish inside the 60 s guard"; return 1; fi
  [ "$rc" = 0 ] || return 1
}

# ---- sweep-stalled (NWP-20261227-08) ----
SCASES="$W/SweepHealthCases.java"
cat > "$SCASES" <<'EOF'
package com.nowhere.chooser;
import java.util.*;
public class SweepHealthCases {
    static int failed = 0;
    static void eq(String name, Object got, Object want) {
        if (!Objects.equals(got, want)) { System.out.println("--- FAIL " + name + ": got " + got + ", want " + want); failed++; }
        else System.out.println("ok   " + name);
    }
    static final long S = 1000L, M = 60 * S;
    static final int NONE = SweepHealth.NONE, FIX = SweepHealth.FIX_ONLY, BOTH = SweepHealth.FIX_AND_SIGN_OUT,
            ALONE = SweepHealth.SIGN_OUT_ONLY;
    /** An applicable check: apps pending, the network allows, no hold, a sweep running. */
    static int ok(long now) { return SweepHealth.check(true, true, false, true, now); }
    /** The same check with the pass stuck (abandoned, its thread not unwound). */
    static int st(long now) { return SweepHealth.check(true, true, false, true, true, now); }
    static String offers(int... o) { StringBuilder b = new StringBuilder(); for (int x : o) b.append(x).append(','); return b.toString(); }

    public static void main(String[] a) {
        eq("QUIET_MS is 20 minutes", SweepHealth.QUIET_MS, 20 * M);
        eq("CHECK_EVERY_MS is 5 minutes", SweepHealth.CHECK_EVERY_MS, 5 * M);
        eq("RECHECK_AFTER_FIX_MS is 5 minutes", SweepHealth.RECHECK_AFTER_FIX_MS, 5 * M);
        eq("STUCK_MS is 2 minutes", SweepHealth.STUCK_MS, 2 * M);
        eq("the ids", SweepHealth.NOTIF_ID + "," + SweepHealth.FIX_REQUEST, 0x0A32 + "," + 0x0A33);
        eq("the four offers are distinct", new HashSet<>(Arrays.asList(NONE, FIX, BOTH, ALONE)).size(), 4);
        eq("the Fix action", SweepHealth.ACTION_FIX, "com.nowhere.chooser.SWEEP_HEALTH_FIX");

        SweepHealth.reset();
        eq("UNMEASURED before the first check", SweepHealth.reportValue(0), "UNMEASURED quiet_s=0 fix=none running=0 finished=0 stuck=0");

        // H1: a pass began at 0 and nothing moved since.
        SweepHealth.reset(); SweepHealth.passBegan(0);
        eq("H1 applicable, quiet 19 min 59 s -> NONE, 20 min -> FIX_ONLY", offers(ok(0), ok(20 * M - S), ok(20 * M)), offers(NONE, NONE, FIX));

        // H2: an advance moves the quiet start.
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        SweepHealth.advance(15 * M);
        eq("H2 advance at 15 min, check at 25 min -> NONE, at 35 min -> FIX_ONLY", offers(ok(25 * M), ok(35 * M)), offers(NONE, FIX));

        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        eq("H3 held -> NONE", SweepHealth.check(true, true, true, true, 30 * M), NONE);
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        eq("H4 the network does not allow -> NONE", SweepHealth.check(true, false, false, true, 30 * M), NONE);
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        eq("H5 nothing pending -> NONE", SweepHealth.check(false, true, false, true, 30 * M), NONE);

        // H6: the last pass worked through its list; its failed apps are SweepFailNotice's.
        SweepHealth.reset(); SweepHealth.passBegan(0); SweepHealth.passEnded(false, 0);
        eq("H6 idle after a clean pass end -> NONE", offers(SweepHealth.check(true, true, false, false, 0),
                SweepHealth.check(true, true, false, false, 20 * M), SweepHealth.check(true, true, false, false, 60 * M)), offers(NONE, NONE, NONE));

        // H7: an abandoned pass is not finished.
        SweepHealth.reset(); SweepHealth.passBegan(0); SweepHealth.passEnded(true, 0);
        eq("H7 idle after an abandoned pass -> fires at 20 min", offers(SweepHealth.check(true, true, false, false, 0),
                SweepHealth.check(true, true, false, false, 20 * M - S), SweepHealth.check(true, true, false, false, 20 * M)), offers(NONE, NONE, FIX));

        // H8: Sign out joins Fix only when a check at least 5 minutes after the Fix still fires.
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        int h8a = ok(20 * M); SweepHealth.noteFix(20 * M);
        eq("H8 firing, Fix, 4 min 59 s later -> FIX_ONLY, 5 min -> FIX_AND_SIGN_OUT", offers(h8a, ok(25 * M - S), ok(25 * M)), offers(FIX, FIX, BOTH));

        // H9: the Fix started a pass: clear, and the Fix is forgotten.
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        int h9a = ok(20 * M); SweepHealth.noteFix(20 * M); SweepHealth.passBegan(21 * M);
        eq("H9 a pass begun after the Fix -> NONE, and the Fix is forgotten", offers(h9a, ok(26 * M), ok(41 * M), ok(47 * M)), offers(FIX, NONE, FIX, FIX));

        // H10: a fresh process (no advance): the first check starts the quiet time.
        SweepHealth.reset();
        eq("H10 first check of a fresh process -> NONE until 20 min after it", offers(ok(100 * M), ok(120 * M - S), ok(120 * M)), offers(NONE, NONE, FIX));

        // H12: stuck from the first firing check: that check offers today's offer, a check STUCK_MS or more later Sign
        // out alone; a not-stuck firing check offers Fix again and forgets the stuck start, so the next stuck check waits
        // STUCK_MS again.
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        eq("H12 stuck at 20 min -> FIX_ONLY, 22 min -> SIGN_OUT_ONLY, not stuck 23 min -> FIX_ONLY, stuck 24 min -> FIX_ONLY, 26 min -> SIGN_OUT_ONLY",
                offers(st(20 * M), st(22 * M), ok(23 * M), st(24 * M), st(26 * M)), offers(FIX, ALONE, FIX, FIX, ALONE));

        // H13: stuck while CLEAR or NOT_APPLICABLE offers NONE and forgets the stuck start.
        SweepHealth.reset(); SweepHealth.passBegan(0);
        int h13a = st(0), h13b = st(20 * M); SweepHealth.advance(21 * M);
        int h13c = st(22 * M), h13d = st(41 * M), h13e = st(43 * M);
        int h13f = SweepHealth.check(true, true, true, true, true, 44 * M);
        int h13g = st(45 * M), h13h = st(65 * M), h13i = st(67 * M);
        eq("H13 stuck: CLEAR -> NONE, fires -> FIX_ONLY, an advance (CLEAR) -> NONE and forgets, fires -> FIX_ONLY then"
                + " SIGN_OUT_ONLY, held -> NONE and forgets, fires again -> FIX_ONLY then SIGN_OUT_ONLY",
                offers(h13a, h13b, h13c, h13d, h13e, h13f, h13g, h13h, h13i), offers(NONE, FIX, NONE, FIX, ALONE, NONE, NONE, FIX, ALONE));

        // H14: a check 1 min 59 s after the first stuck check still offers today's offer, FIX_AND_SIGN_OUT included.
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        int h14a = st(20 * M), h14b = st(22 * M - S), h14c = st(22 * M);
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0); ok(20 * M); SweepHealth.noteFix(20 * M);
        int h14d = st(25 * M), h14e = st(27 * M - S), h14f = st(27 * M);
        eq("H14 stuck 1 min 59 s -> today's offer (FIX_ONLY, FIX_AND_SIGN_OUT), 2 min -> SIGN_OUT_ONLY",
                offers(h14a, h14b, h14c, h14d, h14e, h14f), offers(FIX, FIX, ALONE, BOTH, BOTH, ALONE));

        // H11: the report value's fields are fixed.
        String re = "^(FIRING|CLEAR|NOT-APPLICABLE|UNMEASURED) quiet_s=\\d+ (fix_age=\\d+|fix=none) running=[01] finished=[01] stuck=[01]$";
        List<String> vals = new ArrayList<>();
        SweepHealth.reset(); vals.add(SweepHealth.reportValue(5 * M));
        SweepHealth.passBegan(0); ok(0); vals.add(SweepHealth.reportValue(3 * M));
        ok(20 * M); SweepHealth.noteFix(20 * M); vals.add(SweepHealth.reportValue(22 * M));
        SweepHealth.check(true, true, true, false, 23 * M); vals.add(SweepHealth.reportValue(23 * M));
        SweepHealth.check(true, true, false, true, true, 24 * M); vals.add(SweepHealth.reportValue(24 * M));
        String bad = "";
        for (String v : vals) if (!v.matches(re)) bad += "[" + v + "]";
        eq("H11 reportValue carries only the fixed fields", bad, "");
        eq("H11 the firing value", vals.get(2), "FIRING quiet_s=1320 fix_age=120 running=1 finished=0 stuck=0");
        eq("H11 a not-applicable check forgets the Fix", vals.get(3), "NOT-APPLICABLE quiet_s=0 fix=none running=0 finished=0 stuck=0");
        eq("H11 the last check's stuck input", vals.get(4), "CLEAR quiet_s=0 fix=none running=1 finished=0 stuck=1");

        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        String l0 = SweepHealth.takeLog(); ok(5 * M); String l1 = SweepHealth.takeLog(); ok(20 * M); String l2 = SweepHealth.takeLog();
        eq("logLine on a verdict change only", (l0 != null) + "," + (l1 == null) + "," + l2,
                "true,true,sweep health: FIRING (quiet_s=1200 pending=1 net=1 held=0 running=1 finished=0 stuck=0)");

        // A change of the offer to or from SIGN_OUT_ONLY logs once, with the verdict unchanged (FIRING).
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0); ok(20 * M); SweepHealth.takeLog();
        st(21 * M); String k0 = SweepHealth.takeLog(); st(23 * M); String k1 = SweepHealth.takeLog();
        st(28 * M); String k2 = SweepHealth.takeLog(); ok(33 * M); String k3 = SweepHealth.takeLog();
        ok(38 * M); String k4 = SweepHealth.takeLog();
        eq("logLine on a change to or from SIGN_OUT_ONLY only", k0 + " / " + k1 + " / " + k2 + " / " + k3 + " / " + k4,
                "null / sweep health: FIRING (quiet_s=1380 pending=1 net=1 held=0 running=1 finished=0 stuck=1) / null"
                + " / sweep health: FIRING (quiet_s=1980 pending=1 net=1 held=0 running=1 finished=0 stuck=0) / null");

        if (failed > 0) { System.out.println(failed + " case(s) failed"); System.exit(1); }
        System.out.println("all sweep-health cases passed");
    }
}
EOF

RCASES="$W/SweepHealthReceiverCases.java"
cat > "$RCASES" <<'EOF'
package com.nowhere.chooser;
import java.util.*;
import android.app.*;
import android.content.*;
public class SweepHealthReceiverCases {
    static int failed = 0;
    static void eq(String name, Object got, Object want) {
        if (!Objects.equals(got, want)) { System.out.println("--- FAIL " + name + ": got " + got + ", want " + want); failed++; }
        else System.out.println("ok   " + name);
    }
    public static void main(String[] a) {
        Context c = new Context(11);
        // P-S9: a NONE check cancels, whatever this process last posted: a notice outlives a chooser process.
        NotificationManager.reset();
        SweepHealthReceiver.show(c, SweepHealth.NONE);
        SweepHealthReceiver.show(c, SweepHealth.NONE);
        eq("P-S9 a NONE check cancels even when this process posted nothing (twice: two cancels, no post)",
                NotificationManager.cancels + "/" + NotificationManager.posts + " id=" + NotificationManager.lastId, "2/0 id=" + 0x0A32);

        NotificationManager.reset();
        SweepHealthReceiver.show(c, SweepHealth.FIX_ONLY);
        Notification n = NotificationManager.last;
        eq("FIX_ONLY posts once in this user", NotificationManager.posts + " user=" + NotificationManager.lastUser + " id=" + NotificationManager.lastId, "1 user=11 id=" + 0x0A32);
        eq("FIX_ONLY: the words and one action, Fix", n.title + " / " + n.text + " / " + n.actions.size() + " " + n.actions.get(0).title,
                SweepHealth.TITLE + " / " + SweepHealth.BODY + " / 1 " + SweepHealth.FIX);
        PendingIntent fx = n.actions.get(0).intent;
        eq("the Fix starts UnarchiveService in the foreground in this user", fx.kind + " " + fx.user + " " + fx.intent.target.getSimpleName(), "fgservice 11 UnarchiveService");
        eq("the Fix is the by-hand sweep, ACTION_FIX", fx.intent.action + " " + fx.intent.extras,
                SweepHealth.ACTION_FIX + " {" + UnarchiveService.EXTRA_BY_HAND + "=true, " + UnarchiveService.EXTRA_SWEEP + "=true}");
        eq("the Fix is immutable", (fx.flags & PendingIntent.FLAG_IMMUTABLE) != 0, true);
        eq("the notice: health channel, dismissible, alerts once", n.channel + " " + NotificationManager.lastChannel + " " + n.ongoing + " " + n.alertOnce,
                "nowhere.health nowhere.health false true");
        SweepHealthReceiver.show(c, SweepHealth.FIX_ONLY);
        eq("the same offer again posts nothing", NotificationManager.posts, 1);
        SweepHealthReceiver.show(c, SweepHealth.FIX_AND_SIGN_OUT);
        n = NotificationManager.last;
        eq("FIX_AND_SIGN_OUT re-posts with BODY_STILL, Fix and Sign out", NotificationManager.posts + " " + n.text + " " + n.actions.size()
                + " " + n.actions.get(0).title + " " + n.actions.get(n.actions.size() - 1).title, "2 " + SweepHealth.BODY_STILL + " 2 Fix " + HealthNotice.SIGN_OUT);
        PendingIntent so = n.actions.get(n.actions.size() - 1).intent;
        eq("Sign out only opens the Profile screen, no extra", so.kind + " " + so.intent.className + " " + so.intent.extras + " " + so.intent.target,
                "activity " + HealthNotice.SIGN_OUT_CLASS + " {} null");
        SweepHealthReceiver.show(c, SweepHealth.NONE);
        SweepHealthReceiver.show(c, SweepHealth.FIX_ONLY);
        eq("NONE cancels and the next offer posts again", NotificationManager.cancels + "/" + NotificationManager.posts, "1/3");
        SweepHealthReceiver.show(c, SweepHealth.NONE);

        // NWP-20270104-03: SIGN_OUT_ONLY: BODY_STILL and one action, Sign out; no Fix, which would join the stuck pass.
        NotificationManager.reset();
        SweepHealthReceiver.show(c, SweepHealth.SIGN_OUT_ONLY);
        n = NotificationManager.last;
        String alone = NotificationManager.posts + " " + n.text + " " + n.actions.size();
        for (Notification.Action ac : n.actions) alone += " [" + ac.title + " " + ac.intent.kind + " " + ac.intent.intent.className
                + " " + ac.intent.intent.extras + " " + ac.intent.intent.target + "]";
        eq("SIGN_OUT_ONLY posts BODY_STILL with exactly one action, Sign out, opening SIGN_OUT_CLASS with no extra", alone,
                "1 " + SweepHealth.BODY_STILL + " 1 [" + HealthNotice.SIGN_OUT + " activity " + HealthNotice.SIGN_OUT_CLASS + " {} null]");
        SweepHealthReceiver.show(c, SweepHealth.FIX_AND_SIGN_OUT);
        n = NotificationManager.last;
        eq("after SIGN_OUT_ONLY, FIX_AND_SIGN_OUT re-posts unchanged: BODY_STILL, Fix then Sign out", NotificationManager.posts + " " + n.text + " "
                + n.actions.size() + " " + n.actions.get(0).title + " " + n.actions.get(0).intent.kind + " " + n.actions.get(1).title,
                "2 " + SweepHealth.BODY_STILL + " 2 Fix fgservice " + HealthNotice.SIGN_OUT);
        SweepHealthReceiver.show(c, SweepHealth.NONE);

        // One whole check: a fresh process with apps pending is quiet for now -> NONE -> cancel.
        NotificationManager.reset(); SweepHealth.reset(); UnarchiveService.pending = true;
        android.os.SystemClock.now = 0;
        SweepHealthReceiver.check(c);
        eq("a fresh process's first check reads the gates once and cancels", NotificationManager.cancels + "/" + NotificationManager.posts + " gates=" + UnarchiveService.gateReads, "1/0 gates=1");

        // NWP-20270104-03: one whole check with the pass stuck reaches SweepHealth: Fix at the first firing check, Sign
        // out alone STUCK_MS later, and the report says stuck=1.
        NotificationManager.reset(); SweepHealth.reset(); SweepHealth.passBegan(0); UnarchiveService.stuck = true;
        android.os.SystemClock.now = 0; SweepHealthReceiver.check(c);
        android.os.SystemClock.now = 20 * 60 * 1000L; SweepHealthReceiver.check(c);
        String w0 = NotificationManager.posts + " " + NotificationManager.last.actions.size();
        android.os.SystemClock.now = 20 * 60 * 1000L + SweepHealth.STUCK_MS; SweepHealthReceiver.check(c);
        n = NotificationManager.last;
        eq("a whole check with sweepStuck() true: Fix first, Sign out alone STUCK_MS later, stuck=1 in the report",
                w0 + " / " + NotificationManager.posts + " " + n.actions.size() + " " + n.actions.get(0).title + " / "
                + SweepHealth.reportValue(android.os.SystemClock.now).endsWith(" stuck=1"),
                "1 1 / 2 1 " + HealthNotice.SIGN_OUT + " / true");
        UnarchiveService.stuck = false; SweepHealthReceiver.show(c, SweepHealth.NONE);

        // The relay: the first tick sends nothing, then one send every CHECK_EVERY_MS; a failed send waits a period.
        long P = SweepHealth.CHECK_EVERY_MS;
        List<String> s = Context.sends; s.clear();
        android.os.SystemClock.now = 1000; SweepHealthRelay.tick(c, 11);
        android.os.SystemClock.now = 1000 + P - 1; SweepHealthRelay.tick(c, 11);
        eq("R1 the first tick and the ticks before CHECK_EVERY_MS send nothing", s.size(), 0);
        android.os.SystemClock.now = 1000 + P; SweepHealthRelay.tick(c, 11);
        eq("R2 CHECK_EVERY_MS after the first tick: one explicit broadcast to the session user", String.valueOf(s), "[SweepHealthReceiver@11]");
        Context.failSend = true; android.os.SystemClock.now = 1000 + 2 * P; SweepHealthRelay.tick(c, 11); Context.failSend = false;
        android.os.SystemClock.now = 1000 + 2 * P + 30000; SweepHealthRelay.tick(c, 11);
        eq("R3 a failed send waits for the next period", s.size(), 1);
        android.os.SystemClock.now = 1000 + 3 * P; SweepHealthRelay.tick(c, 11);
        eq("R3 ... and the next period sends", s.size(), 2);
        SweepHealthRelay.end(c);
        android.os.SystemClock.now = 1000 + 4 * P; SweepHealthRelay.tick(c, 11);
        eq("R4 end() starts the schedule again", s.size(), 2);
        android.os.SystemClock.now = 1000 + 5 * P; SweepHealthRelay.tick(c, 12);
        eq("R4 a new session user starts the schedule again", s.size(), 2);

        if (failed > 0) { System.out.println(failed + " case(s) failed"); System.exit(1); }
        System.out.println("all sweep-health receiver cases passed");
    }
}
EOF

# sweep_run <SweepHealth> <SweepHealthReceiver> <SweepHealthRelay> -> 0 pass, 1 a case failed or HANG, 3 compile.
sweep_run() {
  local d p q rc
  d=$(mktemp -d -p "$W"); p="$d/pure/com/nowhere/chooser"; q="$d/rcv/com/nowhere/chooser"; mkdir -p "$p" "$q"
  # The rule alone, no stubs.
  cp "$1" "$p/SweepHealth.java"; cp "$SCASES" "$p/SweepHealthCases.java"
  "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$d/pout" "$p"/*.java || return 3
  timeout 60 "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/pout" com.nowhere.chooser.SweepHealthCases; rc=$?
  if [ "$rc" = 124 ]; then echo "HANG: the sweep-health cases did not finish inside the 60 s guard"; return 1; fi
  [ "$rc" = 0 ] || return 1
  # The receiver and the relay on the android.* stubs.
  cp "$1" "$q/SweepHealth.java"; cp "$2" "$q/SweepHealthReceiver.java"; cp "$3" "$q/SweepHealthRelay.java"
  cp "$SJ" "$q/SweepJoin.java"; cp "$HN" "$q/HealthNotice.java"; cp "$RCASES" "$q/SweepHealthReceiverCases.java"
  cat > "$q/R.java" <<'EOF'
package com.nowhere.chooser;
class R { static class drawable { static final int ic_backup_warn = 1; } }
EOF
  cat > "$q/DaemonSocket.java" <<'EOF'
package com.nowhere.chooser;
class DaemonSocket { static String roundTrip(String m, int cap) { return ""; } }
EOF
  cat > "$q/UnarchiveService.java" <<'EOF'
package com.nowhere.chooser;
class UnarchiveService {
    static final String EXTRA_SWEEP = "nowhere.unarchive.sweep";
    static final String EXTRA_BY_HAND = "nowhere.unarchive.byhand";
    static volatile boolean pending;
    static volatile int gateReads;
    static java.util.List<String> pendingAutoApps(android.content.Context c, boolean log) {
        return pending ? java.util.Collections.singletonList("p") : java.util.Collections.<String>emptyList();
    }
    static boolean[] sweepHealthGates(android.content.Context c) { gateReads++; return new boolean[] { false, true }; }
    static volatile boolean stuck;
    static boolean sweepStuck() { return stuck; }
}
EOF
  "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$d/rout" $(find "$STUBS" "$q" -name '*.java') || return 3
  timeout 60 "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/rout" com.nowhere.chooser.SweepHealthReceiverCases; rc=$?
  if [ "$rc" = 124 ]; then echo "HANG: the sweep-health receiver cases did not finish inside the 60 s guard"; return 1; fi
  [ "$rc" = 0 ] || return 1
}

# sweep_pins <SweepHealth> <SweepHealthReceiver> <SweepHealthRelay> <UnarchiveService> <ChooserActivity>
#            <ProfileActivity> <manifest> -> 0 pass, 1 a pin failed.
sweep_pins() {
  local bad=0 w rs rpost hpost s3 s1 sp joined osc gates stk rchk f
  w=$(mktemp -p "$W"); watcher "$5" > "$w"
  rs=$(mktemp -p "$W"); member "$6" 'static org.json.JSONObject reportStatus(' > "$rs"
  rpost=$(mktemp -p "$W"); member "$2" 'static boolean post(' > "$rpost"
  hpost=$(mktemp -p "$W"); member "$5" 'private static void postHealthNotice(' > "$hpost"
  s3=$(member "$4" 'private static void step(String token, int i, int n) {')
  s1=$(member "$4" 'private static void step(String token) {')
  sp=$(member "$4" 'private static void stepProgress() {')
  joined=$(member "$4" 'private void sweepAutoJoined(boolean byHand) {')
  osc=$(member "$4" 'public int onStartCommand(')
  gates=$(member "$4" 'static boolean[] sweepHealthGates(')
  stk=$(member "$4" 'static boolean sweepStuck() {')
  rchk=$(member "$2" 'static void check(Context ctx) {')
  if [ ! -s "$w" ] || [ ! -s "$rs" ] || [ ! -s "$rpost" ] || [ ! -s "$hpost" ] || [ -z "$s3" ] || [ -z "$s1" ] \
     || [ -z "$sp" ] || [ -z "$joined" ] || [ -z "$osc" ] || [ -z "$gates" ] || [ -z "$rchk" ]; then
    echo "  PIN   ERROR a sweep-health member was not found (watcher, reportStatus, post, postHealthNotice, step," \
         "stepProgress, sweepAutoJoined, onStartCommand, sweepHealthGates, the receiver's check)" >&2
    return 1
  fi
  if grep -qE 'android\.' "$1" || grep -qE '^import ' "$1"; then
    echo "  PIN   P-S0 SweepHealth.java must stay pure (java.lang only)" >&2; bad=1; fi
  perl -0ne 'exit(/getForegroundService\(ctx, SweepHealth\.FIX_REQUEST,\s*new Intent\(ctx, UnarchiveService\.class\)\.setAction\(SweepHealth\.ACTION_FIX\)\s*\.putExtra\(UnarchiveService\.EXTRA_SWEEP, true\)\s*\.putExtra\(UnarchiveService\.EXTRA_BY_HAND, true\),\s*android\.app\.PendingIntent\.FLAG_IMMUTABLE \| android\.app\.PendingIntent\.FLAG_UPDATE_CURRENT\)/ ? 0 : 1)' "$rpost" \
    || { echo "  PIN   P-S1 the Fix intent is not ACTION_FIX with EXTRA_SWEEP and EXTRA_BY_HAND (the \"Install pending apps now\" start)" >&2; bad=1; }
  for f in "$s3" "$s1"; do
    perl -0e '$_ = shift; exit(/SweepStall\.enter\([^;]*\);\n\s*SweepHealth\.advance\(android\.os\.SystemClock\.elapsedRealtime\(\)\);/ ? 0 : 1)' "$f" \
      || { echo "  PIN   P-S2 a step( helper does not call SweepHealth.advance after SweepStall.enter" >&2; bad=1; }
  done
  perl -0e '$_ = shift; exit(/SweepStall\.progress\([^;]*\);\n\s*SweepHealth\.advance\(android\.os\.SystemClock\.elapsedRealtime\(\)\);/ ? 0 : 1)' "$sp" \
    || { echo "  PIN   P-S2 stepProgress( does not call SweepHealth.advance after SweepStall.progress" >&2; bad=1; }
  perl -0ne 'exit(/if \(req != null\) DaemonSocket\.roundTrip\(req, 5000\);\n\s*SweepHealth\.advance\(android\.os\.SystemClock\.elapsedRealtime\(\)\);/ ? 0 : 1)' "$4" \
    || { echo "  PIN   P-S2 the AUTO-SWEEP-APP send does not call SweepHealth.advance" >&2; bad=1; }
  if grep -qE 'startService|startForegroundService|LOGOUT' "$2"; then
    echo "  PIN   P-S3 SweepHealthReceiver starts a service or signs out (it must leave that to the user's tap)" >&2; bad=1; fi
  grep -qF 'st.put("sweep_health", SweepHealth.reportValue(' "$rs" \
    || { echo "  PIN   P-S4 reportStatus does not put \"sweep_health\"" >&2; bad=1; }
  grep -qF '<receiver android:name=".SweepHealthReceiver" android:exported="false"/>' "$7" \
    || { echo "  PIN   P-S5 SweepHealthReceiver is not a non-exported receiver" >&2; bad=1; }
  if ! grep -qF 'SweepHealthRelay.tick(app, uid);' "$w" || ! grep -qF 'SweepHealthRelay.end(app);' "$w"; then
    echo "  PIN   P-S6 the watcher does not call SweepHealthRelay.tick and SweepHealthRelay.end" >&2; bad=1; fi
  perl -0ne 'my $all = () = /HealthNotice\.SIGN_OUT/g;
             exit 1 unless /if \(offer == SweepHealth\.FIX_AND_SIGN_OUT \|\| offer == SweepHealth\.SIGN_OUT_ONLY\) \{(.*?)\n            \}\n/s;
             my $b = $1; my $in = () = $b =~ /HealthNotice\.SIGN_OUT/g;
             exit($all >= 1 && $in == $all ? 0 : 1)' "$2" \
    || { echo "  PIN   P-S7 HealthNotice.SIGN_OUT is used outside \"if (offer == SweepHealth.FIX_AND_SIGN_OUT || offer == SweepHealth.SIGN_OUT_ONLY)\"" >&2; bad=1; }
  # NWP-20270104-03: sweepStuck() reads SweepStall.abandoned() and SWEEP_THREAD in one step under the SweepStall class
  # monitor, and the receiver's check passes it to SweepHealth.check.
  perl -0e '$_ = shift; exit(/synchronized \(SweepStall\.class\) \{\s*return SweepStall\.abandoned\(\) && SWEEP_THREAD != null;\s*\}/
            && /catch \(Throwable \w+\) \{\s*return false;\s*\}/ ? 0 : 1)' "$stk" \
    && perl -0e '$_ = shift; exit(/boolean (\w+) = UnarchiveService\.sweepStuck\(\);.*?SweepHealth\.check\(pending, gates\[1\], gates\[0\], running, \1,/s ? 0 : 1)' "$rchk" \
    || { echo "  PIN   P-S14 sweepStuck() does not read SweepStall.abandoned() and SWEEP_THREAD under SweepStall.class, or the receiver's check does not pass UnarchiveService.sweepStuck()" >&2; bad=1; }
  if grep -qE 'DaemonSocket|LocalSocket|nowhere_login' "$2" "$3"; then
    echo "  PIN   P-S8 SweepHealthReceiver.java or SweepHealthRelay.java names DaemonSocket, LocalSocket or nowhere_login" >&2; bad=1; fi
  perl -0e '$_ = shift; exit(/sweepPassBegin\(\);.*?SweepHealth\.passBegan\(android\.os\.SystemClock\.elapsedRealtime\(\)\);.*?sweepAuto\(/s
            && /if \(next < 0\) \{ SweepHealth\.passEnded\(SweepStall\.abandoned\(\), android\.os\.SystemClock\.elapsedRealtime\(\)\); tellSweepState\(\); return; \}/ ? 0 : 1)' "$joined" \
    || { echo "  PIN   P-S10 sweepAutoJoined does not call passBegan at each pass start and passEnded(SweepStall.abandoned(), ..) before tellSweepState on the last exit" >&2; bad=1; }
  perl -0e '$_ = shift; exit(/if \(intent != null && SweepHealth\.ACTION_FIX\.equals\(intent\.getAction\(\)\)\) \{\s*SweepHealth\.noteFix\(/ ? 0 : 1)' "$osc" \
    || { echo "  PIN   P-S10 onStartCommand does not note the Fix" >&2; bad=1; }
  perl -0e '$_ = shift; exit(/DaemonSocket\.roundTrip\("GET-SWEEP-HOLD\\n", 2000\)/ && /SweepHold\.seed\(/ && /DaemonSocket\.roundTrip\("GET-PREFETCH-METERED\\n", 5000\)/
            && /AutoSweepNet\.mayFetch\(false, AutoSweepNet\.meteredAllowed\(\w+\),\s*ChooserActivity\.onWifiCtx\(ctx\), ChooserActivity\.hasInternetCtx\(ctx\)\)/
            && /return new boolean\[\] \{ SweepHold\.held\(\), mayFetch \};/ ? 0 : 1)' "$gates" \
    || { echo "  PIN   P-S11 sweepHealthGates does not read the hold and the network rule as sweepAuto does" >&2; bad=1; }
  if [ "$(grep -oE '"Phone health"|setDescription\("[^"]*"\)' "$rpost")" != "$(grep -oE '"Phone health"|setDescription\("[^"]*"\)' "$hpost")" ] \
     || ! grep -qF 'static final String CHANNEL = "nowhere.health";' "$2"; then
    echo "  PIN   P-S12 SweepHealthReceiver's channel differs from the health channel (id, name or description)" >&2; bad=1; fi
  [ "$(cat "$DIR"/*.java | grep -c '0x0A32')" = 1 ] && [ "$(cat "$DIR"/*.java | grep -c '0x0A33')" = 1 ] \
    || { echo "  PIN   P-S13 the ids 0x0A32 and 0x0A33 are not each held once, by SweepHealth" >&2; bad=1; }
  return "$bad"
}

# member <file> <signature prefix>: the method from that signature to its closing "    }" line.
member() { perl -0ne 'BEGIN{$s=shift @ARGV} print $1 if /(^    \Q$s\E.*?^    \}\n)/ms' "$2" "$1"; }
# watcher <ChooserActivity>: startSyncStatusWatcher, read as data.
watcher() { perl -0ne 'print $1 if /(private void startSyncStatusWatcher\(\) \{.*?^    \}\n)/ms' "$1"; }

# pins <MediaHealth> <MediaFixReceiver> <ChooserActivity> <ProfileActivity> <manifest> -> 0 pass, 1 a pin failed.
pins() {
  local bad=0 w rs post hpost f others sends ch_id hch_id
  w=$(mktemp -p "$W"); watcher "$3" > "$w"
  rs=$(mktemp -p "$W"); member "$4" 'static org.json.JSONObject reportStatus(' > "$rs"
  post=$(mktemp -p "$W"); member "$2" 'static void post(' > "$post"
  hpost=$(mktemp -p "$W"); member "$3" 'private static void postHealthNotice(' > "$hpost"
  [ -s "$w" ] && [ -s "$rs" ] && [ -s "$post" ] && [ -s "$hpost" ] \
    || { echo "  PIN   ERROR the watcher, reportStatus, MediaFixReceiver.post or postHealthNotice was not found" >&2; return 1; }
  if grep -qE 'android\.|DaemonSocket|LocalSocket' "$1" || grep -E '^import ' "$1" | grep -qvE '^import java\.util\.concurrent\.'; then
    echo "  PIN   P1 MediaHealth.java must stay pure (no android.*, no daemon socket)" >&2; bad=1; fi
  sends=$(grep -oE 'DaemonSocket\.[A-Za-z]+\(|connect\(' "$2" | wc -l)
  if [ "$sends" != 1 ] || ! grep -qF 'DaemonSocket.roundTrip("MEDIA-RESTART\n", READ_CAP_MS)' "$2"; then
    echo "  PIN   P2 MediaFixReceiver.java must send exactly one request, MEDIA-RESTART" >&2; bad=1; fi
  others=""
  for f in "$DIR"/*.java "$3" "$4"; do
    case "$f" in "$DIR/MediaFixReceiver.java"|"$DIR/ChooserActivity.java"|"$DIR/ProfileActivity.java") continue ;; esac
    if grep -qF '"MEDIA-RESTART' "$f"; then others="$others $(basename "$f")"; fi
  done
  [ -z "$others" ] || { echo "  PIN   P3 a file other than MediaFixReceiver.java sends MEDIA-RESTART (no automatic Fix):$others" >&2; bad=1; }
  grep -q '<receiver android:name=".MediaFixReceiver" android:exported="false"/>' "$5" \
    || { echo "  PIN   P4 MediaFixReceiver is not a non-exported receiver" >&2; bad=1; }
  perl -0ne 'exit(/if \(uid < 0\) \{.*?planSchedUid\.set\(-1\); \/\/ NWP-20261118-08\n\s*if \(mediaHealthShownUid\.get\(\) >= 0\) cancelMediaHealthNotice\(app, mediaHealthShownUid\.get\(\)\);[^\n]*mediaHealthSchedUid\.set\(-1\);.*?continue;/s ? 0 : 1)' "$w" \
    || { echo "  PIN   P5 the no-session arm does not cancel the media-health notice after the plan line" >&2; bad=1; }
  ch_id=$(perl -ne 'print $1 if /static final String CHANNEL = "([^"]*)"/' "$2")
  hch_id=$(perl -ne 'print $1 if /NOTIF_HEALTH_CHANNEL = "([^"]*)"/' "$3")
  if [ -z "$ch_id" ] || [ "$ch_id" != "$hch_id" ] \
     || [ "$(grep -oE '"Phone health"|setDescription\("[^"]*"\)' "$post")" != "$(grep -oE '"Phone health"|setDescription\("[^"]*"\)' "$hpost")" ]; then
    echo "  PIN   P6 MediaFixReceiver's channel differs from the health channel (id, name or description)" >&2; bad=1; fi
  [ "$(cat "$DIR"/*.java | grep -c '0x0D27')" = 1 ] && grep -q 'NOTIF_ID = 0x0D27;' "$2" \
    || { echo "  PIN   P7 the id 0x0D27 is not held once, by MediaFixReceiver" >&2; bad=1; }
  grep -qE 'st\.put\("media_probe", MediaHealth\.reportValue\(' "$rs" && grep -q 'REPORT_MEDIA_STUCK' "$rs" \
    || { echo "  PIN   P8 reportStatus does not put media_probe from its own probe" >&2; bad=1; }
  return "$bad"
}

# suite: every pin and case, on the files MH MR CH PA MF SH SR SL US name (mut overrides one of them for its run).
# 3 when a copy did not compile, 1 when a pin or a case failed. RUNS names the compiled runs: "media sweep" for the
# plain run; a mutant skips the runs that never compile its file (ChooserActivity, ProfileActivity and
# UnarchiveService are only read as data, by the pins, which every mutant runs).
RUNS="media sweep"
suite() {
  local p q r=0 s=0
  pins "$MH" "$MR" "$CH" "$PA" "$MF"; p=$?
  sweep_pins "$SH" "$SR" "$SL" "$US" "$CH" "$PA" "$MF"; q=$?
  case " $RUNS " in *" media "*) run "$MH" "$MR"; r=$? ;; esac
  case " $RUNS " in *" sweep "*) sweep_run "$SH" "$SR" "$SL"; s=$? ;; esac
  if [ "$r" = 3 ] || [ "$s" = 3 ]; then return 3; fi
  if [ "$p" != 0 ] || [ "$q" != 0 ] || [ "$r" != 0 ] || [ "$s" != 0 ]; then return 1; fi
  return 0
}

echo "== $MH and $SH"
suite || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED by the assertion named -- one that does not apply or compile proves nothing)"
fails=0
# mut <label> <mh|mr|ch|pa|sh|sr|us> <perl-expr> <the output text that must convict it>
mut() {
  local d src m rc
  local MH="$MH" MR="$MR" CH="$CH" PA="$PA" SH="$SH" SR="$SR" US="$US" RUNS
  d=$(mktemp -d -p "$W")
  case "$2" in mh) src="$MH" ;; mr) src="$MR" ;; ch) src="$CH" ;; pa) src="$PA" ;; sh) src="$SH" ;; sr) src="$SR" ;; us) src="$US" ;;
    *) echo "  ERROR     $1 -- unknown target $2"; fails=$((fails+1)); return ;; esac
  m="$d/$(basename "$src")"
  if ! perl -0pe "$3" "$src" > "$m" || [ ! -s "$m" ]; then echo "  ERROR     $1 -- perl failed on the mutation"; fails=$((fails+1)); return; fi
  if cmp -s "$src" "$m"; then echo "  INERT     $1 -- the mutation changed nothing"; fails=$((fails+1)); return; fi
  case "$2" in mh) MH="$m" ;; mr) MR="$m" ;; ch) CH="$m" ;; pa) PA="$m" ;; sh) SH="$m" ;; sr) SR="$m" ;; us) US="$m" ;; esac
  case "$2" in mh|mr) RUNS="media" ;; sh|sr) RUNS="sweep" ;; *) RUNS="" ;; esac
  suite > "$d/out" 2>&1; rc=$?
  if [ "$rc" = 3 ]; then echo "  BROKEN    $1 -- the mutant did not compile"; fails=$((fails+1))
  elif [ "$rc" != 1 ]; then echo "  SURVIVED  $1"; fails=$((fails+1))
  elif grep -qF -- "$4" "$d/out"; then echo "  convicted $1 (by: $4)"
  else echo "  SURVIVED  $1 -- convicted only by something else, wanted: $4"; fails=$((fails+1)); fi
}
mut "M1 FIRE_AFTER is 1" mh 's/static final int FIRE_AFTER = 2;/static final int FIRE_AFTER = 1;/' '--- FAIL hung session, owner answering: no FIRE on run 1, FIRE on run 2'
mut "M2 the owner condition is dropped" mh 's/\n\s*if \(owner == TIMED_OUT\) return 0;[^\n]*//' '--- FAIL session and owner both time out: never fires and resets the count: run 2'
mut "M3 the busy-run reset is dropped" mh 's/if \(owner == TIMED_OUT\) return 0;/if (owner == TIMED_OUT) return misses;/' '--- FAIL session and owner both time out: never fires and resets the count: run 2'
mut "M4 the outstanding-thread guard is dropped" mh 's/if \(prev != null && prev\.isAlive\(\)\) return TIMED_OUT;//' '--- FAIL a stuck probe blocks a second probe: TIMED_OUT, Callable not invoked'
mut "M5 ERROR is counted as TIMED_OUT" mh 's/r = ERROR;/r = TIMED_OUT;/' '--- FAIL a session exception never fires'
mut "M6 the wait limit is ignored" mh 's/t\.join\(limitMs\);/t.join();/' 'HANG: the cases did not finish inside the 60 s guard'
mut "M7 the watcher repairs on its own" ch 's/(MediaFixReceiver\.post\(uc, true\);\n)/$1                        DaemonSocket.roundTrip("MEDIA-RESTART\\n", 20000);\n/' 'PIN   P3 a file other than MediaFixReceiver.java sends MEDIA-RESTART'
mut "M8 the receiver sends another verb" mr 's/"MEDIA-RESTART\\n"/"LOGOUT\\n"/' 'PIN   P2 MediaFixReceiver.java must send exactly one request, MEDIA-RESTART'
mut "M9 a refused fix re-posts WITH Fix" mr 's/post\(ctx, false\);/post(ctx, true);/' '--- FAIL fix refused re-posts without Fix (DENIED)'
mut "M10 fixAccepted accepts any reply" mh 's/if \(reply == null\) return false;/if (reply != null || reply == null) return true;/' '--- FAIL fixAccepted: DENIED'
mut "M11 the media-health notice outlives the session" ch 's/\n\s*if \(mediaHealthShownUid\.get\(\) >= 0\) cancelMediaHealthNotice\(app, mediaHealthShownUid\.get\(\)\);[^\n]*\/\/ NWP-20261202-26//' 'PIN   P5 the no-session arm'
mut "M12 the report loses media_probe" pa 's/st\.put\("media_probe", /st.put("media", /' 'PIN   P8 reportStatus does not put media_probe'
mut "M13 the reservation is not under the reference's lock" mh 's/synchronized \(outstanding\) \{/{/' '--- FAIL concurrent probes on one reference start one query'
# sweep-stalled (NWP-20261227-08)
mut "S1 QUIET_MS is 1 minute" sh 's/static final long QUIET_MS = 20L \* 60 \* 1000;/static final long QUIET_MS = 1L * 60 * 1000;/' '--- FAIL H1 applicable'
mut "S2 the hold is ignored" sh 's/pending && mayFetch && !held && /pending && mayFetch && /' '--- FAIL H3 held'
mut "S3 the network rule is ignored" sh 's/pending && mayFetch && !held && /pending && !held && /' '--- FAIL H4 the network does not allow'
mut "S4 advance does not move the quiet start" sh 's/(static synchronized void advance\(long now\) \{\n)\s*lastAdvance = now;\n/$1/' '--- FAIL H2 advance at 15 min'
mut "S5 RECHECK_AFTER_FIX_MS is dropped" sh 's/now - fixAt >= RECHECK_AFTER_FIX_MS/now - fixAt >= 0/' '--- FAIL H8 firing, Fix'
mut "S6 a clean pass end is ignored" sh 's/finished = !abandoned;/finished = false;/' '--- FAIL H6 idle after a clean pass end'
mut "S7 passEnded marks an abandoned pass finished" sh 's/finished = !abandoned;/finished = true;/' '--- FAIL H7 idle after an abandoned pass'
mut "S8 the Fix intent loses EXTRA_BY_HAND" sr 's/\n\s*\.putExtra\(UnarchiveService\.EXTRA_BY_HAND, true\)//' 'PIN   P-S1 the Fix intent'
mut "S9 step() stops calling advance" us 's/(SweepStall\.enter\(token, i, n, android\.os\.SystemClock\.elapsedRealtime\(\)\);\n)[ \t]*SweepHealth\.advance\([^\n]*\n/$1/' 'PIN   P-S2 a step( helper'
mut "S10 the receiver starts the sweep itself" sr 's/(\n(\s*)show\(ctx, offer\);\n)/$1$2ctx.startForegroundService(new Intent(ctx, UnarchiveService.class).putExtra(UnarchiveService.EXTRA_SWEEP, true));\n/' 'PIN   P-S3 SweepHealthReceiver starts'
mut "S11 the report key is health_sweep" pa 's/st\.put\("sweep_health", /st.put("health_sweep", /' 'PIN   P-S4 reportStatus does not put'
mut "S12 Sign out on any offer" sr 's/if \(offer == SweepHealth\.FIX_AND_SIGN_OUT \|\| offer == SweepHealth\.SIGN_OUT_ONLY\) \{/if (offer != SweepHealth.NONE) {/' 'PIN   P-S7 HealthNotice.SIGN_OUT is used outside'
mut "S13 the receiver reads GET-SWEEP-HOLD itself" sr 's/(\n(\s*)boolean running = SweepJoin\.running\(\);\n)/$1$2String holdReply = DaemonSocket.roundTrip("GET-SWEEP-HOLD\\n", 2000);\n/' 'PIN   P-S8 SweepHealthReceiver.java or SweepHealthRelay.java names'
mut "S14 a NONE check cancels only after a post" sr 's/(if \(offer == SweepHealth\.NONE\) \{\n\s*)cancel\(ctx\);/$1if (sPosted != SweepHealth.NONE) cancel(ctx);/' '--- FAIL P-S9 a NONE check cancels even when this process posted nothing'
# a stuck pass gets Sign out alone (NWP-20270104-03)
mut "S15 STUCK_MS is 0" sh 's/static final long STUCK_MS = 2L \* 60 \* 1000;/static final long STUCK_MS = 0;/' '--- FAIL H14 stuck 1 min 59 s'
mut "S16 stuck is ignored, never SIGN_OUT_ONLY" sh 's/else if \(now - stuckSince >= STUCK_MS\) offer = SIGN_OUT_ONLY;/else if (now - stuckSince >= STUCK_MS) offer = offer;/' '--- FAIL H12 stuck at 20 min'
mut "S17 SIGN_OUT_ONLY still adds the Fix action" sr 's/if \(offer != SweepHealth\.SIGN_OUT_ONLY\) \{/if (offer != SweepHealth.NONE) {/' '--- FAIL SIGN_OUT_ONLY posts BODY_STILL with exactly one action'
mut "S18 sweepStuck drops the SWEEP_THREAD test" us 's/return SweepStall\.abandoned\(\) && SWEEP_THREAD != null;/return SweepStall.abandoned();/' 'PIN   P-S14 sweepStuck() does not read'
mut "S19 the receiver passes false" sr 's/boolean stuck = UnarchiveService\.sweepStuck\(\);/boolean stuck = false;/' 'PIN   P-S14 sweepStuck() does not read'
mut "S20 a not-stuck check keeps the stuck start" sh 's/if \(!stuck\) stuckSince = UNSET;/if (!stuck) { }/' '--- FAIL H12 stuck at 20 min'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
