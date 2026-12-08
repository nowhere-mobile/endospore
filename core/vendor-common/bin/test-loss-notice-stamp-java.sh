#!/usr/bin/env bash
# test-loss-notice-stamp-java.sh [--mutate] -- the gate's "may not have been saved" notice: when it was posted, and a
# Dismiss that removes exactly the loss notices the banner listed (NWP-20261211-18).
#
# WHY THIS IS COMMITTED. Chester, frankel 0.5.58, 2026-11-20: "i cant swipe it away". The loss notice is the arrival's
# only trace, so no label-based clear removes it (docs/product-decisions.md, 2026-09-30), and the gate banner had no
# dismiss and no time: a notice posted two days before read as new. LossNoticeStamp (pure, java.util / java.text) holds
# the time line and the keys a Dismiss removes; it is compiled here with its cases (T1-T4). StoreGate is compiled with
# its cases, for DEST_LOSS. SOURCE checks over ChooserActivity (P1-P6, comments stripped) pin the wiring a javac run
# cannot reach:
#   P1 telNotices appends sbn.getPostTime() and sbn.getKey() as fields 6 and 7;
#   P2 dismissLossNotices cancels only a TEL_CHANNEL notice whose key it was given AND that still carries a
#      nowhere_class, and never calls cancelTelNotices;
#   P3 cancelTelNotices keeps its loss-notice skip;
#   P4 every branch that hides the banner hides the Dismiss, and the card's loss row goes through bannerText;
#   P5 the one new log line is the count line;
#   P6 the Dismiss opens the owner verify (DEST_LOSS) when a device passphrase is set and dismisses directly only in
#      its else arm; DEST_LOSS dismisses only inside the verify's r == 0 arm.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
# --mutate re-runs it against broken copies: each must be CONVICTED by the assertion it names; the control must SURVIVE.
#
#   bash test-loss-notice-stamp-java.sh            # the cases and the source checks
#   bash test-loss-notice-stamp-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
CASES="$root/core/chooser/tests/loss-notice-stamp/LossNoticeStampCases.java"
GCASES="$root/core/chooser/tests/store-gate/StoreGateCases.java"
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
"$JAVAC" -J-Djava.io.tmpdir="$W" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
[ -f "$CASES" ] || { echo "FAIL: missing $CASES" >&2; exit 2; }
[ -f "$GCASES" ] || { echo "FAIL: missing $GCASES" >&2; exit 2; }

# body <file> <signature> -> from the line holding the signature to the first line that is exactly "    }".
body() { awk -v sig="$2" 'index($0, sig) { on = 1 } on { print } on && /^    }$/ { exit }' "$1"; }
# strip -> stdin without comment lines and without trailing "// ..." comments (that hold no quote).
strip() { sed -E -e '/^[[:space:]]*(\/\/|\*|\/\*)/d' -e 's#[[:space:]]+//[^"]*$##'; }
# count <text> <fixed string> -> the number of lines holding it.
count() { printf '%s\n' "$1" | S="$2" awk 'index($0, ENVIRON["S"]) { n++ } END { print n + 0 }'; }
# line <text> <exact line, leading blanks ignored> -> its first line number, or 0.
line() { printf '%s\n' "$1" | S="$2" awk '{ t = $0; sub(/^[ \t]+/, "", t) } t == ENVIRON["S"] { print NR; f = 1; exit } END { if (!f) print 0 }'; }
# lines <text> <exact line> -> how many lines are exactly it, leading blanks ignored.
lines() { printf '%s\n' "$1" | S="$2" awk '{ t = $0; sub(/^[ \t]+/, "", t) } t == ENVIRON["S"] { n++ } END { print n + 0 }'; }

# source_checks <dir with ChooserActivity.java> -> 0 when every check holds; each failure names its P<n>.
source_checks() {
  local f="$1/ChooserActivity.java" bad=0 all tn dis can ref reb ren bind ver r0 l_tel l_key l_cls l_can l_ex l_skip l_canc
  local l_if l_else n
  [ -f "$f" ] || { echo "  FAIL  P0: ChooserActivity.java missing" >&2; return 1; }
  all=$(strip < "$f")
  tn=$(body "$f" 'private java.util.List<String[]> telNotices(java.util.Set<String> skip) {' | strip)
  dis=$(body "$f" 'private void dismissLossNotices(java.util.Set<String> keys) {' | strip)
  can=$(body "$f" 'private void cancelTelNotices(java.util.Set<String> labels) {' | strip)
  ref=$(body "$f" 'private void refreshNoticeBanner() {' | strip)
  reb=$(body "$f" 'private void rebuildNoticeBanner(java.util.Set<String> gone) {' | strip)
  ren=$(body "$f" 'private void renderNoticeCard(GateNoticeCard.Card card, long now) {' | strip)
  bind=$(body "$f" 'private void bindLossDismiss(final java.util.Set<String> keys) {' | strip)
  ver=$(body "$f" 'private View buildOwnerVerifyScreen(final int dest) {' | strip)
  r0=$(printf '%s\n' "$ver" | awk '/^                    if \(r == 0\) \{$/ { on = 1 } on { print } on && /^                    }$/ { exit }')
  local -a need=(tn dis can ref reb ren bind ver r0)
  local v
  for v in "${need[@]}"; do [ -n "${!v}" ] || { echo "  FAIL  P0: the $v body was not found" >&2; bad=1; }; done
  [ "$bad" -eq 0 ] || return 1

  # P1: fields 6 and 7.
  [ "$(lines "$tn" 'String.valueOf(unbound), String.valueOf(sbn.getPostTime()), sbn.getKey()});')" -eq 1 ] \
    || { echo "  FAIL  P1: telNotices does not append sbn.getPostTime() and sbn.getKey() as fields 6 and 7" >&2; bad=1; }

  # P2: the dismiss cancels only a listed key that is still a loss notice, on the telephony channel.
  l_tel=$(line "$dis" 'if (!SmsDeliverReceiver.TEL_CHANNEL.equals(sbn.getNotification().getChannelId())) continue;')
  l_key=$(line "$dis" 'if (!keys.contains(sbn.getKey())) continue;')
  l_ex=$(line "$dis" 'android.os.Bundle ex = sbn.getNotification().extras;')
  l_cls=$(line "$dis" 'if (ex == null || ex.getString("nowhere_class", "").isEmpty()) continue;')
  l_can=$(line "$dis" 'nm.cancel(sbn.getTag(), sbn.getId());')
  [ "$l_tel" -gt 0 ] && [ "$l_key" -gt 0 ] && [ "$l_ex" -gt 0 ] && [ "$l_cls" -gt "$l_ex" ] && [ "$l_can" -gt 0 ] \
    && [ "$l_tel" -lt "$l_can" ] && [ "$l_key" -lt "$l_can" ] && [ "$l_cls" -lt "$l_can" ] \
    && [ "$(count "$dis" 'nm.cancel(')" -eq 1 ] \
    || { echo "  FAIL  P2: dismissLossNotices does not require the channel, keys.contains(sbn.getKey()) and a non-empty nowhere_class before nm.cancel" >&2; bad=1; }
  [ "$(count "$dis" 'cancelTelNotices(')" -eq 0 ] \
    || { echo "  FAIL  P2: dismissLossNotices calls cancelTelNotices" >&2; bad=1; }

  # P3: the label-based clear still spares every loss notice.
  l_skip=$(line "$can" 'if (!sbn.getNotification().extras.getString("nowhere_class", "").isEmpty()) continue;')
  l_canc=$(line "$can" 'nm.cancel(sbn.getTag(), sbn.getId());')
  [ "$l_skip" -gt 0 ] && [ "$l_canc" -gt "$l_skip" ] \
    || { echo "  FAIL  P3: cancelTelNotices lost its loss-notice skip before nm.cancel" >&2; bad=1; }

  # P4: the Dismiss hides with the banner; the loss text goes through bannerText.
  # NWP-20261220-24 changed three pins here, deliberately, to the "While you were away" card's form: the no-summary
  # GONE pair is now the no-notices pair (card.count == 0); the one noticeBanner.setText(bannerText(summary, ...)) is
  # now renderNoticeCard(card, ...) in the refresh and in the rebuild, and bannerText is applied to the loss row only,
  # with that row's own entries; and no noticeBanner.setText( is left anywhere.
  [ "$(lines "$ref" 'if (coverShown || sOwnerSession) { noticeBanner.setVisibility(View.GONE); lossDismiss.setVisibility(View.GONE); return; }')" -eq 1 ] \
    || { echo "  FAIL  P4: refreshNoticeBanner's cover/owner-session branch does not hide the Dismiss" >&2; bad=1; }
  [ "$(lines "$ref" 'if (card.count == 0) { noticeBanner.setVisibility(View.GONE); lossDismiss.setVisibility(View.GONE); return; }')" -eq 1 ] \
    || { echo "  FAIL  P4: refreshNoticeBanner's no-notices branch does not hide the Dismiss" >&2; bad=1; }
  # every line that hides the banner hides the Dismiss too, except where the gate layout creates the banner hidden
  n=$(printf '%s\n' "$all" | awk '{ t = $0; sub(/^[ \t]+/, "", t) } t != "noticeBanner.setVisibility(View.GONE);" && index(t, "noticeBanner.setVisibility(View.GONE)") && !index(t, "lossDismiss.setVisibility(View.GONE)") { n++ } END { print n + 0 }')
  [ "$n" -eq 0 ] && [ "$(lines "$all" 'noticeBanner.setVisibility(View.GONE);')" -eq 1 ] && [ "$(lines "$all" 'lossDismiss.setVisibility(View.GONE);')" -eq 1 ] \
    || { echo "  FAIL  P4: $n line(s) hide the banner but not the Dismiss" >&2; bad=1; }
  [ "$(lines "$ref" 'renderNoticeCard(card, System.currentTimeMillis());')" -eq 1 ] \
    && [ "$(lines "$ren" 't.setText(GateNoticeCard.LOSS.equals(r.kind) ? LossNoticeStamp.bannerText(r.text, r.entries, now, java.util.TimeZone.getDefault(), java.util.Locale.getDefault(), is24h) : r.text);')" -eq 1 ] \
    && [ "$(count "$ren" 'LossNoticeStamp.')" -eq 1 ] && [ "$(count "$all" 'noticeBanner.setText(')" -eq 0 ] \
    || { echo "  FAIL  P4: refreshNoticeBanner does not draw the card with the loss row's text through LossNoticeStamp.bannerText" >&2; bad=1; }
  [ "$(lines "$ref" 'bindLossDismiss(LossNoticeStamp.dismissKeys(notices));')" -eq 1 ] \
    || { echo "  FAIL  P4: refreshNoticeBanner does not bind the Dismiss to the keys it shows" >&2; bad=1; }
  [ "$(lines "$reb" 'renderNoticeCard(card, now);')" -eq 1 ] \
    && [ "$(lines "$reb" 'final GateNoticeCard.Card card = GateNoticeCard.rows(left);')" -eq 1 ] && [ "$(lines "$reb" 'bindLossDismiss(keys);')" -eq 1 ] \
    && [ "$(lines "$reb" 'final java.util.List<String[]> left = telNotices(gone);')" -eq 1 ] \
    || { echo "  FAIL  P4: the rebuild after a cancel does not read telNotices(gone) and go through bannerText and bindLossDismiss" >&2; bad=1; }
  [ "$(lines "$can" 'rebuildNoticeBanner(gone);')" -eq 1 ] && [ "$(lines "$dis" 'rebuildNoticeBanner(gone);')" -eq 1 ] \
    || { echo "  FAIL  P4: cancelTelNotices and dismissLossNotices do not both rebuild through rebuildNoticeBanner(gone)" >&2; bad=1; }
  [ "$(lines "$bind" 'if (keys == null || keys.isEmpty()) { lossDismiss.setOnClickListener(null); lossDismiss.setVisibility(View.GONE); return; }')" -eq 1 ] \
    && [ "$(count "$bind" 'lossDismiss.setVisibility(View.VISIBLE);')" -eq 1 ] && [ "$(count "$all" 'lossDismiss.setVisibility(View.VISIBLE)')" -eq 1 ] \
    || { echo "  FAIL  P4: the Dismiss is shown other than by bindLossDismiss with a non-empty key set" >&2; bad=1; }

  # P5: one new log line, counts only.
  [ "$(count "$all" 'NWP-20261211-18)")')" -eq 1 ] \
    && [ "$(lines "$dis" 'android.util.Log.i("NowhereChooser", "gate: loss notices dismissed n=" + k + " (NWP-20261211-18)");')" -eq 1 ] \
    && [ "$(lines "$dis" 'final int k = gone.size();')" -eq 1 ] \
    && [ "$(count "$dis$bind$reb" 'Log.')" -eq 1 ] \
    || { echo "  FAIL  P5: the new log line is not exactly the count line" >&2; bad=1; }

  # P6: the Dismiss is the owner's act.
  l_if=$(line "$bind" 'if (ownerSecretSet()) { pendingLossKeys = keys; setContentView(buildOwnerVerifyScreen(StoreGate.DEST_LOSS)); }')
  l_else=$(line "$bind" 'else new Thread(() -> dismissLossNotices(keys)).start();')
  [ "$l_if" -gt 0 ] && [ "$l_else" -eq $((l_if + 1)) ] && [ "$(count "$bind" 'dismissLossNotices(')" -eq 1 ] \
    || { echo "  FAIL  P6: the Dismiss does not open buildOwnerVerifyScreen(StoreGate.DEST_LOSS) under ownerSecretSet() and dismiss directly only in its else arm" >&2; bad=1; }
  [ "$(lines "$r0" 'else if (dest == StoreGate.DEST_LOSS) {')" -eq 1 ] \
    && [ "$(lines "$r0" 'final java.util.Set<String> k = pendingLossKeys; pendingLossKeys = null; setContentView(gateView);')" -eq 1 ] \
    && [ "$(lines "$r0" 'if (k != null) new Thread(() -> dismissLossNotices(k)).start();')" -eq 1 ] \
    && [ "$(count "$ver" 'dismissLossNotices(')" -eq 1 ] && [ "$(count "$ver" 'pendingLossKeys')" -eq 1 ] \
    || { echo "  FAIL  P6: DEST_LOSS does not dismiss inside the verify's r == 0 arm only" >&2; bad=1; }
  [ "$(count "$all" 'dismissLossNotices(')" -eq 3 ] && [ "$(count "$all" 'pendingLossKeys = keys;')" -eq 1 ] \
    && [ "$(count "$all" 'buildOwnerVerifyScreen(StoreGate.DEST_LOSS)')" -eq 1 ] \
    || { echo "  FAIL  P6: dismissLossNotices or the DEST_LOSS verify is reached from somewhere else" >&2; bad=1; }
  [ "$(lines "$ver" ': dest == StoreGate.DEST_LOSS ? LossNoticeStamp.VERIFY_SUB')" -eq 1 ] \
    || { echo "  FAIL  P6: the DEST_LOSS verify does not say what it is for (LossNoticeStamp.VERIFY_SUB)" >&2; bad=1; }
  [ "$bad" -eq 0 ]
}

# run_cases <dir> <class> <cases file> <sources...> -> 0 pass, 1 a case failed, 3 did not compile.
run_cases() {
  local dir="$1" cls="$2" cases="$3" d rc s; shift 3
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  for s in "$@"; do
    [ -f "$dir/$s" ] || { echo "  FAIL  $s does not exist" >&2; rm -rf "$d"; return 1; }
    cp "$dir/$s" "$d/src/com/nowhere/chooser/$s"
  done
  cp "$cases" "$d/src/com/nowhere/chooser/$cls.java"
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then rm -rf "$d"; return 3; fi
  "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" "com.nowhere.chooser.$cls" 2>&1; rc=$?
  rm -rf "$d"
  [ "$rc" -eq 0 ] || return 1
}

# suite <dir> -> 0 pass, 1 a case or check failed, 3 did not compile.
suite() {
  local dir="$1" rc bad=0
  run_cases "$dir" LossNoticeStampCases "$CASES" LossNoticeStamp.java; rc=$?
  [ "$rc" -eq 3 ] && return 3; [ "$rc" -eq 0 ] || bad=1
  run_cases "$dir" StoreGateCases "$GCASES" StoreGate.java; rc=$?
  [ "$rc" -eq 3 ] && return 3; [ "$rc" -eq 0 ] || bad=1
  source_checks "$dir" || bad=1
  [ "$bad" -eq 0 ]
}

echo "== $SRC"
suite "$SRC" || { echo "FAILED"; exit 1; }
echo "source: ok"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by the assertion it names -- inert or uncompilable proves nothing)"
# mutate <assertion text the failure must show> <label> <file> <perl expr>
mutate() {
  local want="$1" label="$2" file="$3" expr="$4" d out rc
  d=$(mktemp -d -p "$W") || return 1
  cp "$SRC"/*.java "$d/"
  if ! perl -0pi -e "$expr" "$d/$file"; then echo "  ERROR     $label -- perl failed"; rm -rf "$d"; return 1; fi
  if cmp -s "$SRC/$file" "$d/$file"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  out=$(suite "$d" 2>&1); rc=$?
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $label"; return 1 ;;
    1) case "$out" in
         *"$want"*) echo "  convicted $label (by $want)"; return 0 ;;
         *) echo "  WRONG     $label -- failed, but not on $want"; printf '%s\n' "$out" | grep -F 'FAIL' | sed 's/^/            /'; return 1 ;;
       esac ;;
    *) echo "  BROKEN    $label -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
}
# control <label> <file> <perl expr> -> a harmless change that must SURVIVE.
control() {
  local label="$1" file="$2" expr="$3" d rc
  d=$(mktemp -d -p "$W") || return 1
  cp "$SRC"/*.java "$d/"
  perl -0pi -e "$expr" "$d/$file" || { echo "  ERROR     $label -- perl failed"; rm -rf "$d"; return 1; }
  if cmp -s "$SRC/$file" "$d/$file"; then echo "  INERT     $label -- the control changed nothing"; rm -rf "$d"; return 1; fi
  suite "$d" >/dev/null 2>&1; rc=$?
  rm -rf "$d"
  if [ "$rc" -eq 0 ]; then echo "  survived  $label (control)"; return 0; fi
  echo "  KILLED    $label -- the control must survive (rc=$rc)"; return 1
}
fails=0
C=ChooserActivity.java; L=LossNoticeStamp.java; G=StoreGate.java
mutate "FAIL  P2:" "M1 the class check dropped" $C 's/\n *if \(ex == null \|\| ex\.getString\("nowhere_class", ""\)\.isEmpty\(\)\) continue;[^\n]*//' || fails=$((fails+1))
mutate "FAIL  P2:" "M2 the key check dropped" $C 's/\n *if \(!keys\.contains\(sbn\.getKey\(\)\)\) continue;[^\n]*//' || fails=$((fails+1))
mutate "FAIL  T2:" "M3 stampLine takes the oldest" $L 's/if \(!any \|\| t > newest\) newest = t;/if (!any || t < newest) newest = t;/' || fails=$((fails+1))
mutate "FAIL  T1:" "M4 yesterday as now minus 24 h" $L 's/else if \(sameDay\(p, y\)\) day = YESTERDAY;/else if (nowMs - postedMs < 86_400_000L) day = YESTERDAY;/' || fails=$((fails+1))
mutate "FAIL  P4:" "M5 lossDismiss left VISIBLE in the owner-session branch" $C 's/if \(coverShown \|\| sOwnerSession\) \{ noticeBanner\.setVisibility\(View\.GONE\); lossDismiss\.setVisibility\(View\.GONE\); return; \}/if (coverShown || sOwnerSession) { noticeBanner.setVisibility(View.GONE); return; }/' || fails=$((fails+1))
mutate "FAIL  P3:" "M6 cancelTelNotices's loss skip removed" $C 's/\n *if \(!sbn\.getNotification\(\)\.extras\.getString\("nowhere_class", ""\)\.isEmpty\(\)\) continue;[^\n]*//' || fails=$((fails+1))
mutate "FAIL  P1:" "M7a field 7 holds the label (telNotices)" $C 's/String\.valueOf\(sbn\.getPostTime\(\)\), sbn\.getKey\(\)\}\);/String.valueOf(sbn.getPostTime()), noticeLabel(sbn)});/' || fails=$((fails+1))
mutate "FAIL  T3:" "M7b dismissKeys takes the label (field 0)" $L 's/if \(n\[7\] != null && !n\[7\]\.isEmpty\(\)\) out\.add\(n\[7\]\);/if (n[0] != null \&\& !n[0].isEmpty()) out.add(n[0]);/' || fails=$((fails+1))
mutate "FAIL  P6:" "M8 the click dismisses directly although an owner secret is set" $C 's/if \(ownerSecretSet\(\)\) \{ pendingLossKeys = keys; setContentView\(buildOwnerVerifyScreen\(StoreGate\.DEST_LOSS\)\); \}\n *else new Thread/new Thread/' || fails=$((fails+1))
mutate "FAIL keepsOwnerPass(DEST_LOSS)" "M9 keepsOwnerPass(DEST_LOSS) true" $G 's/return dest == DEST_MENU \|\| dest == DEST_INBOX;/return dest == DEST_MENU || dest == DEST_INBOX || dest == DEST_LOSS;/' || fails=$((fails+1))
mutate "FAIL  P4:" "M10 the loss row loses its time line" $C 's/t\.setText\(GateNoticeCard\.LOSS\.equals\(r\.kind\) \? LossNoticeStamp\.bannerText\(r\.text, r\.entries, now, java\.util\.TimeZone\.getDefault\(\), java\.util\.Locale\.getDefault\(\), is24h\) : r\.text\);/t.setText(r.text);/' || fails=$((fails+1))
mutate "FAIL  P4:" "M11 the no-notices branch leaves the Dismiss up" $C 's/if \(card\.count == 0\) \{ noticeBanner\.setVisibility\(View\.GONE\); lossDismiss\.setVisibility\(View\.GONE\); return; \}/if (card.count == 0) { noticeBanner.setVisibility(View.GONE); return; }/' || fails=$((fails+1))
control "C1 dismissKeys sizes its set" $L 's/LinkedHashSet<String> out = new LinkedHashSet<>\(\);/LinkedHashSet<String> out = new LinkedHashSet<>(8);/' || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
