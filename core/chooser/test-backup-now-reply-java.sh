#!/usr/bin/env bash
# test-backup-now-reply-java.sh [--mutate] -- what "Back up now" on the back-online notification does with the daemon's
# BACKUP reply, run under javac (NWP-20261029-12).
#
# WHY THIS IS COMMITTED. BackupNowReceiver discarded the reply with a bare Log.i, and postSavingNotice posted on a channel
# its (roamed-user) process never created, so a BUSY refusal left the prompt unchanged (docs/backlog.md, "Back up now"
# answers BUSY and says nothing). BackupNowReply.java decides and is pure Java, so tests/backup-now-reply/run.sh compiles
# it directly with ReplyCopy and runs BackupNowReplyCases; the PINS below read the receiver and ChooserActivity as data.
#
# NWP-20270102-22: cases N1-N8 run BackupNowReply.queuedStep and queued (a queued Back up now is followed until the first
# SEALING frame of a save announced at or after the reply's second, never a DONE and never an older save's frame, or
# until the landed stamp rose strictly over the one read at the reply, to a save from the reply's second on); pins A5,
# A6 and A8-A12 read doBackup and waitQueued. Cases N9-N10 run startedVerdict, endedUnlanded and failedVerdict: a manual
# save that fails ends on a bare DONE, so a followed save's DONE counts only when the landed stamp reached its announce
# second (RF-003), and a save that started and failed between two reads ends the wait as Q_FAILED once a second read
# confirms it (RF-004); pins A13-A16 read the OK arm, waitQueued and the verdict arm. Case N11 and pin A17: an end
# counts only when SEAL-DELTA's lastStart rose over its value at the reply, so an earlier save that failed in the
# reply's own second is never the tap's (RF-005). Cases N12-N13 and pin A18 (RF-006): the queued reply's second line
# carries the daemon waiter's own second (queuedAfter), and that second, not the one read after the reply, bounds the
# step and the end check, so a save the waiter counts in the second before the reply came back is followed. Cases
# N11, N14-N15 and pins A11, A15, A17 (RF-008, RF-009): the same line carries the waiter's base, and the chooser counts a
# save by BackupNowReply.newSave, the waiter's own rule (lastStart above the base, at or after its second), with the
# waiter's numbers and never with a lastStart of its own. N14 and N15 are the chooser halves of core/agent's
# TestQueuedSaveStartsAfterARunningSameSecondSaveFails and TestQueuedSaveDropsForASaveThatEndedBetweenTicks.
# Case N16 and pin A19 (RF-010): when the stamp at the reply was unreadable, the first readable stamp gets the reply's
# own check (landedBeforeReply) before it becomes the base, so a save the waiter counts that landed unseen ends the wait.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK; the version
# is printed first so the log proves which compiler ran.
#
#   bash test-backup-now-reply-java.sh            # the cases and the pins
#   bash test-backup-now-reply-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
DIR="$root/core/chooser/src/com/nowhere/chooser"
BR="$DIR/BackupNowReply.java"
RX="$DIR/BackupNowReceiver.java"
CH="$DIR/ChooserActivity.java"
RC="$DIR/ReplyCopy.java"
PA="$DIR/ProfileActivity.java"
MG="$root/core/agent/main.go"
RUN="$here/tests/backup-now-reply/run.sh"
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
export JAVAC JAVA TMPDIR="$W"
"$JAVAC" -J-XX:-UsePerfData -J-Djava.io.tmpdir="$W" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
[ -f "$RX" ] && [ -f "$CH" ] && [ -f "$RC" ] && [ -f "$PA" ] && [ -f "$MG" ] && [ -f "$RUN" ] || { echo "FAIL: missing a source or $RUN" >&2; exit 2; }

# pin <file> <label> <perl-regex>: a textual check on the glue (anchors, not line numbers).
pin() {
  perl -0ne "exit(/$3/s ? 0 : 1)" "$1" || { echo "  PIN   $2" >&2; return 1; }
}

# daemon_first_line <main.go>: NWP-20261201-09. Today's daemon reads one verb per connection, so an AFTER line is never
# read as a verb, and a stamped BACKUP gets the same answer as a bare one. It names no handleBackup parameter, so a daemon
# whose BACKUP arm reads the AFTER line passes too.
daemon_first_line() {
  perl -0ne '
    exit 1 unless /^func handleLogin\(conn net\.Conn, dest string\) \{\n(.*?)^\}\n/ms; my $b = $1;
    exit 1 unless $b =~ /\n\tname, _ := r\.ReadString\(\x27\\n\x27\)\n\tname = strings\.TrimRight\(name, "\\r\\n"\)\n/;
    my @reads = $b =~ /\bname(?:, _)? :?= r\.ReadString/g; exit 1 unless @reads == 1;
    exit 1 if $b =~ /^\tfor\b/m;
    exit 1 unless $b =~ /^\tif name == "BACKUP" \{\n(?:(?!^\t\}\n).)*?^\t\treturn\n\t\}\n/ms;
    exit 0' "$1"
}

# suite <BackupNowReply.java> <BackupNowReceiver.java> <ChooserActivity.java> <ProfileActivity.java> <main.go>
#   -> 0 pass, 1 a case or a pin failed, 3 compile.
suite() {
  local br="$1" rx="$2" ch="$3" pa="$4" mg="$5"
  [ -f "$br" ] || { echo "  PIN   BackupNowReply.java does not exist" >&2; return 1; }
  pin "$rx" "decide() does not read the reply through BackupNowReply.action" \
    'private static void decide\(Context app, int uid, String reply, long reconnectAt\) \{.*?BackupNowReply\.action\(reply\)' || return 1
  pin "$rx" "the watchdog's abandon does not decide (finish.accept(null))" \
    'Thread\.sleep\(CONNECT_CAP_MS\).*?s\.close\(\); \} catch \(Throwable ignore\) \{\}\s*finish\.accept\(null\);' || return 1
  pin "$rx" "the worker does not decide with the daemon's reply" \
    'finally \{\s*try \{ s\.close\(\); \} catch \(Throwable ignore\) \{\}\s*finish\.accept\(got\[0\]\);' || return 1
  pin "$rx" "finish does not decide exactly once, behind the done compareAndSet" \
    'finish = r -> \{\s*if \(done\.compareAndSet\(false, true\)\) \{ decide\(app, uid, r, reconnectAt\); pr\.finish\(\); \}' || return 1
  pin "$rx" "postBackNowRefused is not called only on PROMPT" \
    'else if \(a == BackupNowReply\.PROMPT\) ChooserActivity\.postBackNowRefused\(app, uid, BackupNowReply\.body\(reply\), reconnectAt\);' || return 1
  pin "$rx" "clearBackNowNotice is not called only on CLEAR" \
    'if \(a == BackupNowReply\.CLEAR\) ChooserActivity\.clearBackNowNotice\(app, uid\);' || return 1
  [ "$(grep -c 'clearBackNowNotice(\|postBackNowRefused(' "$rx")" = 2 ] || { echo "  PIN   the receiver calls the notice helpers somewhere else" >&2; return 1; }
  pin "$ch" "postSavingNotice does not create the channel before notify" \
    'static void postSavingNotice\(Context app, int uid\) \{(?:(?!static void).)*?createBackNowChannel\(nm\);(?:(?!static void).)*?nm\.notify\(NOTIF_BACKNOW_ID' || return 1
  pin "$ch" "postBackNowRefused does not create the channel before notify" \
    'static void postBackNowRefused\(Context app, int uid, String body, long reconnectAt\) \{(?:(?!static void).)*?createBackNowChannel\(nm\);(?:(?!static void).)*?nm\.notify\(NOTIF_BACKNOW_ID' || return 1
  pin "$ch" "postBackNowRefused's notification has no Back up now action on the BackupNowReceiver" \
    'static void postBackNowRefused\(Context app, int uid, String body, long reconnectAt\) \{(?:(?!static void).)*?android\.app\.PendingIntent pi = backNowTapIntent\(app, uid, reconnectAt\);(?:(?!static void).)*?\.addAction\((?:(?!static void).)*?nm\.notify\(' || return 1
  pin "$ch" "createBackNowChannel does not create NOTIF_BACKNOW_CHANNEL" \
    'private static void createBackNowChannel\(.*?new android\.app\.NotificationChannel\(\s*NOTIF_BACKNOW_CHANNEL, "Back online".*?nm\.createNotificationChannel\(ch\)' || return 1
  # NWP-20261201-09: the reconnect stamp, the joined tap on the Profile screen, and the daemon that ignores the stamp.
  pin "$rx" "A1 the receiver does not read the reconnect stamp from its intent" \
    'public static final String EXTRA_RECONNECT_AT.*?final long reconnectAt = intent\.getLongExtra\(EXTRA_RECONNECT_AT, 0\);' || return 1
  pin "$rx" "A2 BACKUP is not one write, verb literal first, with the AFTER line only for a stamp" \
    'os\.write\(\("BACKUP\\n" \+ \(reconnectAt > 0 \? "AFTER " \+ reconnectAt \+ "\\n" : ""\)\)\.getBytes\("UTF-8"\)\);' || return 1
  [ "$(grep -c 'os\.write(' "$rx")" = 1 ] || { echo "  PIN   A2 the receiver writes to the socket somewhere else" >&2; return 1; }
  pin "$ch" "A3 postBackNowNotice does not put the stamp on the BackupNowReceiver intent" \
    'static void postBackNowNotice\(Context app, int uid, long reconnectAt, String body\) \{(?:(?!static void).)*?android\.app\.PendingIntent pi = backNowTapIntent\(app, uid, reconnectAt\);' || return 1
  pin "$ch" "A3 backNowTapIntent does not put the stamp on the BackupNowReceiver intent" \
    'static android\.app\.PendingIntent backNowTapIntent\(Context app, int uid, long reconnectAt\) \{\s*Intent tap = new Intent\(app, BackupNowReceiver\.class\);(?:(?!static ).)*?if \(reconnectAt > 0\) tap\.putExtra\(BackupNowReceiver\.EXTRA_RECONNECT_AT, reconnectAt\);\s*return android\.app\.PendingIntent\.getBroadcast\(app, uid,\s*tap,' || return 1
  pin "$ch" "A4 postBackNowRefused does not put the stamp on the BackupNowReceiver intent" \
    'static void postBackNowRefused\(Context app, int uid, String body, long reconnectAt\) \{(?:(?!static void).)*?android\.app\.PendingIntent pi = backNowTapIntent\(app, uid, reconnectAt\);' || return 1
  pin "$pa" "A5 doBackup's OK arm does not accept an OK, a joined reply and a queued save that started or failed" \
    'final boolean joined = BackupNowReply\.joins\(r\);.*?final boolean follows = joined \|\| q == BackupNowReply\.Q_JOINED;.*?\n\s*if \(r\.startsWith\("OK"\) \|\| follows \|\| q == BackupNowReply\.Q_STARTED \|\| q == BackupNowReply\.Q_FAILED\) \{' || return 1
  pin "$pa" "A6 a joined reply does not skip the verdict arm" \
    'dataBarHide\(\); \/\/ #88(?:\s*\/\/[^\n]*)*\s*if \(follows\) \{\s*runOnUiThread\(\(\) -> \{ st\.setText\(""\); endReveal\.run\(\); \}\);\s*loadSealDelta\(\);\s*return;\s*\}(?:\s*\/\/[^\n]*)*\s*if \(q == BackupNowReply\.Q_STARTED && done != null\) \{' || return 1
  # NWP-20270102-22: a queued reply is followed through waitQueued, and only a queued reply.
  pin "$pa" "A8 doBackup does not call waitQueued only under BackupNowReply.queued(r), right after joined" \
    'final boolean joined = BackupNowReply\.joins\(r\);[^\n]*(?:\s*\/\/[^\n]*)*\s*final long\[\] qStart = \{ -1 \};[^\n]*\n\s*final String\[\] qFailed = \{ null \};[^\n]*\n(?:\s*\/\/[^\n]*\n)*\s*final int q = BackupNowReply\.queued\(r\)\s*\? waitQueued\(st, wait\[0\] == null \? r : r \+ "\\n" \+ wait\[0\]\.trim\(\), replySec, qStart, qFailed\) : -1;' || return 1
  # RF-001: the daemon takes its queue second before it writes the reply, so the chooser's second is read after it.
  pin "$pa" "A12 doBackup does not read the reply's second right after BACKUP's reply" \
    'final DaemonReply br = sendDaemonReply\("BACKUP\\n", wait\);(?:\s*\/\/[^\n]*)*\s*final long replySec = System\.currentTimeMillis\(\) \/ 1000;' || return 1
  [ "$(grep -c 'waitQueued(' "$pa")" = 2 ] || { echo "  PIN   A8 waitQueued is called somewhere else" >&2; return 1; }
  pin "$pa" "A9 a queued save that landed unseen does not clear the line and load SEAL-DELTA" \
    'if \(q == BackupNowReply\.Q_LANDED\) \{[^\n]*\n\s*runOnUiThread\(\(\) -> \{ st\.setText\(""\); endReveal\.run\(\); \}\);\s*loadSealDelta\(\);\s*return;\s*\}' || return 1
  pin "$pa" "A10 a queued save that never started does not end on the shared BACKUP_SLOW line" \
    'if \(q == BackupNowReply\.Q_WAIT\) \{\s*runOnUiThread\(\(\) -> \{ st\.setTextColor\(MUTED\); st\.setText\(BACKUP_SLOW\); endReveal\.run\(\); \}\);\s*return;\s*\}' || return 1
  pin "$pa" "A10 the OK arm's deadline does not end on the shared BACKUP_SLOW line" \
    'if \(verdict == null\) \{\s*st\.setTextColor\(MUTED\);\s*st\.setText\(BACKUP_SLOW\);' || return 1
  [ "$(grep -c 'taking unusually long' "$pa")" = 1 ] || { echo "  PIN   A10 the unusually-long sentence is written more than once" >&2; return 1; }
  pin "$pa" "A11 waitQueued does not show backupBusy, take the reply's second and base, read the stamp once, then poll SEAL-STATUS every second to its deadline" \
    'private int waitQueued\(final TextView st, final String r, final long replySec, final long\[\] runStartOut,\s*final String\[\] failed\) \{\s*final String msg = ReplyCopy\.backupBusy\(r\);.*?st\.setTextColor\(MUTED\); st\.setText\(msg\); \}\);(?:\s*\/\/[^\n]*)*\s*final long after = BackupNowReply\.queuedBound\(r, replySec\);\s*final long base = BackupNowReply\.queuedBase\(r\);\s*long landedAtReply = SaveLinesRefresh\.parseLanded\(sendDaemon\("GET-SEAL-LANDED\\n"\)\);(?:\s*\/\/[^\n]*)*\s*if \(BackupNowReply\.landedBeforeReply\(landedAtReply, BackupNowReply\.queuedAfter\(r\)\)\) return BackupNowReply\.Q_LANDED;\s*long landed = landedAtReply;\s*long ended = -1;[^\n]*\n\s*final long deadline = System\.currentTimeMillis\(\) \+ 15 \* 60 \* 1000L;[^\n]*\n\s*for \(int tick = 1; System\.currentTimeMillis\(\) < deadline; tick\+\+\) \{\s*try \{ Thread\.sleep\(1000\); \} catch \(InterruptedException ie\) \{ return BackupNowReply\.Q_WAIT; \}\s*final boolean probe = tick % 5 == 0 \|\| ended != -1;\s*if \(probe\) \{\s*landed = SaveLinesRefresh\.parseLanded\(sendDaemon\("GET-SEAL-LANDED\\n"\)\);\s*if \(landedAtReply == -1\) \{.*?landedAtReply = landed;[^\n]*\n\s*\}\s*\}\s*final String s = sealStatus\(\);.*?final int step = BackupNowReply\.queuedStep\(s, run, lastStart, landed, landedAtReply, after, base\);\s*if \(step == BackupNowReply\.Q_STARTED\) runStartOut\[0\] = lastStart;\s*if \(step != BackupNowReply\.Q_WAIT\) return step;.*?\}\s*return BackupNowReply\.Q_WAIT;\s*\}' || return 1
  # RF-004: a save from the reply on that ended unlanded is found by one read and confirmed by the next, which is a
  # probe (the stamp and SEAL-DELTA read again), for the same lastStart.
  pin "$pa" "A15 waitQueued does not confirm an unlanded end on the next read before it returns Q_FAILED" \
    'if \(step != BackupNowReply\.Q_WAIT\) return step;\s*if \(BackupNowReply\.endedUnlanded\(run, lastStart, landed, after, base\)\) \{\s*if \(ended == lastStart\) \{\s*failed\[0\] = BackupNowReply\.failedVerdict\(verdict\);\s*return BackupNowReply\.Q_FAILED;\s*\}\s*ended = lastStart;\s*\} else \{\s*ended = -1;\s*\}' || return 1
  # RF-005, RF-009: the base an end must rise over is the daemon waiter's, from the reply; the chooser reads no lastStart
  # of its own at the reply (the waiter dropped for a save such a base would hide).
  pin "$pa" "A17 waitQueued does not take the waiter's base from the reply" \
    'final long base = BackupNowReply\.queuedBase\(r\);' || return 1
  [ "$(grep -c 'lastStartAtReply' "$pa")" = 0 ] || { echo "  PIN   A17 waitQueued reads a lastStart of its own at the reply" >&2; return 1; }
  [ "$(grep -c 'readSealDelta("waitQueued")' "$pa")" = 1 ] || { echo "  PIN   A17 waitQueued reads SEAL-DELTA outside its poll" >&2; return 1; }
  # RF-002: the stamp at the reply is written once, and again only while it is unreadable.
  [ "$(grep -c 'landedAtReply = ' "$pa")" = 2 ] || { echo "  PIN   A11 waitQueued writes the stamp at the reply more than once" >&2; return 1; }
  # RF-001, RF-008: a SEALING frame does not say which save runs; SEAL-DELTA's run and lastStart do.
  pin "$pa" "A11 waitQueued does not read SEAL-DELTA's run, lastStart and verdict on a SEALING frame or a probe" \
    'final String s = sealStatus\(\);\s*String run = "", verdict = "";\s*long lastStart = -1;\s*if \(probe \|\| \(s != null && s\.startsWith\("SEALING "\)\)\) \{[^\n]*\n\s*final org\.json\.JSONObject o = readSealDelta\("waitQueued"\);\s*if \(o != null\) \{\s*run = o\.optString\("run", ""\);\s*lastStart = o\.has\("lastStart"\) \? o\.optLong\("lastStart", -1\) : -1;\s*verdict = o\.optString\("verdict", ""\);\s*\}' || return 1
  pin "$pa" "A11 readSealDelta does not return SEAL-DELTA's JSON body, null when unread" \
    'private org\.json\.JSONObject readSealDelta\(String who\) \{\s*try \{\s*String\[\] lr = daemonLenReply\("SEAL-DELTA\\n", 8000\);\s*if \(lr != null && lr\[1\] != null && !lr\[1\]\.isEmpty\(\)\) return new org\.json\.JSONObject\(lr\[1\]\);\s*\} catch \(Throwable t\) \{[^\n]*\}\s*return null;\s*\}' || return 1
  # RF-003: a followed queued save's DONE is checked against the landed stamp and SEAL-DELTA, read after it.
  pin "$pa" "A13 the OK arm does not check a followed queued save's DONE through startedVerdict" \
    'if \(q == BackupNowReply\.Q_STARTED && done != null\) \{\s*final long landedNow = SaveLinesRefresh\.parseLanded\(sendDaemon\("GET-SEAL-LANDED\\n"\)\);\s*final org\.json\.JSONObject o = readSealDelta\("doBackup"\);\s*done = BackupNowReply\.startedVerdict\(done, landedNow, qStart\[0\],\s*o == null \? "" : o\.optString\("verdict", ""\),\s*o != null && o\.has\("lastStart"\) \? o\.optLong\("lastStart", -1\) : -1\);\s*\}\s*final String verdict = done;' || return 1
  # RF-004: a queued save that ended unlanded enters the OK arm with its verdict, and the poll does not run.
  pin "$pa" "A14 the OK arm does not start from qFailed and skip the poll when it is set" \
    'String done = qFailed\[0\];[^\n]*\n.*?while \(done == null && System\.currentTimeMillis\(\) < deadline\) \{' || return 1
  pin "$pa" "A16 the verdict arm does not show the out-of-credit line for FAILED NOCREDIT (case N9, N10 failedLine)" \
    '\} else if \(verdict\.startsWith\("FAILED"\)\) \{\s*st\.setTextColor\(MUTED\);\s*st\.setText\(verdict\.contains\("REFUSED"\)(?:(?!\n\s*\} else).)*?: verdict\.contains\("NOCREDIT"\)\s*\? "The save failed: your storage plan is out of credit\."(?:(?!\n\s*\} else).)*?: verdict\.contains\("TIMEOUT"\)(?:(?!\n\s*\} else).)*?: "The save failed — check your connection and try again\."\);' || return 1
  pin "$pa" "A11 a started or joined queued save does not show Backing up" \
    'if \(q == BackupNowReply\.Q_STARTED \|\| q == BackupNowReply\.Q_JOINED\) \{[^\n]*\n\s*dataBarIndeterminate\(\);\s*runOnUiThread\(\(\) -> \{ st\.setTextColor\(ACCENT\); st\.setText\("Backing up…"\); \}\);' || return 1
  # RF-006: the waiter's own second, from the reply's second line, bounds both the step and the end check; a stamp at
  # the reply that already holds a save the waiter counts ends the wait as LANDED.
  pin "$pa" "A18 waitQueued does not bound by the waiter's own second from the reply (BackupNowReply.queuedBound)" \
    'st\.setText\(msg\); \}\);(?:\s*\/\/[^\n]*)*\s*final long after = BackupNowReply\.queuedBound\(r, replySec\);' || return 1
  [ "$(grep -c 'replySec)' "$pa")" = 1 ] || { echo "  PIN   A18 waitQueued passes replySec past queuedBound" >&2; return 1; }
  # RF-010: the first readable stamp, after an unread one at the reply, gets the reply's own check before it becomes the
  # base, so a save the waiter counts that landed while the stamp was unread ends the wait (case N16).
  pin "$pa" "A19 waitQueued does not check the first readable stamp with landedBeforeReply before it takes it as the base" \
    'if \(probe\) \{\s*landed = SaveLinesRefresh\.parseLanded\(sendDaemon\("GET-SEAL-LANDED\\n"\)\);\s*if \(landedAtReply == -1\) \{[^\n]*\n(?:\s*\/\/[^\n]*\n)*\s*if \(BackupNowReply\.landedBeforeReply\(landed, BackupNowReply\.queuedAfter\(r\)\)\) \{\s*return BackupNowReply\.Q_LANDED;\s*\}\s*landedAtReply = landed;[^\n]*\n\s*\}\s*\}' || return 1
  daemon_first_line "$mg" || { echo "  PIN   A7 the daemon may read a second BACKUP line as a verb" >&2; return 1; }
  bash "$RUN" "$br" "$RC"
}

echo "== $BR"
suite "$BR" "$RX" "$CH" "$PA" "$MG" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED -- a mutant that does not apply or compile proves nothing)"
# mut <label> <which: br|rx|ch|pa|mg> <perl-expr>
mut() {
  local d src m brf rxf chf paf mgf rc
  d=$(mktemp -d -p "$W")
  brf="$BR"; rxf="$RX"; chf="$CH"; paf="$PA"; mgf="$MG"
  case "$2" in br) src="$BR" ;; rx) src="$RX" ;; ch) src="$CH" ;; pa) src="$PA" ;; mg) src="$MG" ;; esac
  m="$d/$(basename "$src")"
  if ! perl -0pe "$3" "$src" > "$m"; then echo "  ERROR     $1 -- perl failed on the mutation"; return 1; fi
  if [ ! -s "$m" ]; then echo "  ERROR     $1 -- the mutant is empty"; return 1; fi
  if cmp -s "$src" "$m"; then echo "  INERT     $1 -- the mutation changed nothing"; return 1; fi
  case "$2" in br) brf="$m" ;; rx) rxf="$m" ;; ch) chf="$m" ;; pa) paf="$m" ;; mg) mgf="$m" ;; esac
  suite "$brf" "$rxf" "$chf" "$paf" "$mgf" >"$d/out" 2>&1; rc=$?
  # Only a failing CASE ("--- FAIL") or a failing PIN convicts; a compile error (rc 3) is a broken mutant.
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) echo "  convicted $1"; return 0 ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
}
fails=0
mut "Q1 every BUSY read as SAVING (case action [BUSY login])" br 's/f\.equals\("OK"\) \|\| joins\(reply\)/f.equals("OK") || f.startsWith("BUSY")/' || fails=$((fails+1))
mut "Q2 LOCAL read as PROMPT"                 br 's/f\.equals\("NONE"\) \|\| f\.equals\("LOCAL"\)/f.equals("NONE")/' || fails=$((fails+1))
mut "Q3 the watchdog path makes no decision"  rx 's/(Thread\.sleep\(CONNECT_CAP_MS\).*?)finish\.accept\(null\);/$1/s' || fails=$((fails+1))
mut "Q4 postSavingNotice creates no channel"  ch 's/(static void postSavingNotice\(Context app, int uid\) \{.*?)createBackNowChannel\(nm\);/$1/s' || fails=$((fails+1))
mut "Q5 the refused prompt has no action"     ch 's/(static void postBackNowRefused\(Context app, int uid, String body, long reconnectAt\) \{.*?)\.addAction\(new android\.app\.Notification\.Action\.Builder\(\s*\(android\.graphics\.drawable\.Icon\) null, "Back up now", pi\)\.build\(\)\)\s*/$1/s' || fails=$((fails+1))
mut "Q6 joins ignores seal-in-flight (case action [BUSY seal-in-flight])" br 's/f\.equals\("BUSY seal-in-flight"\) \|\| //' || fails=$((fails+1))
mut "Q7 joins accepts a longer seal-in-flight token (case action [BUSY seal-in-flightx])" br 's/f\.equals\("BUSY seal-in-flight"\)/f.startsWith("BUSY seal-in-flight")/' || fails=$((fails+1))
mut "Q8 joins accepts seal-runx (case action [BUSY seal-runx])" br 's/f\.startsWith\("BUSY seal-run:"\)/f.startsWith("BUSY seal-run")/' || fails=$((fails+1))
mut "Q9 the AFTER line is always sent (pin A2)"   rx 's/\(reconnectAt > 0 \? "AFTER " \+ reconnectAt \+ "\\n" : ""\)/"AFTER " + reconnectAt + "\\n"/' || fails=$((fails+1))
mut "Q10 the extra is not read (pin A1)"          rx 's/intent\.getLongExtra\(EXTRA_RECONNECT_AT, 0\)/0L/' || fails=$((fails+1))
mut "Q11 the extra is dropped from backNowTapIntent (pin A3)" ch 's/(static android\.app\.PendingIntent backNowTapIntent\(Context app, int uid, long reconnectAt\) \{(?:(?!static ).)*?)\n\s*if \(reconnectAt > 0\) tap\.putExtra\([^\n]*/$1/s' || fails=$((fails+1))
mut "Q12 the extra is dropped from postBackNowRefused (pin A4)" ch 's/(static void postBackNowRefused\(Context app, int uid, String body, long reconnectAt\) \{(?:(?!static void).)*?)backNowTapIntent\(app, uid, reconnectAt\)/$1backNowTapIntent(app, uid, 0L)/s' || fails=$((fails+1))
mut "Q13 the refused prompt drops the stamp (the PROMPT-arm pin)" rx 's/BackupNowReply\.body\(reply\), reconnectAt\)/BackupNowReply.body(reply), 0L)/' || fails=$((fails+1))
mut "Q14 doBackup refuses a joined reply (pin A5)" pa 's/if \(r\.startsWith\("OK"\) \|\| follows \|\| q == BackupNowReply\.Q_STARTED/if (r.startsWith("OK") || q == BackupNowReply.Q_STARTED/' || fails=$((fails+1))
mut "Q15 a joined reply prints the verdict (pin A6)" pa 's/if \(follows\) \{\n.*?loadSealDelta\(\);\n\s*return;\n\s*\}\n\s*//s' || fails=$((fails+1))
mut "Q16 the queued reply read as PROMPT (case action [BUSY session-lock-queued])" br 's/ \|\| queued\(reply\)\) return SAVING;/) return SAVING;/' || fails=$((fails+1))
mut "Q17 DONE counts as STARTED (case N2 DONE before any SEALING is WAIT)" br 's/status != null && status\.startsWith\("SEALING "\) && run/status != null \&\& (status.startsWith("SEALING ") || status.startsWith("DONE")) \&\& run/' || fails=$((fails+1))
mut "Q18 LANDED on an equal stamp (case N4)"      br 's/landed > landedAtReply/landed >= landedAtReply/' || fails=$((fails+1))
mut "Q19 the OK arm without Q_STARTED (pin A5)" pa 's/ \|\| follows \|\| q == BackupNowReply\.Q_STARTED \|\|/ || follows ||/' || fails=$((fails+1))
mut "Q20 the LANDED branch without loadSealDelta (pin A9)" pa 's/(if \(q == BackupNowReply\.Q_LANDED\) \{[^\n]*\n[^\n]*\n)\s*loadSealDelta\(\);\n/$1/' || fails=$((fails+1))
mut "Q21 any SEALING frame counts, whichever save runs (case N6)" br 's/\s*&& newSave\(lastStart, after, base\)\) \{/) {/' || fails=$((fails+1))
mut "Q22 newSave compares strictly after the waiter's second (case N1 reply's second)" br 's/lastStart > base && lastStart >= after;/lastStart > base \&\& lastStart > after;/' || fails=$((fails+1))
mut "Q23 a newer periodic save read as STARTED (case N7)" br 's/return "manual"\.equals\(run\) \? Q_STARTED : Q_JOINED;/return Q_STARTED;/' || fails=$((fails+1))
mut "Q24 waitQueued never reads lastStart (pin A11)" pa 's/(run = o\.optString\("run", ""\);\s*)lastStart = o\.has\("lastStart"\) \? o\.optLong\("lastStart", -1\) : -1;/${1}lastStart = -1;/' || fails=$((fails+1))
mut "Q25 a joined queued save reads the verdict (pin A6)" pa 's/if \(follows\) \{\n(\s*runOnUiThread\(\(\) -> \{ st\.setText\(""\); endReveal)/if (joined) {\n$1/' || fails=$((fails+1))
mut "Q26 the reply's second read before BACKUP is sent (pin A12)" pa 's/(\n\s*final DaemonReply br = sendDaemonReply\("BACKUP\\n", wait\);)((?:\n\s*\/\/[^\n]*)*)(\n\s*final long replySec = System\.currentTimeMillis\(\) \/ 1000;)/$3$2$1/' || fails=$((fails+1))
mut "Q27 a landing from before the reply counts (RF-001, case N8)" br 's/ && landed >= after\) return Q_LANDED;/) return Q_LANDED;/' || fails=$((fails+1))
mut "Q28 an unreadable stamp at the reply lets a landing count (RF-002, case N4)" br 's/landed != -1 && landedAtReply != -1 && /landed != -1 \&\& /' || fails=$((fails+1))
mut "Q29 waitQueued replaces the stamp at the reply on every read (RF-002, pin A11)" pa 's/if \(landedAtReply == -1\) \{/if (true) {/' || fails=$((fails+1))
mut "Q30 startedVerdict trusts DONE (RF-003, case N9)" br 's/if \(landed >= runStart\) return done;/if (true) return done;/' || fails=$((fails+1))
mut "Q31 the OK arm shows a followed queued save's DONE unchecked (RF-003, pin A13)" pa 's/\n\s*if \(q == BackupNowReply\.Q_STARTED && done != null\) \{\n.*?\n\s*\}\n(\s*final String verdict = done;)/\n$1/s' || fails=$((fails+1))
mut "Q32 endedUnlanded never finds an end (RF-004, case N10)" br 's/return newSave\(lastStart, after, base\) && landed != -1 && landed < lastStart;/return false;/' || fails=$((fails+1))
mut "Q33 waitQueued returns Q_FAILED unconfirmed (RF-004, pin A15)" pa 's/if \(ended == lastStart\) \{/if (true) {/' || fails=$((fails+1))
mut "Q34 failedVerdict drops NOCREDIT (case N9)" br 's/if \("nocredit"\.equals\(verdict\)\) return "FAILED NOCREDIT";\n//' || fails=$((fails+1))
mut "Q35 the poll ignores a preset verdict (RF-004, pin A14)" pa 's/while \(done == null && System\.currentTimeMillis\(\) < deadline\) \{/while (System.currentTimeMillis() < deadline) {/' || fails=$((fails+1))
mut "Q36 endedUnlanded ignores a live run (case N10)" br 's/\n\s*if \(run != null && !run\.isEmpty\(\)\) return false;\n/\n/' || fails=$((fails+1))
mut "Q37 the OK arm leaves out a queued save that failed (pin A5)" pa 's/ \|\| q == BackupNowReply\.Q_FAILED\) \{/) {/' || fails=$((fails+1))
mut "Q38 the out-of-credit line is lost (pin A16)" pa 's/\? "The save failed: your storage plan is out of credit\."/? "The save failed."/' || fails=$((fails+1))
mut "Q39 newSave counts a save dispatched in the base's own second (RF-008, case N14)" br 's/lastStart > base && lastStart >= after;/lastStart >= base \&\& lastStart >= after;/' || fails=$((fails+1))
mut "Q40 newSave ignores the waiter's base (RF-008, case N14)" br 's/after > 0 && base >= 0 && lastStart > base && /after > 0 \&\& /' || fails=$((fails+1))
mut "Q41 waitQueued takes no base from the reply (RF-009, pin A17)" pa 's/final long base = BackupNowReply\.queuedBase\(r\);/final long base = -1;/' || fails=$((fails+1))
mut "Q42 waitQueued's end check takes a base of its own (RF-009, pin A15)" pa 's/endedUnlanded\(run, lastStart, landed, after, base\)/endedUnlanded(run, lastStart, landed, after, lastStart - 1)/' || fails=$((fails+1))
mut "Q43 waitQueued's step takes a base of its own (RF-008, pin A11)" pa 's/queuedStep\(s, run, lastStart, landed, landedAtReply, after, base\)/queuedStep(s, run, lastStart, landed, landedAtReply, after, lastStart - 1)/' || fails=$((fails+1))
mut "Q44 waitQueued bounds by replySec, not the reply's second (RF-006, pin A18)" pa 's/final long after = BackupNowReply\.queuedBound\(r, replySec\);/final long after = replySec;/' || fails=$((fails+1))
mut "Q45 the reply's second line is never read (RF-006, case N12)" br 's/if \(!queued\(reply\)\) return null;/if (true) return null;/' || fails=$((fails+1))
mut "Q46 the second line without the after word (RF-006, case N13)" br 's/ \|\| !w\[0\]\.equals\("after"\)//' || fails=$((fails+1))
mut "Q47 the landed-before-reply return removed (RF-006, pin A8 A11)" pa 's/\n\s*if \(BackupNowReply\.landedBeforeReply\(landedAtReply, BackupNowReply\.queuedAfter\(r\)\)\) return BackupNowReply\.Q_LANDED;//' || fails=$((fails+1))
mut "Q48 landedBeforeReply needs a strict rise (RF-006, case N12)" br 's/landedAtReply >= after;/landedAtReply > after;/' || fails=$((fails+1))
mut "Q49 doBackup drops the queued reply's second line (RF-006, pin A8)" pa 's/waitQueued\(st, wait\[0\] == null \? r : r \+ "\\n" \+ wait\[0\]\.trim\(\), /waitQueued(st, r, /' || fails=$((fails+1))
mut "Q50 the second line without the base word (RF-009, case N13)" br 's/ \|\| !w\[2\]\.equals\("base"\)//' || fails=$((fails+1))
mut "Q51 a line with an unreadable base is taken (RF-009, case N13)" br 's/return a > 0 && b >= 0 \? /return a > 0 ? /' || fails=$((fails+1))
mut "Q52 the waiter's base read from after's field (RF-009, case N12)" br 's/return q == null \? -1 : q\[1\];/return q == null ? -1 : q[0];/' || fails=$((fails+1))
mut "Q53 the first readable stamp taken as the base unchecked (RF-010, pin A19)" pa 's/\n\s*if \(BackupNowReply\.landedBeforeReply\(landed, BackupNowReply\.queuedAfter\(r\)\)\) \{\n\s*return BackupNowReply\.Q_LANDED;\n\s*\}//' || fails=$((fails+1))
mut "D1 the BACKUP arm falls through (pin A7)"    mg 's/(if name == "BACKUP" \{\n(?:(?!\n\t\}\n).)*?)\n\t\treturn\n\t\}/$1\n\t}/s' || fails=$((fails+1))
mut "D2 a second verb read (pin A7)"              mg 's/(func handleLogin\(conn net\.Conn, dest string\) \{.*?name = strings\.TrimRight\(name, "\\r\\n"\)\n)/$1\tname, _ = r.ReadString(\x27\\n\x27)\n/s' || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
