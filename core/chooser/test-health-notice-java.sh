#!/usr/bin/env bash
# test-health-notice-java.sh [--mutate] -- what a health notice offers, and what its two buttons do, run under javac
# (NWP-20261201-10). Since NWP-20261227-10 it also runs the save-failing notice: SaveHealthNotice, its post and cancel,
# and HealthFixReceiver's Back up now branch (BACKUP, never a sign-out).
#
# WHY THIS IS COMMITTED. The decision of record (docs/product-decisions.md, 2026-11-08) says a check never repairs on
# its own and never signs a profile out, and the user decides. HealthNotice.offer is compiled with every row of its
# rule. postHealthNotice, cancelHealthNotice and HealthFixReceiver cannot compile off the build host, so their members
# are lifted and compiled against small stubs of android.*, and the buttons are read back from the stubs. The PINS read
# the sources as data.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS.
#
#   bash test-health-notice-java.sh            # the cases and the pins
#   bash test-health-notice-java.sh --mutate   # ... plus broken copies that must each be convicted by a named assertion
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
DIR="$root/core/chooser/src/com/nowhere/chooser"
HN="$DIR/HealthNotice.java"
HR="$DIR/HealthFixReceiver.java"
SHN="$DIR/SaveHealthNotice.java"
FFN="$DIR/FreeFullNotice.java"
LL="$DIR/LandingLine.java"
CH="$DIR/ChooserActivity.java"
MF="$root/core/chooser/AndroidManifest.xml"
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

# The android.* stubs: just enough to compile the lifted members, and to read back what they built.
STUBS="$W/stubs"; mkdir -p "$STUBS/android/app" "$STUBS/android/content" "$STUBS/android/os" "$STUBS/android/util" "$STUBS/android/graphics/drawable"
cat > "$STUBS/android/os/UserHandle.java" <<'EOF'
package android.os;
public class UserHandle { public final int id; UserHandle(int i) { id = i; } public static UserHandle of(int i) { return new UserHandle(i); } }
EOF
cat > "$STUBS/android/util/Log.java" <<'EOF'
package android.util;
public class Log { public static int i(String t, String m) { System.out.println("LOG " + m); return 0; } public static int w(String t, String m, Throwable e) { System.out.println("LOGW " + m + " " + e); return 0; } }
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
    public Context createContextAsUser(android.os.UserHandle h, int f) { return new Context(h.id); }
    public <T> T getSystemService(Class<T> c) { return c.cast(new android.app.NotificationManager(this)); }
}
EOF
cat > "$STUBS/android/content/Intent.java" <<'EOF'
package android.content;
public class Intent {
    public static final int FLAG_ACTIVITY_NEW_TASK = 0x10000000, FLAG_ACTIVITY_SINGLE_TOP = 0x20000000;
    public Class<?> target; public String className, action; public int flags;
    public final java.util.Map<String, Object> extras = new java.util.HashMap<>();
    public Intent() {}
    public Intent(Context c, Class<?> t) { target = t; }
    public Intent setClassName(Context c, String n) { className = n; return this; }
    public Intent setAction(String a) { action = a; return this; }
    public String getAction() { return action; }
    public Intent addFlags(int f) { flags |= f; return this; }
    public Intent putExtra(String k, boolean v) { extras.put(k, v); return this; }
    public Intent putExtra(String k, String v) { extras.put(k, v); return this; }
    public Intent putExtra(String k, int v) { extras.put(k, v); return this; }
}
EOF
cat > "$STUBS/android/content/BroadcastReceiver.java" <<'EOF'
package android.content;
public abstract class BroadcastReceiver {
    public static class PendingResult { public final java.util.concurrent.CountDownLatch finished = new java.util.concurrent.CountDownLatch(1); public void finish() { finished.countDown(); } }
    public static volatile PendingResult LAST;
    public final PendingResult goAsync() { LAST = new PendingResult(); return LAST; }
    public abstract void onReceive(Context c, Intent i);
}
EOF
cat > "$STUBS/android/app/PendingIntent.java" <<'EOF'
package android.app;
public class PendingIntent {
    public static final int FLAG_UPDATE_CURRENT = 1, FLAG_IMMUTABLE = 2;
    public final String kind; public final int user, requestCode; public final android.content.Intent intent; public final int flags;
    PendingIntent(String k, android.content.Context c, int r, android.content.Intent i, int f) { kind = k; user = c.user; requestCode = r; intent = i; flags = f; }
    public static PendingIntent getBroadcast(android.content.Context c, int r, android.content.Intent i, int f) { return new PendingIntent("broadcast", c, r, i, f); }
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
    public static int lastUser = -1, posts = 0, cancels = 0, lastId = -1, lastImportance = -1; public static Notification last;
    final android.content.Context c;
    public NotificationManager(android.content.Context c) { this.c = c; }
    public void createNotificationChannel(NotificationChannel ch) { lastImportance = ch.importance; }
    public void notify(int id, Notification n) { posts++; lastUser = c.user; lastId = id; last = n; }
    public void cancel(int id) { cancels++; lastUser = c.user; lastId = id; }
}
EOF
cat > "$STUBS/android/app/Notification.java" <<'EOF'
package android.app;
import java.util.*;
public class Notification {
    public List<Action> actions = new ArrayList<>(); public CharSequence title, text; public boolean alertOnce, ongoing; public Style style;
    public static class Style {}
    public static class BigTextStyle extends Style { public CharSequence big; public BigTextStyle bigText(CharSequence c) { big = c; return this; } }
    public static class Action {
        public CharSequence title; public PendingIntent intent;
        public static class Builder { Action a = new Action(); public Builder(android.graphics.drawable.Icon i, CharSequence t, PendingIntent p) { a.title = t; a.intent = p; } public Action build() { return a; } }
    }
    public static class Builder {
        Notification n = new Notification();
        public Builder(android.content.Context c, String ch) {}
        public Builder setSmallIcon(int i) { return this; }
        public Builder setContentTitle(CharSequence c) { n.title = c; return this; }
        public Builder setContentText(CharSequence c) { n.text = c; return this; }
        public Builder setStyle(Style s) { n.style = s; return this; }
        public Builder addAction(Action a) { n.actions.add(a); return this; }
        public Builder setOnlyAlertOnce(boolean b) { n.alertOnce = b; return this; }
        public Builder setOngoing(boolean b) { n.ongoing = b; return this; }
        public Builder setShowWhen(boolean b) { return this; }
        public Notification build() { return n; }
    }
}
EOF

CASES="$W/HealthNoticeCases.java"
cat > "$CASES" <<'EOF'
package com.nowhere.chooser;
import java.util.*;
import android.app.*;
import android.content.*;
public class HealthNoticeCases {
    static int failed = 0;
    static void eq(String name, Object got, Object want) {
        if (!Objects.equals(got, want)) { System.out.println("--- FAIL " + name + ": got " + got + ", want " + want); failed++; }
        else System.out.println("ok   " + name);
    }
    static List<String> L(String... s) { return Arrays.asList(s); }
    static final String R = HealthNotice.RULE_ID;
    public static void main(String[] a) throws Exception {
        final int NONE = HealthNotice.NONE, KEEP = HealthNotice.KEEP, FIX = HealthNotice.FIX_ONLY, BOTH = HealthNotice.FIX_AND_SIGN_OUT;
        eq("the four offers are distinct", new HashSet<>(Arrays.asList(NONE, KEEP, FIX, BOTH)).size(), 4);

        eq("FIRING, no Fix yet -> FIX", HealthNotice.offer(L(R + " FIRING 5"), "NONE"), FIX);
        eq("FIRING, Fix 30 s ago, check 25 s ago -> FIX", HealthNotice.offer(L(R + " FIRING 25"), "30"), FIX);
        eq("FIRING, check 59 s after the Fix -> FIX", HealthNotice.offer(L(R + " FIRING 1"), "60"), FIX);
        eq("FIRING, check exactly 60 s after the Fix -> FIX_AND_SIGN_OUT", HealthNotice.offer(L(R + " FIRING 1"), "61"), BOTH);
        eq("FIRING, check 300 s after the Fix -> FIX_AND_SIGN_OUT", HealthNotice.offer(L(R + " FIRING 10"), "310"), BOTH);
        eq("FIRING, check BEFORE the Fix -> FIX", HealthNotice.offer(L(R + " FIRING 500"), "30"), FIX);
        eq("FIRING, no measured check (age -1) -> FIX", HealthNotice.offer(L(R + " FIRING -1"), "300"), FIX);
        eq("CLEAR -> NONE", HealthNotice.offer(L(R + " CLEAR 5"), "300"), NONE);
        eq("NOT-APPLICABLE -> NONE", HealthNotice.offer(L(R + " NOT-APPLICABLE -1"), "NONE"), NONE);
        eq("NONE line (no session) -> NONE", HealthNotice.offer(L("NONE"), "NONE"), NONE);
        eq("UNMEASURED -> KEEP", HealthNotice.offer(L(R + " UNMEASURED -1"), "NONE"), KEEP);
        eq("another rule's CLEAR, this rule UNMEASURED -> KEEP", HealthNotice.offer(L("other CLEAR 5", R + " UNMEASURED -1"), "NONE"), KEEP);
        eq("another rule's CLEAR, this rule FIRING -> FIX", HealthNotice.offer(L("other CLEAR 5", R + " FIRING 5"), "NONE"), FIX);
        eq("no line for this rule, another says CLEAR -> NONE", HealthNotice.offer(L("other CLEAR 5"), "NONE"), NONE);
        eq("no line for this rule, another says NOT-APPLICABLE -> NONE", HealthNotice.offer(L("other NOT-APPLICABLE -1"), "NONE"), NONE);
        eq("no line for this rule, another FIRING -> KEEP", HealthNotice.offer(L("other FIRING 5"), "NONE"), KEEP);
        eq("empty list (no daemon answer) -> KEEP", HealthNotice.offer(L(), "NONE"), KEEP);
        eq("null list -> KEEP", HealthNotice.offer(null, "NONE"), KEEP);
        eq("BLANK (a daemon without the verb) -> KEEP", HealthNotice.offer(L("BLANK"), "NONE"), KEEP);
        eq("junk line -> KEEP", HealthNotice.offer(L("garbage in here too"), "NONE"), KEEP);
        eq("unknown verdict -> KEEP", HealthNotice.offer(L(R + " MAYBE 5"), "NONE"), KEEP);
        eq("non-numeric age -> KEEP", HealthNotice.offer(L(R + " FIRING soon"), "NONE"), KEEP);
        eq("FIRING, empty fix reply -> KEEP", HealthNotice.offer(L(R + " FIRING 5"), ""), KEEP);
        eq("FIRING, null fix reply -> KEEP", HealthNotice.offer(L(R + " FIRING 5"), null), KEEP);
        eq("FIRING, DENIED fix reply -> KEEP", HealthNotice.offer(L(R + " FIRING 5"), "DENIED"), KEEP);
        eq("FIRING, junk fix reply -> KEEP", HealthNotice.offer(L(R + " FIRING 5"), "12x"), KEEP);
        eq("FIRING, a huge fix reply -> KEEP", HealthNotice.offer(L(R + " FIRING 5"), "99999999999999999999"), KEEP);

        eq("SIGN_OUT_CLASS is ProfileActivity", HealthNotice.SIGN_OUT_CLASS, "com.nowhere.chooser.ProfileActivity");
        eq("SIGN_OUT_CLASS is not the AutoLogoff alias", HealthNotice.SIGN_OUT_CLASS.contains("AutoLogoff"), false);

        Context gate = new Context(0);
        Lifted.postHealthNotice(gate, 13, FIX);
        Notification n = NotificationManager.last;
        eq("FIX posts into the session's user", NotificationManager.lastUser, 13);
        eq("FIX posts one action", n.actions.size(), 1);
        eq("FIX: the action is Fix", n.actions.get(0).title, HealthNotice.FIX);
        eq("FIX: the body", n.text, HealthNotice.BODY);
        eq("the notice alerts once", n.alertOnce, true);
        eq("the notice is dismissible", n.ongoing, false);
        eq("the channel is IMPORTANCE_DEFAULT", NotificationManager.lastImportance, NotificationManager.IMPORTANCE_DEFAULT);
        PendingIntent fix = n.actions.get(0).intent;
        eq("Fix is a broadcast", fix.kind, "broadcast");
        eq("Fix fires in the roamed user", fix.user, 13);
        eq("Fix targets HealthFixReceiver", fix.intent.target, HealthFixReceiver.class);

        Lifted.postHealthNotice(gate, 13, BOTH);
        n = NotificationManager.last;
        eq("FIX_AND_SIGN_OUT posts two actions", n.actions.size(), 2);
        eq("FIX_AND_SIGN_OUT: the body", n.text, HealthNotice.BODY_SIGN_OUT);
        eq("FIX_AND_SIGN_OUT: the second action is Sign out", n.actions.get(1).title, HealthNotice.SIGN_OUT);
        PendingIntent open = n.actions.get(1).intent;
        eq("Sign out is an activity", open.kind, "activity");
        eq("Sign out fires in the roamed user", open.user, 13);
        eq("Sign out opens the Profile screen", open.intent.className, HealthNotice.SIGN_OUT_CLASS);
        eq("Sign out carries no extras", open.intent.extras.size(), 0);

        Lifted.cancelHealthNotice(gate, 14);
        eq("cancel reaches the session's user", NotificationManager.lastUser, 14);
        eq("cancel uses the notice's id", NotificationManager.lastId, Lifted.NOTIF_HEALTH_ID);

        new HealthFixReceiver().onReceive(new Context(13), new Intent());
        eq("the receiver finishes", BroadcastReceiver.LAST.finished.await(5, java.util.concurrent.TimeUnit.SECONDS), true);
        eq("the receiver sends exactly one request", DaemonSocket.sent.size(), 1);
        eq("the receiver sends HEALTH-FIX for the rule", DaemonSocket.sent.isEmpty() ? null : DaemonSocket.sent.get(0), "HEALTH-FIX\nplay-push-frozen\n");
        eq("the receiver's read cap is 20 s", DaemonSocket.lastCap, 20000);

        // ---- NWP-20261227-10: the save-failing notice.
        final String S = SaveHealthNotice.RULE_ID;
        eq("the save rule is save-failing", S, "save-failing");
        eq("the save notice has its own id", SaveHealthNotice.NOTIF_ID != Lifted.NOTIF_HEALTH_ID, true);
        eq("save: FIRING, Fix 30 s ago -> FIX", SaveHealthNotice.offer(L(S + " FIRING 25"), "30"), FIX);
        eq("save: UNMEASURED -> KEEP", SaveHealthNotice.offer(L(S + " UNMEASURED -1"), "NONE"), KEEP);
        eq("save: no line, another rule FIRING -> KEEP", SaveHealthNotice.offer(L(R + " FIRING 5"), "NONE"), KEEP);

        int v1 = SaveHealthNotice.offer(L(R + " CLEAR 5", S + " FIRING 5"), "NONE");
        eq("V1 save-failing FIRING, no backup yet -> FIX_ONLY", v1, FIX);
        Lifted.postSaveHealthNotice(gate, 13, v1);
        n = NotificationManager.last;
        eq("V1 the save notice posts into the session's user", NotificationManager.lastUser, 13);
        eq("V1 the save notice uses its own id", NotificationManager.lastId, SaveHealthNotice.NOTIF_ID);
        eq("V1 the save notice's title", n.title, SaveHealthNotice.TITLE);
        eq("V1 the save notice's body", n.text, SaveHealthNotice.BODY);
        eq("V1 the save notice posts one action", n.actions.size(), 1);
        eq("V1 the action is Back up now", n.actions.size() > 0 ? n.actions.get(0).title : null, SaveHealthNotice.BACKUP);
        PendingIntent bk = n.actions.get(0).intent;
        eq("V1 Back up now is a broadcast", bk.kind, "broadcast");
        eq("V1 Back up now fires in the roamed user", bk.user, 13);
        eq("V1 Back up now targets HealthFixReceiver", bk.intent.target, HealthFixReceiver.class);
        eq("V1 Back up now has ACTION_BACKUP", bk.intent.action, SaveHealthNotice.ACTION_BACKUP);
        eq("V1 Back up now has request code 1", bk.requestCode, 1);
        eq("V1 Back up now is immutable", bk.flags & PendingIntent.FLAG_IMMUTABLE, PendingIntent.FLAG_IMMUTABLE);

        int v2 = SaveHealthNotice.offer(L(S + " FIRING 1"), "61");
        eq("V2 a check 60 s after the backup still FIRING -> the second stage", v2, BOTH);
        Lifted.postSaveHealthNotice(gate, 13, v2);
        n = NotificationManager.last;
        eq("V2 the second stage's body", n.text, SaveHealthNotice.BODY_STILL);
        eq("V2 the second stage posts two actions", n.actions.size(), 2);
        eq("V2 the first action is Back up now", n.actions.get(0).title, SaveHealthNotice.BACKUP);
        eq("V2 the second action is Details", n.actions.size() > 1 ? n.actions.get(1).title : null, SaveHealthNotice.DETAILS);
        PendingIntent det = n.actions.size() > 1 ? n.actions.get(1).intent : null;
        eq("V2 Details is an activity", det == null ? null : det.kind, "activity");
        eq("V2 Details fires in the roamed user", det == null ? -1 : det.user, 13);
        eq("V2 Details has request code 1", det == null ? -1 : det.requestCode, 1);
        eq("V2 Details opens ProfileActivity", det == null ? null : det.intent.className, "com.nowhere.chooser.ProfileActivity");
        eq("V2 Details opens the Data tab", det == null ? null : det.intent.extras.get(LandingLine.EXTRA_OPEN), FreeFullNotice.OPEN_DATA);
        eq("V2 Details starts a new task", det == null ? 0 : det.intent.flags & Intent.FLAG_ACTIVITY_NEW_TASK, Intent.FLAG_ACTIVITY_NEW_TASK);

        List<String> both = L(R + " FIRING 5", S + " CLEAR 5");
        eq("V3 play FIRING, save CLEAR -> save NONE", SaveHealthNotice.offer(both, "NONE"), NONE);
        eq("V3 play FIRING, save CLEAR -> play FIX_ONLY", HealthNotice.offer(both, "NONE"), FIX);
        eq("V3 play CLEAR, save FIRING -> play NONE", HealthNotice.offer(L(R + " CLEAR 5", S + " FIRING 5"), "NONE"), NONE);
        // NWP-20270103-06: the agent re-checks save-failing when a save lands, so the next read after FIRING is CLEAR 0.
        int v3f = SaveHealthNotice.offer(L(R + " CLEAR 5", S + " FIRING 5"), "NONE");
        eq("V3 save: CLEAR 0 after FIRING -> NONE", v3f != NONE ? SaveHealthNotice.offer(L(R + " CLEAR 5", S + " CLEAR 0"), "NONE") : -1, NONE);

        DaemonSocket.sent.clear();
        new HealthFixReceiver().onReceive(new Context(13), new Intent(new Context(13), HealthFixReceiver.class).setAction(SaveHealthNotice.ACTION_BACKUP));
        eq("V4 the backup receive finishes", BroadcastReceiver.LAST.finished.await(5, java.util.concurrent.TimeUnit.SECONDS), true);
        eq("V4 ACTION_BACKUP sends exactly BACKUP", String.join("|", DaemonSocket.sent), "BACKUP\n");
        DaemonSocket.sent.clear();
        new HealthFixReceiver().onReceive(new Context(13), new Intent(new Context(13), HealthFixReceiver.class));
        eq("V4 the default receive finishes", BroadcastReceiver.LAST.finished.await(5, java.util.concurrent.TimeUnit.SECONDS), true);
        eq("V4 without ACTION_BACKUP it sends HEALTH-FIX play-push-frozen", String.join("|", DaemonSocket.sent), "HEALTH-FIX\nplay-push-frozen\n");

        for (int st : new int[] { FIX, BOTH }) {
            Lifted.postSaveHealthNotice(gate, 13, st);
            boolean signOut = false;
            for (Notification.Action ac : NotificationManager.last.actions)
                if (HealthNotice.SIGN_OUT.equals(ac.title) || "Sign out".equals(String.valueOf(ac.title))) signOut = true;
            eq("V5 no save notice action is Sign out (offer " + st + ")", signOut, false);
        }

        Lifted.cancelSaveHealthNotice(gate, 14);
        eq("the save cancel reaches the session's user", NotificationManager.lastUser, 14);
        eq("the save cancel uses the save notice's id", NotificationManager.lastId, SaveHealthNotice.NOTIF_ID);

        if (failed > 0) { System.out.println(failed + " case(s) failed"); System.exit(1); }
        System.out.println("all cases passed");
    }
}
EOF

# member <file> <signature prefix>: the method from that signature to its closing "    }" line.
member() { perl -0ne 'BEGIN{$s=shift @ARGV} print $1 if /(^    \Q$s\E.*?^    \}\n)/ms' "$2" "$1"; }

# run <HealthNotice> <HealthFixReceiver> <ChooserActivity> <SaveHealthNotice> -> 0 pass, 1 a case failed, 3 compile.
run() {
  local d p f post can id spost scan ffi ffo eo
  d=$(mktemp -d -p "$W"); p="$d/com/nowhere/chooser"; mkdir -p "$p"
  cp "$1" "$p/HealthNotice.java"; cp "$2" "$p/HealthFixReceiver.java"; cp "$4" "$p/SaveHealthNotice.java"; cp "$CASES" "$p/HealthNoticeCases.java"
  post=$(member "$3" 'private static void postHealthNotice('); can=$(member "$3" 'private static void cancelHealthNotice(')
  spost=$(member "$3" 'private static void postSaveHealthNotice('); scan=$(member "$3" 'private static void cancelSaveHealthNotice(')
  id=$(grep -E 'NOTIF_HEALTH_(ID|CHANNEL) =' "$3")
  # FreeFullNotice.intent and the two constants it reads are the production route Details takes, lifted as they are.
  ffi=$(member "$FFN" 'static Intent intent(Context uc)'); ffo=$(grep -E '^    static final String OPEN_DATA = ' "$FFN"); eo=$(grep -E '^    static final String EXTRA_OPEN = ' "$LL")
  if [ -z "$post" ] || [ -z "$can" ] || [ -z "$id" ] || [ -z "$spost" ] || [ -z "$scan" ] || [ -z "$ffi" ] || [ -z "$ffo" ] || [ -z "$eo" ]; then
    echo "  ERROR the lifted members were not found" >&2; return 3; fi
  { echo 'package com.nowhere.chooser;'; echo 'import android.content.*;'; echo 'class Lifted {'
    printf '%s\n%s\n%s\n%s\n%s\n' "$id" "$post" "$can" "$spost" "$scan" | sed -e 's/private static/static/'; echo '}'; } > "$p/Lifted.java"
  { echo 'package com.nowhere.chooser;'; echo 'import android.content.*;'; echo 'final class FreeFullNotice {'
    printf '%s\n%s\n' "$ffo" "$ffi"; echo '}'; } > "$p/FreeFullNotice.java"
  { echo 'package com.nowhere.chooser;'; echo 'final class LandingLine {'; printf '%s\n' "$eo"; echo '}'; } > "$p/LandingLine.java"
  cat > "$p/R.java" <<'EOF'
package com.nowhere.chooser;
class R { static class drawable { static final int ic_backup_warn = 1; } }
EOF
  cat > "$p/DaemonSocket.java" <<'EOF'
package com.nowhere.chooser;
class DaemonSocket {
    static final java.util.List<String> sent = new java.util.ArrayList<>();
    static int lastCap = -1;
    static String roundTrip(String m, int cap) { sent.add(m); lastCap = cap; return "OK"; }
}
EOF
  "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$d/out" $(find "$STUBS" "$p" -name '*.java') || return 3
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/out" com.nowhere.chooser.HealthNoticeCases || return 1
}

# watcher <ChooserActivity>: startSyncStatusWatcher, read as data.
watcher() { perl -0ne 'print $1 if /(private void startSyncStatusWatcher\(\) \{.*?^    \}\n)/ms' "$1"; }

# pins <HealthNotice> <HealthFixReceiver> <ChooserActivity> <manifest> <SaveHealthNotice> -> 0 pass, 1 a pin failed.
pins() {
  local bad=0 w post spost
  w=$(mktemp -p "$W"); watcher "$3" > "$w"; post=$(mktemp -p "$W"); member "$3" 'private static void postHealthNotice(' > "$post"
  spost=$(mktemp -p "$W"); member "$3" 'private static void postSaveHealthNotice(' > "$spost"
  [ -s "$w" ] && [ -s "$post" ] && [ -s "$spost" ] || { echo "  PIN   ERROR the watcher, postHealthNotice or postSaveHealthNotice was not found" >&2; return 1; }
  if grep -qE 'DaemonSocket|LocalSocket|nowhere_login' "$1" || grep -E '^import ' "$1" | grep -qv '^import java\.util\.List;$'; then echo "  PIN   P1 HealthNotice.java must stay pure" >&2; bad=1; fi
  if grep -q 'LOGOUT' "$2"; then echo "  PIN   P2 HealthFixReceiver.java holds LOGOUT" >&2; bad=1; fi
  if grep -qE 'putExtra|AutoLogoff' "$post"; then echo "  PIN   P3 postHealthNotice puts an extra or names the AutoLogoff alias" >&2; bad=1; fi
  if grep -qE '"HEALTH-FIX|"BACKUP|LOGOUT' "$w"; then echo "  PIN   P4 the watcher repairs on its own: it sends HEALTH-FIX, BACKUP or LOGOUT" >&2; bad=1; fi
  perl -0ne 'exit(/if \(uid < 0\) \{.*?if \(healthShownForUid >= 0\) \{ cancelHealthNotice\(app, healthShownForUid\);.*?continue;/s ? 0 : 1)' "$w" \
    || { echo "  PIN   P5 the no-session arm does not cancel the health notice" >&2; bad=1; }
  perl -0ne 'exit(/SLOW_EVERY != 0\) continue;[^\n]*\n\s*\{[^\n]*\n.*?HealthNotice\.offer\(DaemonSocket\.roundTripLines\("GET-HEALTH\\n", 5000\),\s*pollDaemon\("GET-HEALTH-FIX\\nplay-push-frozen\\n"\)\);/s ? 0 : 1)' "$w" \
    || { echo "  PIN   P6 the slow tick does not read GET-HEALTH and GET-HEALTH-FIX" >&2; bad=1; }
  perl -0ne 'exit(/offer != HealthNotice\.KEEP && \(healthShownForUid != uid \|\| offer != healthShownOffer\)/ ? 0 : 1)' "$w" \
    || { echo "  PIN   P7 the notice is re-posted other than on a change" >&2; bad=1; }
  [ "$(grep -c 'postHealthNotice(' "$w")" = 1 ] || { echo "  PIN   P8 the watcher posts the notice somewhere else" >&2; bad=1; }
  grep -q '<receiver android:name=".HealthFixReceiver" android:exported="false"/>' "$4" || { echo "  PIN   P9 HealthFixReceiver is not a non-exported receiver" >&2; bad=1; }
  # NWP-20261227-10: the save-failing notice.
  if grep -qE 'DaemonSocket|LocalSocket|nowhere_login' "$5" || grep -E '^import ' "$5" | grep -qv '^import java\.util\.List;$'; then echo "  PIN   P10 SaveHealthNotice.java must stay pure" >&2; bad=1; fi
  perl -0ne 'exit(/if \(uid < 0\) \{.*?if \(saveHealthShownForUid >= 0\) \{ cancelSaveHealthNotice\(app, saveHealthShownForUid\); saveHealthShownForUid = -1; saveHealthShownOffer = HealthNotice\.NONE; \}.*?continue;/s ? 0 : 1)' "$w" \
    || { echo "  PIN   P11 the no-session arm does not cancel the save notice" >&2; bad=1; }
  perl -0ne 'exit(/SLOW_EVERY != 0\) continue;.*?if \(saveHealthShownForUid >= 0 && saveHealthShownForUid != uid\) \{ cancelSaveHealthNotice\(app, saveHealthShownForUid\);[^\n]*\n\s*int saveOffer = SaveHealthNotice\.offer\(DaemonSocket\.roundTripLines\("GET-HEALTH\\n", 5000\),\s*pollDaemon\("GET-HEALTH-FIX\\nsave-failing\\n"\)\);/s ? 0 : 1)' "$w" \
    || { echo "  PIN   P12 the slow tick does not cancel on a uid change and read GET-HEALTH and GET-HEALTH-FIX save-failing" >&2; bad=1; }
  perl -0ne 'exit(/if \(saveOffer == HealthNotice\.NONE\) \{\s*if \(saveHealthShownForUid >= 0\) \{ cancelSaveHealthNotice\(app, saveHealthShownForUid\);[^\n]*\n\s*\} else if \(saveOffer != HealthNotice\.KEEP && \(saveHealthShownForUid != uid \|\| saveOffer != saveHealthShownOffer\)\) \{/ ? 0 : 1)' "$w" \
    || { echo "  PIN   P13 the save notice is not cancelled on NONE or is re-posted other than on a change" >&2; bad=1; }
  [ "$(grep -c 'postSaveHealthNotice(' "$w")" = 1 ] || { echo "  PIN   P14 the watcher posts the save notice somewhere else" >&2; bad=1; }
  if grep -qE 'HealthNotice\.SIGN_OUT\b|SIGN_OUT_CLASS|"Sign out|LOGOUT|putExtra\("auto"' "$spost"; then echo "  PIN   P15 postSaveHealthNotice offers a sign-out" >&2; bad=1; fi
  return "$bad"
}

# suite <HealthNotice> <HealthFixReceiver> <ChooserActivity> <manifest> <SaveHealthNotice>
suite() { pins "$@"; local p=$?; run "$1" "$2" "$3" "$5"; local r=$?; [ "$r" -ne 0 ] && return "$r"; return "$p"; }

echo "== $HN"
suite "$HN" "$HR" "$CH" "$MF" "$SHN" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED by the assertion named -- one that does not apply or compile proves nothing)"
fails=0
# mut <label> <hn|hr|ch|shn> <perl-expr> <the output text that must convict it>
mut() {
  local d src m hn="$HN" hr="$HR" ch="$CH" shn="$SHN" rc
  d=$(mktemp -d -p "$W")
  case "$2" in hn) src="$HN" ;; hr) src="$HR" ;; ch) src="$CH" ;; shn) src="$SHN" ;; esac
  m="$d/$(basename "$src")"
  if ! perl -0pe "$3" "$src" > "$m" || [ ! -s "$m" ]; then echo "  ERROR     $1 -- perl failed on the mutation"; fails=$((fails+1)); return; fi
  if cmp -s "$src" "$m"; then echo "  INERT     $1 -- the mutation changed nothing"; fails=$((fails+1)); return; fi
  case "$2" in hn) hn="$m" ;; hr) hr="$m" ;; ch) ch="$m" ;; shn) shn="$m" ;; esac
  suite "$hn" "$hr" "$ch" "$MF" "$shn" > "$d/out" 2>&1; rc=$?
  if [ "$rc" = 3 ]; then echo "  BROKEN    $1 -- the mutant did not compile"; fails=$((fails+1))
  elif [ "$rc" != 1 ]; then echo "  SURVIVED  $1"; fails=$((fails+1))
  elif grep -qF -- "$4" "$d/out"; then echo "  convicted $1 (by: $4)"
  else echo "  SURVIVED  $1 -- convicted only by something else, wanted: $4"; fails=$((fails+1)); fi
}
mut "M1 offer is always FIX_AND_SIGN_OUT" hn 's/(static int offer\(List<String> healthLines, String fixReply\) \{\n)/$1        if (healthLines != null) return FIX_AND_SIGN_OUT;\n/' '--- FAIL FIRING, no Fix yet -> FIX'
mut "M2 the 60 s rule is dropped" hn 's/checkAge >= 0 && fixAge - checkAge >= RECHECK_AFTER_FIX_S \? /checkAge >= 0 ? /' '--- FAIL FIRING, check 59 s after the Fix -> FIX'
mut "M3 UNMEASURED cancels" hn 's/if \(verdict\.equals\("UNMEASURED"\)\) return KEEP;/if (verdict.equals("UNMEASURED")) return NONE;/' '--- FAIL UNMEASURED -> KEEP'
mut "M4 the Sign out intent carries auto=true" ch 's/(new Intent\(\)\.setClassName\(uc, HealthNotice\.SIGN_OUT_CLASS\))/$1.putExtra("auto", true)/' 'PIN   P3 postHealthNotice puts an extra'
mut "M5 the receiver sends LOGOUT" hr 's/HEALTH-FIX\\nplay-push-frozen\\n/LOGOUT\\n/' 'PIN   P2 HealthFixReceiver.java holds LOGOUT'
mut "M6 SIGN_OUT_CLASS is the AutoLogoff alias" hn 's/"com\.nowhere\.chooser\.ProfileActivity"/"com.nowhere.chooser.AutoLogoff"/' '--- FAIL SIGN_OUT_CLASS is not the AutoLogoff alias'
mut "M7 Sign out is on every notice" ch 's/boolean signOut = offer == HealthNotice\.FIX_AND_SIGN_OUT;/boolean signOut = true;/' '--- FAIL FIX posts one action'
mut "M8 the watcher repairs on its own" ch 's/(postHealthNotice\(app, uid, offer\);\n)/$1                        pollDaemon("HEALTH-FIX\\nplay-push-frozen\\n");\n/' 'PIN   P4 the watcher repairs on its own'
mut "M9 the notice outlives the session" ch 's/\s*if \(healthShownForUid >= 0\) \{ cancelHealthNotice\(app, healthShownForUid\); healthShownForUid = -1; healthShownOffer = HealthNotice\.NONE; \}\n(\s*\/\/ NWP-20260901-06)/\n$1/' 'PIN   P5 the no-session arm'
mut "M10 the notice is re-posted every tick" ch 's/offer != HealthNotice\.KEEP && \(healthShownForUid != uid \|\| offer != healthShownOffer\)/offer != HealthNotice.KEEP/' 'PIN   P7 the notice is re-posted'
mut "M11 Fix fires in the gate" ch 's/getBroadcast\(uc, 0,\n(\s*)new Intent\(uc, HealthFixReceiver\.class\)/getBroadcast(app, 0,\n$1new Intent(uc, HealthFixReceiver.class)/' '--- FAIL Fix fires in the roamed user'
mut "M12 another rule's CLEAR cancels this rule's notice" hn 's/if \(verdict\.equals\("UNMEASURED"\)\) return KEEP;/if (verdict.equals("UNMEASURED")) return cancelSeen ? NONE : KEEP;/' "--- FAIL another rule's CLEAR, this rule UNMEASURED -> KEEP"
mut "M13 a usable-looking junk reply offers FIX" hn 's/\|\| !reply\.chars\(\)\.allMatch\(c -> c >= .0. && c <= .9.\)\) return KEEP;/|| !reply.chars().allMatch(c -> c >= (char)48 \&\& c <= (char)57)) return FIX_ONLY;/' '--- FAIL FIRING, DENIED fix reply -> KEEP'
mut "M14 the second stage adds Sign out" ch 's/(\n(\s*)nb\.addAction\(new android\.app\.Notification\.Action\.Builder\(\n\s*\(android\.graphics\.drawable\.Icon\) null, SaveHealthNotice\.DETAILS, details\)\.build\(\)\);)/$1\n$2nb.addAction(new android.app.Notification.Action.Builder((android.graphics.drawable.Icon) null, HealthNotice.SIGN_OUT, details).build());/' '--- FAIL V5 no save notice action is Sign out'
mut "M15 the receiver sends HEALTH-FIX for ACTION_BACKUP" hr 's/roundTrip\("BACKUP\\n", READ_CAP_MS\)/roundTrip("HEALTH-FIX\\nplay-push-frozen\\n", READ_CAP_MS)/' '--- FAIL V4 ACTION_BACKUP sends exactly BACKUP'
mut "M16 Back up now has request code 0" ch 's/getBroadcast\(userCtx, 1,/getBroadcast(userCtx, 0,/' '--- FAIL V1 Back up now has request code 1'
mut "M17 offerFor compares RULE_ID instead of ruleId" hn 's/if \(f\[0\]\.equals\(ruleId\)\) \{/if (f[0].equals(RULE_ID)) {/' '--- FAIL V3 play FIRING, save CLEAR -> save NONE'
mut "M18 Details without the OPEN_DATA extra" ch 's/FreeFullNotice\.intent\(userCtx\)/new Intent().setClassName(userCtx, "com.nowhere.chooser.ProfileActivity")/' '--- FAIL V2 Details opens the Data tab'
mut "M19 the save notice is not cancelled at the gate" ch 's/\n\s*if \(saveHealthShownForUid >= 0\) \{ cancelSaveHealthNotice\(app, saveHealthShownForUid\); saveHealthShownForUid = -1; saveHealthShownOffer = HealthNotice\.NONE; \} \/\/ NWP-20261227-10//' 'PIN   P11 the no-session arm does not cancel the save notice'
mut "M20 the second stage keeps BODY" ch 's/String text = still \? SaveHealthNotice\.BODY_STILL : SaveHealthNotice\.BODY;/String text = SaveHealthNotice.BODY;/' '--- FAIL V2 the second stage'"'"'s body'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
