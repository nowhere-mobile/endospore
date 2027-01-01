#!/usr/bin/env bash
# test-owned-sims-java.sh [--mutate] -- the owned-SIM reply parse rules, run under javac (NWP-20261023-12).
#
# WHY THIS IS COMMITTED. Two chooser methods decide from a daemon reply whether a signed-in session may transmit:
# reapplyLiveTelVerdict (TEL-LIVE-OWNED: no owned SIM -> block SMS and calls, else lift and lock the SIMs) and
# lockOwnerSimsToBound (TEL-OWNED-ICCIDS at sign-in). A read cut short after the header looks like a complete answer to
# DaemonSocket.roundTripLines, and a re-verdict that wrongly blocks the owner crash-loops their Messaging. The parse now
# lives in OwnedSims.java (pure java.util), which core/chooser/tests/owned-sims/run.sh compiles and runs against
# OwnedSimsCases; the PINS below check the wiring cases cannot see: both methods read with roundTripLinesOrNull, parse
# through OwnedSims, the re-verdict returns on null before any restriction, and no log line carries the request.
# P8 to P11 (NWP-20270107-11): a cold-lock resume runs the re-verdict again, once, on a thread, and without the live
# kick. They read the code with its comments removed.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS (a suite that quietly passes because its tool is missing reads
# exactly like one that ran). javac comes from PATH, else from the build host's JDK below; the version is printed first.
#
#   bash test-owned-sims-java.sh            # the cases and the pins
#   bash test-owned-sims-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser/ChooserActivity.java"
PARSE="$root/core/chooser/src/com/nowhere/chooser/OwnedSims.java"
RUN="$root/core/chooser/tests/owned-sims/run.sh"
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
export JAVAC JAVA
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
command -v perl >/dev/null 2>&1 || { echo "FAIL: this suite needs perl for its mutants" >&2; exit 2; }
[ -f "$SRC" ] && [ -f "$RUN" ] || { echo "FAIL: missing $SRC or $RUN" >&2; exit 2; }

# body <file> <signature-substring> -> the member from its signature line to the brace that closes it
body() {
  awk -v sig="$2" '
    !on && index($0, sig) { on=1; depth=0 }
    on { print; n=gsub(/\{/,"{"); c=gsub(/\}/,"}"); depth+=n-c; if (depth==0 && n+c>0) exit }
  ' "$1"
}

# code <file> -> the file without its comments (// to the end of a line, /* */ across lines, neither inside a string or
# char literal) and without the lines that leaves blank: what code() in core/chooser/test-tel-seal.sh does
code() {
  perl -0777 -pe 's{("(?:\\.|[^"\\\n])*"|\x27(?:\\.|[^\x27\\\n])*\x27)|/\*.*?\*/|//[^\n]*}{defined $1 ? $1 : ""}gse; s/^[^\S\n]*\n//gm' "$1"
}
# flat -> stdin on one line, every run of white space one space
flat() { tr -s '[:space:]' ' '; }
# count <text> <fixed string> -> how often it occurs
count() { { printf '%s\n' "$1" | grep -oF -- "$2" || true; } | wc -l; }

# pin8 .. pin11 <code() of ChooserActivity.java, a file> -> 0 holds, 1 failed
RESUME_CALL='new Thread(() -> reapplyLiveTelVerdict(true), "nowhere-resume-verdict").start();'
pin8() {
  local k br pre
  [ "$(count "$(cat "$1")" 'reapplyLiveTelVerdict(true)')" -eq 1 ] || {
    echo "  PIN P8 reapplyLiveTelVerdict(true) does not stand exactly once in the file" >&2; return 1; }
  body "$1" 'private void kickResumeTelingest(' > "$1.kick"
  k=$(flat < "$1.kick"); br=$(body "$1.kick" 'if (started) {' | flat)
  [[ "$br" == *"$RESUME_CALL"* ]] || {
    echo "  PIN P8 kickResumeTelingest's started branch does not run the re-verdict on its own thread" >&2; return 1; }
  pre=${br%%"$RESUME_CALL"*}
  # one brace open: the branch's own, so not inside the ingest start's try or catch
  [ $(( $(count "$pre" '{') - $(count "$pre" '}') )) -eq 1 ] || {
    echo "  PIN P8 the resume's re-verdict is not a statement of the started branch itself" >&2; return 1; }
  [[ "$pre" != *'return;'* && "${br#*"$RESUME_CALL"}" == *'return;'* ]] || {
    echo "  PIN P8 the resume's re-verdict is not before the started branch's return" >&2; return 1; }
  [ "$(count "$k" 'startServiceAsUser(')" -eq 2 ] && [ "$(count "${k%%"$RESUME_CALL"*}" 'startServiceAsUser(')" -eq 2 ] || {
    echo "  PIN P8 the resume's re-verdict is not after both startServiceAsUser calls" >&2; return 1; }
}
pin9() {
  local w k
  w=$(awk 'index($0, "sendDaemon(\"RESUME") { on=1 } on { print } on && index($0, "kickResumeTelingest(") { exit }' "$1")
  k=$(body "$1" 'private void kickResumeTelingest(')
  [[ "$w" == *'kickResumeTelingest('* && -n "$k" ]] || {
    echo "  PIN P9 the resume's worker or kickResumeTelingest was not found" >&2; return 1; }
  [[ "$w" != *'shouldBlockOutbound('* ]] || {
    echo "  PIN P9 the resume's worker asks shouldBlockOutbound( (a PIN is answered NO, the owner's too)" >&2; return 1; }
  [[ "$k" != *'shouldBlockOutbound('* ]] || {
    echo "  PIN P9 kickResumeTelingest asks shouldBlockOutbound( (a PIN is answered NO, the owner's too)" >&2; return 1; }
}
pin10() {
  local b; b=$(body "$1" 'private void reapplyLiveTelVerdict(' | flat)
  [ "$(count "$b" 'kickLiveTelingest(')" -eq 1 ] &&
    [[ "$b" == *'if (!afterResume) SmsDeliverReceiver.kickLiveTelingest(getApplicationContext(), uid);'* ]] || {
    echo "  PIN P10 the re-verdict's one live kick is not directly under if (!afterResume)" >&2; return 1; }
}
pin11() {
  local b; b=$(body "$1" 'private void reapplyLiveTelVerdict()' | flat)
  [ "${b//[[:space:]]/}" = 'privatevoidreapplyLiveTelVerdict(){reapplyLiveTelVerdict(false);}' ] || {
    echo "  PIN P11 the no-argument reapplyLiveTelVerdict does not just pass false" >&2; return 1; }
  [ "$(count "$(cat "$1")" 'reapplyLiveTelVerdict();')" -eq 3 ] || {
    echo "  PIN P11 the no-argument reapplyLiveTelVerdict does not have exactly three callers (bind, unbind, repair)" >&2; return 1; }
}

# pins <ChooserActivity.java> -> 0 all hold, 1 one failed, 2 the comments could not be removed
pins() {
  local f="$1" b pre vis logs leak c
  b=$(body "$f" 'private void reapplyLiveTelVerdict(')
  [[ "$b" == *'DaemonSocket.roundTripLinesOrNull("TEL-LIVE-OWNED'* && "$b" == *'OwnedSims.parseLive('* ]] || {
    echo "  PIN P1 reapplyLiveTelVerdict does not read with roundTripLinesOrNull and parse through OwnedSims.parseLive" >&2; return 1; }
  [[ "$b" != *'DaemonSocket.roundTripLines('* ]] || { echo "  PIN P2 reapplyLiveTelVerdict is back on roundTripLines" >&2; return 1; }
  # P3: the null return comes before the first restriction call or block
  pre=${b%%setUserRestriction*}
  [[ "$pre" != "$b" && "$pre" == *'== null'*'return;'* ]] || {
    echo "  PIN P3 reapplyLiveTelVerdict does not return on a null verdict before setUserRestriction" >&2; return 1; }
  pre=${b%%blockOutboundTelephony(*}
  [[ "$pre" != "$b" && "$pre" == *'== null'*'return;'* ]] || {
    echo "  PIN P3 reapplyLiveTelVerdict does not return on a null verdict before blockOutboundTelephony(" >&2; return 1; }
  b=$(body "$f" 'private void lockOwnerSimsToBound(')
  [[ "$b" == *'roundTripLinesOrNull("TEL-OWNED-ICCIDS'* && "$b" == *'OwnedSims.parseOwned('* ]] || {
    echo "  PIN P4 lockOwnerSimsToBound does not read with roundTripLinesOrNull and parse through OwnedSims.parseOwned" >&2; return 1; }
  [[ "$b" != *'DaemonSocket.roundTripLines('* ]] || { echo "  PIN P5 lockOwnerSimsToBound is back on roundTripLines" >&2; return 1; }
  # P6: no log line in lockOwnerSimsToBound carries the name, the passphrase or the request
  logs=$(printf '%s\n' "$b" | grep 'Log\.' || true)
  leak=$(printf '%s\n' "$logs" | grep -E '\+ *(name|pw)\b|\b(name|pw) *\+|TEL-OWNED-ICCIDS\\n"? *\+' || true)
  [ -z "$leak" ] || {
    echo "  PIN P6 a log line in lockOwnerSimsToBound concatenates the name, the passphrase or the request" >&2; return 1; }
  # P7 (NWP-20261109-23): applyOwnerSimLock decides through OwnedSims.target / stuck, with no iccEq of its own, and
  # writes the gate association only on the non-VISIBLE arm
  b=$(body "$f" 'private void applyOwnerSimLock(')
  [ "$(printf '%s\n' "$b" | grep -o 'OwnedSims\.target(' | wc -l)" -eq 1 ] || {
    echo "  PIN P7 applyOwnerSimLock does not call OwnedSims.target( exactly once" >&2; return 1; }
  [ "$(printf '%s\n' "$b" | grep -o 'OwnedSims\.stuck(' | wc -l)" -eq 1 ] || {
    echo "  PIN P7 applyOwnerSimLock does not call OwnedSims.stuck( exactly once" >&2; return 1; }
  [[ "$b" != *'iccEq('* ]] || { echo "  PIN P7 applyOwnerSimLock compares ICCIDs itself (iccEq()" >&2; return 1; }
  [ "$(printf '%s\n' "$b" | grep -o 'setSubscriptionUserHandle(sub, gate)' | wc -l)" -eq 1 ] || {
    echo "  PIN P7 applyOwnerSimLock does not write setSubscriptionUserHandle(sub, gate) exactly once" >&2; return 1; }
  pre=${b%%'if (tgt == OwnedSims.VISIBLE) {'*}
  [[ "$pre" != "$b" ]] || { echo "  PIN P7 applyOwnerSimLock has no 'if (tgt == OwnedSims.VISIBLE) {' arm" >&2; return 1; }
  pre=${b#*'if (tgt == OwnedSims.VISIBLE) {'}
  vis=${pre%%'} else {'*}
  [[ "$pre" != "$vis" && "$vis" != *'(sub, gate)'* && "${pre#*'} else {'}" == *'setSubscriptionUserHandle(sub, gate)'* ]] || {
    echo "  PIN P7 setSubscriptionUserHandle(sub, gate) is not only on the non-VISIBLE arm" >&2; return 1; }
  # P8 to P11 (NWP-20270107-11): the resume's re-verdict
  c=$(mktemp -p "$W") && code "$f" > "$c" && [ -s "$c" ] || { echo "  PINS the comments could not be removed" >&2; return 2; }
  pin8 "$c" && pin9 "$c" && pin10 "$c" && pin11 "$c"
}

# suite <ChooserActivity.java> <OwnedSims.java> -> 0 pass, 1 a case or a pin failed, 2 a source is missing, 3 it did
# not compile. Only 1 may convict a mutant.
suite() {
  pins "$1" || return
  bash "$RUN" "$2" "$W"
}

echo "== $SRC"
suite "$SRC" "$PARSE" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED -- by behaviour or a pin: a mutant that does not apply or compile proves nothing)"
# mut <label> <which: parse|activity> <perl-expr> [<text the failing run's output must hold>]
mut() {
  local d m rc a p src out; d=$(mktemp -d -p "$W"); a="$SRC"; p="$PARSE"
  if [ "$2" = parse ]; then m="$d/OwnedSims.java"; p="$m"; src="$PARSE"; else m="$d/ChooserActivity.java"; a="$m"; src="$SRC"; fi
  if ! perl -0pe "$3" "$src" > "$m"; then echo "  ERROR     $1 -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if [ ! -s "$m" ]; then echo "  ERROR     $1 -- the mutant is empty"; rm -rf "$d"; return 1; fi
  if cmp -s "$src" "$m"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  out=$(suite "$a" "$p" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$rc" = 1 ] && [ -n "${4:-}" ] && [[ "$out" != *"$4"* ]]; then
    echo "  WRONG PIN $1 -- it failed, but not with '$4'"; return 1
  fi
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) echo "  convicted $1"; return 0 ;;
    *) echo "  BROKEN    $1 -- the mutant did not apply or compile (rc=$rc)"; return 1 ;;
  esac
}
fails=0
mut "M1 parseLive accepts uid 0"                  parse    's/if \(uid <= 0\) return null;/if (uid < 0) return null;/' || fails=$((fails+1))
mut "M2 parseLive returns an empty Live for null" parse    's/(static Live parseLive\(java\.util\.List<String> lines\) \{\n\s*)if \(lines == null \|\| lines\.isEmpty\(\)\) return null;/$1if (lines == null) return new Live(0, new java.util.LinkedHashSet<>());\n        if (lines.isEmpty()) return null;/' || fails=$((fails+1))
mut "M3 parseOwned keeps OK lines"                parse    's/ && !"OK"\.equals\(l\)//' || fails=$((fails+1))
mut "M4 parseOwned header only starts with OK"    parse    's/if \(!head\.equals\("OK"\)\) return null;/if (!head.startsWith("OK")) return null;/' || fails=$((fails+1))
mut "M5 reapplyLiveTelVerdict on roundTripLines"  activity 's/roundTripLinesOrNull\("TEL-LIVE-OWNED/roundTripLines("TEL-LIVE-OWNED/' || fails=$((fails+1))
mut "M6 the null check moves after the block"     activity 's/(            if \(v == null\) \{\n.*?\n                return;\n            \}\n)(.*?)(            android\.util\.Log\.i\("NowhereChooser", "re-verdict user )/$2$1$3/s' || fails=$((fails+1))
mut "S1 target compares with equals, not iccEq"  parse    's/BindFormFields\.iccEq\(o, iccid\)/o.equals(iccid)/' || fails=$((fails+1))
mut "S2 an unreadable ICCID is HIDE"              parse    's/(iccid\.trim\(\)\.isEmpty\(\)\) return )SKIP;/$1HIDE;/' || fails=$((fails+1))
mut "S3 a foreign SIM is VISIBLE"                 parse    's/(iccEq\(o, iccid\)\) return VISIBLE;\n\s*)return HIDE;/$1return VISIBLE;/' || fails=$((fails+1))
mut "S4 stuck(HIDE) accepts any non-null handle"  parse    's/handleUserId != null && handleUserId == 0/handleUserId != null/' || fails=$((fails+1))
mut "S5 stuck(VISIBLE) is inverted"               parse    's/(target == VISIBLE\) return handleUserId) == null;/$1 != null;/' || fails=$((fails+1))
mut "S6 applyOwnerSimLock hides on VISIBLE"       activity 's/if \(tgt == OwnedSims\.VISIBLE\) \{/if (tgt != OwnedSims.VISIBLE) {/' || fails=$((fails+1))
# NWP-20270107-11. CALL = the resume's call with its line break; INGEST_TRY = the line that opens the ingest start's try.
CALL='\n            new Thread\(\(\) -> reapplyLiveTelVerdict\(true\), "nowhere-resume-verdict"\)\.start\(\);'
THREAD='new Thread(() -> reapplyLiveTelVerdict(true), "nowhere-resume-verdict").start();'
INGEST_TRY='            try \{\n                appCtx\.startServiceAsUser\(new android\.content\.Intent\(appCtx, CredentialService\.class\)\n                        \.putExtra\("ingest", true\)'
KICK='    private void kickResumeTelingest\([^\n]*\{\n'
mut "R1 the resume's re-verdict deleted"          activity "s/$CALL//" "PIN P8" || fails=$((fails+1))
mut "R2 the resume's re-verdict in a comment"     activity "s/(\n            )(new Thread\(\(\) -> reapplyLiveTelVerdict\(true\))/\$1\/\/ \$2/" "PIN P8" || fails=$((fails+1))
mut "R3 the re-verdict on the calling thread"     activity "s/$CALL/\n            reapplyLiveTelVerdict(true);/" "PIN P8" || fails=$((fails+1))
mut "R4 the re-verdict before the ingest start"   activity "s/($INGEST_TRY.*?)$CALL/            $THREAD\n\$1/s" "PIN P8" || fails=$((fails+1))
mut "R5 the re-verdict before both starts"        activity "s/($KICK)(.*?)$CALL/\$1        $THREAD\n\$2/s" "PIN P8" || fails=$((fails+1))
mut "R6 the re-verdict outside the started branch" activity "s/$CALL(\n            return;\n        \})/\$1\n        $THREAD/" "PIN P8" || fails=$((fails+1))
mut "R7 the re-verdict in the retry branch too"   activity "s/(\n            )(telKickHandler\.postDelayed\(\(\) -> kickResumeTelingest\()/\$1$THREAD\$1\$2/" "PIN P8" || fails=$((fails+1))
mut "R8 the resume passes false"                  activity 's/reapplyLiveTelVerdict\(true\), "nowhere-resume/reapplyLiveTelVerdict(false), "nowhere-resume/' "PIN P8" || fails=$((fails+1))
mut "R9 the no-argument form passes true"         activity 's/(private void reapplyLiveTelVerdict\(\) \{ reapplyLiveTelVerdict\()false/$1true/' "PIN P8" || fails=$((fails+1))
mut "R10 the resume's worker asks TEL-OWNER"      activity 's/(\n                    )(kickResumeTelingest\(appCtx, fuid, 0\);)/$1if (shouldBlockOutbound(nm, pass)) blockOutboundTelephony(fuid);$1$2/' "PIN P9" || fails=$((fails+1))
mut "R11 kickResumeTelingest asks TEL-OWNER"      activity "s/($KICK)/\$1        if (shouldBlockOutbound(\"\", \"\")) blockOutboundTelephony(uid);\n/" "PIN P9" || fails=$((fails+1))
mut "R12 the live kick after a resume too"        activity 's/\n                if \(!afterResume\)(?=\n)//' "PIN P10" || fails=$((fails+1))
mut "R13 the no-argument form does nothing"       activity 's/(private void reapplyLiveTelVerdict\(\) \{) reapplyLiveTelVerdict\(false\);/$1/' "PIN P11" || fails=$((fails+1))
mut "R14 the unbind's re-verdict gone"            activity 's/\n *if \(ok\) reapplyLiveTelVerdict\(\);[^\n]*//' "PIN P11" || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
