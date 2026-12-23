#!/usr/bin/env bash
# test-notif-small-icon-java.sh [<chooser src dir>] [--mutate] -- every message and call notice the chooser posts asks
# SystemUI to draw its small icon (NWP-20261218-15).
#
# WHY THIS IS COMMITTED. The backlog row "On the lock screen an SMS notice shows as "Profile" with a legacy glyph and no
# public text": the notices set the white envelope (ic_notif_message) or the handset (ic_notif_call) as their small
# icon, but GrapheneOS 2026110200's SystemUI (NotificationIconStyleProvider.kt) draws the posting app's launcher icon on
# the card unless the extras carry the boolean android.app.preferSmallIcon = true. Chester, 2026-11-25: "i am hoping we
# can change the icon to be envelop when its a message". NotifIcon.preferSmallIcon puts that extra on a builder, and
# each of the seven message and call builders in SmsDeliverReceiver and TelIngest goes through it.
#
# HOW IT CHECKS. NotifIcon.java compiles against stub android.os.Bundle and android.app.Notification.Builder (addExtras
# merges, as the framework's does) and the cases run on it:
#   H1 the helper sets the key "android.app.preferSmallIcon" (the literal, typed here, not read from NotifIcon)
#   H2 the value is the boolean true
#   H3 the helper returns the builder it was given
#   H4 the builder's earlier extras stay (EXTRA_SUBST_APP_NAME rides beside the new key)
# The source checks read SmsDeliverReceiver.java and TelIngest.java with comments and strings blanked, take each method
# body by brace matching, and require the constructor of each site wrapped as NotifIcon.preferSmallIcon(new ...):
#   S1 SmsDeliverReceiver.postLossNotice, the TEL_LOSS notice
#   S2 SmsDeliverReceiver.postMessageNotice, the gate arrival notice (a text or a call)
#   S3 TelIngest.postRoamedMessageNotice, the public (lock-screen) version "locked"
#   S4 TelIngest.postRoamedMessageNotice, the private notice "b"
#   S5 TelIngest.syncMessageSummary, the public (lock-screen) version "hidden"
#   S6 TelIngest.syncMessageSummary, the group summary "summary"
#   S7 TelIngest.postMissedCallNotice, the call notice "b"
#   S8 no Notification.Builder in the two files is built without the helper, and the helper is called exactly 7 times
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-notif-small-icon-java.sh            # the cases and the source checks
#   bash test-notif-small-icon-java.sh --mutate   # ... plus broken copies that must each FAIL on their named check
set -uo pipefail

MUTATE=no; SRC=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; -*) echo "usage: $0 [<chooser src dir>] [--mutate]" >&2; exit 2 ;; *) SRC="$a" ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
SRC="${SRC:-$here/src/com/nowhere/chooser}"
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
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }

# The stubs and the cases, written once into the root.
STUB="$W/stub"; mkdir -p "$STUB/android/os" "$STUB/android/app" "$STUB/com/nowhere/chooser"
cat > "$STUB/android/os/Bundle.java" <<'JAVA'
package android.os;
public class Bundle {
    public final java.util.LinkedHashMap<String, Object> map = new java.util.LinkedHashMap<>();
    public void putBoolean(String k, boolean v) { map.put(k, v); }
    public void putString(String k, String v) { map.put(k, v); }
    public void putAll(Bundle b) { map.putAll(b.map); }
}
JAVA
cat > "$STUB/android/app/Notification.java" <<'JAVA'
package android.app;
public class Notification {
    public static class Builder {
        public android.os.Bundle extras = new android.os.Bundle();
        /** As the framework's: a merge into the builder's extras, never a replace. */
        public Builder addExtras(android.os.Bundle b) { if (b != null) extras.putAll(b); return this; }
        /** As the framework's: a replace. */
        public Builder setExtras(android.os.Bundle b) { extras = new android.os.Bundle(); if (b != null) extras.putAll(b); return this; }
    }
}
JAVA
cat > "$STUB/com/nowhere/chooser/NotifIconCases.java" <<'JAVA'
package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;

public final class NotifIconCases {
    static int fails = 0, checks = 0;

    static void check(String id, String what, boolean ok) {
        checks++;
        if (ok) System.out.println("ok   " + id + " " + what);
        else { fails++; System.out.println("FAIL " + id + " " + what); }
    }

    /** The text with every comment, string and char literal blanked to spaces (newlines kept), so a call that only
     *  survives in a comment reads as absent and a brace in a string never counts. */
    static String code(String s) {
        StringBuilder o = new StringBuilder(s.length());
        int i = 0, n = s.length();
        while (i < n) {
            char c = s.charAt(i);
            if (c == '/' && i + 1 < n && s.charAt(i + 1) == '/') {
                while (i < n && s.charAt(i) != '\n') { o.append(' '); i++; }
            } else if (c == '/' && i + 1 < n && s.charAt(i + 1) == '*') {
                o.append("  "); i += 2;
                while (i < n && !(s.charAt(i) == '*' && i + 1 < n && s.charAt(i + 1) == '/')) { o.append(s.charAt(i) == '\n' ? '\n' : ' '); i++; }
                if (i < n) { o.append("  "); i += 2; }
            } else if (c == '"' || c == '\'') {
                char q = c; o.append(q); i++;
                while (i < n && s.charAt(i) != q && s.charAt(i) != '\n') {
                    if (s.charAt(i) == '\\' && i + 1 < n) { o.append("  "); i += 2; } else { o.append(' '); i++; }
                }
                if (i < n) { o.append(s.charAt(i)); i++; }
            } else { o.append(c); i++; }
        }
        return o.toString();
    }

    /** The body of the one method whose declaration starts with decl, by brace matching over code(); null when the
     *  declaration is missing or occurs twice. */
    static String body(String code, String decl) {
        int at = code.indexOf(decl);
        if (at < 0 || code.indexOf(decl, at + 1) >= 0) return null;
        int open = code.indexOf('{', at);
        if (open < 0) return null;
        int depth = 0;
        for (int i = open; i < code.length(); i++) {
            char c = code.charAt(i);
            if (c == '{') depth++;
            else if (c == '}' && --depth == 0) return code.substring(open, i + 1);
        }
        return null;
    }

    static String squash(String s) { return s == null ? "" : s.replaceAll("\\s+", " "); }

    static int count(String hay, String needle) {
        int c = 0;
        for (int i = hay.indexOf(needle); i >= 0; i = hay.indexOf(needle, i + needle.length())) c++;
        return c;
    }

    static final String WRAP = "NotifIcon.preferSmallIcon(new android.app.Notification.Builder(";

    /** One site: the method body holds the declaration of var, made by the wrapped constructor. */
    static void site(String id, String what, String code, String decl, String lhs, String ctorArgs) {
        String b = squash(body(code, decl));
        check(id, what, !b.isEmpty() && b.contains(lhs + WRAP + ctorArgs + "))"));
    }

    public static void main(String[] a) throws Exception {
        // H1-H4: the helper, on the stub builder.
        android.app.Notification.Builder nb = new android.app.Notification.Builder();
        android.os.Bundle named = new android.os.Bundle();
        named.putString("android.substName", "Messages");
        nb.addExtras(named);
        android.app.Notification.Builder got = NotifIcon.preferSmallIcon(nb);
        Object v = nb.extras.map.get("android.app.preferSmallIcon");
        check("H1", "the helper sets the key \"android.app.preferSmallIcon\"", nb.extras.map.containsKey("android.app.preferSmallIcon"));
        check("H2", "the key holds the boolean true", Boolean.TRUE.equals(v));
        check("H3", "the helper returns the builder it was given", got == nb);
        check("H4", "the builder's earlier extras stay (android.substName)", "Messages".equals(nb.extras.map.get("android.substName")));

        // S1-S8: the sites, on the sources.
        Path dir = Path.of(a[0]);
        String sd = code(Files.readString(dir.resolve("SmsDeliverReceiver.java"), StandardCharsets.UTF_8));
        String ti = code(Files.readString(dir.resolve("TelIngest.java"), StandardCharsets.UTF_8));
        site("S1", "SmsDeliverReceiver.postLossNotice: the TEL_LOSS notice goes through the helper", sd,
                "static void postLossNotice(Context ctx, String kind, int callType, String aid, String reason)",
                "nm.notify(TEL_LOSS_TAG, java.util.Objects.hashCode(aid), ", "gate, TEL_CHANNEL");
        site("S2", "SmsDeliverReceiver.postMessageNotice: the gate arrival notice goes through the helper", sd,
                "private static void postMessageNotice(Context ctx, String label, String kind, int callType, String number, String simTag)",
                "android.app.Notification.Builder b = ", "ctx, TEL_CHANNEL");
        site("S3", "TelIngest.postRoamedMessageNotice: the public version (locked) goes through the helper", ti,
                "private static void postRoamedMessageNotice(", "android.app.Notification locked = ", "ctx, TEL_CHANNEL");
        site("S4", "TelIngest.postRoamedMessageNotice: the private notice (b) goes through the helper", ti,
                "private static void postRoamedMessageNotice(", "android.app.Notification.Builder b = ", "ctx, TEL_CHANNEL");
        site("S5", "TelIngest.syncMessageSummary: the public version (hidden) goes through the helper", ti,
                "static void syncMessageSummary(Context ctx)", "android.app.Notification hidden = ", "ctx, TEL_CHANNEL");
        site("S6", "TelIngest.syncMessageSummary: the group summary goes through the helper", ti,
                "static void syncMessageSummary(Context ctx)", "android.app.Notification summary = ", "ctx, TEL_CHANNEL");
        site("S7", "TelIngest.postMissedCallNotice: the call notice goes through the helper", ti,
                "private static void postMissedCallNotice(Context ctx, String number, long when)",
                "android.app.Notification.Builder b = ", "ctx, TEL_CHANNEL");
        String both = squash(sd) + "\n" + squash(ti);
        int built = count(both, "new android.app.Notification.Builder("), wrapped = count(both, WRAP),
                calls = count(both, "NotifIcon.preferSmallIcon(");
        check("S8", "every Notification.Builder in the two files is wrapped and the helper is called 7 times (built "
                + built + ", wrapped " + wrapped + ", calls " + calls + ")", built == wrapped && calls == 7);

        System.out.println(checks + " checks, " + fails + " failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
JAVA

# suite <dir holding NotifIcon.java, SmsDeliverReceiver.java, TelIngest.java> -> 0 pass, 1 a check failed,
# 3 did not compile or could not run.
suite() {
  local dir="$1" d out rc f
  for f in NotifIcon.java SmsDeliverReceiver.java TelIngest.java; do
    [ -f "$dir/$f" ] || { echo "  FAIL  $f does not exist in $dir"; return 3; }
  done
  d=$(mktemp -d -p "$W") || return 3
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d" -sourcepath "$STUB" \
       "$STUB/android/os/Bundle.java" "$STUB/android/app/Notification.java" \
       "$STUB/com/nowhere/chooser/NotifIconCases.java" "$dir/NotifIcon.java"; then rm -rf "$d"; return 3; fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d" com.nowhere.chooser.NotifIconCases "$dir" 2>&1); rc=$?
  rm -rf "$d"
  echo "$out"
  case "$rc" in 0) return 0 ;; 1) return 1 ;; *) return 3 ;; esac
}

echo "== $SRC"
suite "$SRC" || { echo "FAILED"; exit 1; }
echo "cases and source: ok"
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED by its named check -- an inert or non-compiling mutant proves nothing)"
# mutate <label> <check id that must FAIL> <file name> <perl substitution that must match exactly once>
mutate() {
  local label="$1" want="$2" file="$3" script="$4" d rc out
  d=$(mktemp -d -p "$W") || return 1
  cp "$SRC"/NotifIcon.java "$SRC"/SmsDeliverReceiver.java "$SRC"/TelIngest.java "$d/"
  N="$script" perl -0pi -e '$n = eval("s" . $ENV{N}); die "applied $n times\n" unless $n == 1' "$d/$file" 2>"$d/apply.err"
  if [ -s "$d/apply.err" ]; then echo "  INERT     $label -- $(cat "$d/apply.err")"; rm -rf "$d"; return 1; fi
  out=$(suite "$d" 2>&1); rc=$?
  rm -rf "$d"
  case "$rc" in
    1) if [[ "$out" == *"FAIL $want "* ]]; then echo "  convicted $label (by $want)"; return 0; fi
       echo "  WRONG     $label -- failed, but not on $want"; return 1 ;;
    0) echo "  SURVIVED  $label"; return 1 ;;
    *) echo "  BROKEN    $label -- the mutant did not compile or run (rc=$rc)"; return 1 ;;
  esac
}
fails=0
N_=NotifIcon.java; T=TelIngest.java; R=SmsDeliverReceiver.java
U='NotifIcon\.preferSmallIcon\((new android\.app\.Notification\.Builder\(ctx, TEL_CHANNEL\))\)'
mutate "M1 the key misspelled"                     H1 $N_ '/"android\.app\.preferSmallIcon"/"android.app.preferSmallIcons"/g' || fails=$((fails+1))
mutate "M2 the value false"                        H2 $N_ '/putBoolean\(EXTRA_PREFER_SMALL_ICON, true\)/putBoolean(EXTRA_PREFER_SMALL_ICON, false)/' || fails=$((fails+1))
mutate "M3 the call removed from the summary"      S6 $T  "/(Notification summary = )$U/\$1\$2/" || fails=$((fails+1))
mutate "M4 the call removed from the call notice"  S7 $T  "/(void postMissedCallNotice\([^{]*\{.*?Builder b = )$U/\$1\$2/s" || fails=$((fails+1))
mutate "M5 the call removed from a public version" S3 $T  "/(Notification locked = )$U/\$1\$2/" || fails=$((fails+1))
mutate "M6 the call removed from the summary's public version" S5 $T "/(Notification hidden = )$U/\$1\$2/" || fails=$((fails+1))
mutate "M7 the call removed from the private text notice" S4 $T "/(void postRoamedMessageNotice\([^{]*\{.*?Builder b = )$U/\$1\$2/s" || fails=$((fails+1))
mutate "M8 the call removed from the TEL_LOSS notice" S1 $R '/NotifIcon\.preferSmallIcon\((new android\.app\.Notification\.Builder\(gate, TEL_CHANNEL\))\)/$1/' || fails=$((fails+1))
mutate "M9 the call removed from the gate arrival notice" S2 $R "/(Builder b = )$U/\$1\$2/" || fails=$((fails+1))
mutate "M10 the call left only in a comment"       S6 $T  "/(Notification summary = )$U/\$1\$2 \\/\\/ NotifIcon.preferSmallIcon(new android.app.Notification.Builder(ctx, TEL_CHANNEL))/" || fails=$((fails+1))
mutate "M11 the helper replaces the extras"        H4 $N_ '/return b\.addExtras\(x\);/return b.setExtras(x);/' || fails=$((fails+1))
mutate "M12 the helper returns a new builder"      H3 $N_ '/return b\.addExtras\(x\);/b.addExtras(x); return new android.app.Notification.Builder();/' || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
