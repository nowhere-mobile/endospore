#!/usr/bin/env bash
# test-tel-notice-clear-java.sh [--mutate] -- the gate's notice-label decoding, run under javac (NWP-20261110-22).
#
# WHY THIS IS COMMITTED. "Unbind all" and "Clear notices" clear exactly the gate notices of the lines a DELETE-BINDING
# reply names (TelNoticeClear.unboundLabels, never null: null would clear EVERY notice), matched against the line label
# recovered from a notice's title (TelNoticeClear.labelOf, after the FIRST "  -  "). test-tel-seal.sh pins
# cancelTelNotices byte for byte but nothing ran these two parsers. They are lifted into a pure class, compiled here with
# their cases, and a source check pins that ChooserActivity delegates to them and that cancelTelNotices is the block
# test-tel-seal.sh pins.
# NWP-20261128-18: TelNoticeClear.kindOf, the kind telNotices hands the banner ("call" a missed call, "incoming" an
# answered one, "message"), is run here too, so an answered gate call is never counted as missed.
# NWP-20270102-25 (ruled 2026-12-17, harvest 91: once a SIM is bound, the gate's line names its binding):
# TelNoticeClear.lineFor, relabel and clearLabel run here, and source checks pin their wiring -- postMessageNotice gives
# an unassigned-SIM notice with a SIM tag its own id and the nowhere_sim extra, settle passes TelSub.simTag(iccid),
# SmsDeliverReceiver.relabelUnbound re-titles that SIM's notices in place and silently, the owner-mode bind calls it
# only on OK, and cancelTelNotices clears a re-titled notice as the unassigned line's (clearLabel).
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-tel-notice-clear-java.sh            # the cases and the source checks
#   bash test-tel-notice-clear-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
SUT="${TEL_NOTICE_CLEAR_SRC:-$SRC/TelNoticeClear.java}"
CHOOSER="$SRC/ChooserActivity.java"
SMS="$SRC/SmsDeliverReceiver.java"
CASES="$root/core/chooser/tests/tel-notice-clear/TelNoticeClearCases.java"
SEAL="$root/core/chooser/test-tel-seal.sh"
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
[ -f "$CASES" ] || { echo "FAIL: missing $CASES" >&2; exit 2; }

# suite <TelNoticeClear.java> -> 0 pass, 1 a case failed or the class is missing, 3 did not compile.
suite() {
  local src="$1" d out rc
  [ -f "$src" ] || { echo "  FAIL  TelNoticeClear.java does not exist (the parsers are not lifted)" >&2; return 1; }
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$src" "$d/src/com/nowhere/chooser/TelNoticeClear.java"
  cp "$CASES" "$d/src/com/nowhere/chooser/TelNoticeClearCases.java"
  if ! "$JAVAC" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then rm -rf "$d"; return 3; fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.TelNoticeClearCases 2>&1); rc=$?
  echo "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

strip_comments() { perl -0pe 's{/\*.*?\*/}{}gs; s{//[^\n]*}{}g' "$1"; }

# body <text> <signature> -> from the signature line to the first line equal to "    }"; empty unless it occurs once.
# Every reader below reads its input TO THE END: under pipefail a reader that stops early (awk's exit, grep -q) can
# leave printf writing into a closed pipe, and the pipeline then fails -- a false FAIL on a busy host, and in the
# `if` below a check that passes without having read (docs/backlog.md, "A shell check that pipes into `grep -q`
# under `pipefail` can pass on the code it exists to reject").
body() {
  local n
  n=$(printf '%s\n' "$1" | grep -cF -- "$2")
  [ "$n" -eq 1 ] || return 1
  printf '%s\n' "$1" | awk -v sig="$2" '!done && index($0, sig) { on = 1 } on { print } on && $0 == "    }" { on = 0; done = 1 }'
}

# has <text> <fixed string> -> 0 when the text holds it (reads to the end, see body above).
has() { [ "$(printf '%s\n' "$1" | grep -cF -- "$2")" -ge 1 ]; }

# source_check <ChooserActivity.java> <SmsDeliverReceiver.java> -> 0 when the wiring holds, 1 otherwise.
source_check() {
  local text ub nl bad=0 sd pm st ru bs cn prev
  text=$(strip_comments "$1") || return 1
  sd=$(strip_comments "$2") || return 1
  ub=$(body "$text" 'static java.util.Set<String> unboundLabels(String reply) {') \
    || { echo "  FAIL  unboundLabels signature not found exactly once" >&2; return 1; }
  nl=$(body "$text" 'private static String noticeLabel(android.service.notification.StatusBarNotification sbn) {') \
    || { echo "  FAIL  noticeLabel signature not found exactly once" >&2; return 1; }
  printf '%s\n' "$ub" | grep -cF 'return TelNoticeClear.unboundLabels(' >/dev/null \
    || { echo "  FAIL  unboundLabels does not return TelNoticeClear.unboundLabels(" >&2; bad=1; }
  printf '%s\n' "$nl" | grep -cF 'return TelNoticeClear.labelOf(' >/dev/null \
    || { echo "  FAIL  noticeLabel does not return TelNoticeClear.labelOf(" >&2; bad=1; }
  if printf '%s\n%s\n' "$ub" "$nl" | grep -cF -e 'indexOf("  -  ")' -e 'android.util.Base64' >/dev/null; then
    echo "  FAIL  a body still parses by itself (indexOf or android.util.Base64)" >&2; bad=1
  fi

  # NWP-20270102-25, step 2: the per-SIM id and nowhere_sim, only for UNBOUND_LINE with a tag.
  pm=$(body "$sd" 'private static void postMessageNotice(Context ctx, String label, String kind, int callType, String number, String simTag) {') \
    || { echo "  FAIL  postMessageNotice(..., String simTag) not found exactly once" >&2; return 1; }
  has "$pm" 'final String k = (isCall ? (callType == 1 ? "ci" : "c") : "m");' \
    && has "$pm" 'final boolean perSim = UNBOUND_LINE.equals(line) && simTag != null && !simTag.isEmpty();' \
    && has "$pm" 'final int nid = perSim ? Math.abs(("u" + simTag + "|" + k).hashCode()) : Math.abs(("t" + line + "|" + k).hashCode());' \
    || { echo "  FAIL  postMessageNotice: the per-SIM id is not only for UNBOUND_LINE with a tag, or a line's id changed" >&2; bad=1; }
  has "$pm" 'if (perSim) nx.putString("nowhere_sim", simTag);' && [ "$(printf '%s\n' "$pm" | grep -cF 'nowhere_sim')" = 1 ] \
    || { echo "  FAIL  postMessageNotice: nowhere_sim is not set only for the per-SIM notice" >&2; bad=1; }
  st=$(body "$sd" 'static int settle(Context ctx, TelArrival.Reply r, String kind, int callType, String iccid, String from,') \
    || { echo "  FAIL  settle not found exactly once" >&2; return 1; }
  has "$st" 'postMessageNotice(asGate(ctx), UNBOUND_LINE, kind, callType, gateNotice && "number".equals(r.vis) ? from : null, iccid.isEmpty() ? null : TelSub.simTag(iccid));' \
    || { echo "  FAIL  settle: the unassigned call does not pass TelSub.simTag(iccid), and null for an empty iccid" >&2; bad=1; }
  has "$st" 'postMessageNotice(ctx, r.label, kind, callType, "number".equals(r.vis) ? from : null, null);' \
    || { echo "  FAIL  settle: the bound-line call does not pass a null simTag" >&2; bad=1; }

  # step 3: relabelUnbound filters on both extras, keeps tag and id, is silent, titles through relabel(lineFor(...)).
  ru=$(body "$sd" 'static void relabelUnbound(Context ctx, String simTag, String label, String vis) {') \
    || { echo "  FAIL  relabelUnbound not found exactly once" >&2; return 1; }
  has "$ru" 'if (simTag == null || simTag.isEmpty()) return;' && has "$ru" 'final Context gate = asGate(ctx);' \
    || { echo "  FAIL  relabelUnbound: no empty-tag guard, or not in user 0" >&2; bad=1; }
  has "$ru" '!TEL_CHANNEL.equals(sbn.getTag())' && has "$ru" '!"unbound".equals(ex.getString("nowhere_line", ""))' \
    || { echo "  FAIL  relabelUnbound: does not filter on TEL_CHANNEL and nowhere_line unbound" >&2; bad=1; }
  has "$ru" '!simTag.equals(ex.getString("nowhere_sim", ""))' \
    || { echo "  FAIL  relabelUnbound: does not filter on nowhere_sim -- a bind would re-title every unassigned SIM's notice" >&2; bad=1; }
  has "$ru" 'final String line = TelNoticeClear.lineFor(label, vis);' \
    && has "$ru" 'android.app.Notification.Builder.recoverBuilder(gate, sbn.getNotification())' \
    && has "$ru" '.setContentTitle(TelNoticeClear.relabel(title == null ? null : title.toString(), line))' \
    || { echo "  FAIL  relabelUnbound: the title does not go through relabel(lineFor(...)) on the recovered builder" >&2; bad=1; }
  has "$ru" '.setOnlyAlertOnce(true)' \
    || { echo "  FAIL  relabelUnbound: no setOnlyAlertOnce(true) -- the re-title could alert" >&2; bad=1; }
  has "$ru" 'nm.notify(sbn.getTag(), sbn.getId(), b.build());' && [ "$(printf '%s\n' "$ru" | grep -cF 'nm.notify(')" = 1 ] \
    || { echo "  FAIL  relabelUnbound: does not post under the same tag and id" >&2; bad=1; }
  has "$ru" 'gate.sendBroadcast(new Intent(ACTION_TEL_NOTICE).setPackage(gate.getPackageName()));' \
    || { echo "  FAIL  relabelUnbound: no ACTION_TEL_NOTICE broadcast -- the gate card would not redraw" >&2; bad=1; }
  if printf '%s\n' "$ru" | grep -cE 'Log\.|println|GateLog|putString|putInt' >/dev/null; then
    echo "  FAIL  relabelUnbound logs, or changes the extras" >&2; bad=1
  fi

  # step 4: the bind calls it only on OK, beside reapplyLiveTelVerdict.
  bs=$(body "$text" 'private View buildBindSimScreen(final SimInfo sim0) {') \
    || { echo "  FAIL  buildBindSimScreen not found exactly once" >&2; return 1; }
  [ "$(printf '%s\n' "$text" | grep -cF 'SmsDeliverReceiver.relabelUnbound(')" = 1 ] \
    && has "$bs" 'SmsDeliverReceiver.relabelUnbound(this, TelSub.simTag(iccid), sent[0], sent[1]);' \
    || { echo "  FAIL  the bind does not call relabelUnbound(this, TelSub.simTag(iccid), sent[0], sent[1]) once" >&2; bad=1; }
  prev=$(printf '%s\n' "$bs" | awk '{ l = $0; gsub(/^[ \t]+|[ \t]+$/, "", l) } index(l, "SmsDeliverReceiver.relabelUnbound(") { print p2 "|" p1 } l != "" { p2 = p1; p1 = l }')
  [ "$prev" = 'if ("OK".equals(result)) {|reapplyLiveTelVerdict();' ] \
    || { echo "  FAIL  the bind's relabelUnbound is not in the OK branch beside reapplyLiveTelVerdict" >&2; bad=1; }

  # step 5: cancelTelNotices matches through clearLabel.
  cn=$(body "$text" 'private void cancelTelNotices(java.util.Set<String> labels) {') \
    || { echo "  FAIL  cancelTelNotices not found exactly once" >&2; return 1; }
  has "$cn" '!labels.contains(TelNoticeClear.clearLabel(noticeLabel(sbn), "unbound".equals(sbn.getNotification().extras.getString("nowhere_line", "")), SmsDeliverReceiver.UNBOUND_LINE))' \
    && ! has "$cn" '!labels.contains(noticeLabel(sbn))' \
    || { echo "  FAIL  cancelTelNotices does not match through clearLabel -- a re-titled notice would clear at the bound profile's sign-in" >&2; bad=1; }
  [ "$bad" -eq 0 ]
}

# seal_check -> 0 when test-tel-seal.sh still pins cancelTelNotices unchanged.
seal_check() {
  local out n
  out=$(bash "$SEAL" 2>&1)
  n=$(printf '%s\n' "$out" | grep -cF 'ok    ChooserActivity.cancelTelNotices is the pinned block')
  [ "$n" -ge 1 ] || { echo "  FAIL  cancelTelNotices is not the pinned block:" >&2; printf '%s\n' "$out" | tail -8 >&2; return 1; }
}

echo "== $SUT"
suite "$SUT" || { echo "FAILED"; exit 1; }
source_check "$CHOOSER" "$SMS" || { echo "FAILED (source)"; exit 1; }
seal_check || { echo "FAILED (cancelTelNotices)"; exit 1; }
echo "source: ok"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED -- a mutant that does not compile proves nothing)"
mut() { # mut <label> <file> <perl-expr>   (TelNoticeClear.java: the cases must fail; ChooserActivity.java or
  # SmsDeliverReceiver.java: the source check must fail on the mutated copy, made under $W)
  local d c rc orig; d=$(mktemp -d -p "$W") || return 1; c="$d/$2"
  case "$2" in
    TelNoticeClear.java) orig="$SUT" ;;
    ChooserActivity.java) orig="$CHOOSER" ;;
    SmsDeliverReceiver.java) orig="$SMS" ;;
    *) echo "  ERROR     $1 -- no such target $2"; rm -rf "$d"; return 1 ;;
  esac
  cp "$orig" "$c"
  if ! perl -0pi -e "$3" "$c"; then echo "  ERROR     $1 -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  case "$2" in
    TelNoticeClear.java) suite "$c" >/dev/null 2>&1; rc=$? ;;
    ChooserActivity.java) source_check "$c" "$SMS" >/dev/null 2>&1; rc=$? ;;
    SmsDeliverReceiver.java) source_check "$CHOOSER" "$c" >/dev/null 2>&1; rc=$? ;;
  esac
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) echo "  convicted $1"; return 0 ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
}
fails=0
mut "M1 unboundLabels returns null when nothing decoded" TelNoticeClear.java 's/return out;/return out.isEmpty() ? null : out;/' || fails=$((fails+1))
mut "M2 labelOf returns the whole title" TelNoticeClear.java 's/return i >= 0 \? s\.substring\(i \+ 5\) : "";/return s;/' || fails=$((fails+1))
mut "M3 labelOf splits on the last separator" TelNoticeClear.java 's/s\.indexOf\("  -  "\)/s.lastIndexOf("  -  ")/' || fails=$((fails+1))
mut "M4 labelOf drops one character too many" TelNoticeClear.java 's/substring\(i \+ 5\)/substring(i + 6)/' || fails=$((fails+1))
mut "M5 unboundLabels starts at token 0" TelNoticeClear.java 's/int i = 1; i < t\.length/int i = 0; i < t.length/' || fails=$((fails+1))
mut "M6 an undecodable token throws out" TelNoticeClear.java 's/try \{\s*(out\.add\(.*?\);)\s*\} catch \(Throwable ignore\) \{\}/$1/s' || fails=$((fails+1))
mut "M7 noticeLabel keeps its own parse" ChooserActivity.java 's/return TelNoticeClear\.labelOf\(t\);/if (t == null) return ""; String s = t.toString(); int i = s.indexOf("  -  "); return i >= 0 ? s.substring(i + 5) : "";/' || fails=$((fails+1))
mut "M8 (NWP-20261128-18, task M2) kindOf drops the title fallback" TelNoticeClear.java 's/\n[^\n]*head\.(?:startsWith|contains)\([^\n]*//g' || fails=$((fails+1))
mut "M9 (NWP-20261128-18, task M6) kindOf reads nowhere_call incoming as call" TelNoticeClear.java 's/"incoming"\.equals\(c\)\) return "incoming";/"incoming".equals(c)) return "call";/' || fails=$((fails+1))
mut "M10 (NWP-20261128-18) kindOf reads the label too" TelNoticeClear.java 's/String head = i >= 0 \? t\.substring\(0, i\) : t;/String head = t;/' || fails=$((fails+1))
# NWP-20270102-25
mut "R1 lineFor shows a Private label" TelNoticeClear.java 's/ \|\| "private"\.equals\(vis\)//' || fails=$((fails+1))
mut "R2 relabel keeps the old line" TelNoticeClear.java 's/return line == null \|\| line\.isEmpty\(\) \? head : head \+ "  -  " \+ line;/return t;/' || fails=$((fails+1))
mut "R3 clearLabel ignores the mark" TelNoticeClear.java 's/return unboundMark \? unboundLine : label;/return label;/' || fails=$((fails+1))
mut "R4 relabelUnbound without the nowhere_sim match" SmsDeliverReceiver.java 's/ \|\| !simTag\.equals\(ex\.getString\("nowhere_sim", ""\)\)//' || fails=$((fails+1))
mut "R5 the bind relabels on any result" ChooserActivity.java 's/(\n[ ]*)(SmsDeliverReceiver\.relabelUnbound\([^\n]*)(\n[ ]*\})/$3$1$2/' || fails=$((fails+1))
mut "R6 setOnlyAlertOnce dropped" SmsDeliverReceiver.java 's/\n[ ]*\.setOnlyAlertOnce\(true\)//' || fails=$((fails+1))
mut "R7 cancelTelNotices back to noticeLabel alone" ChooserActivity.java 's/TelNoticeClear\.clearLabel\(noticeLabel\(sbn\), "unbound"\.equals\(sbn\.getNotification\(\)\.extras\.getString\("nowhere_line", ""\)\), SmsDeliverReceiver\.UNBOUND_LINE\)/noticeLabel(sbn)/' || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
