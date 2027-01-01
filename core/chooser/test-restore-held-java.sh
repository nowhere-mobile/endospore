#!/usr/bin/env bash
# test-restore-held-java.sh [--mutate] -- the restore notice finishes when only held app files are left, under javac
# (NWP-20261218-03). NWP-20270101-12 adds the finished form's tap (K10, S9-S11, J12-J16). NWP-20270108-24 adds the held
# app's name (K11-K15, L1-L8, S12-S19, J17-J33).
#
# WHY THIS IS COMMITTED. Backlog row "All of shared storage restores after the gate, not only the six user-media
# folders". On lynx 2026-11-25 the notice read "6 MB / 6 MB" with a full bar for six minutes (media.progress
# `RESTORING 6806024 6806183 1`): the last rel was a parked app's held file, which settles only at that app's hand-back.
# mediad now writes "RESTORE-HELD <apps>" beside RESTORING when every rel left is held (core/agent
# test-media-restore-held.sh pins that side), and the notice then takes its finished form: MediaStatus.RESTORED_TITLE,
# MediaStatus.heldBody, no bar, not ongoing. It never says "waiting": a parked app can stay parked all session.
# RESTORE-WAITING (the network) outranks RESTORE-HELD.
# NWP-20270101-12, backlog row "The finished media notice, "Photos and files restored / Files for 1 app arrive when it
# is installed", names no app and does nothing when tapped, ...": a tap on the finished form now opens Profile on Your
# apps, where the parked apps' Install is, in the session's user, and the notice closes.
# NWP-20270108-24, the same row: the finished form asks GET-MEDIA-HELD-APPS and names the first held app that has a label,
# and the tap carries that app's package. Your apps does not scroll to it yet.
#
# WHAT RUNS. The real MediaStatus.java is compiled with core/chooser/tests/restore-held/RestoreHeldCases.java: K1-K5
# route's slot 5 and restoreHeld (a count beside a valid RESTORING line; an orphan, a malformed or a zero count is 0),
# K6 the new words, K7 the finished form with no bar, K8 waiting outranks held, K9 an absent line is today's bar, K10
# MediaStatus.HELD_TAP_REQUEST is the notice's id (0x0D1C), K11 heldPkgs, K12 cleanLabel, K13-K14 heldBody with and
# without a name, K15 both forms of restoreBody. L1-L8 lift heldLabel out of ChooserActivity.java and run it with the
# real MediaStatus and small stubs of Context, PackageManager and LandingLine: the order of the three lookups, a lookup
# that throws, and a label that is only the package name.
# WHAT IS PINNED BY ANCHOR (comments stripped; the chooser cannot be compiled off the build host): S1 the watcher passes
# MediaStatus.restoreHeld(mr); S2-S4 postMediaNotice decides finished through MediaStatus.restoreFinished, posts it not
# ongoing and clears the bar; S5 it posts one finished form once per uid and count, so a dismissal holds, and S6
# cancelMediaNotice forgets that; S7 the title and body come from MediaStatus; S8 writeProg's RESTORE-HELD line is a
# count, written only with files left. S9 postMediaNotice calls setContentIntent( once, inside its if (finished)
# block: a PendingIntent.getActivity on uc (never app) with MediaStatus.HELD_TAP_REQUEST, an intent naming
# ProfileActivity with LandingLine.EXTRA_OPEN = LandingLine.OPEN_YOUR_APPS, NEW_TASK and SINGLE_TOP, FLAG_UPDATE_CURRENT
# and FLAG_IMMUTABLE; S10 setAutoCancel(true) only in that block; S11 no content intent outside it.
# S12 the verb is asked once, after the dedupe return and uc, only in the first if (finished) block, and its reply goes
# through heldPkgs with the count; S13 heldLabel looks on uc, and is given uc; S14 it asks getArchivedPackage; S15 it
# never returns the package name; S16 EXTRA_APP is put, before EXTRA_OPEN, and S17 the BigTextStyle of the body is set,
# in the tap's if (finished) block only; S18 no Log call takes a name, a label or a lookup's exception; S19 the first
# app with a label is named, its package is the tap's, else the first held one's. The merger's full javac covers
# ChooserActivity itself.
#
# THE MUTANTS. J1-J6 break MediaStatus and fail a K case; J7-J16 break ChooserActivity and fail an S check: J12 the
# tap made on app, J13 the content intent outside if (finished), J14 FLAG_IMMUTABLE dropped, J15 OPEN_UPDATE in place
# of OPEN_YOUR_APPS, J16 setAutoCancel removed. J17-J33 (NWP-20270108-24) name what they break in their labels.
#
# What this does NOT prove: the device run (dismissal, waiting priority, the hand-back, the bar returning, the tap
# opening Your apps in the session's user and closing the notice, getArchivedPackage answering user 0 through uc) is the
# backlog rows'.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS.
#
#   bash test-restore-held-java.sh            # the cases and the source checks
#   bash test-restore-held-java.sh --mutate  # ... plus broken copies that must each FAIL by the case they name
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
SUT="${MEDIA_STATUS_SRC:-$SRC/MediaStatus.java}"
CHOOSER="$SRC/ChooserActivity.java"
MEDIA_GO="$root/core/agent/media_server.go"
CASES="$root/core/chooser/tests/restore-held/RestoreHeldCases.java"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip." >&2
  exit 2
fi
command -v perl >/dev/null 2>&1 || { echo "FAIL: no perl: the source checks and the mutants cannot run" >&2; exit 2; }
[ -f "$CASES" ] || { echo "FAIL: missing $CASES" >&2; exit 2; }

# suite <MediaStatus.java> -> the cases' output on stdout; 0 pass, 1 a case failed, 3 did not compile.
suite() {
  local src="$1" d out rc
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$src" "$d/src/com/nowhere/chooser/MediaStatus.java"
  cp "$CASES" "$d/src/com/nowhere/chooser/RestoreHeldCases.java"
  if ! "$JAVAC" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java >"$d/javac.log" 2>&1; then
    cat "$d/javac.log"; rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.RestoreHeldCases 2>&1); rc=$?
  printf '%s\n' "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

# strip <file> -> the source on stdout with // and /* */ comments removed (string and char literals kept).
strip() {
  perl -0pe 's{("(?:\\.|[^"\\\n])*"|\x27(?:\\.|[^\x27\\\n])*\x27)|//[^\n]*|/\*.*?\*/}{defined $1 ? $1 : " "}gse' "$1"
}
flat() { tr -s ' \n\t' '   '; }
has() { # has <id> <what> <haystack> <needle>
  [[ $3 == *"$4"* ]] && return 0
  echo "  FAIL  $1 $2" >&2
  return 1
}
# member <stripped source> <awk regex of its first line> -> that member, to its closing "    }" line, on one line. It reads to
# the end of its input, so the printf that feeds it never meets a closed pipe.
member() {
  printf '%s\n' "$1" | awk -v re="$2" '!done && $0 ~ re { on = 1 } on { print } on && /^    }$/ { on = 0; done = 1 }' | flat
}

# label_suite <ChooserActivity.java> -> heldLabel, lifted out and run on stubs; 0 pass, 1 a case failed, 3 no compile.
label_suite() {
  local code hl d out rc
  code=$(strip "$1") || return 3
  hl=$(member "$code" 'private static String heldLabel\\(Context uc, String pkg\\) \\{')
  [ -n "$hl" ] || { echo "  FAIL  L0 heldLabel EXTRACTION FAILED"; return 1; }
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/android/content/pm" "$d/src/com/nowhere/chooser"
  cp "$SUT" "$d/src/com/nowhere/chooser/MediaStatus.java"
  cat >"$d/src/android/content/Context.java" <<'JAVA'
package android.content;
public class Context {
    public final android.content.pm.PackageManager pm = new android.content.pm.PackageManager();
    public android.content.pm.PackageManager getPackageManager() { return pm; }
}
JAVA
  cat >"$d/src/android/content/pm/PackageManager.java" <<'JAVA'
package android.content.pm;
public class PackageManager {
    public CharSequence installed;                 // null: the lookup throws, as for an app that is not installed
    public java.util.List<Activity> archived;      // null: no placeholder
    public String getApplicationInfo(String pkg, int flags) {
        if (installed == null) throw new IllegalStateException("not installed");
        return pkg;
    }
    public CharSequence getApplicationLabel(String info) { return installed; }
    public Archived getArchivedPackage(String pkg) { return archived == null ? null : new Archived(archived); }
    public static class Archived {
        final java.util.List<Activity> l;
        Archived(java.util.List<Activity> l) { this.l = l; }
        public java.util.List<Activity> getLauncherActivities() { return l; }
    }
    public static class Activity {
        final CharSequence label;
        public Activity(CharSequence label) { this.label = label; }
        public CharSequence getLabel() { return label; }
    }
}
JAVA
  cat >"$d/src/com/nowhere/chooser/LandingLine.java" <<'JAVA'
package com.nowhere.chooser;
final class LandingLine {
    static String dep;
    static boolean fail;
    static String depLabel(String pkg) {
        if (fail) throw new IllegalStateException("depLabel");
        return dep;
    }
}
JAVA
  {
    printf 'package com.nowhere.chooser;\nimport android.content.Context;\npublic class LabelCases {\n%s\n' "$hl"
    cat <<'JAVA'
    static int bad = 0;
    static void t(String id, String pkg, CharSequence installed, CharSequence archived, String dep, boolean fail, String want) {
        Context uc = new Context();
        uc.pm.installed = installed;
        if (archived != null) uc.pm.archived = java.util.List.of(new android.content.pm.PackageManager.Activity(archived));
        LandingLine.dep = dep;
        LandingLine.fail = fail;
        String got;
        try { got = heldLabel(uc, pkg); } catch (Throwable e) { got = "threw " + e; }
        if (java.util.Objects.equals(got, want)) { System.out.println("  ok    " + id); return; }
        bad++;
        System.out.println("  FAIL  " + id + ": got [" + got + "] want [" + want + "]");
    }
    public static void main(String[] a) {
        String p = "org.example.app", q = "org.example.a.package.name.above.thirty", n = "\u00a0";
        t("L1 the installed label wins", p, "Maps", "Old Maps", "Dep", false, "Maps");
        t("L2 not installed: the archived label", p, null, " Old\nMaps ", "Dep", false, "Old Maps");
        t("L3 neither: the known dependency", p, null, null, "Dep", false, "Dep");
        t("L4 nothing names it", p, null, null, null, false, null);
        t("L5 no-break spaces around the package name, archived", p, null, n + p + n, null, false, null);
        t("L6 an installed label that is the package name goes on to the archived one", p, n + p + n, "Maps", null, false, "Maps");
        t("L7 a package name above 30 characters", q, q, n + q + n, null, false, null);
        t("L8 a throwing depLabel is no label", p, null, null, null, true, null);
        System.exit(bad == 0 ? 0 : 1);
    }
}
JAVA
  } >"$d/src/com/nowhere/chooser/LabelCases.java"
  if ! "$JAVAC" -encoding UTF-8 -d "$d/out" "$d"/src/android/content/*.java "$d"/src/android/content/pm/*.java \
      "$d"/src/com/nowhere/chooser/*.java >"$d/javac.log" 2>&1; then
    cat "$d/javac.log"; rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.LabelCases 2>&1); rc=$?
  printf '%s\n' "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

# split_finished <flat postMediaNotice> -> two lines: the body of its first "if (finished) {" block (brace-matched,
# string literals skipped), then the method with that whole block removed. No such block: an empty first line, then
# the whole method.
split_finished() {
  printf '%s' "$1" | perl -0ne '
    my $s = $_; my $at = index($s, "if (finished) {");
    if ($at < 0) { print "\n", $s, "\n"; exit 0 }
    my $i = $at + length("if (finished) {"); my $depth = 1; my $n = length($s);
    while ($i < $n && $depth > 0) {
      my $c = substr($s, $i, 1);
      if ($c eq "\"") { $i++; while ($i < $n && substr($s, $i, 1) ne "\"") { $i++ if substr($s, $i, 1) eq "\\"; $i++ } }
      elsif ($c eq "{") { $depth++ } elsif ($c eq "}") { $depth-- }
      $i++;
    }
    my $start = $at + length("if (finished) {");
    print substr($s, $start, $i - 1 - $start), "\n", substr($s, 0, $at), substr($s, $i), "\n";'
}
# count <haystack> <needle> -> how many times needle occurs.
count() { local h="$1" n=0; while [[ $h == *"$2"* ]]; do h=${h#*"$2"}; n=$((n+1)); done; echo "$n"; }

# source_check <ChooserActivity.java> <media_server.go> -> 0 when the wiring holds.
source_check() {
  local code go pmn cmn hl parts ask fin rest pre bad=0
  code=$(strip "$1") || return 1
  go=$(strip "$2" | flat) || return 1
  has S1 'the watcher does not pass MediaStatus.restoreHeld(mr) to the restoring notice' \
    "$(flat <<<"$code")" 'postMediaNotice(app, uid, restLine, MediaStatus.restoreWaiting(mr), MediaStatus.restoreHeld(mr));' || bad=1
  pmn=$(member "$code" 'private static void postMediaNotice\\(Context app, int uid, String status, boolean waiting, int heldApps\\) \\{')
  if [ -z "$pmn" ]; then
    echo "  FAIL  S0 postMediaNotice(Context, int, String, boolean, int heldApps) EXTRACTION FAILED" >&2; return 1
  fi
  has S2 'postMediaNotice does not decide the finished form with MediaStatus.restoreFinished' \
    "$pmn" 'finished = MediaStatus.restoreFinished(waiting, heldApps);' || bad=1
  has S3 'the finished form is still ongoing (not dismissible)' "$pmn" '.setOngoing(!finished)' || bad=1
  has S4 'the finished form does not clear the bar' \
    "$pmn" 'if (rest != null && !MediaStatus.restoreBar(waiting, heldApps)) { b.setProgress(0, 0, false); } else if (rest != null) {' || bad=1
  has S5 'postMediaNotice posts the same finished form every tick (a dismissal would not hold)' \
    "$pmn" 'if (finished && key.equals(mediaFinishedPosted)) return;' || bad=1
  has S5 'postMediaNotice does not record the finished form it posted' \
    "$pmn" 'nm.notify(NOTIF_MEDIA_ID, b.build()); mediaFinishedPosted = finished ? uid + ":" + heldApps : null;' || bad=1
  cmn=$(member "$code" 'private static void cancelMediaNotice\\(Context app, int uid\\) \\{')
  has S6 'cancelMediaNotice does not forget the finished form' "$cmn" 'nm.cancel(NOTIF_MEDIA_ID); mediaFinishedPosted = null;' || bad=1
  has S7 'the restoring title does not come from MediaStatus.restoreTitle' \
    "$pmn" 'String title = rest != null ? MediaStatus.restoreTitle(waiting, heldApps)' || bad=1
  has S7 'the restoring body does not come from MediaStatus.restoreBody' \
    "$pmn" 'String body = rest != null ? MediaStatus.restoreBody(waiting, heldApps,' || bad=1
  # S9-S11 (NWP-20270101-12): only the finished form has a content intent. It opens Profile on Your apps in the
  # session's user (a PendingIntent made on uc, never on app), it is immutable, and the notice closes on the tap.
  # The method has two if (finished) blocks: the first asks for the names (ask), the second makes the tap (fin).
  parts=$(split_finished "$pmn")
  ask=${parts%%$'\n'*}; rest=${parts#*$'\n'}
  parts=$(split_finished "$rest")
  fin=${parts%%$'\n'*}; rest=${parts#*$'\n'}
  [ "$(count "$pmn" 'setContentIntent(')" = 1 ] \
    || { echo "  FAIL  S9 postMediaNotice does not call setContentIntent( exactly once" >&2; bad=1; }
  [ -n "$fin" ] || { echo "  FAIL  S9 postMediaNotice has no if (finished) block" >&2; bad=1; }
  has S9 'the content intent is not set inside if (finished)' "$fin" 'b.setContentIntent(android.app.PendingIntent.getActivity(' || bad=1
  has S9 'the tap PendingIntent is not made on uc with MediaStatus.HELD_TAP_REQUEST' \
    "$fin" 'android.app.PendingIntent.getActivity(uc, MediaStatus.HELD_TAP_REQUEST, new Intent()' || bad=1
  has S9 'the tap intent does not name ProfileActivity in the package of uc' \
    "$fin" '.setClassName(uc, "com.nowhere.chooser.ProfileActivity")' || bad=1
  has S9 'the tap intent does not ask Profile for Your apps' \
    "$fin" '.putExtra(LandingLine.EXTRA_OPEN, LandingLine.OPEN_YOUR_APPS)' || bad=1
  has S9 'the tap intent is not NEW_TASK and SINGLE_TOP' \
    "$fin" '.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP)' || bad=1
  has S9 'the tap PendingIntent is not FLAG_UPDATE_CURRENT and FLAG_IMMUTABLE' \
    "$fin" 'android.app.PendingIntent.FLAG_UPDATE_CURRENT | android.app.PendingIntent.FLAG_IMMUTABLE));' || bad=1
  if [[ $(printf '%s' "$pmn" | perl -ne 'print "bare" if /(?<!android\.app\.)\bPendingIntent\./') == bare ]]; then
    echo "  FAIL  S9 postMediaNotice names PendingIntent without android.app." >&2; bad=1
  fi
  has S10 'the finished form does not close on the tap (setAutoCancel(true))' "$fin" 'b.setAutoCancel(true);' || bad=1
  [[ $ask$rest != *setAutoCancel* ]] || { echo "  FAIL  S10 setAutoCancel is called outside if (finished)" >&2; bad=1; }
  [[ $ask$rest != *setContentIntent* ]] || { echo "  FAIL  S11 a content intent is set outside if (finished)" >&2; bad=1; }
  # S12-S19 (NWP-20270108-24): the finished form names a held app.
  [ "$(count "$pmn" 'GET-MEDIA-HELD-APPS')" = 1 ] \
    || { echo "  FAIL  S12 postMediaNotice does not ask GET-MEDIA-HELD-APPS exactly once" >&2; bad=1; }
  has S12 'the verb is not asked inside the first if (finished) block, with its reply through heldPkgs and the count' \
    "$ask" 'MediaStatus.heldPkgs(DaemonSocket.roundTripLines("GET-MEDIA-HELD-APPS\n", 5000), heldApps)' || bad=1
  has S12 'a failed read or lookup is not caught where the names are asked' "$ask" '} catch (Throwable ignore) { }' || bad=1
  pre=${pmn%%GET-MEDIA-HELD-APPS*}
  has S12 'the verb is asked before the dedupe return' "$pre" 'if (finished && key.equals(mediaFinishedPosted)) return;' || bad=1
  has S12 'the verb is asked before uc exists' "$pre" 'Context uc = app.createContextAsUser(' || bad=1
  hl=$(member "$code" 'private static String heldLabel\\(Context uc, String pkg\\) \\{')
  if [ -z "$hl" ]; then
    echo "  FAIL  S13 heldLabel(Context uc, String pkg) EXTRACTION FAILED" >&2; bad=1
  else
    has S13 'postMediaNotice does not give heldLabel uc, the context of the session user' "$ask" 'heldLabel(uc, p)' || bad=1
    has S13 'heldLabel does not look the installed app up on uc' "$hl" 'android.content.pm.PackageManager pm = uc.getPackageManager();' || bad=1
    has S13 'heldLabel does not read the installed label' "$hl" 'pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0))' || bad=1
    [ "$(count "$hl" 'getPackageManager()')" = "$(count "$hl" ' uc.getPackageManager()')" ] \
      || { echo "  FAIL  S13 heldLabel uses a package manager that is not that of uc" >&2; bad=1; }
    has S14 'heldLabel does not ask uc for the archived placeholder and its first launcher label' \
      "$hl" 'uc.getPackageManager().getArchivedPackage(pkg).getLauncherActivities().get(0).getLabel();' || bad=1
    [ "$(count "$hl" 'String c = MediaStatus.cleanLabel(l, pkg);')" = 2 ] \
      || { echo "  FAIL  S15 heldLabel takes a label equal to the package name, or an uncleaned one" >&2; bad=1; }
    has S15 'heldLabel does not end with depLabel, or null' \
      "$hl" 'try { return MediaStatus.cleanLabel(LandingLine.depLabel(pkg), pkg); } catch (Throwable ignore) { return null; }' || bad=1
    [ "$(count "$hl" 'return ')" = 4 ] && [ "$(count "$hl" 'if (c != null) return c;')" = 2 ] \
      || { echo "  FAIL  S15 heldLabel returns something other than a cleaned label" >&2; bad=1; }
    [ "$(count "$hl" 'try {')" = 3 ] && [ "$(count "$hl" 'catch (Throwable ignore) {')" = 3 ] \
      || { echo "  FAIL  S15 a lookup of heldLabel does not fail on its own" >&2; bad=1; }
    [[ $hl != *Log.* ]] || { echo "  FAIL  S18 heldLabel logs" >&2; bad=1; }
  fi
  has S16 'the tap does not carry the package, directly before EXTRA_OPEN' \
    "$fin" '.putExtra(LandingLine.EXTRA_APP, heldPkg) .putExtra(LandingLine.EXTRA_OPEN,' || bad=1
  [[ $ask$rest != *EXTRA_APP* ]] || { echo "  FAIL  S16 EXTRA_APP is put outside the tap's if (finished)" >&2; bad=1; }
  has S17 'the finished form does not expand to its whole body' \
    "$fin" 'b.setStyle(new android.app.Notification.BigTextStyle().bigText(body));' || bad=1
  # One Log call in the whole method: the outer catch, which no lookup's exception reaches (S12, S15).
  [ "$(count "$pmn" 'Log.')" = 1 ] && [[ $pmn == *'android.util.Log.w("NowhereChooser", "postMediaNotice", t);'* ]] \
    || { echo "  FAIL  S18 postMediaNotice has a Log call other than its outer catch" >&2; bad=1; }
  has S19 'the first app with a label is not the one named and tapped, or the first held one is not the fallback' \
    "$ask" 'if (heldPkg == null) heldPkg = p; heldName = heldLabel(uc, p); if (heldName != null) { heldPkg = p; break; }' || bad=1
  has S19 'the body does not take the name' \
    "$pmn" 'MediaStatus.restoreBody(waiting, heldApps, humanBytes(done) + " / " + humanBytes(total), heldName)' || bad=1
  has S8 'writeProg does not write RESTORE-HELD as a count, only with files left' \
    "$go" 'if s.restoring.left > 0 && s.restoring.heldApps > 0 { lines += fmt.Sprintf("RESTORE-HELD %d\n", s.restoring.heldApps) }' || bad=1
  [ "$bad" -eq 0 ]
}

echo "== $SUT"
out=$(suite "$SUT"); rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || { echo "FAILED (cases, rc=$rc)"; exit 1; }
out=$(label_suite "$CHOOSER"); rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || { echo "FAILED (heldLabel, rc=$rc)"; exit 1; }
source_check "$CHOOSER" "$MEDIA_GO" || { echo "FAILED (source)"; exit 1; }
echo "source: ok"
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED by the case or check it names)"
fails=0
# mut <label> <id> <file kind: status|chooser|label> <perl-expr>: mutate a copy; convicted only by "FAIL  <id>".
mut() {
  local label="$1" id="$2" kind="$3" expr="$4" d orig c res rc ch="$CHOOSER"
  case "$kind" in status) orig="$SUT" ;; chooser|label) orig="$CHOOSER" ;; *) echo "  ERROR     $label"; return 1 ;; esac
  d=$(mktemp -d -p "$W") || return 1; c="$d/$(basename "$orig")"
  cp "$orig" "$c"
  if ! perl -0pi -e "$expr" "$c"; then echo "  ERROR     $label -- perl failed"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  if [ "$kind" = status ]; then
    res=$(suite "$c" 2>&1); rc=$?
  elif [ "$kind" = label ]; then
    res=$(label_suite "$c" 2>&1); rc=$?
  else
    res=$(source_check "$c" "$MEDIA_GO" 2>&1); rc=$?
  fi
  rm -rf "$d"
  if [ "$rc" -eq 3 ]; then echo "  BROKEN    $label -- the mutant did not compile"; return 1; fi
  if [ "$rc" -eq 0 ]; then echo "  SURVIVED  $label"; return 1; fi
  if [[ $res != *"FAIL  $id"* ]]; then echo "  WRONG     $label -- failed, but not by $id"; return 1; fi
  echo "  convicted $label"
}
mut "J1 RESTORE-WAITING does not outrank RESTORE-HELD (K8)" K8 status \
  's/return !waiting && heldApps > 0;/return heldApps > 0;/' || fails=$((fails+1))
mut "J2 the finished form still draws the bar (K7)" K7 status \
  's/return !restoreFinished\(waiting, heldApps\);/return true;/' || fails=$((fails+1))
mut "J3 the finished form keeps the restoring title (K7)" K7 status \
  's/\? RESTORED_TITLE : RESTORING_TITLE/? RESTORING_TITLE : RESTORING_TITLE/' || fails=$((fails+1))
mut "J4 restoreHeld reads an orphan line with no RESTORING (K4)" K4 status \
  's/ \|\| restoring\(routed\[3\]\) == null\) return 0;/) return 0;/' || fails=$((fails+1))
mut "J5 heldBody says one app for every count (K6b)" K6b status \
  's/return n == 1 \?/return n >= 1 ?/' || fails=$((fails+1))
mut "J6 restoreHeld takes a sign or a long number (K5)" K5 status \
  's/matches\("\[0-9\]\{1,9\}"\)/matches("[-+]?[0-9]{1,9}")/' || fails=$((fails+1))
mut "J7 the notice still draws the bar in the finished form (S4)" S4 chooser \
  's/if \(rest != null && !MediaStatus\.restoreBar\(waiting, heldApps\)\) \{/if (false) {/' || fails=$((fails+1))
mut "J8 the finished form stays ongoing (S3)" S3 chooser 's/\.setOngoing\(!finished\)/.setOngoing(true)/' || fails=$((fails+1))
mut "J9 the watcher passes no held count (S1)" S1 chooser \
  's/MediaStatus\.restoreWaiting\(mr\), MediaStatus\.restoreHeld\(mr\)\);/MediaStatus.restoreWaiting(mr), 0);/' || fails=$((fails+1))
mut "J10 the finished form is posted every tick (S5)" S5 chooser \
  's/if \(finished && key\.equals\(mediaFinishedPosted\)\) return;[^\n]*\n//' || fails=$((fails+1))
mut "J11 the notice keeps the restoring title in the finished form (S7)" S7 chooser \
  's/rest != null \? MediaStatus\.restoreTitle\(waiting, heldApps\)/rest != null ? MediaStatus.RESTORING_TITLE/' || fails=$((fails+1))
mut "J12 the tap PendingIntent is made on app, the gate's user (S9)" S9 chooser \
  's/PendingIntent\.getActivity\(uc, MediaStatus\.HELD_TAP_REQUEST,/PendingIntent.getActivity(app, MediaStatus.HELD_TAP_REQUEST,/' || fails=$((fails+1))
mut "J13 the content intent is set outside if (finished) (S11)" S11 chooser \
  's/if \(finished\) \{(\s*(?:\/\/[^\n]*\s*)*b\.setContentIntent)/{$1/' || fails=$((fails+1))
mut "J14 the tap PendingIntent is mutable (S9)" S9 chooser \
  's/ \| android\.app\.PendingIntent\.FLAG_IMMUTABLE\)\);/));/' || fails=$((fails+1))
mut "J15 the tap asks Profile for its Update card (S9)" S9 chooser \
  's/LandingLine\.EXTRA_OPEN, LandingLine\.OPEN_YOUR_APPS\)\s*\.addFlags\(Intent\.FLAG_ACTIVITY_NEW_TASK \| Intent\.FLAG_ACTIVITY_SINGLE_TOP\),/LandingLine.EXTRA_OPEN, UpdateNoticeTap.OPEN_UPDATE).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP),/' || fails=$((fails+1))
mut "J16 the finished form does not close on the tap (S10)" S10 chooser \
  's/\n[ \t]*b\.setAutoCancel\(true\);//' || fails=$((fails+1))
# NWP-20270108-24: the held app's name.
mut "J17 the verb is asked before the dedupe return (S12)" S12 chooser \
  's/(String key = uid \+ ":" \+ heldApps;)(.*?)DaemonSocket\.roundTripLines\("GET-MEDIA-HELD-APPS\\n", 5000\)/$1 java.util.List<String> early = DaemonSocket.roundTripLines("GET-MEDIA-HELD-APPS\\n", 5000);$2early/s' || fails=$((fails+1))
mut "J18 the label is looked up on app, the gate's user (S13)" S13 chooser \
  's/heldLabel\(uc, p\)/heldLabel(app, p)/' || fails=$((fails+1))
mut "J19 heldLabel does not ask for the archived placeholder (S14)" S14 chooser \
  's/CharSequence l = uc\.getPackageManager\(\)\.getArchivedPackage\(pkg\)[^;]*;/CharSequence l = null;/' || fails=$((fails+1))
mut "J20 heldLabel returns the bare package name (S15)" S15 chooser \
  's/return MediaStatus\.cleanLabel\(LandingLine\.depLabel\(pkg\), pkg\);/return pkg;/' || fails=$((fails+1))
mut "J21 a label equal to the package name is taken (S15)" S15 chooser \
  's/MediaStatus\.cleanLabel\(l, pkg\)/MediaStatus.cleanLabel(l)/' || fails=$((fails+1))
mut "J22 IDLE is a package (K11c)" K11c status 's/line\.equals\("IDLE"\) \|\| //' || fails=$((fails+1))
mut "J23 the names need not match the count (K11f)" K11f status \
  's/return out\.size\(\) == n \? out : new java\.util\.ArrayList<>\(\);/return out;/' || fails=$((fails+1))
mut "J24 \"more\" counts the named app too (K13c)" K13c status 's/" and " \+ \(n - 1\)/" and " + n/' || fails=$((fails+1))
mut "J25 the tap does not carry the package (S16)" S16 chooser \
  's/\n[ \t]*\.putExtra\(LandingLine\.EXTRA_APP, heldPkg\)//' || fails=$((fails+1))
mut "J26 the finished form does not expand (S17)" S17 chooser \
  's/\n[ \t]*b\.setStyle\(new android\.app\.Notification\.BigTextStyle\(\)\.bigText\(body\)\);//' || fails=$((fails+1))
mut "J27 the verb is asked for every form (S12)" S12 chooser \
  's/if \(finished\) \{(\s*(?:\/\/[^\n]*\s*)*try \{\s*for \(String p : MediaStatus\.heldPkgs)/{$1/' || fails=$((fails+1))
mut "J28 a lookup failure is logged (S18)" S18 chooser \
  's/catch \(Throwable ignore\) \{ \/\* the count \*\/ \}/catch (Throwable ignore) { android.util.Log.w("NowhereChooser", "held " + heldPkg, ignore); }/' || fails=$((fails+1))
mut "J29 a label is not cut (K12e)" K12e status 's/<= LABEL_MAX\) return s;/<= 1000) return s;/' || fails=$((fails+1))
mut "J30 the tap keeps the first held app when another is named (S19)" S19 chooser \
  's/\{ heldPkg = p; break; \}/{ break; }/' || fails=$((fails+1))
mut "J31 the package name is compared before the cleaning (L5)" L5 label \
  's/MediaStatus\.cleanLabel\(l, pkg\)/(l == null || pkg.contentEquals(l.toString().trim()) ? null : MediaStatus.cleanLabel(l))/g' || fails=$((fails+1))
mut "J32 a throwing depLabel leaves heldLabel (L8)" L8 label \
  's/try \{[^\n]*\n(\s*return MediaStatus\.cleanLabel\(LandingLine\.depLabel\(pkg\), pkg\);)\s*\} catch \(Throwable ignore\) \{ return null; \}/$1/' || fails=$((fails+1))
mut "J33 the package name is compared after the cut (K12h)" K12h status \
  's/if \(s\.isEmpty\(\) \|\| s\.equals\(pkg\)\) return null;(.*?)return (s\.substring[^;]*);/if (s.isEmpty()) return null;$1String cut = $2; return cut.equals(pkg) ? null : cut;/s' || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
