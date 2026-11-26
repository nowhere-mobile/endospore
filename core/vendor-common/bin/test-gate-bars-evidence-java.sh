#!/usr/bin/env bash
# test-gate-bars-evidence-java.sh [--mutate] -- NWP-20261217-22, backlog row "The gate's status bar can lose every icon
# but the battery (no clock, Wi-Fi or signal), apparently after the Wi-Fi changes: seen on husky, while lynx on the same
# code showed them all". Runs core/chooser/tests/gate-bars-evidence: the REAL GateBarsEvidence.java compiled against
# host stubs and EXECUTED (C1-C11), and source pins on ChooserActivity's call sites (P1-P8; run.sh says how).
#
# WHY THIS IS COMMITTED. The row's cause is not found; Chester's lead is "the gate icons disappearing after changing
# wifi". A gate report now carries what the gate itself set on the status bar (gate_sb_disable, gate_sb_disable_err,
# gate_sb_policy, gate_sb_set_age_s), gate_lock_task read at report time, and how many Wi-Fi state changes the gate
# process saw (gate_wifi_changes, gate_wifi_count_age_s). Integers and fixed tokens only (Q121): no SSID, package, user
# id or wall-clock instant. Evidence only: the disable and policy calls are noted, never changed.
#
# It needs a JDK, and it FAILS when there is none. javac/java come from PATH, then the build VM's prebuilt JDK 21.
# --mutate re-runs it against broken copies, each of which must FAIL with its named case or pin: a mutant that does not
# apply (INERT) or fails some other way (BROKEN) counts as a failure, never a pass. One control mutant (a comment's
# wording) must SURVIVE.
#
#   bash test-gate-bars-evidence-java.sh            # the cases
#   bash test-gate-bars-evidence-java.sh --mutate   # ... plus the mutants
set -uo pipefail
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export W TMPDIR="$W"
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CH="$ROOT/core/chooser"
RUN="$CH/tests/gate-bars-evidence/run.sh"
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-gate-bars-evidence-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 1
fi
export JAVAC JAVA
"$JAVAC" -version 2>&1 | sed 's/^/using /' # proves which compiler ran

echo "== $CH"
bash "$RUN" "$CH" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named case or pin)"
# mut <label> <file under the chooser dir> <perl-expr> <text the failure must contain | SURVIVE>
mut() {
  local d f out rc
  d=$(mktemp -d -p "$W")
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$CH"/src/com/nowhere/chooser/GateBarsEvidence.java "$CH"/src/com/nowhere/chooser/ChooserActivity.java \
    "$d/src/com/nowhere/chooser/"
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
    *) echo "  BROKEN    $1 -- the mutant did not compile or run (rc=$rc)"; printf '%s\n' "$out" | tail -n 5; return 1 ;;
  esac
  case "$out" in *"FAIL  $4"*) ;; *) echo "  BROKEN    $1 -- it failed, but not with '$4'"; printf '%s\n' "$out" | grep FAIL; return 1 ;; esac
  echo "  convicted $1 (by $4)"
}
G=src/com/nowhere/chooser/GateBarsEvidence.java
C=src/com/nowhere/chooser/ChooserActivity.java
fails=0
mut "M1 the initial sticky broadcast counted"       $G 's/if \(initialSticky \|\| !haveWifi\) \{/if (!haveWifi) {/' "C1 a sticky after a baseline" || fails=$((fails+1))
mut "M1b the receiver drops the sticky flag"        $G 's/isInitialStickyBroadcast\(\), android/false, android/' "P7 the receiver passes isInitialStickyBroadcast()" || fails=$((fails+1))
mut "M2 a repeated state counted"                   $G 's/\n[ \t]*if \(state == lastWifi\) return;//' "C3 on, on, on" || fails=$((fails+1))
mut "M3a the showSwitchCover disable unrecorded"    $C '$n = 0; s/\n[ \t]*GateBarsEvidence\.noteDisable\(sbMask, false,[^\n]*/++$n == 1 ? "" : $&/ge' "P1 disable site 1" || fails=$((fails+1))
mut "M3b the lockGate disable unrecorded"           $C '$n = 0; s/\n[ \t]*GateBarsEvidence\.noteDisable\(sbMask, false,[^\n]*/++$n == 2 ? "" : $&/ge' "P1 disable site 2" || fails=$((fails+1))
mut "M3c the lockGate disable throw unrecorded"     $C '$n = 0; s/\n[ \t]*GateBarsEvidence\.noteDisable\(0, true,[^\n]*/++$n == 2 ? "" : $&/ge' "P2 disable site 2" || fails=$((fails+1))
mut "M3d the showSwitchCover disable throw unrecorded" $C '$n = 0; s/\n[ \t]*GateBarsEvidence\.noteDisable\(0, true,[^\n]*/++$n == 1 ? "" : $&/ge' "P2 disable site 1" || fails=$((fails+1))
mut "M4 put drops gate_lock_task"                   $G 's/(\n([ \t]*)for \(Map\.Entry<String, String> e : m\.entrySet\(\)\) \{)/$1\n$2    if ("gate_lock_task".equals(e.getKey())) continue;/' "C6 put writes every key" || fails=$((fails+1))
mut "M4b the snapshot drops gate_lock_task"         $G 's/\n[ \t]*m\.put\("gate_lock_task", [^\n]*//' "C6 a fresh snapshot" || fails=$((fails+1))
mut "M5 the set age written as an instant"          $G 's/haveSet \? ageS\(nowMs, setAtMs\)/haveSet ? Long.toString(setAtMs \/ 1000L)/' "C7 gate_sb_set_age_s" || fails=$((fails+1))
mut "M5b the count age written as an instant"       $G 's/counting \? ageS\(nowMs, countFromMs\)/counting ? Long.toString(countFromMs \/ 1000L)/' "C7 gate_wifi_count_age_s" || fails=$((fails+1))
mut "M6 a throw overwrites the last mask"           $G 's/if \(threw\) \{\n([ \t]*)disableErr\+\+;\n[ \t]*\} else \{/if (threw) disableErr++;\n$1\{/' "C4 gate_sb_disable" || fails=$((fails+1))
mut "M7 the policy call unrecorded"                 $C 's/\n[ \t]*GateBarsEvidence\.notePolicy\(false,[^\n]*//' "P3 notePolicy(false, now)" || fails=$((fails+1))
mut "M8 the gateReportJson call removed"            $C 's/\n[ \t]*GateBarsEvidence\.put\(this, st\);[^\n]*//' "P4 gateReportJson" || fails=$((fails+1))
mut "M9 the once-per-process guard removed"         $G 's/\n[ \t]*if \(sWifiRx != null\) return;//' "C10 receivers registered on the application context" || fails=$((fails+1))
mut "M10 the lock token passes any integer"         $G 's/return state >= 0 && state <= 2 \? Integer\.toString\(state\) : "unread";/return Integer.toString(state);/; s/return "0"\.equals\(token\)[^\n]*/return token;/' "C8 state 7" || fails=$((fails+1))
mut "K1 control: a comment's wording changed"       $G 's/so a repeated registration keeps the first start/so a second registration keeps the first start/' SURVIVE || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
