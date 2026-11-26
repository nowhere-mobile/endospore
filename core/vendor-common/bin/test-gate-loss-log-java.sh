#!/usr/bin/env bash
# test-gate-loss-log-java.sh [--mutate] -- NWP-20261211-19, backlog row "An issue report counts the gate's "may not have
# been saved" notices but not why or when each was posted, so the cause is lost once logcat rotates". Runs
# core/chooser/tests/gate-loss-log: GateLossLog's ring, formatters and reason mapping, compiled and EXECUTED, and source
# pins on the callers that name each loss notice's reason and on the gate report call (tests/gate-loss-log/run.sh).
#
# WHY THIS IS COMMITTED. On frankel 0.5.58 a gate report said gate_loss_notices=1 and nothing more. The cause (ERR, no
# answer, UNRESOLVED, FULL or a partial seal) was only in logcat, which a user-build report cannot read, and logcat had
# rotated. Each loss notice now records its reason class, kind and post time: the chooser keeps the last 8 posts, the
# notice keeps its reason as an extra, and a gate report carries gate_loss_recent and gate_loss_active (UTC, no line,
# number or profile).
#
# It needs a JDK, and it FAILS when there is none. javac/java come from PATH, then the build VM's prebuilt JDK 21.
# --mutate re-runs it against broken copies, each of which must FAIL with its named case or pin: a mutant that does not
# apply (INERT) or fails some other way (BROKEN) counts as a failure, never a pass. One control mutant (a comment's
# wording) must SURVIVE.
#
#   bash test-gate-loss-log-java.sh            # the cases
#   bash test-gate-loss-log-java.sh --mutate   # ... plus the mutants
set -uo pipefail
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export W TMPDIR="$W"
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CH="$ROOT/core/chooser"
RUN="$CH/tests/gate-loss-log/run.sh"
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-gate-loss-log-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 1
fi
export JAVAC JAVA
"$JAVAC" -version 2>&1 | sed 's/^/using /' # proves which compiler ran

echo "== $CH"
bash "$RUN" "$CH" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named case or pin; the control must SURVIVE)"
mut() { # mut <label> <file under the chooser dir> <perl-expr> <case or pin the failure must name, or SURVIVE>
  local d f out rc
  d=$(mktemp -d -p "$W")
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$CH"/src/com/nowhere/chooser/*.java "$d/src/com/nowhere/chooser/"
  f="$d/$2"
  if ! perl -0pi -e "$3" "$f"; then echo "  ERROR     $1 -- perl failed"; rm -rf "$d"; return 1; fi
  if cmp -s "$f" "$CH/$2"; then echo "  INERT     $1"; rm -rf "$d"; return 1; fi
  out=$(bash "$RUN" "$d" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$4" = SURVIVE ]; then
    [ "$rc" -eq 0 ] && { echo "  survived  $1 (control)"; return 0; }
    echo "  KILLED    $1 -- the control must survive (rc=$rc)"; printf '%s\n' "$out" | grep FAIL; return 1
  fi
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) ;;
    *) echo "  BROKEN    $1 -- the mutant did not extract or compile (rc=$rc)"; printf '%s\n' "$out" | tail -n 5; return 1 ;;
  esac
  case "$out" in *"FAIL  $4"*) ;; *) echo "  BROKEN    $1 -- it failed, but not with '$4'"; printf '%s\n' "$out" | grep FAIL; return 1 ;; esac
  echo "  convicted $1 (by $4)"
}
G=src/com/nowhere/chooser/GateLossLog.java
S=src/com/nowhere/chooser/SmsDeliverReceiver.java
C=src/com/nowhere/chooser/ChooserActivity.java
fails=0
mut "M1 the ring keeps 9"                         $G 's/static final int RING_MAX = 8;/static final int RING_MAX = 9;/' "C2" || fails=$((fails+1))
mut "M2 the ring oldest first"                    $G 's/RING\.addFirst\(/RING.addLast(/; s/RING\.removeLast\(\)/RING.removeFirst()/' "C2" || fails=$((fails+1))
mut "M3 local time, not UTC"                      $G 's/\n[ \t]*f\.setTimeZone\(java\.util\.TimeZone\.getTimeZone\("UTC"\)\);//' "C1" || fails=$((fails+1))
mut "M4 FULL passed as ERR"                       $G 's/case "FULL": return FULL;/case "FULL": return ERR;/' "P1" || fails=$((fails+1))
mut "M5 the partial branch passes ERR"            $S 's/postLossNotice\(ctx, kind, callType, aid, GateLossLog\.PARTIAL\);/postLossNotice(ctx, kind, callType, aid, GateLossLog.ERR);/' "P1" || fails=$((fails+1))
mut "M6 the note moved after nm.notify"           $S 's/\n([ \t]*)try \{ GateLossLog\.note\(reason, kind, System\.currentTimeMillis\(\)\); \} catch \(Throwable ignore\) \{\}(.*?)(\n[ \t]*try \{ gate\.sendBroadcast)/$2\n$1try { GateLossLog.note(reason, kind, System.currentTimeMillis()); } catch (Throwable ignore) {}$3/s' "P3" || fails=$((fails+1))
mut "M6b the note removed"                        $S 's/\n[ \t]*try \{ GateLossLog\.note\(reason, kind, System\.currentTimeMillis\(\)\); \} catch \(Throwable ignore\) \{\}//' "P3" || fails=$((fails+1))
mut "M7 a second caller of the 4-argument form"   $S 's/(\n[ \t]*)(if \(!TelArrival\.knownPrivate\(safe\(iccidForSub\(ctx, subId\)\)\)\) postLossNotice\(ctx, "mms", 0, aid, GateLossLog\.MMS_DOWNLOAD\);)/$1if (subId < -1) postLossNotice(ctx, "mms", 0, aid);$1$2/' "P4" || fails=$((fails+1))
mut "M8 the gateReportJson call removed"          $C 's/\n[ \t]*GateLossLog\.put\(this, st\);[^\n]*//' "P5" || fails=$((fails+1))
mut "M9 the two keys share one try"               $G 's/\n[ \t]*\} catch \(Throwable t\) \{ putQuiet\(st, "gate_loss_recent", "unreadable"\); \}\n[ \t]*try \{//' "P6" || fails=$((fails+1))
mut "K1 control: a comment's wording changed"     $G 's/A formatter per call: SimpleDateFormat is not thread-safe\./SimpleDateFormat is not thread-safe, so one per call./' SURVIVE || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
