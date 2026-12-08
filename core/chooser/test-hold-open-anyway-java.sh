#!/usr/bin/env bash
# test-hold-open-anyway-java.sh [--mutate] -- NWP-20261218-04 (backlog "All of shared storage restores after the gate, not
# only the six user-media folders"; docs/product-decisions.md 2026-11-23 option (a); Chester 2026-11-25: "yes, go with
# option 2 with the open anyway button"). While an app's hand-back waits for its files, the install notice says so and,
# after 10 s, offers "Open now anyway".
#
# THE JAVA HALF. It compiles the chooser's pure HoldWait and FetchQueue with UnarchiveService's hold-wait members LIFTED
# from the real source (the members block, the onStartCommand arm, qStart, qFinish, qNamed, fmtB) into a harness with
# small android.* stubs, and EXECUTES the cases:
#   J1  WAITING 0 and 9 s show no action; 10 and 11 s show "Open now anyway" with the one-line warning.
#   J2  NONE with no wait leaves the notice exactly as today's writer built it, and asks for no re-post.
#   J3  WAITING shows the phase title with the app and its position, and "<bytes> remaining".
#   J4  the action's tap (its PendingIntent's intent through the onStartCommand arm) sends exactly
#       "HOLD-OPEN-NOW\n<pkg>\n", off the calling thread, and starts no install.
#   J5  OK re-posts and puts the notice back to its phase; a later WAITING for that member is dropped.
#   J6  a reply or a tap for a member that has moved on changes nothing and sends nothing.
#   J7  a poll asks exactly "HOLD-WAIT\n<pkg>\n" for the current member; POLL_MS is 2000; no chooser log line names it.
#   J8  NONE after a wait ends it; a malformed or empty reply creates no wait.
#   J9  a tick with no member stops the poll and the next qStart starts it again; and a qStart that comes while a
#       tick checks for idle (forced: the tick's ACTIVE read waits for it) still leaves the next member a poll.
# and checks the real source (comments dropped):
#   S1  the four FG_ID writers call applyHoldWait after applyRoster and before they post.
#   S2  onStartCommand's HOLD_OPEN arm returns before any install starts (the sweep-hold arm stays first, as
#       test-sweep-hold-notice-java.sh N3 pins).
#   S3  qStart begins the member in HW and starts the poll; qFinish ends it; the poll uses HoldWait.POLL_MS; holdTick
#       stops the poll only through HW.idleStop, and onDestroy through HW.unwatch.
#
# THE GO HALF. It runs the agent's TestHold* tests (core/agent/hold_open_verb_test.go) plain, and under --mutate
# against broken copies of core/agent made inside this suite's temp root.
#
# --mutate: every mutant must FAIL its named assertion. A mutant that does not apply (INERT) or does not compile
# (BROKEN) is a failure, never a pass.
#
# It needs a JDK and Go, and it FAILS when either is missing: it never skips.
#
#   bash core/chooser/test-hold-open-anyway-java.sh            # the cases, the source checks and the Go tests
#   bash core/chooser/test-hold-open-anyway-java.sh --mutate   # ... plus the mutants
set -uo pipefail
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-hold-open-anyway-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
command -v go >/dev/null 2>&1 || { echo "test-hold-open-anyway-java: FAIL -- no go; this suite did NOT run" >&2; exit 2; }
command -v perl >/dev/null 2>&1 || { echo "test-hold-open-anyway-java: FAIL -- no perl; this suite did NOT run" >&2; exit 2; }
# ONE temp root: every class dir, generated source and mutant tree lives under it, and the trap removes it.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
"$JAVAC" -J-Djava.io.tmpdir="$W" -version 2>&1 | sed 's/^/using /'
. "$ROOT/core/agent/suite-report.sh" # score_mutant, report_plain_run
CH=core/chooser/src/com/nowhere/chooser

# ---------------------------------------------------------------------------------------------------------------- stubs
STUB=$W/stubs
mkdir -p "$STUB/android/app" "$STUB/android/content" "$STUB/android/util"
cat >"$STUB/android/content/Context.java" <<'EOF'
package android.content;
public class Context {}
EOF
cat >"$STUB/android/app/Service.java" <<'EOF'
package android.app;
public class Service extends android.content.Context { public void onDestroy() {} }
EOF
cat >"$STUB/android/R.java" <<'EOF'
package android;
public final class R { public static final class drawable { public static final int ic_media_play = 17301540; } }
EOF
cat >"$STUB/android/content/Intent.java" <<'EOF'
package android.content;
public class Intent {
    public final Class<?> target;
    public final java.util.Map<String, Object> extras = new java.util.HashMap<>();
    public Intent(Context c, Class<?> cls) { target = cls; }
    public Intent putExtra(String k, String v) { extras.put(k, v); return this; }
    public Intent putExtra(String k, long v) { extras.put(k, v); return this; }
    public String getStringExtra(String k) { Object o = extras.get(k); return o instanceof String ? (String) o : null; }
    public long getLongExtra(String k, long d) { Object o = extras.get(k); return o instanceof Long ? (Long) o : d; }
}
EOF
cat >"$STUB/android/app/PendingIntent.java" <<'EOF'
package android.app;
public class PendingIntent {
    public static final int FLAG_IMMUTABLE = 1 << 26, FLAG_UPDATE_CURRENT = 1 << 27;
    public final int code, flags; public final android.content.Intent intent;
    private PendingIntent(int c, android.content.Intent i, int f) { code = c; intent = i; flags = f; }
    public static PendingIntent getService(android.content.Context ctx, int c, android.content.Intent i, int f) { return new PendingIntent(c, i, f); }
}
EOF
cat >"$STUB/android/app/Notification.java" <<'EOF'
package android.app;
public class Notification {
    public static class Style {}
    public static class BigTextStyle extends Style {
        public CharSequence bigTitle, big;
        public BigTextStyle setBigContentTitle(CharSequence t) { bigTitle = t; return this; }
        public BigTextStyle bigText(CharSequence t) { big = t; return this; }
    }
    public static class Action {
        public final CharSequence title; public final PendingIntent pi;
        Action(CharSequence t, PendingIntent p) { title = t; pi = p; }
        public static class Builder {
            final CharSequence t; final PendingIntent p;
            public Builder(int icon, CharSequence t, PendingIntent p) { this.t = t; this.p = p; }
            public Action build() { return new Action(t, p); }
        }
    }
    public static class Builder {
        public CharSequence title, text; public boolean indeterminate; public int max, cur; public Style style;
        public final java.util.List<Action> actions = new java.util.ArrayList<>();
        public Builder setContentTitle(CharSequence t) { title = t; return this; }
        public Builder setContentText(CharSequence t) { text = t; return this; }
        public Builder setProgress(int m, int c, boolean i) { max = m; cur = c; indeterminate = i; return this; }
        public Builder setStyle(Style s) { style = s; return this; }
        public Builder addAction(Action a) { actions.add(a); return this; }
        public String dump() {
            String b = style instanceof BigTextStyle ? String.valueOf(((BigTextStyle) style).big) : "-";
            return title + "|" + text + "|" + max + "/" + cur + "/" + indeterminate + "|" + b + "|" + actions.size();
        }
    }
}
EOF
cat >"$STUB/android/util/Log.java" <<'EOF'
package android.util;
public final class Log {
    public static final java.util.List<String> LINES = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static int i(String t, String m) { LINES.add(m); return 0; }
    public static int w(String t, String m) { LINES.add(m); return 0; }
    public static int w(String t, String m, Throwable e) { LINES.add(m); return 0; }
}
EOF

# ---------------------------------------------------------------------------------------------------------------- cases
cat >"$W/HoldOpenCases.java" <<'EOF'
package com.nowhere.chooser;

import android.app.Notification;
import android.content.Intent;

public class HoldOpenCases {
    static int fails = 0;
    static void check(String id, boolean ok, String what) {
        if (ok) System.out.println("ok " + id + " " + what);
        else { System.out.println("FAIL " + id + " " + what); fails++; }
    }
    static final String PKG = "org.example.holdapp";

    /** A builder as today's updateNoticePhase builds it, before applyHoldWait. */
    static Notification.Builder today(UnarchiveService s) {
        return new Notification.Builder().setContentTitle(s.curTitle).setProgress(0, 0, true);
    }
    static Notification.Builder post(UnarchiveService s) {
        Notification.Builder b = today(s);
        s.applyHoldWaitForTest(b);
        return b;
    }
    static UnarchiveService fresh() throws Exception {
        UnarchiveService.drain();
        UnarchiveService.FQ.clear();
        DaemonSocket.sent.clear(); DaemonSocket.threads.clear(); DaemonSocket.replies.clear();
        UnarchiveService s = new UnarchiveService();
        UnarchiveService.FQ.enqueue(java.util.Arrays.asList(PKG, "org.example.next"));
        s.qStartForTest(PKG);
        s.reposts = 0;
        return s;
    }
    /** A poll answered with {@code reply}. */
    static void poll(UnarchiveService s, String reply) {
        DaemonSocket.replies.add(reply);
        s.tick();
    }

    public static void main(String[] a) throws Exception {
        String main = Thread.currentThread().getName();
        UnarchiveService.ACTIVE.set(1);

        // J7: the poll asks HOLD-WAIT for the current member.
        UnarchiveService s = fresh();
        poll(s, "NONE");
        check("J7", DaemonSocket.sent.size() == 1 && ("HOLD-WAIT\n" + PKG + "\n").equals(DaemonSocket.sent.get(0)),
                "a poll sends HOLD-WAIT for the current member: " + DaemonSocket.sent);
        check("J7", HoldWait.POLL_MS == 2000, "POLL_MS is 2000 (" + HoldWait.POLL_MS + ")");

        // J2: NONE with no wait leaves today's notice and asks for no re-post.
        String base = today(s).dump();
        check("J2", post(s).dump().equals(base) && s.reposts == 0,
                "NONE leaves today's notice: " + post(s).dump() + " vs " + base + ", reposts " + s.reposts);

        // J1 + J3: the threshold, the phase and the progress.
        for (long secs : new long[] { 0, 9, 10, 11 }) {
            s = fresh();
            poll(s, "WAITING " + secs + " 52428800");
            Notification.Builder b = post(s);
            boolean act = b.actions.size() == 1 && HoldWait.ACTION.equals(String.valueOf(b.actions.get(0).title));
            String big = b.style instanceof Notification.BigTextStyle ? String.valueOf(((Notification.BigTextStyle) b.style).big) : "";
            boolean warn = big.contains(HoldWait.WARNING);
            if (secs < 10) check("J1", !act && !warn && b.actions.isEmpty(), secs + " s: no action, no warning (" + b.dump() + ")");
            else check("J1", act && warn, secs + " s: the action and its warning (" + b.dump() + ")");
            check("J3", s.reposts == 1, secs + " s: WAITING re-posts the notice once (" + s.reposts + ")");
            check("J3", ("App files are arriving for App " + PKG + " (1 of 2)…").equals(String.valueOf(b.title)),
                    secs + " s: the phase title names the app and its position (" + b.title + ")");
            check("J3", "50 MB remaining".equals(String.valueOf(b.text)) && b.indeterminate,
                    secs + " s: the progress line (" + b.text + ")");
        }
        check("J1", HoldWait.WARNING.indexOf('\n') < 0, "the warning is one line");

        // J4: the tap sends HOLD-OPEN-NOW off the calling thread and starts no install.
        s = fresh();
        poll(s, "WAITING 12 1000");
        Notification.Builder b = post(s);
        Intent tap = b.actions.isEmpty() ? null : b.actions.get(0).pi.intent;
        check("J4", tap != null && tap.target == UnarchiveService.class && PKG.equals(tap.getStringExtra(UnarchiveService.EXTRA_HOLD_OPEN)),
                "the action's intent names this service and the package");
        check("J4", !b.actions.isEmpty() && b.actions.get(0).pi.code == 0x0A2D + 3,
                "the action's request code is its own (FG_ID + 3)");
        DaemonSocket.sent.clear(); DaemonSocket.threads.clear();
        DaemonSocket.replies.add("OK");
        int active = UnarchiveService.ACTIVE.get();
        int rc = tap == null ? -1 : s.arm(tap);
        UnarchiveService.drain();
        check("J4", DaemonSocket.sent.size() == 1 && ("HOLD-OPEN-NOW\n" + PKG + "\n").equals(DaemonSocket.sent.get(0)),
                "the tap sends HOLD-OPEN-NOW for the package: " + DaemonSocket.sent);
        check("J4", DaemonSocket.threads.size() == 1 && !DaemonSocket.threads.get(0).equals(main),
                "the send runs off the calling thread: " + DaemonSocket.threads);
        check("J4", rc == UnarchiveService.START_NOT_STICKY && UnarchiveService.ACTIVE.get() == active && s.fgPosts == 1,
                "the arm returns at once and starts no install (rc " + rc + ")");

        // J5: OK re-posts the phase; a later WAITING for that member is dropped.
        check("J5", s.reposts == 2, "OK re-posts the notice (" + s.reposts + ")");
        check("J5", post(s).dump().equals(today(s).dump()), "after OK the notice is its phase again: " + post(s).dump());
        poll(s, "WAITING 14 1000");
        check("J5", post(s).dump().equals(today(s).dump()) && s.reposts == 2, "a WAITING after OK is dropped");
        check("J5", !HoldWait.ACTION.equals(String.valueOf(today(s).title)), "the phase title is today's");

        // J5b: NONE to the tap changes nothing.
        s = fresh();
        poll(s, "WAITING 12 1000");
        tap = post(s).actions.get(0).pi.intent;
        DaemonSocket.replies.add("NONE");
        s.arm(tap);
        UnarchiveService.drain();
        check("J5", post(s).actions.size() == 1 && s.reposts == 1, "a NONE to the tap keeps the wait and its action");

        // J6: a member that has moved on.
        s = fresh();
        poll(s, "WAITING 12 1000");
        tap = post(s).actions.get(0).pi.intent;
        UnarchiveService.FQ.finish(PKG);
        s.qFinishForTest(PKG);
        s.qStartForTest("org.example.next");
        DaemonSocket.sent.clear();
        s.arm(tap);
        UnarchiveService.drain();
        check("J6", DaemonSocket.sent.isEmpty(), "a tap for a finished member sends nothing: " + DaemonSocket.sent);
        check("J6", post(s).actions.isEmpty() && !String.valueOf(post(s).title).startsWith(HoldWait.PHASE),
                "the next member's notice shows no wait of the previous one");
        Object[] c = UnarchiveService.HW.current();
        long oldGen = (Long) c[1] - 1;
        check("J6", !UnarchiveService.HW.onReply("org.example.next", oldGen, "WAITING 30 5"), "a reply for an old generation is dropped");
        check("J6", !UnarchiveService.HW.onReply(PKG, (Long) c[1], "WAITING 30 5"), "a reply for another package is dropped");
        check("J6", post(s).actions.isEmpty(), "a dropped reply shows nothing");
        s.qFinishForTest("org.example.next");
        check("J6", UnarchiveService.HW.current() == null, "qFinish of the member ends its wait");

        // J8: NONE after a wait ends it; a malformed reply creates none.
        s = fresh();
        poll(s, "WAITING 12 1000");
        poll(s, "NONE");
        check("J8", post(s).dump().equals(today(s).dump()) && s.reposts == 2, "NONE after a wait ends it and re-posts");
        for (String bad : new String[] { "", "WAITING", "WAITING 1", "WAITING x 1", "WAITING 1 -1", "WAITING 1 2 3",
                "WAITING  1 2", "waiting 12 1", "WAITING 99999999999999999999 1", "OK", "ERR" }) {
            s = fresh();
            poll(s, bad);
            check("J8", post(s).dump().equals(today(s).dump()) && s.reposts == 0, "a reply \"" + bad + "\" creates no wait");
        }
        check("J8", HoldWait.parse("WAITING 12 52428800") != null && HoldWait.parse("WAITING 12 52428800")[0] == 12
                && HoldWait.parse("WAITING 12 52428800")[1] == 52428800L, "parse reads WAITING's two numbers");

        // J9: the poll's on/off switch, and the idle tick that meets the next member's start (RF-001).
        s = fresh();
        check("J9", UnarchiveService.HW.watching(), "qStart starts the poll");
        s.qFinishForTest(PKG);
        s.tick();
        check("J9", !UnarchiveService.HW.watching(), "a tick with no member stops the poll");
        s.qStartForTest("org.example.next");
        check("J9", UnarchiveService.HW.watching(), "the next qStart starts the poll again");
        s.qFinishForTest("org.example.next");
        // The member is gone; the tick reads ACTIVE inside its idle check, and that read lets the next member's qStart
        // run on another thread (waiting up to 500 ms for it) before the check goes on.
        final UnarchiveService s9 = s;
        final Thread[] t9 = new Thread[1];
        UnarchiveService.ACTIVE.hook = () -> {
            t9[0] = new Thread(() -> s9.qStartForTest(PKG), "j9-next-member");
            t9[0].start();
            try { t9[0].join(500); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        };
        UnarchiveService.ACTIVE.hookThread = Thread.currentThread();
        s.tick();
        UnarchiveService.ACTIVE.hook = null;
        if (t9[0] != null) t9[0].join(5000);
        check("J9", t9[0] != null && !t9[0].isAlive(), "the forced transition ran (the tick read ACTIVE)");
        check("J9", PKG.equals(UnarchiveService.FQ.snapshot().named) && UnarchiveService.HW.current() != null,
                "the next member runs after the transition");
        check("J9", UnarchiveService.HW.watching(), "the next member keeps a poll after an idle tick met its start");
        s.qFinishForTest(PKG);
        UnarchiveService.HW.unwatch();

        // J7: no chooser log line names the package.
        boolean named = false;
        synchronized (android.util.Log.LINES) { for (String l : android.util.Log.LINES) if (l.contains("holdapp")) named = true; }
        check("J7", !named, "no chooser log line names the package");

        System.out.println(fails == 0 ? "== all hold-wait cases pass" : "== " + fails + " hold-wait case(s) FAILED");
        System.exit(fails == 0 ? 0 : 1);
    }
}
EOF
cat >"$W/DaemonSocket.java" <<'EOF'
package com.nowhere.chooser;
final class DaemonSocket {
    static final java.util.List<String> sent = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    static final java.util.List<String> threads = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    static final java.util.Deque<String> replies = new java.util.concurrent.ConcurrentLinkedDeque<>();
    static String roundTrip(String msg, int capMs) {
        sent.add(msg); threads.add(Thread.currentThread().getName());
        String r = replies.poll();
        return r == null ? "" : r;
    }
}
EOF

# code <file> <signature line>: the method from its signature to its closing `    }`, with whole-line comments dropped and
# trailing `//` comments stripped (a `//` inside a string literal is kept).
code() {
  perl -e '
    my ($f, $sig) = @ARGV; open(my $h, "<", $f) or die "$f: $!";
    my $in = 0;
    while (my $l = <$h>) {
      if (!$in) { next unless index($l, $sig) == 0; $in = 1; }
      next if $l =~ m{^\s*(//|\*|/\*)};
      $l =~ s{^((?:[^"/\n]|"(?:[^"\\\n]|\\.)*"|/(?![/*]))*)//.*$}{$1};
      print $l;
      last if $l =~ /^    \}$/;
    }' "$1" "$2"
}

# span <file> <first line prefix> <last line regex>: the lines from the first to the last, verbatim.
span() {
  perl -e '
    my ($f, $a, $z) = @ARGV; open(my $h, "<", $f) or die "$f: $!";
    my $in = 0;
    while (my $l = <$h>) {
      if (!$in) { next unless index($l, $a) == 0; $in = 1; }
      print $l;
      last if $l =~ /$z/;
    }' "$1" "$2" "$3"
}

# harness <root> <dir>: UnarchiveService's hold-wait members lifted from <root>'s source into <dir>/UnarchiveService.java.
harness() {
  local r=$1 d=$2 us="$1/$CH/UnarchiveService.java" members arm
  members=$(span "$us" '    static final String EXTRA_HOLD_OPEN' '^        super\.onDestroy\(\);$')
  [ -n "$members" ] || { echo "FAIL S0 the hold-wait members block was not found in UnarchiveService.java"; return 1; }
  members+=$'\n    }\n'
  arm=$(span "$us" '        final String holdOpen = intent' '^        \}$')
  [ -n "$arm" ] || { echo "FAIL S0 the HOLD_OPEN arm was not found in onStartCommand"; return 1; }
  {
    cat <<'EOF'
package com.nowhere.chooser;
import android.app.Notification;
import android.content.Intent;
class UnarchiveService extends android.app.Service {
    static final int START_NOT_STICKY = 2;
    private static final int FG_ID = 0x0A2D;
    static final FetchQueue FQ = new FetchQueue();
    /** ACTIVE as the service's AtomicInteger, with a test hook: a get() on hookThread runs hook once (J9 forces a
     *  transition there). AtomicInteger.get() is final, so this is its own class with the methods the lifted code uses. */
    static final class Active {
        private final java.util.concurrent.atomic.AtomicInteger n = new java.util.concurrent.atomic.AtomicInteger(0);
        volatile Runnable hook; volatile Thread hookThread;
        int get() {
            Runnable h = hook;
            if (h != null && Thread.currentThread() == hookThread) { hook = null; h.run(); }
            return n.get();
        }
        void set(int v) { n.set(v); }
        int incrementAndGet() { return n.incrementAndGet(); }
        int decrementAndGet() { return n.decrementAndGet(); }
    }
    static final Active ACTIVE = new Active();
    volatile CharSequence curTitle = "Setting up App org.example.holdapp (1 of 2)…";
    volatile String bytesPkg = null, curVerb = null;
    volatile long bytesDone = 0, bytesTotal = 0;
    int reposts, fgPosts, stops;
    void updateNotice(CharSequence t, String p) { reposts++; }
    void renderQueue() {}
    void startForegroundNotice() { fgPosts++; }
    void stopSelfSafely() { stops++; }
    CharSequence rosterText() { return null; }
    CharSequence friendlyName(String p) { return "App " + p; }
    void applyHoldWaitForTest(Notification.Builder b) { applyHoldWait(b); }
    void qStartForTest(String p) { qStart(p); }
    void qFinishForTest(String p) { qFinish(p); }
    void tick() { holdTick(); }
    static void drain() throws Exception { HOLD_IO.submit(() -> { }).get(); }
    int arm(Intent intent) {
EOF
    printf "%s\n" "$arm"
    printf '        return -1;\n    }\n'
    code "$us" '    private void qStart(String pkg) {'
    code "$us" '    private void qFinish(String pkg) {'
    code "$us" '    private String qNamed() {'
    code "$us" '    private static String fmtB(long b) {'
    printf '%s\n}\n' "$members"
  } >"$d/UnarchiveService.java"
}

# cases <root>: build the harness from <root> and run the cases. 3 when it does not build.
cases() {
  local r=$1 d src
  d=$(mktemp -d -p "$W"); src=$(mktemp -d -p "$W")
  harness "$r" "$src" || return 3
  "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -nowarn -d "$d" -sourcepath "$STUB" "$r/$CH/HoldWait.java" "$r/$CH/FetchQueue.java" \
    "$src/UnarchiveService.java" "$W/DaemonSocket.java" "$W/HoldOpenCases.java" 2>&1 || return 3
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$d" com.nowhere.chooser.HoldOpenCases
}

# pins <root>: the source checks over <root>'s UnarchiveService.
pins() {
  local us="$1/$CH/UnarchiveService.java" bad=0 sig c n
  for sig in '    private void startForegroundNotice() {' '    private void updateNotice(CharSequence title, String pkg) {' \
      '    private void updateNoticeBytes(String pkg, long doneB, long totalB) {' '    private void updateNoticePhase(String verb) {'; do
    c=$(code "$us" "$sig"); n=${sig#    private void }; n=${n%% {}
    if C="$c" perl -e '
        my $c = $ENV{C}; my $r = index($c, "applyRoster("); my $h = index($c, "applyHoldWait(");
        my $p = $c =~ /startForeground\(FG_ID/ ? index($c, "startForeground(FG_ID") : index($c, "nm.notify(FG_ID");
        exit(($r >= 0 && $h > $r && $p > $h) ? 0 : 1)'; then
      echo "ok S1 ${n} calls applyHoldWait after applyRoster, before its post"
    else
      echo "FAIL S1 ${n} does not call applyHoldWait after applyRoster and before its post"; bad=1
    fi
  done
  c=$(code "$us" '    public int onStartCommand(Intent intent, int flags, int startId) {')
  if C="$c" perl -e '
      my $c = $ENV{C}; my $t = index($c, "holdOpenTap("); exit 1 if $t < 0;
      my $rest = substr($c, $t); my $r = index($rest, "return START_NOT_STICKY;");
      my $s = index($rest, "if (sweep) {"); my $a = index($rest, "ACTIVE.incrementAndGet()");
      exit(($r >= 0 && $s > $r && $a > $r) ? 0 : 1)'; then
    echo "ok S2 the HOLD_OPEN arm returns before any install starts"
  else
    echo "FAIL S2 the HOLD_OPEN arm is missing or does not return before an install starts"; bad=1
  fi
  c=$(code "$us" '    private void qStart(String pkg) {')
  if [[ "$c" == *'HW.start(pkg)'* && "$c" == *'holdWatch()'* ]]; then echo "ok S3 qStart begins the member in HW and starts the poll"
  else echo "FAIL S3 qStart does not begin the member in HW or start the poll"; bad=1; fi
  c=$(code "$us" '    private void qFinish(String pkg) {')
  if [[ "$c" == *'HW.finish(pkg)'* ]]; then echo "ok S3 qFinish ends the member's wait"
  else echo "FAIL S3 qFinish does not end the member's wait"; bad=1; fi
  c=$(code "$us" '    private void holdWatch() {')
  if [[ "$c" == *'scheduleWithFixedDelay(this::holdTick, HoldWait.POLL_MS, HoldWait.POLL_MS'* ]]; then
    echo "ok S3 the poll runs every HoldWait.POLL_MS with a fixed delay"
  else echo "FAIL S3 the poll does not run every HoldWait.POLL_MS with a fixed delay"; bad=1; fi
  c=$(code "$us" '    private void holdTick() {')
  if [[ "$c" == *'if (HW.idleStop(() -> ACTIVE.get() > 0)) return;'* && "$c" != *'cancel('* ]]; then
    echo "ok S3 holdTick stops the poll only through HW.idleStop"
  else echo "FAIL S3 holdTick does not stop the poll through HW.idleStop alone"; bad=1; fi
  c=$(code "$us" '    public void onDestroy() {')
  if [[ "$c" == *'HW.unwatch();'* ]]; then echo "ok S3 onDestroy stops the poll"
  else echo "FAIL S3 onDestroy does not stop the poll"; bad=1; fi
  return "$bad"
}

# The Go tests by name (core/agent/hold_open_verb_test.go).
GORUN='^TestHold(WaitReplies|PkgLine|OpenNowWritesOnlyWhileWaiting|OpenNowKeepsOtherLinesNoDuplicate|VerbsLogNoPackage|VerbsRunFreeOfSessionMu)$'

# goplain <agent dir>: the Go tests, one report.
goplain() {
  local out rc
  out=$(cd "$1" && go test -count=1 -timeout 180s -run "$GORUN" . 2>&1); rc=$?
  report_plain_run "$rc" "$out"
}

# ---------------------------------------------------------------------------------------------------------------- plain
RC=0
echo "== Java cases"
out=$(cases "$ROOT"); rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || { echo "FAILED: the Java cases (rc=$rc)"; RC=1; }
echo "== source checks"
pins "$ROOT" || RC=1
echo "== Go tests"
goplain "$ROOT/core/agent" || RC=1
[ "$RC" -eq 0 ] || { echo "== test-hold-open-anyway-java: FAILED"; exit 1; }
[ "$MUTATE" = yes ] || { echo "== test-hold-open-anyway-java: all pass"; exit 0; }

# -------------------------------------------------------------------------------------------------------------- mutants
FAILS=0
# apply <file> <old> <new>: replace the one <old> in <file>; non-zero when it does not match exactly once.
apply() {
  F="$1" OLD="$2" NEW="$3" perl -e '
    my $f = $ENV{F}; open(my $h, "<", $f) or die; local $/; my $s = <$h>; close $h;
    my $n = () = $s =~ /\Q$ENV{OLD}\E/g; exit 1 if $n != 1;
    $s =~ s/\Q$ENV{OLD}\E/$ENV{NEW}/; open($h, ">", $f) or die; print $h $s; close $h;'
}

# jmut <label> <assertion id> <file under $CH> <old> <new>: a broken copy of the chooser; the Java cases or the source
# checks must FAIL the named assertion.
jmut() {
  local lbl=$1 id=$2 f=$3 old=$4 new=$5 m out rc
  m=$(mktemp -d -p "$W")
  mkdir -p "$m/$CH" && cp "$ROOT/$CH/HoldWait.java" "$ROOT/$CH/FetchQueue.java" "$ROOT/$CH/UnarchiveService.java" "$m/$CH/"
  if ! apply "$m/$CH/$f" "$old" "$new"; then echo "  INERT     $lbl -- the mutation did not apply"; FAILS=$((FAILS+1)); return; fi
  out=$(cases "$m"; pins "$m"); rc=$?
  if [[ "$out" == *"error:"* ]]; then echo "  BROKEN    $lbl -- the mutant did not compile"; FAILS=$((FAILS+1)); return; fi
  if [[ $'\n'"$out" == *$'\n'"FAIL $id "* ]]; then echo "  convicted $lbl (FAIL $id)"; return; fi
  echo "  SURVIVED  $lbl -- no FAIL $id"; printf '%s\n' "$out" | tail -n 15; FAILS=$((FAILS+1))
}

# gmut <label> <test name> <old> <new>: a broken copy of core/agent's hold_open_verb.go; the named Go test must FAIL.
GOCOPY=$W/agent
cp -r "$ROOT/core/agent" "$GOCOPY" || exit 2
cp "$GOCOPY/hold_open_verb.go" "$W/hold_open_verb.go.orig"
gmut() {
  local lbl=$1 test=$2 old=$3 new=$4 out rc
  cp "$W/hold_open_verb.go.orig" "$GOCOPY/hold_open_verb.go"
  if ! apply "$GOCOPY/hold_open_verb.go" "$old" "$new"; then echo "  INERT     $lbl -- the mutation did not apply"; FAILS=$((FAILS+1)); return; fi
  out=$(cd "$GOCOPY" && go test -count=1 -timeout 180s -run "$GORUN" . 2>&1); rc=$?
  if score_mutant "$lbl" "$rc" "$out"; then
    if [[ "$out" != *"--- FAIL: $test "* ]]; then echo "    ... but not by $test"; FAILS=$((FAILS+1)); fi
  else
    FAILS=$((FAILS+1))
  fi
  cp "$W/hold_open_verb.go.orig" "$GOCOPY/hold_open_verb.go"
}

echo "== mutants"
# M1, convicted by J1 ("0 s: no action"): the action shown before 10 s.
jmut "M1 the action shown before 10 s" J1 HoldWait.java 'this.action = secs >= OPEN_AFTER_S;' 'this.action = secs >= 0;'
# M2, convicted by TestHoldOpenNowWritesOnlyWhileWaiting ("G5 ... wrote media.holdopen while no wait named the package").
gmut "M2 HOLD-OPEN-NOW writes while not waiting" TestHoldOpenNowWritesOnlyWhileWaiting \
  'if _, _, ok := holdWaitFor(dest, pkg); !ok {' 'if _, _, ok := holdWaitFor(dest, pkg); false && !ok {'
# M3, convicted by TestHoldOpenNowKeepsOtherLinesNoDuplicate ("G6: media.holdopen = ..."): a duplicate line written.
gmut "M3 a duplicate line written" TestHoldOpenNowKeepsOtherLinesNoDuplicate 'if found {' 'if false && found {'
# M4, convicted by TestHoldOpenNowKeepsOtherLinesNoDuplicate ("G6: ... other lines kept"): another line dropped.
gmut "M4 another line dropped" TestHoldOpenNowKeepsOtherLinesNoDuplicate \
  $'\t\tkeep = append(keep, l)\n' ''
# M5, convicted by TestHoldVerbsLogNoPackage ("G7: a log line names the package").
gmut "M5 the package logged" TestHoldVerbsLogNoPackage \
  'fmt.Fprint(os.Stderr, "[logind] hold open-now: "+msg+"\n")' 'fmt.Fprint(os.Stderr, "[logind] hold open-now: "+msg+" "+pkg+"\n")'
# M6, convicted by J2 ("NONE leaves today's notice"): NONE read as a wait of 0 s.
jmut "M6 NONE changes the notice" J2 HoldWait.java \
  'if ("NONE".equals(reply)) {' 'if ("NONE".equals(reply)) reply = "WAITING 0 0"; if (false) {'
# M7, convicted by J5 ("after OK the notice is its phase again"): OK keeps the wait.
jmut "M7 OK keeps the wait" J5 HoldWait.java $'        boolean was = waiting;\n        waiting = false;\n        return was;' \
  $'        boolean was = waiting;\n        return was;'
# M8, convicted by J4 ("the send runs off the calling thread"): the tap sends on the calling thread.
jmut "M8 the tap sends on the calling thread" J4 UnarchiveService.java \
  '        HOLD_IO.execute(' '        ((java.util.concurrent.Executor) Runnable::run).execute('
# M9, convicted by S1: updateNoticePhase no longer carries the wait.
jmut "M9 a writer drops applyHoldWait" S1 UnarchiveService.java $'            applyRoster(b, t, null);\n            applyHoldWait(b);' \
  '            applyRoster(b, t, null);'
# M10, convicted by J6 ("a tap for a finished member sends nothing"): the tap skips its member check.
jmut "M10 the tap skips its member check" J6 UnarchiveService.java 'if (!HW.canOpen(p, g)) {' 'if (false) {'
# M11, convicted by J9 ("the next member keeps a poll after an idle tick met its start"): the idle check and the stop
# leave the member's lock, so a start between them finds the old poll running and the stop then cancels it (RF-001).
jmut "M11 the idle stop races the next start" J9 HoldWait.java \
  '    synchronized boolean idleStop(java.util.function.BooleanSupplier active) {' \
  '    boolean idleStop(java.util.function.BooleanSupplier active) {'
[ "$FAILS" -eq 0 ] && echo "== all mutations convicted" || { echo "== $FAILS mutation(s) not convicted"; exit 1; }
