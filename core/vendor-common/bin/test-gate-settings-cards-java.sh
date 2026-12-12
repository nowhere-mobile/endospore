#!/usr/bin/env bash
# test-gate-settings-cards-java.sh [--mutate] -- Gate settings in two cards, the B3 frame S1 (NWP-20261211-15;
# docs/product-decisions.md 2026-11-20: "Gate settings (the gear): a large title, 'This phone, for everyone who signs
# in', and two cards: Connection ... and Software update ... The controls and their behaviour are today's.").
#
# Cases (core/chooser/tests/gate-settings-cards, under javac): GateWifiName.label, the thirteen B3 roles of GatePalette
# in both looks, and 4.5:1 for secondary, subtle and glyph on the LIGHT bg and fieldBg.
# Pins (buildSettingsScreen, comments stripped): the title and subtitle once; the order Wi-Fi row < the SOFTWARE
# UPDATE label < swMsg < check < install < autoSw < timeRow < About; the Wi-Fi row alone in connCard (NWP-20261225-14:
# Airplane mode is a tile in the gate's shade, docs/product-decisions.md 2026-12-03), swMsg..timeRow in swCard (by the
# addView chain, not by the text order); the name read (readConnectedSsid, NWP-20261225-14) inside the named Thread,
# through getConfiguredNetworks by the connected id, never getSSID, a RuntimeException leaving null and nothing logged,
# posted only while the screen is attached; the bottom Back opens gateView, after About, and there is no gsTopBack
# (docs/product-decisions.md 2026-12-08); the tick
# starts GONE, is hidden before every busy/error line on swMsg, and shows only for NONE outside a held verdict.
# Every divider is gsDividerLp, a fixed 1dp (an empty View at WRAP measures 0 inside the ScrollView).
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
# GSC_SRC=<dir> points the suite at another copy of core/chooser/src/com/nowhere/chooser (the origin/main baseline).
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRCDIR="${GSC_SRC:-$root/core/chooser/src/com/nowhere/chooser}"
ACT="$SRCDIR/ChooserActivity.java"
PAL="$SRCDIR/GatePalette.java"
WN="$SRCDIR/GateWifiName.java"
CASES="$root/core/chooser/tests/gate-settings-cards/GateSettingsCardsCases.java"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip." >&2
  exit 2
fi
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
command -v perl >/dev/null 2>&1 || { echo "FAIL: this suite needs perl" >&2; exit 2; }

# body <file> <signature-substring> -> the member from its signature line to the brace that closes it
body() {
  awk -v sig="$2" '
    !on && index($0, sig) { on=1; depth=0 }
    on { print; n=gsub(/\{/,"{"); c=gsub(/\}/,"}"); depth+=n-c; if (depth==0 && n+c>0) exit }
  ' "$1"
}

# nocomment <text> -> the text without its // comment lines, its /* */ lines and its trailing " // " comments
nocomment() {
  printf '%s\n' "$1" | awk '
    { s=$0; sub(/^[ \t]+/, "", s) }
    s ~ /^(\/\/|\*|\/\*)/ { next }
    { i=index($0, " // "); if (i) $0=substr($0, 1, i-1); print }'
}

# count <text> <fixed-string> -> the number of lines holding the string
count() {
  local n
  n=$(printf '%s\n' "$1" | grep -cF -e "$2" || true)
  echo "${n:-0}"
}

# first <text> <fixed-string> -> the first line number holding the string, 0 when none
first() {
  local n
  n=$(printf '%s\n' "$1" | grep -nF -e "$2" | head -1 | cut -d: -f1)
  echo "${n:-0}"
}

# card <text> <child-regex> -> the first of connCard, swCard, aboutCard, cards or ll the child hangs under, by its
# addView chain ("X.addView(child" or "X.addView(gsSomething(..., child, ...)"); "none" when there is no chain.
card() {
  printf '%s\n' "$1" | C="$2" perl -0ne '
    my $b = $_; my $v = $ENV{C};
    for my $i (1 .. 8) {
      my $p;
      if ($b =~ /(\w+)\.addView\(\s*$v/) { $p = $1 }
      elsif ($b =~ /(\w+)\.addView\(gs\w+\([^;]*?\b$v\b/s) { $p = $1 }
      else { print "none"; exit }
      if ($p =~ /^(connCard|swCard|aboutCard|cards|ll)$/) { print $p; exit }
      $v = quotemeta($p) . q{\b};
    }
    print "none";'
}

# cases <dir holding GateWifiName.java and GatePalette.java> -> 0 pass, 1 a case failed, 3 no compile
cases() {
  local d
  d=$(mktemp -d -p "$W")
  cp "$CASES" "$d/" || return 3
  cp "$1/GatePalette.java" "$d/" 2>/dev/null || return 3
  cp "$1/GateWifiName.java" "$d/" 2>/dev/null || { echo "--- FAIL GateWifiName.java does not exist" >&2; return 3; }
  "$JAVAC" -encoding UTF-8 -J-Djava.io.tmpdir="$W" -d "$d" "$d"/*.java >&2 || return 3
  "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d" com.nowhere.chooser.GateSettingsCardsCases >&2 || return 1
}

fail() { echo "--- FAIL $1" >&2; bad=1; }

# pins <ChooserActivity.java> -> 0 when every pin holds, 1 otherwise, 2 the method is missing
pins() {
  local f="$1" b raw bad=0 lw lr ll ls lc li la lt lab k x prev n wt cf sv rs bk
  raw=$(body "$f" 'private View buildSettingsScreen() {')
  [ -n "$raw" ] || { echo "--- FAIL buildSettingsScreen not found" >&2; return 2; }
  b=$(nocomment "$raw")

  # TitleOnce, SubtitleOnce
  [ "$(count "$b" 't.setText("Settings");')" = 1 ] || fail "TitleOnce: the title \"Settings\" is not set once"
  [ "$(count "$b" '"This phone, for everyone who signs in"')" = 1 ] || fail "SubtitleOnce: the subtitle is not set once"
  [ "$(count "$b" 'Device configuration')" = 0 ] || fail "SubtitleOnce: \"Device configuration\" is still there"
  [ "$(count "$b" 'GateFonts.heading(this, 300)')" -ge 1 ] || fail "TitleOnce: the title is not in the light heading face"

  # CardOrder: Wi-Fi row < SOFTWARE UPDATE label < swMsg < check < install < autoSw < timeRow < About
  prev=0
  for k in 'gsRow(R.drawable.ic_gate_wifi, ACCENT, "Wi-Fi", wifiSub,' 'gsLabel("Software update")' \
           'addView(swMsg,' 'addView(check,' 'addView(install,' 'addView(autoSw,' 'addView(timeRow,' \
           'gsRow(0, 0, AboutFacts.TITLE, gsSub("Verified boot, bootloader lock, build and patch level"),'; do
    n=$(count "$b" "$k")
    [ "$n" = 1 ] || { fail "CardOrder: $n lines hold <$k>, want 1"; continue; }
    x=$(first "$b" "$k")
    [ "$x" -gt "$prev" ] || fail "CardOrder: <$k> (line $x) is not after the item before it (line $prev)"
    prev=$x
  done
  [ "$(count "$b" 'gsLabel("Connection")')" = 1 ] || fail "CardOrder: the CONNECTION label is not there once"

  # CardMembership: the Wi-Fi row alone in card 1 (NWP-20261225-14), swMsg..timeRow in card 2, About in its own card
  [ "$(card "$b" 'gsRow\(R\.drawable\.ic_gate_wifi')" = connCard ] || fail "CardMembership: the Wi-Fi row is not in connCard"
  [ "$(count "$b" 'connCard.addView(')" = 1 ] || fail "CardMembership: connCard holds $(count "$b" 'connCard.addView(') children, want the Wi-Fi row alone"
  [ "$(count "$b" 'apSw')" = 0 ] && [ "$(count "$b" 'GateAirplane')" = 0 ] || fail "CardMembership: gate Settings still holds the Airplane mode row"
  for k in swMsg swCurrent check install autoSw timeRow otaBar otaBelow; do
    [ "$(card "$b" "$k\\b")" = swCard ] || fail "CardMembership: $k is not in swCard"
  done
  [ "$(card "$b" 'gsRow\(0, 0, AboutFacts\.TITLE')" = aboutCard ] || fail "CardMembership: About is not in aboutCard"
  [ "$(count "$b" 'final LinearLayout connCard = gsCard();')" = 1 ] && [ "$(count "$b" 'final LinearLayout swCard = gsCard();')" = 1 ] \
    || fail "CardMembership: connCard and swCard are not one gsCard() each"
  la=$(first "$b" 'gsRow(0, 0, AboutFacts.TITLE'); [ "$la" -gt 0 ] || la=1
  [ "$(printf '%s\n' "$b" | sed -n "${la},$((la + 1))p" | grep -cF 'v -> setContentView(buildAboutScreen())')" = 1 ] \
    || fail "AboutKept: the About row does not open buildAboutScreen"

  # WifiNameThread: the read (readConnectedSsid, NWP-20261225-14) in the named Thread, getConfiguredNetworks by the
  # connected id, never getSSID
  wt=$(printf '%s\n' "$b" | awk '/new Thread\(\(\) -> \{/ { buf=""; on=1 } on { buf = buf $0 "\n" } on && /"nowhere-gate-wifiname"\)\.start\(\);/ { printf "%s", buf; exit }')
  [ -n "$wt" ] || fail "WifiNameThread: no new Thread named nowhere-gate-wifiname"
  case "$wt" in *'GateWifiName.label(readConnectedSsid())'*) ;; *) fail "WifiNameThread: the thread does not read the name through readConnectedSsid" ;; esac
  [ "$(count "$b" 'readConnectedSsid(')" = 1 ] || fail "WifiNameThread: buildSettingsScreen calls readConnectedSsid outside its thread"
  rs=$(nocomment "$(body "$f" 'private String readConnectedSsid() {')")
  [ -n "$rs" ] || fail "WifiNameThread: no readConnectedSsid"
  case "$rs" in *'getConnectionInfo()'*'getNetworkId()'*'getConfiguredNetworks()'*'c.networkId == netId'*'raw = c.SSID;'*) ;;
    *) fail "WifiNameThread: readConnectedSsid does not read the SSID of the connected id from getConfiguredNetworks" ;; esac
  case "$rs" in *'} catch (RuntimeException e) {'*'raw = null;'*'return raw;'*) ;; *) fail "WifiNameThread: a RuntimeException does not leave null" ;; esac
  case "$rs" in *'Log.'*|*getSSID*) fail "WifiNameThread: readConnectedSsid logs or calls getSSID" ;; esac
  case "$wt" in *'runOnUiThread(() -> { if (sv.isAttachedToWindow()) wifiSub.setText(name); });'*) ;;
    *) fail "WifiNameThread: the name is not posted only while the screen is attached" ;; esac
  case "$wt" in *'Log.'*) fail "WifiNameThread: the thread logs" ;; esac
  [ "$(count "$b" 'getSSID')" = 0 ] || fail "WifiNameThread: buildSettingsScreen calls getSSID"
  [ "$(count "$b" 'getConfiguredNetworks')" = 0 ] || fail "WifiNameThread: buildSettingsScreen reads getConfiguredNetworks itself"
  [ "$(count "$b" 'final TextView wifiSub = gsSub(GateWifiName.FALLBACK);')" = 1 ] || fail "WifiNameThread: the row does not start at FALLBACK"
  [ "$(count "$b" 'final android.widget.ScrollView sv = new android.widget.ScrollView(this);')" = 1 ] \
    && [ "$(first "$b" 'final android.widget.ScrollView sv')" -lt "$(first "$b" '"nowhere-gate-wifiname"')" ] \
    || fail "WifiNameThread: sv is not declared before the thread"

  # DividerOneDp: every divider is a fixed 1dp line (gsDividerLp), never WRAP: an empty View at WRAP measures 0
  n=$(count "$b" 'addView(gsDivider(),')
  [ "$n" -ge 1 ] || fail "DividerOneDp: $n dividers, want the Software update one (Connection holds one row, NWP-20261225-14)"
  x=$(printf '%s\n' "$b" | grep -F 'addView(gsDivider(),' | grep -cvE 'addView\(gsDivider\(\), (gsDividerLp\(\)|adl)\);' || true)
  [ "$x" = 0 ] || fail "DividerOneDp: $x divider(s) not laid out by gsDividerLp"
  [ "$(count "$b" 'LinearLayout.LayoutParams adl = gsDividerLp();')" = 1 ] && [ "$(count "$b" 'adl.topMargin = dp(14);')" = 1 ] \
    || fail "DividerOneDp: the Software update divider is not gsDividerLp with a 14dp top margin"
  lr=$(body "$f" 'private LinearLayout.LayoutParams gsDividerLp() {')
  [ "$(count "$lr" 'return new LinearLayout.LayoutParams(MATCH, dp(1));')" = 1 ] || fail "DividerOneDp: gsDividerLp is not MATCH by dp(1)"

  # BottomBackGate: the bottom Back returns to the gate, below About (docs/product-decisions.md 2026-12-08)
  bk='        ll.addView(ownerBack("Back", v -> setContentView(gateView)), new LinearLayout.LayoutParams(MATCH, WRAP));'
  n=$(printf '%s\n' "$b" | grep -cxF -e "$bk" || true)
  if [ "${n:-0}" != 1 ]; then
    fail "BottomBackGate: $n lines hold the bottom Back to gateView, want 1"
  else
    x=$(printf '%s\n' "$b" | grep -nxF -e "$bk" | head -1 | cut -d: -f1)
    la=$(first "$b" 'gsRow(0, 0, AboutFacts.TITLE')
    [ "$la" -gt 0 ] && [ "$x" -gt "$la" ] || fail "BottomBackGate: the bottom Back (line $x) is not after the About row (line $la)"
  fi
  [ "$(count "$b" 'buildOwnerMenu')" = 0 ] || fail "BottomBackGate: Gate settings names buildOwnerMenu"

  # NoTopBack: gsTopBack is deleted with its one caller, and Settings draws no back arrow
  [ "$(count "$(nocomment "$(cat "$f")")" 'gsTopBack')" = 0 ] || fail "NoTopBack: ChooserActivity.java still names gsTopBack"
  [ "$(count "$b" 'ic_gate_back')" = 0 ] || fail "NoTopBack: buildSettingsScreen draws ic_gate_back"

  # IconStartsGone, IconGoneBeforeEveryStatus, IconOnlyForNone
  [ "$(count "$b" 'final android.widget.ImageView swCheckIcon = gsIcon(R.drawable.ic_gate_check, ACCENT);')" = 1 ] \
    && [ "$(first "$b" 'swCheckIcon.setVisibility(View.GONE);')" -eq $(( $(first "$b" 'swCheckIcon = gsIcon(') + 1 )) ] \
    || fail "IconStartsGone: the tick is not created GONE"
  # The watcher's restore (StatusLine.error(swMsg, heldMsg[0])) hides the tick on the line AFTER its write, inside
  # the holding flag, because test-reply-copy-java.sh pins "holding[0] = true;" right before that write.
  # SettingVerdictIconHidden pins that line on its own, so this scan skips it.
  sv=$(printf '%s\n' "$b" | awk '
    /StatusLine\.(busy|error)\(swMsg|swMsg\.setText\("The update service is slow/ && !/StatusLine\.error\(swMsg, heldMsg\[0\]\)/ {
      if (index($0, "swCheckIcon.setVisibility(View.GONE);") == 0 && index(prev, "swCheckIcon.setVisibility(View.GONE);") == 0 \
          && index(prev2, "swCheckIcon.setVisibility(View.GONE);") == 0) print NR ": " $0 }
    { prev2 = prev; prev = $0 }')
  [ -z "$sv" ] || fail "IconGoneBeforeEveryStatus: a status line is written with no GONE before it: $sv"
  [ "$(count "$b" '        final java.util.function.Consumer<String> swTick = head -> swCheckIcon.setVisibility("NONE".equals(head)')" = 1 ] \
    && [ "$(count "$b" '                && !(heldMsg[0] != null && android.os.SystemClock.uptimeMillis() <= heldUntil[0]) ? View.VISIBLE : View.GONE);')" = 1 ] \
    || fail "IconOnlyForNone: swTick does not show the tick only for NONE outside a held verdict"
  [ "$(count "$b" 'swCheckIcon.setVisibility(View.VISIBLE)')" = 0 ] || fail "IconOnlyForNone: the tick is made VISIBLE outside swTick"
  n=$(count "$b" 'swTick.accept(head);')
  [ "$n" = 2 ] || fail "IconOnlyForNone: swTick is called $n times, want 2 (the poll render and the failed tap check)"
  [ "$(printf '%s\n' "$b" | grep -cE 'swCheckIcon\.setVisibility\(View\.GONE\);[[:space:]]*$' || true)" -ge 1 ] \
    && printf '%s\n' "$b" | perl -0ne 'exit(/swCheckIcon\.setVisibility\(View\.GONE\);\n\s*renderOtaStatus\(cur, curProg, curDet, [^\n]*\n\s*swTick\.accept\(head\);/ ? 0 : 1)' \
    || fail "IconOnlyForNone: the poll render is not GONE, render, then swTick"

  # CheckFailedNoneIconHidden: after the failed tap check's override the tick never shows
  cf=$(printf '%s\n' "$b" | awk '/d == OtaCheckWait\.CHECK_FAILED/ { on=1 } on { print } on && /^                        \} else \{/ { exit }')
  printf '%s\n' "$cf" | perl -0ne 'exit(/swCheckIcon\.setVisibility\(View\.GONE\);\n\s*renderOtaStatus\(rp\[0\][^\n]*\n\s*if \(OtaCheckWait\.replaceUpToDate\(d, head\)\) StatusLine\.error\(swMsg, [^\n]*\n\s*else swTick\.accept\(head\);/ ? 0 : 1)' \
    || fail "CheckFailedNoneIconHidden: a failed tap check over a cached NONE can leave the tick up"

  # SettingVerdictIconHidden: a setting verdict hides the tick first, and the watcher's restore hides it too
  printf '%s\n' "$b" | perl -0ne 'exit(/settingVerdict = msg -> \{\n[^\n]*\n[^\n]*\n\s*swCheckIcon\.setVisibility\(View\.GONE\);\n\s*StatusLine\.error\(swMsg, msg\);/ ? 0 : 1)' \
    || fail "SettingVerdictIconHidden: settingVerdict does not hide the tick before its error"
  printf '%s\n' "$b" | perl -0ne 'exit(/holding\[0\] = true;\n\s*StatusLine\.error\(swMsg, heldMsg\[0\]\);\n\s*swCheckIcon\.setVisibility\(View\.GONE\);\n\s*holding\[0\] = false;/ ? 0 : 1)' \
    || fail "SettingVerdictIconHidden: the held-verdict watcher does not hide the tick when it restores the verdict"

  # ControlsKept: the first line, the auth check, the auto-check and the state-before-listener order
  [ "$(printf '%s\n' "$b" | sed -n 2p)" = '        wifiBackTo = wifiNextTo = storeBackTo = storeOnSaved = null;' ] \
    || fail "ControlsKept: the first line is not the navigation reset"
  [ "$(count "$b" 'if (!deviceControlsOpen()) {')" = 1 ] || fail "ControlsKept: the auto-install switch lost its deviceControlsOpen check"
  [ "$(count "$b" 'doCheck.run();')" -ge 1 ] && [ "$(count "$b" 'check.setOnClickListener(v -> doTapCheck.run());')" = 1 ] \
    || fail "ControlsKept: Check for updates or the auto-check changed"
  [ "$bad" = 0 ]
}

# suite <src dir> -> 0 pass, 1 a case or pin failed, 2 a source is missing, 3 the cases did not compile
suite() {
  local s="$1" rc fails=0
  [ -f "$s/ChooserActivity.java" ] && [ -f "$s/GatePalette.java" ] || { echo "  missing sources in $s" >&2; return 2; }
  cases "$s"; rc=$?
  case "$rc" in 0) ;; 1) fails=1 ;; 3) echo "  the cases did not compile" >&2; pins "$s/ChooserActivity.java"; return 3 ;; *) return 2 ;; esac
  pins "$s/ChooserActivity.java"; rc=$?
  case "$rc" in 0) ;; 1) fails=1 ;; *) return 2 ;; esac
  return "$fails"
}

echo "== cases and pins ($SRCDIR)"
suite "$SRCDIR"; rc=$?
[ "$rc" = 0 ] || { echo "FAILED (rc $rc)"; exit 1; }
echo "PASS"
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED by its named assertion)"
# mut <label> <target: act|pal|wn> <perl-expr> <the failure output must hold this>
mut() {
  local d src out rc
  d=$(mktemp -d -p "$W")
  cp "$ACT" "$PAL" "$WN" "$d/"
  case "$2" in act) src="$d/ChooserActivity.java" ;; pal) src="$d/GatePalette.java" ;; wn) src="$d/GateWifiName.java" ;; esac
  cp "$src" "$d/orig"
  if ! perl -0pi -e "$3" "$src"; then echo "  ERROR     $1 -- perl failed on the mutation"; return 1; fi
  if cmp -s "$d/orig" "$src"; then echo "  INERT     $1 -- the mutation changed nothing"; return 1; fi
  out=$(suite "$d" 2>&1); rc=$?
  case "$rc" in
    1) case "$out" in *"$4"*) echo "  convicted $1 -- by $4" ;; *) echo "  WRONG     $1 -- failed, but not on <$4>:"; printf '%s\n' "$out" | sed 's/^/      /'; return 1 ;; esac ;;
    0) echo "  SURVIVED  $1"; return 1 ;;
    *) echo "  BROKEN    $1 -- exit $rc, not a conviction"; printf '%s\n' "$out" | sed 's/^/      /'; return 1 ;;
  esac
}
fails=0
mut 'Y1 label keeps quotes' wn 's/s = s\.substring\(1, s\.length\(\) - 1\);//' 'FAIL label quoted' || fails=$((fails+1))
mut 'Y2 "<unknown ssid>" shown' wn 's/ \|\| "<unknown ssid>"\.equals\(s\)//' 'FAIL label unknown ssid' || fails=$((fails+1))
mut 'Y3 null gives ""' wn 's/if \(raw == null\) return FALLBACK;/if (raw == null) return "";/' 'FAIL label null' || fails=$((fails+1))
mut 'Y4 the read on the UI thread' act 's/        new Thread\(\(\) -> \{\n            final String name = GateWifiName\.label\(readConnectedSsid\(\)\);/        runOnUiThread(() -> {\n            final String name = GateWifiName.label(readConnectedSsid());/; s/        \}, "nowhere-gate-wifiname"\)\.start\(\);/        });/' 'FAIL WifiNameThread' || fails=$((fails+1))
mut 'Y5 getSSID used' act 's/raw = c\.SSID;/raw = info.getSSID();/' 'FAIL WifiNameThread' || fails=$((fails+1))
# NWP-20261225-14: Y6 was "apSw after the SOFTWARE UPDATE label"; the row is gone, so Y6 restores it in connCard.
mut 'Y6 the apSw row restored in connCard' act 's/(\n        \}, "nowhere-gate-wifiname"\)\.start\(\);\n)/$1        connCard.addView(gsDivider(), gsDividerLp());\n        final android.widget.Switch apSw = GateSwitch.style(new android.widget.Switch(this), GatePalette.active());\n        apSw.setText(GateAirplane.ROW);\n        connCard.addView(gsIconRow(R.drawable.ic_gate_airplane, gp.glyph, apSw), new LinearLayout.LayoutParams(MATCH, WRAP));\n/' 'FAIL CardMembership' || fails=$((fails+1))
mut 'Y16 readConnectedSsid logs the name' act 's/(\n(\s*)if \(c\.networkId == netId\) \{ raw = c\.SSID; break; \})/$1\n$2android.util.Log.i("NowhereChooser", "gate wifi " + raw);/' 'FAIL WifiNameThread' || fails=$((fails+1))
mut 'Y7 autoSw outside card 2' act 's/swCard\.addView\(autoSw, asp\);/cards.addView(autoSw, asp);/' 'FAIL CardMembership: autoSw' || fails=$((fails+1))
mut 'Y8 About dropped' act 's/\n        aboutCard\.addView\(gsRow\(0, 0, AboutFacts\.TITLE[^\n]*\n[^\n]*//' 'FAIL CardOrder' || fails=$((fails+1))
mut 'Y9 the bottom Back opens buildOwnerMenu' act 's/(ll\.addView\(ownerBack\("Back", v -> setContentView\()gateView(\)\), new LinearLayout\.LayoutParams\(MATCH, WRAP\)\);)/$1buildOwnerMenu()$2/' 'FAIL BottomBackGate' || fails=$((fails+1))
mut 'Y10 LIGHT subtle 0xFF9AA0A6' pal 's/(subtle\s*= light \? )0xFF5A6878/${1}0xFF9AA0A6/' 'FAIL contrast subtle on bg' || fails=$((fails+1))
mut 'Y11 the failed tap check shows the tick over its error' act 's/\n(\s*)else swTick\.accept\(head\);/\n$1swTick.accept(head);/' 'FAIL CheckFailedNoneIconHidden' || fails=$((fails+1))
mut 'Y12 settingVerdict leaves the tick up' act 's/(heldUntil\[0\] = android\.os\.SystemClock\.uptimeMillis\(\) \+ 10000;\n)\s*swCheckIcon\.setVisibility\(View\.GONE\);\n/$1/' 'FAIL SettingVerdictIconHidden' || fails=$((fails+1))
mut 'Y13 the Software update divider at WRAP height' act 's/swCard\.addView\(gsDivider\(\), adl\);/swCard.addView(gsDivider(), gsGap(14));/' 'FAIL DividerOneDp' || fails=$((fails+1))
mut 'Y14 gsDividerLp at WRAP height' act 's/return new LinearLayout\.LayoutParams\(MATCH, dp\(1\)\);/return new LinearLayout.LayoutParams(MATCH, WRAP);/' 'FAIL DividerOneDp' || fails=$((fails+1))
mut 'Y17 the bottom Back placed above the title' act 's/\n        ll\.addView\(ownerBack\("Back", v -> setContentView\(gateView\)\), new LinearLayout\.LayoutParams\(MATCH, WRAP\)\);(?=\n)//; s/(\n        ll\.setPadding\(0, 0, 0, dp\(24\)\);\n)/$1        ll.addView(ownerBack("Back", v -> setContentView(gateView)), new LinearLayout.LayoutParams(MATCH, WRAP));\n/' 'FAIL BottomBackGate' || fails=$((fails+1))
mut 'Y18 gsTopBack re-added' act 's/(\n    \/\*\* NWP-20261211-15: a B3 card)/\n    private View gsTopBack(View.OnClickListener onClick) { return null; }\n$1/' 'FAIL NoTopBack' || fails=$((fails+1))
mut 'Y19 the Back removed' act 's/\n        ll\.addView\(ownerBack\("Back", v -> setContentView\(gateView\)\), new LinearLayout\.LayoutParams\(MATCH, WRAP\)\);\n/\n/' 'FAIL BottomBackGate' || fails=$((fails+1))
mut 'Y15 the watcher restores the verdict and leaves the tick up' act 's/(StatusLine\.error\(swMsg, heldMsg\[0\]\);\n)\s*swCheckIcon\.setVisibility\(View\.GONE\);\n/$1/' 'FAIL SettingVerdictIconHidden' || fails=$((fails+1))

echo "== control (a comment edit must survive)"
d=$(mktemp -d -p "$W"); cp "$ACT" "$PAL" "$WN" "$d/"
perl -0pi -e 's/\/\/ CONNECTION: Wi-Fi alone\./\/\/ CONNECTION: the Wi-Fi row alone./' "$d/ChooserActivity.java"
if cmp -s "$ACT" "$d/ChooserActivity.java"; then echo "  INERT     control -- the comment edit changed nothing"; fails=$((fails+1))
elif suite "$d" >/dev/null 2>&1; then echo "  survived  control (as it must)"
else echo "  FAILED    control -- a comment edit broke the suite"; fails=$((fails+1)); fi

[ "$fails" = 0 ] || { echo "FAILED: $fails mutant(s) or control not as required"; exit 1; }
echo "== all 19 mutations convicted, the control survived"
