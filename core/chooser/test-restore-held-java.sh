#!/usr/bin/env bash
# test-restore-held-java.sh [--mutate] -- the restore notice finishes when only held app files are left, under javac
# (NWP-20261218-03). NWP-20270101-12 adds the finished form's tap (K10, S9-S11, J12-J16).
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
# apps, where the parked apps' Install is, in the session's user, and the notice closes. Naming the app is not here.
#
# WHAT RUNS. The real MediaStatus.java is compiled with core/chooser/tests/restore-held/RestoreHeldCases.java: K1-K5
# route's slot 5 and restoreHeld (a count beside a valid RESTORING line; an orphan, a malformed or a zero count is 0),
# K6 the new words, K7 the finished form with no bar, K8 waiting outranks held, K9 an absent line is today's bar, K10
# MediaStatus.HELD_TAP_REQUEST is the notice's id (0x0D1C).
# WHAT IS PINNED BY ANCHOR (comments stripped; the chooser cannot be compiled off the build host): S1 the watcher passes
# MediaStatus.restoreHeld(mr); S2-S4 postMediaNotice decides finished through MediaStatus.restoreFinished, posts it not
# ongoing and clears the bar; S5 it posts one finished form once per uid and count, so a dismissal holds, and S6
# cancelMediaNotice forgets that; S7 the title and body come from MediaStatus; S8 writeProg's RESTORE-HELD line is a
# count, written only with files left. S9 postMediaNotice calls setContentIntent( once, inside its if (finished)
# block: a PendingIntent.getActivity on uc (never app) with MediaStatus.HELD_TAP_REQUEST, an intent naming
# ProfileActivity with LandingLine.EXTRA_OPEN = LandingLine.OPEN_YOUR_APPS, NEW_TASK and SINGLE_TOP, FLAG_UPDATE_CURRENT
# and FLAG_IMMUTABLE; S10 setAutoCancel(true) only in that block; S11 no content intent outside it. The merger's full
# javac covers ChooserActivity itself.
#
# THE MUTANTS. J1-J6 break MediaStatus and fail a K case; J7-J16 break ChooserActivity and fail an S check: J12 the
# tap made on app, J13 the content intent outside if (finished), J14 FLAG_IMMUTABLE dropped, J15 OPEN_UPDATE in place
# of OPEN_YOUR_APPS, J16 setAutoCancel removed.
#
# What this does NOT prove: the device run (dismissal, waiting priority, the hand-back, the bar returning, the tap
# opening Your apps in the session's user and closing the notice) is the backlog rows'.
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
# member <stripped source> <awk regex of its first line> -> that member, to its closing "    }" line, on one line.
member() {
  printf '%s\n' "$1" | awk -v re="$2" '$0 ~ re { on = 1 } on { print } on && /^    }$/ { exit }' | flat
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
  local code go pmn cmn parts fin rest bad=0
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
  parts=$(split_finished "$pmn")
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
  [[ $rest != *setAutoCancel* ]] || { echo "  FAIL  S10 setAutoCancel is called outside if (finished)" >&2; bad=1; }
  [[ $rest != *setContentIntent* ]] || { echo "  FAIL  S11 a content intent is set outside if (finished)" >&2; bad=1; }
  has S8 'writeProg does not write RESTORE-HELD as a count, only with files left' \
    "$go" 'if s.restoring.left > 0 && s.restoring.heldApps > 0 { lines += fmt.Sprintf("RESTORE-HELD %d\n", s.restoring.heldApps) }' || bad=1
  [ "$bad" -eq 0 ]
}

echo "== $SUT"
out=$(suite "$SUT"); rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || { echo "FAILED (cases, rc=$rc)"; exit 1; }
source_check "$CHOOSER" "$MEDIA_GO" || { echo "FAILED (source)"; exit 1; }
echo "source: ok"
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED by the case or check it names)"
fails=0
# mut <label> <id> <file kind: status|chooser> <perl-expr>: mutate a copy; convicted only by "FAIL  <id>".
mut() {
  local label="$1" id="$2" kind="$3" expr="$4" d orig c res rc ch="$CHOOSER"
  case "$kind" in status) orig="$SUT" ;; chooser) orig="$CHOOSER" ;; *) echo "  ERROR     $label"; return 1 ;; esac
  d=$(mktemp -d -p "$W") || return 1; c="$d/$(basename "$orig")"
  cp "$orig" "$c"
  if ! perl -0pi -e "$expr" "$c"; then echo "  ERROR     $label -- perl failed"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  if [ "$kind" = status ]; then
    res=$(suite "$c" 2>&1); rc=$?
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
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
