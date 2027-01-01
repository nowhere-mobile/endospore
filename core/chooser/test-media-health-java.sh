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
# NWP-20270105-02 (H15-H16, the restart receiver cases, the fresh-loader case, P-S15-P-S18, S21-S30): at that check the
# session's chooser asks the daemon (AUTO-SWEEP-RESTART) once per stuck pass and, when granted, cancels the notice and
# ends its own process after the broadcast is finished. The pins also read NowhereApp.java (P-S18: no process-birth
# start). NWP-20270106-01 (the armed-start cases, P-S18 to its new rule, P-S19, S28-S29 rewritten, S31-S42): a granted
# restart arms exactly one alarm, 5 s out, that starts the new process's Auto sweep (the sweep only, not by hand);
# nothing else arms or starts anything. The rule before it was "the restart schedules nothing". NWP-20261224-23 (the
# stop cases, P-S16 to its new shape, P-S20, S24, S25 and S39 to the order case's new name, S43-S50): a granted restart
# stops UnarchiveService after the broadcast is finished and before the exit, with a bare intent, so ActivityManager
# holds no record of the service when the process dies (lynx, 2026-12-24: the dead service's record stayed on the
# restart list and held the armed start, so no sweep ran). A failed stop is logged and the exit still runs.
# NWP-20270107-13 (the Fix cases, the silent-sweep cases, P-S1 split, P-S18's PendingIntents, P-S21-P-S23, S8 re-aimed,
# S51-S67): a sweep service the system holds restarting with no process is stopped before the gate's one re-kick
# (SweepKickCheck.java, through ChooserActivity.java's SweepKickIo) and before the start of the notice's Fix, now a
# broadcast to SweepHealthReceiver; one with a process never is. SweepSvc.java, SweepKickCheck.java and the Rule lifted
# out of CredSvcWatch.java run with the receiver's cases; UnarchiveReceiver.java, which remembers a placeholder tap
# before its start, is read as data.
# NWP-20270107-19 (the wait cases W1-W6, the running-work and sign-out receiver cases, P-S16, P-S18 and P-S20 to their
# new shape, P-S24, S21-S50 re-aimed where a line or a case name moved, S71-S86): after the broadcast is finished a
# granted restart waits, at most SweepHealth.WORK_WAIT_MS, for the work CredentialService runs; then it arms the start,
# stops CredentialService and UnarchiveService, and ends the process. A sign-out begun by the end of the wait calls it
# off. The pins and one mutant read CredentialService.java as data; the receiver cases compile the real SignOutGate.java.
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
SELF="$here/$(basename "$0")"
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
NA="$DIR/NowhereApp.java"
SV="$DIR/SweepSvc.java"
KC="$DIR/SweepKickCheck.java"
CW="$DIR/CredSvcWatch.java"
UR="$DIR/UnarchiveReceiver.java"
CS="$DIR/CredentialService.java"
SG="$DIR/SignOutGate.java"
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
for f in "$MH" "$MR" "$CH" "$PA" "$MF" "$SH" "$SR" "$SL" "$US" "$SJ" "$HN" "$NA" "$SV" "$KC" "$CW" "$UR" "$CS" "$SG"; do [ -f "$f" ] || { echo "FAIL: $f is missing"; exit 1; }; done

# The android.* stubs: just enough to compile MediaFixReceiver, and to read back what it built.
STUBS="$W/stubs"; mkdir -p "$STUBS/android/app" "$STUBS/android/content" "$STUBS/android/util" "$STUBS/android/graphics/drawable" "$STUBS/android/os"
# NWP-20270105-02, NWP-20270106-01: the alarm a granted restart arms, and the process kill a case must never reach.
cat > "$STUBS/android/app/AlarmManager.java" <<'EOF'
package android.app;
public class AlarmManager {
    public static final int ELAPSED_REALTIME_WAKEUP = 2;
    public static final java.util.List<String> sets = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static volatile PendingIntent lastPi; public static volatile long lastWhen = -1;
    public static volatile boolean failExact, failInexact;
    public void setExactAndAllowWhileIdle(int type, long when, PendingIntent pi) {
        if (failExact) throw new SecurityException("exact refused");
        set("exact " + type, when, pi);
    }
    public void setAndAllowWhileIdle(int type, long when, PendingIntent pi) {
        if (failInexact) throw new SecurityException("inexact refused");
        set("inexact " + type, when, pi);
    }
    private static void set(String kind, long when, PendingIntent pi) {
        sets.add(kind); lastPi = pi; lastWhen = when; android.content.BroadcastReceiver.events.add("armed");
    }
    public static void reset() { sets.clear(); lastPi = null; lastWhen = -1; failExact = failInexact = false; }
}
EOF
cat > "$STUBS/android/os/Process.java" <<'EOF'
package android.os;
public class Process {
    public static int myPid() { return 4242; }
    public static void killProcess(int pid) { throw new IllegalStateException("a case reached killProcess(" + pid + ")"); }
}
EOF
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
    public <T> T getSystemService(Class<T> c) {
        if (c == android.app.AlarmManager.class) return c.cast(new android.app.AlarmManager());
        if (c == android.app.ActivityManager.class) return c.cast(new android.app.ActivityManager());
        return c.cast(new android.app.NotificationManager(this));
    }
    // NWP-20261227-08: the relay's sends, and a start a receiver must never make.
    public static final java.util.List<String> sends = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static volatile boolean failSend;
    public void sendBroadcastAsUser(Intent i, android.os.UserHandle u) {
        if (failSend) throw new SecurityException("refused");
        sends.add((i.target == null ? "null" : i.target.getSimpleName()) + "@" + u.id);
    }
    // NWP-20270105-02: every service start, so a case can require none.
    public static final java.util.List<String> starts = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    // NWP-20270107-13: with all the intent carries, and an event, so a case can require its place after the stop.
    public static volatile boolean failStart;
    public Object startForegroundService(Intent i) {
        if (failStart) throw new IllegalStateException("not allowed");
        starts.add((i.target == null ? "null" : i.target.getSimpleName()) + "@" + user + " action=" + i.action + " " + i.extras);
        BroadcastReceiver.events.add("start");
        return null;
    }
    public String getPackageName() { return "com.nowhere.chooser"; }
    public Context createContextAsUser(android.os.UserHandle u, int flags) { return new Context(u.id); }
    // NWP-20261224-23: every service stop, with all the intent carries, so a case can require exactly one or none.
    public static final java.util.List<String> stops = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    /** The simple name of the one service whose stop is refused, or null. */
    public static volatile String failStop;
    public boolean stopService(Intent i) {
        if (failStop != null && i.target != null && failStop.equals(i.target.getSimpleName())) throw new SecurityException("refused");
        stops.add((i.target == null ? "null" : i.target.getSimpleName()) + "@" + user + " action=" + i.action + " " + i.extras);
        BroadcastReceiver.events.add("stop");
        return true;
    }
}
EOF
cat > "$STUBS/android/content/ComponentName.java" <<'EOF'
package android.content;
public class ComponentName {
    final String pkg, cls;
    public ComponentName(String p, String c) { pkg = p; cls = c; }
    @Override public boolean equals(Object o) { return o instanceof ComponentName && ((ComponentName) o).pkg.equals(pkg) && ((ComponentName) o).cls.equals(cls); }
    @Override public int hashCode() { return cls.hashCode(); }
}
EOF
# NWP-20270107-13: what the system lists as running services, settable.
cat > "$STUBS/android/app/ActivityManager.java" <<'EOF'
package android.app;
public class ActivityManager {
    public static class RunningServiceInfo {
        public android.content.ComponentName service; public int uid, pid; public long restarting;
        public RunningServiceInfo(String cls, int user, int pid, long restarting) {
            service = new android.content.ComponentName("com.nowhere.chooser", "com.nowhere.chooser." + cls);
            uid = user * 100000 + 10123; this.pid = pid; this.restarting = restarting;
        }
    }
    public static final java.util.List<RunningServiceInfo> services = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static volatile boolean failRead;
    public java.util.List<RunningServiceInfo> getRunningServices(int max) {
        if (failRead) throw new IllegalStateException("dead system");
        return new java.util.ArrayList<>(services.subList(0, Math.min(max, services.size())));
    }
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
    // NWP-20270105-02: events records the order of cancel, armed, finish and exit. NWP-20261224-23: and of stop.
    // NWP-20270107-19: and of wait.
    public static final java.util.List<String> events = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static class PendingResult { public final java.util.concurrent.CountDownLatch finished = new java.util.concurrent.CountDownLatch(1); public void finish() { events.add("finish"); finished.countDown(); } }
    public static volatile PendingResult last;
    public final PendingResult goAsync() { last = new PendingResult(); return last; }
    public abstract void onReceive(Context c, Intent i);
}
EOF
cat > "$STUBS/android/app/PendingIntent.java" <<'EOF'
package android.app;
public class PendingIntent {
    public static final int FLAG_UPDATE_CURRENT = 1, FLAG_IMMUTABLE = 2, FLAG_ONE_SHOT = 4;
    public final String kind; public final int user; public final android.content.Intent intent; public final int flags; public final int req;
    PendingIntent(String k, android.content.Context c, int r, android.content.Intent i, int f) { kind = k; user = c.user; req = r; intent = i; flags = f; }
    public static PendingIntent getBroadcast(android.content.Context c, int r, android.content.Intent i, int f) { return new PendingIntent("broadcast", c, r, i, f); }
    public static PendingIntent getForegroundService(android.content.Context c, int r, android.content.Intent i, int f) { return new PendingIntent("fgservice", c, r, i, f); }
    public static PendingIntent getService(android.content.Context c, int r, android.content.Intent i, int f) { return new PendingIntent("service", c, r, i, f); }
    public static PendingIntent getActivity(android.content.Context c, int r, android.content.Intent i, int f) { return new PendingIntent("activity", c, r, i, f); }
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
    public void cancel(int id) { cancels++; lastUser = c.user; lastId = id; android.content.BroadcastReceiver.events.add("cancel"); }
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
public class UserHandle { public final int id; UserHandle(int i) { id = i; } public static UserHandle of(int i) { return new UserHandle(i); }
    public static int getUserId(int uid) { return uid / 100000; } public static int myUserId() { return 11; } }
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
        eq("UNMEASURED before the first check", SweepHealth.reportValue(0), "UNMEASURED quiet_s=0 fix=none running=0 finished=0 stuck=0 restarts=0");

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

        // H15 (NWP-20270105-02): claimRestart is true once per stuck episode, at its first SIGN_OUT_ONLY; a not-stuck
        // check ends the episode, so the next one claims again; never for FIX_ONLY or FIX_AND_SIGN_OUT.
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        int h15a = st(20 * M); boolean c0 = SweepHealth.claimRestart(h15a);
        int h15b = st(22 * M); boolean c1 = SweepHealth.claimRestart(h15b);
        int h15c = st(24 * M); boolean c2 = SweepHealth.claimRestart(h15c);
        int h15d = ok(25 * M); boolean c3 = SweepHealth.claimRestart(h15d);
        int h15e = st(26 * M); boolean c4 = SweepHealth.claimRestart(h15e);
        int h15f = st(28 * M); boolean c5 = SweepHealth.claimRestart(h15f);
        eq("H15 claimRestart: once at the first SIGN_OUT_ONLY, not at the next stuck check, again after a not-stuck check and a new episode",
                offers(h15a, h15b, h15c, h15d, h15e, h15f) + " " + c0 + c1 + c2 + c3 + c4 + c5,
                offers(FIX, ALONE, ALONE, FIX, FIX, ALONE) + " falsetruefalsefalsefalsetrue");
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0);
        st(20 * M); SweepHealth.claimRestart(st(22 * M)); SweepHealth.advance(23 * M); st(24 * M);
        st(43 * M); boolean c6 = SweepHealth.claimRestart(st(45 * M));
        SweepHealth.check(true, true, true, true, true, 46 * M); ok(47 * M); st(67 * M);
        boolean c7 = SweepHealth.claimRestart(st(69 * M));
        SweepHealth.claimRestart(st(71 * M)); SweepHealth.reset(); SweepHealth.passBegan(0); ok(0); st(20 * M);
        boolean c8 = SweepHealth.claimRestart(st(22 * M));
        eq("H15 a CLEAR check, a hold and reset each end the episode", "" + c6 + c7 + c8, "truetruetrue");
        // A fresh episode with no claim yet, so only the offer guard can refuse; SIGN_OUT_ONLY still claims after.
        SweepHealth.reset(); SweepHealth.passBegan(0); ok(0); st(20 * M);
        eq("H15 never for NONE, FIX_ONLY or FIX_AND_SIGN_OUT, before any claim; then SIGN_OUT_ONLY claims",
                "" + SweepHealth.claimRestart(NONE) + SweepHealth.claimRestart(FIX) + SweepHealth.claimRestart(BOTH)
                        + SweepHealth.claimRestart(ALONE), "falsefalsefalsetrue");

        // H16 (NWP-20270105-02): the two replies, exactly.
        StringBuilder h16 = new StringBuilder();
        for (String r : new String[]{"OK 1", "OK 2", "LIMIT 2", "BLANK", null, "OK 0", "OK x", "OK 1 2", "RESTARTS 3", "OK 9", "ERR", ""})
            h16.append(r).append('=').append(SweepHealth.restartGranted(r)).append(',');
        eq("H16 restartGranted", h16.toString(), "OK 1=1,OK 2=2,LIMIT 2=-1,BLANK=-1,null=-1,OK 0=-1,OK x=-1,OK 1 2=-1,RESTARTS 3=-1,OK 9=9,ERR=-1,=-1,");
        h16.setLength(0);
        for (String r : new String[]{"RESTARTS 3", "RESTARTS 0", "RESTARTS 9", "OK 1", "LIMIT 2", "BLANK", null, "RESTARTS x", "RESTARTS 1 2", "RESTARTS 10", ""})
            h16.append(r).append('=').append(SweepHealth.restartsRead(r)).append(',');
        eq("H16 restartsRead", h16.toString(), "RESTARTS 3=3,RESTARTS 0=0,RESTARTS 9=9,OK 1=-1,LIMIT 2=-1,BLANK=-1,null=-1,RESTARTS x=-1,RESTARTS 1 2=-1,RESTARTS 10=-1,=-1,");

        // H11: the report value's fields are fixed.
        String re = "^(FIRING|CLEAR|NOT-APPLICABLE|UNMEASURED) quiet_s=\\d+ (fix_age=\\d+|fix=none) running=[01] finished=[01] stuck=[01] restarts=[0-9]$";
        List<String> vals = new ArrayList<>();
        SweepHealth.reset(); vals.add(SweepHealth.reportValue(5 * M));
        SweepHealth.passBegan(0); ok(0); vals.add(SweepHealth.reportValue(3 * M));
        ok(20 * M); SweepHealth.noteFix(20 * M); vals.add(SweepHealth.reportValue(22 * M));
        SweepHealth.check(true, true, true, false, 23 * M); vals.add(SweepHealth.reportValue(23 * M));
        SweepHealth.check(true, true, false, true, true, 24 * M); vals.add(SweepHealth.reportValue(24 * M));
        String bad = "";
        for (String v : vals) if (!v.matches(re)) bad += "[" + v + "]";
        eq("H11 reportValue carries only the fixed fields", bad, "");
        eq("H11 the firing value", vals.get(2), "FIRING quiet_s=1320 fix_age=120 running=1 finished=0 stuck=0 restarts=0");
        eq("H11 a not-applicable check forgets the Fix", vals.get(3), "NOT-APPLICABLE quiet_s=0 fix=none running=0 finished=0 stuck=0 restarts=0");
        eq("H11 the last check's stuck input", vals.get(4), "CLEAR quiet_s=0 fix=none running=1 finished=0 stuck=1 restarts=0");
        // NWP-20270105-02: the noted count; a -1 (no valid reply) keeps it; reset forgets it.
        SweepHealth.noteRestarts(2); String r2 = SweepHealth.reportValue(24 * M);
        SweepHealth.noteRestarts(-1); String r3 = SweepHealth.reportValue(24 * M);
        SweepHealth.reset(); String r4 = SweepHealth.reportValue(0);
        eq("H11 reportValue shows the noted restart count, keeps it on -1, and reset forgets it",
                r2 + " / " + r3.endsWith(" restarts=2") + " / " + r4,
                "CLEAR quiet_s=0 fix=none running=1 finished=0 stuck=1 restarts=2 / true / UNMEASURED quiet_s=0 fix=none running=0 finished=0 stuck=0 restarts=0");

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

        // W1-W6 (NWP-20270107-19): the wait for the credential service's running work, on a fake clock.
        eq("WORK_WAIT_MS is 2 minutes, WORK_POLL_MS is 500 ms", SweepHealth.WORK_WAIT_MS + "," + SweepHealth.WORK_POLL_MS, "120000,500");
        eq("W1 no work: one read, no sleep", waited(0, 0, 0), "left=0 reads=1 sleeps=0 ms=0");
        eq("W2 work that ends at the third read: two sleeps", waited(2, 3, 0), "left=0 reads=3 sleeps=2 ms=1000");
        eq("W3 work that never ends: the bound to the millisecond, the count left", waited(2, 0, 0), "left=2 reads=241 sleeps=240 ms=120000");
        eq("W3 a phone that slept past the bound: one more read, no further sleep", waited(1, 0, 600000), "left=1 reads=2 sleeps=1 ms=600000");
        eq("W4 a first read that throws: -1, no sleep", waited(1, -1, 0), "left=-1 reads=1 sleeps=0 ms=0");
        eq("W4 a later read that throws ends the wait with the last count", waited(3, -3, 0), "left=3 reads=3 sleeps=2 ms=1000");
        eq("W5 a clock or a sleep that throws ends the wait with the last count",
                SweepHealth.waitForWork(() -> 4, () -> { throw new IllegalStateException("clock"); }, ms -> { }) + ","
                + SweepHealth.waitForWork(() -> 5, () -> 0L, ms -> { throw new IllegalStateException("sleep"); }), "4,5");
        final boolean[] held = {false}; final int[] looks = {0};
        SweepHealth.waitForWork(() -> { held[0] |= Thread.holdsLock(SweepHealth.class); return looks[0]++ < 2 ? 1 : 0; }, () -> 0L,
                ms -> held[0] |= Thread.holdsLock(SweepHealth.class));
        eq("W6 no read and no sleep runs inside the class monitor", looks[0] + " " + held[0], "3 false");

        if (failed > 0) { System.out.println(failed + " case(s) failed"); System.exit(1); }
        System.out.println("all sweep-health cases passed");
    }

    /** One waitForWork: {@code count} units run; read number {@code end} finds none (0: never), or throws when
     *  {@code end} is negative; each sleep takes {@code step} ms (0: what was asked). After 1000 reads the work ends, so
     *  a wait with no bound fails here instead of hanging. */
    static String waited(int count, int end, long step) {
        final long[] now = {7000}; final int[] reads = {0}, sleeps = {0};
        int left = SweepHealth.waitForWork(() -> {
            int n = ++reads[0];
            if (n == -end) throw new IllegalStateException("read");
            return count == 0 || n == end || n > 1000 ? 0 : count;
        }, () -> now[0], ms -> { sleeps[0]++; now[0] += step > 0 ? step : ms; });
        return "left=" + left + " reads=" + reads[0] + " sleeps=" + sleeps[0] + " ms=" + (now[0] - 7000);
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
    // NWP-20270105-02: the exit hook, replaced before any onReceive, so no case ends this JVM.
    static final java.util.concurrent.atomic.AtomicInteger exits = new java.util.concurrent.atomic.AtomicInteger();
    /** The work a restart scheduled: alarms set and services started. A restart must leave both at zero. */
    static String scheduled() { return "alarms=" + android.app.AlarmManager.sets.size() + " starts=" + Context.starts.size(); }
    /** The events so far, read under the list's own lock: in a mutant the worker can add one while a case reads. */
    static String order() { synchronized (BroadcastReceiver.events) { return String.join(",", BroadcastReceiver.events); } }
    /** NWP-20270106-01: the PendingIntent of the last alarm, every field. */
    static String armedStart() {
        PendingIntent p = android.app.AlarmManager.lastPi;
        return p == null ? "none" : p.kind + " user=" + p.user + " req=" + p.req + " flags=" + p.flags + " "
                + (p.intent.target == null ? "null" : p.intent.target.getSimpleName()) + " action=" + p.intent.action + " " + p.intent.extras;
    }
    /** NWP-20270107-19: the sleeps of this restart's wait, the sleep after which the running work ends (0: never), and
     *  the sleep during which a sign-out begins (0: none). */
    static volatile int waits, endsAt, signOutAt;
    /** The running work of the next restart, and nothing slept yet. */
    static void work(int units, int ends, int signOut) {
        CredentialService.units = units; waits = 0; endsAt = ends; signOutAt = signOut;
    }
    /** A session whose next check is the first at which the stuck pass's restart may be claimed; the daemon answers
     *  {@code claim}. Everything the restart does from here on is counted from zero. */
    static void stuckPass(Context c, int claim) throws Exception {
        NotificationManager.reset(); SweepHealth.reset(); SweepHealth.passBegan(0); android.app.AlarmManager.reset();
        UnarchiveService.pending = true; UnarchiveService.stuck = true; UnarchiveService.claim = claim; UnarchiveService.claims = 0;
        exits.set(0); Context.starts.clear(); Context.stops.clear(); work(0, 0, 0);
        receive(c, 0); receive(c, 20 * 60 * 1000L);
        BroadcastReceiver.events.clear(); android.util.Log.lines.clear();
    }
    static int logged(String line) { return java.util.Collections.frequency(android.util.Log.lines, line); }
    static final String CRED_STOP = "CredentialService@11 action=null {}", SWEEP_STOP = "UnarchiveService@11 action=null {}";
    /** One whole broadcast at {@code now}: onReceive, the PendingResult finish, and the end of the worker thread, which
     *  runs on after the finish when a restart was granted. */
    static void receive(Context c, long now) throws Exception { receive(c, now, new Intent()); }
    static void receive(Context c, long now, Intent i) throws Exception {
        android.os.SystemClock.now = now;
        new SweepHealthReceiver().onReceive(c, i);
        if (!BroadcastReceiver.last.finished.await(10, java.util.concurrent.TimeUnit.SECONDS)) {
            System.out.println("--- FAIL the receiver did not finish"); failed++;
        }
        for (Thread t : Thread.getAllStackTraces().keySet()) {
            if (!"nowhere-sweep-health".equals(t.getName())) continue;
            t.join(10000);
            if (t.isAlive()) { System.out.println("--- FAIL the receiver's worker did not end"); failed++; }
        }
    }
    // NWP-20270107-13: the notice's Fix and the gate's re-kick, each with the system's service list set by the case.
    static ActivityManager.RunningServiceInfo svc(int user, int pid, long restarting) {
        return new ActivityManager.RunningServiceInfo("UnarchiveService", user, pid, restarting);
    }
    static int count(String line) { return Collections.frequency(android.util.Log.lines, line); }
    static final String FIX_START = "[UnarchiveService@11 action=" + SweepHealth.ACTION_FIX
            + " {nowhere.unarchive.byhand=true, nowhere.unarchive.sweep=true}]";
    static final String STOPPED = "sweep service: restarting with no process, stopped before the next start",
            UNREAD = "sweep service: could not be read or stopped, the start is sent anyway";
    /** Tap Fix with these services listed: the events in order, the stops, the starts, and the two fixed lines. */
    static String fixTap(ActivityManager.RunningServiceInfo... listed) throws Exception {
        ActivityManager.services.clear(); ActivityManager.services.addAll(Arrays.asList(listed));
        Context.starts.clear(); Context.stops.clear(); BroadcastReceiver.events.clear(); android.util.Log.lines.clear();
        receive(new Context(11), 0, new Intent().setAction(SweepHealth.ACTION_FIX));
        return order() + " " + Context.stops + " " + Context.starts + " stopped=" + count(STOPPED) + " unread=" + count(UNREAD);
    }
    /** A sweep that never answers (or answers at once): the gate's check, every step an event. */
    static String kick(String pass) {
        final List<String> ev = new ArrayList<>(); final long[] t = {0};
        SweepKickCheck.run(new SweepKickCheck.Io() {
            public long now() { return t[0]; }
            public void sleep(long ms) { t[0] += ms; }
            public boolean current() { return true; }
            public String passReply() { return pass; }
            public String sweepReply() { return "NONE"; }
            public void free() { ev.add("free"); } // no @Override: against a SweepKickCheck without it the case fails
            public void rekick() { ev.add("start"); }
            public void log(String line) { ev.add(line.substring(line.indexOf(": ") + 2)); }
        });
        return String.join(",", ev);
    }
    static void fixCases() throws Exception {
        NotificationManager.reset(); android.app.AlarmManager.reset(); SweepHealth.reset();
        UnarchiveService.pending = true; UnarchiveService.stuck = true; UnarchiveService.claim = 1;
        UnarchiveService.claims = 0; exits.set(0); int gates0 = UnarchiveService.gateReads;
        final String stop = "[UnarchiveService@11 action=null {}]";
        final String freed = "stop,start,finish " + stop + " " + FIX_START + " stopped=1 unread=0";
        final String untouched = "start,finish [] " + FIX_START + " stopped=0 unread=0";
        eq("Fix, a parked service: stopped once, then one by-hand start, then the finish", fixTap(svc(11, 0, 5000)), freed);
        eq("Fix, a parked service listed twice: the same", fixTap(svc(11, 0, 0), svc(11, 0, 5000)), freed);
        eq("Fix, a parked service listed twice, the restart entry first: the same", fixTap(svc(11, 0, 5000), svc(11, 0, 0)), freed);
        eq("Fix, a service with a process: never stopped, the start goes", fixTap(svc(11, 77, 0)), untouched);
        eq("Fix, a process in one entry and a restart in the other: never stopped, in either order",
                fixTap(svc(11, 77, 0), svc(11, 0, 5000)) + " / " + fixTap(svc(11, 0, 5000), svc(11, 77, 0)), untouched + " / " + untouched);
        eq("Fix, no such service: nothing stopped, the start goes", fixTap(), untouched);
        eq("Fix, another service of this user parked: nothing stopped, the start goes",
                fixTap(new ActivityManager.RunningServiceInfo("CredentialService", 11, 0, 5000)), untouched);
        eq("Fix, another user's service parked: nothing stopped, the start goes", fixTap(svc(12, 0, 5000)), untouched);
        ActivityManager.failRead = true;
        eq("Fix, the read throws: one fixed line, one start", fixTap(svc(11, 0, 5000)), "start,finish [] " + FIX_START + " stopped=0 unread=1");
        ActivityManager.failRead = false; Context.failStop = "UnarchiveService";
        eq("Fix, the stop throws: one fixed line, one start", fixTap(svc(11, 0, 5000)), "start,finish [] " + FIX_START + " stopped=0 unread=1");
        Context.failStop = null; Context.failStart = true;
        eq("Fix, the start refused: one line with the exception's class, the broadcast is finished",
                fixTap(svc(11, 0, 5000)) + " " + count("sweep service: the Fix start was refused: java.lang.IllegalStateException"),
                "stop,finish " + stop + " [] stopped=1 unread=0 1");
        Context.failStart = false;
        eq("Fix runs no check: no gate read, no claim, no post, no cancel, nothing armed, no exit",
                (UnarchiveService.gateReads - gates0) + " " + UnarchiveService.claims + " " + NotificationManager.posts + " "
                + NotificationManager.cancels + " " + android.app.AlarmManager.sets.size() + " " + exits.get(), "0 0 0 0 0 0");
        // The gate's side: the same helper for a named user, from the gate's own context (user 0).
        ActivityManager.services.clear(); ActivityManager.services.add(svc(11, 0, 5000));
        Context.stops.clear(); Context.starts.clear();
        SweepSvc.freeIfParked(new Context(0), 11);
        eq("the gate frees the session user's service, not its own, and starts nothing", Context.stops + " " + Context.starts, stop + " []");
        ActivityManager.services.clear(); Context.stops.clear(); Context.starts.clear();
        eq("a silent sweep: the rekick line, free, re-kick, once each, then gave-up", kick("NONE"), "rekick,free,start,gave-up");
        eq("a sweep that began: ok, nothing freed and nothing re-kicked", kick("PASS 1"), "ok");
        UnarchiveService.pending = false; UnarchiveService.stuck = false; UnarchiveService.claim = -1; UnarchiveService.claims = 0;
        UnarchiveService.gateReads = 0; SweepHealth.reset(); NotificationManager.reset();
    }
    public static void main(String[] a) throws Exception {
        Context c = new Context(11);
        SweepHealthReceiver.sExit = () -> { BroadcastReceiver.events.add("exit"); exits.incrementAndGet(); };
        // NWP-20270107-19: no case sleeps: the clock moves. After 1000 sleeps the work ends, so a wait with no bound fails.
        SweepHealthReceiver.sSleep = ms -> {
            android.os.SystemClock.now += ms;
            int n = ++waits;
            if (n == 1) BroadcastReceiver.events.add("wait");
            if (n == signOutAt) SignOutGate.begin();
            if (n == endsAt || n >= 1000) CredentialService.units = 0;
        };
        fixCases();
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
        eq("the notice's Fix is a broadcast to SweepHealthReceiver in this user", fx.kind + " " + fx.user + " " + fx.intent.target.getSimpleName(), "broadcast 11 SweepHealthReceiver");
        eq("the notice's Fix carries ACTION_FIX and no extra", fx.intent.action + " " + fx.intent.extras, SweepHealth.ACTION_FIX + " {}");
        eq("the notice's Fix: request 0x0A33, immutable, update current", fx.req + " " + fx.flags,
                0x0A33 + " " + (PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT));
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
                "2 " + SweepHealth.BODY_STILL + " 2 Fix broadcast " + HealthNotice.SIGN_OUT);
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
                + SweepHealth.reportValue(android.os.SystemClock.now).endsWith(" stuck=1 restarts=0"),
                "1 1 / 2 1 " + HealthNotice.SIGN_OUT + " / true");
        UnarchiveService.stuck = false; SweepHealthReceiver.show(c, SweepHealth.NONE);

        // NWP-20270105-02: a stuck check whose restart the daemon grants: cancel, finish, armed, stop, stop, exit, in that
        // order (NWP-20270107-19: armed after the finish; no wait with no work running; both services stopped); it posts nothing, asks once and ends the process once. The report carries the daemon's count. NWP-20270106-01:
        // it arms exactly one alarm, for the new process's Auto sweep, and starts no service itself. NWP-20261224-23: it
        // stops each service once, after the finish and before the exit, with an intent that carries nothing.
        long M = 60 * 1000L;
        NotificationManager.reset(); SweepHealth.reset(); SweepHealth.passBegan(0);
        UnarchiveService.pending = true; UnarchiveService.stuck = true; UnarchiveService.claim = 1; UnarchiveService.claims = 0;
        UnarchiveService.restarts = 1; exits.set(0); android.app.AlarmManager.reset(); Context.starts.clear(); Context.stops.clear();
        receive(c, 0); receive(c, 20 * M);
        int posts0 = NotificationManager.posts; BroadcastReceiver.events.clear(); android.util.Log.lines.clear();
        receive(c, 20 * M + SweepHealth.STUCK_MS);
        eq("restart granted, no work running: cancel, finish, armed, stop, stop, exit in that order", order(), "cancel,finish,armed,stop,stop,exit");
        eq("restart granted: posts nothing, one claim, one exit, the fixed log line, the count in the report",
                (NotificationManager.posts - posts0) + " " + UnarchiveService.claims + " " + exits.get() + " "
                + android.util.Log.lines.contains("sweep health: stuck pass, restarting the chooser process") + " "
                + SweepHealth.reportValue(android.os.SystemClock.now).endsWith(" stuck=1 restarts=1"),
                "0 1 1 true true");
        eq("restart granted: arms exactly one alarm and starts no service itself", scheduled(), "alarms=1 starts=0");
        // Literals, not SweepHealth's names: the ids and the time are the contract. 6 = ONE_SHOT | IMMUTABLE.
        eq("the armed start: one exact ELAPSED_REALTIME_WAKEUP alarm, 5000 ms after the check, no work running",
                android.app.AlarmManager.sets + " +" + (android.app.AlarmManager.lastWhen - android.os.SystemClock.now), "[exact 2] +5000");
        eq("the armed start: the foreground sweep-only start of UnarchiveService in this user, one shot, not by hand",
                armedStart(), "fgservice user=11 req=" + 0x0A34 + " flags=6 UnarchiveService action=null "
                + "{nowhere.unarchive.netrekick=true, nowhere.unarchive.sweep=true}");
        eq("the armed start: its fixed log line, once", java.util.Collections.frequency(android.util.Log.lines,
                "sweep health: one Auto sweep start armed after the restart"), 1);
        // NWP-20261224-23: the stop names the service and nothing else: no action and no extra, so it is not a sweep start.
        eq("the stops: CredentialService, then UnarchiveService, both in this user with no action and no extras", String.valueOf(Context.stops),
                "[" + CRED_STOP + ", " + SWEEP_STOP + "]");
        eq("the credential stop: its fixed log line with found=1, once",
                logged("sweep health: the credential service was stopped before the restart (found=1)"), 1);
        eq("no work running: the wait's line says 0 s and 0 units, no sleep", logged("sweep health: the restart waited 0 s for running work, units left=0")
                + " sleeps=" + waits, "1 sleeps=0");
        eq("the stop: its fixed log line with found=1, once", java.util.Collections.frequency(android.util.Log.lines,
                "sweep health: the sweep service was stopped before the restart (found=1)"), 1);
        // A second stuck check of the same pass does not claim again: Sign out alone, no exit, nothing more armed.
        receive(c, 20 * M + SweepHealth.STUCK_MS + 5 * M);
        eq("a second stuck check does not claim again: Sign out alone, no second exit, nothing more armed",
                UnarchiveService.claims + " " + exits.get() + " " + scheduled() + " " + NotificationManager.last.actions.size() + " "
                + NotificationManager.last.actions.get(0).title, "1 1 alarms=1 starts=0 1 " + HealthNotice.SIGN_OUT);
        eq("a second stuck check stops no service again", Context.stops.size(), 2);
        UnarchiveService.stuck = false; SweepHealthReceiver.show(c, SweepHealth.NONE);

        // NWP-20270106-01: the exact alarm refused: one inexact alarm, the same start and time, and the restart still runs.
        // Both refused: nothing is armed, a fixed line says so, and the restart still runs.
        for (boolean both : new boolean[] { false, true }) {
            NotificationManager.reset(); SweepHealth.reset(); SweepHealth.passBegan(0); android.app.AlarmManager.reset();
            UnarchiveService.stuck = true; UnarchiveService.claim = 1; UnarchiveService.claims = 0; exits.set(0);
            Context.stops.clear();
            receive(c, 0); receive(c, 20 * M);
            BroadcastReceiver.events.clear(); android.util.Log.lines.clear();
            android.app.AlarmManager.failExact = true; android.app.AlarmManager.failInexact = both;
            receive(c, 20 * M + SweepHealth.STUCK_MS);
            String did = order() + " " + scheduled() + " exits=" + exits.get()
                    + " refused=" + android.util.Log.lines.contains("sweep health: exact alarm refused, the start is armed inexact")
                    + " failed=" + android.util.Log.lines.contains("sweep health: the start after the restart could not be armed")
                    + " armed=" + android.util.Log.lines.contains("sweep health: one Auto sweep start armed after the restart");
            if (both) eq("exact and inexact refused: nothing armed, the failure is logged, the restart still runs", did,
                    "cancel,finish,stop,stop,exit alarms=0 starts=0 exits=1 refused=true failed=true armed=false");
            else eq("exact alarm refused: one inexact alarm, the same start and time, the restart still runs",
                    did + " " + android.app.AlarmManager.sets + " +" + (android.app.AlarmManager.lastWhen - android.os.SystemClock.now)
                    + " " + armedStart(),
                    "cancel,finish,armed,stop,stop,exit alarms=1 starts=0 exits=1 refused=true failed=false armed=true [inexact 2] +5000 "
                    + "fgservice user=11 req=" + 0x0A34 + " flags=6 UnarchiveService action=null "
                    + "{nowhere.unarchive.netrekick=true, nowhere.unarchive.sweep=true}");
            UnarchiveService.stuck = false; SweepHealthReceiver.show(c, SweepHealth.NONE);
        }

        // NWP-20261224-23: a sweep stop that throws: that service is not stopped, one fixed line says so, and the restart still runs: the
        // exit follows the finish, once.
        NotificationManager.reset(); SweepHealth.reset(); SweepHealth.passBegan(0); android.app.AlarmManager.reset();
        UnarchiveService.stuck = true; UnarchiveService.claim = 1; UnarchiveService.claims = 0; exits.set(0);
        Context.stops.clear();
        receive(c, 0); receive(c, 20 * M);
        BroadcastReceiver.events.clear(); android.util.Log.lines.clear();
        Context.failStop = "UnarchiveService";
        receive(c, 20 * M + SweepHealth.STUCK_MS);
        Context.failStop = null;
        eq("the sweep stop refused: only CredentialService stopped, the failure is logged once, the restart still runs",
                order() + " stops=" + Context.stops + " exits=" + exits.get()
                + " failed=" + java.util.Collections.frequency(android.util.Log.lines,
                        "sweep health: the sweep service could not be stopped before the restart")
                + " stopped=" + android.util.Log.lines.contains("sweep health: the sweep service was stopped before the restart (found=1)"),
                "cancel,finish,armed,stop,exit stops=[" + CRED_STOP + "] exits=1 failed=1 stopped=false");
        UnarchiveService.stuck = false; SweepHealthReceiver.show(c, SweepHealth.NONE);

        // NWP-20270107-19: the credential stop that throws: one fixed line, and the sweep stop and the exit still run.
        stuckPass(c, 1);
        Context.failStop = "CredentialService";
        receive(c, 20 * M + SweepHealth.STUCK_MS);
        Context.failStop = null;
        eq("the credential stop refused: the failure is logged once, the sweep stop and the exit still run",
                order() + " stops=" + Context.stops + " exits=" + exits.get()
                + " failed=" + logged("sweep health: the credential service could not be stopped before the restart")
                + " stopped=" + logged("sweep health: the credential service was stopped before the restart (found=1)"),
                "cancel,finish,armed,stop,exit stops=[" + SWEEP_STOP + "] exits=1 failed=1 stopped=0");

        // NWP-20270107-19: work that ends inside the wait: the start is armed after the wait, 5 s after its end.
        long T0 = 20 * M + SweepHealth.STUCK_MS;
        stuckPass(c, 1); work(2, 90, 0);
        receive(c, T0);
        eq("work that ends: cancel, finish, wait, armed, stop, stop, exit in that order", order(), "cancel,finish,wait,armed,stop,stop,exit");
        eq("work that ends: 45 s waited, the start 5000 ms after the wait's end, one exit, the wait's line",
                (android.os.SystemClock.now - T0) + " +" + (android.app.AlarmManager.lastWhen - android.os.SystemClock.now) + " " + scheduled()
                + " exits=" + exits.get() + " line=" + logged("sweep health: the restart waited 45 s for running work, units left=0"),
                "45000 +5000 alarms=1 starts=0 exits=1 line=1");

        // Work that never ends: the restart follows at the bound, once.
        stuckPass(c, 1); work(1, 0, 0);
        receive(c, T0);
        eq("work that never ends: one exit, at the bound, with the units left in the line", order() + " " + (android.os.SystemClock.now - T0)
                + " exits=" + exits.get() + " line=" + logged("sweep health: the restart waited 120 s for running work, units left=1"),
                "cancel,finish,wait,armed,stop,stop,exit 120000 exits=1 line=1");

        // A sign-out begun during the wait, and one begun before it: nothing is armed, stopped or ended, one fixed line.
        // The sign-out then fails: the restart is spent, so the next check offers Sign out alone and claims nothing.
        for (boolean during : new boolean[] { true, false }) {
            String w = during ? "a sign-out begun during the wait" : "a sign-out begun before the wait";
            stuckPass(c, 1); int posts1 = NotificationManager.posts;
            if (during) work(1, 3, 1); else SignOutGate.begin();
            receive(c, T0);
            eq(w + ": nothing is armed, stopped or ended, one fixed line", order() + " " + scheduled() + " stops=" + Context.stops.size()
                    + " exits=" + exits.get() + " posts=" + (NotificationManager.posts - posts1)
                    + " line=" + logged("sweep health: a sign-out has begun, the restart is called off"),
                    (during ? "cancel,finish,wait" : "cancel,finish") + " alarms=0 starts=0 stops=0 exits=0 posts=0 line=1");
            SignOutGate.end();
            receive(c, T0 + 5 * M);
            n = NotificationManager.last;
            eq(w + ", which failed: the next check offers Sign out alone, no second claim, no exit", n.actions.size() + " "
                    + n.actions.get(0).title + " posts=" + (NotificationManager.posts - posts1) + " claims=" + UnarchiveService.claims
                    + " exits=" + exits.get() + " " + scheduled(),
                    "1 " + HealthNotice.SIGN_OUT + " posts=1 claims=1 exits=0 alarms=0 starts=0");
        }
        work(0, 0, 0); UnarchiveService.stuck = false; SweepHealthReceiver.show(c, SweepHealth.NONE);

        // NWP-20270105-02: a LIMIT and an unanswered claim, each through the real reply parser (-1), keep Sign out alone:
        // no exit, nothing armed. NWP-20261224-23: and no service is stopped. NWP-20270107-19: with work running, no wait.
        for (String reply : new String[] { "LIMIT 2", null }) {
            NotificationManager.reset(); SweepHealth.reset(); SweepHealth.passBegan(0); android.app.AlarmManager.reset();
            UnarchiveService.stuck = true; UnarchiveService.claim = SweepHealth.restartGranted(reply);
            UnarchiveService.claims = 0; exits.set(0); Context.stops.clear();
            receive(c, 0); receive(c, 20 * M); BroadcastReceiver.events.clear(); work(1, 0, 0);
            receive(c, 20 * M + SweepHealth.STUCK_MS);
            n = NotificationManager.last;
            eq((reply == null ? "restart unanswered" : "restart LIMIT") + ": Sign out alone is posted, one claim, no exit and nothing armed",
                    n.actions.size() + " " + n.actions.get(0).title + " " + UnarchiveService.claims + " " + exits.get() + " " + scheduled(),
                    "1 " + HealthNotice.SIGN_OUT + " 1 0 alarms=0 starts=0");
            eq((reply == null ? "restart unanswered" : "restart LIMIT") + ": no wait and no service is stopped",
                    order() + " sleeps=" + waits + " stops=" + Context.stops.size(), "finish sleeps=0 stops=0");
            work(0, 0, 0);
            UnarchiveService.stuck = false; SweepHealthReceiver.show(c, SweepHealth.NONE);
        }
        UnarchiveService.stuck = false; UnarchiveService.restarts = -1; SweepHealthReceiver.show(c, SweepHealth.NONE);

        // NWP-20270105-02: a new process starts free. One class loader enters SweepJoin and marks the pass stuck; a NEW
        // loader of the same compiled classes finds the walk free and the rule unmeasured, and its whole not-stuck
        // broadcast starts nothing, stops nothing (NWP-20261224-23) and ends nothing.
        java.net.URL[] out = { SweepHealthReceiverCases.class.getProtectionDomain().getCodeSource().getLocation() };
        String f1, f2;
        try (java.net.URLClassLoader l1 = new java.net.URLClassLoader(out, ClassLoader.getPlatformClassLoader());
             java.net.URLClassLoader l2 = new java.net.URLClassLoader(out, ClassLoader.getPlatformClassLoader())) {
            f1 = (String) l1.loadClass("com.nowhere.chooser.FreshDriver").getMethod("first").invoke(null);
            f2 = (String) l2.loadClass("com.nowhere.chooser.FreshDriver").getMethod("second").invoke(null);
        }
        eq("fresh process: the first loader holds the walk and a stuck pass", f1,
                "true FIRING quiet_s=1320 fix=none running=1 finished=0 stuck=1 restarts=0 " + SweepHealth.SIGN_OUT_ONLY);
        eq("fresh process: a new loader starts with the walk free, unmeasured, stuck=0; its broadcast claims, schedules, stops and exits nothing",
                f2, "false UNMEASURED quiet_s=0 fix=none running=0 finished=0 stuck=0 restarts=0 / alarms=0 starts=0 exits=0 claims=0 posts=0 stops=0");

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

# sweep_run <SweepHealth> <SweepHealthReceiver> <SweepHealthRelay> <SweepSvc> <SweepKickCheck> -> 0 pass, 1 a case failed or HANG, 3 compile.
sweep_run() {
  local d p q rc consts rule
  d=$(mktemp -d -p "$W"); p="$d/pure/com/nowhere/chooser"; q="$d/rcv/com/nowhere/chooser"; mkdir -p "$p" "$q"
  # The rule alone, no stubs.
  cp "$1" "$p/SweepHealth.java"; cp "$SCASES" "$p/SweepHealthCases.java"
  "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$d/pout" "$p"/*.java || return 3
  timeout 60 "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/pout" com.nowhere.chooser.SweepHealthCases; rc=$?
  if [ "$rc" = 124 ]; then echo "HANG: the sweep-health cases did not finish inside the 60 s guard"; return 1; fi
  [ "$rc" = 0 ] || return 1
  # The receiver and the relay on the android.* stubs.
  cp "$1" "$q/SweepHealth.java"; cp "$2" "$q/SweepHealthReceiver.java"; cp "$3" "$q/SweepHealthRelay.java"
  cp "$SJ" "$q/SweepJoin.java"; cp "$HN" "$q/HealthNotice.java"; cp "$SG" "$q/SignOutGate.java"; cp "$RCASES" "$q/SweepHealthReceiverCases.java"
  # NWP-20270107-13: SweepSvc and SweepKickCheck whole, and CredSvcWatch's real Rule with the constants it uses, lifted
  # as core/vendor-common/bin/test-credsvc-watch-java.sh does.
  cp "$4" "$q/SweepSvc.java"; cp "$5" "$q/SweepKickCheck.java"
  consts=$(grep -E '^    static final String [A-Z_]+ = "[A-Za-z]+";$' "$CW")
  rule=$(awk '/^    static final class Rule \{$/ { on = 1 } on { print } on && /^    }$/ { exit }' "$CW")
  if [ -z "$consts" ] || [ -z "$rule" ]; then echo "--- FAIL CredSvcWatch.java's Rule or its constants were not found"; return 1; fi
  printf 'package com.nowhere.chooser;\nfinal class CredSvcWatch {\n%s\n%s\n}\n' "$consts" "$rule" > "$q/CredSvcWatch.java"
  # NWP-20270105-02: driven in two class loaders by the fresh-process case.
  cat > "$q/FreshDriver.java" <<'EOF'
package com.nowhere.chooser;
public class FreshDriver {
    static final long M = 60 * 1000L;
    public static String first() {
        boolean owns = SweepJoin.enter(0);
        SweepHealth.passBegan(0);
        SweepHealth.check(true, true, false, true, true, 0);
        SweepHealth.check(true, true, false, true, true, 20 * M);
        int offer = SweepHealth.check(true, true, false, true, true, 22 * M);
        return (owns && SweepJoin.running()) + " " + SweepHealth.reportValue(22 * M) + " " + offer;
    }
    public static String second() throws Exception {
        String before = SweepJoin.running() + " " + SweepHealth.reportValue(0);
        final int[] exits = {0};
        SweepHealthReceiver.sExit = () -> exits[0]++;
        UnarchiveService.pending = true; UnarchiveService.stuck = false; UnarchiveService.claim = 1;
        new SweepHealthReceiver().onReceive(new android.content.Context(11), new android.content.Intent());
        if (!android.content.BroadcastReceiver.last.finished.await(10, java.util.concurrent.TimeUnit.SECONDS)) return "no finish";
        Thread.sleep(300);
        return before + " / alarms=" + android.app.AlarmManager.sets.size() + " starts=" + android.content.Context.starts.size()
                + " exits=" + exits[0] + " claims="
                + UnarchiveService.claims + " posts=" + android.app.NotificationManager.posts
                + " stops=" + android.content.Context.stops.size();
    }
}
EOF
  cat > "$q/R.java" <<'EOF'
package com.nowhere.chooser;
class R { static class drawable { static final int ic_backup_warn = 1; } }
EOF
  cat > "$q/DaemonSocket.java" <<'EOF'
package com.nowhere.chooser;
class DaemonSocket { static String roundTrip(String m, int cap) { return ""; } }
EOF
  # NWP-20270107-19: the running units, set by the cases.
  cat > "$q/CredentialService.java" <<'EOF'
package com.nowhere.chooser;
class CredentialService { static volatile int units; static int inFlight() { return units; } }
EOF
  cat > "$q/UnarchiveService.java" <<'EOF'
package com.nowhere.chooser;
class UnarchiveService {
    static final String EXTRA_SWEEP = "nowhere.unarchive.sweep";
    static final String EXTRA_BY_HAND = "nowhere.unarchive.byhand";
    static final String EXTRA_NET_REKICK = "nowhere.unarchive.netrekick";
    static volatile boolean pending;
    static volatile int gateReads;
    static java.util.List<String> pendingAutoApps(android.content.Context c, boolean log) {
        return pending ? java.util.Collections.singletonList("p") : java.util.Collections.<String>emptyList();
    }
    static boolean[] sweepHealthGates(android.content.Context c) { gateReads++; return new boolean[] { false, true }; }
    static volatile boolean stuck;
    static boolean sweepStuck() { return stuck; }
    // NWP-20270105-02: the daemon's restart answers, settable.
    static volatile int claim = -1, claims, restarts = -1;
    static int sweepRestartClaim() { claims++; return claim; }
    static int sweepRestarts() { return restarts; }
}
EOF
  "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$d/rout" $(find "$STUBS" "$q" -name '*.java') || return 3
  timeout 60 "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/rout" com.nowhere.chooser.SweepHealthReceiverCases; rc=$?
  if [ "$rc" = 124 ]; then echo "HANG: the sweep-health receiver cases did not finish inside the 60 s guard"; return 1; fi
  [ "$rc" = 0 ] || return 1
}

# sweep_pins <SweepHealth> <SweepHealthReceiver> <SweepHealthRelay> <UnarchiveService> <ChooserActivity>
#            <ProfileActivity> <manifest> <NowhereApp> <SweepSvc> <UnarchiveReceiver> <CredentialService> -> 0 pass, 1 a pin failed.
sweep_pins() {
  local bad=0 w rs rpost hpost s3 s1 sp joined osc gates stk rchk f rcl rrd orcv lit sfix kio tap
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
  rchk=$(member "$2" 'static boolean check(Context ctx) {')
  rcl=$(member "$4" 'static int sweepRestartClaim() {')
  rrd=$(member "$4" 'static int sweepRestarts() {')
  orcv=$(member "$2" 'public void onReceive(final Context ctx, Intent intent) {')
  sfix=$(member "$9" 'static void fix(Context ctx) {')
  kio=$(member "$5" 'private static final class SweepKickIo implements SweepKickCheck.Io {')
  tap=$(member "${10}" 'public void onReceive(Context ctx, Intent intent) {')
  if [ ! -s "$w" ] || [ ! -s "$rs" ] || [ ! -s "$rpost" ] || [ ! -s "$hpost" ] || [ -z "$s3" ] || [ -z "$s1" ] \
     || [ -z "$sp" ] || [ -z "$joined" ] || [ -z "$osc" ] || [ -z "$gates" ] || [ -z "$rchk" ] || [ -z "$rcl" ] \
     || [ -z "$rrd" ] || [ -z "$orcv" ] || [ -z "$sfix" ] || [ -z "$kio" ] || [ -z "$tap" ]; then
    echo "  PIN   ERROR a sweep-health member was not found (watcher, reportStatus, post, postHealthNotice, step," \
         "stepProgress, sweepAutoJoined, onStartCommand, sweepHealthGates, the receiver's check, sweepRestartClaim," \
         "sweepRestarts, onReceive, SweepSvc.fix, SweepKickIo, UnarchiveReceiver's onReceive)" >&2
    return 1
  fi
  if grep -qE 'android\.' "$1" || grep -qE '^import ' "$1"; then
    echo "  PIN   P-S0 SweepHealth.java must stay pure (java.lang and java.util.function only)" >&2; bad=1; fi
  # NWP-20270107-13: the Fix is two halves: the notice's broadcast, and the start SweepSvc.fix sends when it arrives.
  perl -0ne 'exit(/getBroadcast\(ctx, SweepHealth\.FIX_REQUEST,\s*new Intent\(ctx, SweepHealthReceiver\.class\)\.setAction\(SweepHealth\.ACTION_FIX\),\s*android\.app\.PendingIntent\.FLAG_IMMUTABLE \| android\.app\.PendingIntent\.FLAG_UPDATE_CURRENT\)/ ? 0 : 1)' "$rpost" \
    || { echo "  PIN   P-S1 the notice's Fix is not a bare ACTION_FIX broadcast to SweepHealthReceiver" >&2; bad=1; }
  perl -0e '$_ = shift; exit(/\n        freeIfParked\(ctx, android\.os\.UserHandle\.myUserId\(\)\);\n\s*try \{\s*ctx\.startForegroundService\(new Intent\(ctx, UnarchiveService\.class\)\.setAction\(SweepHealth\.ACTION_FIX\)\s*\.putExtra\(UnarchiveService\.EXTRA_SWEEP, true\)\s*\.putExtra\(UnarchiveService\.EXTRA_BY_HAND, true\)\);/ ? 0 : 1)' "$sfix" \
    || { echo "  PIN   P-S1 the Fix start is not ACTION_FIX with EXTRA_SWEEP and EXTRA_BY_HAND (the \"Install pending apps now\" start), after freeIfParked" >&2; bad=1; }
  for f in "$s3" "$s1"; do
    perl -0e '$_ = shift; exit(/SweepStall\.enter\([^;]*\);\n\s*SweepHealth\.advance\(android\.os\.SystemClock\.elapsedRealtime\(\)\);/ ? 0 : 1)' "$f" \
      || { echo "  PIN   P-S2 a step( helper does not call SweepHealth.advance after SweepStall.enter" >&2; bad=1; }
  done
  perl -0e '$_ = shift; exit(/SweepStall\.progress\([^;]*\);\n\s*SweepHealth\.advance\(android\.os\.SystemClock\.elapsedRealtime\(\)\);/ ? 0 : 1)' "$sp" \
    || { echo "  PIN   P-S2 stepProgress( does not call SweepHealth.advance after SweepStall.progress" >&2; bad=1; }
  perl -0ne 'exit(/if \(req != null\) DaemonSocket\.roundTrip\(req, 5000\);\n\s*SweepHealth\.advance\(android\.os\.SystemClock\.elapsedRealtime\(\)\);/ ? 0 : 1)' "$4" \
    || { echo "  PIN   P-S2 the AUTO-SWEEP-APP send does not call SweepHealth.advance" >&2; bad=1; }
  if grep -qE 'startService|startForegroundService|LOGOUT' "$2"; then
    echo "  PIN   P-S3 SweepHealthReceiver starts a service or signs out itself (SweepSvc.fix starts the sweep, at the user's tap)" >&2; bad=1; fi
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
    && [ "$(cat "$DIR"/*.java | grep -c '0x0A34')" = 1 ] && grep -qF 'RESTART_START_REQUEST = 0x0A34;' "$1" \
    || { echo "  PIN   P-S13 the ids 0x0A32, 0x0A33 and 0x0A34 are not each held once, by SweepHealth" >&2; bad=1; }
  # NWP-20270105-02: the two restart reads send exactly their literal, 2 s cap, through SweepHealth's parsers.
  perl -0e '$_ = shift; exit(/return SweepHealth\.restartGranted\(DaemonSocket\.roundTrip\("AUTO-SWEEP-RESTART\\n", 2000\)\);/
            && /catch \(Throwable \w+\) \{\s*return -1;\s*\}/ ? 0 : 1)' "$rcl" \
    && perl -0e '$_ = shift; exit(/return SweepHealth\.restartsRead\(DaemonSocket\.roundTrip\("GET-SWEEP-RESTARTS\\n", 2000\)\);/
            && /catch \(Throwable \w+\) \{\s*return -1;\s*\}/ ? 0 : 1)' "$rrd" \
    || { echo "  PIN   P-S15 sweepRestartClaim or sweepRestarts does not send its literal with a 2000 cap through restartGranted / restartsRead" >&2; bad=1; }
  # killProcess only in sExit's default; sExit runs once, after the PendingResult finish. NWP-20270107-19: between the
  # two, in this order and nothing else: the wait and its line, the sign-out that calls the restart off, the armed start,
  # CredentialService's stop and UnarchiveService's stop (NWP-20261224-23), each its own statement. Comments are dropped.
  if [ "$(grep -c 'killProcess' "$2")" != 1 ] \
     || ! grep -qF 'static Runnable sExit = () -> android.os.Process.killProcess(android.os.Process.myPid());' "$2" \
     || [ "$(grep -c 'sExit\.run()' "$2")" != 1 ] \
     || ! perl -0e '$_ = shift; s{[ \t]*//[^\n]*}{}g;
                    exit(/\} finally \{\s*pr\.finish\(\);\s*\}\s*if \(restart\) \{\s*long from = android\.os\.SystemClock\.elapsedRealtime\(\);\s*int left = SweepHealth\.waitForWork\([^;]*\);\s*android\.util\.Log\.i\([^;]*\);\s*if \(SignOutGate\.begun\(\)\) \{\s*android\.util\.Log\.i\([^;]*\);\s*restart = false;\s*\}\s*\}\s*if \(restart\) sStartAfterRestart\.accept\(ctx\);\s*if \(restart\) sStopCredService\.accept\(ctx\);\s*if \(restart\) sStopSweepService\.accept\(ctx\);\s*if \(restart\) sExit\.run\(\);\s*\}, "nowhere-sweep-health"\);/ ? 0 : 1)' "$orcv"; then
    echo "  PIN   P-S16 killProcess is not only in sExit's default, or sExit does not run once, after pr.finish(), the wait, the sign-out test, the armed start and both stops" >&2; bad=1; fi
  # The lane and the pass slot are plain static fields: a new process starts with them free (no file or daemon read).
  if ! grep -qxF '    private static final OwnedLock MAT_LOCK = new OwnedLock();' "$4" \
     || ! grep -qxF '    static volatile Thread SWEEP_THREAD;' "$4" \
     || [ -n "$(grep -oE 'SWEEP_THREAD = [^;]*;' "$4" | grep -vE '^SWEEP_THREAD = (Thread\.currentThread\(\)|null);$')" ]; then
    echo "  PIN   P-S17 MAT_LOCK or SWEEP_THREAD is not a plain static declaration (or SWEEP_THREAD is set from elsewhere)" >&2; bad=1; fi
  # NWP-20270106-01: a granted restart arms one start and nothing else arms or starts anything. The granted branch is the
  # cancel, the log line and the return (NWP-20270107-19: onReceive arms the start, after the wait; P-S16); the receiver names an alarm only inside that
  # hook's default, exact in a try whose catch logs and falls back; its one foreground-service PendingIntent is this
  # start and its one broadcast is the Fix (NWP-20270107-13); NowhereApp starts no sweep at process birth. (Before: the restart schedules nothing.)
  if ! perl -0e '$_ = shift; exit(/if \(SweepHealth\.claimRestart\(offer\) && UnarchiveService\.sweepRestartClaim\(\) > 0\) \{\n((?:(?!\n            \}\n).)*?)\n            \}\n/s
                && $1 =~ /\A\s*synchronized \(LOCK\) \{\s*cancel\(ctx\);\s*sPosted = SweepHealth\.NONE;\s*\}\s*android\.util\.Log\.i\("NowhereChooser", "sweep health: stuck pass, restarting the chooser process"\);\s*return true;\s*\z/ ? 0 : 1)' "$rchk" \
     || [ "$(grep -oF 'sStartAfterRestart.accept(' "$2" | wc -l)" != 1 ] \
     || ! perl -0ne 'exit 1 unless s/^    static java\.util\.function\.Consumer<Context> sStartAfterRestart = ctx -> \{\n(.*?)^    \};\n//ms;
                     my $h = $1; exit 1 if /AlarmManager|setExact|AllowWhileIdle/;
                     exit($h =~ /try \{\s*am\.setExactAndAllowWhileIdle\([^;]*\);\s*\} catch \(Throwable \w+\) \{\s*android\.util\.Log\.w\([^;]*\);\s*am\.setAndAllowWhileIdle\([^;]*\);\s*\}/ ? 0 : 1)' "$2" \
     || grep -qE 'getService\(' "$2" \
     || [ "$(grep -oF 'getBroadcast(' "$2" | wc -l)" != 1 ] \
     || [ "$(grep -oF 'getForegroundService(' "$2" | wc -l)" != 1 ] \
     || grep -qE 'UnarchiveService|EXTRA_SWEEP' "$8"; then
    echo "  PIN   P-S18 the granted restart does not arm exactly one start through sStartAfterRestart, something else names an alarm or a start, or NowhereApp starts the sweep" >&2; bad=1; fi
  # NWP-20270106-01: the armed start runs the sweep only: the extra the cases use is the real one, and the real service's
  # netRekick branch sweeps not by hand and returns before any switch-landing work.
  lit=$(grep -E '^    static final String EXTRA_NET_REKICK = "[^"]*";$' "$SELF")
  if [ -z "$lit" ] || ! grep -qxF -- "$lit" "$4" \
     || ! perl -0e '$_ = shift; exit 1 unless /netRekick = intent != null && intent\.getBooleanExtra\(EXTRA_NET_REKICK, false\);/;
                exit 1 unless /\n                if \(netRekick\) \{\n(.*?)\n                \}\n/s;
                my ($b, $end) = ($1, $+[0]); my ($l, $d) = (index($_, "LANDING.set("), index($_, "DiscardNoticeActivity.check"));
                exit($b =~ /try \{ sweepAutoJoined\(false\); \}/ && $b =~ /\n                    return;\z/
                     && $l >= $end && $d >= $end ? 0 : 1)' "$osc"; then
    echo "  PIN   P-S19 EXTRA_NET_REKICK differs from the cases' literal, or its branch does not run sweepAutoJoined(false) and return before the switch-landing work" >&2; bad=1; fi
  # NWP-20261224-23, NWP-20270107-19: the receiver stops two services, each only in its hook's default: UnarchiveService
  # and CredentialService, with an intent that carries nothing, in a try whose catch only logs. Each hook is called once
  # (P-S16 holds where).
  if [ "$(grep -oF 'stopService(' "$2" | wc -l)" != 2 ] \
     || [ "$(grep -oF 'sStopSweepService.accept(' "$2" | wc -l)" != 1 ] \
     || [ "$(grep -oF 'sStopCredService.accept(' "$2" | wc -l)" != 1 ] \
     || ! perl -0ne 'for my $p (["sStopSweepService", "UnarchiveService"], ["sStopCredService", "CredentialService"]) {
                       my ($h, $c) = @$p;
                       exit 1 unless /^    static java\.util\.function\.Consumer<Context> $h = ctx -> \{\n(.*?)^    \};\n/ms;
                       exit 1 unless $1 =~ /\A\s*try \{\s*boolean found = ctx\.stopService\(new Intent\(ctx, $c\.class\)\);\s*android\.util\.Log\.i\([^;]*\);\s*\} catch \(Throwable \w+\) \{\s*android\.util\.Log\.w\([^;]*\);\s*\}\s*\z/;
                     } exit 0' "$2"; then
    echo "  PIN   P-S20 the receiver does not stop exactly two services, UnarchiveService through sStopSweepService and CredentialService through sStopCredService, each once with a bare intent, or a failed stop is not only logged" >&2; bad=1; fi
  # NWP-20270107-19: the wait reads the real count of running units, by the clock that runs while the phone sleeps, and
  # its sleep is a real one.
  if ! perl -0ne 'exit(/^    private void finishUnit\(\) \{\n[^\n]*ACTIVE\.decrementAndGet\(\)[^\n]*\n    \}\n.*?^    static int inFlight\(\) \{ return ACTIVE\.get\(\); \}\n/ms ? 0 : 1)' "${11}" \
     || [ "$(grep -oF 'SweepHealth.waitForWork(' "$2" | wc -l)" != 1 ] \
     || ! perl -0e '$_ = shift; exit(/SweepHealth\.waitForWork\(CredentialService::inFlight,\s*android\.os\.SystemClock::elapsedRealtime, sSleep\);/ ? 0 : 1)' "$orcv" \
     || ! perl -0ne 'exit(/^    static java\.util\.function\.LongConsumer sSleep = ms -> \{\s*try \{\s*Thread\.sleep\(ms\);/m ? 0 : 1)' "$2"; then
    echo "  PIN   P-S24 the restart's wait does not read CredentialService::inFlight (ACTIVE.get()) by elapsedRealtime with a real sleep" >&2; bad=1; fi
  # NWP-20270107-13: SweepSvc stops one service, with nothing between the test and the stop, and sends one start.
  if [ "$(grep -oF 'stopService(' "$9" | wc -l)" != 1 ] || [ "$(grep -oF 'startForegroundService(' "$9" | wc -l)" != 1 ] \
     || ! perl -0ne 'exit(/\n\s*if \(CredSvcWatch\.Rule\.stuck\(seen\.found, seen\.pid, seen\.restartingAt\)\) \{\n\s*ctx\.createContextAsUser\(android\.os\.UserHandle\.of\(uid\), 0\)\.stopService\(new Intent\(ctx, UnarchiveService\.class\)\);\n/ ? 0 : 1)' "$9"; then
    echo "  PIN   P-S21 SweepSvc does not hold one stopService( directly under Rule.stuck( and one startForegroundService(" >&2; bad=1; fi
  # ... the gate's Io frees the kicked user's service (SweepKickCheck.run's order is a case) ...
  if [ "$(grep -cF 'SweepSvc.' <<<"$kio")" != 1 ] \
     || ! grep -qxF '        @Override public void free() { SweepSvc.freeIfParked(appCtx, uid); }' <<<"$kio"; then
    echo "  PIN   P-S22 SweepKickIo.free does not call SweepSvc.freeIfParked(appCtx, uid)" >&2; bad=1; fi
  # ... and a placeholder tap is remembered on the receiver's thread, after the gate and before its start, and forgotten
  # when that start is refused. Comments are dropped first.
  perl -0e '$_ = shift; s{^\s*//[^\n]*\n}{}mg;
            my $n = () = /TapMemory\.add\(/g; my $m = () = /TapMemory\.remove\(/g; exit 1 unless $n == 1 && $m == 1 && !/new Thread/;
            my ($g, $a, $s) = (index($_, "UnarchiveGate.accept("), index($_, "if (!TapMemory.add(tapFile, tapSerial, pkg)) "), index($_, "ctx.startForegroundService("));
            exit 1 unless $g >= 0 && $g < $a && $a < $s;
            exit 1 unless /tapFile = TapMemory\.file\(ctx\.getFilesDir\(\)\);\s*tapSerial = ctx\.getSystemService\(android\.os\.UserManager\.class\)\.getSerialNumberForUser\(android\.os\.Process\.myUserHandle\(\)\);/;
            exit(substr($_, $s) =~ /\A[^;]*;\s*\} catch \(Throwable t\) \{.*?if \(!TapMemory\.remove\(tapFile, tapSerial, pkg\)\) .*?if \(unarchiveId >= 0\)/s ? 0 : 1)' "$tap" \
    || { echo "  PIN   P-S23 UnarchiveReceiver does not gate, remember the tap, then start, in that order, or keeps the tap after a refused start" >&2; bad=1; }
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

# suite: every pin and case, on the files MH MR CH PA MF SH SR SL US NA SV KC UR CS name (mut overrides one of them for its run).
# 3 when a copy did not compile, 1 when a pin or a case failed. RUNS names the compiled runs: "media sweep" for the
# plain run; a mutant skips the runs that never compile its file (ChooserActivity, ProfileActivity, UnarchiveService,
# UnarchiveReceiver, NowhereApp and CredentialService are only read as data, by the pins, which every mutant runs).
RUNS="media sweep"
suite() {
  local p q r=0 s=0
  pins "$MH" "$MR" "$CH" "$PA" "$MF"; p=$?
  sweep_pins "$SH" "$SR" "$SL" "$US" "$CH" "$PA" "$MF" "$NA" "$SV" "$UR" "$CS"; q=$?
  case " $RUNS " in *" media "*) run "$MH" "$MR"; r=$? ;; esac
  case " $RUNS " in *" sweep "*) sweep_run "$SH" "$SR" "$SL" "$SV" "$KC"; s=$? ;; esac
  if [ "$r" = 3 ] || [ "$s" = 3 ]; then return 3; fi
  if [ "$p" != 0 ] || [ "$q" != 0 ] || [ "$r" != 0 ] || [ "$s" != 0 ]; then return 1; fi
  return 0
}

echo "== $MH and $SH"
suite || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED by the assertion named -- one that does not apply or compile proves nothing)"
fails=0
# mut <label> <mh|mr|ch|pa|sh|sr|us|na|sv|kc|ur|cs> <perl-expr> <the output text that must convict it>
mut() {
  local d src m rc
  local MH="$MH" MR="$MR" CH="$CH" PA="$PA" SH="$SH" SR="$SR" US="$US" NA="$NA" SV="$SV" KC="$KC" UR="$UR" CS="$CS" RUNS
  d=$(mktemp -d -p "$W")
  case "$2" in mh) src="$MH" ;; mr) src="$MR" ;; ch) src="$CH" ;; pa) src="$PA" ;; sh) src="$SH" ;; sr) src="$SR" ;; us) src="$US" ;; na) src="$NA" ;;
    sv) src="$SV" ;; kc) src="$KC" ;; ur) src="$UR" ;; cs) src="$CS" ;;
    *) echo "  ERROR     $1 -- unknown target $2"; fails=$((fails+1)); return ;; esac
  m="$d/$(basename "$src")"
  if ! perl -0pe "$3" "$src" > "$m" || [ ! -s "$m" ]; then echo "  ERROR     $1 -- perl failed on the mutation"; fails=$((fails+1)); return; fi
  if cmp -s "$src" "$m"; then echo "  INERT     $1 -- the mutation changed nothing"; fails=$((fails+1)); return; fi
  case "$2" in mh) MH="$m" ;; mr) MR="$m" ;; ch) CH="$m" ;; pa) PA="$m" ;; sh) SH="$m" ;; sr) SR="$m" ;; us) US="$m" ;; na) NA="$m" ;;
    sv) SV="$m" ;; kc) KC="$m" ;; ur) UR="$m" ;; cs) CS="$m" ;; esac
  case "$2" in mh|mr) RUNS="media" ;; sh|sr|sv|kc) RUNS="sweep" ;; *) RUNS="" ;; esac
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
mut "S8 the Fix start loses EXTRA_BY_HAND" sv 's/\n\s*\.putExtra\(UnarchiveService\.EXTRA_BY_HAND, true\)//' 'PIN   P-S1 the Fix start'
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
mut "S20 a not-stuck check keeps the stuck start" sh 's/if \(!stuck\) \{ stuckSince = UNSET; restartAsked = false; \}/if (!stuck) { restartAsked = false; }/' '--- FAIL H12 stuck at 20 min'
# the stuck pass's restart (NWP-20270105-02)
mut "S21 claimRestart ignores restartAsked" sh 's/if \(offer != SIGN_OUT_ONLY \|\| restartAsked\) return false;/if (offer != SIGN_OUT_ONLY) return false;/' '--- FAIL H15 claimRestart: once at the first SIGN_OUT_ONLY'
mut "S22 restartGranted accepts LIMIT" sh 's/int n = oneDigit\(reply, "OK "\);/int n = reply != null \&\& reply.startsWith("LIMIT ") ? oneDigit(reply, "LIMIT ") : oneDigit(reply, "OK ");/' '--- FAIL H16 restartGranted'
mut "S23 the claim result unchecked, a LIMIT restarts" sr 's/UnarchiveService\.sweepRestartClaim\(\) > 0\) \{/(UnarchiveService.sweepRestartClaim() > 0 || true)) {/' '--- FAIL restart LIMIT'
mut "S24 sExit runs before pr.finish()" sr 's/\n[ \t]*\/\/ NWP-20270105-02: the broadcast is finished before the process ends\.\n[ \t]*if \(restart\) sExit\.run\(\);//; s/(\} finally \{\n([ \t]*))pr\.finish\(\);/$1if (restart) sExit.run();\n$2pr.finish();/' '--- FAIL restart granted, no work running: cancel, finish, armed, stop, stop, exit in that order'
mut "S25 the restart skips the cancel" sr 's/cancel\(ctx\);\n([ \t]*sPosted = SweepHealth\.NONE;\n[ \t]*\}\n[ \t]*android\.util\.Log\.i\("NowhereChooser", "sweep health: stuck pass)/$1/' '--- FAIL restart granted, no work running: cancel, finish, armed, stop, stop, exit in that order'
mut "S26 reportValue drops restarts" sh 's/ \+ " restarts=" \+ restarts;/;/' '--- FAIL H11 reportValue carries only the fixed fields'
mut "S27 restartAsked not cleared with stuckSince" sh 's/if \(!stuck\) \{ stuckSince = UNSET; restartAsked = false; \}/if (!stuck) { stuckSince = UNSET; }/' '--- FAIL H15 claimRestart: once at the first SIGN_OUT_ONLY'
mut "S28 the hook is also called on a LIMIT" sr 's/(\n([ \t]*)show\(ctx, offer\);\n)/\n$2if (offer == SweepHealth.SIGN_OUT_ONLY) sStartAfterRestart.accept(ctx);$1/' '--- FAIL restart LIMIT'
mut "S29 a granted restart arms no start" sr 's/[ \t]*if \(restart\) sStartAfterRestart\.accept\(ctx\);[^\n]*\n//' '--- FAIL restart granted: arms exactly one alarm and starts no service itself'
mut "S30 claimRestart also claims FIX_AND_SIGN_OUT" sh 's/if \(offer != SIGN_OUT_ONLY \|\| restartAsked\) return false;/if (offer < FIX_AND_SIGN_OUT || restartAsked) return false;/' '--- FAIL H15 never for NONE, FIX_ONLY or FIX_AND_SIGN_OUT'
# the one start after a granted restart (NWP-20270106-01)
mut "S31 the hook is called twice" sr 's/([ \t]*if \(restart\) sStartAfterRestart\.accept\(ctx\);[^\n]*\n)/$1$1/' '--- FAIL restart granted: arms exactly one alarm and starts no service itself'
mut "S32 the start is by hand" sr 's/(putExtra\(UnarchiveService\.EXTRA_NET_REKICK, true\))/$1.putExtra(UnarchiveService.EXTRA_BY_HAND, true)/' '--- FAIL the armed start: the foreground sweep-only start'
mut "S33 the start loses EXTRA_NET_REKICK" sr 's/\n\s*\.putExtra\(UnarchiveService\.EXTRA_NET_REKICK, true\)//' '--- FAIL the armed start: the foreground sweep-only start'
mut "S34 getService instead of getForegroundService" sr 's/getForegroundService\(ctx,(\s*SweepHealth\.RESTART_START_REQUEST)/getService(ctx,$1/' '--- FAIL the armed start: the foreground sweep-only start'
mut "S35 an inexact alarm only" sr 's/am\.setExactAndAllowWhileIdle\(/am.setAndAllowWhileIdle(/' '--- FAIL the armed start: one exact ELAPSED_REALTIME_WAKEUP alarm'
mut "S36 no fallback when the exact alarm is refused" sr 's/(the start is armed inexact"\);\n)[ \t]*am\.setAndAllowWhileIdle\([^\n]*\n/$1/' '--- FAIL exact alarm refused: one inexact alarm'
mut "S37 the restart also starts the service directly" sr 's/([ \t]*if \(restart\) sStartAfterRestart\.accept\(ctx\);[^\n]*\n)/$1            if (restart) ctx.startForegroundService(restartStartIntent(ctx));\n/' 'PIN   P-S3 SweepHealthReceiver starts'
mut "S38 the start is not one shot" sr 's/android\.app\.PendingIntent\.FLAG_ONE_SHOT \| //' '--- FAIL the armed start: the foreground sweep-only start'
mut "S39 the start is armed after the exit" sr 's/[ \t]*if \(restart\) sStartAfterRestart\.accept\(ctx\);[^\n]*\n//; s/if \(restart\) sExit\.run\(\);/if (restart) { sExit.run(); sStartAfterRestart.accept(ctx); }/' '--- FAIL restart granted, no work running: cancel, finish, armed, stop, stop, exit in that order'
mut "S40 the process birth starts the sweep" na 's/(super\.onCreate\(\);\n)/$1        startForegroundService(new android.content.Intent(this, UnarchiveService.class).putExtra(UnarchiveService.EXTRA_SWEEP, true));\n/' 'PIN   P-S18 the granted restart does not arm exactly one start'
mut "S41 the re-kick branch falls through to the switch-landing" us 's/(auto sweep \(re-kick\)", t\); \}\n[ \t]*finally \{ workerDone\(\); \}\n)[ \t]*return;\n/$1/' 'PIN   P-S19 EXTRA_NET_REKICK differs'
mut "S42 a failed arm escapes and the process does not end" sr 's/(could not be armed"\);\n)/$1            throw new IllegalStateException(t);\n/' '--- FAIL exact and inexact refused'
# the sweep service is stopped before the exit (NWP-20261224-23)
mut "S43 the restart does not stop the sweep service" sr 's/[ \t]*if \(restart\) sStopSweepService\.accept\(ctx\);\n//' '--- FAIL restart granted, no work running: cancel, finish, armed, stop, stop, exit in that order'
mut "S44 the stop runs after the exit" sr 's/([ \t]*if \(restart\) sStopSweepService\.accept\(ctx\);\n)([ \t]*\/\/[^\n]*\n[ \t]*if \(restart\) sExit\.run\(\);\n)/$2$1/' '--- FAIL restart granted, no work running: cancel, finish, armed, stop, stop, exit in that order'
mut "S45 the stop runs before pr.finish()" sr 's/[ \t]*if \(restart\) sStopSweepService\.accept\(ctx\);\n//; s/(\} finally \{\n([ \t]*))pr\.finish\(\);/$1if (restart) sStopSweepService.accept(ctx);\n$2pr.finish();/' '--- FAIL restart granted, no work running: cancel, finish, armed, stop, stop, exit in that order'
mut "S46 the stop also runs on a LIMIT" sr 's/(\n([ \t]*)show\(ctx, offer\);\n)/\n$2if (offer == SweepHealth.SIGN_OUT_ONLY) sStopSweepService.accept(ctx);$1/' '--- FAIL restart LIMIT: no wait and no service is stopped'
mut "S47 a failed stop escapes and the process does not end" sr 's/(the sweep service could not be stopped before the restart"\);\n)/$1            throw new IllegalStateException(t);\n/' '--- FAIL the sweep stop refused'
mut "S48 the stop carries the sweep extras" sr 's/ctx\.stopService\(new Intent\(ctx, UnarchiveService\.class\)\)/ctx.stopService(restartStartIntent(ctx))/' '--- FAIL the stops: CredentialService, then UnarchiveService, both in this user with no action and no extras'
mut "S49 the stop runs at every check, granted or not" sr 's/if \(restart\) (sStopSweepService\.accept\(ctx\);)/$1/' '--- FAIL fresh process: a new loader starts with the walk free'
mut "S50 the stop is also made outside the hook" sr 's/([ \t]*)(if \(restart\) sStopSweepService\.accept\(ctx\);\n)/$1$2$1if (restart) ctx.stopService(new Intent(ctx, UnarchiveService.class));\n/' 'PIN   P-S20 the receiver does not stop exactly two services'
# a sweep service held restarting with no process is freed before the re-kick and before the Fix's start (NWP-20270107-13)
mut "S51 the stop is always made" sv 's/if \(CredSvcWatch\.Rule\.stuck\([^)]*\)\) \{/if (true) {/' '--- FAIL Fix, a service with a process: never stopped'
mut "S52 the stop is never made" sv 's/\n[ \t]*ctx\.createContextAsUser\([^\n]*//' '--- FAIL Fix, a parked service: stopped once'
mut "S53 the stop is made after the start" sv 's/\n[ \t]*freeIfParked\(ctx, android\.os\.UserHandle\.myUserId\(\)\);//; s/(t\.getClass\(\)\.getName\(\)\);\n[ \t]*\}\n)/$1        freeIfParked(ctx, android.os.UserHandle.myUserId());\n/' '--- FAIL Fix, a parked service: stopped once'
mut "S54 only the first entry is read" sv 's/(seen\.add\(info\.pid, info\.restarting\);)/$1 break;/' '--- FAIL Fix, a parked service listed twice: the same'
mut "S55 the user is not compared" sv 's/ && android\.os\.UserHandle\.getUserId\(info\.uid\) == uid//' "--- FAIL Fix, another user's service parked"
mut "S56 a failed read swallows the start" sv 's/catch \(Throwable t\) (\{\n[^\n]*could not be read)/catch (SecurityException t) $1/' '--- FAIL Fix, the read throws'
mut "S57 a failed stop swallows the start" sv 's/catch \(Throwable t\) (\{\n[^\n]*could not be read)/catch (IllegalStateException t) $1/' '--- FAIL Fix, the stop throws'
mut "S58 the check does not free before the re-kick" kc 's/\n[ \t]*io\.free\(\);//' '--- FAIL a silent sweep: the rekick line, free, re-kick'
mut "S59 the check frees after the re-kick" kc 's/([ \t]*io\.free\(\);\n)([ \t]*io\.rekick\(\);\n)/$2$1/' '--- FAIL a silent sweep: the rekick line, free, re-kick'
mut "S60 SweepKickIo.free is empty" ch 's/public void free\(\) \{ SweepSvc\.freeIfParked\(appCtx, uid\); \}/public void free() { }/' 'PIN   P-S22 SweepKickIo.free'
mut "S61 the Fix starts the service directly again" sr 's/getBroadcast\(ctx, SweepHealth\.FIX_REQUEST,(\s*)new Intent\(ctx, SweepHealthReceiver\.class\)/getForegroundService(ctx, SweepHealth.FIX_REQUEST,$1new Intent(ctx, UnarchiveService.class)/' "--- FAIL the notice's Fix is a broadcast to SweepHealthReceiver"
mut "S62 the Fix broadcast runs a check" sr 's/\n[ \t]*if \(intent != null && SweepHealth\.ACTION_FIX[^\n]*//' '--- FAIL Fix runs no check'
mut "S63 the tap is not remembered" ur 's/\n[ \t]*if \(!TapMemory\.add\([^\n]*//' 'PIN   P-S23 UnarchiveReceiver does not gate'
mut "S64 the tap is remembered after the start" ur 's/(\n[ \t]*if \(!TapMemory\.add\([^\n]*)(.*?EXTRA_PKG, pkg\)\);)/$2$1/s' 'PIN   P-S23 UnarchiveReceiver does not gate'
mut "S65 the tap is kept after a refused start" ur 's/\n[ \t]*if \(!TapMemory\.remove\([^\n]*//' 'PIN   P-S23 UnarchiveReceiver does not gate'
mut "S66 a refused Fix start escapes" sv 's/catch \(Throwable t\) (\{\n[^\n]*Fix start was refused)/catch (SecurityException t) $1/' "--- FAIL Fix, the start refused"
mut "S67 an ok verdict frees too" kc 's/(if \(v == Verdict\.OK\) \{ )(io\.log\(LINE_OK\);)/$1io.free(); $2/' '--- FAIL a sweep that began: ok, nothing freed'
# the restart waits for the credential service's running work, then stops that service (NWP-20270107-19)
mut "S71 the restart does not wait" sr 's/int left = SweepHealth\.waitForWork\(CredentialService::inFlight,\s*android\.os\.SystemClock::elapsedRealtime, sSleep\);/int left = CredentialService.inFlight();/' '--- FAIL work that ends: cancel, finish, wait, armed, stop, stop, exit in that order'
mut "S72 the wait runs before pr.finish()" sr 's/int left = SweepHealth\.waitForWork\(CredentialService::inFlight,\s*android\.os\.SystemClock::elapsedRealtime, sSleep\);/int left = 0;/; s/(\} finally \{\n([ \t]*))pr\.finish\(\);/$1if (restart) SweepHealth.waitForWork(CredentialService::inFlight, android.os.SystemClock::elapsedRealtime, sSleep);\n$2pr.finish();/' '--- FAIL work that ends: cancel, finish, wait, armed, stop, stop, exit in that order'
mut "S73 the wait has no bound" sh 's/while \(left > 0 && now\.getAsLong\(\) - from < WORK_WAIT_MS\)/while (left > 0)/' '--- FAIL W3 work that never ends'
mut "S74 the receiver's clock for the wait stands still" sr 's/android\.os\.SystemClock::elapsedRealtime, sSleep/() -> 0L, sSleep/' '--- FAIL work that never ends: one exit, at the bound'
mut "S75 the start is armed before the wait" sr 's/[ \t]*if \(restart\) sStartAfterRestart\.accept\(ctx\);\n//; s/(\n([ \t]*)long from = [^\n]*\n)/\n$2sStartAfterRestart.accept(ctx);$1/' '--- FAIL work that ends: cancel, finish, wait, armed, stop, stop, exit in that order'
mut "S76 a sign-out does not call the restart off" sr 's/if \(SignOutGate\.begun\(\)\) \{/if (false) {/' '--- FAIL a sign-out begun before the wait: nothing is armed'
mut "S77 the sign-out is read before the wait" sr 's/(\n([ \t]*)long from = [^\n]*\n)/\n$2boolean out = SignOutGate.begun();$1/; s/if \(SignOutGate\.begun\(\)\) \{/if (out) {/' '--- FAIL a sign-out begun during the wait: nothing is armed'
mut "S78 the restart does not stop the credential service" sr 's/[ \t]*if \(restart\) sStopCredService\.accept\(ctx\);\n//' '--- FAIL restart granted, no work running: cancel, finish, armed, stop, stop, exit in that order'
mut "S79 the credential stop runs after the exit" sr 's/[ \t]*if \(restart\) sStopCredService\.accept\(ctx\);\n//; s/([ \t]*)(if \(restart\) sExit\.run\(\);\n)/$1$2$1if (restart) sStopCredService.accept(ctx);\n/' '--- FAIL restart granted, no work running: cancel, finish, armed, stop, stop, exit in that order'
mut "S80 the credential stop carries an extra" sr 's/new Intent\(ctx, CredentialService\.class\)/new Intent(ctx, CredentialService.class).putExtra("x", true)/' '--- FAIL the stops: CredentialService, then UnarchiveService'
mut "S81 a failed credential stop escapes and the process does not end" sr 's/(the credential service could not be stopped before the restart"\);\n)/$1            throw new IllegalStateException(t);\n/' '--- FAIL the credential stop refused'
mut "S82 a LIMIT waits too" sr 's/(\n([ \t]*)show\(ctx, offer\);\n)/\n$2if (offer == SweepHealth.SIGN_OUT_ONLY) SweepHealth.waitForWork(CredentialService::inFlight, android.os.SystemClock::elapsedRealtime, sSleep);$1/' '--- FAIL restart LIMIT: no wait and no service is stopped'
mut "S83 the wait holds the class monitor" sh 's/static int waitForWork\(/static synchronized int waitForWork(/' '--- FAIL W6 no read and no sleep runs inside the class monitor'
mut "S84 inFlight returns 0" cs 's/static int inFlight\(\) \{ return ACTIVE\.get\(\); \}/static int inFlight() { return 0; }/' 'PIN   P-S24 the restart'
mut "S85 a throw ends the wait with no count" sh 's/(catch \(Throwable t\) \{\n)([^\n]*the caller logs it\.)/$1            left = -1;\n$2/' '--- FAIL W4 a later read that throws ends the wait with the last count'
mut "S86 the wait's sleep does not sleep" sr 's/Thread\.sleep\(ms\);/Thread.sleep(0);/' 'PIN   P-S24 the restart'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
